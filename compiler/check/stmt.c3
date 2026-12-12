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
    RAY_GENERATION,
    MISS,
    CLOSEST_HIT,
    ANY_HIT,
    INTERSECTION,
    CALLABLE,
}

<* The role of a parameter of an entry point: the push block, an interface value (`Checker.io_vars`), an
   output array of a mesh shader, the task payload (language, section 8.4), or the data of a ray tracing
   stage: the incoming payload, the hit attribute, or the incoming callable data (language, section 8.5). The
   last three roles are module variables of the entry point: `ParamInfo.global`. *>
enum ParamRole {
    NONE,
    PUSH,
    INTERFACE,
    MESH_OUTPUT,
    TASK_PAYLOAD,
    RAY_DATA,
}

<* A built-in function that only some stages can use, directly or through a call. TRACE: `trace_ray`.
   CALL_CALLABLE: `execute_callable`. *>
enum StageUse {
    FRAGMENT_ONLY,
    MESH_ONLY,
    TASK_ONLY,
    TRACE,
    CALL_CALLABLE,
    INTERSECTION_ONLY,
    ANY_HIT_ONLY,
}

enum BuiltinValue {
    NONE,
    GLOBAL_INVOCATION_ID,
    LOCAL_INVOCATION_ID,
    LOCAL_INVOCATION_INDEX,
    WORK_GROUP_ID,
    NUM_WORK_GROUPS,
    POSITION,
    POINT_SIZE,
    CLIP_DISTANCE,
    VERTEX_INDEX,
    INSTANCE_INDEX,
    DRAW_INDEX,
    FRONT_FACING,
    SAMPLE_INDEX,
    PRIMITIVE_ID,
    FRAG_DEPTH,
    SAMPLE_MASK,
    CULL_PRIMITIVE,
    PRIMITIVE_POINT_INDICES,
    PRIMITIVE_LINE_INDICES,
    PRIMITIVE_TRIANGLE_INDICES,
    SUBGROUP_SIZE,
    SUBGROUP_INVOCATION_ID,
    SUBGROUP_ID,
    NUM_SUBGROUPS,
    LAUNCH_ID,
    LAUNCH_SIZE,
    WORLD_RAY_ORIGIN,
    WORLD_RAY_DIRECTION,
    OBJECT_RAY_ORIGIN,
    OBJECT_RAY_DIRECTION,
    RAY_TMIN,
    RAY_TMAX,
    INSTANCE_CUSTOM_INDEX,
    INSTANCE_ID,
    HIT_KIND,
    INCOMING_RAY_FLAGS,
    RAY_GEOMETRY_INDEX,
    OBJECT_TO_WORLD,
    WORLD_TO_OBJECT,
    LAYER,
    VIEWPORT_INDEX,
    VIEW_INDEX,
    HELPER_INVOCATION,
    BASE_VERTEX,
    BASE_INSTANCE,
    POINT_COORD,
    BARY_COORD,
    BARY_COORD_NO_PERSP,
}

struct ParamInfo {
    String name;
    TypeId type;
    SourceSpan span;
    ExprId default_value;
    ParamRole role;
    BuiltinValue builtin;
    AttributeSet attributes;
    uint global;
    bool ray_data;
    GlobalKind ray_data_kind;
}

<* A local variable or a parameter of a function body. `constant` is an index + 1 into
   `Checker.constants` for a `const` local, or 0. *>
struct LocalInfo {
    String name;
    TypeId type;
    SourceSpan span;
    bool is_const;
    bool is_param;
    bool is_compile_time;
    bool noinit;
    uint constant;
    uint global;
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
    uint[2] mesh_limits;
    uint mesh_index_count;
    uint mesh_parts_start;
    bool early_fragment_tests;
    bool depth_less;
    bool no_contraction;
    bool far_exits;
    bool is_builtin;
    bool checked;
    bool generic_instance;
    bool called;
    bool body_error_reported;
    uint facts_file;
    uint calls_start;
    uint calls_count;
    uint io_start;
    uint io_count;
    String[7] stage_uses;
}

struct ScopeEntry {
    String name;
    uint local;
}

<* The label of a loop or a `switch` around the statement that the checker is in. `break_depth` and
   `loop_depth` are the depths inside it. *>
struct LabelEntry {
    String name;
    uint break_depth;
    uint loop_depth;
    bool is_loop;
}

