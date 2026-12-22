module c3slc::ir;
import std::collections::list, std::collections::map;
import c3sl, c3slc, c3slc::check @public;

faultdef NOT_CONSTANT;

<* A step of a path that a run-time value selects: an element of an array or a component of a vector. *>
const uint DYNAMIC_STEP = uint::max;
<* In `AccessUse.origin` of a RESOURCE use: the index is a constant, or the variable is one resource. *>
const uint NO_ORIGIN = uint::max;
<* Origin 0 of each table: run-time data that the analysis does not follow. *>
const uint UNKNOWN_ORIGIN = 0;
<* Origin 1 of each table: a literal. It keeps a constant alternative of a variable or a ternary in view. *>
const uint CONSTANT_ORIGIN = 1;
<* Sequence 0 of each table: the empty path. *>
const uint EMPTY_PATH = 0;
<* A value with more parts gets the one part UNKNOWN_ORIGIN. *>
const sz MAX_PARTS = 32;
const uint MAX_ACCESS_PASSES = 64;
<* A chain of more pointers gives an unknown address. *>
const uint MAX_POINTER_CHAIN = 16;
<* A path with more steps gives an unknown origin. *>
const sz MAX_STEPS = 64;
<* An address offset beyond this from a pointer to a type of an unknown size counts as an index. *>
const long MAX_UNSIZED_OFFSET = 1 << 20;

enum OriginKind : char {
    UNKNOWN,
    PARAM,
    PUSH,
    BUFFER,
    ADDRESS,
    MEMORY,
    CONSTANT,
}

enum UseKind : char {
    RESOURCE,
    MEMORY,
    BUFFER,
}

<* Where a value comes from (architecture, section 5). UNKNOWN: run-time data that the analysis does not
   follow. PARAM: the parameter `root` of the function `function`, in the summary of that function. PUSH: the
   push parameter `root` of the entry point `function`. BUFFER: the buffer binding `root`. ADDRESS: the GPU
   address `base`, a pointer origin, plus `offset` bytes and run-time indexes: `indexed` for an index of an
   element of the pointee, and the sequence `strides` for the strides of the other indexes. MEMORY: the value
   of the type `type` in GPU memory at the ADDRESS `base`. `steps` is a sequence of member and element numbers
   that selects a part of the value, with DYNAMIC_STEP for a run-time element. `repeated` marks an ADDRESS
   whose chain of pointers reaches the pointee type of `base` more than one time. *>
struct Origin {
    OriginKind kind;
    bool indexed;
    bool repeated;
    uint root;
    uint function;
    uint base;
    long offset;
    TypeId type;
    uint steps;
    uint strides;
}

struct Sequence {
    uint start;
    uint count;
}

<* One part of a value: the part at the path `path`, a sequence, comes from `origin`. *>
struct Part {
    uint path;
    uint origin;
}

<* One access of a resource or of memory (language, section 7). RESOURCE: a use of the resource variable
   `global`, whose index has a part from `origin`, or NO_ORIGIN when the index is a constant or the variable is
   one resource; `combined` is set when other parts make the index too. MEMORY: an access of the GPU memory at
   the ADDRESS `origin`, or at an unknown address (UNKNOWN_ORIGIN) that holds `type`. BUFFER: an access of the
   buffer binding `global`. `conditional` is set when the access runs only under a condition. `span` is the
   statement of the access, or the call that passes the index or the address to the function of the access. *>
struct AccessUse {
    UseKind kind;
    bool combined;
    bool conditional;
    c3sl::AccessFlags access;
    uint global;
    uint origin;
    TypeId type;
    SourceSpan span;
}

<* The origins and the sequences of the access analysis of a program. *>
struct AccessTable {
    List{Origin} origins;
    List{Sequence} sequences;
    List{uint} words;
}

<* The result of a function for its callers: the parts of its result, and of the memory of each `by_pointer`
   parameter when it returns. *>
struct AccessSummary {
    List{Part} result;
    List{Part}[] outs;
}

struct AccessAnalysis {
    Module* program;
    AccessTable* table;
    HashMap{String, uint} origin_ids;
    HashMap{String, uint} sequence_ids;
    AccessSummary[] summaries;
    uint function;
    List{Part}[] values;
    List{Part}[] slots;
    bool[] full_slots;
    bool[] consumed;
    SourceSpan[] resource_spans;
    bool[] resource_conditions;
    List{AccessUse} uses;
    List{Part} result;
    bool changed;
}

fn uint[] AccessTable.words_of(&self, uint sequence) {
    Sequence range = self.sequences[sequence];
    return self.words.array_view()[range.start:range.count];
}

fn Origin AccessTable.get(&self, uint origin) => self.origins[origin];

<* Infer the accesses of resources and memory of each function, and put them in `Function.accesses`
   (language, section 7). The pass runs on the IR before the optimizer, so the result is the same with -O0. A
   function has its accesses in terms of its parameters. An entry point has them in terms of its push block, its
   buffer bindings, and GPU memory. *>
fn void infer_access(Module* program) {
    AccessTable* table = &program.access;
    AccessAnalysis analysis = { .program = program, .table = table };
    analysis.origin_ids.init(mem);
    analysis.sequence_ids.init(mem);
    analysis.summaries = alloc::new_array(mem, AccessSummary, program.functions.len());
    defer {
        foreach (&summary : analysis.summaries) {
            summary.result.free();
            foreach (&out : summary.outs) out.free();
            alloc::free(mem, summary.outs.ptr);
        }
        alloc::free(mem, analysis.summaries.ptr);
        analysis.origin_ids.free();
        analysis.sequence_ids.free();
    }
    table.origins.clear();
    table.sequences.clear();
    table.words.clear();
    (void)analysis.origin({ .kind = UNKNOWN });
    (void)analysis.origin({ .kind = CONSTANT });
    (void)analysis.sequence({});
    @pool() {
        List{uint} order;
        order.tinit();
        List{bool} seen;
        seen.tinit();
        foreach (&f : program.functions) seen.push(false);
        for (uint i = 0; i < program.functions.len(); i++) {
            add_after_callees(
                program: program,
                index:   i,
                order:   &order,
                seen:    &seen,
            );
        }
        foreach (index : order) analysis.analyze(index);
    };
}

