module c3slc_test;
import std::io, std::collections::list;
import c3slc, c3slc::check @public, c3slc::ir @public, c3slc::spirv @public;

<* Check `text` after CHECK_PREFIX, lower it, and return the IR as text. *>
fn String lower_text(String text) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    DString dump;
    dump.tinit();
    ir::write_module(&compilation.program, &dump)!!;
    return dump.str_view();
}

<* Check `text` after CHECK_PREFIX, lower it, and return the SPIR-V of its entry point `entry`, in the
   temporary allocator. *>
fn uint[] spirv_text(String text, String entry = "compute") {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    foreach (index, &function : compilation.program.functions) {
        if (function.name == entry) return checked_layout(spirv::write_entry_point(&compilation.program, (uint)index));
    }
    unreachable("no entry point");
}

<* Like spirv_text, with the source files and the source lines in the SPIR-V. *>
fn uint[] spirv_with_lines(String text) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage != NONE) {
            return checked_layout(spirv::write_entry_point(&compilation.program, (uint)index, &compilation.sources));
        }
    }
    unreachable("no entry point");
}

fn usz count_instructions(uint[] words, ushort op) {
    usz count = 0;
    usz index = 5;
    while (index < words.len) {
        if ((ushort)(words[index] & 0xffff) == op) count++;
        index += (usz)(words[index] >> 16);
    }
    return count;
}

<* The operands of the first instruction with the opcode `op` in a SPIR-V module, or an empty slice. *>
fn uint[] find_instruction(uint[] words, ushort op) {
    usz index = 5;
    while (index < words.len) {
        uint count = words[index] >> 16;
        if ((ushort)(words[index] & 0xffff) == op) return words[index + 1:count - 1];
        index += count;
    }
    return {};
}

fn void test_mesh_spirv() @test {
    const String TEXT = `
struct Vert { float[<4>] p @Position; float[<2>] uv @Location(0); }
struct Prim { uint id @PrimitiveId; uint tag @Location(1); }
struct Load { uint first; }
fn void task(Load* load @TaskPayload) @Task @LocalSize(2, 1, 1) {
    load.first = 4;
    c3sl::emit_mesh_tasks(1, 1, 1);
}
fn void mesh(Load load @TaskPayload, Vert[] v @MeshVertices, uint[<2>][] lines @MeshTriangles,
             Prim[] p @MeshPrimitives) @Mesh @LocalSize(1, 1, 1) @MeshLimits(3, 2) {
    c3sl::set_mesh_outputs(3, 2);
    v[0] = { .p = { 0.0f, 0.0f, 0.0f, 1.0f }, .uv = { 1.0f, 0.0f } };
    lines[1] = { 0, load.first };
    p[1].tag = 9;
}`;
    uint[] mesh = spirv_text(TEXT, "mesh");
    assert(find_instruction(mesh, spirv::OP_ENTRY_POINT)[0] == spirv::EXECUTION_MODEL_MESH_EXT);
    assert(count_instructions(mesh, spirv::OP_EXTENSION) == 1);
    assert(count_instructions(mesh, spirv::OP_SET_MESH_OUTPUTS_EXT) == 1);
    usz modes = 0;
    usz index = 5;
    while (index < mesh.len) {
        uint count = mesh[index] >> 16;
        if ((ushort)(mesh[index] & 0xffff) == spirv::OP_EXECUTION_MODE) {
            uint mode = mesh[index + 2];
            if (mode == spirv::EXECUTION_MODE_OUTPUT_VERTICES) assert(mesh[index + 3] == 3);
            if (mode == spirv::EXECUTION_MODE_OUTPUT_PRIMITIVES_EXT) assert(mesh[index + 3] == 2);
            if (mode == spirv::EXECUTION_MODE_OUTPUT_LINES_EXT) modes++;
            if (mode == spirv::EXECUTION_MODE_OUTPUT_TRIANGLES_EXT) unreachable("a line mesh has OutputTrianglesEXT");
        }
        index += count;
    }
    assert(modes == 1, "no OutputLinesEXT");
    usz per_primitive = 0;
    index = 5;
    while (index < mesh.len) {
        uint count = mesh[index] >> 16;
        ushort op = (ushort)(mesh[index] & 0xffff);
        if (op == spirv::OP_DECORATE && mesh[index + 2] == spirv::DECORATION_PER_PRIMITIVE_EXT) per_primitive++;
        if (op == spirv::OP_MEMBER_DECORATE && mesh[index + 3] == spirv::DECORATION_PER_PRIMITIVE_EXT) per_primitive++;
        index += count;
    }
    assert(per_primitive == 2, "%d PerPrimitiveEXT decorations, not 2", per_primitive);
    uint[] task = spirv_text(TEXT, "task");
    assert(find_instruction(task, spirv::OP_ENTRY_POINT)[0] == spirv::EXECUTION_MODEL_TASK_EXT);
    assert(find_instruction(task, spirv::OP_EMIT_MESH_TASKS_EXT).len == 4, "the payload is not an operand");
}

