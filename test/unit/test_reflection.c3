module c3slc_test;
import std::io, std::io::file;
import c3sl, c3slc, c3slc::check @public;

const String SHARED_RECORD = "module case_shared;\nimport c3sl;\nstruct Record { uint a; float b; }\n"
    +++ "struct RecordPush { GpuPtr{Record} records; }\n";

const String RECORD_SHADER = "module case_shader;\nimport c3sl, case_shared;\n"
    +++ "struct Local { uint z; }\n"
    +++ "fn void compute(RecordPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(8, 4, 1) {\n"
    +++ "    push.records[id.x].a = %s;\n}\n";

<* Check and lower the shared file `shared` and the shader file `shader` from memory, and return the reflection
   data of its first entry point, in the temporary allocator. *>
fn c3sl::EntryReflection reflect_texts(String shared, String shader) {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    compilation.files.push(c3slc::add_source(&compilation.sources, "case.c3sl", shader));
    compilation.files.push(c3slc::add_source(&compilation.sources, "shared.c3i", shared));
    String[1] dirs = { "lib/c3sl.c3l" };
    c3slc::find_imports(&compilation, dirs[..])!!;
    c3slc::parse_modules(&compilation)!!;
    (void)c3slc::check_modules(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage != NONE) return c3slc::entry_reflection(&compilation, (uint)index, tmem);
    }
    unreachable("the text has no entry point");
}

fn bool binding_is(c3sl::ReflectedBinding value, uint set, uint binding, uint count, uint descriptor_type) {
    return value.set == set && value.binding == binding && value.count == count
        && value.descriptor_type == descriptor_type;
}

fn void test_reflection_of_a_compute_entry_point() @test {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, `
Texture2d{float}[] textures @Binding(0, 0);
Sampler[4] samplers @Binding(0, 2);
uint[16] bins @Workgroup;
float[<4>] unused_total @Workgroup;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 2, 1) {
    DoublerRoot root = push.root.load();
    atomic::fetch_add(&bins[id.x % 16], 1u);
    float[<4>] color = textures[0].sample_lod(samplers[1], { 0.5f, 0.5f }, 0.0f);
    if (color.x > 0.0f) root.count = bins[0];
}`));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    c3sl::EntryReflection reflection;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage != NONE) reflection = c3slc::entry_reflection(&compilation, (uint)index, tmem);
    }
    assert(reflection.stage == 0x20);
    assert(reflection.local_size == { 64, 2, 1 });
    assert(reflection.push_size == 8);
    assert(reflection.workgroup_memory_size == 64, "%d", reflection.workgroup_memory_size);
    assert(!reflection.needs_scalar_block_layout);
    assert(reflection.bindings.len == 2, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 0, binding: 0, count: 0, descriptor_type: 2));
    assert(binding_is(reflection.bindings[1], set: 0, binding: 2, count: 4, descriptor_type: 0));
}

<* The reflection data of the first entry point of `body`, a shader text after CHECK_PREFIX. *>
fn c3sl::EntryReflection reflect_shader(String body) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, body));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage != NONE) return c3slc::entry_reflection(&compilation, (uint)index, tmem);
    }
    unreachable("the text has no entry point");
}

fn void test_reflection_lists_the_device_features() @test {
    c3sl::EntryReflection reflection = reflect_shader(`
ulong[4] totals @Workgroup;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    atomic::fetch_add(&totals[id.x % 4], 1UL);
    double scale = 2.0;
    root.count = (uint)(scale * (double)id.x);
}`);
    c3sl::DeviceFeatures features = reflection.features;
    assert(features.shader_int64 && features.shader_float64 && features.shader_shared_int64_atomics);
    assert(!features.shader_buffer_int64_atomics && !features.shader_int16 && !features.ray_query);
}

