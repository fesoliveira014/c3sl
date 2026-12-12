module c3slc::check @private;
import std::collections::list;
import c3sl, c3slc, c3slc::syntax @public;

const ulong BARRIER_MEMORY_BITS = 0x40 | 0x100 | 0x800;

<* The kind of a module variable. UNIFORM_BUFFER and STORAGE_BUFFER are buffer bindings (language, section
   9.1). MESH_OUTPUT and TASK_PAYLOAD are parameters of a mesh or a task entry point
   (language, section 8.4). The kinds from RAY_PAYLOAD are the data of the ray tracing stages (language,
   section 8.5): RAY_PAYLOAD and CALLABLE_DATA are local variables whose address goes to `trace_ray` or
   `execute_callable`, and the others are parameters of an entry point. *>
enum GlobalKind {
    TLOCAL,
    WORKGROUP,
    RESOURCE,
    UNIFORM_BUFFER,
    STORAGE_BUFFER,
    MESH_OUTPUT,
    TASK_PAYLOAD,
    RAY_PAYLOAD,
    INCOMING_RAY_PAYLOAD,
    HIT_ATTRIBUTE,
    CALLABLE_DATA,
    INCOMING_CALLABLE_DATA,
}

<* The atomic operations of language section 16.3. *>
enum AtomicKind {
    ADD,
    SUB,
    AND,
    OR,
    XOR,
    MIN,
    MAX,
    EXCHANGE,
    COMPARE_EXCHANGE,
    LOAD,
    STORE,
}

<* A module variable (language, section 16). `constant` is the initializer of a `tlocal` variable, an index + 1
   into `Checker.constants`, or 0 for the zero value. The outputs of a MESH_OUTPUT variable are `parts_count`
   entries of `Checker.mesh_parts` from `parts_start`. A binding has the access modes of its access attributes in
   `access`, and `span` is its name. *>
struct GlobalInfo {
    uint symbol;
    String name;
    TypeId type;
    GlobalKind kind;
    bool noinit;
    bool dynamic;
    uint constant;
    uint set;
    uint binding;
    uint attachment_index;
    uint parts_start;
    uint parts_count;
    c3sl::AccessFlags access;
    SourceSpan span;
}

// --- Module variables ---

<* The module variable of a symbol: an index + 1 into `globals`, or 0 after an error. *>
fn uint Checker.symbol_global(&self, uint index) {
    Symbol* symbol = self.symbols.get_ref(index);
    if (symbol.state == DONE) return symbol.global;
    Decl decl = *self.decl_of(symbol.decl);
    SourceSpan span = self.tree(symbol.decl.file).span(decl.name);
    if (symbol.state == IN_PROGRESS) {
        self.error(span, "the value of '%s' refers to itself", symbol.name);
        return 0;
    }
    symbol.state = IN_PROGRESS;
    uint result = self.read_global(index, decl, span);
    symbol = self.symbols.get_ref(index);
    symbol.state = DONE;
    symbol.global = result;
    return result;
}