fn void test_ray_query_spirv() @test {
    const String TEXT = `
AccelerationStructure[] tlas_heap @Binding(0, 5);
fn void start(RayQuery* query, uint index) {
    query.init(tlas_heap[index], RayFlags.OPAQUE, 0xff, { 0.0f, 0.0f, 0.0f }, 0.0f, { 0.0f, 0.0f, 1.0f }, 9.0f);
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    RayQuery query;
    start(&query, id.x);
    while (query.proceed()) {
        if (query.candidate_type() == RayQueryCandidate.AABB) query.generate_intersection(1.0f);
    }
    if (query.committed_type() == RayQueryCommitted.NONE) return;
    push.root.load().output[id.x] = query.committed_t();
}`;
    uint[] words = spirv_text(TEXT, "compute");
    assert(count_instructions(words, spirv::OP_EXTENSION) == 1);
    assert(count_instructions(words, spirv::OP_TYPE_RAY_QUERY_KHR) == 1);
    assert(count_instructions(words, spirv::OP_TYPE_ACCELERATION_STRUCTURE_KHR) == 1);
    assert(count_instructions(words, spirv::OP_RAY_QUERY_INITIALIZE_KHR) == 1);
    assert(count_instructions(words, spirv::OP_RAY_QUERY_GET_INTERSECTION_TYPE_KHR) == 2);
    uint[] t = find_instruction(words, spirv::OP_RAY_QUERY_GET_INTERSECTION_T_KHR);
    assert(t.len == 4, "OpRayQueryGetIntersectionTKHR has %d operands, not 4", t.len);
}

fn void test_ray_tracing_spirv() @test {
    const String TEXT = `
struct Payload { float[<3>] color; float distance; }
struct Sphere { float[<3>] normal; }
AccelerationStructure[] tlas_heap @Binding(0, 5);
fn void gen(uint[<3>] id @LaunchId) @RayGeneration {
    Payload payload = { .distance = -1.0f };
    c3sl::trace_ray(tlas_heap[0], RayFlags.OPAQUE, 0xff, { 0.0f, 0.0f, 0.0f }, 0.0f, { 0.0f, 0.0f, 1.0f }, 9.0f,
        &payload, miss_index: 2);
    Sphere data;
    c3sl::execute_callable(3, &data);
}
fn void filter(float[<2>] barycentrics @HitAttribute) @AnyHit {
    if (barycentrics.x > 0.5f) c3sl::ignore_intersection();
}
fn void hit(Sphere* sphere @HitAttribute) @Intersection {
    sphere.normal = { 0.0f, 1.0f, 0.0f };
    c3sl::report_hit(1.0f, 4);
}`;
    uint[] words = spirv_text(TEXT, "gen");
    assert(count_instructions(words, spirv::OP_EXTENSION) == 1);
    uint[] trace = find_instruction(words, spirv::OP_TRACE_RAY_KHR);
    assert(trace.len == 11, "OpTraceRayKHR has %d operands, not 11", trace.len);
    assert(count_instructions(words, spirv::OP_EXECUTE_CALLABLE_KHR) == 1);
    uint[] model = find_instruction(words, spirv::OP_ENTRY_POINT);
    assert(model[0] == spirv::EXECUTION_MODEL_RAY_GENERATION_KHR);
    uint[] any_hit = spirv_text(TEXT, "filter");
    assert(count_instructions(any_hit, spirv::OP_IGNORE_INTERSECTION_KHR) == 1);
    uint[] hit = spirv_text(TEXT, "hit");
    assert(count_instructions(hit, spirv::OP_REPORT_INTERSECTION_KHR) == 1);
    assert(find_instruction(hit, spirv::OP_ENTRY_POINT)[0] == spirv::EXECUTION_MODEL_INTERSECTION_KHR);
}

