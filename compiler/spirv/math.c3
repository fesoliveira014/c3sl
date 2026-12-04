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
        case FRACT: return 10;
        case STEP: return 48;
        case SMOOTHSTEP: return 49;
        case LENGTH: return 66;
        case DISTANCE: return 67;
        case CROSS: return 68;
        case NORMALIZE: return 69;
        case REFLECT: return 71;
        default: return 0;
    }
}

<* A MATH instruction: `OpDot`, `OpBitCount`, or an `OpExtInst` of GLSL.std.450. *>
fn uint Writer.math(&self, Inst* inst, uint[] args) {
    MathFunction function = MathFunction::from_ordinal(inst.a);
    uint result = self.type_id(inst.type);
    List{uint} operands;
    operands.tinit();
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    if (function == DOT) return self.op(OP_DOT, result, operands.array_view());
    if (function == POPCOUNT) return self.op(OP_BIT_COUNT, result, operands.array_view());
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
