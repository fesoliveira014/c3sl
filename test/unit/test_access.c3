module c3slc_test;
import std::collections::list, c3sl, c3slc, c3slc::check @public;

<* The access modes of the member `member` of the struct `name` of the test module. *>
fn c3sl::AccessFlags member_access(Compilation* compilation, String name, String member) {
    TypeTable* types = &compilation.checker.types;
    foreach (info : types.members_of(type_named(compilation, "case_shader", name))) {
        if (info.name == member) return info.access;
    }
    unreachable("'%s' has no member '%s'", name, member);
}

fn void test_access_attributes_mark_struct_members() @test {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, `
bitstruct Index : uint { uint value : 0..31; }
enum Mode : uint { NEAR, FAR }
struct Inputs {
    Index source @Sampled;
    uint target @StorageReadWrite;
    uint[4] cascades @StorageRead @Atomic;
    Mode mode @StorageWrite;
    GpuPtr{uint} counters @Atomic @IndirectAccess;
    uint sampler;
    float scatter;
}`));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    assert(member_access(&compilation, "Inputs", "source") == (AccessFlags) { .sampled = true });
    assert(member_access(&compilation, "Inputs", "target") == (AccessFlags) { .read = true, .write = true });
    assert(member_access(&compilation, "Inputs", "cascades") == (AccessFlags) { .read = true, .atomic = true });
    assert(member_access(&compilation, "Inputs", "mode") == (AccessFlags) { .write = true });
    assert(member_access(&compilation, "Inputs", "counters") == (AccessFlags) { .atomic = true, .indirect = true });
    assert((uint)member_access(&compilation, "Inputs", "sampler") == 0);
    assert((uint)member_access(&compilation, "Inputs", "scatter") == 0);
}

fn void test_access_attribute_needs_an_index_or_a_pointer() @test {
    expect_check_error(`
struct Inputs {
    uint source @Sampled;
    float scatter @StorageRead;
}`, "an access attribute needs a member that holds a resource index or a GPU pointer", "@StorageRead");
    expect_check_error(`
struct Inner { uint index; }
struct Inputs { Inner inner @Sampled; }`, "an access attribute needs a member", "@Sampled");
}

<* Check and lower `CHECK_PREFIX` + `text`, and return the descriptions of the accesses of its entry point, in
   the temporary allocator. *>
fn String[] entry_accesses(String text) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    compilation.checker.diagnostics = &compilation.diagnostics;
    compilation.checker.sources = &compilation.sources;
    c3slc::lower_modules(&compilation)!!;
    List{String} found;
    found.tinit();
    foreach (&function : compilation.program.functions) {
        if (function.stage == NONE) continue;
        foreach (use : function.accesses) found.push(ir::describe_access(&compilation.program, use).tcopy());
    }
    return found.array_view();
}

fn void expect_accesses(String text, String[] expected) {
    String[] found = entry_accesses(text);
    DString all;
    all.tinit();
    foreach (line : found) all.appendf("\n  %s", line);
    assert(found.len == expected.len, "%d accesses, not %d:%s", found.len, expected.len, all.str_view());
    foreach (index, line : expected) {
        assert(found[index] == line, "access %d is '%s', not '%s':%s", index, found[index], line, all.str_view());
    }
}

const String ACCESS_HEAP = `
Texture2d{float}[] texture_heap @Binding(0, 0);
Image2d{float}[] storage_heap @Binding(0, 1);
Sampler[] sampler_heap @Binding(0, 2);
bitstruct TextureIndex : uint { uint value : 0..31; }
bitstruct SamplerIndex : uint { uint value : 0..31; }
fn uint slot(uint index) => index - 1;
fn float[<4>] sample_2d(TextureIndex texture, SamplerIndex sampler, float[<2>] uv) {
    return texture_heap[slot(texture.value)].sample_lod(sampler_heap[slot(sampler.value)], uv, 0.0f);
}
fn float[<4>] load_storage(TextureIndex texture, int[<2>] coord) => storage_heap[slot(texture.value)].load(coord);
fn void store_storage(TextureIndex texture, int[<2>] coord, float[<4>] value) {
    storage_heap[slot(texture.value)].store(coord, value);
}
`;

fn void test_access_follows_fields_through_helpers() @test {
    expect_accesses(ACCESS_HEAP +++ `
struct BloomInputs { TextureIndex source; TextureIndex target; SamplerIndex sampler; float scatter; }
struct BloomPush { GpuPtr{BloomInputs} root; }
fn void blend(BloomPush push @Push) @Compute @LocalSize(8, 8, 1) {
    BloomInputs inputs = push.root.load();
    float[<4>] coarse = sample_2d(inputs.source, inputs.sampler, { 0.5f, 0.5f });
    float[<4>] fine = load_storage(inputs.target, { 0, 0 });
    store_storage(inputs.target, { 0, 0 }, fine + (coarse - fine) * inputs.scatter);
}`, {
        "MEMORY read push.root->BloomInputs",
        "RESOURCE texture_heap sampled push.root->BloomInputs.source",
        "RESOURCE sampler_heap sampled push.root->BloomInputs.sampler",
        "RESOURCE storage_heap read push.root->BloomInputs.target",
        "RESOURCE storage_heap write push.root->BloomInputs.target",
    });
}

