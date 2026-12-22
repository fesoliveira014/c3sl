module c3slc_test;
import c3slc, c3slc::check @public, c3slc::syntax @public;

fn void test_check_doubler_entry_point() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { "test/shaders/doubler.c3sl" },
        .search_dirs = { "lib/c3sl.c3l", "test/shaders" },
    };
    c3slc::find_modules(&compilation, &options)!!;
    c3slc::parse_modules(&compilation)!!;
    (void)c3slc::check_modules(&compilation);
    assert_no_check_errors(&compilation);
    Checker* checker = &compilation.checker;
    FunctionInfo* entry = null;
    foreach (&function : checker.functions) {
        if (function.stage == COMPUTE) entry = function;
    }
    assert(entry, "no compute entry point");
    assert(entry.local_size == { 64, 1, 1 });
    assert(entry.params_count == 2);
    assert(checker.params[(sz)entry.params_start].role == PUSH);
    ParamInfo id = checker.params[(sz)entry.params_start + 1];
    assert(id.role == INTERFACE && id.builtin == GLOBAL_INVOCATION_ID);
}

<* The expected values come from `c3c` 0.8.6: `Type::size`, `Type::alignment`, and `$reflect(Type.member).offset`. *>
fn void test_struct_layout_matches_c3c() @test {
    String text = CHECK_PREFIX +++ `
struct Mixed {
    float a;
    Vec3f b;
    ushort c;
    GpuPtr{float} p;
    uint[3] d;
    char e;
}
struct Aligned @align(16) {
    float x;
}
struct Packed @packed {
    char a;
    uint b;
}
struct Over {
    char a;
    uint b @align(16);
}`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    expect_layout(
        compilation: &compilation,
        name:        "Mixed",
        size:        48,
        alignment:   8,
        offsets:     { 0, 4, 16, 24, 32, 44 },
    );
    expect_layout(
        compilation: &compilation,
        name:        "Aligned",
        size:        16,
        alignment:   16,
        offsets:     { 0 },
    );
    expect_layout(
        compilation: &compilation,
        name:        "Packed",
        size:        5,
        alignment:   1,
        offsets:     { 0, 1 },
    );
    expect_layout(
        compilation: &compilation,
        name:        "Over",
        size:        32,
        alignment:   16,
        offsets:     { 0, 16 },
    );
}

fn void test_generic_instance_is_made_once() @test {
    String text = CHECK_PREFIX +++ `
struct First { GpuPtr{float} values; }
struct Second { GpuPtr{float} values; GpuPtr{uint} counts; }`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    usz count;
    foreach (&info : compilation.checker.types.types) {
        if (info.name == "GpuPtr{float}") count++;
    }
    assert(count == 1, "GpuPtr{float} exists %d times", count);
    TypeId b = type_named(&compilation, "case_shader", "Second");
    TypeInfo* counts = compilation.checker.types.get(compilation.checker.types.members_of(b)[1].type);
    assert(counts.is_gpu_ptr && counts.size == 8 && counts.alignment == 8);
}

fn void test_constants_fold() @test {
    String text = CHECK_PREFIX +++ `
const uint N = (1u << 4) * 4;
const float H = 1.0f / 4;
const bool B = N > 10 && H < 1;
const int M = -(int)N % 5;
const uint K = doubler::GROUP_SIZE + 1;`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    assert(constant_named(&compilation, "N").integer == 64);
    assert(constant_named(&compilation, "H").real == 0.25);
    assert(constant_named(&compilation, "B").boolean);
    assert(constant_named(&compilation, "M").integer == -4);
    assert(constant_named(&compilation, "K").integer == 65);
}

fn void test_entry_point_errors() @test {
    expect_check_error(
        "fn void compute(DoublerPush push @Push) @Compute {}",
        "needs '@LocalSize(x, y, z)'", "compute(");
    expect_check_error(
        "fn void compute(DoublerPush push @Push, uint id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {}",
        "has the type 'uint[<3>]', not 'uint'", "id @Global");
    expect_check_error(
        "fn void compute(DoublerPush push @Push, uint count) @Compute @LocalSize(64, 1, 1) {}",
        "needs an interface attribute", "count)");
    expect_check_error(
        "fn void compute(DoublerPush push @Push, DoublerPush again @Push) @Compute @LocalSize(64, 1, 1) {}",
        "at most one '@Push'", "again");
    expect_check_error(
        "fn void compute(DoublerPush push @Push) @Compute @LocalSize(0, 1, 1) {}",
        "must be an integer of 1 or more", "@LocalSize");
    expect_check_error(
        "struct BadPush { uint count; bool flag; }\n"
        "fn void compute(BadPush push @Push) @Compute @LocalSize(64, 1, 1) {}",
        "the member 'flag' has the type 'bool'", "push @Push");
}

