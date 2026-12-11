module c3slc::ir;
import std::collections::list;
import c3slc::check @public;

<* A loop or a switch that the walk of merge_slots is in. A loop keeps the values of all slots at each `continue`
   and each `break` of the loop, one slot after the other. A switch keeps them in `breaks` at each `break` and at
   the end of each body, with NO_VALUE for a body that does not fall through. *>
struct MergeFrame {
    bool is_switch;
    List{ValueId} continues;
    List{ValueId} breaks;
}

<* The walk of merge_slots. `promoted` marks the slots that become values. `map` receives the value of each load. *>
struct Merger {
    Module* program;
    Function* f;
    List{bool} promoted;
    List{ValueId} map;
    List{MergeFrame} frames;
}

<* Walk `block` with `state`, the value of each promoted slot, and turn its loads and stores of promoted slots into
   values. *>
fn void Merger.walk(&self, BlockId block, List{ValueId}* state) {
    Function* f = self.f;
    ItemId previous = NO_ITEM;
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        switch (item.kind) {
            case INST:
                self.visit_inst(
                    block:    block,
                    previous: previous,
                    id:       id,
                    state:    state,
                );
                previous = id;
            case IF:
                previous = self.walk_if(block, id, state);
            case LOOP:
                previous = self.walk_loop(block, id, state);
            case SWITCH:
                previous = self.walk_switch(block, id, state);
            case BREAK:
                MergeFrame* frame = self.frames.get_ref((sz)self.frames.len() - 1);
                foreach (value : *state) frame.breaks.push(value);
                previous = id;
            case CONTINUE:
                for (sz i = (sz)self.frames.len() - 1; i >= 0; i--) {
                    MergeFrame* frame = self.frames.get_ref(i);
                    if (frame.is_switch) continue;
                    foreach (value : *state) frame.continues.push(value);
                    break;
                }
                previous = id;
            case RETURN:
            case NEXTCASE:
                previous = id;
        }
        id = item.next;
    }
}

<* Turn a load or a store of a promoted slot into values. A load of a part becomes EXTRACT steps after `previous`. *>
fn void Merger.visit_inst(&self, BlockId block, ItemId previous, ItemId id, List{ValueId}* state) {
    Function* f = self.f;
    Item item = *f.item(id);
    Inst inst = *f.inst(item.value);
    if ((inst.op != LOAD && inst.op != STORE) || !self.promoted[(sz)inst.a]) return;
    if (inst.op == STORE) {
        state.set((sz)inst.a, resolve(self.map.array_view(), (ValueId)inst.b));
        f.inst(item.value).op = NONE;
        return;
    }
    ValueId whole = (*state)[(sz)inst.a];
    if (inst.args_count == 0) {
        self.map.set((sz)item.value, whole);
        f.inst(item.value).op = NONE;
        return;
    }
    extract_path(
        program:  self.program,
        f:        f,
        block:    block,
        previous: previous,
        item:     item,
        whole:    whole,
    );
}

<* Walk both blocks of the IF `id`. A slot that ends the two blocks with two values gets a MERGE after the IF. Return
   the last item of the IF and its merges. *>
fn ItemId Merger.walk_if(&self, BlockId block, ItemId id, List{ValueId}* state) {
    Function* f = self.f;
    Item item = *f.item(id);
    List{ValueId} then_state = copy_state(state.array_view());
    self.walk(item.first, &then_state);
    List{ValueId} else_state = copy_state(state.array_view());
    if (item.second != NO_BLOCK) self.walk(item.second, &else_state);
    bool then_ends = falls_through(f, item.first);
    bool else_ends = item.second == NO_BLOCK || falls_through(f, item.second);
    ItemId last = id;
    foreach (slot, promoted : self.promoted) {
        if (!promoted) continue;
        ValueId[2] args = {
            then_ends ? then_state[slot] : NO_VALUE,
            else_ends ? else_state[slot] : NO_VALUE,
        };
        ValueId value = self.join(
            slot:     (SlotId)slot,
            args:     args[..],
            fallback: (*state)[slot],
            block:    block,
            after:    &last,
        );
        state.set(slot, value);
    }
    return last;
}

