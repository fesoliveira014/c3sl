"""Type-check c3sl files with the C3 compiler.

c3c compiles only files whose names end in .c3 or .c3i, so this script copies
each .c3sl file to a temporary .c3 file. It runs
`c3c compile -C -D C3SL` with the support library and prints the output of
c3c with the original paths.

Usage: python3 scripts/check_shaders.py [directory or file ...]
Without arguments it checks test/shaders.
"""

import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_PATHS = [ROOT / "test" / "shaders"]


def collect(paths):
    files = []
    for path in paths:
        if path.is_dir():
            files.extend(sorted(path.rglob("*.c3i")))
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
        if result.returncode == 0:
            print(f"check_shaders: {len(shaders)} shader files and "
                  f"{len(files) - len(shaders)} shared files pass the C3 type checker")
        return result.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
