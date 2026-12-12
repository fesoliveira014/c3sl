module c3slc::syntax @private;
import std::collections::list;
import c3slc;

faultdef SYNTAX_ERROR;

<* The deepest nesting of statements, expressions, and types that the parser accepts. Each link of a chain of
   operators, member accesses, indexes, or calls counts as one level (language, section 12). *>
const uint MAX_NESTING = 4096;

struct Parser {
    SyntaxTree* tree;
    Token[] tokens;
    uint pos;
    DiagnosticList* diagnostics;
    List{uint} scratch;
    bool parse_bodies;
    bool defer_body_errors;
    uint module_index;
    uint depth;
}

<* Lex and parse one source file.
   Each syntax error is a diagnostic. The parser then skips the declaration and continues.
   A declaration that c3sl does not support is kept as a HOST_ONLY declaration with its name.
   @param allocator : "Allocator for the tokens and the nodes."
   @param [&in] sources : "The map that holds the file."
   @param source : "The file to parse."
   @param [&inout] diagnostics : "The list that receives the lexical and syntax errors."
   @param parse_bodies : "Parse function bodies. When false, the parser records where each body starts."
   @param defer_body_errors : "Keep a syntax error in a function body on the tree, for a shared `.c3` file."
   @return "The tree. Free it with destroy_syntax_tree." *>
fn SyntaxTree parse_source(
    Allocator allocator,
    SourceMap* sources,
    SourceId source,
    DiagnosticList* diagnostics,
    bool parse_bodies,
    bool defer_body_errors = false,
) {
    SyntaxTree tree;
    TokenList tokens = lex_source(allocator: allocator, sources: sources, source: source, diagnostics: diagnostics);
    init_syntax_tree(&tree, allocator, tokens);
    Parser parser = {
        .tree         = &tree,
        .tokens       = tree.tokens.tokens.array_view(),
        .diagnostics  = diagnostics,
        .parse_bodies      = parse_bodies,
        .defer_body_errors = defer_body_errors,
    };
    parser.scratch.init(allocator);
    defer parser.scratch.free();
    parser.parse_file();
    return tree;
}

// --- Tokens ---

fn TokenKind Parser.kind(&self, uint ahead = 0) {
    uint index = self.pos + ahead;
    if (index >= self.tokens.len) return EOF;
    return self.tokens[index].kind;
}

fn TokenKind Parser.kind_at(&self, uint index) {
    if (index >= self.tokens.len) return EOF;
    return self.tokens[index].kind;
}

fn bool Parser.at(&self, TokenKind kind) => self.kind() == kind;

fn TokenIndex Parser.advance(&self) {
    TokenIndex index = (TokenIndex)self.pos;
    if (self.kind() != EOF) self.pos++;
    return index;
}

fn bool Parser.accept(&self, TokenKind kind) {
    if (!self.at(kind)) return false;
    self.advance();
    return true;
}

fn String Parser.current_text(&self) {
    if (self.at(EOF)) return "the end of the file";
    return self.tree.text((TokenIndex)self.pos);
}

<* Go one level deeper into the nesting of statements, expressions, and types. Leave it with `self.depth--`.
   @return "Nothing, or SYNTAX_ERROR past MAX_NESTING levels." *>
fn void? Parser.enter(&self) {
    if (self.depth >= MAX_NESTING) {
        SourceSpan span = self.tree.span((TokenIndex)self.pos);
        c3slc::report_error(self.diagnostics, span, "the code nests deeper than %d levels", MAX_NESTING);
        return SYNTAX_ERROR~;
    }
    self.depth++;
}

<* Report a syntax error at the current token. *>
fn void? Parser.fail(&self, String message, args...) @format(1) {
    String text = string::tformat(message, ...args);
    SourceSpan span = self.tree.span((TokenIndex)self.pos);
    if (self.at(EOF)) {
        c3slc::report_error(self.diagnostics, span, "%s, but the file ends", text);
    } else {
        c3slc::report_error(self.diagnostics, span, "%s, found '%s'", text, self.current_text());
    }
    return SYNTAX_ERROR~;
}

fn TokenIndex? Parser.expect(&self, TokenKind kind, String what) {
    if (!self.at(kind)) {
        self.fail("expected %s", what)!;
    }
    return self.advance();
}

fn TokenIndex? Parser.expect_name(&self, String what) {
    switch (self.kind()) {
        case IDENT:
        case CONST_IDENT:
        case TYPE_IDENT:
            return self.advance();
        default:
            self.fail("expected %s", what)!;
            unreachable();
    }
}

// --- Nodes ---

fn ExprId Parser.add_expr(&self, Expr expr) {
    self.tree.exprs.push(expr);
    return (ExprId)(self.tree.exprs.len() - 1);
}

fn TypeRefId Parser.add_type(&self, TypeRef type) {
    self.tree.types.push(type);
    return (TypeRefId)(self.tree.types.len() - 1);
}

fn StmtId Parser.add_stmt(&self, Stmt stmt) {
    self.tree.stmts.push(stmt);
    return (StmtId)(self.tree.stmts.len() - 1);
}

fn ParamId Parser.add_param(&self, Param param) {
    self.tree.params.push(param);
    return (ParamId)(self.tree.params.len() - 1);
}

fn MemberId Parser.add_member(&self, Member member) {
    self.tree.members.push(member);
    return (MemberId)(self.tree.members.len() - 1);
}

fn AttrId Parser.add_attribute(&self, Attribute attribute) {
    self.tree.attributes.push(attribute);
    return (AttrId)(self.tree.attributes.len() - 1);
}

fn uint Parser.mark(&self) => (uint)self.scratch.len();

macro void Parser.push_id(&self, id) {
    self.scratch.push((uint)id);
}

<* Move the ids pushed since `mark` into the tree, and return their range. *>
fn IdRange Parser.take_list(&self, uint mark) {
    IdRange range = { .start = (uint)self.tree.lists.len(), .count = (uint)self.scratch.len() - mark };
    self.tree.lists.push_all(self.scratch.array_view()[mark..]);
    self.scratch.size = mark;
    return range;
}

// --- Skipping ---

<* Skip one declaration from the current token: up to a `;` outside brackets, or up to the `}` that
   closes the first outer brace (and a `;` after it). After a `=` or `=>` outside brackets, only `;` ends it. *>
fn void Parser.skip_declaration(&self) {
    int depth = 0;
    bool has_value = false;
    while (!self.at(EOF)) {
        TokenKind kind = self.kind();
        self.advance();
        switch (kind) {
            case ASSIGN:
            case IMPLIES:
                if (depth == 0) has_value = true;
            case LPAREN:
            case LBRACKET:
            case LBRACE:
            case LVEC:
                depth++;
            case RPAREN:
            case RBRACKET:
            case RVEC:
                if (depth > 0) depth--;
            case RBRACE:
                if (depth > 0) depth--;
                if (depth == 0 && !has_value) {
                    self.accept(SEMICOLON);
                    return;
                }
            case SEMICOLON:
                if (depth == 0) return;
            default:
                break;
        }
    }
}

<* Skip a bracketed group that starts at the current token. *>
fn void? Parser.skip_group(&self) {
    TokenKind open = self.kind();
    TokenKind close;
    switch (open) {
        case LPAREN: close = RPAREN;
        case LBRACE: close = RBRACE;
        case LBRACKET: close = RBRACKET;
        case LVEC: close = RVEC;
        default: self.fail("expected '(', '{' or '['")!;
    }
    int depth = 0;
    while (!self.at(EOF)) {
        TokenKind kind = self.advance_kind();
        if (kind == open) depth++;
        if (kind == close) {
            depth--;
            if (depth == 0) return;
        }
    }
    self.fail("expected the closing bracket")!;
}

fn TokenKind Parser.advance_kind(&self) {
    TokenKind kind = self.kind();
    self.advance();
    return kind;
}

<* The index after a bracketed group that starts at `index`, or the token count when it does not close. *>
fn uint Parser.group_end(&self, uint index) {
    int depth = 0;
    uint at = index;
    while (at < self.tokens.len) {
        switch (self.kind_at(at)) {
            case LPAREN:
            case LBRACE:
            case LBRACKET:
            case LVEC:
                depth++;
            case RPAREN:
            case RBRACE:
            case RBRACKET:
            case RVEC:
                depth--;
                if (depth == 0) return at + 1;
            case EOF:
                return (uint)self.tokens.len;
            default:
                break;
        }
        at++;
    }
    return (uint)self.tokens.len;
}

// --- Types ---

