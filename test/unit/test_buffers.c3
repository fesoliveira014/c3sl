module c3slc_test;
import c3sl, c3slc, c3slc::check @public, c3slc::spirv @public;

const String BUFFERS = `
struct Frame { float time; uint count; }
struct Particle { float[<3>] position; float age; }
Frame      frame     @Binding(0, 0) @Uniform;
Particle[] particles @Binding(0, 1) @Storage;
uint       alive     @Binding(1, 0) @Storage;
`;

<* The number of decorations `decoration` in a SPIR-V module, on a variable or a type, or on a member. *>
fn usz count_decorations(uint[] words, uint decoration) {
    usz count = 0;
    usz index = 5;
    while (index < words.len) {
        uint length = words[index] >> 16;
        ushort op = (ushort)(words[index] & 0xffff);
        if (op == spirv::OP_DECORATE && words[index + 2] == decoration) count++;
        if (op == spirv::OP_MEMBER_DECORATE && words[index + 3] == decoration) count++;
        index += length;
    }
    return count;
}

fn bool has_capability(uint[] words, uint capability) {
    usz index = 5;
    while (index < words.len) {
        uint length = words[index] >> 16;
        if ((ushort)(words[index] & 0xffff) == spirv::OP_CAPABILITY && words[index + 1] == capability) return true;
        index += length;
    }
    return false;
}

fn void test_buffer_bindings_need_no_device_address() @test {
    uint[] words = spirv_text(BUFFERS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    if (id.x >= particles.len) return;
    particles[id.x].age += frame.time;
    atomic::fetch_add(&alive, 1u);
}`);
    assert(find_instruction(words, spirv::OP_MEMORY_MODEL)[0] == spirv::ADDRESSING_MODEL_LOGICAL);
    assert(!has_capability(words, spirv::CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES));
    assert(!has_capability(words, spirv::CAPABILITY_INT64));
    assert(count_instructions(words, spirv::OP_ARRAY_LENGTH) == 1);
    assert(count_decorations(words, spirv::DECORATION_BLOCK) == 3);
    assert(count_decorations(words, spirv::DECORATION_DESCRIPTOR_SET) == 3);
    assert(count_decorations(words, spirv::DECORATION_NON_WRITABLE) == 0);
}

fn void test_a_gpu_pointer_needs_the_device_address() @test {
    uint[] words = spirv_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    root.count = id.x;
}`);
    assert(find_instruction(words, spirv::OP_MEMORY_MODEL)[0] == spirv::ADDRESSING_MODEL_PHYSICAL_STORAGE_BUFFER64);
    assert(has_capability(words, spirv::CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES));
}

fn void test_a_storage_buffer_that_is_only_read_is_non_writable() @test {
    uint[] words = spirv_text(BUFFERS +++ `
fn float[<4>] fragment() @Fragment {
    return { particles[0].age, (float)alive, frame.time, 1.0f };
}`, "fragment");
    assert(count_decorations(words, spirv::DECORATION_NON_WRITABLE) == 2);
}

const String IMAGES = `
Image2d{float}    picture @Binding(0, 0);
Image2d{uint}     counts  @Binding(0, 1);
Image2d{float}[4] layers  @Binding(0, 2);
`;

fn void test_a_storage_image_that_is_only_read_is_non_writable() @test {
    uint[] words = spirv_text(IMAGES +++ `
fn float[<4>] fragment() @Fragment {
    return picture.load({ 1, 2 }) + layers[1].load({ 0, 0 }) + (float)counts.load({ 0, 0 }).x;
}`, "fragment");
    assert(count_decorations(words, spirv::DECORATION_NON_WRITABLE) == 3);
}

fn void test_a_storage_image_that_is_changed_is_writable() @test {
    uint[] words = spirv_text(IMAGES +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    counts.atomic_add({ 0, 0 }, 1u);
    uint[<4>] c = counts.load({ 1, 1 });
    layers[id.x % 4].store({ 0, 0 }, { 1.0f, 1.0f, 1.0f, 1.0f });
}`);
    assert(count_decorations(words, spirv::DECORATION_NON_WRITABLE) == 0);
    c3sl::EntryReflection reflection = reflect_shader(IMAGES +++ `
fn float[<4>] vertex() @Vertex {
    picture.store({ 1, 2 }, { 1.0f, 0.0f, 0.0f, 1.0f });
    return layers[2].load({ 0, 0 });
}`);
    assert(reflection.features.vertex_pipeline_stores_and_atomics);
}

fn void test_reflection_of_buffer_bindings() @test {
    c3sl::EntryReflection reflection = reflect_shader(BUFFERS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    particles[id.x].age = frame.time + (float)alive;
}`);
    assert(reflection.bindings.len == 3, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 1, descriptor_type: 6));
    assert(binding_is(reflection.bindings[1], set: 0, binding: 1, count: 1, descriptor_type: 7));
    assert(binding_is(reflection.bindings[2], set: 1, binding: 0, count: 1, descriptor_type: 7));
    assert(!reflection.features.buffer_device_address);
    assert(!reflection.features.shader_int64);
    assert(!reflection.features.uniform_buffer_standard_layout);
    assert(!reflection.needs_scalar_block_layout);
}

