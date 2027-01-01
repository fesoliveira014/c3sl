# c3sl architecture

Status: implemented. c3sl v0.8.5 (2026-12-31) implements this design,
except phase 6 (section 13) and the open decision 17 (section 14).
The companion document is the [language definition](language.md).

## 1. Purpose

c3sl (C3 Shading Language) is a shading language that uses the syntax of C3.
Its main purpose is to let the CPU program and the shader program use one
definition of each shared type, data structure, and constant.

Without c3sl, a project declares each shared layout two times: in C3 for the
host and in the shading language for the shader. A generator can write both
from a schema, but then the schema is a third language. With c3sl:

- Shared declarations are in a C3 interface file (`.c3i`).
- The C3 compiler (`c3c`) and the c3sl compiler (`c3slc`) read the same file.
- Shaders are `.c3sl` files. One file can hold the entry points of many
  stages: vertex, fragment, compute, mesh, task, and the ray tracing stages.

The targets are C3 0.8.6, SPIR-V 1.6, and Vulkan 1.3. An entry point declares
the extensions and the optional device features that it needs (section 5,
and language, section 14). The main user of c3sl is
[`gpu.c3l`](https://github.com/fesoliveira014/gpu.c3l).

## 2. Summary of the design

| # | Subject | Choice |
|---|---|---|
| 1 | Shared declarations | Plain C3 in a `.c3i` file. Both compilers read it. No generated copy exists. |
| 2 | Layout | The C3 layout is the only layout. `c3slc` writes the same offsets into SPIR-V. The Vulkan layout rules only validate the result. The default check is `scalar`; `std430` is a build option. |
| 3 | Syntax | No new grammar. A `.c3sl` file is valid C3, and `c3c` can check its types. Shader attributes are C3 user attributes (`attrdef`). |
| 4 | Code generation | `c3slc` writes SPIR-V itself. There is no GLSL step. Shokado can become a second backend later. |
| 5 | Implementation | `c3slc` is written in C3, as a library with a small command-line program. |
| 6 | Host library conventions | Root pointers, resource heaps, and a push header are c3sl library code that the host library ships. The compiler knows only Vulkan. |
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
  0.8.6. The example shader files pass the C3 type checker with no error,
  with the feature flag `C3SL`.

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

### 3.5 Shokado today

Shokado is at version 0.1.0-alpha, released on 2026-11-30. It is a C library
with no dependencies and an MIT license. It has an IR with a public builder, a
verifier, a linker, an optimizer, and code generators for SPIR-V, DXIL, Metal
AIR, and GLSL. I read its source at commit `65aabf7`.

It cannot generate the shaders that c3sl needs:

- It has no physical pointers. The SPIR-V generator uses only the `Uniform`
  and `StorageBuffer` storage classes. Its roadmap lists "References in
  structs" under "Later".
- It has no push constants.
- Its stages are vertex, fragment, and compute. Its roadmap lists "Task and
  mesh stages" and "Ray tracing" under "Later".
- It assigns descriptor sets itself: buffers in set 0, textures in set 1,
  samplers in set 2, stored handles in set 3. A shader cannot choose its
  sets.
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
    APP --> GPU["host library: pipeline creation"]
```

The parts are:

- **`c3sl.c3l`**, the support library. It is a small C3 library with the
  module `c3sl`. It declares the shader attributes, the typed GPU pointer
  `GpuPtr{Type}`, the resource types, and short names for the vector and matrix
  types. Both compilers read it. For `c3c` it makes the shared files compile.
  For `c3slc` it is the list of built-in declarations.
- **`c3slc`**, the compiler. It is a C3 library plus a command-line program.
  It reads `.c3sl` and `.c3i` files and writes SPIR-V.
- **Host library modules**, written in c3sl. A host library can ship its
  conventions as c3sl modules: its resource arrays, its push block, and
  helper functions (language, section 9). The main user, `gpu.c3l`, ships
  the module `gpu::shader`.
- **A Shokado backend**, later and optional. See section 6.

## 5. Compiler pipeline

```mermaid
flowchart TD
    A["1. Find modules"] --> B["2. Parse"]
    B --> C["3. Check"]
    C --> D["4. Lower to c3sl IR"]
    D --> O["5. Optimize"]
    O --> E["6. Write SPIR-V"]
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
   names the files that `c3c` compiles for the host, and the shader modules
   of a library are not in that list. A build names the library folder
   (`-I lib/c3sl.c3l`) or the folder of its shader modules. An `import` resolves against this index, with the C3 rule
   that an import includes sub-modules. An `import` also resolves to a module
   that an input file declares.
2. **Parse.** The parser accepts the C3 grammar for the constructs that c3sl
   supports. A top-level declaration that c3sl does not support (for example a
   function that returns an optional) is kept as a *host-only* symbol and its
   body is skipped. This lets a shader import the real interface file of a host
   library. The parser reads function bodies in `.c3sl` files and in shared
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
   section 17.4), and the access analysis finds the resources and the
   memory that each entry point uses (section "The access analysis" below).
   The access check then reports each access that the access attributes do
   not allow (language, section 7).
   `c3slc --check` runs the stages up to this one and writes no file.
5. **Optimize.** The optimizer changes the IR of each function into a
   smaller IR with the same behavior. It runs after every check, so the
   diagnostics, the warnings, the resource bindings, and the layout checks
   describe the program as it is written. The device features come from the
   SPIR-V, so an optimized build can need fewer features than a build with
   `-O0` or `-g`. The section "The optimizer" below has the passes.
6. **Write SPIR-V.** The writer turns the c3sl IR into a SPIR-V 1.6 binary. A
   region of the IR maps to one SPIR-V selection or loop construct. A local
   variable maps to an `OpVariable` with the `Function` storage class, and a
   merge value maps to `OpPhi`. The
   writer adds an `Aligned` operand to each load and store through a physical
   pointer. The writer runs one time for each entry point. Each output holds
   only the functions, the types, and the global variables that the entry
   point reaches.

The c3sl IR is the boundary between the front end and code generation. Its
shape is close to the Shokado IR, which also has structured control flow.
That keeps a later Shokado backend a direct translation.

`c3slc` optimizes the IR itself (decision 18), so a build needs no
`spirv-opt` step. Graphics drivers also optimize SPIR-V when they build a
pipeline.

### The c3sl IR

A function of the IR has *slots*, *values*, and *blocks*:

- A **slot** is a local variable or a parameter. It has a type and is
  memory: a load reads it, and a store writes it. A path of member and
  element indexes selects a part of a slot.
- A **value** is the result of one instruction, such as an addition, a load,
  or a call. Each value has a type and is written one time. The lowering
  stage uses a value only in its own block or in a block nested in it, and a
  value that two paths of control flow make goes through a slot. The
  optimizer can use a value after the region that makes it, where the
  instruction still comes first on each path, and it makes a *merge value*
  (`MERGE`) where two paths join: it becomes `OpPhi`.
- A **merge value** stands where control flow joins: after an `if` region,
  at the start of the condition block of a loop (the loop header), at the
  start of the continue block, and after a loop region. It has one argument
  for each edge into the join, in a fixed order that `ir.c3` documents at
  `Op`. An edge that the code does not have, such as the end of a block that
  ends with `break`, gets no value. The writer finds the label of each edge
  as it writes the branches, and pairs the labels with the arguments by
  position.
- A **block** is a list of items. An item is an instruction, an `if` region,
  a loop region, a switch region, `break`, `continue`, `nextcase`, or
  `return`. An `if` region has a condition and one or two blocks. A loop
  region has a condition block, a body block, and a continue block, and an
  optional condition at the end of the continue block for `do`-`while`. A
  switch region has an integer selector, a table of selector values and
  bodies, and one block for each body, in source order. `nextcase` ends a
  body and goes on to the next body. A `break`, `continue`, `nextcase`, or
  `return` is the last item of its block: the lowering stage drops the code
  after it. The lowering stage expands `foreach`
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
- A local without an initializer starts at zero. For a local marked
  `@noinit`, the checker records the attribute and lowering emits no
  initial store (language, section 11).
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
- A buffer binding (language, section 9.1) is a global of the kind
  `UNIFORM_BUFFER` or `STORAGE_BUFFER`, with its set and binding. A read, a
  write, and an atomic operation use `GLOBAL_LOAD`, `GLOBAL_STORE`, and
  `GLOBAL_ATOMIC`, as for a workgroup variable, and a local pointer to a part
  of a storage buffer has the target form of a module variable. `.len` of
  the array without a length of a storage buffer is `ARRAY_LENGTH`. In an
  array of buffers, the first step of the path, and the argument of
  `ARRAY_LENGTH`, is the index of the buffer. The type
  of each buffer is in `Function.gpu_uses`, so the layout checks and the
  profiles see it. The type of a uniform buffer is marked, because it has
  its own rules.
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

