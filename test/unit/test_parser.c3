module c3slc_test;
import c3slc, c3slc::syntax @public;

fn void test_binary_operators_follow_c3_precedence() @test {
    expect_expr("1 << 2 * 3", "(<< 1 (* 2 3))");
    expect_expr("4 + 1 & 1", "(+ 4 (& 1 1))");
    expect_expr("8 >> 1 + 1", "(+ (>> 8 1) 1)");
    expect_expr("a & b == c", "(== (& a b) c)");
    expect_expr("a || b && c", "(|| a (&& b c))");
    expect_expr("x ?? y + 1", "(+ (?? x y) 1)");
    expect_expr("a - b - c", "(- (- a b) c)");
}

fn void test_assignment_and_ternary_group_to_the_right() @test {
    expect_expr("a = b += c", "(= a (+= b c))");
    expect_expr("a ? b : c ? d : e", "(? a b (? c d e))");
    expect_expr("t ? 1u : 0u", "(? t 1u 0u)");
}

fn void test_unary_and_postfix_operators() @test {
    expect_expr("-a.b[2]", "(- (index (. a b) 2))");
    expect_expr("*p++", "(* (post++ p))");
    expect_expr("&bins[i % N]", "(& (index bins (% i N)))");
    expect_expr("!f(x).y", "(! (. (call f x) y))");
}

fn void test_casts_and_compound_literals() @test {
    expect_expr("(float)(x >> 8) / 2.0f", "(/ (cast float (>> x 8)) 2.0f)");
    expect_expr("(Vec2f){ 1.5f, -0.25f }", "(cast Vec2f {1.5f, (- 0.25f)})");
    expect_expr("(x)", "x");
    expect_expr("(Foo::BAR)", "(:: Foo BAR)");
}

fn void test_types_in_expressions() @test {
    expect_expr("GpuPtr{float}::size", "(:: GpuPtr{float} size)");
    expect_expr("float[<3>]::typeid", "(:: float[<3>] typeid)");
    expect_expr("shared::Light::alignment", "(:: shared::Light alignment)");
    expect_expr("RayFlags.OPAQUE", "(. RayFlags OPAQUE)");
}

fn void test_call_arguments_and_paths() @test {
    expect_expr("math::clamp(a, b: 2, ...rest,)", "(call math::clamp a b: 2 ...rest)");
    expect_expr("$defined(x.y)", "($defined (. x y))");
}

fn void test_initializer_lists() @test {
    expect_expr("{ .a = 1, .b.c = 2, [3] = 4, 5 }", "{.a = 1, .b.c = 2, [3] = 4, 5}");
    expect_expr("{}", "{}");
}

fn void test_local_declarations_and_expression_statements() @test {
    expect_stmt("Foo x = y;", "(local Foo x = y)");
    expect_stmt("uint[<3>] v @noinit;", "(local uint[<3>] v @noinit)");
    expect_stmt("foo[1] = 2;", "(= (index foo 1) 2)");
    expect_stmt("shared::Light l;", "(local shared::Light l)");
    expect_stmt("const uint N = 4;", "(const uint N = 4)");
}

fn void test_control_flow_statements() @test {
    expect_stmt("if (a) { b(); } else if (c) { d(); }", "(if a { (call b) } else (if c { (call d) }))");
    // As in c3c, a comma ends the declaration: `j = 1` is an expression.
    expect_stmt(
        "for (uint i = 0, j = 1; i < n; i++, j++) {}",
        "(for ((local uint i = 0), (= j 1); (< i n); (post++ i), (post++ j)) { })");
    expect_stmt("for (;;) break;", "(for (; _; ) (break))");
    expect_stmt("while (x) continue;", "(while x (continue))");
    expect_stmt("do { x--; } while (x > 0);", "(do { (post-- x) } while (> x 0))");
    expect_stmt("return a + b;", "(return (+ a b))");
}

fn void test_foreach_switch_and_defer() @test {
    expect_stmt("foreach (i, &v : list) {}", "(foreach i, &v : list { })");
    expect_stmt(
        "switch (k) { case 1: a(); case 2..4: default: b(); }",
        "(switch k (case 1: (call a)) (case 2..4:) (default: (call b)))");
    expect_stmt("defer x = 0;", "(defer (= x 0))");
}

fn void test_shader_declarations() @test {
    expect_decl("uint[N] bins @Workgroup;", "global uint[N] bins @Workgroup");
    expect_decl("tlocal uint seed;", "tlocal global uint seed");
    expect_decl(
        "fn void compute(Push push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {}",
        "fn void compute(Push push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) { }");
    expect_decl("fn float half(float x) => x * 0.5f;", "fn float half(float x) => (* x 0.5f)");
}

