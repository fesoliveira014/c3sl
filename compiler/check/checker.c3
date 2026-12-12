module c3slc::check @private;
import std::collections::list, std::collections::map;
import c3sl, c3slc, c3slc::syntax @public;

const uint NO_SYMBOL = uint::max;
const uint MAX_ATTRIBUTE_DEPTH = 8;
const uint NO_FACTS_REDIRECT = uint::max;

enum ResolveState {
    NOT_STARTED,
    IN_PROGRESS,
    DONE,
}

<* A declaration with a name at the top level of a module. A method is not in the module table; it is in
   `Checker.methods`, with the key `Owner.name`. *>
struct Symbol {
    String name;
    DeclRef decl;
    uint module_id;
    uint section;
    ResolveState state;
    TypeId type;
    uint constant;
    uint function;
    uint global;
}

struct ModuleInfo {
    String name;
    HashMap{String, uint} symbols;
}

<* One `module` section of a file. `visible` lists the modules that its imports make visible, its own first. *>
struct SectionInfo {
    uint file;
    uint module_id;
    uint visible_start;
    uint visible_count;
}

<* Where a name is resolved: a module section, and the generic instance whose parameters are visible. *>
struct Context {
    uint file;
    uint section;
    TypeId generic;
}

<* One `@tag(key, value)` that an attribute expands to. *>
struct Tag {
    String key;
    ConstValue value;
    SourceSpan span;
}

struct AttributeSet {
    uint tags_start;
    uint tags_count;
    uint alignment;
    bool packed;
    bool noinit;
    bool overlap;
}

<* The use of an attribute definition: the arguments that its parameters stand for. *>
struct AttributeUse {
    Context context;
    uint definition_file;
    IdRange params;
    IdRange args;
}

struct Checker {
    Allocator allocator;
    SourceMap* sources;
    DiagnosticList* diagnostics;
    SyntaxTree[] trees;
    TypeTable types;
    List{ModuleInfo} modules;
    List{Symbol} symbols;
    HashMap{String, uint} methods;
    List{SectionInfo} sections;
    List{uint} file_sections;
    List{uint} visible;
    List{ConstValue} constants;
    List{Tag} tags;
    List{FileFacts} files;
    List{ParamInfo} params;
    List{LocalInfo} locals;
    List{GlobalInfo} globals;
    List{IoVar} io_vars;
    List{IoVar} mesh_parts;
    List{PointerArg} pointer_args;
    List{FunctionInfo} functions;
    List{uint} calls;
    List{String} owned;
    FunctionState current;
    uint facts_from;
    uint facts_to;
    String[] features;
    bool without_int64;
}

<* Where `Checker.facts` reads the facts of one file: an instance of a generic function has its own facts
   table, after the tables of the files. *>
struct FactsRedirect {
    uint from;
    uint to;
}

fn void init_checker(
    Checker* checker,
    Allocator allocator,
    SourceMap* sources,
    DiagnosticList* diagnostics,
    SyntaxTree[] trees,
    String[] features = {},
    bool without_int64 = false,
) {
    *checker = {
        .allocator     = allocator,
        .sources       = sources,
        .diagnostics   = diagnostics,
        .trees         = trees,
        .features      = features,
        .without_int64 = without_int64,
        .facts_from  = NO_FACTS_REDIRECT,
    };
    init_type_table(&checker.types, allocator);
    checker.modules.init(allocator);
    checker.symbols.init(allocator);
    checker.methods.init(allocator);
    checker.sections.init(allocator);
    checker.file_sections.init(allocator);
    checker.visible.init(allocator);
    checker.constants.init(allocator);
    checker.tags.init(allocator);
    checker.files.init(allocator);
    checker.params.init(allocator);
    checker.locals.init(allocator);
    checker.globals.init(allocator);
    checker.io_vars.init(allocator);
    checker.mesh_parts.init(allocator);
    checker.pointer_args.init(allocator);
    checker.functions.init(allocator);
    checker.calls.init(allocator);
    checker.owned.init(allocator);
    checker.current.names.init(allocator);
    checker.current.labels.init(allocator);
    foreach (&tree : trees) {
        FileFacts facts;
        facts.exprs.init(allocator);
        facts.stmt_locals.init(allocator);
        for (sz i = 0; i < tree.exprs.len(); i++) facts.exprs.push({});
        for (sz i = 0; i < tree.stmts.len(); i++) facts.stmt_locals.push(0);
        checker.files.push(facts);
    }
}

fn void destroy_checker(Checker* checker) {
    destroy_type_table(&checker.types);
    foreach (&module_id : checker.modules) module_id.symbols.free();
    checker.modules.free();
    checker.symbols.free();
    checker.methods.free();
    checker.sections.free();
    checker.file_sections.free();
    checker.visible.free();
    checker.constants.free();
    checker.tags.free();
    foreach (&facts : checker.files) {
        facts.exprs.free();
        facts.stmt_locals.free();
    }
    checker.files.free();
    checker.params.free();
    checker.locals.free();
    checker.globals.free();
    checker.io_vars.free();
    checker.mesh_parts.free();
    checker.pointer_args.free();
    checker.functions.free();
    checker.calls.free();
    foreach (&text : checker.owned) text.free(checker.allocator);
    checker.owned.free();
    checker.current.names.free();
    checker.current.labels.free();
}