fn void test_ray_tracing_helper_spirv() @test {
    const String TEXT = `
struct Payload { float[<3>] color; uint depth; }
AccelerationStructure[] tlas_heap @Binding(0, 5);
fn void cast(Payload* p) {
    c3sl::trace_ray(tlas_heap[0], RayFlags.OPAQUE, 0xff, { 0.0f, 0.0f, 0.0f }, 0.0f, { 0.0f, 0.0f, 1.0f }, 9.0f, p);
}
fn void cast_twice(Payload* p) { cast(p); cast(p); }
fn void gen() @RayGeneration {
    Payload payload;
    cast_twice(&payload);
}
fn void hit(Payload* payload @RayPayload, Mat4f to_world @ObjectToWorld) @ClosestHit {
    payload.color = (to_world * (float[<4>]){ 0.0f, 0.0f, 0.0f, 1.0f }).xyz;
    cast(payload);
}`;
    uint[] gen = spirv_text(TEXT, "gen");
    assert(count_instructions(gen, spirv::OP_TRACE_RAY_KHR) == 1, "the helper is one function with one trace");
    assert(count_instructions(gen, spirv::OP_FUNCTION_CALL) == 3);
    uint[] hit = spirv_text(TEXT, "hit");
    assert(count_instructions(hit, spirv::OP_TYPE_MATRIX) == 2, "the 4x3 input and the Mat4f");
    assert(count_instructions(hit, spirv::OP_TRACE_RAY_KHR) == 1);
}

fn void test_doubler_spirv() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { "test/shaders/doubler.c3sl" },
        .search_dirs = { "lib/c3sl.c3l", "test/shaders" },
    };
    c3slc::find_modules(&compilation, &options)!!;
    c3slc::parse_modules(&compilation)!!;
    c3slc::check_modules(&compilation)!!;
    c3slc::lower_modules(&compilation)!!;
    uint entry = uint::max;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage == COMPUTE) entry = (uint)index;
    }
    assert(entry != uint::max, "no entry point");
    @pool() {
        uint[] words = checked_layout(spirv::write_entry_point(&compilation.program, entry));
        assert(words[0] == spirv::MAGIC && words[1] == spirv::VERSION_1_6);
        uint[] entry_point = find_instruction(words, spirv::OP_ENTRY_POINT);
        assert(entry_point.len >= 3 && entry_point[0] == spirv::EXECUTION_MODEL_GL_COMPUTE);
        assert(entry_point[2] == ('c' | 'o' << 8 | 'm' << 16 | 'p' << 24), "the entry point name is not 'compute'");
        uint[] mode = find_instruction(words, spirv::OP_EXECUTION_MODE);
        assert(mode[1..] == { spirv::EXECUTION_MODE_LOCAL_SIZE, 64, 1, 1 });
        // AMD's drivers for Windows crash on OpCopyLogical and on a load of a whole record (checked_layout): the root
        // record is built from its three members, and so is the push struct from its one.
        assert(!find_instruction(words, spirv::OP_COPY_LOGICAL).len);
        assert(count_instructions(words, spirv::OP_COMPOSITE_CONSTRUCT) == 2, "the root record is not built from its members");
    };
}

<* The value of the 32-bit OpConstant `id` of a SPIR-V module. *>
fn uint constant_value(uint[] words, uint id) {
    usz index = 5;
    while (index < words.len) {
        if ((ushort)(words[index] & 0xffff) == spirv::OP_CONSTANT && words[index + 2] == id) return words[index + 3];
        index += (usz)(words[index] >> 16);
    }
    unreachable("the module has no constant %d", id);
}

<* The values of the components of the first vector that `op`, OpConstantComposite or OpCompositeConstruct, makes in
   a compute shader with the statement `body`, after the declarations `decls`. *>