fn Function* AccessAnalysis.current(&self) => self.program.functions.get_ref((sz)self.function);

<* The id of the origin `value`, which the table gets when it is new. *>
fn uint AccessAnalysis.origin(&self, Origin value) {
    String key = string::tformat(
        "%d %d %d %d %d %d %d %d %d %d", value.kind.ordinal, value.indexed, value.repeated, value.root, value.function,
        value.base, value.offset, value.type, value.steps, value.strides);
    if (try id = self.origin_ids.get(key)) return id;
    uint id = (uint)self.table.origins.len();
    self.table.origins.push(value);
    self.origin_ids.set(key, id);
    return id;
}

fn uint AccessAnalysis.sequence(&self, uint[] words) {
    DString key;
    key.tinit();
    foreach (word : words) key.appendf("%d,", word);
    if (try id = self.sequence_ids.get(key.str_view())) return id;
    uint id = (uint)self.table.sequences.len();
    self.table.sequences.push({ .start = (uint)self.table.words.len(), .count = (uint)words.len });
    foreach (word : words) self.table.words.push(word);
    self.sequence_ids.set(key.str_view(), id);
    return id;
}

fn uint AccessAnalysis.join(&self, uint first, uint second) {
    if (first == EMPTY_PATH) return second;
    if (second == EMPTY_PATH) return first;
    List{uint} words;
    words.tinit();
    foreach (word : self.table.words_of(first)) words.push(word);
    foreach (word : self.table.words_of(second)) words.push(word);
    return self.sequence(words.array_view());
}

fn uint AccessAnalysis.rest(&self, uint path) => self.sequence(self.table.words_of(path)[1..]);

<* The analysis of one function, after its callees. It walks the function until the parts of its local
   variables do not change. *>
fn void AccessAnalysis.analyze(&self, uint index) {
    self.function = index;
    Function* f = self.current();
    AccessSummary* summary = &self.summaries[index];
    summary.result.init(mem);
    summary.outs = alloc::new_array(mem, List{Part}, f.params.len());
    foreach (&out : summary.outs) out.init(mem);
    f.accesses.clear();
    @pool() {
        self.slots = alloc::new_array(tmem, List{Part}, f.slots.len());
        self.full_slots = alloc::new_array(tmem, bool, f.slots.len());
        foreach (slot_index, &slot : self.slots) {
            slot.tinit();
            uint param = f.slots[slot_index].pointer_param;
            if (param != 0) {
                Origin origin = { .kind = PARAM, .root = param - 1, .function = index };
                slot.push({ EMPTY_PATH, self.origin(origin) });
            }
        }
        for (uint pass = 0; ; pass++) {
            self.walk_function();
            if (!self.changed) break;
            if (pass + 1 < MAX_ACCESS_PASSES) continue;
            foreach (slot_index, &slot : self.slots) {
                slot.clear();
                slot.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
                self.full_slots[slot_index] = true;
            }
            self.walk_function();
            break;
        }
        foreach (use : self.uses) f.accesses.push(use);
        foreach (part : self.result) summary.result.push(part);
        foreach (slot_index, slot : f.slots) {
            if (slot.pointer_param == 0) continue;
            foreach (part : self.slots[slot_index]) summary.outs[slot.pointer_param - 1].push(part);
        }
    };
}

<* One walk of the current function. It sets `changed` when a local variable gets a new part. *>
fn void AccessAnalysis.walk_function(&self) {
    Function* f = self.current();
    sz count = f.insts.len();
    self.changed = false;
    self.values = alloc::new_array(tmem, List{Part}, count);
    foreach (&value : self.values) value.tinit();
    self.consumed = alloc::new_array(tmem, bool, count);
    self.resource_spans = alloc::new_array(tmem, SourceSpan, count);
    self.resource_conditions = alloc::new_array(tmem, bool, count);
    self.uses.tinit();
    self.result.tinit();
    (void)self.walk_block(f.body, false);
    foreach (id, &inst : f.insts) {
        if (inst.op != RESOURCE || self.consumed[id]) continue;
        self.select(
            global:      inst.a,
            index:       (ValueId)inst.b,
            access:      { .query = true },
            span:        self.resource_spans[id],
            conditional: self.resource_conditions[id],
        );
    }
}

<* Walk the items of `block`. True when control can leave the block before its end. After such an item, the
   rest of the block is conditional. *>
fn bool AccessAnalysis.walk_block(&self, BlockId block, bool conditional) {
    if (block == NO_BLOCK) return false;
    bool left = false;
    for (ItemId id = self.current().block(block).first; id != NO_ITEM; id = self.current().item(id).next) {
        if (self.walk_item(id, conditional || left)) left = true;
    }
    return left;
}

fn bool AccessAnalysis.walk_item(&self, ItemId id, bool conditional) {
    Item item = *self.current().item(id);
    switch (item.kind) {
        case INST:
            return self.walk_inst(item, conditional);
        case IF:
            bool left = self.walk_block(item.first, true);
            if (self.walk_block(item.second, true)) left = true;
            return left;
        case LOOP:
            bool left = self.walk_block(item.first, conditional);
            bool once = item.value == NO_VALUE;
            if (self.walk_block(item.second, once ? conditional || left : true)) left = true;
            if (self.walk_block(item.third, true)) left = true;
            return left;
        case SWITCH:
            Function* f = self.current();
            SwitchInfo info = f.switches[(sz)item.index];
            bool left = false;
            for (uint body = 0; body < info.bodies_count; body++) {
                if (self.walk_block(f.switch_bodies[(sz)(info.bodies_start + body)], true)) left = true;
            }
            return left;
        case RETURN:
            if (item.value != NO_VALUE) self.add_parts(&self.result, self.values[(sz)item.value]);
            return true;
        case BREAK:
        case CONTINUE:
            return true;
        case NEXTCASE:
            return false;
    }
}

