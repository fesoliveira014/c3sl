module c3slc::check;
import c3slc::syntax @public;

const uint CT_THEN = 1;
const uint CT_ELSE = 2;

<* `$if` in a function body (language, section 11). The condition is a constant. Only the branch that it
   selects is checked and compiled, as in C3, and that branch makes no scope. The branch is kept in
   `FileFacts.stmt_locals`: CT_THEN, CT_ELSE, or 0 after an error. *>
fn void Checker.check_ct_if(&self, Context context, StmtId id, Stmt stmt) {
    *self.file_facts(context.file).stmt_locals.get_ref((sz)id) = 0;
    ConstValue? value = self.ct_condition(context, stmt.a, "$if");
    if (catch value) return;
    bool taken;
    switch (value.kind) {
        case BOOL: taken = value.boolean;
        case INT: taken = value.integer != 0;
        default:
            self.error(self.expr_span(context.file, stmt.a), "the condition of '$if' must be a bool");
            return;
    }
    *self.file_facts(context.file).stmt_locals.get_ref((sz)id) = taken ? CT_THEN : CT_ELSE;
    StmtId branch = self.ct_branch(context.file, id);
    if (branch == syntax::NO_STMT) return;
    foreach (child : self.tree(context.file).ids(self.tree(context.file).stmt(branch).list)) {
        self.check_stmt(context, (StmtId)child);
    }
}

<* The branch of a checked `$if` statement that its condition selects: a BLOCK, or NO_STMT. *>
fn StmtId Checker.ct_branch(&self, uint file, StmtId id) {
    Stmt* stmt = self.tree(file).stmt(id);
    switch (self.file_facts(file).stmt_locals[(sz)id]) {
        case CT_THEN: return stmt.body;
        case CT_ELSE: return stmt.other;
        default: return syntax::NO_STMT;
    }
}

<* `$assert condition` or `$assert condition : "message"`, in a function body or in a module of a shader
   file. The condition is a constant, as in C3. *>
fn void Checker.check_ct_assert(&self, Context context, Stmt stmt) {
    SourceSpan span = self.tree(context.file).span(stmt.token);
    ConstValue? value = self.ct_condition(context, stmt.a, "$assert");
    if (catch value) return;
    if (value.kind != BOOL) {
        self.error(self.expr_span(context.file, stmt.a), "the condition of '$assert' must be a bool");
        return;
    }
    if (value.boolean) return;
    if (stmt.b == syntax::NO_EXPR) {
        self.error(span, "'$assert' failed");
        return;
    }
    SyntaxTree* tree = self.tree(context.file);
    Expr* message = tree.expr(stmt.b);
    if (message.kind != STRING) {
        self.error(self.expr_span(context.file, stmt.b), "the message of '$assert' must be a string literal");
        return;
    }
    String text = tree.text(message.token);
    self.error(span, "'$assert' failed: %s", text[1:^2]);
}

<* The value of the condition of `$if` or `$assert`. It is checked as an expression first, so that a local
   variable gets the error that it is not a constant. *>
fn ConstValue? Checker.ct_condition(&self, Context context, ExprId id, String statement) {
    if (self.check_expr(context, id) == POISON_TYPE) return BAD_LITERAL~;
    ConstValue* value = self.constant_of(context.file, id);
    if (!value) {
        self.error(self.expr_span(context.file, id), "the condition of '%s' must be known at compile time", statement);
        return BAD_LITERAL~;
    }
    return *value;
}

<* `$feat(NAME)`: true when the build defines the feature flag (language, section 15). The argument can also
   combine flags with `!`, `&&`, and `||`, as in `@feat`. *>
fn TypeId Checker.check_feat(&self, Context context, ExprId id, Expr expr, SourceSpan span) {
    uint[] args = self.tree(context.file).ids(expr.list);
    if (args.len != 1) {
        self.error(span, "'$feat' takes one feature flag");
        return POISON_TYPE;
    }
    bool enabled = self.feature_value(context.file, (ExprId)args[0]);
    self.facts(context.file, id).constant = self.add_constant(bool_value(enabled));
    return BOOL_TYPE;
}

<* A compile-time variable: `Type $name [= value]` or `var $name = value` (language, section 11). It is a
   local constant whose value an assignment replaces. As in C3, the checker runs each assignment when it
   reaches it in source order, also inside a branch or a loop, which do not repeat it. The lowering sees only
   the constants. *>
