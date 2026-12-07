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

const String SAMPLED = `
Texture2d{float}   albedo @Binding(0, 0);
Texture2dMs{float} ms     @Binding(0, 1);
Sampler            linear @Binding(0, 2);
`;

fn void test_texture_methods_write_their_instructions() @test {
    uint[] words = spirv_text(SAMPLED +++ `
fn float[<4>] fragment(float[<2>] uv @Location(0)) @Fragment {
    float[<4>] a = albedo.gather(linear, uv, 1) + albedo.gather_offset(linear, uv, 0, { 1, -1 });
    float[<4>] b = albedo.gather_compare(linear, uv, 0.5f);
    float[<4>] c = albedo.sample_grad(linear, uv, { 0.1f, 0.0f }, { 0.0f, 0.1f });
    float[<4>] d = albedo.sample_bias(linear, uv, 1.0f) + albedo.sample_offset(linear, uv, { 2, 0 });
    float[<4>] e = albedo.sample_lod_offset(linear, uv, 1.0f, { 0, 2 });
    return a + b + c + d + e + (float)(albedo.levels() + ms.samples());
}`, "fragment");
    assert(count_instructions(words, spirv::OP_IMAGE_GATHER) == 2);
    assert(count_instructions(words, spirv::OP_IMAGE_DREF_GATHER) == 1);
    assert(count_instructions(words, spirv::OP_IMAGE_SAMPLE_EXPLICIT_LOD) == 2);
    assert(count_instructions(words, spirv::OP_IMAGE_SAMPLE_IMPLICIT_LOD) == 2);
    assert(count_instructions(words, spirv::OP_IMAGE_QUERY_LEVELS) == 1);
    assert(count_instructions(words, spirv::OP_IMAGE_QUERY_SAMPLES) == 1);
    assert(has_capability(words, spirv::CAPABILITY_IMAGE_GATHER_EXTENDED));
    assert(has_capability(words, spirv::CAPABILITY_IMAGE_QUERY));
}

fn void test_texture_method_operands_that_must_be_constants() @test {
    expect_check_error(
        compute_text(SAMPLED, "float[<4>] a = albedo.gather(linear, { 0.5f, 0.5f }, (int)id.x);"),
        "the component of 'gather' is a constant from 0 to 3", "(int)id.x");
    expect_check_error(
        compute_text(SAMPLED, "float[<4>] a = albedo.gather(linear, { 0.5f, 0.5f }, 4);"),
        "a constant from 0 to 3", "4);");
    expect_check_error(
        compute_text(
            SAMPLED,
            "int[<2>] o = { 1, 0 }; float[<4>] a = albedo.sample_lod_offset(linear, { 0.5f, 0.5f }, 0.0f, o);"),
        "the offset of 'sample_lod_offset' is a constant", "o);");
}

fn void test_implicit_level_methods_are_for_the_fragment_stage() @test {
    expect_check_error(
        compute_text(SAMPLED, "float[<2>] a = albedo.query_lod(linear, { 0.5f, 0.5f });"), "query_lod", "compute");
    expect_check_error(
        compute_text(SAMPLED, "float[<4>] a = albedo.sample_bias(linear, { 0.5f, 0.5f }, 1.0f);"), "sample_bias",
        "compute");
    expect_check_error(
        compute_text(SAMPLED, "float[<4>] a = albedo.sample_offset(linear, { 0.5f, 0.5f }, { 1, 0 });"),
        "sample_offset", "compute");
}

const String FORMATS = `
Image2d{float} color  @Binding(0, 0) @Format("rgba8");
Image2d{uint}  counts @Binding(0, 1) @Format("r32ui");
`;

fn void test_an_image_with_a_format_needs_no_format_capability() @test {
    uint[] words = spirv_text(FORMATS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    int[<2>] coord = { (int)id.x, (int)id.y };
    color.store(coord, color.load(coord));
    counts.atomic_add(coord, counts.load(coord).x);
}`);
    assert(!has_capability(words, spirv::CAPABILITY_STORAGE_IMAGE_READ_WITHOUT_FORMAT));
    assert(!has_capability(words, spirv::CAPABILITY_STORAGE_IMAGE_WRITE_WITHOUT_FORMAT));
    assert(!has_capability(words, spirv::CAPABILITY_STORAGE_IMAGE_EXTENDED_FORMATS));
    assert(count_decorations(words, spirv::DECORATION_ALIASED) == 0);
    uint[][] types = image_types(words);
    assert(types.len == 2, "%d", types.len);
    assert(types[0][6] == 4 && types[1][6] == 33);
}

fn void test_image_format_errors() @test {
    expect_check_error(
        compute_text("Texture2d{float} t @Binding(0, 0) @Format(\"rgba8\");", ""), "'@Format' is for a storage image",
        "@Format");
    expect_check_error(
        compute_text("Image2d{float} i @Binding(0, 0) @Format(\"rgba9\");", ""),
        "'rgba9' is not a storage image format", "@Format");
    expect_check_error(
        compute_text("Image2d{float} i @Binding(0, 0) @Format(\"r32ui\");", ""), "has texels of 'uint', not of 'float'",
        "@Format");
    expect_check_error(
        compute_text("Image2d{float} i @Binding(0, 0) @Format(\"rgba8\");", "i.atomic_add({ 0, 0 }, 1.0f);"),
        "needs an image of the format 'r32f', 'r32i', or 'r32ui'", "atomic_add({ 0, 0 }");
    expect_check_error(
        compute_text("uint n @Binding(0, 0) @Storage @Format(\"r32ui\");", "n = 1;"), "a buffer holds the C3 layout",
        "n @");
    expect_check_error(
        compute_text("tlocal uint n @Format(\"r32ui\");", "n = 1;"), "'@Format' is for a storage image with", "n @");
}