<* Find the parts of the value of one instruction, and record its accesses. True when the instruction ends the
   invocation. *>
fn bool AccessAnalysis.walk_inst(&self, Item item, bool conditional) {
    Function* f = self.current();
    ValueId id = item.value;
    Inst inst = *f.inst(id);
    uint[] args = f.args_of(&inst);
    List{Part}* out = &self.values[(sz)id];
    bool ends = false;
    switch (inst.op) {
        case CONSTANT:
        case ZERO:
            out.push({ EMPTY_PATH, CONSTANT_ORIGIN });
        case RESOURCE:
            self.resource_spans[(sz)id] = item.span;
            self.resource_conditions[(sz)id] = conditional;
        case PARAM:
            Origin origin = { .kind = PARAM, .root = inst.a, .function = self.function };
            out.push({ EMPTY_PATH, self.origin(origin) });
        case INPUT:
            if (f.params[(sz)inst.a].role == PUSH) {
                Origin origin = { .kind = PUSH, .root = inst.a, .function = self.function };
                out.push({ EMPTY_PATH, self.origin(origin) });
            } else {
                out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
            }
        case LOAD:
            List{Part} parts = self.slots[(sz)inst.a];
            foreach (arg : args) parts = self.project(parts, self.step_of((ValueId)arg));
            self.add_parts(out, parts);
        case STORE:
            self.add_to_slot(inst.a, self.embed(self.values[(sz)inst.b], self.path_of(args)));
        case SLOT_POINTER:
            self.add_parts(out, self.slots[(sz)inst.a]);
        case GLOBAL_LOAD:
            if (!self.is_buffer(inst.a)) {
                out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
                break;
            }
            List{Part} parts;
            parts.tinit();
            parts.push({ EMPTY_PATH, self.origin({ .kind = BUFFER, .root = inst.a }) });
            foreach (arg : args) parts = self.project(parts, self.step_of((ValueId)arg));
            self.add_parts(out, parts);
            self.buffer_access(inst.a, { .read = true }, item.span, conditional);
        case GLOBAL_STORE:
            if (self.is_buffer(inst.a)) self.buffer_access(inst.a, { .write = true }, item.span, conditional);
        case GLOBAL_ATOMIC:
            if (self.is_buffer(inst.a)) self.buffer_access(inst.a, { .atomic = true }, item.span, conditional);
            out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
        case ARRAY_LENGTH:
            self.buffer_access(inst.a, { .query = true }, item.span, conditional);
            out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
        case GPU_LOAD:
            self.memory_access(
                address:     (ValueId)inst.a,
                type:        inst.type,
                access:      { .read = true },
                out:         out,
                span:        item.span,
                conditional: conditional,
            );
        case GPU_STORE:
            self.memory_access(
                address:     (ValueId)inst.a,
                type:        f.inst((ValueId)inst.b).type,
                access:      { .write = true },
                out:         null,
                span:        item.span,
                conditional: conditional,
            );
        case GPU_ATOMIC:
            self.memory_access(
                address:     (ValueId)inst.a,
                type:        inst.type,
                access:      { .atomic = true },
                out:         null,
                span:        item.span,
                conditional: conditional,
            );
            out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
        case RESOURCE_METHOD:
            self.resource_method(inst, args, item.span, conditional);
            out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
        case RAY_QUERY_METHOD:
        case RAY_FUNCTION:
            foreach (arg : args) self.use_resource((ValueId)arg, { .read = true }, item.span, conditional);
            out.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
            if (inst.op == RAY_FUNCTION) {
                RayFunction kind = RayFunction::from_ordinal(inst.a);
                ends = kind == IGNORE_INTERSECTION || kind == TERMINATE_RAY;
            }
        case DISCARD:
        case EMIT_MESH_TASKS:
            ends = true;
        case CALL:
            self.call(item, inst, args, conditional);
        case EXTRACT:
            self.add_parts(out, self.project(self.values[(sz)inst.a], inst.b));
        case EXTRACT_DYNAMIC:
            self.add_parts(out, self.project(self.values[(sz)inst.a], DYNAMIC_STEP));
        case CONSTRUCT:
            self.construct(inst, args, out);
        case ADD:
        case SUB:
            if (!self.address_arithmetic(inst, out)) self.combine(inst, args, out);
        case SHUFFLE:
        case MERGE:
            List{uint} operands;
            operands.tinit();
            operands.push(inst.a);
            if (inst.op == SHUFFLE) operands.push(inst.b);
            if (inst.op == MERGE) operands.push_all(args);
            self.add_operands(operands.array_view(), out);
        default:
            self.combine(inst, args, out);
    }
    self.limit(out);
    return ends;
}

fn bool AccessAnalysis.is_buffer(&self, uint global) {
    GlobalKind kind = self.program.globals[(sz)global].kind;
    return kind == UNIFORM_BUFFER || kind == STORAGE_BUFFER;
}

<* The parts of an operation that computes a new value from its operands: the parts of the one operand that
   has parts, or, when more than one has parts, all of them and UNKNOWN_ORIGIN. So the value is not one member
   when it mixes more than one. *>
fn void AccessAnalysis.combine(&self, Inst inst, uint[] args, List{Part}* out) {
    ValueFields fields = value_fields(inst.op);
    List{uint} operands;
    operands.tinit();
    if (fields.a) operands.push(inst.a);
    if (fields.b) operands.push(inst.b);
    if (fields.c) operands.push(inst.c);
    if (fields.args) {
        foreach (arg : args) operands.push(arg);
    }
    if (self.add_operands(operands.array_view(), out) > 1) self.add_part(out, { EMPTY_PATH, UNKNOWN_ORIGIN });
}