fn void test_type_declarations() @test {
    expect_decl("struct GpuPtr <Pointee> { GpuAddress address; }", "struct GpuPtr <Pointee> { GpuAddress address }");
    expect_decl(
        "struct Shape @packed { inline Base; uint a, b; struct { float x; } union u { int i; } }",
        "struct Shape @packed { inline Base; uint a; uint b; struct { float x }; union u { int i } }");
    expect_decl("typedef Sampler @feat(C3SL) = uint;", "typedef Sampler @feat(C3SL) = uint");
    expect_decl("alias Mat4f = std::math::Matrix4f;", "alias Mat4f = std::math::Matrix4f");
    expect_decl("alias Callback = fn void(int*, void*);", "alias Callback = fn void(int*, void*)");
    expect_decl("bitstruct Bits : uint { uint index : 0..15; bool flag : 16; bool other; }",
        "bitstruct Bits : uint { uint index : 0..15; bool flag : 16; bool other }");
    expect_decl("constdef Flags : uint { A = 0x1, B = 0x2, }", "constdef Flags : uint { A = 0x1; B = 0x2 }");
    expect_decl("enum Kind : int { RED, GREEN }", "enum Kind : int { RED; GREEN }");
}

fn void test_attribute_and_method_declarations() @test {
    expect_decl("attrdef @LocalSize(x, y, z) = @tag(\"c3sl.local_size\", { x, y, z });",
        "attrdef @LocalSize(x, y, z) = @tag(\"c3sl.local_size\", {x, y, z})");
    expect_decl("fn Pointee* GpuPtr.ref(self, uint index) @operator(&[]) @feat(C3SL);",
        "fn Pointee* GpuPtr.ref(self, uint index) @operator(&[]) @feat(C3SL)");
    expect_decl("fn void Light.fade(&self, float amount) {}", "fn void Light.fade(&self, float amount) { }");
    expect_decl("fn Type square(Type t) <Type> => t * t;", "fn Type square <Type>(Type t) => (* t t)");
    expect_decl(
        "fn void barrier(BarrierMemory memory = WORKGROUP);",
        "fn void barrier(BarrierMemory memory = WORKGROUP)");
}

fn void test_unsupported_declarations_are_host_only() @test {
    expect_decl("fn int? read(String path) { return x!; }", "host-only FUNCTION read");
    expect_decl("macro bool subgroup_elect() @feat(C3SL) => true;", "host-only MACRO subgroup_elect");
    expect_decl("macro @pool(;@body) { @body(); }", "host-only MACRO @pool");
    expect_decl("extern fn void puts(char*);", "host-only FUNCTION puts");
    expect_decl("interface Printable { fn String print(); }", "host-only INTERFACE Printable");
    expect_decl("alias sin = math::sin;", "host-only ALIAS sin");
    expect_decl("faultdef NOT_THERE, BROKEN;", "faultdef { NOT_THERE; BROKEN }");
}

fn void test_bodies_are_skipped_when_not_wanted() @test {
    ParseResult result = parse_text("module test;\nfn void f() { this is not $valid c3sl }\nconst X = 1;", false);
    defer destroy_parse_result(&result);
    assert(result.diagnostics.error_count == 0);
    assert(result.tree.decls.len() == 2);
    Decl* function = result.tree.decl((DeclId)0);
    assert(function.flags.has_body && function.body == syntax::NO_STMT);
    assert(result.tree.text(function.body_first) == "{");
}

fn void test_module_sections_hold_their_imports_and_declarations() @test {
    String text = "module a;\nimport x, y::z;\nconst A = 1;\nmodule b @private;\nimport w;\nconst B = 2;\nconst C = 3;";
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert(result.diagnostics.error_count == 0);
    assert(result.tree.modules.len() == 2);
    ModuleSection second = result.tree.modules[1];
    assert(result.tree.modules[0].imports.count == 2 && result.tree.modules[0].decl_count == 1);
    assert(second.imports.count == 1 && second.decl_count == 2 && second.attributes.count == 1);
    assert(result.tree.decl((DeclId)second.first_decl).module_index == 1);
}

fn void test_error_reports_position_and_recovers() @test {
    String missing_semicolon = "module test;\nconst A = 1\nconst B = 2;";
    expect_parse_error(missing_semicolon, "expected ';' after the constant, found 'const'", { 3, 1 });
    ParseResult result = parse_text("module test;\nstruct S { uint a }\nconst B = 2;");
    defer destroy_parse_result(&result);
    assert(result.diagnostics.error_count == 1);
    assert(result.tree.decls.len() == 1);
    assert(result.tree.decl((DeclId)0).kind == CONST);
}

