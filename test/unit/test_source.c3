module c3slc_test;
import c3slc;

fn void test_position_of_counts_lines_and_bytes() @test {
    SourceMap sources = c3slc::create_source_map(mem);
    defer c3slc::destroy_source_map(&sources);
    SourceId source = c3slc::add_source(&sources, "test.c3sl", "ab\ncd\r\nef");
    SourcePosition first = c3slc::position_of(&sources, source, 0);
    SourcePosition second_line = c3slc::position_of(&sources, source, 3);
    SourcePosition second_column = c3slc::position_of(&sources, source, 4);
    SourcePosition after_crlf = c3slc::position_of(&sources, source, 7);
    assert(first.line == 1 && first.column == 1);
    assert(second_line.line == 2 && second_line.column == 1);
    assert(second_column.line == 2 && second_column.column == 2);
    assert(after_crlf.line == 3 && after_crlf.column == 1);
}

fn void test_load_source_reports_missing_file() @test {
    SourceMap sources = c3slc::create_source_map(mem);
    defer c3slc::destroy_source_map(&sources);
    assert(@catch(c3slc::load_source(&sources, "test/data/no_such_file.c3sl")) == c3slc::SOURCE_NOT_FOUND);
}

fn void test_diagnostic_text_has_path_line_and_column() @test {
    SourceMap sources = c3slc::create_source_map(mem);
    defer c3slc::destroy_source_map(&sources);
    DiagnosticList diagnostics = c3slc::create_diagnostic_list(mem);
    defer c3slc::destroy_diagnostic_list(&diagnostics);
    SourceId source = c3slc::add_source(&sources, "test.c3sl", "ab\ncd");
    c3slc::report_error(&diagnostics, { .source = source, .offset = 4, .length = 1 }, "bad value %d", 7);
    String text = c3slc::format_diagnostic(mem, &sources, &diagnostics.items[0]);
    defer text.free(mem);
    assert(text == "test.c3sl:2:2: error: bad value 7", "the text is '%s'", text);
    assert(diagnostics.error_count == 1);
}
