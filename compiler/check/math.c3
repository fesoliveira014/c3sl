module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

<* The functions of the `std::math` subset and of the support library that c3slc implements (language,
   section 13). *>
enum MathFunction {
    SIN,
    COS,
    TAN,
    ASIN,
    ACOS,
    ATAN,
    EXP,
    EXP2,
    LN,
    LOG2,
    LOG,
    POW,
    SQRT,
    ABS,
    SIGN,
    FLOOR,
    CEIL,
    TRUNC,
    ROUND,
    ROUNDEVEN,
    MIN,
    MAX,
    CLAMP,
    FMA,
    FRACT,
    SATURATE,
    STEP,
    SMOOTHSTEP,
    DOT,
    LENGTH,
    DISTANCE,
    NORMALIZE,
    REFLECT,
    CROSS,
    LERP,
    SUM,
    PRODUCT,
    MIN_ELEMENT,
    MAX_ELEMENT,
    COMP_LT,
    COMP_LE,
    COMP_EQ,
    COMP_GT,
    COMP_GE,
    COMP_NE,
    POPCOUNT,
    TRANSPOSE,
    DETERMINANT,
    INVERSE,
    COLUMN,
    ROW,
    SET_COLUMN,
    SET_ROW,
}

<* The number of arguments of a function, the receiver of a method included. *>
fn uint MathFunction.arity(self) {
    switch (self) {
        case POW:
        case MIN:
        case MAX:
        case STEP:
        case LOG:
        case DOT:
        case DISTANCE:
        case REFLECT:
        case CROSS:
        case COMP_LT:
        case COMP_LE:
        case COMP_EQ:
        case COMP_GT:
        case COMP_GE:
        case COMP_NE:
            return 2;
        case CLAMP:
        case FMA:
        case SMOOTHSTEP:
        case LERP:
            return 3;
        default:
            return 1;
    }
}

<* True when the function also takes integers. *>
fn bool MathFunction.takes_integers(self) {
    switch (self) {
        case ABS:
        case SIGN:
        case MIN:
        case MAX:
        case CLAMP:
        case SUM:
        case PRODUCT:
        case MIN_ELEMENT:
        case MAX_ELEMENT:
        case POPCOUNT:
            return true;
        default:
            return false;
    }
}

<* True when the file imports `std::math`, or all of `std`. *>
fn bool Checker.imports_math(&self, uint file) {
    SyntaxTree* tree = self.tree(file);
    foreach (&item : tree.imports) {
        String path = tree.name_text(item.path);
        if (path == "std" || path == "std::math") return true;
    }
    return false;
}

<* The `std::math` function that a call of `name` is, such as `math::sin`. False for another name. *>
fn bool Checker.math_named(&self, Context context, Name name, MathFunction* function) {
    SyntaxTree* tree = self.tree(context.file);
    String text = tree.name_text(name);
    if (!text.starts_with("math::") && !text.starts_with("std::math::")) return false;
    if (!self.imports_math(context.file)) return false;
    switch (tree.text(name.last)) {
        case "sin": *function = SIN;
        case "cos": *function = COS;
        case "tan": *function = TAN;
        case "asin": *function = ASIN;
        case "acos": *function = ACOS;
        case "atan": *function = ATAN;
        case "exp": *function = EXP;
        case "exp2": *function = EXP2;
        case "ln": *function = LN;
        case "log2": *function = LOG2;
        case "log": *function = LOG;
        case "pow": *function = POW;
        case "sqrt": *function = SQRT;
        case "abs": *function = ABS;
        case "sign": *function = SIGN;
        case "floor": *function = FLOOR;
        case "ceil": *function = CEIL;
        case "trunc": *function = TRUNC;
        case "round": *function = ROUND;
        case "roundeven": *function = ROUNDEVEN;
        case "min": *function = MIN;
        case "max": *function = MAX;
        case "clamp": *function = CLAMP;
        case "fma": *function = FMA;
        case "lerp": *function = LERP;
        default: return false;
    }
    return true;
}

<* The support library function `name` (`c3sl::fract`, `saturate`, `step`, `smoothstep`). *>
fn bool c3sl_math_named(String name, MathFunction* function) {
    switch (name) {
        case "fract": *function = FRACT;
        case "saturate": *function = SATURATE;
        case "step": *function = STEP;
        case "smoothstep": *function = SMOOTHSTEP;
        default: return false;
    }
    return true;
}

<* The vector or integer method `name`, such as `v.dot(w)` or `x.popcount()`. *>
fn bool math_method_named(String name, MathFunction* function) {
    switch (name) {
        case "dot": *function = DOT;
        case "length": *function = LENGTH;
        case "distance": *function = DISTANCE;
        case "normalize": *function = NORMALIZE;
        case "reflect": *function = REFLECT;
        case "cross": *function = CROSS;
        case "lerp": *function = LERP;
        case "sum": *function = SUM;
        case "product": *function = PRODUCT;
        case "min": *function = MIN_ELEMENT;
        case "max": *function = MAX_ELEMENT;
        case "comp_lt": *function = COMP_LT;
        case "comp_le": *function = COMP_LE;
        case "comp_eq": *function = COMP_EQ;
        case "comp_gt": *function = COMP_GT;
        case "comp_ge": *function = COMP_GE;
        case "comp_ne": *function = COMP_NE;
        case "popcount": *function = POPCOUNT;
        default: return false;
    }
    return true;
}

