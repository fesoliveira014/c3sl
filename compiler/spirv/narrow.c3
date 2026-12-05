module c3slc::spirv;
import c3slc::check @public, c3slc::ir;

// The 32-bit form of a build without shaderInt64 (language, section 17.6). The checker allows a 64-bit
// value only as a GPU address, so each 64-bit integer of the IR is an address. It is a `uint[<2>]`: the low
// half, then the high half, as in memory.

struct WideConstant {
    ulong bits;
    uint id;
}

<* True when the build writes the 32-bit form and `type` is a 64-bit integer. *>
fn bool Writer.is_wide(&self, TypeId type) {
    if (!self.program.narrow_addresses) return false;
    TypeInfo* info = self.types.get(self.flat(type));
    return info.kind == INTEGER && info.size == 8;
}

fn uint Writer.halves_type(&self) => self.type_id(self.types.vector(check::UINT_TYPE, 2));

<* The struct of two `uint` values that `OpIAddCarry`, `OpISubBorrow`, and `OpUMulExtended` return. *>
fn uint Writer.pair_type(&self) {
    if (self.pair_struct != 0) return self.pair_struct;
    uint member = self.type_id(check::UINT_TYPE);
    self.pair_struct = self.new_id();
    emit(&self.globals, OP_TYPE_STRUCT, { self.pair_struct, member, member });
    return self.pair_struct;
}

fn uint Writer.wide_constant(&self, ulong bits) {
    foreach (entry : self.wide_constants) {
        if (entry.bits == bits) return entry.id;
    }
    uint low = self.uint_constant((uint)bits);
    uint high = self.uint_constant((uint)(bits >> 32));
    uint id = self.new_id();
    emit(&self.globals, OP_CONSTANT_COMPOSITE, { self.halves_type(), id, low, high });
    self.wide_constants.push({ bits, id });
    return id;
}

fn uint Writer.half(&self, uint value, uint index) {
    return self.op(OP_COMPOSITE_EXTRACT, self.type_id(check::UINT_TYPE), { value, index });
}

fn uint Writer.join_halves(&self, uint low, uint high) {
    return self.op(OP_COMPOSITE_CONSTRUCT, self.halves_type(), { low, high });
}

<* `a + b` or `a - b`: the low halves with their carry or borrow, then the high halves. *>
fn uint Writer.wide_add(&self, Op op, uint a, uint b) {
    uint word = self.type_id(check::UINT_TYPE);
    ushort first = op == ADD ? OP_I_ADD_CARRY : OP_I_SUB_BORROW;
    uint pair = self.op(first, self.pair_type(), { self.half(a, 0), self.half(b, 0) });
    ushort step = op == ADD ? OP_I_ADD : OP_I_SUB;
    uint high = self.op(step, word, { self.half(a, 1), self.half(b, 1) });
    high = self.op(step, word, { high, self.half(pair, 1) });
    return self.join_halves(self.half(pair, 0), high);
}

<* `a * b`, modulo 2^64: the full product of the low halves, plus the two cross products in the high half. *>
fn uint Writer.wide_mul(&self, uint a, uint b) {
    uint word = self.type_id(check::UINT_TYPE);
    uint a_low = self.half(a, 0);
    uint b_low = self.half(b, 0);
    uint pair = self.op(OP_U_MUL_EXTENDED, self.pair_type(), { a_low, b_low });
    uint high = self.half(pair, 1);
    high = self.op(OP_I_ADD, word, { high, self.op(OP_I_MUL, word, { a_low, self.half(b, 1) }) });
    high = self.op(OP_I_ADD, word, { high, self.op(OP_I_MUL, word, { self.half(a, 1), b_low }) });
    return self.join_halves(self.half(pair, 0), high);
}

<* `a == b` or `a != b`: compare both halves. *>
fn uint Writer.wide_compare(&self, Op op, uint a, uint b) {
    uint bools = self.type_id(self.types.vector(check::BOOL_TYPE, 2));
    uint each = self.op(op == EQ ? OP_I_EQUAL : OP_I_NOT_EQUAL, bools, { a, b });
    return self.op(op == EQ ? OP_ALL : OP_ANY, self.type_id(check::BOOL_TYPE), { each });
}

<* Convert between a 64-bit integer and an integer of 32 bits or less: extend with zeros or with the sign bit,
   or keep the low half. *>
fn uint Writer.wide_convert(&self, uint value, TypeId from, TypeId to) {
    uint word = self.type_id(check::UINT_TYPE);
    if (self.is_wide(from)) {
        if (self.is_wide(to)) return value;
        uint low = self.half(value, 0);
        TypeInfo goal = *self.types.get(self.flat(to));
        if (goal.size == 4) return goal.is_signed ? self.op(OP_BITCAST, self.type_id(to), { low }) : low;
        return self.op(OP_U_CONVERT, self.type_id(to), { low });
    }
    TypeInfo source = *self.types.get(self.flat(from));
    if (source.size < 4) {
        TypeId step = source.is_signed ? check::INT_TYPE : check::UINT_TYPE;
        value = self.op(source.is_signed ? OP_S_CONVERT : OP_U_CONVERT, self.type_id(step), { value });
    }
    if (!source.is_signed) return self.join_halves(value, self.uint_constant(0));
    uint signed = self.type_id(check::INT_TYPE);
    uint sign = self.op(OP_SHIFT_RIGHT_ARITHMETIC, signed, { value, self.uint_constant(31) });
    return self.join_halves(self.op(OP_BITCAST, word, { value }), self.op(OP_BITCAST, word, { sign }));
}

<* A pointer of the type `type` to the GPU address `address`: `OpConvertUToPtr`, or `OpBitcast` from the halves
   in the 32-bit form. SPIR-V allows a bitcast between a pointer and an integer vector from version 1.5. *>
fn uint Writer.address_pointer(&self, uint type, uint address) {
    return self.op(self.program.narrow_addresses ? OP_BITCAST : OP_CONVERT_U_TO_PTR, type, { address });
}
