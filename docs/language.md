# c3sl language definition

Status: implemented. c3sl v0.8.1 (2026-12-21) implements this definition,
except the proposal at the end of section 5.2.
The companion document is the [architecture](architecture.md).

Each section says whether a feature is in the first versions or is planned.
The phases are the ones in the architecture roadmap.

## 1. Design rules

1. **C3 syntax, no new grammar.** A `.c3sl` file uses only C3 declarations,
   C3 statements, and C3 attributes. Shader concepts are attributes declared
   with `attrdef` and types declared in the support library. A shader file is
   valid C3: `c3c` can check its types, although only `c3slc` can compile it.
2. **Shared files are real C3.** A shared `.c3i` file compiles with `c3c`
   with no change and no preprocessing.
3. **The C3 layout is the only layout.** A shared struct has the layout that
   `c3c` gives it. `c3slc` uses the same offsets.
4. **Subset semantics.** Where c3sl accepts a C3 construct, it has the C3
   meaning. Section 12 lists every difference.
5. **The compiler knows Vulkan, not a host library.** The conventions of a
   host library, such as its resource arrays and its push block, are library
   code written in c3sl (section 9).

## 2. A complete example

### The shared interface file

This file is ordinary C3. The host program compiles it with `c3c`. The shader
imports it.

```c3
// scene.c3i
module demo::scene;
import c3sl;

const uint MAX_LIGHTS = 16;
const uint GROUP_SIZE = 64;

enum LightKind : uint { DIRECTIONAL, POINT, SPOT }

bitstruct MaterialFlags : uint {
    bool double_sided : 0;
    bool alpha_test   : 1;
    uint layer        : 8..15;
}

struct Light {
    float[<3>] position;
    float      range;
    float[<3>] color;
    LightKind  kind;
}

struct Material {
    float[<4>]    base_color;
    float[<3>]    emissive;
    float         roughness;
    uint          albedo;     // an index into the texture array of the shader
    uint          sampler;    // an index into the sampler array
    MaterialFlags flags;
}

struct Vertex {
    float[<3>] position;
    float[<3>] normal;
    float[<2>] uv;
}

struct FrameRoot {
    Mat4f            view_proj;
    GpuPtr{Vertex}   vertices;
    GpuPtr{Material} materials;
    GpuPtr{Light}    lights;
    uint             light_count;
    float            time;
}

struct AnimateRoot {
    GpuPtr{Light} lights;
    uint          light_count;
    float         delta_time;
}

struct ScenePush {
    GpuPtr{FrameRoot} frame;
}

struct AnimatePush {
    GpuPtr{AnimateRoot} root;
}
```

`GpuPtr{Material}` is a typed GPU pointer from the `c3sl` support library. It
is a struct with one member, the GPU address, and it is 8 bytes on both sides
(section 4.4). `Mat4f` is the support library name for `Matrix4f`, the 4x4
matrix type of the C3 standard library (section 4.2).

`ScenePush` and `AnimatePush` are the push blocks of the entry points. Each
one holds a pointer to the data of the draw or the dispatch.

A file that also imports another library that declares a `Mat4f` must write
`c3sl::Mat4f`: `c3c` 0.8.6 reports two aliases with one name as ambiguous,
even when both name the same type (architecture, section 3.3). A file that
imports `std::math` can write `Matrix4f` instead.

### The shader file

One file holds a vertex, a fragment, and a compute entry point.

```c3
// scene_pass.c3sl
module demo::scene_pass;
import std::math;
import c3sl;
import demo::scene;

Texture2d{float}[] textures @Binding(0, 0);
Sampler[]          samplers @Binding(0, 1);

struct Varyings {
    float[<4>] position @Position;
    float[<3>] world    @Location(0);
    float[<3>] normal   @Location(1);
    float[<2>] uv       @Location(2);
    uint       material @Location(3) @Flat;
}

fn Varyings vertex(ScenePush push @Push, uint vertex_index @VertexIndex, uint instance_index @InstanceIndex) @Vertex
{
    FrameRoot frame = push.frame.load();
    Vertex vertex = frame.vertices[vertex_index];
    float[<4>] world = { vertex.position.x, vertex.position.y, vertex.position.z, 1.0f };
    return {
        .position = frame.view_proj * world,
        .world    = vertex.position,
        .normal   = vertex.normal,
        .uv       = vertex.uv,
        .material = instance_index,
    };
}

fn float[<3>] shade(Light light, float[<3>] world, float[<3>] normal)
{
    float[<3>] to_light = light.position - world;
    float distance = to_light.length();
    if (light.kind == LightKind.POINT && distance > light.range) return {};
    float n_dot_l = math::max(normal.dot(to_light / distance), 0.0f);
    return light.color * n_dot_l;
}

fn float[<4>] fragment(ScenePush push @Push, Varyings input) @Fragment
{
    FrameRoot frame = push.frame.load();
    Material material = frame.materials[input.material];
    float[<4>] albedo = textures[material.albedo].sample(samplers[material.sampler], input.uv) * material.base_color;
    if (material.flags.alpha_test && albedo.a < 0.5f) c3sl::discard();

    float[<3>] normal = input.normal.normalize();
    float[<3>] lit = material.emissive;
    for (uint i = 0; i < frame.light_count; i++)
    {
        lit += albedo.rgb * shade(frame.lights[i], input.world, normal);
    }
    return { lit.r, lit.g, lit.b, albedo.a };
}

fn void compute(AnimatePush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(scene::GROUP_SIZE, 1, 1)
{
    AnimateRoot root = push.root.load();
    uint i = id.x;
    if (i >= root.light_count) return;
    root.lights[i].position.y += root.delta_time;
}
```

### The host code

```c3
import demo::scene;        // the shared interface file
import demo::scene_pass;   // the binding file that c3slc generates

FrameRoot* frame = (FrameRoot*)root_bytes.ptr;
Matrix4f view     = matrix::look_at{float}(eye, target, up);
frame.view_proj   = matrix::perspective{float}(fov_y, aspect, 0.1f, 100.0f) * view;
frame.materials   = { .address = material_address };
frame.light_count = light_count;

char[]  vertex_spirv = scene_pass::VERTEX_SPIRV[..];
ZString vertex_entry = scene_pass::VERTEX;
bool    needs_scalar = scene_pass::VERTEX_NEEDS_SCALAR_BLOCK_LAYOUT;
```

The matrix comes from the standard library and goes into the shared struct
with no conversion. The pointer is made from a `GpuAddress` with no cast.
Each entry point has its own SPIR-V bytes and its own constants in the
generated binding. The host gives the bytes and the entry point name to its
graphics library when it creates a pipeline.

### What was checked

I checked these examples on 2026-12-05 with `c3c` 0.8.6 and `c3slc` 0.1.0:

- The shared interface file compiles. The sizes are `Light` 32, `Material`
  44, `Vertex` 32, `FrameRoot` 96, and `AnimateRoot` 16 bytes.
- The shader file passes the C3 type checker with no error
  (`c3c compile -C -D C3SL`).
- `c3slc` compiles the shader file to three SPIR-V files and a binding.
  `spirv-val --target-env vulkan1.3 --scalar-block-layout` accepts each
  SPIR-V file.
- The host lines compile and run in a function, with the shared file and the
  generated binding. The values around them (`root_bytes`,
  `material_address`, and the camera values) are parameters of that
  function.
- The examples of sections 8.3, 9, and 16.5 pass the same checks. The other
  shader examples in this document passed the C3 type checker when they were
  written.

## 3. Files and modules

| File | Read by | Content |
|---|---|---|
| `.c3i` | `c3c` and `c3slc` | Shared declarations: types, constants, attributes. No function bodies; C3 does not allow them in this file type. |
| `.c3sl` | `c3slc` only | Shader code: entry points, shader functions, resource declarations, shader-only types. |
| `.c3` | `c3c`; `c3slc` when its command line names the file | Host code. Also the place for functions that both sides share (section 10). |

Modules follow the C3 rules:

- Each file starts with `module name;`. A module can span several files.
- `import a::b;` also imports the sub-modules of `a::b`.
- A type from another module needs no prefix when the name is not ambiguous.
  A function or a constant from another module needs the last part of the
  module name: `heap::sample_2d(...)`, `scene::GROUP_SIZE`.
- The module `c3sl` is not imported automatically. Write `import c3sl;`.
- A `.c3i` file can import a module that has only `.c3` files, as the
  interface file of a host library can import its internal module. For
  `c3slc`, that
  module is host-only: the import is not an error, and a shader that uses a
  declaration of it gets an error. A `.c3sl` file cannot import such a
  module.

Every function with a stage attribute is an entry point. `c3slc` writes one
SPIR-V file for each entry point. The file name has the last part of the
module name and the name of the function.

For example, `triangle.c3sl` declares `module demo::triangle;` and has the
entry points `vertex` and `fragment`. `c3slc` writes `triangle.vertex.spv`
and `triangle.fragment.spv`. The shared file `triangle.c3i` that it imports
produces no output of its own.

Each file holds only what its entry point uses. So an entry point that needs
an optional device feature, such as a mesh shader, does not stop the other
entry points of the same shader file on a device without that feature
(architecture, section 8).

## 4. Types

### 4.1 Basic types

| C3 type | Size, alignment | Allowed in GPU memory | Device feature needed |
|---|---|---|---|
| `bool` | 1, 1 | No. Use `uint`, or a `bool` field in a bitstruct. | |
| `char`, `ichar` | 1, 1 | Yes | 8-bit integers and 8-bit storage |
| `short`, `ushort` | 2, 2 | Yes | 16-bit integers and 16-bit storage |
| `int`, `uint` | 4, 4 | Yes | |
| `long`, `ulong` | 8, 8 | Yes | 64-bit integers (section 17.6 has a build without them) |
| `float16` | 2, 2 | Yes | 16-bit floats and 16-bit storage |
| `float` | 4, 4 | Yes | |
| `double` | 8, 8 | Yes | 64-bit floats |
| `Type[<N>]`, N from 2 to 4 | N x element, element | Yes, for a numeric element | |
| `Type[N]` | N x element, element | Yes | |
| `struct` | C3 rules | Yes, if every member is allowed | |

*GPU memory* means the push constant block and every type that a `GpuPtr` or
a buffer binding points to. A local variable can have any type in this table.

The size and alignment column is what `c3c` 0.8.6 reports. A vector has the
alignment of its element, not of its whole size.

`bool` stays out of GPU memory by decision. A `bool` stored as an 8-bit
integer would make a shader need the optional 8-bit storage features
(`storageBuffer8BitAccess`, `storagePushConstant8`) because of one member.

### 4.2 Vectors and matrices

c3sl has no vector type and no matrix type of its own. A vector is the C3
vector type `Type[<N>]`. A matrix is a matrix type of the C3 standard library,
module `std::math`. The host and the shader therefore use the same types, and
no conversion exists.

The support library declares short names. Each name is an alias, not a new
type:

```c3
alias Vec2f = float[<2>];   // also Vec3f and Vec4f
alias Vec2i = int[<2>];     // also Vec3i and Vec4i
alias Vec2u = uint[<2>];    // also Vec3u and Vec4u
alias Mat2f = std::math::Matrix2f;
alias Mat3f = std::math::Matrix3f;
alias Mat4f = std::math::Matrix4f;
```

`Vec3f`, the standard name `Vec3`, and `float[<3>]` are one type. `Mat4f` and
`Matrix4f` are one type.

| Matrix type | Size | Alignment | Column stride |
|---|---:|---:|---:|
| `Mat2f` | 16 | 4 | 8 |
| `Mat3f` | 36 | 4 | 12 |
| `Mat4f` | 64 | 4 | 16 |

These rules apply to a matrix in a shader:

- A file that imports `std::math` can name a matrix as `Matrix2f` to
  `Matrix4f`, `Mat2` to `Mat4` (float), `Matrix2` to `Matrix4` (double), or
  `Matrix2x2{float}` to `Matrix4x4{double}`, with or without the path
  `math::`, `std::math::`, or `matrix::`. The aliases `Mat2f` to `Mat4f` of
  the support library need no import of `std::math`. A matrix has `float` or
  `double` elements.
- A matrix is stored column by column, as a GLSL `mat4` is. `c3slc` writes it
  as a SPIR-V matrix. A matrix in GPU memory or in the push block has the
  decorations `ColMajor` and `MatrixStride`, with the column stride of the
  table.
- The operators are the ones that `std::math` declares. `*` takes a matrix on
  the left and a matrix of the same type, a column vector, or a number on
  the right. `+` and `-` take two matrices of one type. Unary `-`, `==`,
  `!=`, `*=`, `+=`, and `-=` also work. `number * matrix` and
  `vector * matrix` are not available, as in C3. `==` is true when all
  elements are equal, and `!=` is its opposite.
- The members `m00` to `m33` each give one element, and an assignment can
  change one. The first digit is the row and the second digit is the column.
- The methods `transpose`, `determinant`, `column`, `row`, `set_column`, and
  `set_row` are built-in. `set_column` and `set_row` return a new matrix, as
  in `std::math`. The index can be a variable. A constant index must be less
  than the size of the matrix; a variable index that is too large gives an
  undefined result.
- An initializer list gives all elements in column order, as in
  `{ 1, 0, 0, 1 }`, or gives single elements with designators, as in
  `{ .m00 = 2, .m11 = 2 }`. An element that no designator sets is zero.
  `.m = { ... }` gives all elements in column order, and `{}` is the zero
  matrix. These are the rules of `c3c` 0.8.6.
- These parts are host-only: the member `m`, which is a 16-element vector;
  the method `inverse`, which returns an optional; the other methods of
  `std::math`, such as `scale` and `rotate`; and the functions that build a
  matrix, such as `matrix::perspective`. The shader form of the inverse is
  `c3sl::inverse(m)`, which is the GLSL.std.450 instruction `MatrixInverse`.
  Its result is not defined when the determinant is zero.
- A matrix of `double` elements (`Matrix4`) needs the 64-bit float feature.
- `Mat3f` passes the `scalar` profile only. The `std430` profile needs a
  column stride of 16 bytes for a 3x3 matrix. A struct for the `std430`
  profile uses `Mat4f` or three `Vec4f` members.

`test/data/conformance/matrix_bodies.txt` checks these rules against `c3c`,
and `spirv-val` accepts the SPIR-V of each accepted case.

The standard library fits the GPU with no change: its matrix storage and its
`matrix * vector` rule are those of GLSL, and its projection functions use the
depth range 0 to 1, as Vulkan does. Section 3.3 of the architecture document
has the measurements.

### 4.3 Enums, constants, bitstructs, and named types

| Declaration | In a shader |
|---|---|
| `enum Kind : uint { A, B }` | An integer of the backing type. The value is the ordinal. Name inference works as in C3 (`kind == POINT`). Associated values are not available. |
| `constdef Flags : uint { A = 1, B = 4 }` | Named constants of the backing type. A value is written `Flags.A`, or `A` where C3 infers the type. Arithmetic follows the rule of a `typedef`: `A \| B` and `A \| 0x40` have the type `Flags`. |
| `bitstruct Bits : uint { bool a : 0; uint b : 8..15; }` | An integer of the backing type. A field has an integer or bool type. A field read becomes two shifts: a left shift that drops the bits above the field, then a right shift, arithmetic for a signed field. A bool field is true when its bit is set. A write (`=`, a compound assignment, `++`, `--`) reads the backing integer, replaces the bits of the field, and writes it back; the bits of the value above the field are dropped. As in C3, a constant must fit in the field, and a field has no address (`&x.b` is an error). An initializer list gives each field in order, or names them, as in `{ .a, .b = 3 }`; a field that it does not name is zero. As in C3, two fields can share bits only when the bitstruct has `@overlap`. `@bigendian` is not available, and it is an error. `test/data/conformance/bitstruct_bodies.txt` holds the cases. |
| `typedef Id = uint;` | A distinct type with the layout of `uint`. Conversions need a cast, as in C3. Arithmetic works on two values of the type, or on one value and a constant that fits `uint`; the result has the type `Id`. A comparison needs two values of the type. These are the rules of `c3c` 0.8.6, checked by `test/data/conformance/codegen_bodies.txt`. |
| `alias Vec3f = float[<3>];` | Another name for the same type. |
| `const uint N = 16;` | A constant. It can be used in attribute arguments and array sizes. |

### 4.4 GPU pointers: `GpuPtr{Type}`

The support library declares:

```c3
typedef GpuAddress = ulong;

struct GpuPtr <Pointee> {
    GpuAddress address;
}
```

`GpuPtr{Material}` is an ordinary C3 struct. Its only member is the GPU
address. It is 8 bytes with alignment 8 on both sides. It is not a CPU
pointer, and the name says so.

`GpuAddress` is the address type of the support library. A host library
that has an address type of its own makes it an alias of this one, so no
second address type exists.

#### On the host

A `GpuPtr` is plain data. The host makes one from an address, with no cast:

```c3
GpuPtr{Particle} particles = { .address = particle_address };
UpdateRoot root = {
    .particles      = particles,
    .particle_count = particle_count,
    .delta_time     = delta_time,
};
```

#### In a shader

These operations read and write GPU memory:

| Expression | Meaning |
|---|---|
| `ptr.address` | The raw `GpuAddress`. It is the only data member. |
| `ptr.load()` | Read the value at the address. |
| `ptr.store(value)` | Write the value at the address. |
| `ptr[i]` | Read element `i` of an array that starts at the address. `i` is a `uint`. The stride is the C3 size of the element type. |
| `ptr[i] = value` | Write element `i`. |
| `ptr[i].member = value`, `ptr[i] += value` | Read or write only the selected part of element `i`. |
| `ptr.offset(i)` | A `GpuPtr` that is `i` elements further. No memory access. |
| `&ptr[i]`, `&ptr[i].member` | A local pointer to element `i`, or to one member of it (section 4.5). No memory access. |

The support library declares them as methods and index operators:

```c3
fn Pointee  GpuPtr.load(self) @feat(C3SL);
fn void     GpuPtr.store(self, Pointee value) @feat(C3SL);
fn GpuPtr   GpuPtr.offset(self, uint index) @feat(C3SL);
fn Pointee  GpuPtr.get(self, uint index) @operator([]) @feat(C3SL);
fn void     GpuPtr.set(self, uint index, Pointee value) @operator([]=) @feat(C3SL);
fn Pointee* GpuPtr.ref(self, uint index) @operator(&[]) @feat(C3SL);
```

These are normal C3 declarations, so shader code that uses a `GpuPtr` is
valid C3. `c3slc` supplies the implementation. The `&[]` operator is the
declaration that lets C3 accept a store to one member and the expression
`&ptr[i]`.

The attribute `@feat(C3SL)` hides the declarations from a host build. Host
code that tries to read GPU memory through a `GpuPtr` does not compile.

C3 has no function overloading. Two methods with the name `store` and
different parameters are an error, so there is no `store(index, value)`
beside `store(value)`. The index operators do the indexed access.

#### Rules

- **A load gives a copy.** `ptr.load()` and `ptr[i]` give a value. A change
  to that value does not change GPU memory.
- **Only the selected part is read.** `ptr[i].range` reads one `float`.
  `ptr.load().light_count` reads one `uint`. `Light light = ptr[i];` reads
  the whole element.
- **A store to one member writes one member.** `ptr[i].position.y += dt`
  reads and writes one `float`. It does not write the other members of the
  element. For a single record, use index 0: `ptr[0].count = n`. C3 does not
  accept a store to `ptr.load().member`.
- **A full load reads the members that the code uses.** After
  `FrameRoot frame = root.load();`, the optimizer of `c3slc` (architecture,
  section 5) reads only the members of `frame` that the code uses, when it
  does not use them all. It reads them at the place of `root.load()`, so
  `frame` is still a copy from that moment: a later store to GPU memory does
  not change it. When the code uses `frame` as a whole, such as in a call or
  a store, it is one load of the whole record. With `-O0` or `-g`, it is
  always one load of the whole record. An index that is not a constant,
  such as `frame.weights[i]`, also keeps the whole record: it stays in a
  local variable. For a record with a large array inside, select the part
  directly.
- **`&ptr[i]` gives a local pointer.** `&ptr[i]` and `&ptr[i].member` point
  into GPU memory. The result is a local pointer with the limits of section
  4.5: it cannot be stored in a struct or returned. Use it for an atomic
  operation on one member (section 16.3), for an output parameter, and for a
  method that changes its object: `lights[i].fade(0.5f)` changes element `i`
  in GPU memory. To keep a position in GPU memory in a struct, or to return
  it, use `ptr.offset(i)`, which gives a `GpuPtr`.
- **Another type or a byte offset** is a new pointer made from the address:
  `GpuPtr{float} ranges = { lights.address + 12 };`.
- **The zero address** is tested with `!ptr.address`.
- A `GpuPtr` carries no length and no lifetime. The shader must test counts
  that the host gives it. The host must keep the memory alive.
