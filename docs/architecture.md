# c3sl architecture

Status: proposal, written 2026-12-02. Nothing is implemented yet.
The companion document is the [language definition](language.md).

## 1. Purpose

c3sl (C3 Shading Language) is a shading language that uses the syntax of C3.
Its main purpose is to let the CPU program and the shader program use one
definition of each shared type, data structure, and constant.

Today a `gpu.c3l` project writes shared layouts in a `.abi` schema file. A
generator then writes a C3 file and a GLSL file from that schema. With c3sl:

- Shared declarations are in a C3 interface file (`.c3i`).
- The C3 compiler (`c3c`) and the c3sl compiler (`c3slc`) read the same file.
- Shaders are `.c3sl` files. One file can hold the entry points of many
  stages: vertex, fragment, compute, mesh, task, and the ray tracing stages.

The targets are C3 0.8.6, SPIR-V 1.6, and Vulkan 1.3 with the extensions that
`gpu.c3l` uses.

## 2. Summary of the design

| # | Subject | Choice |
|---|---|---|
| 1 | Shared declarations | Plain C3 in a `.c3i` file. Both compilers read it. No generated copy exists. |
| 2 | Layout | The C3 layout is the only layout. `c3slc` writes the same offsets into SPIR-V. The Vulkan layout rules only validate the result. The default check is `scalar`; `std430` is a build option. |
| 3 | Syntax | No new grammar. A `.c3sl` file is valid C3, and `c3c` can check its types. Shader attributes are C3 user attributes (`attrdef`). |
| 4 | Code generation | `c3slc` writes SPIR-V itself. There is no GLSL step. Shokado can become a second backend later. |
| 5 | Implementation | `c3slc` is written in C3, as a library with a small command-line program. |
| 6 | `gpu.c3l` conventions | Root pointers, the texture heaps, and the push header are c3sl library code that `gpu.c3l` ships. The compiler knows only Vulkan. |
| 7 | Output | One SPIR-V file for each entry point. One generated C3 file for each shader module embeds those files and checks the layout. |
| 8 | Vector and matrix types | C3 vectors and the matrix types of `std::math`. The support library only gives them short names. The host and the shader use the same types. |
| 9 | GPU pointer | `GpuPtr{Type}` is a C3 struct with one member, the `GpuAddress`. A shader reads and writes GPU memory through its methods and index operators. |
| 10 | Shared memory | A `tlocal` variable has one copy for each invocation. A `@Workgroup` variable is shared by the invocations of one workgroup. The atomic operations are the ones of the C3 standard library. Their target can be one struct member in GPU memory, with no byte offset. |

Section 14 records each decision and its status.

## 3. Facts the design rests on

Each fact below was measured or read during the design work. The C3 tests ran
on windows-x64 with `c3c` 0.8.5_1 and again with `c3c` 0.8.6.

### 3.1 C3 lays out a vector like an array

| Type | Size | Alignment |
|---|---:|---:|
| `float[<2>]` | 8 | 4 |
| `float[<3>]` | 12 | 4 |
| `float[<4>]` | 16 | 4 |
| `double[<3>]` | 24 | 8 |
| `float[<4>][4]` | 64 | 4 |
| `struct { float x; float[<4>] v; }` | 20 | 4 (`v` is at offset 4) |
| `struct { float[<3>] n; float w; }` | 16 | 4 (`w` is at offset 12) |
| `struct { ulong a; uint n; }` | 16 | 8 (4 bytes of tail padding) |

A vector has the alignment of its element. This is the same alignment rule as
the Vulkan *scalar block layout*. It is not the std430 rule, where a
`float[<4>]` needs an alignment of 16.

### 3.2 What a C3 interface file can contain

- A `.c3i` file cannot contain function bodies. `c3c` reports
  `An interface file may not contain function bodies.` Shared data goes in
  `.c3i` files. Shared functions need ordinary `.c3` files.
- User attributes are declared with `attrdef`. Their names must start with an
  uppercase letter (`attrdef @vertex` is an error; `attrdef @Vertex` is
  correct). An attribute can carry a `@tag` and can be built from other user
  attributes.
- User attributes are legal on types, struct members, functions, function
  parameters, and global variables.
- A generic struct compiles (`struct GpuPtr <Pointee> { GpuAddress address; }`),
  also as an `inline` struct member. So does a generic distinct type.
- A method without a body is legal in a `.c3i` file, also on a generic struct
  and also as an index operator: `@operator([])`, `@operator([]=)`, and
  `@operator(&[])`.
- With `[]` and `[]=` only, C3 rejects a store to one member of an element
  (`ptr[i].range = 3.0f`). With `&[]` declared too, C3 accepts it. C3 never
  accepts a store to a member of a function result (`ptr.load().range = 3.0f`).
- C3 has no function overloading. Two methods with one name and different
  parameters give the error `This method is already defined`.
- A declaration with `@feat(C3SL)` does not exist for `c3c` unless the build
  sets the feature flag (`-D C3SL`). A host call of such a method is a compile
  error.
- C3 instantiates together all generics of one module that use the same
  parameter name. Unrelated generic types in the support library must
  therefore use different parameter names.
- The example shared file in the language definition compiles with `c3c`
  0.8.6 against the real `gpu` module. The example shader files pass the C3
  type checker with no error, with the feature flag `C3SL`.

### 3.3 The standard matrix types match the GPU form

These facts are from the `std::math` source of C3 0.8.6 and from a test
program:

| Type | Size | Alignment | Storage |
|---|---:|---:|---|
| `Matrix2f` | 16 | 4 | column by column |
| `Matrix3f` | 36 | 4 | column by column |
| `Matrix4f` | 64 | 4 | column by column |
| `Matrix4` (`double`) | 128 | 8 | column by column |

- The storage has been column by column since C3 0.7.11. A translation is in
  the floats 12 to 14, as in a GLSL `mat4`.
- `matrix * vector` treats the vector as a column, as GLSL does. The types
  already have the operators `*`, `+`, `-`, and `==`.
- `matrix::perspective` and `matrix::ortho` use a depth range of 0 to 1, as
  Vulkan does.
- `Matrix4f` has the size and the alignment of `float[<4>][4]`. A struct with
  a `Matrix4f` member has the same layout as with a GLSL `mat4` under the
  scalar block layout.
- Two modules can declare an alias with the same name. A file that imports
  both modules must use the name with a module prefix, even when both
  aliases name the same type. Without the prefix, `c3c` 0.8.6 reports "The
  alias 'Vec4f' is defined in both 'liba' and 'libb'". I checked this on
  2026-12-04 with two direct aliases of `float[<4>]`, and with one alias of
  the other. The first draft of this section said the opposite; that was
  wrong for `c3c` 0.8.6.

### 3.4 SPIR-V accepts the C3 layout

I wrote by hand the SPIR-V that `c3slc` would produce for a small program and
checked it with `spirv-val` from Vulkan SDK 1.4.357, for the Vulkan 1.3
environment:

- One module with a compute, a vertex, and a fragment entry point is valid.
- A 64-bit integer from the push constant block, converted to a physical
  pointer, is valid. So is a pointer to a plain `float` with 64-bit address
  arithmetic.
- A struct with a 4x4 matrix at offset 28 (the C3 layout) is valid with the
  `scalarBlockLayout` feature. Without that feature the validator reports
  `member 4 at offset 28 is not aligned to 16`.

### 3.5 `gpu.c3l` today

- A pipeline is created from SPIR-V bytes and an entry point name
  (`ShaderDesc.spirv`, `ShaderDesc.entry_point`). `gpu.c3l` finds the entry
  point by name, so one SPIR-V module can supply several entry points.
- `gpu.c3l` creates one Vulkan shader module for each shader field of a
  pipeline description. Two fields with the same bytes give two Vulkan
  shader modules.
- Before it creates a Vulkan shader module, `gpu.c3l` reads the capability
  list of the whole SPIR-V module. It rejects the module with
  `UNSUPPORTED_FEATURE` if the device lacks an optional capability. Today it
  tests `ClipDistance` and `SampleRateShading`.
- Shader data is reached through a *root pointer*: a 64-bit GPU address in
  the push constant block. The block starts with a fixed header: one address
  for compute and ray tracing, two addresses for graphics and mesh. Pipeline
  creation rejects a block that does not declare every header member as a
  flat unsigned 64-bit integer.
- Textures, samplers, and acceleration structures are in arrays at fixed
  bindings of descriptor set 0. Shaders use indices stored in root data.
  Pipeline creation rejects any other set.
- There are no vertex input attributes. A vertex shader reads vertex data
  through the root pointer.
- The required device features include 64-bit integers, buffer device
  address, runtime descriptor arrays, and non-uniform indexing. They do not
  include `scalarBlockLayout`.
- The `.abi` generator rejects implicit padding and tells the author which
  `_padN` fields to add. Its documentation says to avoid `vec3`.

### 3.6 Shokado today

