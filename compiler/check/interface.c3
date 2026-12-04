module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

const uint INTERPOLATION_FLAT = 1;
const uint INTERPOLATION_NO_PERSPECTIVE = 2;
const uint INTERPOLATION_CENTROID = 4;
const uint INTERPOLATION_SAMPLE = 8;

<* One input or output variable of an entry point (language, sections 7 and 8). `param` is the parameter of
   an input. `member` is the member of a struct parameter or a struct result, or -1 for the whole value.
   `builtin` is NONE for a user value at `location`. `interpolation` holds INTERPOLATION_* bits. *>
struct IoVar {
    String name;
    TypeId type;
    bool output;
    uint param;
    int member;
    BuiltinValue builtin;
    uint location;
    uint interpolation;
    SourceSpan span;
}

fn BuiltinValue builtin_named(String name) {
    switch {
        case name == "global_invocation_id": return GLOBAL_INVOCATION_ID;
        case name == "local_invocation_id": return LOCAL_INVOCATION_ID;
        case name == "local_invocation_index": return LOCAL_INVOCATION_INDEX;
        case name == "work_group_id": return WORK_GROUP_ID;
        case name == "num_work_groups": return NUM_WORK_GROUPS;
        case name == "position": return POSITION;
        case name == "point_size": return POINT_SIZE;
        case name == "clip_distance": return CLIP_DISTANCE;
        case name == "vertex_index": return VERTEX_INDEX;
        case name == "instance_index": return INSTANCE_INDEX;
        case name == "draw_index": return DRAW_INDEX;
        case name == "front_facing": return FRONT_FACING;
        case name == "sample_index": return SAMPLE_INDEX;
        case name == "primitive_id": return PRIMITIVE_ID;
        case name == "frag_depth": return FRAG_DEPTH;
        case name == "sample_mask": return SAMPLE_MASK;
        case name == "subgroup_size": return SUBGROUP_SIZE;
        case name == "subgroup_invocation_id": return SUBGROUP_INVOCATION_ID;
        case name == "subgroup_id": return SUBGROUP_ID;
        case name == "num_subgroups": return NUM_SUBGROUPS;
        default: return NONE;
    }
}

<* True when the stage `stage` can read (`output` false) or write (`output` true) the built-in value. *>
fn bool builtin_allowed(BuiltinValue value, Stage stage, bool output) {
    switch (value) {
        case GLOBAL_INVOCATION_ID:
        case LOCAL_INVOCATION_ID:
        case LOCAL_INVOCATION_INDEX:
        case WORK_GROUP_ID:
        case NUM_WORK_GROUPS:
            return stage == COMPUTE && !output;
        case POSITION:
            return (stage == VERTEX && output) || (stage == FRAGMENT && !output);
        case POINT_SIZE:
        case CLIP_DISTANCE:
            return stage == VERTEX && output;
        case VERTEX_INDEX:
        case INSTANCE_INDEX:
        case DRAW_INDEX:
            return stage == VERTEX && !output;
        case FRONT_FACING:
        case SAMPLE_INDEX:
        case PRIMITIVE_ID:
            return stage == FRAGMENT && !output;
        case FRAG_DEPTH:
            return stage == FRAGMENT && output;
        case SAMPLE_MASK:
            return stage == FRAGMENT;
        case SUBGROUP_SIZE:
        case SUBGROUP_INVOCATION_ID:
            return !output;
        case SUBGROUP_ID:
        case NUM_SUBGROUPS:
            return stage == COMPUTE && !output;
        case NONE:
            return false;
    }
}

<* True when `type` is the type of the built-in value. `@ClipDistance` takes an array of `float` of any
   length. *>
fn bool Checker.builtin_type_ok(&self, BuiltinValue value, TypeId type) {
    switch (value) {
        case GLOBAL_INVOCATION_ID:
        case LOCAL_INVOCATION_ID:
        case WORK_GROUP_ID:
        case NUM_WORK_GROUPS:
            return type == self.types.vector(UINT_TYPE, 3);
        case POSITION:
            return type == self.types.vector(FLOAT_TYPE, 4);
        case POINT_SIZE:
        case FRAG_DEPTH:
            return type == FLOAT_TYPE;
        case CLIP_DISTANCE:
            TypeInfo info = *self.types.get(type);
            return info.kind == ARRAY && info.element == FLOAT_TYPE;
        case FRONT_FACING:
            return type == BOOL_TYPE;
        case SAMPLE_MASK:
            return type == self.types.array(UINT_TYPE, 1);
        default:
            return type == UINT_TYPE;
    }
}