- **Alignment.** The address must be a multiple of the C3 alignment of the
  pointee type, `Type::alignment`. There is no separate "reference
  alignment" setting as in GLSL. `c3slc` gives each load and store through
  the pointer the SPIR-V `Aligned` operand with that alignment, or a smaller
  one for a member. The operand states that "this access has a known
  alignment" (SPIR-V 1.6, revision 8, section 3.2.25). A misaligned address
  breaks that statement, so the shader can read wrong values. Neither
  compiler can report it, because the address exists only at run time.
- Vulkan requires the `Aligned` operand of a physical load or store to be
  at least the size of the widest scalar it accesses
  (`VUID-StandaloneSpirv-PhysicalStorageBuffer64-06314`). A pointer to a
  packed struct can have a smaller C3 alignment. `c3slc` rejects that
  access. Remove `@packed` or set the alignment of the struct explicitly,
  for example `@align(4)` for a record of floats. Member offsets and array
  strides must also preserve scalar alignment. An inline push payload has
  no physical load or store, so its type need not have that alignment.
- **The host is responsible for the alignment.**
  - A host that puts several records in one buffer must round the offset of
    each record up to the `Type::alignment` of that record. A record without
    the padding of its std430 form can be smaller, so records that were
    aligned back to back can lose their alignment.
  - For each pointer in the push block, the reflection data of the entry
    point gives the offset of the pointer and the alignment that its address
    needs: `EntryReflection.push_pointers` (architecture, section 8). A host
    must use it, or `Type::alignment`, to place its data.
    `reflection.push_is_aligned(push)` checks the bytes of a filled push
    block. A host should run that check before each draw or dispatch, at
    least in a debug build.
  - A pointer that is stored in GPU memory, such as a member of a root
    record, is not in the reflection data. For it, the host uses
    `Type::alignment` of the pointee type.
- **In GPU memory** a `GpuPtr` is one unsigned 64-bit integer. The push
  constant block therefore stays flat.
- **A load or a store through a `GpuPtr` needs the `bufferDeviceAddress`
  feature.** A shader that reaches its data through buffer bindings only
  (section 9.1) does not need it.
- A record with a plain `GpuAddress` member still works. A shader makes a
  pointer from it: `GpuPtr{Material} materials = { root.materials_gpu };`.
- **`GpuConstPtr{Type}`** has the same layout and the read operations only:
  `load`, `p[i]`, and `offset`. `ptr.to_const()` gives one from a `GpuPtr`.
  Section 17.1 has the rules.

### 4.5 Local pointers and slices

A C3 pointer `Type*` in shader code is a *local pointer*. The pointer itself
exists only in a local variable or in a parameter. It is for output
parameters, for in-out parameters, and for atomic operations (section 16.3):

```c3
fn void add_light(float[<3>]* sum, Light light) { *sum += light.color; }

add_light(&lit, light);
```

A local pointer can point to these kinds of memory:

| Target | Example | Which invocations see the memory |
|---|---|---|
| A local variable or a parameter, or a part of one | `&lit`, `&light.color` | One invocation |
| A `tlocal` module variable (section 16.1) | `&rng_state` | One invocation |
| A ray tracing payload (section 8.5) | `payload` | One invocation at a time |
| A `@Workgroup` module variable (section 16.2) | `&bins[i]` | The invocations of one workgroup |
| The task payload (section 8.4) | `&payload.count` | The invocations of one task workgroup |
| GPU memory, through a `GpuPtr` (section 4.4) | `&ptr[i]`, `&ptr[i].count` | Every invocation that has the address, and the host |
| A storage buffer (section 9.1) | `&totals.alive`, `&sprites[i].age` | Every invocation that has the binding, and the host |

The type of a local pointer does not name the kind of memory. One function
serves every kind:

```c3
fn uint reserve(uint* counter, uint amount) => atomic::fetch_add(counter, amount);

uint a = reserve(&visible_count, 1u);                  // a workgroup variable
uint b = reserve(&root.draw[0].instance_count, 1u);    // one member in GPU memory
```

`c3slc` finds the target at each call. Where SPIR-V needs it, `c3slc`
compiles a separate copy of the function for the target (architecture,
section 5). The shader author does not write a storage class.

These limits keep the target known at compile time:

- A local pointer cannot be stored in a struct, an array, a module variable,
  or GPU memory. It cannot be returned, cast, or used in arithmetic.
- A local pointer gets its target in its declaration or as an argument. It
  cannot be assigned again. An expression that selects between two targets at
  run time, such as `flag ? &a : &b`, is an error.
- A local pointer is used only with `*` or `.`, as the value of a local
  pointer variable, or as an argument. `p == q` and `p[1]` are errors.
- The target cannot be a local `const` or a swizzle of more than one
  component. C3 accepts `&k` for a local `const k`, but a write through the
  pointer would change a constant.
- A local pointer is not a `GpuPtr`, and no conversion to a `GpuPtr` exists.
- A local pointer can never be in a shared struct, because a CPU pointer has
  no meaning on the GPU. `c3slc` rejects a shared struct with a `Type*` member
  when a shader uses it.

A slice `Type[]` has two uses in shader code:

- As a parameter with an output attribute, it is the output array of a mesh
  shader (section 8.4).
- As a global resource, it is an array of resources with no fixed length
  (section 9).

### 4.6 Resource types

The support library declares these types. They are usable only in `.c3sl`
files.

| Type | Meaning |
|---|---|
| `Texture2d{Texel}`, `Texture3d{Texel}`, `TextureCube{Texel}`, `Texture2dMs{Texel}` | A texture that is read through a sampler or fetched by coordinate. `Texel` is `float`, `int`, or `uint`. |
| `Image2d{Texel}`, `Image3d{Texel}` | A storage image that is loaded and stored by coordinate. |
| `Texture2dArray{Texel}`, `TextureCubeArray{Texel}`, `Image2dArray{Texel}` | A texture or a storage image with layers. The last component of each coordinate is the layer, and `size` gives the layer count as its last component (section 9). |
| `TextureBuffer{Texel}`, `ImageBuffer{Texel}` | A uniform texel buffer and a storage texel buffer: a buffer view that is read, or loaded and stored, as texels by an `int` index (section 9). |
| `InputAttachment{Texel}`, `InputAttachmentMs{Texel}` | An input attachment: an attachment of the render pass that a fragment shader reads at its own position (section 9). |
| `Sampler` | A sampler. One type serves normal and depth-compare sampling. |
| `AccelerationStructure` | A ray tracing acceleration structure. |
| `RayQuery` | A ray query: a local variable that traces one ray (section 8.6). It is not a resource, but it is usable only in `.c3sl` files too. |

### 4.7 Host-only types

These C3 types have no meaning in a shader: `usz`, `sz`, `uptr`, `iptr`,
128-bit integers, `any`, `typeid`, `String`, `ZString`, faults, optionals
(`Type?`), unions, interfaces, and function pointers.

A declaration that uses one of them is *host-only*. `c3slc` ignores it until
a shader refers to it. Then it reports an error that names the declaration
and the reason.

## 5. Layout

### 5.1 The rules

`c3slc` computes the layout of every type in GPU memory with the C3 rules:

1. A scalar has a size and an alignment equal to its byte width.
2. A vector `Type[<N>]` and an array `Type[N]` have N times the size of the
   element and the alignment of the element.
3. A struct places its members in order. Each member starts at the next
   multiple of its alignment. The alignment of the struct is the largest
   member alignment. The size is rounded up to that alignment.
4. `@align(N)` on a member or a struct raises the alignment. `@packed` sets
   the alignment of every member to 1.
5. An enum, a constdef, a bitstruct, and a `typedef` have the layout of their
   underlying type. A `GpuPtr` has size 8 and alignment 8.
6. A matrix type of `std::math` has the total size of its elements and the
   alignment of one element (section 4.2).

These rules match `c3c` 0.8.6 on 64-bit targets.
`c3slc` writes each offset, array stride, and matrix stride into SPIR-V as an
explicit decoration.

### 5.2 Validation profiles

Vulkan restricts which layouts a shader can use. A *validation profile*
checks the C3 layout against those restrictions. It never changes the layout.

| Profile | Accepts | Device requirement |
|---|---|---|
| `scalar` (default) | Every member whose offset is a multiple of its scalar alignment. Every C3 struct without `@packed` passes. | The `scalarBlockLayout` feature, but only for an entry point that uses a type that does not pass the `std430` rules |
| `std430` | Only layouts that the default Vulkan rules allow: a 2-element vector at a multiple of 2 elements, a 3- or 4-element vector at a multiple of 4 elements, a struct or an array at a multiple of its largest member alignment, and no member inside the tail padding of the previous struct, array, or matrix. A vector can also be at a multiple of its component size when it does not cross a 16-byte boundary, as the relaxed block layout of Vulkan 1.1 allows. A uniform buffer has stricter rules (section 9.1). | None, apart from `uniformBufferStandardLayout` for some uniform buffers (section 9.1) |

The profile is a compiler option for the whole build: `--profile scalar` or
`--profile std430`. The default is `scalar`. Use `std430` for a project that
must run on a device without the `scalarBlockLayout` feature. A proposal at
the end of this section puts this rule in the source.

With the `std430` profile, every type that an entry point uses in GPU memory
must pass the `std430` rules. A type that the entry point indexes as
`ptr[i]` must also have a size that is a multiple of its `std430`
alignment. Each failure is an error. The error is at the member that breaks
a rule, or at the declaration of the type when its size is wrong.

With the `scalar` profile, `c3slc` still applies the `std430` rules to every
type that an entry point uses in GPU memory and records the result for each
entry point (architecture, section 8). The generated binding file
has one constant for each entry point, such as
`VERTEX_NEEDS_SCALAR_BLOCK_LAYOUT`. The host enables the feature for such
an entry point, and refuses the entry point on a device without the feature
(architecture, section 10).

The attribute `@Std430` on a struct makes `c3slc` check that one struct with
the `std430` rules in every build that uses it, whatever the profile. The
size of the struct must also be a multiple of its `std430` alignment, so an
array of it passes too. Use it for records that must work on every device.

#### Proposal: the rules in the source

**Status: proposed, not implemented.** Decision 17 of the architecture
records it as open. Nothing in this subsection changes `c3slc` until the
owner agrees.

**The problem.** The profile and the option `--without` (section 17.6) are
options for the whole build. A shader cannot say which rules it needs. So a
shader that must run without `scalarBlockLayout` depends on the build
command, not on its source.

C3 has no preprocessor and no pragma. A file cannot set a feature flag for
itself: a flag comes only from `-D` or from the `features` key of the
project file. A module section takes only `@private`, `@local`, `@public`,
`@feat`, and generic parameters. `c3c` refuses a custom attribute there with
"Custom attributes cannot be used with 'module'".

**The proposal.** Each rule goes on the declaration that it describes, as
an attribute:

| Attribute | On | Meaning |
|---|---|---|
| `@Std430` | A struct | As today: the struct passes the `std430` rules in every build. |
| `@Std430` | An entry point | New. Every type that the entry point uses in GPU memory must pass the `std430` rules. It is the `std430` profile for that entry point only, so the entry point never needs `scalarBlockLayout`. |
| `@Without(features)` | An entry point | New. The entry point must run on a device without the listed features. The argument is a `DeviceFeatures` value (section 14). Where `c3slc` can write another form, it writes it, as for `shaderInt64` (section 17.6). Otherwise each use that needs a listed feature is an error at that use. |

The new attribute is declared in the support library:

```c3
attrdef @Without(DeviceFeatures features) = @tag("c3sl.without", features);
```

A shader module with these rules:

```c3
module particles;
import c3sl;

struct Particle @Std430
{
    float[<4>] position;
    float[<4>] velocity;
}

Particle[] particles @Binding(0, 0) @Storage;

fn void update(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) @Std430
    @Without({ .shader_int64 = true, .shader_float16 = true })
{
    particles[id.x].position += particles[id.x].velocity;
}
```

`c3c` 0.8.6 accepts this module with `-D C3SL`, the support library, and
the `attrdef` above. `c3slc` does not accept it yet, so it is not a test
shader. `c3c` checks the argument of `@Without`: a misspelled member, such
as `.shader_int46`, gives "This is not a valid member of 'DeviceFeatures'".

**The build options.** The options stay. They are rules for every entry
point of the build: `--profile std430` is `@Std430` on every entry point,
and `--without shaderInt64` is `@Without({ .shader_int64 = true })` on every
entry point. The rules of the source and of the build add up. Each one only
removes something that an entry point may use, so they cannot conflict, and
an option can never relax a rule of the source.

**A target.** A rule that depends on the output, such as a module that
supports only Vulkan, needs no new attribute. `c3slc` would define one
feature flag for each target, as it defines `C3SL` today, and the module
checks it with a `$assert` at the top level:

```c3
$assert !$feat(C3SL) || !$feat(C3SL_WEBGPU) : "this module is Vulkan only";
```

Only the Vulkan target exists today. `docs/webgpu.md` assesses a second one.

**Why this form.**

- Each rule is on the thing that it describes. A layout belongs to the
  shared data. A device feature belongs to a pipeline, and a pipeline has
  one entry point (architecture, decision 4).
- `c3c` checks the rules, so a wrong rule is an error before `c3slc` runs.
- No new mechanism exists. `c3slc` reads the tags as it reads `@Compute`.
- The reflection data does not change. It still lists the features that each
  entry point needs. `@Without` only makes sure that some are absent.

**Forms that were rejected.**

| Form | Reason |
|---|---|
| An attribute on the module section, `module particles @Std430;` | `c3c` refuses it. |
| One rules constant for each module, `const Rules RULES @ShaderRules = { ... };` | `c3c` accepts it. But it sets rules for a whole module, and the rules belong to types and entry points. It stays possible later as a default for a module. |
| A manifest, or the `features` key of the project file | The rules stay outside the source. |
| An import that selects the rules, `import c3sl::profile::std430;` | In C3 an import only controls visibility. It would get a hidden meaning. |
| A contract, `<* @require ... *>` | C3 has a fixed set of contract keywords. |

**Limits of C3 0.8.6.** An attribute can occur only one time on a
declaration ("Repeat of attribute"). An attribute parameter cannot be
variadic or have a default value. So `@Without` takes one `DeviceFeatures`
value, not one attribute for each feature.

**One name for two uses.** `@Std430` on a struct and `@Std430` on an entry
point have one meaning: the `std430` rules apply to the type, or to every
type that the entry point uses in GPU memory. The kind of the declaration
selects the use, so the name is not ambiguous. The owner agreed to the one
name on 2026-12-06. On any other declaration, such as a function that is not
an entry point or a module variable, `@Std430` is an error. Today `c3slc`
reads it only on a struct and ignores it on other declarations.

### 5.3 Example

With the `scalar` profile, the example in section 2 compiles as written.

With the `std430` profile, `c3slc` reports two errors. The first is at the
member `normal` of `Vertex`. The second is at the declaration of `Material`.
The messages are these (wrapped here, without the line and column):

```text
error: 'Vertex.normal' is at offset 12, but the std430 rules need a multiple
of 16 for 'float[<3>]'; build with '--profile scalar', or change the layout

error: 'GpuPtr{Material}' steps by 44 bytes, but the std430 rules need a
multiple of 16; build with '--profile scalar', or change the layout
```

To fix the second error, add `uint _pad0;` at the end of `Material`, so that
its size is 48.

The `std430` profile needs the same padding work that the `.abi` schema needs
today. After the first fix, `Vertex` still needs padding before `uv` and at
its end.

### 5.4 Layout checks on the host

`c3slc` writes one `$assert` line for the size of each type in GPU memory and
one for the offset of each member. The lines go in the generated binding file
(see the architecture, section 8). If `c3slc` and `c3c` ever compute different
layouts, the host program does not compile.

Only a type that the host can see gets these lines: a type from a `.c3i` or
`.c3` file. The host never compiles a `.c3sl` file, so a type declared there
has no host check. A type that the host passes to a shader, such as a push
header, belongs in a shared file.

## 6. What a shader can use from a shared file

| Declaration in the `.c3i` file | Use in a shader |
|---|---|
| `const` with a constant value | Yes |
| `struct`, nested structs, `inline` members | Yes |
| `enum`, `constdef`, `bitstruct`, `typedef`, `alias` | Yes |
| Generic struct, generic `typedef`, generic `alias` | Yes; each instance is made when used |
| `attrdef` | Yes; `c3slc` reads the tags it knows and ignores the others |
| `$assert` | `c3c` checks it. `c3slc` does not evaluate a `$assert` of a shared file yet; it evaluates each `$assert` of a shader file (section 11). |
| Function declaration without a body | Host-only, except the built-in functions of module `c3sl` |
| `union`, `interface`, `faultdef`, `macro`, global variables | Host-only, except the built-in macros of module `c3sl`. A shader declares its module variables in a shader file (section 16). |
| A declaration with `@feat(!C3SL)` | Hidden from `c3slc` |

`c3slc` defines the feature flag `C3SL`. `c3c` does not. So `@feat(C3SL)` and
`@feat(!C3SL)` select a declaration for one compiler only. Both forms are
valid C3.

## 7. Attributes

Every shader attribute is declared in the support library with `attrdef` and
a `@tag`. Therefore each one is legal in a `.c3i` file, and host code can read
it with `$reflect(...).get_tag(...)`.

C3 requires that the name of a user attribute starts with an uppercase letter.

### Stage attributes (on a function)

| Attribute | Stage | Phase |
|---|---|---|
| `@Vertex`, `@Fragment` | Graphics | 2 |
| `@DepthLess`, with `@Fragment` | Fragment depth never exceeds the input depth (section 8.2) | Supported |
| `@NoContraction` | Separate rounding of floating-point operators in a function (section 10) | Supported |
| `@EarlyFragmentTests`, with `@Fragment` | Fragment: the depth and stencil tests run before the shader (section 8.2) | Done after phase 5 |
| `@Compute`, with `@LocalSize(x, y, z)` | Compute | 1 |
| `@Task`, `@Mesh`, with `@LocalSize` and `@MeshLimits(vertices, primitives)` | Mesh shading | 4 |
| `@RayGeneration`, `@Miss`, `@ClosestHit`, `@AnyHit`, `@Intersection`, `@Callable` | Ray tracing | 4 |

### Interface attributes (on a parameter or a struct member)

| Attribute | Meaning |
|---|---|
| `@Location(n)` | A user input or output at location `n` |
| `@Flat`, `@NoPerspective`, `@Centroid`, `@Sample` | Interpolation. An integer input of a fragment shader must be `@Flat`. |
| `@Push` | The parameter is the push constant block |
| `@Position`, `@PointSize`, `@ClipDistance` | Vertex and mesh outputs. In a fragment input, `@Position` is the fragment coordinate. |
| `@VertexIndex`, `@InstanceIndex`, `@DrawIndex`, `@BaseVertex`, `@BaseInstance` | Vertex inputs, of the type `uint` |
| `@Layer`, `@ViewportIndex` | `uint` outputs of a vertex shader, members of the primitive struct of a mesh shader, and fragment inputs. They select the layer of a layered framebuffer and the viewport. |
| `@ViewIndex` | A `uint` input of the vertex, fragment, and mesh stages: the view of a multiview render pass |
| `@HelperInvocation` | A `bool` fragment input: `true` in a helper invocation, which computes derivatives and writes nothing |
| `@PointCoord` | A `float[<2>]` fragment input: the position in a point primitive |
| `@BaryCoord`, `@BaryCoordNoPersp` | A `float[<3>]` fragment input: the barycentric coordinates of the fragment in its primitive, with or without perspective. They are `BaryCoordKHR` and `BaryCoordNoPerspKHR`, with the `FragmentBarycentricKHR` capability and the `SPV_KHR_fragment_shader_barycentric` extension. The device needs the `fragmentShaderBarycentric` feature of the device extension `VK_KHR_fragment_shader_barycentric` (`vk.xml`). The inputs of each vertex of the primitive (`PerVertexKHR`) are not available. `test/shaders/barycentrics.c3sl` reads both, and `spirv-val` accepts its SPIR-V. |
| `@FrontFacing`, `@SampleIndex`, `@PrimitiveId` | Fragment inputs. `@PrimitiveId` is also a member of the primitive struct of a mesh shader, and an input of the intersection, any hit, and closest hit stages. |
| `@CullPrimitive` | A member of the primitive struct of a mesh shader: `true` drops the primitive (section 8.4) |
| `@PerPrimitive` | A fragment input that receives a member of the primitive struct of a mesh shader (section 8.4) |
| `@FragDepth`, `@SampleMask` | Fragment outputs |
| `@GlobalInvocationId`, `@LocalInvocationId`, `@LocalInvocationIndex`, `@WorkGroupId`, `@NumWorkGroups` | Compute, task, and mesh inputs |
| `@SubgroupSize`, `@SubgroupInvocationId`, `@SubgroupId`, `@NumSubgroups` | Subgroup inputs (section 16.6). `@SubgroupId` and `@NumSubgroups` are for compute, task, and mesh entry points only. |
| `@MeshVertices`, `@MeshTriangles`, `@MeshPrimitives`, `@TaskPayload` | Mesh and task interface |
| `@RayPayload`, `@HitAttribute`, `@CallableData`, `@LaunchId`, `@LaunchSize`, `@WorldRayOrigin`, `@WorldRayDirection`, `@ObjectRayOrigin`, `@ObjectRayDirection`, `@RayTmin`, `@RayTmax`, `@IncomingRayFlags`, `@InstanceCustomIndex`, `@InstanceId`, `@RayGeometryIndex`, `@ObjectToWorld`, `@WorldToObject`, `@HitKind` | Ray tracing interface (section 8.5) |

