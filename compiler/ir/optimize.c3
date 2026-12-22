module c3slc::ir;
import std::collections::list;
import c3slc::check @public;

const SlotId NO_SLOT = (SlotId)uint::max;
<* The most instructions of a function that the optimizer inlines at more than one call site (architecture,
   section 5). *>
const sz SHARED_INLINE_LIMIT = 256;

<* The fields of an instruction that hold values. Such a field that holds NO_VALUE has no value. *>
struct ValueFields {
    bool a;
    bool b;
    bool c;
    bool args;
}

<* What `promote_slots` knows about one slot. `stores` counts the stores of the whole slot, and `keep` is set when
   the slot must stay memory. During the walk, `active` is set from the store to the end of `store_block`. *>
struct SlotFacts {
    uint stores;
    bool keep;
    bool active;
    BlockId store_block;
    ValueId value;
}

<* A copy of the items of `source` into `target`. `values` and `slots` map the ids of the source to the ids of the
   target. An inlined copy leaves out the last `return` of the source, and `result` receives its value. `merges`
   holds the MERGE values of the source that are copied: the value of a loop header comes later in the code, so
   finish_merges maps their arguments after the copy. A copy in a loop that runs once (`in_loop`) turns each other
   `return` into a store to `result_slot`, when the function has a result, and a jump out of the loop: a `continue`
   inside a switch, where a `break` leaves only the switch, and a `break` elsewhere. *>
struct Copier {
    Function* source;
    Function* target;
    List{ValueId} values;
    List{SlotId} slots;
    List{ValueId} merges;
    bool inlined;
    bool in_loop;
    SlotId result_slot;
    ItemId last_return;
    ItemId current;
    uint switch_depth;
    ValueId result;
}

fn BlockId Copier.copy_block(&self, BlockId from) {
    BlockId to = self.target.add_block();
    ItemId id = self.source.block(from).first;
    while (id != NO_ITEM) {
        Item item = *self.source.item(id);
        self.current = id;
        id = item.next;
        self.copy_item(item, to);
    }
    return to;
}

fn void Copier.copy_item(&self, Item item, BlockId to) {
    switch (item.kind) {
        case INST:
            if (self.source.inst(item.value).op == NONE || self.values[(sz)item.value] != NO_VALUE) return;
            ValueId value = self.copy_inst(item.value);
            append_item(self.target, to, { .kind = INST, .span = item.span, .value = value });
            return;
        case RETURN:
            if (self.in_loop) {
                self.copy_early_return(item, to);
                return;
            }
            if (self.inlined) {
                self.result = self.value(item.value);
                return;
            }
            item.value = self.value(item.value);
        case IF:
            item.value = self.value(item.value);
            item.first = self.copy_block(item.first);
            if (item.second != NO_BLOCK) item.second = self.copy_block(item.second);
        case LOOP:
            item.first = self.copy_block(item.first);
            item.value = self.value(item.value);
            item.second = self.copy_block(item.second);
            item.third = self.copy_block(item.third);
            item.back = self.value(item.back);
        case SWITCH:
            item.value = self.value(item.value);
            item.index = self.copy_switch(item.index);
        case BREAK:
        case CONTINUE:
        case NEXTCASE:
            break;
    }
    append_item(self.target, to, item);
}

fn void Copier.copy_early_return(&self, Item item, BlockId to) {
    if (item.value != NO_VALUE) {
        Inst store = { .op = STORE, .type = check::VOID_TYPE, .a = (uint)self.result_slot };
        store.b = (uint)self.value(item.value);
        append_item(self.target, to, { .kind = INST, .span = item.span, .value = add_inst(self.target, store, {}) });
    }
    if (self.current == self.last_return) return;
    append_item(self.target, to, { .kind = self.switch_depth > 0 ? CONTINUE : BREAK, .span = item.span });
}

fn uint Copier.copy_switch(&self, uint index) {
    SwitchInfo info = self.source.switches[(sz)index];
    SwitchInfo copy = info;
    copy.targets_start = (uint)self.target.switch_targets.len();
    for (uint i = 0; i < info.targets_count; i++) {
        self.target.switch_targets.push(self.source.switch_targets[(sz)(info.targets_start + i)]);
    }
    List{BlockId} bodies;
    bodies.tinit();
    self.switch_depth++;
    for (uint i = 0; i < info.bodies_count; i++) {
        bodies.push(self.copy_block(self.source.switch_bodies[(sz)(info.bodies_start + i)]));
    }
    self.switch_depth--;
    copy.bodies_start = (uint)self.target.switch_bodies.len();
    foreach (body : bodies) self.target.switch_bodies.push(body);
    self.target.switches.push(copy);
    return (uint)self.target.switches.len() - 1;
}

fn ValueId Copier.value(&self, ValueId id) => self.values[(sz)id];

fn ValueId Copier.copy_inst(&self, ValueId id) {
    Inst inst = *self.source.inst(id);
    ValueFields fields = value_fields(inst.op);
    if (fields.a) inst.a = (uint)self.value((ValueId)inst.a);
    if (fields.b) inst.b = (uint)self.value((ValueId)inst.b);
    if (fields.c) inst.c = (uint)self.value((ValueId)inst.c);
    if (has_slot(inst.op)) inst.a = (uint)self.slots[(sz)inst.a];
    List{uint} args;
    args.tinit();
    foreach (arg : self.source.args_of(&inst)) args.push(fields.args ? (uint)self.value((ValueId)arg) : arg);
    ValueId copy = add_inst(self.target, inst, args.array_view());
    self.values.set((sz)id, copy);
    if (inst.op == MERGE) self.merges.push(id);
    return copy;
}

fn void Copier.finish_merges(&self) {
    foreach (merge : self.merges) {
        Inst* copy = self.target.inst(self.values[(sz)merge]);
        foreach (index, arg : self.source.args_of(self.source.inst(merge))) {
            self.target.args.set((sz)copy.args_start + index, (uint)self.value((ValueId)arg));
        }
    }
}

<* Optimize the IR of every function (architecture, section 5). A function is optimized after the functions that
   it calls, so an inlined copy of a body is already optimized.
   @param [&inout] program : "The IR, after the checks and `mark_uniform_indexes`." *>
