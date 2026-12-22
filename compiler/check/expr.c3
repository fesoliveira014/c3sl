module c3slc::check @private;
import std::collections::list;
import c3slc, c3slc::syntax @public;

enum RefKind {
    NONE,
    LOCAL,
    CONSTANT,
    MEMBER,
    SWIZZLE,
    GPU_ELEMENT,
    GLOBAL,
    BIT_FIELD,
    MATRIX_ELEMENT,
}

enum Operation {
    NONE,
    CALL,
    BUILTIN_CALL,
    GPU_LOAD,
    GPU_STORE,
    GPU_OFFSET,
    GPU_TO_CONST,
    ATOMIC,
    ATOMIC_METHOD,
    BARRIER,
    DISCARD,
    DEMOTE,
    IS_HELPER_INVOCATION,
    UNIFORM_VALUE,
    DERIVATIVE,
    RESOURCE_METHOD,
    RAY_QUERY_METHOD,
    RAY_FUNCTION,
    MATH,
    SUBGROUP,
    MESH_OUTPUTS,
    EMIT_MESH_TASKS,
    ARRAY_LENGTH,
}

<* What the checker knows about one expression. `type` is the type of the expression; `target` is the type
   after an implicit conversion, and equals `type` when there is none. `constant` is an index + 1 into
   `Checker.constants`, or 0. `index` is the local of a LOCAL, the symbol of a CONSTANT, the module variable
   of a GLOBAL, the member of a MEMBER or a DESIGNATOR, the parameter of a NAMED_ARG, the components of a
   SWIZZLE (two bits each, from bit 4; the count in bits 0 to 3), the low bit and the high bit of a BIT_FIELD
   (bits 0 to 7 and 8 to 15), the row and the column of a MATRIX_ELEMENT (bits 0 to 7 and 8 to 15), the
   AtomicKind of an ATOMIC call, the memory bits of a BARRIER call, 0, 1, or 2 for `ddx`, `ddy`, or `fwidth`
   in a DERIVATIVE call, the ResourceMethod of a RESOURCE_METHOD call, the RayQueryMethod of a
   RAY_QUERY_METHOD call, the MathFunction of a MATH call, and
   the SubgroupFunction (bits 0 to 7) and the form (bits 8 to 15) of a SUBGROUP call.
   `function` is the called function of a CALL, 1 for a BARRIER call of `workgroup_barrier` and 2 for one of
   `subgroup_barrier`, and 1 for a MATH
   call in the form of a method, where the receiver is the first argument. *>
struct ExprFacts {
    TypeId type;
    TypeId target;
    uint constant;
    RefKind ref;
    uint index;
    Operation operation;
    uint function;
    bool assignable;
}

<* The facts of the expressions of one file, and for each LOCAL statement the index of its first local. *>
struct FileFacts {
    List{ExprFacts} exprs;
    List{uint} stmt_locals;
}

fn ExprFacts* Checker.facts(&self, uint file, ExprId id) => self.file_facts(file).exprs.get_ref((sz)id);

<* The position of the first token of an expression. *>
fn SourceSpan Checker.expr_span(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    while (true) {
        Expr* expr = tree.expr(id);
        switch (expr.kind) {
            case MEMBER:
            case INDEX:
            case SLICE:
            case CALL:
            case BINARY:
            case ASSIGN:
            case TERNARY:
            case POSTFIX:
                id = expr.a;
            case NAME:
                return tree.span(expr.name.first);
            default:
                return tree.span(expr.token);
        }
    }
}

fn uint Checker.add_constant(&self, ConstValue value) {
    self.constants.push(value);
    return (uint)self.constants.len();
}

fn ConstValue* Checker.constant_of(&self, uint file, ExprId id) {
    uint index = self.facts(file, id).constant;
    return index == 0 ? null : self.constants.get_ref((sz)index - 1);
}

<* The value of a constant expression, or a fault after an error, which is reported. *>
fn ConstValue? Checker.check_constant(&self, Context context, ExprId id, TypeId expected = POISON_TYPE) {
    bool active = self.current.active;
    self.current.active = false;
    TypeId type = self.check_expr(context, id, expected);
    self.current.active = active;
    if (type == POISON_TYPE) return BAD_LITERAL~;
    ConstValue* value = self.constant_of(context.file, id);
    if (!value && self.tree(context.file).expr(id).kind == INIT_LIST) {
        ConstValue list;
        if (!self.init_constant(context.file, id, &list)) {
            self.error(
                self.expr_span(context.file, id), "each element of this list must be known at compile time");
            return BAD_LITERAL~;
        }
        self.facts(context.file, id).constant = self.add_constant(list);
        return list;
    }
    if (!value) {
        self.error(self.expr_span(context.file, id), "this value must be known at compile time");
        return BAD_LITERAL~;
    }
    return *value;
}

<* The value of an initializer list that check_expr checked, when each element is known at compile time. *>
fn bool Checker.init_constant(&self, uint file, ExprId id, ConstValue* result) {
    if (self.types.kind(self.types.flat(self.facts(file, id).type)) == MATRIX) {
        return self.matrix_constant(file, id, result);
    }
    return self.list_constant(file, id, result);
}

<* The value of an initializer list that check_expr checked, when each element is known at compile time: a
   LIST with one value for each element of the array or vector, or for each member of the struct. A
   missing element is zero: a value of kind NONE. *>
fn bool Checker.list_constant(&self, uint file, ExprId id, ConstValue* result) {
    SyntaxTree* tree = self.tree(file);
    TypeId type = self.types.flat(self.facts(file, id).type);
    TypeInfo info = *self.types.get(type);
    bool is_struct = info.kind == STRUCT;
    if (!is_struct && info.kind != ARRAY && info.kind != VECTOR) return false;
    uint[] elements = tree.ids(tree.expr(id).list);
    foreach (element : elements) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind == INDEX_DESIGNATOR || (item.kind == DESIGNATOR && is_designator(tree, item.a))) {
            uint root = (uint)self.constants.len();
            self.constants.push({});
            foreach (part : elements) {
                if (!self.fold_designator(file, root, type, (ExprId)part)) return false;
            }
            *result = self.constants[root];
            return true;
        }
    }
    MemberInfo[] members = is_struct ? self.types.members_of(type) : {};
    uint count = is_struct ? (uint)members.len : info.length;
    List{ConstValue} values;
    values.tinit();
    for (uint i = 0; i < count; i++) values.push({});
    foreach (position, element : tree.ids(tree.expr(id).list)) {
        Expr item = *tree.expr((ExprId)element);
        sz slot = (sz)position;
        ExprId value_id = (ExprId)element;
        if (item.kind == DESIGNATOR) {
            slot = (sz)self.facts(file, (ExprId)element).index;
            value_id = item.a;
        }
        TypeId slot_type = is_struct ? members[slot].type : info.element;
        ConstValue value;
        ConstValue* found = self.constant_of(file, value_id);
        if (found) {
            value = self.convert_value(*found, self.facts(file, value_id).type, slot_type);
        } else if (tree.expr(value_id).kind != INIT_LIST || !self.init_constant(file, value_id, &value)) {
            return false;
        }
        values.set(slot, value);
    }
    *result = { .kind = LIST, .list_start = (uint)self.constants.len(), .list_count = count };
    foreach (value : values) self.constants.push(value);
    return true;
}

<* Check an expression and record its facts. `expected` is the type that the context wants, or POISON_TYPE;
   an initializer list needs it. The caller converts the result with convert(). *>
fn TypeId Checker.check_expr(&self, Context context, ExprId id, TypeId expected = POISON_TYPE) {
    *self.facts(context.file, id) = {};
    Expr expr = *self.tree(context.file).expr(id);
    bool pointer_allowed = self.current.pointer_allowed;
    self.current.pointer_allowed = false;
    self.current.pointer_here = pointer_allowed;
    bool resource_allowed = self.current.resource_allowed;
    self.current.resource_allowed = false;
    bool runtime_array_allowed = self.current.runtime_array_allowed;
    self.current.runtime_array_allowed = false;
    bool buffer_array_allowed = self.current.buffer_array_allowed;
    self.current.buffer_array_allowed = false;
    bool ray_query_allowed = self.current.ray_query_allowed;
    self.current.ray_query_allowed = false;
    self.current.ray_query_here = ray_query_allowed;
    TypeId type = self.check_expr_kind(
        context:  context,
        id:       id,
        expr:     expr,
        expected: expected,
    );
    if (type != POISON_TYPE && self.types.kind(type) == POINTER && !pointer_allowed) {
        self.error(
            self.expr_span(context.file, id), "a local pointer can be used only with '*' or '.', as the value of "
            "a pointer variable, or as an argument (language, section 4.5)");
        return POISON_TYPE;
    }
    if (type != POISON_TYPE && !resource_allowed && self.types.resource_of(type) != POISON_TYPE) {
        self.error(
            self.expr_span(context.file, id), "a resource can only call one of its methods, as in "
            "'texture.sample(sampler, uv)', or be the sampler argument of one (language, section 9)");
        return POISON_TYPE;
    }
    if (type != POISON_TYPE && !runtime_array_allowed && self.types.is_runtime_array(type)) {
        self.error(
            self.expr_span(context.file, id), "the array without a length of a storage buffer can only be "
            "indexed, as in 'items[i]', or give its length with '.len' (language, section 9.1)");
        return POISON_TYPE;
    }
    if (type != POISON_TYPE && !buffer_array_allowed && self.types.get(type).is_buffer_array) {
        self.error(
            self.expr_span(context.file, id), "an array of buffers can only be indexed, as in 'frames[i]', or give "
            "its length with '.len' (language, section 9.1)");
        return POISON_TYPE;
    }
    if (type != POISON_TYPE && !ray_query_allowed && self.types.kind(type) == RAY_QUERY) {
        self.error(
            self.expr_span(context.file, id), "a ray query can only call one of its methods, as in "
            "'query.proceed()', or be the operand of '&' (language, section 8.6)");
        return POISON_TYPE;
    }
    if (type != POISON_TYPE && self.without_int64 && !self.check_narrow(context, id, expr, type)) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.type = type;
    facts.target = type;
    return type;
}

fn TypeId Checker.check_expr_kind(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    SyntaxTree* tree = self.tree(context.file);
    ExprFacts* facts = self.facts(context.file, id);
    SourceSpan span = tree.span(expr.token);
    switch (expr.kind) {
        case INTEGER:
            int128 value;
            TypeId? type = read_integer(&self.types, tree.text(expr.token), &value);
            if (catch type) {
                self.error(span, "this integer literal does not fit in 64 bits, or its suffix is not valid");
                return POISON_TYPE;
            }
            facts.constant = self.add_constant(int_value(value));
            return type;
        case REAL:
            double value;
            TypeId? type = read_real(tree.text(expr.token), &value);
            if (catch type) {
                self.error(span, "c3slc cannot read this number");
                return POISON_TYPE;
            }
            facts.constant = self.add_constant(float_value(value));
            return type;
        case CHAR:
            int128? value = read_char(tree.text(expr.token));
            if (catch value) {
                self.error(span, "c3sl supports only a character literal with one character");
                return POISON_TYPE;
            }
            facts.constant = self.add_constant(int_value(value));
            return CHAR_TYPE;
        case BOOL:
            facts.constant = self.add_constant(bool_value(tree.token(expr.token).kind == TRUE));
            return BOOL_TYPE;
        case PAREN:
            self.current.pointer_allowed = self.current.pointer_here;
            self.current.ray_query_allowed = self.current.ray_query_here;
            TypeId type = self.check_expr(context, expr.a, expected);
            ExprFacts inner = *self.facts(context.file, expr.a);
            facts = self.facts(context.file, id);
            facts.constant = inner.constant;
            facts.assignable = inner.assignable;
            return type;
        case NAME:
            return self.check_name(
                context:  context,
                id:       id,
                expr:     expr,
                expected: expected,
            );
        case UNARY:
            return self.check_unary(
                context:  context,
                id:       id,
                expr:     expr,
                expected: expected,
            );
        case POSTFIX:
            if (expr.op != PLUS_PLUS && expr.op != MINUS_MINUS) break;
            return self.check_increment(context, id, expr, span, true);
        case BINARY:
            return self.check_binary(
                context:  context,
                id:       id,
                expr:     expr,
                expected: expected,
            );
        case ASSIGN:
            return self.check_assign(context, id, expr);
        case TERNARY:
            return self.check_ternary(
                context:  context,
                id:       id,
                expr:     expr,
                expected: expected,
            );
        case CALL:
            return self.check_call(context, id, expr);
        case INDEX:
            return self.check_index(context, id, expr);
        case MEMBER:
            return self.check_member(context, id, expr);
        case TYPE_ACCESS:
            return self.check_type_property(context, id, expr);
        case CAST:
            return self.check_cast(context, id, expr);
        case INIT_LIST:
            return self.check_init_list(
                context:  context,
                id:       id,
                expr:     expr,
                expected: expected,
            );
        case STRING:
            self.error(span, "c3sl has no strings");
            return POISON_TYPE;
        case NULL:
            self.error(span, "c3sl has no null pointer");
            return POISON_TYPE;
        case TYPE:
            self.error(span, "a type is not a value here");
            return POISON_TYPE;
        case CT_CALL:
            if (expr.op == CT_FEAT) return self.check_feat(context, id, expr, span);
            self.error(span, "c3sl does not support '%s' yet", tree.text(expr.token));
            return POISON_TYPE;
        case CT_NAME:
            return self.check_ct_name(context, id, expr);
        default:
            break;
    }
    self.error(span, "c3sl does not support this expression");
    return POISON_TYPE;
}

// --- Names ---

<* A name. When `expected` is an enum or a constdef type, a value of that type can be named without its type,
   as in `f(WORKGROUP)`: C3 infers the type. *>