fn bool is_builtin_type(TokenKind kind) {
    switch (kind) {
        case ANY:
        case BFLOAT:
        case BOOL:
        case CHAR:
        case DOUBLE:
        case FAULT:
        case FLOAT:
        case FLOAT16:
        case FLOAT128:
        case ICHAR:
        case INT:
        case INT128:
        case IPTR:
        case LONG:
        case SHORT:
        case SZ:
        case TYPEID:
        case UINT:
        case UINT128:
        case ULONG:
        case UNTYPEDLIST:
        case UPTR:
        case USHORT:
        case USZ:
        case VOID:
            return true;
        default:
            return false;
    }
}

<* The index after the type that starts at `index`, if a type starts there. Builds no nodes. *>
fn uint? Parser.scan_type(&self, uint index) {
    uint at = index;
    TokenKind kind = self.kind_at(at);
    bool named = false;
    switch {
        case is_builtin_type(kind):
        case kind == CT_TYPE_IDENT:
            at++;
        case kind == TYPE_IDENT:
            at++;
            named = true;
        case kind == IDENT:
            while (self.kind_at(at) == IDENT && self.kind_at(at + 1) == SCOPE) at += 2;
            if (self.kind_at(at) != TYPE_IDENT) return NOT_FOUND~;
            at++;
            named = true;
        case kind == CT_TYPEOF || kind == CT_TYPEFROM:
            at++;
            if (self.kind_at(at) != LPAREN) return NOT_FOUND~;
            at = self.group_end(at);
        default:
            return NOT_FOUND~;
    }
    if (named && self.kind_at(at) == LBRACE) at = self.group_end(at);
    while (true) {
        switch (self.kind_at(at)) {
            case STAR:
            case QUESTION:
                at++;
            case LBRACKET:
            case LVEC:
                at = self.group_end(at);
            default:
                return at;
        }
    }
}

fn bool Parser.starts_type(&self) {
    if (catch self.scan_type(self.pos)) return false;
    return true;
}

fn Name? Parser.parse_path_name(&self) {
    TokenIndex first = (TokenIndex)self.pos;
    while (self.at(IDENT) && self.kind(1) == SCOPE) {
        self.advance();
        self.advance();
    }
    switch (self.kind()) {
        case IDENT:
        case CONST_IDENT:
        case TYPE_IDENT:
        case AT_IDENT:
        case AT_TYPE_IDENT:
            TokenIndex last = self.advance();
            return { .first = first, .last = last };
        default:
            self.fail("expected a name")!;
            unreachable();
    }
}

<* A type. `generic_args` is false where a `{` after the type starts a body. *>
fn TypeRefId? Parser.parse_type(&self, bool generic_args = true) {
    self.enter()!;
    defer self.depth--;
    TypeRefId type;
    TokenIndex token = (TokenIndex)self.pos;
    TokenKind kind = self.kind();
    switch {
        case is_builtin_type(kind):
            self.advance();
            type = self.add_type({ .kind = BUILTIN, .token = token });
        case kind == CT_TYPE_IDENT:
            self.advance();
            type = self.add_type({ .kind = CT_NAMED, .token = token });
        case kind == TYPE_IDENT || (kind == IDENT && self.kind(1) == SCOPE):
            Name name = self.parse_path_name()!;
            if (self.tree.token(name.last).kind != TYPE_IDENT) {
                SourceSpan span = self.tree.span(name.last);
                String found = self.tree.text(name.last);
                c3slc::report_error(self.diagnostics, span, "expected a type name, found '%s'", found);
                return SYNTAX_ERROR~;
            }
            IdRange args;
            if (generic_args && self.at(LBRACE)) args = self.parse_generic_args()!;
            type = self.add_type({ .kind = NAMED, .token = name.last, .name = name, .args = args });
        case kind == CT_TYPEOF || kind == CT_TYPEFROM:
            self.advance();
            self.expect(LPAREN, "'('")!;
            ExprId value = self.parse_expr()!;
            self.expect(RPAREN, "')'")!;
            type = self.add_type({ .kind = TYPEOF, .token = token, .length = value });
        case kind == FN:
            return self.parse_function_type();
        default:
            self.fail("expected a type")!;
    }
    return self.parse_type_suffixes(type);
}

fn TypeRefId? Parser.parse_type_suffixes(&self, TypeRefId type) {
    uint links = 0;
    defer self.depth -= links;
    while (true) {
        TokenIndex token = (TokenIndex)self.pos;
        switch (self.kind()) {
            case STAR:
            case QUESTION:
            case LBRACKET:
            case LVEC:
                self.enter()!;
                links++;
            default:
                return type;
        }
        switch (self.kind()) {
            case STAR:
                self.advance();
                type = self.add_type({ .kind = POINTER, .token = token, .inner = type });
            case QUESTION:
                self.advance();
                type = self.add_type({ .kind = OPTIONAL, .token = token, .inner = type });
            case LBRACKET:
                self.advance();
                if (self.accept(RBRACKET)) {
                    type = self.add_type({ .kind = SLICE, .token = token, .inner = type });
                } else if (self.at(STAR) && self.kind(1) == RBRACKET) {
                    self.advance();
                    self.advance();
                    type = self.add_type({ .kind = INFERRED_ARRAY, .token = token, .inner = type });
                } else {
                    ExprId length = self.parse_expr()!;
                    self.expect(RBRACKET, "']'")!;
                    type = self.add_type({ .kind = ARRAY, .token = token, .inner = type, .length = length });
                }
            case LVEC:
                self.advance();
                if (self.at(STAR) && self.kind(1) == RVEC) {
                    self.advance();
                    self.advance();
                    type = self.add_type({ .kind = INFERRED_VECTOR, .token = token, .inner = type });
                } else {
                    ExprId length = self.parse_expr()!;
                    self.expect(RVEC, "'>]'")!;
                    type = self.add_type({ .kind = VECTOR, .token = token, .inner = type, .length = length });
                }
            default:
                return type;
        }
    }
}

fn TypeRefId? Parser.parse_function_type(&self) {
    TokenIndex token = self.advance();
    TypeRefId result = self.parse_type()!;
    IdRange params = self.parse_params()!;
    return self.add_type({ .kind = FUNCTION, .token = token, .inner = result, .args = params });
}

<* `{ arg, ... }` after a generic type or function name. An argument is a type or a constant expression. *>
fn IdRange? Parser.parse_generic_args(&self) {
    self.expect(LBRACE, "'{'")!;
    uint mark = self.mark();
    while (!self.at(RBRACE)) {
        self.push_id(self.parse_generic_arg()!);
        if (!self.accept(COMMA)) break;
    }
    self.expect(RBRACE, "'}' after the generic arguments")!;
    return self.take_list(mark);
}

fn ExprId? Parser.parse_generic_arg(&self) {
    uint? end = self.scan_type(self.pos);
    if (try end) {
        TokenKind after = self.kind_at(end);
        if (after == COMMA || after == RBRACE) {
            TokenIndex token = (TokenIndex)self.pos;
            TypeRefId type = self.parse_type()!;
            return self.add_expr({ .kind = TYPE, .token = token, .type = type });
        }
    }
    return self.parse_expr();
}

// --- Expressions ---

fn int binary_power(TokenKind kind) {
    switch (kind) {
        case STAR:
        case SLASH:
        case PERCENT:
            return 11;
        case SHL:
        case SHR:
            return 10;
        case AMP:
        case BAR:
        case CARET:
            return 9;
        case ELVIS:
        case QUESTION_QUESTION:
        case CT_QUESTION_QUESTION:
            return 8;
        case PLUS:
        case MINUS:
        case CT_CONCAT:
            return 7;
        case EQUAL:
        case NOT_EQUAL:
        case LESS:
        case LESS_EQUAL:
        case GREATER:
        case GREATER_EQUAL:
            return 6;
        case AND:
        case CT_AND:
            return 5;
        case OR:
        case CT_OR:
            return 4;
        default:
            return 0;
    }
}

fn bool is_assignment(TokenKind kind) {
    switch (kind) {
        case ASSIGN:
        case PLUS_ASSIGN:
        case MINUS_ASSIGN:
        case STAR_ASSIGN:
        case SLASH_ASSIGN:
        case PERCENT_ASSIGN:
        case AMP_ASSIGN:
        case BAR_ASSIGN:
        case CARET_ASSIGN:
        case SHL_ASSIGN:
        case SHR_ASSIGN:
        case CT_CONCAT_ASSIGN:
            return true;
        default:
            return false;
    }
}