fn void optimize_module(Module* program) {
    program.optimized = true;
    @pool() {
        List{uint} order;
        order.tinit();
        List{bool} seen;
        seen.tinit();
        foreach (&f : program.functions) {
            seen.push(false);
            foreach (&inst : f.insts) {
                if (inst.op == CALL) program.functions.get_ref((sz)inst.a).call_sites++;
            }
        }
        for (uint i = 0; i < program.functions.len(); i++) {
            add_after_callees(
                program: program,
                index:   i,
                order:   &order,
                seen:    &seen,
            );
        }
        foreach (index : order) {
            Function* f = program.functions.get_ref((sz)index);
            inline_calls(program, f);
            remove_dead_code(f);
            promote_slots(program, f);
            merge_slots(program, f);
            narrow_loads(program, f);
            fold_constants(program, f);
            remove_repeats(program, f);
            remove_dead_code(f);
            compact_function(program, f);
        }
    };
}

fn void add_after_callees(Module* program, uint index, List{uint}* order, List{bool}* seen) {
    if ((*seen)[(sz)index]) return;
    seen.set((sz)index, true);
    foreach (&inst : program.functions.get_ref((sz)index).insts) {
        if (inst.op == CALL) {
            add_after_callees(
                program: program,
                index:   inst.a,
                order:   order,
                seen:    seen,
            );
        }
    }
    order.push(index);
}

fn ValueFields value_fields(Op op) {
    switch (op) {
        case STORE:
        case GLOBAL_STORE:
            return { .b = true, .args = true };
        case LOAD:
        case GLOBAL_LOAD:
        case GLOBAL_ATOMIC:
        case ARRAY_LENGTH:
        case RAY_QUERY_METHOD:
        case RAY_FUNCTION:
        case MATH:
        case SUBGROUP:
        case CONSTRUCT:
        case CALL:
        case MERGE:
            return { .args = true };
        case GPU_LOAD:
            return { .a = true, .args = true };
        case DERIVATIVE:
        case UNIFORM:
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case SPLAT:
        case EXTRACT:
            return { .a = true };
        case GPU_STORE:
        case MESH_OUTPUTS:
        case SHUFFLE:
        case EXTRACT_DYNAMIC:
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
            return { .a = true, .b = true };
        case GPU_ATOMIC:
            return { .a = true, .args = true };
        case EMIT_MESH_TASKS:
            return { .a = true, .b = true, .c = true };
        case RESOURCE:
            return { .b = true };
        case RESOURCE_METHOD:
            return { .c = true, .args = true };
        default:
            return {};
    }
}

fn bool has_slot(Op op) => op == LOAD || op == STORE || op == SLOT_POINTER;

<* True for an instruction without an effect, which can go when nothing uses its value. An instruction that names a
   module variable stays, so the reflection data does not change. *>
fn bool is_removable(Op op) {
    switch (op) {
        case CONSTANT:
        case ZERO:
        case PARAM:
        case INPUT:
        case LOAD:
        case SLOT_POINTER:
        case GPU_LOAD:
        case UNIFORM:
        case IS_HELPER_INVOCATION:
        case DERIVATIVE:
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
        case MERGE:
            return true;
        default:
            return false;
    }
}

<* Add an instruction without an item. *>
fn ValueId add_inst(Function* f, Inst inst, uint[] args) {
    inst.args_start = (uint)f.args.len();
    inst.args_count = (uint)args.len;
    foreach (arg : args) f.args.push(arg);
    f.insts.push(inst);
    return (ValueId)(f.insts.len() - 1);
}

<* Add `item` at the end of `block`, with its own source position. *>
fn ItemId append_item(Function* f, BlockId block, Item item) {
    item.next = NO_ITEM;
    f.items.push(item);
    ItemId id = (ItemId)(f.items.len() - 1);
    Block* target = f.block(block);
    if (target.last == NO_ITEM) {
        target.first = id;
    } else {
        f.item(target.last).next = id;
    }
    target.last = id;
    return id;
}

<* Add `item` to `block` after the item `previous`, or first when `previous` is NO_ITEM. *>
fn ItemId insert_item(Function* f, BlockId block, ItemId previous, Item item) {
    f.items.push(item);
    ItemId id = (ItemId)(f.items.len() - 1);
    Block* target = f.block(block);
    ItemId next = previous == NO_ITEM ? target.first : f.item(previous).next;
    f.item(id).next = next;
    if (previous == NO_ITEM) {
        target.first = id;
    } else {
        f.item(previous).next = id;
    }
    if (next == NO_ITEM) target.last = id;
    return id;
}

<* The value that `id` stands for after the replacements of `map`, where 0 means no replacement. *>
fn ValueId resolve(ValueId[] map, ValueId id) {
    while ((sz)id < map.len && map[(sz)id] != NO_VALUE) id = map[(sz)id];
    return id;
}

<* Replace each use of a value in `map` in the function. *>
fn void replace_values(Function* f, ValueId[] map) {
    foreach (&inst : f.insts) {
        if (inst.op == NONE) continue;
        ValueFields fields = value_fields(inst.op);
        if (fields.a) inst.a = (uint)resolve(map, (ValueId)inst.a);
        if (fields.b) inst.b = (uint)resolve(map, (ValueId)inst.b);
        if (fields.c) inst.c = (uint)resolve(map, (ValueId)inst.c);
        if (!fields.args) continue;
        for (uint i = 0; i < inst.args_count; i++) {
            uint* arg = f.args.get_ref((sz)(inst.args_start + i));
            *arg = (uint)resolve(map, (ValueId)*arg);
        }
    }
    foreach (&item : f.items) {
        if (item.kind == INST) continue;
        item.value = resolve(map, item.value);
        item.back = resolve(map, item.back);
    }
}

<* A map of the values of `f` in the temporary allocator, with no replacement. *>
fn List{ValueId} value_map(Function* f) {
    List{ValueId} map;
    map.tinit();
    foreach (inst : f.insts) map.push(NO_VALUE);
    return map;
}

// --- Inline ---