fn uint Checker.read_global(&self, uint symbol, Decl decl, SourceSpan span) {
    Context context = self.decl_context(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    AttributeSet attributes = self.read_attributes(context, decl.attributes);
    Tag* binding = self.find_tag(attributes, "c3sl.binding");
    if (self.find_tag(attributes, "c3sl.buffer")) return self.read_buffer_global(symbol, decl, attributes, span);
    if (self.find_tag(attributes, "c3sl.offset")) {
        self.error(span, "'@Dynamic' needs '@Uniform' or '@Storage': only a buffer binding has a dynamic offset");
        return 0;
    }
    if (self.find_tag(attributes, "c3sl.array")) {
        self.error(
            span, "'@BufferArray' needs '@Uniform' or '@Storage'; an array of resources needs no attribute");
        return 0;
    }
    if (binding) return self.read_resource_global(symbol, decl, attributes, span);
    if ((uint)self.access_flags(attributes) != 0) {
        self.error(span, "an access attribute is for a struct member or a variable with '@Binding(set, binding)'");
        return 0;
    }
    if (self.find_tag(attributes, "c3sl.format")) {
        self.error(span, "'@Format' is for a storage image with '@Binding(set, binding)'");
        return 0;
    }
    if (self.find_tag(attributes, "c3sl.attachment_index")) {
        self.error(span, "'@AttachmentIndex' is for an input attachment with '@Binding(set, binding)'");
        return 0;
    }
    Tag* storage = self.find_tag(attributes, "c3sl.storage");
    bool workgroup = storage && storage.value.kind == STRING && storage.value.text == "workgroup";
    if (decl.flags.is_extern) {
        self.error(span, "an 'extern' variable has no meaning in a shader");
        return 0;
    }
    if (decl.flags.is_tlocal && workgroup) {
        self.error(span, "'%s' cannot be both 'tlocal' and '@Workgroup'", name);
        return 0;
    }
    if (!decl.flags.is_tlocal && !workgroup) {
        self.error(
            span, "the module variable '%s' needs 'tlocal' (one copy for each invocation) or '@Workgroup' "
            "(one copy for each workgroup)", name);
        return 0;
    }
    if (decl.type == syntax::NO_TYPE) {
        self.error(span, "the module variable '%s' needs a type", name);
        return 0;
    }
    TypeId type = self.resolve_type(context, decl.type);
    if (type == POISON_TYPE || !self.complete(type)) return 0;
    if (type == VOID_TYPE) {
        self.error(span, "a module variable cannot have the type 'void'");
        return 0;
    }
    if (!self.check_pointer_use(type, span, false)) return 0;
    if (!self.check_narrow_variable(type, span)) return 0;
    uint constant = 0;
    if (decl.value != syntax::NO_EXPR) {
        if (workgroup) {
            self.error(
                self.expr_span(context.file, decl.value),
                "a workgroup variable starts at zero; it cannot have an initializer");
            return 0;
        }
        ConstValue? value = self.check_constant(context, decl.value, type);
        if (catch value) return 0;
        TypeId found = self.facts(context.file, decl.value).type;
        if (!self.convert(context, decl.value, type, widen: true)) return 0;
        constant = self.add_constant(self.convert_value(value, found, type));
    }
    self.globals.push({
        .symbol   = symbol,
        .name     = name,
        .type     = type,
        .kind     = workgroup ? GlobalKind.WORKGROUP : GlobalKind.TLOCAL,
        .noinit   = attributes.noinit,
        .constant = constant,
    });
    return (uint)self.globals.len();
}

// --- Atomic operations ---

<* The text of a name, with its module path, as in `atomic::fetch_add`. *>
fn String SyntaxTree.name_text(&self, Name name) {
    DString text;
    text.tinit();
    for (TokenIndex token = name.first; token <= name.last; token++) text.append(self.text(token));
    return text.str_view();
}

<* True when the file imports `std::atomic`, or all of `std`. *>
fn bool Checker.imports_atomic(&self, uint file) {
    SyntaxTree* tree = self.tree(file);
    foreach (&item : tree.imports) {
        String path = tree.name_text(item.path);
        if (path == "std" || path == "std::atomic") return true;
    }
    return false;
}

<* The atomic operation that a call of `name` is, from `std::atomic` or `std::core::mem`. NONE for another
   name; FAILED, after an error, for an atomic function that c3sl does not have. *>
fn Lookup Checker.atomic_named(&self, Context context, Name name, AtomicKind* kind) {
    SyntaxTree* tree = self.tree(context.file);
    String text = tree.name_text(name);
    SourceSpan span = tree.span(name.last);
    String function = tree.text(name.last);
    switch {
        case text == "@atomic_load":
            *kind = LOAD;
            return FOUND;
        case text == "@atomic_store":
            *kind = STORE;
            return FOUND;
        case text == "mem::compare_exchange" || text == "std::core::mem::compare_exchange":
            *kind = COMPARE_EXCHANGE;
            return FOUND;
        case text.starts_with("atomic::") || text.starts_with("std::atomic::"):
            if (!self.imports_atomic(context.file)) return NONE;
            break;
        default:
            return NONE;
    }
    switch (function) {
        case "fetch_add": *kind = ADD;
        case "fetch_sub": *kind = SUB;
        case "fetch_and": *kind = AND;
        case "fetch_or": *kind = OR;
        case "fetch_xor": *kind = XOR;
        case "fetch_min": *kind = MIN;
        case "fetch_max": *kind = MAX;
        default:
            self.error(
                span, "'%s' is not available in a shader; c3sl has the atomic operations of language section 16.3",
                text);
            return FAILED;
    }
    return FOUND;
}

<* Check a call of an atomic operation (language, section 16.3). The first argument is `&place`, or the place
   itself for `@atomic_load` and `@atomic_store`. The arguments after the values, such as the memory ordering,
   have no effect, and c3sl does not check them. *>
fn TypeId Checker.check_atomic(&self, Context context, ExprId id, AtomicKind kind, uint[] args, SourceSpan span) {
    SyntaxTree* tree = self.tree(context.file);
    uint values = kind == COMPARE_EXCHANGE ? 2 : kind == LOAD ? 0 : 1;
    if (args.len < (usz)values + 1) {
        self.error(span, "this atomic operation needs %d arguments", values + 1);
        return POISON_TYPE;
    }
    foreach (arg : args) {
        if (tree.expr((ExprId)arg).kind == NAMED_ARG) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
            return POISON_TYPE;
        }
    }
    ExprId first = (ExprId)args[0];
    TypeId target;
    if (kind == LOAD || kind == STORE) {
        target = self.check_expr(context, first);
        if (target == POISON_TYPE) return POISON_TYPE;
        if (!self.is_addressable(context.file, first)) {
            self.error(
                self.expr_span(context.file, first),
                "the target of an atomic operation must be a variable, an element, or a member that can be changed");
            return POISON_TYPE;
        }
    } else {
        self.current.pointer_allowed = true;
        TypeId pointer = self.check_expr(context, first);
        if (pointer == POISON_TYPE) return POISON_TYPE;
        if (self.types.kind(pointer) != POINTER) {
            self.error(
                self.expr_span(context.file, first),
                "the target of an atomic operation is a local pointer, such as '&bins[i]'");
            return POISON_TYPE;
        }
        target = self.types.get(pointer).element;
    }
    TypeId flat = self.types.flat(target);
    bool integer = flat == INT_TYPE || flat == UINT_TYPE || flat == LONG_TYPE || flat == ULONG_TYPE;
    if (!integer && flat != FLOAT_TYPE) {
        self.error(
            self.expr_span(context.file, self.atomic_place(context.file, first)),
            "c3sl has atomic operations only on 'int', 'uint', 'long', 'ulong', and 'float', not on '%s'",
            self.types.name(target));
        return POISON_TYPE;
    }
    if (flat == FLOAT_TYPE && kind == COMPARE_EXCHANGE) {
        self.error(
            self.expr_span(context.file, self.atomic_place(context.file, first)),
            "a compare-exchange needs an integer: SPIR-V has no atomic compare-exchange on a 'float'");
        return POISON_TYPE;
    }
    if (flat == FLOAT_TYPE && (kind == AND || kind == OR || kind == XOR)) {
        self.error(
            self.expr_span(context.file, self.atomic_place(context.file, first)),
            "the bit operations need an integer, not a 'float'");
        return POISON_TYPE;
    }
    for (uint i = 1; i <= values; i++) {
        if (!self.check_atomic_value(context, (ExprId)args[i], target)) return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = ATOMIC;
    facts.index = (uint)kind.ordinal;
    return kind == STORE ? VOID_TYPE : target;
}

<* True when `ref` names `Atomic{Type}` of `std::atomic`, as `Atomic{uint}` or `std::atomic::types::Atomic{uint}`,
   in a file that imports `std::atomic` (language, section 17.3). Then `result` is the type, or POISON_TYPE
   after an error. *>
fn bool Checker.std_atomic_named(&self, Context context, TypeRef ref, SourceSpan span, TypeId* result) {
    SyntaxTree* tree = self.tree(context.file);
    if (tree.text(ref.name.last) != "Atomic") return false;
    if (ref.name.first != ref.name.last) {
        String path = self.path_text(context.file, ref.name.first, (TokenIndex)((uint)ref.name.last - 2));
        switch (path) {
            case "types":
            case "atomic::types":
            case "std::atomic::types":
                break;
            default:
                return false;
        }
    }
    if (!self.imports_atomic(context.file)) return false;
    *result = POISON_TYPE;
    if (ref.args.count != 1) {
        self.error(span, "'Atomic' takes 1 generic argument, the type of the value");
        return true;
    }
    Expr* arg = tree.expr((ExprId)tree.ids(ref.args)[0]);
    if (arg.kind != TYPE) {
        self.error(span, "the generic argument of 'Atomic' is a type");
        return true;
    }
    TypeId value = self.resolve_type(context, arg.type);
    if (value == POISON_TYPE) return true;
    TypeId flat = self.types.flat(value);
    bool allowed = flat == INT_TYPE || flat == UINT_TYPE || flat == LONG_TYPE || flat == ULONG_TYPE;
    if (!allowed && flat != FLOAT_TYPE) {
        self.error(
            span, "c3sl has 'Atomic' of 'int', 'uint', 'long', 'ulong', and 'float', not of '%s'",
            self.types.name(value));
        return true;
    }
    *result = self.types.atomic(value);
    return true;
}

<* Check a call of a method of `Atomic{Type}` (language, section 17.3). The receiver is the atomic value or a
   local pointer to it, and the method works on its member `data`, as the atomic functions of section 16.3
   do. The arguments after the values, such as the memory ordering, have no effect. *>
fn TypeId Checker.check_atomic_method(
    &self, Context context, ExprId id, Expr expr, TypeId atomic, String name, SourceSpan span
) {
    TypeId value = self.types.get(atomic).element;
    bool real = self.types.flat(value) == FLOAT_TYPE;
    AtomicKind kind;
    switch (name) {
        case "load": kind = LOAD;
        case "store": kind = STORE;
        case "add": kind = ADD;
        case "sub": kind = SUB;
        case "min": kind = MIN;
        case "max": kind = MAX;
        case "and": kind = AND;
        case "or": kind = OR;
        case "xor": kind = XOR;
        case "compare_exchange": kind = COMPARE_EXCHANGE;
        case "mul":
        case "div":
        case "shl":
        case "shr":
        case "set":
        case "clear":
            self.error(span, "'%s' is not available in a shader: C3 builds it from a compare-exchange loop", name);
            return POISON_TYPE;
        default:
            self.error(span, "'%s' has no method '%s'", self.types.name(atomic), name);
            return POISON_TYPE;
    }
    if (real && (kind == AND || kind == OR || kind == XOR)) {
        self.error(span, "'%s' has no method '%s', as in C3", self.types.name(atomic), name);
        return POISON_TYPE;
    }
    if (real && kind == COMPARE_EXCHANGE) {
        self.error(span, "a compare-exchange needs an integer: SPIR-V has no atomic compare-exchange on a 'float'");
        return POISON_TYPE;
    }
    SyntaxTree* tree = self.tree(context.file);
    uint[] args = tree.ids(expr.list);
    uint values = kind == COMPARE_EXCHANGE ? 2 : kind == LOAD ? 0 : 1;
    if (args.len < values) {
        self.error(span, "'%s' needs %d arguments", name, values);
        return POISON_TYPE;
    }
    foreach (arg : args) {
        if (tree.expr((ExprId)arg).kind == NAMED_ARG) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
            return POISON_TYPE;
        }
    }
    if (kind == COMPARE_EXCHANGE) {
        ExprId expected = (ExprId)args[0];
        self.current.pointer_allowed = true;
        TypeId pointer = self.check_expr(context, expected);
        if (pointer == POISON_TYPE) return POISON_TYPE;
        if (self.types.kind(pointer) != POINTER || self.types.get(pointer).element != value) {
            self.error(
                self.expr_span(context.file, expected), "the first argument of 'compare_exchange' is a local "
                "pointer to a '%s', such as '&expected'", self.types.name(value));
            return POISON_TYPE;
        }
        if (!self.check_atomic_value(context, (ExprId)args[1], value)) return POISON_TYPE;
    } else if (values == 1) {
        if (!self.check_atomic_value(context, (ExprId)args[0], value)) return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = ATOMIC_METHOD;
    facts.index = (uint)kind.ordinal;
    if (kind == STORE) return VOID_TYPE;
    return kind == COMPARE_EXCHANGE ? BOOL_TYPE : value;
}

<* The place of the target expression of an atomic operation, without parentheses and '&'. *>
fn ExprId Checker.atomic_place(&self, uint file, ExprId place) {
    SyntaxTree* tree = self.tree(file);
    Expr* expr = tree.expr(place);
    while (expr.kind == PAREN || (expr.kind == UNARY && expr.op == AMP)) {
        place = expr.a;
        expr = tree.expr(place);
    }
    return place;
}

<* Check that a local pointer is only where language section 4.5 allows it: as the whole type of a variable
   or a parameter, when `top` is true. It cannot be in a struct, an array, or another pointer. *>
fn bool Checker.check_pointer_use(&self, TypeId type, SourceSpan span, bool top) {
    TypeInfo info = *self.types.get(type);
    if (self.holds_resource(type)) {
        self.error(
            span, "'%s' holds a resource; a resource is a module variable with '@Binding(set, binding)'",
            self.types.name(type));
        return false;
    }
    if (info.kind == RAY_QUERY && top) return true;
    if (info.kind == POINTER && top && self.types.kind(info.element) == RAY_QUERY) return true;
    if (self.holds_ray_query(type)) {
        self.error(
            span, "'%s' holds a ray query; a 'RayQuery' can only be the type of a local variable, or the target "
            "of a local pointer", self.types.name(type));
        return false;
    }
    if (info.kind == POINTER && top) return self.check_pointer_use(info.element, span, false);
    if (self.holds_pointer(type)) {
        self.error(
            span, "'%s' holds a local pointer; a local pointer can only be the type of a local variable or a "
            "parameter", self.types.name(type));
        return false;
    }
    return true;
}

fn bool Checker.holds_pointer(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    switch (info.kind) {
        case POINTER:
            return true;
        case ARRAY:
        case VECTOR:
            return self.holds_pointer(info.element);
        case STRUCT:
            if (!self.complete(type)) return false;
            foreach (member : self.types.members_of(type)) {
                if (self.holds_pointer(member.type)) return true;
            }
            return false;
        default:
            return false;
    }
}

fn bool Checker.holds_ray_query(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    switch (info.kind) {
        case RAY_QUERY:
            return true;
        case ARRAY:
        case POINTER:
            return self.holds_ray_query(info.element);
        case STRUCT:
            if (!self.complete(type)) return false;
            foreach (member : self.types.members_of(type)) {
                if (self.holds_ray_query(member.type)) return true;
            }
            return false;
        default:
            return false;
    }
}

<* A value of an atomic operation. Its own type must convert to the type of the target, even when it is a
   constant, because the C3 functions are macros that take the value with its own type: `c3c` rejects
   `atomic::fetch_add(&count, 1)` when `count` is a `uint`. *>
fn bool Checker.check_atomic_value(&self, Context context, ExprId id, TypeId target) {
    TypeId type = self.check_expr(context, id, target);
    if (type == POISON_TYPE) return false;
    ExprFacts* facts = self.facts(context.file, id);
    uint saved = facts.constant;
    facts.constant = 0;
    Conversion conversion = self.conversion(
        file:   context.file,
        id:     id,
        from:   type,
        target: target,
    );
    self.facts(context.file, id).constant = saved;
    if (conversion != ALLOWED) {
        self.error(
            self.expr_span(context.file, id), "the value must have the type '%s', not '%s' (write '1u' for a 'uint')",
            self.types.name(target), self.types.name(type));
        return false;
    }
    return self.convert(context, id, target);
}

<* True when the expression names memory that has an address: a variable, an element, a member, or one
   component of a vector, that can be changed. *>
fn bool Checker.is_addressable(&self, uint file, ExprId id) {
    ExprFacts facts = *self.facts(file, id);
    if (!facts.assignable || facts.ref == BIT_FIELD) return false;
    if (facts.ref == SWIZZLE && (facts.index & 15) != 1) return false;
    Expr* expr = self.tree(file).expr(id);
    return expr.kind != PAREN || self.is_addressable(file, expr.a);
}

// --- Barriers ---

<* Check a call of `workgroup_barrier`, `subgroup_barrier`, or `memory_barrier` (language, sections 16.4 and
   17.5). The memory argument must be a constant with at least one `BarrierMemory` value. *>
fn TypeId Checker.check_barrier(&self, Context context, ExprId id, uint function, uint[] args, SourceSpan span) {
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        args,
        first_param: 0,
    );
    if (!args_valid) return POISON_TYPE;
    FunctionInfo info = self.functions[function];
    String name = self.symbols[info.symbol].name;
    ConstValue* memory;
    if (args.len == 0) {
        ParamInfo param = self.params[(sz)info.params_start];
        memory = self.constant_of(info.decl.file, param.default_value);
    } else {
        memory = self.constant_of(context.file, self.arg_value(context.file, (ExprId)args[0]));
    }
    if (!memory) {
        self.error(span, "the memory argument of '%s' must be a constant", name);
        return POISON_TYPE;
    }
    ulong bits = (ulong)memory.integer;
    if (bits == 0 || (bits & ~BARRIER_MEMORY_BITS) != 0) {
        self.error(span, "the memory argument of '%s' needs one or more values of 'BarrierMemory'", name);
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = BARRIER;
    facts.index = (uint)bits;
    facts.function = name == "workgroup_barrier" ? 1 : name == "subgroup_barrier" ? 2 : 0;
    return VOID_TYPE;
}
