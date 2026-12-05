module c3slc::check;
import c3slc::syntax @public;

<* The VkSubgroupFeatureFlagBits values of the groups of subgroup operations (vulkan_core.h). The generated
   binding holds them for each entry point, so `gpu.c3l` can compare them with the `supportedOperations` of
   the device (language, section 16.6). *>
const uint SUBGROUP_BASIC = 0x1;
const uint SUBGROUP_VOTE = 0x2;
const uint SUBGROUP_ARITHMETIC = 0x4;
const uint SUBGROUP_BALLOT = 0x8;
const uint SUBGROUP_SHUFFLE = 0x10;
const uint SUBGROUP_SHUFFLE_RELATIVE = 0x20;
const uint SUBGROUP_CLUSTERED = 0x40;
const uint SUBGROUP_QUAD = 0x80;
const uint SUBGROUP_ROTATE = 0x200;
const uint SUBGROUP_ROTATE_CLUSTERED = 0x400;

<* The SPIR-V GroupOperation of an arithmetic operation, and of a ballot bit count. *>
const uint SUBGROUP_REDUCE = 0;
const uint SUBGROUP_INCLUSIVE = 1;
const uint SUBGROUP_EXCLUSIVE = 2;
const uint SUBGROUP_CLUSTERED_REDUCE = 3;

<* The subgroup functions of the support library (language, sections 16.6 and 17.5). An arithmetic function and
   a ballot bit count also have a form: SUBGROUP_REDUCE, SUBGROUP_INCLUSIVE, SUBGROUP_EXCLUSIVE, or
   SUBGROUP_CLUSTERED_REDUCE. ROTATE has SUBGROUP_REDUCE, or SUBGROUP_CLUSTERED_REDUCE for the clustered
   rotate. *>
enum SubgroupFunction {
    ELECT,
    ALL,
    ANY,
    ALL_EQUAL,
    ADD,
    MUL,
    MIN,
    MAX,
    AND,
    OR,
    XOR,
    BROADCAST,
    BROADCAST_FIRST,
    BALLOT,
    INVERSE_BALLOT,
    BALLOT_BIT_EXTRACT,
    BALLOT_BIT_COUNT,
    BALLOT_FIND_LSB,
    BALLOT_FIND_MSB,
    SHUFFLE,
    SHUFFLE_XOR,
    SHUFFLE_UP,
    SHUFFLE_DOWN,
    QUAD_BROADCAST,
    QUAD_SWAP_HORIZONTAL,
    QUAD_SWAP_VERTICAL,
    QUAD_SWAP_DIAGONAL,
    ROTATE,
}

<* The function and the form of the support library name `name`, such as `subgroup_exclusive_add`. False for
   another name. *>