fn void test_unsupported_statements_are_errors() @test {
    expect_parse_error("module test;\nfn void f() {\n    $switch 1 $endswitch\n}", "compile-time statement", { 3, 5 });
    expect_parse_error("module test;\nfn void f() { static int x; }", "declare it in the module", { 2, 15 });
    expect_parse_error("module test;\nconst X = fn int() => 1;", "lambda", { 2, 11 });
    expect_parse_error("module test;\nfn void f() { var n = 3; }", "only inside a macro", { 2, 15 });
}

fn void test_error_at_end_of_file() @test {
    expect_parse_error("module test;\nconst X = (1", "expected ')', but the file ends", { 2, 13 });
}

fn void test_designators_without_value_and_with_index() @test {
    expect_expr("{ .read, .data[0] = 1, .a.b = 2 }", "{.read, .data[0] = 1, .a.b = 2}");
    expect_expr("{ [0..3] = 1 }", "{[0..3] = 1}");
}

fn void test_index_from_end_and_call_attributes() @test {
    expect_expr("a[^1]", "(index a (^ 1))");
    expect_expr("a[1..^2]", "(slice a 1 .. (^ 2))");
    expect_expr("f(x) @inline", "(call f x) @inline");
}

fn void test_assert_statement() @test {
    expect_stmt("assert(i < n, \"index %d\", i);", "(assert (< i n) \"index %d\" i)");
    expect_parse_error("module test;\nfn void f() { assert(); }", "needs a condition", { 2, 15 });
}

fn void test_more_host_only_forms() @test {
    expect_decl("excuse { A, B }", "faultdef { A; B }");
    expect_decl("excuse NOT_FOUND;", "faultdef { NOT_FOUND }");
    expect_decl("alias Blk = env::X86_64 ? long : int;", "host-only ALIAS Blk");
    expect_decl("typedef NullAlloc (Allocator) = uptr;", "typedef NullAlloc = uptr");
    String text = "module test;\nfn any? List.first(&self) => Other {any}.first(self);\nconst X = 1;";
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert(result.diagnostics.error_count == 0);
    assert(result.tree.decls.len() == 2);
}

fn void test_backing_type_does_not_take_the_body_as_generic_arguments() @test {
    expect_decl("constdef Ansi : inline String\n{\n    RESET = \"x\",\n}", "constdef Ansi : String { RESET = \"x\" }");
    expect_decl("bitstruct Bits : uint\n{\n    bool flag;\n}", "bitstruct Bits : uint { bool flag }");
}

fn void test_generic_forms() @test {
    expect_decl(
        "struct Queue (Printable) <Type, MAX> { Type[MAX] items; }",
        "struct Queue <Type, MAX> { Type[MAX] items }");
    expect_expr("lerp3{float}(a, b, t)", "(call lerp3{float} a b t)");
    expect_stmt("Foo{int} x;", "(local Foo{int} x)");
}

fn void test_global_with_path_type_and_several_local_names() @test {
    expect_decl("vk::Result last_result;", "global vk::Result last_result");
    expect_stmt("uint msb, lsb;", "(local uint msb, lsb)");
}

fn void test_nested_bitstruct_and_typed_reference_loop_variable() @test {
    expect_decl("struct Header { bitstruct flags : char { bool a : 0; } uint size; }",
        "struct Header { bitstruct flags : char { bool a : 0 }; uint size }");
    expect_stmt("foreach (Entry* &entry : table) {}", "(foreach &entry : table { })");
}

<* The cases and the results come from `c3c` 0.8.6. *>
fn void test_operator_mixes_that_c3_rejects() @test {
    String[*] rejected = {
        "a & b | c", "a << b << c", "a < b == c", "a == b != c", "a << b >> c",
        "a + b & c | d", "a & -b | c", "a * b << c << d", "a & b * c | d",
    };
    foreach (value : rejected) {
        String text = string::tformat("module test;\nconst X = %s;", value);
        ParseResult result = parse_text(text);
        defer destroy_parse_result(&result);
        assert(result.diagnostics.error_count == 1, "'%s' has %d errors, not 1", value, result.diagnostics.error_count);
        assert(result.diagnostics.items[0].message.contains("add parentheses"));
    }
    String[*] accepted = {
        "a & b & c", "a | b | c", "a & b == c", "a == b << 4", "(a & b) | c",
        "a & (b | c)", "a & b + c | d", "a < b && b < c",
    };
    foreach (value : accepted) expect_expr_valid(value);
}

fn void test_operator_mix_error_position() @test {
    expect_parse_error("module test;\nconst X = a & b | c;", "'&' and '|'", { 2, 17 });
}