fn String Checker.builtin_type_text(&self, BuiltinValue value) {
    switch (value) {
        case GLOBAL_INVOCATION_ID:
        case LOCAL_INVOCATION_ID:
        case WORK_GROUP_ID:
        case NUM_WORK_GROUPS:
            return "uint[<3>]";
        case POSITION: return "float[<4>]";
        case POINT_SIZE:
        case FRAG_DEPTH:
            return "float";
        case CLIP_DISTANCE: return "an array of 'float'";
        case FRONT_FACING: return "bool";
        case SAMPLE_MASK: return "uint[1]";
        default: return "uint";
    }
}

fn String stage_name(Stage stage) {
    switch (stage) {
        case VERTEX: return "vertex";
        case FRAGMENT: return "fragment";
        case COMPUTE: return "compute";
        default: return "this";
    }
}

<* Check an entry point: its stage attributes, its parameters, and its result (language, section 8). The
   inputs and outputs go to `io_vars`. *>
fn void Checker.check_entry_point(&self, uint function) {
    FunctionInfo info = self.functions[function];
    SyntaxTree* tree = self.tree(info.decl.file);
    SourceSpan name_span = tree.span(tree.decl(info.decl.decl).name);
    self.functions.get_ref(function).io_start = (uint)self.io_vars.len();
    Tag* local_size = self.find_tag(info.attributes, "c3sl.local_size");
    if (info.stage == COMPUTE) {
        self.read_local_size(function, local_size, name_span);
        if (info.result != VOID_TYPE && info.result != POISON_TYPE) {
            self.error(name_span, "a compute entry point returns 'void'");
        }
    } else if (local_size) {
        self.error(local_size.span, "'@LocalSize' is only for compute, task, and mesh entry points");
    }
    bool has_push = false;
    for (uint i = 0; i < info.params_count; i++) {
        ParamInfo* param = self.params.get_ref((sz)(info.params_start + i));
        if (param.type == POISON_TYPE) continue;
        if (self.find_tag(param.attributes, "c3sl.push")) {
            if (self.find_tag(param.attributes, "c3sl.builtin") || self.find_tag(param.attributes, "c3sl.location")) {
                self.error(
                    param.span, "the parameter '%s' cannot be the push block and an interface value", param.name);
                continue;
            }
            if (has_push) self.error(param.span, "an entry point has at most one '@Push' parameter");
            has_push = true;
            param.role = PUSH;
            if (self.types.kind(param.type) != STRUCT) {
                self.error(param.span, "the push block must be a struct, not '%s'", self.types.name(param.type));
                continue;
            }
            self.check_gpu_type(param.type, param.span);
            continue;
        }
        param.role = INTERFACE;
        IoVar io = {
            .name   = param.name,
            .type   = param.type,
            .param  = i,
            .member = -1,
            .span   = param.span,
        };
        sz before = self.io_vars.len();
        self.add_io(function, io, param.attributes, false);
        if (self.io_vars.len() == before + 1 && self.io_vars[before].member == -1) {
            self.params.get_ref((sz)(info.params_start + i)).builtin = self.io_vars[before].builtin;
        }
    }
    if (info.result != VOID_TYPE && info.result != POISON_TYPE && info.stage != COMPUTE) {
        IoVar io = {
            .name   = "result",
            .type   = info.result,
            .output = true,
            .member = -1,
            .span   = name_span,
        };
        self.add_io(function, io, {}, true);
    }
    FunctionInfo* done = self.functions.get_ref(function);
    done.io_count = (uint)self.io_vars.len() - done.io_start;
}

fn void Checker.read_local_size(&self, uint function, Tag* local_size, SourceSpan name_span) {
    if (!local_size) {
        self.error(name_span, "a compute entry point needs '@LocalSize(x, y, z)'");
        return;
    }
    for (uint axis = 0; axis < 3; axis++) {
        ConstValue value = self.list_element(local_size.value, axis);
        if (value.kind != INT || value.integer < 1 || value.integer > uint::max) {
            self.error(local_size.span, "each size of '@LocalSize' must be an integer of 1 or more");
            return;
        }
        self.functions.get_ref(function).local_size[axis] = (uint)value.integer;
    }
}

