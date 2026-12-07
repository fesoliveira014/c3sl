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
    SINH,
    COSH,
    TANH,
    ASINH,
    ACOSH,
    ATANH,
    ATAN2,
    DEG_TO_RAD,
    RAD_TO_DEG,
    HYPOT,
    SQR,
    SELECT,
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
    OUTER_PRODUCT,
    INVERSE_SQRT,
    MOD,
    REFRACT,
    CLZ,
    CTZ,
    FIND_MSB,
    FIND_LSB,
    REVERSE,
    BITCAST,
    IS_NAN,
    IS_INF,
    IS_FINITE,
    OR,
    AND,
    PACK_HALF_2X16,
    PACK_UNORM_2X16,
    PACK_SNORM_2X16,
    PACK_UNORM_4X8,
    PACK_SNORM_4X8,
    UNPACK_HALF_2X16,
    UNPACK_UNORM_2X16,
    UNPACK_SNORM_2X16,
    UNPACK_UNORM_4X8,
    UNPACK_SNORM_4X8,
}

<* The number of arguments of a function, the receiver of a method included. *>
fn uint MathFunction.arity(self) {
    switch (self) {
        case POW:
        case MOD:
        case MIN:
        case MAX:
        case STEP:
        case LOG:
        case ATAN2:
        case HYPOT:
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
        case REFRACT:
        case SELECT:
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
        case CLZ:
        case CTZ:
        case REVERSE:
        case SELECT:
        case COMP_LT:
        case COMP_LE:
        case COMP_EQ:
        case COMP_GT:
        case COMP_GE:
        case COMP_NE:
            return true;
        default:
            return false;
    }
}

<* True when the GLSL.std.450 instruction of the function takes 16-bit and 32-bit floats only. spirv-val
   rejects a `double` operand of these instructions. *>
fn bool MathFunction.float32_only(self) {
    switch (self) {
        case SIN:
        case COS:
        case TAN:
        case ASIN:
        case ACOS:
        case ATAN:
        case EXP:
        case EXP2:
        case LN:
        case LOG2:
        case LOG:
        case POW:
        case SINH:
        case COSH:
        case TANH:
        case ASINH:
        case ACOSH:
        case ATANH:
        case ATAN2:
            return true;
        default:
            return false;
    }
}

<* True when the instruction of the function takes 32-bit integers only. `OpBitCount` and `OpBitReverse` have
   no other width in Vulkan without `maintenance9` (VUID-RuntimeSpirv-None-10824), and `FindUMsb` and
   `FindILsb` have none in GLSL.std.450. *>
fn bool MathFunction.int32_only(self) => self == POPCOUNT || self == CLZ || self == CTZ || self == REVERSE;

<* True when the C3 macro takes a scalar only. *>
fn bool MathFunction.scalar_only(self) {
    switch (self) {
        case ASINH:
        case ACOSH:
        case ATANH:
        case ATAN2:
            return true;
        default:
            return false;
    }
}

<* True when the file imports the module `name`, such as `std::math`, or all of `std`. *>
fn bool Checker.imports_std(&self, uint file, String name) {
    SyntaxTree* tree = self.tree(file);
    foreach (&item : tree.imports) {
        String path = tree.name_text(item.path);
        if (path == "std" || path == name) return true;
    }
    return false;
}

<* The `std::math` function that a call of `name` is, such as `math::sin`, or `bits::reverse`. False for another
   name. *>
fn bool Checker.math_named(&self, Context context, Name name, MathFunction* function) {
    SyntaxTree* tree = self.tree(context.file);
    String text = tree.name_text(name);
    if (text == "bits::reverse" || text == "std::bits::reverse") {
        *function = REVERSE;
        return self.imports_std(context.file, "std::bits");
    }
    if (!text.starts_with("math::") && !text.starts_with("std::math::")) return false;
    if (!self.imports_std(context.file, "std::math")) return false;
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
        case "sinh": *function = SINH;
        case "cosh": *function = COSH;
        case "tanh": *function = TANH;
        case "asinh": *function = ASINH;
        case "acosh": *function = ACOSH;
        case "atanh": *function = ATANH;
        case "atan2": *function = ATAN2;
        case "deg_to_rad": *function = DEG_TO_RAD;
        case "rad_to_deg": *function = RAD_TO_DEG;
        case "hypot": *function = HYPOT;
        case "sqr": *function = SQR;
        case "select": *function = SELECT;
        default: return float_test_named(tree.text(name.last), function);
    }
    return true;
}