fn void test_access_follows_pointer_chains() @test {
    expect_accesses(ACCESS_HEAP +++ `
struct Material { TextureIndex albedo; SamplerIndex sampler; }
struct Instance { GpuPtr{Material} materials; uint material; }
struct Scene { GpuPtr{Instance} instances; TextureIndex[4] cascades; }
struct ScenePush { GpuPtr{Scene} scene; uint id; }
fn void draw(ScenePush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Scene scene = push.scene.load();
    Instance instance = scene.instances[push.id];
    Material material = instance.materials[instance.material];
    float[<4>] a = sample_2d(material.albedo, material.sampler, { 0.5f, 0.5f });
    if (id.x < 4) a += sample_2d(scene.cascades[id.x], material.sampler, { 0.5f, 0.5f });
    store_storage(scene.cascades[2], { 0, 0 }, a);
}`, {
        "MEMORY read push.scene->Scene",
        "MEMORY read push.scene->Scene.instances[]->Instance",
        "MEMORY read push.scene->Scene.instances[]->Instance.materials[]->Material",
        "RESOURCE texture_heap sampled push.scene->Scene.instances[]->Instance.materials[]->Material.albedo",
        "RESOURCE sampler_heap sampled push.scene->Scene.instances[]->Instance.materials[]->Material.sampler",
        "RESOURCE texture_heap sampled push.scene->Scene.cascades[] conditional",
        "RESOURCE storage_heap write push.scene->Scene.cascades[2]",
    });
}

fn void test_access_of_a_linked_list_ends() @test {
    expect_accesses(ACCESS_HEAP +++ `
struct Node { GpuPtr{Node} next; TextureIndex texture; }
struct ListPush { GpuPtr{Node} head; }
fn void walk(ListPush push @Push) @Compute @LocalSize(1, 1, 1) {
    GpuPtr{Node} node = push.head;
    float[<4>] total;
    while (node.address != (GpuAddress)0) {
        total += load_storage(node.load().texture, { 0, 0 });
        node = node.load().next;
    }
}`, {
        "MEMORY read push.head->Node.texture conditional",
        "MEMORY read push.head...->Node.texture conditional",
        "RESOURCE storage_heap read push.head->Node.texture combined conditional",
        "RESOURCE storage_heap read push.head...->Node.texture combined conditional",
        "MEMORY read push.head->Node.next conditional",
        "MEMORY read push.head...->Node.next conditional",
    });
}

fn void test_access_of_a_varying_index_is_unknown() @test {
    expect_accesses(`
Texture2d{float}[] textures @Binding(0, 0);
Sampler sampler @Binding(0, 2);
fn float[<4>] fragment(uint material @Location(0) @Flat) @Fragment {
    return textures[material].sample(sampler, { 0.5f, 0.5f });
}`, {
        "RESOURCE textures sampled ?",
        "RESOURCE sampler sampled",
    });
}

fn void test_access_of_mixed_indexes_buffers_and_atomics() @test {
    expect_accesses(`
Texture2d{float}[] textures @Binding(0, 0);
Image2d{uint}[] images @Binding(0, 1) @Format("r32ui");
Sampler[] samplers @Binding(0, 2);
struct Frame { uint sky; uint[2] pair; }
Frame frame @Binding(1, 0) @Uniform;
uint[] counters @Binding(1, 1) @Storage;
struct Inputs { uint a; uint b; uint c; GpuPtr{uint} out; }
struct InputsPush { GpuPtr{Inputs} inputs; }
fn void pick(Inputs inputs, bool far, uint* chosen) {
    if (far) {
        *chosen = inputs.a;
    } else {
        *chosen = inputs.b;
    }
}
fn void bump(uint* counter) {
    atomic::fetch_add(counter, 1u);
}
fn void compute(InputsPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Inputs inputs = push.inputs.load();
    uint chosen;
    pick(inputs, id.x > 4, &chosen);
    float[<4>] x = textures[chosen].sample_lod(samplers[inputs.c], { 0.5f, 0.5f }, 0.0f);
    float[<4>] y = textures[inputs.a + id.x].sample_lod(samplers[0], { 0.5f, 0.5f }, 0.0f);
    float[<4>] z = textures[frame.sky].sample_lod(samplers[frame.pair[1]], { 0.5f, 0.5f }, 0.0f);
    images[inputs.c].atomic_add({ 0, 0 }, 1u);
    int[<2>] size = textures[inputs.b].size(0);
    bump(&inputs.out[id.x]);
    if (id.x == 0) counters[0] = (uint)size.x;
}`, {
        "MEMORY read push.inputs->Inputs",
        "RESOURCE textures sampled constant combined",
        "RESOURCE textures sampled push.inputs->Inputs.a combined",
        "RESOURCE textures sampled push.inputs->Inputs.b combined",
        "RESOURCE samplers sampled push.inputs->Inputs.c",
        "RESOURCE textures sampled ? combined",
        "RESOURCE samplers sampled",
        "BUFFER frame read",
        "RESOURCE textures sampled frame.sky",
        "RESOURCE samplers sampled frame.pair[1]",
        "RESOURCE images atomic push.inputs->Inputs.c",
        "RESOURCE textures query push.inputs->Inputs.b",
        "MEMORY atomic push.inputs->Inputs.out[]->uint",
        "BUFFER counters write conditional",
    });
}