Shokado is at version 0.1.0-alpha, released on 2026-11-30. It is a C library
with no dependencies and an MIT license. It has an IR with a public builder, a
verifier, a linker, an optimizer, and code generators for SPIR-V, DXIL, Metal
AIR, and GLSL. I read its source at commit `65aabf7`.

It cannot generate the shaders that `gpu.c3l` needs today:

- It has no physical pointers. The SPIR-V generator uses only the `Uniform`
  and `StorageBuffer` storage classes. Its roadmap lists "References in
  structs" under "Later".
- It has no push constants.
- Its stages are vertex, fragment, and compute. Its roadmap lists "Task and
  mesh stages" and "Ray tracing" under "Later".
- It assigns descriptor sets itself: buffers in set 0, textures in set 1,
  samplers in set 2, stored handles in set 3. `gpu.c3l` rejects every set
  except set 0.
- Its bytecode is tied to the exact build of the library.

## 4. System overview

```mermaid
flowchart LR
    C3I["shared .c3i files"] --> C3C["c3c"]
    C3I --> SLC["c3slc"]
    HOST[".c3 host code"] --> C3C
    SL[".c3sl shader files"] --> SLC
    LIB["c3sl.c3l support library"] --> C3C
    LIB --> SLC
    SLC --> SPV[".spv files"]
    SLC --> BIND["generated .c3 binding"]
    SPV --> BIND
    BIND --> C3C
    C3C --> APP["application"]
    APP --> GPU["gpu.c3l pipeline creation"]
```

The parts are:

- **`c3sl.c3l`**, the support library. It is a small C3 library with the
  module `c3sl`. It declares the shader attributes, the typed GPU pointer
  `GpuPtr{Type}`, the resource types, and short names for the vector and matrix
  types. Both compilers read it. For `c3c` it makes the shared files compile.
  For `c3slc` it is the list of built-in declarations.
- **`c3slc`**, the compiler. It is a C3 library plus a command-line program.
  It reads `.c3sl` and `.c3i` files and writes SPIR-V.
- **The `gpu::shader` module**, shipped by `gpu.c3l` and written in c3sl. It
  replaces the files in `include/shaders/*.glsl`. It declares the heap
  bindings, the push header structs, and the sampling functions. Until the
  migration of `gpu.c3l`, this module is on the local migration branch of
  `gpu.c3l` (section 10.1).
- **A Shokado backend**, later and optional. See section 6.

## 5. Compiler pipeline

```mermaid
flowchart TD
    A["1. Find modules"] --> B["2. Parse"]
    B --> C["3. Check"]
    C --> D["4. Lower to c3sl IR"]
    D --> E["5. Write SPIR-V"]
    C --> F["Layout check lines"]
    E --> G["Binding file, reflection, dependency file"]
    F --> G
```

1. **Find modules.** `c3slc` takes the shader files to compile and a list of
   search directories. It indexes every `.c3sl` and `.c3i` file by the name on
   its `module` line. A shared `.c3` file is an input: the command line names
   it, because a library keeps its host code in `.c3` files. `c3slc` searches
   each directory and its subdirectories. It does not read the
   `manifest.json` of a `.c3l` library: the `sources` list of a manifest
   names the files that `c3c` compiles for the host, and shader library code
   such as `gpu/shader/heap.c3sl` of `gpu.c3l` is not in that list. A build
   names the library folder (`-I lib/c3sl.c3l`) or the folder of its shader
   modules (`-I gpu`). An `import` resolves against this index, with the C3 rule
   that an import includes sub-modules. An `import` also resolves to a module
   that an input file declares.
2. **Parse.** The parser accepts the C3 grammar for the constructs that c3sl
   supports. A top-level declaration that c3sl does not support (for example a
   function that returns an optional) is kept as a *host-only* symbol and its
   body is skipped. This lets a shader import a real library interface such as
   `gpu.c3i`. The parser reads function bodies in `.c3sl` files and in shared
   `.c3` files. The tree keeps the first syntax error of a body in a `.c3`
   file, and the checker reports it only when a shader calls the function, so
   an unused host function there can use any C3 feature. `c3slc --dump-tree`
   writes the tree of one file.
3. **Check.** This stage resolves names, checks types with the C3 conversion
   rules, evaluates constants, makes each generic instance, and reads the
   attributes. It then checks each entry point against its stage, computes the
   C3 layout of every type that reaches GPU memory, validates that layout, and
   collects the Vulkan features that each entry point needs. A use of a
   host-only symbol is an error here. The checker keeps the facts of each
   expression in one table for each file. An instance of a generic function
   has its own table, because each instance gives the same expressions other
   types; the lowering stage reads that table for that instance.
4. **Lower to c3sl IR.** The c3sl IR is the intermediate form of the
   compiler. It is typed and structured: a function body is a tree of blocks,
   `if` regions, loop regions, and `switch` regions. There is no jump to a
   label. Local variables are memory slots with explicit load and store
   operations. Methods are plain functions, generic code is already
   instantiated, and bitstruct fields are shift and mask operations. The
   lowering reports the errors that show only in the copy of a function for
   one pointer target (section 5), such as a read of a mesh output through a
   pointer. Then a uniformity analysis on the IR warns at a
   `workgroup_barrier` call that a varying condition controls (language,
   section 17.4). `c3slc --check` runs the stages up to this one and writes
   no file.
5. **Write SPIR-V.** The writer turns the c3sl IR into a SPIR-V 1.6 binary. A
   region of the IR maps to one SPIR-V selection or loop construct. A local
   variable maps to an `OpVariable` with the `Function` storage class. The
   writer adds an `Aligned` operand to each load and store through a physical
   pointer. The writer runs one time for each entry point. Each output holds
   only the functions, the types, and the global variables that the entry
   point reaches.

The c3sl IR is the boundary between the front end and code generation. Its
shape is close to the Shokado IR, which also has structured control flow.
That keeps a later Shokado backend a direct translation.

`c3slc` does not optimize in the first version. Graphics drivers optimize
SPIR-V when they build a pipeline. A build can also run `spirv-opt` on the
output as a separate step.

### The c3sl IR

A function of the IR has *slots*, *values*, and *blocks*:

- A **slot** is a local variable or a parameter. It has a type and is
  memory: a load reads it, and a store writes it. A path of member and
  element indexes selects a part of a slot.
- A **value** is the result of one instruction, such as an addition, a load,
  or a call. Each value has a type and is written one time. A value is used
  only in its own block or in a block nested in it. A value that two paths of
  control flow make goes through a slot.
- A **block** is a list of items. An item is an instruction, an `if` region,
  a loop region, a switch region, `break`, `continue`, `nextcase`, or
  `return`. An `if` region has a condition and one or two blocks. A loop
  region has a condition block, a body block, and a continue block, and an
  optional condition at the end of the continue block for `do`-`while`. A
  switch region has an integer selector, a table of selector values and
  bodies, and one block for each body, in source order. `nextcase` ends a
  body and goes on to the next body. The lowering stage expands `foreach`
  into a loop region and copies each `defer` statement to each exit of its
  scope, so the IR has neither.

The types are the types of the checker. The lowering stage makes these
decisions, so the SPIR-V writer does not see them:

- A `GpuPtr` is a 64-bit unsigned value. `ptr[i]` computes the address of
  element `i`. Only the selected part of an element is read or written:
  `ptr[i].a.y = 1` writes one value at the address of `y`. A write through a
  swizzle of more than one component writes each component.
- `&&`, `||`, and `?:` evaluate only the operands that C3 evaluates. Each
  becomes an `if` region that writes a slot.
- A local without an initializer starts at zero, as in C3.
- Implicit conversions are explicit instructions.
- A module variable is a *global* of the IR module. `GLOBAL_LOAD` and
  `GLOBAL_STORE` read and write it, with a path as for a slot.
- An atomic operation on GPU memory is `GPU_ATOMIC`, and on a workgroup
  variable it is `GLOBAL_ATOMIC`. On memory that one invocation sees, it is a
  plain read and write. A barrier is `BARRIER`.