fn ExprId? Parser.parse_expr(&self) {
    ExprId left = self.parse_ternary()!;
    TokenKind kind = self.kind();
    if (!is_assignment(kind)) return left;
    TokenIndex token = self.advance();
    self.enter()!;
    defer self.depth--;
    ExprId right = self.parse_expr()!;
    return self.add_expr({ .kind = ASSIGN, .op = kind, .token = token, .a = left, .b = right });
}

fn ExprId? Parser.parse_ternary(&self) {
    ExprId condition = self.parse_binary(4)!;
    if (!self.at(QUESTION)) return condition;
    TokenIndex token = self.advance();
    self.enter()!;
    defer self.depth--;
    ExprId then_value = self.parse_expr()!;
    self.expect(COLON, "':' in the conditional expression")!;
    ExprId else_value = self.parse_ternary()!;
    return self.add_expr({
        .kind  = TERNARY,
        .op    = QUESTION,
        .token = token,
        .a     = condition,
        .b     = then_value,
        .c     = else_value,
    });
}

fn ExprId? Parser.parse_binary(&self, int min_power) {
    ExprId left = self.parse_unary()!;
    uint links = 0;
    defer self.depth -= links;
    while (true) {
        TokenKind kind = self.kind();
        int power = binary_power(kind);
        if (power == 0 || power < min_power) return left;
        TokenIndex token = self.advance();
        self.enter()!;
        links++;
        ExprId right = self.parse_binary(power + 1)!;
        self.check_operator_mix(token, kind, left);
        self.check_operator_mix(token, kind, right);
        left = self.add_expr({ .kind = BINARY, .op = kind, .token = token, .a = left, .b = right });
    }
}

<* The group of operators that C3 does not mix without parentheses, or 0. *>
fn int mix_group(TokenKind kind) {
    switch (kind) {
        case AMP:
        case BAR:
        case CARET:
            return 1;
        case EQUAL:
        case NOT_EQUAL:
        case LESS:
        case LESS_EQUAL:
        case GREATER:
        case GREATER_EQUAL:
            return 2;
        case SHL:
        case SHR:
            return 3;
        default:
            return 0;
    }
}

<* Report an operand that is a binary operation of the same group as `kind`, without parentheses, as `c3c`
   does. Only the same bitwise operator may repeat: `a & b & c`. *>
fn void Parser.check_operator_mix(&self, TokenIndex token, TokenKind kind, ExprId operand) {
    int group = mix_group(kind);
    if (group == 0) return;
    Expr* inner = self.tree.expr(operand);
    if (inner.kind != BINARY || mix_group(inner.op) != group) return;
    if (group == 1 && inner.op == kind) return;
    SourceSpan span = self.tree.span(token);
    String outer_text = self.tree.text(token);
    String inner_text = self.tree.text(inner.token);
    c3slc::report_error(
        self.diagnostics, span,
        "add parentheses: C3 does not combine '%s' and '%s' without them", inner_text, outer_text);
}

fn ExprId? Parser.parse_unary(&self) {
    self.enter()!;
    defer self.depth--;
    TokenKind kind = self.kind();
    switch (kind) {
        case MINUS:
        case PLUS:
        case BANG:
        case TILDE:
        case STAR:
        case AMP:
        case AND:
        case PLUS_PLUS:
        case MINUS_MINUS:
        case BANG_BANG:
            TokenIndex token = self.advance();
            ExprId operand = self.parse_unary()!;
            return self.add_expr({ .kind = UNARY, .op = kind, .token = token, .a = operand });
        case LPAREN:
            uint? end = self.scan_type(self.pos + 1);
            if (try end && self.kind_at(end) == RPAREN) {
                TokenIndex token = self.advance();
                TypeRefId type = self.parse_type()!;
                self.expect(RPAREN, "')' after the type of the cast")!;
                ExprId operand = self.parse_unary()!;
                return self.add_expr({ .kind = CAST, .token = token, .type = type, .a = operand });
            }
            return self.parse_postfix(self.parse_primary()!);
        default:
            return self.parse_postfix(self.parse_primary()!);
    }
}

fn ExprId? Parser.parse_primary(&self) {
    TokenIndex token = (TokenIndex)self.pos;
    TokenKind kind = self.kind();
    switch {
        case kind == INTEGER:
            self.advance();
            return self.add_expr({ .kind = INTEGER, .token = token });
        case kind == REAL:
            self.advance();
            return self.add_expr({ .kind = REAL, .token = token });
        case kind == CHAR_LITERAL:
            self.advance();
            return self.add_expr({ .kind = CHAR, .token = token });
        case kind == STRING || kind == RAW_STRING || kind == BYTES:
            self.advance();
            while (self.at(STRING) || self.at(RAW_STRING)) self.advance();
            return self.add_expr({ .kind = STRING, .token = token });
        case kind == TRUE || kind == FALSE:
            self.advance();
            return self.add_expr({ .kind = BOOL, .token = token });
        case kind == NULL:
            self.advance();
            return self.add_expr({ .kind = NULL, .token = token });
        case kind == CT_IDENT || kind == CT_CONST_IDENT || kind == CT_BUILTIN || kind == CT_BUILTIN_CONST:
            self.advance();
            return self.add_expr({ .kind = CT_NAME, .token = token });
        case kind == LPAREN:
            self.advance();
            ExprId inner = self.parse_expr()!;
            self.expect(RPAREN, "')'")!;
            return self.add_expr({ .kind = PAREN, .token = token, .a = inner });
        case kind == LBRACE:
            return self.parse_init_list();
        case self.starts_type():
            TypeRefId type = self.parse_type()!;
            return self.add_expr({ .kind = TYPE, .token = token, .type = type });
        case kind == IDENT || kind == CONST_IDENT || kind == AT_IDENT:
            Name name = self.parse_path_name()!;
            IdRange args;
            if (self.at(LBRACE) && self.kind_at((uint)name.last) == IDENT) args = self.parse_generic_args()!;
            return self.add_expr({ .kind = NAME, .token = name.last, .name = name, .list = args });
        case kind == CT_DEFINED || kind == CT_FEAT || kind == CT_STRINGIFY || kind == CT_EVAL
            || kind == CT_REFLECT || kind == CT_EMBED || kind == CT_VAARG:
            self.advance();
            IdRange args = self.parse_call_args()!;
            return self.add_expr({ .kind = CT_CALL, .op = kind, .token = token, .list = args });
        case kind == FN:
            self.fail("c3sl does not support lambda functions")!;
        default:
            self.fail("expected an expression")!;
    }
    unreachable();
}

fn ExprId? Parser.parse_postfix(&self, ExprId operand) {
    uint links = 0;
    defer self.depth -= links;
    while (true) {
        TokenIndex token = (TokenIndex)self.pos;
        TokenKind kind = self.kind();
        if (kind == LPAREN || kind == LBRACKET || kind == DOT || kind == SCOPE || kind == PLUS_PLUS
            || kind == MINUS_MINUS || kind == BANG || kind == BANG_BANG || kind == TILDE) {
            self.enter()!;
            links++;
        }
        switch (kind) {
            case LPAREN:
                IdRange args = self.parse_call_args()!;
                IdRange attributes = self.parse_attributes()!;
                operand = self.add_expr({
                    .kind       = CALL,
                    .token      = token,
                    .a          = operand,
                    .list       = args,
                    .attributes = attributes,
                });
            case LBRACKET:
                self.advance();
                ExprId start = NO_EXPR;
                if (!self.at(DOT_DOT) && !self.at(COLON)) start = self.parse_index_value()!;
                if (self.at(DOT_DOT) || self.at(COLON)) {
                    TokenKind separator = self.advance_kind();
                    ExprId end = NO_EXPR;
                    if (!self.at(RBRACKET)) end = self.parse_index_value()!;
                    self.expect(RBRACKET, "']'")!;
                    operand = self.add_expr({
                        .kind  = SLICE,
                        .op    = separator,
                        .token = token,
                        .a     = operand,
                        .b     = start,
                        .c     = end,
                    });
                } else {
                    self.expect(RBRACKET, "']'")!;
                    operand = self.add_expr({ .kind = INDEX, .token = token, .a = operand, .b = start });
                }
            case DOT:
                self.advance();
                TokenIndex member = self.expect_member_name()!;
                operand = self.add_expr({ .kind = MEMBER, .token = member, .a = operand });
            case SCOPE:
                if (self.tree.expr(operand).kind != TYPE) return operand;
                self.advance();
                TokenIndex member = self.expect_member_name()!;
                operand = self.add_expr({ .kind = TYPE_ACCESS, .token = member, .a = operand });
            case PLUS_PLUS:
            case MINUS_MINUS:
            case BANG:
            case BANG_BANG:
            case TILDE:
                self.advance();
                operand = self.add_expr({ .kind = POSTFIX, .op = kind, .token = token, .a = operand });
            default:
                return operand;
        }
    }
}

