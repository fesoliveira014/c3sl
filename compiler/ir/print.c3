module c3slc::ir;
import std::io;
import c3slc::check @public;

<* Write the IR of every function as text, for `c3slc --dump-ir` and for tests. *>
fn void? write_module(Module* program, OutStream out) {
    foreach (index, &global : program.globals) {
        io::fprintf(out, "global %d %s: %s %s", index, global.name, program.types.name(global.type), global.kind)!;
        if (global.noinit) io::fprint(out, " @noinit")!;
        if (global.constant != 0) io::fprintf(out, " = constant %d", global.constant - 1)!;
        io::fprintn(out)!;
    }
    foreach (&function : program.functions) {
        io::fprintf(out, "fn %s::%s: %s", function.module_name, function.name, program.types.name(function.result))!;
        if (function.stage != NONE) io::fprintf(out, " @%s", function.stage)!;
        if (function.stage == COMPUTE || function.stage == TASK || function.stage == MESH) {
            io::fprintf(out, " @LocalSize(%d, %d, %d)", function.local_size[0], function.local_size[1],
                function.local_size[2])!;
        }
        if (function.stage == MESH) {
            io::fprintf(out, " @MeshLimits(%d, %d)", function.mesh_limits[0], function.mesh_limits[1])!;
        }
        io::fprintn(out, " {")!;
        foreach (index, &param : function.params) {
            io::fprintf(out, "    param %d %s: %s", index, param.name, program.types.name(param.type))!;
            if (param.role == PUSH) io::fprint(out, " @Push")!;
            if (param.by_pointer) io::fprint(out, " by pointer")!;
            io::fprintn(out)!;
        }
        foreach (&io : function.io) {
            io::fprintf(out, "    %s %s: %s", io.output ? "output" : "input", io.name, program.types.name(io.type))!;
            if (!io.output) io::fprintf(out, " param %d", io.param)!;
            if (io.member >= 0) io::fprintf(out, " member %d", io.member)!;
            if (io.builtin != NONE) {
                io::fprintf(out, " @%s", io.builtin)!;
            } else {
                io::fprintf(out, " @Location(%d)", io.location)!;
            }
            if (io.interpolation != 0) io::fprintf(out, " interpolation 0x%x", io.interpolation)!;
            io::fprintn(out)!;
        }
        foreach (index, &slot : function.slots) {
            io::fprintf(out, "    slot %d %s: %s", index, slot.name, program.types.name(slot.type))!;
            if (slot.pointer_param != 0) io::fprintf(out, " = param %d", slot.pointer_param - 1)!;
            io::fprintn(out)!;
        }
        foreach (use : function.accesses) {
            @pool() {
                io::fprintfn(out, "    access %s", describe_access(program, use))!;
            };
        }
        write_block(
            program:  program,
            function: function,
            block:    function.body,
            depth:    1,
            out:      out,
        )!;
        io::fprintn(out, "}")!;
    }
}

fn void? write_indent(uint depth, OutStream out) {
    for (uint i = 0; i < depth; i++) io::fprint(out, "    ")!;
}