fn TypeId Checker.check_name(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    if (expr.list.count > 0) {
        self.error(
            span, "generic arguments can only follow a generic function in a call, as in 'twice{float}(x)': c3sl "
            "has no function values");
        return POISON_TYPE;
    }
    String text = tree.text(expr.token);
    if (expr.name.first == expr.name.last && self.current.active) {
        uint local = self.find_local(text);
        if (local != NO_SYMBOL) {
            LocalInfo* info = self.locals.get_ref(local);
            ExprFacts* facts = self.facts(context.file, id);
            facts.ref = LOCAL;
            facts.index = local;
            facts.assignable = !info.is_const && self.types.kind(info.type) != POINTER;
            if (info.global != 0) {
                GlobalKind kind = self.globals[(sz)info.global - 1].kind;
                facts.assignable = kind == MESH_OUTPUT || kind == RAY_PAYLOAD || kind == CALLABLE_DATA;
            }
            facts.constant = info.constant;
            return info.type;
        }
    }
    if (expr.name.first == expr.name.last && expected != POISON_TYPE) {
        ConstValue value;
        switch (self.type_value(expected, text, &value)) {
            case FOUND:
                self.facts(context.file, id).constant = self.add_constant(value);
                return expected;
            case FAILED:
                return POISON_TYPE;
            case NONE:
                break;
        }
    }
    uint symbol = self.lookup(context, expr.name, true);
    if (symbol == NO_SYMBOL) return POISON_TYPE;
    Decl* decl = self.decl_of(self.symbols[symbol].decl);
    switch (decl.kind) {
        case CONST:
            uint constant = self.symbol_constant(symbol);
            if (constant == 0) return POISON_TYPE;
            ExprFacts* facts = self.facts(context.file, id);
            facts.ref = CONSTANT;
            facts.index = symbol;
            facts.constant = constant;
            return self.symbols[symbol].type;
        case GLOBAL:
            uint global = self.symbol_global(symbol);
            if (global == 0) return POISON_TYPE;
            ExprFacts* facts = self.facts(context.file, id);
            facts.ref = GLOBAL;
            facts.index = global - 1;
            GlobalKind kind = self.globals[(sz)global - 1].kind;
            facts.assignable = kind != RESOURCE && kind != UNIFORM_BUFFER;
            return self.globals[(sz)global - 1].type;
        case FUNCTION:
            self.error(
                span, "'%s' is a function; c3sl has no function pointers, so a function can only be called", text);
        case HOST_ONLY:
            self.error(span, "'%s' is host-only: c3sl cannot use this declaration", text);
        default:
            self.error(span, "'%s' is not a value", text);
    }
    return POISON_TYPE;
}

<* The constant of a `const` declaration: an index + 1 into `constants`, or 0 after an error. *>
fn uint Checker.symbol_constant(&self, uint index) {
    Symbol* symbol = self.symbols.get_ref(index);
    if (symbol.state == DONE) return symbol.constant;
    Decl* decl = self.decl_of(symbol.decl);
    SourceSpan span = self.tree(symbol.decl.file).span(decl.name);
    if (symbol.state == IN_PROGRESS) {
        self.error(span, "the value of '%s' refers to itself", symbol.name);
        return 0;
    }
    symbol.state = IN_PROGRESS;
    Context context = self.decl_context(symbol.decl);
    TypeId declared = decl.type != syntax::NO_TYPE ? self.resolve_type(context, decl.type) : POISON_TYPE;
    uint result = 0;
    TypeId type = declared;
    ConstValue? value = self.check_constant(context, decl.value, declared);
    if (try value) {
        TypeId found = self.facts(context.file, decl.value).type;
        if (declared == POISON_TYPE) type = found;
        if (declared == POISON_TYPE || self.convert(context, decl.value, declared, widen: true)) {
            result = self.add_constant(self.convert_value(value, found, type));
        }
    }
    symbol = self.symbols.get_ref(index);
    symbol.state = DONE;
    symbol.type = result == 0 ? POISON_TYPE : type;
    symbol.constant = result;
    return result;
}

fn uint Checker.find_local(&self, String name) {
    for (sz i = self.current.names.len(); i > 0; i--) {
        ScopeEntry* entry = self.current.names.get_ref(i - 1);
        if (entry.name == name) return entry.local;
    }
    return NO_SYMBOL;
}

// --- Conversions ---

fn TypeId promote(TypeId type) {
    switch (type) {
        case ICHAR_TYPE:
        case CHAR_TYPE:
        case SHORT_TYPE:
        case USHORT_TYPE:
            return INT_TYPE;
        case FLOAT16_TYPE:
            return FLOAT_TYPE;
        default:
            return type;
    }
}

<* The C3 maximum type of two numeric types (specification, "Maximum type"). Both are promoted first. *>
fn TypeId Checker.max_type(&self, TypeId a, TypeId b) {
    a = promote(a);
    b = promote(b);
    if (a == b) return a;
    bool a_float = self.types.is_float(a);
    bool b_float = self.types.is_float(b);
    if (a_float && b_float) return self.types.bits(a) >= self.types.bits(b) ? a : b;
    if (a_float) return a;
    if (b_float) return b;
    uint a_bits = self.types.bits(a);
    uint b_bits = self.types.bits(b);
    if (a_bits != b_bits) return a_bits > b_bits ? a : b;
    return self.types.is_signed(a) ? b : a;
}

<* Record that expression `id` converts implicitly to `target`. Report an error and return false when C3
   needs a cast. With `widen`, a scalar can become a vector. C3 allows this in a declaration and in an operation
   with a vector, but not in an assignment, an argument, a return, or an element of a list. *>
fn bool Checker.convert(&self, Context context, ExprId id, TypeId target, bool widen = false) {
    ExprFacts* facts = self.facts(context.file, id);
    TypeId from = facts.type;
    facts.target = target;
    if (from == POISON_TYPE || target == POISON_TYPE || from == target) return true;
    SourceSpan span = self.expr_span(context.file, id);
    String from_name = self.types.name(from);
    String target_name = self.types.name(target);
    Conversion result = self.conversion(
        file:   context.file,
        id:     id,
        from:   from,
        target: target,
        widen:  widen,
    );
    switch (result) {
        case ALLOWED:
            return true;
        case OUT_OF_RANGE:
            self.error(span, "the value does not fit in '%s'; a cast is needed to truncate it", target_name);
        case NOT_SIMPLE:
            self.error(
                span,
                "converting this expression to '%s' needs a cast, because the result at the wider type can differ",
                target_name);
        case NARROWING:
            self.error(span, "'%s' cannot implicitly be narrowed to '%s'; use a cast", from_name, target_name);
        case NOT_ALLOWED:
            self.error(span, "'%s' cannot implicitly be converted to '%s'; use a cast", from_name, target_name);
    }
    return false;
}

enum Conversion {
    ALLOWED,
    OUT_OF_RANGE,
    NOT_SIMPLE,
    NARROWING,
    NOT_ALLOWED,
}

<* The C3 rule for an implicit conversion of expression `id` from `from` to `target` (specification,
   "Assignability", "Implicit widening", and "Implicit narrowing"). `widen` is the parameter of `convert`. *>
fn Conversion Checker.conversion(&self, uint file, ExprId id, TypeId from, TypeId target, bool widen = false) {
    if (from == target) return ALLOWED;
    TypeInfo* source = self.types.get(from);
    TypeInfo* goal = self.types.get(target);
    if (source.kind == TYPEDEF && source.is_inline) {
        return self.conversion(
            file:   file,
            id:     id,
            from:   source.element,
            target: target,
            widen:  widen,
        );
    }
    if (goal.kind == VECTOR && source.kind != VECTOR && source.kind != ARRAY) {
        if (!widen) return NOT_ALLOWED;
        return self.conversion(
            file:   file,
            id:     id,
            from:   from,
            target: goal.element,
        );
    }
    if (goal.kind == VECTOR && source.kind == VECTOR) {
        if (goal.length != source.length) return NOT_ALLOWED;
        return self.scalar_type_conversion(source.element, goal.element) ? ALLOWED : NOT_ALLOWED;
    }
    if ((goal.kind == VECTOR && source.kind == ARRAY) || (goal.kind == ARRAY && source.kind == VECTOR)) {
        return goal.element == source.element && goal.length == source.length ? ALLOWED : NOT_ALLOWED;
    }
    if (!self.types.is_numeric(from) || !self.types.is_numeric(target)) return NOT_ALLOWED;
    Expr* expr = self.tree(file).expr(id);
    if (expr.kind == PAREN) {
        return self.conversion(
            file:   file,
            id:     expr.a,
            from:   from,
            target: target,
        );
    }
    if (expr.kind == TERNARY && !self.constant_of(file, id)) {
        Conversion then_branch = self.conversion(
            file:   file,
            id:     expr.b,
            from:   self.facts(file, expr.b).type,
            target: target,
        );
        if (then_branch != ALLOWED) return then_branch;
        return self.conversion(
            file:   file,
            id:     expr.c,
            from:   self.facts(file, expr.c).type,
            target: target,
        );
    }
    ConstValue* value = self.constant_of(file, id);
    if (value) {
        switch {
            case value.kind == INT && goal.kind == INTEGER:
                return fits_integer(value.integer, goal) ? ALLOWED : OUT_OF_RANGE;
            case value.kind == INT && goal.kind == FLOAT:
                return ALLOWED;
            case value.kind == FLOAT && goal.kind == FLOAT:
                return ALLOWED;
            default:
                return NOT_ALLOWED;
        }
    }
    bool from_float = source.kind == FLOAT;
    bool to_float = goal.kind == FLOAT;
    if (from_float && !to_float) return NOT_ALLOWED;
    if (!from_float && !to_float) {
        if (goal.size > source.size) {
            if (source.is_signed && !goal.is_signed) return NOT_ALLOWED;
            return self.is_simple(file, id, false) ? ALLOWED : NOT_SIMPLE;
        }
        if (goal.size == source.size) return NOT_ALLOWED;
        return self.narrows(file, id, target) ? ALLOWED : NARROWING;
    }
    if (!from_float || goal.size > source.size) return self.is_simple(file, id, true) ? ALLOWED : NOT_SIMPLE;
    return self.narrows(file, id, target) ? ALLOWED : NARROWING;
}

<* The C3 rule for the elements of a vector conversion, which looks only at the types. *>
fn bool Checker.scalar_type_conversion(&self, TypeId from, TypeId target) {
    if (from == target) return true;
    TypeInfo* source = self.types.get(from);
    TypeInfo* goal = self.types.get(target);
    if (source.kind == INTEGER && goal.kind == FLOAT) return true;
    if (source.kind == FLOAT && goal.kind == FLOAT) return goal.size >= source.size;
    if (source.kind == INTEGER && goal.kind == INTEGER) {
        if (goal.size <= source.size) return false;
        return !source.is_signed || goal.is_signed;
    }
    return false;
}

<* True when the value of `id` is the same whether it is computed at its own width or at a wider width
   (specification, "Implicit widening"). *>
fn bool Checker.is_simple(&self, uint file, ExprId id, bool float_target) {
    Expr* expr = self.tree(file).expr(id);
    switch (expr.kind) {
        case PAREN:
            return self.is_simple(file, expr.a, float_target);
        case BINARY:
            switch (expr.op) {
                case PLUS:
                case MINUS:
                case STAR:
                case SHL:
                case SHR:
                    return false;
                case SLASH:
                    return !float_target && self.is_simple(file, expr.a, float_target)
                        && self.is_simple(file, expr.b, float_target);
                case PERCENT:
                case AMP:
                case BAR:
                case CARET:
                    return self.is_simple(file, expr.a, float_target) && self.is_simple(file, expr.b, float_target);
                default:
                    return true;
            }
        case UNARY:
            if (expr.op == MINUS) return false;
            if (expr.op == TILDE) return float_target;
            return true;
        case TERNARY:
            return self.is_simple(file, expr.b, float_target) && self.is_simple(file, expr.c, float_target);
        default:
            return true;
    }
}