fn void test_declaration_errors() @test {
    expect_check_error("const uint A = B;\nconst uint B = A;", "refers to itself", "A = B");
    expect_check_error("const uint A = 1;\nconst uint A = 2;", "already declared", "A = 2");
    expect_check_error("struct Node { Node next; }", "contains itself", "Node {");
    expect_check_error(
        "uint seed;\nfn uint next() { seed = seed + 1; return seed; }", "needs 'tlocal'", "seed;");
    expect_check_error("struct Sized { usz size; }", "host-only", "usz");
    expect_check_error("struct Values { GpuPtr values; }", "is generic", "GpuPtr values");
    expect_check_error(
        "fn uint twice(uint x) { if (x > 1) { return x * 2; } }", "can end without a 'return'", "twice(");
    expect_check_error(
        "fn uint down(uint x) { return x > 0 ? down(x - 1) : 0; }", "recursion is not allowed", "down(uint");
    expect_check_error(
        "fn void compute(DoublerPush push @Push) @Compute @LocalSize(64, 1, 1) { compute(push); }",
        "cannot be called", "compute(push)");
}

fn void test_memory_errors() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n";
    expect_check_error("uint bins @Workgroup = 3;", "cannot have an initializer", "3;");
    expect_check_error("tlocal uint seed @Workgroup;", "both 'tlocal' and '@Workgroup'", "seed @");
    expect_check_error(
        ENTRY +++ "    double x = 1;\n    atomic::fetch_add(&x, 1.0);\n}", "only on 'int', 'uint'", "x, 1.0");
    expect_check_error(
        ENTRY +++ "    float x;\n    mem::compare_exchange(&x, 0.0f, 1.0f);\n}", "no atomic compare-exchange", "x, 0");
    expect_check_error(
        "Image2d{float} sums @Binding(0, 0);\n" +++ ENTRY +++ "    sums.atomic_or({ 0, 0 }, 1.0f);\n}",
        "needs an image of 'int' or 'uint'", "atomic_or");
    expect_check_error(ENTRY +++ "    uint x;\n    atomic::fetch_add(&x, 1);\n}", "must have the type 'uint'", "1);");
    expect_check_error(ENTRY +++ "    uint x;\n    atomic::fetch_add(x, 1u);\n}", "such as '&bins[i]'", "x, 1u");
    expect_check_error(ENTRY +++ "    uint x;\n    atomic::fetch_mul(&x, 2u);\n}", "not available", "fetch_mul");
    expect_check_error(
        ENTRY +++ "    c3sl::memory_barrier((BarrierMemory)0);\n}", "one or more values", "memory_barrier");
}

fn void test_expression_errors() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n";
    expect_check_error(ENTRY +++ "    int x = id.x;\n}", "'uint' cannot implicitly be converted to 'int'", "id.x;");
    expect_check_error(ENTRY +++ "    uint x = missing + 1;\n}", "'missing' is not declared", "missing");
    expect_check_error(
        ENTRY +++ "    push.root.load().count = 3;\n}", "cannot be assigned", "push.root.load().count = 3");
    expect_check_error(
        ENTRY +++ "    float x = push.root.load().input[1u] * 2;\n    long y = (int)x * 2;\n}", "needs a cast",
        "(int)x * 2");
    expect_check_error(ENTRY +++ "    uint x = id.q;\n}", "not a swizzle", "q;");
    expect_check_error(ENTRY +++ "    uint x = GROUP_SIZE;\n}", "needs its module path", "GROUP_SIZE;");
}

fn void test_pointer_errors() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n";
    expect_check_error(ENTRY +++ "    uint* p;\n}", "gets its target in its declaration", "p;");
    const String TARGET = "    uint x;\n    uint* p = &x;\n";
    expect_check_error(ENTRY +++ TARGET +++ "    p = &x;\n}", "cannot get another target", "p = &x;\n}");
    expect_check_error(ENTRY +++ TARGET +++ "    ulong a = (ulong)p;\n}", "local pointer can be used", "p;\n}");
    expect_check_error("struct Holder { uint* p; }\n" +++ ENTRY +++ "    Holder h;\n}", "holds a local pointer", "h;");
    expect_check_error("fn uint* pick(uint* p) => p;", "holds a local pointer", "pick");
    expect_check_error(ENTRY +++ "    const uint K = 3;\n    uint* p = &K;\n}", "'&' needs", "K;\n}");
    expect_check_error(
        "fn void bump(uint* p, uint by = 1) { *p += by; }\n" +++ ENTRY +++ "    uint x;\n    bump(by: 2, p: &x);\n}",
        "in the order of the parameters", "p: &x");
    expect_check_error(
        "struct Record @packed { uint number; }\n" +++ ENTRY +++ "    GpuConstPtr{Record} p; Record r = p.load();\n}",
        "use '@align(4)'", "load();");
    expect_check_error(
        "struct Record @packed @align(8) { uint tag; ulong value; }\n" +++ ENTRY +++ "    GpuPtr{Record} p; p[id.x].tag = 0;\n}",
        "'Record.value' is at offset 4", "value;");
}

fn void test_read_only_pointer_errors() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n    GpuConstPtr{float} p = push.root.load().input.to_const();\n";
    expect_check_error(ENTRY +++ "    p[id.x] = 1.0f;\n}", "'GpuConstPtr{float}' is read-only", "p[id.x] =");
    expect_check_error(ENTRY +++ "    p[0] *= 2.0f;\n}", "has no '[]=' operator", "p[0] *=");
    expect_check_error(ENTRY +++ "    float* q = &p[0];\n}", "has no '&[]' operator", "p[0];");
    expect_check_error(ENTRY +++ "    p.store(1.0f);\n}", "has no method 'store'", "store");
}

