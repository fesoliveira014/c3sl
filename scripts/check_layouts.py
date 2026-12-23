"""Compare the layout features in the reflection data with spirv-val.

For each struct layout of the table below, the script writes a compute shader
that reads the struct from a uniform buffer, and one that reads it from a
storage buffer (language, section 9.1). It compiles each shader with c3slc and
reads the generated binding: the entry point needs nothing, the feature
`uniformBufferStandardLayout`, or the feature `scalarBlockLayout`. Then it runs
`spirv-val --target-env vulkan1.3` without a layout option, with
`--uniform-buffer-standard-layout`, and with `--scalar-block-layout`. The first
run that accepts the SPIR-V gives the answer of spirv-val. The two answers
must be the same. The SPIR-V must also pass spirv_layout.py.

Usage: python3 scripts/check_layouts.py [-v]
-v writes the result of each layout. Build c3slc first; spirv-val must be on PATH.
"""

import pathlib
import subprocess
import sys
import tempfile

import spirv_layout

ROOT = pathlib.Path(__file__).resolve().parent.parent

SHARED = "struct Pair { float x; float y; }\nstruct Wide { Vec4f v; }\n"

LAYOUTS = {
    "scalars": "float a; uint b; float c; float d;",
    "matrix_then_vectors": "Mat4f m; Vec4f v; float t;",
    "float_array": "float[4] a; uint n;",
    "vec4_array": "Vec4f[3] a; uint n;",
    "vec2_array": "Vec2f[2] a;",
    "vec3_after_float": "float a; Vec3f b;",
    "vec3_across_16": "float a; float b; float c; Vec3f d;",
    "vec3_after_vec2": "Vec2f a; Vec3f b;",
    "vec3_then_float": "Vec3f a; float b;",
    "vec4_after_float": "float a; Vec4f b;",
    "struct_member": "Pair p; float after;",
    "struct_after_float": "float x; Wide w;",
    "mat3": "Mat3f m;",
    "mat2": "Mat2f m;",
    "vec2_after_float": "float a; Vec2f b;",
    "vec2_across_16": "float a; float b; float c; Vec2f d; float e;",
    "after_array": "Vec4f[1] a; float b;",
    "after_struct": "Pair p; float after; float more;",
}

SHADER = """module layout_case;
import c3sl;
{shared}struct Data {{ {members} }}
Data data @Binding(0, 0) @{kind};
uint[] sink @Binding(0, 1) @Storage;
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {{ Data d = data; sink[id.x] = 1u; }}
"""

VALIDATOR_RUNS = [("none", []), ("uniform standard", ["--uniform-buffer-standard-layout"]),
                  ("scalar", ["--scalar-block-layout"])]


def c3slc_path():
    for name in ("c3slc.exe", "c3slc"):
        path = ROOT / "build" / name
        if path.exists():
            return path
    return None


def check(compiler, folder, kind, name, members):
    case = folder / kind / name
    output = case / "out"
    output.mkdir(parents=True)
    shader = case / "case.c3sl"
    shader.write_text(SHADER.format(shared=SHARED, members=members, kind=kind), encoding="utf-8", newline="\n")
    result = subprocess.run(
        [str(compiler), "-o", str(output), "-I", str(ROOT / "lib" / "c3sl.c3l"), str(shader)],
        capture_output=True, text=True)
    if result.returncode != 0:
        return False, "c3slc failed: " + (result.stderr.strip().splitlines() or ["no message"])[0]
    binding = (output / "layout_case.c3").read_text(encoding="utf-8")
    if "NEEDS_SCALAR_BLOCK_LAYOUT = true" in binding:
        ours = "scalar"
    elif "uniform_buffer_standard_layout = true" in binding:
        ours = "uniform standard"
    else:
        ours = "none"
    found = spirv_layout.problems(output / "layout_case.compute.spv")
    if found:
        return False, "; ".join(found)
    theirs = "rejected"
    for answer, options in VALIDATOR_RUNS:
        run = subprocess.run(["spirv-val", "--target-env", "vulkan1.3", *options, str(output / "layout_case.compute.spv")],
                             capture_output=True, text=True)
        if run.returncode == 0:
            theirs = answer
            break
    return ours == theirs, f"c3slc: {ours}; spirv-val: {theirs}"


def main():
    verbose = "-v" in sys.argv[1:]
    compiler = c3slc_path()
    if compiler is None:
        print("check_layouts: build c3slc first (c3c build c3slc)", file=sys.stderr)
        return 2
    failures = 0
    count = 0
    with tempfile.TemporaryDirectory() as temp:
        folder = pathlib.Path(temp)
        for kind in ("Uniform", "Storage"):
            for name, members in LAYOUTS.items():
                count += 1
                passed, detail = check(compiler, folder, kind, name, members)
                if not passed:
                    failures += 1
                if verbose or not passed:
                    print(f"{'ok  ' if passed else 'FAIL'} @{kind} {name} {{ {members} }}: {detail}")
    print(f"check_layouts: {count - failures} of {count} buffer layouts get the layout feature that spirv-val needs")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
