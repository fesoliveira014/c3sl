module c3slc::check @private;
import std::collections::list;
import c3slc, c3slc::syntax @public;

enum Stage {
    NONE,
    VERTEX,
    FRAGMENT,
    COMPUTE,
    TASK,
    MESH,
    RAY_TRACING,
}

enum ParamRole {
    NONE,
    PUSH,
    BUILTIN,
}

enum BuiltinValue {
    NONE,
    GLOBAL_INVOCATION_ID,
    LOCAL_INVOCATION_ID,
    LOCAL_INVOCATION_INDEX,
    WORK_GROUP_ID,
    NUM_WORK_GROUPS,
}

struct ParamInfo {
    String name;
    TypeId type;
    SourceSpan span;
    ExprId default_value;
    ParamRole role;
    BuiltinValue builtin;
    AttributeSet attributes;
}

<* A local variable or a parameter of a function body. `constant` is an index + 1 into
   `Checker.constants` for a `const` local, or 0. *>
struct LocalInfo {
    String name;
    TypeId type;
    SourceSpan span;
    bool is_const;
    bool is_param;
    uint constant;
}

<* A function, or a method of one generic instance. The parameters are in `Checker.params`. After its
   body is checked, its locals are in `Checker.locals`: the parameters first, then the local variables. *>
struct FunctionInfo {
    uint symbol;
    DeclRef decl;
    TypeId instance;
    TypeId result;
    uint params_start;
    uint params_count;
    uint locals_start;
    uint locals_count;
    AttributeSet attributes;
    Stage stage;
    uint[3] local_size;
    bool is_builtin;
    bool checked;
    uint calls_start;
    uint calls_count;
}

struct ScopeEntry {
    String name;
    uint local;
}

<* The function body that the checker is in. `calls` collects the functions that it calls. `pointer_allowed`
   is set just before an expression is checked in a place where a local pointer is allowed (language,
   section 4.5); check_expr moves it to `pointer_here` for that one expression. *>
struct FunctionState {
    bool active;
    bool pointer_allowed;
    bool pointer_here;
    uint function;
    TypeId result;
    List{ScopeEntry} names;
    uint loop_depth;
}

// --- Signatures ---

<* The signature of a function, made one time for each symbol and generic instance. *>
fn uint Checker.function_of(&self, uint symbol, TypeId instance) {
    foreach (index, &info : self.functions) {
        if (info.symbol == symbol && info.instance == instance) return (uint)index;
    }
    DeclRef ref = self.symbols[symbol].decl;
    SyntaxTree* tree = self.tree(ref.file);
    Decl decl = *tree.decl(ref.decl);
    Context context = self.decl_context(ref, instance);
    TypeId owner = instance;
    if (decl.owner != syntax::NO_TYPE && owner == POISON_TYPE) owner = self.resolve_type(context, decl.owner);
    FunctionInfo info = {
        .symbol       = symbol,
        .decl         = ref,
        .instance     = instance,
        .result       = self.resolve_type(context, decl.type),
        .params_start = (uint)self.params.len(),
        .is_builtin   = !decl.flags.has_body && self.is_c3sl_symbol(symbol),
    };
    foreach (id : tree.ids(decl.params)) {
        Param param = *tree.param((ParamId)id);
        SourceSpan span = param.name != syntax::NO_TOKEN ? tree.span(param.name) : tree.span(decl.name);
        String name = param.name != syntax::NO_TOKEN ? tree.text(param.name) : "";
        if (param.flags.variadic || param.flags.compile_time || param.flags.lazy) {
            self.error(span, "c3sl does not support variadic, compile-time, or lazy parameters");
        }
        TypeId type;
        if (param.type != syntax::NO_TYPE) {
            type = self.resolve_type(context, param.type);
        } else if (name == "self" && owner != POISON_TYPE) {
            type = param.flags.by_ref ? self.types.pointer(owner) : owner;
        } else {
            self.error(span, "the parameter '%s' needs a type", name);
            type = POISON_TYPE;
        }
        self.params.push({
            .name          = name,
            .type          = type,
            .span          = span,
            .default_value = param.default_value,
            .attributes    = self.read_attributes(context, param.attributes),
        });
    }
    info.params_count = (uint)self.params.len() - info.params_start;
    foreach (&param : self.params.array_view()[info.params_start:info.params_count]) {
        if (param.type != POISON_TYPE && !self.check_pointer_use(param.type, param.span, true)) {
            param.type = POISON_TYPE;
        }
    }
    if (info.result != POISON_TYPE && !self.check_pointer_use(info.result, tree.span(decl.name), false)) {
        info.result = POISON_TYPE;
    }
    info.attributes = self.read_attributes(context, decl.attributes);
    self.functions.push(info);
    uint function = (uint)self.functions.len() - 1;
    self.read_stage(function);
    return function;
}