fn uint[<3>] first_vector(String decls, String body, ushort op) {
    uint[] words = spirv_text(string::tformat(
        "%s fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) { %s }", decls, body));
    uint[] made = find_instruction(words, op);
    assert(made.len == 5, "the instruction has %d operands", made.len);
    return { constant_value(words, made[2]), constant_value(words, made[3]), constant_value(words, made[4]) };
}

fn void test_constant_vector_converts_each_component() @test {
    const String LIST = "const uint[<3>] NUMBERS = { 5, 6, 7 };";
    uint[<3>] expected = { bitcast(5.0f, uint), bitcast(6.0f, uint), bitcast(7.0f, uint) };
    assert(first_vector(LIST, "float[<3>] a; a = NUMBERS;", spirv::OP_CONSTANT_COMPOSITE) == expected);
    assert(first_vector(LIST +++ "const float[<3>] REALS = NUMBERS;", "float[<3>] a = REALS;",
        spirv::OP_CONSTANT_COMPOSITE) == expected);
    expected = { expected.x, expected.x, expected.x };
    assert(first_vector("const uint[<3>] FIVE = 5;", "float[<3>] a; a = FIVE;", spirv::OP_CONSTANT_COMPOSITE)
        == expected);
    assert(first_vector("", "float[<3>] a = 5;", spirv::OP_CONSTANT_COMPOSITE) == expected);
    assert(first_vector("", "uint[<3>] a = (uint[<3>])true;", spirv::OP_CONSTANT_COMPOSITE) == { 1, 1, 1 });
}

fn void test_bool_vector_cast_has_the_values_of_c3() @test {
    uint all = 0xffffffff;
    assert(first_vector("", "uint[<3>] a = (uint[<3>])id.comp_lt(id);", spirv::OP_COMPOSITE_CONSTRUCT)
        == { all, all, all });
    assert(first_vector("", "int[<3>] a = (int[<3>])id.comp_lt(id);", spirv::OP_COMPOSITE_CONSTRUCT)
        == { all, all, all });
    uint one = bitcast(1.0f, uint);
    assert(first_vector("", "float[<3>] a = (float[<3>])id.comp_lt(id);", spirv::OP_COMPOSITE_CONSTRUCT)
        == { one, one, one });
}

<* The operands after the instruction number of each OpExtInst of the debug set with the number `instruction`. *>
fn uint[][] debug_instructions(uint[] words, uint instruction) {
    List{uint[]} found;
    found.tinit();
    usz index = 5;
    while (index < words.len) {
        uint count = words[index] >> 16;
        if ((ushort)(words[index] & 0xffff) == spirv::OP_EXT_INST && words[index + 4] == instruction) {
            found.push(words[index + 5 : count - 5]);
        }
        index += count;
    }
    return found.array_view();
}

fn void test_source_lines() @test {
    const String BODY = "\nfn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) {\n"
        +++ "    DoublerRoot root = push.root.load();\n    root.count = 2;\n}\n";
    uint function_line = 2;
    foreach (c : CHECK_PREFIX) {
        if (c == '\n') function_line++;
    }
    @pool() {
        uint[] words = spirv_text(BODY);
        assert(count_instructions(words, spirv::OP_EXT_INST) == 0, "a module without -g has debug information");
        assert(count_instructions(words, spirv::OP_STRING) == 0 && count_instructions(words, spirv::OP_LINE) == 0);
        words = spirv_with_lines(BODY);
        assert(count_instructions(words, spirv::OP_LINE) == 0 && count_instructions(words, spirv::OP_SOURCE) == 0);
        // The shader file, and doubler.c3i, which declares the struct of the local variable 'root'.
        assert(debug_instructions(words, spirv::DEBUG_SOURCE).len == 2, "each source file needs one DebugSource");
        assert(debug_instructions(words, spirv::DEBUG_SOURCE_CONTINUED).len == 0);
        assert(debug_instructions(words, spirv::DEBUG_COMPILATION_UNIT).len == 1);
        uint[][] functions = debug_instructions(words, spirv::DEBUG_FUNCTION);
        assert(functions.len == 1);
        uint name_line = constant_value(words, functions[0][3]);
        assert(name_line == function_line, "the DebugFunction is at line %d, not at its name", name_line);
        assert(debug_instructions(words, spirv::DEBUG_FUNCTION_DEFINITION).len == 1);
        assert(debug_instructions(words, spirv::DEBUG_SCOPE).len >= 1);
        bool[3] found;
        foreach (line : debug_instructions(words, spirv::DEBUG_LINE)) {
            uint number = constant_value(words, line[1]);
            uint column = constant_value(words, line[3]);
            if (number == function_line + 1 && column == 5) found[0] = true;
            if (number == function_line + 2 && column == 5) found[1] = true;
            if (number == function_line + 3 && column == 1) found[2] = true;
        }
        assert(found[0] && found[1] && found[2], "the DebugLine instructions miss a statement or the closing brace");
        DString long_source;
        long_source.tinit();
        long_source.append(BODY);
        long_source.append("// ");
        for (uint i = 0; i < 300000; i++) long_source.append_char('x');
        long_source.append_char('\n');
        words = spirv_with_lines(long_source.str_view());
        assert(debug_instructions(words, spirv::DEBUG_SOURCE_CONTINUED).len == 1, "a long source needs a second piece");
    };
}