fn bool subgroup_named(String name, SubgroupFunction* function, uint* form) {
    if (!name.starts_with("subgroup_")) return false;
    String rest = name["subgroup_".len..];
    *form = SUBGROUP_REDUCE;
    if (rest.starts_with("inclusive_")) {
        *form = SUBGROUP_INCLUSIVE;
        rest = rest["inclusive_".len..];
    } else if (rest.starts_with("exclusive_")) {
        *form = SUBGROUP_EXCLUSIVE;
        rest = rest["exclusive_".len..];
    } else if (rest.starts_with("clustered_")) {
        *form = SUBGROUP_CLUSTERED_REDUCE;
        rest = rest["clustered_".len..];
    }
    switch (rest) {
        case "add": *function = ADD;
        case "mul": *function = MUL;
        case "min": *function = MIN;
        case "max": *function = MAX;
        case "and": *function = AND;
        case "or": *function = OR;
        case "xor": *function = XOR;
        case "rotate":
            if (*form == SUBGROUP_INCLUSIVE || *form == SUBGROUP_EXCLUSIVE) return false;
            *function = ROTATE;
        default:
            if (*form != SUBGROUP_REDUCE) return false;
            switch (rest) {
                case "elect": *function = ELECT;
                case "all": *function = ALL;
                case "any": *function = ANY;
                case "all_equal": *function = ALL_EQUAL;
                case "broadcast": *function = BROADCAST;
                case "broadcast_first": *function = BROADCAST_FIRST;
                case "ballot": *function = BALLOT;
                case "inverse_ballot": *function = INVERSE_BALLOT;
                case "ballot_bit_extract": *function = BALLOT_BIT_EXTRACT;
                case "ballot_bit_count": *function = BALLOT_BIT_COUNT;
                case "ballot_inclusive_bit_count":
                    *function = BALLOT_BIT_COUNT;
                    *form = SUBGROUP_INCLUSIVE;
                case "ballot_exclusive_bit_count":
                    *function = BALLOT_BIT_COUNT;
                    *form = SUBGROUP_EXCLUSIVE;
                case "ballot_find_lsb": *function = BALLOT_FIND_LSB;
                case "ballot_find_msb": *function = BALLOT_FIND_MSB;
                case "shuffle": *function = SHUFFLE;
                case "shuffle_xor": *function = SHUFFLE_XOR;
                case "shuffle_up": *function = SHUFFLE_UP;
                case "shuffle_down": *function = SHUFFLE_DOWN;
                case "quad_broadcast": *function = QUAD_BROADCAST;
                case "quad_swap_horizontal": *function = QUAD_SWAP_HORIZONTAL;
                case "quad_swap_vertical": *function = QUAD_SWAP_VERTICAL;
                case "quad_swap_diagonal": *function = QUAD_SWAP_DIAGONAL;
                default: return false;
            }
    }
    return true;
}

<* The group of a subgroup function: one SUBGROUP_* bit, or two for the clustered rotate, which also needs
   SUBGROUP_ROTATE. Each group also needs SUBGROUP_BASIC. *>
fn uint subgroup_group(SubgroupFunction function, uint form) {
    switch (function) {
        case ELECT:
            return SUBGROUP_BASIC;
        case ALL:
        case ANY:
        case ALL_EQUAL:
            return SUBGROUP_VOTE;
        case ADD:
        case MUL:
        case MIN:
        case MAX:
        case AND:
        case OR:
        case XOR:
            return form == SUBGROUP_CLUSTERED_REDUCE ? SUBGROUP_CLUSTERED : SUBGROUP_ARITHMETIC;
        case SHUFFLE:
        case SHUFFLE_XOR:
            return SUBGROUP_SHUFFLE;
        case SHUFFLE_UP:
        case SHUFFLE_DOWN:
            return SUBGROUP_SHUFFLE_RELATIVE;
        case QUAD_BROADCAST:
        case QUAD_SWAP_HORIZONTAL:
        case QUAD_SWAP_VERTICAL:
        case QUAD_SWAP_DIAGONAL:
            return SUBGROUP_QUAD;
        case ROTATE:
            return form == SUBGROUP_CLUSTERED_REDUCE ? SUBGROUP_ROTATE | SUBGROUP_ROTATE_CLUSTERED : SUBGROUP_ROTATE;
        default:
            return SUBGROUP_BALLOT;
    }
}

<* Check a call of a subgroup function. A value is a scalar or a vector of `int`, `uint`, `float`, or `bool`;
   the arithmetic functions take numbers, and `and`, `or`, and `xor` take integers or `bool`. A ballot is a
   `uint[<4>]`. The cluster size of a clustered function is a constant power of two. *>