fn void Checker.check_ct_local(&self, Context context, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree(context.file);
    SourceSpan span = tree.span(stmt.name);
    if (stmt.steps.count > 0) self.error(span, "c3sl declares one compile-time variable at a time");
    TypeId type = POISON_TYPE;
    if (stmt.type != syntax::NO_TYPE) {
        type = self.resolve_type(context, stmt.type);
        if (type != POISON_TYPE && !self.complete(type)) type = POISON_TYPE;
    }
    ConstValue value = type != POISON_TYPE ? self.zero_constant(type) : (ConstValue){};
    if (stmt.a != syntax::NO_EXPR) {
        TypeId found_type = self.check_expr(context, stmt.a, type);
        if (stmt.type == syntax::NO_TYPE) type = found_type;
        if (found_type != POISON_TYPE && self.convert(context, stmt.a, type)) {
            ConstValue* found = self.constant_of(context.file, stmt.a);
            if (!found) {
                self.error(self.expr_span(context.file, stmt.a),
                    "the value of a compile-time variable must be known at compile time");
            } else {
                value = self.convert_value(*found, found_type, type);
            }
        }
    }
    uint first = self.add_local(
        name:     tree.text(stmt.name),
        type:     type,
        span:     span,
        is_const: true,
        is_param: false,
        constant: self.add_constant(value),
    );
    self.locals.get_ref(first).is_compile_time = true;
    *self.file_facts(context.file).stmt_locals.get_ref((sz)id) = first;
}

<* `$name` in an expression: the value that the compile-time variable has at this point of the source. *>
fn TypeId Checker.check_ct_name(&self, Context context, ExprId id, Expr expr) {
    SyntaxTree* tree = self.tree(context.file);
    uint local = self.ct_local(context.file, id);
    if (local == NO_SYMBOL) return POISON_TYPE;
    LocalInfo info = self.locals[(sz)local];
    if (info.type == POISON_TYPE) {
        self.error(tree.span(expr.token), "'%s' has no value yet; assign one first", info.name);
        return POISON_TYPE;
    }
    self.facts(context.file, id).constant = info.constant;
    return info.type;
}

<* The compile-time variable that the CT_NAME `id` names, with its facts set, or NO_SYMBOL after an error. A
   `var $name` without a value has the type POISON_TYPE until its first assignment. *>
fn uint Checker.ct_local(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    Expr expr = *tree.expr(id);
    String name = tree.text(expr.token);
    uint local = self.current.in_body ? self.find_local(name) : NO_SYMBOL;
    if (local == NO_SYMBOL || !self.locals[(sz)local].is_compile_time) {
        self.error(tree.span(expr.token), "the compile-time variable '%s' is not declared", name);
        return NO_SYMBOL;
    }
    *self.facts(file, id) = { .ref = LOCAL, .index = local };
    return local;
}

<* The compile-time variable that `id` names, or NO_SYMBOL. *>
fn uint Checker.ct_target(&self, uint file, ExprId id) {
    SyntaxTree* tree = self.tree(file);
    while (tree.expr(id).kind == PAREN) id = tree.expr(id).a;
    if (tree.expr(id).kind != CT_NAME) return NO_SYMBOL;
    ExprFacts facts = *self.facts(file, id);
    return facts.ref == LOCAL ? facts.index : NO_SYMBOL;
}

<* An assignment, a compound assignment, `++`, or `--` to a compile-time variable. `op` is the operator of the
   arithmetic, or ASSIGN; `value` is the right side, or NO_EXPR for `++` and `--`, which add `step`. The new
   value replaces the constant of the variable, and it is the value of the expression too. *>
fn TypeId Checker.assign_ct(
    &self, Context context, ExprId id, uint local, TokenKind op, ExprId value, int step, SourceSpan span
) {
    LocalInfo* info = self.locals.get_ref(local);
    TypeId type = info.type;
    if (type == POISON_TYPE) {
        if (op != ASSIGN || value == syntax::NO_EXPR) {
            self.error(span, "'%s' has no value yet; assign one first", info.name);
            return POISON_TYPE;
        }
        type = self.check_expr(context, value);
        if (type == POISON_TYPE) return POISON_TYPE;
        info = self.locals.get_ref(local);
        info.type = type;
    }
    ConstValue current = self.constants[(sz)info.constant - 1];
    ConstValue result;
    if (value != syntax::NO_EXPR) {
        TypeId value_type = self.check_expr(context, value, op == ASSIGN ? type : POISON_TYPE);
        if (value_type == POISON_TYPE) return POISON_TYPE;
        ConstValue* found = self.constant_of(context.file, value);
        if (!found) {
            self.error(self.expr_span(context.file, value),
                "the value of a compile-time variable must be known at compile time");
            return POISON_TYPE;
        }
        if (op == ASSIGN) {
            if (!self.convert(context, value, type)) return POISON_TYPE;
            result = self.convert_value(*found, value_type, type);
        } else {
            ConstValue right = self.convert_value(*found, value_type, type);
            if (!fold_values(op, current, right, &result)) {
                self.error(span, "c3sl cannot compute '%s' on '%s' at compile time", self.tree(context.file).text(
                    self.tree(context.file).expr(id).token), self.types.name(type));
                return POISON_TYPE;
            }
        }
    } else {
        ConstValue one = self.convert_value(int_value(step), INT_TYPE, type);
        if (current.kind == FLOAT) one = float_value((double)step);
        if (!fold_values(PLUS, current, one, &result)) {
            self.error(span, "'++' and '--' need a number, not '%s'", self.types.name(type));
            return POISON_TYPE;
        }
    }
    result = self.convert_value(result, type, type);
    info.constant = self.add_constant(result);
    ExprFacts* facts = self.facts(context.file, id);
    facts.constant = info.constant;
    return type;
}