<* Add the flat parts of `operands` to `out`, and return how many operands add parts. A literal operand adds
   nothing, so `index - 1` has the parts of `index`; only operands that are all literals give CONSTANT_ORIGIN. *>
fn uint AccessAnalysis.add_operands(&self, uint[] operands, List{Part}* out) {
    uint with_parts = 0;
    bool literal = false;
    foreach (operand : operands) {
        if (operand == (uint)NO_VALUE || self.values[operand].len() == 0) continue;
        if (is_literal(self.values[operand])) {
            literal = true;
            continue;
        }
        with_parts++;
        self.add_parts(out, self.flatten(self.values[operand]));
    }
    if (with_parts == 0 && literal) self.add_part(out, { EMPTY_PATH, CONSTANT_ORIGIN });
    return with_parts;
}

fn void AccessAnalysis.construct(&self, Inst inst, uint[] args, List{Part}* out) {
    TypeInfo* info = self.program.types.get(self.program.types.flat(inst.type));
    bool by_position = info.kind == STRUCT || info.kind == ARRAY || (info.kind == VECTOR && info.length == args.len);
    if (!by_position) {
        self.add_operands(args, out);
        return;
    }
    foreach (position, arg : args) {
        uint[1] step = { (uint)position };
        self.add_parts(out, self.embed(self.values[arg], self.sequence(step[..])));
    }
}

fn void AccessAnalysis.add_part(&self, List{Part}* list, Part part) {
    foreach (other : *list) {
        if (other.path == part.path && other.origin == part.origin) return;
    }
    list.push(part);
}

fn void AccessAnalysis.add_parts(&self, List{Part}* list, List{Part} parts) {
    foreach (part : parts) self.add_part(list, part);
}

fn void AccessAnalysis.limit(&self, List{Part}* list) {
    if (list.len() <= MAX_PARTS) return;
    list.clear();
    list.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
}

<* Add `parts` to the local variable `slot`. A variable with too many parts keeps the one part UNKNOWN_ORIGIN,
   so the walk ends. *>
fn void AccessAnalysis.add_to_slot(&self, uint slot, List{Part} parts) {
    if (self.full_slots[slot]) return;
    List{Part}* list = &self.slots[slot];
    sz before = list.len();
    self.add_parts(list, parts);
    if (list.len() == before) return;
    self.changed = true;
    if (list.len() <= MAX_PARTS) return;
    list.clear();
    list.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
    self.full_slots[slot] = true;
}

fn List{Part} AccessAnalysis.flatten(&self, List{Part} parts) {
    List{Part} result;
    result.tinit();
    foreach (part : parts) self.add_part(&result, { EMPTY_PATH, part.origin });
    return result;
}

fn List{Part} AccessAnalysis.embed(&self, List{Part} parts, uint prefix) {
    List{Part} result;
    result.tinit();
    foreach (part : parts) self.add_part(&result, { self.join(prefix, part.path), part.origin });
    return result;
}

<* The parts of the part `step` of a value with `parts`. *>
fn List{Part} AccessAnalysis.project(&self, List{Part} parts, uint step) {
    List{Part} result;
    result.tinit();
    foreach (part : parts) {
        if (part.path == EMPTY_PATH) {
            self.add_part(&result, { EMPTY_PATH, self.child(part.origin, step) });
            continue;
        }
        uint head = self.table.words_of(part.path)[0];
        if (head != step && head != DYNAMIC_STEP && step != DYNAMIC_STEP) continue;
        self.add_part(&result, { self.rest(part.path), part.origin });
    }
    return result;
}

<* The origin of the part `step` of the value of `origin`. An address and a `GpuPtr` have one part, the address. *>
fn uint AccessAnalysis.child(&self, uint origin, uint step) {
    Origin value = self.table.get(origin);
    if (value.kind == UNKNOWN || value.kind == ADDRESS || value.kind == CONSTANT) return origin;
    if (self.is_pointer(origin)) return origin;
    uint[] steps = self.table.words_of(value.steps);
    if (steps.len >= MAX_STEPS) return UNKNOWN_ORIGIN;
    List{uint} words;
    words.tinit();
    foreach (word : steps) words.push(word);
    words.push(step);
    value.steps = self.sequence(words.array_view());
    return self.origin(value);
}

fn uint AccessAnalysis.step_of(&self, ValueId value) {
    long? constant = self.constant_of(value);
    if (catch constant) return DYNAMIC_STEP;
    return constant < 0 || constant >= (long)DYNAMIC_STEP ? DYNAMIC_STEP : (uint)constant;
}

fn uint AccessAnalysis.path_of(&self, uint[] args) {
    List{uint} steps;
    steps.tinit();
    foreach (arg : args) steps.push(self.step_of((ValueId)arg));
    return self.sequence(steps.array_view());
}

<* The value of an integer that the instructions compute from constants. *>
fn long? AccessAnalysis.constant_of(&self, ValueId id, uint depth = 0) {
    if (id == NO_VALUE || depth > 16) return NOT_CONSTANT~;
    Inst* inst = self.current().inst(id);
    switch (inst.op) {
        case CONSTANT:
            ConstValue value = self.program.constants[(sz)inst.a];
            if (value.kind != INT) return NOT_CONSTANT~;
            return (long)value.integer;
        case ZERO:
            return 0;
        case CONVERT:
            return self.constant_of((ValueId)inst.a, depth + 1);
        case ADD:
            return self.constant_of((ValueId)inst.a, depth + 1)! + self.constant_of((ValueId)inst.b, depth + 1)!;
        case SUB:
            return self.constant_of((ValueId)inst.a, depth + 1)! - self.constant_of((ValueId)inst.b, depth + 1)!;
        case MUL:
            return self.constant_of((ValueId)inst.a, depth + 1)! * self.constant_of((ValueId)inst.b, depth + 1)!;
        default:
            return NOT_CONSTANT~;
    }
}