fn TypeId Checker.check_subgroup(
    &self,
    Context context,
    ExprId id,
    String name,
    SubgroupFunction function,
    uint form,
    uint[] args,
    SourceSpan span,
) {
    TypeId ballot = self.types.vector(UINT_TYPE, 4);
    uint count = 1;
    switch (function) {
        case ELECT:
            count = 0;
        case BROADCAST:
        case BALLOT_BIT_EXTRACT:
        case SHUFFLE:
        case SHUFFLE_XOR:
        case SHUFFLE_UP:
        case SHUFFLE_DOWN:
        case QUAD_BROADCAST:
            count = 2;
        case ROTATE:
            count = form == SUBGROUP_CLUSTERED_REDUCE ? 3 : 2;
        default:
            if (form == SUBGROUP_CLUSTERED_REDUCE) count = 2;
    }
    if (args.len != count) {
        self.error(span, "'%s' takes %d arguments", name, count);
        return POISON_TYPE;
    }
    foreach (arg : args) {
        ExprKind kind = self.tree(context.file).expr((ExprId)arg).kind;
        if (kind == NAMED_ARG || kind == SPLAT) {
            self.error(self.expr_span(context.file, (ExprId)arg), "c3sl does not support named arguments here");
            return POISON_TYPE;
        }
    }
    TypeId result = BOOL_TYPE;
    if (count > 0) {
        ExprId value = self.arg_value(context.file, (ExprId)args[0]);
        switch (function) {
            case ALL:
            case ANY:
            case BALLOT:
                if (!self.check_typed_arg(context, value, BOOL_TYPE)) return POISON_TYPE;
                result = function == BALLOT ? ballot : BOOL_TYPE;
            case INVERSE_BALLOT:
            case BALLOT_BIT_EXTRACT:
            case BALLOT_BIT_COUNT:
            case BALLOT_FIND_LSB:
            case BALLOT_FIND_MSB:
                if (!self.check_typed_arg(context, value, ballot)) return POISON_TYPE;
                result = function == INVERSE_BALLOT || function == BALLOT_BIT_EXTRACT ? BOOL_TYPE : UINT_TYPE;
            default:
                TypeId type = self.check_expr(context, value);
                if (type == POISON_TYPE) return POISON_TYPE;
                TypeId scalar = self.types.flat(self.types.scalar_of(self.types.flat(type)));
                bool number = scalar == INT_TYPE || scalar == UINT_TYPE || scalar == FLOAT_TYPE;
                bool allowed = number || scalar == BOOL_TYPE;
                if (function == ADD || function == MUL || function == MIN || function == MAX) allowed = number;
                if (function == AND || function == OR || function == XOR) allowed = scalar != FLOAT_TYPE && allowed;
                if (!allowed) {
                    self.error(
                        self.expr_span(context.file, value), "'%s' cannot take '%s': c3sl has subgroup operations "
                        "on scalars and vectors of 'int', 'uint', 'float', and 'bool' (language, section 16.6)",
                        name, self.types.name(type));
                    return POISON_TYPE;
                }
                self.convert(context, value, type);
                result = function == ALL_EQUAL ? BOOL_TYPE : type;
        }
    }
    for (uint i = 1; i < count; i++) {
        ExprId arg = self.arg_value(context.file, (ExprId)args[i]);
        if (!self.check_typed_arg(context, arg, UINT_TYPE)) return POISON_TYPE;
        ConstValue* constant = self.constant_of(context.file, arg);
        if (form == SUBGROUP_CLUSTERED_REDUCE && i == count - 1) {
            if (!constant || constant.integer < 1 || (constant.integer & (constant.integer - 1)) != 0) {
                self.error(self.expr_span(context.file, arg), "the cluster size must be a constant power of two");
                return POISON_TYPE;
            }
        }
        if (function == QUAD_BROADCAST && constant && constant.integer > 3) {
            self.error(self.expr_span(context.file, arg), "a quad has the indices 0 to 3");
            return POISON_TYPE;
        }
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = SUBGROUP;
    facts.index = (uint)function.ordinal | form << 8;
    return result;
}

<* Check an argument that has a fixed type, with an implicit conversion, as for a typed macro parameter. *>
fn bool Checker.check_typed_arg(&self, Context context, ExprId value, TypeId type) {
    if (self.check_expr(context, value, type) == POISON_TYPE) return false;
    return self.convert(context, value, type);
}