fn void Checker.error(&self, SourceSpan span, String format, args...) @format(2) {
    c3slc::report_error(self.diagnostics, span, "%s", string::tformat(format, ...args));
}

fn SyntaxTree* Checker.tree(&self, uint file) => &self.trees[file];

fn Decl* Checker.decl_of(&self, DeclRef ref) => self.tree(ref.file).decl(ref.decl);

fn String Checker.own(&self, String text) {
    String copy = text.copy(self.allocator);
    self.owned.push(copy);
    return copy;
}

<* The text of the tokens `first`, `first + 2`, ... `last` joined with `::`. The result is temporary. *>
fn String Checker.path_text(&self, uint file, TokenIndex first, TokenIndex last) {
    SyntaxTree* tree = self.tree(file);
    DString text;
    text.tinit();
    for (uint index = (uint)first; index <= (uint)last; index += 2) {
        if (index > (uint)first) text.append("::");
        text.append(tree.text((TokenIndex)index));
    }
    return text.str_view();
}

fn bool path_matches(String module_name, String path) {
    if (module_name == path) return true;
    if (!module_name.ends_with(path)) return false;
    usz start = module_name.len - path.len;
    return start >= 2 && module_name[start - 2] == ':' && module_name[start - 1] == ':';
}

fn Context Checker.decl_context(&self, DeclRef ref, TypeId generic = POISON_TYPE) {
    Decl* decl = self.decl_of(ref);
    return { .file = ref.file, .section = self.file_sections[ref.file] + decl.module_index, .generic = generic };
}

// --- Symbol tables ---

fn uint Checker.module_named(&self, String name) {
    foreach (index, &module_id : self.modules) {
        if (module_id.name == name) return (uint)index;
    }
    ModuleInfo module_id = { .name = self.own(name) };
    module_id.symbols.init(self.allocator);
    self.modules.push(module_id);
    return (uint)self.modules.len() - 1;
}

<* Enter every declaration of every file in the table of its module, then find the modules that each
   section can see. *>
fn void Checker.build_symbols(&self) {
    foreach (file, &tree : self.trees) {
        self.file_sections.push((uint)self.sections.len());
        foreach (section : tree.modules) {
            String name = section.name.first == section.name.last && section.name.first == syntax::NO_TOKEN
                ? ""
                : self.path_text((uint)file, section.name.first, section.name.last);
            self.sections.push({ .file = (uint)file, .module_id = self.module_named(name) });
        }
    }
    foreach (file, &tree : self.trees) {
        foreach (index, &decl : tree.decls) {
            self.enter_decl((uint)file, (DeclId)index);
        }
    }
    foreach (index, &section : self.sections) self.find_visible_modules((uint)index);
}

fn void Checker.enter_decl(&self, uint file, DeclId id) {
    SyntaxTree* tree = self.tree(file);
    Decl* decl = tree.decl(id);
    if (decl.name == syntax::NO_TOKEN || decl.kind == CT_ASSERT || decl.kind == FAULTDEF) return;
    if (!self.feature_enabled(file, decl.attributes)) return;
    uint section = self.file_sections[file] + decl.module_index;
    uint module_id = self.sections[section].module_id;
    String name = tree.text(decl.name);
    self.symbols.push({
        .name    = name,
        .decl    = { file, id },
        .module_id  = module_id,
        .section = section,
        .type    = POISON_TYPE,
    });
    uint symbol = (uint)self.symbols.len() - 1;
    if (decl.owner != syntax::NO_TYPE) {
        TypeRef* owner = tree.type(decl.owner);
        String key = self.own(string::tformat("%s.%s", tree.text(owner.token), name));
        if (!self.methods.has_key(key)) self.methods.set(key, symbol);
        return;
    }
    ModuleInfo* info = self.modules.get_ref(module_id);
    if (try previous = info.symbols.get(name)) {
        SourceSpan span = tree.span(decl.name);
        self.error(span, "'%s' is already declared in module '%s'", name, info.name);
        return;
    }
    info.symbols.set(name, symbol);
}

<* False when the attributes hold `@feat(...)` with a condition that is false for c3slc. c3slc defines only
   the feature `C3SL`. *>
fn bool Checker.feature_enabled(&self, uint file, IdRange attributes) {
    SyntaxTree* tree = self.tree(file);
    foreach (id : tree.ids(attributes)) {
        Attribute* attribute = tree.attribute((AttrId)id);
        if (tree.text(attribute.name.last) != "@feat") continue;
        foreach (arg : tree.ids(attribute.args)) {
            if (!self.feature_value(file, (ExprId)arg)) return false;
        }
    }
    return true;
}