<* An index, or `^n` for the element `n` places from the end. *>
fn ExprId? Parser.parse_index_value(&self) {
    if (!self.at(CARET)) return self.parse_expr();
    TokenIndex token = self.advance();
    ExprId operand = self.parse_unary()!;
    return self.add_expr({ .kind = UNARY, .op = CARET, .token = token, .a = operand });
}

fn TokenIndex? Parser.expect_member_name(&self) {
    switch (self.kind()) {
        case IDENT:
        case CONST_IDENT:
        case TYPE_IDENT:
        case TYPEID:
            return self.advance();
        default:
            self.fail("expected a member name")!;
            unreachable();
    }
}

<* `( arg, ... )`. An argument is `name: value`, `...value`, or a value. *>
fn IdRange? Parser.parse_call_args(&self) {
    self.expect(LPAREN, "'('")!;
    uint mark = self.mark();
    while (!self.at(RPAREN)) {
        TokenIndex token = (TokenIndex)self.pos;
        ExprId arg;
        if ((self.at(IDENT) || self.at(CT_IDENT)) && self.kind(1) == COLON) {
            self.advance();
            self.advance();
            ExprId value = self.parse_expr()!;
            arg = self.add_expr({ .kind = NAMED_ARG, .token = token, .a = value });
        } else if (self.accept(ELLIPSIS)) {
            ExprId value = self.parse_expr()!;
            arg = self.add_expr({ .kind = SPLAT, .token = token, .a = value });
        } else {
            arg = self.parse_expr()!;
        }
        self.push_id(arg);
        if (!self.accept(COMMA)) break;
    }
    self.expect(RPAREN, "')' after the arguments")!;
    return self.take_list(mark);
}

<* `{ element, ... }`. An element is `.name = value`, `[index] = value`, `[first..last] = value`, a nested
   designator such as `[index].name = value`, or a value. *>
fn ExprId? Parser.parse_init_list(&self) {
    TokenIndex token = self.expect(LBRACE, "'{'")!;
    uint mark = self.mark();
    while (!self.at(RBRACE)) {
        ExprId element;
        if (self.at(DOT)) {
            element = self.parse_designator()!;
        } else if (self.at(LBRACKET)) {
            TokenIndex open = self.advance();
            ExprId index = self.parse_expr()!;
            ExprId end = NO_EXPR;
            if (self.accept(DOT_DOT)) end = self.parse_expr()!;
            self.expect(RBRACKET, "']'")!;
            ExprId value;
            if (end == NO_EXPR && (self.at(DOT) || self.at(LBRACKET))) {
                value = self.parse_designator_tail()!;
            } else {
                self.expect(ASSIGN, "'=' after the index")!;
                value = self.parse_expr()!;
            }
            element = self.add_expr({ .kind = INDEX_DESIGNATOR, .token = open, .a = index, .b = value, .c = end });
        } else {
            element = self.parse_expr()!;
        }
        self.push_id(element);
        if (!self.accept(COMMA)) break;
    }
    self.expect(RBRACE, "'}' after the initializer list")!;
    return self.add_expr({ .kind = INIT_LIST, .token = token, .list = self.take_list(mark) });
}

<* `.name = value`, `.name.inner = value`, `.name[index] = value`, or `.name` alone, which sets the member to true. *>
fn ExprId? Parser.parse_designator(&self) {
    self.expect(DOT, "'.'")!;
    TokenIndex name = self.expect_member_name()!;
    ExprId value = self.parse_designator_tail()!;
    return self.add_expr({ .kind = DESIGNATOR, .token = name, .a = value });
}

fn ExprId? Parser.parse_designator_tail(&self) {
    switch (self.kind()) {
        case DOT:
            return self.parse_designator();
        case LBRACKET:
            TokenIndex open = self.advance();
            ExprId index = self.parse_expr()!;
            self.expect(RBRACKET, "']'")!;
            ExprId value = self.parse_designator_tail()!;
            return self.add_expr({ .kind = INDEX_DESIGNATOR, .token = open, .a = index, .b = value });
        case ASSIGN:
            self.advance();
            return self.parse_expr();
        default:
            return NO_EXPR;
    }
}

// --- Statements ---

fn StmtId? Parser.parse_block(&self) {
    TokenIndex token = self.expect(LBRACE, "'{'")!;
    uint mark = self.mark();
    while (!self.at(RBRACE) && !self.at(EOF)) {
        self.push_id(self.parse_statement()!);
    }
    self.expect(RBRACE, "'}' at the end of the block")!;
    return self.add_stmt({ .kind = BLOCK, .token = token, .list = self.take_list(mark) });
}

<* `$if condition: statements [$else statements] $endif`. Each branch is a BLOCK statement, but `$if` makes
   no scope, as in C3. *>
fn StmtId? Parser.parse_ct_if(&self) {
    TokenIndex token = self.advance();
    ExprId condition = self.parse_expr()!;
    self.expect(COLON, "':' after the condition of '$if'")!;
    StmtId then_branch = self.parse_ct_branch(token)!;
    StmtId else_branch = NO_STMT;
    if (self.at(CT_ELSE)) else_branch = self.parse_ct_branch(self.advance())!;
    self.expect(CT_ENDIF, "'$endif' at the end of the '$if'")!;
    return self.add_stmt({
        .kind  = CT_IF,
        .token = token,
        .a     = condition,
        .body  = then_branch,
        .other = else_branch,
    });
}

fn StmtId? Parser.parse_ct_branch(&self, TokenIndex token) {
    uint mark = self.mark();
    while (!self.at(CT_ELSE) && !self.at(CT_ENDIF) && !self.at(EOF)) self.push_id(self.parse_statement()!);
    return self.add_stmt({ .kind = BLOCK, .token = token, .list = self.take_list(mark) });
}

fn TokenIndex Parser.parse_label(&self) {
    if (self.at(CONST_IDENT) && self.kind(1) == COLON) {
        TokenIndex label = self.advance();
        self.advance();
        return label;
    }
    return NO_TOKEN;
}