const String BLOOM_SHADER = "module bloom_case;\nimport c3sl;\n" +++ ACCESS_HEAP +++ `
struct BloomInputs { TextureIndex source; TextureIndex target; SamplerIndex sampler; float scatter; }
struct BloomPush { GpuPtr{BloomInputs} root; }
fn void blend(BloomPush push @Push) @Compute @LocalSize(8, 8, 1) {
    BloomInputs inputs = push.root.load();
    float[<4>] coarse = sample_2d(inputs.source, inputs.sampler, { 0.5f, 0.5f });
    float[<4>] fine = load_storage(inputs.target, { 0, 0 });
    store_storage(inputs.target, { 0, 0 }, fine + (coarse - fine) * inputs.scatter);
}`;

<* True when `usage` has the place and the kind `expected`, as `GPU_POINTER root|sampler SAMPLER`. *>
fn bool usage_is(ResourceUsage usage, String expected) {
    return string::tformat("%s %s|%s %s", usage.origin, usage.pointer_path, usage.member_path, usage.kind) == expected;
}

fn bool usages_equal(ResourceUsage[] a, ResourceUsage[] b) {
    if (a.len != b.len) return false;
    foreach (index, usage : a) {
        ResourceUsage other = b[index];
        if (!c3slc::same_usage(&usage, &other) || usage.access != other.access) return false;
        if (usage.resolution != other.resolution || usage.offset != other.offset) return false;
        if (usage.reach != other.reach) return false;
        if (usage.array_count != other.array_count || usage.push_offset != other.push_offset) return false;
    }
    return true;
}

fn void test_reflection_lists_the_resource_usages() @test {
    TrackingAllocator tracker;
    tracker.init(mem);
    defer tracker.free();
    @pool() {
        DString messages;
        messages.tinit();
        String[1] dirs = { "lib/c3sl.c3l" };
        SourceText[1] texts = { { .path = "memory/bloom_case.c3sl", .text = BLOOM_SHADER } };
        CompileOptions options = { .texts = texts[..], .search_dirs = dirs[..] };
        CompiledShaders optimized = c3slc::compile_shaders(&tracker, &options, &messages)!!;
        options.no_optimize = true;
        CompiledShaders plain = c3slc::compile_shaders(&tracker, &options, &messages)!!;
        assert(messages.len() == 0, "%s", messages);
        ResourceUsage[] usages = optimized.entry("blend").reflection.resources;
        assert(usages_equal(usages, plain.entry("blend").reflection.resources), "-O0 gives other usages");
        assert(usages.len == 4, "%d usages", usages.len);
        foreach (usage : usages) assert((usage.dimension == NONE) == (usage.texel_kind == NONE));
        assert(usage_is(usages[0], "PUSH_CONSTANT |root BUFFER"));
        assert(usages[0].struct_name == "bloom_case::BloomPush" && usages[0].access == (AccessFlags) { .read = true });
        assert(usage_is(usages[1], "GPU_POINTER root|sampler SAMPLER"));
        assert(usages[1].struct_name == "bloom_case::BloomInputs" && usages[1].offset == 8);
        assert(usages[1].binding == 2 && usages[1].access == (AccessFlags) { .sampled = true });
        assert(usage_is(usages[2], "GPU_POINTER root|source TEXTURE"));
        assert(usages[2].access == (AccessFlags) { .sampled = true } && usages[2].dimension == IMAGE_2D);
        assert(usages[2].resolution == EXACT && usages[2].array_count == 1);
        assert(usage_is(usages[3], "GPU_POINTER root|target STORAGE_IMAGE"));
        assert(usages[3].access == (AccessFlags) { .read = true, .write = true } && usages[3].offset == 4);
        assert(usages[3].set == 0 && usages[3].binding == 1);
        c3slc::destroy_compiled_shaders(&optimized);
        c3slc::destroy_compiled_shaders(&plain);
    };
    assert(tracker.allocated() == 0, "%d bytes stay allocated", tracker.allocated());
}