### Resource and layout attributes

| Attribute | On | Meaning |
|---|---|---|
| `@Binding(set, binding)` | A global variable | A resource at that descriptor set and binding |
| `@Uniform`, `@Storage` | A global variable with `@Binding` | A uniform or a storage buffer binding (section 9.1) |
| `@Dynamic` | A buffer binding | The binding takes a dynamic offset (section 9.1) |
| `@Format("name")` | A storage image with `@Binding` | The image format, as `"rgba8"` (section 9) |
| `@AttachmentIndex(index)` | An input attachment with `@Binding` | The `InputAttachmentIndex` of the attachment (section 9). It is necessary. |
| `@BufferArray` | A buffer binding of an array type | The outer array is an array of buffers, with one descriptor for each element (section 9.1) |
| `@Workgroup` | A global variable | One copy of the variable for each workgroup. Its invocations share it (section 16.2). |
| `@Std430` | A struct | Always check this struct with the `std430` rules |

### Access attributes (on a struct member or a binding)

An access attribute states how an entry point uses the resource or the memory
that a struct member selects. The member holds the index of a resource in a
resource array, or a `GpuPtr`. So its type is an integer, an enum, a
bitstruct, a `GpuPtr`, or an array of them. Another type is an error. A
variable with `@Binding(set, binding)` can also have access attributes: they
apply to each access of the binding. On another module variable, a function,
a parameter, or a local variable, an access attribute is an error. A helper
function needs none: an access in a helper counts at each call, with the
member or the binding that the caller passes, and the check uses the
attributes there.

| Attribute | Mode | Meaning |
|---|---|---|
| `@Sampled` | `sampled` | A read through a texture, a uniform texel buffer, or an input attachment |
| `@StorageRead` | `read` | A read of a storage image, a storage texel buffer, or memory |
| `@StorageWrite` | `write` | A write of a storage image, a storage texel buffer, or memory |
| `@StorageReadWrite` | `read`, `write` | The shader reads the contents and changes them |
| `@Atomic` | `atomic` | An atomic operation |
| `@IndirectAccess` | `indirect` | Run-time data selects the resource, so the compiler cannot find it |

```c3
struct BloomInputs {
    uint source @Sampled;
    uint target @StorageReadWrite;
    uint sampler;
    float scatter;
}
```

The attributes are optional. A member can have more than one, so the modes
form a set: `c3sl::AccessFlags`. Each mode has its own tag key, from
`c3sl.access.sampled` to `c3sl.access.indirect`, with the value `true`. One
key for each mode is necessary, because `c3c` keeps only the last tag of a
key. So a host reads each mode with `$reflect`:

```c3
bool sampled = $reflect(BloomInputs.source).has_tag("c3sl.access.sampled");
```

`c3slc` also infers the accesses of each entry point, so the attributes
are optional. It follows the value of each member through local variables,
helper functions, returns, nested structs, array indexes, conditions, and
chains of GPU pointers. It does not depend on the optimizer, so the result
is the same with `-O0`. The reflection data lists each member that selects
a resource or holds a pointer, with the modes of its accesses (architecture,
section 8). Each element says how sure the compiler is: exact,
conservative, or unresolved. It also says whether the accesses are
conditional, whether a run-time index selects in an array of known length
(bounded), and whether a chain of pointers with run-time indexes reaches the
member (indirect). An access that the compiler cannot follow is never left
out: it marks every resource of its binding as used.

For `sample_compare`, `sample_compare_lod` and `gather_compare`, the compiler
sets `comparison` alongside `sampled` on the texture and the sampler. The flag
survives a mix of ordinary and comparison reads. The declaration remains
`@Sampled` and the host can check the comparison requirement separately.

For this entry point, with `TextureIndex` and `SamplerIndex`
indexes into resource arrays, `source` is `sampled`, `target` is `read` and
`write`, and `sampler` is `sampled`. `scatter` selects nothing, so it is not
in the list.

```c3
fn void blend(ComputePush{BloomInputs} push @Push) @Compute @LocalSize(8, 8, 1) {
    BloomInputs inputs = push.root.load();
    float[<4>] coarse = shader::sample_2d(inputs.source, inputs.sampler, uv);
    float[<4>] fine = shader::load_storage(inputs.target, texel);
    shader::store_storage(inputs.target, texel, fine + (coarse - fine) * inputs.scatter);
}
```

This example is not checked here, because it needs the types and the texture
heap of `gpu.c3l`. `test/unit/test_access.c3` compiles the same code with a
copy of that heap.

When a member or a binding declares a mode, `c3slc` checks each access of
it. An access that needs a mode that is not declared is an error. If
`target` above is `@StorageWrite`, the `load_storage` call is an error:

```
bloom.c3sl:23:5: error: read from a write-only resource
bloom.c3sl:18:56: note: 'BloomInputs.target' is declared @StorageWrite
bloom.c3sl:23:5: note: this operation requires storage read access
```

The error points at the access, or at the call that passes the member to the
function of the access. A member or a binding without a mode is not checked.
A member is checked only when it alone makes the index. When the index can
come from more than one member, for example from a local variable that holds
one member and then another, the check does not know which member an access
takes, so it reports nothing for the members. The reflection data still
lists the access, as conservative, on each of them.
`@IndirectAccess` is not a mode, and a query of the size needs no mode.

With `--strict-access` (`CompileOptions.strict_access` in the run-time
compile), an access of a resource that run-time data selects is an error.
Examples are an index that comes from a built-in input, or an index that
adds a member and a varying value. The compiler cannot list such a
resource, so the host must make every element of the binding ready. The
author accepts this with `@IndirectAccess` on the binding, or on a member
that selects an element of the same binding in the same entry point.

## 8. Entry points

### 8.1 General rules

- A function with a stage attribute is an entry point. Its name is the SPIR-V
  entry point name. The name `main` has no special meaning. The examples use
  the name of the stage, such as `vertex`. That is a convention, not a rule
  (section 8.2). C3 accepts a function named `main` only with no parameters
  or with a `String[]` parameter, so an entry point named `main` has no
  inputs (`c3c` 0.8.6: "Expected a parameter of type 'String[]'").
- Each parameter is one input of the stage:
  - a built-in value, marked with its attribute;
  - a user input with `@Location(n)`, or a struct whose members have
    interface attributes;
  - the push constant block, a struct marked with `@Push`;
  - a stage-specific item such as a payload or an output array.
- The return value is the output of the stage. It is a struct whose members
  have interface attributes, or one value where the stage has a main output:
  a `float[<4>]` from a vertex shader is the position, and from a fragment
  shader it is color target 0.
- `c3slc` checks that each attribute is legal for the stage and that each
  type matches the built-in value.
- An entry point cannot be called from shader code.

`c3slc` applies these rules to the inputs and outputs:

- A struct without an interface attribute gives one input or output for
  each member. Each member needs an interface attribute, and a member cannot
  be a struct.
- A `@Location` value is a 32-bit `int`, `uint`, or `float`, or a vector of
  one. Each location is used one time for the inputs and one time for the
  outputs of an entry point.
- An interpolation attribute is legal on a vertex output and on a fragment
  input only. A built-in value takes none.
- A compute, task, or mesh entry point needs `@LocalSize`, and it returns
  `void`. `@LocalSize` is legal on these entry points only.
- A mesh entry point needs `@MeshLimits`, which is legal on it only. A task
  or mesh entry point has no `@Location` parameters (section 8.4).
- An entry point that is not a fragment shader cannot reach `discard()`,
  `demote()`, `is_helper_invocation()`, `ddx`, `ddy`, or `fwidth`, directly or through a function call. In the same
  way, only a mesh shader can reach `set_mesh_outputs`, and only a task
  shader can reach `emit_mesh_tasks`. The error is at the entry point and
  names the function.
- An interpolation attribute is legal on a member of the vertex struct of a
  mesh shader too. `@PerPrimitive` is legal on a fragment input only.

Each built-in value has one type:

| Built-in value | Type |
|---|---|
| `@Position` | `float[<4>]` |
| `@PointSize`, `@FragDepth` | `float` |
| `@ClipDistance` | an array of `float`, such as `float[1]` |
| `@FrontFacing`, `@CullPrimitive` | `bool` |
| `@SampleMask` | `uint[1]` |
| `@GlobalInvocationId`, `@LocalInvocationId`, `@WorkGroupId`, `@NumWorkGroups` | `uint[<3>]` |
| the other built-in values of this section | `uint` |

The push constant block is written flat: the members of a nested or `inline`
struct become direct members of the block. A `GpuPtr` member is written as an
unsigned 64-bit integer.

### 8.2 Vertex and fragment (phase 2)

The vertex output struct and the fragment input struct can be the same type,
as `Varyings` is in section 2. Then the two stages cannot disagree on a
location.

A fragment shader with several outputs returns a struct. The example has two
fragment entry points in one shader file: one for forward shading, and one
that fills a G-buffer.

```c3
struct GBuffer {
    float[<4>] albedo @Location(0);
    float[<4>] normal @Location(1);
    float      depth  @FragDepth;
}

fn float[<4>] fragment_forward(Push push @Push, Varyings input) @Fragment { ... }
fn GBuffer    fragment_gbuffer(Push push @Push, Varyings input) @Fragment { ... }
```

The two entry points have different names. A module can hold only one
function with a given name, as in C3. So the stage name alone (`fragment`)
works only for a shader file with one entry point of that stage.

`c3slc` writes one SPIR-V file for each of the two entry points:
`<module>.fragment_forward.spv` and `<module>.fragment_gbuffer.spv`. The
generated binding has the constants `FRAGMENT_FORWARD` and `FRAGMENT_GBUFFER`,
each with its `_SPIRV`, `_NEEDS_SCALAR_BLOCK_LAYOUT`, and `_REFLECTION`
forms (architecture, section 8). The host code selects one of them for each
pipeline.

`c3sl::discard()` ends the fragment without output. `c3slc` writes it as
`OpTerminateInvocation`. Vulkan 1.3 lists the feature
`shaderTerminateInvocation` in its feature requirements (`vk.xml` of the
Vulkan SDK 1.4.357.0), so each Vulkan 1.3 device has it. The device does not
need to enable it. `OpTerminateInvocation` is a core instruction of SPIR-V
1.6, the `spirvextensions` table of `vk.xml` allows
`SPV_KHR_terminate_invocation` on each Vulkan 1.3 device, and
`validusage.json` has no rule that asks for the feature. A GPU test of the
main user, `gpu.c3l`, draws with `discard()` on a device that does not
enable the feature. The pixels are correct, and the validation layers
report no error. `ddx(v)`, `ddy(v)`,
and `fwidth(v)` take a `float` or a vector of `float` and give the same type.
They are `OpDPdx`, `OpDPdy`, and `OpFwidth`.

`c3sl::demote()` makes the fragment a helper invocation: it writes no output
and no memory, but it continues, so the derivatives of the fragments around
it stay valid. `discard()` ends the fragment, and a derivative after it in
the same quad is undefined. `demote()` is `OpDemoteToHelperInvocation`, a
core instruction of SPIR-V 1.6, with the `DemoteToHelperInvocation`
capability. The reflection data lists `shader_demote_to_helper_invocation`.
Vulkan 1.3 requires each device to support that feature (`vk.xml`), but the
host enables it. `c3sl::is_helper_invocation()` tells whether the fragment
is a helper invocation now, also after `demote()`. It is
`OpIsHelperInvocationEXT`, with the extension
`SPV_EXT_demote_to_helper_invocation`. A `@HelperInvocation` input has the
value at the start of the entry point.

`@DepthLess` requires a fragment entry point with an `@FragDepth` output.
It adds the SPIR-V execution mode `DepthLess` alongside `DepthReplacing`.
The shader author guarantees that the written value is at most the
fragment's original depth. The attribute leaves the value unchanged.

`@EarlyFragmentTests` gives the fragment entry point the execution mode
`EarlyFragmentTests`. The depth and stencil tests then run before the
shader, so a fragment that fails them does not run, and does not write to a
storage buffer or an image. `test/shaders/fragment_controls.c3sl` uses
`demote()`, `is_helper_invocation()`, and `@EarlyFragmentTests`, and
`spirv-val` accepts its SPIR-V.

Each input and output is its own SPIR-V `Input` or `Output` variable. A
user value has a `Location` decoration and a built-in value a `BuiltIn`
decoration. A struct parameter is built from its member inputs, and a
struct result is stored member by member. `c3slc` also writes these rules.
`spirv-val` accepts the result for Vulkan 1.3
(`test/shaders/quad.c3sl` has the test cases):

- A fragment input `@Position` is the `FragCoord` built-in. `spirv-val`
  rejects `Position` in a fragment shader (VUID-Position-Position-04318).
- An integer input of a fragment shader has the `Flat` decoration. The
  checker requires `@Flat` on a user input; a built-in input such as
  `@SampleIndex` gets it without one.
- A fragment entry point has the execution mode `OriginUpperLeft`, and
  `DepthReplacing` when it writes `@FragDepth`.
- A built-in value adds its capability: `ClipDistance` for `@ClipDistance`,
  `DrawParameters` for `@DrawIndex`, `@BaseVertex`, and `@BaseInstance`,
  `SampleRateShading` for `@SampleIndex` and `@Sample`, `Geometry` for
  `@PrimitiveId` and `@Layer` in a fragment shader, `MultiViewport` for
  `@ViewportIndex` in a fragment shader, `ShaderLayer` and
  `ShaderViewportIndex` for the two outputs of a vertex shader, and
  `MultiView` for `@ViewIndex`. A mesh shader writes `@Layer` and
  `@ViewportIndex` with `MeshShadingEXT` alone; Vulkan requires them in the
  primitive struct there (VUID-Layer-Layer-07039 and
  VUID-ViewportIndex-ViewportIndex-07060). `vk.xml` gives the feature of
  each capability, and `test/shaders/views.c3sl` uses each value. `spirv-val`
  accepts its SPIR-V.

A vertex input with `@Location(n)` is a vertex attribute. A host library
without vertex input state reads vertex data through a `GpuPtr` instead,
with `@VertexIndex`, as the example of section 2 does.

### 8.3 Compute (phase 1)

```c3
fn void compute(AnimatePush push @Push, uint[<3>] id @GlobalInvocationId)
    @Compute @LocalSize(scene::GROUP_SIZE, 1, 1)
```

The arguments of `@LocalSize` are constant expressions. A shared constant
keeps the workgroup size equal on both sides.

The invocations of one workgroup can share memory. Section 16 has the
workgroup variables, the atomic operations, and the barriers. They are in
phase 1 with the compute stage.

### 8.4 Mesh and task (phase 4)

A mesh shader is an entry point with `@Mesh`, `@LocalSize(x, y, z)`, and
`@MeshLimits(vertices, primitives)`. It writes its outputs into slice
parameters. Each kind of output slice has one attribute, and an entry point
has at most one parameter of each kind:

| Attribute | Element type | Length |
|---|---|---|
| `@MeshVertices` | A vertex struct. Each member has `@Location(n)` or one of the built-in values `@Position`, `@PointSize`, and `@ClipDistance`. | The first limit |
| `@MeshTriangles` | The vertex indices of one primitive: `uint[<3>]` for triangles, `uint[<2>]` for lines, or `uint` for points. Without this parameter, the primitives are triangles. | The second limit |
| `@MeshPrimitives` | A primitive struct. Each member has `@Location(n)` or one of the built-in values `@PrimitiveId`, `@CullPrimitive`, `@Layer`, and `@ViewportIndex`. | The second limit |

- `c3sl::set_mesh_outputs(vertex_count, primitive_count)` sets the number of
  vertices and primitives that the workgroup writes. Only a mesh shader can
  reach it.
- A `@Location` member of the vertex struct can have an interpolation
  attribute. A member of the primitive struct takes none, because it has one
  value for the whole primitive.
- A mesh shader can only write its outputs. It cannot read them, also not
  through a pointer, with a compound assignment such as `+=`, or with
  `foreach` without `&`. SPIR-V does not allow the read: `spirv-val` reports
  VUID-StandaloneSpirv-MeshEXT-07107. `c3slc` reports the read at the
  statement that has it. A write to some components of a vector, such as
  `vertices[i].position.xy = p;`, is not a read.
- A fragment input with `@PerPrimitive` receives the member of the primitive
  struct at the same location.

A task shader is an entry point with `@Task` and `@LocalSize(x, y, z)`.
`c3sl::emit_mesh_tasks(x, y, z)` starts `x * y * z` mesh workgroups and ends
the invocation. Only a task shader can reach it.

The task payload is one struct for the whole task workgroup. A task shader
has a `Payload* payload @TaskPayload` parameter: every invocation of the
workgroup gets a local pointer to the same payload. The mesh shader receives
the same struct by value with `Payload payload @TaskPayload`, and it cannot
change it. Section 16.5 has a task shader that counts with a workgroup
variable.

In the example, a task workgroup of 32 invocations writes the indices of 32
meshlets into the payload. Each mesh workgroup draws one meshlet. The
fragment shader reads the meshlet index of its primitive. `c3slc` and `c3c`
accept the example, and `spirv-val` accepts its three SPIR-V files.

```c3
module meshlet_example;
import c3sl;

struct Meshlet {
    uint first_vertex;
    uint vertex_count;
    uint first_index;
    uint triangle_count;
}

struct MeshRoot {
    GpuPtr{Meshlet}    meshlets;
    GpuPtr{float[<4>]} positions;
    GpuPtr{uint}       indices;
}

struct MeshPush {
    GpuPtr{MeshRoot} root;
}

struct MeshletWork {
    uint[32] meshlets;
}

struct MeshletVertex {
    float[<4>] position @Position;
    float[<3>] color    @Location(0);
}

struct MeshletPrimitive {
    uint meshlet @Location(1);
}

fn void task(
    MeshPush     push  @Push,
    uint[<3>]    group @WorkGroupId,
    uint         local @LocalInvocationIndex,
    MeshletWork* work  @TaskPayload) @Task @LocalSize(32, 1, 1)
{
    work.meshlets[local] = group.x * 32 + local;
    c3sl::emit_mesh_tasks(32, 1, 1);
}

fn void mesh(
    MeshPush           push       @Push,
    MeshletWork        work       @TaskPayload,
    uint[<3>]          group      @WorkGroupId,
    uint               local      @LocalInvocationIndex,
    MeshletVertex[]    vertices   @MeshVertices,
    uint[<3>][]        triangles  @MeshTriangles,
    MeshletPrimitive[] primitives @MeshPrimitives) @Mesh @LocalSize(32, 1, 1) @MeshLimits(64, 126)
{
    MeshRoot root = push.root.load();
    uint index = work.meshlets[group.x];
    Meshlet meshlet = root.meshlets[index];
    c3sl::set_mesh_outputs(meshlet.vertex_count, meshlet.triangle_count);
    for (uint i = local; i < meshlet.vertex_count; i += 32)
    {
        float[<4>] position = root.positions[meshlet.first_vertex + i];
        vertices[i].position = position;
        vertices[i].color = position.xyz * 0.5f + 0.5f;
    }
    for (uint i = local; i < meshlet.triangle_count; i += 32)
    {
        uint first = meshlet.first_index + i * 3;
        triangles[i] = { root.indices[first], root.indices[first + 1], root.indices[first + 2] };
        primitives[i].meshlet = index;
    }
}

fn float[<4>] shade(float[<3>] color @Location(0), uint meshlet @Location(1) @Flat @PerPrimitive) @Fragment
{
    return { color.x, color.y, (float)(meshlet % 8) / 8.0f, 1.0f };
}
```

In the SPIR-V, each output slice is one or more `Output` arrays. The
built-in members of the vertex struct, and those of the primitive struct, are
one `Block` struct each, as `gl_MeshPerVertexEXT` is in GLSL. Each
`@Location` member is an array of its own. The payload is a variable in the
`TaskPayloadWorkgroupEXT` storage class.

### 8.5 Ray tracing (phase 4)

The six ray tracing stages are entry points with `@RayGeneration`, `@Miss`,
`@ClosestHit`, `@AnyHit`, `@Intersection`, or `@Callable`. A ray tracing
entry point returns `void`. It takes no `@LocalSize` and has no `@Location`
values. Its parameters are the push block, built-in values, and at most one
data parameter of each kind:

| Attribute | Stages | Parameter |
|---|---|---|
| `@RayPayload` | Miss, closest hit, any hit | `T*`: the payload of the ray that the shader works on. The shader reads and writes it. |
| `@HitAttribute` | Intersection | `T*`: the shader writes the attribute of the hit that it reports. |
| `@HitAttribute` | Any hit, closest hit | `T`: the attribute of the hit. For a triangle, it is the barycentrics, `float[<2>]`. The shader cannot change it. |
| `@CallableData` | Callable | `T*`: the data that `execute_callable` passed. |