fn void test_reflection_of_dynamic_buffers() @test {
    c3sl::EntryReflection reflection = reflect_shader(`
struct Frame { float time; uint count; }
Frame  frame  @Binding(0, 0) @Uniform @Dynamic;
uint[] counts @Binding(0, 1) @Storage @Dynamic;
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    if (id.x < counts.len) counts[id.x] = frame.count;
}`);
    assert(reflection.bindings.len == 2, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 1, descriptor_type: 8));
    assert(binding_is(reflection.bindings[1], set: 0, binding: 1, count: 1, descriptor_type: 9));
}

fn void test_a_store_in_a_vertex_shader_needs_its_feature() @test {
    c3sl::EntryReflection reflection = reflect_shader(BUFFERS +++ `
fn float[<4>] vertex(uint index @VertexIndex) @Vertex {
    particles[index].age = 0.0f;
    return { 0.0f, 0.0f, 0.0f, 1.0f };
}`);
    assert(reflection.features.vertex_pipeline_stores_and_atomics);
    assert(!reflection.features.fragment_stores_and_atomics);
}

fn void test_a_store_in_a_fragment_shader_needs_its_feature() @test {
    c3sl::EntryReflection reflection = reflect_shader(BUFFERS +++ `
fn float[<4>] fragment() @Fragment {
    atomic::fetch_add(&alive, 1u);
    return { 0.0f, 0.0f, 0.0f, 1.0f };
}`);
    assert(reflection.features.fragment_stores_and_atomics);
}

fn void test_a_uniform_buffer_reports_its_layout_rules() @test {
    c3sl::EntryReflection standard = reflect_shader(`
struct Weights { float[4] w; }
Weights weights @Binding(0, 0) @Uniform;
uint[] sink @Binding(0, 1) @Storage;
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    sink[id.x] = (uint)weights.w[id.x % 4];
}`);
    assert(standard.features.uniform_buffer_standard_layout);
    assert(!standard.needs_scalar_block_layout);
    c3sl::EntryReflection scalar = reflect_shader(`
struct Packed { float a; float[<4>] v; }
Packed packed @Binding(0, 0) @Uniform;
uint[] sink @Binding(0, 1) @Storage;
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    sink[id.x] = (uint)packed.v.x;
}`);
    assert(scalar.needs_scalar_block_layout);
    assert(!scalar.features.uniform_buffer_standard_layout);
}

<* A shader text with the declarations `decls` and a compute entry point with the body `body`. *>
fn String compute_text(String decls, String body) {
    return string::tformat(
        "%s\nfn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) { %s }", decls, body);
}

fn void test_buffer_errors() @test {
    expect_check_error(compute_text(BUFFERS, "frame.count = 1;"), "the uniform buffer 'frame' is read-only", "frame.count =");
    expect_check_error(
        compute_text(BUFFERS, "atomic::fetch_add(&frame.count, 1u);"), "its parts have no address", "frame.count,");
    expect_check_error(
        compute_text("float[] w @Binding(0, 0) @Uniform;", "float x = w[0];"),
        "a uniform buffer cannot hold an array without a length", "w @");
    expect_check_error(compute_text("uint n @Storage;", "n = 1;"), "needs '@Binding(set, binding)'", "n @");
    expect_check_error(
        compute_text("uint n @Binding(0, 0) @Storage = 3;", "n = 1;"), "cannot have an initializer", "3;");
    expect_check_error(
        compute_text("bool b @Binding(0, 0) @Storage;", "b = true;"), "cannot be in GPU memory", "b @");
    expect_check_error(
        compute_text(BUFFERS, "foreach (p : particles) { frame.time; }"), "can only be indexed", "particles) {");
    expect_check_error(compute_text(BUFFERS, "uint n = particles.size;"), "has only '.len'", "size;");
    expect_check_error(
        compute_text("tlocal uint n @Dynamic;", "n = 1;"), "'@Dynamic' needs '@Uniform' or '@Storage'", "n @");
}

