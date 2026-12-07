module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

<* True when `ref` names a matrix type of `std::math` (language, section 4.2), such as `Matrix4f`,
   `math::Matrix4`, `Mat4`, or `matrix::Matrix4x4{float}`, in a file that imports `std::math`. Then `result`
   is the type, or POISON_TYPE after an error. *>
fn bool Checker.std_matrix_named(&self, Context context, TypeRef ref, SourceSpan span, TypeId* result) {
    SyntaxTree* tree = self.tree(context.file);
    String text = tree.text(ref.name.last);
    if (!text.starts_with("Mat")) return false;
    if (ref.name.first != ref.name.last) {
        String path = self.path_text(context.file, ref.name.first, (TokenIndex)((uint)ref.name.last - 2));
        switch (path) {
            case "math":
            case "std::math":
            case "matrix":
            case "math::matrix":
            case "std::math::matrix":
                break;
            default:
                return false;
        }
    }
    if (!self.imports_std(context.file, "std::math")) return false;
    TypeId scalar = POISON_TYPE;
    uint count;
    switch (text) {
        case "Matrix2f": case "Mat2": scalar = FLOAT_TYPE; count = 2;
        case "Matrix3f": case "Mat3": scalar = FLOAT_TYPE; count = 3;
        case "Matrix4f": case "Mat4": scalar = FLOAT_TYPE; count = 4;
        case "Matrix2": scalar = DOUBLE_TYPE; count = 2;
        case "Matrix3": scalar = DOUBLE_TYPE; count = 3;
        case "Matrix4": scalar = DOUBLE_TYPE; count = 4;
        case "Matrix2x2": count = 2;
        case "Matrix3x3": count = 3;
        case "Matrix4x4": count = 4;
        default: return false;
    }
    *result = POISON_TYPE;
    if (scalar == POISON_TYPE) {
        if (ref.args.count != 1) {
            self.error(span, "'%s' takes 1 generic argument, the element type", text);
            return true;
        }
        Expr* arg = tree.expr((ExprId)tree.ids(ref.args)[0]);
        if (arg.kind != TYPE) {
            self.error(span, "the generic argument of '%s' is a type", text);
            return true;
        }
        scalar = self.resolve_type(context, arg.type);
        if (scalar == POISON_TYPE) return true;
    } else if (ref.args.count != 0) {
        self.error(span, "'%s' takes no generic arguments", text);
        return true;
    }
    if (scalar != FLOAT_TYPE && scalar != DOUBLE_TYPE) {
        self.error(span, "c3sl has matrices of 'float' and 'double', not of '%s'", self.types.name(scalar));
        return true;
    }
    *result = self.types.matrix(scalar, count);
    return true;
}

<* The column and the row of the matrix member `name`, such as `m21`: row 2, column 1. *>
fn bool matrix_member(String name, uint count, uint* column, uint* row) {
    if (name.len != 3 || name[0] != 'm') return false;
    if (name[1] < '0' || name[2] < '0') return false;
    *row = name[1] - '0';
    *column = name[2] - '0';
    return *row < count && *column < count;
}

<* A member of a matrix: one element. `ExprFacts.index` holds the column in bits 8 to 15 and the row in bits
   0 to 7. *>