<* The constant factor of a run-time offset, as `i * 16`, or 0 when it is unknown. *>
fn long AccessAnalysis.stride_of(&self, ValueId id) {
    Inst* inst = self.current().inst(id);
    switch (inst.op) {
        case MUL:
            if (try factor = self.constant_of((ValueId)inst.b)) return factor;
            if (try factor = self.constant_of((ValueId)inst.a)) return factor;
        case SHL:
            if (try shift = self.constant_of((ValueId)inst.b)) return shift >= 0 && shift < 62 ? (long)1 << shift : 0;
        case CONVERT:
            return self.stride_of((ValueId)inst.a);
        default:
            break;
    }
    return 0;
}

<* The type of the value of `origin`. *>
fn TypeId AccessAnalysis.type_of(&self, uint origin) => origin_type(self.program, origin);

<* True when the value of `origin` is a GPU address: an ADDRESS, a `GpuPtr`, a `GpuAddress`, or a local
   pointer. *>
fn bool AccessAnalysis.is_pointer(&self, uint origin) {
    if (self.table.get(origin).kind == ADDRESS) return true;
    TypeId type = self.type_of(origin);
    if (type == check::POISON_TYPE) return false;
    TypeTable* types = self.program.types;
    if (types.get(type).is_gpu_address) return true;
    TypeInfo* info = types.get(types.flat(type));
    return info.is_gpu_ptr || info.kind == POINTER;
}

<* ADD and SUB of a GPU address and an offset: the parts are addresses with the new offset. False for other
   operands. *>
fn bool AccessAnalysis.address_arithmetic(&self, Inst inst, List{Part}* out) {
    List{Part} left = self.values[(sz)inst.a];
    List{Part} right = self.values[(sz)inst.b];
    bool left_address = self.has_address(left);
    bool right_address = self.has_address(right);
    if (left_address == right_address) return false;
    if (right_address && inst.op == SUB) return false;
    List{Part} parts = left_address ? left : right;
    ValueId offset = left_address ? (ValueId)inst.b : (ValueId)inst.a;
    long sign = inst.op == SUB ? -1 : 1;
    foreach (part : parts) {
        if (part.origin == UNKNOWN_ORIGIN || !self.is_pointer(part.origin)) {
            self.add_part(out, { EMPTY_PATH, UNKNOWN_ORIGIN });
            continue;
        }
        Origin address = self.address_of(part.origin);
        if (try constant = self.constant_of(offset)) {
            address.offset += sign * constant;
        } else {
            self.add_stride(&address, self.stride_of(offset));
        }
        self.add_part(out, { EMPTY_PATH, self.address(address) });
    }
    return true;
}

fn bool AccessAnalysis.has_address(&self, List{Part} parts) {
    foreach (part : parts) {
        if (part.origin != UNKNOWN_ORIGIN && self.is_pointer(part.origin)) return true;
    }
    return false;
}

<* The ADDRESS form of a pointer origin, which is not in the table yet. *>
fn Origin AccessAnalysis.address_of(&self, uint pointer) {
    Origin value = self.table.get(pointer);
    if (value.kind == ADDRESS) return value;
    return { .kind = ADDRESS, .base = pointer };
}

fn void AccessAnalysis.add_stride(&self, Origin* address, long stride) {
    long size = self.pointee_size(address.base);
    if (stride <= 0 || (size > 0 && stride % size == 0)) {
        address.indexed = true;
        return;
    }
    List{uint} strides;
    strides.tinit();
    bool added = false;
    foreach (other : self.table.words_of(address.strides)) {
        if (!added && (long)other >= stride) {
            if ((long)other != stride) strides.push((uint)stride);
            added = true;
        }
        strides.push(other);
    }
    if (!added) strides.push((uint)stride);
    address.strides = self.sequence(strides.array_view());
}

fn long AccessAnalysis.pointee_size(&self, uint pointer) {
    TypeId pointee = pointee_type(self.program, pointer);
    return pointee == check::POISON_TYPE ? 0 : (long)self.program.types.get(pointee).size;
}

<* The id of an ADDRESS. An offset outside one element of the pointee selects another element, so it counts
   as an index. When the chain of pointers that reaches the address reaches the same pointee type before, the
   address moves to that earlier pointer and is `repeated`, so a walk through a linked list ends. A chain that is
   too long gives UNKNOWN_ORIGIN. *>
fn uint AccessAnalysis.address(&self, Origin address) {
    TypeTable* types = self.program.types;
    TypeId pointee = pointee_type(self.program, address.base);
    uint current = address.base;
    for (uint depth = 0; ; depth++) {
        if (depth > MAX_POINTER_CHAIN) return UNKNOWN_ORIGIN;
        Origin holder = self.table.get(current);
        if (holder.kind != MEMORY) break;
        uint pointer = self.table.get(holder.base).base;
        TypeId earlier = pointee_type(self.program, pointer);
        if (pointee != check::POISON_TYPE && earlier != check::POISON_TYPE
            && types.flat(earlier) == types.flat(pointee)) {
            address.base = pointer;
            address.repeated = true;
        }
        current = pointer;
    }
    long size = self.pointee_size(address.base);
    if (size > 0 && (address.offset < 0 || address.offset >= size)) {
        address.offset = ((address.offset % size) + size) % size;
        address.indexed = true;
    } else if (size == 0 && (address.offset > MAX_UNSIZED_OFFSET || address.offset < -MAX_UNSIZED_OFFSET)) {
        address.offset = 0;
        address.indexed = true;
    }
    return self.origin(address);
}

