module c3slc::syntax @private;
import std::collections::list;

<* Append the path and the name of `name`: `a::b::NAME`. *>
fn void SyntaxTree.print_name(&self, DString* out, Name name) {
    for (uint index = (uint)name.first; index <= (uint)name.last; index++) {
        out.append(self.text((TokenIndex)index));
    }
}

fn void SyntaxTree.print_type(&self, DString* out, TypeRefId id) {
    TypeRef* type = self.type(id);
    switch (type.kind) {
        case NONE:
            out.append("_");
        case BUILTIN:
        case CT_NAMED:
            out.append(self.text(type.token));
        case NAMED:
            self.print_name(out, type.name);
            if (type.args.count > 0) {
                out.append("{");
                self.print_expr_list(out, type.args, ", ");
                out.append("}");
            }
        case TYPEOF:
            out.appendf("%s(", self.text(type.token));
            self.print_expr(out, type.length);
            out.append(")");
        case POINTER:
            self.print_type(out, type.inner);
            out.append("*");
        case OPTIONAL:
            self.print_type(out, type.inner);
            out.append("?");
        case SLICE:
            self.print_type(out, type.inner);
            out.append("[]");
        case INFERRED_ARRAY:
            self.print_type(out, type.inner);
            out.append("[*]");
        case INFERRED_VECTOR:
            self.print_type(out, type.inner);
            out.append("[<*>]");
        case ARRAY:
            self.print_type(out, type.inner);
            out.append("[");
            self.print_expr(out, type.length);
            out.append("]");
        case VECTOR:
            self.print_type(out, type.inner);
            out.append("[<");
            self.print_expr(out, type.length);
            out.append(">]");
        case FUNCTION:
            out.append("fn ");
            self.print_type(out, type.inner);
            out.append("(");
            self.print_params(out, type.args);
            out.append(")");
    }
}

fn void SyntaxTree.print_expr_list(&self, DString* out, IdRange range, String separator) {
    foreach (index, id : self.ids(range)) {
        if (index > 0) out.append(separator);
        self.print_expr(out, (ExprId)id);
    }
}

fn void SyntaxTree.print_operator(&self, DString* out, Expr* expr) {
    out.append(self.text(expr.token));
}

<* Append an expression as an S-expression: `(op a b)` for an operation, the source text for a leaf. *>
fn void SyntaxTree.print_expr(&self, DString* out, ExprId id) {
    Expr* expr = self.expr(id);
    switch (expr.kind) {
        case NONE:
            out.append("_");
        case INTEGER:
        case REAL:
        case CHAR:
        case STRING:
        case BOOL:
        case NULL:
        case CT_NAME:
            out.append(self.text(expr.token));
        case NAME:
            self.print_name(out, expr.name);
            if (expr.list.count > 0) {
                out.append("{");
                self.print_expr_list(out, expr.list, ", ");
                out.append("}");
            }
        case TYPE:
            self.print_type(out, expr.type);
        case TYPE_ACCESS:
            out.append("(:: ");
            self.print_expr(out, expr.a);
            out.appendf(" %s)", self.text(expr.token));
        case MEMBER:
            out.append("(. ");
            self.print_expr(out, expr.a);
            out.appendf(" %s)", self.text(expr.token));
        case UNARY:
            out.appendf("(%s ", self.text(expr.token));
            self.print_expr(out, expr.a);
            out.append(")");
        case POSTFIX:
            out.appendf("(post%s ", self.text(expr.token));
            self.print_expr(out, expr.a);
            out.append(")");
        case BINARY:
        case ASSIGN:
            out.appendf("(%s ", self.text(expr.token));
            self.print_expr(out, expr.a);
            out.append(" ");
            self.print_expr(out, expr.b);
            out.append(")");
        case TERNARY:
            out.append("(? ");
            self.print_expr(out, expr.a);
            out.append(" ");
            self.print_expr(out, expr.b);
            out.append(" ");
            self.print_expr(out, expr.c);
            out.append(")");
        case CALL:
            out.append("(call ");
            self.print_expr(out, expr.a);
            if (expr.list.count > 0) out.append(" ");
            self.print_expr_list(out, expr.list, " ");
            out.append(")");
            self.print_attributes(out, expr.attributes);
        case CT_CALL:
            out.appendf("(%s ", self.text(expr.token));
            self.print_expr_list(out, expr.list, " ");
            out.append(")");
        case INDEX:
            out.append("(index ");
            self.print_expr(out, expr.a);
            out.append(" ");
            self.print_expr(out, expr.b);
            out.append(")");
        case SLICE:
            out.append("(slice ");
            self.print_expr(out, expr.a);
            out.append(" ");
            self.print_expr(out, expr.b);
            out.append(expr.op == COLON ? " : " : " .. ");
            self.print_expr(out, expr.c);
            out.append(")");
        case CAST:
            out.append("(cast ");
            self.print_type(out, expr.type);
            out.append(" ");
            self.print_expr(out, expr.a);
            out.append(")");
        case INIT_LIST:
            out.append("{");
            self.print_expr_list(out, expr.list, ", ");
            out.append("}");
        case DESIGNATOR:
            out.appendf(".%s", self.text(expr.token));
            self.print_designator_tail(out, expr.a);
        case INDEX_DESIGNATOR:
            if (expr.c == NO_EXPR) {
                out.append("[");
                self.print_expr(out, expr.a);
                out.append("]");
                self.print_designator_tail(out, expr.b);
                return;
            }
            out.append("[");
            self.print_expr(out, expr.a);
            if (expr.c != NO_EXPR) {
                out.append("..");
                self.print_expr(out, expr.c);
            }
            out.append("] = ");
            self.print_expr(out, expr.b);
        case NAMED_ARG:
            out.appendf("%s: ", self.text(expr.token));
            self.print_expr(out, expr.a);
        case SPLAT:
            out.append("...");
            self.print_expr(out, expr.a);
        case PAREN:
            self.print_expr(out, expr.a);
    }
}