fn void? write_block(Module* program, Function* function, BlockId block, uint depth, OutStream out) {
    ItemId id = function.block(block).first;
    while (id != NO_ITEM) {
        Item item = *function.item(id);
        write_indent(depth, out)!;
        switch (item.kind) {
            case INST:
                write_inst(
                    program:  program,
                    function: function,
                    id:       item.value,
                    out:      out,
                )!;
            case IF:
                io::fprintfn(out, "if %%%d {", item.value)!;
                write_block(
                    program:  program,
                    function: function,
                    block:    item.first,
                    depth:    depth + 1,
                    out:      out,
                )!;
                if (item.second != NO_BLOCK) {
                    write_indent(depth, out)!;
                    io::fprintn(out, "} else {")!;
                    write_block(
                        program:  program,
                        function: function,
                        block:    item.second,
                        depth:    depth + 1,
                        out:      out,
                    )!;
                }
                write_indent(depth, out)!;
                io::fprintn(out, "}")!;
            case LOOP:
                io::fprintn(out, "loop {")!;
                write_indent(depth + 1, out)!;
                io::fprintn(out, "test {")!;
                write_block(
                    program:  program,
                    function: function,
                    block:    item.first,
                    depth:    depth + 2,
                    out:      out,
                )!;
                write_indent(depth + 1, out)!;
                if (item.value != NO_VALUE) {
                    io::fprintfn(out, "} while %%%d", item.value)!;
                } else {
                    io::fprintn(out, "}")!;
                }
                write_indent(depth + 1, out)!;
                io::fprintn(out, "body {")!;
                write_block(
                    program:  program,
                    function: function,
                    block:    item.second,
                    depth:    depth + 2,
                    out:      out,
                )!;
                write_indent(depth + 1, out)!;
                io::fprintn(out, "}")!;
                write_indent(depth + 1, out)!;
                io::fprintn(out, "continue {")!;
                write_block(
                    program:  program,
                    function: function,
                    block:    item.third,
                    depth:    depth + 2,
                    out:      out,
                )!;
                write_indent(depth + 1, out)!;
                if (item.back != NO_VALUE) {
                    io::fprintfn(out, "} while %%%d", item.back)!;
                } else {
                    io::fprintn(out, "}")!;
                }
                write_indent(depth, out)!;
                io::fprintn(out, "}")!;
            case BREAK:
                io::fprintn(out, "break")!;
            case CONTINUE:
                io::fprintn(out, "continue")!;
            case NEXTCASE:
                io::fprintn(out, "nextcase")!;
            case SWITCH:
                SwitchInfo info = function.switches[item.index];
                io::fprintfn(out, "switch %%%d {", item.value)!;
                for (uint body = 0; body < info.bodies_count; body++) {
                    write_indent(depth + 1, out)!;
                    io::fprint(out, "case")!;
                    for (uint t = 0; t < info.targets_count; t++) {
                        SwitchTarget target = function.switch_targets[(sz)(info.targets_start + t)];
                        if (target.body == body) io::fprintf(out, " %d", target.literal)!;
                    }
                    if (info.default_body == (int)body) io::fprint(out, " default")!;
                    io::fprintn(out, " {")!;
                    write_block(
                        program:  program,
                        function: function,
                        block:    function.switch_bodies[(sz)(info.bodies_start + body)],
                        depth:    depth + 2,
                        out:      out,
                    )!;
                    write_indent(depth + 1, out)!;
                    io::fprintn(out, "}")!;
                }
                write_indent(depth, out)!;
                io::fprintn(out, "}")!;
            case RETURN:
                if (item.value != NO_VALUE) {
                    io::fprintfn(out, "return %%%d", item.value)!;
                } else {
                    io::fprintn(out, "return")!;
                }
        }
        id = item.next;
    }
}