fn void test_reflection_places_and_classifies_each_kind_of_member() @test {
    ResourceUsage[] usages = reflect_texts("module case_shared;\n", "module case_shader;\nimport std::atomic, c3sl;\n"
        +++ `
Texture2d{float}[8] textures @Binding(0, 0);
Image2d{uint}[] images @Binding(0, 1) @Format("r32ui");
Sampler samplers @Binding(0, 2);
TextureCube{float} sky @Binding(0, 3);
struct Frame { uint[4] cascades; GpuPtr{uint} counter; }
Frame frame @Binding(1, 0) @Uniform;
struct Material { uint albedo; }
struct Instance { GpuPtr{Material} materials; uint material; }
struct ScenePush { GpuPtr{Instance} instances; uint id; uint image; }
fn void compute(ScenePush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Instance instance = push.instances[push.id];
    float[<4>] a = textures[instance.materials[instance.material].albedo].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);
    a += textures[frame.cascades[id.x & 3]].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);
    a += textures[id.x].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);
    if (id.y > 0) a += sky.sample_lod(samplers, { 0.5f, 0.5f, 0.5f }, 0.0f);
    images[push.image].atomic_add({ 0, 0 }, 1u);
    if (id.y > 1) images[push.image].atomic_add({ 0, 0 }, 2u);
    atomic::fetch_add(&frame.counter[1], 1u);
}`).resources;
    DString all;
    all.tinit();
    foreach (usage : usages) {
        String reach = string::tformat(
            "%s%s%s", usage.reach.conditional ? " conditional" : "", usage.reach.bounded ? " bounded" : "",
            usage.reach.indirect ? " indirect" : "");
        all.appendf("\n  %s %d.%d %s|%s|%s @%d %s %d.%d %s%s n=%d", usage.origin, usage.origin_set,
            usage.origin_binding, usage.pointer_path, usage.struct_name, usage.member_path, usage.offset, usage.kind,
            usage.set, usage.binding, usage.resolution, reach, usage.array_count);
    }
    String[] expected = {
        "DESCRIPTOR 0.0 || @0 TEXTURE 0.0 UNRESOLVED n=8",
        "DESCRIPTOR 0.2 || @0 SAMPLER 0.2 EXACT n=1",
        "DESCRIPTOR 0.3 || @0 TEXTURE 0.3 EXACT conditional n=1",
        "DESCRIPTOR 1.0 || @0 BUFFER 1.0 EXACT n=1",
        "DESCRIPTOR 1.0 |case_shader::Frame|cascades[] @0 TEXTURE 0.0 EXACT bounded n=4",
        "DESCRIPTOR 1.0 |case_shader::Frame|counter @16 BUFFER 0.0 EXACT n=1",
        "PUSH_CONSTANT 0.0 |case_shader::ScenePush|image @12 STORAGE_IMAGE 0.1 EXACT n=1",
        "PUSH_CONSTANT 0.0 |case_shader::ScenePush|instances @0 BUFFER 0.0 EXACT n=1",
        "GPU_POINTER 0.0 instances[]|case_shader::Instance|materials @0 BUFFER 0.0 EXACT indirect n=1",
        "GPU_POINTER 0.0 instances[]->materials[]|case_shader::Material|albedo @0 TEXTURE 0.0 EXACT indirect n=1",
    };
    String[] lines = all.str_view()[3..].tsplit("\n  ");
    assert(lines.len == expected.len, "%d usages, not %d:%s", lines.len, expected.len, all.str_view());
    foreach (index, line : expected) {
        assert(lines[index] == line, "usage %d is '%s', not '%s':%s", index, lines[index], line, all.str_view());
    }
    bool[10] tracked = { true, false, false, false, true, false, false, false, true, true };
    foreach (index, usage : usages) {
        assert(usage.requires_conservative_tracking() == tracked[index], "usage %d: %s", index, lines[index]);
        assert(usage.is_resolved() == (index != 0), "usage %d: %s", index, lines[index]);
    }
    assert(usages[5].reads() && usages[5].writes(), "an atomic operation on memory reads and writes");
    assert(usages[6].reads() && usages[6].writes(), "an atomic operation on an image reads and writes");
    assert(usages[1].reads() && !usages[1].writes(), "a sampler is read");
}

const String BLOOM_BODY = `
struct BloomInputs { TextureIndex source %s; TextureIndex target %s; SamplerIndex sampler %s; float scatter; }
struct BloomPush { GpuPtr{BloomInputs} root %s; }
fn void blend(BloomPush push @Push) @Compute @LocalSize(8, 8, 1) {
    BloomInputs inputs = push.root.load();
    float[<4>] coarse = sample_2d(inputs.source, inputs.sampler, { 0.5f, 0.5f });
    float[<4>] fine = load_storage(inputs.target, { 0, 0 });
    store_storage(inputs.target, { 0, 0 }, fine + (coarse - fine) * inputs.scatter);
}`;

<* Check and lower `CHECK_PREFIX` + `text`, and return its diagnostics as `<severity> <line>:<column> <message>`,
   with the line in `text`, in the temporary allocator. *>
fn String[] access_diagnostics(String text, bool strict = false) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    compilation.checker.diagnostics = &compilation.diagnostics;
    compilation.checker.sources = &compilation.sources;
    compilation.strict_access = strict;
    (void)c3slc::lower_modules(&compilation);
    List{String} found;
    found.tinit();
    foreach (diagnostic : compilation.diagnostics.items) {
        SourcePosition at = c3slc::position_of(&compilation.sources, diagnostic.span.source, diagnostic.span.offset);
        String severity = diagnostic.severity == ERROR ? "error" : diagnostic.severity == NOTE ? "note" : "warning";
        found.push(string::tformat("%s %d:%d %s", severity, at.line - 2, at.column, diagnostic.message));
    }
    return found.array_view();
}

fn void expect_access_diagnostics(String text, String[] expected, bool strict = false) {
    String[] found = access_diagnostics(text, strict);
    DString all;
    all.tinit();
    foreach (line : found) all.appendf("\n  %s", line);
    assert(found.len == expected.len, "%d diagnostics, not %d:%s", found.len, expected.len, all.str_view());
    foreach (index, line : expected) {
        assert(found[index] == line, "diagnostic %d is '%s', not '%s':%s", index, found[index], line, all.str_view());
    }
}

<* The bloom case with the attributes of `source`, `target`, `sampler`, and `root`, in this order. *>
fn String bloom_text(String[4] attributes, String heap = ACCESS_HEAP) {
    String body = string::tformat(BLOOM_BODY, attributes[0], attributes[1], attributes[2], attributes[3]);
    return string::tformat("%s%s", heap, body);
}

fn void test_access_check_accepts_the_declared_modes() @test {
    expect_access_diagnostics(bloom_text({ "@Sampled", "@StorageReadWrite", "@Sampled", "@StorageRead" }), {});
    expect_access_diagnostics(bloom_text({ "@IndirectAccess", "", "", "" }), {});
}