<* The rest of a designator: `.inner...`, `[index]...`, ` = value`, or nothing. *>
fn void SyntaxTree.print_designator_tail(&self, DString* out, ExprId id) {
    if (id == NO_EXPR) return;
    ExprKind kind = self.expr(id).kind;
    if (kind != DESIGNATOR && !(kind == INDEX_DESIGNATOR && self.expr(id).c == NO_EXPR)) out.append(" = ");
    self.print_expr(out, id);
}

fn void SyntaxTree.print_attributes(&self, DString* out, IdRange range) {
    foreach (id : self.ids(range)) {
        Attribute* attribute = self.attribute((AttrId)id);
        out.append(" ");
        self.print_name(out, attribute.name);
        if (attribute.raw_end != NO_TOKEN) {
            out.append("(");
            for (uint index = (uint)attribute.raw_first; index < (uint)attribute.raw_end; index++) {
                out.append(self.text((TokenIndex)index));
            }
            out.append(")");
        } else if (attribute.args.count > 0) {
            out.append("(");
            self.print_expr_list(out, attribute.args, ", ");
            out.append(")");
        }
    }
}

fn void SyntaxTree.print_params(&self, DString* out, IdRange range) {
    foreach (index, id : self.ids(range)) {
        Param* param = self.param((ParamId)id);
        if (index > 0) out.append(", ");
        if (param.flags.by_ref) out.append("&");
        if (param.type != NO_TYPE) {
            self.print_type(out, param.type);
            if (param.name != NO_TOKEN) out.append(" ");
        }
        if (param.name != NO_TOKEN) out.append(self.text(param.name));
        if (param.flags.variadic) out.append("...");
        self.print_attributes(out, param.attributes);
        if (param.default_value != NO_EXPR) {
            out.append(" = ");
            self.print_expr(out, param.default_value);
        }
    }
}