`c3slc --dump-ir` writes the IR of each function, after the optimizer.
`c3slc -O0 --dump-ir` writes the IR that the lowering stage makes.

### The access analysis

The access analysis (`compiler/ir/access.c3`) finds each use of a resource
and of GPU memory, and the struct member that selects it (language,
section 7). It runs on the IR before the optimizer. So the result is the
same with `-O0`, and it does not depend on inlining.

Each value of a function gets a set of *parts*. A part says that the value,
or the part of it at a path, comes from an *origin*. An origin is one of
these:

- a parameter of the function, with a path;
- the push block of the entry point, with a path;
- a buffer binding, with a path;
- a GPU address: a pointer origin, a constant offset, and run-time indexes;
- a value in GPU memory: an address and the type that the load reads, with
  a path;
- a literal;
- unknown run-time data.

The analysis follows values through these operations:

- `EXTRACT` and a load with a path select a part.
- `CONSTRUCT` and a store with a path put parts at a path.
- A local variable has the parts of all its stores, in any order, so a
  variable that two branches set has the parts of both. The analysis walks a
  function again until no local variable gets a new part.
- A constant has a literal part. So a variable that holds a member or a
  literal keeps both alternatives, also through a ternary or the return of
  a helper. A declaration without a value, as `uint chosen;`, stores a zero,
  so it adds a literal part too, even when every path sets the variable
  later. An `@noinit` declaration adds no literal part.
- An operation with one operand that has parts, such as `index - 1` or a
  conversion, gives the parts of that operand. A literal operand adds
  nothing to them. An operation with only literal operands gives a literal
  part. An index that is only a literal counts as a constant index.
- An operation with two such operands also gives an unknown part, because
  the result is not one member.
- `ADD` and `SUB` of an address and an offset give an address with a new
  offset. A constant adds to the offset. `i * stride` adds a run-time index.
  A stride that is a multiple of the size of the pointee selects another
  element of the pointee, so the address is *indexed*.
- An index of a resource array, a resource method, and a load, a store, or
  an atomic operation in GPU memory or in a buffer binding record an access.
  A resource that only a query uses, such as `size`, gets the mode `query`.

The analysis walks the functions callees first, as the optimizer does. A
function gets a summary: its accesses, the parts of its result, and the parts
of its `by_pointer` parameters, all in terms of its parameters. A call puts
the parts of its arguments in place of the parameters. So an access in a
helper function counts at each call, with the member that the caller passes.
The access then points at the call statement.

These values are unknown: a built-in input, a `@Location` input, a module
variable other than a buffer binding, the result of a resource method or an
atomic operation, and a value that the analysis cannot follow. An unknown
part never drops an access: the access is still recorded, with an unknown
origin.

Three limits make the walk end. A value with more than 32 parts gets one
unknown part. A chain of pointers that reaches the pointee type of an
earlier pointer moves to that pointer and is *repeated*, so a walk through a
linked list ends. A chain of more than 16 pointers is unknown.

An access in an `if`, a `switch`, or the body of a loop, or after a
statement that can leave the block, is *conditional*.

`c3slc --dump-ir` writes the accesses of each function as `access` lines,
such as `access RESOURCE texture_heap sampled push.root->BloomInputs.source`.
The path after `->` is the member that the address selects in the pointee.
`[]` marks a run-time index, and `...` a repeated chain.

The access check (`compiler/ir/access_check.c3`) reads the accesses of each
entry point. For each access, it finds the deepest struct member on the
path of the origin: the member that holds the index, or the member that
holds the pointer of a memory access. It compares the modes of the access
with the modes that this member declares, and with the modes that the
binding declares. A member or a binding that declares no mode is not
checked. A combined access is not checked against its members: a local
variable has the parts of all its stores, in any order, so a variable that
holds `source` and then `target` gives each access both members, and one
of them is wrong. The binding is still checked, because each part selects
the same binding. A mode that is missing is an error at the access, with a note at
the declaration and a note that names the mode. The same error at the same
place in a second entry point is reported one time. `query` and `indirect`
are not checked: a query reads no contents, and `indirect` is not a mode.
With `--strict-access`, a resource access whose origin is unknown run-time
data is an error, unless the binding, or a member that selects the same
binding in the same entry point, declares `@IndirectAccess`. Memory at an
unknown address is not an error, because a GPU address needs no binding.

### The optimizer

The lowering stage makes simple IR: every parameter and every local
variable is a slot, and every read of a variable is a `LOAD`. The SPIR-V
writer turns each slot into an `OpVariable`. The optimizer removes most of
that work before the writer runs. It works on the c3sl IR and not on SPIR-V,
for three reasons:

- The IR has structured control flow, so an analysis is a walk of a tree.
  It needs no control-flow graph and no dominator tree.
- The IR keeps the source position of each statement, so the passes keep
  the line information.
- A later Shokado backend gets the same optimized IR.

The optimizer runs these passes on each function. It visits a function
after the functions that it calls.

1. **Inline.** A call of a function is replaced with a copy of the body of
   the function. The copy gets new slots, and a `by_pointer` parameter
   becomes the slot of the caller. The caller gets the GPU uses of the
   function, so the layout checks and the layout hash do not change. A
   function with a `return` before its end goes in a loop that runs once,
   `do { ... } while (false)`. Each `return` stores the result in a new
   slot and leaves the loop: with `continue` in a switch, because there
   `break` leaves only the switch, and with `break` elsewhere. Then the
   jumps that the end of the loop body makes useless go. After an `if`
   whose one branch leaves the loop, the code after the `if` moves into the
   other branch. When no jump leaves the loop, the loop goes too. So
   `if (c) return a; return b;` becomes an `if` with an `else`. A function
   with a `return` inside a loop stays a call. A function that the program
   calls at more than one place stays a call when it has more than 256
   instructions after its own inlining (`SHARED_INLINE_LIMIT`). Without
   this limit, a chain of functions that each call the next two times
   doubles the code at each step. With it, the code grows in proportion to
   the source. A call also stays when the copy would make the control flow
   nest deeper than 1023 levels (language, section 12), and the code after
   an `if` moves into the other branch only while the copy stays within
   that depth. The test and sample shaders keep no call, so their output
   does not change.
2. **Promote slots.** A slot with one store of the whole value becomes that
   value, when each load of the slot comes after the store, in the block of
   the store or in a block nested in it. A load of a part of the slot
   becomes `EXTRACT`, or `EXTRACT_DYNAMIC` for a vector component with an
   index that is not a constant. A slot whose address is taken
   (`SLOT_POINTER`), the memory of a `by_pointer` parameter, a slot with an
   index into an array that is not a constant, and a slot with a constant
   index out of range stay slots.
3. **Merge slots.** A slot whose stores all write the whole value becomes
   values, with a merge value where two values of the slot meet. The pass
   walks the blocks in order and keeps the current value of each slot. At
   an `if` region, it walks both blocks, and a slot that ends them with two
   values gets a merge value after the region. Each slot that a loop region
   stores gets a merge value in the loop header, with the value on entry
   and the value at the end of the continue block. The pass also records
   the value of each slot at each `break` and `continue`, for the merge
   values of the continue block and of the exit. At a switch region, it
   walks each body and records the value of each slot at each `break` of
   the switch and at the end of each body. A slot that leaves the switch
   with two values gets a merge value after the region. The merger starts
   each promoted slot at zero. For an `@noinit` local a read before the
   first store has no defined value. Then a merge value whose
   edges bring one value, apart from itself, becomes that value. A slot
   that a switch region with a `nextcase` stores, because the start of
   the next body joins two edges, a slot whose address is taken, the
   memory of a `by_pointer`
   parameter, and a slot whose type is not data (a texture, a sampler, an
   acceleration structure, or a ray query) stay slots, and so does a slot
   with a store to a part or a load that pass 2 cannot extract.
