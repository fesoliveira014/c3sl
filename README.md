# c3sl

c3sl (C3 Shading Language) is a shading language that uses the syntax of
[C3](https://c3-lang.org). A CPU program and its shaders use one definition
of each shared type, data structure, and constant: the C3 compiler (`c3c`)
and the c3sl compiler (`c3slc`) read the same `.c3i` file.

`c3slc` is written in C3. It writes SPIR-V 1.6 for Vulkan 1.3, one file for
each entry point, and a generated C3 binding for each shader module. The
binding embeds the SPIR-V and holds the reflection data and the layout
checks. It declares no shared type.

c3sl supports the compute, vertex, fragment, task, mesh, and ray tracing
stages. A `.c3sl` file is valid C3, so every shader also passes the C3 type
checker. The first user is [`gpu.c3l`](https://github.com/fesoliveira014/gpu.c3l).

## Requirements

- C3 0.8.6 (`c3c --version`).
- `spirv-val` from the Vulkan SDK, for the conformance check.
- Python 3, for the check scripts.

## Build and test

```sh
c3c build c3slc                       # the program: build/c3slc
c3c test unit                         # compiler library tests
c3c test support                      # host side of the support library
python3 scripts/check_shaders.py      # the test shaders pass the C3 type checker
python3 scripts/check_conformance.py  # c3slc and c3c agree; spirv-val accepts the SPIR-V
python3 scripts/check_layouts.py      # the layout features of buffers agree with spirv-val
```

Compile a shader:

```sh
build/c3slc -o build -I lib/c3sl.c3l -I test/shaders test/shaders/doubler.c3sl
```

## Libraries

- `lib/c3sl.c3l`: the support library, module `c3sl`. Shaders and host
  programs both use it.
- `lib/c3slc.c3l`: the compiler as a library, module `c3slc`, for a program
  that compiles shaders at run time.

## Documents

- [docs/language.md](docs/language.md): the language definition.
- [docs/architecture.md](docs/architecture.md): the design, the outputs, the
  test plan, the roadmap, and the decision record.
- [docs/contributing/style.md](docs/contributing/style.md): the code style.

## License

MIT. See [LICENSE](LICENSE).