const String BUFFER_ARRAYS = `
struct Frame { float time; uint count; }
struct Particle { float[<3>] position; float age; }
Frame[2]     frames  @Binding(0, 0) @Uniform @BufferArray;
Particle[][] batches @Binding(0, 1) @Storage @BufferArray;
uint[4]      alive   @Binding(1, 0) @Storage @BufferArray @Dynamic;
`;

const String INDEXED_BUFFERS = `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    if (id.x >= batches[id.y].len) return;
    batches[id.y][id.x].age += frames[id.y % 2].time;
    atomic::fetch_add(&alive[id.y % 4], 1u);
}`;

fn void test_an_array_of_buffers_has_one_descriptor_for_each_buffer() @test {
    uint[] words = spirv_text(BUFFER_ARRAYS +++ INDEXED_BUFFERS);
    assert(count_instructions(words, spirv::OP_TYPE_ARRAY) == 2);
    assert(count_decorations(words, spirv::DECORATION_BLOCK) == 3);
    assert(count_decorations(words, spirv::DECORATION_NON_UNIFORM) == 5);
    assert(has_capability(words, spirv::CAPABILITY_RUNTIME_DESCRIPTOR_ARRAY));
    assert(has_capability(words, spirv::CAPABILITY_UNIFORM_BUFFER_ARRAY_DYNAMIC_INDEXING));
    assert(has_capability(words, spirv::CAPABILITY_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING));
    assert(!has_capability(words, spirv::CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES));
    c3sl::EntryReflection reflection = reflect_shader(BUFFER_ARRAYS +++ INDEXED_BUFFERS);
    assert(reflection.bindings.len == 3, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 2, descriptor_type: 6));
    assert(binding_is(reflection.bindings[1], set: 0, binding: 1, count: 0, descriptor_type: 7));
    assert(binding_is(reflection.bindings[2], set: 1, binding: 0, count: 4, descriptor_type: 9));
    assert(reflection.features.runtime_descriptor_array);
    assert(reflection.features.shader_uniform_buffer_array_dynamic_indexing);
    assert(reflection.features.shader_uniform_buffer_array_non_uniform_indexing);
    assert(reflection.features.shader_storage_buffer_array_dynamic_indexing);
    assert(reflection.features.shader_storage_buffer_array_non_uniform_indexing);
}

const String CONSTANT_INDEXES = `
fn float[<4>] fragment() @Fragment {
    Frame frame = frames[1];
    return { frame.time, (float)alive[3], batches[0][2].age, (float)frames.len };
}`;

fn void test_a_constant_buffer_index_needs_no_indexing_feature() @test {
    uint[] words = spirv_text(BUFFER_ARRAYS +++ CONSTANT_INDEXES, "fragment");
    assert(count_decorations(words, spirv::DECORATION_NON_UNIFORM) == 0);
    assert(count_decorations(words, spirv::DECORATION_NON_WRITABLE) == 2);
    c3sl::EntryReflection reflection = reflect_shader(BUFFER_ARRAYS +++ CONSTANT_INDEXES);
    assert(!reflection.features.shader_uniform_buffer_array_dynamic_indexing);
    assert(!reflection.features.shader_storage_buffer_array_non_uniform_indexing);
    assert(reflection.features.runtime_descriptor_array);
}