<* The function body that the checker is in. `calls` collects the functions that it calls. `pointer_allowed`
   is set just before an expression is checked in a place where a local pointer is allowed (language,
   section 4.5); check_expr moves it to `pointer_here` for that one expression. `resource_allowed`,
   `ray_query_allowed`, `runtime_array_allowed`, and `buffer_array_allowed` work in the same way for a
   resource, a ray query, the array without a length of a storage buffer, and an array of buffers (language,
   sections 9, 8.6, and 9.1). *>
struct FunctionState {
    bool active;
    bool in_body;
    bool pointer_allowed;
    bool pointer_here;
    bool resource_allowed;
    bool runtime_array_allowed;
    bool buffer_array_allowed;
    bool ray_query_allowed;
    bool ray_query_here;
    uint function;
    TypeId result;
    List{ScopeEntry} names;
    List{LabelEntry} labels;
    uint label_floor;
    uint loop_depth;
    uint break_depth;
    uint switch_depth;
    bool in_defer;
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
    TypeId owner = decl.owner != syntax::NO_TYPE ? instance : POISON_TYPE;
    if (decl.owner != syntax::NO_TYPE && owner == POISON_TYPE) owner = self.resolve_type(context, decl.owner);
    bool generic = decl.generic_params.count > 0 && instance != POISON_TYPE;
    FunctionInfo info = {
        .symbol       = symbol,
        .decl         = ref,
        .instance     = instance,
        .facts_file   = generic ? self.add_facts(ref.file) : ref.file,
        .generic_instance = generic,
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
        AttributeSet attributes = self.read_attributes(context, param.attributes);
        self.reject_access(attributes, "a parameter");
        bool output_slice = param.type != syntax::NO_TYPE && tree.type(param.type).kind == SLICE;
        if (output_slice && self.find_tag(attributes, "c3sl.io")) {
            TypeId inner = self.resolve_type(context, tree.type(param.type).inner);
            type = inner == POISON_TYPE ? POISON_TYPE : self.types.array(inner, 0);
        } else if (param.type != syntax::NO_TYPE) {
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
            .attributes    = attributes,
        });
    }
    info.params_count = (uint)self.params.len() - info.params_start;
    foreach (&param : self.params.array_view()[info.params_start:info.params_count]) {
        if (info.is_builtin && param.type != POISON_TYPE && self.holds_resource(param.type)) continue;
        if (param.type != POISON_TYPE && self.types.kind(param.type) == RAY_QUERY) {
            self.error(param.span, "a ray query parameter is a local pointer, as in 'RayQuery* query'");
            param.type = POISON_TYPE;
            continue;
        }
        if (param.type != POISON_TYPE && !self.check_pointer_use(param.type, param.span, true)) {
            param.type = POISON_TYPE;
        }
    }
    if (info.result != POISON_TYPE && !self.check_pointer_use(info.result, tree.span(decl.name), false)) {
        info.result = POISON_TYPE;
    }
    info.attributes = self.read_attributes(context, decl.attributes);
    self.reject_access(info.attributes, "a function");
    info.no_contraction = self.find_tag(info.attributes, "c3sl.no_contraction") != null;
    self.functions.push(info);
    uint function = (uint)self.functions.len() - 1;
    self.read_stage(function);
    Tag* less = self.find_tag(info.attributes, "c3sl.depth_less");
    if (less && self.functions[function].stage != FRAGMENT) {
        self.error(less.span, "'@DepthLess' is only for fragment entry points");
    }
    if (self.functions[function].stage != NONE) return function;
    foreach (&param : self.params.array_view()[info.params_start:info.params_count]) {
        Tag* tag = self.find_tag(param.attributes, "c3sl.io");
        if (!tag) continue;
        self.error(param.span, "'%s' is only for a parameter of an entry point", stage_io_attribute(tag.value.text));
    }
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
        case stage == "task" || stage == "mesh":
            info.stage = stage == "task" ? Stage.TASK : Stage.MESH;
        case stage == "ray_generation": info.stage = RAY_GENERATION;
        case stage == "miss": info.stage = MISS;
        case stage == "closest_hit": info.stage = CLOSEST_HIT;
        case stage == "any_hit": info.stage = ANY_HIT;
        case stage == "intersection": info.stage = INTERSECTION;
        case stage == "callable": info.stage = CALLABLE;
        default:
            self.error(span, "the stage '%s' is not known", stage);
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
                    self.check_ct_assert(self.decl_context({ (uint)file, (DeclId)index }), *tree.stmt(decl.body));
                }
                continue;
            }
            self.check_declaration(symbol);
        }
    }
    // A generic instance, and a function of a shared `.c3` file that a shader calls, is checked here. Checking
    // one body can call more functions, so this repeats until no function is left.
    for (bool more = true; more;) {
        more = false;
        for (sz function = 0; function < self.functions.len(); function++) {
            FunctionInfo info = self.functions[function];
            if (info.checked || !self.decl_of(info.decl).flags.has_body) continue;
            if (info.facts_file >= self.trees.len || (info.called && self.in_shared_file(info.decl))) {
                self.check_body((uint)function);
                more = true;
            }
        }
    }
    self.check_recursion();
    self.resolve_ray_data();
    self.check_stage_uses();
}

