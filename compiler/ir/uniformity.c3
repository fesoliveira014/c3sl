module c3slc::ir;
import std::collections::list;
import c3slc, c3slc::check @public;

<* At one point of a walk: true in `varying` when a varying condition decides whether the point runs, and
   `cause` is the first such condition. *>
struct Control {
    bool varying;
    SourceSpan cause;
}

<* How some invocations may leave a construct under a varying condition, while other invocations go on: by
   `return` or another end of the invocation, by `break`, or by `continue`. *>
struct Exits {
    bool returned;
    bool broke;
    bool continued;
    SourceSpan cause;
}

<* The uniformity facts of one function. Each flag only changes from false to true. `values` has one flag
   for each instruction, `loops` and `loop_causes` one for each item. A loop item has its flag when a varying
   condition decides how many times its parts run. *>
struct FunctionFacts {
    bool[] values;
    bool[] slots;
    bool[] params;
    bool[] loops;
    SourceSpan[] loop_causes;
    bool returns_varying;
    bool reaches_barrier;
}

<* The state of the barrier check. `globals` marks the `tlocal` module variables that can hold varying
   values. *>
struct Uniformity {
    Module* program;
    DiagnosticList* diagnostics;
    FunctionFacts[] functions;
    bool[] globals;
    uint function;
    bool changed;
    bool report;
    List{SourceSpan} reported;
}

fn bool Exits.some_left(&self) => self.returned || self.broke || self.continued;

fn void Exits.add(&self, Exits other) {
    if (!other.some_left()) return;
    if (!self.some_left()) self.cause = other.cause;
    self.returned |= other.returned;
    self.broke |= other.broke;
    self.continued |= other.continued;
}

<* Warn at each `workgroup_barrier` call, and at each call of a function that reaches one, when a varying
   condition decides whether the call runs (language, section 17.4). The analysis walks every function until
   no fact changes, then walks once more to report.
   @param [&in] program : "The lowered program."
   @param [&inout] diagnostics : "The list that receives the warnings and their notes." *>
fn void check_barriers(Module* program, DiagnosticList* diagnostics) {
    @pool() {
        Uniformity state = { .program = program, .diagnostics = diagnostics };
        state.functions = alloc::new_array(tmem, FunctionFacts, program.functions.len());
        foreach (index, &function : program.functions) {
            FunctionFacts* facts = &state.functions[index];
            facts.values = alloc::new_array(tmem, bool, function.insts.len());
            facts.slots = alloc::new_array(tmem, bool, function.slots.len());
            facts.params = alloc::new_array(tmem, bool, function.params.len());
            facts.loops = alloc::new_array(tmem, bool, function.items.len());
            facts.loop_causes = alloc::new_array(tmem, SourceSpan, function.items.len());
        }
        state.globals = alloc::new_array(tmem, bool, program.globals.len());
        state.reported.tinit();
        do {
            state.changed = false;
            for (uint index = 0; index < program.functions.len(); index++) state.walk_function(index);
        } while (state.changed);
        state.report = true;
        for (uint index = 0; index < program.functions.len(); index++) state.walk_function(index);
    };
}

fn Function* Uniformity.current(&self) => self.program.functions.get_ref((sz)self.function);

fn FunctionFacts* Uniformity.facts(&self) => &self.functions[self.function];

fn bool Uniformity.varying(&self, ValueId value) => self.facts().values[(sz)value];

fn void Uniformity.set(&self, bool* flag) {
    if (*flag) return;
    *flag = true;
    self.changed = true;
}

fn void Uniformity.walk_function(&self, uint index) {
    self.function = index;
    Function* function = self.current();
    FunctionFacts* facts = self.facts();
    foreach (slot_index, slot : function.slots) {
        if (slot.pointer_param != 0 && facts.params[slot.pointer_param - 1]) self.set(&facts.slots[slot_index]);
    }
    (void)self.walk_block(function.body, {});
}

<* Walk the items of `block`. After an item that some invocations may leave, the rest of the block runs under
   the condition of that exit. *>
fn Exits Uniformity.walk_block(&self, BlockId block, Control control) {
    Exits exits;
    if (block == NO_BLOCK) return exits;
    Function* function = self.current();
    for (ItemId id = function.block(block).first; id != NO_ITEM; id = function.item(id).next) {
        Exits inner = self.walk_item(id, control);
        if (!inner.some_left()) continue;
        if (!control.varying) control = { true, inner.cause };
        exits.add(inner);
    }
    return exits;
}

