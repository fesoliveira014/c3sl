# Contributor instructions

c3sl (C3 Shading Language) is a shading language that uses the syntax of C3.
Its purpose is to let the CPU program and the shader program use one
definition of each shared type, data structure, and constant. Both the C3
compiler (`c3c`) and the c3sl compiler (`c3slc`) read the same `.c3i` file.
`c3slc` is written in C3 and writes SPIR-V 1.6 for Vulkan 1.3. The first user
is [`gpu.c3l`](https://github.com/fesoliveira014/gpu.c3l). The project targets
**C3 0.8.6**.

## Status

The repository holds only the design. No code exists yet. These documents are
the source of truth:

- [docs/architecture.md](docs/architecture.md): the parts of the system, the
  compiler pipeline, the outputs, the repository layout (section 11), the
  test plan (section 12), the roadmap (section 13), and the decision record
  (section 14).
- [docs/language.md](docs/language.md): the language definition.
- [docs/contributing/style.md](docs/contributing/style.md): the code style.

## Before changing code

- Confirm that `c3c --version` reports 0.8.6. C3 is pre-1.0. Use the
  `c3-expert` skill and the local compiler instead of remembered syntax.
- Use the `c3-style` skill when you write or review `.c3`, `.c3i`, or `.c3sl`
  files.
- Read the section of the design that owns the behavior. A change of
  behavior updates that section in the same change.
- Work in the order of the roadmap. The first phase is the compute stage.
- Do not change a confirmed decision of the decision record without the
  agreement of the repository owner.

## Design rules

- **A `.c3sl` file is valid C3.** c3sl adds no grammar. Shader attributes are
  C3 user attributes. Every shader file must pass the C3 type checker.
- **The C3 layout is the only layout.** `c3slc` writes the offsets that `c3c`
  computes, and `c3c` is the reference. The Vulkan layout rules (`scalar` by
  default, `std430` as an option) only validate the result.
- **A shared declaration exists one time.** Nothing copies or generates a
  shared type. The generated binding holds only the SPIR-V bytes, the entry
  point names, the feature constants, and the layout checks.
- **`c3slc` knows only Vulkan and SPIR-V.** The conventions of `gpu.c3l`
  (root pointers, texture heaps, the push header) are c3sl library code that
  `gpu.c3l` ships. They are never compiler code.
- **`c3slc` writes SPIR-V itself.** No GLSL step exists. The c3sl IR is the
  boundary between the front end and code generation.
- **One SPIR-V file for each entry point**, and one generated C3 binding file
  for each shader module.

## C3 style

The source of truth is [docs/contributing/style.md](docs/contributing/style.md).

- `snake_case` for variables, fields, parameters, functions, and file names;
  `PascalCase` for types; `SCREAMING_SNAKE_CASE` for constants, enum values,
  and faults; `@CamelCase` for shader attributes.
- An error in the shader source is a diagnostic with a source position. It
  is never a failed `assert`. Other failures use C3 optionals and named
  faults, never null or sentinel return values.
- Free functions `create_x` / `destroy_x` own project resources.
- Definition order: typedefs, aliases, constants, enums and bitstructs,
  structs, struct methods, free functions.
- K&R braces. A call with four or more arguments uses named arguments, one
  per line, with a trailing comma.
- Keep comments minimal. A public docstring states the contract.
- Do not put roadmap phase numbers or other development labels in
  identifiers, file names, or test names.

## Documentation

- Compile every C3 or c3sl example before you add it to a document. Say so
  in the text when an example is not checked.
- A statement about SPIR-V or Vulkan comes from the specification, from the
  Vulkan registry files, or from `spirv-val`. It does not come from memory.
  The documents state what was checked and how.
- The documents use short sentences, the active voice, and one word for one
  thing. Keep that style.

## Build and verification

No build exists yet. The first phase creates the C3 project files. Add the
build and test commands to this section at that time.

The design work uses these checks today:

```sh
# Type-check shader examples as C3, with the shader-only declarations visible.
c3c compile -C -D C3SL <support library files> <example files>

# Validate a SPIR-V module for Vulkan 1.3 with the scalar block layout.
spirv-val --target-env vulkan1.3 --scalar-block-layout <file.spv>
```

The support library is not in the repository yet. Until it is, an example
needs a local sketch of the `c3sl` declarations that it uses.