<* Replace each call of a function that can be inlined with a copy of its body. *>
fn void inline_calls(Module* program, Function* f) {
    List{ValueId} map = value_map(f);
    inline_in_block(
        program: program,
        f:       f,
        block:   f.body,
        map:     &map,
        depth:   0,
    );
    replace_values(f, map.array_view());
}

<* Inline the calls in `block`, which is `depth` levels of control flow deep. A call stays when its copy would make
   the control flow nest deeper than MAX_CONTROL_DEPTH levels. *>
fn void inline_in_block(Module* program, Function* f, BlockId block, List{ValueId}* map, uint depth) {
    ItemId previous = NO_ITEM;
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        if (item.kind == INST) {
            Inst inst = *f.inst(item.value);
            Function* callee = inst.op == CALL ? program.functions.get_ref((sz)inst.a) : null;
            if (callee && can_inline(callee) && depth + inlined_depth(callee) <= MAX_CONTROL_DEPTH) {
                previous = inline_call(
                    program:  program,
                    f:        f,
                    block:    block,
                    previous: previous,
                    call:     id,
                    map:      map,
                    depth:    depth,
                );
                id = item.next;
                continue;
            }
        }
        uint inner = depth + control_levels(item.kind);
        @each_block(f, item; BlockId nested) {
            inline_in_block(
                program: program,
                f:       f,
                block:   nested,
                map:     map,
                depth:   inner,
            );
        };
        previous = id;
        id = item.next;
    }
}

<* The levels of control flow that a copy of the body of `callee` adds, before remove_exits. *>
fn uint inlined_depth(Function* callee) {
    uint body = control_depth(callee, callee.body);
    return is_single_exit(callee) ? body : body + control_levels(LOOP);
}

<* True when the body of `callee` can take the place of a call: it has no `return` inside a loop, and it has one
   call site or at most SHARED_INLINE_LIMIT instructions. The limit keeps a chain of functions that each call the
   next more than once from growing exponentially. *>
fn bool can_inline(Function* callee) {
    if (callee.call_sites > 1 && callee.insts.len() > SHARED_INLINE_LIMIT) return false;
    return callee.stage == NONE && !has_return_in_loop(callee, callee.body, false);
}

<* True when `callee` has no `return` but its last item, so its body can take the place of a call without a loop
   that runs once. *>
fn bool is_single_exit(Function* callee) {
    uint returns = count_returns(callee, callee.body);
    ItemId last = callee.block(callee.body).last;
    bool ends_with_return = last != NO_ITEM && callee.item(last).kind == RETURN;
    if (callee.result == check::VOID_TYPE && returns == 0) return true;
    return returns == 1 && ends_with_return;
}

fn bool has_return_in_loop(Function* f, BlockId block, bool in_loop) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind == RETURN && in_loop) return true;
        bool nested = in_loop || item.kind == LOOP;
        @each_block(f, item; BlockId inner) {
            if (has_return_in_loop(f, inner, nested)) return true;
        };
    }
    return false;
}

fn uint count_returns(Function* f, BlockId block) {
    uint count = 0;
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        switch (item.kind) {
            case RETURN:
                count++;
            case IF:
                count += count_returns(f, item.first);
                if (item.second != NO_BLOCK) count += count_returns(f, item.second);
            case LOOP:
                count += count_returns(f, item.first) + count_returns(f, item.second) + count_returns(f, item.third);
            case SWITCH:
                SwitchInfo info = f.switches[(sz)item.index];
                for (uint i = 0; i < info.bodies_count; i++) {
                    count += count_returns(f, f.switch_bodies[(sz)(info.bodies_start + i)]);
                }
            default:
                break;
        }
    }
    return count;
}

<* Put a copy of the body of the function that the item `call` calls in its place in `block`. The callee gets new
   slots, a `by_pointer` parameter becomes the slot that the call passes, and its PARAM values become the arguments.
   A callee with an early `return` goes in a loop that runs once (Copier). `map` receives the value of the call.
   Return the last item of the copy, or `previous` when the copy is empty. *>
fn ItemId inline_call(
    Module* program,
    Function* f,
    BlockId block,
    ItemId previous,
    ItemId call,
    List{ValueId}* map,
    uint depth,
) {
    ValueId call_value = f.item(call).value;
    Inst inst = *f.inst(call_value);
    Function* callee = program.functions.get_ref((sz)inst.a);
    List{uint} args;
    args.tinit();
    foreach (arg : f.args_of(&inst)) args.push(arg);
    Copier copier = { .source = callee, .target = f, .inlined = true };
    copier.merges.tinit();
    copier.values.tinit();
    foreach (&source : callee.insts) {
        copier.values.push(source.op == PARAM ? (ValueId)args[(sz)source.a] : NO_VALUE);
    }
    copier.slots.tinit();
    foreach (&slot : callee.slots) {
        if (slot.pointer_param != 0) {
            copier.slots.push((SlotId)f.inst((ValueId)args[(sz)slot.pointer_param - 1]).a);
        } else {
            copier.slots.push(f.add_slot(slot.name, slot.type, slot.span));
        }
    }
    BlockId copy;
    if (is_single_exit(callee)) {
        copy = copier.copy_block(callee.body);
    } else {
        uint spare = MAX_CONTROL_DEPTH - depth - inlined_depth(callee);
        copy = inline_in_loop(
            program: program,
            f:       f,
            callee:  callee,
            copier:  &copier,
            span:    f.item(call).span,
            spare:   spare,
        );
    }
    copier.finish_merges();
    foreach (use : callee.gpu_uses) add_gpu_use(f, use);
    f.inst(call_value).op = NONE;
    if (copier.result != NO_VALUE) map.set((sz)call_value, copier.result);
    Block body = *f.block(copy);
    if (body.first == NO_ITEM) {
        unlink_item(
            f:        f,
            block:    block,
            previous: previous,
            id:       call,
        );
        return previous;
    }
    ItemId next = f.item(call).next;
    if (previous == NO_ITEM) {
        f.block(block).first = body.first;
    } else {
        f.item(previous).next = body.first;
    }
    f.item(body.last).next = next;
    if (f.block(block).last == call) f.block(block).last = body.last;
    return body.last;
}