4. **Narrow loads.** A load of a whole struct, array, or vector from GPU
   memory or from a module variable becomes loads of its parts when the
   code only extracts constant parts of it. A load from a module variable
   stays whole when the code extracts all the parts. A vector is split only
   when the code reads one component. The new loads are at the place of the
   old one, so the value is still a copy from that moment
   (language, section 4.4). A load from GPU memory gets a path: the type of
   the record at the address and the part numbers. The writer makes one
   pointer to the record in each block and an `OpAccessChain` for each part.
   A new load can become narrower in turn.
5. **Fold constants.** An integer or a `bool` operation on constants becomes
   a constant. The result wraps to the width of its type, as on the GPU. A
   division or a remainder by zero, a signed division by -1, and a shift by
   the width of the type or more are not folded. Floating-point operations
   are not folded. An integer operation with a neutral operand (`x + 0`,
   `x * 1`, `x << 0`) becomes its other operand, and a `CONVERT` to the
   same SPIR-V type becomes its operand. A `SPLAT` or a `CONSTRUCT` of
   constants becomes a constant. An `EXTRACT` from a constant, a `SPLAT`, a
   `CONSTRUCT`, or a `SHUFFLE` becomes the part that it selects. An
   `EXTRACT_DYNAMIC` with a constant index in range becomes an `EXTRACT`.
   Inlining can make an index constant that the checker did not see as a
   constant, so an index out of range stays dynamic, as it is without the
   optimizer.
6. **Remove repeats.** An instruction without an effect that repeats an
   earlier one, with the same operation, type, and operands, becomes the
   earlier one. The earlier one must run on every path to the repeat: it is
   before it in the same block or in a block that holds it, or in the
   condition block of the loop that holds it. The operands of `+`, `*`,
   `&`, `|`,
   `^`, `==`, and `!=` can change places, but not for a matrix. A load, an
   atomic operation, a derivative, and a subgroup operation are never
   repeats.
7. **Remove dead instructions.** An instruction without an effect whose
   value is not used is removed. The list of such instructions is fixed.
   An instruction that names a module variable, such as `RESOURCE`, and a
   subgroup operation always stay, so the reflection data does not change.
   Instructions that only use each other also go, such as a merge value in
   a loop header and the update at the end of the loop, for a variable that
   nothing reads.
8. **Compact.** The function is copied without the removed instructions
   and slots, so each analysis that reads the list of instructions sees
   only the code that the writer writes.

When the optimizer ran, the writer also writes less. It does not build a
composite that the code only takes apart with constant extracts, such as
the push block, a struct input of an entry point, a record from GPU memory,
or the struct that an entry point returns. Each extract then uses the part.
With `-O0` or `-g`, the writer builds each value.

No pass moves an instruction. A derivative, a subgroup operation, a barrier,
and a read of GPU memory depend on their place in the code.

`c3sl::uniform` keeps its meaning (language, section 9). Before the
optimizer runs, `mark_uniform_indexes` records its result in each
instruction that uses an index: `RESOURCE`, `RESOURCE_METHOD`, and the
instructions that select one buffer of an array of buffers. So an inlined
parameter does not carry a mark into a function that did not have it.

The optimizer is on by default. `-O0` turns it off, and so does `-g`,
because the debug information describes the local variables, which the
optimizer removes. `CompileOptions.no_optimize` is the same choice for the
run-time compile. `c3slc --check` does not run the optimizer.

`scripts/compare_optimizer.py` compares the output with `spirv-opt -O` and
shows what remains.

These are the results on 2026-12-11, for the 58 entry points of the test
shaders and the 64 entry points of the c3sl shaders of `gpu.c3l-samples`
(branch `feat/c3sl-shaders` at 46eab9b, with the `gpu.c3l` shader modules
at b3e1bde).
"Code" counts the instructions in the bodies of the functions. "Variables"
counts `OpVariable` in the `Function` storage class. `spirv-opt` ran with
`-O --target-env=vulkan1.3 --scalar-block-layout`, and `spirv-val` accepted
each output.

| Shaders | Output | Bytes | Code | `OpLoad` | `OpStore` | Variables | `OpFunctionCall` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Test shaders | `-O0` | 173568 | 5204 | 1377 | 667 | 448 | 50 |
| Test shaders | Optimizer | 116304 | 2893 | 413 | 148 | 19 | 0 |
| Test shaders | `-O0`, then `spirv-opt` | 109720 | 2594 | 372 | 120 | 25 | 0 |
| Test shaders | Optimizer, then `spirv-opt` | 108236 | 2548 | 368 | 105 | 11 | 0 |
| Samples | `-O0` | 218416 | 6037 | 1623 | 828 | 650 | 99 |
| Samples | Optimizer | 133772 | 2947 | 392 | 129 | 18 | 0 |
| Samples | `-O0`, then `spirv-opt` | 133800 | 2898 | 414 | 122 | 15 | 0 |
| Samples | Optimizer, then `spirv-opt` | 133700 | 2890 | 415 | 122 | 15 | 0 |

On the samples, the optimizer removes 51% of the code that `-O0` writes,
and `spirv-opt` removes 52%. In bytes, both remove 39%. The largest
remaining difference is a choice of form: for a record that the code reads
whole from GPU memory, with every member used, the writer loads the record
one time and extracts each member. `spirv-opt` loads each member through an
`OpAccessChain`. In the samples, this gives 104 more `OpCompositeExtract`
instructions, and 52 fewer `OpAccessChain` and 22 fewer `OpLoad`
instructions, than `spirv-opt` gives. From v0.8.5 on, the writer loads each
member as `spirv-opt` does ("SPIR-V types for GPU memory" says why).

`spirv-opt` gives a function with an early `return` one exit, through a
switch region on a constant with only a default target (seen in the
disassembly of the samples). So its output has 19 `OpSwitch` and 20 fewer
`OpReturn` instructions in the samples. This is a different form, not a
saving.

`spirv-opt` after the c3sl optimizer gives about the same result as
`spirv-opt` alone. So the c3sl optimizer does not block a later `spirv-opt`
step. The GPU tests of `gpu.c3l` pass with shaders from the optimizer.
A GPU benchmark outside this repository (an NVIDIA RTX 4090, on
2026-12-11) found no kernel slower with the optimizer than with `-O0` or
with `spirv-opt`. A kernel with integer control flow (`if`, `break`,
`continue`, `continue` in a switch, nested loops, nested switches, a
64-bit switch selector, `do`-`while`, and inlined functions with early
returns) gave the same bits as the same C3 functions on the CPU, with each
form of the optimizer. In a float kernel, the output of the optimizer
differs from the output of `-O0` in the last bit of some values, as the
output of `spirv-opt` does. The SPIR-V of that kernel has the same float
operations with and without the step that removes repeats, so the
difference comes from how the driver compiles them.

### SPIR-V types for GPU memory

Vulkan does not allow explicit layout decorations (`Offset`, `ArrayStride`)
on the type of a variable in `Function` storage. `spirv-val` reports
`VUID-StandaloneSpirv-None-10684` for such a variable. So the writer makes
two SPIR-V types for each struct and each array: one with the C3 layout for
GPU memory and the push block, and one without decorations for values and
local variables. The writer goes from one to the other part by part. A load
through a GPU address reads each scalar, vector, and matrix with an `OpLoad`
of its own and builds the value with `OpCompositeConstruct`. A load from a
uniform or a storage buffer or from the push block takes the whole value and
converts it with `OpCompositeExtract` and `OpCompositeConstruct`. A store
writes each scalar, vector, and matrix with an `OpStore` of its own.
I checked both facts with `spirv-val` for Vulkan 1.3 and the scalar block
layout.

