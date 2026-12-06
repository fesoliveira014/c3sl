module c3slc_test;
import std::collections::list;
import c3sl, c3slc, c3slc::check @public, c3slc::spirv @public;

const String LAYERS = `
Texture2dArray{float}   cascades @Binding(0, 0);
TextureCubeArray{float} probes   @Binding(0, 1);
Image2dArray{uint}      tiles    @Binding(0, 2);
Sampler                 linear   @Binding(0, 3);
`;

<* The operands of each `OpTypeImage` of a SPIR-V module, after the result id: the sampled type, `Dim`,
   `Depth`, `Arrayed`, `MS`, `Sampled`, and the format. *>
fn uint[][] image_types(uint[] words) {
    List{uint[]} types;
    types.tinit();
    usz index = 5;
    while (index < words.len) {
        uint count = words[index] >> 16;
        if ((ushort)(words[index] & 0xffff) == spirv::OP_TYPE_IMAGE) types.push(words[index + 2:count - 2]);
        index += count;
    }
    return types.array_view();
}

fn void test_layered_textures_and_images_are_arrayed() @test {
    uint[] words = spirv_text(LAYERS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    int[<3>] coord = { (int)id.x, (int)id.y, (int)id.z };
    tiles.store(coord, tiles.load(coord));
    float[<4>] a = cascades.sample_lod(linear, { 0.5f, 0.5f, 2.0f }, 0.0f);
    float[<4>] b = probes.sample_lod(linear, { 0.0f, 1.0f, 0.0f, 3.0f }, 0.0f);
    int[<3>] size = cascades.size(0) + probes.size(0) + tiles.size();
}`);
    uint[][] types = image_types(words);
    assert(types.len == 3, "%d", types.len);
    foreach (type : types) assert(type[3] == 1, "an image type is not Arrayed");
    assert(types[0][1] == spirv::DIM_2D && types[0][5] == 2);
    assert(has_capability(words, spirv::CAPABILITY_SAMPLED_CUBE_ARRAY));
    c3sl::EntryReflection reflection = reflect_shader(LAYERS +++ `
fn float[<4>] fragment(float[<3>] direction @Location(0)) @Fragment {
    return probes.sample(linear, { direction.x, direction.y, direction.z, 1.0f });
}`);
    assert(reflection.features.image_cube_array);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 1, count: 1, descriptor_type: 2));
    c3sl::EntryReflection flat = reflect_shader(LAYERS +++ `
fn float[<4>] fragment(float[<2>] uv @Location(0)) @Fragment {
    return cascades.sample(linear, { uv.x, uv.y, 1.0f });
}`);
    assert(!flat.features.image_cube_array);
}

fn void test_layered_coordinates_have_the_layer() @test {
    expect_check_error(
        compute_text(LAYERS, "float[<4>] a = cascades.sample_lod(linear, { 0.5f, 0.5f }, 0.0f);"),
        "", "{ 0.5f, 0.5f }");
    expect_check_error(compute_text(LAYERS, "tiles.store({ 1, 2 }, { 1, 1, 1, 1 });"), "", "{ 1, 2 }");
}