<* True when every value that contributes to `id` already fits in `target` (specification, "Implicit
   narrowing"). *>
fn bool Checker.narrows(&self, uint file, ExprId id, TypeId target) {
    ConstValue* value = self.constant_of(file, id);
    TypeInfo* goal = self.types.get(target);
    if (value) {
        if (value.kind == INT) return goal.kind == FLOAT || fits_integer(value.integer, goal);
        return value.kind == FLOAT && goal.kind == FLOAT;
    }
    Expr* expr = self.tree(file).expr(id);
    switch (expr.kind) {
        case PAREN:
            return self.narrows(file, expr.a, target);
        case BINARY:
            switch (expr.op) {
                case PLUS:
                case MINUS:
                case STAR:
                case SLASH:
                case PERCENT:
                case AMP:
                case BAR:
                case CARET:
                    return self.narrows(file, expr.a, target) && self.narrows(file, expr.b, target);
                case SHL:
                case SHR:
                    return self.narrows(file, expr.a, target);
                default:
                    return true;
            }
        case ASSIGN:
            return self.narrows(file, expr.a, target);
        case UNARY:
            if (expr.op == MINUS || expr.op == PLUS || expr.op == TILDE) return self.narrows(file, expr.a, target);
            break;
        default:
            break;
    }
    return self.compatible(self.facts(file, id).type, target);
}

fn bool Checker.compatible(&self, TypeId from, TypeId target) {
    if (from == target) return true;
    TypeInfo* source = self.types.get(from);
    TypeInfo* goal = self.types.get(target);
    if (source.kind != goal.kind) return false;
    if (source.kind == FLOAT) return source.size <= goal.size;
    if (source.kind != INTEGER) return false;
    if (source.is_signed == goal.is_signed) return source.size <= goal.size;
    return !source.is_signed && goal.is_signed && source.size < goal.size;
}

<* `value`, which has the type `from`, as a value of the type `target`. A scalar becomes a list with the value in
   each component of a vector. A vector converts each component. *>
fn ConstValue Checker.convert_value(&self, ConstValue value, TypeId from, TypeId target) {
    TypeInfo vector = *self.types.get(self.types.flat(target));
    TypeInfo source = *self.types.get(self.types.flat(from));
    if (vector.kind == VECTOR && value.kind != NONE) {
        bool list = value.kind == LIST;
        if (list && (source.kind != VECTOR || source.element == vector.element)) return value;
        TypeId element = list ? source.element : from;
        uint start = (uint)self.constants.len();
        for (uint i = 0; i < vector.length; i++) {
            ConstValue component = list ? self.list_element(value, i) : value;
            self.constants.push(self.convert_value(component, element, vector.element));
        }
        return { .kind = LIST, .list_start = start, .list_count = vector.length };
    }
    TypeInfo* goal = self.types.get(self.types.flat(self.types.scalar_of(target)));
    switch (goal.kind) {
        case FLOAT:
            if (value.kind == INT) return float_value((double)value.integer);
            if (value.kind == BOOL) return float_value(value.boolean ? 1.0 : 0.0);
            if (goal.size == 4 && value.kind == FLOAT) return float_value((double)(float)value.real);
            return value;
        case INTEGER:
            if (value.kind == FLOAT) return int_value(wrap_integer((int128)value.real, goal));
            if (value.kind == BOOL) return int_value(value.boolean ? 1 : 0);
            if (value.kind == INT) return int_value(wrap_integer(value.integer, goal));
            return value;
        case BOOL:
            if (value.kind == INT) return bool_value(value.integer != 0);
            if (value.kind == FLOAT) return bool_value(value.real != 0);
            return value;
        default:
            return value;
    }
}

// --- Operators ---

<* Check that an expression can be a condition: a bool, or an integer that is true when it is not 0. *>
fn bool Checker.check_condition(&self, Context context, ExprId id) {
    TypeId type = self.facts(context.file, id).type;
    if (type == POISON_TYPE) return false;
    TypeId flat = self.types.flat(type);
    if (flat == BOOL_TYPE || self.types.is_integer(flat)) return true;
    self.error(
        self.expr_span(context.file, id), "a condition must be a bool or an integer, not '%s'", self.types.name(type));
    return false;
}

fn bool truth(ConstValue value) {
    switch (value.kind) {
        case BOOL: return value.boolean;
        case INT: return value.integer != 0;
        default: return value.real != 0;
    }
}

fn TypeId Checker.check_unary(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    Expr operand = *tree.expr(expr.a);
    if (expr.op == MINUS && operand.kind == INTEGER) return self.check_negative_literal(context, id, expr);
    switch (expr.op) {
        case PLUS_PLUS:
        case MINUS_MINUS:
            return self.check_increment(context, id, expr, span, false);
        case BANG:
            if (self.check_expr(context, expr.a) == POISON_TYPE) return POISON_TYPE;
            if (!self.check_condition(context, expr.a)) return POISON_TYPE;
            ConstValue* value = self.constant_of(context.file, expr.a);
            if (value) self.facts(context.file, id).constant = self.add_constant(bool_value(!truth(*value)));
            return BOOL_TYPE;
        case MINUS:
        case PLUS:
        case TILDE:
            TypeId type = self.check_expr(context, expr.a, expr.op == TILDE ? expected : POISON_TYPE);
            if (type == POISON_TYPE) return POISON_TYPE;
            TypeId flat = self.types.flat(type);
            if (expr.op == MINUS && self.types.kind(flat) == MATRIX) return flat;
            TypeId scalar = self.types.flat(self.types.scalar_of(flat));
            bool numeric = self.types.is_numeric(scalar);
            if (!numeric || (expr.op == TILDE && !self.types.is_integer(scalar))) {
                String needs = expr.op == TILDE ? "an integer" : "a number";
                self.error(span, "'%s' needs %s, not '%s'", tree.text(expr.token), needs, self.types.name(type));
                return POISON_TYPE;
            }
            TypeId result = self.types.is_vector(flat) ? flat : promote(flat);
            if (self.is_distinct(type)) result = type;
            self.convert(context, expr.a, result);
            ConstValue* value = self.constant_of(context.file, expr.a);
            if (value) {
                ConstValue folded = self.convert_value(*value, type, result);
                if (expr.op == MINUS) {
                    if (folded.kind == INT) folded.integer = -folded.integer;
                    if (folded.kind == FLOAT) folded.real = -folded.real;
                } else if (expr.op == TILDE) {
                    folded.integer = ~folded.integer;
                }
                self.facts(context.file, id).constant = self.add_constant(self.convert_value(folded, result, result));
            }
            return result;
        case AMP:
            self.current.ray_query_allowed = true;
            TypeId type = self.check_expr(context, expr.a);
            if (type == POISON_TYPE) return POISON_TYPE;
            if (self.facts(context.file, expr.a).ref == BIT_FIELD) {
                self.error(self.expr_span(context.file, expr.a), "a bitstruct field has no address, as in C3");
                return POISON_TYPE;
            }
            if (!self.is_addressable(context.file, expr.a)) {
                TypeId read_only = self.read_only_pointer(context.file, expr.a);
                if (read_only != POISON_TYPE) {
                    self.error(
                        self.expr_span(context.file, expr.a), "'%s' has no '&[]' operator, so its elements have no "
                        "address", self.types.name(read_only));
                    return POISON_TYPE;
                }
                uint uniform = self.uniform_buffer_root(context.file, expr.a);
                if (uniform != 0) {
                    self.error(
                        self.expr_span(context.file, expr.a), "the uniform buffer '%s' is read-only, so its parts "
                        "have no address; a buffer that the shader changes is '@Storage'",
                        self.globals[(sz)uniform - 1].name);
                    return POISON_TYPE;
                }
                self.error(
                    self.expr_span(context.file, expr.a),
                    "'&' needs a variable, an element, a member, or one component that can be changed");
                return POISON_TYPE;
            }
            return self.types.pointer(type);
        case STAR:
            self.current.pointer_allowed = true;
            TypeId type = self.check_expr(context, expr.a);
            if (type == POISON_TYPE) return POISON_TYPE;
            if (self.types.kind(type) != POINTER) {
                self.error(span, "'*' needs a local pointer, not '%s'", self.types.name(type));
                return POISON_TYPE;
            }
            self.facts(context.file, id).assignable = true;
            return self.types.get(type).element;
        default:
            self.error(span, "c3sl does not support the operator '%s'", tree.text(expr.token));
            return POISON_TYPE;
    }
}

<* `-literal` gets the type of its negative value, so `-2147483648` is an `int`, as in `c3c`. *>
fn TypeId Checker.check_negative_literal(&self, Context context, ExprId id, Expr expr) {
    TypeId type = self.check_expr(context, expr.a);
    if (type == POISON_TYPE) return POISON_TYPE;
    int128 value = -self.constant_of(context.file, expr.a).integer;
    TypeId[4] candidates = { INT_TYPE, LONG_TYPE, LONG_TYPE, LONG_TYPE };
    if (!self.types.is_signed(type)) candidates = { type, type, type, type };
    foreach (candidate : candidates) {
        if (!self.types.is_signed(candidate) || fits_integer(value, self.types.get(candidate))) {
            int128 result = wrap_integer(value, self.types.get(candidate));
            self.facts(context.file, id).constant = self.add_constant(int_value(result));
            self.facts(context.file, expr.a).target = candidate;
            return candidate;
        }
    }
    self.error(self.expr_span(context.file, id), "this integer literal does not fit in 64 bits");
    return POISON_TYPE;
}

fn TypeId Checker.check_increment(&self, Context context, ExprId id, Expr expr, SourceSpan span, bool postfix) {
    ExprId operand = expr.a;
    TypeId type = self.check_expr(context, operand);
    if (type == POISON_TYPE) return POISON_TYPE;
    uint compile_time = self.ct_target(context.file, operand);
    if (compile_time != NO_SYMBOL) {
        ConstValue old = self.constants[(sz)self.locals[(sz)compile_time].constant - 1];
        TypeId result = self.assign_ct(
            context: context,
            id:      id,
            local:   compile_time,
            op:      ASSIGN,
            value:   syntax::NO_EXPR,
            step:    expr.op == PLUS_PLUS ? 1 : -1,
            span:    span,
        );
        if (postfix && result != POISON_TYPE) self.facts(context.file, id).constant = self.add_constant(old);
        return result;
    }
    if (!self.require_assignable(context, operand)) return POISON_TYPE;
    if (!self.types.is_numeric(self.types.flat(self.types.scalar_of(type)))) {
        self.error(span, "'++' and '--' need a number, not '%s'", self.types.name(type));
        return POISON_TYPE;
    }
    return type;
}

<* The `GpuConstPtr` type when `id` is an element of one, or a part of such an element; otherwise POISON_TYPE. *>
fn TypeId Checker.read_only_pointer(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    while (true) {
        Expr* part = tree.expr(id);
        if (part.kind != MEMBER && part.kind != INDEX && part.kind != PAREN) return POISON_TYPE;
        if (part.kind == INDEX && self.facts(file, id).ref == GPU_ELEMENT) {
            TypeId pointer = self.types.flat(self.facts(file, part.a).type);
            return self.types.get(pointer).is_read_only ? pointer : POISON_TYPE;
        }
        id = part.a;
    }
}

<* The uniform buffer, as an index + 1 into `globals`, that holds the place `id`, such as `frame.count`, or 0. *>
fn uint Checker.uniform_buffer_root(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    while (true) {
        Expr* part = tree.expr(id);
        if (part.kind != MEMBER && part.kind != INDEX && part.kind != PAREN) break;
        id = part.a;
    }
    ExprFacts* facts = self.facts(file, id);
    if (facts.ref != GLOBAL || self.globals[(sz)facts.index].kind != UNIFORM_BUFFER) return 0;
    return facts.index + 1;
}

fn bool Checker.require_assignable(&self, Context context, ExprId id) {
    ExprFacts* facts = self.facts(context.file, id);
    if (facts.assignable) return true;
    SourceSpan span = self.expr_span(context.file, id);
    TypeId read_only = self.read_only_pointer(context.file, id);
    if (read_only != POISON_TYPE) {
        self.error(span, "'%s' is read-only: it has no '[]=' operator", self.types.name(read_only));
        return false;
    }
    ExprId root = id;
    SyntaxTree* tree = self.tree(context.file);
    while (true) {
        Expr* part = tree.expr(root);
        if (part.kind != MEMBER && part.kind != INDEX && part.kind != PAREN) break;
        root = part.a;
    }
    ExprFacts* root_facts = self.facts(context.file, root);
    uint global = root_facts.ref == LOCAL ? self.locals[root_facts.index].global : 0;
    uint uniform = self.uniform_buffer_root(context.file, id);
    if (uniform != 0) {
        self.error(
            span, "the uniform buffer '%s' is read-only; a buffer that the shader changes is '@Storage'",
            self.globals[(sz)uniform - 1].name);
    } else if (global != 0 && self.globals[(sz)global - 1].kind == TASK_PAYLOAD) {
        self.error(span, "a mesh shader cannot change the task payload '%s'", self.locals[root_facts.index].name);
    } else if (global != 0 && self.globals[(sz)global - 1].kind == HIT_ATTRIBUTE) {
        self.error(
            span, "only an intersection shader can change the hit attribute '%s'", self.locals[root_facts.index].name);
    } else if (facts.ref == LOCAL && self.types.kind(facts.type) == POINTER) {
        self.error(span, "the local pointer '%s' cannot get another target", self.locals[facts.index].name);
    } else if (facts.ref == LOCAL) {
        self.error(span, "'%s' is a constant; it cannot change", self.locals[facts.index].name);
    } else {
        self.error(span, "this expression cannot be assigned to");
    }
    return false;
}

fn TypeId Checker.check_binary(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    String op = tree.text(expr.token);
    switch (expr.op) {
        case ELVIS:
        case QUESTION_QUESTION:
            self.error(span, "c3sl has no optionals, so '%s' is not available", op);
            return POISON_TYPE;
        case PLUS:
        case MINUS:
        case STAR:
        case SLASH:
        case PERCENT:
        case AMP:
        case BAR:
        case CARET:
        case SHL:
        case SHR:
        case EQUAL:
        case NOT_EQUAL:
        case LESS:
        case LESS_EQUAL:
        case GREATER:
        case GREATER_EQUAL:
        case AND:
        case OR:
            break;
        default:
            self.error(span, "c3sl does not support the operator '%s'", op);
            return POISON_TYPE;
    }
    TypeId inferred = is_bitwise(expr.op) ? expected : POISON_TYPE;
    TypeId left = self.check_expr(context, expr.a, inferred);
    if ((expr.op == EQUAL || expr.op == NOT_EQUAL) && self.has_values(left)) inferred = left;
    TypeId right = self.check_expr(context, expr.b, inferred);
    if (left == POISON_TYPE || right == POISON_TYPE) return POISON_TYPE;
    if (self.types.kind(self.types.flat(left)) == MATRIX || self.types.kind(self.types.flat(right)) == MATRIX) {
        if (expr.op != EQUAL && expr.op != NOT_EQUAL) {
            return self.check_matrix_arithmetic(
                context:  context,
                op:       expr.op,
                right_id: expr.b,
                left:     left,
                right:    right,
                span:     span,
            );
        }
        if (self.types.flat(left) == self.types.flat(right)) return BOOL_TYPE;
        self.error(span, "'%s' and '%s' cannot be compared", self.types.name(left), self.types.name(right));
        return POISON_TYPE;
    }
    switch (expr.op) {
        case AND:
        case OR:
            if (!self.check_condition(context, expr.a) || !self.check_condition(context, expr.b)) return POISON_TYPE;
            ConstValue* a = self.constant_of(context.file, expr.a);
            ConstValue* b = self.constant_of(context.file, expr.b);
            if (a && b) {
                bool value = expr.op == AND ? truth(*a) && truth(*b) : truth(*a) || truth(*b);
                self.facts(context.file, id).constant = self.add_constant(bool_value(value));
            }
            return BOOL_TYPE;
        case SHL:
        case SHR:
            return self.check_shift(
                context: context,
                id:      id,
                expr:    expr,
                left:    left,
                right:   right,
            );
        case EQUAL:
        case NOT_EQUAL:
        case LESS:
        case LESS_EQUAL:
        case GREATER:
        case GREATER_EQUAL:
            return self.check_comparison(
                context: context,
                id:      id,
                expr:    expr,
                left:    left,
                right:   right,
            );
        default:
            return self.check_arithmetic(
                context: context,
                id:      id,
                expr:    expr,
                left:    left,
                right:   right,
            );
    }
}

fn bool is_bitwise(TokenKind op) => op == AMP || op == BAR || op == CARET;

<* True for a typedef without `inline`, and for a constdef. C3 keeps such a type apart from its backing type. *>
fn bool Checker.is_distinct(&self, TypeId type) {
    TypeInfo* info = self.types.get(type);
    return (info.kind == TYPEDEF && !info.is_inline) || info.kind == CONSTDEF;
}

fn bool Checker.has_values(&self, TypeId type) {
    TypeKind kind = self.types.kind(type);
    return kind == ENUM || kind == CONSTDEF;
}

enum Lookup {
    NONE,
    FOUND,
    FAILED,
}

<* The value `name` of the enum or the constdef `type`. NONE when `type` has no such value; FAILED after an
   error in the value. *>
fn Lookup Checker.type_value(&self, TypeId type, String name, ConstValue* value) {
    if (!self.has_values(type)) return NONE;
    TypeInfo info = *self.types.get(type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl decl = *tree.decl(info.decl.decl);
    foreach (index, id : tree.ids(decl.members)) {
        Member member = *tree.member((MemberId)id);
        if (tree.text(member.name) != name) continue;
        if (info.kind == ENUM) {
            *value = int_value(index);
            return FOUND;
        }
        Context context = self.decl_context(info.decl);
        ConstValue? found = self.check_constant(context, member.value, info.element);
        if (catch found) return FAILED;
        TypeId found_type = self.facts(context.file, member.value).type;
        if (!self.convert(context, member.value, info.element)) return FAILED;
        *value = self.convert_value(found, found_type, info.element);
        return FOUND;
    }
    return NONE;
}

<* The type of an arithmetic operation with a distinct typedef. Both operands have that type, or one is a
   constant that fits its backing type; the result has the typedef type. This is the rule of `c3c` 0.8.6.
   POISON_TYPE after an error. *>
fn TypeId Checker.distinct_operands(&self, Context context, Expr expr, TypeId left, TypeId right) {
    if (left == right) return left;
    bool left_distinct = self.is_distinct(left);
    TypeId distinct = left_distinct ? left : right;
    ExprId other = left_distinct ? expr.b : expr.a;
    TypeId other_type = left_distinct ? right : left;
    if (self.fits_distinct(
        context:  context,
        id:       other,
        type:     other_type,
        distinct: distinct,
    )) return distinct;
    SyntaxTree* tree = self.tree(context.file);
    self.error(
        tree.span(expr.token), "'%s' %s '%s' is not possible: convert one value with a cast", self.types.name(left),
        tree.text(expr.token), self.types.name(right));
    return POISON_TYPE;
}

<* True when the expression `id` is a constant that converts to the backing type of the distinct typedef
   `distinct`. Then it gets that typedef as its target. *>
fn bool Checker.fits_distinct(&self, Context context, ExprId id, TypeId type, TypeId distinct) {
    if (!self.constant_of(context.file, id) || self.is_distinct(type)) return false;
    if (self.conversion(
        file:   context.file,
        id:     id,
        from:   type,
        target: self.types.flat(distinct),
    ) != ALLOWED) return false;
    self.facts(context.file, id).target = distinct;
    return true;
}

fn TypeId Checker.check_arithmetic(&self, Context context, ExprId id, Expr expr, TypeId left, TypeId right) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    TypeId left_flat = self.types.flat(left);
    TypeId right_flat = self.types.flat(right);
    bool left_vector = self.types.is_vector(left_flat);
    bool right_vector = self.types.is_vector(right_flat);
    TypeId result;
    if (left_vector && right_vector) {
        if (left_flat != right_flat) {
            self.error(
                span, "'%s' %s '%s' is not possible: the vector types differ", self.types.name(left),
                tree.text(expr.token), self.types.name(right));
            return POISON_TYPE;
        }
        result = left_flat;
    } else if (left_vector || right_vector) {
        result = left_vector ? left_flat : right_flat;
        ExprId scalar = left_vector ? expr.b : expr.a;
        if ((left_vector ? right_flat : left_flat) == BOOL_TYPE) {
            self.error(
                span, "'%s' %s '%s' is not possible", self.types.name(left), tree.text(expr.token),
                self.types.name(right));
            return POISON_TYPE;
        }
        if (!self.convert(context, scalar, self.types.get(result).element)) return POISON_TYPE;
    } else if (self.is_distinct(left) || self.is_distinct(right)) {
        result = self.distinct_operands(
            context: context,
            expr:    expr,
            left:    left,
            right:   right,
        );
        if (result == POISON_TYPE) return POISON_TYPE;
    } else if (left_flat == BOOL_TYPE && right_flat == BOOL_TYPE && is_bitwise(expr.op)) {
        result = BOOL_TYPE;
    } else {
        if (!self.types.is_numeric(left_flat) || !self.types.is_numeric(right_flat)) {
            self.error(
                span, "'%s' %s '%s' is not possible", self.types.name(left), tree.text(expr.token),
                self.types.name(right));
            return POISON_TYPE;
        }
        result = self.max_type(left_flat, right_flat);
        bool converted = self.convert(context, expr.a, result);
        if (!self.convert(context, expr.b, result) || !converted) return POISON_TYPE;
    }
    TypeId scalar = self.types.flat(self.types.scalar_of(self.types.flat(result)));
    if (is_bitwise(expr.op) && !self.types.is_integer(scalar) && scalar != BOOL_TYPE) {
        self.error(span, "'%s' needs integers, not '%s'", tree.text(expr.token), self.types.name(result));
        return POISON_TYPE;
    }
    ConstValue* divisor = self.constant_of(context.file, expr.b);
    if ((expr.op == SLASH || expr.op == PERCENT) && divisor && divisor.kind == INT && divisor.integer == 0) {
        self.error(span, "this divides by zero");
        return POISON_TYPE;
    }
    self.fold_binary(
        context: context,
        id:      id,
        expr:    expr,
        result:  result,
        operand: result,
    );
    return result;
}

fn TypeId Checker.check_shift(&self, Context context, ExprId id, Expr expr, TypeId left, TypeId right) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    TypeId left_flat = self.types.flat(left);
    TypeId right_flat = self.types.flat(right);
    bool integers = self.types.is_integer(self.types.scalar_of(left_flat))
        && self.types.is_integer(self.types.scalar_of(right_flat));
    if (!integers) {
        self.error(
            span, "'%s' needs integers, not '%s' and '%s'", tree.text(expr.token), self.types.name(left),
            self.types.name(right));
        return POISON_TYPE;
    }
    TypeId result = self.types.is_vector(left_flat) ? left_flat : promote(left_flat);
    if (self.is_distinct(left)) result = left;
    self.convert(context, expr.a, result);
    ConstValue* amount = self.constant_of(context.file, expr.b);
    uint bits = self.types.bits(self.types.scalar_of(result));
    if (amount && (amount.integer < 0 || amount.integer >= bits)) {
        self.error(
            span, "the shift (%s) is not less than the bit size of '%s'", tree.text(tree.expr(expr.b).token),
            self.types.name(result));
        return POISON_TYPE;
    }
    self.fold_binary(
        context: context,
        id:      id,
        expr:    expr,
        result:  result,
        operand: result,
    );
    return result;
}

