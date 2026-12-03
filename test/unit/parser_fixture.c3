module c3slc_test;
import c3slc, c3slc::syntax @public;

struct ParseResult {
    SourceMap sources;
    DiagnosticList diagnostics;
    SyntaxTree tree;
}

fn ParseResult parse_text(String text, bool parse_bodies = true) {
    ParseResult result = {
        .sources     = c3slc::create_source_map(mem),
        .diagnostics = c3slc::create_diagnostic_list(mem),
    };
    SourceId source = c3slc::add_source(&result.sources, "test.c3sl", text);
    result.tree = syntax::parse_source(
        allocator:    mem,
        sources:      &result.sources,
        source:       source,
        diagnostics:  &result.diagnostics,
        parse_bodies: parse_bodies,
    );
    return result;
}

fn void destroy_parse_result(ParseResult* result) {
    syntax::destroy_syntax_tree(&result.tree);
    c3slc::destroy_diagnostic_list(&result.diagnostics);
    c3slc::destroy_source_map(&result.sources);
}

fn void assert_no_errors(ParseResult* result, String text) {
    if (result.diagnostics.error_count == 0) return;
    String message = result.diagnostics.items[0].message;
    unreachable("'%s' has %d errors; the first is: %s", text, result.diagnostics.error_count, message);
}

<* The text of the first declaration of `module test; <declarations>`. *>
fn void expect_decl(String declarations, String expected) {
    String text = string::tformat("module test;\n%s", declarations);
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert_no_errors(&result, declarations);
    assert(result.tree.decls.len() > 0, "'%s' has no declaration", declarations);
    DString out;
    out.tinit();
    result.tree.print_decl(&out, (DeclId)0);
    assert(out.str_view() == expected, "'%s' prints as '%s', not '%s'", declarations, out.str_view(), expected);
}

<* The printed value of `const X = <value>;`. *>
fn void expect_expr(String value, String expected) {
    String text = string::tformat("module test;\nconst X = %s;", value);
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert_no_errors(&result, value);
    DString out;
    out.tinit();
    result.tree.print_expr(&out, result.tree.decl((DeclId)0).value);
    assert(out.str_view() == expected, "'%s' prints as '%s', not '%s'", value, out.str_view(), expected);
}

<* The printed first statement of `fn void f() { <statements> }`. *>
fn void expect_stmt(String statements, String expected) {
    String text = string::tformat("module test;\nfn void f() { %s }", statements);
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert_no_errors(&result, statements);
    Stmt* body = result.tree.stmt(result.tree.decl((DeclId)0).body);
    DString out;
    out.tinit();
    result.tree.print_stmt(&out, (StmtId)result.tree.ids(body.list)[0]);
    assert(out.str_view() == expected, "'%s' prints as '%s', not '%s'", statements, out.str_view(), expected);
}

fn void expect_parse_error(String text, String message_part, SourcePosition expected) {
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert(result.diagnostics.error_count == 1, "'%s' has %d errors, not 1", text, result.diagnostics.error_count);
    Diagnostic diagnostic = result.diagnostics.items[0];
    String message = diagnostic.message;
    assert(message.contains(message_part), "the message '%s' does not contain '%s'", message, message_part);
    SourcePosition position = c3slc::position_of(&result.sources, diagnostic.span.source, diagnostic.span.offset);
    assert(
        position.line == expected.line && position.column == expected.column,
        "the error is at %d:%d, not %d:%d", position.line, position.column, expected.line, expected.column);
}

fn void expect_expr_valid(String value) {
    String text = string::tformat("module test;\nconst X = %s;", value);
    ParseResult result = parse_text(text);
    defer destroy_parse_result(&result);
    assert_no_errors(&result, value);
}