- A local pointer is resolved to its target. A function with a pointer
  parameter has one copy for each form of target (see "Module variables and
  local pointers").
- An entry point lists its inputs and outputs in `Function.io`, one item for
  each built-in or `@Location` value, with the parameter and the member that
  it belongs to. `INPUT` reads a parameter, and `return` in an entry point
  writes the outputs. `c3sl::discard()` is `DISCARD`, and `ddx`, `ddy`, and
  `fwidth` are `DERIVATIVE`.
- A resource module variable is a global of the kind `RESOURCE`, with its
  set and binding. `RESOURCE` loads a resource or an element of an array of
  them, and marks a non-uniform index. `RESOURCE_METHOD` is a built-in
  method of a resource, such as `sample`.
- `MATH` is a math function that has one SPIR-V instruction (language,
  section 13). The lowering writes the other math functions, such as
  `lerp`, with plain operations.
- A matrix (language, section 4.2) uses the plain operations `ADD`, `SUB`,
  `MUL`, `NEG`, `EQ`, and `NE`. The writer chooses the SPIR-V instruction by
  the operand types: `OpMatrixTimesMatrix`, `OpMatrixTimesVector`, or
  `OpMatrixTimesScalar` for `*`, and one instruction for each column for the
  others. A matrix element is two steps of a path: the column, then the
  row. `transpose`, `determinant`, and `c3sl::inverse` are `MATH`. The
  lowering writes `column`, `row`, `set_column`, and `set_row` with
  `EXTRACT` and `CONSTRUCT`, or with a temporary variable when the index is
  not a constant.

`c3slc --dump-ir` writes the IR of each function.

### SPIR-V types for GPU memory

Vulkan does not allow explicit layout decorations (`Offset`, `ArrayStride`)
on the type of a variable in `Function` storage. `spirv-val` reports
`VUID-StandaloneSpirv-None-10684` for such a variable. So the writer makes
two SPIR-V types for each struct and each array: one with the C3 layout for
GPU memory and the push block, and one without decorations for values and
local variables. `OpCopyLogical` converts between them after a load from GPU
memory and before a store. I checked both facts with `spirv-val` for Vulkan
1.3 and the scalar block layout.

A matrix type has one form. A struct member in the explicit layout that is a
matrix, or an array of matrices, has the decorations `ColMajor` and
`MatrixStride`, with the size of one column as the stride. A pointer to a
bare matrix in `PhysicalStorageBuffer` needs no decoration: `spirv-val`
accepts a load and a store through it, with and without the scalar block
layout.

A load or a store in GPU memory converts the address with
`OpConvertUToPtr`. It has the `Aligned` operand with the alignment that the
checker knows for that address.

Every module uses the `PhysicalStorageBuffer64` addressing model. The
`VK_VERSION_1_3` block of `vk.xml` requires the `bufferDeviceAddress`
feature, so this costs nothing. A `GpuPtr` is a 64-bit integer, so most
modules also declare the `Int64` capability. Vulkan 1.3 does not require
`shaderInt64`, but `gpu.c3l` refuses a device without it
(`gpu/internal/vk/device.c3`). A build with `--without shaderInt64` writes
the form for devices without that feature (language definition, section
17.6): an address is a `uint[<2>]`, and `OpBitcast` makes the pointer.

### Module variables and local pointers

A `tlocal` variable maps to an `OpVariable` with the `Private` storage class.
A `@Workgroup` variable maps to one with the `Workgroup` storage class, and
it gets a zero initializer unless it has `@noinit`.

The output slices of a mesh shader and the task payload (language, section
8.4) are parameters in the source, but the checker makes each one a module
variable of its entry point. A local pointer to them, and a function that
receives one, then work as for any module variable. The payload maps to an
`OpVariable` in the `TaskPayloadWorkgroupEXT` storage class. An output slice
maps to more than one `Output` variable: one array of a `Block` struct for
the built-in members, and one array for each `@Location` member. A load or a
store of a whole element, or of the whole slice, becomes one access for each
member. This is the structure that `glslc` writes for `GL_EXT_mesh_shader`,
and `spirv-val` accepts it for Vulkan 1.3.

SPIR-V has a different pointer type for each storage class. c3sl has one
pointer type. The lowering stage therefore resolves each local pointer to its
target. I checked these facts with `spirv-val` for Vulkan 1.3:

- A pointer to one member in GPU memory is valid as a function argument.
- A pointer to a whole variable is valid as a function argument.
- A pointer to a part of a variable is not valid as a function argument.
- An atomic instruction is valid on a workgroup variable, on the task
  payload, and on GPU memory. It is not valid on a `Private` variable or a
  `Function` variable.
- A workgroup variable is valid with a zero initializer and not valid with
  another initializer.

So `c3slc` compiles a function with a pointer parameter one time for each
form of target that its callers pass. A form is the kind of memory, the type
of the target, the variable, and the path of indexes and members to the
target. A constant index is part of the form; an index that is computed at
run time is not. Each copy receives its targets as follows:

| Target | What the copy receives |
|---|---|
| GPU memory | The address, as a `ulong`. The copy reads and writes through it as through a `GpuPtr`. |
| A module variable | Nothing for the variable: the copy names it. The computed indexes are plain arguments. |
| A local variable or a parameter | A pointer to the whole variable, and the computed indexes as plain arguments. |

A pointer variable in a function body is resolved in the same way. It has no
memory of its own: each use of it reads or writes its target. In the IR, a
copy is a separate function. A parameter that receives a whole variable is
marked "by pointer". For memory that only one invocation can see, an atomic
operation becomes a load and a store.

A `RayQuery*` parameter uses the same rule. A ray query is always a whole
local variable, so the copy receives the pointer to the `OpTypeRayQueryKHR`
variable of the caller. A ray query method passes this pointer to its
instruction (language, section 8.6).

### Stage table

The front end and the IR do not contain code for a specific stage. One table
describes each stage: its attribute, its SPIR-V execution model, the built-in
values it can use, and the SPIR-V capability and extension it needs. A new
stage is a new row plus its built-in functions.

| Attribute | SPIR-V execution model | Needs |
|---|---|---|
| `@Vertex` | `Vertex` | `ClipDistance` or `DrawParameters` capability for those built-in values |
| `@Fragment` | `Fragment` | `SampleRateShading` or `Geometry` capability for some built-in values (language, section 8.2) |
| `@Compute` | `GLCompute` | |
| `@Task`, `@Mesh` | `TaskEXT`, `MeshEXT` | `MeshShadingEXT` capability and `SPV_EXT_mesh_shader`; a fragment input with `@PerPrimitive` needs them too |
| `@RayGeneration`, `@Miss`, `@ClosestHit`, `@AnyHit`, `@Intersection`, `@Callable` | the six `...KHR` models | `RayTracingKHR` capability and `SPV_KHR_ray_tracing` (language, section 8.5) |
| ray query calls in any stage | not a stage | `RayQueryKHR` capability and `SPV_KHR_ray_query` |

## 6. Backend decision

| Criterion | Own SPIR-V writer | GLSL text, then `glslc` | Shokado |
|---|---|---|---|
| Exact C3 offsets in nested structs | Yes | No. GLSL takes an explicit offset only on a block member, not on a member of a nested struct. | Not applicable today |
| Physical pointers (the root pointer model) | Yes | Yes, through `buffer_reference` blocks | No |
| Push constants | Yes | Yes | No |
| Mesh and ray tracing stages | Yes, one table row each | Yes | No |
| No external compiler; can be embedded | Yes | No, needs glslang | Yes |
| Targets other than Vulkan | No | OpenGL | Direct3D 12, Metal, OpenGL |
| Optimizer | No (driver or `spirv-opt`) | No | Yes |
| Risk | The SPIR-V specification is stable and `spirv-val` checks every output | Low | Alpha release, changing fast |
| Work | Medium | Small | Small after the gaps close |

**Recommendation: write SPIR-V directly.** Three reasons decide this:

1. The main purpose is layout sharing. Only direct SPIR-V lets `c3slc` place
   every member at the offset that C3 uses.
2. The `gpu.c3l` shader model is built on physical pointers and a push
   constant header. SPIR-V has both as basic features.
3. The compiler has no dependency on another tool. It can be linked into a
   C3 program to compile shaders at run time.

**Shokado stays a planned second backend.** It becomes useful when it has
physical pointers and push constants. Then it gives c3sl an optimizer and
the Direct3D 12 and Metal targets for the stages it supports. Shokado is a
single C header, so a C3 binding is simple. Watch these items on its roadmap:
"References in structs", "Task and mesh stages", and "Ray tracing".

**A GLSL backend is not planned.** It cannot keep exact offsets, and it keeps
the dependency on glslang.

## 7. Layout sharing

The [language definition](language.md#5-layout) gives the full rules. In short:

1. `c3slc` computes the layout of each shared type with the C3 rules. It does
   not have a layout of its own.
2. `c3slc` writes those offsets, array strides, and matrix strides into
   SPIR-V as explicit decorations.
3. A *validation profile* then checks that Vulkan accepts the layout. The
   profile is a build option:
   - `scalar` is the default. It accepts every C3 struct that is not
     `@packed`. An entry point needs the `scalarBlockLayout` device feature
     only when one of the types it uses does not pass the `std430` rules.
     `c3slc` records this for each entry point.
   - `std430` accepts only the layouts that the default Vulkan rules allow.
     It needs no device feature. It reports the member, the offset, and the
     padding that fixes the problem, as the `.abi` generator does today. A
     project that must run without the device feature uses this profile.

   The two profiles are one mechanism. `scalarBlockLayout` is one of the
   device features that a build can allow (language definition, section 14).
   The `std430` profile is a build that does not allow it.
4. `c3slc` writes the offsets it computed as `$assert` lines in the generated
   C3 binding file. If the model in `c3slc` and the real layout in `c3c` ever
   differ, the host program does not compile.

## 8. Outputs

For each shader module `c3slc` writes:

- **`<module>.<entry>.spv`**: one SPIR-V file for each entry point.
  `<module>` is the last part of the module name. `<entry>` is the name of the
  function. The file holds one entry point and only the code and the types
  that this entry point reaches. It declares only the capabilities that this
  entry point needs. With the option `-g`, the file also holds source line
  information (see below).
- **`<module>.c3`**: one generated C3 file with the same module name as the
  shader. For each entry point it embeds the SPIR-V with `$embed`, declares
  the entry point name, says whether the entry point needs
  `scalarBlockLayout`, lists the groups of subgroup operations that it
  needs, and declares its reflection data (below). It also holds the layout
  `$assert` lines. This file has no declarations of shared types; those stay
  in the `.c3i` file.
- **A dependency file**, so a build tool can tell when a shader is stale.

Today `c3slc` writes the SPIR-V files and the generated binding. The option
`-o <dir>` names the directory for them; the default is the current
directory. The dependency file does not exist yet.

**Reflection data.** The binding has one constant `<ENTRY>_REFLECTION` for
each entry point. Its type is `c3sl::EntryReflection`, which the support
library declares in `reflection.c3`, a host file that `c3slc` does not read:

```c3
module c3sl;

struct ReflectedBinding {
    uint set;
    uint binding;
    uint count;
    uint descriptor_type;
}

struct EntryReflection {
    uint stage;
    uint[3] local_size;
    uint push_size;
    uint workgroup_memory_size;
    uint subgroup_operations;
    DeviceFeatures features;
    bool needs_scalar_block_layout;
    ulong layout_hash;
    ReflectedBinding[] bindings;
}
```

- `stage` is the `VkShaderStageFlagBits` value of the stage.
- `local_size` is the workgroup size of a compute, task, or mesh entry
  point, and zero for the other stages.
- `push_size` is the size of the push block, or 0 when the entry point has
  none.
- `workgroup_memory_size` is the sum of the sizes of the workgroup
  variables that the entry point uses.
- `subgroup_operations` and `needs_scalar_block_layout` have the values of
  the two constants above.
- `features` lists the optional device features that the SPIR-V needs. Its
  type is the bitstruct `c3sl::DeviceFeatures`, with one `bool` member for
  each feature (language definition, section 14). The binding names the
  members that are set, as in `{ .shader_int64 = true }`, and leaves out the
  field when none is set.
- `bindings` has one element for each `@Binding` variable that the entry
  point uses, in the order of the set and then the binding. `count` is the
  length of a resource array, 1 for one resource, and 0 for an array without
  a length. `descriptor_type` is a `VkDescriptorType` value: `SAMPLER` (0)
  for a sampler, `SAMPLED_IMAGE` (2) for a texture, `STORAGE_IMAGE` (3) for
  an image, and `ACCELERATION_STRUCTURE_KHR` (1000150000) for an
  acceleration structure. The values come from `vulkan_core.h` of the
  Vulkan SDK 1.4.357.
- `layout_hash` identifies the layout of the shared structs that the entry
  point uses in GPU memory: the structs that get a layout check (below). It
  is the 64-bit FNV-1a hash of a text with one block for each struct, in the
  order of their full names. A block has a line with the full name of the
  struct and its size, then a line for each member with its offset, its
  type, and its name. A struct of a shader file is not in the text, because
  the host cannot see it.

`gpu.c3l` also reads the capabilities from the SPIR-V (section 10), so it
does not need `features`. The field is for a host that does not parse the
SPIR-V, and it separates the features that share one capability: one
`Int64Atomics` capability can need `shaderBufferInt64Atomics`,
`shaderSharedInt64Atomics`, or both.

**Source line information.** With `-g`, as with `c3c -g`, each SPIR-V file
holds the core SPIR-V debug instructions, so a tool such as a graphics
debugger can show the source of an instruction:

- one `OpString` with the path of each source file that has code in the
  entry point: the shader file, and each shared `.c3i` or `.c3` file whose
  functions it calls;
- one `OpSource` for each such file, with the full source text. SPIR-V has
  no language number for C3, so the language is `Unknown` (0). A text that
  does not fit in one instruction continues in `OpSourceContinued`
  instructions;
- an `OpLine` with the line and the column of the first token of each
  statement, before the first instruction of the statement. The return at
  the end of a function has the line of its closing brace.

The opcodes come from `spirv.core.grammar.json` of the Vulkan SDK. Without
`-g` the file has none of these instructions. `scripts/check_conformance.py`
compiles each case with `-g`, and `spirv-val` accepts the result. The richer
`NonSemantic.Shader.DebugInfo.100` instructions (local variables, types,
and scopes) are not planned yet.

For example, `triangle.c3sl` declares `module demo::triangle;` and has the
entry points `vertex` and `fragment`. It imports the shared file
`triangle.c3i`. `c3slc` writes `triangle.vertex.spv`, `triangle.fragment.spv`,
and one `triangle.c3` binding. The shared `.c3i` file produces no output of
its own. Two modules of one build whose names end in the same word are an
error, unless the build asks for full names (`demo.triangle.vertex.spv`).

### Why one file for each entry point

A SPIR-V module declares its capabilities one time, for all its entry points.
Vulkan accepts a module only if the device supports every capability that the
module declares (rule `VUID-VkShaderModuleCreateInfo-pCode-08740`). `gpu.c3l`
applies the same test to the whole module (section 3.5).

In a combined module, one entry point that needs an optional feature
therefore blocks all the other entry points on a device without that feature.
Some examples:

- a mesh shader and the vertex shader that replaces it on older devices;
- a ray tracing stage beside a compute shader;
- a fragment shader that uses a ray query for shadows, and a variant that
  does not;
- a vertex shader that writes `@ClipDistance`, and a variant that does not.

The last two examples have no mesh stage and no ray tracing stage. A rule
that splits the output by the kind of stage does not cover them. One file for
each entry point covers every case with one rule. The list of output files
also depends only on the names of the entry points, so a build tool can know
it in advance.

The cost is small:

- Code and type declarations that several entry points share are written
  into each file. The total size is larger.
- There are more files. Host code does not see them, because it uses the
  constants of the generated binding.
- Loading does not change. `gpu.c3l` already creates one Vulkan shader module
  for each shader field of a pipeline description.

The SPIR-V writer can still put several entry points into one module (section
3.4 shows that such a module is valid). A combined output can become an
option later if a use for it appears.

### The generated binding

A generated binding looks like this. `c3c` 0.8.6 compiles this form, and the
constants fit the fields of the real `gpu::ShaderDesc`.

```c3
// Generated by c3slc from scene_pass.c3sl - do not edit.
module demo::scene_pass;
import c3sl, demo::scene, std::math;

const ZString VERTEX       = "vertex";
const char[*] VERTEX_SPIRV = $embed("scene_pass.vertex.spv");
const bool    VERTEX_NEEDS_SCALAR_BLOCK_LAYOUT = true;
const uint    VERTEX_SUBGROUP_OPERATIONS = 0x0;

const ZString FRAGMENT       = "fragment";
const char[*] FRAGMENT_SPIRV = $embed("scene_pass.fragment.spv");
const bool    FRAGMENT_NEEDS_SCALAR_BLOCK_LAYOUT = true;
const uint    FRAGMENT_SUBGROUP_OPERATIONS = 0x0;

const ZString COMPUTE       = "compute";
const char[*] COMPUTE_SPIRV = $embed("scene_pass.compute.spv");
const bool    COMPUTE_NEEDS_SCALAR_BLOCK_LAYOUT = false;
const uint    COMPUTE_SUBGROUP_OPERATIONS = 0x5;
const c3sl::EntryReflection COMPUTE_REFLECTION = {
    .stage                     = 0x20,
    .local_size                = { 64, 1, 1 },
    .push_size                 = 16,
    .workgroup_memory_size     = 0,
    .subgroup_operations       = 0x5,
    .features                  = { .shader_int64 = true },
    .needs_scalar_block_layout = false,
    .layout_hash               = 0x8c3f6a1d02b47e95,
    .bindings                  = {
        { .set = 0, .binding = 0, .count = 0, .descriptor_type = 2 },
    },
};

$assert demo::scene::Material::size == 44;
$assert $reflect(demo::scene::Material.emissive).offset == 16;
$assert demo::scene::FrameRoot::size == 96;
$assert $reflect(demo::scene::FrameRoot.vertices).offset == 64;
$assert std::math::matrix::Matrix4x4{float}::size == 64;
$assert $reflect(std::math::matrix::Matrix4x4{float}.m10).offset == 4;
```

The feature constant has its own value for each entry point. In this example the
compute entry point reads only `AnimateRoot` and `Light`. Both pass the
`std430` rules, so its constant is `false`. The last two `$assert` lines guard
the storage order of the standard matrix type. Each entry point has a
`<ENTRY>_REFLECTION` constant; the example shows only the one of `compute`,
and its layout hash is an example value.

`c3slc` writes the binding with these rules:

- A type name has the full module path, such as
  `demo::scene::Material`, so two modules whose names end in the same word
  cannot clash. The binding imports each module that it names, and `c3sl`
  for the type of the reflection data.
- `$embed` finds the SPIR-V file next to the binding file. I checked with
  `c3c` 0.8.6 that `$embed` resolves a path from the directory of the file
  that contains it, not from the current directory.
- An entry point *uses* a type when it reads or writes the type in GPU
  memory (through `ptr[i]`, `ptr.load()`, or `ptr.store()`) in its own body or
  in a function that it calls, or when the type is its push block. A layout
  check goes in for each struct that a used type holds, with its members,
  except a struct of a shader file, which the host cannot see, and `GpuPtr`,
  which the support library owns.
- `<ENTRY>_NEEDS_SCALAR_BLOCK_LAYOUT` is `true` when a used type does not
  pass the `std430` rules (language, section 5.2). For a type that the entry
  point indexes as `ptr[i]`, its size must also be a multiple of its `std430`
  alignment.
- `<ENTRY>_SUBGROUP_OPERATIONS` holds the `VkSubgroupFeatureFlagBits` of the
  subgroup operations that the entry point and the functions that it calls
  use (language, section 16.6). It is `0x0` when the entry point uses none.
  In this example the compute entry point calls `subgroup_add`, which needs
  the basic and arithmetic groups (`0x1 | 0x4`).

The feature rule is conservative. `spirv-val` checks the layout only of a
struct type that the SPIR-V declares. `c3slc` reads one member at a time
where it can, so it often declares no struct type. For example,
`test/shaders/histogram.c3sl` reads a `Sample` with a member at offset 4.
Its constant is `true`, but `spirv-val --target-env vulkan1.3` accepts its
SPIR-V without `--scalar-block-layout`. A narrower rule needs the alignment
rules of the Vulkan specification for physical pointers. That check is not
done yet.

## 9. Build and load paths

**At build time (first).** The project runs `c3slc` before `c3c`. The C3
project file can do this with an `exec` entry or a `prepare` target; both
need `c3c --trust=full`. C3 0.8.6 adds `depends-on` between targets and
environment variables for `exec`. The exact project file is not tested yet.
The host code imports the generated binding and passes the bytes to
`gpu.c3l`:

```c3
import demo::scene_pass;

gpu::GraphicsPipelineDesc desc = {
    .vertex_shader   = { .spirv = scene_pass::VERTEX_SPIRV[..],   .entry_point = scene_pass::VERTEX },
    .fragment_shader = { .spirv = scene_pass::FRAGMENT_SPIRV[..], .entry_point = scene_pass::FRAGMENT },
    .color_formats   = color_formats[..],
};
```

Each shader description can also pass the reflection data of its entry
point, as `.reflection = &scene_pass::VERTEX_REFLECTION`. Pipeline creation
then takes `needs_scalar_block_layout` from it, and compares the stage, the
workgroup size, the push block size, and the bindings with the SPIR-V
(section 10).

**At run time.** This path is for shader reload during development. The
program compiles `.c3sl` source while it runs, so it also needs the shader
files and the shared `.c3i` files at run time.

- The c3sl repository has the library `lib/c3slc.c3l`. Its manifest
  provides the module `c3slc` from the folder `compiler`, and it depends on
  the support library. A program that uses it lists both `c3slc` and
  `c3sl`.
- `c3slc::compile_shaders` compiles the files of a `CompileOptions` in
  memory. It returns a `CompiledShaders` with one `CompiledEntry` for each
  entry point: the name, the SPIR-V bytes, and the reflection data, the same
  values that the binding has. On an error it returns a fault, and it
  writes the diagnostics as text, in the form of the command line.
- `gpu.c3l` has the file `gpu/util/runtime_compile.c3`, a part of the module
  `gpu::util` that `c3c` compiles only with the feature flag
  `GPU_RUNTIME_COMPILE`. A program without the flag does not need the
  compiler library. I checked with `c3c` 0.8.6 that without the flag,
  `c3c` ignores the part and its imports. The part compiles a shader file
  and gives a `ShaderDesc` for one entry point. It compares the layout hash
  of the new entry point with the hash in the binding of the program. When
  they differ, it fails with `LAYOUT_CHANGED`: a shared struct changed, so
  the program must be built again.

A reload can change the body of a function, add a function, or change a
struct of a shader file. A reload that changes a shared struct, or that
starts to use another shared struct in GPU memory, gets a new layout hash
and fails.

## 10. Changes in `gpu.c3l`

These changes are the migration of `gpu.c3l` to c3sl. The branch
`feat/c3sl-migration` of `gpu.c3l` made them. At parity (decision 13), the
branch went up for review, and the published `gpu.c3l` took them: pull
request 673, merged on 2026-12-05. Section 10.1 has the details.

| Change | Needed for |
|---|---|
| Add a `gpu::shader` module written in c3sl: heap bindings, push header structs, sampling and ray query functions. It replaces `include/shaders/*.glsl`. | Any c3sl shader |
| Move the declaration of `GpuAddress` to the support library and keep the name in `gpu.c3l` as an alias. `GpuPtr` has a `GpuAddress` member, so both must be in the support library. No second address type exists. Until this change, host code must cast between the two address types. | Any c3sl shader |
| Keep the other shader-visible records (`TextureIndex`, `SamplerIndex`, the indirect command records) in the `gpu.c3l` interface file. They are there already, and the compiler does not use them. | Any c3sl shader |
| Enable the `scalarBlockLayout` device feature when the adapter has it, and report it in `DeviceCaps`. Do not add it to the required device profile: existing projects use the std430 rules and must keep working on every device. | Only the `scalar` validation profile |
| Add a field to `ShaderDesc` that says the shader needs `scalarBlockLayout`. Pipeline creation fails with `UNSUPPORTED_FEATURE` when the field is set and the device does not have the feature. SPIR-V has no capability for this feature, so reflection cannot find it. The generated binding has the value as a constant for each entry point. | Only the `scalar` validation profile |
| Retire the `.abi` files and the generator part of `gpu_shaders` after the shaders are ported. GLSL shaders keep working during the move, because pipeline creation still takes any valid SPIR-V. | Cleanup |
| Depend on the support library, and make `Vec2f`, `Vec4f`, `Vec4u`, and `Mat4f` aliases of its types. `Mat4f` changes from `float[<4>][4]` to the `std::math` type `Matrix4f`. The size, the alignment, and the storage order stay the same. Code that indexes the matrix as an array must change. Then `gpu::Mat4f` and `c3sl::Mat4f` are one type. A file that imports both libraries still writes a prefix, or the standard name `Matrix4f` (section 3.3). | One matrix type on both sides |
| Enable the `shaderZeroInitializeWorkgroupMemory` device feature and add it to the required device profile. Vulkan 1.3 requires every device to support it, so no device is lost. SPIR-V has no capability for this feature, so reflection cannot find it. | A `@Workgroup` variable without `@noinit` |
| Enable `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics` when the adapter has them, and report them in `DeviceCaps`. | Atomic operations on `long` and `ulong` |
| Compare the subgroup capabilities of a shader with the operation groups and the stages that the device reports in `VkPhysicalDeviceSubgroupProperties`. Pipeline creation fails with `UNSUPPORTED_FEATURE` when one is missing. | Subgroup operations |
| Optional: use `GpuPtr{Type}` in public records where a typed address helps. | Convenience |
| Add `ShaderDesc.reflection`, which takes the reflection data of the binding (section 8). Pipeline creation takes `needs_scalar_block_layout` from it, and fails with `SHADER_INVALID` when its stage, workgroup size, push block size, or bindings differ from the SPIR-V. Add the run-time compile in `gpu/util` behind the feature flag `GPU_RUNTIME_COMPILE` (section 9). | Parity: the consumers of `gpu.c3l` need it |

The published `gpu.c3l` does not enable `shaderZeroInitializeWorkgroupMemory`
or the two 64-bit atomics features, and it does not read the subgroup
properties. I checked its device code on 2026-12-02. On the migration
branch, every row is done except the optional row (section 10.1, steps 4
and 5 of the plan to parity).

Shader loading does not change. `gpu.c3l` already takes separate bytes for
each shader field, so one SPIR-V file for each entry point fits the present
`ShaderDesc`.

The push block validator does not change. `c3slc` writes the header that
`gpu.c3l` expects, because the header is a struct in `gpu::shader`. I checked
with `c3c` 0.8.6 and the real `gpu` module that these generic header structs
have the sizes of `INLINE_ROOT_OFFSET_COMPUTE` and
`INLINE_ROOT_OFFSET_GRAPHICS`.

### 10.1 The migration branch

Phase 3 has these steps. Each step ends with a commit. The exit condition
counts an item as open when the language definition marks it "planned" or
"phase 3". An item marked "later" stays deferred. All steps are done, and the
language definition marks no item "planned" or "phase 3", so phase 3 is
done.

| Step | Content | State |
|---|---|---|
| 1 | Statements: `switch` with `nextcase` to the following case, `foreach` over a fixed array or a vector, and `defer`. `foreach` over the output slice of a mesh shader comes with the mesh stages. | Done |
| 2 | Methods: `self` and `&self`, static calls, and a call on an element in GPU memory that changes it in place. | Done |
| 3 | Generic functions. | Done |
| 4 | Compile time: `$if`, `$assert`, `$feat(...)`, and constant initializer lists. `sprites.c3sl` needs the constant lists. | Done. `sprites.c3sl` now compiles, and `spirv-val` accepts both of its entry points. |
| 5 | Shared functions in `.c3` files, with `tlocal` variables. A write to a bitstruct field. | Done. `random.c3` and `shared_random.c3sl` test the shared functions; `flags.c3sl` writes bitstruct fields in GPU memory. Initializer lists for a bitstruct came with the writes. |
| 6 | The rest of the `std::math` subset, such as `select`. | Done: `select`, `atan2`, the hyperbolic functions, `deg_to_rad`, `rad_to_deg`, `sqr`, and `hypot`. A `double` argument of a function whose GLSL.std.450 instruction takes no 64-bit float is now an error; before, `spirv-val` rejected the output. |
| 7 | Subgroup operations, and the subgroup groups that each entry point needs, in the binding. `particles.c3sl` needs them. | Done |
| 8 | Source line information in the SPIR-V. | Done |

Phase 4 has these steps. Each step ends with a commit. The exit condition
is the one in section 13: the `gpu.c3l` mesh and ray tests run from c3sl on
the migration branch. Phase 4 is done: no mesh or ray shader of the
migration branch is GLSL. The test machine has an NVIDIA GeForce RTX 4090, which
has `VK_EXT_mesh_shader`, `VK_KHR_ray_query`, and
`VK_KHR_ray_tracing_pipeline` (`vulkaninfo`, 2026-12-04).

| Step | Content | State |
|---|---|---|
| 1 | Task and mesh stages: `@Task`, `@Mesh`, `@MeshLimits`, the output slices, `set_mesh_outputs`, `emit_mesh_tasks`, and the task payload. `meshlet.mesh`, `simple.task`, and `mesh_args.comp` of `gpu.c3l` become c3sl, and `test_vk_mesh_draw` runs them. | Done |
| 2 | Ray queries: the `RayQuery` type and its methods, and the acceleration structure heap in `gpu::shader`. `ray_query_triangle`, `ray_query_aabb`, `ray_query_include`, and the three `bad_ray_query_*` shaders become c3sl. | Done. The triangle and AABB query tests and the heap reflection test of `gpu.c3l` run the c3sl shaders on lavapipe. The object-to-world and world-to-object matrices came in step 1 of the plan to parity (section 10.1). |
| 3 | The six ray tracing stages: their built-in values, the payload, the hit attribute, the callable data, `trace_ray`, `report_hit`, `ignore_intersection`, `terminate_ray`, and `execute_callable`. `ray_stage.*`, `ray_bad_root.rgen`, the `ray_trace_functional*` shaders, and `ray_trace_indirect.comp` become c3sl. | Done. The ray tracing pipeline test, the functional trace test, and the reflection tests of `gpu.c3l` run the c3sl shaders. A helper function that passes a payload pointer on to `trace_ray` came in step 1 of the plan to parity (section 10.1). |

`gpu.c3l` takes the migration when c3sl has parity. Parity has three parts:

- Each declaration form of the `.abi` schema (`const`, `type Name : scalar`,
  `struct`, `root`, `push`, `push compute`, `push graphics`, and
  `extern struct`) and each field type has a c3sl form with the same layout,
  and `c3slc` compiles the shaders that use them. Then the `.abi` files and
  the generator part of `gpu_shaders` can retire.
- No test shader or example of `gpu.c3l` is GLSL.
- The run-time compile of phase 5 works in `gpu.c3l`, because its consumers
  need it.

Until then:

- The published `gpu.c3l` does not change.
- The branch `feat/c3sl-migration` of `gpu.c3l` does the migration step by
  step. It was not pushed before parity. It makes a change of the table above
  when a c3sl step needs it. The `gpu::shader` module is on this branch. The
  branch started as the local branch `c3sl-migration`; before the review,
  the messages of its commits lost the note that they are not for
  publication.
- The branch has its own worktree, so the main checkout does not change.
  The worktree folder has the name `gpu.c3l` in a separate parent folder,
  for example `c3sl-migration/gpu.c3l` beside the main checkout. `c3c` finds
  a library by the `.c3l` ending of its folder name. Pass the parent folder
  and the worktree's `lib` folder to `c3c` with `--libdir`.
- The GPU tests and the application tests run against this branch. They
  are the real application test of c3sl.
- The c3sl repository does not depend on the branch. Its unit tests, the
  layout test, and the `spirv-val` checks need no GPU and no `gpu.c3l`.
- At parity, the branch goes up for review as a pull request of `gpu.c3l`,
  and the migration finishes there. It is pull request 673 of `gpu.c3l`,
  opened on 2026-12-04 and merged on 2026-12-05.
- The c3sl repository is public at
  <https://github.com/fesoliveira014/c3sl>. `gpu.c3l` pins it as the
  submodule `lib/c3sl`, and its release bundle records it as a component
  (decision 15).

**Plan to parity (2026-12-04).** Each step ends with a commit.

| Step | Content | State |
|---|---|---|
| 1 | The gaps of phase 4: the subgroup built-in values in the ray tracing stages, the object-to-world and world-to-object matrices, and a payload pointer that a helper passes to `trace_ray`. | Done. The subgroup values were not a gap: `@SubgroupSize` and `@SubgroupInvocationId` already worked in every stage, and `spirv-val` rejects `@SubgroupId` and `@NumSubgroups` in the ray tracing stages, as `c3slc` does. The matrices are a `Mat4f` (language, sections 8.5 and 8.6). `c3slc` follows a payload pointer through the pointer parameters of the calls. |
| 2 | A design for each deferred item of language section 17. | Done. Language sections 17.1 to 17.6. Each SPIR-V form passes `spirv-val`, and each C3 form compiles with `c3c`. Two findings changed the plan of an item: an image atomic needs an image variable with an explicit format, and the barrier check gives a warning, not an error. |
| 3 | The remaining GLSL test shaders of `gpu.c3l` in c3sl: 35 compute shaders in `test/shaders`. | Done. 32 are c3sl. Three reflection fixtures are SPIR-V assembly, as seven fixtures were already, because they test push blocks or bindings that c3sl does not write: a buffer reference in the push block (`root_ref`), a struct in the push block (`root_nested`; `c3slc` writes the members of a nested push struct as members of the block), and a combined image sampler (`bad_binding`). The shared types moved from `test/abi` to `test/shaders/*.c3i`, so the test ABI schemas are gone. `gpu::shader` has `fetch`, `fetch_ms`, and `fetch_ms_uint`, which replace `multisample_heap.glsl`. |
| 4 | The rows of the table in section 10 that are not done, and the retirement of the `.abi` files and of the generator part of `gpu_shaders`. | Done. The device enables `scalarBlockLayout`, `shaderBufferInt64Atomics`, and `shaderSharedInt64Atomics` when the adapter has them, and reports them and the subgroup properties in `DeviceCaps`. `ShaderDesc.needs_scalar_block_layout` takes the binding constant. Pipeline creation fails with `UNSUPPORTED_FEATURE` for a missing subgroup group or stage, and for a 64-bit atomic on memory without its feature. The atomic check follows the pointer operand of each atomic instruction to its storage class (`VUID-RuntimeSpirv-None-06278` and `-06279`). The vector names and `Mat4f` are aliases of the support library types, but a file that imports both libraries keeps the module prefix (section 3.3). The `.abi` files and the schema part of `gpu_shaders` are gone. Each `.abi` form has a C3 form, which the shader ABI page of `gpu.c3l` lists. The generated files are hand-written now, and the GLSL headers stay for GLSL shaders. The optional row, `GpuPtr{Type}` in public records, is not done: it changes public records, and no shader needs it. |
| 5 | Phase 5: the run-time compile in `gpu.c3l`. | Done. `c3slc` writes the reflection data in the binding, and `c3slc::compile_shaders` compiles in memory (sections 8 and 9). `ShaderDesc.reflection` takes the reflection data; for 25 test shaders of every stage it agrees with the SPIR-V that SPIRV-Reflect reads. The `push_size` of each one is the size of the push block that SPIRV-Reflect reports. The example `shader_reload` of `gpu.c3l` reloads a shader without a restart: a new function body runs, a syntax error keeps the old pipeline and prints the diagnostic, and a changed shared struct gives `LAYOUT_CHANGED`. The run-time compile gives the same SPIR-V bytes as the build. |
| 6 | The review: rebase on the `gpu.c3l` main branch, change the old commit messages, and open the pull request. | Done. The branch is rebased on the main branch of 2026-12-04. Its first commit adds c3sl as the submodule `lib/c3sl`, and CI builds `c3slc` (decision 15). The commits adapt to the changes of the main branch: `get_span_address`, `get_queue`, and `AdapterList.get` cannot fail, and `INVALID_ARGUMENT` is gone. The last commit rewrites the getting-started guide of `gpu.c3l` for c3sl, with a section for GLSL, and the release consumer of CI compiles its shader with `c3slc`. The full local test sweep passes, except one `vk_core` test that also fails on the main branch. Pull request 673 of `gpu.c3l`, merged on 2026-12-05. |

**State of the branch after phase 1 (2026-12-03).** The branch has one
commit on top of `gpu.c3l` `dbb43613`:

- The getting-started compute example uses a c3sl shader. Its shared types
  are in `examples/getting_started/shaders/doubler.c3i`, and the host uses
  the generated binding.
- `test/c3sl` is a GPU test: a workgroup histogram with a zero-initialized
  workgroup array, a pointer parameter, atomic operations on workgroup and
  GPU memory, and a barrier. The result must match the CPU.
- `create_device` requires and enables `shaderZeroInitializeWorkgroupMemory`
  (the row of the table above). The `vk.xml` file of Vulkan SDK 1.4.357.0
  lists it in the feature requirements of `VK_VERSION_1_3`.
- `scripts/build_shaders.py` compiles the c3sl shaders with `c3slc`.

Both programs pass on an NVIDIA GeForce RTX 4090 with the Vulkan validation
layer on. Without the enable of `shaderZeroInitializeWorkgroupMemory`, the
layer reports `VUID-RuntimeSpirv-shaderZeroInitializeWorkgroupMemory-06372`
for the histogram, so the device change is necessary. The `vk_core` tests of
`gpu.c3l` pass, except `device_context_submits_and_reads_back_before_teardown`,
which fails on this machine with and without the branch change.

The other rows of the table are not done yet. Host code casts
`gpu::GpuAddress` to `c3sl::GpuAddress`, and no example needs
`scalarBlockLayout` yet. The `gpu.c3l` document `docs/getting_started.md`
still describes the GLSL shader.

## 11. Repository layout

```text
c3sl/
  docs/              this design and the language definition
  lib/c3sl.c3l/      support library, module c3sl (read by c3c and by c3slc)
  lib/c3slc.c3l/     manifest of the compiler library, module c3slc (from compiler/)
  compiler/          c3slc as a library: driver, syntax, check, ir, spirv, emit
  cli/               the c3slc command-line program
  scripts/           checks that are not C3 tests
  test/unit/         compiler library tests
  test/support/      host-side tests of the support library
  test/shaders/      shader files that must pass the C3 type checker
  test/data/         input files that the tests read
  examples/          small complete projects
```

The project file `project.json` has three targets: the program `c3slc`, and
the test targets `unit` and `support`. A directory of the compiler exists
when it has code.

## 12. Testing

- **Layout.** A test makes many struct declarations, asks `c3slc` for their
  layout, and compares it with the offsets that `c3c` reports through
  `$reflect`. `c3c` is the reference.
- **SPIR-V validity.** Every module that a test produces goes through
  `spirv-val` for the Vulkan 1.3 environment.
- **Behavior.** The existing GLSL test shaders of `gpu.c3l` are the
  reference. Each one is ported to c3sl and run through `gpu.c3l` on a
  software Vulkan driver. The results must match. The tests use the local
  migration branch of `gpu.c3l` (section 10.1).
- **Diagnostics.** Each compile error has a test with the expected message.
- **C3 validity.** Each test shader also goes through the C3 type checker
  (`c3c compile -C -D C3SL`). This keeps the rule that a shader is valid C3.
  `c3c` reads only files that end in `.c3` or `.c3i`, so
  `scripts/check_shaders.py` gives it a copy of each `.c3sl` file with a
  `.c3` name. Then the script compiles each test shader with `c3slc` and
  compiles the generated bindings with the shared files as host code. So the
  layout checks run, and each `$embed` must find its file.
- **Agreement with C3.** `scripts/check_conformance.py` puts each line of
  `test/data/conformance/*.txt` in the body of a compute entry point. It
  checks the shader with `c3slc --check` and with `c3c`. The two results must
  agree. A line that starts with `reject:` is valid C3 that c3sl rejects on
  purpose, and it names the reason. Text before `@@` on a line goes before
  the entry point, for a case that needs its own declarations. When both
  compilers accept a case, the script also compiles it with `c3slc` and runs
  `spirv-val` on each SPIR-V file. `codegen_bodies.txt` holds the cases that
  exist for code generation, `memory_bodies.txt` the cases for module
  variables, atomic operations, and barriers, `pointer_bodies.txt` the
  cases for local pointers, `layout_bodies.txt` the cases for `@Std430`,
  `matrix_bodies.txt` the cases for the matrix types,
  `statement_bodies.txt` the cases for `switch`, `foreach`, and `defer`,
  `method_bodies.txt` the cases for methods, `generic_bodies.txt` the cases
  for generic functions, `compile_time_bodies.txt` the cases for the
  compile-time forms and the constant lists, `bitstruct_bodies.txt` the
  cases for bitstruct fields, `math_bodies.txt` the cases for the
  `std::math` subset, `subgroup_bodies.txt` the cases for the subgroup
  operations, `const_pointer_bodies.txt` the cases for `GpuConstPtr`, and
  `address_bodies.txt` the cases for the operations on a `GpuAddress`. The
  script compiles each accepted case a second time with
  `--without shaderInt64` (language definition, section 17.6).
  The cases are compute bodies, so a vertex or fragment feature has its test
  shader in `test/shaders`, such as `quad.c3sl`. `subgroups.c3sl` has the
  quad operations in a fragment entry point.
- **Shared memory.** A test shader with a workgroup variable, an atomic
  operation, and a barrier runs with more than one workgroup. The result must
  match the result that the host computes.
- **Continuous integration.** `.github/workflows/ci.yml` runs on Linux for
  each push to `main`, each tag, and each pull request. It installs `c3c`
  0.8.6 and the Vulkan SDK 1.4.357.0, for `spirv-val`. Then it builds
  `c3slc` and runs the unit tests, the support tests,
  `scripts/check_shaders.py`, and `scripts/check_conformance.py`. It needs
  no GPU.

## 13. Roadmap

| Phase | Content | Done when |
|---|---|---|
| 1. Compute | Parser for shared declarations and function bodies. Layout engine and layout checks. `GpuPtr{Type}`. Push block. Module variables (`tlocal` and `@Workgroup`), local pointers, atomic operations, and barriers. SPIR-V writer for compute. | The `gpu.c3l` getting-started compute example runs from a `.c3sl` file. A compute shader with a workgroup variable, an atomic operation, and a barrier gives the correct result. The layout test passes. |
| 2. Graphics | Vertex and fragment stages, stage inputs and outputs, resource arrays, texture functions, the matrix types, the `gpu::shader` module, several entry points in one shader file. | The `gpu.c3l` graphics test shaders run from c3sl. |
| 3. Language breadth | Methods, generic structs and functions, `switch`, `foreach`, shared functions in `.c3` files, the rest of the `std::math` subset, subgroup operations, source line information. | The language definition has no "planned" item in the core sections. |
| 4. Mesh and ray tracing | Task and mesh stages, the task payload that a task workgroup shares, ray queries, the six ray tracing stages. | The `gpu.c3l` mesh and ray tests run from c3sl. |
| 5. Run-time compile | The compiler as a library in a host program, shader reload, reflection data in the binding, read by `gpu.c3l`, and the layout hash (sections 8 and 9). | A sample reloads a shader without a restart. |
| 6. Shokado backend | Only when Shokado has physical pointers and push constants. | A c3sl shader runs on a second graphics API. |

The published `gpu.c3l` takes the migration (section 10) when c3sl has
parity (section 10.1). Phase 5 is part of parity. Before that, the branch
`feat/c3sl-migration` of `gpu.c3l` takes each change when a step needs it.
Phase 6 stays deferred until Shokado has physical pointers and push
constants.

Phase 2 has these steps. Each step ends with a commit. All steps are done,
so phase 2 is done.

| Step | Content | State |
|---|---|---|
| 1 | Vertex and fragment entry points: built-in values, `@Location` values, interface structs, interpolation, `discard()`, the derivatives, several entry points in one file. | Done |
| 2 | Resources: `@Binding` variables, the texture and sampler types and their methods, resource arrays with non-uniform indexing. | Done |
| 3 | The matrix types and the `std::math` subset that the test shaders use. | Done. `test/shaders/transform.c3sl` uses each matrix operation, and `test/data/conformance/matrix_bodies.txt` checks the rules against `c3c`. On the migration branch, `root_matrix_array.c3sl` multiplies a `Matrix4f` from a root struct on the GPU, and its test passes. |
| 4 | The `gpu::shader` module on the migration branch: the graphics push header and the heap helpers. | Done: `gpu/shader/heap.c3sl`. `spirv-val` accepts each function, and the file passes the C3 type checker. |
| 5 | The `gpu.c3l` graphics test shaders in c3sl on the migration branch, run on the GPU. | Done: 11 c3sl files with 14 entry points replace their GLSL. The `vk_core`, `vk_unified_layouts`, and `vk_optional_generated_work` tests pass, except one test that uses no shader and also fails without the change. |

## 14. Decisions

| # | Subject | Decision | Status |
|---|---|---|---|
| 1 | Validation profile | `scalar` is the default. `std430` is a supported build option, because `gpu.c3l` is in use in several projects that follow the std430 rules. | Confirmed |
| 2 | Attribute names | `@CamelCase`, declared with `attrdef`: `@Vertex`, `@Location(0)`. | Confirmed |
| 3 | Implementation language | C3. | Confirmed |
| 4 | SPIR-V output | One file for each entry point: `triangle.c3sl` with `vertex` and `fragment` gives `triangle.vertex.spv` and `triangle.fragment.spv`. | Confirmed. It replaces the first decision, one file for each shader module. |
| 5 | Host binding | One generated C3 file for each shader module. For each entry point it has the embedded bytes, the name, the feature constants, and the reflection data (section 8). It also has the layout checks. It has no shared declarations. | Confirmed; the form follows decision 4. Changed on 2026-12-04 with the owner's agreement: the binding also has the reflection data, so `gpu.c3l` reads it with no parser and no second file. |
| 6 | `scalarBlockLayout` at pipeline creation | `ShaderDesc` in `gpu.c3l` gets a new field. | Confirmed |
| 7 | Vector and matrix types | `gpu.c3l` uses the support library types. Those types are the C3 vectors and the `std::math` matrix types, so no conversion exists. | Confirmed as a direction. The design is in section 4.2 of the language definition. |
| 8 | GPU pointer | `struct GpuPtr <Pointee> { GpuAddress address; }` replaces the first form, `typedef Ptr <Pointee> = ulong;`. `GpuAddress` is the existing `gpu.c3l` type, moved and not declared a second time. | Confirmed, with the set of operations in the notes below. |
| 9 | `bool` in GPU memory | Not allowed. A `bool` stored as an 8-bit integer would make a shader need the optional 8-bit storage features because of one member. | Confirmed |
| 10 | Read-only pointers | `GpuConstPtr{Type}`, a form of `GpuPtr` without the write operations. It changes no behavior in Vulkan: `c3c` refuses a write, and the SPIR-V only gets the `NonWritable` decoration (language definition, section 17.1). | Confirmed on 2026-12-02 as deferred. Changed on 2026-12-05 with the owner's agreement: implemented. |
| 11 | Mutable module variables | They are in the language. The declaration always names one of two kinds: `tlocal` for one invocation, `@Workgroup` for one workgroup. A mutable global variable with neither is an error. A workgroup variable starts at zero unless it has `@noinit`. | Confirmed |
| 12 | Atomics, barriers, and workgroup memory | The atomic operations of the C3 standard library, with a local pointer as the target. `&ptr[i].member` is legal and gives a local pointer into GPU memory. Two barrier functions. Subgroup operations with the GLSL names. Section 16 of the language definition has the design. | Confirmed. Extended on 2026-12-05 with the owner's agreement by the designs of section 17 of the language definition, such as a third barrier function, `subgroup_barrier`. |
| 13 | `gpu.c3l` during development | c3sl is self-contained. The branch `feat/c3sl-migration` of `gpu.c3l` is the test bench and the real application test. It goes up for review when c3sl has parity: the `.abi` forms, no GLSL test shader, and the run-time compile of phase 5 (section 10.1). The published `gpu.c3l` takes the migration through that review. | Confirmed on 2026-12-03. Changed on 2026-12-04: the branch goes up for review at parity, and phase 5 is part of parity. The review merged on 2026-12-05. |
| 14 | Run-time compile | The compiler library is `lib/c3slc.c3l`. The run-time compile of `gpu.c3l` is a part of `gpu::util` behind the feature flag `GPU_RUNTIME_COMPILE`, so a program without the flag does not link the compiler. `c3slc` writes the reflection data in the binding (decision 5), and `gpu.c3l` compares it with the SPIR-V. A reload compares the layout hash of the new entry point with the hash in the binding, and fails when they differ. | Confirmed on 2026-12-04. A reload that starts to use another shared struct also fails, and that is accepted: the `.c3i` files define the ABI, most shaders use it as it is, and new data usually comes with a new struct, which needs a rebuild in any case. |
| 15 | How `gpu.c3l` gets c3sl | The c3sl repository is public. `gpu.c3l` pins it as the submodule `lib/c3sl`, like its binding packages, and its release bundle records it as a component. A program that uses the release clones c3sl at that commit, because `gpu` depends on `c3sl.c3l` and the shaders need `c3slc`. c3sl is under the MIT license, as `gpu.c3l` is. | Confirmed on 2026-12-04 |

The confirmations of decisions 1 to 12 are from 2026-12-02.

Notes on decision 1:

- `scalarBlockLayout` has been a core optional feature since Vulkan 1.2 and
  is required by Vulkan 1.4.
- The C3 structs that the `.abi` generator writes today already pass the
  `std430` rules, because the generator demands explicit padding. A project
  can move them into a `.c3i` file with no change.
- An entry point that is built with the `scalar` profile and uses only
  `std430`-valid types needs no device feature.

Notes on decision 4:

- The first decision was one SPIR-V file for each shader module. A review
  found that an optional feature in one entry point then blocks the whole
  file on a device without that feature.
- The first idea for a fix was to split only the mesh and ray tracing stages.
  Section 8 shows cases that this rule does not cover, and gives the full
  reason for one file for each entry point.

Notes on decision 7:

- The support library declares no matrix type of its own. `Mat4f` is an alias
  of `std::math::Matrix4f`.
- Host code builds a matrix with the standard functions and stores it in a
  shared struct with no cast. Section 3.3 has the measurements.

Notes on decision 8:

- The first form made the pointer a distinct integer. Member access through
  it was not valid C3, and the host needed two casts to make one from a
  `GpuAddress`.
- With the struct form, every shader example passes the C3 type checker, and
  the host makes a pointer with no cast.
- The operations are `address`, `load()`, `store(value)`, the index
  operators, and `offset(index)`. Section 4.4 of the language definition has
  the rules.
- The first proposal also had `load(index)` and `store(index, value)`. They
  are left out. The index operators do the same work, and C3 has no function
  overloading, so `store(index, value)` cannot exist beside `store(value)`.
- The `&[]` operator is added. Without it C3 rejects a store to one member of
  an element, and a shader would have to read and write whole elements.
- Until the migration of `gpu.c3l`, the published `gpu.c3l` still declares
  its own `GpuAddress`, so a program that uses both libraries casts between
  the two types. The migration branch makes `gpu::GpuAddress` an alias of
  the support library type (decision 13, section 10.1).

Notes on decisions 11 and 12:

- Decision 12 changes one rule of decision 8. The first design made `&ptr[i]`
  an error. That left no way to name one member in GPU memory as the target
  of an atomic operation, except a second `GpuPtr` made from a byte offset.
- The type of a local pointer has no storage class. `c3slc` finds the kind of
  memory. The alternative is one pointer type for each kind of memory. Then
  each helper function would exist several times in the source, and a
  shader could not use the C3 atomic functions, which take a C3 pointer.
- `tlocal` is used because it has the same meaning in C3: one copy for each
  thread of execution.
- Every example in section 16 of the language definition passes the C3 type
  checker. GLSL shaders with the same operations pass `spirv-val` for Vulkan
  1.3. This shows that Vulkan accepts an atomic instruction on each kind of
  shared memory.
- The effect of each barrier in the language definition comes from the GLSL
  4.60 specification (sections 8.16 and 8.17) and from the SPIR-V
  specification (`OpControlBarrier` and `OpMemoryBarrier`).
- `c3slc` declares the `GLSL450` memory model, as `glslc` does. With the
  `Vulkan` memory model, a barrier orders only the memory accesses that have
  the `NonPrivatePointer` operand.
- The confirmation of decisions 11 and 12 covers six points: the two
  declaration forms, `&ptr[i]` as a local pointer, the `std::atomic` names on
  plain integers, the two barrier functions, the zero value of a workgroup
  variable, and the phase of each part (section 13). The zero value puts
  `shaderZeroInitializeWorkgroupMemory` in the required device profile of
  `gpu.c3l` at its migration (section 10).

No decision is open. The deferred items of section 17 of the language
definition are implemented.
