#!/usr/bin/env python3
"""Compare the optimizer of c3slc with spirv-opt.

The script compiles each shader two times, with -O0 and with the optimizer,
and runs `spirv-opt -O` on both results. spirv-val checks the four SPIR-V
files of each entry point. Then it writes one line for each entry point and a
total for each group of shaders, with these counts:

- bytes: the size of the SPIR-V file.
- code: the instructions in the bodies of the functions.
- load, store: OpLoad and OpStore.
- var: OpVariable in the Function storage class.
- call: OpFunctionCall.

The groups are the test shaders of this repository and, with --samples, the
c3sl shaders of a checkout of gpu.c3l-samples. Build c3slc first, and put
spirv-opt and spirv-val on PATH.

    python3 scripts/compare_optimizer.py
    python3 scripts/compare_optimizer.py --samples ../gpu.c3l-samples --gpu ../gpu.c3l-samples/lib/gpu.c3l/gpu
"""

import argparse
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIBRARY = ROOT / "lib" / "c3sl.c3l"
TARGET = ["--target-env=vulkan1.3", "--scalar-block-layout"]
VALIDATE = ["--target-env", "vulkan1.3", "--scalar-block-layout"]
COLUMNS = ["bytes", "code", "load", "store", "var", "call"]
FORMS = ["-O0", "c3slc", "-O0+spirv-opt", "c3slc+spirv-opt"]


def c3slc():
    exe = ROOT / "build" / "c3slc.exe"
    return exe if exe.exists() else ROOT / "build" / "c3slc"


def test_groups():
    shaders = ROOT / "test" / "shaders"
    shared = sorted(str(path) for path in shaders.glob("*.c3"))
    for shader in sorted(shaders.glob("*.c3sl")):
        yield "test", shader.stem, ["-I", str(LIBRARY), "-I", str(shaders), str(shader), *shared]


def sample_groups(samples, gpu):
    for shaders in sorted((samples / "samples").glob("*/shaders")):
        files = sorted(shaders.glob("*.c3sl"))
        if not files:
            continue
        sample = shaders.parent.name
        yield "samples", sample, ["-I", str(LIBRARY), "-I", str(gpu), "-I", str(shaders), *map(str, files)]


def counts(path):
    text = subprocess.run(["spirv-dis", "--raw-id", str(path)], capture_output=True, text=True, check=True).stdout
    result = dict.fromkeys(COLUMNS, 0)
    result["bytes"] = path.stat().st_size
    in_function = False
    for line in text.splitlines():
        words = line.split()
        if not words or words[0].startswith(";"):
            continue
        op = words[2] if len(words) > 2 and words[1] == "=" else words[0]
        if op == "OpFunction":
            in_function = True
            continue
        if op == "OpFunctionEnd":
            in_function = False
            continue
        if not in_function or op in ("OpLabel", "OpFunctionParameter") or op.startswith("OpLine"):
            continue
        result["code"] += 1
        if op == "OpLoad":
            result["load"] += 1
        elif op == "OpStore":
            result["store"] += 1
        elif op == "OpVariable" and "Function" in words:
            result["var"] += 1
        elif op == "OpFunctionCall":
            result["call"] += 1
    return result


def run(command, what):
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"compare_optimizer: {what} failed:\n{result.stderr}{result.stdout}", file=sys.stderr)
    return result.returncode == 0


def compare(group, name, args, temp, totals):
    plain = temp / group / name / "plain"
    optimized = temp / group / name / "optimized"
    plain.mkdir(parents=True)
    optimized.mkdir(parents=True)
    ok = run([str(c3slc()), "-O0", "-o", str(plain), *args], f"c3slc -O0 {name}")
    ok = run([str(c3slc()), "-o", str(optimized), *args], f"c3slc {name}") and ok
    if not ok:
        return False
    for spv in sorted(plain.glob("*.spv")):
        files = [spv, optimized / spv.name, spv.with_suffix(".plain-opt"), spv.with_suffix(".opt-opt")]
        ok = run(["spirv-opt", *TARGET, "-O", str(files[0]), "-o", str(files[2])], f"spirv-opt {spv.name}") and ok
        ok = run(["spirv-opt", *TARGET, "-O", str(files[1]), "-o", str(files[3])], f"spirv-opt {spv.name}") and ok
        if not ok:
            continue
        for file in files:
            ok = run(["spirv-val", *VALIDATE, str(file)], f"spirv-val {file.name} ({group}/{name})") and ok
        row = [counts(file) for file in files]
        print(f"{group:8} {spv.stem:40} " + "  ".join(f"{r['bytes']:6} {r['code']:5}" for r in row))
        for form, values in zip(FORMS, row):
            for column in COLUMNS:
                totals[group][form][column] += values[column]
        totals[group]["entries"] += 1
    return ok


def main():
    parser = argparse.ArgumentParser(description="Compare the optimizer of c3slc with spirv-opt.")
    parser.add_argument("--samples", type=pathlib.Path, help="a checkout of gpu.c3l-samples with c3sl shaders")
    parser.add_argument("--gpu", type=pathlib.Path, help="the shader modules of gpu.c3l (default: <samples>/lib/gpu.c3l/gpu)")
    arguments = parser.parse_args()
    for tool in ("spirv-opt", "spirv-val", "spirv-dis"):
        if shutil.which(tool) is None:
            sys.exit(f"compare_optimizer: {tool} is not on PATH")
    groups = list(test_groups())
    if arguments.samples:
        gpu = arguments.gpu or arguments.samples / "lib" / "gpu.c3l" / "gpu"
        samples = list(sample_groups(arguments.samples, gpu))
        if not samples:
            sys.exit(f"compare_optimizer: no samples/*/shaders/*.c3sl in {arguments.samples}")
        if not gpu.is_dir():
            sys.exit(f"compare_optimizer: {gpu} is not a directory; give the gpu.c3l shader modules with --gpu")
        groups += samples
    totals = {}
    ok = True
    print(f"{'group':8} {'entry point':40} " + "  ".join(f"{form:>12}" for form in FORMS))
    print(f"{'':8} {'':40} " + "  ".join(f"{'bytes':>6} {'code':>5}" for _ in FORMS))
    with tempfile.TemporaryDirectory(prefix="c3sl_compare_") as temp:
        for group, name, args in groups:
            totals.setdefault(group, {"entries": 0, **{form: dict.fromkeys(COLUMNS, 0) for form in FORMS}})
            ok = compare(group, name, args, pathlib.Path(temp), totals) and ok
    for group, total in totals.items():
        print(f"\n{group}: {total['entries']} entry points")
        print(f"{'':16}" + "".join(f"{column:>9}" for column in COLUMNS))
        for form in FORMS:
            print(f"{form:16}" + "".join(f"{total[form][column]:9}" for column in COLUMNS))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