fn void? write_inst(Module* program, Function* function, ValueId id, OutStream out) {
    Inst* inst = function.inst(id);
    if (inst.type != check::VOID_TYPE) io::fprintf(out, "%%%d = ", id)!;
    io::fprintf(out, "%s", inst.op)!;
    if (inst.type != check::VOID_TYPE) io::fprintf(out, " %s", program.types.name(inst.type))!;
    switch (inst.op) {
        case CONSTANT:
            ConstValue value = program.constants[(sz)inst.a];
            switch (value.kind) {
                case INT: io::fprintf(out, " %d", value.integer)!;
                case FLOAT: io::fprintf(out, " %s", value.real)!;
                case BOOL: io::fprintf(out, " %s", value.boolean)!;
                default: break;
            }
        case PARAM:
        case INPUT:
            io::fprintf(out, " %d", inst.a)!;
        case LOAD:
            io::fprintf(out, " slot %d", inst.a)!;
        case STORE:
            io::fprintf(out, " slot %d, %%%d", inst.a, inst.b)!;
        case GLOBAL_LOAD:
        case ARRAY_LENGTH:
            io::fprintf(out, " global %d", inst.a)!;
        case SLOT_POINTER:
            io::fprintf(out, " slot %d", inst.a)!;
        case GLOBAL_STORE:
            io::fprintf(out, " global %d, %%%d", inst.a, inst.b)!;
        case GPU_ATOMIC:
            io::fprintf(out, " %s %%%d", AtomicKind::from_ordinal(inst.b), inst.a)!;
        case GLOBAL_ATOMIC:
            io::fprintf(out, " %s global %d", AtomicKind::from_ordinal(inst.b), inst.a)!;
        case BARRIER:
            io::fprintf(out, " %s 0x%x", inst.a == 1 ? "workgroup" : "memory", inst.b)!;
        case MESH_OUTPUTS:
            io::fprintf(out, " %%%d, %%%d", inst.a, inst.b)!;
        case EMIT_MESH_TASKS:
            io::fprintf(out, " %%%d, %%%d, %%%d", inst.a, inst.b, inst.c)!;
        case RESOURCE:
            io::fprintf(out, " global %d", inst.a)!;
            if (inst.b != (uint)NO_VALUE) io::fprintf(out, " [%%%d]%s", inst.b, inst.c == 1 ? " non-uniform" : "")!;
        case MATH:
            io::fprintf(out, " %s", MathFunction::from_ordinal(inst.a))!;
        case SUBGROUP:
            io::fprintf(out, " %s form %d", SubgroupFunction::from_ordinal(inst.a), inst.b)!;
        case RESOURCE_METHOD:
            io::fprintf(out, " %s", ResourceMethod::from_ordinal(inst.a & 0xFF))!;
        case RAY_QUERY_METHOD:
            io::fprintf(out, " %s", RayQueryMethod::from_ordinal(inst.a))!;
        case RAY_FUNCTION:
            RayFunction kind = RayFunction::from_ordinal(inst.a);
            io::fprintf(out, " %s", kind)!;
            if (kind == TRACE_RAY || kind == EXECUTE_CALLABLE) io::fprintf(out, " @%d", inst.b)!;
        case DERIVATIVE:
            io::fprintf(out, " %s %%%d", inst.b == 0 ? "ddx" : inst.b == 1 ? "ddy" : "fwidth", inst.a)!;
        case GPU_LOAD:
            io::fprintf(out, " %%%d align %d", inst.a, inst.b)!;
        case GPU_STORE:
            io::fprintf(out, " %%%d, %%%d align %d", inst.a, inst.b, inst.c)!;
        case EXTRACT:
            io::fprintf(out, " %%%d, %d", inst.a, inst.b)!;
        case SHUFFLE:
            io::fprintf(out, " %%%d, %%%d", inst.a, inst.b)!;
        case CALL:
            io::fprintf(out, " %s", program.functions[(sz)inst.a].name)!;
        case ZERO:
        case CONSTRUCT:
        case MERGE:
            break;
        case NEG:
        case BIT_NOT:
        case NOT:
        case CONVERT:
        case UNIFORM:
        case SPLAT:
            io::fprintf(out, " %%%d", inst.a)!;
        default:
            io::fprintf(out, " %%%d, %%%d", inst.a, inst.b)!;
    }
    uint[] args = function.args_of(inst);
    if (args.len > 0) {
        bool literal = inst.op == SHUFFLE;
        bool path = inst.op == LOAD || inst.op == STORE || inst.op == GLOBAL_LOAD || inst.op == GLOBAL_STORE
            || inst.op == GPU_LOAD;
        if (inst.op == GPU_LOAD) io::fprintf(out, " in %s", program.types.name(inst.record))!;
        io::fprint(out, path ? " path" : "")!;
        foreach (index, arg : args) {
            io::fprint(out, index == 0 ? " (" : ", ")!;
            if (literal) {
                io::fprintf(out, "%d", arg)!;
            } else if (arg == (uint)NO_VALUE) {
                io::fprint(out, "-")!;
            } else {
                io::fprintf(out, "%%%d", arg)!;
            }
        }
        io::fprint(out, ")")!;
    }
    io::fprintn(out)!;
}