fn void test_reflection_of_float_and_texel_atomics() @test {
    c3sl::EntryReflection reflection = reflect_shader(`
Image2d{float} sums @Binding(1, 3);
float peak @Workgroup;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    float value = root.input[id.x];
    atomic::fetch_add(&root.output[0], value);
    atomic::fetch_max(&peak, value);
    sums.atomic_exchange({ (int)id.x, 0 }, value);
}`);
    assert(reflection.bindings.len == 1, "%d", reflection.bindings.len);
    assert(binding_is(reflection.bindings[0], set: 1, binding: 3, count: 1, descriptor_type: 3));
    c3sl::DeviceFeatures features = reflection.features;
    assert(features.shader_buffer_float32_atomic_add && !features.shader_buffer_float32_atomics);
    assert(features.shader_shared_float32_atomic_min_max && !features.shader_shared_float32_atomic_add);
    assert(features.shader_image_float32_atomics && !features.shader_image_float32_atomic_add);
}

fn void test_push_size_ends_at_the_last_member() @test {
    c3sl::EntryReflection flat = reflect_shader(`
struct CountPush {
    GpuPtr{DoublerRoot} root;
    uint                count;
}
fn void compute(CountPush push @Push) @Compute @LocalSize(1, 1, 1) {
    if (push.count > 0) push.root.store({});
}`);
    assert(flat.push_size == 12, "%d", flat.push_size);
    c3sl::EntryReflection nested = reflect_shader(`
struct Payload {
    uint  texture;
    uint  sampler;
    float pulse;
}
struct HeaderPush {
    GpuPtr{DoublerRoot} vertex_root;
    GpuPtr{DoublerRoot} fragment_root;
    Payload             payload;
}
fn float[<4>] fragment(HeaderPush push @Push) @Fragment {
    return { push.payload.pulse, 0.0f, 0.0f, 1.0f };
}`);
    assert(nested.push_size == 28, "%d", nested.push_size);
}

fn void test_push_pointers_have_the_alignment_of_their_type() @test {
    c3sl::EntryReflection none = reflect_shader(`
struct CountPush {
    uint count;
}
fn void compute(CountPush push @Push) @Compute @LocalSize(1, 1, 1) {}`);
    assert(none.push_pointers.len == 0, "%d", none.push_pointers.len);
    c3sl::EntryReflection header = reflect_shader(`
struct HeaderPush {
    GpuPtr{DoublerRoot} vertex_root;
    GpuPtr{DoublerRoot} fragment_root;
    uint                pulse;
}
fn float[<4>] fragment(HeaderPush push @Push) @Fragment {
    return { (float)push.pulse, 0.0f, 0.0f, 1.0f };
}`);
    assert(header.push_pointers.len == 2, "%d", header.push_pointers.len);
    assert(header.push_pointers[0].offset == 0 && header.push_pointers[0].alignment == 8);
    assert(header.push_pointers[1].offset == 8 && header.push_pointers[1].alignment == 8);
    c3sl::EntryReflection mixed = reflect_shader(`
struct Inner {
    uint                tag;
    GpuConstPtr{float}  values;
}
struct MixedPush {
    GpuPtr{float}[2] lists;
    Inner            inner;
}
fn void compute(MixedPush push @Push) @Compute @LocalSize(1, 1, 1) {
    push.lists[1].store(push.inner.values.load());
}`);
    assert(mixed.push_pointers.len == 3, "%d", mixed.push_pointers.len);
    uint[3] offsets = { 0, 8, 24 };
    foreach (index, pointer : mixed.push_pointers) {
        assert(pointer.offset == offsets[index], "%d: %d", index, pointer.offset);
        assert(pointer.alignment == float::alignment, "%d: %d", index, pointer.alignment);
    }
}

fn void test_binding_lists_the_device_features_by_name() @test {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    root.count = id.x;
}`));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    String text = c3slc::binding_text(&compilation, "case_shader");
    assert(
        text.contains("    .features                  = { .shader_int64 = true, .buffer_device_address = true },\n"),
        "%s", text);
}

fn void test_binding_has_the_reflection_constant() @test {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    root.count = id.x;
}`));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    String text = c3slc::binding_text(&compilation, "case_shader");
    assert(text.contains("import c3sl, shader_test::doubler;\n"), "%s", text);
    assert(text.contains("const c3sl::EntryReflection COMPUTE_REFLECTION = {\n"), "%s", text);
    assert(text.contains("    .stage                     = 0x20,\n"), "%s", text);
    assert(text.contains("    .local_size                = { 64, 1, 1 },\n"), "%s", text);
    assert(text.contains("    .push_size                 = 8,\n"), "%s", text);
    assert(text.contains("    .push_pointers             = {\n        { .offset = 0, .alignment = 8 },\n"), "%s", text);
    assert(!text.contains(".bindings"), "%s", text);
}