<* The MEMORY origin of the value of `type` at `address`. *>
fn uint AccessAnalysis.memory(&self, uint address, TypeId type) {
    if (address == UNKNOWN_ORIGIN) return UNKNOWN_ORIGIN;
    return self.origin({ .kind = MEMORY, .base = address, .type = type });
}

<* Record an access of GPU memory at the address `address`, and put the parts of the value that it reads in
   `out`, when `out` is not null. *>
fn void AccessAnalysis.memory_access(
    &self,
    ValueId address,
    TypeId type,
    c3sl::AccessFlags access,
    List{Part}* out,
    SourceSpan span,
    bool conditional,
) {
    bool unknown = self.values[(sz)address].len() == 0;
    foreach (part : self.values[(sz)address]) {
        if (part.origin == UNKNOWN_ORIGIN || part.origin == CONSTANT_ORIGIN) {
            unknown = true;
            continue;
        }
        uint origin = self.address(self.address_of(part.origin));
        self.record({
            .kind        = MEMORY,
            .access      = access,
            .origin      = origin,
            .type        = type,
            .span        = span,
            .conditional = conditional,
        });
        if (out) self.add_part(out, { EMPTY_PATH, self.memory(origin, type) });
    }
    if (!unknown) return;
    self.record({
        .kind        = MEMORY,
        .access      = access,
        .origin      = UNKNOWN_ORIGIN,
        .type        = type,
        .span        = span,
        .conditional = conditional,
    });
    if (out) self.add_part(out, { EMPTY_PATH, UNKNOWN_ORIGIN });
}

fn void AccessAnalysis.buffer_access(&self, uint global, c3sl::AccessFlags access, SourceSpan span, bool conditional) {
    self.record({
        .kind        = BUFFER,
        .access      = access,
        .global      = global,
        .origin      = NO_ORIGIN,
        .span        = span,
        .conditional = conditional,
    });
}

<* Record the use of each resource of a method: the resource with the access of the method, and a sampler as
   a sampled resource. *>
fn void AccessAnalysis.resource_method(&self, Inst inst, uint[] args, SourceSpan span, bool conditional) {
    ResourceMethod method = ResourceMethod::from_ordinal(inst.a & 0xFF);
    if (method == ATOMIC) {
        self.select(
            global:      inst.b,
            index:       (ValueId)inst.c,
            access:      { .atomic = true },
            span:        span,
            conditional: conditional,
        );
        return;
    }
    foreach (position, arg : args) {
        if (arg == (uint)NO_VALUE) continue;

        c3sl::AccessFlags access = { .sampled = true };
        if (position == 0) access = self.method_access(method, self.current().inst((ValueId)arg).type);
        access.comparison = method.is_comparison();

        self.use_resource((ValueId)arg, access, span, conditional);
    }
}

fn c3sl::AccessFlags AccessAnalysis.method_access(&self, ResourceMethod method, TypeId type) {
    switch (method) {
        case LOAD:
            ResourceKind kind = self.program.types.get(self.program.types.flat(type)).resource;
            if (kind == INPUT_ATTACHMENT || kind == INPUT_ATTACHMENT_MS) return { .sampled = true };
            return { .read = true };
        case STORE:
            return { .write = true };
        case ATOMIC:
            return { .atomic = true };
        case SIZE:
        case LEVELS:
        case SAMPLES:
            return { .query = true };
        default:
            return { .sampled = true };
    }
}

<* Record the use of `value` when a RESOURCE instruction makes it. *>
fn void AccessAnalysis.use_resource(&self, ValueId value, c3sl::AccessFlags access, SourceSpan span, bool conditional) {
    if (value == NO_VALUE) return;
    Inst* source = self.current().inst(value);
    if (source.op != RESOURCE) return;
    self.consumed[(sz)value] = true;
    self.select(
        global:      source.a,
        index:       (ValueId)source.b,
        access:      access,
        span:        span,
        conditional: conditional,
    );
}

<* Record a use of the resource variable `global` at `index`: one use for each part of the index. *>
fn void AccessAnalysis.select(
    &self,
    uint global,
    ValueId index,
    c3sl::AccessFlags access,
    SourceSpan span,
    bool conditional,
) {
    AccessUse use = {
        .kind        = RESOURCE,
        .access      = access,
        .global      = global,
        .origin      = NO_ORIGIN,
        .span        = span,
        .conditional = conditional,
    };
    if (index == NO_VALUE) {
        self.record(use);
        return;
    }
    List{Part} parts = self.flatten(self.values[(sz)index]);
    if (parts.len() == 0 || is_literal(parts)) {
        self.record(use);
        return;
    }
    foreach (part : parts) {
        use.origin = part.origin;
        use.combined = parts.len() > 1;
        self.record(use);
    }
}

<* Add `use` to the accesses of the walk. The same access at another place adds nothing, but it is conditional
   only when both are. *>
fn void AccessAnalysis.record(&self, AccessUse use) {
    foreach (&other : self.uses) {
        if (other.kind != use.kind || other.global != use.global || other.origin != use.origin) continue;
        if (other.combined != use.combined || other.type != use.type || other.access != use.access) continue;
        if (!use.conditional) other.conditional = false;
        return;
    }
    self.uses.push(use);
}

<* A call: the parts of its result, the parts that it stores in the memory of `by_pointer` arguments, and the
   accesses of the callee, in terms of the arguments. *>