<* Append a statement as an S-expression. *>
fn void SyntaxTree.print_stmt(&self, DString* out, StmtId id) {
    Stmt* stmt = self.stmt(id);
    switch (stmt.kind) {
        case NONE:
            out.append("_");
        case EMPTY:
            out.append("(empty)");
        case BLOCK:
            out.append("{");
            foreach (child : self.ids(stmt.list)) {
                out.append(" ");
                self.print_stmt(out, (StmtId)child);
            }
            out.append(" }");
        case EXPR:
            self.print_expr(out, stmt.a);
        case LOCAL:
            out.append(stmt.by_ref ? "(const " : "(local ");
            if (stmt.type != NO_TYPE) {
                self.print_type(out, stmt.type);
                out.append(" ");
            }
            out.append(self.text(stmt.name));
            foreach (more : self.ids(stmt.steps)) out.appendf(", %s", self.text((TokenIndex)more));
            self.print_attributes(out, stmt.attributes);
            if (stmt.a != NO_EXPR) {
                out.append(" = ");
                self.print_expr(out, stmt.a);
            }
            out.append(")");
        case IF:
            out.append("(if ");
            self.print_expr(out, stmt.a);
            out.append(" ");
            self.print_stmt(out, stmt.body);
            if (stmt.other != NO_STMT) {
                out.append(" else ");
                self.print_stmt(out, stmt.other);
            }
            out.append(")");
        case WHILE:
            out.append("(while ");
            self.print_expr(out, stmt.a);
            out.append(" ");
            self.print_stmt(out, stmt.body);
            out.append(")");
        case DO_WHILE:
            out.append("(do ");
            self.print_stmt(out, stmt.body);
            out.append(" while ");
            self.print_expr(out, stmt.a);
            out.append(")");
        case FOR:
            out.append("(for (");
            foreach (index, child : self.ids(stmt.list)) {
                if (index > 0) out.append(", ");
                self.print_stmt(out, (StmtId)child);
            }
            out.append("; ");
            self.print_expr(out, stmt.a);
            out.append("; ");
            self.print_expr_list(out, stmt.steps, ", ");
            out.append(") ");
            self.print_stmt(out, stmt.body);
            out.append(")");
        case FOREACH:
            out.appendf("(%s ", self.text(stmt.token));
            if (stmt.index_name != NO_TOKEN) out.appendf("%s, ", self.text(stmt.index_name));
            if (stmt.by_ref) out.append("&");
            out.appendf("%s : ", self.text(stmt.name));
            self.print_expr(out, stmt.a);
            out.append(" ");
            self.print_stmt(out, stmt.body);
            out.append(")");
        case SWITCH:
            out.append("(switch ");
            self.print_expr(out, stmt.a);
            foreach (child : self.ids(stmt.list)) {
                out.append(" ");
                self.print_stmt(out, (StmtId)child);
            }
            out.append(")");
        case CASE:
        case DEFAULT:
            if (stmt.kind == CASE) {
                out.append("(case ");
                self.print_expr(out, stmt.a);
                if (stmt.b != NO_EXPR) {
                    out.append("..");
                    self.print_expr(out, stmt.b);
                }
                out.append(":");
            } else {
                out.append("(default:");
            }
            foreach (child : self.ids(stmt.list)) {
                out.append(" ");
                self.print_stmt(out, (StmtId)child);
            }
            out.append(")");
        case RETURN:
        case NEXTCASE:
            out.appendf("(%s", self.text(stmt.token));
            if (stmt.a != NO_EXPR) {
                out.append(" ");
                self.print_expr(out, stmt.a);
            }
            out.append(")");
        case BREAK:
        case CONTINUE:
            out.appendf("(%s", self.text(stmt.token));
            if (stmt.label != NO_TOKEN) out.appendf(" %s", self.text(stmt.label));
            out.append(")");
        case DEFER:
            out.append("(defer ");
            self.print_stmt(out, stmt.body);
            out.append(")");
        case CT_ASSERT:
            out.append("($assert ");
            self.print_expr(out, stmt.a);
            out.append(")");
        case CT_IF:
            out.append("($if ");
            self.print_expr(out, stmt.a);
            out.append(" ");
            self.print_stmt(out, stmt.body);
            if (stmt.other != NO_STMT) {
                out.append(" $else ");
                self.print_stmt(out, stmt.other);
            }
            out.append(")");
        case ASSERT:
            out.append("(assert ");
            self.print_expr_list(out, stmt.list, " ");
            out.append(")");
    }
}

fn void SyntaxTree.print_members(&self, DString* out, IdRange range) {
    out.append(" {");
    foreach (index, id : self.ids(range)) {
        Member* member = self.member((MemberId)id);
        if (index > 0) out.append(";");
        out.append(" ");
        switch (member.kind) {
            case FIELD:
            case INLINE_FIELD:
                if (member.kind == INLINE_FIELD) out.append("inline ");
                self.print_type(out, member.type);
                if (member.name != NO_TOKEN) out.appendf(" %s", self.text(member.name));
                if (member.value != NO_EXPR) {
                    out.append(" : ");
                    self.print_expr(out, member.value);
                    if (member.bit_high != NO_EXPR) {
                        out.append("..");
                        self.print_expr(out, member.bit_high);
                    }
                }
            case ANONYMOUS_STRUCT:
            case NESTED_STRUCT:
            case ANONYMOUS_UNION:
            case NESTED_UNION:
                bool is_union = member.kind == ANONYMOUS_UNION || member.kind == NESTED_UNION;
                out.append(is_union ? "union" : "struct");
                if (member.name != NO_TOKEN) out.appendf(" %s", self.text(member.name));
                self.print_members(out, member.members);
            case BITSTRUCT:
                out.append("bitstruct");
                if (member.name != NO_TOKEN) out.appendf(" %s", self.text(member.name));
                out.append(" : ");
                self.print_type(out, member.type);
                self.print_members(out, member.members);
            case VALUE:
                out.append(self.text(member.name));
                if (member.value != NO_EXPR) {
                    out.append(" = ");
                    self.print_expr(out, member.value);
                }
        }
        self.print_attributes(out, member.attributes);
    }
    out.append(" }");
}