fn Control Uniformity.branch_control(&self, Control control, ValueId condition, SourceSpan span) {
    if (control.varying || !self.varying(condition)) return control;
    return { true, span };
}

fn void Uniformity.mark_loop(&self, ItemId id, SourceSpan cause) {
    FunctionFacts* facts = self.facts();
    if (facts.loops[(sz)id]) return;
    facts.loop_causes[(sz)id] = cause;
    self.set(&facts.loops[(sz)id]);
}

fn Exits Uniformity.walk_item(&self, ItemId id, Control control) {
    Function* function = self.current();
    FunctionFacts* facts = self.facts();
    Item item = *function.item(id);
    Exits exits;
    switch (item.kind) {
        case INST:
            return self.walk_inst(item, control);
        case IF:
            Control inner = self.branch_control(control, item.value, item.span);
            exits.add(self.walk_block(item.first, inner));
            exits.add(self.walk_block(item.second, inner));
        case LOOP:
            Control inner = control;
            if (facts.loops[(sz)id] && !inner.varying) inner = { true, facts.loop_causes[(sz)id] };
            Exits body = self.walk_block(item.first, inner);
            if (item.value != NO_VALUE && self.varying(item.value)) self.mark_loop(id, item.span);
            body.add(self.walk_block(item.second, inner));
            body.add(self.walk_block(item.third, inner));
            if (item.back != NO_VALUE && self.varying(item.back)) self.mark_loop(id, item.span);
            if (body.some_left()) self.mark_loop(id, body.cause);
            if (body.returned) exits = { .returned = true, .cause = body.cause };
        case SWITCH:
            Control inner = self.branch_control(control, item.value, item.span);
            SwitchInfo info = function.switches[(sz)item.index];
            for (uint body = 0; body < info.bodies_count; body++) {
                Exits inside = self.walk_block(function.switch_bodies[(sz)(info.bodies_start + body)], inner);
                inside.broke = false;
                exits.add(inside);
            }
        case BREAK:
            if (control.varying) exits = { .broke = true, .cause = control.cause };
        case CONTINUE:
            if (control.varying) exits = { .continued = true, .cause = control.cause };
        case RETURN:
            if (control.varying || (item.value != NO_VALUE && self.varying(item.value))) {
                self.set(&facts.returns_varying);
            }
            if (control.varying) exits = { .returned = true, .cause = control.cause };
        case NEXTCASE:
            break;
    }
    return exits;
}

<* True when the entry point parameter `param` holds a built-in value that can differ between the invocations
   of one workgroup. *>
fn bool varying_input(Function* function, uint param) {
    foreach (io : function.io) {
        if (io.output || io.param != param) continue;
        switch (io.builtin) {
            case GLOBAL_INVOCATION_ID:
            case LOCAL_INVOCATION_ID:
            case LOCAL_INVOCATION_INDEX:
            case SUBGROUP_INVOCATION_ID:
            case SUBGROUP_ID:
                return true;
            default:
                break;
        }
    }
    return false;
}

fn bool Uniformity.any_varying(&self, uint[] values) {
    foreach (value : values) {
        if (self.varying((ValueId)value)) return true;
    }
    return false;
}