fn void AccessAnalysis.call(&self, Item item, Inst inst, uint[] args, bool conditional) {
    Function* f = self.current();
    Function* callee = self.program.functions.get_ref((sz)inst.a);
    AccessSummary* summary = &self.summaries[(sz)inst.a];
    List{Part}* out = &self.values[(sz)item.value];
    foreach (part : summary.result) {
        foreach (each : self.substitute(part.origin, inst.a, args)) {
            self.add_part(out, { self.join(part.path, each.path), each.origin });
        }
    }
    foreach (index, &param : callee.params) {
        if (!param.by_pointer || index >= args.len) continue;
        Inst* arg = f.inst((ValueId)args[index]);
        if (arg.op != SLOT_POINTER) continue;
        List{Part} parts;
        parts.tinit();
        foreach (part : summary.outs[index]) {
            foreach (each : self.substitute(part.origin, inst.a, args)) {
                self.add_part(&parts, { self.join(part.path, each.path), each.origin });
            }
        }
        self.add_to_slot(arg.a, parts);
    }
    foreach (use : callee.accesses) {
        AccessUse copy = use;
        if (conditional) copy.conditional = true;
        if (use.origin == NO_ORIGIN || use.origin == UNKNOWN_ORIGIN || use.origin == CONSTANT_ORIGIN) {
            self.record(copy);
            continue;
        }
        List{Part} parts = self.flatten(self.substitute(use.origin, inst.a, args));
        if (parts.len() == 0 || is_literal(parts)) {
            copy.origin = use.kind == RESOURCE ? NO_ORIGIN : UNKNOWN_ORIGIN;
            copy.span = item.span;
            self.record(copy);
            continue;
        }
        foreach (part : parts) {
            AccessUse each = copy;
            each.origin = part.origin;
            if (use.kind == MEMORY && part.origin == CONSTANT_ORIGIN) each.origin = UNKNOWN_ORIGIN;
            if (use.kind == RESOURCE && parts.len() > 1) each.combined = true;
            if (part.origin != use.origin) each.span = item.span;
            self.record(each);
        }
    }
}

<* The parts that `origin` of the function `callee` stands for in a call with the arguments `args`. *>
fn List{Part} AccessAnalysis.substitute(&self, uint origin, uint callee, uint[] args) {
    List{Part} result;
    result.tinit();
    Origin value = self.table.get(origin);
    switch (value.kind) {
        case PARAM:
            if (value.function != callee || value.root >= args.len) {
                result.push({ EMPTY_PATH, UNKNOWN_ORIGIN });
                break;
            }
            List{Part} parts = self.values[args[value.root]];
            foreach (step : self.table.words_of(value.steps)) parts = self.project(parts, step);
            self.add_parts(&result, parts);
        case ADDRESS:
            foreach (part : self.substitute(value.base, callee, args)) {
                if (part.origin == UNKNOWN_ORIGIN) {
                    self.add_part(&result, { EMPTY_PATH, UNKNOWN_ORIGIN });
                    continue;
                }
                self.add_part(&result, { EMPTY_PATH, self.rebase(part.origin, value) });
            }
        case MEMORY:
            foreach (part : self.substitute(value.base, callee, args)) {
                if (part.origin == UNKNOWN_ORIGIN) {
                    self.add_part(&result, { EMPTY_PATH, UNKNOWN_ORIGIN });
                    continue;
                }
                uint memory = self.memory(part.origin, value.type);
                foreach (step : self.table.words_of(value.steps)) memory = self.child(memory, step);
                self.add_part(&result, { EMPTY_PATH, memory });
            }
        default:
            result.push({ EMPTY_PATH, origin });
    }
    self.limit(&result);
    return result;
}

<* The ADDRESS `address` of a callee, with its pointer replaced by `pointer`, a pointer or an ADDRESS of the
   caller. *>
fn uint AccessAnalysis.rebase(&self, uint pointer, Origin address) {
    Origin outer = self.table.get(pointer);
    if (outer.kind != ADDRESS) {
        address.base = pointer;
        return self.address(address);
    }
    Origin result = outer;
    result.offset += address.offset;
    result.indexed |= address.indexed;
    result.repeated |= address.repeated;
    foreach (stride : self.table.words_of(address.strides)) self.add_stride(&result, (long)stride);
    return self.address(result);
}

<* True when every part of `parts` is a literal. *>
fn bool is_literal(List{Part} parts) {
    foreach (part : parts) {
        if (part.origin != CONSTANT_ORIGIN) return false;
    }
    return parts.len() > 0;
}

<* The type of the value of `origin`, or check::POISON_TYPE when it is unknown. *>
fn TypeId origin_type(Module* program, uint origin) {
    Origin value = program.access.get(origin);
    TypeId type;
    switch (value.kind) {
        case PARAM:
        case PUSH:
            type = program.functions[(sz)value.function].params[(sz)value.root].type;
        case BUFFER:
            type = program.globals[(sz)value.root].type;
        case MEMORY:
            type = value.type;
        case ADDRESS:
            return origin_type(program, value.base);
        default:
            return check::POISON_TYPE;
    }
    foreach (step : program.access.words_of(value.steps)) {
        type = step_type(program.types, type, step);
        if (type == check::POISON_TYPE) break;
    }
    return type;
}

<* The type of the part `step` of a value of the type `type`. *>
fn TypeId step_type(TypeTable* types, TypeId type, uint step) {
    TypeId flat = types.flat(type);
    TypeInfo* info = types.get(flat);
    switch (info.kind) {
        case STRUCT:
            if (info.is_gpu_ptr) return type;
            MemberInfo[] members = types.members_of(flat);
            return step < members.len ? members[step].type : check::POISON_TYPE;
        case ARRAY:
        case VECTOR:
        case MATRIX:
            return info.element;
        default:
            return check::POISON_TYPE;
    }
}

<* The type that the pointer `origin` points to, or check::POISON_TYPE. *>
fn TypeId pointee_type(Module* program, uint origin) {
    TypeId type = origin_type(program, origin);
    if (type == check::POISON_TYPE) return check::POISON_TYPE;
    TypeTable* types = program.types;
    TypeId flat = types.flat(type);
    TypeInfo* info = types.get(flat);
    if (info.is_gpu_ptr) return types.args_of(flat)[0];
    if (info.kind == POINTER) return info.element;
    return check::POISON_TYPE;
}

