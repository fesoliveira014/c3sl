module c3slc_test;
import c3slc;

const String MODULE_DATA = "test/data/modules";

fn bool has_file(Compilation* compilation, String suffix) {
    foreach (source : compilation.files) {
        if (c3slc::source_file(&compilation.sources, source).path.ends_with(suffix)) return true;
    }
    return false;
}

fn void test_imports_follow_submodules_and_module_files() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { MODULE_DATA +++ "/app/main.c3sl" },
        .search_dirs = { MODULE_DATA +++ "/shared" },
    };
    c3slc::find_modules(&compilation, &options)!!;
    assert(compilation.files.len() == 4, "the compilation has %d files, not 4", compilation.files.len());
    assert(has_file(&compilation, "app/main.c3sl"));
    assert(has_file(&compilation, "shared/scene.c3i"));
    assert(has_file(&compilation, "shared/scene_more.c3i"));
    assert(has_file(&compilation, "shared/util.c3i"));
    assert(!has_file(&compilation, "shared/other.c3i"));
}

fn void test_missing_import_reports_its_position() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { MODULE_DATA +++ "/broken/missing_import.c3sl" },
        .search_dirs = { MODULE_DATA +++ "/shared" },
    };
    assert(@catch(c3slc::find_modules(&compilation, &options)) == c3slc::SOURCE_ERRORS);
    assert(compilation.diagnostics.error_count == 1);
    Diagnostic diagnostic = compilation.diagnostics.items[0];
    assert(diagnostic.message.contains("'demo::nowhere'"), "the message is '%s'", diagnostic.message);
    SourcePosition position = c3slc::position_of(&compilation.sources, diagnostic.span.source, diagnostic.span.offset);
    assert(position.line == 2 && position.column == 8);
}

fn void test_input_inside_search_dir_is_read_once() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { MODULE_DATA +++ "/shared/util.c3i" },
        .search_dirs = { MODULE_DATA +++ "/shared" },
    };
    c3slc::find_modules(&compilation, &options)!!;
    assert(compilation.files.len() == 1, "the compilation has %d files, not 1", compilation.files.len());
}

fn void test_missing_search_dir_rejected() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { MODULE_DATA +++ "/app/main.c3sl" },
        .search_dirs = { MODULE_DATA +++ "/no_such_dir" },
    };
    assert(@catch(c3slc::find_modules(&compilation, &options)) == c3slc::SEARCH_DIR_NOT_FOUND);
    assert(compilation.failed_path.ends_with("no_such_dir"));
}

fn void test_parse_modules_makes_one_tree_for_each_file() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = {
        .inputs      = { MODULE_DATA +++ "/app/main.c3sl" },
        .search_dirs = { MODULE_DATA +++ "/shared" },
    };
    c3slc::find_modules(&compilation, &options)!!;
    c3slc::parse_modules(&compilation)!!;
    assert(compilation.trees.len() == compilation.files.len());
    assert(compilation.trees[0].modules.len() == 1);
}

fn void test_parse_modules_reports_syntax_errors() @test {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    CompileOptions options = { .inputs = { "test/data/syntax/bad_body.c3sl" } };
    c3slc::find_modules(&compilation, &options)!!;
    assert(@catch(c3slc::parse_modules(&compilation)) == c3slc::SOURCE_ERRORS);
    Diagnostic diagnostic = compilation.diagnostics.items[0];
    SourcePosition position = c3slc::position_of(&compilation.sources, diagnostic.span.source, diagnostic.span.offset);
    assert(position.line == 5 && position.column == 5, "the error is at %d:%d", position.line, position.column);
}