fn void test_gpu_member_alignment() @test {
    String dump = lower_text(`
struct Record { ulong key; float a; float b; }
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    GpuPtr{Record} records = { push.root.load().input.address };
    records[id.x].b = 1.0f;
    records[id.x].key = 2;
}`);
    assert(dump.contains("GPU_STORE") && dump.contains("align 4") && dump.contains("align 8"), "%s", dump);
    assert(dump.contains("CONSTANT ulong 12"), "the offset of 'b' is not 12:\n%s", dump);
}

<* `spirv_text` and `optimized_spirv` check the layout of each module (checked_layout). *>
fn void test_matrix_in_gpu_memory_has_a_stride() @test {
    String[*] bodies = {
        "GpuPtr{Mat4f} p = { a }; float[<4>] v; v = p[id.x] * v; p[1].m01 = v.x;",
        "GpuPtr{Mat4f} p = { a }; Mat4f m; p[id.x] = m; p[1] = p[0] * p[id.x];",
        "GpuConstPtr{Mat3f} p = { a }; float[<3>] v; v = p.load() * v; out[0] = v.x;",
        "GpuPtr{Mat4f[3]} p = { a }; Mat4f[3] whole = p[id.x]; p[0] = whole;",
        "GpuPtr{Mat4f[3]} p = { a }; Mat4f[3] whole = p[id.x]; p[0][1] = whole[2];",
        "GpuConstPtr{Mat2f[3][2]} p = { a }; Mat2f[3][2] whole = p.load(); out[0] = whole[1][2].m01;",
        "GpuPtr{Bone} p = { a }; p[1].pair[0] = p[id.x].world * p[id.x].pair[id.y];",
        "GpuPtr{Bone} p = { a }; Bone whole = p.load(); p[1] = whole;",
    };
    foreach (body : bodies) {
        @pool() {
            String text = string::tformat("struct Bone { uint id; Mat4f world; Mat4f[2] pair; }\n"
                "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) "
                "{ GpuPtr{float} out = push.root.load().output; GpuAddress a = out.address; %s }", body);
            assert(count_instructions(spirv_text(text), spirv::OP_TYPE_MATRIX) == 1, "%s", body);
            assert(count_instructions(optimized_spirv(text), spirv::OP_TYPE_MATRIX) == 1, "%s", body);
        };
    }
}

fn void test_default_argument_is_lowered() @test {
    String dump = lower_text(`
fn float scale(float x, float by = 2.0f) => x * by;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float value = scale(1.0f);
}`);
    assert(dump.contains("CONSTANT float 2.0"), "%s", dump);
    assert(dump.contains("CALL float scale (%"), "%s", dump);

    // Checking the inner arguments grows the parameter list before the outer named arguments and defaults.
    String call = "1u";
    DString helpers;
    helpers.tinit();
    for (uint i = 0; i < 24; i++) {
        call = string::tformat("step%d(x: %s, bias: 3u)", i, call);
        io::fprintfn(&helpers, "fn uint step%d(uint x, uint scale = 2, uint bias = 1) => x * scale + bias;", i)!!;
    }
    String nested = lower_text(string::tformat(
        "fn void compute() @Compute @LocalSize(1, 1, 1) { uint value = %s; }\n%s", call, helpers.str_view()
    ));
    assert(nested.contains("CALL uint step23 (") && nested.contains("CALL uint step0 ("), "%s", nested);
}