<* A block with a copy of the body of `callee` in a loop that runs once, `do { ... } while (false)`. The result of
   the callee, when it has one, is a load of the result slot after the loop. remove_exits can nest the copy `spare`
   levels deeper. *>
fn BlockId inline_in_loop(
    Module* program,
    Function* f,
    Function* callee,
    Copier* copier,
    SourceSpan span,
    uint spare,
) {
    copier.in_loop = true;
    bool has_result = callee.result != check::VOID_TYPE;
    if (has_result) copier.result_slot = f.add_slot("result", callee.result, span);
    ItemId last = callee.block(callee.body).last;
    copier.last_return = last != NO_ITEM && callee.item(last).kind == RETURN ? last : NO_ITEM;
    BlockId body = copier.copy_block(callee.body);
    remove_exits(f, body, BREAK, spare);
    if (!has_exit(f, body, false)) {
        if (has_result) {
            Inst load = { .op = LOAD, .type = callee.result, .a = (uint)copier.result_slot };
            copier.result = add_inst(f, load, {});
            append_item(f, body, { .kind = INST, .span = span, .value = copier.result });
        }
        return body;
    }
    BlockId test = f.add_block();
    BlockId step = f.add_block();
    Inst never = { .op = CONSTANT, .type = check::BOOL_TYPE, .a = program.add_constant(check::bool_value(false)) };
    ValueId back = add_inst(f, never, {});
    append_item(f, step, { .kind = INST, .span = span, .value = back });
    BlockId copy = f.add_block();
    append_item(f, copy, {
        .kind = LOOP,
        .span = span,
        .first = test,
        .second = body,
        .third = step,
        .back = back,
    });
    if (has_result) {
        Inst load = { .op = LOAD, .type = callee.result, .a = (uint)copier.result_slot };
        copier.result = add_inst(f, load, {});
        append_item(f, copy, { .kind = INST, .span = span, .value = copier.result });
    }
    return copy;
}

<* Remove the jumps out of a loop that runs once, `exit`, where the end of `block` does the same: `block` ends the
   body of the loop. A jump at the end goes. After an `if` whose one branch ends with `exit` and whose other branch
   falls through, the rest of the block moves into the other branch, so the `if` ends the block. In a switch at the
   end, the exit of a body is a `continue`. Each move nests the rest one level deeper, so it happens only while
   `spare` levels are left. *>
fn void remove_exits(Function* f, BlockId block, ItemKind exit, uint spare) {
    ItemId id = f.block(block).first;
    uint inner = spare;
    while (id != NO_ITEM) {
        Item* item = f.item(id);
        if (spare > 0 && item.kind == IF && item.next != NO_ITEM && is_guard(f, *item, exit)) {
            Item* after = f.item(item.next);
            if (after.kind == INST && f.inst(after.value).op == MERGE) break;
            ItemId rest = item.next;
            ItemId rest_last = f.block(block).last;
            item.next = NO_ITEM;
            f.block(block).last = id;
            if (item.second == NO_BLOCK) item.second = f.add_block();
            BlockId target = ends_with(f, item.first, exit) ? item.second : item.first;
            Block* branch = f.block(target);
            if (branch.last == NO_ITEM) {
                branch.first = rest;
            } else {
                f.item(branch.last).next = rest;
            }
            branch.last = rest_last;
            inner = spare - 1;
            break;
        }
        id = item.next;
    }
    ItemId last = f.block(block).last;
    if (last == NO_ITEM) return;
    Item item = *f.item(last);
    switch (item.kind) {
        case IF:
            remove_exits(f, item.first, exit, inner);
            if (item.second != NO_BLOCK) remove_exits(f, item.second, exit, inner);
        case SWITCH:
            SwitchInfo info = f.switches[(sz)item.index];
            for (uint i = 0; i < info.bodies_count; i++) {
                remove_exits(f, f.switch_bodies[(sz)(info.bodies_start + i)], CONTINUE, inner);
            }
        default:
            if (item.kind != exit) return;
            ItemId before = NO_ITEM;
            for (ItemId scan = f.block(block).first; scan != last; scan = f.item(scan).next) before = scan;
            unlink_item(
                f:        f,
                block:    block,
                previous: before,
                id:       last,
            );
    }
}

<* True when one branch of the IF `item` ends with `exit` and the other is missing or falls through. *>
fn bool is_guard(Function* f, Item item, ItemKind exit) {
    bool second_falls = item.second == NO_BLOCK || falls_through(f, item.second);
    if (ends_with(f, item.first, exit)) return second_falls;
    return item.second != NO_BLOCK && ends_with(f, item.second, exit) && falls_through(f, item.first);
}

fn bool ends_with(Function* f, BlockId block, ItemKind kind) {
    ItemId last = f.block(block).last;
    return last != NO_ITEM && f.item(last).kind == kind;
}

<* True when `block` has a jump out of the loop that holds it: a `continue`, or a `break` outside a switch. *>
fn bool has_exit(Function* f, BlockId block, bool in_switch) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        switch (item.kind) {
            case BREAK:
                if (!in_switch) return true;
            case CONTINUE:
                return true;
            case IF:
                if (has_exit(f, item.first, in_switch)) return true;
                if (item.second != NO_BLOCK && has_exit(f, item.second, in_switch)) return true;
            case SWITCH:
                SwitchInfo info = f.switches[(sz)item.index];
                for (uint i = 0; i < info.bodies_count; i++) {
                    if (has_exit(f, f.switch_bodies[(sz)(info.bodies_start + i)], true)) return true;
                }
            default:
                break;
        }
    }
    return false;
}

fn void unlink_item(Function* f, BlockId block, ItemId previous, ItemId id) {
    ItemId next = f.item(id).next;
    if (previous == NO_ITEM) {
        f.block(block).first = next;
    } else {
        f.item(previous).next = next;
    }
    if (f.block(block).last == id) f.block(block).last = previous;
}

fn void add_gpu_use(Function* f, GpuUse use) {
    foreach (&old : f.gpu_uses) {
        if (old.type != use.type || old.uniform != use.uniform) continue;
        old.indexed |= use.indexed;
        return;
    }
    f.gpu_uses.push(use);
}