<* The steps that a MEMORY origin selects in the pointee of its pointer: the members and the elements at the
   offset and the strides of its address, then its own steps. False when the offset or a stride does not fall
   on a value of the type that the origin loads; `steps` then ends at the last part that holds the value. *>
fn bool memory_steps(Module* program, Origin memory, List{uint}* steps) {
    Origin address = program.access.get(memory.base);
    TypeId pointee = pointee_type(program, address.base);
    if (pointee == check::POISON_TYPE) return false;
    TypeTable* types = program.types;
    List{uint} strides;
    strides.tinit();
    foreach (stride : program.access.words_of(address.strides)) strides.push(stride);
    TypeId target = types.flat(memory.type);
    long offset = address.offset;
    TypeId current = pointee;
    bool exact = false;
    for (sz depth = 0; depth < MAX_STEPS; depth++) {
        TypeId flat = types.flat(current);
        TypeInfo* info = types.get(flat);
        bool scalar = info.kind != STRUCT && info.kind != ARRAY;
        if (offset == 0 && (flat == target || ((scalar || info.is_gpu_ptr) && info.size == types.get(target).size))) {
            exact = true;
            break;
        }
        if (info.kind == STRUCT && !info.is_gpu_ptr) {
            MemberInfo[] members = types.members_of(flat);
            sz found = -1;
            foreach (index, member : members) {
                if ((long)member.offset <= offset && offset < (long)(member.offset + types.get(member.type).size)) {
                    found = (sz)index;
                }
            }
            if (found < 0) break;
            steps.push((uint)found);
            offset -= members[found].offset;
            current = members[found].type;
            continue;
        }
        if (info.kind != ARRAY && info.kind != VECTOR) break;
        long stride = types.get(info.element).size;
        if (stride == 0) break;
        sz dynamic = -1;
        foreach (index, other : strides) {
            if ((long)other == stride) dynamic = (sz)index;
        }
        if (dynamic >= 0) {
            strides.remove_at(dynamic);
            steps.push(DYNAMIC_STEP);
        } else {
            steps.push((uint)(offset / stride));
        }
        offset %= stride;
        current = info.element;
    }
    foreach (step : program.access.words_of(memory.steps)) steps.push(step);
    return exact && strides.len() == 0;
}

<* Append the names of the parts that `steps` selects in a value of the type `type`, as `.member[2][]`. *>
fn void write_steps(Module* program, TypeId type, uint[] steps, DString* text) {
    TypeTable* types = program.types;
    foreach (step : steps) {
        if (type == check::POISON_TYPE) {
            text.append(step == DYNAMIC_STEP ? "[]" : string::tformat("[%d]", step));
            continue;
        }
        TypeId flat = types.flat(type);
        TypeInfo* info = types.get(flat);
        if (info.kind == STRUCT && !info.is_gpu_ptr && step < (uint)info.members.len) {
            text.appendf(".%s", types.members_of(flat)[step].name);
        } else if (info.kind == STRUCT) {
            continue;
        } else if (step == DYNAMIC_STEP) {
            text.append("[]");
        } else {
            text.appendf("[%d]", step);
        }
        type = step_type(types, type, step);
    }
}

<* Append a description of `origin` for --dump-ir and the tests, as `push.root->BloomInputs.source`. *>
fn void write_origin(Module* program, uint origin, DString* text) {
    Origin value = program.access.get(origin);
    uint[] steps = program.access.words_of(value.steps);
    switch (value.kind) {
        case UNKNOWN:
            text.append("?");
        case CONSTANT:
            text.append("constant");
        case PARAM:
            text.appendf("param %d", value.root);
            write_steps(program, program.functions[(sz)value.function].params[(sz)value.root].type, steps, text);
        case PUSH:
            text.append("push");
            write_steps(program, program.functions[(sz)value.function].params[(sz)value.root].type, steps, text);
        case BUFFER:
            ir::Global* global = program.globals.get_ref((sz)value.root);
            text.append(global.name);
            write_steps(program, global.type, steps, text);
        case ADDRESS:
            write_address(program, value, text);
        case MEMORY:
            write_memory(program, value, text);
    }
}

fn void write_memory(Module* program, Origin memory, DString* text) {
    Origin address = program.access.get(memory.base);
    write_address(program, address, text);
    text.append("->");
    TypeId pointee = pointee_type(program, address.base);
    text.append(pointee == check::POISON_TYPE ? program.types.name(memory.type) : program.types.name(pointee));
    List{uint} members;
    members.tinit();
    bool exact = memory_steps(program, memory, &members);
    write_steps(program, pointee, members.array_view(), text);
    if (!exact) text.append("?");
}

fn void write_address(Module* program, Origin address, DString* text) {
    write_origin(program, address.base, text);
    if (address.indexed) text.append("[]");
    if (address.repeated) text.append("...");
}

<* A description of one access for --dump-ir and the tests, as `RESOURCE 0 sampled push.root->Inputs.source`. *>
fn String describe_access(Module* program, AccessUse use) {
    DString text;
    text.tinit();
    text.appendf("%s", use.kind);
    if (use.kind != MEMORY) text.appendf(" %s", program.globals[(sz)use.global].name);
    $foreach $i, $member : c3sl::AccessFlags::members:
        if ((uint)use.access & 1u << $i) text.appendf(" %s", $member.name);
    $endforeach
    if (use.kind == MEMORY && use.origin != UNKNOWN_ORIGIN) {
        text.append(" ");
        write_memory(program, { .kind = MEMORY, .base = use.origin, .type = use.type }, &text);
    } else if (use.origin != NO_ORIGIN) {
        text.append(" ");
        write_origin(program, use.origin, &text);
    }
    if (use.kind == MEMORY && use.origin == UNKNOWN_ORIGIN) text.appendf(" %s", program.types.name(use.type));
    if (use.combined) text.append(" combined");
    if (use.conditional) text.append(" conditional");
    return text.str_view();
}