<* True when the declaration is in a shared `.c3` file (language, section 10). *>
fn bool Checker.in_shared_file(&self, DeclRef ref) {
    return c3slc::source_file(self.sources, self.tree(ref.file).tokens.source).path.ends_with(".c3");
}

<* A shader calls `name`, a function of a shared `.c3` file whose body c3sl cannot parse. The error is the
   first syntax error of that body, at its place in the `.c3` file, one time for each function. *>
fn void Checker.report_body_error(&self, uint function, String name) {
    FunctionInfo* info = self.functions.get_ref(function);
    if (info.body_error_reported) return;
    info.body_error_reported = true;
    SyntaxTree* tree = self.tree(info.decl.file);
    Diagnostic error = tree.body_errors[(sz)tree.decl(info.decl.decl).body_error];
    self.error(error.span, "c3sl cannot compile the body of '%s', which a shader calls: %s", name, error.message);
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
            if (decl.generic_params.count > 0) {
                if (decl.owner != syntax::NO_TYPE) {
                    self.error(span, "a method cannot have generic parameters, as in C3; make the struct generic");
                }
                return;
            }
            if (decl.owner != syntax::NO_TYPE && !self.check_method_decl(symbol)) return;
            uint function = self.function_of(symbol, POISON_TYPE);
            Stage stage = self.functions[function].stage;
            if (stage != NONE) self.check_entry_point(function);
            if (decl.flags.has_body) self.check_body(function);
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

// --- Bodies ---

<* Check the body of a function. Its parameters become its first locals. *>
fn void Checker.check_body(&self, uint function) {
    FunctionInfo* info = self.functions.get_ref(function);
    if (info.checked) return;
    info.checked = true;
    if (self.decl_of(info.decl).flags.body_error) return;
    info.locals_start = (uint)self.locals.len();
    info.calls_start = (uint)self.calls.len();
    Decl decl = *self.decl_of(info.decl);
    Context context = self.decl_context(info.decl, info.instance);
    FactsRedirect saved = self.use_facts(function);
    defer self.restore_facts(saved);
    self.current.active = true;
    self.current.in_body = true;
    self.current.function = function;
    // Checking the body can add functions and move `self.functions`, so `info` is not read after it.
    TypeId result = info.result;
    self.current.result = result;
    self.current.loop_depth = 0;
    self.current.break_depth = 0;
    self.current.switch_depth = 0;
    self.current.in_defer = false;
    self.current.names.clear();
    self.current.labels.clear();
    self.current.label_floor = 0;
    for (uint i = 0; i < info.params_count; i++) {
        ParamInfo param = self.params[(sz)(info.params_start + i)];
        if (param.name.len == 0) continue;
        uint local = self.add_local(
            name:     param.name,
            type:     param.type,
            span:     param.span,
            is_const: false,
            is_param: true,
            constant: 0,
        );
        self.locals.get_ref(local).global = param.global;
    }
    if (decl.flags.short_body) {
        if (result == VOID_TYPE) {
            self.check_expr(context, decl.value);
        } else {
            self.current.pointer_allowed = result == POISON_TYPE;
            self.check_expr(context, decl.value, result);
            self.convert(context, decl.value, result);
        }
    } else {
        self.check_stmt(context, decl.body);
        if (result != VOID_TYPE && result != POISON_TYPE && !self.always_returns(context.file, decl.body)) {
            SyntaxTree* tree = self.tree(context.file);
            self.error(tree.span(decl.name), "the function '%s' can end without a 'return'", tree.text(decl.name));
        }
    }
    info = self.functions.get_ref(function);
    info.locals_count = (uint)self.locals.len() - info.locals_start;
    info.calls_count = (uint)self.calls.len() - info.calls_start;
    self.current.active = false;
    self.current.in_body = false;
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
    if (name.len > 0 && self.find_local(name) != NO_SYMBOL) {
        self.error(span, "'%s' is already declared in this function", name);
    }
    if (!is_const && !is_param) self.check_narrow_variable(type, span);
    self.locals.push({
        .name     = name,
        .type     = type,
        .span     = span,
        .is_const = is_const,
        .is_param = is_param,
        .constant = constant,
    });
    uint local = (uint)self.locals.len() - 1;
    if (name.len > 0) self.current.names.push({ .name = name, .local = local });
    return local;
}

fn void Checker.add_call(&self, uint function) {
    self.functions.get_ref(function).called = true;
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
            if (stmt.label != syntax::NO_TOKEN) {
                self.error(tree.span(stmt.label), "c3sl allows a label only on a loop or a 'switch', not on 'if'");
            }
            self.check_branch_condition(context, stmt.a);
            self.check_scoped(context, stmt.body);
            self.check_scoped(context, stmt.other);
        case WHILE:
            self.check_branch_condition(context, stmt.a);
            self.check_loop_body(context, stmt.body, stmt.label);
        case DO_WHILE:
            self.check_loop_body(context, stmt.body, stmt.label);
            self.check_branch_condition(context, stmt.a);
        case FOR:
            sz mark = self.current.names.len();
            foreach (init : tree.ids(stmt.list)) self.check_stmt(context, (StmtId)init);
            if (stmt.a != syntax::NO_EXPR) self.check_branch_condition(context, stmt.a);
            foreach (step : tree.ids(stmt.steps)) self.check_expr(context, (ExprId)step);
            self.check_loop_body(context, stmt.body, stmt.label);
            self.current.names.size = mark;
        case RETURN:
            if (self.current.in_defer) self.error(span, "'return' is not allowed inside a 'defer'");
            self.check_return(context, stmt, span);
        case BREAK:
        case CONTINUE:
            bool is_break = stmt.kind == BREAK;
            uint depth = is_break ? self.current.break_depth : self.current.loop_depth;
            if (stmt.label != syntax::NO_TOKEN) {
                self.check_labelled_exit(tree, stmt, span);
            } else if (depth == 0 && self.current.in_defer) {
                self.error(span, "a '%s' cannot leave a 'defer'", tree.text(stmt.token));
            } else if (depth == 0) {
                self.error(span, is_break ? "'break' is only allowed inside a loop or a 'switch'"
                    : "'continue' is only allowed inside a loop");
            }
        case ASSERT:
            self.check_branch_condition(context, stmt.a);
        case SWITCH:
            self.check_switch(context, id, stmt);
        case FOREACH:
            self.check_foreach(context, id, stmt);
        case DEFER:
            self.check_defer(context, stmt);
        case NEXTCASE:
            self.check_nextcase(stmt, span);
        case CASE:
        case DEFAULT:
            self.error(span, "'%s' is only allowed inside a 'switch'", tree.text(stmt.token));
        case CT_ASSERT:
            self.check_ct_assert(context, stmt);
        case CT_IF:
            self.check_ct_if(context, id, stmt);
        case NONE:
            break;
    }
}