fn void test_atomic_type_errors() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n";
    expect_check_error("Atomic{double} total @Workgroup;", "not of 'double'", "Atomic{double}");
    expect_check_error("Atomic total @Workgroup;", "takes 1 generic argument", "Atomic total");
    expect_check_error(
        "Atomic{uint} count @Workgroup;\n" +++ ENTRY +++ "    count.mul(2u);\n}", "compare-exchange loop", "mul");
    expect_check_error(
        "Atomic{float} total @Workgroup;\n" +++ ENTRY +++ "    total.xor(1.0f);\n}", "has no method 'xor'", "xor");
    expect_check_error(
        "Atomic{float} total @Workgroup;\n" +++ ENTRY +++ "    float e;\n    total.compare_exchange(&e, 1.0f);\n}",
        "no atomic compare-exchange", "compare_exchange");
    expect_check_error(
        "Atomic{uint} count @Workgroup;\n" +++ ENTRY +++ "    count.add(1);\n}", "must have the type 'uint'", "1);");
    expect_check_error(
        "Atomic{uint} count @Workgroup;\n" +++ ENTRY +++ "    uint e;\n    count.compare_exchange(e, 1u);\n}",
        "local pointer to a 'uint'", "e, 1u");
}

fn void test_graphics_entry_errors() @test {
    expect_check_error(
        "fn float[<4>] vertex(uint index @FrontFacing) @Vertex { return {}; }",
        "a vertex entry point cannot read the built-in value 'front_facing'", "index @");
    expect_check_error(
        "fn float[<4>] vertex(float index @VertexIndex) @Vertex { return {}; }",
        "'vertex_index' has the type 'uint', not 'float'", "index @");
    expect_check_error(
        "fn float[<4>] fragment(uint id @Location(0)) @Fragment { return {}; }",
        "an integer input of a fragment shader must be '@Flat'", "id @");
    expect_check_error(
        "fn float[<4>] fragment(float a @Location(0), float b @Location(0)) @Fragment { return {}; }",
        "location 0 already has an input", "b @");
    expect_check_error(
        "fn float[<4>] fragment(double a @Location(0)) @Fragment { return {}; }",
        "a 32-bit 'int', 'uint', or 'float'", "a @");
    expect_check_error(
        "fn float[<4>] vertex(float a @Location(0) @Flat) @Vertex { return {}; }",
        "interpolation applies only to a vertex or mesh output, or a fragment input", "a @");
    expect_check_error(
        "fn float[<4>] vertex(DoublerPush push @Push) @Vertex @LocalSize(1, 1, 1) { return {}; }",
        "'@LocalSize' is only for compute", "@LocalSize");
    expect_check_error(
        "struct Out { float[<4>] color; }\n"
        "fn Out fragment() @Fragment { return {}; }",
        "'color' needs an interface attribute", "color;");
    expect_check_error(
        "fn float edge(float v) => c3sl::ddx(v);\n"
        "fn float[<4>] vertex() @Vertex { return { edge(1.0f), 0, 0, 1 }; }",
        "a vertex entry point reaches 'ddx'", "vertex(");
    expect_check_error(
        "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) { c3sl::discard(); }",
        "reaches 'discard'", "compute(");
}

fn void test_ray_query_errors() @test {
    expect_check_error(
        "fn void f(RayQuery query) {}", "a ray query parameter is a local pointer", "query)");
    expect_check_error(
        "fn void f() { RayQuery a; RayQuery b = a; }", "a ray query can only call one of its methods", "a; }");
    expect_check_error(
        "struct Holder { RayQuery query; }\nfn void f() { Holder holder; }", "'Holder' holds a ray query",
        "holder;");
    expect_check_error("fn void f() { RayQuery[2] queries; }", "holds a ray query", "queries;");
    expect_check_error("tlocal RayQuery shared_query;", "holds a ray query", "shared_query");
    expect_check_error("fn RayQuery f() { RayQuery query; return query; }", "holds a ray query", "f()");
    expect_check_error(
        "fn void f() { RayQuery query; query.trace(); }", "'RayQuery' has no method 'trace'", "trace");
    expect_check_error(
        "fn void f() { RayQuery query; query.generate_intersection(1); query.proceed(true); }", "too many arguments",
        "true");
}

