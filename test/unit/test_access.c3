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