fn StmtId? Parser.parse_statement(&self) {
    self.enter()!;
    defer self.depth--;
    TokenIndex token = (TokenIndex)self.pos;
    switch (self.kind()) {
        case LBRACE:
            return self.parse_block();
        case SEMICOLON:
            self.advance();
            return self.add_stmt({ .kind = EMPTY, .token = token });
        case IF:
            return self.parse_if();
        case WHILE:
            self.advance();
            TokenIndex label = self.parse_label();
            ExprId condition = self.parse_condition()!;
            StmtId body = self.parse_statement()!;
            return self.add_stmt({ .kind = WHILE, .token = token, .label = label, .a = condition, .body = body });
        case DO:
            self.advance();
            TokenIndex label = self.parse_label();
            StmtId body = self.parse_statement()!;
            ExprId condition = NO_EXPR;
            if (self.accept(WHILE)) condition = self.parse_condition()!;
            self.expect(SEMICOLON, "';' after the 'do' statement")!;
            return self.add_stmt({ .kind = DO_WHILE, .token = token, .label = label, .a = condition, .body = body });
        case FOR:
            return self.parse_for();
        case FOREACH:
        case FOREACH_R:
            return self.parse_foreach();
        case SWITCH:
            return self.parse_switch();
        case RETURN:
            self.advance();
            ExprId value = NO_EXPR;
            if (!self.at(SEMICOLON)) value = self.parse_expr()!;
            self.expect(SEMICOLON, "';' after the return value")!;
            return self.add_stmt({ .kind = RETURN, .token = token, .a = value });
        case BREAK:
        case CONTINUE:
            StmtKind kind = self.at(BREAK) ? StmtKind.BREAK : StmtKind.CONTINUE;
            self.advance();
            TokenIndex label = NO_TOKEN;
            if (self.at(CONST_IDENT)) label = self.advance();
            self.expect(SEMICOLON, "';'")!;
            return self.add_stmt({ .kind = kind, .token = token, .label = label });
        case NEXTCASE:
            self.advance();
            ExprId value = NO_EXPR;
            TokenIndex target = NO_TOKEN;
            if (self.at(DEFAULT)) {
                target = self.advance();
            } else if (!self.at(SEMICOLON)) {
                value = self.parse_expr()!;
            }
            self.expect(SEMICOLON, "';' after 'nextcase'")!;
            return self.add_stmt({ .kind = NEXTCASE, .token = token, .label = target, .a = value });
        case DEFER:
            self.advance();
            if (self.at(TRY) || self.at(CATCH)) {
                self.fail("c3sl has no faults, so 'defer %s' is not available", self.current_text())!;
            }
            StmtId body = self.parse_statement()!;
            return self.add_stmt({ .kind = DEFER, .token = token, .body = body });
        case CT_ASSERT:
            self.advance();
            ExprId condition = self.parse_expr()!;
            ExprId message = NO_EXPR;
            if (self.accept(COLON)) message = self.parse_expr()!;
            self.expect(SEMICOLON, "';' after '$assert'")!;
            return self.add_stmt({ .kind = CT_ASSERT, .token = token, .a = condition, .b = message });
        case ASSERT:
            self.advance();
            IdRange args = self.parse_call_args()!;
            if (args.count == 0) {
                SourceSpan span = self.tree.span(token);
                c3slc::report_error(self.diagnostics, span, "'assert' needs a condition");
                return SYNTAX_ERROR~;
            }
            self.expect(SEMICOLON, "';' after 'assert'")!;
            return self.add_stmt({ .kind = ASSERT, .token = token, .list = args });
        case CT_IF:
            return self.parse_ct_if();
        case CT_FOR:
        case CT_FOREACH:
        case CT_SWITCH:
        case CT_ECHO:
        case CT_ERROR:
        case CT_INCLUDE:
        case CT_EXEC:
            self.fail("c3sl does not support this compile-time statement in a function body yet")!;
        case STATIC:
        case TLOCAL:
            self.fail("a function cannot declare a static or 'tlocal' variable; declare it in the module")!;
        case ASM:
            self.fail("c3sl does not support 'asm'")!;
        case VAR:
            if (self.kind(1) == CT_IDENT) return self.parse_local(true);
            self.fail("C3 allows 'var' only inside a macro; write the type of the variable")!;
        case CONST:
            return self.parse_local(true);
        default:
            if (self.starts_local()) return self.parse_local(true);
            ExprId value = self.parse_expr()!;
            self.expect(SEMICOLON, "';' after the expression")!;
            return self.add_stmt({ .kind = EXPR, .token = token, .a = value });
    }
    unreachable();
}

fn bool Parser.starts_local(&self) {
    uint? end = self.scan_type(self.pos);
    if (catch end) return false;
    TokenKind after = self.kind_at(end);
    return after == IDENT || after == CT_IDENT || after == CT_TYPE_IDENT;
}

<* A local variable: `Type name [attributes] [= value]`, `Type a, b`, `const [Type] NAME = value`, or a
   compile-time variable: `Type $name [= value]` or `var $name = value`. *>
fn StmtId? Parser.parse_local(&self, bool needs_semicolon) {
    TokenIndex token = (TokenIndex)self.pos;
    TypeRefId type = NO_TYPE;
    bool is_const = false;
    if (self.accept(CONST)) {
        is_const = true;
        if (!self.at(CONST_IDENT)) type = self.parse_type()!;
    } else if (self.accept(VAR)) {
        type = NO_TYPE;
    } else {
        type = self.parse_type()!;
    }
    TokenIndex name;
    switch (self.kind()) {
        case IDENT:
        case CONST_IDENT:
        case CT_IDENT:
        case CT_TYPE_IDENT:
            name = self.advance();
        default:
            self.fail("expected the name of the variable")!;
    }
    IdRange attributes = self.parse_attributes()!;
    ExprId value = NO_EXPR;
    uint mark = self.mark();
    if (self.accept(ASSIGN)) {
        value = self.parse_expr()!;
    } else if (needs_semicolon && type != NO_TYPE) {
        while (self.accept(COMMA)) self.push_id(self.expect(IDENT, "the name of the variable")!);
    }
    IdRange more_names = self.take_list(mark);
    if (more_names.count) {
        if (attributes.count) self.fail("attributes belong after the last variable name")!;
        attributes = self.parse_attributes()!;
    }
    if (needs_semicolon) self.expect(SEMICOLON, "';' after the variable declaration")!;
    return self.add_stmt({
        .kind       = LOCAL,
        .token      = token,
        .name       = name,
        .type       = type,
        .a          = value,
        .steps      = more_names,
        .attributes = attributes,
        .by_ref     = is_const,
    });
}

fn ExprId? Parser.parse_condition(&self) {
    self.expect(LPAREN, "'('")!;
    ExprId condition = self.parse_expr()!;
    self.expect(RPAREN, "')' after the condition")!;
    return condition;
}

fn StmtId? Parser.parse_if(&self) {
    TokenIndex token = self.advance();
    TokenIndex label = self.parse_label();
    ExprId condition = self.parse_condition()!;
    TokenIndex then_token = (TokenIndex)self.pos;
    StmtId then_branch = self.parse_statement()!;
    StmtId else_branch = NO_STMT;
    if (self.at(ELSE)) {
        TokenIndex else_token = self.advance();
        if (self.tree.stmt(then_branch).kind != BLOCK) {
            c3slc::report_error(self.diagnostics, self.tree.span(then_token),
                "an 'if' with an 'else' must use '{ }' even around a single statement, as in C3");
            return SYNTAX_ERROR~;
        }
        else_branch = self.parse_statement()!;
        StmtKind kind = self.tree.stmt(else_branch).kind;
        if (kind != BLOCK && kind != IF) {
            c3slc::report_error(self.diagnostics, self.tree.span(else_token),
                "an 'else' must use '{ }' even around a single statement, as in C3");
            return SYNTAX_ERROR~;
        }
        if (kind == IF) {
            Stmt* inner = self.tree.stmt(self.tree.stmt(else_branch).body);
            if (inner.kind != BLOCK) {
                c3slc::report_error(self.diagnostics, self.tree.span(inner.token),
                    "an 'else if' must use '{ }' even around a single statement, as in C3");
                return SYNTAX_ERROR~;
            }
        }
    }
    return self.add_stmt({
        .kind  = IF,
        .token = token,
        .label = label,
        .a     = condition,
        .body  = then_branch,
        .other = else_branch,
    });
}

fn StmtId? Parser.parse_for(&self) {
    TokenIndex token = self.advance();
    TokenIndex label = self.parse_label();
    self.expect(LPAREN, "'(' after 'for'")!;
    uint mark = self.mark();
    while (!self.at(SEMICOLON)) {
        StmtId init;
        TokenIndex start = (TokenIndex)self.pos;
        if (self.at(VAR)) self.fail("C3 allows 'var' only inside a macro; write the type of the variable")!;
        if (self.starts_local()) {
            init = self.parse_local(false)!;
        } else {
            ExprId value = self.parse_expr()!;
            init = self.add_stmt({ .kind = EXPR, .token = start, .a = value });
        }
        self.push_id(init);
        if (!self.accept(COMMA)) break;
    }
    IdRange inits = self.take_list(mark);
    self.expect(SEMICOLON, "';' after the start of the 'for' loop")!;
    ExprId condition = NO_EXPR;
    if (!self.at(SEMICOLON)) condition = self.parse_expr()!;
    self.expect(SEMICOLON, "';' after the condition of the 'for' loop")!;
    uint step_mark = self.mark();
    while (!self.at(RPAREN)) {
        self.push_id(self.parse_expr()!);
        if (!self.accept(COMMA)) break;
    }
    IdRange steps = self.take_list(step_mark);
    self.expect(RPAREN, "')' after the 'for' header")!;
    StmtId body = self.parse_statement()!;
    return self.add_stmt({
        .kind  = FOR,
        .token = token,
        .label = label,
        .list  = inits,
        .a     = condition,
        .steps = steps,
        .body  = body,
    });
}