<* Walk the blocks of the LOOP `id`. Each slot that the loop stores gets a MERGE in the loop header, and one at the
   start of the continue block and one after the loop when the edges there bring two values. Return the last item of
   the LOOP and its merges. *>
fn ItemId Merger.walk_loop(&self, BlockId block, ItemId id, List{ValueId}* state) {
    Function* f = self.f;
    Item item = *f.item(id);
    List{bool} stored;
    stored.tinit();
    foreach (slot : f.slots) stored.push(false);
    mark_stores(f, item.first, stored.array_view());
    mark_stores(f, item.second, stored.array_view());
    mark_stores(f, item.third, stored.array_view());
    foreach (slot, &is_stored : stored) *is_stored = *is_stored && self.promoted[slot];

    List{ValueId} headers;
    headers.tinit();
    ItemId after = NO_ITEM;
    foreach (slot, is_stored : stored) {
        if (!is_stored) {
            headers.push(NO_VALUE);
            continue;
        }
        ValueId[2] args = { (*state)[slot], NO_VALUE };
        ValueId merge = self.add_merge(
            slot:  (SlotId)slot,
            args:  args[..],
            block: item.first,
            after: &after,
        );
        headers.push(merge);
        state.set(slot, merge);
    }
    self.walk(item.first, state);
    List{ValueId} test_state = copy_state(state.array_view());

    MergeFrame frame = { .is_switch = false };
    frame.continues.tinit();
    frame.breaks.tinit();
    self.frames.push(frame);
    List{ValueId} body_state = copy_state(test_state.array_view());
    self.walk(item.second, &body_state);
    frame = self.frames.pop()!!;
    sz count = stored.len();

    List{ValueId} next_state = copy_state(test_state.array_view());
    after = NO_ITEM;
    bool body_ends = falls_through(f, item.second);
    foreach (slot, is_stored : stored) {
        if (!is_stored) continue;
        List{ValueId} args;
        args.tinit();
        for (sz k = 0; k < frame.continues.len() / count; k++) args.push(frame.continues[k * count + (sz)slot]);
        args.push(body_ends ? body_state[slot] : NO_VALUE);
        ValueId value = self.join(
            slot:     (SlotId)slot,
            args:     args.array_view(),
            fallback: test_state[slot],
            block:    item.third,
            after:    &after,
        );
        next_state.set(slot, value);
    }
    self.walk(item.third, &next_state);
    bool continue_ends = falls_through(f, item.third);
    foreach (slot, merge : headers) {
        if (merge == NO_VALUE) continue;
        Inst* header = f.inst(merge);
        f.args.set((sz)header.args_start + 1, (uint)(continue_ends ? next_state[slot] : NO_VALUE));
    }

    after = id;
    foreach (slot, is_stored : stored) {
        if (!is_stored) continue;
        List{ValueId} args;
        args.tinit();
        args.push(item.value != NO_VALUE ? test_state[slot] : NO_VALUE);
        for (sz k = 0; k < frame.breaks.len() / count; k++) args.push(frame.breaks[k * count + (sz)slot]);
        args.push(item.back != NO_VALUE && continue_ends ? next_state[slot] : NO_VALUE);
        ValueId value = self.join(
            slot:     (SlotId)slot,
            args:     args.array_view(),
            fallback: test_state[slot],
            block:    block,
            after:    &after,
        );
        state.set(slot, value);
    }
    return after;
}

<* Walk the bodies of the SWITCH `id`. A slot that leaves the switch with two values gets a MERGE after it. Return
   the last item of the SWITCH and its merges. *>