fn bool Checker.feature_value(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    Expr* expr = tree.expr(id);
    switch (expr.kind) {
        case NAME:
            String name = tree.text(expr.token);
            if (name == "C3SL") return true;
            foreach (feature : self.features) {
                if (feature == name) return true;
            }
            return false;
        case PAREN:
            return self.feature_value(file, expr.a);
        case UNARY:
            return expr.op == BANG && !self.feature_value(file, expr.a);
        case BINARY:
            if (expr.op == AND) return self.feature_value(file, expr.a) && self.feature_value(file, expr.b);
            if (expr.op == OR) return self.feature_value(file, expr.a) || self.feature_value(file, expr.b);
            return false;
        default:
            return false;
    }
}

fn void Checker.find_visible_modules(&self, uint index) {
    SectionInfo* section = self.sections.get_ref(index);
    SyntaxTree* tree = self.tree(section.file);
    uint file_section = index - self.file_sections[section.file];
    ModuleSection* syntax_section = tree.modules.get_ref(file_section);
    section.visible_start = (uint)self.visible.len();
    self.visible.push(section.module_id);
    for (uint i = 0; i < syntax_section.imports.count; i++) {
        Import* imported = tree.import_at((ImportId)(syntax_section.imports.start + i));
        String path = self.path_text(section.file, imported.path.first, imported.path.last);
        foreach (module_index, &module_id : self.modules) {
            if (module_id.name != path && !module_id.name.starts_with(string::tformat("%s::", path))) continue;
            if (!self.is_visible_in(section, (uint)module_index)) self.visible.push((uint)module_index);
        }
    }
    section.visible_count = (uint)self.visible.len() - section.visible_start;
}

fn bool Checker.is_visible_in(&self, SectionInfo* section, uint module_id) {
    for (uint i = section.visible_start; i < self.visible.len(); i++) {
        if (self.visible[i] == module_id) return true;
    }
    return false;
}

fn uint[] Checker.visible_modules(&self, uint section) {
    SectionInfo* info = self.sections.get_ref(section);
    return self.visible.array_view()[info.visible_start:info.visible_count];
}

<* The symbol that `name` refers to, or NO_SYMBOL after an error. A type or an attribute needs no module path
   when exactly one visible module declares it. A function, a constant, or a variable of another module
   needs the last part of the module path, as in C3. *>
fn uint Checker.lookup(&self, Context context, Name name, bool needs_path) {
    SyntaxTree* tree = self.tree(context.file);
    String text = tree.text(name.last);
    SourceSpan span = tree.span(name.last);
    uint[] visible = self.visible_modules(context.section);
    if (name.first == name.last) {
        if (try found = self.modules[visible[0]].symbols.get(text)) return found;
        if (needs_path) {
            self.error(
                span, "'%s' is not declared in this module; a name from another module needs its module path", text);
            return NO_SYMBOL;
        }
        return self.lookup_in(
            modules: visible[1..],
            path:    "",
            text:    text,
            span:    span,
        );
    }
    String path = self.path_text(context.file, name.first, (TokenIndex)((uint)name.last - 2));
    return self.lookup_in(
        modules: visible,
        path:    path,
        text:    text,
        span:    span,
    );
}

fn uint Checker.lookup_in(&self, uint[] modules, String path, String text, SourceSpan span) {
    uint result = NO_SYMBOL;
    foreach (module_id : modules) {
        ModuleInfo* info = self.modules.get_ref(module_id);
        if (path.len > 0 && !path_matches(info.name, path)) continue;
        uint? found = info.symbols.get(text);
        if (catch found) continue;
        if (result != NO_SYMBOL && result != found) {
            String first_module = self.modules[self.symbols[result].module_id].name;
            self.error(span, "'%s' is ambiguous: modules '%s' and '%s' both declare it", text, first_module, info.name);
            return NO_SYMBOL;
        }
        result = found;
    }
    if (result == NO_SYMBOL) {
        if (path.len > 0) {
            self.error(span, "'%s::%s' is not declared in a visible module", path, text);
        } else {
            self.error(span, "'%s' is not declared", text);
        }
    }
    return result;
}

fn bool Checker.is_c3sl_symbol(&self, uint symbol) => self.modules[self.symbols[symbol].module_id].name == "c3sl";

// --- Types ---

fn TypeId Checker.builtin_type(&self, TokenKind kind, SourceSpan span) {
    switch (kind) {
        case VOID: return VOID_TYPE;
        case BOOL: return BOOL_TYPE;
        case ICHAR: return ICHAR_TYPE;
        case CHAR: return CHAR_TYPE;
        case SHORT: return SHORT_TYPE;
        case USHORT: return USHORT_TYPE;
        case INT: return INT_TYPE;
        case UINT: return UINT_TYPE;
        case LONG: return LONG_TYPE;
        case ULONG: return ULONG_TYPE;
        case FLOAT16: return FLOAT16_TYPE;
        case FLOAT: return FLOAT_TYPE;
        case DOUBLE: return DOUBLE_TYPE;
        default:
            self.error(span, "this type is host-only: a shader cannot use it");
            return POISON_TYPE;
    }
}

<* The type that a type reference names, or POISON_TYPE after an error. The layout of the type may not be
   done; use complete() before a size or a member is read. *>