<* Read the stage attribute of a function. A function with one is an entry point (language, section 8). *>
fn void Checker.read_stage(&self, uint function) {
    FunctionInfo* info = self.functions.get_ref(function);
    Tag* tag = self.find_tag(info.attributes, "c3sl.stage");
    if (!tag) return;
    SourceSpan span = tag.span;
    String stage = tag.value.text;
    switch {
        case stage == "compute":
            info.stage = COMPUTE;
        case stage == "vertex" || stage == "fragment":
            info.stage = stage == "vertex" ? Stage.VERTEX : Stage.FRAGMENT;
            self.error(span, "the %s stage is planned for phase 2", stage);
        case stage == "task" || stage == "mesh":
            info.stage = stage == "task" ? Stage.TASK : Stage.MESH;
            self.error(span, "the %s stage is planned for phase 4", stage);
        default:
            info.stage = RAY_TRACING;
            self.error(span, "the ray tracing stages are planned for phase 4");
    }
}

// --- The program ---

<* Check every declaration of the `.c3sl` files, and every declaration that they use. *>
fn void Checker.check_program(&self) {
    self.build_symbols();
    foreach (file, &tree : self.trees) {
        if (!c3slc::source_file(self.sources, tree.tokens.source).path.ends_with(".c3sl")) continue;
        foreach (index, &decl : tree.decls) {
            uint symbol = self.symbol_of_decl({ (uint)file, (DeclId)index });
            if (symbol == NO_SYMBOL) {
                if (decl.kind == CT_ASSERT) {
                    self.error(tree.span(decl.first), "'$assert' is planned for phase 3");
                }
                continue;
            }
            self.check_declaration(symbol);
        }
    }
    self.check_recursion();
}

fn void Checker.check_declaration(&self, uint symbol) {
    Symbol info = self.symbols[symbol];
    Decl* decl = self.decl_of(info.decl);
    SourceSpan span = self.tree(info.decl.file).span(decl.name);
    switch (decl.kind) {
        case STRUCT:
        case TYPEDEF:
        case ENUM:
        case CONSTDEF:
        case BITSTRUCT:
        case ALIAS:
            if (decl.generic_params.count > 0) return;
            TypeId type = self.symbol_type(symbol, {}, span);
            if (type != POISON_TYPE) self.complete(type);
        case CONST:
            self.symbol_constant(symbol);
        case FUNCTION:
            if (decl.owner != syntax::NO_TYPE) {
                self.error(span, "methods are planned for phase 3");
                return;
            }
            if (decl.generic_params.count > 0) {
                self.error(span, "generic functions are planned for phase 3");
                return;
            }
            uint function = self.function_of(symbol, POISON_TYPE);
            if (decl.flags.has_body) self.check_body(function);
            if (self.functions[function].stage == COMPUTE) self.check_entry_point(function);
        case GLOBAL:
            self.symbol_global(symbol);
        case UNION:
            self.error(span, "a shader file cannot declare a union");
        case HOST_ONLY:
            self.error(span, "c3sl does not support this declaration in a shader file");
        default:
            break;
    }
}

// --- Entry points ---

fn BuiltinValue builtin_named(String name) {
    switch {
        case name == "global_invocation_id": return GLOBAL_INVOCATION_ID;
        case name == "local_invocation_id": return LOCAL_INVOCATION_ID;
        case name == "local_invocation_index": return LOCAL_INVOCATION_INDEX;
        case name == "work_group_id": return WORK_GROUP_ID;
        case name == "num_work_groups": return NUM_WORK_GROUPS;
        default: return NONE;
    }
}

fn TypeId Checker.builtin_type_of(&self, BuiltinValue value) {
    return value == LOCAL_INVOCATION_INDEX ? UINT_TYPE : self.types.vector(UINT_TYPE, 3);
}

