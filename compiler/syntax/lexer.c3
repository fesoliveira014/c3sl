module c3slc::syntax @private;
import std::collections::list;
import c3slc;

const uint MAX_IDENTIFIER_LENGTH = 127;

enum NameClass {
    INVALID,
    LOWER,
    CONSTANT,
    TYPE,
}

struct Lexer {
    String text;
    uint offset;
    TokenList* out;
    DiagnosticList* diagnostics;
}

<* Split one source file into tokens. The last token is EOF.
   Each lexical error is a diagnostic; the lexer then continues after the bad text.
   @param allocator : "Allocator for the token storage."
   @param [&in] sources : "The map that holds the file. The tokens refer to its text."
   @param source : "The file to split."
   @param [&inout] diagnostics : "The list that receives the lexical errors."
   @return "The tokens. Free them with destroy_token_list." *>
fn TokenList lex_source(Allocator allocator, SourceMap* sources, SourceId source, DiagnosticList* diagnostics) {
    TokenList list = { .source = source, .text = c3slc::source_file(sources, source).text };
    list.tokens.init(allocator);
    Lexer lexer = { .text = list.text, .out = &list, .diagnostics = diagnostics };
    lexer.run();
    return list;
}

fn void Lexer.run(&self) {
    if (self.text.starts_with("#!")) self.skip_line();
    while (true) {
        self.skip_trivia();
        if (self.offset >= self.text.len) break;
        self.lex_token();
    }
    self.emit(EOF, self.offset);
}

fn char Lexer.peek(&self, uint ahead = 0) {
    usz index = (usz)self.offset + ahead;
    return index < self.text.len ? self.text[index] : '\0';
}

fn bool Lexer.at_end(&self) => self.offset >= self.text.len;

fn void Lexer.emit(&self, TokenKind kind, uint start) {
    self.out.tokens.push({ .kind = kind, .offset = start, .length = self.offset - start });
}

fn void Lexer.error(&self, uint start, uint end, String message, args...) @format(3) {
    SourceSpan span = { .source = self.out.source, .offset = start, .length = end - start };
    c3slc::report_error(self.diagnostics, span, message, ...args);
}

fn void Lexer.skip_line(&self) {
    while (!self.at_end() && self.peek() != '\n') self.offset++;
}

fn void Lexer.skip_trivia(&self) {
    while (!self.at_end()) {
        char c = self.peek();
        switch {
            case c == ' ' || c == '\t' || c == '\r' || c == '\n':
                self.offset++;
            case c == '/' && self.peek(1) == '/':
                self.skip_line();
            case c == '/' && self.peek(1) == '*':
                self.skip_block_comment();
            case c == '<' && self.peek(1) == '*':
                self.skip_doc_contract();
            default:
                return;
        }
    }
}

fn void Lexer.skip_block_comment(&self) {
    uint start = self.offset;
    uint depth = 0;
    while (!self.at_end()) {
        if (self.peek() == '/' && self.peek(1) == '*') {
            depth++;
            self.offset += 2;
        } else if (self.peek() == '*' && self.peek(1) == '/') {
            depth--;
            self.offset += 2;
            if (depth == 0) return;
        } else {
            self.offset++;
        }
    }
    SourceSpan span = { .source = self.out.source, .offset = start, .length = 2 };
    c3slc::report(
        self.diagnostics, WARNING, span,
        "the block comment has no closing '*/', so it ends at the end of the file");
}

fn void Lexer.skip_doc_contract(&self) {
    uint start = self.offset;
    self.offset += 2;
    while (!self.at_end()) {
        if (self.peek() == '*' && self.peek(1) == '>') {
            self.offset += 2;
            return;
        }
        self.offset++;
    }
    self.error(start, start + 2, "the doc contract has no closing '*>'");
}