fn StmtId? Parser.parse_foreach(&self) {
    TokenIndex token = self.advance();
    TokenIndex label = self.parse_label();
    self.expect(LPAREN, "'('")!;
    TypeRefId first_type = NO_TYPE;
    if (self.starts_loop_variable_type()) first_type = self.parse_type()!;
    bool first_ref = self.accept(AMP);
    TokenIndex first_name = self.expect(IDENT, "the name of the loop variable")!;
    TypeRefId index_type = NO_TYPE;
    TokenIndex index_name = NO_TOKEN;
    TypeRefId value_type = first_type;
    TokenIndex value_name = first_name;
    bool value_ref = first_ref;
    if (self.accept(COMMA)) {
        if (first_ref) {
            SourceSpan span = self.tree.span(first_name);
            c3slc::report_error(self.diagnostics, span, "the index of a 'foreach' loop cannot be a reference");
            return SYNTAX_ERROR~;
        }
        index_type = first_type;
        index_name = first_name;
        value_type = NO_TYPE;
        if (self.starts_loop_variable_type()) value_type = self.parse_type()!;
        value_ref = self.accept(AMP);
        value_name = self.expect(IDENT, "the name of the loop variable")!;
    }
    self.expect(COLON, "':' before the collection")!;
    ExprId collection = self.parse_expr()!;
    self.expect(RPAREN, "')' after the 'foreach' header")!;
    StmtId body = self.parse_statement()!;
    return self.add_stmt({
        .kind       = FOREACH,
        .token      = token,
        .label      = label,
        .name       = value_name,
        .type       = value_type,
        .by_ref     = value_ref,
        .index_name = index_name,
        .index_type = index_type,
        .a          = collection,
        .body       = body,
    });
}

fn bool Parser.starts_loop_variable_type(&self) {
    uint? end = self.scan_type(self.pos);
    if (catch end) return false;
    TokenKind after = self.kind_at(end);
    return after == IDENT || after == AMP;
}

fn StmtId? Parser.parse_switch(&self) {
    TokenIndex token = self.advance();
    TokenIndex label = self.parse_label();
    ExprId value = NO_EXPR;
    if (self.at(LPAREN)) value = self.parse_condition()!;
    self.expect(LBRACE, "'{' after the 'switch' header")!;
    uint mark = self.mark();
    while (!self.at(RBRACE) && !self.at(EOF)) {
        TokenIndex case_token = (TokenIndex)self.pos;
        StmtKind kind;
        ExprId first = NO_EXPR;
        ExprId last = NO_EXPR;
        if (self.accept(CASE)) {
            kind = CASE;
            first = self.parse_expr()!;
            if (self.accept(DOT_DOT)) last = self.parse_expr()!;
        } else if (self.accept(DEFAULT)) {
            kind = DEFAULT;
        } else {
            self.fail("expected 'case' or 'default'")!;
        }
        self.expect(COLON, "':'")!;
        uint body_mark = self.mark();
        while (!self.at(CASE) && !self.at(DEFAULT) && !self.at(RBRACE) && !self.at(EOF)) {
            self.push_id(self.parse_statement()!);
        }
        IdRange body = self.take_list(body_mark);
        self.push_id(self.add_stmt({ .kind = kind, .token = case_token, .a = first, .b = last, .list = body }));
    }
    IdRange cases = self.take_list(mark);
    self.expect(RBRACE, "'}' at the end of the 'switch'")!;
    return self.add_stmt({ .kind = SWITCH, .token = token, .label = label, .a = value, .list = cases });
}

// --- Attributes and parameters ---

fn IdRange? Parser.parse_attributes(&self) {
    uint mark = self.mark();
    while (self.at(AT_IDENT) || self.at(AT_TYPE_IDENT)) {
        TokenIndex token = (TokenIndex)self.pos;
        Name name = { .first = token, .last = token };
        self.advance();
        Attribute attribute = { .name = name };
        if (self.at(LPAREN)) {
            if (self.tree.text(token) == "@operator") {
                attribute.raw_first = (TokenIndex)(self.pos + 1);
                self.skip_group()!;
                attribute.raw_end = (TokenIndex)(self.pos - 1);
            } else {
                attribute.args = self.parse_call_args()!;
            }
        }
        self.push_id(self.add_attribute(attribute));
    }
    return self.take_list(mark);
}

<* `( param, ... )` of a function, a macro, or a function type. *>
fn IdRange? Parser.parse_params(&self) {
    self.expect(LPAREN, "'('")!;
    uint mark = self.mark();
    while (!self.at(RPAREN)) {
        self.push_id(self.parse_param()!);
        if (!self.accept(COMMA)) break;
    }
    self.expect(RPAREN, "')' after the parameters")!;
    return self.take_list(mark);
}

fn ParamId? Parser.parse_param(&self) {
    Param param;
    if (self.accept(ELLIPSIS)) {
        param.flags.variadic = true;
        return self.add_param(param);
    }
    if (self.at(AMP) && self.kind(1) == IDENT) {
        self.advance();
        param.flags.by_ref = true;
        param.name = self.advance();
        param.attributes = self.parse_attributes()!;
        return self.add_param(param);
    }
    if (self.starts_type()) {
        param.type = self.parse_type()!;
        if (self.accept(ELLIPSIS)) param.flags.variadic = true;
    }
    switch (self.kind()) {
        case IDENT:
            param.name = self.advance();
        case CT_IDENT:
        case CT_TYPE_IDENT:
            param.name = self.advance();
            param.flags.compile_time = true;
        case HASH_IDENT:
            param.name = self.advance();
            param.flags.lazy = true;
        default:
            if (param.type == NO_TYPE) self.fail("expected a parameter")!;
    }
    if (self.accept(ELLIPSIS)) param.flags.variadic = true;
    param.attributes = self.parse_attributes()!;
    if (self.accept(ASSIGN)) param.default_value = self.parse_expr()!;
    return self.add_param(param);
}

<* `<Name, ...>` after the name of a generic declaration. *>
fn IdRange? Parser.parse_generic_params(&self) {
    uint mark = self.mark();
    if (!self.accept(LESS)) return self.take_list(mark);
    while (!self.at(GREATER)) {
        switch (self.kind()) {
            case TYPE_IDENT:
            case CONST_IDENT:
                self.push_id(self.advance());
            default:
                self.fail("expected the name of a generic parameter")!;
        }
        if (!self.accept(COMMA)) break;
    }
    self.expect(GREATER, "'>' after the generic parameters")!;
    return self.take_list(mark);
}

// --- Declarations ---

fn void Parser.parse_file(&self) {
    while (!self.at(EOF)) {
        uint first = self.pos;
        if (self.at(MODULE)) {
            if (catch self.parse_module()) self.recover_at(first);
            continue;
        }
        if (self.tree.modules.len() == 0) self.open_module({});
        if (self.at(IMPORT)) {
            if (catch self.parse_import()) self.recover_at(first);
            continue;
        }
        if (catch self.parse_decl()) self.recover_at(first);
    }
    self.close_module();
}

fn void Parser.recover_at(&self, uint first) {
    self.pos = first;
    self.skip_declaration();
}

fn void Parser.open_module(&self, Name name, IdRange attributes = {}) {
    self.close_module();
    self.tree.modules.push({
        .name       = name,
        .attributes = attributes,
        .imports    = { .start = (uint)self.tree.imports.len() },
        .first_decl = (uint)self.tree.decls.len(),
    });
    self.module_index = (uint)self.tree.modules.len() - 1;
}

fn void Parser.close_module(&self) {
    if (self.tree.modules.len() == 0) return;
    ModuleSection* section = self.tree.modules.get_ref((sz)self.module_index);
    section.decl_count = (uint)self.tree.decls.len() - section.first_decl;
    section.imports.count = (uint)self.tree.imports.len() - section.imports.start;
}

fn void? Parser.parse_module(&self) {
    self.advance();
    Name name = self.parse_module_path()!;
    if (self.at(LESS)) self.parse_generic_params()!;
    IdRange attributes = self.parse_attributes()!;
    self.expect(SEMICOLON, "';' after the module name")!;
    self.open_module(name, attributes);
}

fn Name? Parser.parse_module_path(&self) {
    TokenIndex first = self.expect(IDENT, "a module name")!;
    TokenIndex last = first;
    while (self.at(SCOPE) && self.kind(1) == IDENT) {
        self.advance();
        last = self.advance();
    }
    return { .first = first, .last = last };
}

fn void? Parser.parse_import(&self) {
    self.advance();
    while (true) {
        Name path = self.parse_module_path()!;
        IdRange attributes = self.parse_attributes()!;
        self.tree.imports.push({ .path = path, .attributes = attributes });
        if (!self.accept(COMMA)) break;
    }
    self.expect(SEMICOLON, "';' after the imports")!;
}

fn void Parser.push_decl(&self, Decl decl) {
    decl.module_index = self.module_index;
    decl.end = (TokenIndex)self.pos;
    self.tree.decls.push(decl);
}