<* The support library function `name` that has the argument rules of the `std::math` functions, such as
   `c3sl::fract`. *>
fn bool c3sl_math_named(String name, MathFunction* function) {
    switch (name) {
        case "fract": *function = FRACT;
        case "inverse_sqrt": *function = INVERSE_SQRT;
        case "mod": *function = MOD;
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
        case "refract": *function = REFRACT;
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
        case "clz": *function = CLZ;
        case "ctz": *function = CTZ;
        default: return false;
    }
    return true;
}

<* Check a call of a math function. `values` holds the argument expressions; for a method, the receiver is
   the first. All arguments get the type of the main argument: the receiver, `x` of `step` and `smoothstep`,
   `then_value` of `select`, or the first argument. `lerp` takes a scalar amount, `refract` a scalar ratio, and
   `select` a mask of bool.
   A method passes the type of its receiver, which is checked already. *>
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
    usz main = function == STEP || function == SMOOTHSTEP ? values.len - 1 : function == SELECT ? 1 : 0;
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
    if (function.int32_only() && (kind != INTEGER || self.types.get(scalar).size != 4)) {
        self.error(main_span, "c3sl has '%s' for 32-bit integers only, not for '%s'", name, self.types.name(type));
        return POISON_TYPE;
    }
    if (function.float32_only() && kind == FLOAT && self.types.get(scalar).size == 8) {
        self.error(
            main_span, "c3sl has '%s' for float only, not '%s': its GLSL.std.450 instruction takes no 64-bit float",
            name, self.types.name(type));
        return POISON_TYPE;
    }
    if (function.scalar_only() && vector) {
        self.error(main_span, "'%s' takes a scalar, as in C3, not '%s'", name, self.types.name(type));
        return POISON_TYPE;
    }
    if (function == SELECT) return self.check_select(context, id, values, type, span);
    bool needs_vector = function == DOT || function == LENGTH || function == DISTANCE || function == NORMALIZE ||
        function == REFLECT || function == REFRACT || function == CROSS || function == SUM || function == PRODUCT ||
        function == MIN_ELEMENT || function == MAX_ELEMENT || function >= COMP_LT && function <= COMP_NE;
    if (method && needs_vector && !vector) {
        self.error(
            main_span, "'%s' is a method of a vector, not of '%s'", name, self.types.name(type));
        return POISON_TYPE;
    }
    if ((function == CROSS || function == REFRACT) && self.types.get(flat).length != 3) {
        self.error(main_span, "c3sl has '%s' for 3-element vectors only", name);
        return POISON_TYPE;
    }
    foreach (index, value : values) {
        if ((usz)index == main) {
            self.convert(context, value, type);
            continue;
        }
        if (function == ATAN2) {
            // C3 calls atan2f only when both arguments are float; otherwise the result is a double.
            TypeId second = self.check_expr(context, value);
            if (second == POISON_TYPE) return POISON_TYPE;
            if (self.types.flat(second) != FLOAT_TYPE) {
                self.error(
                    self.expr_span(context.file, value), "'atan2' of a float and a '%s' gives a double in C3, and "
                    "GLSL.std.450 Atan2 takes no 64-bit float; give both arguments the type 'float'",
                    self.types.name(second));
                return POISON_TYPE;
            }
            self.convert(context, value, second);
            continue;
        }
        TypeId target = (function == LERP || function == REFRACT) && index == 2 ? scalar : type;
        if (self.check_expr(context, value, target) == POISON_TYPE) return POISON_TYPE;
        bool widen = function == POW || function == MOD || function == STEP || function == SMOOTHSTEP;
        if (!self.convert(context, value, target, widen: widen)) return POISON_TYPE;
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
        case CLZ:
        case CTZ:
            if (vector) {
                self.error(main_span, "c3sl has '%s' for a scalar integer only", name);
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

<* `math::select(mask, then_value, else_value)`: as in C3, the values are vectors of the same type, and the
   mask is a vector of bool with the same length. `type` is the type of `then_value`, which is checked. *>
fn TypeId Checker.check_select(&self, Context context, ExprId id, ExprId[] values, TypeId type, SourceSpan span) {
    TypeId flat = self.types.flat(type);
    if (self.types.kind(flat) != VECTOR) {
        self.error(self.expr_span(context.file, values[1]), "'select' needs vectors, not '%s'", self.types.name(type));
        return POISON_TYPE;
    }
    self.convert(context, values[1], type);
    TypeId mask_type = self.types.vector(BOOL_TYPE, self.types.get(flat).length);
    TypeId mask = self.check_expr(context, values[0]);
    if (mask == POISON_TYPE) return POISON_TYPE;
    if (self.types.flat(mask) != mask_type) {
        self.error(
            self.expr_span(context.file, values[0]), "the mask of 'select' must be '%s', not '%s'",
            self.types.name(mask_type), self.types.name(mask));
        return POISON_TYPE;
    }
    self.convert(context, values[0], mask);
    TypeId other = self.check_expr(context, values[2], type);
    if (other == POISON_TYPE) return POISON_TYPE;
    if (other != type) {
        self.error(
            self.expr_span(context.file, values[2]), "the values of 'select' must have the same type, as in C3: "
            "'%s' and '%s'", self.types.name(type), self.types.name(other));
        return POISON_TYPE;
    }
    self.convert(context, values[2], type);
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)MathFunction.SELECT.ordinal;
    facts.function = 0;
    return type;
}

<* The test `is_nan`, `is_inf`, or `is_finite`. False for another name. *>
fn bool float_test_named(String name, MathFunction* function) {
    switch (name) {
        case "is_nan": *function = IS_NAN;
        case "is_inf": *function = IS_INF;
        case "is_finite": *function = IS_FINITE;
        default: return false;
    }
    return true;
}

<* `math::is_nan(x)` of a float, which gives a bool, or, with `vector`, `c3sl::is_nan(v)` of a vector of float,
   which gives a bool for each element. `is_inf` and `is_finite` are the same. *>
fn TypeId Checker.check_float_test(
    &self, Context context, ExprId id, MathFunction function, uint[] args, bool vector, SourceSpan span
) {
    String name = string::tformat("%s", function).to_lower_tcopy();
    ExprId[]? values = self.math_values(context, args);
    if (catch values) return POISON_TYPE;
    if (values.len != 1) {
        self.error(span, "'%s' takes 1 argument", name);
        return POISON_TYPE;
    }
    TypeId type = self.check_expr(context, values[0]);
    if (type == POISON_TYPE) return POISON_TYPE;
    TypeId flat = self.types.flat(type);
    if (!self.types.is_float(self.types.scalar_of(flat)) || self.types.is_vector(flat) != vector) {
        self.error(
            self.expr_span(context.file, values[0]), "'%s::%s' needs a %s, not '%s'; '%s::%s' takes a %s",
            vector ? "c3sl" : "math", name, vector ? "vector of float" : "float", self.types.name(type),
            vector ? "math" : "c3sl", name, vector ? "float" : "vector of float");
        return POISON_TYPE;
    }
    self.convert(context, values[0], type);
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)function.ordinal;
    return vector ? self.types.vector(BOOL_TYPE, self.types.get(flat).length) : BOOL_TYPE;
}