fn void test_access_check_reports_a_mode_that_is_not_declared() @test {
    expect_access_diagnostics(bloom_text({ "@Sampled", "@StorageWrite", "@Sampled", "" }), {
        "error 21:5 read from a write-only resource",
        "note 16:65 'BloomInputs.target' is declared @StorageWrite",
        "note 21:5 this operation requires storage read access",
    });
    expect_access_diagnostics(bloom_text({ "@Sampled", "@StorageRead", "@Sampled", "" }), {
        "error 22:5 write to a read-only resource",
        "note 16:65 'BloomInputs.target' is declared @StorageRead",
        "note 22:5 this operation requires storage write access",
    });
    expect_access_diagnostics(bloom_text({ "@StorageRead", "@Sampled @Atomic", "@Sampled", "" }), {
        "error 20:5 sample a resource that is not declared @Sampled",
        "note 16:35 'BloomInputs.source' is declared @StorageRead",
        "note 20:5 this operation requires sampled access",
        "error 21:5 read from a resource that is not declared for storage reads",
        "note 16:69 'BloomInputs.target' is declared @Sampled, @Atomic",
        "note 21:5 this operation requires storage read access",
        "error 22:5 write to a resource that is not declared for storage writes",
        "note 16:69 'BloomInputs.target' is declared @Sampled, @Atomic",
        "note 22:5 this operation requires storage write access",
    });
}

fn void test_access_check_covers_pointers_and_bindings() @test {
    expect_access_diagnostics(bloom_text({ "", "", "", "@StorageWrite" }), {
        "error 19:5 read from write-only GPU memory",
        "note 17:40 'BloomPush.root' is declared @StorageWrite",
        "note 19:5 this operation requires storage read access",
    });
    String heap = ACCESS_HEAP.replace(
        tmem, "storage_heap @Binding(0, 1);", "storage_heap @Binding(0, 1) @StorageRead;");
    expect_access_diagnostics(bloom_text({ "", "", "", "" }, heap), {
        "error 22:5 write to a read-only resource",
        "note 3:18 'storage_heap' is declared @StorageRead",
        "note 22:5 this operation requires storage write access",
    });
    expect_check_error(
        "uint counter @StorageRead;", "an access attribute is for a struct member or a variable with '@Binding",
        "counter");
    expect_check_error(
        "fn uint pick(uint target @StorageRead) => target;", "not for a parameter", "@StorageRead");
    expect_check_error("fn uint pick() @Sampled => 0;", "not for a function", "@Sampled");
    expect_check_error(
        "fn void compute() @Compute @LocalSize(1, 1, 1) {\n    uint local @Atomic = 0;\n}", "not for a local variable",
        "@Atomic");
}

const String STRICT_CASE = `
struct Inputs { TextureIndex base %s; SamplerIndex sampler; }
struct StrictPush { GpuPtr{Inputs} root; }
fn void compute(StrictPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {
    Inputs inputs = push.root.load();
    TextureIndex mixed = { .value = inputs.base.value + id.x };
    float[<4>] c = sample_2d(mixed, inputs.sampler, { 0.5f, 0.5f });
    store_storage(inputs.base, { 0, 0 }, c);
}`;

fn void test_strict_access_needs_indirect_access_for_run_time_data() @test {
    String text = string::tformat("%s%s", ACCESS_HEAP, string::tformat(STRICT_CASE, ""));
    expect_access_diagnostics(text, {});
    expect_access_diagnostics(text, {
        "error 21:5 run-time data that the compiler cannot follow selects the element of 'texture_heap' "
        "('--strict-access')",
        "note 2:20 declare 'texture_heap', or a member that selects its element, with '@IndirectAccess'",
    }, strict: true);
    String indirect = string::tformat("%s%s", ACCESS_HEAP, string::tformat(STRICT_CASE, "@IndirectAccess"));
    expect_access_diagnostics(indirect, {}, strict: true);
    String heap = ACCESS_HEAP.replace(
        tmem, "texture_heap @Binding(0, 0);", "texture_heap @Binding(0, 0) @IndirectAccess;");
    expect_access_diagnostics(string::tformat("%s%s", heap, string::tformat(STRICT_CASE, "")), {}, strict: true);
}

fn void test_compile_shaders_with_strict_access() @test {
    @pool() {
        DString messages;
        messages.tinit();
        String text = string::tformat(
            "module strict_case;\nimport c3sl;\n%s%s", ACCESS_HEAP, string::tformat(STRICT_CASE, ""));
        SourceText[1] texts = { { .path = "memory/strict_case.c3sl", .text = text } };
        String[1] dirs = { "lib/c3sl.c3l" };
        CompileOptions options = { .texts = texts[..], .search_dirs = dirs[..] };
        CompiledShaders shaders = c3slc::compile_shaders(mem, &options, &messages)!!;
        c3slc::destroy_compiled_shaders(&shaders);
        options.strict_access = true;
        if (catch err = c3slc::compile_shaders(mem, &options, &messages)) {
            assert(err == c3slc::SOURCE_ERRORS);
            assert(messages.str_view().contains("('--strict-access')"), "%s", messages);
        } else {
            unreachable("strict access accepted an index from run-time data");
        }
    };
}

<* The reflection of the entry point `blend` of the module `bloom_case` with the body `text`, compiled from
   memory with `options`. *>