<* Check a call of a math function. `values` holds the argument expressions; for a method, the receiver is
   the first. All arguments get the type of the main argument: the receiver, `x` of `step` and `smoothstep`,
   or the first argument. `lerp` takes a scalar amount. A method passes the type of its receiver, which
   is checked already. *>
fn TypeId Checker.check_math(
    &self, Context context, ExprId id, MathFunction function, ExprId[] values, TypeId receiver, SourceSpan span
) {
    bool method = receiver != POISON_TYPE;
    String name = function == MIN_ELEMENT ? "min" : function == MAX_ELEMENT ? "max"
        : string::tformat("%s", function).to_lower_tcopy();
    if (values.len != function.arity()) {
        self.error(span, "'%s' takes %d arguments", name, function.arity() - (method ? 1 : 0));
        return POISON_TYPE;
    }
    usz main = function == STEP || function == SMOOTHSTEP ? values.len - 1 : 0;
    TypeId type = method ? receiver : self.check_expr(context, values[main]);
    if (type == POISON_TYPE) return POISON_TYPE;
    TypeId flat = self.types.flat(type);
    TypeId scalar = self.types.scalar_of(flat);
    TypeKind kind = self.types.kind(scalar);
    bool vector = self.types.kind(flat) == VECTOR;
    SourceSpan main_span = self.expr_span(context.file, values[main]);
    if (kind != FLOAT && !(kind == INTEGER && function.takes_integers())) {
        self.error(
            main_span, "'%s' needs a float or a vector of float, not '%s'", name,
            self.types.name(type));
        return POISON_TYPE;
    }
    if (function == POPCOUNT && kind != INTEGER) {
        self.error(main_span, "'popcount' needs an integer, not '%s'", self.types.name(type));
        return POISON_TYPE;
    }
    bool needs_vector = function == DOT || function == LENGTH || function == DISTANCE || function == NORMALIZE ||
        function == REFLECT || function == CROSS || function == SUM || function == PRODUCT ||
        function == MIN_ELEMENT || function == MAX_ELEMENT || function >= COMP_LT && function <= COMP_NE;
    if (method && needs_vector && !vector) {
        self.error(
            main_span, "'%s' is a method of a vector, not of '%s'", name, self.types.name(type));
        return POISON_TYPE;
    }
    if (function == CROSS && self.types.get(flat).length != 3) {
        self.error(main_span, "c3sl has 'cross' for 3-element vectors only");
        return POISON_TYPE;
    }
    foreach (index, value : values) {
        if ((usz)index == main) {
            self.convert(context, value, type);
            continue;
        }
        TypeId target = function == LERP && index == 2 ? scalar : type;
        if (self.check_expr(context, value, target) == POISON_TYPE) return POISON_TYPE;
        if (!self.convert(context, value, target)) return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)function.ordinal;
    facts.function = method ? 1 : 0;
    switch (function) {
        case DOT:
        case LENGTH:
        case DISTANCE:
        case SUM:
        case PRODUCT:
        case MIN_ELEMENT:
        case MAX_ELEMENT:
            return scalar;
        case POPCOUNT:
            if (vector) {
                self.error(main_span, "c3sl has 'popcount' for a scalar integer only");
                return POISON_TYPE;
            }
            return INT_TYPE;
        case COMP_LT:
        case COMP_LE:
        case COMP_EQ:
        case COMP_GT:
        case COMP_GE:
        case COMP_NE:
            return self.types.vector(BOOL_TYPE, self.types.get(flat).length);
        default:
            return type;
    }
}

<* The argument expressions of a call for a math function. A named argument is an error. *>
fn ExprId[]? Checker.math_values(&self, Context context, uint[] args, ExprId receiver = syntax::NO_EXPR) {
    List{ExprId} values;
    values.tinit();
    if (receiver != syntax::NO_EXPR) values.push(receiver);
    foreach (arg : args) {
        Expr* item = self.tree(context.file).expr((ExprId)arg);
        if (item.kind == NAMED_ARG || item.kind == SPLAT) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
            return FAILED_ARGUMENTS~;
        }
        // The std::math functions are macros, and c3c 0.8.6 rejects an untyped list as a macro argument.
        if (item.kind == INIT_LIST) {
            self.error(
                self.expr_span(context.file, (ExprId)arg),
                "an untyped list cannot be the argument of a math function; give it a type, as in "
                "'(float[<2>]){ 1, 2 }'");
            return FAILED_ARGUMENTS~;
        }
        values.push((ExprId)arg);
    }
    return values.array_view();
}

faultdef FAILED_ARGUMENTS;