fn TypeId Checker.resolve_type(&self, Context context, TypeRefId id) {
    SyntaxTree* tree = self.tree(context.file);
    TypeRef ref = *tree.type(id);
    SourceSpan span = tree.span(ref.token);
    switch (ref.kind) {
        case BUILTIN:
            return self.builtin_type(tree.token(ref.token).kind, span);
        case NAMED:
            return self.named_type(context, ref, span);
        case POINTER:
            TypeId inner = self.resolve_type(context, ref.inner);
            if (inner == POISON_TYPE) return POISON_TYPE;
            return self.types.pointer(inner);
        case ARRAY:
        case VECTOR:
            TypeId inner = self.resolve_type(context, ref.inner);
            uint length = self.length_of(context, ref.length);
            if (inner == POISON_TYPE || length == 0) return POISON_TYPE;
            if (ref.kind == ARRAY) return self.types.array(inner, length);
            TypeId flat = self.types.flat(inner);
            if (!self.types.is_numeric(flat) && flat != BOOL_TYPE) {
                self.error(span, "a vector element must be a number or a bool, not '%s'", self.types.name(inner));
                return POISON_TYPE;
            }
            if (length < 2 || length > 4) {
                self.error(span, "a vector in a shader has 2 to 4 elements, not %d", length);
                return POISON_TYPE;
            }
            return self.types.vector(inner, length);
        case OPTIONAL:
            self.error(span, "an optional type is host-only: a shader cannot use it");
        case SLICE:
            TypeId inner = self.resolve_type(context, ref.inner);
            if (inner == POISON_TYPE) return POISON_TYPE;
            if (self.types.kind(inner) == RESOURCE) return self.types.array(inner, 0);
            self.error(span, "a slice is not available here");
        case FUNCTION:
            self.error(span, "a function type is host-only: a shader cannot use it");
        default:
            self.error(span, "c3sl does not support this type");
    }
    return POISON_TYPE;
}

<* The length of an array or a vector type: a constant integer above 0, or 0 after an error. *>
fn uint Checker.length_of(&self, Context context, ExprId id) {
    ConstValue? value = self.check_constant(context, id);
    if (catch value) return 0;
    SourceSpan span = self.expr_span(context.file, id);
    if (value.kind != INT || value.integer <= 0 || value.integer > uint::max) {
        self.error(span, "the length must be a constant integer above 0");
        return 0;
    }
    return (uint)value.integer;
}

fn TypeId Checker.named_type(&self, Context context, TypeRef ref, SourceSpan span) {
    SyntaxTree* tree = self.tree(context.file);
    if (ref.name.first == ref.name.last && context.generic != POISON_TYPE) {
        TypeId argument = self.generic_argument(context.generic, tree.text(ref.name.last));
        if (argument != POISON_TYPE) return argument;
    }
    TypeId matrix;
    if (self.std_matrix_named(context, ref, span, &matrix)) return matrix;
    TypeId atomic;
    if (self.std_atomic_named(context, ref, span, &atomic)) return atomic;
    uint symbol = self.lookup(context, ref.name, false);
    if (symbol == NO_SYMBOL) return POISON_TYPE;
    if (ref.args.count == 0 && context.generic != POISON_TYPE) {
        DeclRef own = self.types.get(context.generic).decl;
        DeclRef found = self.symbols[symbol].decl;
        if (own.file == found.file && own.decl == found.decl) return context.generic;
    }
    TypeId[8] args;
    uint arg_count = ref.args.count;
    if (arg_count > args.len) {
        self.error(span, "c3sl supports at most %d generic arguments", args.len);
        return POISON_TYPE;
    }
    foreach (index, arg : tree.ids(ref.args)) {
        Expr* expr = tree.expr((ExprId)arg);
        if (expr.kind != TYPE) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl supports only types as generic arguments");
            return POISON_TYPE;
        }
        args[index] = self.resolve_type(context, expr.type);
        if (args[index] == POISON_TYPE) return POISON_TYPE;
    }
    return self.symbol_type(symbol, args[:arg_count], span);
}

<* The type argument of the generic instance `instance` for the parameter `name`, or POISON_TYPE. *>
fn TypeId Checker.generic_argument(&self, TypeId instance, String name) {
    TypeInfo* info = self.types.get(instance);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    foreach (index, param : tree.ids(decl.generic_params)) {
        if (tree.text((TokenIndex)param) == name) return self.types.args[info.args_start + index];
    }
    return POISON_TYPE;
}

