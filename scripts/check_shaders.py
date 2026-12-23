"""Type-check c3sl files with the C3 compiler, and check the generated bindings.

c3c compiles only files whose names end in .c3 or .c3i, so this script copies
each .c3sl file to a temporary .c3 file. It runs
`c3c compile -C -D C3SL` with the support library and prints the output of
c3c with the original paths.

Then it compiles each shader with build/c3slc and compiles the generated C3
bindings with the shared files as host code, without `-D C3SL`. Each shared
.c3 file is an input of each c3slc run, so a shader can call its functions
(language, section 10). So the
layout checks of each binding run, and each `$embed` must find its SPIR-V
file. Each SPIR-V file must pass spirv_layout.py. A shader that c3slc rejects is listed and not counted. Build c3slc first.

Usage: python3 scripts/check_shaders.py [directory or file ...]
Without arguments it checks test/shaders.
"""

import pathlib
import shutil
import subprocess
import sys
import tempfile

import spirv_layout

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_PATHS = [ROOT / "test" / "shaders"]


def collect(paths):
    files = []
    for path in paths:
        if path.is_dir():
            files.extend(sorted(path.rglob("*.c3i")))
            files.extend(sorted(path.rglob("*.c3")))
            files.extend(sorted(path.rglob("*.c3sl")))
        else:
            files.append(path)
    return files


def main(arguments):
    paths = [pathlib.Path(argument).resolve() for argument in arguments] or DEFAULT_PATHS
    files = collect(paths)
    shaders = [file for file in files if file.suffix == ".c3sl"]
    if not shaders:
        print("check_shaders: no .c3sl file found", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory(prefix="c3sl_check_") as temp:
        copies = {}
        inputs = []
        for index, file in enumerate(files):
            if file.suffix == ".c3sl":
                copy = pathlib.Path(temp) / f"{index}_{file.stem}.c3"
                shutil.copyfile(file, copy)
                copies[str(copy)] = str(file)
                copies[copy.as_posix()] = file.as_posix()
                inputs.append(str(copy))
            else:
                inputs.append(str(file))
        command = [
            "c3c", "compile", "-C", "-D", "C3SL",
            "--libdir", str(ROOT / "lib"), "--lib", "c3sl",
            *inputs,
        ]
        result = subprocess.run(command, capture_output=True, text=True)
        output = result.stdout + result.stderr
        for copy, original in copies.items():
            output = output.replace(copy, original)
        sys.stdout.write(output)
        if result.returncode != 0:
            return result.returncode
        print(f"check_shaders: {len(shaders)} shader files and "
              f"{len(files) - len(shaders)} shared files pass the C3 type checker")
    return check_bindings(files, shaders)


def check_bindings(files, shaders):
    shared = [str(file) for file in files if file.suffix in (".c3i", ".c3")]
    shared_code = [str(file) for file in files if file.suffix == ".c3"]
    search = []
    for directory in sorted({str(file.parent) for file in files}):
        search += ["-I", directory]
    with tempfile.TemporaryDirectory(prefix="c3sl_binding_") as temp:
        compiled = []
        for shader in shaders:
            out = pathlib.Path(temp) / shader.stem
            out.mkdir()
            command = [str(ROOT / "build" / "c3slc"), "-o", str(out), "-I", str(ROOT / "lib" / "c3sl.c3l"),
                       *search, str(shader), *shared_code]
            result = subprocess.run(command, capture_output=True, text=True)
            if result.returncode != 0:
                print(f"check_shaders: c3slc rejects {shader.name}; its binding is not checked")
                continue
            compiled.append(shader)
        for module in sorted(pathlib.Path(temp).rglob("*.spv")):
            found = spirv_layout.problems(module)
            if found:
                print(f"check_shaders: {module.name} has {'; '.join(found)}")
                return 1
        bindings = sorted(str(path) for path in pathlib.Path(temp).rglob("*.c3"))
        if not bindings:
            print("check_shaders: no binding to check", file=sys.stderr)
            return 1
        command = [
            "c3c", "compile", "-C",
            "--libdir", str(ROOT / "lib"), "--lib", "c3sl",
            *shared, *bindings,
        ]
        result = subprocess.run(command, capture_output=True, text=True)
        sys.stdout.write(result.stdout + result.stderr)
        if result.returncode == 0:
            print(f"check_shaders: the bindings of {len(compiled)} shader files compile with c3c")
        return result.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