fn void test_short_circuit_makes_a_region() @test {
    String dump = lower_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    if (id.x < root.count && root.input[id.x] > 0.0f) root.output[id.x] = 1.0f;
}`);
    sz? first_if = dump.index_of("if %");
    sz? gpu_load = dump.index_of("GPU_LOAD float");
    assert(@ok(first_if) && @ok(gpu_load), "%s", dump);
    assert(first_if!! < gpu_load!!, "the load of the right operand is not inside the region:\n%s", dump);
}

fn void test_workgroup_atomics_and_barrier() @test {
    @pool() {
        uint[] words = spirv_text(`
uint[64] bins @Workgroup;
tlocal uint seed = 7;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    seed += id.x;
    atomic::fetch_add(&bins[seed % 64], 1u);
    c3sl::workgroup_barrier();
    GpuPtr{uint} totals = { push.root.load().output.address };
    atomic::fetch_add(&totals[id.x], bins[id.x % 64]);
}`);
        assert(count_instructions(words, spirv::OP_ATOMIC_I_ADD) == 2);
        assert(count_instructions(words, spirv::OP_CONTROL_BARRIER) == 1);
        uint[] entry_point = find_instruction(words, spirv::OP_ENTRY_POINT);
        assert(entry_point.len == 2 + 2 + 4, "the interface does not list push, id, seed, and bins");
    };
}

fn void test_local_atomic_is_plain() @test {
    String dump = lower_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint count = 1;
    uint old = atomic::fetch_max(&count, id.x);
}`);
    assert(!dump.contains("ATOMIC"), "an atomic instruction on a local variable:\n%s", dump);
    assert(dump.contains("if %"), "fetch_max does not compare:\n%s", dump);
}

fn void test_pointer_parameter_copies() @test {
    String dump = lower_text(`
uint[8] bins @Workgroup;
fn void bump(uint* p) { *p += 1; }
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint[4] a;
    bump(&a[id.x % 4]);
    bump(&a[id.y % 4]);
    bump(&a[2]);
    bump(&bins[id.x % 8]);
    GpuPtr{uint} counts = { push.root.load().output.address };
    bump(&counts[id.x]);
}`);
    usz copies = 0;
    String rest = dump;
    while (try at = rest.index_of("fn case_shader::bump:")) {
        copies++;
        rest = rest[(usz)at + 1..];
    }
    assert(copies == 4, "%d copies of 'bump', not 4:\n%s", copies, dump);
    assert(dump.contains("p: uint[4] by pointer") && dump.contains("p: ulong"), "%s", dump);
}

fn void test_graphics_interface() @test {
    const String TEXT = `
struct Varyings {
    float[<4>] position @Position;
    float[<2>] uv       @Location(0);
    uint       corner   @Location(1) @Flat;
}
fn Varyings vertex(uint index @VertexIndex) @Vertex {
    return { .position = { 0.0f, 0.0f, 0.0f, 1.0f }, .uv = { 0.5f, 0.5f }, .corner = index };
}
fn float[<4>] fragment(Varyings input, uint sample @SampleIndex) @Fragment {
    if (input.uv.x < 0.0f) c3sl::discard();
    return { c3sl::fwidth(input.uv.x), (float)sample, (float)input.corner, input.position.w };
}`;
    String ir = lower_text(TEXT);
    assert(ir.contains("output position: float[<4>] member 0 @POSITION"), "%s", ir);
    assert(ir.contains("input corner: uint param 0 member 2 @Location(1) interpolation 0x1"), "%s", ir);
    assert(ir.contains("output result: float[<4>] @Location(0)"), "%s", ir);
    uint[] vertex = spirv_text(TEXT, "vertex");
    assert(find_instruction(vertex, spirv::OP_ENTRY_POINT)[0] == spirv::EXECUTION_MODEL_VERTEX);
    assert(count_instructions(vertex, spirv::OP_EXECUTION_MODE) == 0);
    uint[] fragment = spirv_text(TEXT, "fragment");
    assert(find_instruction(fragment, spirv::OP_ENTRY_POINT)[0] == spirv::EXECUTION_MODEL_FRAGMENT);
    assert(find_instruction(fragment, spirv::OP_EXECUTION_MODE)[1] == spirv::EXECUTION_MODE_ORIGIN_UPPER_LEFT);
    assert(count_instructions(fragment, spirv::OP_KILL) == 1);
    assert(count_instructions(fragment, spirv::OP_FWIDTH) == 1);
    assert(count_instructions(fragment, spirv::OP_COMPOSITE_CONSTRUCT) >= 1);
}