fn TypeId Checker.symbol_type(&self, uint index, TypeId[] args, SourceSpan span) {
    Symbol* symbol = self.symbols.get_ref(index);
    Decl* decl = self.decl_of(symbol.decl);
    if (decl.generic_params.count != args.len) {
        if (args.len == 0) {
            self.error(span, "'%s' is generic: write its arguments, as in '%s{...}'", symbol.name, symbol.name);
        } else {
            self.error(
                span, "'%s' takes %d generic arguments, not %d", symbol.name, decl.generic_params.count, args.len);
        }
        return POISON_TYPE;
    }
    switch (decl.kind) {
        case STRUCT:
        case TYPEDEF:
        case ENUM:
        case CONSTDEF:
        case BITSTRUCT:
            if (args.len > 0) return self.instance(index, args);
            if (symbol.type != POISON_TYPE) return symbol.type;
            if (symbol.state == IN_PROGRESS) {
                self.error(span, "the type '%s' refers to itself", symbol.name);
                return POISON_TYPE;
            }
            symbol.state = IN_PROGRESS;
            TypeId type = self.make_type(index, POISON_TYPE);
            symbol = self.symbols.get_ref(index);
            symbol.state = DONE;
            symbol.type = type;
            return type;
        case ALIAS:
            if (symbol.state == DONE) return symbol.type;
            if (symbol.state == IN_PROGRESS) {
                self.error(span, "the alias '%s' refers to itself", symbol.name);
                return POISON_TYPE;
            }
            symbol.state = IN_PROGRESS;
            TypeId type = self.resolve_type(self.decl_context(symbol.decl), decl.type);
            symbol = self.symbols.get_ref(index);
            symbol.state = DONE;
            symbol.type = type;
            return type;
        case UNION:
            self.error(span, "the union '%s' is host-only: a shader cannot use a union", symbol.name);
        case HOST_ONLY:
            self.error(span, "'%s' is host-only: c3sl cannot use this declaration", symbol.name);
        default:
            self.error(span, "'%s' is not a type", symbol.name);
    }
    return POISON_TYPE;
}

<* Read the facts of the file of `function` from its own table, and return the redirect before it. *>
fn FactsRedirect Checker.use_facts(&self, uint function) {
    FactsRedirect saved = { self.facts_from, self.facts_to };
    FunctionInfo* info = self.functions.get_ref(function);
    self.facts_from = info.decl.file;
    self.facts_to = info.facts_file;
    return saved;
}

fn void Checker.restore_facts(&self, FactsRedirect saved) {
    self.facts_from = saved.from;
    self.facts_to = saved.to;
}

<* The facts table of `file`, or of the generic instance that the checker or the lowering is in. *>
fn FileFacts* Checker.file_facts(&self, uint file) {
    return self.files.get_ref(file == self.facts_from ? self.facts_to : file);
}

<* A new facts table for the declarations of `file`. *>
fn uint Checker.add_facts(&self, uint file) {
    FileFacts facts;
    facts.exprs.init(self.allocator);
    facts.stmt_locals.init(self.allocator);
    for (sz i = 0; i < self.trees[file].exprs.len(); i++) facts.exprs.push({});
    for (sz i = 0; i < self.trees[file].stmts.len(); i++) facts.stmt_locals.push(0);
    self.files.push(facts);
    return (uint)self.files.len() - 1;
}

<* The name of an instance: `name{arg, ...}`. *>
fn String Checker.instance_name(&self, uint symbol, TypeId[] args) {
    DString text;
    text.tinit();
    text.appendf("%s{", self.symbols[symbol].name);
    foreach (i, arg : args) text.appendf(i > 0 ? ", %s" : "%s", self.types.name(arg));
    text.append("}");
    return self.types.own(text.str_view());
}

<* The arguments of an instance of the generic function `symbol`, one entry for each list of arguments. *>
fn TypeId Checker.function_instance(&self, uint symbol, TypeId[] args) {
    DeclRef ref = self.symbols[symbol].decl;
    foreach (index, &info : self.types.types) {
        if (info.kind != GENERIC_ARGS || info.decl.file != ref.file || info.decl.decl != ref.decl) continue;
        if (self.types.args.array_view()[info.args_start:info.args_count] == args) return (TypeId)index;
    }
    uint args_start = (uint)self.types.args.len();
    foreach (arg : args) self.types.args.push(arg);
    TypeId instance = self.types.add({
        .kind       = GENERIC_ARGS,
        .name       = self.instance_name(symbol, args),
        .decl       = ref,
        .args_start = args_start,
        .args_count = (uint)args.len,
    });
    self.instantiate_group(symbol, args);
    return instance;
}

<* C3 instantiates together the generic functions of a module that have the same generic parameters, so each
   of them must be valid for `args`. Their bodies are checked; only the instances that a shader calls are
   compiled. *>
fn void Checker.instantiate_group(&self, uint symbol, TypeId[] args) {
    Symbol first = self.symbols[symbol];
    SyntaxTree* tree = self.tree(first.decl.file);
    uint[] params = tree.ids(tree.decl(first.decl.decl).generic_params);
    for (sz index = 0; index < self.symbols.len(); index++) {
        Symbol other = self.symbols[index];
        if ((uint)index == symbol || other.module_id != first.module_id) continue;
        Decl* decl = self.decl_of(other.decl);
        if (decl.kind != FUNCTION || decl.owner != syntax::NO_TYPE || !decl.flags.has_body) continue;
        SyntaxTree* other_tree = self.tree(other.decl.file);
        uint[] other_params = other_tree.ids(decl.generic_params);
        if (other_params.len != params.len) continue;
        bool same = true;
        foreach (i, param : params) {
            if (tree.text((TokenIndex)param) != other_tree.text((TokenIndex)other_params[i])) same = false;
        }
        if (same) self.function_of((uint)index, self.function_instance((uint)index, args));
    }
}

