# Contributor instructions

c3sl (C3 Shading Language) is a shading language that uses the syntax of C3.
Its purpose is to let the CPU program and the shader program use one
definition of each shared type, data structure, and constant. Both the C3
compiler (`c3c`) and the c3sl compiler (`c3slc`) read the same `.c3i` file.
`c3slc` is written in C3 and writes SPIR-V 1.6 for Vulkan 1.3. The first user
is [`gpu.c3l`](https://github.com/fesoliveira014/gpu.c3l). The project targets
**C3 0.8.6**.

## Status

c3sl v0.8.1 (2026-12-21) implements the design: the compute, graphics,
mesh, and ray tracing stages, the language breadth, the run-time compile
(`lib/c3slc.c3l`), the six designed items of language section 17, the
uniform and storage buffer bindings of language section 9.1, arrays of
buffers, layered textures, texel buffers, input attachments, the bit and pack
functions of language section 13, the `--depfile` output, the `-g`
debug information, the optimizer of the c3sl IR, the run-time compile
from text in memory, and the resource access metadata of language section 7
with the host methods that classify it.
The proposal at the end of language section 5.2
(decision 17) is open and not implemented.
Phase 6, the Shokado backend, stays deferred. `gpu.c3l` is the main user: it
pins c3sl as the submodule `lib/c3sl` and runs c3sl shaders in its GPU
tests. Git tags mark the releases.
These documents are the source of truth:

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
- Follow the roadmap (architecture, section 13). Phases 1 to 5 are done, and
  phase 6 waits for Shokado.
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
  point names, the feature constants, the reflection data, and the layout
  checks.
- **`c3slc` knows only Vulkan and SPIR-V.** The conventions of `gpu.c3l`
  (root pointers, texture heaps, the push header) are c3sl library code that
  `gpu.c3l` ships. They are never compiler code.
- **`c3slc` writes SPIR-V itself.** No GLSL step exists. The c3sl IR is the
  boundary between the front end and code generation.
- **One SPIR-V file for each entry point**, and one generated C3 binding file
  for each shader module.
- **c3sl is self-contained.** Its tests need no GPU and no `gpu.c3l`.
  `gpu.c3l` is its main user and pins c3sl as a submodule, so a change of
  c3sl reaches `gpu.c3l` only when the submodule moves.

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

Run from the repository root. Some tests read files under `test/data`.

```sh
c3c build c3slc                     # the program: build/c3slc
c3c test unit                       # compiler library tests
c3c test unit --test-filter <name>  # one test
c3c test support                    # host side of the support library
python3 scripts/check_shaders.py    # every test shader passes the C3 type checker; the bindings compile
                                    # (build c3slc first)
python3 scripts/check_conformance.py  # c3slc and c3c agree on each case; spirv-val accepts the SPIR-V,
                                      # also without shaderInt64 (build c3slc first; spirv-val on PATH)
python3 scripts/check_layouts.py    # the layout features of uniform and storage buffers agree with spirv-val
                                    # (build c3slc first; spirv-val on PATH)
python3 scripts/spirv_layout.py <dir>  # each .spv file says where its data in GPU memory is: strides, offsets,
                                       # Aligned (the three scripts above run it on what they compile)
python3 scripts/compare_optimizer.py  # the size of the SPIR-V with and without the optimizer and spirv-opt
                                      # (build c3slc first; spirv-opt, spirv-val, spirv-dis on PATH;
                                      # --samples <gpu.c3l-samples> adds its c3sl shaders)
```

`c3c` reads only files that end in `.c3` or `.c3i`. So
`scripts/check_shaders.py` copies each `.c3sl` file to a temporary `.c3`
file before it runs `c3c compile -C -D C3SL`.

The program writes one SPIR-V file for each entry point, as
`<module>.<entry>.spv`, and one C3 binding for each shader module, as
`<module>.c3`:

```sh
build/c3slc -o build -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc -g -o build -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl   # with debug information
build/c3slc -O0 -o build -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl  # without the optimizer
build/c3slc -o build --depfile build/doubler.d -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc --check -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc --check --profile std430 -I lib/c3sl.c3l -I test/shaders test/shaders/histogram.c3sl
build/c3slc --check --without shaderInt64 -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc --check --strict-access -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc --check -D FAST_WEIGHTS -I lib/c3sl.c3l -I test/shaders test/shaders/compile_time.c3sl
build/c3slc --check -I lib/c3sl.c3l -I test/shaders test/shaders/shared_random.c3sl test/shaders/random.c3
build/c3slc --dump-ir -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
build/c3slc --list-modules -I lib/c3sl.c3l -I test/shaders test/shaders/sprites.c3sl
build/c3slc --dump-tokens test/shaders/sprites.c3sl
build/c3slc --dump-tree test/shaders/sprites.c3sl
```

To validate SPIR-V for Vulkan 1.3 with the scalar block layout:

```sh
spirv-val --target-env vulkan1.3 --scalar-block-layout <file.spv>
```