fn void test_resource_access() @test {
    const String TEXT = `
Texture2d{float}[] heap @Binding(0, 0);
Sampler[] samplers @Binding(0, 2);
fn float[<4>] fragment(uint index @Location(0) @Flat, float[<2>] uv @Location(1)) @Fragment {
    return heap[index].sample(samplers[0], uv) + heap[1].sample_lod(samplers[0], uv, 0.0f);
}`;
    String ir = lower_text(TEXT);
    assert(ir.contains("RESOURCE Texture2d{float} global 0 [%"), "%s", ir);
    assert(ir.contains("non-uniform"), "%s", ir);
    uint[] words = spirv_text(TEXT, "fragment");
    assert(count_instructions(words, spirv::OP_TYPE_RUNTIME_ARRAY) == 2);
    assert(count_instructions(words, spirv::OP_IMAGE_SAMPLE_IMPLICIT_LOD) == 1);
    assert(count_instructions(words, spirv::OP_IMAGE_SAMPLE_EXPLICIT_LOD) == 1);
    usz non_uniform = 0;
    usz index = 5;
    while (index < words.len) {
        uint count = words[index] >> 16;
        bool decorate = (ushort)(words[index] & 0xffff) == spirv::OP_DECORATE;
        if (decorate && words[index + 2] == spirv::DECORATION_NON_UNIFORM) non_uniform++;
        index += count;
    }
    assert(non_uniform == 3, "%d NonUniform decorations, not 3", non_uniform);
}

fn void test_bit_field_read() @test {
    const String TEXT = `
bitstruct Flags : uint {
    bool on    : 0;
    uint count : 4..7;
    int  delta : 8..11;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Flags flags = (Flags)id.x;
    GpuPtr{uint} out = { push.root.load().output.address };
    out[0] = flags.count + (flags.on ? 1 : 0) + (uint)flags.delta;
}`;
    String ir = lower_text(TEXT);
    assert(ir.contains("SHL") && ir.contains("SHR"), "%s", ir);
    uint[] words = spirv_text(TEXT);
    assert(count_instructions(words, spirv::OP_SHIFT_RIGHT_ARITHMETIC) == 1);
    expect_check_error(
        "bitstruct Flags : uint { uint count : 4..7; }\n"
        "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) { Flags f; uint x = f.size; }",
        "'Flags' has no field 'size'", "size;");
}

fn void test_debug_information_declares_the_local_variables() @test {
    @pool() {
        uint[] words = spirv_with_lines(`
struct Pair { float a; int[2] b; }
fn float twice(float x) {
    float y = x * 2.0f;
    return y;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Pair pair = { 1.0f, { 2, 3 } };
    c3sl::Mat2f m = { .m00 = 1.0f, .m11 = 1.0f };
    DoublerRoot root = push.root.load();
    root.count = (uint)twice(pair.a + m.m00);
}`);
        assert(debug_instructions(words, spirv::DEBUG_FUNCTION).len == 2);
        assert(debug_instructions(words, spirv::DEBUG_FUNCTION_DEFINITION).len == 2);
        uint[][] locals = debug_instructions(words, spirv::DEBUG_LOCAL_VARIABLE);
        // x and y in twice; id, pair, m, and root in compute. push is a pointer to the push block.
        assert(locals.len == debug_instructions(words, spirv::DEBUG_DECLARE).len);
        assert(locals.len >= 5, "%d local variables have debug information", locals.len);
        assert(debug_instructions(words, spirv::DEBUG_TYPE_COMPOSITE).len >= 1);
        assert(debug_instructions(words, spirv::DEBUG_TYPE_MATRIX).len == 1);
        assert(debug_instructions(words, spirv::DEBUG_TYPE_ARRAY).len == 1);
    };
}
