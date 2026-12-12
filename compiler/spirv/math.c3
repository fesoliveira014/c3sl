module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

<* The GLSL.std.450 instruction of a math function for a float, a signed, or an unsigned operand. 0 when
   the function has no such instruction. *>
fn uint glsl_std_instruction(MathFunction function, TypeKind kind, bool signed) {
    bool real = kind == FLOAT;
    switch (function) {
        case SIN: return 13;
        case COS: return 14;
        case TAN: return 15;
        case ASIN: return 16;
        case ACOS: return 17;
        case ATAN: return 18;
        case EXP: return 27;
        case EXP2: return 29;
        case LN: return 28;
        case LOG2: return 30;
        case POW: return 26;
        case SQRT: return 31;
        case INVERSE_SQRT: return 32;
        case ABS: return real ? 4 : 5;
        case SIGN: return real ? 6 : 7;
        case FLOOR: return 8;
        case CEIL: return 9;
        case TRUNC: return 3;
        case ROUND: return 1;
        case ROUNDEVEN: return 2;
        case MIN: return real ? 37 : signed ? 39 : 38;
        case MAX: return real ? 40 : signed ? 42 : 41;
        case CLAMP: return real ? 43 : signed ? 45 : 44;
        case FMA: return 50;
        case SINH: return 19;
        case COSH: return 20;
        case TANH: return 21;
        case ASINH: return 22;
        case ACOSH: return 23;
        case ATANH: return 24;
        case ATAN2: return 25;
        case FRACT: return 10;
        case STEP: return 48;
        case SMOOTHSTEP: return 49;
        case LENGTH: return 66;
        case DISTANCE: return 67;
        case CROSS: return 68;
        case NORMALIZE: return 69;
        case REFLECT: return 71;
        case FIND_LSB: return 73;
        case FIND_MSB: return 75;
        case PACK_SNORM_4X8: return 54;
        case PACK_UNORM_4X8: return 55;
        case PACK_SNORM_2X16: return 56;
        case PACK_UNORM_2X16: return 57;
        case PACK_HALF_2X16: return 58;
        case UNPACK_SNORM_2X16: return 60;
        case UNPACK_UNORM_2X16: return 61;
        case UNPACK_HALF_2X16: return 62;
        case UNPACK_SNORM_4X8: return 63;
        case UNPACK_UNORM_4X8: return 64;
        case DETERMINANT: return 33;
        case INVERSE: return 34;
        default: return 0;
    }
}

<* A MATH instruction: a core instruction such as `OpDot`, or an `OpExtInst` of GLSL.std.450. *>
fn uint Writer.math(&self, Inst* inst, uint[] args) {
    MathFunction function = MathFunction::from_ordinal(inst.a);
    uint result = self.type_id(inst.type);
    List{uint} operands;
    operands.tinit();
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    if (function == BITCAST) {
        // OpBitcast needs two different types. Without shaderInt64, a GPU address is a `uint[<2>]` already.
        bool same = self.type_id(self.function.type_of((ValueId)args[0])) == result;
        return same ? operands[0] : self.op(OP_BITCAST, result, operands.array_view());
    }
    if (function == DOT) return self.op(OP_DOT, result, operands.array_view());
    if (function == POPCOUNT) return self.op(OP_BIT_COUNT, result, operands.array_view());
    if (function == OUTER_PRODUCT) return self.op(OP_OUTER_PRODUCT, result, operands.array_view());
    if (function == MOD) return self.op(OP_F_MOD, result, operands.array_view());
    if (function == REVERSE) return self.op(OP_BIT_REVERSE, result, operands.array_view());
    if (function == IS_NAN) return self.op(OP_IS_NAN, result, operands.array_view());
    if (function == IS_INF) return self.op(OP_IS_INF, result, operands.array_view());
    if (function == OR) return self.op(OP_ANY, result, operands.array_view());
    if (function == AND) return self.op(OP_ALL, result, operands.array_view());
    if (function == TRANSPOSE) return self.op(OP_TRANSPOSE, result, operands.array_view());
    if (function == SELECT) return self.op(OP_SELECT, result, operands.array_view());
    TypeId operand = self.types.scalar_of(self.flat(self.function.type_of((ValueId)args[0])));
    TypeInfo info = *self.types.get(operand);
    uint instruction = glsl_std_instruction(function, info.kind, info.is_signed);
    assert(instruction != 0, "the lowering leaves no other math function");
    if (self.glsl_std == 0) self.glsl_std = self.new_id();
    List{uint} words;
    words.tinit();
    words.push(self.glsl_std);
    words.push(instruction);
    foreach (word : operands) words.push(word);
    return self.op(OP_EXT_INST, result, words.array_view());
}