fn TypeId Checker.check_comparison(&self, Context context, ExprId id, Expr expr, TypeId left, TypeId right) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    bool equality = expr.op == EQUAL || expr.op == NOT_EQUAL;
    TypeId left_flat = self.types.flat(left);
    TypeId right_flat = self.types.flat(right);
    TypeId operand;
    switch {
        case self.types.is_vector(left_flat) || self.types.is_vector(right_flat):
            if (!equality) {
                self.error(span, "vectors can only be tested for equality");
                return POISON_TYPE;
            }
            if (left_flat != right_flat) {
                self.error(span, "'%s' and '%s' cannot be compared", self.types.name(left), self.types.name(right));
                return POISON_TYPE;
            }
            operand = left_flat;
        case self.is_distinct(left) || self.is_distinct(right):
            if (left != right) {
                self.error(span, "'%s' and '%s' cannot be compared", self.types.name(left), self.types.name(right));
                return POISON_TYPE;
            }
            operand = left;
        case self.types.is_numeric(left_flat) && self.types.is_numeric(right_flat):
            operand = self.max_type(left_flat, right_flat);
            bool converted = self.convert(context, expr.a, operand);
            if (!self.convert(context, expr.b, operand) || !converted) return POISON_TYPE;
        case left == right && (left_flat == BOOL_TYPE || self.types.kind(left) == ENUM):
            if (left_flat == BOOL_TYPE && !equality) {
                self.error(span, "a bool can only be tested for equality");
                return POISON_TYPE;
            }
            operand = left;
        default:
            self.error(span, "'%s' and '%s' cannot be compared", self.types.name(left), self.types.name(right));
            return POISON_TYPE;
    }
    self.fold_binary(
        context: context,
        id:      id,
        expr:    expr,
        result:  BOOL_TYPE,
        operand: operand,
    );
    return BOOL_TYPE;
}

<* Record the constant of a binary operation when both operands are constant. *>
fn void Checker.fold_binary(&self, Context context, ExprId id, Expr expr, TypeId result, TypeId operand) {
    ConstValue* left = self.constant_of(context.file, expr.a);
    ConstValue* right = self.constant_of(context.file, expr.b);
    if (!left || !right) return;
    if (self.types.is_vector(operand)) return;
    TypeId left_type = self.facts(context.file, expr.a).type;
    TypeId right_type = self.facts(context.file, expr.b).type;
    TypeId shift_operand = expr.op == SHL || expr.op == SHR ? right_type : operand;
    ConstValue a = self.convert_value(*left, left_type, operand);
    ConstValue b = self.convert_value(*right, right_type, shift_operand);
    ConstValue value;
    if (!fold_values(expr.op, a, b, &value)) return;
    self.facts(context.file, id).constant = self.add_constant(self.convert_value(value, result, result));
}

fn TypeId Checker.check_assign(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    if (tree.expr(expr.a).kind == CT_NAME) {
        uint local = self.ct_local(context.file, expr.a);
        if (local == NO_SYMBOL) return POISON_TYPE;
        return self.assign_ct(
            context: context,
            id:      id,
            local:   local,
            op:      expr.op,
            value:   expr.b,
            step:    0,
            span:    span,
        );
    }
    self.current.pointer_allowed = true;
    TypeId left = self.check_expr(context, expr.a);
    if (left == POISON_TYPE) {
        self.check_expr(context, expr.b);
        return POISON_TYPE;
    }
    if (!self.require_assignable(context, expr.a)) return POISON_TYPE;
    if (expr.op == ASSIGN) {
        self.check_expr(context, expr.b, left);
        ExprFacts target = *self.facts(context.file, expr.a);
        if (self.convert(context, expr.b, left) && target.ref == BIT_FIELD) {
            self.check_bits_constant(context.file, expr.b, { .type = left, .bits = target.index });
        }
        return left;
    }
    bool bitwise = expr.op == AMP_ASSIGN || expr.op == BAR_ASSIGN || expr.op == CARET_ASSIGN;
    TypeId right = self.check_expr(context, expr.b, bitwise && self.has_values(left) ? left : POISON_TYPE);
    if (right == POISON_TYPE) return POISON_TYPE;
    TypeId flat = self.types.flat(left);
    if (self.types.kind(flat) == MATRIX || self.types.kind(self.types.flat(right)) == MATRIX) {
        TypeId result = self.check_matrix_arithmetic(
            context:  context,
            op:       expr.op,
            right_id: expr.b,
            left:     left,
            right:    right,
            span:     span,
            compound: true,
        );
        return result == POISON_TYPE ? POISON_TYPE : left;
    }
    TypeId scalar = self.types.flat(self.types.scalar_of(flat));
    switch (expr.op) {
        case SHL_ASSIGN:
        case SHR_ASSIGN:
            TypeId right_scalar = self.types.scalar_of(self.types.flat(right));
            if (!self.types.is_integer(scalar) || !self.types.is_integer(right_scalar)) {
                self.error(span, "'%s' needs integers", tree.text(expr.token));
                return POISON_TYPE;
            }
            return left;
        case AMP_ASSIGN:
        case BAR_ASSIGN:
        case CARET_ASSIGN:
            if (!self.types.is_integer(scalar) && scalar != BOOL_TYPE) {
                self.error(span, "'%s' needs integers, not '%s'", tree.text(expr.token), self.types.name(left));
                return POISON_TYPE;
            }
        default:
            if (!self.types.is_numeric(scalar)) {
                self.error(span, "'%s' needs a number, not '%s'", tree.text(expr.token), self.types.name(left));
                return POISON_TYPE;
            }
    }
    if (self.is_distinct(left)) {
        if (right == left || self.fits_distinct(
            context:  context,
            id:       expr.b,
            type:     right,
            distinct: left,
        )) return left;
        self.error(
            self.expr_span(context.file, expr.b), "'%s' cannot implicitly be converted to '%s'; use a cast",
            self.types.name(right), self.types.name(left));
        return POISON_TYPE;
    }
    // C3 converts to the type `left`. For an inline typedef of a vector, only a constant scalar does.
    self.convert(context, expr.b, flat, widen: left == flat || self.constant_of(context.file, expr.b));
    return left;
}