fn void test_ray_tracing_errors() @test {
    const String DATA = "struct Data { uint n; }\nAccelerationStructure[] tlas @Binding(0, 5);\n";
    const String TRACE = "c3sl::trace_ray(tlas[0], RayFlags.NONE, 0xff, { 0.0f, 0.0f, 0.0f }, 0.0f, "
        "{ 0.0f, 0.0f, 1.0f }, 1.0f, ";
    expect_check_error("fn uint f() @Miss { return 1; }", "a miss entry point returns 'void'", "f()");
    expect_check_error(
        "fn void f() @Miss @LocalSize(1, 1, 1) {}", "'@LocalSize' is only for compute, task, and mesh", "@LocalSize");
    expect_check_error(
        "fn void f(uint x @Location(0)) @Callable {}", "a callable entry point has no '@Location' values", "x @");
    expect_check_error(
        "fn void f(float t @RayTmax) @RayGeneration {}",
        "a ray generation entry point cannot read the built-in value 'ray_tmax'", "t @");
    expect_check_error(
        "fn void f(uint kind @HitKind) @Intersection {}",
        "an intersection entry point cannot read the built-in value 'hit_kind'", "kind @");
    expect_check_error(
        "fn void f(uint[<3>] o @ObjectRayOrigin) @AnyHit {}", "has the type 'float[<3>]', not 'uint[<3>]'", "o @");
    expect_check_error(
        DATA +++ "fn void f(Data d @RayPayload) @Miss {}", "takes '@RayPayload' through a pointer", "d @");
    expect_check_error(
        DATA +++ "fn void f(Data* d @RayPayload) @RayGeneration {}",
        "'@RayPayload' is only for miss, closest hit, and any hit entry points", "d @");
    expect_check_error(
        DATA +++ "fn void f(Data* d @HitAttribute) @ClosestHit {}", "reads the hit attribute as a value", "d @");
    expect_check_error(
        DATA +++ "fn void f(Data* d @CallableData) @Miss {}", "'@CallableData' is only for callable entry", "d @");
    expect_check_error(
        DATA +++ "fn void f(Data d @HitAttribute) @AnyHit { d.n = 1; }",
        "only an intersection shader can change the hit attribute 'd'", "d.n = 1");
    expect_check_error(
        DATA +++ "fn void f(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) { Data d; " +++ TRACE +++ "&d); }",
        "reaches 'trace_ray', which only a ray generation, closest hit, or miss shader can use", "f(");
    expect_check_error(
        "fn void f() @ClosestHit { c3sl::report_hit(1.0f, 0); }",
        "reaches 'report_hit', which only an intersection shader can use", "f(");
    expect_check_error(
        "fn void f() @ClosestHit { c3sl::terminate_ray(); }",
        "reaches 'terminate_ray', which only an any hit shader can use", "f(");
    expect_check_error(
        DATA +++ "struct Holder { Data d; }\nfn void cast(Data* d) { " +++ TRACE +++
        "d); }\nfn void f() @RayGeneration { Holder h; cast(&h.d); }",
        "the parameter 'd' goes to 'trace_ray', so the argument is the address of a whole local variable", "&h.d");
    expect_check_error(
        DATA +++ "fn void f() @RayGeneration { Data d; c3sl::execute_callable(0, &d); " +++ TRACE +++ "&d); }",
        "a variable or a pointer is a payload or callable data, not both", "&d); }");
    expect_check_error(
        DATA +++ "fn void both(Data* d) { c3sl::execute_callable(0, d); " +++ TRACE +++ "d); }",
        "a variable or a pointer is a payload or callable data, not both", "d); }");
    expect_check_error(
        "fn void f(Mat4f m @ObjectToWorld) @Miss {}", "a miss entry point cannot read the built-in value", "m @");
    expect_check_error(
        DATA +++ "tlocal Data shared;\nfn void f() @RayGeneration { c3sl::execute_callable(0, &shared); }",
        "the data of 'execute_callable' is the address of a local variable", "&shared");
}

fn void test_mesh_errors() @test {
    const String VERT = "struct Vert { float[<4>] p @Position; }\n";
    const String MESH = "fn void m(Vert[] v @MeshVertices) @Mesh @LocalSize(1, 1, 1) @MeshLimits(3, 1) {";
    expect_check_error(
        "fn void m() @Mesh @LocalSize(1, 1, 1) {}", "needs '@MeshLimits(vertices, primitives)'", "m()");
    expect_check_error(
        "struct Prim { float[<4>] p @Position; }\n"
        "fn void m(Prim[] p @MeshPrimitives) @Mesh @LocalSize(1, 1, 1) @MeshLimits(3, 1) {}",
        "'position' is not a built-in value of a mesh primitive", "p @Position");
    expect_check_error(
        "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) { c3sl::set_mesh_outputs(1, 1); }",
        "reaches 'set_mesh_outputs', which only a mesh shader can use", "compute(");
    expect_check_error(
        "struct Load { uint n; }\nfn void t(Load load @TaskPayload) @Task @LocalSize(1, 1, 1) {}",
        "writes the payload through a pointer", "load @");
    expect_check_error(
        "struct Load { uint n; }\n"
        "fn void m(Load load @TaskPayload) @Mesh @LocalSize(1, 1, 1) @MeshLimits(3, 1) { load.n = 1; }",
        "cannot change the task payload 'load'", "load.n = 1");
    expect_check_error(VERT +++ "fn void helper(Vert[] v @MeshVertices) {}", "only for a parameter of an entry", "v @");
    expect_check_error(VERT +++ MESH +++ " float x = v[0].p.x; }", "cannot read its output 'v'", "float x");
    expect_check_error(
        VERT +++ "fn float get(Vert* vertex) {\n    return vertex.p.x;\n}\n" +++ MESH +++ " get(&v[0]); }",
        "cannot read its output 'v'", "return vertex");
}