<* Check a compute entry point: its local size, its result, and the role of each parameter
   (language, sections 8.1 and 8.3). *>
fn void Checker.check_entry_point(&self, uint function) {
    FunctionInfo info = self.functions[function];
    SyntaxTree* tree = self.tree(info.decl.file);
    SourceSpan name_span = tree.span(tree.decl(info.decl.decl).name);
    Tag* local_size = self.find_tag(info.attributes, "c3sl.local_size");
    if (!local_size) {
        self.error(name_span, "a compute entry point needs '@LocalSize(x, y, z)'");
    } else {
        for (uint axis = 0; axis < 3; axis++) {
            ConstValue value = self.list_element(local_size.value, axis);
            if (value.kind != INT || value.integer < 1 || value.integer > uint::max) {
                self.error(local_size.span, "each size of '@LocalSize' must be an integer of 1 or more");
                break;
            }
            self.functions.get_ref(function).local_size[axis] = (uint)value.integer;
        }
    }
    if (info.result != VOID_TYPE && info.result != POISON_TYPE) {
        self.error(name_span, "a compute entry point returns 'void'");
    }
    bool has_push = false;
    for (uint i = 0; i < info.params_count; i++) {
        ParamInfo* param = self.params.get_ref((sz)(info.params_start + i));
        if (param.type == POISON_TYPE) continue;
        Tag* push = self.find_tag(param.attributes, "c3sl.push");
        Tag* builtin = self.find_tag(param.attributes, "c3sl.builtin");
        if (push && builtin) {
            self.error(param.span, "the parameter '%s' cannot be the push block and a built-in value", param.name);
            continue;
        }
        if (push) {
            if (has_push) self.error(param.span, "an entry point has at most one '@Push' parameter");
            has_push = true;
            param = self.params.get_ref((sz)(info.params_start + i));
            param.role = PUSH;
            if (self.types.kind(param.type) != STRUCT) {
                self.error(param.span, "the push block must be a struct, not '%s'", self.types.name(param.type));
                continue;
            }
            self.check_gpu_type(param.type, param.span);
            continue;
        }
        if (builtin) {
            BuiltinValue value = builtin_named(builtin.value.text);
            param = self.params.get_ref((sz)(info.params_start + i));
            if (value == NONE) {
                self.error(
                    param.span, "the built-in value '%s' is not available in a compute entry point",
                    builtin.value.text);
                continue;
            }
            TypeId expected = self.builtin_type_of(value);
            param = self.params.get_ref((sz)(info.params_start + i));
            param.role = BUILTIN;
            param.builtin = value;
            if (param.type != expected) {
                self.error(
                    param.span, "the built-in value '%s' has the type '%s', not '%s'", builtin.value.text,
                    self.types.name(expected), self.types.name(param.type));
            }
            continue;
        }
        self.error(
            param.span,
            "a parameter of an entry point needs an interface attribute, such as '@Push' or '@GlobalInvocationId'");
    }
}

// --- Bodies ---

<* Check the body of a function. Its parameters become its first locals. *>
fn void Checker.check_body(&self, uint function) {
    FunctionInfo* info = self.functions.get_ref(function);
    if (info.checked) return;
    info.checked = true;
    info.locals_start = (uint)self.locals.len();
    info.calls_start = (uint)self.calls.len();
    Decl decl = *self.decl_of(info.decl);
    Context context = self.decl_context(info.decl, info.instance);
    self.current.active = true;
    self.current.function = function;
    self.current.result = info.result;
    self.current.loop_depth = 0;
    self.current.names.clear();
    for (uint i = 0; i < info.params_count; i++) {
        ParamInfo param = self.params[(sz)(info.params_start + i)];
        if (param.name.len == 0) continue;
        self.add_local(
            name:     param.name,
            type:     param.type,
            span:     param.span,
            is_const: false,
            is_param: true,
            constant: 0,
        );
    }
    if (decl.flags.short_body) {
        if (info.result == VOID_TYPE) {
            self.check_expr(context, decl.value);
        } else {
            self.current.pointer_allowed = info.result == POISON_TYPE;
            self.check_expr(context, decl.value, info.result);
            self.convert(context, decl.value, info.result);
        }
    } else {
        self.check_stmt(context, decl.body);
        if (info.result != VOID_TYPE && info.result != POISON_TYPE && !self.always_returns(context.file, decl.body)) {
            SyntaxTree* tree = self.tree(context.file);
            self.error(tree.span(decl.name), "the function '%s' can end without a 'return'", tree.text(decl.name));
        }
    }
    info = self.functions.get_ref(function);
    info.locals_count = (uint)self.locals.len() - info.locals_start;
    info.calls_count = (uint)self.calls.len() - info.calls_start;
    self.current.active = false;
}