// --- Promote slots ---

<* Replace each slot that one store of the whole value sets with that value, when every load of the slot comes after
   the store, in the block of the store or in a block nested in it. *>
fn void promote_slots(Module* program, Function* f) {
    List{SlotFacts} facts;
    facts.tinit();
    foreach (&slot : f.slots) {
        TypeKind kind = program.types.kind(slot.type);
        facts.push({ .keep = slot.pointer_param != 0 || kind == POINTER || kind == VOID || kind == RAY_QUERY });
    }
    count_stores(f, f.body, facts.array_view());
    foreach (&slot_facts : facts) {
        if (slot_facts.stores != 1) slot_facts.keep = true;
    }
    check_loads(
        program: program,
        f:       f,
        block:   f.body,
        facts:   facts.array_view(),
    );
    List{ValueId} map = value_map(f);
    rewrite_slots(
        program: program,
        f:       f,
        block:   f.body,
        facts:   facts.array_view(),
        map:     &map,
    );
    replace_values(f, map.array_view());
}

fn void count_stores(Function* f, BlockId block, SlotFacts[] facts) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        switch (item.kind) {
            case INST:
                Inst inst = *f.inst(item.value);
                if (inst.op == STORE && inst.args_count == 0) facts[(sz)inst.a].stores++;
                if (inst.op == STORE && inst.args_count > 0) facts[(sz)inst.a].keep = true;
                if (inst.op == SLOT_POINTER) facts[(sz)inst.a].keep = true;
            default:
                @each_block(f, item; BlockId nested) {
                    count_stores(f, nested, facts);
                };
        }
    }
}

fn void check_loads(Module* program, Function* f, BlockId block, SlotFacts[] facts) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                check_loads(
                    program: program,
                    f:       f,
                    block:   nested,
                    facts:   facts,
                );
            };
            continue;
        }
        Inst inst = *f.inst(item.value);
        if (!has_slot(inst.op) || inst.op == SLOT_POINTER) continue;
        SlotFacts* slot = &facts[(sz)inst.a];
        if (slot.keep) continue;
        if (inst.op == STORE) {
            slot.active = true;
            slot.store_block = block;
            slot.value = (ValueId)inst.b;
            continue;
        }
        if (!slot.active) {
            slot.keep = true;
        } else if (!can_extract(program: program, f: f, type: f.slots[(sz)inst.a].type, path: f.args_of(&inst))) {
            slot.keep = true;
        }
    }
    foreach (&slot : facts) {
        if (slot.active && slot.store_block == block) slot.active = false;
    }
}

<* Run `@body` for each block of a region item, in the order of the code. *>
macro @each_block(Function* f, Item item; @body(BlockId block)) {
    switch (item.kind) {
        case IF:
            @body(item.first);
            if (item.second != NO_BLOCK) @body(item.second);
        case LOOP:
            @body(item.first);
            @body(item.second);
            @body(item.third);
        case SWITCH:
            SwitchInfo info = f.switches[(sz)item.index];
            for (uint i = 0; i < info.bodies_count; i++) @body(f.switch_bodies[(sz)(info.bodies_start + i)]);
        default:
            break;
    }
}

<* True when a value of the type `type` can give the part `path` without memory: each step is a constant, but the
   step that selects a vector component. *>
fn bool can_extract(Module* program, Function* f, TypeId type, uint[] path) {
    foreach (step : path) {
        TypeInfo* info = program.types.get(program.types.flat(type));
        bool constant = f.inst((ValueId)step).op == CONSTANT;
        switch (info.kind) {
            case STRUCT:
                if (info.is_gpu_ptr || !constant) return false;
                type = program.types.members_of(program.types.flat(type))[(sz)constant_index(program, f, step)].type;
            case ARRAY:
            case MATRIX:
                if (!constant) return false;
                nextcase VECTOR;
            case VECTOR:
                if (constant && !in_range(program, f.inst((ValueId)step), info.length)) return false;
                type = info.element;
            default:
                return false;
        }
    }
    return true;
}

fn uint constant_index(Module* program, Function* f, uint step) {
    return (uint)program.constants[(sz)f.inst((ValueId)step).a].integer;
}

<* True when the CONSTANT `id` is an index below `length`. Inlining can make an index constant that the checker did not
   see as constant, so an index out of range stays a dynamic index, as it is without the optimizer. *>
fn bool in_range(Module* program, Inst* id, uint length) {
    int128 index = program.constants[(sz)id.a].integer;
    return index >= 0 && index < length;
}

fn void rewrite_slots(Module* program, Function* f, BlockId block, SlotFacts[] facts, List{ValueId}* map) {
    ItemId previous = NO_ITEM;
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                rewrite_slots(
                    program: program,
                    f:       f,
                    block:   nested,
                    facts:   facts,
                    map:     map,
                );
            };
            previous = id;
            id = item.next;
            continue;
        }
        Inst inst = *f.inst(item.value);
        if ((inst.op == LOAD || inst.op == STORE) && !facts[(sz)inst.a].keep) {
            if (inst.op == STORE) {
                f.inst(item.value).op = NONE;
            } else if (inst.args_count == 0) {
                map.set((sz)item.value, facts[(sz)inst.a].value);
            } else {
                previous = extract_path(
                    program:  program,
                    f:        f,
                    block:    block,
                    previous: previous,
                    item:     item,
                    whole:    facts[(sz)inst.a].value,
                );
            }
        }
        previous = id;
        id = item.next;
    }
}

<* Turn the load `item` of a part of a promoted slot into EXTRACT steps from `whole`. The last step takes the place of
   the load; the others are new items after `previous`. Return the item before the load. *>