<* An arithmetic instruction with a matrix as the first operand. `*` is `OpMatrixTimesMatrix`,
   `OpMatrixTimesVector`, or `OpMatrixTimesScalar` by the second operand. `+`, `-`, and negation work on
   each column, because the float instructions take only scalars and vectors. *>
fn uint Writer.matrix_arithmetic(&self, Inst* inst) {
    ir::Function* f = self.function;
    TypeId matrix = self.flat(f.type_of((ValueId)inst.a));
    uint a = self.value((ValueId)inst.a);
    uint result = self.type_id(inst.type);
    if (inst.op == MUL) {
        TypeKind kind = self.types.kind(self.flat(f.type_of((ValueId)inst.b)));
        ushort op = kind == MATRIX ? OP_MATRIX_TIMES_MATRIX : kind == VECTOR ? OP_MATRIX_TIMES_VECTOR
            : OP_MATRIX_TIMES_SCALAR;
        uint product = self.op(op, result, { a, self.value((ValueId)inst.b) });
        if (inst.no_contraction) self.forbid_contraction(product);
        return product;
    }
    TypeInfo info = *self.types.get(matrix);
    uint column_type = self.type_id(info.element);
    uint[4] columns;
    for (uint column = 0; column < info.length; column++) {
        uint left = self.op(OP_COMPOSITE_EXTRACT, column_type, { a, column });
        if (inst.op == NEG) {
            columns[column] = self.op(OP_F_NEGATE, column_type, { left });
            continue;
        }
        uint right = self.op(OP_COMPOSITE_EXTRACT, column_type, { self.value((ValueId)inst.b), column });
        columns[column] = self.op(inst.op == ADD ? OP_F_ADD : OP_F_SUB, column_type, { left, right });
        if (inst.no_contraction) self.forbid_contraction(columns[column]);
    }
    return self.op(OP_COMPOSITE_CONSTRUCT, result, columns[:info.length]);
}

<* `==` or `!=` of two matrices. Two matrices are equal when all their elements are equal, as C3 `==` on the
   element vectors. `!=` is the opposite. *>
fn uint Writer.matrix_comparison(&self, Op op, ValueId a, ValueId b) {
    TypeInfo info = *self.types.get(self.flat(self.function.type_of(a)));
    uint column_type = self.type_id(info.element);
    uint bool_type = self.type_id(check::BOOL_TYPE);
    uint bools = self.type_id(self.types.vector(check::BOOL_TYPE, info.length));
    uint result;
    for (uint column = 0; column < info.length; column++) {
        uint left = self.op(OP_COMPOSITE_EXTRACT, column_type, { self.value(a), column });
        uint right = self.op(OP_COMPOSITE_EXTRACT, column_type, { self.value(b), column });
        uint each = self.op(op == EQ ? OP_F_ORD_EQUAL : OP_F_UNORD_NOT_EQUAL, bools, { left, right });
        uint part = self.op(op == EQ ? OP_ALL : OP_ANY, bool_type, { each });
        result = column == 0 ? part : self.op(op == EQ ? OP_LOGICAL_AND : OP_LOGICAL_OR, bool_type, { result, part });
    }
    return result;
}
