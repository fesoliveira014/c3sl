module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

<* The capability of a group of subgroup operations: a SUBGROUP_* bit of the checker. *>
fn uint subgroup_capability(uint group) {
    switch (group) {
        case check::SUBGROUP_VOTE: return CAPABILITY_GROUP_NON_UNIFORM_VOTE;
        case check::SUBGROUP_ARITHMETIC: return CAPABILITY_GROUP_NON_UNIFORM_ARITHMETIC;
        case check::SUBGROUP_BALLOT: return CAPABILITY_GROUP_NON_UNIFORM_BALLOT;
        case check::SUBGROUP_SHUFFLE: return CAPABILITY_GROUP_NON_UNIFORM_SHUFFLE;
        case check::SUBGROUP_SHUFFLE_RELATIVE: return CAPABILITY_GROUP_NON_UNIFORM_SHUFFLE_RELATIVE;
        case check::SUBGROUP_CLUSTERED: return CAPABILITY_GROUP_NON_UNIFORM_CLUSTERED;
        case check::SUBGROUP_QUAD: return CAPABILITY_GROUP_NON_UNIFORM_QUAD;
        default: return CAPABILITY_GROUP_NON_UNIFORM;
    }
}

<* `OpGroupNonUniformRotateKHR`, with a cluster size for SUBGROUP_CLUSTERED_REDUCE (language, section 17.5). *>
fn uint Writer.subgroup_rotate(&self, uint form, uint result, uint[] args) {
    self.add_capability(CAPABILITY_GROUP_NON_UNIFORM_ROTATE_KHR);
    self.add_extension("SPV_KHR_subgroup_rotate");
    self.features.shader_subgroup_rotate = true;
    if (form == check::SUBGROUP_CLUSTERED_REDUCE) self.features.shader_subgroup_rotate_clustered = true;
    List{uint} operands;
    operands.tinit();
    operands.push(self.uint_constant(SCOPE_SUBGROUP));
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    return self.op(OP_GROUP_NON_UNIFORM_ROTATE_KHR, result, operands.array_view());
}

<* The instruction of an arithmetic subgroup function for values with the scalar type `scalar`. *>
fn ushort Writer.subgroup_arithmetic(&self, SubgroupFunction function, TypeId scalar) {
    TypeInfo info = *self.types.get(self.flat(scalar));
    bool real = info.kind == FLOAT;
    bool logical = info.kind == BOOL;
    switch (function) {
        case ADD: return real ? OP_GROUP_NON_UNIFORM_F_ADD : OP_GROUP_NON_UNIFORM_I_ADD;
        case MUL: return real ? OP_GROUP_NON_UNIFORM_F_MUL : OP_GROUP_NON_UNIFORM_I_MUL;
        case MIN:
            return real ? OP_GROUP_NON_UNIFORM_F_MIN : info.is_signed ? OP_GROUP_NON_UNIFORM_S_MIN
                : OP_GROUP_NON_UNIFORM_U_MIN;
        case MAX:
            return real ? OP_GROUP_NON_UNIFORM_F_MAX : info.is_signed ? OP_GROUP_NON_UNIFORM_S_MAX
                : OP_GROUP_NON_UNIFORM_U_MAX;
        case AND: return logical ? OP_GROUP_NON_UNIFORM_LOGICAL_AND : OP_GROUP_NON_UNIFORM_BITWISE_AND;
        case OR: return logical ? OP_GROUP_NON_UNIFORM_LOGICAL_OR : OP_GROUP_NON_UNIFORM_BITWISE_OR;
        default: return logical ? OP_GROUP_NON_UNIFORM_LOGICAL_XOR : OP_GROUP_NON_UNIFORM_BITWISE_XOR;
    }
}

<* A SUBGROUP instruction: one `OpGroupNonUniform*` instruction with the Subgroup scope (language, section
   16.6). `a` is the SubgroupFunction and `b` the form. *>
fn uint Writer.subgroup(&self, Inst* inst, uint[] args) {
    SubgroupFunction function = SubgroupFunction::from_ordinal(inst.a);
    uint form = inst.b;
    uint group = check::subgroup_group(function, form);
    self.add_capability(CAPABILITY_GROUP_NON_UNIFORM);
    self.add_capability(subgroup_capability(group));
    uint result = self.type_id(inst.type);
    if (function == ROTATE) return self.subgroup_rotate(form, result, args);
    List{uint} operands;
    operands.tinit();
    operands.push(self.uint_constant(SCOPE_SUBGROUP));
    ushort op;
    switch (function) {
        case ELECT: op = OP_GROUP_NON_UNIFORM_ELECT;
        case ALL: op = OP_GROUP_NON_UNIFORM_ALL;
        case ANY: op = OP_GROUP_NON_UNIFORM_ANY;
        case ALL_EQUAL: op = OP_GROUP_NON_UNIFORM_ALL_EQUAL;
        case ADD:
        case MUL:
        case MIN:
        case MAX:
        case AND:
        case OR:
        case XOR:
            TypeId scalar = self.types.scalar_of(self.flat(self.function.type_of((ValueId)args[0])));
            op = self.subgroup_arithmetic(function, scalar);
            operands.push(form);
        case BROADCAST: op = OP_GROUP_NON_UNIFORM_BROADCAST;
        case BROADCAST_FIRST: op = OP_GROUP_NON_UNIFORM_BROADCAST_FIRST;
        case BALLOT: op = OP_GROUP_NON_UNIFORM_BALLOT;
        case INVERSE_BALLOT: op = OP_GROUP_NON_UNIFORM_INVERSE_BALLOT;
        case BALLOT_BIT_EXTRACT: op = OP_GROUP_NON_UNIFORM_BALLOT_BIT_EXTRACT;
        case BALLOT_BIT_COUNT:
            op = OP_GROUP_NON_UNIFORM_BALLOT_BIT_COUNT;
            operands.push(form);
        case BALLOT_FIND_LSB: op = OP_GROUP_NON_UNIFORM_BALLOT_FIND_LSB;
        case BALLOT_FIND_MSB: op = OP_GROUP_NON_UNIFORM_BALLOT_FIND_MSB;
        case SHUFFLE: op = OP_GROUP_NON_UNIFORM_SHUFFLE;
        case SHUFFLE_XOR: op = OP_GROUP_NON_UNIFORM_SHUFFLE_XOR;
        case SHUFFLE_UP: op = OP_GROUP_NON_UNIFORM_SHUFFLE_UP;
        case SHUFFLE_DOWN: op = OP_GROUP_NON_UNIFORM_SHUFFLE_DOWN;
        case QUAD_BROADCAST: op = OP_GROUP_NON_UNIFORM_QUAD_BROADCAST;
        case QUAD_SWAP_HORIZONTAL:
        case QUAD_SWAP_VERTICAL:
        case QUAD_SWAP_DIAGONAL:
            op = OP_GROUP_NON_UNIFORM_QUAD_SWAP;
        case ROTATE:
            unreachable("subgroup_rotate writes the rotate");
    }
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    if (function == QUAD_SWAP_HORIZONTAL || function == QUAD_SWAP_VERTICAL || function == QUAD_SWAP_DIAGONAL) {
        uint direction = function == QUAD_SWAP_HORIZONTAL ? 0 : function == QUAD_SWAP_VERTICAL ? 1 : 2;
        operands.push(self.uint_constant(direction));
    }
    return self.op(op, result, operands.array_view());
}