`T` is a struct, a vector, or a scalar. The data of the caller and of the
called shader must have the same layout. `c3slc` does not compare them,
because they are in different entry points.

A payload is an ordinary local variable. `trace_ray` takes its address. The
callable data of `execute_callable` is a local variable in the same way. A
miss, closest hit, or callable shader can also pass its own incoming
pointer on.

- The payload argument of `trace_ray` and the data argument of
  `execute_callable` are `&x`, where `x` is a whole local variable that is
  not a parameter or a pointer, or a pointer to a payload or to callable
  data.
- A pointer to a payload is the incoming `@RayPayload` pointer, or a pointer
  parameter that receives `&x` or another pointer to a payload. So a helper
  function with a `Payload*` parameter can pass it to `trace_ray`, and the
  caller passes `&x`. `c3slc` follows the pointer parameters through the
  calls, and `x` becomes the payload. Callable data follows the same rules.
  `test/data/conformance/ray_tracing_bodies.txt` has cases with one and two
  helper functions.
- The target of another local pointer, such as `Payload* q = &x;`, must be a
  payload already. A member, as in `&holder.payload`, or a module variable
  is never a payload.
- A variable or a pointer is a payload or callable data, not both.

| Function | Stages | Effect |
|---|---|---|
| `trace_ray(tlas, flags, cull_mask, origin, t_min, direction, t_max, payload, sbt_offset = 0, sbt_stride = 1, miss_index = 0)` | Ray generation, closest hit, miss | Traces a ray. The hit or miss shaders change the payload. |
| `execute_callable(sbt_index, data)` | Ray generation, closest hit, miss, callable | Runs a callable shader with `data`. |
| `report_hit(t, hit_kind)` | Intersection | Reports a hit at the distance `t`. The result is `true` when the hit is accepted. |
| `ignore_intersection()` | Any hit | Ignores the hit and ends the invocation. |
| `terminate_ray()` | Any hit | Accepts the hit, stops the traversal, and ends the invocation. |

A shader reaches a function through its calls too. So an entry point that
calls a helper with `trace_ray` must be one of the stages of `trace_ray`.

| Built-in value | Type | Stages |
|---|---|---|
| `@LaunchId`, `@LaunchSize` | `uint[<3>]` | All six |
| `@WorldRayOrigin`, `@WorldRayDirection` | `float[<3>]` | Intersection, any hit, closest hit, miss |
| `@RayTmin`, `@RayTmax` | `float` | Intersection, any hit, closest hit, miss |
| `@IncomingRayFlags` | `uint` | Intersection, any hit, closest hit, miss |
| `@ObjectRayOrigin`, `@ObjectRayDirection` | `float[<3>]` | Intersection, any hit, closest hit |
| `@InstanceCustomIndex`, `@InstanceId`, `@RayGeometryIndex`, `@PrimitiveId` | `uint` | Intersection, any hit, closest hit |
| `@ObjectToWorld`, `@WorldToObject` | `Mat4f` | Intersection, any hit, closest hit |
| `@HitKind` | `uint` | Any hit, closest hit |
| `@SubgroupSize`, `@SubgroupInvocationId` | `uint` | All six (section 16.6) |

SPIR-V gives the object-to-world and world-to-object matrices as 4 columns
of 3 floats. c3sl has no type of that shape, so the shader sees a `Mat4f`
whose fourth row is (0, 0, 0, 1). `to_world * (float[<4>]){ p.x, p.y, p.z,
1.0f }` transforms the point `p`. `c3slc` reads the SPIR-V matrix and
builds the `Mat4f` from its columns.

The stage rules of the built-in values and of the functions come from
`spirv-val`: for each value or instruction and each stage, a small module
was assembled and validated with `--target-env vulkan1.3`.

`test/shaders/ray_tracing.c3sl` has an entry point for each stage, and
`test/data/conformance/ray_tracing_bodies.txt` holds the cases that `c3slc`
and `c3c` must agree on.

In the example, a ray generation shader traces one ray for each pixel. The
miss shader writes a sky color, and the closest hit shader writes the
barycentrics of the triangle. `c3slc` and `c3c` accept the example, and
`spirv-val` accepts its SPIR-V.

```c3
module trace_example;
import c3sl;

struct TraceRoot {
    uint               scene;
    float[<3>]         eye;
    GpuPtr{float[<4>]} colors;
}

struct TracePush {
    GpuPtr{TraceRoot} root;
}

struct Payload {
    float[<3>] color;
    float      distance;
}

AccelerationStructure[] scenes @Binding(0, 5);

fn void shoot(TracePush push @Push, uint[<3>] id @LaunchId, uint[<3>] size @LaunchSize) @RayGeneration {
    TraceRoot root = push.root.load();
    float[<2>] uv = ((float[<2>])id.xy + 0.5f) / (float[<2>])size.xy * 2.0f - 1.0f;
    float[<3>] direction = { uv.x, uv.y, 1.0f };
    Payload payload;
    c3sl::trace_ray(
        tlas:      scenes[root.scene],
        flags:     RayFlags.OPAQUE,
        cull_mask: 0xff,
        origin:    root.eye,
        t_min:     0.001f,
        direction: direction.normalize(),
        t_max:     1000.0f,
        payload:   &payload,
    );
    root.colors[id.y * size.x + id.x] = { payload.color.r, payload.color.g, payload.color.b, payload.distance };
}

fn void sky(Payload* payload @RayPayload, float[<3>] direction @WorldRayDirection) @Miss {
    payload.color = { 0.1f, 0.2f, 0.4f + 0.2f * direction.y };
    payload.distance = -1.0f;
}

fn void shade(Payload* payload @RayPayload, float[<2>] barycentrics @HitAttribute, float t @RayTmax) @ClosestHit {
    payload.color = { 1.0f - barycentrics.x - barycentrics.y, barycentrics.x, barycentrics.y };
    payload.distance = t;
}
```

Each stage is the `...KHR` execution model of the same name. `c3slc` adds
the `RayTracingKHR` capability and the `SPV_KHR_ray_tracing` extension. A
payload local is a module `OpVariable` in the `RayPayloadKHR` storage class,
and callable data is one in `CallableDataKHR`. The data parameters are
module variables in `IncomingRayPayloadKHR`, `HitAttributeKHR`, and
`IncomingCallableDataKHR`. Each is in the interface of `OpEntryPoint`, and
none has a `Location`. `trace_ray` is `OpTraceRayKHR`, which takes the
binding table values before the ray. `ignore_intersection` and
`terminate_ray` are the block terminators `OpIgnoreIntersectionKHR` and
`OpTerminateRayKHR`.

A ray query (section 8.6) also traces a ray, and it works in any stage.

### 8.6 Ray queries (phase 4)

A ray query traces one ray through an acceleration structure, in any stage.
It is a local variable of the type `RayQuery`. `init` starts the query. Each
call of `proceed` moves the query to the next candidate intersection, and it
returns `false` when the traversal is complete. Then the committed
intersection holds the result.

- A `RayQuery` is the type of a local variable, or the target of a local
  pointer. A function that works on a ray query has a `RayQuery*` parameter.
- A ray query cannot be a member, an element of an array, a module variable,
  a parameter that is not a pointer, a result, or data in GPU memory.
- An expression of the type `RayQuery` can only call one of its methods or be
  the operand of `&`. So a ray query cannot be copied or assigned.
- `RayQuery query;` has no initializer. Call `init` before the other
  methods.

| Method | Result |
|---|---|
| `init(tlas, flags, cull_mask, origin, t_min, direction, t_max)` | Starts the query. `tlas` is an `AccelerationStructure` and `flags` a `RayFlags` value. |
| `proceed()` | `bool`: `true` while a candidate intersection is ready |
| `terminate()` | Ends the traversal |
| `generate_intersection(t)` | Commits a hit at the distance `t` for an AABB candidate |
| `confirm_intersection()` | Commits the triangle candidate |
| `flags()`, `t_min()`, `world_ray_origin()`, `world_ray_direction()` | The values that `init` received |
| `candidate_aabb_opaque()` | `bool`: the AABB candidate is opaque |
| `candidate_type()` | `RayQueryCandidate`: `TRIANGLE` or `AABB` |
| `committed_type()` | `RayQueryCommitted`: `NONE`, `TRIANGLE`, or `GENERATED` |
| `candidate_x()`, `committed_x()` | The value `x` of the candidate or the committed intersection: `t`, `instance_custom_index`, `instance_id`, `instance_sbt_offset`, `geometry_index`, and `primitive_index` (`float` and `uint`), `barycentrics` (`float[<2>]`), `front_face` (`bool`), `object_ray_origin` and `object_ray_direction` (`float[<3>]`), and `object_to_world` and `world_to_object` (`Mat4f`, as in section 8.5) |

The `SPV_KHR_ray_query` specification gives the rules of each method, for
example which candidate a method can read. `c3slc` does not check these
rules.

In the example, each invocation looks for a triangle between a point and a
light. `start` takes the ray query by pointer. `c3slc` and `c3c` accept the
example, and `spirv-val` accepts its SPIR-V.

```c3
module shadow_example;
import c3sl;

struct ShadowRoot {
    uint               scene;
    float[<3>]         light;
    GpuPtr{float[<3>]} points;
    GpuPtr{float}      shadow;
}

struct ShadowPush {
    GpuPtr{ShadowRoot} root;
}

AccelerationStructure[] scenes @Binding(0, 5);

fn void start(RayQuery* query, uint scene, float[<3>] from, float[<3>] to) {
    float[<3>] path = to - from;
    query.init(
        tlas:      scenes[scene],
        flags:     RayFlags.TERMINATE_ON_FIRST_HIT,
        cull_mask: 0xff,
        origin:    from,
        t_min:     0.001f,
        direction: path,
        t_max:     1.0f,
    );
}

fn void shade(ShadowPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    ShadowRoot root = push.root.load();
    float[<3>] point = root.points[id.x];
    RayQuery query;
    start(&query, root.scene, point, root.light);
    while (query.proceed()) {
        if (query.candidate_type() == RayQueryCandidate.TRIANGLE) query.confirm_intersection();
    }
    root.shadow[id.x] = query.committed_type() == RayQueryCommitted.NONE ? 1.0f : 0.0f;
}
```

Each method is one instruction of `SPV_KHR_ray_query`. A `candidate_` method
passes `RayQueryCandidateIntersectionKHR` and a `committed_` method
`RayQueryCommittedIntersectionKHR` to the instruction. The ray query is a
`Function` variable of the type `OpTypeRayQueryKHR`, and a `RayQuery*`
parameter is a `Function` pointer to it. `c3slc` adds the `RayQueryKHR`
capability and the extension.

## 9. Resources

A resource is a global variable with `@Binding(set, binding)`:

```c3
Texture2d{float}   font  @Binding(0, 0);
Sampler            point @Binding(0, 1);
Texture2d{float}[] heap  @Binding(1, 0);   // an array with no fixed length
```

Built-in methods read and write resources:

| Method | Use |
|---|---|
| `texture.sample(sampler, uv)` | Sample with automatic level of detail. Fragment stage only. |
| `texture.sample_lod(sampler, uv, lod)` | Sample at an explicit level. Any stage. |
| `texture.sample_compare(sampler, uv, reference)` | Depth comparison with automatic level of detail. Fragment stage only, and a texture of `float` only. |
| `texture.sample_compare_lod(sampler, uv, reference, lod)` | Depth comparison at an explicit level. Any stage, a 2D texture of `float` only. |
| `texture.fetch(coord, lod)`, `texture.size(lod)` | Read one texel; query the size |
| `texture.sample_grad(sampler, uv, ddx, ddy)` | Sample with explicit derivatives. Any stage. Not on `Texture2dMs`. |
| `texture.sample_bias(sampler, uv, bias)` | Sample with automatic level of detail plus a bias. Fragment stage only. |
| `texture.sample_offset(sampler, uv, offset)`, `texture.sample_lod_offset(sampler, uv, lod, offset)` | Sample with a constant texel offset. `sample_offset` is for the fragment stage only. `Texture2d`, `Texture3d`, and `Texture2dArray` only. |
| `texture.gather(sampler, uv, component)`, `texture.gather_offset(sampler, uv, component, offset)` | Read one component of the four texels that bilinear filtering uses. `component` is a constant from 0 to 3. Any stage. Not on `Texture3d` and `Texture2dMs`; `gather_offset` only on `Texture2d` and `Texture2dArray`. |
| `texture.gather_compare(sampler, uv, reference)` | The depth comparison of the four texels, for a texture of `float`. Any stage. |
| `texture.levels()`, `texture.samples()` | The number of mip levels, and the number of samples of a `Texture2dMs` |
| `texture.query_lod(sampler, uv)` | A `float[<2>]` about the sample that `sample` would take: the mip level in `x`, and the level of detail relative to the base level in `y`. On a texture with layers, `uv` has no layer. Fragment stage only. Not on `Texture2dMs`. |
| `image.load(coord)`, `image.store(coord, value)` | Storage image access |
| `buffer.fetch(index)`, `buffer.size()` | Read one texel of a `TextureBuffer`; the number of texels |
| `buffer.load(index)`, `buffer.store(index, value)`, `buffer.size()` | Storage texel buffer access on an `ImageBuffer`. It also has the atomic methods of an image (section 17.2), and `@Format`. |
| `attachment.load()`, `attachment.load(sample_index)` | Read an input attachment at the position of the fragment; `InputAttachmentMs` takes the sample. Fragment stage only. |

When the index of a resource array is not a constant, `c3slc` marks the access
as non-uniform. The shader author does not write a qualifier for this. A
non-uniform access needs an optional device feature, such as
`shaderSampledImageArrayNonUniformIndexing`, which some devices do not have.

`c3sl::uniform(i)` gives the integer `i` and marks it as *dynamically
uniform*: the same for each invocation of the draw command, or of the
workgroup of a compute dispatch. An index into an array of resources or of
buffers is not non-uniform when it comes only from such calls and from
constants: through operators, conversions, vector parts, `c3sl` math
functions, and local variables that one store sets. Such an index needs
only the `DynamicIndexing` capability and its feature. For example,
`albedo[c3sl::uniform(push.layer) + 1]` is uniform, and so is
`materials[material % 4]` after `uint material = c3sl::uniform(push.material);`.
A local variable that the shader sets two times, or that it passes by
pointer, is non-uniform, also when each value comes from `c3sl::uniform`.
Check the features in the generated binding to see the result. Vulkan requires the descriptor of an access without the
`NonUniformIndexing` capability to be dynamically uniform within the
invocation group or subgroup
(VUID-RuntimeSpirv-UniformBufferArrayNonUniformIndexing-10134 to
VUID-RuntimeSpirv-StorageImageArrayNonUniformIndexing-10137). So a value that
differs between invocations gives undefined results; `c3slc` does not check
the promise. A value from the push constants or a uniform buffer is the same
for each invocation of a draw. `test/shaders/uniform_indexes.c3sl` uses each
kind of array, and `spirv-val` accepts its SPIR-V.

`c3slc` applies these rules to resources:

- The type of a resource variable is a resource type, an array of them, or
  an array with no fixed length (`Texture2d{float}[]`). The texel type is
  `float`, `int`, or `uint`. A resource variable has no initializer and is
  not `tlocal`. Two variables can have the same binding, as
  `texture_heap` and `utexture_heap` have below.
- A resource can only call one of its methods or be the sampler argument of
  one. It cannot be a local variable, a parameter, a return value, a struct
  member, or data in GPU memory. A function that needs a texture takes its
  index, as `sample_2d` below does.
- An entry point that is not a fragment shader cannot reach `sample`,
  `sample_compare`, `sample_bias`, `sample_offset`, or `query_lod`, directly
  or through a call (section 8.1). These take the level of detail from the
  derivatives.

`c3slc` writes a resource as a `UniformConstant` variable with the
`DescriptorSet` and `Binding` decorations. These forms come from the output
of `glslc` for the same GLSL code, and `spirv-val` accepts them for Vulkan
1.3 (`test/shaders/textures.c3sl` has the test cases):

- A texture is an `OpTypeImage` with `Sampled` 1, a storage image one with
  `Sampled` 2. A texture has the format `Unknown`, and so has a storage
  image without `@Format`. A load or a store on such an image adds
  `StorageImageReadWithoutFormat` or `StorageImageWriteWithoutFormat`. A
  GLSL shader needs the same features for an image without a format
  (`GL_EXT_shader_image_load_formatted`).
- **`@Format("name")`** on a storage image, or an array of them, gives the
  image a format, with the name of a GLSL layout qualifier, as in
  `@Format("rgba8")` or `@Format("r32ui")`. The 64-bit formats are not
  available. The format must have the numeric type of the texel type: a
  `float` image takes a float, unorm, or snorm format, an `int` image an
  `i` format, and a `uint` image a `ui` format
  (VUID-StandaloneSpirv-Image-04965). A load or a store then needs no
  "without format" capability. So the image view needs no
  `STORAGE_READ_WITHOUT_FORMAT` or `STORAGE_WRITE_WITHOUT_FORMAT` format
  feature (VUID-vkCmdDispatch-OpTypeImage-07027 and -07028), which many
  devices do not have for some formats. A format beyond the four-component
  formats and `r32f`, `r32i`, and `r32ui` adds the
  `StorageImageExtendedFormats` capability, which each Vulkan device has
  (`vk.xml`). `@Format` on a texture, on a buffer, or with a name that is
  not a format, is an error. `test/shaders/image_formats.c3sl` uses several
  formats, and `spirv-val` accepts its SPIR-V.
- An array with no fixed length is an `OpTypeRuntimeArray`, with the
  `RuntimeDescriptorArray` capability.
- A texel buffer is an `OpTypeImage` with the `Dim` `Buffer`: `Sampled` 1
  for a `TextureBuffer`, with the `SampledBuffer` capability, and
  `Sampled` 2 for an `ImageBuffer`, with the `ImageBuffer` capability.
  Each Vulkan 1.0 device has both capabilities (`vk.xml`). Its descriptor
  type is `VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER` (4) or
  `VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER` (5). `fetch` is
  `OpImageFetch` without a `Lod` operand, which the `Buffer` dim does not
  allow, and `size` is `OpImageQuerySize`. An index into an array of texel
  buffers that is not a constant needs the texel buffer features, such as
  `shaderUniformTexelBufferArrayDynamicIndexing`, not the image features.
  `test/shaders/texel_buffers.c3sl` uses each method, and `spirv-val`
  accepts its SPIR-V.
- An input attachment is an `OpTypeImage` with the `Dim` `SubpassData`,
  `Sampled` 2, and the format `Unknown`, with the `InputAttachment`
  capability, which each Vulkan 1.0 device has (`vk.xml`).
  `InputAttachmentMs` has `MS` 1. The variable has the decoration
  `InputAttachmentIndex` from `@AttachmentIndex(index)`: a draw that reads
  an input attachment needs it (VUID-vkCmdDraw-OpTypeImage-07468). So
  `@AttachmentIndex` is necessary on an input attachment and an error on
  each other variable. `load` is `OpImageRead` at the coordinate (0, 0),
  relative to the fragment, with the `Sample` operand on an
  `InputAttachmentMs`. It needs no "without format" capability. Its
  descriptor type is `VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT` (10). A render
  pass that `vkCmdBeginRendering` begins can read an input attachment only
  with the `dynamicRenderingLocalRead` feature; the shader is the same.
  `test/shaders/input_attachments.c3sl` uses each method, and `spirv-val`
  accepts its SPIR-V.
- A texture or an image with layers is an `OpTypeImage` with `Arrayed` 1.
  `Texture2dArray` and `Image2dArray` take a coordinate of three
  components, and `TextureCubeArray` a direction and a layer in four
  components. `TextureCubeArray` adds the `SampledCubeArray` capability,
  which needs the `imageCubeArray` feature (`vk.xml`).
  `TextureCubeArray` has no `fetch` and no `sample_compare_lod`, as
  `TextureCube` has none. `test/shaders/layers.c3sl` uses each method, and
  `spirv-val` accepts its SPIR-V.
- `sample_compare` and `sample_compare_lod` make the sampled image from the
  `Depth` 1 form of the image type, as `glslang` does. They are
  `OpImageSampleDrefImplicitLod` and `OpImageSampleDrefExplicitLod` with
  the `Lod` operand. `spirv-val` accepts both in
  `test/shaders/textures.c3sl`.
- A non-uniform access decorates the `OpAccessChain`, the loaded resource,
  and the `OpSampledImage` with `NonUniform`. It adds `ShaderNonUniform`,
  `SampledImageArrayDynamicIndexing`, and
  `SampledImageArrayNonUniformIndexing`, or the two `StorageImageArray`
  capabilities for a storage image. Vulkan requires the `DynamicIndexing`
  capability for each index that is not a constant
  (VUID-StandaloneSpirv-SampledImageArrayDynamicIndexing-10128 and
  VUID-StandaloneSpirv-StorageImageArrayDynamicIndexing-10130). An index
  marked with `c3sl::uniform` adds only that capability.
