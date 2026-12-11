module c3slc_test;
import std::io, std::thread;
import c3slc, c3slc::ir @public;

const String LIMIT_ENTRY =
    "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {\n";

<* `text` `count` times, in the temporary allocator. *>
fn String repeated(String text, uint count) {
    DString result;
    result.tinit();
    for (uint i = 0; i < count; i++) result.append(text);
    return result.str_view();
}

<* Compile the shader text `body`, in an entry point of the test shaders, with compile_shaders. *>
fn CompiledShaders? compile_body(String body, DString* messages) {
    String text = string::tformat("%s%s%s}\n", CHECK_PREFIX, LIMIT_ENTRY, body);
    SourceText[1] texts = { { .path = "memory/limits.c3sl", .text = text } };
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    CompileOptions options = { .texts = texts[..], .search_dirs = dirs[..] };
    return c3slc::compile_shaders(mem, &options, messages);
}

fn void test_compile_shaders_reports_code_that_nests_too_deep() @test {
    @pool() {
        DString messages;
        messages.tinit();
        String body = string::tformat("    uint x = %s1%s;\n", repeated("(", 5000), repeated(")", 5000));
        assert(@catch(compile_body(body, &messages)) == c3slc::SOURCE_ERRORS);
        assert(messages.str_view().contains("the code nests deeper than 4096 levels"), "%s", messages);
        messages.clear();
        String suffixes = string::tformat("    uint%s a;\n", repeated("[1]", 300000));
        assert(@catch(compile_body(suffixes, &messages)) == c3slc::SOURCE_ERRORS);
        assert(messages.str_view().contains("the code nests deeper than 4096 levels"), "%s", messages);
    };
}

fn void test_compile_shaders_accepts_code_close_to_the_nesting_limit() @test {
    @pool() {
        DString messages;
        messages.tinit();
        String sum = string::tformat("    uint x = id.x%s;\n", repeated(" + id.x", 4000));
        CompiledShaders shaders = compile_body(sum, &messages)!!;
        c3slc::destroy_compiled_shaders(&shaders);
        String blocks = string::tformat("    uint y;\n%sy = id.x;%s\n", repeated("{", 4000), repeated("}", 4000));
        shaders = compile_body(blocks, &messages)!!;
        c3slc::destroy_compiled_shaders(&shaders);
        String ifs = string::tformat(
            "    uint z;\n%sz = 1;%s\n",
            repeated("if (id.x > 0) {", ir::MAX_CONTROL_DEPTH),
            repeated("}", ir::MAX_CONTROL_DEPTH),
        );
        shaders = compile_body(ifs, &messages)!!;
        c3slc::destroy_compiled_shaders(&shaders);
        assert(messages.len() == 0, "%s", messages);
    };
}

fn void test_compile_shaders_reports_control_flow_that_nests_too_deep() @test {
    @pool() {
        DString messages;
        messages.tinit();
        uint depth = ir::MAX_CONTROL_DEPTH + 1;
        String body = string::tformat(
            "    uint y;\n%sy = 1;%s\n",
            repeated("if (id.x > 0) {", depth),
            repeated("}", depth),
        );
        assert(@catch(compile_body(body, &messages)) == c3slc::SOURCE_ERRORS);
        assert(messages.str_view().contains("the control flow of 'compute' nests 1024 levels deep; SPIR-V allows 1023"),
            "%s", messages);
    };
}

struct DepthJob {
    String text;
    bool lowered;
    uint deepest;
}

<* Check, lower, and optimize the text of `data`, a DepthJob, and keep the deepest control flow of its functions. *>
fn void optimize_for_depth(void* data) {
    DepthJob* job = data;
    Compilation compilation = check_text(job.text);
    defer c3slc::destroy_compilation(&compilation);
    compilation.checker.diagnostics = &compilation.diagnostics;
    compilation.checker.sources = &compilation.sources;
    if (catch c3slc::lower_modules(&compilation)) return;
    job.lowered = true;
    c3slc::optimize_modules(&compilation);
    foreach (&f : compilation.program.functions) {
        uint depth = ir::control_depth(f, f.body);
        if (depth > job.deepest) job.deepest = depth;
    }
}

<* The deepest control flow after the optimizer of a shader where the entry point calls `pick`, a function with
   `guards` early returns, inside `depth` nested `if` statements. *>
