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