fn ItemId Merger.walk_switch(&self, BlockId block, ItemId id, List{ValueId}* state) {
    Function* f = self.f;
    Item item = *f.item(id);
    SwitchInfo info = f.switches[(sz)item.index];
    List{bool} stored;
    stored.tinit();
    foreach (slot : f.slots) stored.push(false);
    MergeFrame frame = { .is_switch = true };
    frame.continues.tinit();
    frame.breaks.tinit();
    self.frames.push(frame);
    for (uint i = 0; i < info.bodies_count; i++) {
        BlockId body = f.switch_bodies[(sz)(info.bodies_start + i)];
        mark_stores(f, body, stored.array_view());
        List{ValueId} body_state = copy_state(state.array_view());
        self.walk(body, &body_state);
        bool ends = falls_through(f, body);
        MergeFrame* top = self.frames.get_ref((sz)self.frames.len() - 1);
        foreach (value : body_state) top.breaks.push(ends ? value : NO_VALUE);
    }
    frame = self.frames.pop()!!;
    sz count = stored.len();
    ItemId after = id;
    foreach (slot, is_stored : stored) {
        if (!is_stored || !self.promoted[slot]) continue;
        List{ValueId} args;
        args.tinit();
        args.push(info.default_body < 0 ? (*state)[slot] : NO_VALUE);
        for (sz k = 0; k < frame.breaks.len() / count; k++) args.push(frame.breaks[k * count + (sz)slot]);
        ValueId value = self.join(
            slot:     (SlotId)slot,
            args:     args.array_view(),
            fallback: (*state)[slot],
            block:    block,
            after:    &after,
        );
        state.set(slot, value);
    }
    return after;
}

<* The value of `slot` where the edges with the values `args` join, NO_VALUE for an edge that the code does not have.
   One value needs no MERGE. With no edge, the join is not reached, and `fallback` stands for the value. *>
fn ValueId Merger.join(&self, SlotId slot, ValueId[] args, ValueId fallback, BlockId block, ItemId* after) {
    ValueId only = NO_VALUE;
    bool many = false;
    foreach (arg : args) {
        if (arg == NO_VALUE) continue;
        if (only == NO_VALUE) {
            only = arg;
        } else if (arg != only) {
            many = true;
        }
    }
    if (only == NO_VALUE) return fallback;
    if (!many) return only;
    return self.add_merge(
        slot:  slot,
        args:  args,
        block: block,
        after: after,
    );
}

<* A new MERGE of `slot` with the values `args`, in a new item after `*after` in `block`. *>
fn ValueId Merger.add_merge(&self, SlotId slot, ValueId[] args, BlockId block, ItemId* after) {
    Function* f = self.f;
    List{uint} words;
    words.tinit();
    foreach (arg : args) words.push((uint)arg);
    ValueId merge = add_inst(f, { .op = MERGE, .type = f.slots[(sz)slot].type }, words.array_view());
    *after = insert_item(f, block, *after, { .kind = INST, .value = merge });
    return merge;
}

<* Replace each slot that only whole stores set, and that loads read whole or in parts that can be extracted, with
   values, and give it a MERGE where control flow joins (architecture, section 5). A slot that a switch with a
   `nextcase` stores, whose address is taken, or whose type is not data, such as a texture, stays memory. *>
fn void merge_slots(Module* program, Function* f) {
    Merger merger = { .program = program, .f = f };
    merger.promoted.tinit();
    List{bool} used;
    used.tinit();
    foreach (&slot : f.slots) {
        merger.promoted.push(slot.pointer_param == 0 && is_data(program.types, slot.type));
        used.push(false);
    }
    find_mergeable(
        program:   program,
        f:         f,
        block:     f.body,
        in_fallthrough: false,
        promoted:  merger.promoted.array_view(),
        used:      used.array_view(),
    );
    bool has_promoted = false;
    foreach (slot, &promoted : merger.promoted) {
        *promoted = *promoted && used[slot];
        has_promoted |= *promoted;
    }
    if (!has_promoted) return;

    List{ValueId} state;
    state.tinit();
    ItemId after = NO_ITEM;
    foreach (slot, promoted : merger.promoted) {
        if (!promoted) {
            state.push(NO_VALUE);
            continue;
        }
        ValueId zero = add_inst(f, { .op = ZERO, .type = f.slots[slot].type }, {});
        after = insert_item(f, f.body, after, { .kind = INST, .value = zero });
        state.push(zero);
    }
    merger.map = value_map(f);
    merger.frames.tinit();
    merger.walk(f.body, &state);
    replace_values(f, merger.map.array_view());
    simplify_merges(f);
}

<* Clear the mark of each slot that must stay memory: a store of a part, a store in a switch with a `nextcase`, a
   SLOT_POINTER, or a load of a part that cannot be extracted. Mark each slot that a load or a store uses. *>