fn Exits Uniformity.walk_inst(&self, Item item, Control control) {
    Function* function = self.current();
    FunctionFacts* facts = self.facts();
    Inst* inst = function.inst(item.value);
    uint[] args = function.args_of(inst);
    bool varying = inst.op != SHUFFLE && self.any_varying(args);
    Exits exits;
    switch (inst.op) {
        case CONSTANT:
        case ZERO:
        case ARRAY_LENGTH:
        case MESH_OUTPUTS:
        case GPU_STORE:
            break;
        case PARAM:
            varying = facts.params[inst.a];
        case INPUT:
            varying = varying_input(function, inst.a);
        case LOAD:
            varying = varying || facts.slots[inst.a];
        case SLOT_POINTER:
            varying = facts.slots[inst.a];
        case STORE:
            if (varying || control.varying || self.varying((ValueId)inst.b)) self.set(&facts.slots[inst.a]);
        case GLOBAL_LOAD:
            varying = varying || self.globals[inst.a];
        case GLOBAL_STORE:
            bool changed = varying || control.varying || self.varying((ValueId)inst.b);
            if (changed && self.program.globals[(sz)inst.a].kind == TLOCAL) self.set(&self.globals[inst.a]);
        case GPU_LOAD:
        case EXTRACT:
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case UNIFORM:
        case SPLAT:
        case DERIVATIVE:
            varying = self.varying((ValueId)inst.a);
        case GPU_ATOMIC:
        case GLOBAL_ATOMIC:
        case SUBGROUP:
            varying = true;
        case RESOURCE:
            varying = inst.b != (uint)NO_VALUE && self.varying((ValueId)inst.b);
        case RESOURCE_METHOD:
            if (ResourceMethod::from_ordinal(inst.a & 0xFF) == ATOMIC) varying = true;
        case RAY_QUERY_METHOD:
            ValueId query = (ValueId)args[0];
            if (varying || control.varying) self.set(&facts.slots[function.inst(query).a]);
        case MATH:
        case CONSTRUCT:
            break;
        case BARRIER:
            if (inst.a != 1) break;
            self.set(&facts.reaches_barrier);
            self.check_reached(item, control, false);
        case CALL:
            varying = self.walk_call(item, inst, args, control) || varying;
        case IS_HELPER_INVOCATION:
            varying = true;
        case DISCARD:
        case EMIT_MESH_TASKS:
            if (control.varying) exits = { .returned = true, .cause = control.cause };
        case RAY_FUNCTION:
            RayFunction kind = RayFunction::from_ordinal(inst.a);
            bool ends = kind == IGNORE_INTERSECTION || kind == TERMINATE_RAY;
            if (ends && control.varying) exits = { .returned = true, .cause = control.cause };
        default:
            varying = self.varying((ValueId)inst.a) || self.varying((ValueId)inst.b);
    }
    if (varying) self.set(&facts.values[(sz)item.value]);
    return exits;
}

<* A call: a varying argument makes the parameter varying in the callee, and a slot that the callee changes
   through a `by_pointer` parameter gets the facts of that parameter. True when the result is varying. *>
fn bool Uniformity.walk_call(&self, Item item, Inst* inst, uint[] args, Control control) {
    Function* function = self.current();
    FunctionFacts* facts = self.facts();
    Function* target = self.program.functions.get_ref((sz)inst.a);
    FunctionFacts* callee = &self.functions[inst.a];
    foreach (index, arg : args) {
        if (index < callee.params.len && self.varying((ValueId)arg)) self.set(&callee.params[index]);
        Inst* argument = function.inst((ValueId)arg);
        if (argument.op != SLOT_POINTER) continue;
        if (control.varying) self.set(&facts.slots[argument.a]);
        foreach (slot_index, slot : target.slots) {
            if (slot.pointer_param == index + 1 && callee.slots[slot_index]) self.set(&facts.slots[argument.a]);
        }
    }
    if (callee.reaches_barrier) {
        self.set(&facts.reaches_barrier);
        self.check_reached(item, control, true);
    }
    return callee.returns_varying;
}

<* In the report walk: warn when a varying condition decides whether the barrier call, or the call of a
   function that reaches one, runs. One warning for each source position, as a function can have more than one
   copy in the IR. *>
fn void Uniformity.check_reached(&self, Item item, Control control, bool call) {
    if (!self.report || !control.varying) return;
    SourceSpan span = item.span.length > 0 ? item.span : self.current().span;
    foreach (seen : self.reported) {
        if (seen.source == span.source && seen.offset == span.offset) return;
    }
    self.reported.push(span);
    if (call) {
        c3slc::report(
            self.diagnostics, WARNING, span,
            "a varying condition decides whether this call runs, and it reaches a 'workgroup_barrier' call; "
            "every invocation of the workgroup must reach the barrier (language, section 17.4)");
    } else {
        c3slc::report(
            self.diagnostics, WARNING, span,
            "a varying condition decides whether this 'workgroup_barrier' call runs; every invocation of the "
            "workgroup must reach the barrier (language, section 17.4)");
    }
    if (control.cause.length > 0) {
        c3slc::report(
            self.diagnostics, NOTE, control.cause, "this condition can be different in two invocations of one "
            "workgroup");
    }
}
