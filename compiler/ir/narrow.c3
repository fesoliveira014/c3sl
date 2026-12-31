module c3slc::ir;
import std::collections::list;
import c3slc::check @public;

<* A load of a record from GPU memory or from a module variable whose value only feeds EXTRACT of some of its parts.
   `parts` holds the part numbers that the code reads. *>
struct NarrowLoad {
    ValueId load;
    List{uint} parts;
}

<* Replace each load of a whole struct, array, or vector whose value only feeds EXTRACT with loads of the parts that
   the code reads, at the place of the load (language, section 4.4). The new loads can become narrower in the next
   round. *>
fn void narrow_loads(Module* program, Function* f) {
    while (narrow_round(program, f)) {}
}

fn bool narrow_round(Module* program, Function* f) {
    List{uint} uses;
    uses.tinit();
    List{uint} extracts;
    extracts.tinit();
    foreach (inst : f.insts) {
        uses.push(0);
        extracts.push(0);
    }
    foreach (&inst : f.insts) {
        if (inst.op == NONE) continue;
        @each_operand(f, inst; ValueId operand) {
            uses.set((sz)operand, uses[(sz)operand] + 1);
        };
        if (inst.op == EXTRACT) extracts.set((sz)inst.a, extracts[(sz)inst.a] + 1);
    }
    foreach (&item : f.items) {
        if (item.kind == INST) continue;
        if (item.value != NO_VALUE) uses.set((sz)item.value, uses[(sz)item.value] + 1);
        if (item.back != NO_VALUE) uses.set((sz)item.back, uses[(sz)item.back] + 1);
    }

    List{NarrowLoad} loads;
    loads.tinit();
    List{sz} load_of;
    load_of.tinit();
    foreach (inst : f.insts) load_of.push(-1);
    foreach (index, &inst : f.insts) {
        if (inst.op != GPU_LOAD && inst.op != GLOBAL_LOAD) continue;
        if (uses[index] == 0 || uses[index] != extracts[index]) continue;
        if (narrow_part_count(program.types, inst.type) == 0) continue;
        NarrowLoad load = { .load = (ValueId)index };
        load.parts.tinit();
        load_of.set(index, loads.len());
        loads.push(load);
    }
    if (loads.len() == 0) return false;
    foreach (&inst : f.insts) {
        if (inst.op != EXTRACT || load_of[(sz)inst.a] < 0) continue;
        NarrowLoad* load = loads.get_ref(load_of[(sz)inst.a]);
        bool known = false;
        foreach (part : load.parts) known |= part == inst.b;
        if (!known) load.parts.push(inst.b);
    }

    List{ValueId} map = value_map(f);
    bool changed = false;
    foreach (&load : loads) {
        Inst whole = *f.inst(load.load);
        if (!is_narrow_enough(program.types, whole, (uint)load.parts.len())) continue;
        @find_item(f, f.body, load.load; BlockId block, ItemId item) {
            List{ValueId} narrowed;
            narrowed.tinit();
            ItemId after = item;
            foreach (part : load.parts) {
                narrowed.push(load_part(
                    program: program,
                    f:       f,
                    whole:   whole,
                    part:    part,
                    block:   block,
                    after:   &after,
                ));
            }
            foreach (index, &inst : f.insts) {
                if (inst.op != EXTRACT || inst.a != (uint)load.load) continue;
                foreach (k, part : load.parts) {
                    if (part == inst.b) map.set(index, narrowed[k]);
                }
                inst.op = NONE;
            }
            f.inst(load.load).op = NONE;
            changed = true;
        };
    }
    replace_values(f, map.array_view());
    return changed;
}

<* Load part `part` of the value that `whole` loads, in new items after `*after` in `block`. The new load has the
   path of `whole` and the part: a module variable as GLOBAL_LOAD, and GPU memory as GPU_LOAD from the record at the
   address. *>
fn ValueId load_part(Module* program, Function* f, Inst whole, uint part, BlockId block, ItemId* after) {
    TypeTable* types = program.types;
    TypeId type = part_type(types, machine_type(types, whole.type), part);
    List{uint} path;
    path.tinit();
    foreach (step : f.args_of(&whole)) path.push(step);
    Inst index = { .op = CONSTANT, .type = check::UINT_TYPE, .a = program.add_constant(check::int_value(part)) };
    path.push((uint)add_after(f, block, after, index));
    Inst load = whole;
    load.type = type;
    if (whole.op == GPU_LOAD) {
        if (whole.args_count == 0) load.record = whole.type;
        load.b = min_align(whole.b, path_offset(program, f, load.record, path.array_view()));
    }
    return add_after(f, block, after, load, path.array_view());
}

<* The byte offset of the part `path` of `record`, whose steps are constants. *>
fn ulong path_offset(Module* program, Function* f, TypeId record, uint[] path) {
    TypeTable* types = program.types;
    TypeId type = record;
    ulong offset = 0;
    foreach (step : path) {
        TypeId whole = machine_type(types, type);
        uint index = (uint)program.constants[(sz)f.inst((ValueId)step).a].integer;
        TypeInfo* info = types.get(whole);
        if (info.kind == STRUCT) {
            offset += types.members_of(whole)[index].offset;
        } else {
            offset += (ulong)index * types.get(info.element).size;
        }
        type = part_type(types, whole, index);
    }
    return offset;
}

fn ValueId add_after(Function* f, BlockId block, ItemId* after, Inst inst, uint[] args = {}) {
    ValueId id = add_inst(f, inst, args);
    *after = insert_item(f, block, *after, { .kind = INST, .value = id });
    return id;
}

<* The number of parts of a struct, an array with a length, or a vector, or 0 for another type. *>
fn uint narrow_part_count(TypeTable* types, TypeId type) {
    TypeInfo* info = types.get(machine_type(types, type));
    switch (info.kind) {
        case STRUCT:
            return (uint)info.members.len;
        case ARRAY:
        case VECTOR:
            return info.length;
        default:
            return 0;
    }
}

<* True when loading `used` parts one by one is better than `load`, the load of the whole value. The writer loads a
   struct or an array from GPU memory part by part in any case, so the parts of a part can become narrower here. From
   a module variable, it takes the loaded value apart, so any unused part makes the narrow loads worth it. A vector
   load is one instruction, so it is split only for one part. *>
fn bool is_narrow_enough(TypeTable* types, Inst load, uint used) {
    if (types.get(machine_type(types, load.type)).kind == VECTOR) return used == 1;
    return load.op == GPU_LOAD || used < narrow_part_count(types, load.type);
}

<* Run `@body` with the block and the item of the instruction `id`, when an item of `block` or of a nested block holds
   it. *>
macro @find_item(Function* f, BlockId block, ValueId id; @body(BlockId found, ItemId item)) {
    BlockId found = NO_BLOCK;
    ItemId item = find_item_of(f, block, id, &found);
    if (item != NO_ITEM) @body(found, item);
}

fn ItemId find_item_of(Function* f, BlockId block, ValueId id, BlockId* found) {
    ItemId current = f.block(block).first;
    while (current != NO_ITEM) {
        Item item = *f.item(current);
        if (item.kind == INST && item.value == id) {
            *found = block;
            return current;
        }
        if (item.kind != INST) {
            ItemId nested_item = NO_ITEM;
            @each_block(f, item; BlockId nested) {
                if (nested_item == NO_ITEM) nested_item = find_item_of(f, nested, id, found);
            };
            if (nested_item != NO_ITEM) return nested_item;
        }
        current = item.next;
    }
    return NO_ITEM;
}