<* The pack or unpack function `name` of the support library. False for another name. *>
fn bool pack_named(String name, MathFunction* function) {
    switch (name) {
        case "pack_half_2x16": *function = PACK_HALF_2X16;
        case "pack_unorm_2x16": *function = PACK_UNORM_2X16;
        case "pack_snorm_2x16": *function = PACK_SNORM_2X16;
        case "pack_unorm_4x8": *function = PACK_UNORM_4X8;
        case "pack_snorm_4x8": *function = PACK_SNORM_4X8;
        case "unpack_half_2x16": *function = UNPACK_HALF_2X16;
        case "unpack_unorm_2x16": *function = UNPACK_UNORM_2X16;
        case "unpack_snorm_2x16": *function = UNPACK_SNORM_2X16;
        case "unpack_unorm_4x8": *function = UNPACK_UNORM_4X8;
        case "unpack_snorm_4x8": *function = UNPACK_SNORM_4X8;
        default: return false;
    }
    return true;
}

<* A function that packs a vector of float into a `uint`, or unpacks a `uint`. *>
fn TypeId Checker.check_pack(&self, Context context, ExprId id, MathFunction function, uint[] args, SourceSpan span) {
    ExprId[]? values = self.math_values(context, args);
    if (catch values) return POISON_TYPE;
    String name = string::tformat("%s", function).to_lower_tcopy();
    if (values.len != 1) {
        self.error(span, "'%s' takes 1 argument", name);
        return POISON_TYPE;
    }
    TypeId vector = self.types.vector(FLOAT_TYPE, name.ends_with("4x8") ? 4 : 2);
    bool unpack = name.starts_with("unpack");
    TypeId param = unpack ? UINT_TYPE : vector;
    if (self.check_expr(context, values[0], param) == POISON_TYPE) return POISON_TYPE;
    if (!self.convert(context, values[0], param)) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)function.ordinal;
    return unpack ? vector : UINT_TYPE;
}