<* The instance of a generic declaration for `args`. Each instance is made one time. *>
fn TypeId Checker.instance(&self, uint symbol, TypeId[] args) {
    DeclRef ref = self.symbols[symbol].decl;
    foreach (index, &info : self.types.types) {
        if (info.args_count != args.len || info.decl.file != ref.file || info.decl.decl != ref.decl) continue;
        if (info.format != NO_FORMAT) continue;
        if (self.types.args.array_view()[info.args_start:info.args_count] == args) return (TypeId)index;
    }
    return self.make_type(symbol, POISON_TYPE, args);
}

fn TypeId Checker.make_type(&self, uint index, TypeId generic, TypeId[] args = {}) {
    Symbol symbol = self.symbols[index];
    Decl* decl = self.decl_of(symbol.decl);
    String name = args.len > 0 ? self.instance_name(index, args) : symbol.name;
    uint args_start = (uint)self.types.args.len();
    foreach (arg : args) self.types.args.push(arg);
    TypeKind kind;
    switch (decl.kind) {
        case STRUCT: kind = STRUCT;
        case TYPEDEF: kind = TYPEDEF;
        case ENUM: kind = ENUM;
        case CONSTDEF: kind = CONSTDEF;
        default: kind = BITSTRUCT;
    }
    TypeId type = self.types.add({
        .kind       = kind,
        .name       = name,
        .decl       = symbol.decl,
        .args_start = args_start,
        .args_count = (uint)args.len,
        .is_inline  = decl.kind == TYPEDEF && decl.flags.short_body,
        .is_gpu_ptr   = kind == STRUCT && gpu_ptr_named(symbol.name) && self.is_c3sl_symbol(index),
        .is_read_only = kind == STRUCT && symbol.name == "GpuConstPtr" && self.is_c3sl_symbol(index),
        .is_gpu_address = kind == TYPEDEF && symbol.name == "GpuAddress" && self.is_c3sl_symbol(index),
    });
    if (kind == STRUCT) return type;
    if (kind == TYPEDEF && symbol.name == "RayQuery" && self.is_c3sl_symbol(index)) {
        TypeInfo* info = self.types.get(type);
        info.kind = RAY_QUERY;
        info.alignment = 1;
        info.state = DONE;
        return type;
    }
    ResourceKind resource = kind == TYPEDEF && self.is_c3sl_symbol(index) ? resource_named(symbol.name) : NONE;
    if (resource != NONE) {
        TypeInfo* info = self.types.get(type);
        info.kind = RESOURCE;
        info.resource = resource;
        info.element = args.len > 0 ? args[0] : VOID_TYPE;
        info.state = DONE;
        return type;
    }
    Context context = self.decl_context(symbol.decl, args.len > 0 ? type : POISON_TYPE);
    TypeId backing = INT_TYPE;
    if (decl.type != syntax::NO_TYPE) {
        backing = self.resolve_type(context, decl.type);
    } else if (kind != ENUM) {
        SourceSpan span = self.tree(symbol.decl.file).span(decl.name);
        self.error(span, "'%s' needs a backing type", symbol.name);
        backing = POISON_TYPE;
    }
    self.types.get(type).element = backing;
    return type;
}

<* Compute the layout of a type. False after an error. *>
fn bool Checker.complete(&self, TypeId id) {
    TypeInfo* info = self.types.get(id);
    switch (info.state) {
        case DONE:
            return info.kind != POISON;
        case IN_PROGRESS:
            if (info.kind == STRUCT) {
                SyntaxTree* tree = self.tree(info.decl.file);
                SourceSpan span = tree.span(tree.decl(info.decl.decl).name);
                self.error(span, "the struct '%s' contains itself", info.name);
            }
            return false;
        case NOT_STARTED:
            break;
    }
    info.state = IN_PROGRESS;
    if (info.kind == STRUCT) return self.layout_struct(id);
    TypeId element = info.element;
    bool ok = element != POISON_TYPE && self.complete(element);
    TypeInfo* inner = self.types.get(element);
    info = self.types.get(id);
    uint count = info.kind == ARRAY ? info.length : 1;
    info.size = inner.size * count;
    info.alignment = inner.alignment;
    info.is_signed = inner.is_signed;
    info.state = DONE;
    if (ok && info.kind == BITSTRUCT) ok = self.check_bit_fields(id);
    return ok;
}

