module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

<* The most cases with statements of a switch. Each one is a target of `OpSwitch`, which has at most 16383
   targets: the universal limits of the SPIR-V specification, as spirv-val reports them (language, section 12). *>
const uint MAX_SWITCH_BODIES = 16383;

<* One constant case value, or a range of them, of a switch: for the check that no value appears twice. *>
struct CaseRange {
    long low;
    long high;
}

<* `switch` (language, section 11). The value is an integer, a float, a bool, an enum, or a named type of
   one, or there is no value and each case is a condition. A case does not fall through, except an empty
   case and a case that ends with `nextcase`. c3sl allows a plain `nextcase` only as the last statement of a
   case: SPIR-V allows a fall through only from the end of a case. A switch on an enum without `default`
   handles each value of the enum, as in C3. *>
fn void Checker.check_switch(&self, Context context, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(stmt.token);
    bool has_value = stmt.a != syntax::NO_EXPR;
    TypeId type = POISON_TYPE;
    if (has_value) {
        type = self.check_expr(context, stmt.a);
        if (type != POISON_TYPE) {
            TypeKind kind = self.types.kind(self.cast_base(type));
            if (kind != INTEGER && kind != FLOAT && kind != BOOL) {
                self.error(
                    self.expr_span(context.file, stmt.a), "a 'switch' needs an integer, a float, a bool, or an "
                    "enum, not '%s'", self.types.name(type));
                type = POISON_TYPE;
            }
        }
    }
    uint[] cases = tree.ids(stmt.list);
    List{CaseRange} seen;
    seen.tinit();
    bool has_default = false;
    self.current.break_depth++;
    self.current.switch_depth++;
    bool labelled = self.enter_label(context, stmt.label, false);
    foreach (index, case_id : cases) {
        Stmt item = *tree.stmt((StmtId)case_id);
        SourceSpan case_span = tree.span(item.token);
        if (item.kind == DEFAULT) {
            if (has_default) self.error(case_span, "a 'switch' has one 'default' at most");
            has_default = true;
        } else if (!has_value) {
            if (item.b != syntax::NO_EXPR) {
                self.error(case_span, "a case range needs a 'switch' with a value");
            } else {
                self.check_branch_condition(context, item.a);
            }
        } else if (type != POISON_TYPE) {
            self.check_case(context, item, type, &seen);
        }
        uint[] body = tree.ids(item.list);
        sz mark = self.current.names.len();
        foreach (position, child : body) {
            Stmt statement = *tree.stmt((StmtId)child);
            bool last = position == body.len - 1;
            if (statement.kind == NEXTCASE && last && statement.a == syntax::NO_EXPR
                && statement.label == syntax::NO_TOKEN) {
                if (index == cases.len - 1) {
                    self.error(tree.span(statement.token), "a plain 'nextcase' is not allowed in the last case");
                }
                continue;
            }
            self.check_stmt(context, (StmtId)child);
        }
        self.current.names.size = mark;
    }
    if (labelled) self.current.labels.pop()!!;
    uint bodies = 0;
    foreach (index, case_id : cases) {
        if (tree.ids(tree.stmt((StmtId)case_id).list).len > 0 || index == cases.len - 1) bodies++;
    }
    if (bodies > MAX_SWITCH_BODIES) {
        self.error(span, "a 'switch' has at most %d cases with statements, not %d", MAX_SWITCH_BODIES, bodies);
    }
    self.current.switch_depth--;
    self.current.break_depth--;
    if (type != POISON_TYPE && !has_default && self.types.kind(type) == ENUM) {
        self.check_enum_cases(type, seen.array_view(), span);
    }
}

<* One case of a switch with a value of the type `type`: a value or a range `low..high`. A range needs
   constant ends. *>
