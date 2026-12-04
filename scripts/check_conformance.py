"""Compare c3slc with c3c on small shader bodies.

A c3sl shader must be valid C3. So c3slc must reject every body that c3c
rejects. It must also accept every body that c3c accepts, except where c3sl
rejects a C3 feature on purpose. Each line of a case file is one body. The
script puts the body in a compute entry point (TEMPLATE below), checks the
shader with `c3slc --check` and with `c3c compile -C -D C3SL`, and compares
the two results. When both accept the shader, the script also compiles it
with c3slc, with the source lines (-g), and checks the SPIR-V with
`spirv-val` for Vulkan 1.3 with the scalar block layout.

A case file line is one of:
  # comment
  <body>                    both compilers must agree
  <decls> @@ <body>         the same, with declarations before the entry point
  reject: <body> # reason   c3c accepts, and c3slc must reject

Usage: python3 scripts/check_conformance.py [-v] [case file ...]
-v writes the result of each case.
Without arguments it reads test/data/conformance/*.txt. Build c3slc first.
"""

import concurrent.futures
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SHARED = ROOT / "test" / "shaders" / "doubler.c3i"

TEMPLATE = """module conformance_case;
import std::atomic, c3sl, shader_test::doubler;

{decls}

fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {{
    DoublerRoot root = push.root.load();
    uint u = id.x; int i = 2; float f = 1.5f; double d = 2.0; char c = 7; long l = 3;
    float[<3>] fv; uint[<3>] uv;
    {body}
}}
"""


def c3slc_path():
    for name in ("c3slc.exe", "c3slc"):
        path = ROOT / "build" / name
        if path.exists():
            return path
    return None


def read_cases(path):
    cases = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        reject = text.startswith("reject:")
        if reject:
            text = text[len("reject:"):].split(" # ", 1)[0].strip()
        cases.append((f"{path.name}:{number}", text, reject))
    return cases


def run_case(compiler, temp, index, case):
    name, body, reject = case
    folder = pathlib.Path(temp) / str(index)
    folder.mkdir()
    shader = folder / "case.c3sl"
    decls, _, statements = body.rpartition("@@")
    shader.write_text(TEMPLATE.format(decls=decls, body=statements), encoding="utf-8")
    copy = folder / "case.c3"
    shutil.copyfile(shader, copy)
    # Parallel c3c runs fail to make their build directory when they share one temporary directory.
    environment = dict(os.environ, TMP=str(folder), TEMP=str(folder), TMPDIR=str(folder))
    ours = subprocess.run(
        [str(compiler), "--check", "-I", str(ROOT / "lib" / "c3sl.c3l"), "-I", str(SHARED.parent), str(shader)],
        capture_output=True, text=True, cwd=folder)
    theirs = subprocess.run(
        ["c3c", "compile", "-C", "-D", "C3SL", "--libdir", str(ROOT / "lib"), "--lib", "c3sl",
         str(SHARED), str(copy)],
        capture_output=True, text=True, cwd=folder, env=environment)
    ours_ok = ours.returncode == 0
    theirs_ok = theirs.returncode == 0
    if reject:
        passed = theirs_ok and not ours_ok
    else:
        passed = ours_ok == theirs_ok
    detail = ""
    if passed and ours_ok and theirs_ok and not reject:
        problem = compile_and_validate(compiler, shader, folder)
        if problem:
            return False, f"{name}: {body}\n    SPIR-V: {problem}"
        return True, "validated"
    if not passed:
        ours_line = next((l for l in ours.stderr.splitlines() if "error" in l), ours.stderr.strip() or "accepted")
        theirs_output = theirs.stdout + theirs.stderr
        theirs_line = next((l for l in theirs_output.splitlines() if "rror" in l), theirs_output.strip() or "accepted")
        detail = (f"\n    c3slc (exit {ours.returncode}): {ours_line.strip()}"
                  f"\n    c3c (exit {theirs.returncode}): {theirs_line.strip()}")
    return passed, f"{name}: {'reject: ' if reject else ''}{body}{detail}"


def compile_and_validate(compiler, shader, folder):
    """Compile the shader to SPIR-V and run spirv-val. Return an error text, or None."""
    output = folder / "spv"
    output.mkdir()
    result = subprocess.run(
        [str(compiler), "-g", "-o", str(output), "-I", str(ROOT / "lib" / "c3sl.c3l"), "-I", str(SHARED.parent),
         str(shader)],
        capture_output=True, text=True, cwd=folder)
    if result.returncode != 0:
        return "c3slc failed: " + (result.stderr.strip().splitlines() or ["no message"])[0]
    files = sorted(output.glob("*.spv"))
    if not files:
        return "c3slc wrote no SPIR-V file"
    for file in files:
        check = subprocess.run(
            ["spirv-val", "--target-env", "vulkan1.3", "--scalar-block-layout", str(file)],
            capture_output=True, text=True)
        if check.returncode != 0:
            return (check.stdout + check.stderr).strip().splitlines()[0]
    return None


def main(arguments):
    compiler = c3slc_path()
    if not shutil.which("spirv-val"):
        print("check_conformance: spirv-val is not on PATH (it is in the Vulkan SDK)", file=sys.stderr)
        return 2
    if not compiler:
        print("check_conformance: build c3slc first (c3c build c3slc)", file=sys.stderr)
        return 2
    verbose = "-v" in arguments
    arguments = [a for a in arguments if a != "-v"]
    paths = [pathlib.Path(a) for a in arguments] or sorted((ROOT / "test" / "data" / "conformance").glob("*.txt"))
    cases = [case for path in paths for case in read_cases(path)]
    with tempfile.TemporaryDirectory(prefix="c3sl_conformance_") as temp:
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda item: run_case(compiler, temp, *item), enumerate(cases)))
    failures = [text for passed, text in results if not passed]
    validated = sum(1 for passed, text in results if passed and text == "validated")
    if verbose:
        for case, (passed, text) in zip(cases, results):
            state = "validated" if text == "validated" else "agrees" if passed else "FAIL"
            print(f"{state:9} {case[0]}: {case[1]}")
    for text in failures:
        print(f"FAIL {text}")
    print(f"check_conformance: {len(cases) - len(failures)} of {len(cases)} cases agree with c3c; "
          f"the SPIR-V of {validated} accepted cases passes spirv-val")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