<* Add the interface variables of one parameter or of the result. A struct without an interface attribute
   gives one variable for each member. A result without one is the main output: the position of a vertex
   shader, or color target 0 of a fragment shader. *>
fn void Checker.add_io(&self, uint function, IoVar io, AttributeSet attributes, bool main_output) {
    Stage stage = self.functions[function].stage;
    Tag* builtin = self.find_tag(attributes, "c3sl.builtin");
    Tag* location = self.find_tag(attributes, "c3sl.location");
    io.interpolation = self.interpolation_of(attributes);
    if (builtin && location) {
        self.error(io.span, "'%s' cannot have both a built-in attribute and '@Location'", io.name);
        return;
    }
    if (builtin) {
        io.builtin = builtin_named(builtin.value.text);
        self.add_builtin(function, io, builtin.value.text);
        return;
    }
    if (location) {
        if (location.value.kind != INT || location.value.integer < 0 || location.value.integer > 1023) {
            self.error(location.span, "'@Location' needs an integer from 0 to 1023");
            return;
        }
        io.location = (uint)location.value.integer;
        self.add_location(function, io);
        return;
    }
    if (io.member < 0 && self.types.kind(io.type) == STRUCT) {
        self.add_io_struct(function, io);
        return;
    }
    if (main_output && stage == VERTEX) {
        io.builtin = POSITION;
        self.add_builtin(function, io, "position");
        return;
    }
    if (main_output && stage == FRAGMENT) {
        self.add_location(function, io);
        return;
    }
    self.error(
        io.span, "'%s' needs an interface attribute, such as '@Push', '@Location(n)', or a built-in value",
        io.name);
}