fn EntryReflection bloom_reflection(String text, bool no_optimize = false, bool debug_lines = false) {
    DString messages;
    messages.tinit();
    String[1] dirs = { "lib/c3sl.c3l" };
    String source = string::tformat("module bloom_case;\nimport c3sl;\n%s", text);
    SourceText[1] texts = { { .path = "memory/bloom_case.c3sl", .text = source } };
    CompileOptions options = {
        .texts       = texts[..],
        .search_dirs = dirs[..],
        .no_optimize = no_optimize,
        .debug_lines = debug_lines,
    };
    CompiledShaders shaders = c3slc::compile_shaders(mem, &options, &messages)!!;
    defer c3slc::destroy_compiled_shaders(&shaders);
    EntryReflection reflection = shaders.entry("blend").reflection;
    reflection.resources = {};
    reflection.bindings = {};
    reflection.push_pointers = {};
    return reflection;
}

fn void test_access_hash_follows_the_accesses() @test {
    @pool() {
        String text = bloom_text({ "", "", "", "" });
        EntryReflection first = bloom_reflection(text);
        assert(first.access_hash == bloom_reflection(text, no_optimize: true).access_hash, "-O0 changed the hash");
        assert(first.access_hash == bloom_reflection(text, debug_lines: true).access_hash, "-g changed the hash");
        String body = text.treplace("(coarse - fine) * inputs.scatter", "(coarse - fine) * inputs.scatter * 2.0f");
        assert(first.access_hash == bloom_reflection(body).access_hash, "a change of the arithmetic changed the hash");
        String moved = text.treplace("float scatter; }", "}").treplace("struct BloomInputs { ",
            "struct BloomInputs { float scatter; ");
        EntryReflection reordered = bloom_reflection(moved);
        assert(first.access_hash == reordered.access_hash, "a change of the offsets changed the access hash");
        String no_store = text.treplace(
            "store_storage(inputs.target, { 0, 0 }, fine + (coarse - fine) * inputs.scatter);", "");
        assert(first.access_hash != bloom_reflection(no_store).access_hash, "a removed store kept the hash");
        String other = text.treplace("load_storage(inputs.target,", "load_storage(inputs.source,");
        assert(first.access_hash != bloom_reflection(other).access_hash, "another member kept the hash");
    };
}

const String SHARED_INPUTS = "module case_shared;\nimport c3sl;\nstruct Inputs { %s }\n"
    +++ "struct InputsPush { GpuPtr{Inputs} inputs; }\n";

const String INPUTS_SHADER = "module case_shader;\nimport c3sl, case_shared;\n"
    +++ "Texture2d{float}[] textures @Binding(0, 0);\nSampler samplers @Binding(0, 1);\n"
    +++ "fn void compute(InputsPush push @Push) @Compute @LocalSize(1, 1, 1) {\n"
    +++ "    Inputs inputs = push.inputs.load();\n"
    +++ "    float[<4>] c = textures[inputs.%s].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);\n}\n";

const String ALIASED_HEAPS = `module case_shader;
import c3sl, case_shared;
Texture2d{float}[] colors @Binding(0, 0);
Texture2d{uint}[] indices @Binding(0, 0);
Texture2d{int}[] signed_values @Binding(0, 0);
fn uint slot(Selector handle) => handle.value - 1;
fn void compute(InputsPush push @Push) @Compute @LocalSize(1, 1, 1) {
    Inputs inputs = push.inputs.load();
    uint index = slot(inputs.source);
    %s
}
`;

fn void check_aliased_heaps() {
    String shared = "module case_shared; import c3sl; struct Selector { uint value; } "
        +++ "struct Inputs { uint count; Selector source; } struct InputsPush { GpuPtr{Inputs} inputs; }";
    String colors = "float f = colors[index].fetch({ 0, 0 }, 0).x;";
    String indices = "uint u = indices[index].fetch({ 0, 0 }, 0).x;";
    String signed_values = "int i = signed_values[index].fetch({ 0, 0 }, 0).x;";
    EntryReflection color = reflect_texts(shared, string::tformat(ALIASED_HEAPS, colors));
    EntryReflection integer = reflect_texts(shared, string::tformat(ALIASED_HEAPS, indices));
    assert(color.layout_hash == integer.layout_hash);
    assert(color.access_hash != integer.access_hash, "one selector and binding can refer to different numeric classes");
    String all = string::tformat("%s %s %s", indices, colors, signed_values);
    EntryReflection both = reflect_texts(shared, string::tformat(ALIASED_HEAPS, all));
    String reversed = string::tformat("%s %s %s", signed_values, colors, indices);
    EntryReflection reordered = reflect_texts(shared, string::tformat(ALIASED_HEAPS, reversed));
    assert(both.access_hash == reordered.access_hash && both.access_hash != color.access_hash);
    uint count;
    c3sl::TexelKind[3] kinds = { FLOAT, UINT, SINT };
    foreach (usage : both.resources) {
        if (usage.kind != TEXTURE) {
            assert(usage.texel_kind == NONE);
            continue;
        }
        assert(usage.texel_kind == kinds[count]);
        DString binding;
        binding.tinit();
        c3slc::append_usage(&binding, &usage);
        assert(binding.str_view().contains(string::tformat(".texel_kind = %s,", kinds[count])));
        assert(usage.resolution == EXACT && usage.binding == 0 && usage.offset == 4);
        assert(usage.member_path == "source.value", "selector path: %s", usage.member_path);
        count++;
    }
    assert(count == 3);
}