fn void? Parser.parse_decl(&self) {
    TokenIndex first = (TokenIndex)self.pos;
    switch (self.kind()) {
        case CONST:
            self.parse_const()!;
        case STRUCT:
        case UNION:
            self.parse_struct()!;
        case BITSTRUCT:
            self.parse_bitstruct()!;
        case ENUM:
        case CONSTDEF:
        case CONSTSET:
            self.parse_enum()!;
        case TYPEDEF:
        case ALIAS:
            self.parse_typedef()!;
        case ATTRDEF:
        case ATTRMACRO:
            self.parse_attrdef()!;
        case FN:
            self.parse_function()!;
        case FAULTDEF:
            self.parse_faultdef()!;
        case IDENT:
            if (self.tree.text((TokenIndex)self.pos) == "excuse" && !self.starts_type()) {
                self.parse_faultdef()!;
                return;
            }
            if (!self.starts_type()) self.fail("expected a declaration")!;
            self.parse_global(first, false)!;
        case CT_ASSERT:
            TokenIndex token = self.advance();
            ExprId condition = self.parse_expr()!;
            ExprId message = NO_EXPR;
            if (self.accept(COLON)) message = self.parse_expr()!;
            self.expect(SEMICOLON, "';' after '$assert'")!;
            StmtId statement = self.add_stmt({ .kind = CT_ASSERT, .token = token, .a = condition, .b = message });
            self.push_decl({ .kind = CT_ASSERT, .first = first, .value = condition, .body = statement });
        case MACRO:
            self.parse_host_only(MACRO);
        case INTERFACE:
            self.parse_host_only(INTERFACE);
        case EXTERN:
            self.parse_host_only(FUNCTION);
        case CT_INCLUDE:
        case CT_EXEC:
        case CT_ECHO:
            self.parse_host_only(NONE);
        case SEMICOLON:
            self.advance();
        case TLOCAL:
            self.advance();
            self.parse_global(first, true)!;
        default:
            if (!self.starts_type()) self.fail("expected a declaration")!;
            self.parse_global(first, false)!;
    }
}

<* Record the name of a declaration that c3sl does not support, then skip the declaration. *>
fn void Parser.parse_host_only(&self, DeclKind host_kind) {
    TokenIndex first = (TokenIndex)self.pos;
    TokenIndex name = NO_TOKEN;
    uint at = self.pos;
    while (at < self.tokens.len) {
        TokenKind kind = self.kind_at(at);
        if (kind == LPAREN || kind == LBRACE || kind == SEMICOLON || kind == ASSIGN || kind == EOF) break;
        if (kind == IDENT || kind == CONST_IDENT || kind == TYPE_IDENT || kind == AT_IDENT) name = (TokenIndex)at;
        at++;
    }
    self.skip_declaration();
    self.push_decl({ .kind = HOST_ONLY, .host_kind = host_kind, .first = first, .name = name });
}

fn void? Parser.parse_global(&self, TokenIndex first, bool is_tlocal) {
    TypeRefId type = self.parse_type()!;
    TokenIndex name = self.expect(IDENT, "the name of the variable")!;
    IdRange attributes = self.parse_attributes()!;
    ExprId value = NO_EXPR;
    if (self.accept(ASSIGN)) value = self.parse_expr()!;
    self.expect(SEMICOLON, "';' after the variable")!;
    self.push_decl({
        .kind       = GLOBAL,
        .flags      = { .is_tlocal = is_tlocal },
        .first      = first,
        .name       = name,
        .type       = type,
        .value      = value,
        .attributes = attributes,
    });
}

fn void? Parser.parse_const(&self) {
    TokenIndex first = self.advance();
    TypeRefId type = NO_TYPE;
    if (!self.at(CONST_IDENT)) type = self.parse_type()!;
    TokenIndex name = self.expect(CONST_IDENT, "the name of the constant")!;
    IdRange attributes = self.parse_attributes()!;
    self.expect(ASSIGN, "'=' after the name of the constant")!;
    ExprId value = self.parse_expr()!;
    self.expect(SEMICOLON, "';' after the constant")!;
    self.push_decl({
        .kind       = CONST,
        .first      = first,
        .name       = name,
        .type       = type,
        .value      = value,
        .attributes = attributes,
    });
}

fn void? Parser.parse_struct(&self) {
    TokenIndex first = (TokenIndex)self.pos;
    DeclKind kind = self.at(STRUCT) ? DeclKind.STRUCT : DeclKind.UNION;
    self.advance();
    TokenIndex name = self.expect(TYPE_IDENT, "the name of the type")!;
    IdRange generic_params = self.parse_generic_params()!;
    if (self.at(LPAREN)) self.skip_group()!;
    if (generic_params.count == 0) generic_params = self.parse_generic_params()!;
    IdRange attributes = self.parse_attributes()!;
    IdRange members = self.parse_members(false)!;
    self.push_decl({
        .kind           = kind,
        .first          = first,
        .name           = name,
        .generic_params = generic_params,
        .members        = members,
        .attributes     = attributes,
    });
}

fn void? Parser.parse_bitstruct(&self) {
    TokenIndex first = self.advance();
    TokenIndex name = self.expect(TYPE_IDENT, "the name of the bitstruct")!;
    self.expect(COLON, "':' and the backing type")!;
    TypeRefId type = self.parse_type(generic_args: false)!;
    IdRange attributes = self.parse_attributes()!;
    IdRange members = self.parse_members(true)!;
    self.push_decl({
        .kind       = BITSTRUCT,
        .first      = first,
        .name       = name,
        .type       = type,
        .members    = members,
        .attributes = attributes,
    });
}

<* `{ member ... }` of a struct, a union, or a bitstruct. *>
fn IdRange? Parser.parse_members(&self, bool bits) {
    self.expect(LBRACE, "'{'")!;
    uint mark = self.mark();
    while (!self.at(RBRACE) && !self.at(EOF)) {
        if (self.at(STRUCT) || self.at(UNION)) {
            bool is_union = self.at(UNION);
            self.advance();
            MemberKind kind = is_union ? MemberKind.ANONYMOUS_UNION : MemberKind.ANONYMOUS_STRUCT;
            TokenIndex name = NO_TOKEN;
            if (self.at(IDENT)) {
                name = self.advance();
                kind = is_union ? MemberKind.NESTED_UNION : MemberKind.NESTED_STRUCT;
            }
            IdRange attributes = self.parse_attributes()!;
            IdRange members = self.parse_members(false)!;
            self.accept(SEMICOLON);
            self.push_id(self.add_member({ .kind = kind, .name = name, .members = members, .attributes = attributes }));
            continue;
        }
        if (self.accept(BITSTRUCT)) {
            TokenIndex name = NO_TOKEN;
            if (self.at(IDENT)) name = self.advance();
            self.expect(COLON, "':' and the backing type")!;
            TypeRefId type = self.parse_type(generic_args: false)!;
            IdRange attributes = self.parse_attributes()!;
            IdRange members = self.parse_members(true)!;
            self.accept(SEMICOLON);
            self.push_id(self.add_member({
                .kind       = BITSTRUCT,
                .name       = name,
                .type       = type,
                .members    = members,
                .attributes = attributes,
            }));
            continue;
        }
        MemberKind kind = self.accept(INLINE) ? MemberKind.INLINE_FIELD : MemberKind.FIELD;
        TypeRefId type = self.parse_type()!;
        while (true) {
            Member member = { .kind = kind, .type = type };
            if (kind == FIELD || self.at(IDENT)) member.name = self.expect(IDENT, "the name of the member")!;
            if (bits && self.accept(COLON)) {
                member.value = self.parse_expr()!;
                if (self.accept(DOT_DOT)) member.bit_high = self.parse_expr()!;
            }
            member.attributes = self.parse_attributes()!;
            self.push_id(self.add_member(member));
            if (!self.accept(COMMA)) break;
        }
        self.expect(SEMICOLON, "';' after the member")!;
    }
    self.expect(RBRACE, "'}' at the end of the members")!;
    return self.take_list(mark);
}

<* `enum` and `constdef`: a name, an optional backing type, and named values. *>
fn void? Parser.parse_enum(&self) {
    TokenIndex first = (TokenIndex)self.pos;
    DeclKind kind = self.at(ENUM) ? DeclKind.ENUM : DeclKind.CONSTDEF;
    self.advance();
    TokenIndex name = self.expect(TYPE_IDENT, "the name of the type")!;
    TypeRefId type = NO_TYPE;
    if (self.accept(COLON)) {
        self.accept(INLINE);
        if (!self.at(LPAREN) && !self.at(LBRACE)) type = self.parse_type(generic_args: false)!;
        if (self.at(LPAREN)) self.skip_group()!;
    }
    IdRange attributes = self.parse_attributes()!;
    self.expect(LBRACE, "'{'")!;
    uint mark = self.mark();
    while (!self.at(RBRACE)) {
        Member member = { .kind = VALUE };
        member.name = self.expect(CONST_IDENT, "the name of a value")!;
        member.attributes = self.parse_attributes()!;
        if (self.accept(ASSIGN)) {
            member.value = self.parse_expr()!;
        } else if (self.at(LBRACE)) {
            member.value = self.parse_init_list()!;
        } else if (self.at(LPAREN)) {
            self.skip_group()!;
        }
        self.push_id(self.add_member(member));
        if (!self.accept(COMMA)) break;
    }
    self.expect(RBRACE, "'}' after the values")!;
    self.push_decl({
        .kind       = kind,
        .first      = first,
        .name       = name,
        .type       = type,
        .members    = self.take_list(mark),
        .attributes = attributes,
    });
}