fn void Lexer.lex_token(&self) {
    uint start = self.offset;
    char c = self.peek();
    switch {
        case c == 'x' && is_quote(self.peek(1)):
            self.lex_bytes(start, 1, true);
        case c == 'b' && self.peek(1) == '6' && self.peek(2) == '4' && is_quote(self.peek(3)):
            self.lex_bytes(start, 3, false);
        case c.is_alpha() || c == '_':
            self.lex_name(start);
        case c.is_digit():
            self.lex_number(start);
        case c == '"':
            self.lex_quoted(start, '"', STRING);
        case c == '\'':
            self.lex_quoted(start, '\'', CHAR_LITERAL);
        case c == '`':
            self.lex_raw_string(start);
        case c == '$':
            self.lex_dollar(start);
        case c == '@':
            self.lex_sigil(start: start, lower_kind: AT_IDENT, type_kind: AT_TYPE_IDENT, alone: AT);
        case c == '#':
            self.lex_sigil(start: start, lower_kind: HASH_IDENT, type_kind: TokenKind.EOF, alone: HASH);
        case c >= 0x80:
            self.offset++;
            while (!self.at_end() && (self.peek() & 0xC0) == 0x80) self.offset++;
            self.error(start, self.offset, "a character outside ASCII is only allowed in a comment or a literal");
        default:
            self.lex_punctuator(start);
    }
}

fn NameClass Lexer.scan_name(&self) {
    uint start = self.offset;
    while (self.peek() == '_') self.offset++;
    char first = self.peek();
    NameClass class = INVALID;
    if (first.is_lower()) {
        class = LOWER;
    } else if (first.is_upper()) {
        class = CONSTANT;
    }
    while (is_name_char(self.peek())) {
        if (class == CONSTANT && self.peek().is_lower()) class = TYPE;
        self.offset++;
    }
    if (self.offset - start > MAX_IDENTIFIER_LENGTH) {
        self.error(start, self.offset, "an identifier has at most %d characters", MAX_IDENTIFIER_LENGTH);
    }
    return class;
}

fn void Lexer.lex_name(&self, uint start) {
    NameClass class = self.scan_name();
    switch (class) {
        case INVALID:
            self.error(start, self.offset, "'%s' is not a valid identifier", self.text[start:self.offset - start]);
            self.emit(IDENT, start);
        case LOWER:
            TokenKind? keyword = find_spelling(&KEYWORDS, self.text[start:self.offset - start]);
            self.emit(@ok(keyword) ? keyword!! : IDENT, start);
        case CONSTANT:
            self.emit(CONST_IDENT, start);
        case TYPE:
            self.emit(TYPE_IDENT, start);
    }
}

fn void Lexer.lex_dollar(&self, uint start) {
    bool builtin = self.peek(1) == '$';
    self.offset += builtin ? 2 : 1;
    if (!is_name_start(self.peek())) {
        if (builtin) {
            self.error(start, self.offset, "'$$' must be followed by a name");
            self.emit(CT_BUILTIN, start);
            return;
        }
        self.emit(DOLLAR, start);
        return;
    }
    NameClass class = self.scan_name();
    if (builtin) {
        switch (class) {
            case LOWER: self.emit(CT_BUILTIN, start);
            case CONSTANT: self.emit(CT_BUILTIN_CONST, start);
            default:
                String name = self.text[start:self.offset - start];
                self.error(start, self.offset, "'%s' is not a valid compile-time built-in", name);
                self.emit(CT_BUILTIN, start);
        }
        return;
    }
    TokenKind? keyword = find_spelling(&CT_KEYWORDS, self.text[start:self.offset - start]);
    if (@ok(keyword)) {
        self.emit(keyword!!, start);
        return;
    }
    switch (class) {
        case LOWER: self.emit(CT_IDENT, start);
        case CONSTANT: self.emit(CT_CONST_IDENT, start);
        case TYPE: self.emit(CT_TYPE_IDENT, start);
        case INVALID:
            self.error(start, self.offset, "'%s' is not a valid identifier", self.text[start:self.offset - start]);
            self.emit(CT_IDENT, start);
    }
}

<* An `@` or `#` sigil. `type_kind` is EOF when the sigil takes no type name. *>
fn void Lexer.lex_sigil(&self, uint start, TokenKind lower_kind, TokenKind type_kind, TokenKind alone) {
    uint after_sigil = start + 1;
    self.offset = after_sigil;
    if (!is_name_start(self.peek())) {
        self.emit(alone, start);
        return;
    }
    NameClass class = self.scan_name();
    if (class == LOWER) {
        self.emit(lower_kind, start);
    } else if (class == TYPE && type_kind != TokenKind.EOF) {
        self.emit(type_kind, start);
    } else {
        self.offset = after_sigil;
        self.emit(alone, start);
    }
}