fn TypeId Checker.check_matrix_member(
    &self, Context context, ExprId id, TypeId matrix, String name, SourceSpan span, bool assignable
) {
    TypeInfo info = *self.types.get(matrix);
    uint column;
    uint row;
    if (name == "m") {
        self.error(
            span, "the member 'm' of '%s' is a %d-element vector, which is host-only; use the members 'm00' to "
            "'m%d%d', 'column', or 'row'", info.name, info.length * info.length, info.length - 1, info.length - 1);
        return POISON_TYPE;
    }
    if (!matrix_member(name, info.length, &column, &row)) {
        self.error(span, "'%s' has no member '%s'", info.name, name);
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.ref = MATRIX_ELEMENT;
    facts.index = column << 8 | row;
    facts.assignable = assignable;
    return self.types.get(info.element).element;
}

<* The type of `left op right` when one operand is a matrix: the operators of `std::math`. `*` takes a matrix
   on the left and a matrix, a column vector, or a number on the right; `+` and `-` take two matrices of one
   type. With `compound`, the result must have the type of `left`, as in `m *= n`. *>
fn TypeId Checker.check_matrix_arithmetic(
    &self, Context context, TokenKind op, ExprId right_id, TypeId left, TypeId right, SourceSpan span,
    bool compound = false
) {
    TypeId left_flat = self.types.flat(left);
    TypeId right_flat = self.types.flat(right);
    String text = self.tree(context.file).text(self.tree(context.file).expr(right_id).token);
    String left_name = self.types.name(left);
    String right_name = self.types.name(right);
    if (self.types.kind(left_flat) != MATRIX) {
        self.error(span, "'%s' and '%s' cannot be combined: a matrix is the left operand", left_name, right_name);
        return POISON_TYPE;
    }
    TypeInfo info = *self.types.get(left_flat);
    switch (op) {
        case PLUS:
        case MINUS:
        case PLUS_ASSIGN:
        case MINUS_ASSIGN:
            if (right_flat == left_flat) return left_flat;
            self.error(span, "'+' and '-' need two matrices of one type, not '%s' and '%s'", left_name, right_name);
            return POISON_TYPE;
        case STAR:
        case STAR_ASSIGN:
            if (right_flat == left_flat) return left_flat;
            if (self.types.kind(right_flat) == VECTOR && !compound) {
                if (right_flat == info.element) return info.element;
                self.error(
                    span, "'%s' * '%s' needs a column of the type '%s'", left_name, right_name,
                    self.types.name(info.element));
                return POISON_TYPE;
            }
            if (self.types.is_numeric(right_flat)) {
                if (!self.convert(context, right_id, self.types.get(info.element).element)) return POISON_TYPE;
                return left_flat;
            }
            self.error(span, "'%s' * '%s' is not possible", left_name, right_name);
            return POISON_TYPE;
        default:
            self.error(span, "a matrix has only the operators '*', '+', '-', '==', and '!='");
            return POISON_TYPE;
    }
}

<* An initializer list of a matrix: all elements in column order, `.mRC = value` for one element, or
   `.m = { ... }` with all elements in column order. An element that no designator sets is zero. *>
fn bool Checker.check_matrix_init(&self, Context context, TypeId matrix, uint[] elements, SourceSpan span) {
    SyntaxTree* tree = self.tree(context.file);
    TypeInfo info = *self.types.get(matrix);
    TypeId scalar = self.types.get(info.element).element;
    uint total = info.length * info.length;
    uint positional;
    foreach (element : elements) {
        Expr item = *tree.expr((ExprId)element);
        switch (item.kind) {
            case INDEX_DESIGNATOR:
                self.error(tree.span(item.token), "a matrix has no index; use '.m21 = value' or '.m = { ... }'");
                return false;
            case DESIGNATOR:
                String name = tree.text(item.token);
                if (item.a == syntax::NO_EXPR) {
                    self.error(tree.span(item.token), "'.%s' needs a value", name);
                    return false;
                }
                if (name == "m") {
                    Expr list = *tree.expr(item.a);
                    if (list.kind != INIT_LIST || tree.ids(list.list).len != total) {
                        self.error(tree.span(item.token), "'.m' needs a list of all %d elements", total);
                        return false;
                    }
                    foreach (inner : tree.ids(list.list)) {
                        if (!self.check_matrix_value(context, (ExprId)inner, scalar)) return false;
                    }
                    continue;
                }
                uint column;
                uint row;
                if (!matrix_member(name, info.length, &column, &row)) {
                    self.error(tree.span(item.token), "'%s' has no member '%s'", info.name, name);
                    return false;
                }
                ExprFacts* facts = self.facts(context.file, (ExprId)element);
                *facts = { .ref = MATRIX_ELEMENT, .index = column << 8 | row, .type = scalar, .target = scalar };
                if (!self.check_matrix_value(context, item.a, scalar)) return false;
            default:
                positional++;
                if (!self.check_matrix_value(context, (ExprId)element, scalar)) return false;
        }
    }
    if (positional > 0 && positional != elements.len) {
        self.error(span, "a list of '%s' has either all elements in column order or designators", info.name);
        return false;
    }
    if (positional > 0 && positional != total) {
        self.error(span, "'%s' has %d elements, but the list has %d; give all of them in column order",
            info.name, total, positional);
        return false;
    }
    return true;
}

fn bool Checker.check_matrix_value(&self, Context context, ExprId id, TypeId scalar) {
    if (self.check_expr(context, id, scalar) == POISON_TYPE) return false;
    return self.convert(context, id, scalar);
}

<* A method of a matrix. `transpose`, `determinant`, `column`, `row`, `set_column`, and `set_row` are
   built-in; `set_column` and `set_row` return a new matrix, as in `std::math`. The other methods of
   `std::math` are host-only. `inverse` returns an optional, so a shader uses `c3sl::inverse(m)`. *>
fn TypeId Checker.check_matrix_method(
    &self, Context context, ExprId id, Expr expr, String name, TypeId matrix, SourceSpan span
) {
    SyntaxTree* tree = self.tree(context.file);
    TypeInfo info = *self.types.get(matrix);
    MathFunction function;
    uint arity;
    switch (name) {
        case "transpose": function = TRANSPOSE; arity = 0;
        case "determinant": function = DETERMINANT; arity = 0;
        case "column": function = COLUMN; arity = 1;
        case "row": function = ROW; arity = 1;
        case "set_column": function = SET_COLUMN; arity = 2;
        case "set_row": function = SET_ROW; arity = 2;
        case "inverse":
            self.error(span, "'inverse' returns an optional, which is host-only; use 'c3sl::inverse(m)'");
            return POISON_TYPE;
        default:
            self.error(
                span, "'%s' is a host-only method of '%s'; a shader can use 'transpose', 'determinant', 'column', "
                "'row', 'set_column', and 'set_row'", name, info.name);
            return POISON_TYPE;
    }
    uint[] args = tree.ids(expr.list);
    if (args.len != arity) {
        self.error(span, "'%s' takes %d arguments", name, arity);
        return POISON_TYPE;
    }
    foreach (arg : args) {
        Expr item = *tree.expr((ExprId)arg);
        if (item.kind == NAMED_ARG || item.kind == SPLAT) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
            return POISON_TYPE;
        }
    }
    if (arity > 0) {
        ExprId index = (ExprId)args[0];
        TypeId index_type = self.check_expr(context, index);
        if (index_type == POISON_TYPE) return POISON_TYPE;
        if (!self.types.is_integer(self.types.flat(index_type))) {
            self.error(self.expr_span(context.file, index), "the index of '%s' is an integer", name);
            return POISON_TYPE;
        }
        if (!self.convert(context, index, ULONG_TYPE)) return POISON_TYPE;
        // The index is below 4, so the IR keeps a 32-bit index at 32 bits, also without shaderInt64.
        if (self.types.get(self.types.flat(index_type)).size <= 4) self.facts(context.file, index).target = UINT_TYPE;
        ConstValue* value = self.constant_of(context.file, index);
        if (value && (value.integer < 0 || value.integer >= info.length)) {
            self.error(self.expr_span(context.file, index), "'%s' has the columns and rows 0 to %d", info.name,
                info.length - 1);
            return POISON_TYPE;
        }
    }
    if (arity == 2) {
        if (self.check_expr(context, (ExprId)args[1], info.element) == POISON_TYPE) return POISON_TYPE;
        if (!self.convert(context, (ExprId)args[1], info.element)) return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)function.ordinal;
    facts.function = 1;
    switch (function) {
        case DETERMINANT: return self.types.get(info.element).element;
        case COLUMN:
        case ROW: return info.element;
        default: return matrix;
    }
}