- `size` is `OpImageQuerySizeLod`, or `OpImageQuerySize` for a multisampled
  texture and a storage image, with the `ImageQuery` capability. `levels`
  and `samples` are `OpImageQueryLevels` and `OpImageQuerySamples`, and
  `query_lod` is `OpImageQueryLod`, with the same capability.
- `sample_grad` is `OpImageSampleExplicitLod` with the `Grad` operand, and
  `sample_bias` is `OpImageSampleImplicitLod` with the `Bias` operand.
- An offset of `sample_offset` and `sample_lod_offset` is the `ConstOffset`
  operand, so it must be a constant: Vulkan allows the `Offset` operand on
  a sampling instruction only with the `maintenance8` feature
  (VUID-RuntimeSpirv-Offset-10213). The value must be in the range from
  `minTexelOffset` to `maxTexelOffset` of the device
  (VUID-RuntimeSpirv-OpImageSample-06435 and -06436).
- `gather` and `gather_offset` are `OpImageGather`, and `gather_compare` is
  `OpImageDrefGather`. The component must be a constant
  (VUID-StandaloneSpirv-OpImageGather-04664). `gather_offset` takes any
  offset: a constant is `ConstOffset`, and another value is `Offset`. Both
  need the `ImageGatherExtended` capability, which lists
  `shader_image_gather_extended`. The offset is in the range from
  `minTexelGatherOffset` to `maxTexelGatherOffset`
  (VUID-RuntimeSpirv-OpImage-06376 and -06377).
- `test/shaders/texture_methods.c3sl` uses each method, and `spirv-val`
  accepts its SPIR-V. `fetch` on
  a multisampled texture uses the `Sample` image operand.

A host library can ship its conventions as a c3sl module: the resource
arrays of its descriptor heap, and functions that take an index into them.
`c3slc` knows nothing of such a module. It is ordinary c3sl code:

```c3
// heap.c3sl, shipped by a host library
module demo::heap;
import c3sl;

Texture2d{float}[] texture_heap  @Binding(0, 0);
Texture2d{uint}[]  utexture_heap @Binding(0, 0);   // an integer view of binding 0
Sampler[]          sampler_heap  @Binding(0, 1);
Image2d{float}[]   storage_heap  @Binding(0, 2);

fn float[<4>] sample_2d(uint texture, uint sampler, float[<2>] uv)
{
    return texture_heap[texture].sample_lod(sampler_heap[sampler], uv, 0.0f);
}

fn uint[<4>] fetch_uint(uint texture, int[<2>] coord)
{
    return utexture_heap[texture].fetch(coord, 0);
}

fn void store_storage(uint texture, int[<2>] coord, float[<4>] value)
{
    storage_heap[texture].store(coord, value);
}
```

`sample_2d` samples at level 0, so any stage can call it. The main user,
`gpu.c3l`, ships such a module, `gpu::shader`. Its documentation describes
the module.

`c3slc` removes every global variable and function that an entry point does
not reach. A compute shader that imports such a module and never samples a
texture does not declare the texture bindings.

### 9.1 Buffer bindings

A *buffer binding* is a module variable with `@Binding(set, binding)` and
`@Uniform` or `@Storage`. The shader reads the buffer through the
descriptor at that set and binding, not through a GPU address. A shader that
reaches its data only through buffer bindings needs neither the
`bufferDeviceAddress` feature nor `shaderInt64`. So it suits a host library
that does not use buffer device addresses. The two forms can be in one
shader: a `GpuPtr` and a buffer binding read the same GPU memory.

This is the start of `test/shaders/buffers.c3sl`. The shared file
`test/shaders/frame.c3i` declares `Frame`, `Sprite`, and `Totals`, and
`scripts/check_shaders.py` checks both files with `c3c`:

```c3
module shader_test::buffers;
import std::atomic, c3sl, shader_test::frame;

Frame    frame   @Binding(0, 0) @Uniform;
Sprite[] sprites @Binding(0, 1) @Storage;
Totals   totals  @Binding(0, 2) @Storage;

fn void count(uint* counter) {
    atomic::fetch_add(counter, 1u);
}

fn void update(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(frame::GROUP_SIZE, 1, 1) {
    uint index = id.x;
    if (index >= frame.particle_count || index >= sprites.len) return;
    Sprite sprite = sprites[index];
    sprite.position += sprite.velocity * frame.delta_time;
    sprite.age += frame.delta_time;
    sprites[index] = sprite;
    if (sprite.age > 4.0f) {
        count(&totals.expired);
    } else {
        count(&totals.alive);
    }
}
```

| Declaration | Descriptor type | The shader can |
|---|---|---|
| `Type name @Binding(set, binding) @Uniform;` | `VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER` | Read |
| `Type name @Binding(set, binding) @Storage;` | `VK_DESCRIPTOR_TYPE_STORAGE_BUFFER` | Read, write, use atomic operations, and take local pointers |
| `Type[] name @Binding(set, binding) @Storage;` | `VK_DESCRIPTOR_TYPE_STORAGE_BUFFER` | The same for each element, and read the length with `.len` |

`c3slc` applies these rules to buffer bindings:

- **The type is data.** It is any type that can be in GPU memory (section
  4.1): a number, a vector, a matrix, an array, or a struct. A `bool` is an
  error, as in a `GpuPtr`. A struct can have `GpuPtr` members.
- **A buffer has a binding and nothing else.** A buffer without
  `@Binding(set, binding)` is an error. A buffer has no initializer, and it is
  not `tlocal`.
- **A uniform buffer is read-only.** An assignment to a part of it, an atomic
  operation on it, and `&` on it are errors. `c3c` accepts them, because for
  C3 the variable is an ordinary global variable.
- **A whole buffer is one value.** `Frame copy = frame;` reads the whole
  buffer, and `totals = copy;` writes the whole buffer. A read or a write of
  one member or one element accesses only that part, as for a `GpuPtr`
  (section 4.4).
- **An array without a length** is written as a slice, `Type[]`. Only a
  storage buffer can hold one. The shader can index it, as in
  `sprites[index]`, and read its length with `.len`. Another use, such as
  `foreach` or a copy of the whole array, is an error. `.len` is the SPIR-V
  instruction `OpArrayLength`. In c3sl `.len` is a `uint`. In C3 it is a
  `usz`, so `uint n = sprites.len;` is an error for `c3c`: write
  `(uint)sprites.len`. A comparison, as in `index >= sprites.len`, is valid
  in both.
- **A storage buffer takes atomic operations and local pointers.** Its parts
  are targets of the atomic operations of section 16.3 and of local pointers
  (section 4.5), as `count(&totals.alive)` shows.
- **The host aligns the range that it binds.** Vulkan requires that the
  offset of a uniform buffer range is a multiple of
  `minUniformBufferOffsetAlignment`, and the offset of a storage buffer range
  a multiple of `minStorageBufferOffsetAlignment`
  (VUID-VkWriteDescriptorSet-descriptorType-00327 and -00328).

**Dynamic offsets.** With `@Dynamic`, the host gives the offset of the buffer
range when it binds the descriptor set, so one descriptor can select another
record for each draw or dispatch:

```c3
Frame frame @Binding(0, 0) @Uniform @Dynamic;
```