<* Place the members of a struct with the C3 rules (language, section 5.1). *>
fn bool Checker.layout_struct(&self, TypeId id) {
    TypeInfo info = *self.types.get(id);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    Context context = self.decl_context(info.decl, info.args_count > 0 ? id : POISON_TYPE);
    AttributeSet attributes = self.read_attributes(context, decl.attributes);
    List{MemberInfo} members;
    members.tinit();
    uint offset = 0;
    uint alignment = 1;
    bool ok = true;
    foreach (member_id : tree.ids(decl.members)) {
        Member member = *tree.member((MemberId)member_id);
        SourceSpan span = tree.span(member.name != syntax::NO_TOKEN ? member.name : tree.type(member.type).token);
        if (member.kind != FIELD && member.kind != INLINE_FIELD) {
            self.error(span, "c3sl does not support nested structs, unions, or bitstructs as members yet");
            ok = false;
            continue;
        }
        TypeId type = self.resolve_type(context, member.type);
        if (type == POISON_TYPE || !self.complete(type)) {
            ok = false;
            continue;
        }
        AttributeSet member_attributes = self.read_attributes(context, member.attributes);
        TypeInfo* member_type = self.types.get(type);
        uint member_alignment = attributes.packed ? 1 : member_type.alignment;
        if (member_attributes.alignment > member_alignment) member_alignment = member_attributes.alignment;
        offset = align_up(offset, member_alignment);
        String name = member.name != syntax::NO_TOKEN ? tree.text(member.name) : member_type.name;
        foreach (&other : members) {
            if (other.name == name) {
                self.error(span, "the struct '%s' already has a member '%s'", info.name, name);
                ok = false;
            }
        }
        c3sl::AccessFlags access = self.member_access(member_attributes, type);
        members.push({ .name = name, .type = type, .offset = offset, .span = span, .access = access });
        offset += member_type.size;
        if (member_alignment > alignment) alignment = member_alignment;
    }
    if (attributes.alignment > alignment) alignment = attributes.alignment;
    TypeInfo* result = self.types.get(id);
    result.first_member = (uint)self.types.members.len();
    result.member_count = (uint)members.len();
    foreach (&member : members) self.types.members.push(*member);
    result.size = align_up(offset, alignment);
    result.alignment = alignment;
    result.state = DONE;
    Tag* layout = self.find_tag(attributes, "c3sl.layout");
    if (ok && layout && layout.value.kind == STRING && layout.value.text == "std430") {
        Std430Problem problem = self.types.std430_problem(id, indexed: true, at: tree.span(decl.name));
        if (problem.message.len > 0) self.error(problem.span, "'%s' has '@Std430', but %s", info.name, problem.message);
    }
    return ok;
}

// --- Attributes ---

<* Read a list of attributes. A user attribute expands to the `@tag` values of its definition. The
   built-in attributes `@align` and `@packed` change the layout; c3slc ignores the other built-in ones. *>
fn AttributeSet Checker.read_attributes(&self, Context context, IdRange attributes) {
    List{Tag} found;
    found.tinit();
    AttributeSet set;
    SyntaxTree* tree = self.tree(context.file);
    foreach (id : tree.ids(attributes)) {
        Attribute attribute = *tree.attribute((AttrId)id);
        self.read_attribute(
            context:   context,
            attribute: attribute,
            use:       null,
            set:       &set,
            found:     &found,
            depth:     0,
            site:      tree.span(attribute.name.last),
        );
    }
    set.tags_start = (uint)self.tags.len();
    set.tags_count = (uint)found.len();
    foreach (&tag : found) self.tags.push(*tag);
    return set;
}

<* Read one attribute. `use` is the use of the attribute definition that holds it, or null. `site` is the
   position of the attribute that the user wrote; each tag records it. *>
fn void Checker.read_attribute(
    &self,
    Context context,
    Attribute attribute,
    AttributeUse* use,
    AttributeSet* set,
    List{Tag}* found,
    uint depth,
    SourceSpan site,
) {
    SyntaxTree* tree = self.tree(context.file);
    String name = tree.text(attribute.name.last);
    SourceSpan span = tree.span(attribute.name.last);
    uint[] args = tree.ids(attribute.args);
    if (name == "@tag") {
        if (args.len != 2) {
            self.error(span, "'@tag' takes a key and a value");
            return;
        }
        ConstValue? key = self.attribute_value(context, (ExprId)args[0], use);
        ConstValue? value = self.attribute_value(context, (ExprId)args[1], use);
        if (catch key, value) return;
        if (key.kind != STRING) {
            self.error(span, "the key of '@tag' must be a string");
            return;
        }
        found.push({ .key = key.text, .value = value, .span = site });
        return;
    }
    if (name == "@align") {
        if (args.len != 1) {
            self.error(span, "'@align' takes one argument");
            return;
        }
        ConstValue? value = self.attribute_value(context, (ExprId)args[0], use);
        if (catch value) return;
        if (value.kind != INT || value.integer <= 0 || (value.integer & (value.integer - 1)) != 0) {
            self.error(span, "'@align' needs a power of 2");
            return;
        }
        set.alignment = (uint)value.integer;
        return;
    }
    if (name == "@packed") {
        set.packed = true;
        return;
    }
    if (name == "@noinit") {
        if (args.len != 0) self.error(site, "'@noinit' takes no arguments");
        if (set.noinit) self.error(site, "repeated '@noinit' attribute");
        set.noinit = true;
        return;
    }
    if (name == "@overlap") {
        set.overlap = true;
        return;
    }
    if (tree.token(attribute.name.last).kind != AT_TYPE_IDENT) return;
    if (depth >= MAX_ATTRIBUTE_DEPTH) {
        self.error(span, "the attribute '%s' expands too deeply", name);
        return;
    }
    uint symbol = self.lookup(context, attribute.name, false);
    if (symbol == NO_SYMBOL) return;
    DeclRef ref = self.symbols[symbol].decl;
    Decl* definition = self.decl_of(ref);
    if (definition.kind != ATTRDEF) {
        self.error(span, "'%s' is not an attribute", name);
        return;
    }
    if (definition.params.count != args.len) {
        self.error(span, "'%s' takes %d arguments, not %d", name, definition.params.count, args.len);
        return;
    }
    AttributeUse inner_use = {
        .context         = context,
        .definition_file = ref.file,
        .params          = definition.params,
        .args            = attribute.args,
    };
    Context definition_context = self.decl_context(ref);
    SyntaxTree* definition_tree = self.tree(ref.file);
    foreach (id : definition_tree.ids(definition.attributes)) {
        Attribute inner = *definition_tree.attribute((AttrId)id);
        self.read_attribute(
            context:   definition_context,
            attribute: inner,
            use:       &inner_use,
            set:       set,
            found:     found,
            depth:     depth + 1,
            site:      site,
        );
    }
}