fn void test_resource_errors() @test {
    const String USE = `
fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) {}`;
    expect_check_error("Texture2d{float} t;" +++ USE, "needs 'tlocal'", "t;");
    expect_check_error("uint[] t @Binding(0, 0);" +++ USE, "a slice is not available here", "[] t");
    expect_check_error("uint t @Binding(0, 0);" +++ USE, "'@Binding' is for a resource", "t @");
    expect_check_error("Texture2d{double} t @Binding(0, 0);" +++ USE, "texel type of 'Texture2d{double}'", "t @");
    expect_check_error("Texture2d{float} t @Binding(-1, 0);" +++ USE, "two integers of 0 or more", "@Binding");
    expect_check_error("fn void f(Sampler s) {}" +++ USE, "'Sampler' holds a resource", "s)");
    expect_check_error(`struct Rec { Sampler s; }
fn void g(Rec r) {}` +++ USE, "'Rec' holds a resource", "r)");
    const String DECLS = `Texture2d{float} t @Binding(0, 0);
Sampler s @Binding(0, 1);
Texture2d{uint} u @Binding(0, 2);
`;
    expect_check_error(
        DECLS +++ "fn float[<4>] fragment() @Fragment { Sampler copy = s; return {}; }",
        "'Sampler' holds a resource", "copy");
    expect_check_error(
        DECLS +++ "fn float[<4>] fragment() @Fragment { uint x = (uint)s; return {}; }",
        "a resource can only call one of its methods", "s; return");
    expect_check_error(
        DECLS +++ "fn float[<4>] fragment() @Fragment { return { u.sample_compare(s, { 0, 0 }, 0.5f), 0, 0, 0 }; }",
        "depth comparison needs a texture of 'float'", "sample_compare");
    expect_check_error(
        DECLS +++ "fn float[<4>] vertex() @Vertex { return t.sample(s, { 0.5f, 0.5f }); }",
        "a vertex entry point reaches 'sample'", "vertex(");
    expect_check_error(
        DECLS +++ "fn float[<4>] fragment() @Fragment { return t.load({ 0, 0 }); }",
        "'Texture2d{float}' has no method 'load'", "load");
}

fn void test_math_errors() @test {
    const String HEAD = "import std::math;\n";
    const String OPEN = "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(HEAD +++ OPEN +++ "int x = 2; float y = math::sin(x); }", "'sin' needs a float", "x); }");
    expect_check_error(HEAD +++ OPEN +++ "float x = math::pow(1.0f); }", "'pow' takes 2 arguments", "pow(");
    expect_check_error(
        HEAD +++ OPEN +++ "float[<2>] v; float x = v.cross(v); }", "'cross' for 3-element vectors only", "v.cross");
    expect_check_error(HEAD +++ OPEN +++ "float x = 1.0f; float y = x.dot(x); }", "a method of a vector", "x.dot");
    expect_check_error(OPEN +++ "float x = math::sqrt(2.0f); }", "not declared in a visible module", "sqrt(");
    expect_check_error(
        HEAD +++ OPEN +++ "float x = math::lerp(1.0f, 2.0f, 0.5f); }", "not declared in a visible module", "lerp(");
    expect_check_error(
        HEAD +++ OPEN +++ "float[<2>] v; v = math::fma(v, { 1, 1 }, v); }", "an untyped list cannot be", "{ 1, 1 }");
    const String LOCALS = "double d = 1.0; float f; float[<3>] v; bool[<2>] m;\n";
    expect_check_error(HEAD +++ OPEN +++ LOCALS +++ "d = math::sin(d); }", "takes no 64-bit float", "d); }");
    expect_check_error(HEAD +++ OPEN +++ LOCALS +++ "f = math::atan2(f, 2.0); }", "gives a double in C3", "2.0)");
    expect_check_error(HEAD +++ OPEN +++ LOCALS +++ "v = math::asinh(v); }", "takes a scalar", "v); }");
    expect_check_error(HEAD +++ OPEN +++ LOCALS +++ "v = math::select(m, v, v); }", "must be 'bool[<3>]'", "m, v");
}

fn void test_subgroup_errors() @test {
    const String OPEN = "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) {\n";
    const String LOCALS = "uint u; float f; double d;\n";
    expect_check_error(OPEN +++ LOCALS +++ "d = c3sl::subgroup_add(d); }", "cannot take 'double'", "d); }");
    expect_check_error(OPEN +++ LOCALS +++ "bool b = c3sl::subgroup_min(u > 1); }", "cannot take 'bool'", "u > 1");
    expect_check_error(OPEN +++ LOCALS +++ "f = c3sl::subgroup_xor(f); }", "cannot take 'float'", "f); }");
    expect_check_error(
        OPEN +++ LOCALS +++ "u = c3sl::subgroup_clustered_or(u, 6); }", "a constant power of two", "6); }");
    expect_check_error(OPEN +++ LOCALS +++ "u = c3sl::subgroup_clustered_or(u, u); }", "a constant power", "u); }");
    expect_check_error(OPEN +++ LOCALS +++ "f = c3sl::subgroup_quad_broadcast(f, 7); }", "indices 0 to 3", "7); }");
    expect_check_error(
        OPEN +++ LOCALS +++ "f = c3sl::subgroup_shuffle(value: f, id: 0); }", "named arguments", "value:");
    expect_check_error(
        "fn float[<4>] fragment(uint group @SubgroupId) @Fragment { return {}; }",
        "a fragment entry point cannot read the built-in value 'subgroup_id'", "group @");
}

