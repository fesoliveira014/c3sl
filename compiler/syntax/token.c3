module c3slc::syntax @private;
import std::collections::list;
import c3slc;

enum TokenKind {
    EOF,

    IDENT,
    CONST_IDENT,
    TYPE_IDENT,
    CT_IDENT,
    CT_CONST_IDENT,
    CT_TYPE_IDENT,
    CT_BUILTIN,
    CT_BUILTIN_CONST,
    AT_IDENT,
    AT_TYPE_IDENT,
    HASH_IDENT,

    INTEGER,
    REAL,
    CHAR_LITERAL,
    STRING,
    RAW_STRING,
    BYTES,

    ALIAS,
    ASM,
    ASSERT,
    ATTRDEF,
    ATTRMACRO,
    BITSTRUCT,
    BREAK,
    CASE,
    CATCH,
    CONST,
    CONSTDEF,
    CONSTSET,
    CONTINUE,
    DEFAULT,
    DEFER,
    DO,
    ELSE,
    ENUM,
    EXTERN,
    FALSE,
    FAULTDEF,
    FN,
    FOR,
    FOREACH,
    FOREACH_R,
    IF,
    IMPORT,
    INLINE,
    INTERFACE,
    LENGTHOF,
    MACRO,
    MODULE,
    NEXTCASE,
    NULL,
    RETURN,
    STATIC,
    STRUCT,
    SWITCH,
    TLOCAL,
    TRUE,
    TRY,
    TYPEDEF,
    UNION,
    VAR,
    WHILE,

    ANY,
    BFLOAT,
    BOOL,
    CHAR,
    DOUBLE,
    FAULT,
    FLOAT,
    FLOAT16,
    FLOAT128,
    ICHAR,
    INT,
    INT128,
    IPTR,
    LONG,
    SHORT,
    SZ,
    TYPEID,
    UINT,
    UINT128,
    ULONG,
    UNTYPEDLIST,
    UPTR,
    USHORT,
    USZ,
    VOID,

    CT_ASSERT,
    CT_CASE,
    CT_DEFAULT,
    CT_DEFINED,
    CT_ECHO,
    CT_ELSE,
    CT_EMBED,
    CT_ENDFOR,
    CT_ENDFOREACH,
    CT_ENDIF,
    CT_ENDSWITCH,
    CT_ERROR,
    CT_EVAL,
    CT_EXEC,
    CT_EXPAND,
    CT_FEAT,
    CT_FOR,
    CT_FOREACH,
    CT_IF,
    CT_INCLUDE,
    CT_REFLECT,
    CT_STRINGIFY,
    CT_SWITCH,
    CT_TYPEFROM,
    CT_TYPEOF,
    CT_VAARG,

    PLUS,
    MINUS,
    STAR,
    SLASH,
    PERCENT,
    AMP,
    BAR,
    CARET,
    TILDE,
    SHL,
    SHR,
    ASSIGN,
    PLUS_ASSIGN,
    MINUS_ASSIGN,
    STAR_ASSIGN,
    SLASH_ASSIGN,
    PERCENT_ASSIGN,
    AMP_ASSIGN,
    BAR_ASSIGN,
    CARET_ASSIGN,
    SHL_ASSIGN,
    SHR_ASSIGN,
    EQUAL,
    NOT_EQUAL,
    LESS,
    GREATER,
    LESS_EQUAL,
    GREATER_EQUAL,
    AND,
    OR,
    BANG,
    QUESTION,
    ELVIS,
    QUESTION_QUESTION,
    BANG_BANG,
    PLUS_PLUS,
    MINUS_MINUS,
    DOT,
    DOT_DOT,
    ELLIPSIS,
    COMMA,
    SEMICOLON,
    COLON,
    SCOPE,
    ARROW,
    IMPLIES,
    LPAREN,
    RPAREN,
    LBRACE,
    RBRACE,
    LBRACKET,
    RBRACKET,
    LVEC,
    RVEC,
    AT,
    HASH,
    DOLLAR,
    CT_AND,
    CT_OR,
    CT_QUESTION_QUESTION,
    CT_CONCAT,
    CT_CONCAT_ASSIGN,
}

struct Token {
    TokenKind kind;
    uint offset;
    uint length;
}

struct TokenList {
    SourceId source;
    String text;
    List{Token} tokens;
}

struct Spelling {
    String text;
    TokenKind kind;
}

