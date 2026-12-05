module c3slc::check;
import c3slc::syntax @public;

// The rules of a build without shaderInt64 (language, section 17.6). The SPIR-V of that build has no 64-bit
// integer type, so the only 64-bit values are GPU addresses, which the writer computes in two 32-bit halves.

const String WITHOUT_INT64 = "the device feature shaderInt64; this build leaves it out "
    "(--without shaderInt64; language, section 17.6)";

<* True when `type` is a 64-bit integer, or a vector of them. *>
fn bool Checker.is_wide(&self, TypeId type) {
    TypeId scalar = self.types.flat(self.types.scalar_of(self.types.flat(type)));
    return scalar == LONG_TYPE || scalar == ULONG_TYPE;
}

<* True when `type` holds a vector of 64-bit integers, which the 32-bit form cannot represent. *>
fn bool Checker.has_wide_vector(&self, TypeId type) {
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    switch (info.kind) {
        case VECTOR:
            return self.is_wide(info.element);
        case ARRAY:
            return self.has_wide_vector(info.element);
        case STRUCT:
            if (info.is_gpu_ptr) return false;
            foreach (member : self.types.members_of(flat)) {
                if (self.has_wide_vector(member.type)) return true;
            }
            return false;
        default:
            return false;
    }
}

<* Check a local or module variable of the type `type`: a 64-bit integer, or an array of them, is an error
   unless it is a `GpuAddress`. True when the variable is allowed. *>
fn bool Checker.check_narrow_variable(&self, TypeId type, SourceSpan span) {
    if (!self.without_int64) return true;
    TypeId element = self.types.flat(type);
    while (self.types.kind(element) == ARRAY) element = self.types.flat(self.types.get(element).element);
    TypeId declared = type;
    while (self.types.kind(declared) == ARRAY) declared = self.types.get(declared).element;
    if (self.has_wide_vector(type) || (self.is_wide(element) && !self.types.get(declared).is_gpu_address)) {
        self.error(span, "a variable of the type '%s' holds a 64-bit integer, which needs %s", self.types.name(type),
            WITHOUT_INT64);
        return false;
    }
    return true;
}

<* Check the expression `id` of the type `type` in a build without shaderInt64. A constant is allowed. A
   64-bit value must be a `GpuAddress`, and the operations on it are `+` and `-`, `==` and `!=`, and a
   conversion from an integer of 32 bits or less. True when the expression is allowed. *>
fn bool Checker.check_narrow(&self, Context context, ExprId id, Expr expr, TypeId type) {
    if (self.facts(context.file, id).constant != 0) return true;
    SourceSpan span = self.expr_span(context.file, id);
    if (self.has_wide_vector(type)) {
        self.error(span, "'%s' holds a vector of 64-bit integers, which needs %s", self.types.name(type), WITHOUT_INT64);
        return false;
    }
    if (self.is_wide(type) && !self.types.get(type).is_gpu_address) {
        self.error(span, "'%s' is a 64-bit integer, which needs %s", self.types.name(type), WITHOUT_INT64);
        return false;
    }
    switch (expr.kind) {
        case BINARY:
            bool wide = self.is_wide(self.facts(context.file, expr.a).type)
                || self.is_wide(self.facts(context.file, expr.b).type);
            if (!wide) return true;
            switch (expr.op) {
                case PLUS:
                case MINUS:
                case EQUAL:
                case NOT_EQUAL:
                    return true;
                default:
                    break;
            }
        case ASSIGN:
            if (!self.is_wide(type)) return true;
            switch (expr.op) {
                case ASSIGN:
                case PLUS_ASSIGN:
                case MINUS_ASSIGN:
                    return true;
                default:
                    break;
            }
        case UNARY:
            if (!self.is_wide(type) || expr.op == PLUS_PLUS || expr.op == MINUS_MINUS || expr.op == PLUS) {
                return true;
            }
        case CAST:
            TypeId from = self.facts(context.file, expr.a).type;
            if (self.is_wide(from) == self.is_wide(type)) return true;
            TypeId flat = self.types.flat(from);
            if (self.is_wide(type) && self.types.is_integer(flat) && self.types.get(flat).size <= 4) return true;
            self.error(span, "a conversion from '%s' to '%s' needs %s",
                self.types.name(from), self.types.name(type), WITHOUT_INT64);
            return false;
        default:
            return true;
    }
    self.error(
        span, "'%s' on a GPU address needs %s; without it, a GPU address has '+', '-', '==', and '!='",
        self.tree(context.file).text(expr.token), WITHOUT_INT64);
    return false;
}