fn void test_matrix_errors() @test {
    const String HEAD = "import std::math;\n";
    const String OPEN = "fn void compute(DoublerPush push @Push) @Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m; float x = m.m22; }", "has no member 'm22'", "m22;");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m; float[<4>] all = m.m; }", "is host-only", "m; }");
    expect_check_error(
        HEAD +++ OPEN +++ "Matrix2f m; Matrix2f n = 2.0f * m; }", "a matrix is the left operand", "* m;");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m; Matrix2f n = m / m; }", "only the operators", "/ m;");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m; Matrix2f n = { 1, 2 }; }", "has 4 elements", "{ 1, 2 }");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m = { .m = { 1 } }; }", "all 4 elements", "m = { 1 }");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2f m; m = m.inverse(); }", "c3sl::inverse(m)", "inverse(); }");
    expect_check_error(HEAD +++ OPEN +++ "Matrix4f m; m = m.scale({ 1, 2, 1 }); }", "host-only method", "scale(");
    expect_check_error(
        HEAD +++ OPEN +++ "Matrix2f m; float[<2>] c = m.column(2); }", "columns and rows 0 to 1", "2); }");
    expect_check_error(HEAD +++ OPEN +++ "Matrix2x2{int} m; }", "matrices of 'float' and 'double'", "Matrix2x2");
    expect_check_error(OPEN +++ "Matrix2f m; }", "is not declared", "Matrix2f m");
}

fn void test_flow_errors() @test {
    const String OPEN = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) "
        +++ "@Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(
        OPEN +++ "switch (id.x) { case 1: if (id.y > 0) { nextcase; } case 2: break; } }", "only as the last statement",
        "nextcase; }");
    expect_check_error(
        OPEN +++ "switch (id.x) { case 1: nextcase 2; case 2: break; } }",
        "with a target", "nextcase 2");
    expect_check_error(
        OPEN +++ "switch (id.x) { case 1: break; case 2: nextcase; } }",
        "the last case", "nextcase; }");
    expect_check_error(
        OPEN +++ "switch (id.x) { case 1: break; case 1: break; } }",
        "more than once", "case 1: break; }");
    expect_check_error(OPEN +++ "switch (id.x) { case 1..4: break; case 3: break; } }", "more than once", "case 3");
    expect_check_error(OPEN +++ "switch (id) { default: break; } }", "needs an integer", "id) {");
    expect_check_error(OPEN +++ "foreach (x : id.x) { } }", "a fixed array or a vector", "id.x) {");
    expect_check_error(
        OPEN +++ "foreach (int x : (float[<2>]){ 1, 2 }) { } }",
        "cannot implicitly be converted", "x :");
    expect_check_error(OPEN +++ "defer { return; } }", "inside a 'defer'", "return;");
    expect_check_error(
        OPEN +++ "for (int k = 0; k < 2; k++) { defer { break; } } }",
        "cannot leave a 'defer'", "break;");
    expect_check_error(OPEN +++ "nextcase; }", "only allowed inside a 'switch'", "nextcase;");
    expect_check_error(
        OPEN +++ "if (id.x > 1) id.y = 2; else { id.y = 3; } }",
        "even around a single statement", "id.y = 2");
}

fn void test_method_errors() @test {
    const String FOO = "struct Foo { float x; }\n"
        +++ "fn void Foo.add(&self, float v) { self.x += v; }\n";
    const String OPEN = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) "
        +++ "@Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(FOO +++ "fn float Foo.get(int v) => 1;\n" +++ OPEN +++ "}", "must be of type 'Foo'", "get(");
    expect_check_error(FOO +++ OPEN +++ "Foo a; a.missing(); }", "has no method 'missing'", "missing(");
    expect_check_error(FOO +++ OPEN +++ "Foo a; Foo.add(a, 2); }", "cannot implicitly", "a, 2");
    expect_check_error(FOO +++ OPEN +++ "Foo a; a.add(self: &a, 1); }", "no parameter 'self'", "self:");
    expect_check_error(FOO +++ OPEN +++ "Foo a; Foo* p = &a; p.length(); }", "call it on '*p'", "length(");
}

fn void test_generic_errors() @test {
    const String TWICE = "fn Type twice(Type a) <Type> => a + a;\n";
    const String OPEN = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) "
        +++ "@Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(TWICE +++ OPEN +++ "uint x = twice(id.x); }", "write its arguments", "twice(id");
    expect_check_error(TWICE +++ OPEN +++ "uint x = twice{uint, int}(id.x); }", "takes 1 generic", "twice{uint, int}");
    expect_check_error(TWICE +++ OPEN +++ "uint x = twice{3}(id.x); }", "only types", "3}");
    expect_check_error(
        TWICE +++ "fn Type scale(Type a, float k) <Type> => a * k;\n" +++ OPEN +++ "uint x = twice{uint}(id.x); }",
        "cannot implicitly be converted", "a * k");
}

fn void test_compile_time_errors() @test {
    const String OPEN = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) "
        +++ "@Compute @LocalSize(1, 1, 1) {\n";
    expect_check_error(OPEN +++ "$assert 1 > 2 : \"too big\"; }", "'$assert' failed: too big", "$assert");
    expect_check_error("$assert 2 > 3;\n" +++ OPEN +++ "}", "'$assert' failed", "$assert");
    expect_check_error(OPEN +++ "$if id.x > 1: id.y = 2; $endif }", "known at compile time", "id.x > 1");
    expect_check_error(OPEN +++ "bool b = $feat(A, B); }", "takes one feature flag", "$feat");
    expect_check_error(OPEN +++ "$if false: id.y = 2; $else id.y = nothing; $endif }", "'nothing'", "nothing");
    expect_check_error(OPEN +++ "uint[4] a = { 1, 2 }; }", "needs 4 elements", "{ 1, 2 }");
}