fn void find_mergeable(Module* program, Function* f, BlockId block, bool in_fallthrough, bool[] promoted, bool[] used) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                find_mergeable(
                    program:   program,
                    f:         f,
                    block:     nested,
                    in_fallthrough: in_fallthrough || (item.kind == SWITCH && has_nextcase(f, item)),
                    promoted:  promoted,
                    used:      used,
                );
            };
            continue;
        }
        Inst* inst = f.inst(item.value);
        switch (inst.op) {
            case SLOT_POINTER:
                promoted[(sz)inst.a] = false;
            case STORE:
                used[(sz)inst.a] = true;
                if (inst.args_count > 0 || in_fallthrough) promoted[(sz)inst.a] = false;
            case LOAD:
                used[(sz)inst.a] = true;
                TypeId type = f.slots[(sz)inst.a].type;
                bool extracts = can_extract(
                    program: program,
                    f:       f,
                    type:    type,
                    path:    f.args_of(inst),
                );
                if (!extracts) promoted[(sz)inst.a] = false;
            default:
                break;
        }
    }
}

<* True for a type whose values OpPhi can merge: scalars, vectors, matrices, and arrays and structs of them. *>
fn bool is_data(TypeTable* types, TypeId type) {
    type = machine_type(types, type);
    TypeInfo* info = types.get(type);
    switch (info.kind) {
        case BOOL:
        case INTEGER:
        case FLOAT:
        case VECTOR:
        case MATRIX:
            return true;
        case ARRAY:
            return is_data(types, info.element);
        case STRUCT:
            foreach (member : types.members_of(types.flat(type))) {
                if (!is_data(types, member.type)) return false;
            }
            return true;
        default:
            return false;
    }
}

<* True when a body of the SWITCH `item`, or of a switch in it, has a `nextcase`. The start of the next body then
   joins two edges, which get no MERGE. *>
fn bool has_nextcase(Function* f, Item item) {
    SwitchInfo info = f.switches[(sz)item.index];
    for (uint i = 0; i < info.bodies_count; i++) {
        if (block_has_nextcase(f, f.switch_bodies[(sz)(info.bodies_start + i)])) return true;
    }
    return false;
}

fn bool block_has_nextcase(Function* f, BlockId block) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind == NEXTCASE) return true;
        @each_block(f, item; BlockId nested) {
            if (block_has_nextcase(f, nested)) return true;
        };
    }
    return false;
}

fn void mark_stores(Function* f, BlockId block, bool[] stored) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                mark_stores(f, nested, stored);
            };
            continue;
        }
        Inst* inst = f.inst(item.value);
        if (inst.op == STORE) stored[(sz)inst.a] = true;
    }
}

<* True when the end of `block` goes on to the code after it: its last item is not a jump. The writer emits a branch
   at the end of such a block, so a MERGE gets a value for that edge. *>
fn bool falls_through(Function* f, BlockId block) {
    ItemId last = f.block(block).last;
    if (last == NO_ITEM) return true;
    switch (f.item(last).kind) {
        case BREAK:
        case CONTINUE:
        case RETURN:
        case NEXTCASE:
            return false;
        default:
            return true;
    }
}

fn List{ValueId} copy_state(ValueId[] state) {
    List{ValueId} copy;
    copy.tinit();
    foreach (value : state) copy.push(value);
    return copy;
}

<* Replace each MERGE whose edges bring one value, besides itself, with that value. remove_dead_code removes the
   merges that no other instruction uses. *>
fn void simplify_merges(Function* f) {
    List{ValueId} map = value_map(f);
    bool changed = true;
    while (changed) {
        changed = false;
        foreach (index, &inst : f.insts) {
            if (inst.op != MERGE) continue;
            ValueId id = (ValueId)index;
            ValueId only = NO_VALUE;
            bool many = false;
            foreach (arg : f.args_of(inst)) {
                if (arg == (uint)NO_VALUE) continue;
                ValueId value = resolve(map.array_view(), (ValueId)arg);
                if (value == id) continue;
                if (only == NO_VALUE) {
                    only = value;
                } else if (value != only) {
                    many = true;
                }
            }
            if (many || only == NO_VALUE) continue;
            map.set(index, only);
            inst.op = NONE;
            changed = true;
        }
    }
    replace_values(f, map.array_view());
}
