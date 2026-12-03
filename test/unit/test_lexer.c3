module c3slc_test;
import c3slc, c3slc::syntax @public;

fn void test_identifier_classes() @test {
    expect_kinds("foo Foo FOO _bar $x $X $Xy $$line $$LINE @attr @Attr #expr", {
        IDENT, TYPE_IDENT, CONST_IDENT, IDENT, CT_IDENT, CT_CONST_IDENT, CT_TYPE_IDENT,
        CT_BUILTIN, CT_BUILTIN_CONST, AT_IDENT, AT_TYPE_IDENT, HASH_IDENT,
    });
}

fn void test_keywords_and_contextual_words() @test {
    expect_kinds("fn struct uint ulong tlocal constset attrmacro $if $Typeof excuse", {
        FN, STRUCT, UINT, ULONG, TLOCAL, CONSTSET, ATTRMACRO, CT_IF, CT_TYPEOF, IDENT,
    });
}

fn void test_vector_type_tokens() @test {
    expect_kinds("float[<3>] v;", { FLOAT, LVEC, INTEGER, RVEC, IDENT, SEMICOLON });
}

fn void test_integer_literals() @test {
    expect_kinds("1 0x1F 0b1010 0o17 1_000 2u 3UL 4ll", {
        INTEGER, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER, INTEGER,
    });
}

fn void test_real_literals() @test {
    expect_kinds("1.5 1e3 2.5f 0x1.8p3 3.0d 1e-2", { REAL, REAL, REAL, REAL, REAL, REAL });
}

fn void test_range_is_not_a_real() @test {
    expect_kinds("1..2", { INTEGER, DOT_DOT, INTEGER });
}

fn void test_string_char_and_byte_literals() @test {
    expect_kinds("\"a\\n\" 'x' 'ab' `raw``tick` x\"0A ff\" b64\"QUJD\"", {
        STRING, CHAR_LITERAL, CHAR_LITERAL, RAW_STRING, BYTES, BYTES,
    });
}

fn void test_comments_and_doc_contracts_are_skipped() @test {
    expect_kinds("a /* x /* nested */ y */ b // tail\n<* doc *> c", { IDENT, IDENT, IDENT });
}

fn void test_longest_punctuator_wins() @test {
    expect_kinds("a--b x>>=1 s+++=t a?:b m::n", {
        IDENT, MINUS_MINUS, IDENT, IDENT, SHR_ASSIGN, INTEGER, IDENT, CT_CONCAT_ASSIGN, IDENT,
        IDENT, ELVIS, IDENT, IDENT, SCOPE, IDENT,
    });
}

fn void test_shebang_line_is_skipped() @test {
    expect_kinds("#!/usr/bin/env c3\nfoo", { IDENT });
}

fn void test_unterminated_string_reports_its_start() @test {
    expect_error("x = \"abc\ny", "closing quote", { 1, 5 });
}

fn void test_invalid_number_suffix_rejected() @test {
    expect_error("12abc", "number suffix", { 1, 3 });
}

fn void test_hex_float_without_exponent_rejected() @test {
    expect_error("0x1.8", "'p' exponent", { 1, 1 });
}

fn void test_char_literal_byte_count_checked() @test {
    expect_error("'abc'", "not 3", { 1, 1 });
}

fn void test_invalid_escape_rejected() @test {
    expect_error("\"\\q\"", "escape sequence", { 1, 2 });
}

fn void test_underscore_only_name_rejected() @test {
    expect_error("x ___", "not a valid identifier", { 1, 3 });
}

fn void test_non_ascii_only_in_comments_and_literals() @test {
    expect_error("a \u00e9", "outside ASCII", { 1, 3 });
    expect_kinds("// \u00e9\n\"\u00e9\"", { STRING });
}

fn void test_unclosed_block_comment_is_a_warning() @test {
    LexResult result = lex_text("a /* b");
    defer destroy_lex_result(&result);
    assert(result.diagnostics.error_count == 0);
    assert(result.diagnostics.items.len() == 1);
    assert(result.diagnostics.items[0].severity == WARNING);
    assert(result.tokens.tokens.len() == 2);
}