fn ItemId extract_path(Module* program, Function* f, BlockId block, ItemId previous, Item item, ValueId whole) {
    Inst load = *f.inst(item.value);
    List{uint} path;
    path.tinit();
    foreach (step : f.args_of(&load)) path.push(step);
    TypeId type = f.slots[(sz)load.a].type;
    ValueId part = whole;
    foreach (index, step : path) {
        TypeInfo* info = program.types.get(program.types.flat(type));
        bool constant = f.inst((ValueId)step).op == CONSTANT;
        uint literal = constant ? constant_index(program, f, step) : 0;
        type = part_type(program.types, program.types.flat(type), literal);
        Inst extract = {
            .op = constant ? Op.EXTRACT : Op.EXTRACT_DYNAMIC,
            .type = type,
            .a = (uint)part,
            .b = constant ? literal : step,
        };
        if (index == path.len() - 1) {
            extract.type = load.type;
            *f.inst(item.value) = extract;
            return previous;
        }
        part = add_inst(f, extract, {});
        previous = insert_item(
            f:        f,
            block:    block,
            previous: previous,
            item:     { .kind = INST, .span = item.span, .value = part },
        );
    }
    unreachable("a load with a path has at least one step");
}

// --- Fold constants ---

<* Replace an integer or bool operation on constants with a constant, and an integer operation with a neutral
   constant operand with its other operand. *>
fn void fold_constants(Module* program, Function* f) {
    List{ValueId} map = value_map(f);
    fold_in_block(
        program: program,
        f:       f,
        block:   f.body,
        map:     &map,
    );
    replace_values(f, map.array_view());
}

fn void fold_in_block(Module* program, Function* f, BlockId block, List{ValueId}* map) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                fold_in_block(
                    program: program,
                    f:       f,
                    block:   nested,
                    map:     map,
                );
            };
            continue;
        }
        fold_inst(
            program: program,
            f:       f,
            id:      item.value,
            map:     map,
        );
    }
}

fn void fold_inst(Module* program, Function* f, ValueId id, List{ValueId}* map) {
    Inst inst = *f.inst(id);
    bool binary;
    TypeTable* types = program.types;
    switch (inst.op) {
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
            binary = true;
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
            binary = false;
        default:
            fold_composite(
                program: program,
                f:       f,
                id:      id,
                map:     map,
            );
            return;
    }
    ValueId a = resolve(map.array_view(), (ValueId)inst.a);
    ValueId b = binary ? resolve(map.array_view(), (ValueId)inst.b) : NO_VALUE;
    TypeId a_type = machine_type(types, f.type_of(a));
    TypeId b_type = binary ? machine_type(types, f.type_of(b)) : a_type;
    TypeId result = machine_type(types, inst.type);
    if (inst.op == CONVERT && a_type == result) {
        map.set((sz)id, a);
        return;
    }
    TypeKind kind = types.kind(result);
    if (kind != INTEGER && kind != BOOL) return;
    bool shift = inst.op == SHL || inst.op == SHR;
    if (b_type != a_type && !shift) return;
    ConstValue* x = scalar_constant(program, f, a);
    ConstValue* y = binary ? scalar_constant(program, f, b) : null;
    if (x && (!binary || y)) {
        ConstValue value;
        ConstValue second = y ? *y : x.kind == BOOL ? check::bool_value(false) : check::int_value(0);
        bool folded = fold_value(
            types:    types,
            inst:     inst,
            operands: { a_type, b_type },
            x:        *x,
            y:        second,
            value:    &value,
        );
        if (!folded) return;
        set_constant(f, id, program.add_constant(value));
        return;
    }
    if (kind != INTEGER || !binary) return;
    if (y && is_neutral(inst.op, y.integer) && a_type == result) {
        map.set((sz)id, a);
        return;
    }
    bool commutative = inst.op == ADD || inst.op == MUL || inst.op == BIT_OR || inst.op == BIT_XOR;
    if (commutative && x && is_neutral(inst.op, x.integer) && b_type == result) map.set((sz)id, b);
}

<* The type that the SPIR-V writer uses for `type`: a typedef, an enum, a constdef, and a bitstruct are their
   underlying type, and a GPU pointer is a ulong. Two values of one such type have the same SPIR-V type. *>
fn TypeId machine_type(TypeTable* types, TypeId type) {
    while (true) {
        TypeInfo* info = types.get(type);
        switch (info.kind) {
            case TYPEDEF:
            case ENUM:
            case CONSTDEF:
            case BITSTRUCT:
                type = info.element;
            case STRUCT:
                return info.is_gpu_ptr ? check::ULONG_TYPE : type;
            default:
                return type;
        }
    }
}

<* The number of parts of a vector, an array, a matrix, or a struct, which CONSTRUCT takes one by one; 0 for another
   type. *>
fn uint part_count(TypeTable* types, TypeId type) {
    TypeInfo* info = types.get(type);
    switch (info.kind) {
        case VECTOR:
        case ARRAY:
        case MATRIX:
            return info.length;
        case STRUCT:
            return (uint)info.members.len;
        default:
            return 0;
    }
}

fn TypeId part_type(TypeTable* types, TypeId type, uint index) {
    TypeInfo* info = types.get(type);
    return info.kind == STRUCT ? types.members_of(type)[(sz)index].type : info.element;
}

<* Fold an operation on a composite value: a SPLAT or a CONSTRUCT of constants becomes a constant, and an EXTRACT of a
   constant, a SPLAT, a CONSTRUCT, or a SHUFFLE becomes the part that it selects. An EXTRACT_DYNAMIC with a constant
   index becomes an EXTRACT. *>