fn uint depth_after_inlining(uint guards, uint depth) {
    DString text;
    text.tinit();
    text.appendf("%sfn uint pick(uint x) {\n", CHECK_PREFIX);
    for (uint i = 0; i < guards; i++) text.appendf("    if (x == %d) return %d;\n", i, i + 1);
    text.appendf("    return 0;\n}\n%s    uint x = 0;\n", LIMIT_ENTRY);
    text.appendf("%sx = pick(id.x);%s\n", repeated("if (id.x > 1) {", depth), repeated("}", depth));
    text.append("    push.root.load().output[id.x] = (float)x;\n}\n");
    DepthJob job = { .text = text.str_view() };
    c3slc::run_on_compile_thread(&optimize_for_depth, &job)!!;
    assert(job.lowered);
    return job.deepest;
}

fn void test_inlining_keeps_the_control_flow_within_the_limit() @test {
    @pool() {
        assert(depth_after_inlining(3000, 0) <= ir::MAX_CONTROL_DEPTH);
        assert(depth_after_inlining(300, 1000) <= ir::MAX_CONTROL_DEPTH);
        assert(depth_after_inlining(5, 1020) <= ir::MAX_CONTROL_DEPTH);
    };
}

struct ThreadCompile {
    bool compiled;
    sz entries;
}

fn int compile_on_new_thread(void* data) {
    ThreadCompile* result = data;
    DString messages;
    messages.init(mem);
    defer messages.free();
    String[1] inputs = { "test/shaders/doubler.c3sl" };
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    CompileOptions options = { .inputs = inputs[..], .search_dirs = dirs[..] };
    CompiledShaders? shaders = c3slc::compile_shaders(mem, &options, &messages);
    if (try shaders) {
        result.compiled = true;
        result.entries = shaders.entries.len();
        c3slc::destroy_compiled_shaders(&shaders);
    }
    return 0;
}

fn void test_compile_shaders_runs_on_a_thread_without_a_temporary_allocator() @test {
    ThreadCompile result;
    Thread worker;
    worker.create(&compile_on_new_thread, &result)!!;
    worker.join()!!;
    assert(result.compiled && result.entries == 1);
}

fn void test_compile_shaders_runs_on_several_threads_at_once() @test {
    ThreadCompile[4] results;
    Thread[4] workers;
    foreach (index, &worker : workers) worker.create(&compile_on_new_thread, &results[index])!!;
    foreach (&worker : workers) worker.join()!!;
    foreach (result : results) assert(result.compiled && result.entries == 1);
}

fn void test_lowering_tests_the_cases_of_a_big_switch_one_after_another() @test {
    @pool() {
        DString text;
        text.tinit();
        text.appendf("%s%s    uint x = 0;\n    switch {\n", CHECK_PREFIX, LIMIT_ENTRY);
        for (uint i = 0; i < 1100; i++) text.appendf("        case id.x == %d: x = %d;\n", i, i + 1);
        text.append("        default: x = 7;\n    }\n    push.root.load().output[id.x] = (float)x;\n}\n");
        Compilation compilation = check_text(text.str_view());
        defer c3slc::destroy_compilation(&compilation);
        assert_no_check_errors(&compilation);
        compilation.checker.diagnostics = &compilation.diagnostics;
        compilation.checker.sources = &compilation.sources;
        c3slc::lower_modules(&compilation)!!;
        foreach (&f : compilation.program.functions) {
            uint depth = ir::control_depth(f, f.body);
            assert(depth <= ir::MAX_NESTED_CASES + 2, "the tests nest %d levels deep", depth);
        }
    };
}

fn void test_checker_reports_a_switch_with_too_many_cases_with_statements() @test {
    @pool() {
        DString body;
        body.tinit();
        body.append("    uint x;\n    switch {\n");
        for (uint i = 0; i < 16384; i++) body.appendf("        case id.x == %d: x = 1;\n", i);
        body.append("    }\n");
        DString messages;
        messages.tinit();
        assert(@catch(compile_body(body.str_view(), &messages)) == c3slc::SOURCE_ERRORS);
        assert(messages.str_view().contains("a 'switch' has at most 16383 cases with statements, not 16384"), "%s",
            messages);
    };
}