fn TypeId Checker.check_ternary(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    self.check_expr(context, expr.a);
    bool condition = self.check_condition(context, expr.a);
    TypeId then_type = self.check_expr(context, expr.b, self.has_values(expected) ? expected : POISON_TYPE);
    TypeId else_type = self.check_expr(context, expr.c, self.has_values(expected) ? expected : POISON_TYPE);
    if (!condition || then_type == POISON_TYPE || else_type == POISON_TYPE) return POISON_TYPE;
    TypeId result = then_type;
    if (then_type != else_type) {
        TypeId then_flat = self.types.flat(then_type);
        TypeId else_flat = self.types.flat(else_type);
        bool distinct = self.is_distinct(then_type) || self.is_distinct(else_type);
        switch {
            case self.types.is_numeric(then_flat) && self.types.is_numeric(else_flat):
                result = self.max_type(then_flat, else_flat);
            case !distinct && self.types.is_vector(then_flat) && self.types.is_numeric(else_flat):
                result = then_flat;
            case !distinct && self.types.is_vector(else_flat) && self.types.is_numeric(then_flat):
                result = else_flat;
            default:
                self.error(
                    self.expr_span(context.file, id), "the two values have different types: '%s' and '%s'",
                    self.types.name(then_type), self.types.name(else_type));
                return POISON_TYPE;
        }
    }
    bool converted = self.convert(context, expr.b, result, widen: true);
    if (!self.convert(context, expr.c, result, widen: true) || !converted) return POISON_TYPE;
    ConstValue* condition_value = self.constant_of(context.file, expr.a);
    ConstValue* then_value = self.constant_of(context.file, expr.b);
    ConstValue* else_value = self.constant_of(context.file, expr.c);
    if (condition_value && then_value && else_value) {
        ExprId chosen = truth(*condition_value) ? expr.b : expr.c;
        ConstValue value = *self.constant_of(context.file, chosen);
        TypeId chosen_type = self.facts(context.file, chosen).type;
        self.facts(context.file, id).constant = self.add_constant(self.convert_value(value, chosen_type, result));
    }
    return result;
}

fn TypeId Checker.check_cast(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    TypeId target = self.resolve_type(context, expr.type);
    TypeId source = self.check_expr(context, expr.a, target);
    if (target == POISON_TYPE || source == POISON_TYPE) return POISON_TYPE;
    if (target == VOID_TYPE) return VOID_TYPE;
    TypeId from = self.cast_base(source);
    TypeId to = self.cast_base(target);
    TypeInfo* a = self.types.get(from);
    TypeInfo* b = self.types.get(to);
    bool scalar_a = a.kind == INTEGER || a.kind == FLOAT || a.kind == BOOL;
    bool scalar_b = b.kind == INTEGER || b.kind == FLOAT || b.kind == BOOL;
    bool allowed = from == to || (scalar_a && scalar_b);
    if (a.kind == VECTOR && b.kind == VECTOR) allowed = a.length == b.length;
    if (scalar_a && b.kind == VECTOR) {
        TypeKind kind = self.types.kind(self.types.flat(source));
        allowed = kind != ENUM && kind != BITSTRUCT;
    }
    if (!allowed) {
        self.error(span, "'%s' cannot be cast to '%s'", self.types.name(source), self.types.name(target));
        return POISON_TYPE;
    }
    ConstValue* value = self.constant_of(context.file, expr.a);
    if (value && (scalar_a || !self.types.is_vector(to))) {
        self.facts(context.file, id).constant = self.add_constant(self.convert_value(*value, source, to));
    }
    return target;
}

<* The type that a cast converts through: the underlying type of a typedef, an enum, a constdef, or a bitstruct. *>
fn TypeId Checker.cast_base(&self, TypeId type) {
    while (true) {
        TypeInfo* info = self.types.get(type);
        switch (info.kind) {
            case TYPEDEF:
            case ENUM:
            case CONSTDEF:
            case BITSTRUCT:
                type = info.element;
            default:
                return type;
        }
    }
}

// --- Members, indexes, and initializer lists ---

fn TypeId Checker.check_member(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    String name = tree.text(expr.token);
    if (tree.expr(expr.a).kind == TYPE) {
        TypeId owner = self.resolve_type(context, tree.expr(expr.a).type);
        if (owner == POISON_TYPE) return POISON_TYPE;
        ConstValue value;
        switch (self.type_value(owner, name, &value)) {
            case FOUND:
                self.facts(context.file, id).constant = self.add_constant(value);
                return owner;
            case FAILED:
                return POISON_TYPE;
            case NONE:
                self.error(span, "'%s' has no value '%s'; as in C3, a type property is written '%s::%s'",
                    self.types.name(owner), name, self.types.name(owner), name);
                return POISON_TYPE;
        }
    }
    self.current.pointer_allowed = true;
    self.current.runtime_array_allowed = true;
    self.current.buffer_array_allowed = true;
    TypeId base = self.check_expr(context, expr.a);
    if (base == POISON_TYPE) return POISON_TYPE;
    ExprFacts base_facts = *self.facts(context.file, expr.a);
    TypeInfo* buffers = self.types.get(base);
    if (buffers.is_buffer_array && (name != "len" || buffers.length == 0)) {
        self.error(span, buffers.length == 0
            ? "an array of buffers without a length has no '.len': the shader cannot read the descriptor count"
            : "an array of buffers has only '.len'; index it to reach a buffer, as in 'frames[i].%s'", name);
        return POISON_TYPE;
    }
    if (self.types.is_runtime_array(base)) {
        if (name != "len") {
            self.error(span, "the array without a length of a storage buffer has only '.len'");
            return POISON_TYPE;
        }
        self.facts(context.file, id).operation = ARRAY_LENGTH;
        return UINT_TYPE;
    }
    if (self.types.kind(base) == POINTER) {
        base = self.types.get(base).element;
        base_facts.assignable = true;
    }
    TypeInfo* info = self.types.get(base);
    if (name == "len" && ((info.kind == ARRAY && info.length > 0) || info.kind == VECTOR)) {
        self.facts(context.file, id).constant = self.add_constant(int_value(info.length));
        return UINT_TYPE;
    }
    switch (info.kind) {
        case STRUCT:
            if (!self.complete(base)) return POISON_TYPE;
            int member = self.types.member_index(base, name);
            if (member < 0) {
                self.error(span, "'%s' has no member '%s'", self.types.name(base), name);
                return POISON_TYPE;
            }
            ExprFacts* facts = self.facts(context.file, id);
            facts.ref = MEMBER;
            facts.index = (uint)member;
            facts.assignable = base_facts.assignable;
            TypeId member_type = self.types.members_of(base)[member].type;
            self.fold_part(context.file, id, expr.a, (uint)member, member_type);
            return member_type;
        case VECTOR:
            TypeId result = self.check_swizzle(
                context:    context,
                id:         id,
                base:       base,
                name:       name,
                span:       span,
                assignable: base_facts.assignable,
            );
            if (result != POISON_TYPE && name.len == 1) {
                self.fold_part(context.file, id, expr.a, (self.facts(context.file, id).index >> 4) & 3, result);
            }
            return result;
        case BITSTRUCT:
            return self.check_bit_field(
                context:    context,
                id:         id,
                base:       base,
                name:       name,
                span:       span,
                assignable: base_facts.assignable,
            );
        case MATRIX:
            return self.check_matrix_member(
                context:    context,
                id:         id,
                matrix:     base,
                name:       name,
                span:       span,
                assignable: base_facts.assignable,
            );
        default:
            self.error(span, "'%s' has no members", self.types.name(base));
            return POISON_TYPE;
    }
}

fn int swizzle_component(char c, bool* color) {
    switch (c) {
        case 'x': return 0;
        case 'y': return 1;
        case 'z': return 2;
        case 'w': return 3;
        case 'r': *color = true; return 0;
        case 'g': *color = true; return 1;
        case 'b': *color = true; return 2;
        case 'a': *color = true; return 3;
        default: return -1;
    }
}

fn TypeId Checker.check_swizzle(
    &self,
    Context context,
    ExprId id,
    TypeId base,
    String name,
    SourceSpan span,
    bool assignable,
) {
    TypeInfo info = *self.types.get(base);
    if (name.len < 1 || name.len > 4) {
        self.error(span, "'%s' has no member '%s'", info.name, name);
        return POISON_TYPE;
    }
    uint packed = (uint)name.len;
    uint seen = 0;
    bool first_color;
    swizzle_component(name[0], &first_color);
    foreach (index, c : name) {
        bool color;
        int component = swizzle_component(c, &color);
        if (component < 0 || (uint)component >= info.length || color != first_color) {
            self.error(
                span, "'%s' is not a swizzle of '%s': use 'xyzw' or 'rgba' within the length of the vector", name,
                info.name);
            return POISON_TYPE;
        }
        if (seen & (1u << component)) assignable = false;
        seen |= 1u << component;
        packed |= (uint)component << (4 + 2 * index);
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.ref = SWIZZLE;
    facts.index = packed;
    facts.assignable = assignable;
    return name.len == 1 ? info.element : self.types.vector(info.element, (uint)name.len);
}

fn TypeId Checker.check_index(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    self.current.resource_allowed = true;
    self.current.runtime_array_allowed = true;
    self.current.buffer_array_allowed = true;
    TypeId base = self.check_expr(context, expr.a);
    Expr index_expr = *tree.expr(expr.b);
    if (index_expr.kind == UNARY && index_expr.op == CARET) {
        self.error(span, "an index from the end ('^') is not supported in c3sl yet");
        return POISON_TYPE;
    }
    TypeId index = self.check_expr(context, expr.b);
    if (base == POISON_TYPE || index == POISON_TYPE) return POISON_TYPE;
    TypeInfo info = *self.types.get(base);
    ExprFacts* facts = self.facts(context.file, id);
    if (info.kind == STRUCT && info.is_gpu_ptr) {
        if (!self.convert(context, expr.b, UINT_TYPE)) return POISON_TYPE;
        TypeId pointee = self.types.args_of(base)[0];
        if (!self.check_gpu_type(pointee, span)) return POISON_TYPE;
        if (!self.check_pointer_alignment(pointee, span)) return POISON_TYPE;
        facts = self.facts(context.file, id);
        facts.ref = GPU_ELEMENT;
        facts.assignable = !info.is_read_only;
        return pointee;
    }
    if (info.kind != ARRAY && info.kind != VECTOR) {
        self.error(span, "'%s' cannot be indexed", info.name);
        return POISON_TYPE;
    }
    if (!self.types.is_integer(self.types.flat(index))) {
        self.error(
            self.expr_span(context.file, expr.b), "an index must be an integer, not '%s'", self.types.name(index));
        return POISON_TYPE;
    }
    ConstValue* value = self.constant_of(context.file, expr.b);
    if (value && (value.integer < 0 || (info.length > 0 && value.integer >= info.length))) {
        self.error(
            self.expr_span(context.file, expr.b), "the index %s is out of range for '%s'", tree.text(index_expr.token),
            info.name);
        return POISON_TYPE;
    }
    facts = self.facts(context.file, id);
    facts.assignable = self.facts(context.file, expr.a).assignable;
    if (value) self.fold_part(context.file, id, expr.a, (uint)value.integer, info.element);
    return info.element;
}

<* When `base` is a constant list, its element `index`, of the type `type`, is the constant value of `id`: a
   member, one component, or an element at a constant index of a constant. *>
fn void Checker.fold_part(&self, uint file, ExprId id, ExprId base, uint index, TypeId type) {
    ConstValue* list = self.constant_of(file, base);
    if (!list || list.kind != LIST || index >= list.list_count) return;
    ConstValue element = self.constants[(sz)(list.list_start + index)];
    if (element.kind == NONE) element = self.zero_constant(type);
    self.facts(file, id).constant = self.add_constant(element);
}

<* The zero value of a scalar type, or a value of kind NONE, which means zero, for another type. *>
fn ConstValue Checker.zero_constant(&self, TypeId type) {
    switch (self.types.kind(self.types.flat(type))) {
        case INTEGER: return int_value(0);
        case FLOAT: return float_value(0.0);
        case BOOL: return bool_value(false);
        default: return {};
    }
}

fn TypeId Checker.check_init_list(&self, Context context, ExprId id, Expr expr, TypeId expected) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    if (expected == POISON_TYPE) {
        self.error(span, "the type of this initializer list is not known; give it a type with a declaration or a cast");
        return POISON_TYPE;
    }
    TypeId type = self.types.flat(expected);
    if (!self.complete(type)) return POISON_TYPE;
    TypeInfo info = *self.types.get(type);
    uint[] elements = tree.ids(expr.list);
    switch (info.kind) {
        case MATRIX:
            if (!self.check_matrix_init(context, type, elements, span)) return POISON_TYPE;
            return expected;
        case STRUCT:
        case VECTOR:
        case ARRAY:
            if (elements.len > 0 && is_designator(tree, (ExprId)elements[0])) {
                if (!self.check_designated_list(context, type, elements)) return POISON_TYPE;
                return expected;
            }
            foreach (element : elements) {
                if (is_designator(tree, (ExprId)element)) {
                    self.error(tree.span(tree.expr((ExprId)element).token), MIXED_LIST);
                    return POISON_TYPE;
                }
            }
            if (info.kind == STRUCT) {
                MemberInfo[] members = self.types.members_of(type);
                if (elements.len > 0 && elements.len < members.len) {
                    self.error(span, "'%s' has %d members, but the list has %d; as in C3, a list without names "
                        "gives each member", info.name, members.len, elements.len);
                    return POISON_TYPE;
                }
                if (elements.len > members.len) {
                    self.error(span, "'%s' has only %d members", info.name, members.len);
                    return POISON_TYPE;
                }
                foreach (position, element : elements) {
                    TypeId member_type = members[position].type;
                    self.check_expr(context, (ExprId)element, member_type);
                    self.convert(context, (ExprId)element, member_type);
                }
                return expected;
            }
            if (elements.len > info.length) {
                self.error(span, "'%s' has %d elements, but the list has %d", info.name, info.length, elements.len);
                return POISON_TYPE;
            }
            if (elements.len != 0 && elements.len != info.length) {
                self.error(span, "'%s' needs %d elements, but the list has %d", info.name, info.length, elements.len);
                return POISON_TYPE;
            }
            foreach (element : elements) {
                self.check_expr(context, (ExprId)element, info.element);
                self.convert(context, (ExprId)element, info.element);
            }
        case BITSTRUCT:
            if (!self.check_bitstruct_init(context, id, type, elements, span)) return POISON_TYPE;
        default:
            self.error(span, "an initializer list cannot make a '%s'", info.name);
            return POISON_TYPE;
    }
    return expected;
}

