module c3slc_test;
import c3sl, c3slc, c3slc::check @public, c3slc::spirv @public;

fn void test_layer_and_view_built_ins_list_their_features() @test {
    c3sl::EntryReflection vertex = reflect_shader(`
struct Out { float[<4>] position @Position; uint layer @Layer; uint viewport @ViewportIndex; }
fn Out vertex(uint first @BaseVertex, uint base @BaseInstance, uint view @ViewIndex) @Vertex {
    return { .position = { (float)first, (float)base, 0.0f, 1.0f }, .layer = view, .viewport = 0 };
}`);
    assert(vertex.features.shader_output_layer);
    assert(vertex.features.shader_output_viewport_index);
    assert(vertex.features.shader_draw_parameters);
    assert(vertex.features.multiview);
    assert(!vertex.features.geometry_shader);
    c3sl::EntryReflection fragment = reflect_shader(`
struct In { uint layer @Layer; uint viewport @ViewportIndex; bool helper @HelperInvocation; float[<2>] point @PointCoord; }
fn float[<4>] fragment(In input) @Fragment {
    if (input.helper) return { 0.0f, 0.0f, 0.0f, 0.0f };
    return { input.point.x, input.point.y, (float)input.layer, (float)input.viewport };
}`);
    assert(fragment.features.geometry_shader);
    assert(fragment.features.multi_viewport);
    assert(!fragment.features.shader_output_layer);
}

fn void test_built_in_stage_and_type_errors() @test {
    expect_check_error(
        "fn float[<4>] vertex(uint layer @Layer) @Vertex { return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "a vertex entry point cannot read the built-in value 'layer'", "layer @");
    expect_check_error(
        "fn float[<4>] fragment(uint first @BaseVertex) @Fragment { return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "a fragment entry point cannot read the built-in value 'base_vertex'", "first @");
    expect_check_error(
        "fn float[<4>] fragment(float point @PointCoord) @Fragment { return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "has the type 'float[<2>]'", "point @");
    expect_check_error(`
struct Corner { float[<4>] position @Position; uint layer @Layer; }
fn void mesh(Corner[] corners @MeshVertices, uint[<3>][] triangles @MeshTriangles) @Mesh @LocalSize(1, 1, 1)
    @MeshLimits(3, 1) {
    c3sl::set_mesh_outputs(0, 0);
}`, "'layer' is not a built-in value of a mesh vertex", "layer @");
}

fn void test_demote_and_early_fragment_tests() @test {
    uint[] words = spirv_text(`
fn float[<4>] fragment(float alpha @Location(0)) @Fragment @EarlyFragmentTests {
    if (alpha < 0.5f) c3sl::demote();
    return { alpha, 0.0f, 0.0f, c3sl::is_helper_invocation() ? 0.0f : 1.0f };
}`, "fragment");
    assert(count_instructions(words, spirv::OP_DEMOTE_TO_HELPER_INVOCATION) == 1);
    assert(count_instructions(words, spirv::OP_IS_HELPER_INVOCATION_EXT) == 1);
    assert(count_instructions(words, spirv::OP_TERMINATE_INVOCATION) == 0);
    assert(has_capability(words, spirv::CAPABILITY_DEMOTE_TO_HELPER_INVOCATION));
    usz index = 5;
    bool early = false;
    while (index < words.len) {
        uint count = words[index] >> 16;
        bool is_mode = (ushort)(words[index] & 0xffff) == spirv::OP_EXECUTION_MODE;
        if (is_mode && words[index + 2] == spirv::EXECUTION_MODE_EARLY_FRAGMENT_TESTS) early = true;
        index += count;
    }
    assert(early);
}

fn void test_fragment_control_errors() @test {
    expect_check_error(
        compute_text("", "c3sl::demote();"), "demote", "compute");
    expect_check_error(
        "fn float[<4>] vertex() @Vertex @EarlyFragmentTests { return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "'@EarlyFragmentTests' is only for fragment entry points", "@EarlyFragmentTests");
}

fn void test_barycentric_built_ins() @test {
    c3sl::EntryReflection fragment = reflect_shader(`
fn float[<4>] fragment(float[<3>] weights @BaryCoord, float[<3>] linear @BaryCoordNoPersp) @Fragment {
    return { weights.x, weights.y, linear.z, 1.0f };
}`);
    assert(fragment.features.fragment_shader_barycentric);
    expect_check_error(
        "fn float[<4>] fragment(float[<2>] weights @BaryCoord) @Fragment { return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "has the type 'float[<3>]'", "weights @");
    expect_check_error(
        "fn float[<4>] vertex(float[<3>] weights @BaryCoordNoPersp) @Vertex @Position "
        +++ "{ return { 0.0f, 0.0f, 0.0f, 1.0f }; }",
        "a vertex entry point cannot read the built-in value 'bary_coord_no_persp'", "weights @");
}