<* `mask.or()` or `mask.and()` of a vector of bool: true when one element is true, or when all are, as in C3. *>
fn TypeId Checker.check_mask_method(
    &self, Context context, ExprId id, MathFunction function, uint[] args, TypeId receiver, SourceSpan span
) {
    String name = function == OR ? "or" : "and";
    if (self.types.scalar_of(self.types.flat(receiver)) != BOOL_TYPE) {
        self.error(span, "c3sl has '%s' for a vector of bool only, not for '%s'", name, self.types.name(receiver));
        return POISON_TYPE;
    }
    if (args.len != 0) {
        self.error(span, "'%s' takes no arguments", name);
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)function.ordinal;
    facts.function = 1;
    return BOOL_TYPE;
}

<* True when a call of `name` is the C3 macro `bitcast`: the name has no path, and the module does not declare
   it. *>
fn bool Checker.bitcast_named(&self, Context context, Name name) {
    if (self.tree(context.file).name_text(name) != "bitcast") return false;
    uint module_id = self.visible_modules(context.section)[0];
    return !@ok(self.modules[module_id].symbols.get("bitcast"));
}

<* `bitcast(value, Type)`: the bits of a number or a vector of numbers as another type of the same size, as in
   C3. *>
fn TypeId Checker.check_bitcast(&self, Context context, ExprId id, uint[] args, SourceSpan span) {
    ExprId[]? values = self.math_values(context, args);
    if (catch values) return POISON_TYPE;
    if (values.len != 2) {
        self.error(span, "'bitcast' takes 2 arguments: a value and a type");
        return POISON_TYPE;
    }
    Expr target = *self.tree(context.file).expr(values[1]);
    SourceSpan target_span = self.expr_span(context.file, values[1]);
    if (target.kind != TYPE) {
        self.error(target_span, "the second argument of 'bitcast' is a type, as in 'bitcast(x, uint)'");
        return POISON_TYPE;
    }
    TypeId from = self.check_expr(context, values[0]);
    TypeId to = self.resolve_type(context, target.type);
    if (from == POISON_TYPE || to == POISON_TYPE) return POISON_TYPE;
    foreach (index, type : (TypeId[2]){ from, to }) {
        TypeId scalar = self.types.flat(self.types.scalar_of(self.types.flat(type)));
        if (self.types.is_integer(scalar) || self.types.is_float(scalar)) continue;
        self.error(
            index == 0 ? self.expr_span(context.file, values[0]) : target_span,
            "c3sl has 'bitcast' for numbers and vectors of numbers, not for '%s'", self.types.name(type));
        return POISON_TYPE;
    }
    uint from_size = self.types.get(self.types.flat(from)).size;
    uint to_size = self.types.get(self.types.flat(to)).size;
    if (from_size != to_size) {
        self.error(span, "'bitcast' needs two types of the same size: '%s' has %d bytes, and '%s' has %d",
            self.types.name(from), from_size, self.types.name(to), to_size);
        return POISON_TYPE;
    }
    self.convert(context, values[0], from);
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = MATH;
    facts.index = (uint)MathFunction.BITCAST.ordinal;
    return to;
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
