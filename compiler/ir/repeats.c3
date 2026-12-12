module c3slc::ir;
import std::collections::list, std::collections::map;
import c3slc::check @public;

<* The walk of remove_repeats. `known` holds the instructions that reach the current place, by their key, and
   `added` the keys in the order of the walk, so a block can drop its own on exit. *>
struct Repeats {
    Module* program;
    Function* f;
    HashMap{String, ValueId} known;
    List{String} added;
    List{ValueId} map;
}

<* Replace each instruction without an effect that repeats an earlier one with the same operands with that one,
   when the earlier one runs on every path to it: before it in the same block or in a block that holds it, or in the
   condition block of the loop that holds it. *>
fn void remove_repeats(Module* program, Function* f) {
    Repeats repeats = { .program = program, .f = f, .map = value_map(f) };
    repeats.known.tinit();
    repeats.added.tinit();
    repeats.walk(f.body, false);
    replace_values(f, repeats.map.array_view());
}

<* Walk `block`. With `keep`, the instructions of the block stay known after it. *>
fn void Repeats.walk(&self, BlockId block, bool keep) {
    sz mark = self.added.len();
    ItemId id = self.f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *self.f.item(id);
        id = item.next;
        switch (item.kind) {
            case INST:
                self.visit(item.value);
            case LOOP:
                sz loop_mark = self.added.len();
                self.walk(item.first, true);
                self.walk(item.second, false);
                self.walk(item.third, false);
                self.drop(loop_mark);
            default:
                @each_block(self.f, item; BlockId nested) {
                    self.walk(nested, false);
                };
        }
    }
    if (!keep) self.drop(mark);
}

fn void Repeats.drop(&self, sz mark) {
    while (self.added.len() > mark) self.known.remove(self.added.pop()!!);
}

fn void Repeats.visit(&self, ValueId id) {
    Inst* inst = self.f.inst(id);
    if (!is_repeatable(inst.op)) return;
    String key = self.key_of(inst);
    if (try found = self.known.get(key)) {
        self.map.set((sz)id, found);
        inst.op = NONE;
        return;
    }
    self.known.set(key, id);
    self.added.push(key);
}

<* The operation, the type, and the operands of `inst`, with each value operand resolved. A constant is its value,
   and the operands of a commutative operation are in order. *>
fn String Repeats.key_of(&self, Inst* inst) {
    DString key;
    key.tinit();
    key.appendf("%d:%d", inst.op.ordinal, inst.type);
    if (inst.no_contraction) key.append(":exact");
    if (inst.op == CONSTANT) {
        ConstValue value = self.program.constants[(sz)inst.a];
        switch (value.kind) {
            case INT: key.appendf(":i%d", value.integer);
            case FLOAT: key.appendf(":f%d", bitcast(value.real, ulong));
            case BOOL: key.appendf(":b%d", value.boolean ? 1 : 0);
            case LIST: key.appendf(":l%d,%d", value.list_start, value.list_count);
            default: key.appendf(":c%d", inst.a);
        }
        return key.str_view();
    }
    ValueFields fields = value_fields(inst.op);
    uint a = fields.a ? (uint)resolve(self.map.array_view(), (ValueId)inst.a) : inst.a;
    uint b = fields.b ? (uint)resolve(self.map.array_view(), (ValueId)inst.b) : inst.b;
    uint c = fields.c ? (uint)resolve(self.map.array_view(), (ValueId)inst.c) : inst.c;
    if (self.is_commutative(inst) && b < a) @swap(a, b);
    key.appendf(":%d:%d:%d", a, b, c);
    foreach (arg : self.f.args_of(inst)) {
        uint value = fields.args ? (uint)resolve(self.map.array_view(), (ValueId)arg) : arg;
        key.appendf(",%d", value);
    }
    return key.str_view();
}

<* True for an operation whose operands can change places, on two operands of one type that is not a matrix. *>
fn bool Repeats.is_commutative(&self, Inst* inst) {
    switch (inst.op) {
        case ADD:
        case MUL:
        case BIT_AND:
        case BIT_OR:
        case BIT_XOR:
        case EQ:
        case NE:
            TypeTable* types = self.program.types;
            TypeId type = self.f.type_of((ValueId)inst.a);
            if (type != self.f.type_of((ValueId)inst.b)) return false;
            return types.kind(types.flat(type)) != MATRIX;
        default:
            return false;
    }
}

<* True for an operation without an effect whose result depends only on its operands, wherever it runs. *>
fn bool is_repeatable(Op op) {
    switch (op) {
        case CONSTANT:
        case ZERO:
        case PARAM:
        case INPUT:
        case MATH:
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case SPLAT:
        case EXTRACT:
        case EXTRACT_DYNAMIC:
        case SHUFFLE:
        case CONSTRUCT:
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
            return true;
        default:
            return false;
    }
}