<* Append one declaration on one line. *>
fn void SyntaxTree.print_decl(&self, DString* out, DeclId id) {
    Decl* decl = self.decl(id);
    switch (decl.kind) {
        case NONE:
            out.append("_");
        case CONST:
            out.append("const ");
            if (decl.type != NO_TYPE) {
                self.print_type(out, decl.type);
                out.append(" ");
            }
            out.append(self.text(decl.name));
            self.print_attributes(out, decl.attributes);
            out.append(" = ");
            self.print_expr(out, decl.value);
        case GLOBAL:
            if (decl.flags.is_tlocal) out.append("tlocal ");
            out.append("global ");
            self.print_type(out, decl.type);
            out.appendf(" %s", self.text(decl.name));
            self.print_attributes(out, decl.attributes);
            if (decl.value != NO_EXPR) {
                out.append(" = ");
                self.print_expr(out, decl.value);
            }
        case STRUCT:
        case UNION:
            out.appendf("%s %s", decl.kind == STRUCT ? "struct" : "union", self.text(decl.name));
            self.print_generic_params(out, decl.generic_params);
            self.print_attributes(out, decl.attributes);
            self.print_members(out, decl.members);
        case BITSTRUCT:
            out.appendf("bitstruct %s : ", self.text(decl.name));
            self.print_type(out, decl.type);
            self.print_attributes(out, decl.attributes);
            self.print_members(out, decl.members);
        case ENUM:
        case CONSTDEF:
            out.appendf("%s %s", decl.kind == ENUM ? "enum" : "constdef", self.text(decl.name));
            if (decl.type != NO_TYPE) {
                out.append(" : ");
                self.print_type(out, decl.type);
            }
            self.print_attributes(out, decl.attributes);
            self.print_members(out, decl.members);
        case TYPEDEF:
        case ALIAS:
            out.appendf("%s %s", decl.kind == TYPEDEF ? "typedef" : "alias", self.text(decl.name));
            self.print_generic_params(out, decl.generic_params);
            self.print_attributes(out, decl.attributes);
            out.append(decl.flags.short_body ? " = inline " : " = ");
            self.print_type(out, decl.type);
        case ATTRDEF:
            out.appendf("attrdef %s", self.text(decl.name));
            if (decl.params.count > 0) {
                out.append("(");
                self.print_params(out, decl.params);
                out.append(")");
            }
            out.append(" =");
            self.print_attributes(out, decl.attributes);
        case FUNCTION:
            out.append("fn ");
            self.print_type(out, decl.type);
            out.append(" ");
            if (decl.owner != NO_TYPE) {
                self.print_type(out, decl.owner);
                out.append(".");
            }
            out.append(self.text(decl.name));
            self.print_generic_params(out, decl.generic_params);
            out.append("(");
            self.print_params(out, decl.params);
            out.append(")");
            self.print_attributes(out, decl.attributes);
            if (decl.body != NO_STMT) {
                out.append(" ");
                self.print_stmt(out, decl.body);
            } else if (decl.value != NO_EXPR) {
                out.append(" => ");
                self.print_expr(out, decl.value);
            } else if (decl.flags.has_body) {
                out.append(" {...}");
            }
        case MACRO:
        case INTERFACE:
            out.append("_");
        case FAULTDEF:
            out.append("faultdef");
            self.print_members(out, decl.members);
        case CT_ASSERT:
            out.append("$assert ");
            self.print_expr(out, decl.value);
        case HOST_ONLY:
            out.appendf("host-only %s", decl.host_kind);
            if (decl.name != NO_TOKEN) out.appendf(" %s", self.text(decl.name));
    }
}

fn void SyntaxTree.print_generic_params(&self, DString* out, IdRange range) {
    if (range.count == 0) return;
    out.append(" <");
    foreach (index, token : self.ids(range)) {
        if (index > 0) out.append(", ");
        out.append(self.text((TokenIndex)token));
    }
    out.append(">");
}

<* Append the whole tree: one line for each module section, import, and declaration. *>
fn void SyntaxTree.print_tree(&self, DString* out) {
    foreach (section : self.modules) {
        out.append("module ");
        if (section.name.last == NO_TOKEN) {
            out.append("(none)");
        } else {
            self.print_name(out, section.name);
        }
        out.append("\n");
        for (uint index = section.imports.start; index < section.imports.start + section.imports.count; index++) {
            out.append("import ");
            self.print_name(out, self.import_at((ImportId)index).path);
            out.append("\n");
        }
        for (uint index = section.first_decl; index < section.first_decl + section.decl_count; index++) {
            self.print_decl(out, (DeclId)index);
            out.append("\n");
        }
    }
}