fn void Checker.check_scoped(&self, Context context, StmtId id) {
    sz mark = self.current.names.len();
    self.check_stmt(context, id);
    self.current.names.size = mark;
}

fn void Checker.check_loop_body(&self, Context context, StmtId id, TokenIndex label = syntax::NO_TOKEN) {
    self.current.loop_depth++;
    self.current.break_depth++;
    bool labelled = self.enter_label(context, label, true);
    self.check_scoped(context, id);
    if (labelled) self.current.labels.pop()!!;
    self.current.break_depth--;
    self.current.loop_depth--;
}

<* Add the label of a loop or a `switch`, after its depths have grown. As in C3, a label cannot have the
   name of a label around it. Return true when the label was added. *>
fn bool Checker.enter_label(&self, Context context, TokenIndex label, bool is_loop) {
    if (label == syntax::NO_TOKEN) return false;
    SyntaxTree* tree = self.tree(context.file);
    String name = tree.text(label);
    foreach (entry : self.current.labels) {
        if (entry.name == name) {
            self.error(tree.span(label), "the label '%s' is already the label of a statement around it", name);
            return false;
        }
    }
    self.current.labels.push({
        .name        = name,
        .break_depth = self.current.break_depth,
        .loop_depth  = self.current.loop_depth,
        .is_loop     = is_loop,
    });
    return true;
}