fn uint Checker.add_local(
    &self,
    String name,
    TypeId type,
    SourceSpan span,
    bool is_const,
    bool is_param,
    uint constant,
) {
    if (self.find_local(name) != NO_SYMBOL) {
        self.error(span, "'%s' is already declared in this function", name);
    }
    self.locals.push({
        .name     = name,
        .type     = type,
        .span     = span,
        .is_const = is_const,
        .is_param = is_param,
        .constant = constant,
    });
    uint local = (uint)self.locals.len() - 1;
    self.current.names.push({ .name = name, .local = local });
    return local;
}

fn void Checker.add_call(&self, uint function) {
    if (self.current.active) self.calls.push(function);
}

fn void Checker.check_stmt(&self, Context context, StmtId id) {
    if (id == syntax::NO_STMT) return;
    SyntaxTree* tree = self.tree(context.file);
    Stmt stmt = *tree.stmt(id);
    SourceSpan span = tree.span(stmt.token);
    switch (stmt.kind) {
        case EMPTY:
            break;
        case BLOCK:
            sz mark = self.current.names.len();
            foreach (child : tree.ids(stmt.list)) self.check_stmt(context, (StmtId)child);
            self.current.names.size = mark;
        case EXPR:
            self.check_expr(context, stmt.a);
        case LOCAL:
            self.check_local(context, id, stmt);
        case IF:
            self.check_branch_condition(context, stmt.a);
            self.check_scoped(context, stmt.body);
            self.check_scoped(context, stmt.other);
        case WHILE:
            self.check_branch_condition(context, stmt.a);
            self.check_loop_body(context, stmt.body);
        case DO_WHILE:
            self.check_loop_body(context, stmt.body);
            self.check_branch_condition(context, stmt.a);
        case FOR:
            sz mark = self.current.names.len();
            foreach (init : tree.ids(stmt.list)) self.check_stmt(context, (StmtId)init);
            if (stmt.a != syntax::NO_EXPR) self.check_branch_condition(context, stmt.a);
            foreach (step : tree.ids(stmt.steps)) self.check_expr(context, (ExprId)step);
            self.check_loop_body(context, stmt.body);
            self.current.names.size = mark;
        case RETURN:
            self.check_return(context, stmt, span);
        case BREAK:
        case CONTINUE:
            if (stmt.label != syntax::NO_TOKEN) {
                self.error(span, "a labelled 'break' or 'continue' is not supported yet");
            } else if (self.current.loop_depth == 0) {
                self.error(span, "'%s' is only allowed inside a loop", tree.text(stmt.token));
            }
        case ASSERT:
            self.check_branch_condition(context, stmt.a);
        case SWITCH:
        case FOREACH:
        case DEFER:
        case NEXTCASE:
        case CASE:
        case DEFAULT:
            self.error(span, "'%s' is planned for phase 3", tree.text(stmt.token));
        case CT_ASSERT:
            self.error(span, "'$assert' is planned for phase 3");
        case NONE:
            break;
    }
}

fn void Checker.check_scoped(&self, Context context, StmtId id) {
    sz mark = self.current.names.len();
    self.check_stmt(context, id);
    self.current.names.size = mark;
}

fn void Checker.check_loop_body(&self, Context context, StmtId id) {
    self.current.loop_depth++;
    self.check_scoped(context, id);
    self.current.loop_depth--;
}

fn void Checker.check_branch_condition(&self, Context context, ExprId id) {
    if (self.check_expr(context, id) != POISON_TYPE) self.check_condition(context, id);
}