// --- Calls ---

fn TypeId Checker.check_call(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    Expr callee = *tree.expr(expr.a);
    SourceSpan span = tree.span(callee.token);
    *self.facts(context.file, expr.a) = {};
    uint[] args = tree.ids(expr.list);
    switch (callee.kind) {
        case MEMBER:
            return self.check_method_call(
                context: context,
                id:      id,
                expr:    expr,
                callee:  callee,
            );
        case NAME:
            if (callee.list.count > 0) return self.check_generic_call(context, id, callee, args, span);
            AtomicKind atomic;
            switch (self.atomic_named(context, callee.name, &atomic)) {
                case FOUND:
                    return self.check_atomic(
                        context: context,
                        id:      id,
                        kind:    atomic,
                        args:    args,
                        span:    span,
                    );
                case FAILED:
                    return POISON_TYPE;
                case NONE:
                    break;
            }
            MathFunction math;
            if (self.math_named(context, callee.name, &math)) {
                if (math >= IS_NAN && math <= IS_FINITE) {
                    return self.check_float_test(
                        context:  context,
                        id:       id,
                        function: math,
                        args:     args,
                        vector:   false,
                        span:     span,
                    );
                }
                ExprId[]? values = self.math_values(context, args);
                if (catch values) return POISON_TYPE;
                return self.check_math(context, id, math, values, POISON_TYPE, span);
            }
            if (self.bitcast_named(context, callee.name)) return self.check_bitcast(context, id, args, span);
            uint symbol = self.lookup(context, callee.name, true);
            if (symbol == NO_SYMBOL) {
                foreach (arg : args) self.check_expr(context, self.arg_value(context.file, (ExprId)arg));
                return POISON_TYPE;
            }
            Decl* decl = self.decl_of(self.symbols[symbol].decl);
            String name = self.symbols[symbol].name;
            if (decl.kind == HOST_ONLY && decl.host_kind == MACRO && self.is_c3sl_symbol(symbol)) {
                if (name == "atomic_exchange") {
                    return self.check_atomic(
                        context: context,
                        id:      id,
                        kind:    EXCHANGE,
                        args:    args,
                        span:    span,
                    );
                }
                if (name == "ddx" || name == "ddy" || name == "fwidth") {
                    return self.check_derivative(context, id, name, args, span);
                }
                if (name == "inverse") return self.check_inverse(context, id, args, span);
                if (name == "outer_product") return self.check_outer_product(context, id, args, span);
                if (name == "uniform") return self.check_uniform(context, id, args, span);
                SubgroupFunction subgroup;
                uint form;
                if (subgroup_named(name, &subgroup, &form)) {
                    return self.check_subgroup(
                        context:  context,
                        id:       id,
                        name:     name,
                        function: subgroup,
                        form:     form,
                        args:     args,
                        span:     span,
                    );
                }
                if (pack_named(name, &math)) return self.check_pack(context, id, math, args, span);
                if (float_test_named(name, &math)) {
                    return self.check_float_test(
                        context:  context,
                        id:       id,
                        function: math,
                        args:     args,
                        vector:   true,
                        span:     span,
                    );
                }
                if (c3sl_math_named(name, &math)) {
                    ExprId[]? values = self.math_values(context, args);
                    if (catch values) return POISON_TYPE;
                    return self.check_math(context, id, math, values, POISON_TYPE, span);
                }
                self.error(span, "the built-in '%s' is not supported yet", name);
                return POISON_TYPE;
            }
            if (decl.kind != FUNCTION) {
                self.error(span, "'%s' is not a function", name);
                return POISON_TYPE;
            }
            if (decl.generic_params.count > 0) {
                self.error(span, "'%s' is a generic function: write its arguments, as in '%s{...}'", name, name);
                foreach (arg : args) self.check_expr(context, self.arg_value(context.file, (ExprId)arg));
                return POISON_TYPE;
            }
            return self.check_function_call(
                context:  context,
                id:       id,
                symbol:   symbol,
                instance: POISON_TYPE,
                args:     args,
                span:     span,
            );
        default:
            self.error(span, "only a function or a method can be called");
            return POISON_TYPE;
    }
}

<* A call of a generic function with its arguments, `name{Type, ...}(...)` (language, section 10). c3sl
   supports types as the arguments. *>
fn TypeId Checker.check_generic_call(&self, Context context, ExprId id, Expr callee, uint[] args, SourceSpan span) {
    SyntaxTree* tree = self.tree(context.file);
    uint symbol = self.lookup(context, callee.name, true);
    if (symbol == NO_SYMBOL) return POISON_TYPE;
    Decl* decl = self.decl_of(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    uint[] generic_args = tree.ids(callee.list);
    if (decl.kind != FUNCTION || decl.generic_params.count == 0) {
        self.error(span, "'%s' is not a generic function", name);
        return POISON_TYPE;
    }
    if (decl.generic_params.count != generic_args.len) {
        self.error(span, "'%s' takes %d generic arguments, not %d", name, decl.generic_params.count, generic_args.len);
        return POISON_TYPE;
    }
    TypeId[8] types;
    if (generic_args.len > types.len) {
        self.error(span, "c3sl supports at most %d generic arguments", types.len);
        return POISON_TYPE;
    }
    foreach (index, arg : generic_args) {
        Expr* expr = tree.expr((ExprId)arg);
        if (expr.kind != TYPE) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl supports only types as generic arguments");
            return POISON_TYPE;
        }
        types[index] = self.resolve_type(context, expr.type);
        if (types[index] == POISON_TYPE) return POISON_TYPE;
    }
    return self.check_function_call(
        context:  context,
        id:       id,
        symbol:   symbol,
        instance: self.function_instance(symbol, types[:generic_args.len]),
        args:     args,
        span:     span,
    );
}

<* A call of a function with a body, or of a built-in function of the support library. `instance` holds the
   arguments of a generic function, or is POISON_TYPE. *>
fn TypeId Checker.check_function_call(
    &self,
    Context context,
    ExprId id,
    uint symbol,
    TypeId instance,
    uint[] args,
    SourceSpan span
) {
    Decl* decl = self.decl_of(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    uint function = self.function_of(symbol, instance);
    FunctionInfo info = self.functions[function];
    if (info.stage != NONE) {
        self.error(span, "'%s' is an entry point; an entry point cannot be called", name);
        return POISON_TYPE;
    }
    if (!decl.flags.has_body && !info.is_builtin) {
        self.error(span, "'%s' has no body that c3sl can compile; it is host-only", name);
        return POISON_TYPE;
    }
    if (decl.flags.body_error) {
        self.report_body_error(function, name);
        return POISON_TYPE;
    }
    if (info.is_builtin && (name == "workgroup_barrier" || name == "subgroup_barrier" || name == "memory_barrier")) {
        return self.check_barrier(
            context:  context,
            id:       id,
            function: function,
            args:     args,
            span:     span,
        );
    }
    if (info.is_builtin && (name == "set_mesh_outputs" || name == "emit_mesh_tasks")) {
        bool mesh = name == "set_mesh_outputs";
        uint count = mesh ? 2 : 3;
        if (args.len != count) {
            self.error(span, "'%s' takes %d arguments", name, count);
            return POISON_TYPE;
        }
        foreach (arg : args) {
            ExprId value = self.arg_value(context.file, (ExprId)arg);
            if (self.tree(context.file).expr((ExprId)arg).kind == NAMED_ARG) {
                self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
                return POISON_TYPE;
            }
            if (self.check_expr(context, value, UINT_TYPE) == POISON_TYPE) return POISON_TYPE;
            if (!self.convert(context, value, UINT_TYPE)) return POISON_TYPE;
        }
        self.facts(context.file, id).operation = mesh ? Operation.MESH_OUTPUTS : Operation.EMIT_MESH_TASKS;
        self.note_stage_use(mesh ? StageUse.MESH_ONLY : StageUse.TASK_ONLY, name);
        return VOID_TYPE;
    }
    RayFunction ray_function;
    if (info.is_builtin && ray_function_named(name, &ray_function)) {
        return self.check_ray_function(
            context:  context,
            id:       id,
            function: function,
            kind:     ray_function,
            args:     args,
            span:     span,
        );
    }
    if (info.is_builtin && (name == "discard" || name == "demote" || name == "is_helper_invocation")) {
        if (args.len != 0) {
            self.error(span, "'%s' takes no arguments", name);
            return POISON_TYPE;
        }
        Operation operation = name == "discard" ? DISCARD : name == "demote" ? DEMOTE : IS_HELPER_INVOCATION;
        self.facts(context.file, id).operation = operation;
        self.note_fragment_use(name);
        return operation == IS_HELPER_INVOCATION ? BOOL_TYPE : VOID_TYPE;
    }
    if (info.is_builtin) {
        self.error(span, "the built-in '%s' is not supported yet", name);
        return POISON_TYPE;
    }
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        args,
        first_param: 0,
    );
    if (!args_valid) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = CALL;
    facts.function = function;
    self.add_call(function);
    return info.result;
}

<* The symbol of the method `name` of `type`. A generic type has its methods under the name of its
   declaration. *>
fn uint? Checker.method_symbol(&self, TypeId type, String name) {
    TypeInfo* info = self.types.get(type);
    String owner = info.name;
    if (info.args_count > 0) owner = self.symbols[self.symbol_of_decl(info.decl)].name;
    return self.methods.get(string::tformat("%s.%s", owner, name));
}

<* A call of a method that a shader declares (language, section 10). `receiver` is the type of the value
   before the dot, or POISON_TYPE for a call through the type name, `Type.method(value, ...)`, where the
   first argument is `self`. A call through a value passes it as `self`: its address when `self` is a
   pointer, and the value that it points to when the value is a pointer and `self` is not. *>
fn TypeId Checker.check_user_method(
    &self,
    Context context,
    ExprId id,
    Expr expr,
    uint symbol,
    TypeId receiver,
    SourceSpan span
) {
    Decl* decl = self.decl_of(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    uint[] args = self.tree(context.file).ids(expr.list);
    if (decl.kind != FUNCTION) {
        self.error(span, "'%s' is not a method", name);
        return POISON_TYPE;
    }
    if (decl.generic_params.count > 0) {
        self.error(span, "the method '%s' cannot have generic parameters", name);
        return POISON_TYPE;
    }
    uint function = self.function_of(symbol, POISON_TYPE);
    FunctionInfo info = self.functions[function];
    if (info.is_builtin) {
        self.error(span, "the built-in method '%s' is not supported yet", name);
        return POISON_TYPE;
    }
    if (!decl.flags.has_body) {
        self.error(span, "'%s' has no body that c3sl can compile; it is host-only", name);
        return POISON_TYPE;
    }
    if (decl.flags.body_error) {
        self.report_body_error(function, name);
        return POISON_TYPE;
    }
    if (info.params_count == 0) return POISON_TYPE;
    uint first_param = 0;
    if (receiver != POISON_TYPE) {
        TypeId self_type = self.params[(sz)info.params_start].type;
        if (self_type == POISON_TYPE) return POISON_TYPE;
        TypeId owner = self.types.kind(self_type) == POINTER ? self.types.get(self_type).element : self_type;
        TypeId value = self.types.kind(receiver) == POINTER ? self.types.get(receiver).element : receiver;
        if (value != owner) {
            self.error(span, "the method '%s' takes a '%s', not a '%s'", name, self.types.name(owner),
                self.types.name(value));
            return POISON_TYPE;
        }
        first_param = 1;
    }
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        args,
        first_param: first_param,
    );
    if (!args_valid) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = CALL;
    facts.function = function;
    facts.index = first_param;
    self.add_call(function);
    return info.result;
}

fn ExprId Checker.arg_value(&self, uint file, ExprId arg) {
    Expr* expr = self.tree(file).expr(arg);
    return expr.kind == NAMED_ARG || expr.kind == SPLAT ? expr.a : arg;
}