<* `break LABEL` or `continue LABEL` (language, section 11). An exit past the innermost loop or `switch` is a
   far exit: the lowering leaves one statement at a time, because SPIR-V lets a branch leave only the
   innermost loop or `switch`. *>
fn void Checker.check_labelled_exit(&self, SyntaxTree* tree, Stmt stmt, SourceSpan span) {
    bool is_break = stmt.kind == BREAK;
    String name = tree.text(stmt.label);
    String word = is_break ? "break" : "continue";
    for (sz i = self.current.labels.len(); i > 0; i--) {
        LabelEntry entry = self.current.labels[i - 1];
        if (entry.name != name) continue;
        if (i - 1 < self.current.label_floor) {
            self.error(span, "a '%s' cannot leave a 'defer'", word);
            return;
        }
        if (!is_break && !entry.is_loop) {
            self.error(span, "'continue' cannot go to the 'switch' '%s'; it goes only to a loop", name);
            return;
        }
        bool far = is_break ? entry.break_depth != self.current.break_depth
            : entry.loop_depth != self.current.loop_depth;
        if (far) self.functions.get_ref(self.current.function).far_exits = true;
        return;
    }
    self.error(span, "no loop or 'switch' around this '%s' has the label '%s'", word, name);
}

fn void Checker.check_branch_condition(&self, Context context, ExprId id) {
    if (self.check_expr(context, id) != POISON_TYPE) self.check_condition(context, id);
}

fn void Checker.check_local(&self, Context context, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(stmt.name);
    if (tree.text(stmt.name).starts_with("$")) {
        self.check_ct_local(context, id, stmt);
        return;
    }
    AttributeSet attributes = self.read_attributes(context, stmt.attributes);
    self.reject_access(attributes, "a local variable");
    bool is_const = stmt.by_ref;
    if (attributes.noinit && (is_const || stmt.a != syntax::NO_EXPR)) {
        self.error(span, "'@noinit' requires a variable without an initializer");
    }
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
        self.current.resource_allowed = stmt.type != syntax::NO_TYPE && type == POISON_TYPE;
        TypeId value = self.check_expr(context, stmt.a, type);
        if (stmt.type == syntax::NO_TYPE) type = value;
        self.convert(context, stmt.a, type, widen: true);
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
    if (attributes.noinit) {
        for (uint i = 0; i <= stmt.steps.count; i++) self.locals.get_ref((sz)(first + i)).noinit = true;
    }
    *self.file_facts(context.file).stmt_locals.get_ref((sz)id) = first;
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
    self.current.ray_query_allowed = result == POISON_TYPE;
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
        case SWITCH:
            return self.switch_returns(file, stmt);
        case CT_IF:
            StmtId branch = self.ct_branch(file, id);
            if (branch == syntax::NO_STMT) return false;
            foreach (child : tree.ids(tree.stmt(branch).list)) {
                if (self.always_returns(file, (StmtId)child)) return true;
            }
            return false;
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

<* A method declaration (language, section 10): as in C3, its first parameter has the type of the owner or a
   pointer to it. *>
fn bool Checker.check_method_decl(&self, uint symbol) {
    DeclRef ref = self.symbols[symbol].decl;
    SyntaxTree* tree = self.tree(ref.file);
    Decl decl = *tree.decl(ref.decl);
    SourceSpan span = tree.span(decl.name);
    TypeId owner = self.resolve_type(self.decl_context(ref, POISON_TYPE), decl.owner);
    if (owner == POISON_TYPE) return false;
    uint function = self.function_of(symbol, POISON_TYPE);
    FunctionInfo info = self.functions[function];
    TypeId first = info.params_count > 0 ? self.params[(sz)info.params_start].type : POISON_TYPE;
    if (first == POISON_TYPE && info.params_count > 0) return false;
    if (first != owner && first != self.types.pointer(owner)) {
        String owner_name = self.types.name(owner);
        self.error(span, "the first parameter of a method must be of type '%s' or '%s*', as in C3", owner_name,
            owner_name);
        return false;
    }
    return true;
}