fn void fold_composite(Module* program, Function* f, ValueId id, List{ValueId}* map) {
    TypeTable* types = program.types;
    Inst inst = *f.inst(id);
    TypeId type = machine_type(types, inst.type);
    switch (inst.op) {
        case SPLAT:
            Inst* scalar = f.inst(resolve(map.array_view(), (ValueId)inst.a));
            if (scalar.op != CONSTANT) return;
            List{ConstValue} parts;
            parts.tinit();
            for (uint i = 0; i < part_count(types, type); i++) parts.push(program.constants[(sz)scalar.a]);
            set_constant(f, id, list_constant(program, parts.array_view()));
        case CONSTRUCT:
            uint count = part_count(types, type);
            if (count == 0 || inst.args_count != count) return;
            List{ConstValue} parts;
            parts.tinit();
            foreach (index, arg : f.args_of(&inst)) {
                Inst* part = f.inst(resolve(map.array_view(), (ValueId)arg));
                if (part.op != CONSTANT && part.op != ZERO) return;
                if (machine_type(types, part.type) != machine_type(types, part_type(types, type, (uint)index))) return;
                parts.push(part.op == ZERO ? (ConstValue){} : program.constants[(sz)part.a]);
            }
            set_constant(f, id, list_constant(program, parts.array_view()));
        case EXTRACT_DYNAMIC:
            ValueId index = resolve(map.array_view(), (ValueId)inst.b);
            if (f.inst(index).op != CONSTANT) return;
            TypeId vector = machine_type(types, f.type_of(resolve(map.array_view(), (ValueId)inst.a)));
            if (!in_range(program, f.inst(index), part_count(types, vector))) return;
            f.inst(id).op = EXTRACT;
            f.inst(id).b = (uint)program.constants[(sz)f.inst(index).a].integer;
            fold_composite(
                program: program,
                f:       f,
                id:      id,
                map:     map,
            );
        case EXTRACT:
            ValueId whole = resolve(map.array_view(), (ValueId)inst.a);
            Inst source = *f.inst(whole);
            TypeId whole_type = machine_type(types, source.type);
            switch (source.op) {
                case ZERO:
                    *f.inst(id) = { .op = ZERO, .type = inst.type };
                case CONSTANT:
                    ConstValue value = program.constants[(sz)source.a];
                    if (value.kind != LIST || inst.b >= value.list_count) return;
                    set_constant(f, id, program.add_constant(program.constants[(sz)(value.list_start + inst.b)]));
                case SPLAT:
                    replace_part(
                        types: types,
                        f:     f,
                        id:    id,
                        part:  resolve(map.array_view(), (ValueId)source.a),
                        map:   map,
                    );
                case CONSTRUCT:
                    if (source.args_count != part_count(types, whole_type)) return;
                    ValueId part = resolve(map.array_view(), (ValueId)f.args_of(&source)[inst.b]);
                    replace_part(
                        types: types,
                        f:     f,
                        id:    id,
                        part:  part,
                        map:   map,
                    );
                case SHUFFLE:
                    uint component = f.args_of(&source)[inst.b];
                    uint first_length = part_count(types, machine_type(types, f.type_of((ValueId)source.a)));
                    bool first = component < first_length;
                    f.inst(id).a = first ? source.a : source.b;
                    f.inst(id).b = first ? component : component - first_length;
                    fold_composite(
                        program: program,
                        f:       f,
                        id:      id,
                        map:     map,
                    );
                default:
                    break;
            }
        default:
            break;
    }
}

fn void replace_part(TypeTable* types, Function* f, ValueId id, ValueId part, List{ValueId}* map) {
    if (machine_type(types, f.type_of(part)) != machine_type(types, f.type_of(id))) return;
    map.set((sz)id, part);
}

fn void set_constant(Function* f, ValueId id, uint constant) {
    TypeId type = f.inst(id).type;
    *f.inst(id) = { .op = CONSTANT, .type = type, .a = constant };
}

<* The index in `Module.constants` of a LIST constant with the elements `parts`: an existing one, or a new one. *>
fn uint list_constant(Module* program, ConstValue[] parts) {
    foreach (index, value : program.constants) {
        if (value.kind != LIST || value.list_count != parts.len) continue;
        bool same = true;
        foreach (i, part : parts) {
            if (!same_constant(program.constants[(sz)value.list_start + i], part)) same = false;
        }
        if (same) return (uint)index;
    }
    uint start = (uint)program.constants.len();
    foreach (part : parts) program.constants.push(part);
    return program.add_constant({ .kind = LIST, .list_start = start, .list_count = (uint)parts.len });
}

fn bool same_constant(ConstValue a, ConstValue b) {
    if (a.kind != b.kind) return false;
    switch (a.kind) {
        case NONE: return true;
        case INT: return a.integer == b.integer;
        case FLOAT: return bitcast(a.real, ulong) == bitcast(b.real, ulong);
        case BOOL: return a.boolean == b.boolean;
        case LIST: return a.list_start == b.list_start && a.list_count == b.list_count;
        default: return false;
    }
}

<* The value of `id` when it is an integer or a bool CONSTANT, or null. *>
fn ConstValue* scalar_constant(Module* program, Function* f, ValueId id) {
    Inst* inst = f.inst(id);
    if (inst.op != CONSTANT) return null;
    ConstValue* value = program.constants.get_ref((sz)inst.a);
    if (value.kind != INT && value.kind != BOOL) return null;
    return value;
}

<* True when `value` as the second operand of `op` gives the first operand. *>
fn bool is_neutral(Op op, int128 value) {
    switch (op) {
        case ADD:
        case SUB:
        case BIT_OR:
        case BIT_XOR:
        case SHL:
        case SHR:
            return value == 0;
        case MUL:
        case DIV:
            return value == 1;
        default:
            return false;
    }
}

<* The value of `inst` on the constants `x` and `y`, whose types are `operands`, in the range of the type of `inst`.
   False when the operation is not folded: a division or a remainder by zero or of a signed value by -1, and a shift
   by the width of the type or more. *>