fn void test_layout_hash_follows_the_shared_structs() @test {
    ulong first = reflect_texts(SHARED_RECORD, string::tformat(RECORD_SHADER, "id.x")).layout_hash;
    ulong body = reflect_texts(SHARED_RECORD, string::tformat(RECORD_SHADER, "id.y + 7")).layout_hash;
    assert(first == body, "a change of a function body changed the layout hash");
    String local = string::tformat(RECORD_SHADER, "id.x").replace(tmem, "uint z;", "ulong z; uint w;");
    assert(first == reflect_texts(SHARED_RECORD, local).layout_hash, "a struct of the shader file changed the hash");
    String retyped = SHARED_RECORD.replace(tmem, "float b;", "int b;");
    assert(first != reflect_texts(retyped, string::tformat(RECORD_SHADER, "id.x")).layout_hash);
    String moved = SHARED_RECORD.replace(tmem, "uint a; float b;", "float b; uint a;");
    assert(first != reflect_texts(moved, string::tformat(RECORD_SHADER, "id.x")).layout_hash);
}

fn void test_compile_shaders_in_memory() @test {
    DString messages;
    messages.tinit();
    String[1] inputs = { "test/shaders/doubler.c3sl" };
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    CompileOptions options = { .inputs = inputs[..], .search_dirs = dirs[..] };
    CompiledShaders shaders = c3slc::compile_shaders(mem, &options, &messages)!!;
    defer c3slc::destroy_compiled_shaders(&shaders);
    assert(messages.len() == 0, "%s", messages.str_view());
    assert(shaders.entries.len() == 1);
    CompiledEntry* entry = shaders.entry("compute");
    assert(entry != null);
    assert(entry.module_name == "shader_test::doubler_pass", "%s", entry.module_name);
    assert(entry.spirv.len % 4 == 0 && entry.spirv.len > 20);
    uint magic;
    mem::copy(&magic, entry.spirv.ptr, 4);
    assert(magic == 0x07230203);
    assert(entry.reflection.stage == 0x20 && entry.reflection.push_size == 8);
    assert(shaders.entry("vertex") == null);
}

fn void test_compile_shaders_reports_errors() @test {
    String[1] dirs = { "lib/c3sl.c3l" };
    DString messages;
    messages.tinit();
    String[1] missing = { "test/shaders/no_such_shader.c3sl" };
    CompileOptions options = { .inputs = missing[..], .search_dirs = dirs[..] };
    if (catch excuse = c3slc::compile_shaders(mem, &options, &messages)) {
        assert(excuse == c3slc::SOURCE_NOT_FOUND);
        assert(messages.str_view().contains("c3slc: no file 'test/shaders/no_such_shader.c3sl'"), "%s", messages);
    } else {
        unreachable("a missing file compiled");
    }
    messages.clear();
    String[1] bad = { "test/data/reflection_error.c3sl" };
    options.inputs = bad[..];
    if (catch excuse = c3slc::compile_shaders(mem, &options, &messages)) {
        assert(excuse == c3slc::SOURCE_ERRORS);
        assert(messages.str_view().contains("reflection_error.c3sl:3:"), "%s", messages);
    } else {
        unreachable("a file with an error compiled");
    }
}

fn void test_compiled_shaders_free_their_memory() @test {
    TrackingAllocator tracker;
    tracker.init(mem);
    defer tracker.free();
    DString messages;
    messages.tinit();
    String[1] inputs = { "test/shaders/textures.c3sl" };
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    CompileOptions options = { .inputs = inputs[..], .search_dirs = dirs[..], .debug_lines = true };
    CompiledShaders shaders = c3slc::compile_shaders(&tracker, &options, &messages)!!;
    assert(shaders.entries.len() == 2);
    c3slc::destroy_compiled_shaders(&shaders);
    assert(tracker.allocated() == 0, "%d bytes stay allocated", tracker.allocated());
}
