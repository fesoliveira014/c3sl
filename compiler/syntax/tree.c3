module c3slc::syntax @private;
import std::collections::list;
import c3slc;

// Each node list keeps index 0 for an absent node, so a zero id means "none".
typedef TokenIndex = uint;
typedef ExprId = uint;
typedef StmtId = uint;
typedef TypeRefId = uint;
typedef DeclId = uint;
typedef ParamId = uint;
typedef MemberId = uint;
typedef AttrId = uint;
typedef ImportId = uint;

// Token 0 starts the file, so it is never a name, a label, or an operator: zero means "no token".
const TokenIndex NO_TOKEN = (TokenIndex)0;
const ExprId NO_EXPR = (ExprId)0;
const StmtId NO_STMT = (StmtId)0;
const TypeRefId NO_TYPE = (TypeRefId)0;

enum ExprKind {
    NONE,
    INTEGER,
    REAL,
    CHAR,
    STRING,
    BOOL,
    NULL,
    NAME,
    CT_NAME,
    TYPE,
    TYPE_ACCESS,
    UNARY,
    POSTFIX,
    BINARY,
    ASSIGN,
    TERNARY,
    CALL,
    CT_CALL,
    INDEX,
    SLICE,
    MEMBER,
    CAST,
    INIT_LIST,
    DESIGNATOR,
    INDEX_DESIGNATOR,
    NAMED_ARG,
    SPLAT,
    PAREN,
}

enum TypeKind {
    NONE,
    BUILTIN,
    NAMED,
    CT_NAMED,
    TYPEOF,
    POINTER,
    ARRAY,
    INFERRED_ARRAY,
    SLICE,
    VECTOR,
    INFERRED_VECTOR,
    OPTIONAL,
    FUNCTION,
}

enum StmtKind {
    NONE,
    EMPTY,
    BLOCK,
    EXPR,
    LOCAL,
    IF,
    WHILE,
    DO_WHILE,
    FOR,
    FOREACH,
    SWITCH,
    CASE,
    DEFAULT,
    RETURN,
    BREAK,
    CONTINUE,
    NEXTCASE,
    DEFER,
    CT_ASSERT,
    CT_IF,
    ASSERT,
}

enum DeclKind {
    NONE,
    CONST,
    GLOBAL,
    STRUCT,
    UNION,
    BITSTRUCT,
    ENUM,
    CONSTDEF,
    TYPEDEF,
    ALIAS,
    ATTRDEF,
    FUNCTION,
    MACRO,
    FAULTDEF,
    INTERFACE,
    CT_ASSERT,
    HOST_ONLY,
}

enum MemberKind {
    FIELD,
    INLINE_FIELD,
    ANONYMOUS_STRUCT,
    ANONYMOUS_UNION,
    NESTED_STRUCT,
    NESTED_UNION,
    BITSTRUCT,
    VALUE,
}

bitstruct DeclFlags : uint {
    bool is_tlocal   : 0;
    bool is_extern   : 1;
    bool has_body    : 2;
    bool short_body  : 3;
    bool host_only   : 4;
    bool is_static   : 5;
    bool body_error  : 6;
}

bitstruct ParamFlags : uint {
    bool by_ref      : 0;
    bool variadic    : 1;
    bool compile_time: 2;
    bool lazy        : 3;
}

<* A name with an optional module path: `a::b::NAME`. `last` is the name itself;
   the path segments are the tokens `first`, `first + 2`, ... up to `last - 2`. *>
struct Name {
    TokenIndex first;
    TokenIndex last;
}

<* A list of child ids, stored in `SyntaxTree.lists`. *>
struct IdRange {
    uint start;
    uint count;
}

struct Expr {
    ExprKind kind;
    TokenKind op;
    TokenIndex token;
    Name name;
    ExprId a;
    ExprId b;
    ExprId c;
    TypeRefId type;
    IdRange list;
    IdRange attributes;
}

struct TypeRef {
    TypeKind kind;
    TokenIndex token;
    Name name;
    TypeRefId inner;
    ExprId length;
    IdRange args;
}

<* A statement. For LOCAL, `steps` holds the token of each further name in `Type a, b;`. *>
struct Stmt {
    StmtKind kind;
    TokenIndex token;
    TokenIndex label;
    TokenIndex name;
    TokenIndex index_name;
    TypeRefId type;
    TypeRefId index_type;
    ExprId a;
    ExprId b;
    StmtId body;
    StmtId other;
    IdRange list;
    IdRange steps;
    IdRange attributes;
    bool by_ref;
}