fn bool fold_value(TypeTable* types, Inst inst, TypeId[2] operands, ConstValue x, ConstValue y, ConstValue* value) {
    if (x.kind == BOOL) {
        switch (inst.op) {
            case NOT: *value = check::bool_value(!x.boolean);
            case EQ: *value = check::bool_value(x.boolean == y.boolean);
            case NE: *value = check::bool_value(x.boolean != y.boolean);
            default: return false;
        }
        return true;
    }
    if (types.kind(operands[0]) != INTEGER || types.kind(operands[1]) != INTEGER) return false;
    TypeId result = types.flat(inst.type);
    int128 a = wrap_integer(types.get(operands[0]), x.integer);
    int128 b = wrap_integer(types.get(operands[1]), y.integer);
    switch (inst.op) {
        case ADD: *value = check::int_value(a + b);
        case SUB: *value = check::int_value(a - b);
        case MUL: *value = check::int_value(a * b);
        case DIV:
        case REM:
            if (b == 0 || (b == -1 && types.is_signed(operands[0]))) return false;
            *value = check::int_value(inst.op == DIV ? a / b : a % b);
        case BIT_AND: *value = check::int_value(a & b);
        case BIT_OR: *value = check::int_value(a | b);
        case BIT_XOR: *value = check::int_value(a ^ b);
        case SHL:
        case SHR:
            if (b < 0 || b >= types.bits(operands[0])) return false;
            *value = check::int_value(inst.op == SHL ? a << (uint)b : a >> (uint)b);
        case NEG: *value = check::int_value(-a);
        case BIT_NOT: *value = check::int_value(~a);
        case CONVERT:
            if (types.kind(result) != INTEGER) return false;
            *value = check::int_value(a);
        case EQ: *value = check::bool_value(a == b);
        case NE: *value = check::bool_value(a != b);
        case LT: *value = check::bool_value(a < b);
        case LE: *value = check::bool_value(a <= b);
        case GT: *value = check::bool_value(a > b);
        case GE: *value = check::bool_value(a >= b);
        default: return false;
    }
    if (value.kind == INT) value.integer = wrap_integer(types.get(result), value.integer);
    return true;
}

<* `value` in the range of the integer type `info`, as the GPU computes it: the low bits, with the sign of the type. *>
fn int128 wrap_integer(TypeInfo* info, int128 value) {
    uint bits = info.size * 8;
    uint128 mask = ((uint128)1 << bits) - 1;
    uint128 low = (uint128)value & mask;
    if (info.is_signed && (low >> (bits - 1)) != 0) return (int128)(low | ~mask);
    return (int128)low;
}

// --- Remove dead code ---

<* Remove each instruction without an effect whose value no kept instruction and no item uses. Values that only use
   each other go too, such as a MERGE of a loop header and the value at the end of the loop. *>
fn void remove_dead_code(Function* f) {
    List{ValueId} order;
    order.tinit();
    List{ValueId} work;
    work.tinit();
    find_roots(
        f:     f,
        block: f.body,
        order: &order,
        work:  &work,
    );
    foreach (id : order) {
        if (!is_removable(f.inst(id).op)) work.push(id);
    }
    List{bool} live;
    live.tinit();
    foreach (inst : f.insts) live.push(false);
    while (work.len() > 0) {
        ValueId id = work.pop()!!;
        if (live[(sz)id]) continue;
        live.set((sz)id, true);
        @each_operand(f, f.inst(id); ValueId operand) {
            work.push(operand);
        };
    }
    foreach (id : order) {
        Inst* inst = f.inst(id);
        if (!live[(sz)id] && is_removable(inst.op)) inst.op = NONE;
    }
}

<* Add each instruction of `block` and of its nested blocks to `order`, and each value that an item uses to `work`. *>
fn void find_roots(Function* f, BlockId block, List{ValueId}* order, List{ValueId}* work) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind == INST) {
            if (f.inst(item.value).op != NONE) order.push(item.value);
            continue;
        }
        if (item.value != NO_VALUE) work.push(item.value);
        if (item.back != NO_VALUE) work.push(item.back);
        @each_block(f, item; BlockId nested) {
            find_roots(
                f:     f,
                block: nested,
                order: order,
                work:  work,
            );
        };
    }
}

<* Run `@body` for each value operand of `inst` that is not NO_VALUE. *>
macro @each_operand(Function* f, Inst* inst; @body(ValueId operand)) {
    ValueFields fields = value_fields(inst.op);
    if (fields.a && inst.a != (uint)NO_VALUE) @body((ValueId)inst.a);
    if (fields.b && inst.b != (uint)NO_VALUE) @body((ValueId)inst.b);
    if (fields.c && inst.c != (uint)NO_VALUE) @body((ValueId)inst.c);
    if (fields.args) {
        foreach (arg : f.args_of(inst)) {
            if (arg != (uint)NO_VALUE) @body((ValueId)arg);
        }
    }
}

// --- Compact ---

<* Copy the function without its removed instructions, its unused slots, and the items and blocks that the code does
   not reach, so the list of instructions holds only the code that the writer writes. *>
fn void compact_function(Module* program, Function* f) {
    Function old = *f;
    Allocator allocator = program.allocator;
    f.slots = {};
    f.insts = {};
    f.args = {};
    f.items = {};
    f.blocks = {};
    f.switches = {};
    f.switch_targets = {};
    f.switch_bodies = {};
    f.slots.init(allocator);
    f.insts.init(allocator);
    f.args.init(allocator);
    f.items.init(allocator);
    f.blocks.init(allocator);
    f.switches.init(allocator);
    f.switch_targets.init(allocator);
    f.switch_bodies.init(allocator);
    f.insts.push({});
    f.items.push({});
    f.blocks.push({});
    Copier copier = { .source = &old, .target = f };
    copier.merges.tinit();
    copier.values.tinit();
    foreach (inst : old.insts) copier.values.push(NO_VALUE);
    List{bool} used;
    used.tinit();
    foreach (&slot : old.slots) used.push(slot.pointer_param != 0);
    mark_used_slots(&old, old.body, used.array_view());
    copier.slots.tinit();
    foreach (index, &slot : old.slots) {
        if (!used[index]) {
            copier.slots.push(NO_SLOT);
            continue;
        }
        SlotId copy = f.add_slot(slot.name, slot.type, slot.span);
        f.slots.get_ref((sz)copy).pointer_param = slot.pointer_param;
        copier.slots.push(copy);
    }
    f.body = copier.copy_block(old.body);
    copier.finish_merges();
    old.slots.free();
    old.insts.free();
    old.args.free();
    old.items.free();
    old.blocks.free();
    old.switches.free();
    old.switch_targets.free();
    old.switch_bodies.free();
}

fn void mark_used_slots(Function* f, BlockId block, bool[] used) {
    ItemId id = f.block(block).first;
    while (id != NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        if (item.kind != INST) {
            @each_block(f, item; BlockId nested) {
                mark_used_slots(f, nested, used);
            };
            continue;
        }
        Inst* inst = f.inst(item.value);
        if (inst.op != NONE && has_slot(inst.op)) used[(sz)inst.a] = true;
    }
}