`OpCopyLogical`, and an `OpLoad` or an `OpStore` of a whole record, would be
shorter and are valid, but the drivers of AMD for Windows crash on records
that a shader takes whole. On 2026-12-31, I compiled a small shader of each
form with a driver of May 2022, for cards of the RX 400 to the RX 6000
series. It crashes on a load or a store of a struct or an array whose
pointer comes straight from `OpConvertUToPtr`, also when nothing uses the
loaded value. The same load or store through an `OpAccessChain` or in a
buffer compiles there, and so does `OpCopyLogical` by itself. A driver of
December 2026 for the RX 7000 series compiles each form. Version 25.8.1
crashed on an RX 570 on shaders of v0.8.2, which had `OpCopyLogical` and
whole stores. So the writer takes no record whole through a GPU address, and
`scripts/spirv_layout.py` finds a shader that does (section 12).

A matrix type has one form. A struct member in the explicit layout that is a
matrix, or an array of matrices, has the decorations `ColMajor` and
`MatrixStride`, with the size of one column as the stride. SPIR-V allows
these decorations on a struct member only. So a pointer into GPU memory to a
matrix, or to an array of matrices, points to a struct with that one member
(`Writer.matrix_struct`), and an access chain selects the member. `glslang`
writes the same form for a buffer reference. `spirv-val` (SPIRV-Tools
v2026.3) also accepts a pointer to a bare matrix, but then nothing in the
module says where the second column is: NVIDIA's driver and Intel's Windows
driver read the matrix right, and Mesa (25.2.8 on an Intel GPU, and its
software driver) does not. `scripts/spirv_layout.py` finds such a pointer
(section 12).

A load or a store in GPU memory converts the address with
`OpConvertUToPtr`. It has the `Aligned` operand with the alignment that the
checker knows for that address.

A module that reads or writes through a `GpuPtr` uses the
`PhysicalStorageBuffer64` addressing model and declares the
`PhysicalStorageBufferAddresses` capability, which needs the
`bufferDeviceAddress` feature. The `VK_VERSION_1_3` block of `vk.xml`
requires that each device supports the feature, but a host must still enable
it. So every other module uses the `Logical` addressing model, and a shader
that uses buffer bindings only (language, section 9.1) needs no
`bufferDeviceAddress`. The writer declares the capability with the first
pointer type in `PhysicalStorageBuffer`. A `GpuPtr` is a 64-bit integer, so
most modules that use one also declare the `Int64` capability. Vulkan 1.3 does not require
`shaderInt64`. A build with `--without shaderInt64` writes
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
| Optimizer | Yes, on the c3sl IR (decision 18) | No | Yes |
| Risk | The SPIR-V specification is stable and `spirv-val` checks every output | Low | Alpha release, changing fast |
| Work | Medium | Small | Small after the gaps close |

**Recommendation: write SPIR-V directly.** Three reasons decide this:

1. The main purpose is layout sharing. Only direct SPIR-V lets `c3slc` place
   every member at the offset that C3 uses.
2. The root pointer model, a GPU address in the push constant block, is
   built on physical pointers and push constants. SPIR-V has both as basic
   features.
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
     padding that fixes the problem. A project that must run without the device feature uses this profile.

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
  entry point needs. With the option `-g`, the file also holds debug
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

struct ReflectedPointer {
    uint offset;
    uint alignment;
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
    ulong access_hash;
    ReflectedBinding[] bindings;
    ReflectedPointer[] push_pointers;
    ResourceUsage[] resources;
}