fn void test_an_image_index_that_is_not_constant_needs_dynamic_indexing() @test {
    c3sl::EntryReflection reflection = reflect_shader(IMAGES +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    layers[id.x % 4].store({ 0, 0 }, { 1.0f, 1.0f, 1.0f, 1.0f });
}`);
    assert(reflection.features.shader_storage_image_array_dynamic_indexing);
    assert(reflection.features.shader_storage_image_array_non_uniform_indexing);
    assert(!reflection.features.shader_sampled_image_array_dynamic_indexing);
}

fn void test_buffer_array_errors() @test {
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "Frame[2] copy = frames;"), "an array of buffers can only be indexed", "frames;");
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "float t = frames.time;"), "an array of buffers has only '.len'", "time; }");
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "uint n = (uint)batches.len;"), "has no '.len'", "len;");
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "foreach (f : frames) { f.time; }"), "can only be indexed", "frames) {");
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "frames[0].count = 1;"), "the uniform buffer 'frames' is read-only", "frames[0]");
    expect_check_error(
        compute_text(BUFFER_ARRAYS, "uint n = alive[4];"), "out of range", "4]; }");
    expect_check_error(
        compute_text("Frame frame @Binding(0, 0) @Uniform @BufferArray;", "frame;"),
        "'@BufferArray' needs an array type", "frame @");
    expect_check_error(
        compute_text("float[][2] w @Binding(0, 0) @Uniform @BufferArray;", "float x = w[0][0];"),
        "a uniform buffer cannot hold an array without a length", "w @");
    expect_check_error(
        compute_text("tlocal uint[2] n @BufferArray;", "n[0] = 1;"), "'@BufferArray' needs '@Uniform' or '@Storage'",
        "n @");
}

fn void test_uniform_marker_drops_non_uniform_indexing() @test {
    uint[] words = spirv_text(`
struct Frame { float scale; }
struct Push { uint frame; int layer; }
Frame[2] frames @Binding(0, 0) @Uniform @BufferArray;
Texture2d{float}[4] albedo @Binding(0, 1);
Sampler linear @Binding(0, 2);
fn float[<4>] fragment(Push push @Push) @Fragment {
    float[<4>] color = albedo[c3sl::uniform(push.layer)].sample(linear, { 0.5f, 0.5f });
    uint frame = c3sl::uniform(push.frame);
    return color * frames[frame % 2].scale;
}`, "fragment");
    assert(has_capability(words, spirv::CAPABILITY_UNIFORM_BUFFER_ARRAY_DYNAMIC_INDEXING));
    assert(has_capability(words, spirv::CAPABILITY_SAMPLED_IMAGE_ARRAY_DYNAMIC_INDEXING));
    assert(!has_capability(words, spirv::CAPABILITY_SHADER_NON_UNIFORM));
    assert(!has_capability(words, spirv::CAPABILITY_UNIFORM_BUFFER_ARRAY_NON_UNIFORM_INDEXING));
    assert(count_decorations(words, spirv::DECORATION_NON_UNIFORM) == 0);
}

fn void test_uniform_marker_needs_one_store() @test {
    uint[] words = spirv_text(`
struct Frame { float scale; }
struct Push { uint frame; }
Frame[2] frames @Binding(0, 0) @Uniform @BufferArray;
fn float[<4>] fragment(Push push @Push, float[<4>] position @Position) @Fragment {
    uint frame = c3sl::uniform(push.frame);
    if (position.x > 4.0f) frame = (uint)position.y;
    return { frames[frame % 2].scale, 0.0f, 0.0f, 1.0f };
}`, "fragment");
    assert(has_capability(words, spirv::CAPABILITY_SHADER_NON_UNIFORM));
    assert(count_decorations(words, spirv::DECORATION_NON_UNIFORM) == 1);
}

fn void test_uniform_marker_errors() @test {
    expect_check_error(
        compute_text("", "float x = c3sl::uniform(1.0f);"), "'uniform' takes an integer", "uniform(1.0f)");
}

const String TEXEL_BUFFERS = `
TextureBuffer{float}    weights  @Binding(0, 0);
ImageBuffer{uint}       counters @Binding(0, 1) @Format("r32ui");
TextureBuffer{float}[4] palettes @Binding(0, 2);
ImageBuffer{int}[2]     scratch  @Binding(0, 3);
`;

const String TEXEL_BUFFER_METHODS = TEXEL_BUFFERS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    int index = (int)id.x;
    float[<4>] weight = weights.fetch(index) + palettes[1].fetch(weights.size() - 1);
    counters.atomic_add(index, (uint)weight.x);
    scratch[0].store(index, scratch[1].load(index));
}`;

fn void test_texel_buffers_have_the_buffer_dim_and_descriptor_types() @test {
    uint[] words = spirv_text(TEXEL_BUFFER_METHODS);
    assert(has_capability(words, spirv::CAPABILITY_SAMPLED_BUFFER));
    assert(has_capability(words, spirv::CAPABILITY_IMAGE_BUFFER));
    assert(count_decorations(words, spirv::DECORATION_NON_UNIFORM) == 0);
    c3sl::EntryReflection reflection = reflect_shader(TEXEL_BUFFER_METHODS);
    c3sl::TexelKind[4] classes = { FLOAT, UINT, FLOAT, SINT };
    bool[4] seen;
    foreach (usage : reflection.resources) {
        assert(usage.dimension == TEXEL_BUFFER && usage.texel_kind == classes[usage.binding]);
        assert(usage.format == (usage.binding == 1 ? "r32ui" : ""));
        seen[usage.binding] = true;
    }
    foreach (found : seen) assert(found);
    assert(reflection.bindings.len == 4, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 1, descriptor_type: 4));
    assert(binding_is(reflection.bindings[1], set: 0, binding: 1, count: 1, descriptor_type: 5));
    assert(binding_is(reflection.bindings[2], set: 0, binding: 2, count: 4, descriptor_type: 4));
    assert(binding_is(reflection.bindings[3], set: 0, binding: 3, count: 2, descriptor_type: 5));
    assert(!reflection.features.shader_uniform_texel_buffer_array_dynamic_indexing);
}

