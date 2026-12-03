module c3slc_test;
import c3slc, c3slc::syntax @public;

struct LexResult {
    SourceMap sources;
    DiagnosticList diagnostics;
    TokenList tokens;
}

fn LexResult lex_text(String text) {
    LexResult result = {
        .sources     = c3slc::create_source_map(mem),
        .diagnostics = c3slc::create_diagnostic_list(mem),
    };
    SourceId source = c3slc::add_source(&result.sources, "test.c3sl", text);
    result.tokens = syntax::lex_source(
        allocator:   mem,
        sources:     &result.sources,
        source:      source,
        diagnostics: &result.diagnostics,
    );
    return result;
}

fn void destroy_lex_result(LexResult* result) {
    syntax::destroy_token_list(&result.tokens);
    c3slc::destroy_diagnostic_list(&result.diagnostics);
    c3slc::destroy_source_map(&result.sources);
}

fn void expect_kinds(String text, TokenKind[] expected) {
    LexResult result = lex_text(text);
    defer destroy_lex_result(&result);
    assert(result.diagnostics.error_count == 0, "'%s' has a lexical error", text);
    sz token_count = result.tokens.tokens.len() - 1;
    assert(token_count == (sz)expected.len, "'%s' has %d tokens, not %d", text, token_count, expected.len);
    foreach (index, kind : expected) {
        TokenKind actual = result.tokens.tokens[index].kind;
        assert(actual == kind, "token %d of '%s' is %s, not %s", index, text, actual, kind);
    }
    assert(result.tokens.tokens[expected.len].kind == EOF);
}

fn void expect_error(String text, String message_part, SourcePosition expected) {
    LexResult result = lex_text(text);
    defer destroy_lex_result(&result);
    assert(result.diagnostics.error_count == 1, "'%s' has %d errors, not 1", text, result.diagnostics.error_count);
    Diagnostic diagnostic = result.diagnostics.items[0];
    String message = diagnostic.message;
    assert(message.contains(message_part), "the message '%s' does not contain '%s'", message, message_part);
    SourcePosition position = c3slc::position_of(&result.sources, diagnostic.span.source, diagnostic.span.offset);
    assert(
        position.line == expected.line && position.column == expected.column,
        "the error is at %d:%d, not %d:%d", position.line, position.column, expected.line, expected.column);
}
