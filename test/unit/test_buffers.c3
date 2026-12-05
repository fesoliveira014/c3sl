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