fn void Checker.check_local(&self, Context context, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(stmt.name);
    bool is_const = stmt.by_ref;
    TypeId type = POISON_TYPE;
    if (stmt.type != syntax::NO_TYPE) {
        type = self.resolve_type(context, stmt.type);
        if (type == VOID_TYPE) {
            self.error(span, "a variable cannot have the type 'void'");
            type = POISON_TYPE;
        }
        if (type != POISON_TYPE && !self.complete(type)) type = POISON_TYPE;
        if (type != POISON_TYPE && !self.check_pointer_use(type, span, true)) type = POISON_TYPE;
    }
    bool pointer = type != POISON_TYPE && self.types.kind(type) == POINTER;
    if (pointer && stmt.a == syntax::NO_EXPR) {
        self.error(span, "a local pointer gets its target in its declaration, as in 'uint* p = &x;'");
    }
    uint constant = 0;
    if (stmt.a != syntax::NO_EXPR) {
        self.current.pointer_allowed = pointer;
        TypeId value = self.check_expr(context, stmt.a, type);
        if (stmt.type == syntax::NO_TYPE) type = value;
        self.convert(context, stmt.a, type);
        if (is_const) {
            ConstValue* found = self.constant_of(context.file, stmt.a);
            if (!found && value != POISON_TYPE) {
                self.error(
                    self.expr_span(context.file, stmt.a), "the value of a constant must be known at compile time");
            } else if (found) {
                constant = self.add_constant(self.convert_value(*found, value, type));
            }
        }
    } else if (is_const) {
        self.error(span, "a constant needs a value");
    }
    uint first = self.add_local(
        name:     tree.text(stmt.name),
        type:     type,
        span:     span,
        is_const: is_const,
        is_param: false,
        constant: constant,
    );
    foreach (more : tree.ids(stmt.steps)) {
        self.add_local(
            name:     tree.text((TokenIndex)more),
            type:     type,
            span:     tree.span((TokenIndex)more),
            is_const: false,
            is_param: false,
            constant: 0,
        );
    }
    *self.files.get_ref(context.file).stmt_locals.get_ref((sz)id) = first;
}

fn void Checker.check_return(&self, Context context, Stmt stmt, SourceSpan span) {
    TypeId result = self.current.result;
    if (stmt.a == syntax::NO_EXPR) {
        if (result != VOID_TYPE && result != POISON_TYPE) self.error(
            span, "this function must return a '%s'", self.types.name(result));
        return;
    }
    if (result == VOID_TYPE) {
        self.check_expr(context, stmt.a);
        self.error(span, "a 'void' function cannot return a value");
        return;
    }
    self.current.pointer_allowed = result == POISON_TYPE;
    self.check_expr(context, stmt.a, result);
    self.convert(context, stmt.a, result);
}

<* True when every path through the statement ends with a `return`. *>
fn bool Checker.always_returns(&self, uint file, StmtId id) {
    if (id == syntax::NO_STMT) return false;
    SyntaxTree* tree = self.tree(file);
    Stmt* stmt = tree.stmt(id);
    switch (stmt.kind) {
        case RETURN:
            return true;
        case BLOCK:
            foreach (child : tree.ids(stmt.list)) {
                if (self.always_returns(file, (StmtId)child)) return true;
            }
            return false;
        case IF:
            if (stmt.other == syntax::NO_STMT) return false;
            return self.always_returns(file, stmt.body) && self.always_returns(file, stmt.other);
        default:
            return false;
    }
}

<* Report a function that calls itself, directly or through other functions (language, section 10). *>
fn void Checker.check_recursion(&self) {
    sz count = self.functions.len();
    List{char} state;
    state.tinit();
    for (sz i = 0; i < count; i++) state.push(0);
    for (sz i = 0; i < count; i++) {
        if (state[i] == 0) self.visit_calls((uint)i, &state);
    }
}

fn void Checker.visit_calls(&self, uint function, List{char}* state) {
    state.set(function, 1);
    FunctionInfo info = self.functions[function];
    for (uint i = 0; i < info.calls_count; i++) {
        uint callee = self.calls[(sz)(info.calls_start + i)];
        if ((*state)[callee] == 1) {
            DeclRef ref = self.functions[callee].decl;
            SyntaxTree* tree = self.tree(ref.file);
            self.error(
                tree.span(tree.decl(ref.decl).name), "'%s' calls itself; recursion is not allowed in a shader",
                self.symbols[self.functions[callee].symbol].name);
            continue;
        }
        if ((*state)[callee] == 0) self.visit_calls(callee, state);
    }
    state.set(function, 2);
}