<* `c3sl::outer_product(column, row)`: the matrix whose column `i` is `column * row[i]`, as GLSL `outerProduct`.
   The matrices of C3 are square, so both vectors have the same type. *>
fn TypeId Checker.check_outer_product(&self, Context context, ExprId id, uint[] args, SourceSpan span) {
    ExprId[]? values = self.math_values(context, args);
    if (catch values) return POISON_TYPE;
    if (values.len != 2) {
        self.error(span, "'outer_product' takes 2 arguments");
        return POISON_TYPE;
    }
    TypeId[2] types;
    foreach (index, value : values) {
        types[index] = self.check_expr(context, value);
        if (types[index] == POISON_TYPE) return POISON_TYPE;
        self.convert(context, value, types[index]);
    }
    TypeId vector = self.types.flat(types[0]);
    TypeId scalar = self.types.scalar_of(vector);
    if (!self.types.is_vector(vector) || (scalar != FLOAT_TYPE && scalar != DOUBLE_TYPE)
        || self.types.flat(types[1]) != vector) {
        self.error(span, "'outer_product' needs two vectors of the same length of float or double, not '%s' and '%s'",
            self.types.name(types[0]), self.types.name(types[1]));
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)MathFunction.OUTER_PRODUCT.ordinal;
    return self.types.matrix(scalar, self.types.get(vector).length);
}

<* `c3sl::inverse(m)`: the inverse of a matrix, as GLSL `inverse`. The result is not defined when the
   determinant is zero. *>
fn TypeId Checker.check_inverse(&self, Context context, ExprId id, uint[] args, SourceSpan span) {
    ExprId[]? values = self.math_values(context, args);
    if (catch values) return POISON_TYPE;
    if (values.len != 1) {
        self.error(span, "'inverse' takes 1 argument");
        return POISON_TYPE;
    }
    TypeId type = self.check_expr(context, values[0]);
    if (type == POISON_TYPE) return POISON_TYPE;
    if (self.types.kind(self.types.flat(type)) != MATRIX) {
        self.error(self.expr_span(context.file, values[0]), "'inverse' needs a matrix, not '%s'",
            self.types.name(type));
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)MathFunction.INVERSE.ordinal;
    return self.types.flat(type);
}
