# Style

This guide is for all C3 code in this repository: the support library, the
compiler `c3slc`, the tests, and the examples. It is also for c3sl shader
files, because a `.c3sl` file is valid C3.

The basis is the
[style guide of `gpu.c3l`](https://github.com/fesoliveira014/gpu.c3l/blob/main/docs/contributing/style.md).
Sections 2, 6, 7, and 12 are adapted to a compiler project.

## 1. Language target

C3 0.8.6. C3 is pre-1.0; check syntax against the installed compiler, not
memory.

## 2. Modules and files

| Location | Module | Contents |
|---|---|---|
| `lib/c3sl.c3l/` | `c3sl` | The support library. `c3c` and `c3slc` both read it. |
| `compiler/` | `c3slc` | The public API of the compiler library. |
| `compiler/<area>/` | `c3slc::<area> @private` | One module for each area of the compiler: `driver`, `syntax`, `check`, `ir`, `spirv`, `emit`. |
| `cli/` | `c3slc::cli` | The command-line program. It calls only the public API. |
| `test/`, `examples/` | Their own module names | Tests and small complete projects. |

The front end (`syntax`, `check`) does not import code generation (`spirv`,
`emit`). The c3sl IR is the boundary between them (section 5 of the
[architecture document](../architecture.md)).

## 3. Naming

| Kind | Case | Examples |
|---|---|---|
| Variables, fields, parameters | `snake_case` | `member_offset`, `entry_point` |
| Functions | `snake_case` | `load_source`, `workgroup_barrier` |
| Structs, enums, typedefs, aliases | `PascalCase` | `GpuPtr`, `BarrierMemory` |
| Constants, enum values, faults | `SCREAMING_SNAKE_CASE` | `WORKGROUP`, `SOURCE_NOT_FOUND` |
| Shader attributes | `@CamelCase` | `@Vertex`, `@Location(0)`, `@Workgroup` |
| Modules | lowercase, `::`-separated | `c3slc::spirv` |
| Files | `snake_case` | `layout_check.c3` |

A built-in function that has a GLSL counterpart uses the GLSL name in
`snake_case`: `subgroup_exclusive_add`.

## 4. Definition order

Within a file, or within each banner section of a file grouped by domain:

```text
1. Typedefs
2. Aliases
3. Constants
4. Enums / bitstructs
5. Structs
6. Struct methods
7. Free functions
```

## 5. Lifecycle functions

A resource that the project owns uses free functions: `create_x` /
`destroy_x`. Not `Type.create` or `Type.free`.

Methods are for operations on an existing receiver that are not lifecycle
operations, such as `ptr.load()` on a `GpuPtr`.

## 6. Errors

A compiler has three kinds of failure. Each kind has one mechanism.

**An error in the source text is a diagnostic.** The source text is every
`.c3sl` and `.c3i` file that `c3slc` reads. A diagnostic has a file, a line,
a column, and a message, in the form of section 5.3 of the
[language definition](../language.md). `c3slc` collects the diagnostics of
one compilation and then fails with one fault. No source text, valid or not,
can cause an `assert` to fail or the compiler to stop without a diagnostic.

**A condition that the caller can act on is a fault.** A fallible operation
returns `T?` or `void?` and fails with a named fault:

```c3
fn char[]? load_source(Allocator allocator, String path);
return SOURCE_NOT_FOUND~;
```

Do not use bool out-parameters, null returns, `-1` sentinels, or global
error state. Use the most specific fault that fits.

**A broken rule of the code is a contract failure.** Choose the mechanism by
who can know that the rule is broken:

- `@require` on the function, for a rule that reads only the arguments of
  the call.
- `assert` for a rule that needs state, and for internal invariants.
- A fault only for a condition that the caller cannot know before the call.

In unsafe builds, `assert` and `@require` become optimizer assumptions. A
guard that keeps memory safe, such as a bounds check on source text, must not
come after a contract that restates its condition, or the optimizer removes
the guard.

A contract message reads `<field or value> must <rule>`, for example
`desc.search_paths must not be empty`.

## 7. Typed ids

An index or an id has its own type, not a raw integer. Examples are a SPIR-V
result id, a type index, and a symbol index. Declare each one with `typedef`.

## 8. Call formatting

A call with four or more arguments, or wider than 120 columns, uses named
arguments, one per line, with a trailing comma. This example calls `gpu.c3l`:

```c3
gpu::cmd_draw(
    commands:       &commands,
    vertex_root:    vertex_root,
    fragment_root:  fragment_root,
    vertex_count:   3,
    instance_count: 1,
)!;
```

Calls with three or fewer arguments may stay positional.

A call of a format function, such as `io::printfn` or `report_error`, keeps
its arguments positional, because C3 cannot name variadic arguments. When
it is wider than 120 columns, put the arguments on the next lines.

## 9. Braces

K&R, also in shader files and in the examples of the documents:

```c3
fn char[]? load_source(Allocator allocator, String path) {
    if (!file::is_file(path)) {
        return SOURCE_NOT_FOUND~;
    }
    return file::load(allocator, path);
}
```

## 10. Docstrings and comments

Every public callable has a C3 docstring in this order:

```text
summary, including which recoverable faults it returns
@param entries in declaration order
@return entry
@require entries, only for stable local contracts
```

State ownership and borrowing when they matter. `@require` is executable.
Never put a recoverable condition in it. Those go in prose and `@return`.

```c3
<* Load the text of one source file.
   The caller owns the returned text and frees it with the same allocator.
   @param allocator : "Allocator for the returned text."
   @param path : "Path of a `.c3sl` or `.c3i` file."
   @return "The file content, SOURCE_NOT_FOUND when the path names no file, or the fault of the read." *>
fn char[]? load_source(Allocator allocator, String path);
```

Inline comments explain why, not what. A field that needs a comment to be
understood should be renamed. A comment in an example does not explain a
feature of the language. That explanation belongs in the text around the
example.

## 11. Current state only

Code describes current behavior. No schedules, roadmap phase numbers, ticket
ids, or history in identifiers, file names, or test names. The roadmap and
the decision record are in the
[architecture document](../architecture.md).

## 12. Shader files and shared files

- A `.c3sl` file and a shared `.c3i` file follow this guide.
- Every shader file passes the C3 type checker: `c3c compile -C -D C3SL`.
- An entry point has the name of its stage: `vertex`, `fragment`, `compute`.
  When one file has two entry points for one stage, each name starts with the
  stage: `fragment_forward`, `fragment_gbuffer`.
- In the support library, a declaration that only a shader can use has
  `@feat(C3SL)`. A declaration that only the host can use has
  `@feat(!C3SL)`.

## 13. Tests

`@test` functions have `snake_case` names that state the behavior:
`test_vector_member_keeps_c3_offset`,
`test_mutable_global_without_kind_rejected`. Assert the specific fault or the
exact diagnostic message. Section 12 of the
[architecture document](../architecture.md) lists the kinds of test.

## 14. Formatting tools

No whole-tree auto-formatting. Hand-format to this guide. Avoid
whitespace-only rewrites.

## 15. Checklist

A change is style-compliant when:

- names follow the table in section 3;
- lifecycle uses free functions;
- each source error is a diagnostic, and each fault is specific;
- calls with four or more arguments use the named multiline form;
- comments explain why, ownership, or invariants;
- no development labels appear in identifiers; and
- the tests pass, and each new shader example passes the C3 type checker.
