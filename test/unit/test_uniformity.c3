module c3slc_test;
import c3slc;

<* The diagnostics of `CHECK_PREFIX` + `text` after the lowering, one `line:column SEVERITY` on each line. The
   lines count from the first line of `text`. *>
fn String barrier_messages(String text) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    compilation.checker.diagnostics = &compilation.diagnostics;
    compilation.checker.sources = &compilation.sources;
    c3slc::lower_modules(&compilation)!!;
    DString out;
    out.tinit();
    foreach (&item : compilation.diagnostics.items) {
        SourcePosition position = c3slc::position_of(&compilation.sources, item.span.source, item.span.offset);
        out.appendf("%d:%d %s\n", position.line - 2, position.column, item.severity);
    }
    return out.str_view();
}

fn void test_barrier_under_a_varying_condition() @test {
    String text = barrier_messages(
        "fn void compute(uint index @LocalInvocationIndex) @Compute @LocalSize(64, 1, 1) {\n"
        "    if (index < 32) c3sl::workgroup_barrier();\n"
        "}\n");
    assert(text == "2:21 WARNING\n2:5 NOTE\n", "%s", text);
    text = barrier_messages(
        "fn void compute(uint index @LocalInvocationIndex) @Compute @LocalSize(64, 1, 1) {\n"
        "    if (index == 3) return;\n"
        "    c3sl::workgroup_barrier();\n"
        "}\n");
    assert(text == "3:5 WARNING\n2:5 NOTE\n", "%s", text);
    text = barrier_messages(
        "fn void compute(uint index @LocalInvocationIndex) @Compute @LocalSize(64, 1, 1) {\n"
        "    for (uint i = 0; i < index; i++) c3sl::workgroup_barrier();\n"
        "}\n");
    assert(text == "2:38 WARNING\n2:22 NOTE\n", "%s", text);
}

fn void test_barrier_through_values_and_calls() @test {
    String text = barrier_messages(
        "uint ticket @Workgroup;\n"
        "fn void sync_if(uint value) {\n"
        "    if (value < 32) c3sl::workgroup_barrier();\n"
        "}\n"
        "fn void sync() {\n"
        "    c3sl::workgroup_barrier();\n"
        "}\n"
        "fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {\n"
        "    uint limit = 4;\n"
        "    if (id.x > 7) limit = 2;\n"
        "    for (uint i = 0; i < limit; i++) sync();\n"
        "    sync_if(atomic::fetch_add(&ticket, 1u));\n"
        "}\n");
    assert(text == "3:21 WARNING\n3:5 NOTE\n11:38 WARNING\n11:22 NOTE\n", "%s", text);
}

fn void test_barrier_reached_by_every_invocation() @test {
    String text = barrier_messages(
        "uint[64] values @Workgroup;\n"
        "fn void compute(uint index @LocalInvocationIndex, uint[<3>] group @WorkGroupId)"
        " @Compute @LocalSize(64, 1, 1) {\n"
        "    values[index] = index;\n"
        "    c3sl::workgroup_barrier();\n"
        "    for (uint stride = 32; stride > 0; stride >>= 1) {\n"
        "        if (index < stride) values[index] += values[index + stride];\n"
        "        c3sl::workgroup_barrier();\n"
        "    }\n"
        "    if (group.x == 0 && values[0] > 5) c3sl::workgroup_barrier();\n"
        "    if (index < 32) c3sl::subgroup_barrier();\n"
        "    if (index != 0) return;\n"
        "    values[0] = 1;\n"
        "}\n");
    assert(text == "", "%s", text);
}

fn void test_barrier_after_a_varying_labelled_exit() @test {
    String text = barrier_messages(
        "fn void compute(uint index @LocalInvocationIndex) @Compute @LocalSize(64, 1, 1) {\n"
        "    for OUTER: (uint i = 0; i < 4; i++) {\n"
        "        for (uint k = 0; k < 4; k++) {\n"
        "            if (index == k) continue OUTER;\n"
        "        }\n"
        "        c3sl::workgroup_barrier();\n"
        "    }\n"
        "}\n");
    assert(text.len > 0 && text.starts_with("6:9 WARNING"), "%s", text);
    text = barrier_messages(
        "fn void compute(uint index @LocalInvocationIndex) @Compute @LocalSize(64, 1, 1) {\n"
        "    for OUTER: (uint i = 0; i < 4; i++) {\n"
        "        for (uint k = 0; k < 4; k++) {\n"
        "            if (i == k) continue OUTER;\n"
        "        }\n"
        "        c3sl::workgroup_barrier();\n"
        "    }\n"
        "}\n");
    assert(text == "", "%s", text);
}