fn void test_access_hash_and_layout_hash_are_separate() @test {
    check_aliased_heaps();
    String shared = string::tformat(SHARED_INPUTS, "uint first; uint second; float scale;");
    String moved = string::tformat(SHARED_INPUTS, "float scale; uint first; uint second;");
    EntryReflection base = reflect_texts(shared, string::tformat(INPUTS_SHADER, "first"));
    EntryReflection layout = reflect_texts(moved, string::tformat(INPUTS_SHADER, "first"));
    EntryReflection access = reflect_texts(shared, string::tformat(INPUTS_SHADER, "second"));
    assert(base.layout_hash != layout.layout_hash, "an offset change kept the layout hash");
    assert(base.access_hash == layout.access_hash, "an offset change changed the access hash");
    assert(base.layout_hash == access.layout_hash, "an access change changed the layout hash");
    assert(base.access_hash != access.access_hash, "an access change kept the access hash");

    String normal = string::tformat(INPUTS_SHADER, "first");
    String depth = normal.treplace("float[<4>] c", "float c").treplace("sample_lod(", "sample_compare_lod(");
    depth = depth.treplace("}, 0.0f);", "}, 0.25f, 0.0f);");
    EntryReflection compared = reflect_texts(shared, depth);
    assert(compared.layout_hash == base.layout_hash && compared.access_hash != base.access_hash);
    EntryReflection gathered = reflect_texts(shared, normal.treplace("sample_lod(", "gather_compare("));
    assert(gathered.access_hash == compared.access_hash);
    String mixed = depth.treplace("    float c =", "    float[<4>] color = textures[inputs.first].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);\n    float c =");
    assert(mixed != depth && reflect_texts(shared, mixed).access_hash == compared.access_hash);
    foreach (usage : base.resources) assert(!usage.access.comparison);
    uint mask;
    foreach (usage : compared.resources) {
        switch (usage.kind) {
            case TEXTURE:
                mask |= 1;
            case SAMPLER:
                mask |= 2;
            default:
                assert(!usage.access.comparison);
                continue;
        }

        assert(usage.access.sampled && usage.access.comparison);
        DString binding;
        binding.tinit();
        c3slc::append_usage(&binding, &usage);
        assert(binding.str_view().contains(".comparison = true"));
    }
    assert(mask == 3);
}

<* The texture usages of `shader`: the reflection data must keep each one, also past a limit of the analysis. *>
fn String[] texture_usages(String shader) {
    List{String} found;
    found.tinit();
    foreach (usage : reflect_texts("module case_shared;\n", shader).resources) {
        if (usage.kind != TEXTURE) continue;
        found.push(string::tformat("%s %s %s", usage.origin, usage.member_path, usage.resolution));
    }
    return found.array_view();
}

fn void test_access_past_a_limit_stays_used() @test {
    DString parts;
    parts.tinit();
    parts.append("module case_shader;\nimport c3sl;\nTexture2d{float}[] textures @Binding(0, 0);\n"
        "Sampler samplers @Binding(0, 1);\nstruct Ids { uint[40] ids; }\n"
        "fn void compute(Ids ids @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(1, 1, 1) {\n"
        "    uint t = 0;\n");
    for (uint k = 0; k < 40; k++) parts.appendf("    if (id.x == %d) t = ids.ids[%d];\n", k, k);
    parts.append("    float[<4>] c = textures[t].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);\n}\n");
    String[] found = texture_usages(parts.str_view());
    assert(found.len == 1 && found[0] == "DESCRIPTOR  UNRESOLVED", "40 members in one variable: %s", found);

    DString chain;
    chain.tinit();
    chain.append("module case_shader;\nimport c3sl;\nTexture2d{float}[] textures @Binding(0, 0);\n"
        "Sampler samplers @Binding(0, 1);\n");
    for (uint k = 0; k < 24; k++) chain.appendf("struct Link%d { GpuPtr{Link%d} next; }\n", k, k + 1);
    chain.append("struct Link24 { uint index; }\nstruct ChainPush { GpuPtr{Link0} head; }\n"
        "fn void compute(ChainPush push @Push) @Compute @LocalSize(1, 1, 1) {\n    uint t = push.head.load()");
    for (uint k = 0; k < 24; k++) chain.append(".next.load()");
    chain.append(".index;\n    float[<4>] c = textures[t].sample_lod(samplers, { 0.5f, 0.5f }, 0.0f);\n}\n");
    found = texture_usages(chain.str_view());
    assert(found.len == 1 && found[0] == "DESCRIPTOR  UNRESOLVED", "a chain of 24 pointers: %s", found);
}

fn void test_access_check_skips_a_combined_member() @test {
    expect_access_diagnostics(ACCESS_HEAP +++ `
struct Inputs { TextureIndex source @Sampled; TextureIndex target @StorageWrite; SamplerIndex sampler; }
struct ReusePush { GpuPtr{Inputs} root; }
fn void compute(ReusePush push @Push) @Compute @LocalSize(1, 1, 1) {
    Inputs inputs = push.root.load();
    TextureIndex t = inputs.source;
    float[<4>] c = sample_2d(t, inputs.sampler, { 0.5f, 0.5f });
    t = inputs.target;
    store_storage(t, { 0, 0 }, c);
}`, {});
}

