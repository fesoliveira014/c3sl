module c3slc::ir;
import std::collections::list;
import c3slc::check @public;

<* Find the values that come only from `c3sl::uniform` calls and constants, through operators, conversions,
   and locals that one store sets (language, section 9). Such a value is dynamically uniform by the promise of
   the shader, so an index of it needs no `NonUniform`: the RESOURCE instructions and the atomic image methods
   that use it change from non-uniform to uniform, and the instructions that select a buffer of an array of buffers
   get `uniform_index`. The result is in the instructions, so the optimizer keeps it. *>
fn void mark_uniform_indexes(Module* program) {
    foreach (&function : program.functions) mark_function(function);
}

fn void mark_function(Function* f) {
    sz count = f.insts.len();
    List{bool} marked;
    marked.tinit();
    for (sz i = 0; i < count; i++) marked.push(false);
    List{uint} stores;
    stores.tinit();
    List{bool} slot_marked;
    slot_marked.tinit();
    for (sz i = 0; i < f.slots.len(); i++) {
        stores.push(0);
        slot_marked.push(true);
    }
    for (sz i = 1; i < count; i++) {
        Inst inst = f.insts[i];
        if (inst.op == STORE) {
            stores.set((sz)inst.a, stores[(sz)inst.a] + (inst.args_count == 0 ? 1 : 2));
        } else if (inst.op == SLOT_POINTER) {
            stores.set((sz)inst.a, 2);
        }
    }
    for (sz i = 0; i < f.slots.len(); i++) {
        if (stores[i] != 1 || f.slots[i].pointer_param != 0) slot_marked.set(i, false);
    }
    bool changed = true;
    while (changed) {
        changed = false;
        for (sz i = 1; i < count; i++) {
            Inst inst = f.insts[i];
            bool value_marked = marked_inst(f, &inst, slot_marked.array_view(), marked.array_view());
            if (value_marked != marked[i]) {
                marked.set(i, value_marked);
                changed = true;
            }
            if (inst.op == STORE && inst.args_count == 0 && slot_marked[(sz)inst.a] && !marked[(sz)inst.b]) {
                slot_marked.set((sz)inst.a, false);
                changed = true;
            }
        }
    }
    for (sz i = 1; i < count; i++) {
        Inst* inst = f.insts.get_ref(i);
        switch (inst.op) {
            case GLOBAL_LOAD:
            case GLOBAL_STORE:
            case GLOBAL_ATOMIC:
            case ARRAY_LENGTH:
                if (inst.args_count > 0) inst.uniform_index = marked[(sz)f.args_of(inst)[0]];
            default:
                break;
        }
        if (inst.op == RESOURCE && inst.c == 1 && marked[(sz)inst.b]) inst.c = 2;
        if (inst.op != RESOURCE_METHOD || (inst.a & IMAGE_ATOMIC_NON_UNIFORM) == 0) continue;
        if (!marked[(sz)inst.c]) continue;
        inst.a = (inst.a & ~IMAGE_ATOMIC_NON_UNIFORM) | IMAGE_ATOMIC_UNIFORM_INDEX;
    }
}

<* The rule of one instruction. A store marks nothing; a load is marked when its slot is. A first pass that
   meets a load before the store of its slot sees the slot as marked, and the loop of `mark_function` runs
   again until nothing changes, so a mark only goes away. *>
fn bool marked_inst(Function* f, Inst* inst, bool[] slot_marked, bool[] marked) {
    switch (inst.op) {
        case UNIFORM:
        case CONSTANT:
        case ZERO:
            return true;
        case LOAD:
            if (!slot_marked[(sz)inst.a]) return false;
            foreach (step : f.args_of(inst)) {
                if (!marked[(sz)step]) return false;
            }
            return true;
        case ADD:
        case SUB:
        case MUL:
        case DIV:
        case REM:
        case BIT_AND:
        case BIT_OR:
        case BIT_XOR:
        case SHL:
        case SHR:
        case EQ:
        case NE:
        case LT:
        case LE:
        case GT:
        case GE:
        case EXTRACT_DYNAMIC:
            return marked[(sz)inst.a] && marked[(sz)inst.b];
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case SPLAT:
        case EXTRACT:
            return marked[(sz)inst.a];
        case CONSTRUCT:
        case MATH:
            foreach (arg : f.args_of(inst)) {
                if (!marked[(sz)arg]) return false;
            }
            return true;
        default:
            return false;
    }
}