fn void Lexer.lex_punctuator(&self, uint start) {
    String rest = self.text[start..];
    foreach (entry : PUNCTUATORS) {
        if (rest.starts_with(entry.text)) {
            self.offset += (uint)entry.text.len;
            self.emit(entry.kind, start);
            return;
        }
    }
    self.offset++;
    self.error(start, self.offset, "the character '%c' is not valid here", self.text[start]);
}

fn void Lexer.lex_number(&self, uint start) {
    char base_char = self.peek(1) | 0x20;
    bool prefixed = self.peek() == '0' && (base_char == 'x' || base_char == 'b' || base_char == 'o');
    bool real = false;
    if (prefixed) {
        self.offset += 2;
        switch (base_char) {
            case 'x':
                self.scan_digits(start, &is_hex_digit);
                if (self.peek() == '.' && is_hex_digit(self.peek(1))) {
                    self.offset++;
                    self.scan_digits(start, &is_hex_digit);
                    real = true;
                    if ((self.peek() | 0x20) != 'p') {
                        self.error(start, self.offset, "a hexadecimal float needs a 'p' exponent");
                    }
                }
                if ((self.peek() | 0x20) == 'p') {
                    real = true;
                    self.scan_exponent(start);
                }
            case 'b':
                self.scan_digits(start, &is_binary_digit);
            default:
                self.scan_digits(start, &is_octal_digit);
        }
    } else {
        self.scan_digits(start, &is_decimal_digit);
        if (self.peek() == '.' && self.peek(1).is_digit()) {
            self.offset++;
            self.scan_digits(start, &is_decimal_digit);
            real = true;
        }
        if ((self.peek() | 0x20) == 'e') {
            real = true;
            self.scan_exponent(start);
        }
    }
    self.scan_number_suffix(real);
    if (is_name_char(self.peek())) {
        uint suffix_start = self.offset;
        while (is_name_char(self.peek())) self.offset++;
        String suffix = self.text[suffix_start:self.offset - suffix_start];
        self.error(suffix_start, self.offset, "'%s' is not a valid number suffix", suffix);
    }
    self.emit(real ? REAL : INTEGER, start);
}

alias DigitTest = fn bool(char);

fn void Lexer.scan_digits(&self, uint start, DigitTest is_digit_of_base) {
    uint digits_start = self.offset;
    if (self.peek() == '_') {
        self.error(start, self.offset + 1, "a number cannot have '_' before its first digit");
    }
    if (!is_digit_of_base(self.peek())) {
        self.error(start, self.offset, "the number has no digits");
        return;
    }
    while (is_digit_of_base(self.peek()) || self.peek() == '_') self.offset++;
    if (self.text[self.offset - 1] == '_') {
        self.error(digits_start, self.offset, "a number cannot end with '_'");
    }
}

fn void Lexer.scan_exponent(&self, uint start) {
    self.offset++;
    if (self.peek() == '+' || self.peek() == '-') self.offset++;
    if (!self.peek().is_digit()) {
        self.error(start, self.offset, "the exponent has no digits");
        return;
    }
    while (self.peek().is_digit()) self.offset++;
}

fn void Lexer.scan_number_suffix(&self, bool real) {
    char c = self.peek() | 0x20;
    if (real) {
        if (c == 'f' || c == 'd') self.offset++;
        return;
    }
    if (c == 'u') {
        self.offset++;
        c = self.peek() | 0x20;
    }
    if (c == 'l') {
        self.offset++;
        if ((self.peek() | 0x20) == 'l') self.offset++;
    }
}