fn void Checker.check_case(&self, Context context, Stmt item, TypeId type, List{CaseRange}* seen) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(item.token);
    long[2] ends;
    uint count = item.b != syntax::NO_EXPR ? 2 : 1;
    bool constant = true;
    for (uint i = 0; i < count; i++) {
        ExprId value = i == 0 ? item.a : item.b;
        if (self.check_expr(context, value, type) == POISON_TYPE || !self.convert(context, value, type)) return;
        ConstValue* found = self.constant_of(context.file, value);
        if (!found) {
            if (count == 2) {
                self.error(self.expr_span(context.file, value), "the ends of a case range are constants");
                return;
            }
            constant = false;
            continue;
        }
        ConstValue converted = self.convert_value(*found, self.facts(context.file, value).type, type);
        if (converted.kind != INT) {
            constant = false;
            continue;
        }
        ends[i] = (long)converted.integer;
    }
    if (!constant) return;
    if (count == 1) ends[1] = ends[0];
    if (ends[1] < ends[0]) {
        self.error(span, "the case range is empty: its first value is larger than its last value");
        return;
    }
    foreach (range : *seen) {
        if (ends[0] <= range.high && range.low <= ends[1]) {
            self.error(span, "the same case value appears more than once");
            return;
        }
    }
    seen.push({ ends[0], ends[1] });
}

