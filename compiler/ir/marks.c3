module c3slc::ir;
import std::collections::list;
import c3slc::check @public;

<* Find the values that come only from `c3sl::uniform` calls and constants, through operators, conversions,
   and locals that one store sets (language, section 9). Such a value is dynamically uniform by the promise of
   the shader, so an index of it needs no `NonUniform`: the RESOURCE instructions and the atomic image methods
   that use it change from non-uniform to uniform, and `Function.is_marked` tells the SPIR-V writer about the
   index of an array of buffers. *>
fn void mark_uniform_indexes(Module* program) {
    foreach (&function : program.functions) mark_function(function);
}

fn void mark_function(Function* f) {
    sz count = f.insts.len();
    f.marked.clear();
    for (sz i = 0; i < count; i++) f.marked.push(false);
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
            bool marked = marked_inst(f, &inst, slot_marked.array_view());
            if (marked != f.marked[i]) {
                f.marked.set(i, marked);
                changed = true;
            }
            if (inst.op == STORE && inst.args_count == 0 && slot_marked[(sz)inst.a] && !f.marked[(sz)inst.b]) {
                slot_marked.set((sz)inst.a, false);
                changed = true;
            }
        }
    }
    for (sz i = 1; i < count; i++) {
        Inst* inst = f.insts.get_ref(i);
        if (inst.op == RESOURCE && inst.c == 1 && f.marked[(sz)inst.b]) inst.c = 2;
        if (inst.op != RESOURCE_METHOD || (inst.a & IMAGE_ATOMIC_NON_UNIFORM) == 0) continue;
        if (!f.marked[(sz)inst.c]) continue;
        inst.a = (inst.a & ~IMAGE_ATOMIC_NON_UNIFORM) | IMAGE_ATOMIC_UNIFORM_INDEX;
    }
}

<* The rule of one instruction. A store marks nothing; a load is marked when its slot is. A first pass that
   meets a load before the store of its slot sees the slot as marked, and the loop of `mark_function` runs
   again until nothing changes, so a mark only goes away. *>
fn bool marked_inst(Function* f, Inst* inst, bool[] slot_marked) {
    switch (inst.op) {
        case UNIFORM:
        case CONSTANT:
        case ZERO:
            return true;
        case LOAD:
            if (!slot_marked[(sz)inst.a]) return false;
            foreach (step : f.args_of(inst)) {
                if (!f.marked[(sz)step]) return false;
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
            return f.marked[(sz)inst.a] && f.marked[(sz)inst.b];
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case SPLAT:
        case EXTRACT:
            return f.marked[(sz)inst.a];
        case CONSTRUCT:
        case MATH:
            foreach (arg : f.args_of(inst)) {
                if (!f.marked[(sz)arg]) return false;
            }
            return true;
        default:
            return false;
    }
}