fn void test_a_texel_buffer_index_that_is_not_constant_needs_its_own_features() @test {
    c3sl::EntryReflection reflection = reflect_shader(TEXEL_BUFFERS +++ `
fn void compute(uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    float[<4>] color = palettes[c3sl::uniform(id.y) % 4].fetch(0);
    scratch[id.x % 2].store(0, { (int)color.x, 0, 0, 0 });
}`);
    assert(reflection.features.shader_uniform_texel_buffer_array_dynamic_indexing);
    assert(!reflection.features.shader_uniform_texel_buffer_array_non_uniform_indexing);
    assert(reflection.features.shader_storage_texel_buffer_array_dynamic_indexing);
    assert(reflection.features.shader_storage_texel_buffer_array_non_uniform_indexing);
    assert(!reflection.features.shader_sampled_image_array_dynamic_indexing);
    assert(!reflection.features.shader_storage_image_array_dynamic_indexing);
}

const String INPUT_ATTACHMENTS = `
InputAttachment{float}   albedo @Binding(0, 0) @AttachmentIndex(0);
InputAttachmentMs{float} depth  @Binding(0, 1) @AttachmentIndex(1);
InputAttachment{uint}[2] ids    @Binding(0, 2) @AttachmentIndex(2);

fn float[<4>] fragment(uint sample_index @SampleIndex, uint[<2>] layer @Location(0) @Flat) @Fragment {
    uint id = ids[layer.x % 2].load().x;
    return albedo.load() * depth.load((int)sample_index).x + (float)id;
}`;

fn void test_input_attachments_read_at_the_fragment_with_their_index() @test {
    uint[] words = spirv_text(INPUT_ATTACHMENTS, "fragment");
    assert(has_capability(words, spirv::CAPABILITY_INPUT_ATTACHMENT));
    assert(count_decorations(words, spirv::DECORATION_INPUT_ATTACHMENT_INDEX) == 3);
    c3sl::EntryReflection reflection = reflect_shader(INPUT_ATTACHMENTS);
    c3sl::TexelKind[3] classes = { FLOAT, FLOAT, UINT };
    bool[3] seen;
    foreach (usage : reflection.resources) {
        assert(usage.dimension == SUBPASS && usage.texel_kind == classes[usage.binding]);
        seen[usage.binding] = true;
    }
    foreach (found : seen) assert(found);
    assert(reflection.bindings.len == 3, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 1, descriptor_type: 10));
    assert(binding_is(reflection.bindings[2], set: 0, binding: 2, count: 2, descriptor_type: 10));
    assert(reflection.features.shader_input_attachment_array_dynamic_indexing);
    assert(reflection.features.shader_input_attachment_array_non_uniform_indexing);
    assert(!reflection.features.shader_storage_image_array_dynamic_indexing);
}

fn void test_input_attachment_errors() @test {
    expect_check_error(
        "InputAttachment{float} albedo @Binding(0, 0);", "needs '@AttachmentIndex(index)'", "albedo @");
    expect_check_error(
        compute_text("Image2d{float} picture @Binding(0, 0) @AttachmentIndex(0);", ""),
        "'@AttachmentIndex' is for an input attachment", "@AttachmentIndex(0)");
    expect_check_error(
        compute_text("uint value @AttachmentIndex(0);", ""),
        "'@AttachmentIndex' is for an input attachment",
        "value @");
    expect_check_error(
        "InputAttachment{float} albedo @Binding(0, 0) @AttachmentIndex(-1);", "an integer of 0 or more",
        "@AttachmentIndex(-1)");
    expect_check_error(`
InputAttachment{float} albedo @Binding(0, 0) @AttachmentIndex(0);
fn float[<4>] vertex() @Vertex @Position { return albedo.load(); }`,
        "reaches 'InputAttachment.load', which only a fragment shader can use", "vertex()");
}