<* Check the shader `shader` with the shared `.c3` file `shared`, which declares the module `case_shared`. *>
fn Compilation check_with_shared(String shader, String shared) {
    Compilation compilation = c3slc::create_compilation(mem);
    compilation.files.push(c3slc::add_source(&compilation.sources, "case.c3sl", shader));
    compilation.files.push(c3slc::add_source(&compilation.sources, "shared.c3", shared));
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    if (catch c3slc::find_imports(&compilation, dirs[..])) return compilation;
    if (catch c3slc::parse_modules(&compilation)) return compilation;
    (void)c3slc::check_modules(&compilation);
    return compilation;
}

fn void test_shared_functions() @test {
    const String SHARED = "module case_shared;\n"
        +++ "tlocal uint state = 1;\n"
        +++ "fn uint next() { state = state * 3 + 1; return state; }\n"
        +++ "fn int host(int[] values) { if (try first = pick(values)) return first; return 0; }\n"
        +++ "fn int? pick(int[] values) => values[0];\n";
    const String SHADER = "module case_shader;\nimport c3sl, case_shared;\n"
        +++ "fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {\n";
    Compilation good = check_with_shared(SHADER +++ "    uint n = case_shared::next();\n}\n", SHARED);
    defer c3slc::destroy_compilation(&good);
    assert_no_check_errors(&good);
    Compilation bad = check_with_shared(SHADER +++ "    int n = case_shared::host({});\n}\n", SHARED);
    defer c3slc::destroy_compilation(&bad);
    assert(bad.diagnostics.error_count >= 1);
    bool found;
    foreach (diagnostic : bad.diagnostics.items) {
        if (!diagnostic.message.contains("c3sl cannot compile the body of 'host'")) continue;
        assert(diagnostic.span.source == (SourceId)1, "the error is not in the shared file");
        found = true;
    }
    assert(found, "no error for the body of 'host'");
}

fn void test_bitstruct_field_errors() @test {
    const String BITS = "bitstruct Bits : uint { bool a : 0; uint b : 1..4; int c : 5..8; }\n";
    const String OPEN = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) "
        +++ "@Compute @LocalSize(1, 1, 1) {\n    Bits x;\n";
    expect_check_error(BITS +++ OPEN +++ "    x.b = 16; }", "does not fit in the 4 bits", "16;");
    expect_check_error(BITS +++ OPEN +++ "    x.c = -9; }", "does not fit in the 4 bits", "-9;");
    expect_check_error(BITS +++ OPEN +++ "    uint* p = &x.b; }", "has no address", "x.b;");
    expect_check_error(BITS +++ OPEN +++ "    Bits y = { true, 3 }; }", "has 3 fields, but the list has 2", "{ true");
    expect_check_error(BITS +++ OPEN +++ "    Bits y = { .b = 2, .b = 3 }; }", "set twice", "b = 3 }");
    expect_check_error(BITS +++ OPEN +++ "    Bits y = { .b }; }", "needs a bool field", "b }");
    expect_check_error(BITS +++ OPEN +++ "    Bits y = { .d = 1 }; }", "has no field 'd'", "d = 1");
    expect_check_error(
        BITS +++ "bitstruct Lap : uint { uint low : 0..7; uint mid : 4..11; }\n" +++ OPEN +++ "}",
        "the bits of 'Lap.mid' overlap the bits of 'low'", "mid : 4");
    expect_check_error(
        BITS +++ "struct Pair { int a; int b; }\n" +++ OPEN +++ "    Pair p = { .b = 1, .a = 2, .b = 3 }; }",
        "'.b' is set twice in the list", "b = 3 }");
}

fn void test_matrix_layout() @test {
    const String TEXT = "import std::math;\nstruct Rec { float a; Matrix3f m; float b; }\n";
    Compilation compilation = check_text(CHECK_PREFIX +++ TEXT);
    defer c3slc::destroy_compilation(&compilation);
    assert(compilation.diagnostics.error_count == 0);
    TypeTable* types = &compilation.checker.types;
    TypeId rec = type_named(&compilation, "case_shader", "Rec");
    MemberInfo[] members = types.members_of(rec);
    assert(members[1].offset == 4 && members[2].offset == 40 && types.get(rec).size == 44);
    TypeId matrix = members[1].type;
    assert(types.get(matrix).size == 36 && types.get(matrix).alignment == 4);
    assert(types.std430_problem(matrix).message.contains("12 bytes apart"));
    TypeId four = types.matrix(check::FLOAT_TYPE, 4);
    assert(types.std430_problem(four).message.len == 0 && types.get(four).size == 64);
    assert(types.get(types.matrix(check::DOUBLE_TYPE, 4)).alignment == 8);
    // A check walks the members of one struct while it completes others, so they must not move.
    for (uint length = 1; length <= 64; length++) types.atomic(types.array(check::UINT_TYPE, length));
    assert(types.members_of(rec).ptr == members.ptr && members[2].offset == 40);
}