fn TypeId Checker.check_method_call(&self, Context context, ExprId id, Expr expr, Expr callee) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(callee.token);
    String name = tree.text(callee.token);
    if (tree.expr(callee.a).kind == TYPE) {
        TypeId owner = self.resolve_type(context, tree.expr(callee.a).type);
        if (owner == POISON_TYPE) return POISON_TYPE;
        uint? symbol = self.method_symbol(owner, name);
        if (catch symbol) {
            self.error(span, "'%s' has no method '%s'", self.types.name(owner), name);
            return POISON_TYPE;
        }
        return self.check_user_method(
            context:  context,
            id:       id,
            expr:     expr,
            symbol:   symbol,
            receiver: POISON_TYPE,
            span:     span,
        );
    }
    self.current.resource_allowed = true;
    self.current.pointer_allowed = true;
    self.current.ray_query_allowed = true;
    TypeId receiver = self.check_expr(context, callee.a);
    if (receiver == POISON_TYPE) return POISON_TYPE;
    if (self.types.kind(receiver) == POINTER) {
        TypeId target = self.types.get(receiver).element;
        if (self.types.get(target).is_atomic) {
            return self.check_atomic_method(
                context: context,
                id:      id,
                expr:    expr,
                atomic:  target,
                name:    name,
                span:    span,
            );
        }
        if (self.types.kind(target) == RAY_QUERY) {
            return self.check_ray_query_method(
                context: context,
                id:      id,
                expr:    expr,
                query:   target,
                name:    name,
                span:    span,
            );
        }
        uint? symbol = self.method_symbol(target, name);
        if (try symbol) {
            return self.check_user_method(
                context:  context,
                id:       id,
                expr:     expr,
                symbol:   symbol,
                receiver: receiver,
                span:     span,
            );
        }
        self.error(span, "'%s' has no method '%s'; call it on '*%s'", self.types.name(target), name,
            tree.text(tree.expr(callee.a).token));
        return POISON_TYPE;
    }
    TypeInfo info = *self.types.get(receiver);
    if (info.is_atomic) {
        if (!self.is_addressable(context.file, callee.a)) {
            self.error(
                self.expr_span(context.file, callee.a),
                "an atomic method needs a variable, an element, or a member that can be changed");
            return POISON_TYPE;
        }
        return self.check_atomic_method(
            context: context,
            id:      id,
            expr:    expr,
            atomic:  receiver,
            name:    name,
            span:    span,
        );
    }
    TypeKind flat_kind = self.types.kind(self.types.flat(receiver));
    MathFunction math;
    if ((flat_kind == VECTOR || flat_kind == INTEGER || flat_kind == FLOAT) && math_method_named(name, &math)) {
        ExprId[]? values = self.math_values(context, tree.ids(expr.list), callee.a);
        if (catch values) return POISON_TYPE;
        return self.check_math(context, id, math, values, receiver, span);
    }
    if (info.kind == VECTOR && (name == "or" || name == "and")) {
        self.convert(context, callee.a, receiver);
        return self.check_mask_method(
            context:  context,
            id:       id,
            function: name == "or" ? MathFunction.OR : MathFunction.AND,
            args:     tree.ids(expr.list),
            receiver: receiver,
            span:     span,
        );
    }
    if (flat_kind == MATRIX) {
        return self.check_matrix_method(
            context: context,
            id:      id,
            expr:    expr,
            name:    name,
            matrix:  self.types.flat(receiver),
            span:    span,
        );
    }
    uint? symbol = self.method_symbol(receiver, name);
    if (catch symbol) {
        self.error(span, "'%s' has no method '%s'", info.name, name);
        return POISON_TYPE;
    }
    if (info.kind == RESOURCE) return self.check_resource_method(context, id, expr, symbol, receiver, span);
    if (info.kind == RAY_QUERY) {
        return self.check_ray_query_method(
            context: context,
            id:      id,
            expr:    expr,
            query:   receiver,
            name:    name,
            span:    span,
        );
    }
    if (!info.is_gpu_ptr) {
        return self.check_user_method(
            context:  context,
            id:       id,
            expr:     expr,
            symbol:   symbol,
            receiver: receiver,
            span:     span,
        );
    }
    Operation operation;
    switch (name) {
        case "load": operation = GPU_LOAD;
        case "store": operation = GPU_STORE;
        case "offset": operation = GPU_OFFSET;
        case "to_const": operation = GPU_TO_CONST;
        default:
            self.error(span, "use the index operator instead of '%s': 'ptr[i]', 'ptr[i] = value', or '&ptr[i]'", name);
            return POISON_TYPE;
    }
    TypeId pointee = self.types.args_of(receiver)[0];
    if (!self.check_gpu_type(pointee, span)) return POISON_TYPE;
    if ((operation == GPU_LOAD || operation == GPU_STORE) && !self.check_pointer_alignment(pointee, span)) {
        return POISON_TYPE;
    }
    uint function = self.function_of(symbol, receiver);
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        tree.ids(expr.list),
        first_param: 1,
    );
    if (!args_valid) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = operation;
    facts.function = function;
    return self.functions[function].result;
}

<* Match the arguments of a call with the parameters from `first_param` on, as C3 does: positional
   arguments first, then named ones. A parameter without an argument needs a default value. *>
fn bool Checker.check_args(&self, Context context, ExprId call, uint function, uint[] args, uint first_param) {
    SyntaxTree* tree = self.tree(context.file);
    FunctionInfo info = self.functions[function];
    // A nested call can add a signature and grow self.params while an argument is checked.
    uint start = info.params_start + first_param;
    uint count = info.params_count - first_param;
    bool[32] given;
    SourceSpan call_span = self.expr_span(context.file, call);
    if (count > given.len) {
        self.error(call_span, "c3sl supports at most %d parameters", given.len);
        return false;
    }
    bool ok = true;
    bool named_seen = false;
    usz last_named = 0;
    usz position = 0;
    foreach (arg : args) {
        Expr item = *tree.expr((ExprId)arg);
        SourceSpan span = tree.span(item.token);
        usz param = position;
        ExprId value = (ExprId)arg;
        if (item.kind == SPLAT) {
            self.error(span, "c3sl does not support '...' arguments");
            ok = false;
            continue;
        }
        if (item.kind == NAMED_ARG) {
            String name = tree.text(item.token);
            param = count;
            foreach (index, &candidate : self.params.array_view()[start:count]) {
                if (candidate.name == name) param = (usz)index;
            }
            if (param == count) {
                self.error(span, "the function has no parameter '%s'", name);
                self.current.pointer_allowed = true;
                self.check_expr(context, item.a);
                ok = false;
                continue;
            }
            named_seen = true;
            if (named_seen && param < last_named) {
                self.error(span, "named arguments must be in the order of the parameters, as in C3");
                ok = false;
            }
            last_named = param;
            value = item.a;
            *self.facts(context.file, (ExprId)arg) = { .index = (uint)param };
        } else if (named_seen) {
            self.error(span, "a positional argument cannot follow a named argument");
            ok = false;
            continue;
        } else {
            position++;
        }
        if (param >= count) {
            self.error(span, "too many arguments: the function takes %d", count);
            ok = false;
            break;
        }
        TypeId expected = self.params[(sz)(start + param)].type;
        if (given[param]) {
            self.error(span, "the parameter '%s' already has an argument", self.params[(sz)(start + param)].name);
            ok = false;
        }
        given[param] = true;
        self.current.pointer_allowed = self.types.kind(expected) == POINTER;
        self.current.resource_allowed = self.types.kind(expected) == RESOURCE;
        TypeId type = self.check_expr(context, value, expected);
        // A `void*` parameter of a built-in function takes any local pointer (language, section 8.5).
        bool any_pointer = info.is_builtin && expected == self.types.pointer(VOID_TYPE) &&
            self.types.kind(type) == POINTER;
        if (any_pointer) {
            self.facts(context.file, value).target = type;
        } else if (type == POISON_TYPE || !self.convert(context, value, expected)) {
            ok = false;
        }
        if (ok && self.current.active && self.types.kind(expected) == POINTER) {
            self.pointer_args.push({
                .caller = self.current.function,
                .file   = context.file,
                .value  = value,
                .param  = start + (uint)param,
            });
        }
        if (item.kind == NAMED_ARG) {
            ExprFacts* facts = self.facts(context.file, (ExprId)arg);
            facts.type = type;
            facts.target = expected;
        }
    }
    for (uint index = 0; index < count; index++) {
        if (given[index]) continue;
        ParamInfo param = self.params[(sz)(start + index)];
        if (param.default_value == syntax::NO_EXPR) {
            self.error(call_span, "the argument for '%s' is missing", param.name);
            ok = false;
            continue;
        }
        if (!self.check_default(function, first_param + index)) ok = false;
    }
    return ok;
}

<* Check the default value of a parameter in the context of its function. The lowering reads its facts. *>
fn bool Checker.check_default(&self, uint function, uint param_index) {
    FunctionInfo info = self.functions[function];
    ParamInfo param = self.params[(sz)(info.params_start + param_index)];
    Context context = self.decl_context(info.decl, info.instance);
    FactsRedirect saved = self.use_facts(function);
    defer self.restore_facts(saved);
    if (catch self.check_constant(context, param.default_value, param.type)) return false;
    return self.convert(context, param.default_value, param.type);
}

<* The symbol of a declaration, or NO_SYMBOL. *>
fn uint Checker.symbol_of_decl(&self, DeclRef ref) {
    foreach (index, &symbol : self.symbols) {
        if (symbol.decl.file == ref.file && symbol.decl.decl == ref.decl) return (uint)index;
    }
    return NO_SYMBOL;
}

<* Check that a type can be in GPU memory (language, sections 4.1 and 4.5). *>
fn bool Checker.check_gpu_type(&self, TypeId type, SourceSpan span) {
    if (!self.complete(type)) return false;
    String reason = self.gpu_type_problem(type);
    if (reason.len == 0) return true;
    self.error(span, "'%s' cannot be in GPU memory: %s", self.types.name(type), reason);
    return false;
}

<* Compute the layout of the type that each `GpuPtr` in `type` points to, so that the reflection of a push block
   has the alignment of each pointer, also of a pointer that the shader does not load through. *>
fn void Checker.complete_pointees(&self, TypeId type) {
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    if (info.is_gpu_ptr) {
        self.complete(self.types.args_of(flat)[0]);
        return;
    }
    switch (info.kind) {
        case STRUCT:
            foreach (member : self.types.members_of(flat)) self.complete_pointees(member.type);
        case ARRAY:
            self.complete_pointees(info.element);
        default:
            break;
    }
}

<* Why a type cannot be in GPU memory, or an empty string. The result is temporary. *>
fn String Checker.gpu_type_problem(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    switch (info.kind) {
        case BOOL:
            return "a 'bool' is not allowed in GPU memory; use 'uint', or a bool field of a bitstruct";
        case POINTER:
            return "a local pointer cannot be in GPU memory; use a 'GpuPtr'";
        case RESOURCE:
            return "a resource is not data; it is a module variable with '@Binding(set, binding)'";
        case RAY_QUERY:
            return "a ray query is not data; it is a local variable";
        case VECTOR:
        case ARRAY:
        case MATRIX:
        case TYPEDEF:
        case ENUM:
        case CONSTDEF:
            return self.gpu_type_problem(info.element);
        case STRUCT:
            foreach (member : self.types.members_of(type)) {
                String problem = self.gpu_type_problem(member.type);
                if (problem.len > 0) return string::tformat(
                    "the member '%s' has the type '%s'", member.name, self.types.name(member.type));
            }
            return "";
        default:
            return "";
    }
}

<* `c3sl::uniform(i)`: the integer `i`, which the shader promises is the same for each invocation of the draw
   or dispatch command. An index into an array of resources or of buffers that it marks is not `NonUniform`
   (language, section 9). *>
fn TypeId Checker.check_uniform(&self, Context context, ExprId id, uint[] args, SourceSpan span) {
    if (args.len != 1) {
        self.error(span, "'uniform' takes one argument");
        return POISON_TYPE;
    }
    TypeId type = self.check_expr(context, (ExprId)args[0]);
    if (type == POISON_TYPE) return POISON_TYPE;
    if (!self.types.is_integer(self.cast_base(type))) {
        self.error(span, "'uniform' takes an integer, not '%s'", self.types.name(type));
        return POISON_TYPE;
    }
    self.facts(context.file, id).operation = UNIFORM_VALUE;
    return type;
}

const String MIXED_LIST = "as in C3, a list gives either each element with a designator or no element with one";

fn bool is_designator(SyntaxTree* tree, ExprId id) {
    ExprKind kind = tree.expr(id).kind;
    return kind == DESIGNATOR || kind == INDEX_DESIGNATOR;
}

<* A list of designators for a struct, an array, or a vector (language, section 11). The elements apply in
   order, and a later one can overwrite part of an earlier one, as in C3. A designator can name a member, an
   index, or a range of indexes, and can go on into the part that it names, as in `.light.color = c` or
   `[2].position = p`. An index is a constant. As in C3, two designators cannot be the same: a range is one
   designator, so `[1]` after `[0..2]` is allowed. *>
fn bool Checker.check_designated_list(&self, Context context, TypeId type, uint[] elements) {
    SyntaxTree* tree = self.tree(context.file);
    List{String} seen;
    seen.tinit();
    foreach (element : elements) {
        if (!is_designator(tree, (ExprId)element)) {
            self.error(self.expr_span(context.file, (ExprId)element), MIXED_LIST);
            return false;
        }
        if (!self.check_designator(context, type, (ExprId)element, "", &seen)) return false;
    }
    return true;
}

<* One step of a designator into a part of `type`. `path` names the parts before it, and `seen` holds the
   paths of the earlier designators of the list. *>