<* The access modes of the access attributes in `set` (language, section 7). *>
fn c3sl::AccessFlags Checker.access_flags(&self, AttributeSet set) {
    c3sl::AccessFlags flags;
    for (uint i = set.tags_start; i < set.tags_start + set.tags_count; i++) {
        switch (self.tags[i].key) {
            case "c3sl.access.sampled": flags.sampled = true;
            case "c3sl.access.read": flags.read = true;
            case "c3sl.access.write": flags.write = true;
            case "c3sl.access.atomic": flags.atomic = true;
            case "c3sl.access.indirect": flags.indirect = true;
            default: break;
        }
    }
    return flags;
}

<* Report an access attribute in `set`, the attributes of `place`, which access attributes do not apply to. A
   helper gets its accesses from the member or the binding that the caller passes, so a parameter needs none. *>
fn void Checker.reject_access(&self, AttributeSet set, String place) {
    for (uint i = set.tags_start; i < set.tags_start + set.tags_count; i++) {
        if (!self.tags[i].key.starts_with("c3sl.access.")) continue;
        self.error(
            self.tags[i].span, "an access attribute is for a struct member or a variable with '@Binding(set, "
            "binding)', not for %s", place);
        return;
    }
}

<* The access modes of a struct member of the type `type` with the attributes `set`. A member with an access
   attribute holds a resource index or a GPU pointer, so its type must be able to hold one. *>
fn c3sl::AccessFlags Checker.member_access(&self, AttributeSet set, TypeId type) {
    c3sl::AccessFlags flags = self.access_flags(set);
    if ((uint)flags == 0 || self.types.can_select(type)) return flags;
    for (uint i = set.tags_start; i < set.tags_start + set.tags_count; i++) {
        if (!self.tags[i].key.starts_with("c3sl.access.")) continue;
        self.error(
            self.tags[i].span, "an access attribute needs a member that holds a resource index or a GPU pointer: an "
            "integer, an enum, a bitstruct, a 'GpuPtr', or an array of them");
        break;
    }
    return {};
}

<* The value of an argument in an attribute. Inside an attribute definition, a parameter name stands for
   the argument at the use, which the checker evaluates in the context of the use. *>
fn ConstValue? Checker.attribute_value(&self, Context context, ExprId id, AttributeUse* use) {
    SyntaxTree* tree = self.tree(context.file);
    Expr* expr = tree.expr(id);
    switch (expr.kind) {
        case STRING:
            String text = tree.text(expr.token);
            return { .kind = STRING, .text = text[1:^2] };
        case NAME:
            if (use && expr.name.first == expr.name.last) {
                SyntaxTree* definition_tree = self.tree(use.definition_file);
                String name = tree.text(expr.token);
                foreach (index, param : definition_tree.ids(use.params)) {
                    if (definition_tree.text(definition_tree.param((ParamId)param).name) != name) continue;
                    ExprId arg = (ExprId)self.tree(use.context.file).ids(use.args)[index];
                    return self.attribute_value(use.context, arg, null);
                }
            }
            if (use) {
                self.error(
                    self.expr_span(context.file, id), "this attribute argument must be a parameter or a constant");
                return BAD_LITERAL~;
            }
            return self.check_constant(context, id);
        case INIT_LIST:
            List{ConstValue} values;
            values.tinit();
            foreach (element : tree.ids(expr.list)) values.push(self.attribute_value(context, (ExprId)element, use)!);
            ConstValue list = {
                .kind       = LIST,
                .list_start = (uint)self.constants.len(),
                .list_count = (uint)values.len(),
            };
            foreach (&value : values) self.constants.push(*value);
            return list;
        default:
            return self.check_constant(context, id);
    }
}

<* The value of the first tag with the key `key`, or a value of kind NONE. *>
fn Tag* Checker.find_tag(&self, AttributeSet set, String key) {
    for (uint i = set.tags_start; i < set.tags_start + set.tags_count; i++) {
        if (self.tags[i].key == key) return self.tags.get_ref(i);
    }
    return null;
}

fn ConstValue Checker.list_element(&self, ConstValue list, uint index) => self.constants[(sz)(list.list_start + index)];

fn bool gpu_ptr_named(String name) => name == "GpuPtr" || name == "GpuConstPtr";