fn bool EntryReflection.push_is_aligned(&self, char[] push);
```

- `stage` is the `VkShaderStageFlagBits` value of the stage.
- `local_size` is the workgroup size of a compute, task, or mesh entry
  point, and zero for the other stages.
- `push_size` is the size of the push block in the SPIR-V: the end of its
  last member, or 0 when the entry point has none. The block holds the leaf
  members of the push struct (language, section 8.1), so it has no tail
  padding, and `push_size` can be smaller than the C3 size of the push
  struct. When the optimizer removes an unused `@Push` input, the emitted
  module has no push block. Its `push_size` is 0 and `push_pointers` is empty.
  A build with `-O0` reports the block if it emits one.
- `workgroup_memory_size` is the sum of the sizes of the workgroup
  variables that the entry point uses.
- `subgroup_operations` and `needs_scalar_block_layout` have the values of
  the two constants above.
- `features` lists the optional device features that the SPIR-V needs. Its
  type is the bitstruct `c3sl::DeviceFeatures : ulong`, with one `bool`
  member for each feature (language definition, section 14). The binding
  names the members that are set, as in `{ .shader_int64 = true }`, and
  leaves out the field when none is set.
- `bindings` has one element for each `@Binding` variable that the entry
  point uses, in the order of the set and then the binding. `count` is the
  length of a resource array or an array of buffers, 1 for one resource or
  one buffer, and 0 for an array without a length. `descriptor_type` is a `VkDescriptorType` value: `SAMPLER` (0)
  for a sampler, `SAMPLED_IMAGE` (2) for a texture, `STORAGE_IMAGE` (3) for
  an image, and `ACCELERATION_STRUCTURE_KHR` (1000150000) for an
  acceleration structure, `UNIFORM_BUFFER` (6) for a uniform buffer,
  `STORAGE_BUFFER` (7) for a storage buffer, and `UNIFORM_BUFFER_DYNAMIC`
  (8) and `STORAGE_BUFFER_DYNAMIC` (9) for a buffer with `@Dynamic`. The
  values come from `vulkan_core.h` of the Vulkan SDK 1.4.357.
- `push_pointers` has one element for each `GpuPtr` and `GpuConstPtr` in
  the push block, also in a nested struct or an array, in the order of the
  offset. `offset` is the byte offset of the pointer in the push block.
  `alignment` is the C3 alignment of the type that it points to: the
  alignment of the `Aligned` operand of a load or a store through it. The
  address that the host writes at `offset` must be a multiple of
  `alignment` (language, section 4.4). The binding leaves out the field
  when the push block has no pointer.
- `push_is_aligned(push)` takes the bytes of a filled push block, at least
  `push_size` of them. It is true when each pointer of `push_pointers` holds
  a multiple of its alignment. The zero address passes. A host should call
  it before each draw or dispatch, at least in a debug build, because no
  compiler can see the address.
- `layout_hash` identifies the layout of the shared structs that the entry
  point uses in GPU memory: the structs that get a layout check (below). It
  is the 64-bit FNV-1a hash of a text with one block for each struct, in the
  order of their full names. A block has a line with the full name of the
  struct and its size, then a line for each member with its offset, its
  type, and its name. A struct of a shader file is not in the text, because
  the host cannot see it.
- `access_hash` identifies `resources`. It is the 64-bit FNV-1a hash of a
  text with one line for each element, in their order, with every field but
  `offset` and `push_offset`. So it changes when an access changes: a new
  mode, another member, another resource, or another resolution or reach.
  It does not change when only a function body or an offset changes, and it
  is the same with `-O0` and `-g`. A layout change shows in `layout_hash`.
  A host can compare the two hashes with the values that it saw before, to
  know what to check again. Neither hash covers the offsets of a struct of
  the shader file, such as a push struct that the `.c3sl` file declares:
  `layout_hash` covers only the shared structs. So a host that caches the
  `offset` or `push_offset` of an element must read them again from the new
  reflection data after a hot reload, also when both hashes are the same.
- `resources` lists the resources and the memory that the entry point uses,
  and the member that selects each one (language, section 7). The access
  analysis finds them (section 5). The binding leaves out the field when
  the list is empty. The next paragraphs describe one element.

**Resource usages.** One `c3sl::ResourceUsage` names one place and one
resource that it selects. All accesses of the same place and resource add
their modes to one element. Two views of one binding with another image
shape, such as a `Texture2d` and a `Texture2dMs` alias, stay two elements,
because each needs its own image. The elements are in the order of `origin`,
`origin_set`, `origin_binding`, `pointer_path`, `struct_name`,
`member_path`, `kind`, `set`, `binding`, `dimension`, `texel_kind`, `multisampled`, and
`format`.

| Field | Meaning |
|---|---|
| `origin` | Where the place is: `DESCRIPTOR`, `PUSH_CONSTANT`, or `GPU_POINTER` |
| `origin_set`, `origin_binding` | For `DESCRIPTOR`: the binding that is the resource, or the buffer binding that holds the member |
| `push_offset` | The offset of the member in the push block, or of the first pointer of `pointer_path` |
| `pointer_path` | For `GPU_POINTER`: the chain of pointer members from the push block or a buffer binding to the struct, as `scene->instances[]`. `[]` marks a run-time index, and `...` a chain that repeats a type. |
| `struct_name` | The full name of the type that `member_path` starts in |
| `member_path`, `offset` | The member in that type, as `cascades[]`, and its offset. An empty path is the binding itself. |
| `kind` | `BUFFER` for memory and buffer bindings; `TEXTURE`, `STORAGE_IMAGE`, `SAMPLER`, `ACCELERATION_STRUCTURE`, `INPUT_ATTACHMENT`, `UNIFORM_TEXEL_BUFFER`, or `STORAGE_TEXEL_BUFFER` for a resource |
| `set`, `binding` | The binding of the resource that the member selects |
| `access` | The union of all access flags. A depth comparison sets `sampled` and `comparison` on both the texture and sampler. The access hash includes both flags. |
| `texel_kind` | A texture, storage image, texel buffer or input attachment has a numeric class of `FLOAT`, `UINT` or `SINT`. Buffers, samplers and acceleration structures have dimension and class `NONE`. Aliases with different classes stay distinct and affect the access hash. |
| `dimension`, `multisampled`, `format` | These fields describe an image or a texel buffer. `format` is the `@Format` name of a storage image or storage texel buffer, or empty. |
| `resolution` | `EXACT`, `CONSERVATIVE`, or `UNRESOLVED` |
| `reach` | `conditional`, `bounded`, and `indirect`, as `c3sl::AccessReach` |
| `array_count` | The length of the array that a run-time index selects in, or 1. For a binding without a path: its count, 0 for an array without a length. |

A member that holds a pointer gets a `BUFFER` element for the memory that
the entry point reads or writes through it. A member that holds an index
gets an element for the resource that it selects. So the `blend` entry
point of the bloom example in language section 7 gets four elements:
`root` in the push block (`BUFFER`, `read`), and `source` (`TEXTURE`,
`sampled`), `target` (`STORAGE_IMAGE`, `read` and `write`), and `sampler`
(`SAMPLER`, `sampled`) in `BloomInputs` at the end of `root`.

`EXACT` means that only this member selects the resource. `CONSERVATIVE`
means that the member may select it, and other values may too: a local
variable that two branches set, or a member at an offset that does not fall
on a value of the loaded type. A literal that can take the place of a member,
as in `index = inputs.use_backup != 0 ? 3 : inputs.target`, adds an element
for the binding without a path, also `CONSERVATIVE`: the table does not
name one element of a resource array, so it covers the binding. `UNRESOLVED` means that run-time data that
the compiler cannot follow selects the resource, such as a varying input or
an index that mixes a member and other data. Such an element has the
binding and no path. The host must then treat every resource of that
binding as used: uncertainty never means that a resource is unused.

`reach` says how an element reaches its resource. It adds to the
resolution, and it never removes an element:

- `conditional`: each access of the element runs only under a condition,
  in an `if`, a `switch`, or a loop, or after a statement that can leave the
  block. The entry point can use the resource, but it may not. One access
  without a condition makes the element unconditional.
- `bounded`: a run-time index selects in an array of `array_count`
  members, as `cascades[]` in a `uint[4]`. The element stands for each of
  the 4 members.
- `indirect`: a chain of GPU pointers with a run-time index, or a chain that
  repeats a type, reaches the struct, as
  `scene->instances[]->materials[]`. The element stands for the member in
  each struct that the chain can reach, so the host must look at the data to
  find the resources.

An element without a reach flag and with the resolution `EXACT` is exact:
one member, always used, at one place.

Four methods of `c3sl::ResourceUsage` classify an element for the host.
`reads()` is true for a `sampled`, `read`, or `atomic` access, and `writes()`
for a `write` or `atomic` access, because an atomic operation reads and
writes. A `query` alone is neither. `is_resolved()` is true unless the
resolution is `UNRESOLVED`. `requires_conservative_tracking()` is true when
the element stands for more than one resource, so the host must make each
of them ready: an `UNRESOLVED` element, a `bounded` or `indirect` reach, or
a `DESCRIPTOR` element without a path on a binding whose `array_count` is
not 1. The last one comes from a literal index, such as `images[3]`: the
table names the binding, not the element. A `conditional` reach or a
`CONSERVATIVE` element of a member needs only the resource of its member.
So an element that is not resolved always needs conservative tracking.

The run-time compile returns the same list, and
`destroy_compiled_shaders` frees its strings.

A host that parses the SPIR-V can find most features from its capabilities
instead. The field is for a host that does not parse the SPIR-V, and it
separates the features that share one capability: one
`Int64Atomics` capability can need `shaderBufferInt64Atomics`,
`shaderSharedInt64Atomics`, or both.

**Debug information.** With `-g`, as with `c3c -g`, each SPIR-V file holds
the instructions of the extended instruction set
`NonSemantic.Shader.DebugInfo.100`, so a graphics debugger can show the
source of each instruction and step through it. `-g` also turns the
optimizer off (section 5). The file has the form that `glslang -gVS` gives
for a GLSL shader:

- the extension `SPV_KHR_non_semantic_info` and the import of the set;
- one `DebugSource` for each source file that has code in the entry point:
  the shader file, and each shared `.c3i` or `.c3` file whose functions it
  calls. It holds the path and the full source text in `OpString`
  instructions. A text that does not fit in one `OpString` continues in
  `DebugSourceContinued` instructions;
- one `DebugCompilationUnit`, for the file of the entry point. SPIR-V has no
  language number for C3, so the language is `Unknown` (0);
- one `DebugFunction` for each function, at its name, and a
  `DebugFunctionDefinition` in its first block;
- a `DebugScope` of the function at the start of each block, and a
  `DebugLine` with the line and the column of the first token of each
  statement, before the first instruction of the statement. The return at
  the end of a function has the line of its closing brace;
- a `DebugLocalVariable` and a `DebugDeclare` of its `OpVariable` for each
  named local variable and parameter, at its name. The declarations are in
  the first block, after the `DebugFunctionDefinition`. A variable has a
  debug type when its type is a number, a vector, a matrix, an array, or a
  struct of them: `DebugTypeBasic`, `DebugTypeVector`, `DebugTypeMatrix`,
  `DebugTypeArray`, or `DebugTypeComposite` with a `DebugTypeMember` for
  each member. As in `glslang -gVS`, the sizes and the member offsets are 0.
  A variable of another type, such as a resource or a pointer, has no
  declaration.

The file has no `DebugLexicalBlock`, so each variable has the scope of its
function, and no `DebugGlobalVariable`. The instruction numbers come from
`extinst.nonsemantic.shader.debuginfo.100.grammar.json` of the Vulkan SDK.
Each number operand is the id of a 32-bit constant, so the debug
information needs no capability. Without `-g` the file has none of these
instructions. `scripts/check_conformance.py` compiles each case with `-g`,
and `spirv-val` accepts the result. `spirv-val` also accepts the `-g` output
of each file in `test/shaders/`. Its structure matches that of
`glslang -gVS`. It was not checked in a graphics debugger.

For example, `triangle.c3sl` declares `module demo::triangle;` and has the
entry points `vertex` and `fragment`. It imports the shared file
`triangle.c3i`. `c3slc` writes `triangle.vertex.spv`, `triangle.fragment.spv`,
and one `triangle.c3` binding. The shared `.c3i` file produces no output of
its own. Two modules of one build whose names end in the same word are an
error, unless the build asks for full names (`demo.triangle.vertex.spv`).

### Why one file for each entry point

A SPIR-V module declares its capabilities one time, for all its entry points.
Vulkan accepts a module only if the device supports every capability that the
module declares (rule `VUID-VkShaderModuleCreateInfo-pCode-08740`). A host
that checks the capabilities before it creates the module applies the same
test to the whole module.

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
- Loading costs nothing more. A pipeline takes one shader module for each
  stage in any case.

The SPIR-V writer can still put several entry points into one module (section
3.4 shows that such a module is valid). A combined output can become an
option later if a use for it appears.

### The generated binding

A generated binding looks like this. `c3c` 0.8.6 compiles this form.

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
    .access_hash               = 0x51d7e0a93c2b46f8,
    .bindings                  = {
        { .set = 0, .binding = 0, .count = 0, .descriptor_type = 2 },
    },
    .push_pointers             = {
        { .offset = 0, .alignment = 8 },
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
and its layout hash and access hash are example values.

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

With `--depfile <file>`, `c3slc` also writes a dependency file, so a build
program can run `c3slc` again only when a source file changed. The file is
one rule in the Make format. The targets are the output files: the bindings,
and then the SPIR-V files. The dependencies are the input files and all
files that they import, also those of the support library. `c3slc` writes
the file last, and only when the compile succeeds. The rule does not know of
a new file that adds declarations to an imported module, or of a new version
of `c3slc`. I checked the file with Ninja (`depfile`) and GNU Make
(`include`) on Windows: each runs `c3slc` again after a change of a shared
`.c3i` file, and not without a change. Ninja needs each target as an output
of its `build` line, with the first binding first.

The host code imports the generated binding. It gives the SPIR-V bytes and
the entry point name of each stage to its graphics library. Section 2 of the
language definition has an example. A host library can also take the reflection data
of each entry point, such as `scene_pass::VERTEX_REFLECTION`, to check the
SPIR-V against it, or to find the device features that the entry point needs
(section 10).

**At run time.** This path is for shader reload during development, and for
shader source that the program holds in memory. The program compiles c3sl
source while it runs. The source can come from files or from memory.

- The c3sl repository has the library `lib/c3slc.c3l`. Its manifest
  provides the module `c3slc` from the folder `compiler`, and it depends on
  the support library. A program that uses it lists both `c3slc` and
  `c3sl`.
- `c3slc::compile_shaders` compiles the sources of a `CompileOptions`. It
  returns a `CompiledShaders` with one `CompiledEntry` for each entry point:
  the name, the SPIR-V bytes, and the reflection data, the same values that
  the binding has. On an error it returns a fault, and it writes the
  diagnostics as text, in the form of the command line.
- The inputs are files on disk (`inputs`) and texts in memory (`texts`).
  Each `SourceText` has a path and a text. The path names the text in the
  diagnostics, and its end gives the kind: `.c3sl`, `.c3i`, or `.c3`. An
  import finds the files of the search directories (`search_dirs`) and the
  `.c3sl` and `.c3i` texts of `library`. So a program can compile with no
  file on disk, when `library` holds the files of the support library and
  the shared files. The compiler copies each text.
- A text replaces a file of a search directory with the same path, and an
  input replaces a library text with the same path. So a reload can give
  the edited text of a shader under the path of its file. A path that does
  not end in a known kind is an error (`UNKNOWN_SOURCE_KIND`), also for the
  command line. Two inputs, or two library texts, with the same path are an
  error (`DUPLICATE_SOURCE`).
- `compile_shaders` can also return the files that the compile used, in a
  `UsedSources`: each path, and where its text came from (`DISK`, `TEXT`,
  or `LIBRARY`). It fills the list also when the compile fails, so a host
  knows which files to watch for a reload. The used files are the inputs
  and every file that declares a module that the compile imported. A C3
  module can have more than one file, so a new file that declares an
  imported module changes the result, but no used file changed. A cache
  key from the used files must so also include the set of library paths
  and the files of the search directories.
- `c3slc::VERSION` is the version of the compiler. A cache key can include
  it. It changes only at a release, so a build between two releases has the
  version of the last release. For builds between releases, include the exact
  compiler revision or a digest of the compiler in the key. Rebuild stored
  bindings and reflection data if their schema changes. Adding `texel_kind`
  changes the access hash of each usage, including a usage with class `NONE`.
- `compile_shaders` compiles on a new thread with a stack of 128 MB, and the
  call waits for it. The compiler recurses on the nesting of the source, and
  the large stack lets it accept 4096 levels of nesting (language, section
  12) on any thread of the caller. The system reserves the stack and commits
  only the pages that the compile uses. The new thread has its own
  temporary allocator, so a caller needs no `@pool_init`. The allocator and
  the `messages` of the caller are used on the new thread while the caller
  waits. The command line compiles on the same kind of thread. The step
  functions, such as `find_modules` and `check_modules`, run on the thread
  of their caller. A caller of them runs them in `run_on_compile_thread`,
  or code with deep nesting can overflow its stack.
- The compiler has no global or thread-local state of its own, so threads
  can call `compile_shaders` at the same time, each with its own options.
  The working memory is freed before the call returns: only the
  `CompiledShaders` and the `UsedSources` stay, until their destroy call.
- The compile lexes the header of each library text to find its modules, and
  it parses and checks only the files of the modules that the inputs
  import, directly or not. A library text that declares a module of an
  input is part of that module. Two files with the same module name are one
  module, as in C3, so two declarations of one name in them are an error.
  In a debug build, the compile takes about 0.4 ms more for each library
  text of 3 KB, and in an `-O2` build about 0.13 ms more.
- A host library can keep the run-time compile in a part of a module that
  `c3c` compiles only with a feature flag. A program without the flag then
  does not need the compiler library. I checked with `c3c` 0.8.6 that
  without the flag, `c3c` ignores the part and its imports. The main user,
  `gpu.c3l`, does this.
- The host compares the layout hash of the new entry point with the hash in
  the binding of the program. When they differ, the reload fails: a shared
  struct changed, so the program must be built again.

A reload can change the body of a function, add a function, or change a
struct of a shader file. A reload that changes a shared struct, or that
starts to use another shared struct in GPU memory, gets a new layout hash
and fails.

## 10. What a host library does

c3sl writes SPIR-V for Vulkan 1.3. A host library loads it and creates the
pipelines. To run every c3sl shader, a host library does these things:

| Task | Needed for |
|---|---|
| Take the SPIR-V bytes and the entry point name of each stage from the binding (section 8). | Every shader |
| Enable `scalarBlockLayout` when the device has it. Refuse an entry point whose constant `<ENTRY>_NEEDS_SCALAR_BLOCK_LAYOUT` is `true` on a device without it. SPIR-V has no capability for this feature, so the SPIR-V does not show it. | The `scalar` validation profile |
| Enable `shaderZeroInitializeWorkgroupMemory`. The `VK_VERSION_1_3` feature requirements of `vk.xml` include it, so every Vulkan 1.3 device has it. SPIR-V has no capability for it either. Without it, the validation layer reports `VUID-RuntimeSpirv-shaderZeroInitializeWorkgroupMemory-06372`. | A `@Workgroup` variable without `@noinit` |
| Enable `bufferDeviceAddress`, and put the address of each buffer in the push block or in GPU memory. Only an entry point with `features.buffer_device_address` set needs it. | A load or a store through a `GpuPtr` |
| Create a descriptor set layout from the `bindings` of the reflection data, and bind each buffer range at an offset that is a multiple of `minUniformBufferOffsetAlignment` or `minStorageBufferOffsetAlignment`. For a dynamic buffer, give that offset to `vkCmdBindDescriptorSets`, in the order of the `bindings`. | Buffer bindings and resources (language, sections 9 and 9.1) |
| Enable `uniformBufferStandardLayout`, which the `VK_VERSION_1_2` block of `vk.xml` requires of every device. | A uniform buffer with `features.uniform_buffer_standard_layout` set |
| Enable `vertexPipelineStoresAndAtomics` or `fragmentStoresAndAtomics` when the device has it. | A vertex or a fragment entry point that changes a storage buffer or an image |
| Enable `shaderInt64` when the device has it. For a device without it, build with `--without shaderInt64` (language, section 17.6). | `GpuPtr` and the 64-bit integer types |
| Enable `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics` when the device has them. | Atomic operations on `long` and `ulong` |
| Compare the constant `<ENTRY>_SUBGROUP_OPERATIONS`, or the subgroup capabilities of the SPIR-V, and the stage with the groups and the stages that `VkPhysicalDeviceSubgroupProperties` reports. | Subgroup operations |
| Optional: compare the reflection data (section 8) with the SPIR-V, and take the device features from it. | Checks before pipeline creation |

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
- **Behavior on a GPU.** The tests of c3sl need no GPU. The main user,
  `gpu.c3l`, pins c3sl as a submodule and runs c3sl shaders of every stage
  in its GPU tests. Among them is a workgroup histogram with more than one
  workgroup, whose result must match the CPU. A change of c3sl reaches those
  tests when `gpu.c3l` moves its pin.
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
  `address_bodies.txt` the cases for the operations on a `GpuAddress`, and
  `buffer_bodies.txt` the cases for uniform and storage buffers. The
  script compiles each accepted case a second time with
  `--without shaderInt64` (language definition, section 17.6).
  The cases are compute bodies, so a vertex or fragment feature has its test
  shader in `test/shaders`, such as `quad.c3sl`. `subgroups.c3sl` has the
  quad operations in a fragment entry point.
- **Strides and offsets.** `spirv-val` does not report a matrix without a
  `MatrixStride` behind a GPU address (section 5). `scripts/spirv_layout.py`
  follows each pointer into GPU memory, a buffer, and the push block, and
  reports a matrix or an array without a stride, a member without an `Offset`,
  and a wrong `Aligned` operand. It also reports the forms on which AMD's
  drivers crash. The three check scripts run it on each module that they
  compile, and the unit tests check the strides, the offsets, and the loads of
  whole records of each module that they write
  (`test/unit/layout_fixture.c3`).
- **Layout rules of buffers.** `scripts/check_layouts.py` compiles a list of
  struct layouts in a uniform and in a storage buffer. For each one, the
  layout feature in the reflection data (nothing,
  `uniformBufferStandardLayout`, or `scalarBlockLayout`) must be the first
  option with which `spirv-val` accepts the SPIR-V (language definition,
  section 9.1).
- **Optimizer.** `test/unit/test_optimize.c3` checks the IR after each pass,
  and also the cases that a pass must not change: a slot that a switch
  with a `nextcase` stores, a store to a part of a slot, a call with a
  `return` inside a loop, a value from inside an `if` that the code after
  the `if` repeats, a division by zero, a shift by the width of the type,
  and a constant index out of range. The merge tests cover an `if`, a loop
  counter with `break` and `continue`, a `return` in an `if`, a `do`-`while`,
  and a switch with `break`, with and without a default body, and count the
  `OpPhi` instructions. The writer tests check that the push block and a
  record are not built when the code only takes them apart, that a record
  that the code stores whole is built, and that the loads of its members come
  before a later store to the same memory. The inlining
  tests cover a guard `return`, a `return` in a switch at the end of the
  function, and one before its end, which keeps the loop that runs once.
  The other checks run with the optimizer on, because it is the default.
- **Run-time compile.** `test/unit/test_reflection.c3` compiles a shader
  from a file and from the same text in memory, and checks that the SPIR-V
  and the layout hash are equal. It also compiles with no file on disk,
  with a library text that replaces a file, and with an edited text. It
  checks the errors in a text, a path of an unknown kind, two sources with
  one path, and that the result frees its memory. It checks the list of
  used files and their origins, also after an error, and that each file of
  an imported module with two files is in the list.
- **Resource access.** `test/unit/test_access.c3` checks the access
  attributes on struct members, and the accesses that the analysis finds:
  members that reach a resource through helper functions, a chain of
  pointers with run-time indexes, a walk through a linked list that ends, a
  varying index that stays unknown, a local variable that two branches set,
  an index that mixes a member and run-time data, buffer bindings, and
  atomic operations. It also checks the resource usages of the reflection
  data, with their resolution and reach flags, the same with and without
  the optimizer, and the access check: each
  missing mode on a member, a pointer member, and a binding, with its notes,
  and `--strict-access` with and without `@IndirectAccess`. A copy of the
  texture heap of `gpu.c3l` in the test text stands for the real library.
- **Limits.** `test/unit/test_limits.c3` checks the error for code that
  nests too deep and for a type with 300000 suffixes, a compile of a chain of 4000 operators, of 4000 nested
  blocks, and of 1023 nested `if` statements, the error for 1024 nested `if`
  statements, the depth after the inlining of a function with many early
  returns, a compile from a new thread without `@pool_init` and
  from four threads at once, the
  tests of a switch with 1100 cases, in groups that follow one another, and the error
  for a switch with 16384 cases with statements.
  `test/data/conformance/limit_bodies.txt` has a case at the nesting limit
  and one past it. `test/unit/test_optimize.c3` checks that the optimizer
  keeps the calls of a big function with two call sites, and that a chain
  of 40 functions that each call the next two times stays small.
  `scripts/compare_optimizer.py` compares the size of the SPIR-V with
  `spirv-opt -O` and runs `spirv-val` on each output. It needs `spirv-opt`,
  so the continuous integration does not run it.
- **Continuous integration.** `.github/workflows/ci.yml` runs on Linux for
  each push to `main`, each tag, and each pull request. It installs `c3c`
  0.8.6 and the Vulkan SDK 1.4.357.0, for `spirv-val`. Then it builds
  `c3slc` and runs the unit tests, the support tests,
  `scripts/check_shaders.py`, `scripts/check_conformance.py`, and
  `scripts/check_layouts.py`. It needs no GPU.

## 13. Roadmap

| Phase | Content | State |
|---|---|---|
| 1. Compute | Parser for shared declarations and function bodies. Layout engine and layout checks. `GpuPtr{Type}`. Push block. Module variables (`tlocal` and `@Workgroup`), local pointers, atomic operations, and barriers. SPIR-V writer for compute. | Done |
| 2. Graphics | Vertex and fragment stages, stage inputs and outputs, resource arrays, texture functions, the matrix types, several entry points in one shader file. | Done |
| 3. Language breadth | Methods, generic structs and functions, `switch`, `foreach`, shared functions in `.c3` files, the rest of the `std::math` subset, subgroup operations, source line information. | Done |
| 4. Mesh and ray tracing | Task and mesh stages, the task payload that a task workgroup shares, ray queries, the six ray tracing stages. | Done |
| 5. Run-time compile | The compiler as a library in a host program, shader reload, reflection data in the binding, and the layout hash (sections 8 and 9). | Done |
| 6. Shokado backend | Only when Shokado has physical pointers and push constants. | Deferred |
| 7. Optimizer | Inlining, slot promotion, merge values (`OpPhi`), narrow loads, constant folding, removal of repeats, and removal of dead code on the c3sl IR (section 5). | Done |

Phases 1 to 5 are in c3sl v0.1.0 (2026-12-05). Each phase was done when the
shaders of its stages ran from c3sl in the GPU tests of `gpu.c3l`. The steps
of each phase are in the git history of this document. Phase 6 stays
deferred until Shokado has physical pointers and push constants.

## 14. Decisions

| # | Subject | Decision | Status |
|---|---|---|---|
| 1 | Validation profile | `scalar` is the default. `std430` is a supported build option, because existing projects follow the std430 rules. | Confirmed |
| 2 | Attribute names | `@CamelCase`, declared with `attrdef`: `@Vertex`, `@Location(0)`. | Confirmed |
| 3 | Implementation language | C3. | Confirmed |
| 4 | SPIR-V output | One file for each entry point: `triangle.c3sl` with `vertex` and `fragment` gives `triangle.vertex.spv` and `triangle.fragment.spv`. | Confirmed. It replaces the first decision, one file for each shader module. |
| 5 | Host binding | One generated C3 file for each shader module. For each entry point it has the embedded bytes, the name, the feature constants, and the reflection data (section 8). It also has the layout checks. It has no shared declarations. | Confirmed; the form follows decision 4. Changed on 2026-12-04 with the owner's agreement: the binding also has the reflection data, so a host reads it with no parser and no second file. |
| 6 | `scalarBlockLayout` at pipeline creation | The binding says for each entry point whether it needs `scalarBlockLayout`. The host library takes the value when it creates a pipeline. | Confirmed |
| 7 | Vector and matrix types | The host and the shader use the support library types. Those types are the C3 vectors and the `std::math` matrix types, so no conversion exists. | Confirmed as a direction. The design is in section 4.2 of the language definition. |
| 8 | GPU pointer | `struct GpuPtr <Pointee> { GpuAddress address; }` replaces the first form, `typedef Ptr <Pointee> = ulong;`. `GpuAddress` is declared one time, in the support library. | Confirmed, with the set of operations in the notes below. |
| 9 | `bool` in GPU memory | Not allowed. A `bool` stored as an 8-bit integer would make a shader need the optional 8-bit storage features because of one member. | Confirmed |
| 10 | Read-only pointers | `GpuConstPtr{Type}`, a form of `GpuPtr` without the write operations. It changes no behavior in Vulkan: `c3c` refuses a write, and the SPIR-V only gets the `NonWritable` decoration (language definition, section 17.1). | Confirmed on 2026-12-02 as deferred. Changed on 2026-12-05 with the owner's agreement: implemented. |
| 11 | Mutable module variables | They are in the language. The declaration always names one of two kinds: `tlocal` for one invocation, `@Workgroup` for one workgroup. A mutable global variable with neither is an error. A workgroup variable starts at zero unless it has `@noinit`. | Confirmed |
| 12 | Atomics, barriers, and workgroup memory | The atomic operations of the C3 standard library, with a local pointer as the target. `&ptr[i].member` is legal and gives a local pointer into GPU memory. Two barrier functions. Subgroup operations with the GLSL names. Section 16 of the language definition has the design. | Confirmed. Extended on 2026-12-05 with the owner's agreement by the designs of section 17 of the language definition, such as a third barrier function, `subgroup_barrier`. |
| 13 | Tests on a GPU | c3sl is self-contained: its tests need no GPU and no host library. The main user, `gpu.c3l`, is the real application test: it runs c3sl shaders in its GPU tests. | Confirmed on 2026-12-03. Changed on 2026-12-04. The migration of `gpu.c3l` that it planned was merged on 2026-12-05. |
| 14 | Run-time compile | The compiler library is `lib/c3slc.c3l`. A host library can keep its run-time compile behind a feature flag, so a program without the flag does not link the compiler. `c3slc` writes the reflection data in the binding (decision 5), and the host can compare it with the SPIR-V. A reload compares the layout hash of the new entry point with the hash in the binding, and fails when they differ. | Confirmed on 2026-12-04. A reload that starts to use another shared struct also fails, and that is accepted: the `.c3i` files define the ABI, most shaders use it as it is, and new data usually comes with a new struct, which needs a rebuild in any case. |
| 15 | How a host library gets c3sl | The c3sl repository is public, under the MIT license. A host library pins it as a git submodule. Git tags mark the releases of c3sl. A host needs the support library `c3sl.c3l` for its shared files, and `c3slc` for its shaders. | Confirmed on 2026-12-04. The first tag, `v0.1.0`, is from 2026-12-05. |
| 16 | Buffer bindings | `@Binding(set, binding)` with `@Uniform` or `@Storage` on a module variable of data makes a uniform or a storage buffer binding, and `@Dynamic` gives it a dynamic offset. A storage buffer can hold an array without a length, and `@BufferArray` makes an array of buffers (language definition, section 9.1). A module that does not read or write through a `GpuPtr` uses the `Logical` addressing model, so it needs no `bufferDeviceAddress`. The reflection data lists that feature, the store features of the vertex and fragment stages, and `uniformBufferStandardLayout`. | Confirmed on 2026-12-05 at the owner's request, so that a project can use c3sl without buffer device addresses. The details were chosen in the owner's absence and are in the notes below. |
| 17 | Rules in the source | Proposed: `@Std430` and `@Without(features)` on an entry point state the layout and feature rules in the source. The build options stay as rules for every entry point, and the two add up (language definition, section 5.2). | Open. Proposed on 2026-12-06 at the owner's request. The owner agreed the same day that `@Std430` names both uses, on a struct and on an entry point. The rest waits for the owner's agreement, and `c3slc` does not implement it. |
| 18 | Optimizer | `c3slc` optimizes the c3sl IR between the lowering stage and the SPIR-V writer, with the passes of section 5. It does not depend on SPIRV-Tools. It is on by default; `-O0` and `-g` turn it off. | Confirmed on 2026-12-10 at the owner's request: an optimizer on the IR, not on SPIR-V and not with SPIRV-Tools linked in. The details (the passes, the default, `-O0`, and `-g`) were chosen in the same change and wait for the owner's review. |

The confirmations of decisions 1 to 12 are from 2026-12-02. On 2026-12-05,
with the owner's agreement, decisions 1, 6, 7, 8, 13, 14, and 15 were
reworded without the details of `gpu.c3l`. No decision changed.

Notes on decision 16, the choices made in the owner's absence on 2026-12-05:

- The syntax is the one that the attribute table of the language definition
  already reserved: `@Uniform` and `@Storage` next to `@Binding`.
- The type of a buffer is the one member of a `Block` struct. So the shared
  struct never gets the `Block` decoration, and a `GpuPtr` can still point
  to it.
- A uniform buffer is read-only, and only a storage buffer holds an array
  without a length. SPIR-V and Vulkan have these limits.
- `.len` gives a `uint`, as `.len` of a fixed array does, because c3sl has no
  `usz`. C3 gives a `usz`, so a shader writes `(uint)items.len` for a
  variable.
- The three new layout and store features are members of
  `c3sl::DeviceFeatures`, not separate fields as `needs_scalar_block_layout`
  is. So the reflection data keeps one place for the features.
- The `std430` rules now follow the relaxed block layout of Vulkan 1.1 for
  vectors. Before, `c3slc` reported `scalarBlockLayout`, or an error with the
  `std430` profile, for some layouts that Vulkan 1.3 accepts without it.
  `scripts/check_layouts.py` checks the new rule with `spirv-val`.
- A storage image has the same Vulkan rule as a storage buffer in a vertex
  or a fragment shader. So it also gets `NonWritable` when the entry point
  does not change it, and a change lists the store feature.
- A buffer with a dynamic offset has `@Dynamic` next to `@Uniform` or
  `@Storage`. Its SPIR-V does not change. Only the descriptor type in the
  reflection data changes.
- An array of buffers has the attribute `@BufferArray`. The C3 type alone
  cannot mark it: `Frame[4] frames @Uniform` is one buffer that holds an
  array, which is a common use and the meaning that C3 gives the type. An
  attribute keeps `frames[i].tint` valid C3. The owner asked for arrays of
  buffers on 2026-12-06 and confirmed the name `@BufferArray` the same day.
- An index into an array of buffers that is not a constant is non-uniform,
  as an index into an array of resources is. Both now also declare the
  `DynamicIndexing` capability that Vulkan requires for such an index, and
  the reflection data lists the eight indexing features. So
  `c3sl::DeviceFeatures` grew from a `uint` to a `ulong`.
- The non-uniform features are optional, and some devices do not have them.
  So on 2026-12-06 the owner asked for a way out: `c3sl::uniform(i)` marks an
  index as dynamically uniform, and the access then needs only the
  `DynamicIndexing` capability. The default stays non-uniform, because a
  wrong uniform index gives undefined results and a wrong non-uniform index
  only costs a feature. `c3slc` does not check the promise. The pass
  `ir::mark_uniform_indexes` runs after the lowering. It carries the mark
  through operators, conversions, and locals with one store, so that
  `c3sl::uniform(i) % 4` needs no non-uniform feature.

Notes on decision 1:

- `scalarBlockLayout` has been a core optional feature since Vulkan 1.2 and
  is required by Vulkan 1.4.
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
  variable, and the phase of each part (section 13). The zero value needs
  the device feature `shaderZeroInitializeWorkgroupMemory` (section 10).

Decision 17 is open. The deferred items of section 17 of the language
definition are implemented.