<* `typedef Name = Type;` and `alias Name = Type;`. An alias of a function or a variable is host-only. *>
fn void? Parser.parse_typedef(&self) {
    TokenIndex first = (TokenIndex)self.pos;
    DeclKind kind = self.at(TYPEDEF) ? DeclKind.TYPEDEF : DeclKind.ALIAS;
    if (kind == ALIAS && !self.alias_names_type()) {
        self.parse_host_only(ALIAS);
        return;
    }
    self.advance();
    TokenIndex name = self.expect(TYPE_IDENT, "the name of the type")!;
    IdRange generic_params = self.parse_generic_params()!;
    if (self.at(LPAREN)) self.skip_group()!;
    IdRange attributes = self.parse_attributes()!;
    self.expect(ASSIGN, "'='")!;
    bool is_inline = self.accept(INLINE);
    TypeRefId type = self.parse_type()!;
    self.expect(SEMICOLON, "';' after the type")!;
    self.push_decl({
        .kind           = kind,
        .flags          = { .short_body = is_inline },
        .first          = first,
        .name           = name,
        .type           = type,
        .generic_params = generic_params,
        .attributes     = attributes,
    });
}

<* True when the alias at the current token is `alias Name [<params>] [attributes] = Type;`. *>
fn bool Parser.alias_names_type(&self) {
    if (self.kind(1) != TYPE_IDENT) return false;
    uint at = self.pos + 2;
    while (self.kind_at(at) != ASSIGN) {
        switch (self.kind_at(at)) {
            case SEMICOLON:
            case EOF:
                return false;
            case LPAREN:
            case LBRACE:
            case LBRACKET:
                at = self.group_end(at);
            default:
                at++;
        }
    }
    at++;
    if (self.kind_at(at) == INLINE) at++;
    if (self.kind_at(at) == FN) return true;
    uint? end = self.scan_type(at);
    if (catch end) return false;
    return self.kind_at(end) == SEMICOLON;
}

<* `attrdef @Name(params) = @a, @b(args);` The expansion is in `attributes`. *>
fn void? Parser.parse_attrdef(&self) {
    TokenIndex first = self.advance();
    if (!self.at(AT_TYPE_IDENT) && !self.at(AT_IDENT)) self.fail("expected the name of the attribute")!;
    TokenIndex name = self.advance();
    IdRange params;
    if (self.at(LPAREN)) params = self.parse_params()!;
    self.expect(ASSIGN, "'='")!;
    uint mark = self.mark();
    while (true) {
        IdRange one = self.parse_attributes()!;
        if (one.count == 0) self.fail("expected an attribute")!;
        foreach (id : self.tree.ids(one)) self.push_id(id);
        if (!self.accept(COMMA)) break;
    }
    IdRange attributes = self.take_list(mark);
    self.expect(SEMICOLON, "';' after the attribute list")!;
    self.push_decl({ .kind = ATTRDEF, .first = first, .name = name, .params = params, .attributes = attributes });
}

<* `faultdef A, B;`, or `excuse A, B;` or `excuse { A, B }`, the newer names. *>
fn void? Parser.parse_faultdef(&self) {
    TokenIndex first = self.advance();
    bool braced = self.accept(LBRACE);
    uint mark = self.mark();
    while (self.at(CONST_IDENT)) {
        self.push_id(self.add_member({ .kind = VALUE, .name = self.advance() }));
        self.parse_attributes()!;
        if (!self.accept(COMMA)) break;
    }
    if (braced) {
        self.expect(RBRACE, "'}' after the fault names")!;
    } else {
        self.expect(SEMICOLON, "';' after the fault names")!;
    }
    self.push_decl({ .kind = FAULTDEF, .first = first, .members = self.take_list(mark) });
}

<* `fn Type [Owner.]name(params) [<Generic>] [attributes] body`. The body is `{ ... }`, `=> value;`, or `;`.
   A function that returns an optional is host-only. *>
fn void? Parser.parse_function(&self) {
    TokenIndex first = self.advance();
    TypeRefId result = self.parse_type()!;
    TypeRefId owner = NO_TYPE;
    if (!self.at(IDENT)) {
        owner = self.parse_type()!;
        self.expect(DOT, "'.' between the type and the method name")!;
    }
    TokenIndex name = self.expect(IDENT, "the name of the function")!;
    IdRange generic_params = self.parse_generic_params()!;
    IdRange params = self.parse_params()!;
    if (generic_params.count == 0) generic_params = self.parse_generic_params()!;
    IdRange attributes = self.parse_attributes()!;
    Decl decl = {
        .kind           = FUNCTION,
        .first          = first,
        .name           = name,
        .owner          = owner,
        .type           = result,
        .generic_params = generic_params,
        .params         = params,
        .attributes     = attributes,
    };
    if (self.tree.type(result).kind == OPTIONAL) {
        decl.kind = HOST_ONLY;
        decl.host_kind = FUNCTION;
        decl.flags.host_only = true;
        self.skip_function_body();
        self.push_decl(decl);
        return;
    }
    if (self.accept(SEMICOLON)) {
        self.push_decl(decl);
        return;
    }
    decl.flags.has_body = true;
    decl.body_first = (TokenIndex)self.pos;
    decl.flags.short_body = self.at(IMPLIES);
    if (!self.parse_bodies) {
        self.skip_body(decl.flags.short_body)!;
    } else if (self.defer_body_errors) {
        self.parse_shared_body(&decl)!;
    } else {
        self.parse_body(&decl)!;
    }
    self.push_decl(decl);
}

<* `{ ... }` or `=> value;`. *>
fn void? Parser.parse_body(&self, Decl* decl) {
    if (self.accept(IMPLIES)) {
        decl.value = self.parse_expr()!;
        self.expect(SEMICOLON, "';' after the function body")!;
    } else {
        decl.body = self.parse_block()!;
    }
}

fn void? Parser.skip_body(&self, bool short_body) {
    if (short_body) {
        self.advance();
        self.skip_declaration();
    } else {
        self.skip_group()!;
    }
}

<* A body in a shared `.c3` file. A syntax error in it does not stop the file: the parser keeps the first error
   in `SyntaxTree.body_errors` and skips the body. The checker reports the error when a shader calls the
   function, so a host function that a shader does not call can use any C3 feature. *>
fn void? Parser.parse_shared_body(&self, Decl* decl) {
    uint first = self.pos;
    sz scratch_mark = self.scratch.len();
    DiagnosticList* outer = self.diagnostics;
    DiagnosticList errors = c3slc::create_diagnostic_list(outer.allocator);
    defer c3slc::destroy_diagnostic_list(&errors);
    self.diagnostics = &errors;
    fault failure = @catch(self.parse_body(decl));
    self.diagnostics = outer;
    if (!failure && errors.error_count == 0) return;
    self.scratch.size = scratch_mark;
    self.pos = first;
    decl.body = NO_STMT;
    decl.value = NO_EXPR;
    decl.flags.body_error = true;
    decl.body_error = (uint)self.tree.body_errors.len();
    foreach (item : errors.items) {
        if (item.severity != ERROR) continue;
        self.tree.body_errors.push({ .severity = ERROR, .span = item.span,
            .message = item.message.copy(self.tree.allocator) });
        break;
    }
    if (self.tree.body_errors.len() == decl.body_error) {
        self.tree.body_errors.push({ .severity = ERROR, .span = self.tree.span((TokenIndex)first),
            .message = "this body is not valid c3sl".copy(self.tree.allocator) });
    }
    self.skip_body(decl.flags.short_body)!;
}

fn void Parser.skip_function_body(&self) {
    if (self.accept(SEMICOLON)) return;
    if (self.at(LBRACE)) {
        (void)self.skip_group();
        return;
    }
    self.skip_declaration();
}
