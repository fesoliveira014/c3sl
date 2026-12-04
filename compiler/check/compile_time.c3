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