fn void Checker.add_io_struct(&self, uint function, IoVar io) {
    if (!self.complete(io.type)) return;
    TypeInfo info = *self.types.get(io.type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    Context context = self.decl_context(info.decl, info.args_count > 0 ? io.type : POISON_TYPE);
    MemberInfo[] members = self.types.members_of(io.type);
    foreach (index, member_id : tree.ids(decl.members)) {
        if (index >= members.len) break;
        Member member = *tree.member((MemberId)member_id);
        AttributeSet attributes = self.read_attributes(context, member.attributes);
        if (self.types.kind(members[index].type) == STRUCT) {
            self.error(
                members[index].span, "an interface struct cannot hold a struct; '%s' is one", members[index].name);
            continue;
        }
        IoVar part = io;
        part.name = members[index].name;
        part.type = members[index].type;
        part.member = (int)index;
        part.span = members[index].span;
        self.add_io(function, part, attributes, false);
    }
}

fn uint Checker.interpolation_of(&self, AttributeSet attributes) {
    uint bits = 0;
    for (uint i = attributes.tags_start; i < attributes.tags_start + attributes.tags_count; i++) {
        Tag tag = self.tags[i];
        if (tag.key != "c3sl.interpolation") continue;
        switch (tag.value.text) {
            case "flat": bits |= INTERPOLATION_FLAT;
            case "no_perspective": bits |= INTERPOLATION_NO_PERSPECTIVE;
            case "centroid": bits |= INTERPOLATION_CENTROID;
            default: bits |= INTERPOLATION_SAMPLE;
        }
    }
    return bits;
}

fn void Checker.add_builtin(&self, uint function, IoVar io, String text) {
    Stage stage = self.functions[function].stage;
    if (io.builtin == NONE) {
        self.error(io.span, "the built-in value '%s' is planned for a later phase", text);
        return;
    }
    if (!builtin_allowed(io.builtin, stage, io.output)) {
        self.error(
            io.span, "a %s entry point cannot %s the built-in value '%s'", stage_name(stage),
            io.output ? "write" : "read", text);
        return;
    }
    if (!self.builtin_type_ok(io.builtin, io.type)) {
        self.error(
            io.span, "the built-in value '%s' has the type '%s', not '%s'", text, self.builtin_type_text(io.builtin),
            self.types.name(io.type));
        return;
    }
    if (io.interpolation != 0) {
        self.error(io.span, "a built-in value takes no interpolation attribute");
        return;
    }
    foreach (&other : self.io_vars.array_view()[self.functions[function].io_start..]) {
        if (other.builtin == io.builtin && other.output == io.output) {
            self.error(io.span, "the built-in value '%s' is already an %s", text, io.output ? "output" : "input");
            return;
        }
    }
    self.io_vars.push(io);
}

<* Add a user input or output at a location. Its type is a 32-bit scalar or vector. An integer input of a
   fragment shader must be `@Flat`. Interpolation applies to a vertex output or a fragment input. *>
fn void Checker.add_location(&self, uint function, IoVar io) {
    Stage stage = self.functions[function].stage;
    if (stage == COMPUTE) {
        self.error(io.span, "a compute entry point has no '@Location' values");
        return;
    }
    TypeId scalar = self.types.scalar_of(self.types.flat(io.type));
    TypeKind kind = self.types.kind(scalar);
    if ((kind != INTEGER && kind != FLOAT) || self.types.get(scalar).size != 4) {
        self.error(
            io.span, "a '@Location' value is a 32-bit 'int', 'uint', or 'float', or a vector of one, not '%s'",
            self.types.name(io.type));
        return;
    }
    bool interpolated = (stage == VERTEX && io.output) || (stage == FRAGMENT && !io.output);
    if (io.interpolation != 0 && !interpolated) {
        self.error(io.span, "interpolation applies only to a vertex output or a fragment input");
        return;
    }
    if (stage == FRAGMENT && !io.output && kind == INTEGER && (io.interpolation & INTERPOLATION_FLAT) == 0) {
        self.error(io.span, "an integer input of a fragment shader must be '@Flat'");
        return;
    }
    foreach (&other : self.io_vars.array_view()[self.functions[function].io_start..]) {
        if (other.builtin == NONE && other.location == io.location && other.output == io.output) {
            self.error(
                io.span, "location %d already has an %s", io.location, io.output ? "output" : "input");
            return;
        }
    }
    self.io_vars.push(io);
}

<* Report an entry point that is not a fragment shader but reaches `discard()`, `ddx`, `ddy`, or `fwidth`. *>
fn void Checker.check_stage_uses(&self) {
    foreach (index, &info : self.functions) {
        if (info.stage == NONE || info.stage == FRAGMENT) continue;
        List{uint} seen;
        seen.tinit();
        String use = self.fragment_use((uint)index, &seen);
        if (use.len == 0) continue;
        SyntaxTree* tree = self.tree(info.decl.file);
        self.error(
            tree.span(tree.decl(info.decl.decl).name),
            "a %s entry point reaches '%s', which only a fragment shader can use", stage_name(info.stage), use);
    }
}

fn String Checker.fragment_use(&self, uint function, List{uint}* seen) {
    if (array::contains(seen.array_view(), function)) return "";
    seen.push(function);
    FunctionInfo info = self.functions[function];
    if (info.fragment_use.len > 0) return info.fragment_use;
    for (uint i = 0; i < info.calls_count; i++) {
        String use = self.fragment_use(self.calls[(sz)(info.calls_start + i)], seen);
        if (use.len > 0) return use;
    }
    return "";
}

fn void Checker.note_fragment_use(&self, String name) {
    FunctionInfo* info = self.functions.get_ref(self.current.function);
    if (info.fragment_use.len == 0) info.fragment_use = name;
}

<* Check `ddx(v)`, `ddy(v)`, or `fwidth(v)`: one `float` or vector of `float`, with a result of the same
   type (language, section 13). *>
fn TypeId Checker.check_derivative(&self, Context context, ExprId id, String name, uint[] args, SourceSpan span) {
    if (args.len != 1) {
        self.error(span, "'%s' takes one argument", name);
        return POISON_TYPE;
    }
    ExprId value = self.arg_value(context.file, (ExprId)args[0]);
    TypeId type = self.check_expr(context, value);
    if (type == POISON_TYPE) return POISON_TYPE;
    if (self.types.scalar_of(type) != FLOAT_TYPE) {
        self.error(self.expr_span(context.file, value), "'%s' needs a 'float' or a vector of 'float'", name);
        return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = DERIVATIVE;
    facts.index = name == "ddx" ? 0 : name == "ddy" ? 1 : 2;
    self.note_fragment_use(name);
    return type;
}
