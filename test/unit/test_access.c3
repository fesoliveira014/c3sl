module c3slc_test;
import c3sl, c3slc, c3slc::check @public;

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