const Spelling[*] KEYWORDS = {
    { "alias", ALIAS }, { "asm", ASM }, { "assert", ASSERT }, { "attrdef", ATTRDEF },
    { "attrmacro", ATTRMACRO }, { "bitstruct", BITSTRUCT }, { "break", BREAK }, { "case", CASE },
    { "catch", CATCH }, { "const", CONST }, { "constdef", CONSTDEF }, { "constset", CONSTSET },
    { "continue", CONTINUE }, { "default", DEFAULT }, { "defer", DEFER }, { "do", DO },
    { "else", ELSE }, { "enum", ENUM }, { "extern", EXTERN }, { "false", FALSE },
    { "faultdef", FAULTDEF }, { "fn", FN }, { "for", FOR }, { "foreach", FOREACH },
    { "foreach_r", FOREACH_R }, { "if", IF }, { "import", IMPORT }, { "inline", INLINE },
    { "interface", INTERFACE }, { "lengthof", LENGTHOF }, { "macro", MACRO }, { "module", MODULE },
    { "nextcase", NEXTCASE }, { "null", NULL }, { "return", RETURN }, { "static", STATIC },
    { "struct", STRUCT }, { "switch", SWITCH }, { "tlocal", TLOCAL }, { "true", TRUE },
    { "try", TRY }, { "typedef", TYPEDEF }, { "union", UNION }, { "var", VAR },
    { "while", WHILE },
    { "any", ANY }, { "bfloat", BFLOAT }, { "bool", BOOL }, { "char", CHAR },
    { "double", DOUBLE }, { "fault", FAULT }, { "float", FLOAT }, { "float16", FLOAT16 },
    { "float128", FLOAT128 }, { "ichar", ICHAR }, { "int", INT }, { "int128", INT128 },
    { "iptr", IPTR }, { "long", LONG }, { "short", SHORT }, { "sz", SZ },
    { "typeid", TYPEID }, { "uint", UINT }, { "uint128", UINT128 }, { "ulong", ULONG }, { "untypedlist", UNTYPEDLIST },
    { "uptr", UPTR }, { "ushort", USHORT }, { "usz", USZ }, { "void", VOID },
};

const Spelling[*] CT_KEYWORDS = {
    { "$assert", CT_ASSERT }, { "$case", CT_CASE }, { "$default", CT_DEFAULT },
    { "$defined", CT_DEFINED }, { "$echo", CT_ECHO }, { "$else", CT_ELSE },
    { "$embed", CT_EMBED }, { "$endfor", CT_ENDFOR }, { "$endforeach", CT_ENDFOREACH },
    { "$endif", CT_ENDIF }, { "$endswitch", CT_ENDSWITCH }, { "$error", CT_ERROR },
    { "$eval", CT_EVAL }, { "$exec", CT_EXEC }, { "$expand", CT_EXPAND },
    { "$feat", CT_FEAT }, { "$for", CT_FOR }, { "$foreach", CT_FOREACH },
    { "$if", CT_IF }, { "$include", CT_INCLUDE }, { "$reflect", CT_REFLECT },
    { "$stringify", CT_STRINGIFY }, { "$switch", CT_SWITCH }, { "$Typefrom", CT_TYPEFROM },
    { "$Typeof", CT_TYPEOF }, { "$vaarg", CT_VAARG },
};

// Longest spellings first: the lexer takes the first entry that matches.
const Spelling[*] PUNCTUATORS = {
    { "+++=", CT_CONCAT_ASSIGN },
    { "<<=", SHL_ASSIGN }, { ">>=", SHR_ASSIGN }, { "...", ELLIPSIS }, { "&&&", CT_AND },
    { "|||", CT_OR }, { "???", CT_QUESTION_QUESTION }, { "+++", CT_CONCAT },
    { "+=", PLUS_ASSIGN }, { "-=", MINUS_ASSIGN }, { "*=", STAR_ASSIGN }, { "/=", SLASH_ASSIGN },
    { "%=", PERCENT_ASSIGN }, { "&=", AMP_ASSIGN }, { "|=", BAR_ASSIGN }, { "^=", CARET_ASSIGN },
    { "<<", SHL }, { ">>", SHR }, { "==", EQUAL }, { "!=", NOT_EQUAL },
    { "<=", LESS_EQUAL }, { ">=", GREATER_EQUAL }, { "&&", AND }, { "||", OR },
    { "?:", ELVIS }, { "??", QUESTION_QUESTION }, { "!!", BANG_BANG }, { "++", PLUS_PLUS },
    { "--", MINUS_MINUS }, { "..", DOT_DOT }, { "::", SCOPE }, { "->", ARROW },
    { "=>", IMPLIES }, { "[<", LVEC }, { ">]", RVEC },
    { "+", PLUS }, { "-", MINUS }, { "*", STAR }, { "/", SLASH }, { "%", PERCENT },
    { "&", AMP }, { "|", BAR }, { "^", CARET }, { "~", TILDE }, { "=", ASSIGN },
    { "<", LESS }, { ">", GREATER }, { "!", BANG }, { "?", QUESTION }, { ".", DOT },
    { ",", COMMA }, { ";", SEMICOLON }, { ":", COLON }, { "(", LPAREN }, { ")", RPAREN },
    { "{", LBRACE }, { "}", RBRACE }, { "[", LBRACKET }, { "]", RBRACKET },
};

<* Free the token storage of a list. The source text belongs to the source map.
   @param [&inout] list : "A list from lex_source." *>
fn void destroy_token_list(TokenList* list) {
    list.tokens.free();
}

<* The source text of one token.
   @param [&in] self : "The list that holds the token." *>
fn String TokenList.text_of(&self, Token token) {
    return self.text[token.offset:token.length];
}

<* The source span of one token.
   @param [&in] self : "The list that holds the token." *>
fn SourceSpan TokenList.span_of(&self, Token token) {
    return { .source = self.source, .offset = token.offset, .length = token.length };
}

fn TokenKind? find_spelling(Spelling[] table, String text) {
    foreach (entry : table) {
        if (entry.text == text) return entry.kind;
    }
    return NOT_FOUND~;
}