fn void test_designators_fold_in_order() @test {
    String text = CHECK_PREFIX +++ `
struct Inner { uint b; uint c; }
struct Outer { Inner a; uint[3] list; }
const Inner BASE = { 1, 2 };
const Outer O = { .a = BASE, .a.b = 5, .list[2] = 7 };
const uint[4] X = { [0..2] = 1, [1] = 5 };
const Inner[2] PAIRS = { [1].c = 9 };`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    ConstValue[] constants = compilation.checker.constants.array_view();
    ConstValue base = constant_named(&compilation, "BASE");
    assert(constants[base.list_start].integer == 1, "BASE.b changed");
    ConstValue outer = constant_named(&compilation, "O");
    ConstValue a = constants[outer.list_start];
    assert(constants[a.list_start].integer == 5 && constants[a.list_start + 1].integer == 2);
    ConstValue list = constants[outer.list_start + 1];
    assert(constants[list.list_start].kind == NONE && constants[list.list_start + 2].integer == 7);
    ConstValue x = constant_named(&compilation, "X");
    assert(constants[x.list_start + 1].integer == 5 && constants[x.list_start + 2].integer == 1);
    assert(constants[x.list_start + 3].kind == NONE);
    ConstValue pairs = constant_named(&compilation, "PAIRS");
    ConstValue second = constants[pairs.list_start + 1];
    assert(constants[pairs.list_start].kind == NONE && constants[second.list_start + 1].integer == 9);
}

fn void test_designator_errors() @test {
    expect_check_error(compute_text("", "uint[4] x = { 1, [2] = 3 };"), "either each element", "[2]");
    expect_check_error(compute_text("", "uint[4] x = { [4] = 2 };"), "the index 4 is outside", "4] =");
    expect_check_error(compute_text("", "uint i = 1; uint[4] x = { [i] = 2 };"), "a constant integer", "i] =");
    expect_check_error(compute_text("", "uint[4] x = { [1] = 2, [1] = 3 };"), "set twice", "[1] = 3");
    expect_check_error(compute_text("", "uint[4] x = { .x = 2 };"), "has no members", "x = 2 };");
}

fn void test_type_properties_fold() @test {
    String text = CHECK_PREFIX +++ `
struct Particle { float[<3>] position; uint age; }
enum Kind : uint { A, B, C }
const uint SIZE = Particle::size;
const uint ALIGN = Particle::alignment;
const uint KINDS = Kind::len;
const uint LANES = float[<3>]::len;
const int LOW = int::min;
const ulong HIGH = ulong::max;
const float BIG = float::max;
const float LOWEST = float::min;`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    assert(constant_named(&compilation, "SIZE").integer == 16);
    assert(constant_named(&compilation, "ALIGN").integer == 4);
    assert(constant_named(&compilation, "KINDS").integer == 3);
    assert(constant_named(&compilation, "LANES").integer == 3);
    assert(constant_named(&compilation, "LOW").integer == -2147483648);
    assert(constant_named(&compilation, "HIGH").integer == 18446744073709551615);
    assert(constant_named(&compilation, "BIG").real == 3.4028234663852886e38);
    assert(constant_named(&compilation, "LOWEST").real == -3.4028234663852886e38);
}

fn void test_matrix_constants_fold_by_column() @test {
    String text = CHECK_PREFIX +++ `
import std::math;
const Matrix2f M = { .m = { 1, 2, 3, 4 } };
const Matrix2f D = { .m11 = 7 };`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    ConstValue[] constants = compilation.checker.constants.array_view();
    ConstValue m = constant_named(&compilation, "M");
    assert(m.kind == LIST && m.list_count == 2);
    ConstValue second = constants[m.list_start + 1];
    assert(constants[second.list_start].real == 3.0 && constants[second.list_start + 1].real == 4.0);
    ConstValue d = constant_named(&compilation, "D");
    ConstValue first = constants[d.list_start];
    ConstValue last = constants[d.list_start + 1];
    assert(constants[first.list_start].real == 0.0 && constants[last.list_start + 1].real == 7.0);
}

fn void test_compile_time_variables_follow_source_order() @test {
    String text = CHECK_PREFIX +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    var $count = 3;
    $count += 2;
    $assert $count == 5;
    uint $mask = 1;
    $mask <<= 4;
    uint $old = $mask++;
    $assert $old == 16 && $mask == 17;
    if (id.x > 4) $count = 10;
    $assert $count == 10;
    var $later;
    $later = 2.5f;
    $later *= 2;
    $assert $later == 5.0f;
    uint[$count] table;
    $assert table.len == 10;
}`;
    Compilation compilation = check_text(text);
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    expect_check_error(compute_text("", "int $n = 2; $n = (int)id.x;"), "must be known at compile time", "(int)id.x");
    expect_check_error(compute_text("", "var $x; uint y = $x;"), "has no value yet", "$x; }");
}

fn void test_generic_arguments_outside_a_call() @test {
    expect_check_error(
        compute_text("fn Type twice(Type value) <Type> => value + value;", "float x = twice{float};"),
        "generic arguments can only follow a generic function in a call", "twice{float};");
    expect_check_error(
        compute_text("", "int v = 1; int w = v{int};"), "generic arguments can only follow", "v{int};");
    expect_check_error(
        compute_text("struct Counter { int n; }\nfn Type Counter.scaled(&self, Type by) <Type> => by;", ""),
        "a method cannot have generic parameters", "scaled(");
}