<* A string or a character literal, which cannot span lines. *>
fn void Lexer.lex_quoted(&self, uint start, char quote, TokenKind kind) {
    self.offset++;
    uint byte_count = 0;
    while (true) {
        if (self.at_end() || self.peek() == '\n') {
            String what = kind == STRING ? "string" : "character literal";
            self.error(start, self.offset, "the %s has no closing quote", what);
            self.emit(kind, start);
            return;
        }
        char c = self.peek();
        if (c == quote) break;
        if (c == '\\') {
            byte_count += self.scan_escape();
        } else {
            if (c < 0x20) {
                self.error(self.offset, self.offset + 1, "a control character must be written as an escape sequence");
            }
            self.offset++;
            byte_count++;
        }
    }
    self.offset++;
    bool valid_size = byte_count == 1 || byte_count == 2 || byte_count == 4 || byte_count == 8 || byte_count == 16;
    if (kind == CHAR_LITERAL && !valid_size) {
        self.error(start, self.offset, "a character literal holds 1, 2, 4, 8, or 16 bytes, not %d", byte_count);
    }
    self.emit(kind, start);
}

<* Scan one escape sequence and return the number of bytes it stands for. *>
fn uint Lexer.scan_escape(&self) {
    uint start = self.offset;
    char c = self.peek(1);
    self.offset += 2;
    switch (c) {
        case '0': case 'a': case 'b': case 'e': case 'f': case 'n':
        case 'r': case 't': case 'v': case '\\': case '\'': case '"':
            return 1;
        case 'x':
            self.scan_hex_escape(start, 2);
            return 1;
        case 'u':
            self.scan_hex_escape(start, 4);
            return 2;
        case 'U':
            self.scan_hex_escape(start, 8);
            return 4;
        default:
            if (c == '\n' || c == '\0') self.offset--;
            self.error(start, self.offset, "'%s' is not a valid escape sequence", self.text[start:self.offset - start]);
            return 1;
    }
}

fn void Lexer.scan_hex_escape(&self, uint start, uint digit_count) {
    for (uint i = 0; i < digit_count; i++) {
        if (!is_hex_digit(self.peek())) {
            self.error(start, self.offset, "the escape sequence needs %d hexadecimal digits", digit_count);
            return;
        }
        self.offset++;
    }
}

fn void Lexer.lex_raw_string(&self, uint start) {
    self.offset++;
    while (!self.at_end()) {
        if (self.peek() == '`') {
            if (self.peek(1) != '`') {
                self.offset++;
                self.emit(RAW_STRING, start);
                return;
            }
            self.offset++;
        }
        self.offset++;
    }
    self.error(start, start + 1, "the raw string has no closing '`'");
    self.emit(RAW_STRING, start);
}

fn void Lexer.lex_bytes(&self, uint start, uint prefix_length, bool hex) {
    self.offset += prefix_length;
    char quote = self.peek();
    self.offset++;
    uint digit_count = 0;
    while (true) {
        if (self.at_end() || (quote == '"' && self.peek() == '\n')) {
            self.error(start, self.offset, "the byte literal has no closing quote");
            self.emit(BYTES, start);
            return;
        }
        char c = self.peek();
        if (c == quote) break;
        bool valid = hex ? is_hex_digit(c) : is_base64_char(c);
        if (valid) {
            digit_count++;
        } else if (!c.is_space()) {
            String encoding = hex ? "hexadecimal" : "Base64";
            self.error(self.offset, self.offset + 1, "'%c' is not valid in a %s byte literal", c, encoding);
        }
        self.offset++;
    }
    self.offset++;
    if (hex && digit_count % 2 != 0) {
        self.error(start, self.offset, "a hexadecimal byte literal needs an even number of digits");
    }
    self.emit(BYTES, start);
}

fn bool is_quote(char c) => c == '"' || c == '\'' || c == '`';
fn bool is_name_start(char c) => c.is_alpha() || c == '_';
fn bool is_name_char(char c) => c.is_alnum() || c == '_';
fn bool is_decimal_digit(char c) => c.is_digit();
fn bool is_hex_digit(char c) => c.is_xdigit();
fn bool is_binary_digit(char c) => c == '0' || c == '1';
fn bool is_octal_digit(char c) => c >= '0' && c <= '7';
fn bool is_base64_char(char c) => c.is_alnum() || c == '+' || c == '/' || c == '=';