<* A switch on an enum without `default` must handle each value of the enum, as in C3. *>
fn void Checker.check_enum_cases(&self, TypeId type, CaseRange[] seen, SourceSpan span) {
    TypeInfo info = *self.types.get(type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl decl = *tree.decl(info.decl.decl);
    foreach (ordinal, member_id : tree.ids(decl.members)) {
        bool handled = false;
        foreach (range : seen) {
            if (range.low <= (long)ordinal && (long)ordinal <= range.high) handled = true;
        }
        if (handled) continue;
        String name = tree.text(tree.member((MemberId)member_id).name);
        self.error(span, "the enum value '%s' is not handled in the 'switch'; add it or add 'default'", name);
        return;
    }
}

<* `foreach` and `foreach_r` over a fixed array or a vector. The loop has two locals: the index, which is
   hidden when the loop does not name it, and the value, a local pointer with `&`. The index is a `uint`
   unless the loop gives it an integer type: c3sl has no `usz` (language, section 12). A value with its own
   type gets each element with an implicit conversion, as in C3. *>
fn void Checker.check_foreach(&self, Context context, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(stmt.token);
    sz mark = self.current.names.len();
    TypeId collection = self.check_expr(context, stmt.a);
    TypeId element = POISON_TYPE;
    if (collection != POISON_TYPE) {
        TypeInfo info = *self.types.get(self.types.flat(collection));
        if ((info.kind == ARRAY && info.length > 0) || info.kind == VECTOR) {
            element = info.element;
        } else {
            self.error(
                self.expr_span(context.file, stmt.a), "'foreach' needs a fixed array or a vector, not '%s'",
                self.types.name(collection));
        }
    }
    if (stmt.by_ref && element != POISON_TYPE && !self.is_addressable(context.file, stmt.a)) {
        self.error(
            self.expr_span(context.file, stmt.a),
            "'&' in 'foreach' needs a variable, an element, or a member that can be changed");
        element = POISON_TYPE;
    }
    TypeId index_type = UINT_TYPE;
    if (stmt.index_type != syntax::NO_TYPE) {
        index_type = self.resolve_type(context, stmt.index_type);
        if (index_type != POISON_TYPE && !self.types.is_integer(self.types.flat(index_type))) {
            self.error(tree.span(stmt.index_name), "the index of 'foreach' is an integer, not '%s'",
                self.types.name(index_type));
            index_type = POISON_TYPE;
        }
    }
    TypeId value_type = element;
    if (stmt.type != syntax::NO_TYPE && element != POISON_TYPE) {
        TypeId declared = self.resolve_type(context, stmt.type);
        if (declared != POISON_TYPE && declared != element) {
            Conversion conversion = self.conversion(
                file:   context.file,
                id:     stmt.a,
                from:   element,
                target: declared,
                widen:  true,
            );
            value_type = declared;
            if (stmt.by_ref || conversion != ALLOWED) {
                self.error(tree.span(stmt.name), "the elements of '%s' cannot implicitly be converted to '%s'",
                    self.types.name(collection), self.types.name(declared));
                value_type = POISON_TYPE;
            }
        }
    }
    if (stmt.by_ref && value_type != POISON_TYPE) value_type = self.types.pointer(value_type);
    String index_name = stmt.index_name != syntax::NO_TOKEN ? tree.text(stmt.index_name) : "";
    uint first = self.add_local(
        name:     index_name,
        type:     index_type,
        span:     stmt.index_name != syntax::NO_TOKEN ? tree.span(stmt.index_name) : span,
        is_const: false,
        is_param: false,
        constant: 0,
    );
    self.add_local(
        name:     tree.text(stmt.name),
        type:     value_type,
        span:     tree.span(stmt.name),
        is_const: false,
        is_param: false,
        constant: 0,
    );
    *self.file_facts(context.file).stmt_locals.get_ref((sz)id) = first;
    self.check_loop_body(context, stmt.body, stmt.label);
    self.current.names.size = mark;
}

<* `defer`: the statement runs when the scope ends, also through `return`, `break`, and `continue`
   (language, section 11). As in C3, it cannot contain `return`, nor a `break`, `continue`, or `nextcase`
   that leaves it. *>
fn void Checker.check_defer(&self, Context context, Stmt stmt) {
    FunctionState saved = self.current;
    self.current.in_defer = true;
    self.current.loop_depth = 0;
    self.current.break_depth = 0;
    self.current.switch_depth = 0;
    self.current.label_floor = (uint)self.current.labels.len();
    self.check_scoped(context, stmt.body);
    self.current.label_floor = saved.label_floor;
    self.current.in_defer = saved.in_defer;
    self.current.loop_depth = saved.loop_depth;
    self.current.break_depth = saved.break_depth;
    self.current.switch_depth = saved.switch_depth;
}

<* A `nextcase` that check_switch did not take as the last statement of a case. *>
fn void Checker.check_nextcase(&self, Stmt stmt, SourceSpan span) {
    if (stmt.a != syntax::NO_EXPR || stmt.label != syntax::NO_TOKEN) {
        self.error(span, "'nextcase' with a target is planned for a later version; c3sl has a plain 'nextcase'");
    } else if (self.current.switch_depth == 0) {
        self.error(span, self.current.in_defer ? "a 'nextcase' cannot leave a 'defer'"
            : "'nextcase' is only allowed inside a 'switch'");
    } else {
        self.error(span, "c3sl allows a plain 'nextcase' only as the last statement of a case, because SPIR-V "
            "allows a fall through only from the end of a case");
    }
}

<* True when a switch always returns: it has `default` or is a switch on an enum, which then handles each
   value, and each body returns or falls through to the next one, with no `break` that leaves the switch. *>
fn bool Checker.switch_returns(&self, uint file, Stmt* stmt) {
    SyntaxTree* tree = self.tree(file);
    uint[] cases = tree.ids(stmt.list);
    bool complete = stmt.a != syntax::NO_EXPR && self.types.kind(self.facts(file, stmt.a).type) == ENUM;
    foreach (index, case_id : cases) {
        Stmt* item = tree.stmt((StmtId)case_id);
        if (item.kind == DEFAULT) complete = true;
        uint[] body = tree.ids(item.list);
        if (body.len == 0) {
            if (index == cases.len - 1) return false;
            continue;
        }
        foreach (child : body) {
            if (self.breaks_switch(file, (StmtId)child)) return false;
        }
        if (tree.stmt((StmtId)body[^1]).kind == NEXTCASE) continue;
        bool returns = false;
        foreach (child : body) {
            if (self.always_returns(file, (StmtId)child)) returns = true;
        }
        if (!returns) return false;
    }
    return complete;
}

<* True when the statement has a `break` that leaves the switch around it. *>
fn bool Checker.breaks_switch(&self, uint file, StmtId id) {
    if (id == syntax::NO_STMT) return false;
    SyntaxTree* tree = self.tree(file);
    Stmt* stmt = tree.stmt(id);
    switch (stmt.kind) {
        case BREAK:
            return true;
        case BLOCK:
            foreach (child : tree.ids(stmt.list)) {
                if (self.breaks_switch(file, (StmtId)child)) return true;
            }
            return false;
        case IF:
            return self.breaks_switch(file, stmt.body) || self.breaks_switch(file, stmt.other);
        case CT_IF:
            return self.breaks_switch(file, self.ct_branch(file, id));
        default:
            return false;
    }
}