The reflection data then gives the descriptor type
`VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC` (8) or
`VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC` (9). The shader code does not
change: the Vulkan specification maps both descriptor types of a uniform
buffer, and both of a storage buffer, to the same SPIR-V (the tables "Shader
Resource and Descriptor Type Correspondence" and "Shader Resource and Storage
Class Correspondence"). `@Dynamic` on a variable that is not a buffer binding
is an error. `c3c` accepts it, because for C3 it is only an attribute.
`test/data/conformance/buffer_bodies.txt` checks these declarations with
both compilers. Vulkan has these rules for the host:

- `vkCmdBindDescriptorSets` takes the offsets in the order of the set, then
  of the binding number (Vulkan specification, "Descriptor Set Binding").
  The `bindings` of the reflection data have the same order.
- Each offset is a multiple of `minUniformBufferOffsetAlignment` or
  `minStorageBufferOffsetAlignment` (VUID-vkCmdBindDescriptorSets-pDynamicOffsets-01971
  and -01972).
- A dynamic buffer cannot be in a push descriptor set, in a descriptor
  buffer, or in a set layout with an update-after-bind binding
  (VUID-VkDescriptorSetLayoutCreateInfo-flags-00280, -flags-08000, and
  -descriptorType-03001).

**Arrays of buffers.** With `@BufferArray`, the outer array of the type is an
array of buffers, with one descriptor for each element. Without the
attribute, the same type is one buffer that holds an array. These are the
declarations of `test/shaders/buffer_arrays.c3sl`, which
`scripts/check_shaders.py` checks with `c3c`:

```c3
Frame[2]   frames  @Binding(0, 0) @Uniform @BufferArray;
Sprite[][] batches @Binding(0, 1) @Storage @BufferArray;
Totals[4]  totals  @Binding(0, 2) @Storage @BufferArray @Dynamic;
```

| Declaration | Descriptors | The reflection data |
|---|---|---|
| `Frame[2] frames ... @Uniform @BufferArray;` | Two uniform buffers of `Frame` | `count` 2 |
| `Sprite[][] batches ... @Storage @BufferArray;` | Storage buffers without a fixed count. Each holds an array of `Sprite` without a length. | `count` 0, and `features.runtime_descriptor_array` |
| `Totals[4] totals ... @Storage @BufferArray @Dynamic;` | Four storage buffers, each with a dynamic offset | `count` 4, `descriptor_type` 9 |

`c3slc` applies these rules to an array of buffers:

- **The shader indexes it.** `frames[i]` is one buffer, with the rules above:
  `frames[i].tint` reads a member, `Frame f = frames[1];` reads a whole
  buffer, and `batches[i].len` is the length of the array in buffer `i`.
  Another use of the whole array, such as a copy or `foreach`, is an error.
- **`.len` is the number of buffers.** It is a constant. An array of buffers
  without a length has no `.len`, because SPIR-V cannot read the descriptor
  count. The host must pass the count, for example in a uniform buffer.
- **An index that is not a constant is non-uniform**, as for resources
  (section 9), unless `c3sl::uniform` marks it. A marked index adds only
  the `DynamicIndexing` capability. `c3slc` decorates the `OpAccessChain` with `NonUniform`, and
  adds the capabilities `ShaderNonUniform`,
  `UniformBufferArrayDynamicIndexing` and
  `UniformBufferArrayNonUniformIndexing`, or the two `StorageBufferArray`
  capabilities. Vulkan requires the `DynamicIndexing` capability for each
  such index (VUID-StandaloneSpirv-UniformBufferArrayDynamicIndexing-10127
  and VUID-StandaloneSpirv-StorageBufferArrayDynamicIndexing-10129). A
  constant index needs neither.
- **The SPIR-V** is an `OpTypeArray`, or an `OpTypeRuntimeArray` with the
  `RuntimeDescriptorArray` capability, of the `Block` struct of one buffer.
  `spirv-val` accepts each form for Vulkan 1.3.
- **With `@Dynamic`**, each buffer has its own offset. `vkCmdBindDescriptorSets`
  takes them in the order of the array element (Vulkan specification,
  "Descriptor Set Binding").

**Layout.** The buffer has the C3 layout of its type, as GPU memory has
(section 5). A storage buffer has the rules of GPU memory: an array without a
length is indexed, so its element is checked as the element of `ptr[i]`.
Vulkan has stricter rules for a uniform buffer. `c3slc` checks the type of a
uniform buffer at three levels:

| The type passes | The device needs | Reflection data |
|---|---|---|
| The std140 rules: also a struct, an array, and a matrix at a multiple of 16 bytes, and an array element and a matrix column that take a multiple of 16 bytes | Nothing | Nothing |
| The std430 rules of section 5.2, but not the std140 rules | `uniformBufferStandardLayout` | `features.uniform_buffer_standard_layout` |
| Neither | `scalarBlockLayout` | `needs_scalar_block_layout` |

Vulkan 1.2 requires that each device supports `uniformBufferStandardLayout`
(the `VK_VERSION_1_2` block of `vk.xml`), but a host must still enable it. So
the `std430` profile accepts a uniform buffer that needs it, and it rejects a
uniform buffer that needs `scalarBlockLayout`. All three levels follow the
relaxed block layout of Vulkan 1.1: a vector can be at a multiple of its
component size when it does not cross a 16-byte boundary.
`scripts/check_layouts.py` compiles 18 struct layouts in a uniform buffer and
in a storage buffer. For each one it runs `spirv-val --target-env vulkan1.3`
without a layout option, with `--uniform-buffer-standard-layout`, and with
`--scalar-block-layout`. The feature that `spirv-val` needs is the feature in
the reflection data for all 36 cases.

**SPIR-V.** The type of the buffer is the one member, at offset 0, of a
struct with the `Block` decoration. So a shared struct does not get `Block`,
and a `GpuPtr` can also point to it. The variable is in the `Uniform` or
`StorageBuffer` storage class, with the `DescriptorSet` and `Binding`
decorations. A part of the buffer is loaded and stored in the C3 layout, as
GPU memory is (architecture, section 5). `spirv-val` accepts the SPIR-V of
`test/shaders/buffers.c3sl` for Vulkan 1.3 without a layout option.

**Writes in the vertex and fragment stages.** Vulkan requires that each
storage buffer and each storage image of a fragment shader has the
`NonWritable` decoration when the device does not enable
`fragmentStoresAndAtomics`, and the same for a vertex shader and
`vertexPipelineStoresAndAtomics` (VUID-RuntimeSpirv-NonWritable-06340 and
-06341). So `c3slc` decorates a storage buffer with `NonWritable` in each
entry point that does not write it or change it with an atomic operation.
It does the same for an image (section 9) that the entry point does not
change with `store` or an atomic method. When a vertex or a fragment entry
point changes a storage buffer or an image, the reflection data lists the
feature (section 14).

**No device address without a `GpuPtr`.** The capability
`PhysicalStorageBufferAddresses` needs the `bufferDeviceAddress` feature
(`vk.xml`). `c3slc` declares it, and uses the `PhysicalStorageBuffer64`
addressing model, only in an entry point that reads or writes through a
`GpuPtr`. Every other entry point uses the `Logical` addressing model. A
`GpuPtr` that the shader only copies, as a member of the push block or of a
buffer, needs nothing. The reflection data lists the feature as
`features.buffer_device_address` (section 14).

## 10. Functions

- A function is `fn ReturnType name(parameters)`, with a block body or the
  short form `=> expression;`.
- Parameters are passed by value. Use a local pointer parameter for an output.
- Recursion is not allowed, direct or indirect. `c3slc` reports the cycle.
- Function pointers are not available.
- Default arguments and named arguments work as in C3. As in C3, named
  arguments must be in the order of the parameters.
- **Methods** (done in phase 3): `fn float Light.luminance(self)` and
  `fn void Light.fade(&self, float amount)`. As in C3, the first parameter
  has the type of the owner or a pointer to it, and it can have any name. A
  call is static: `light.luminance()`, or `Light.luminance(light)` through
  the type name. A call through a value passes the address of the value when
  the first parameter is a pointer. It passes the value that a pointer points
  to when the first parameter is not a pointer. The value can be a variable,
  an element, a member, a local pointer, or a temporary value such as the
  result of a call. A method with `&self` can change an element in GPU memory
  in place: `lights[i].fade(0.5f)`. In the IR and in SPIR-V, the name of a
  method is `Owner.name`. `test/shaders/methods.c3sl` uses each form, and
  `test/data/conformance/method_bodies.txt` holds the cases that `c3slc` and
  `c3c` must agree on.
- **Generics** (functions done in phase 3):
  `fn Type lerp3(Type a, Type b, float t) <Type>`. As in C3, a call names the
  arguments: `lerp3{float[<3>]}(a, b, 0.5f)`. The arguments are types; a
  constant argument such as `<Type, N>` comes later. As in C3, the generic
  functions of a module that have the same generic parameters are
  instantiated together. So `c3slc` checks each of them for each list of
  arguments, and compiles only the instances that a shader calls. Each
  instance is one SPIR-V function, named `lerp3{float[<3>]}`. A generic
  method comes later. Generic structs and aliases are in phase 1, because
  `GpuPtr` and the push structs need them. `test/shaders/generics.c3sl` uses
  each form, and `test/data/conformance/generic_bodies.txt` holds the cases
  that `c3slc` and `c3c` must agree on.
- **Macros** are not in the first versions.
- **Contracts** (`<* @require ... *>`) are parsed. They are not checked at run
  time, because a shader cannot stop with an error.
- `@inline` and `@noinline` become hints in SPIR-V.

**Separate rounding.** `@NoContraction` on a function marks the SPIR-V
results of its floating-point `+`, `-`, `*`, `/` and `%` binary operators
with `NoContraction`. Use it when an intermediate rounding is part of an
algorithm, such as a compensated product. The rule follows these operations
through inlining. Each called function has its own rule. An explicit
`math::fma` keeps its own instruction. This attribute does not change
integer arithmetic or request a particular floating-point rounding mode.

**Shared functions.** A function that both sides use is written in an
ordinary `.c3` file, because a `.c3i` file cannot have a body. The command
line of `c3slc` names the file next to the shader files, as in
`c3slc -I lib/c3sl.c3l shader.c3sl random.c3`. A search directory does not
give `c3slc` a `.c3` file, because a library keeps its host code in `.c3`
files of the same modules. `c3slc` writes no SPIR-V file and no binding for a
`.c3` file.

`c3slc` checks and compiles only the functions of a `.c3` file that a shader
calls, directly or not. Their bodies must stay inside the subset in this
document. The other functions are host code and can use any C3 feature: a
body that c3sl cannot parse, such as one with `try`, is an error only when a
shader calls the function. A shared function can use a `tlocal` variable
(section 16.1) and the `std::math` subset (section 13).
`test/shaders/random.c3` is an example, and `test/shaders/shared_random.c3sl`
calls it.

## 11. Statements and expressions

| Construct | Status |
|---|---|
| Local variable declaration, zero by default or uninitialized with `@noinit` | Phase 1 |
| `if`, `else`, `for`, `while`, `do while`, `return`, `break`, `continue` | Phase 1 |
| `switch` with the C3 rule that a case does not fall through; a plain `nextcase` as the last statement of a case | Done in phase 3 |
| `foreach` and `foreach_r` over a fixed array or a vector | Done in phase 3 |
| `defer` | Done in phase 3 |
| `foreach` with `&` over the output slice of a mesh shader (section 8.4) | Done in phase 4 |
| Labels on `while`, `do while`, `for`, `foreach`, and `switch`; `break` and `continue` with a label | Done after phase 5 |
| A label on `if`; `nextcase` with a label, an expression, or `default`; `nextcase` before the end of a case | Later |
| `$if`, `$assert`, `$feat(...)` on constants; constant initializer lists | Done in phase 3 |
| The type properties `::size`, `::alignment`, `::len`, `::min`, `::max`, `::inf`, and `::nan` | Done after phase 5 |
| Compile-time variables in a function body | Done after phase 5 |
| `$switch`, `$for`, `$foreach`, the other `$` functions, and `@if` | Later |
| `try`, `catch`, `!`, `!!`, `??`, `~` | Not available |

A local variable without an initializer starts at zero. The C3 attribute
`@noinit` skips that store. The invocation must write each part it reads
before the first read of that part. This lets a shader fill the elements
of a local array as it goes. The attribute takes no arguments and cannot
accompany an initializer. For several names in one declaration, put the
attribute after the last name. It applies to all of them.

`switch`, `foreach`, and `defer` follow C3, with these limits:

- `switch` takes an integer, a float, a bool, an enum, or a distinct type of
  one of these. It can also have no value: then each case is a condition. A
  case range `a..b` needs constant ends. Two cases with the same constant
  value are an error. A switch on an enum without `default` must handle each
  value of the enum. `break` leaves the switch, and `continue` goes to the
  loop around it.
- A case falls through to the next case only when it has no statements, or
  when its last statement is a plain `nextcase`. C3 also allows `nextcase`
  inside an `if` in a case. `c3slc` rejects it: SPIR-V allows a branch to the
  next case only from the end of a case. I checked with `spirv-val` that a
  branch to the next case from inside a nested `if` is invalid ("exits the
  selection ... not via a structured exit").
- When each case is an integer constant, and the ranges give 256 values or
  fewer, the switch is one `OpSwitch`. Otherwise `c3slc` tests the cases in
  source order, as C3 does, and then selects the body with `OpSwitch`. A
  test after the first match does not run. The tests nest in groups of 64,
  and the groups follow one another, so a large switch does not make deeply
  nested control flow.
- A switch has at most 16383 cases with statements. Each one is a target of
  `OpSwitch`, and `spirv-val` reports 16383 targets as the limit of
  `OpSwitch`.
- The index of `foreach` is a `uint`, unless the loop gives it another
  integer type, because c3sl has no `usz` (section 12). The value can have
  its own type when each element converts to it implicitly. With `&`, the
  value is a local pointer to the element (section 4.5), and the collection
  is a variable, an element, or a member.
- `defer` runs its statement at the end of its scope. It also runs it before
  `return`, `break`, `continue`, or `nextcase` leaves the scope; `return`
  computes its value first. The last `defer` runs first. As in C3, a `defer`
  cannot contain `return`, or a `break`, `continue`, or `nextcase` that
  leaves it. `defer (catch ...)` is not available, because c3sl has no
  faults.
- A loop or a `switch` can have a label, as in `for ROWS: (...)`.
  `break ROWS` leaves the statement with that label, and `continue ROWS`
  goes to the next pass of that loop. As in C3, a label cannot have the
  name of a label around it, and `continue` cannot go to a `switch`. C3 also
  allows `break` out of a labelled `if`; `c3slc` rejects a label on `if`.
- SPIR-V lets a branch leave only the innermost loop or `switch`. I checked
  with `spirv-val` that a branch from an inner loop to the merge block of an
  outer loop is invalid ("exits the loop ... not via a structured exit").
  So `c3slc` writes a labelled exit to an outer statement in steps: it
  stores a code in a local variable and leaves the innermost statement.
  After each statement that the exit leaves, a test of the code leaves the
  next one, or takes the `break` or `continue` at the target. The deferred
  statements of each scope run once, in the usual order.
  `test/shaders/labels.c3sl` uses these exits, and `spirv-val` accepts its
  SPIR-V.

`test/shaders/control.c3sl` uses each of these forms, and
`test/data/conformance/statement_bodies.txt` holds the cases that `c3slc` and
`c3c` must agree on.

The compile-time forms also follow C3:

- `$if condition: ... $else ... $endif` selects statements in a function
  body. The condition is a constant bool or integer. `c3slc` checks and
  compiles only the branch that the condition selects, and the branch makes
  no scope. C3 has no `$elif`: write `$else $if ... $endif $endif`. A
  declaration uses `@if` instead, which comes later.
- `$assert condition;` and `$assert condition : "message";` work in a
  function body and in a module of a shader file. The condition is a
  constant. A false condition is an error with the message.
- `$feat(NAME)` is a constant bool: true when the build defines the feature
  flag (section 15).
- A constant can be an initializer list for an array, a vector, or a struct,
  as in `const Vec2f[4] CORNERS = { ... }`. A list with designators can leave
  out parts, which are zero (section 11). As in C3, a list cannot have the
  same designator twice.
  As in C3 0.8.6, a list without designators
  gives every element or every member, or none (`{}`). A member, one
  component, or an element at a constant index of a constant is a constant
  too, so `$if SETTINGS.passes > 1:` works. In SPIR-V, the list is an
  `OpConstantComposite`. A constant can also be a matrix, as in
  `const Matrix4f IDENTITY = { .m00 = 1, .m11 = 1, .m22 = 1, .m33 = 1 };`,
  alone or inside a constant struct or array. Its list follows the rules of
  section 4.2, and its SPIR-V is an `OpConstantComposite` of the column
  constants. `test/data/conformance/matrix_bodies.txt` holds the cases.
- `.len` of a fixed array or a vector is a `uint` constant.
- A function body can declare a compile-time variable: `int $count = 3;`,
  `var $count = 3;`, or `var $count;`, which has no type until its first
  assignment. `=`, the compound assignments, `++`, and `--` change it, and
  each value is a constant. As in C3, the checker runs each change when it
  reaches it in the source: a change inside a run-time `if` or loop happens
  one time, whatever the condition is at run time. So
  `int $n = 2; if (x > 2) { $n = 3; }` leaves `$n` at 3. A value that is
  not known at compile time is an error. A compile-time variable has no
  storage in the SPIR-V. Without `$for`, its main use is to build values
  for `$if`, `$assert`, and array lengths.
- A type property is a constant, written `Type::property` as in C3 0.8.6:
  `::size` and `::alignment` in the C3 layout, `::len` of an array, a
  vector, or an enum type, `::min` and `::max` of an integer or a float
  type, and `::inf` and `::nan` of a float type. As in C3, `float::min` is
  the most negative finite value. `size`, `alignment`, and `len` are `uint`,
  where C3 gives `usz` (section 12). So `uint[Particle::size] words;` and
  `const uint STRIDE = Particle::size;` work. C3 0.8.6 has no `.sizeof`;
  `Particle::sizeof` is an error in both compilers. The other properties of
  C3, such as `::name` and `::members`, are not available.

`test/shaders/compile_time.c3sl` uses each of these forms, and
`test/data/conformance/compile_time_bodies.txt` holds the cases that `c3slc`
and `c3c` must agree on.

Expressions follow C3:

- C3 operator precedence applies. Bit operators bind tighter than comparisons.
- There is no implicit narrowing.
- A scalar becomes a vector, with its value in each component, where C3 allows
  it: in an operation with a vector (`v * 0.5f`, `v += 1`), in a ternary whose
  other value is a vector (`lit ? color : 0`), and as the first value of a
  declaration (`float[<3>] a = 1;`). An assignment, an argument, a `return`,
  and an element of an initializer list need a cast: `v = (float[<3>])f;`.
  The exponent of `math::pow`, the edges of `c3sl::step` and
  `c3sl::smoothstep`, and the divisor of `c3sl::mod` can also be scalars. The
  cast converts the scalar first, so `(uint[<3>])true` is 1 in each
  component. `test/data/conformance/splat_bodies.txt` holds the cases.
- A cast of a bool vector to an integer vector gives an integer with all bits
  set for each true component, as in C3: `(int[<3>])mask` has -1, and
  `(uint[<3>])mask` has 4294967295. GLSL gives 1 here. For 1, use
  `(uint[<3>])mask & 1`. A cast to a float vector gives 1.0, and a cast of a
  single `bool` gives 1. A program built with `c3c` 0.8.6 gave these values.
- Vector operators work on each element. Swizzles use `xyzw` or `rgba` and can
  be assigned (`v.xy = w.zw`).
- An initializer list makes a struct, an array, or a vector:
  `{ .position = p, .uv = uv }`, `{ 1.0f, 0.0f, 0.0f }`.
- As in C3, a list gives each element with a designator, or no element with
  one. A designator names a member (`.uv = uv`), an index (`[2] = v`), or a
  range of indexes (`[0..3] = v`), and it can go on into the part that it
  names: `.light.color = c`, `.weights[1] = w`, `[2].position = p`. An index
  is a constant inside the array or the vector. A part that no designator
  sets is zero. The elements apply in order, so a later one can overwrite
  part of an earlier one: `{ .a = BASE, .a.b = 5 }` is `BASE` with `b` set
  to 5. As in C3, two designators cannot be the same, but a range is one
  designator: `{ [0..2] = 1, [1] = 5 }` is allowed. A list with an index or
  a designator that goes into a part becomes a zero value in a temporary,
  then one store for each element. A constant list folds in the same order.
  `test/data/conformance/codegen_bodies.txt` holds the cases.
- C3 0.8.6 requires `{ }` around the body of an `else if`, around an `else`
  body, and around the body of an `if` that has an `else`. c3sl has the same
  rules.

## 12. Differences from C3

| Subject | C3 on the CPU | c3sl |
|---|---|---|
| `Type*` | An address in CPU memory | A local pointer with the limits of section 4.5 |
| `GpuPtr{Type}` | Plain data: a struct with the address. Its memory operations are not declared. | The memory operations of section 4.4 are built-in. `&ptr[i]` gives a local pointer into GPU memory. |
| Recursion, function pointers | Allowed | Errors |
| Optionals, faults, `any`, interfaces, strings, heap allocation | Available | Not available |
| Unions | Available | Not available |
| `usz`, `sz` | 64-bit integers | Not available. The `.len` of an array is a `uint` constant, and the index of `foreach` is a `uint` by default (section 11). The `.len` of the array without a length of a storage buffer is a `uint` value, where C3 gives a `usz` (section 9.1). The type properties `::size`, `::alignment`, and `::len` are `uint` constants (section 11). |
| `tlocal` variables | One copy for each thread | One copy for each invocation (section 16.1) |
| Other mutable global variables | One copy for the program. All threads share it. | Legal only with `@Workgroup`: one copy for each workgroup, and its invocations share it (section 16.2) |
| The ordering argument of an atomic operation | Selects the memory ordering | No effect (section 16.3) |
| `bool` in memory | 1 byte | Not allowed in GPU memory |
| `double`, `float16`, 8-bit and 16-bit integers | Always available | Each needs a device feature (section 14) |
| Array index out of range, division by zero | A trap in safe builds | No check. The result is undefined. |
| Contracts and `assert` | Checked in safe builds | Not checked at run time |
| Signed integer overflow | Wraps | Wraps (the same) |
| Local variables | Zero by default | Zero by default (the same) |
| Structs and arrays as arguments | Copied | Copied (the same) |
| Nesting depth | No fixed limit | At most 4096 levels of statements, expressions, and types. Each block, statement, and parenthesis is a level, and so is each link of a chain of operators, member accesses, indexes, or calls, and each suffix of a type, such as `*` or `[4]`. An `else if` is a statement in the `else`, so a chain of them nests too. Deeper code is an error. |
| Nesting of control flow | No fixed limit | At most 1023 levels in a function. Each `if`, loop, `switch`, `&&`, `\|\|`, and `?:` is a level. The tests of the cases of a `switch` add up to 64 more levels where the `switch` is (section 11). Deeper control flow is an error. spirv-val rejects SPIR-V with 1024 levels: this was checked with an `if`, a `while`, a `switch`, and a `&&`. |
| Cases of a `switch` | No fixed limit | At most 16383 cases with statements (section 11) |

## 13. Library

**Module `c3sl`.** It holds the attributes of section 7, the types
`GpuAddress` and `GpuPtr`, the
resource types, the short vector and matrix names, and these built-in
functions:

- `discard()`, `demote()`, `is_helper_invocation()`; `ddx(v)`, `ddy(v)`,
  `fwidth(v)` in a fragment shader;
- `inverse(m)` for a matrix;
- `outer_product(column, row)` of two `float` or `double` vectors of the same
  type: the matrix whose column `i` is `column * row[i]`, as GLSL
  `outerProduct` (`OpOuterProduct`). It also has a body for the host;
- `uniform(i)`, which marks an index as dynamically uniform (section 9);
- `smoothstep`, `step`, `fract`, `saturate`, and `inverse_sqrt`, which C3
  does not have. The support library also gives them a body for the host;
- `mod(x, y)` of floats, which is `x - y * floor(x / y)`, as GLSL `mod`
  (`OpFMod`). The result has the sign of `y`, and the result of the C3
  operator `%` has the sign of `x`. It also has a body for the host;
- `is_nan(v)`, `is_inf(v)`, and `is_finite(v)` of a float vector, which give
  a `bool` for each component. The C3 functions `math::is_nan`,
  `math::is_inf`, and `math::is_finite` take a scalar only. These also have
  a body for the host;
- `pack_half_2x16(v)` and `unpack_half_2x16(u)`: two 16-bit floats in a
  `uint`, with `v.x` in the low half. They need no `shaderFloat16`. They
  also have a body for the host, which rounds to the nearest value;
- `pack_unorm_4x8`, `pack_snorm_4x8`, `pack_unorm_2x16`, `pack_snorm_2x16`,
  and an `unpack_` function for each: four or two normalized integers in a
  `uint`, with `v.x` in the low bits. A value outside 0 to 1 (`unorm`) or
  -1 to 1 (`snorm`) is clamped. They also have a body for the host. For
  `PackDouble2x32`, use `bitcast` of a `uint[<2>]` to `double`;
- `set_mesh_outputs` and `emit_mesh_tasks` (section 8.4);
- `trace_ray`, `report_hit`, `ignore_intersection`, `terminate_ray`, and
  `execute_callable` (section 8.5);
- `workgroup_barrier`, `memory_barrier`, and `atomic_exchange` (section 16);
- the `subgroup_*` functions (section 16.6).

A built-in function or method that has no host body is declared with
`@feat(C3SL)`. `c3c` does not see it in a host build, so host code that calls
it does not compile. `c3slc` sets the feature flag `C3SL`.

A built-in function that takes a value of any type, such as `subgroup_add`,
is declared as a C3 macro. A C3 function cannot do this, because C3 has no
function overloading.

In the support library, unrelated generic types must use different parameter
names (`GpuPtr <Pointee>`, `Texture2d <Texel>`). C3 instantiates together all
generics of one module that have the same parameter name. With the same name,
`GpuPtr{Light}` would also make `Texture2d{Light}`, which is an error.

**A subset of `std::math`.** `c3slc` implements these C3 names with the same
meaning, so a shared function can call them on both sides:

- functions: `math::sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `atan2`,
  `sinh`, `cosh`, `tanh`, `asinh`, `acosh`, `atanh`, `exp`, `exp2`, `ln`,
  `log2`, `log(x, base)`, `pow`, `sqrt`, `sqr`, `hypot`, `abs`, `sign`,
  `floor`, `ceil`, `trunc`, `round`, `roundeven`, `min`, `max`, `clamp`,
  `fma`, `deg_to_rad`, `rad_to_deg`, `select`, `is_nan`, `is_inf`, and
  `is_finite`. `min` and `max` take two arguments. The three tests take a
  scalar `float`, `double`, or `float16` and give a `bool`. As in C3, `atan2`, `asinh`, `acosh`, and `atanh` take
  a scalar, and `select(mask, then_value, else_value)` takes two vectors of
  the same type and a `bool` vector of the same length;
- vector methods: `.dot`, `.cross` and `.refract` (3 elements only),
  `.length`, `.distance`, `.normalize`, `.lerp`, `.reflect`, `.sum`,
  `.product`, `.min`, `.max`, and the `comp_*` comparisons;
- the methods `.or()` and `.and()` of a `bool` vector, which give a `bool`:
  true when one component is true, or when all are, as in
  `c3sl::is_nan(v).or()`;
- the integer methods `.popcount()`, `.clz()`, and `.ctz()` of an `int` or a
  `uint`, which give an `int`: the number of 1 bits, and the number of 0 bits
  above the highest and below the lowest 1 bit. `.clz()` and `.ctz()` of 0
  are 32;
- `bits::reverse(x)` of an `int`, a `uint`, or a vector of them. A file that
  calls it imports `std::bits` or `std`;
- the matrix types `Matrix2f`, `Matrix3f`, `Matrix4f`, and their `double`
  forms, with the operations of section 4.2.

**`bitcast(value, Type)`.** This C3 macro gives the bits of a value as
another type of the same size, as in `bitcast(f, uint)`. It needs no import.
In a shader, both types are numbers or vectors of numbers, such as
`bitcast(d, uint[<2>])`. Structs, arrays, matrices, bitstructs, and `bool`
are errors. `c3slc` writes `OpBitcast`. A `GpuAddress` can become a
`uint[<2>]` and back, also in a build without `shaderInt64` (section 17.6).

**A subset of the C3 atomic operations.** `c3slc` implements
`atomic::fetch_add`, `fetch_sub`, `fetch_and`, `fetch_or`, `fetch_xor`,
`fetch_min`, and `fetch_max` of `std::atomic`. It also implements the macros
`@atomic_load`, `@atomic_store`, and `mem::compare_exchange` of
`std::core::mem`. Section 16.3 has the rules.

Other parts of the C3 standard library are host-only.

A file names a `math::` function only when it imports `std::math` or
`std`, as in C3. The functions are C3 macros, so an argument cannot be an
untyped list such as `{ 1, 2 }`; `c3c` 0.8.6 rejects it, and so does
`c3slc`. The checker gives all arguments the type of the main
argument: the receiver of a method, `x` of `step` and `smoothstep`, and
the first argument of the other functions, except the two values of
`select`, which must have the same type. Only `abs`, `sign`, `min`, `max`,
`clamp`, `select`, the reductions, and the `comp_*` comparisons also take
integers. `popcount`, `clz`, `ctz`, and `reverse` take only 32-bit integers,
because Vulkan (VUID-RuntimeSpirv-None-10824) and GLSL.std.450 have no other
width. Another width is an error.
`math::atan2` gives a `float` only when both arguments are `float`, as in
C3; otherwise the result is a `double`.

The GLSL.std.450 instructions of the trigonometric, hyperbolic, exponential,
and logarithmic functions and of `pow` take 16-bit and 32-bit floats only;
`spirv-val` rejects a `double` operand. So these functions take `float`, and
a `double` argument is an error. The other functions also take `double`.

`c3slc` writes most functions as one GLSL.std.450 instruction, such as
`Sin` or `FClamp`, and `.dot` and `.popcount` as `OpDot` and `OpBitCount`.
`select` is `OpSelect`. The others keep the meaning of their C3 macros:
`.lerp` is `x + (y - x) * amount`, `log(x, base)` is `ln(x) / ln(base)`,
`deg_to_rad(x)` is `x * (PI / 180)` and `rad_to_deg(x)` is
`x * (180 / PI)`, with the factor rounded to the type of `x`, `sqr(x)` is
`x * x`, `hypot(x, y)` is `sqrt(sqr(x) + sqr(y))`, `saturate` is a clamp to
0 and 1, and `.sum`, `.product`, `.min`, and `.max` combine the elements in
order. `copysign` and the other names of `std::math` are host-only.
`math::lerp` is `@private` in C3 0.8.6, so `c3c` and `c3slc` both reject a
call of it. The vector method `.lerp` has the same meaning.
`v.refract(n, ratio)` is also the C3 method, and not the GLSL.std.450
instruction `Refract`: on total internal reflection, C3 gives `v`, and
`Refract` gives the zero vector. A shader from GLSL that tests the result for
zero must test the angle instead: `1 - ratio * ratio * (1 - c * c) < 0`, with
`c = v.dot(n)`.
`.or()` and `.and()` are `OpAny` and `OpAll`, and `bits::reverse` is
`OpBitReverse`. `.clz()` and `.ctz()` are `FindUMsb` and `FindILsb` with an
`OpSelect` for 0.
`is_nan` and `is_inf` are `OpIsNan` and `OpIsInf`. `is_finite` is the
opposite of both together, because `OpIsFinite` needs the `Kernel`
capability. `c3slc` does not declare the SPIR-V execution mode
`SignedZeroInfNanPreserve`. Without it, an implementation can assume that
the operands and results of float instructions are not NaN or infinity.
`test/shaders/math.c3sl` calls each function, and `spirv-val` accepts its
SPIR-V.

The support library declares `fract`, `saturate`, `step`, `smoothstep`, and
the other functions with a host body in the interface file `c3sl/math.c3i`.
`c3c` uses the body on the host, and `c3slc` uses the SPIR-V instruction.

## 14. Device features

`c3slc` finds which Vulkan features each entry point needs, from the code
that the entry point reaches. It declares the matching SPIR-V capabilities in
the SPIR-V file of that entry point and lists the features in the reflection
data. An optional feature in one entry point has no effect on the other entry
points of the shader file.

The list is the member `features` of the reflection data (architecture,
section 8). Its type is the bitstruct `c3sl::DeviceFeatures`, a `ulong`.
Each member is one optional Vulkan feature, with the Vulkan name in snake
case:

| Member | Set when the entry point |
|---|---|
| `shader_int64`, `shader_int16`, `shader_int8` | uses a 64-bit, 16-bit, or 8-bit integer. Every `GpuPtr` is a 64-bit integer. |
| `shader_float64`, `shader_float16` | uses a `double` or a `float16` |
| `shader_buffer_int64_atomics`, `shader_shared_int64_atomics` | has an atomic operation on a `long` or a `ulong` in GPU memory, or in a workgroup variable or the task payload (section 16.3) |
| `shader_buffer_float32_atomics` and the eight other `float` atomics members | has an atomic operation on a `float` (section 17.2) |
| `shader_subgroup_rotate`, `shader_subgroup_rotate_clustered` | calls `subgroup_rotate` or `subgroup_clustered_rotate` (section 17.5) |
| `sample_rate_shading` | reads `@SampleIndex` |
| `shader_clip_distance` | writes `@ClipDistance` |
| `shader_draw_parameters` | reads `@DrawIndex`, `@BaseVertex`, or `@BaseInstance` |
| `geometry_shader` | is a fragment shader that reads `@PrimitiveId` or `@Layer` |
| `shader_output_layer`, `shader_output_viewport_index` | is a vertex shader that writes `@Layer` or `@ViewportIndex` |
| `multi_viewport` | is a fragment shader that reads `@ViewportIndex` |
| `multiview` | reads `@ViewIndex` |
| `fragment_shader_barycentric` | reads `@BaryCoord` or `@BaryCoordNoPersp`. The device also needs the extension `VK_KHR_fragment_shader_barycentric`. |
| `shader_demote_to_helper_invocation` | calls `demote()` or `is_helper_invocation()` (section 8.2) |
| `runtime_descriptor_array` | uses a resource array or an array of buffers without a length |
| `shader_sampled_image_array_dynamic_indexing`, `shader_sampled_image_array_non_uniform_indexing` | indexes an array of textures or samplers with an index that is not a constant (section 9) |
| `shader_storage_image_array_dynamic_indexing`, `shader_storage_image_array_non_uniform_indexing` | indexes an array of images with an index that is not a constant |
| `shader_uniform_texel_buffer_array_dynamic_indexing`, `shader_uniform_texel_buffer_array_non_uniform_indexing` | indexes an array of `TextureBuffer` with an index that is not a constant |
| `shader_storage_texel_buffer_array_dynamic_indexing`, `shader_storage_texel_buffer_array_non_uniform_indexing` | indexes an array of `ImageBuffer` with an index that is not a constant |
| `shader_input_attachment_array_dynamic_indexing`, `shader_input_attachment_array_non_uniform_indexing` | indexes an array of input attachments with an index that is not a constant |
| `shader_uniform_buffer_array_dynamic_indexing`, `shader_uniform_buffer_array_non_uniform_indexing` | indexes an array of uniform buffers with an index that is not a constant (section 9.1) |
| `shader_storage_buffer_array_dynamic_indexing`, `shader_storage_buffer_array_non_uniform_indexing` | indexes an array of storage buffers with an index that is not a constant |
| `ray_query` | uses a `RayQuery` |
| `image_cube_array` | uses a `TextureCubeArray` (section 9) |
| `shader_image_gather_extended` | calls `gather_offset` (section 9) |
| `buffer_device_address` | reads or writes through a `GpuPtr` (section 9.1) |
| `vertex_pipeline_stores_and_atomics`, `fragment_stores_and_atomics` | is a vertex or a fragment entry point that changes a storage buffer or an image (section 9.1) |
| `uniform_buffer_standard_layout` | has a uniform buffer whose type passes the std430 rules but not the std140 rules (section 9.1) |

Most members come from the SPIR-V capabilities that the file declares, and
the mapping comes from the `spirvcapability` elements of `vk.xml` of the
Vulkan SDK 1.4.357. The last two rows come from the buffer bindings and
from Vulkan rules that no capability states (section 9.1). The atomic members also depend on the kind of memory,
because one SPIR-V capability, such as `Int64Atomics`, stands for several
features. The stage features, such as `meshShader`, are not in the list:
the `stage` of the reflection data implies them.

The default build allows every feature. The host compares the list with the
device before it creates a pipeline. The option `--without shaderInt64`
removes `shaderInt64` from the features that the build allows (section
17.6). It is the only feature that a build can remove. Two features have
their own fields, because they are not SPIR-V capabilities:

- Subgroup operations (section 16.6) are device properties in Vulkan, not
  features. `subgroup_operations` lists the operation groups that an entry
  point needs.
- `scalarBlockLayout` has no SPIR-V capability. `needs_scalar_block_layout`
  tells whether an entry point needs it. The `std430` profile of section 5.2
  is a build that does not allow it: a type that needs it is then an error.

## 15. Variants

c3sl has no preprocessor. A build passes feature flags to `c3slc` as it does
to `c3c`: `c3slc -D NAME` defines the flag `NAME`, as `c3c -D NAME` does.
`@feat(NAME)` on a declaration and `$feat(NAME)` in an expression select
code. `c3slc` always defines `C3SL`. Each set of flags produces its own set
of output files. SPIR-V specialization constants are not planned.

## 16. Module variables, atomic operations, and barriers

This section covers memory that lives outside a function, and the operations
that let several invocations work on the same memory. Everything here came
in phase 1 with the compute stage, except the subgroup operations, which came
in phase 3, and the task payload, which came in phase 4.

A *module variable* is a global variable that is not a constant and not a
resource. c3sl has two kinds, and the declaration always says which kind it
is:

| Declaration | Copies | First value | SPIR-V storage class | Stages |
|---|---|---|---|---|
| `tlocal uint seed;` | One for each invocation | The initializer, or zero | `Private` | All |
| `uint[64] bins @Workgroup;` | One for each workgroup. Its invocations share it. | Zero | `Workgroup` | Compute, task, mesh |

A mutable global variable with neither `tlocal` nor `@Workgroup` is an error.
The message names the two forms. c3sl has no default, because each possible
default is wrong for one group of readers: a C3 global variable is shared by
all threads, and a GLSL global variable has one copy for each invocation.

### 16.1 Variables for one invocation: `tlocal`

```c3
tlocal uint rng_state = 1;

fn uint next_random()
{
    rng_state = rng_state * 747796405u + 2891336453u;
    return rng_state;
}
```

- `tlocal` is the C3 keyword for a variable with one copy for each thread. In
  a shader, each invocation has its own copy. The meaning is the same on both
  sides, so a shared function can use a `tlocal` variable (section 10).
- Each invocation starts with the initializer, or with zero. A value never
  goes from one invocation to the next.
- The type is any type that a local variable can have, except a local
  pointer.
- A `tlocal` variable is legal in every stage.

### 16.2 Variables for one workgroup: `@Workgroup`

```c3
uint[cull::BIN_COUNT] bins @Workgroup;
```

- All invocations of one workgroup see the same variable. Another workgroup
  has its own copy.
- A workgroup variable is legal only in code that a compute, task, or mesh
  entry point reaches. Vulkan has no such memory in the other stages.
- **The first value is zero**, as for every C3 global variable. A workgroup
  variable cannot have another initializer, because Vulkan accepts only zero.
  The zero value needs the device feature
  `shaderZeroInitializeWorkgroupMemory`. Vulkan 1.3 requires every device to
  support it, and the host must enable it (architecture, section 10).
- **`@noinit` skips the zero value**: `float[64] scratch @Workgroup @noinit;`.
  The first contents are then undefined, and the variable needs no device
  feature. `@noinit` is the C3 attribute with this meaning.
- The type is any type that a local variable can have, except a local
  pointer.
- A device has a limit on the total size of the workgroup variables of one
  entry point: `maxComputeSharedMemorySize` for compute, and
  `maxTaskSharedMemorySize` and `maxMeshSharedMemorySize` for mesh shading.
  `c3slc` writes the total size in the reflection data.

Each entry point is compiled into its own SPIR-V file. Therefore two entry
points never share a module variable.

### 16.3 Atomic operations

An atomic operation reads and changes one number in one step. No other
invocation can see a state between the read and the write. c3sl uses the
atomic operations of the C3 standard library, so the code is valid C3 and has
the same meaning on the host:

| Call | Result | Effect |
|---|---|---|
| `atomic::fetch_add(pointer, value)` | The old value | Adds `value` |
| `atomic::fetch_sub(pointer, value)` | The old value | Subtracts `value` |
| `atomic::fetch_and`, `fetch_or`, `fetch_xor` | The old value | The bit operation with `value` |
| `atomic::fetch_min`, `fetch_max` | The old value | Stores the smaller or the larger value |
| `mem::compare_exchange(pointer, compare, value)` | The old value | Stores `value` if the old value is equal to `compare` |
| `c3sl::atomic_exchange(pointer, value)` | The old value | Stores `value` |
| `@atomic_load(place)` | The value | None |
| `@atomic_store(place, value)` | None | Stores `value` |

The `atomic::` functions are in `std::atomic`, so the shader file imports
`std::atomic`, as in C3. The first argument is a local
pointer (section 4.5). The two `@` macros take the place itself. The place is
one `int`, `uint`, `long`, `ulong`, or `float`: a variable, an array element,
or a struct member. A `float` has its own rules (section 17.2).

```c3
uint slot = atomic::fetch_add(&root.draw[0].instance_count, 1u);   // one member in GPU memory
atomic::fetch_add(&bins[bin], 1u);                                 // one element of a workgroup variable
uint seen = @atomic_load(bins[bin]);
```

Rules:

- **A member in GPU memory needs no byte offset.** `&ptr[i].member` is the
  address of that member. `c3slc` takes the offset from the C3 layout.
- **The kind of memory selects the code.** On a workgroup variable, on the
  task payload, on GPU memory, and on a storage buffer, `c3slc` writes a SPIR-V
  atomic instruction.
  All other memory is visible to one invocation only, and Vulkan does not
  accept an atomic instruction there. For that memory `c3slc` writes a plain
  load and store. The result is the same.
- **`long` and `ulong` need an optional device feature**:
  `shaderBufferInt64Atomics` for memory in a buffer, and
  `shaderSharedInt64Atomics` for a workgroup variable. A `float` needs the
  features of section 17.2. The images have atomic methods (section 17.2).
- **The value has the type of the target.** C3 0.8.6 rejects
  `atomic::fetch_add(&count, 1)` when `count` is a `uint`. Write `1u`.
- **The ordering argument has no effect.** The C3 functions take an optional
  memory ordering, and their default is the sequentially consistent ordering.
  Vulkan does not allow that ordering. `c3slc` writes every atomic
  instruction with the device scope and the relaxed ordering, as `glslang`
  does for GLSL. Use a barrier (section 16.4) where the order between
  invocations matters.
- **Not available in a shader:** `atomic::fetch_mul`, `fetch_div`, and the two
  shift functions, which C3 builds from a compare-exchange loop; and the flag
  functions. The wrapper type `Atomic{Type}` has the same limits (section
  17.3).
- C3 0.8.6 has no public exchange function. `c3sl::atomic_exchange` fills the
  gap. It is a shader-only function.
- **A plain read or write of shared memory stays legal.** But when two
  invocations can access the same place at the same time and one of them
  writes, both must use an atomic operation, or a barrier must separate the
  two accesses. Otherwise the value that is read is undefined.

### 16.4 Barriers

The support library declares two barrier functions:

```c3
constdef BarrierMemory : uint
{
    BUFFER    = 0x40,
    WORKGROUP = 0x100,
    IMAGE     = 0x800,
}

fn void workgroup_barrier(BarrierMemory memory = WORKGROUP) @feat(C3SL);
fn void memory_barrier(BarrierMemory memory) @feat(C3SL);
```

| Call | Effect | SPIR-V | GLSL form |
|---|---|---|---|
| `c3sl::workgroup_barrier()` | All invocations of the workgroup reach the call before any of them continues. After the call, an invocation can read what the others wrote to workgroup variables before the call. | `OpControlBarrier` with the workgroup scope | `barrier()` |
| `c3sl::memory_barrier(BUFFER)` | The calling invocation does not wait for other invocations. The call orders its own memory accesses: other invocations observe its accesses from before the call first, and its accesses from after the call second. | `OpMemoryBarrier` with the device scope | `memoryBarrierBuffer()` |

The effects come from the GLSL 4.60 specification (sections 8.16 and 8.17)
and from the SPIR-V specification (`OpControlBarrier` and `OpMemoryBarrier`).

The argument names the kinds of memory that the barrier orders:

| Value | Memory |
|---|---|
| `WORKGROUP` | Workgroup variables |
| `BUFFER` | Memory in a buffer: GPU memory and buffer bindings |
| `IMAGE` | Storage images |

The values combine with the `|` operator. This workgroup barrier also orders
the writes to GPU memory:

```c3
c3sl::workgroup_barrier(WORKGROUP | BUFFER);
```

Rules:

- The argument is a constant expression with at least one value.
- `workgroup_barrier` is legal only in code that a compute, task, or mesh
  entry point reaches. `memory_barrier` is legal in every stage.
- **Every invocation of the workgroup must reach the same `workgroup_barrier`
  call.** Do not put the call after an early `return`, or inside an `if` or a
  loop that only some invocations of the workgroup run. Otherwise the
  behavior is undefined. This is a rule of SPIR-V for `OpControlBarrier`, and
  GLSL has the same rule for `barrier()`. `c3slc` gives a warning when a
  varying condition decides whether the call runs (section 17.4).
- The values of `BarrierMemory` are the SPIR-V bits for the kinds of memory.
  `c3slc` adds the ordering bit that Vulkan needs.
- A third function, `subgroup_barrier`, takes the same argument and waits
  for the invocations of one subgroup only (section 17.5).

### 16.5 Examples

**A count in an indirect draw record.** The shader counts the visible
instances in one member of a record in GPU memory. `DrawIndirectCommand` has
the layout of `VkDrawIndirectCommand`.

```c3
// cull.c3i, shared with the host
struct DrawIndirectCommand
{
    uint vertex_count;
    uint instance_count;
    uint first_vertex;
    uint first_instance;
}

struct CullRoot
{
    GpuPtr{Instance}            instances;
    GpuPtr{uint}                visible;
    GpuPtr{DrawIndirectCommand} draw;
    float[<4>][6]               planes;
    uint                        instance_count;
}

struct CullPush
{
    GpuPtr{CullRoot} root;
}
```

```c3
// cull_pass.c3sl
fn void compute(CullPush push @Push, uint[<3>] id @GlobalInvocationId)
    @Compute @LocalSize(cull::GROUP_SIZE, 1, 1)
{
    CullRoot root = push.root.load();
    if (id.x >= root.instance_count) return;
    if (!is_visible(root.planes, root.instances[id.x])) return;
    uint slot = atomic::fetch_add(&root.draw[0].instance_count, 1u);
    root.visible[slot] = id.x;
}
```

The host sets `instance_count` of the draw record to zero before the
dispatch. Each invocation that finds a visible instance adds one to that
member, and the old value is its own slot in the output array. The struct
`Instance` and the shader function `is_visible` are not shown.

**A histogram in a workgroup variable.** Each workgroup counts in its own
`bins` variable. After the barrier, invocation `local` adds bin `local` to the
total in GPU memory. The workgroup size is not smaller than the bin count, so
every bin has an invocation.

```c3
uint[cull::BIN_COUNT] bins @Workgroup;

fn void compute(
    HistogramPush push @Push,
    uint[<3>] id    @GlobalInvocationId,
    uint      local @LocalInvocationIndex) @Compute @LocalSize(cull::GROUP_SIZE, 1, 1)
{
    HistogramRoot root = push.root.load();
    if (id.x < root.value_count)
    {
        atomic::fetch_add(&bins[root.values[id.x] % cull::BIN_COUNT], 1u);
    }
    c3sl::workgroup_barrier();
    if (local < cull::BIN_COUNT)
    {
        atomic::fetch_add(&root.totals[local], bins[local]);
    }
}
```

The barrier is outside the `if` blocks, so every invocation reaches it. The
read `bins[local]` after the barrier is a plain read, because no invocation
writes to `bins` after the barrier.

**A task shader with 32 invocations.** Each invocation tests one meshlet. A
workgroup variable counts the visible meshlets, and the payload collects
their indices.

```c3
struct MeshletPayload
{
    uint[cull::TASK_GROUP_SIZE] meshlet_indices;
}

uint visible_count @Workgroup;

fn void task(
    MeshPush push @Push,
    uint[<3>]       group   @WorkGroupId,
    uint            local   @LocalInvocationIndex,
    MeshletPayload* payload @TaskPayload) @Task @LocalSize(cull::TASK_GROUP_SIZE, 1, 1)
{
    MeshRoot root = push.root.load();
    uint meshlet_index = group.x * cull::TASK_GROUP_SIZE + local;
    if (meshlet_index < root.meshlet_count && root.meshlets[meshlet_index].triangle_count > 0)
    {
        uint slot = atomic::fetch_add(&visible_count, 1u);
        payload.meshlet_indices[slot] = meshlet_index;
    }
    c3sl::workgroup_barrier();
    c3sl::emit_mesh_tasks(visible_count, 1, 1);
}
```

`visible_count` starts at zero for each workgroup. Each visible meshlet gets
its own slot, so no two invocations write to the same element of the payload.
An atomic operation can also have a member of the payload as its target:
`atomic::fetch_add(&payload.count, 1u)`.

### 16.6 Subgroup operations

A *subgroup* is a set of invocations that the device runs together. A
subgroup operation combines one value from each invocation of the subgroup.
It needs no shared memory and no barrier. A common use is one atomic operation
for each subgroup in place of one for each invocation:

```c3
bool visible = id.x < root.instance_count && is_visible(root.planes, root.instances[id.x]);
uint keep   = visible ? 1u : 0u;
uint before = c3sl::subgroup_exclusive_add(keep);
uint total  = c3sl::subgroup_add(keep);
uint base   = 0;
if (c3sl::subgroup_elect())
{
    base = atomic::fetch_add(&root.draw[0].instance_count, total);
}
base = c3sl::subgroup_broadcast_first(base);
if (visible) root.visible[base + before] = id.x;
```

`before` is the number of visible invocations before this one in the
subgroup, and `total` is the number in the whole subgroup. `subgroup_elect`
is true in one invocation, which reserves the slots for the subgroup. The
code has no early `return`, because an invocation that has returned takes no
part in a subgroup operation.

| Group | Functions |
|---|---|
| Basic | `subgroup_elect()` |
| Vote | `subgroup_all(flag)`, `subgroup_any(flag)`, `subgroup_all_equal(value)` |
| Arithmetic | `subgroup_add(value)`, `subgroup_mul`, `subgroup_min`, `subgroup_max`, `subgroup_and`, `subgroup_or`, `subgroup_xor`. Each one also has an inclusive form and an exclusive form, such as `subgroup_inclusive_add` and `subgroup_exclusive_add`. |
| Ballot | `subgroup_broadcast(value, id)`, `subgroup_broadcast_first(value)`, `subgroup_ballot(flag)`, `subgroup_inverse_ballot(ballot)`, `subgroup_ballot_bit_extract(ballot, index)`, `subgroup_ballot_bit_count(ballot)`, `subgroup_ballot_inclusive_bit_count(ballot)`, `subgroup_ballot_exclusive_bit_count(ballot)`, `subgroup_ballot_find_lsb(ballot)`, `subgroup_ballot_find_msb(ballot)` |
| Shuffle | `subgroup_shuffle(value, id)`, `subgroup_shuffle_xor(value, mask)` |
| Shuffle relative | `subgroup_shuffle_up(value, delta)`, `subgroup_shuffle_down(value, delta)` |
| Clustered | The seven arithmetic operations with a cluster size, such as `subgroup_clustered_add(value, cluster_size)` |
| Quad | `subgroup_quad_broadcast(value, index)`, `subgroup_quad_swap_horizontal(value)`, `subgroup_quad_swap_vertical(value)`, `subgroup_quad_swap_diagonal(value)` |
| Rotate | `subgroup_rotate(value, delta)` (section 17.5) |
| Rotate clustered | `subgroup_clustered_rotate(value, delta, cluster_size)` (section 17.5) |

- The names are the GLSL names in C3 spelling: `subgroupExclusiveAdd` is
  `subgroup_exclusive_add`. Each function has the GLSL meaning.
- A value is a scalar or a vector of `int`, `uint`, `float`, or `bool`. The
  result has the type of the value. `add`, `mul`, `min`, and `max` take
  numbers. `and`, `or`, and `xor` take integers or `bool`; on `bool` they
  are the logical operations. The C3 declarations are macros that take any
  type, so `c3slc` rejects a `double`, a `long`, or a struct that `c3c`
  accepts.
- A ballot is a `uint[<4>]`. `flag` is a `bool`. The second argument of
  `broadcast`, `shuffle`, `ballot_bit_extract`, and the clustered and quad
  functions is a `uint`.
- The cluster size of a clustered function is a constant power of two. A
  constant index of `subgroup_quad_broadcast` is 0 to 3.
- A subgroup function takes no named arguments.
- Each call is one `OpGroupNonUniform*` instruction with the `Subgroup`
  scope. The SPIR-V declares the `GroupNonUniform` capability and the
  capability of the group, such as `GroupNonUniformArithmetic`.
- The subgroup inputs of an entry point are in section 7. A subgroup input
  needs the basic group.
- A device reports the groups and the stages that it supports
  (`VkPhysicalDeviceSubgroupProperties`). The generated binding has the
  constant `<ENTRY>_SUBGROUP_OPERATIONS` for each entry point. It holds the
  groups that the entry point and the functions that it calls need, as
  `VkSubgroupFeatureFlagBits` values (from `vulkan_core.h`). Each group also
  sets the basic bit. A program can compare the constant with the device
  before it loads the shader. A host that reads the capabilities from the
  SPIR-V can compare them with the device instead (architecture, section
  10).

`test/shaders/subgroups.c3sl` calls each function, and `spirv-val` accepts
its SPIR-V. This is the binding part for its two entry points:

```c3
const bool    COMPUTE_NEEDS_SCALAR_BLOCK_LAYOUT = false;
const uint    COMPUTE_SUBGROUP_OPERATIONS = 0x7f;
...
const bool    FRAGMENT_NEEDS_SCALAR_BLOCK_LAYOUT = false;
const uint    FRAGMENT_SUBGROUP_OPERATIONS = 0x85;
```

The compute entry point needs every group except quad. The fragment entry
point needs the basic, arithmetic, and quad groups.

## 17. Decided questions and deferred items

The first draft had four open questions. This is their state on 2026-12-02:

| Question | State |
|---|---|
| `bool` in GPU memory | Decided: not allowed (section 4.1). |
| Read-only pointers (`ConstPtr{Type}`) | Implemented as `GpuConstPtr{Type}` (section 17.1). A read-only pointer changes no behavior in Vulkan. |
| Mutable module variables | Decided: they are in the language, with the syntax of sections 16.1 and 16.2. |
| Atomics, barriers, and workgroup-shared memory | Decided: the design in section 16. |

Six items were deferred. Each one got a design on 2026-12-04. The designs
are in sections 17.1
to 17.6, and each section ends with its state in `c3slc`. All six are
implemented on 2026-12-05.

These checks were made for the designs:

- The C3 declarations and calls compile with `c3c` 0.8.6 in a test module
  that declares the new library functions. The calls of `std::atomic` also
  run on the host.
- Each SPIR-V form was assembled with `spirv-as` and accepted by
  `spirv-val --target-env vulkan1.3`, unless the text says that `spirv-val`
  rejects it.
- The Vulkan features and extensions come from `vk.xml` and
  `validusage.json` of the Vulkan SDK 1.4.357. The quoted rules come from
  the SPIR-V specification, the `SPV_KHR_subgroup_rotate` specification, and
  the Vulkan reference pages.

### 17.1 Read-only pointers

The support library adds a read-only form of `GpuPtr`:

```c3
struct GpuConstPtr <Pointee> {
    GpuAddress address;
}

fn Pointee     GpuConstPtr.load(self) @feat(C3SL);
fn Pointee     GpuConstPtr.get(self, uint index) @operator([]) @feat(C3SL);
fn GpuConstPtr GpuConstPtr.offset(self, uint index) @feat(C3SL);
fn GpuConstPtr{Pointee} GpuPtr.to_const(self) @feat(C3SL);
```

- `GpuConstPtr` has the layout of `GpuPtr`: one `GpuAddress`. The host fills
  it as it fills a `GpuPtr`.
- It has no `store`, no `[]=` operator, and no `&[]` operator. So `c3c`
  itself refuses a write. `p[0] = item` gives "Assigning to a subscript of
  'GpuConstPtr{Item}' is not possible", `p[0].a = 1.0f` gives "An
  assignable expression, like a variable, was expected here", and `&p[0]`
  gives an error about the missing `&[]` operator. `c3slc` reports the same
  errors.
- A read of one member, as in `p[i].a`, reads that member only. `c3slc`
  makes an access chain to the member and does not load the whole element.
- The pointer is shallow. A `GpuPtr` member that is read through a
  `GpuConstPtr` is a normal `GpuPtr`.
- **SPIR-V.** When the target is a struct, `c3slc` writes a second struct
  type with the same members and offsets, and decorates each member
  `NonWritable`. The pointer type points to that struct. `glslang` writes the
  same decoration for a `readonly` buffer reference. `NonWritable` decorates
  struct members and variables, so a pointer to a scalar, a vector, a matrix,
  or an array has no such decoration. `spirv-val` accepts the decoration on a
  struct that is not a block. It also accepts a store through such a member,
  so the decoration only informs the driver, and the C3 checks above give the
  guarantee.

The behavior in Vulkan does not change. The name `GpuConstPtr` replaces
`ConstPtr{Type}` so that it matches `GpuPtr`.

**State.** Implemented. `c3slc` reports the three errors in its own words:
"'GpuConstPtr{Item}' is read-only: it has no '[]=' operator" for a write,
and "'GpuConstPtr{Item}' has no '&[]' operator" for `&p[0]`, which includes
the target of an atomic operation. `test/shaders/materials.c3sl` reads a
struct through a `GpuConstPtr` member of a shared struct, `spirv-val`
accepts the SPIR-V, and the layout checks of the binding compile with
`c3c`. The conformance cases are in
`test/data/conformance/const_pointer_bodies.txt`.

### 17.2 Atomic operations on `float` values and on texels

**`float` values.** The functions of section 16.3 accept a `float` place:

| Call | SPIR-V | Capability and extension | Vulkan features |
|---|---|---|---|
| `atomic::fetch_add`, `atomic::fetch_sub` | `OpAtomicFAddEXT`; `fetch_sub` adds the negated value | `AtomicFloat32AddEXT`, `SPV_EXT_shader_atomic_float_add` | `shaderBufferFloat32AtomicAdd`, `shaderSharedFloat32AtomicAdd`, `shaderImageFloat32AtomicAdd` (`VK_EXT_shader_atomic_float`) |
| `atomic::fetch_min`, `atomic::fetch_max` | `OpAtomicFMinEXT`, `OpAtomicFMaxEXT` | `AtomicFloat32MinMaxEXT`, `SPV_EXT_shader_atomic_float_min_max` | `shaderBufferFloat32AtomicMinMax`, `shaderSharedFloat32AtomicMinMax`, `shaderImageFloat32AtomicMinMax` (`VK_EXT_shader_atomic_float2`) |
| `c3sl::atomic_exchange`, `@atomic_load`, `@atomic_store` | `OpAtomicExchange`, `OpAtomicLoad`, `OpAtomicStore` | None | `shaderBufferFloat32Atomics`, `shaderSharedFloat32Atomics`, `shaderImageFloat32Atomics` (`VK_EXT_shader_atomic_float`) |

- The feature for the kind of memory applies: `Buffer` for GPU memory and
  buffer bindings, `Shared` for workgroup variables and the task payload,
  `Image` for texels. The Vulkan reference page says that the `Shared`
  features cover "shared and payload memory".
- `spirv-val` rejects `OpAtomicFAddEXT` without its capability. `c3slc`
  declares the capability and the extension, and lists the feature
  (section 14).
- `mem::compare_exchange` on a `float` is an error. The SPIR-V
  specification says of `OpAtomicCompareExchange`: "Result Type must be an
  integer type scalar."
- `fetch_and`, `fetch_or`, and `fetch_xor` on a `float` are errors, as in
  C3.

**Texels.** The image types get atomic methods. These are the methods of
`Image2d`; `Image3d` has the same methods with an `int[<3>]` coordinate:

```c3
fn Texel Image2d.atomic_add(self, int[<2>] coord, Texel value) @feat(C3SL);
fn Texel Image2d.atomic_max(self, int[<2>] coord, Texel value) @feat(C3SL);
fn Texel Image2d.atomic_exchange(self, int[<2>] coord, Texel value) @feat(C3SL);
fn Texel Image2d.atomic_compare_exchange(self, int[<2>] coord, Texel compare, Texel value) @feat(C3SL);
```

- The full list is `atomic_add`, `atomic_sub`, `atomic_min`, `atomic_max`,
  `atomic_and`, `atomic_or`, `atomic_xor`, `atomic_exchange`, and
  `atomic_compare_exchange`. Each returns the old texel.
- `Texel` is `uint`, `int`, or `float`. A `float` image has `atomic_add`,
  `atomic_sub`, `atomic_min`, `atomic_max`, and `atomic_exchange`, with the
  features of the table above.
- **SPIR-V.** `OpImageTexelPointer` gives a pointer to the texel, and the
  atomic instruction takes that pointer. `spirv-val` rejects this on an image
  with the format `Unknown`, which c3sl images have (section 9):
  "[VUID-StandaloneSpirv-OpImageTexelPointer-04658] Expected the Image
  Format in Image to be R64i, R64ui, R32f, R32i, or R32ui". So `c3slc`
  declares a second image heap variable with the same set and binding and
  the format `R32ui`, `R32i`, or `R32f` from the texel type. Both variables
  get the `Aliased` decoration. The Vulkan specification allows this: "If
  multiple shader variables are declared with the same set and binding
  values, and with the same underlying descriptor type, they can all be
  statically used within the same shader. However, accesses are not
  automatically synchronized, and Aliased decorations should be used"
  (chapter "Shader Interfaces").
- An image with `@Format("r32f")`, `@Format("r32i")`, or `@Format("r32ui")`
  needs no second variable: the atomic instruction uses the image itself.
  An atomic method on an image with another format is an error.
- The image format must support atomic operations
  (`VK_FORMAT_FEATURE_STORAGE_IMAGE_ATOMIC_BIT`). That is a rule for the
  host code, not for `c3slc`.

**State.** Implemented. The second image variable has the name of the
first with the suffix `_atomic`. When an entry point uses both variables,
both get `Aliased`. An entry point that only calls the atomic methods has
the second variable only. An element of an image array with an index that
is not a constant is `NonUniform`, as for the other image methods. The
reflection data lists the binding once, and lists the `float` features
(section 14). The conformance cases in
`test/data/conformance/memory_bodies.txt` call each function and method,
with GPU memory, a workgroup variable, an image, an image array, and an
image that is both read and changed. `spirv-val` accepts each one.

### 17.3 The wrapper type `Atomic{Type}`

`Atomic{Type}` of `std::atomic` becomes legal in GPU memory, in a
`@Workgroup` variable, and in the task payload:

```c3
struct Counters {
    Atomic{uint}  visible;
    Atomic{float} weight;
    uint          plain;
}

uint slot = counters.visible.add(1u);
float sum = counters.weight.add(0.5f);
uint expected = 3u;
bool swapped = counters.visible.compare_exchange(&expected, 4u);
```

- C3 declares `Atomic{Type}` as a struct with one member `data` of type
  `Type`. So its layout is the layout of `Type`. In the struct above,
  `c3c` gives the size 12 and the offset 4 for `weight`. The host needs no
  change to fill the struct.
- `Type` is `int`, `uint`, `long`, `ulong`, or `float`. `long` and `ulong`
  need the 64-bit atomics features of section 16.3, and `float` needs the
  features of section 17.2.
- The methods `load`, `store`, `add`, `sub`, `min`, `max`, `and`, `or`, and
  `xor` give the instructions of sections 16.3 and 17.2. `and`, `or`, and
  `xor` are not available on `float`, as in C3.
- `compare_exchange(&expected, desired)` has the meaning of C3. It returns
  `true` and stores `desired` when the value is equal to `expected`.
  Otherwise it stores the value in `expected` and returns `false`. `c3slc`
  writes `OpAtomicCompareExchange`, an equality test of the old value, and a
  store to `expected` when the test fails. It is an error on `float`
  (section 17.2).
- `mul`, `div`, `shl`, `shr`, `set`, and `clear` are errors. C3 builds them
  from a compare-exchange loop, as the functions that section 16.3 refuses.
- The ordering arguments have no effect, as in section 16.3.
- A read or a write of the member `data` is a plain access, with the rule of
  section 16.3.
- `c3slc` knows the type by its path `std::atomic::types::Atomic`, as it
  knows the matrix types of `std::math`. It does not read the bodies of the
  C3 macros.

**State.** Implemented. The file must import `std::atomic` or `std`. A
method call on a local pointer to an `Atomic{Type}` works on the value that
the pointer points to. An element of a read-only pointer (section 17.1) is a
copy, so an atomic method on it is an error. `c3c` accepts that call, but
the change would be lost. The generated binding names the type
`std::atomic::types::Atomic{Type}` in the layout checks. The conformance
cases in `test/data/conformance/memory_bodies.txt` call each method in GPU
memory, in a workgroup variable, in a local variable, and through a local
pointer. `test/shaders/count.c3sl` uses a shared struct with `Atomic`
members, and its binding checks the size 12 and the offset 4 of `weight`.
A task payload with an `Atomic{uint}` member was checked with `spirv-val`
by hand. `spirv-val` accepts each one.

### 17.4 A check that every invocation reaches a workgroup barrier

The SPIR-V specification says of `OpControlBarrier`: "When Execution is
Workgroup or larger, behavior is undefined unless all invocations within
Execution execute the same dynamic instance of this instruction." `c3slc`
checks this rule for `workgroup_barrier` with a uniformity analysis on the
c3sl IR.

A value is **varying** when it can be different in two invocations of one
workgroup:

- the built-in values `@GlobalInvocationId`, `@LocalInvocationId`,
  `@LocalInvocationIndex`, `@SubgroupInvocationId`, and `@SubgroupId`;
- the result of an atomic operation;
- the result of a subgroup operation, because it is the same in one
  subgroup at most;
- a value read through a varying address;
- a value computed from a varying value;
- a local variable after a store of a varying value, or after a store in a
  block that a varying condition controls;
- a parameter, when an argument for it is varying at one call or more.

All other values are **uniform**: constants, the push data, `@WorkgroupId`,
`@NumWorkgroups`, and a value read through a uniform address. A read
through a uniform address is uniform even when other invocations write that
memory, which is the usual pattern after a barrier. So the check can miss a
case, but it does not report one because of that read.

A `workgroup_barrier` call fails the check when a varying condition controls
whether the call runs: an `if`, a `switch`, or a loop condition, or a
`break`, `continue`, or `return` before the call under a varying condition.
A call of a function that reaches a `workgroup_barrier` call counts as a
barrier.

The result is a **warning** at the barrier call, with a note at the varying
condition. It is not an error, because the analysis does not know facts that
the author knows. For example, `if (id.x < 64)` is true in every invocation
of a workgroup of 64 invocations. The check does not apply to
`subgroup_barrier` (section 17.5): the SPIR-V rule is for the workgroup
scope or larger.

**State.** Implemented in `compiler/ir/uniformity.c3`. The check runs after
the lowering, on every function. It repeats its walk until no value, local
variable, parameter, or loop changes from uniform to varying, then walks
once more to report. The note is at the `if` or `switch` keyword, or at the
condition of a loop. When a loop is varying because of a `break` or
`continue`, the note is at the condition of that exit. These limits apply:

- The analysis does not follow the order of the statements in one function.
  A local variable that gets a varying value at one store is varying at
  every load.
- A `tlocal` module variable is varying in all functions after one store
  of a varying value. A workgroup variable, the task payload, and the mesh
  outputs are read as uniform.
- A call under a varying condition does not make the stores of the callee
  varying, apart from the stores through a `by_pointer` parameter.
- There is one warning for each source position. A function with more than
  one copy in the IR, one for each pointer target, gets one warning.

The unit tests in `test/unit/test_uniformity.c3` check the warning and the
note for an `if`, an early `return`, a loop condition, a local variable, a
parameter, and an atomic result, and check that a reduction loop gets no
warning. The 53 shaders of the main user, `gpu.c3l`, get no warning.

### 17.5 The subgroup barrier and the subgroup rotate operations

```c3
fn void subgroup_barrier(BarrierMemory memory = WORKGROUP) @feat(C3SL);
macro subgroup_rotate(value, uint delta) @feat(C3SL) => value;
macro subgroup_clustered_rotate(value, uint delta, uint cluster_size) @feat(C3SL) => value;
```

**`subgroup_barrier`** gives `OpControlBarrier` with the subgroup scope for
the execution and the memory, and the semantics of `workgroup_barrier`
(section 16.4). `glslang` writes the same instruction for
`subgroupBarrier()`.

- It is legal in every stage. `spirv-val` accepts it in the compute,
  vertex, and fragment stages. The stage must be in the
  `subgroupSupportedStages` property, so it belongs to the `basic` group of
  section 16.6 (VUID-RuntimeSpirv-None-06343).
- It has no reach check (section 17.4).

**`subgroup_rotate(value, delta)`** gives `OpGroupNonUniformRotateKHR` with
the subgroup scope. The `SPV_KHR_subgroup_rotate` specification defines the
result: the `value` of the invocation `((id + delta) & (size - 1)) + (id &
~(size - 1))`, where `id` is the subgroup invocation id, and `size` is the
cluster size, or the subgroup size without a cluster. `delta` must be
dynamically uniform.

- `value` has the types of the other subgroup operations (section 16.6).
- The module declares the capability `GroupNonUniformRotateKHR` and the
  extension `SPV_KHR_subgroup_rotate`. Vulkan 1.3 needs the device extension
  `VK_KHR_shader_subgroup_rotate` and the feature `shaderSubgroupRotate`. In
  Vulkan 1.4 the feature is in `VkPhysicalDeviceVulkan14Features`.
- `subgroup_clustered_rotate` also needs `shaderSubgroupRotateClustered`
  (VUID-RuntimeSpirv-shaderSubgroupRotateClustered-09566). `cluster_size`
  is a constant power of two, as for the clustered operations of section
  16.6. `spirv-val` rejects a cluster size that is not a constant: "ClusterSize
  must come from a constant instruction."
- These are device features, so they use the feature list of section 14.
  Vulkan 1.4 also reports them as subgroup operations:
  `VK_SUBGROUP_FEATURE_ROTATE_BIT` (0x200) and
  `VK_SUBGROUP_FEATURE_ROTATE_CLUSTERED_BIT` (0x400) of `vk.xml`, which
  the extension `VK_KHR_shader_subgroup_rotate` also defines. So
  `<ENTRY>_SUBGROUP_OPERATIONS` has these bits as well, and the clustered
  form sets both.

**State.** Implemented. `subgroup_barrier` also declares the
`GroupNonUniform` capability, as `glslang` does for `subgroupBarrier()`, so
that a host sees the basic group in the SPIR-V. `test/shaders/rotate.c3sl`
calls the three functions in a compute and a fragment entry point, and
`spirv-val` accepts both files. The conformance cases are in
`test/data/conformance/subgroup_bodies.txt`.

### 17.6 Shaders for devices without `shaderInt64`

A `GpuPtr` holds a 64-bit address, so every c3sl shader that uses one
declares the `Int64` capability. A shader that uses buffer bindings
(section 9.1) and no 64-bit value needs neither this build nor the feature. Vulkan 1.3 does not require `shaderInt64`. This build
is for devices without the feature; the main user, `gpu.c3l`, requires it.

**The request.** A build removes the feature from its list (section 14)
with the option `--without shaderInt64`. In that build `c3slc` writes the
32-bit form below. It never selects the form by itself.

**The 32-bit form:**

- A `GpuAddress` is a `uint[<2>]` in SPIR-V: the low half, then the high
  half, as in memory. A struct member of type `GpuAddress` or `GpuPtr` keeps
  its offset from the C3 layout, and the SPIR-V member type is the vector.
- `OpBitcast` makes a pointer from the vector. The SPIR-V specification
  allows it from version 1.5: "If either Result Type or Operand is a
  pointer, the other must be a pointer, an integer scalar, or an integer
  vector."
- `address + n` and `address - n`, where `n` is a constant or a 32-bit
  value, use `OpIAddCarry` or `OpISubBorrow` on the low half, and add or
  subtract the carry on the high half.
- `==` and `!=` between two addresses compare both halves. A test against
  zero is the common case.
- `p[i]` and `p.offset(i)` compute the address of the element: the index
  times the size of the element, added to the address. The 32-bit form
  computes the product with `OpUMulExtended` on the low halves, and adds
  the cross products of the halves to the high half. (The first version of
  this design said that these use `OpPtrAccessChain`. They did not, in
  either form.)
- A conversion from an integer of 32 bits or less to a `GpuAddress` extends
  the value with zeros, or with the sign bit for a signed integer.
- Any other `long` or `ulong` value is an error that names `shaderInt64`: a
  variable, an arithmetic operation other than the ones above, a conversion,
  and a 64-bit atomic operation. A constant expression is not an error,
  because it makes no 64-bit value in the SPIR-V.
- The SPIR-V module does not declare `Int64`, and the feature list of the
  entry points does not have `shaderInt64`.

`spirv-val` accepts a module without `Int64` that reads an address as a
`uint[<2>]` member of a push constant block, adds 4 with `OpIAddCarry`,
makes a pointer with `OpBitcast`, and reads a `float` through
`OpAccessChain`. It accepts the module with and without
`--scalar-block-layout`.

**Tests.** The conformance script runs the cases that use `GpuPtr` a second
time with `--without shaderInt64`. Each result passes `spirv-val` and has no
`Int64` capability, or is an error that names `shaderInt64`.

**State.** Implemented. `CompileOptions.without_int64` is the same option
for the compiler library. The checker gives the errors
(`compiler/check/narrow.c3`), and the writer computes each 64-bit integer
of the IR as a `uint[<2>]` (`compiler/spirv/narrow.c3`). In that build a
64-bit integer is always an address, because the checker allows no other
one. `+` and `-` use `OpIAddCarry` and `OpISubBorrow`, and `==` and `!=`
use `OpAll` and `OpAny` on the two halves. A struct in GPU memory with a
`long` or `ulong` member keeps its C3 layout: the member is a `uint[<2>]`,
and a read of the member is an error. A vector of 64-bit integers is an
error, also in a struct, because SPIR-V has no vector of `uint[<2>]`.

The matrix methods `column`, `row`, `set_column`, and `set_row` take a `usz`
in C3. Their index is less than 4, so the IR keeps an index of 32 bits or
less at 32 bits, in both builds.

The conformance script compiles every accepted case a second time.
`test/data/conformance/address_bodies.txt` has the address operations.
All accepted cases pass: 396 compile without `Int64`, and 32 give the error.
`spirv-val` checks only that the SPIR-V is valid: no test runs the 32-bit
arithmetic on a GPU, as c3sl tests need no GPU. Of the 53 shaders of
`gpu.c3l`, 36 compile without `Int64`. Most of the others convert an
address to `ulong` to compare it with zero; `address == (GpuAddress)0` is
the form that the 32-bit build accepts.
