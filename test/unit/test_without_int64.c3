module c3slc_test;
import c3slc;

<* The first diagnostic of `CHECK_PREFIX` + `text`, checked in a build without shaderInt64, or "". *>
fn String first_error_without_int64(String text) {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    compilation.without_int64 = true;
    String full = string::tformat("%s%s", CHECK_PREFIX, text);
    compilation.files.push(c3slc::add_source(&compilation.sources, "case.c3sl", full));
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    c3slc::find_imports(&compilation, dirs[..])!!;
    c3slc::parse_modules(&compilation)!!;
    (void)c3slc::check_modules(&compilation);
    if (compilation.diagnostics.items.len() == 0) return "";
    return compilation.diagnostics.items[0].message.tcopy();
}

fn void test_errors_without_int64() @test {
    const String ENTRY = "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId)"
        " @Compute @LocalSize(64, 1, 1) {\n    GpuAddress a = push.root.load().input.address;\n";
    String text = first_error_without_int64(ENTRY +++ "    ulong x = id.x;\n}");
    assert(text.contains("a variable of the type 'ulong' holds a 64-bit integer, which needs the device feature "
        "shaderInt64"), "%s", text);
    text = first_error_without_int64("ulong[4] totals @Workgroup;\n");
    assert(text.contains("'ulong[4]' holds a 64-bit integer"), "%s", text);
    text = first_error_without_int64(ENTRY +++ "    a = a * (GpuAddress)2;\n}");
    assert(text.contains("'*' on a GPU address needs the device feature shaderInt64"), "%s", text);
    text = first_error_without_int64(ENTRY +++ "    uint low = (uint)a;\n}");
    assert(text.contains("a conversion from 'GpuAddress' to 'uint' needs"), "%s", text);
    text = first_error_without_int64(ENTRY +++ "    a = a + (GpuAddress)id.x - 4;\n    if (a == a) a++;\n}");
    assert(text == "", "%s", text);
}

fn void test_compile_without_int64() @test {
    DString messages;
    messages.tinit();
    String[1] inputs = { "test/shaders/doubler.c3sl" };
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    CompileOptions options = { .inputs = inputs[..], .search_dirs = dirs[..], .without_int64 = true };
    CompiledShaders shaders = c3slc::compile_shaders(mem, &options, &messages)!!;
    defer c3slc::destroy_compiled_shaders(&shaders);
    CompiledEntry* entry = shaders.entry("compute");
    assert(entry != null);
    assert(!entry.reflection.features.shader_int64);
    uint[] words = ((uint*)entry.spirv.ptr)[:entry.spirv.len / 4];
    for (usz index = 5; index < words.len; index += (usz)(words[index] >> 16)) {
        bool int64 = (words[index] & 0xFFFF) == 17 && words[index + 1] == 11;
        assert(!int64, "the SPIR-V declares the Int64 capability");
    }
}