struct Param {
    TokenIndex name;
    TypeRefId type;
    ExprId default_value;
    IdRange attributes;
    ParamFlags flags;
}

struct Member {
    MemberKind kind;
    TokenIndex name;
    TypeRefId type;
    ExprId value;
    ExprId bit_high;
    IdRange members;
    IdRange attributes;
}

struct Attribute {
    Name name;
    IdRange args;
    TokenIndex raw_first;
    TokenIndex raw_end;
}

struct Decl {
    DeclKind kind;
    DeclKind host_kind;
    DeclFlags flags;
    uint module_index;
    TokenIndex first;
    TokenIndex end;
    TokenIndex name;
    TypeRefId owner;
    TypeRefId type;
    ExprId value;
    StmtId body;
    TokenIndex body_first;
    uint body_error;
    IdRange generic_params;
    IdRange params;
    IdRange members;
    IdRange attributes;
}

struct Import {
    Name path;
    IdRange attributes;
}

<* One `module` section of a file, with the imports and declarations that follow it. *>
struct ModuleSection {
    Name name;
    IdRange attributes;
    IdRange imports;
    uint first_decl;
    uint decl_count;
}

<* The syntax tree of one source file. It owns its tokens and its nodes.
   Destroy it with destroy_syntax_tree. `body_errors` holds the first syntax error of each body of a shared
   `.c3` file that c3sl cannot parse; `Decl.body_error` is an index into it. *>
struct SyntaxTree {
    Allocator allocator;
    TokenList tokens;
    List{ModuleSection} modules;
    List{Decl} decls;
    List{Expr} exprs;
    List{TypeRef} types;
    List{Stmt} stmts;
    List{Param} params;
    List{Member} members;
    List{Attribute} attributes;
    List{Import} imports;
    List{uint} lists;
    List{Diagnostic} body_errors;
}

fn void init_syntax_tree(SyntaxTree* tree, Allocator allocator, TokenList tokens) {
    tree.allocator = allocator;
    tree.tokens = tokens;
    tree.body_errors.init(allocator);
    tree.modules.init(allocator);
    tree.decls.init(allocator);
    tree.exprs.init(allocator);
    tree.types.init(allocator);
    tree.stmts.init(allocator);
    tree.params.init(allocator);
    tree.members.init(allocator);
    tree.attributes.init(allocator);
    tree.imports.init(allocator);
    tree.lists.init(allocator);
    tree.exprs.push({});
    tree.types.push({});
    tree.stmts.push({});
    tree.params.push({});
    tree.members.push({});
    tree.attributes.push({});
}

<* Free the nodes and the tokens of a tree.
   @param [&inout] tree : "A tree from parse_source." *>
fn void destroy_syntax_tree(SyntaxTree* tree) {
    destroy_token_list(&tree.tokens);
    tree.modules.free();
    tree.decls.free();
    tree.exprs.free();
    tree.types.free();
    tree.stmts.free();
    tree.params.free();
    tree.members.free();
    tree.attributes.free();
    tree.imports.free();
    tree.lists.free();
    foreach (&error : tree.body_errors) error.message.free(tree.allocator);
    tree.body_errors.free();
}

fn Token SyntaxTree.token(&self, TokenIndex index) => self.tokens.tokens[(sz)index];

fn String SyntaxTree.text(&self, TokenIndex index) => self.tokens.text_of(self.token(index));

fn SourceSpan SyntaxTree.span(&self, TokenIndex index) => self.tokens.span_of(self.token(index));

fn uint[] SyntaxTree.ids(&self, IdRange range) {
    return self.lists.array_view()[range.start:range.count];
}

fn Expr* SyntaxTree.expr(&self, ExprId id) => self.exprs.get_ref((sz)id);

fn TypeRef* SyntaxTree.type(&self, TypeRefId id) => self.types.get_ref((sz)id);

fn Stmt* SyntaxTree.stmt(&self, StmtId id) => self.stmts.get_ref((sz)id);

fn Decl* SyntaxTree.decl(&self, DeclId id) => self.decls.get_ref((sz)id);

fn Param* SyntaxTree.param(&self, ParamId id) => self.params.get_ref((sz)id);

fn Member* SyntaxTree.member(&self, MemberId id) => self.members.get_ref((sz)id);

fn Attribute* SyntaxTree.attribute(&self, AttrId id) => self.attributes.get_ref((sz)id);

fn Import* SyntaxTree.import_at(&self, ImportId id) => self.imports.get_ref((sz)id);