fn bool Checker.check_designator(&self, Context context, TypeId type, ExprId id, String path, List{String}* seen) {
    SyntaxTree* tree = self.tree(context.file);
    Expr item = *tree.expr(id);
    SourceSpan span = tree.span(item.token);
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    if (item.kind == DESIGNATOR) {
        if (info.kind != STRUCT) {
            self.error(span, "'%s' has no members; use '[index] = value'", info.name);
            return false;
        }
        String name = tree.text(item.token);
        int member = self.types.member_index(flat, name);
        if (member < 0) {
            self.error(span, "'%s' has no member '%s'", info.name, name);
            return false;
        }
        TypeId member_type = self.types.members_of(flat)[member].type;
        *self.facts(context.file, id) = { .ref = MEMBER, .index = (uint)member, .type = member_type,
            .target = member_type };
        if (item.a == syntax::NO_EXPR) {
            self.error(span, "'.%s' needs a value, as in C3", name);
            return false;
        }
        return self.check_designator_value(
            context: context,
            type:    member_type,
            value:   item.a,
            path:    string::tformat("%s.%d", path, member),
            shown:   string::tformat(".%s", name),
            seen:    seen,
            span:    span,
        );
    }
    if (info.kind != ARRAY && info.kind != VECTOR) {
        self.error(span, "'%s' has no index; use '.member = value'", info.name);
        return false;
    }
    long first;
    long last;
    if (!self.designator_index(context, item.a, info, &first)) return false;
    last = first;
    if (item.c != syntax::NO_EXPR && !self.designator_index(context, item.c, info, &last)) return false;
    if (last < first) {
        self.error(span, "the range [%d..%d] is empty", first, last);
        return false;
    }
    *self.facts(context.file, id) = { .type = info.element, .target = info.element };
    if (item.c != syntax::NO_EXPR) {
        String range = string::tformat("[%d..%d]", first, last);
        if (!self.note_designated(path.tconcat(range), range, seen, span)) return false;
        self.check_expr(context, item.b, info.element);
        self.convert(context, item.b, info.element);
        return true;
    }
    return self.check_designator_value(
        context: context,
        type:    info.element,
        value:   item.b,
        path:    string::tformat("%s[%d]", path, first),
        shown:   string::tformat("[%d]", first),
        seen:    seen,
        span:    span,
    );
}

<* The value after a designator step, or the next step. `path` names the part, and `shown` its last step
   as the source writes it. *>
fn bool Checker.check_designator_value(
    &self, Context context, TypeId type, ExprId value, String path, String shown, List{String}* seen,
    SourceSpan span
) {
    if (value == syntax::NO_EXPR) {
        self.error(span, "the designator needs a value, as in C3");
        return false;
    }
    if (is_designator(self.tree(context.file), value)) return self.check_designator(context, type, value, path, seen);
    if (!self.note_designated(path, shown, seen, span)) return false;
    self.check_expr(context, value, type);
    self.convert(context, value, type);
    return true;
}

fn bool Checker.note_designated(&self, String path, String shown, List{String}* seen, SourceSpan span) {
    foreach (earlier : *seen) {
        if (earlier == path) {
            self.error(span, "'%s' is set twice in the list; C3 does not allow this", shown);
            return false;
        }
    }
    seen.push(path);
    return true;
}

<* The constant index of a designator into an array or a vector of `info`. *>
fn bool Checker.designator_index(&self, Context context, ExprId id, TypeInfo info, long* result) {
    TypeId type = self.check_expr(context, id);
    if (type == POISON_TYPE) return false;
    SourceSpan span = self.expr_span(context.file, id);
    ConstValue* value = self.constant_of(context.file, id);
    if (!self.types.is_integer(self.cast_base(type)) || !value || value.kind != INT) {
        self.error(span, "the index of a designator is a constant integer, as in C3");
        return false;
    }
    if (value.integer < 0 || value.integer >= info.length) {
        self.error(span, "the index %d is outside '%s', which has %d elements", (long)value.integer, info.name,
            info.length);
        return false;
    }
    *result = (long)value.integer;
    return true;
}

<* Fold one designator into the constant at `slot` of `Checker.constants`, which has the type `type`. The
   designator changes a new copy of the list at `slot`, because another constant can share its elements. A
   zero value becomes a list of zeros. *>
fn bool Checker.fold_designator(&self, uint file, uint slot, TypeId type, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    Expr item = *tree.expr(id);
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    uint count = info.kind == STRUCT ? (uint)info.members.len : info.length;
    ConstValue old = self.constants[slot];
    ConstValue list = { .kind = LIST, .list_start = (uint)self.constants.len(), .list_count = count };
    for (uint i = 0; i < count; i++) {
        self.constants.push(old.kind == LIST ? self.constants[(sz)(old.list_start + i)] : (ConstValue){});
    }
    self.constants.set(slot, list);
    uint start = self.constants[slot].list_start;
    if (item.kind == DESIGNATOR) {
        uint member = self.facts(file, id).index;
        return self.fold_designator_value(file, start + member, self.types.members_of(flat)[member].type, item.a);
    }
    long first = (long)self.constant_of(file, item.a).integer;
    long last = item.c != syntax::NO_EXPR ? (long)self.constant_of(file, item.c).integer : first;
    for (long index = first; index <= last; index++) {
        if (!self.fold_designator_value(file, start + (uint)index, info.element, item.b)) return false;
    }
    return true;
}

fn bool Checker.fold_designator_value(&self, uint file, uint slot, TypeId type, ExprId value) {
    SyntaxTree* tree = self.tree(file);
    if (is_designator(tree, value)) return self.fold_designator(file, slot, type, value);
    ConstValue result;
    ConstValue* found = self.constant_of(file, value);
    if (found) {
        result = self.convert_value(*found, self.facts(file, value).type, type);
    } else if (tree.expr(value).kind != INIT_LIST || !self.init_constant(file, value, &result)) {
        return false;
    }
    self.constants.set(slot, result);
    return true;
}

<* `Type::property`, a constant (language, section 11): `size` and `alignment` in the C3 layout, `len` of an
   array, a vector, or an enum, `min` and `max` of an integer or a float type, and `inf` and `nan` of a
   float type. C3 gives `size`, `alignment`, and `len` the type `usz`; c3sl has no `usz`, so they are `uint`
   (section 12). *>
fn TypeId Checker.check_type_property(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(expr.token);
    String name = tree.text(expr.token);
    Expr owner_expr = *tree.expr(expr.a);
    if (owner_expr.kind != TYPE) {
        self.error(span, "c3sl supports '::%s' only after a type", name);
        return POISON_TYPE;
    }
    TypeId owner = self.resolve_type(context, owner_expr.type);
    if (owner == POISON_TYPE || !self.complete(owner)) return POISON_TYPE;
    TypeId plain = owner;
    while (self.types.kind(plain) == TYPEDEF) plain = self.types.get(plain).element;
    TypeInfo info = *self.types.get(plain);
    String owner_name = self.types.name(owner);
    ConstValue value;
    TypeId result = UINT_TYPE;
    switch (name) {
        case "size":
        case "alignment":
            switch (info.kind) {
                case BOOL:
                case INTEGER:
                case FLOAT:
                case VECTOR:
                case STRUCT:
                case ENUM:
                case CONSTDEF:
                case BITSTRUCT:
                case MATRIX:
                    break;
                case ARRAY:
                    if (info.length > 0) break;
                    nextcase default;
                default:
                    self.error(span, "'%s' has no size in c3sl", owner_name);
                    return POISON_TYPE;
            }
            value = int_value(name == "size" ? info.size : info.alignment);
        case "len":
            if ((info.kind == ARRAY && info.length > 0) || info.kind == VECTOR) {
                value = int_value(info.length);
            } else if (info.kind == ENUM) {
                Decl decl = *self.tree(info.decl.file).decl(info.decl.decl);
                value = int_value(self.tree(info.decl.file).ids(decl.members).len);
            } else {
                self.error(span, "'%s' has no '::len'; an array, a vector, or an enum has one", owner_name);
                return POISON_TYPE;
            }
        case "min":
        case "max":
        case "inf":
        case "nan":
            bool number = info.kind == INTEGER || info.kind == FLOAT;
            if (!number || (info.kind == INTEGER && (name == "inf" || name == "nan"))) {
                self.error(span, "'%s' has no '::%s'; %s", owner_name, name, name == "inf" || name == "nan"
                    ? "a float type has one" : "an integer or a float type has one");
                return POISON_TYPE;
            }
            result = owner;
            value = number_limit(info, name);
        default:
            self.error(span, "c3sl does not support '%s::%s'; it has '::size', '::alignment', '::len', '::min', "
                "'::max', '::inf', and '::nan'", owner_name, name);
            return POISON_TYPE;
    }
    self.facts(context.file, id).constant = self.add_constant(value);
    return result;
}

<* `min`, `max`, `inf`, or `nan` of an integer or a float type. As in C3, `min` of a float type is the most
   negative finite value. *>
fn ConstValue number_limit(TypeInfo info, String name) {
    if (info.kind == INTEGER) {
        uint bits = info.size * 8;
        if (info.is_signed) {
            int128 high = ((int128)1 << (bits - 1)) - 1;
            return int_value(name == "max" ? high : -high - 1);
        }
        return int_value(name == "max" ? ((int128)1 << bits) - 1 : 0);
    }
    double max;
    switch (info.size) {
        case 2: max = 65504.0;
        case 4: max = 3.4028234663852886e38;
        default: max = double::max;
    }
    switch (name) {
        case "max": return float_value(max);
        case "min": return float_value(-max);
        case "inf": return float_value(double::inf);
        default: return float_value(double::nan);
    }
}

<* The value of a matrix initializer list that check_matrix_init checked, when each element is known at
   compile time: a LIST of the columns, each a LIST of its elements, as `OpConstantComposite` of an
   `OpTypeMatrix` takes them. An element that the list does not set is zero. *>
fn bool Checker.matrix_constant(&self, uint file, ExprId id, ConstValue* result) {
    SyntaxTree* tree = self.tree(file);
    TypeInfo info = *self.types.get(self.types.flat(self.facts(file, id).type));
    TypeId scalar = self.types.get(info.element).element;
    uint count = info.length;
    ConstValue[16] values;
    uint position;
    foreach (element : tree.ids(tree.expr(id).list)) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind != DESIGNATOR) {
            if (!self.scalar_constant(file, (ExprId)element, scalar, &values[position++])) return false;
            continue;
        }
        if (tree.text(item.token) == "m") {
            foreach (index, inner : tree.ids(tree.expr(item.a).list)) {
                if (!self.scalar_constant(file, (ExprId)inner, scalar, &values[index])) return false;
            }
            continue;
        }
        uint packed = self.facts(file, (ExprId)element).index;
        if (!self.scalar_constant(file, item.a, scalar, &values[(packed >> 8) * count + (packed & 0xFF)])) {
            return false;
        }
    }
    uint columns_start = (uint)self.constants.len();
    for (uint column = 0; column < count; column++) self.constants.push({});
    for (uint column = 0; column < count; column++) {
        ConstValue list = { .kind = LIST, .list_start = (uint)self.constants.len(), .list_count = count };
        for (uint row = 0; row < count; row++) {
            ConstValue value = values[column * count + row];
            self.constants.push(value.kind == NONE ? self.zero_constant(scalar) : value);
        }
        self.constants.set((sz)(columns_start + column), list);
    }
    *result = { .kind = LIST, .list_start = columns_start, .list_count = count };
    return true;
}

fn bool Checker.scalar_constant(&self, uint file, ExprId id, TypeId type, ConstValue* result) {
    ConstValue* found = self.constant_of(file, id);
    if (!found) return false;
    *result = self.convert_value(*found, self.facts(file, id).type, type);
    return true;
}

<* The value of `a op b` for two constants of one scalar type, after the conversions. A compound assignment
   operator such as `+=` gives the value of its operator. *>
fn bool fold_values(TokenKind op, ConstValue a, ConstValue b, ConstValue* result) {
    switch (op) {
        case PLUS_ASSIGN: op = PLUS;
        case MINUS_ASSIGN: op = MINUS;
        case STAR_ASSIGN: op = STAR;
        case SLASH_ASSIGN: op = SLASH;
        case PERCENT_ASSIGN: op = PERCENT;
        case AMP_ASSIGN: op = AMP;
        case BAR_ASSIGN: op = BAR;
        case CARET_ASSIGN: op = CARET;
        case SHL_ASSIGN: op = SHL;
        case SHR_ASSIGN: op = SHR;
        default: break;
    }
    ConstValue value;
    if (a.kind == FLOAT) {
        double x = a.real;
        double y = b.real;
        switch (op) {
            case PLUS: value = float_value(x + y);
            case MINUS: value = float_value(x - y);
            case STAR: value = float_value(x * y);
            case SLASH: value = float_value(x / y);
            case EQUAL: value = bool_value(x == y);
            case NOT_EQUAL: value = bool_value(x != y);
            case LESS: value = bool_value(x < y);
            case LESS_EQUAL: value = bool_value(x <= y);
            case GREATER: value = bool_value(x > y);
            case GREATER_EQUAL: value = bool_value(x >= y);
            default: return false;
        }
    } else if (a.kind == INT) {
        int128 x = a.integer;
        int128 y = b.integer;
        switch (op) {
            case PLUS: value = int_value(x + y);
            case MINUS: value = int_value(x - y);
            case STAR: value = int_value(x * y);
            case SLASH: value = int_value(x / y);
            case PERCENT: value = int_value(x % y);
            case AMP: value = int_value(x & y);
            case BAR: value = int_value(x | y);
            case CARET: value = int_value(x ^ y);
            case SHL: value = int_value(x << y);
            case SHR: value = int_value(x >> y);
            case EQUAL: value = bool_value(x == y);
            case NOT_EQUAL: value = bool_value(x != y);
            case LESS: value = bool_value(x < y);
            case LESS_EQUAL: value = bool_value(x <= y);
            case GREATER: value = bool_value(x > y);
            case GREATER_EQUAL: value = bool_value(x >= y);
            default: return false;
        }
    } else if (a.kind == BOOL) {
        switch (op) {
            case EQUAL: value = bool_value(a.boolean == b.boolean);
            case NOT_EQUAL: value = bool_value(a.boolean != b.boolean);
            case AMP: value = bool_value(a.boolean && b.boolean);
            case BAR: value = bool_value(a.boolean || b.boolean);
            case CARET: value = bool_value(a.boolean != b.boolean);
            default: return false;
        }
    } else {
        return false;
    }
    *result = value;
    return true;
}