const String FALLBACK_BODY = "Image2d{float}[4] images @Binding(0, 0);\n"
    +++ "struct Inputs { uint target; uint use_backup; }\n"
    +++ "fn uint pick(Inputs inputs) => inputs.use_backup != 0 ? 3 : inputs.target;\n"
    +++ "fn void compute(Inputs inputs @Push) @Compute @LocalSize(1, 1, 1) {\n%s"
    +++ "    images[index].store({ 0, 0 }, { 1.0f, 1.0f, 1.0f, 1.0f });\n}\n";

<* The usage rows of the shader module with the body `body`, as `<origin> <member_path> <resolution>`, and its
   access hash. *>
fn String[] usage_rows(String body, ulong* hash) {
    String shader = string::tformat("module case_shader;\nimport c3sl;\n%s", body);
    EntryReflection reflection = reflect_texts("module case_shared;\n", shader);
    *hash = reflection.access_hash;
    List{String} found;
    found.tinit();
    foreach (usage : reflection.resources) {
        found.push(string::tformat("%s %s %s", usage.origin, usage.member_path, usage.resolution));
    }
    return found.array_view();
}

fn void test_a_literal_alternative_covers_the_binding() @test {
    ulong plain_hash;
    String[] plain = usage_rows(string::tformat(FALLBACK_BODY, "    uint index = inputs.target;\n"), &plain_hash);
    assert(plain.len == 1 && plain[0] == "PUSH_CONSTANT target EXACT", "%s", plain);
    String[3] bodies = {
        "    uint index = inputs.target;\n    if (inputs.use_backup != 0) index = 3;\n",
        "    uint index = inputs.use_backup != 0 ? 3 : inputs.target;\n",
        "    uint index = pick(inputs);\n",
    };
    foreach (body : bodies) {
        ulong hash;
        String[] rows = usage_rows(string::tformat(FALLBACK_BODY, body), &hash);
        assert(rows.len == 2, "%s: %s", body, rows);
        assert(rows[0] == "DESCRIPTOR  CONSERVATIVE" && rows[1] == "PUSH_CONSTANT target CONSERVATIVE", "%s", rows);
        assert(hash != plain_hash, "a literal alternative kept the hash of the plain write");
        expect_access_diagnostics(string::tformat(FALLBACK_BODY, body), {}, strict: true);
    }
}

fn void test_a_binding_usage_without_a_member_covers_the_array() @test {
    String[2] arrays = { "Image2d{float}[4] images", "Image2d{float}[] images" };
    String[2] bodies = { "    uint index = 3;\n", "    uint index = inputs.use_backup != 0 ? 3 : inputs.target;\n" };
    foreach (array : arrays) {
        foreach (body : bodies) {
            String text = string::tformat(FALLBACK_BODY, body).treplace("Image2d{float}[4] images", array);
            String shader = string::tformat("module case_shader;\nimport c3sl;\n%s", text);
            EntryReflection reflection = reflect_texts("module case_shared;\n", shader);
            foreach (usage : reflection.resources) {
                bool binding = usage.member_path.len == 0;
                assert(usage.requires_conservative_tracking() == binding, "%s, %s: %s", array, body, usage.member_path);
                assert(usage.is_resolved() && usage.writes() && !usage.reads());
            }
        }
    }
    String shader = "module case_shader;\nimport c3sl;\nImage2d{float} image @Binding(0, 0);\n"
        +++ "fn void compute() @Compute @LocalSize(1, 1, 1) {\n"
        +++ "    image.store({ 0, 0 }, { 1.0f, 1.0f, 1.0f, 1.0f });\n}\n";
    EntryReflection reflection = reflect_texts("module case_shared;\n", shader);
    assert(reflection.resources.len == 1 && !reflection.resources[0].requires_conservative_tracking());
}

const String VIEWS_BODY = "Texture2d{float}[] single @Binding(0, 0);\nTexture2dMs{float}[] multi @Binding(0, 0);\n"
    +++ "struct Inputs { uint source; float scatter; }\n"
    +++ "fn void compute(Inputs inputs @Push) @Compute @LocalSize(1, 1, 1) {\n"
    +++ "    float[<4>] color = %s;\n}\n";

fn void test_two_image_shapes_of_one_binding_stay_apart() @test {
    String single = "single[inputs.source].fetch({ 0, 0 }, 0)";
    String multi = "multi[inputs.source].fetch({ 0, 0 }, 0)";
    String[2] orders = {
        string::tformat("inputs.scatter > 0.5f ? %s : %s", single, multi),
        string::tformat("inputs.scatter <= 0.5f ? %s : %s", multi, single),
    };
    ulong[2] hashes;
    foreach (index, order : orders) {
        String shader = string::tformat("module case_shader;\nimport c3sl;\n%s", string::tformat(VIEWS_BODY, order));
        EntryReflection reflection = reflect_texts("module case_shared;\n", shader);
        hashes[index] = reflection.access_hash;
        ResourceUsage[] usages = reflection.resources;
        assert(usages.len == 2, "%s: %d usages", order, usages.len);
        assert(!usages[0].multisampled && usages[1].multisampled, "%s: one view is missing", order);
        assert(usages[0].member_path == "source" && usages[1].member_path == "source");
    }
    assert(hashes[0] == hashes[1], "the order of the branches changed the access hash");
}
