module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

const uint INTERPOLATION_FLAT = 1;
const uint INTERPOLATION_NO_PERSPECTIVE = 2;
const uint INTERPOLATION_CENTROID = 4;
const uint INTERPOLATION_SAMPLE = 8;
const uint INTERPOLATION_PER_PRIMITIVE = 16;

<* One input or output variable of an entry point (language, sections 7 and 8). `param` is the parameter of
   an input. `member` is the member of a struct parameter or a struct result, or -1 for the whole value.
   `builtin` is NONE for a user value at `location`. `interpolation` holds INTERPOLATION_* bits. An output of
   a mesh shader is in `Checker.mesh_parts`, with `per_primitive` set for a member of the primitive struct. *>
struct IoVar {
    String name;
    TypeId type;
    bool output;
    uint param;
    int member;
    BuiltinValue builtin;
    uint location;
    uint interpolation;
    bool per_primitive;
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
        case name == "cull_primitive": return CULL_PRIMITIVE;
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
            return has_workgroups(stage) && !output;
        case POSITION:
            return ((stage == VERTEX || stage == MESH) && output) || (stage == FRAGMENT && !output);
        case POINT_SIZE:
        case CLIP_DISTANCE:
            return (stage == VERTEX || stage == MESH) && output;
        case VERTEX_INDEX:
        case INSTANCE_INDEX:
        case DRAW_INDEX:
            return stage == VERTEX && !output;
        case FRONT_FACING:
        case SAMPLE_INDEX:
            return stage == FRAGMENT && !output;
        case PRIMITIVE_ID:
            return (stage == FRAGMENT && !output) || (stage == MESH && output);
        case CULL_PRIMITIVE:
        case PRIMITIVE_POINT_INDICES:
        case PRIMITIVE_LINE_INDICES:
        case PRIMITIVE_TRIANGLE_INDICES:
            return stage == MESH && output;
        case FRAG_DEPTH:
            return stage == FRAGMENT && output;
        case SAMPLE_MASK:
            return stage == FRAGMENT;
        case SUBGROUP_SIZE:
        case SUBGROUP_INVOCATION_ID:
            return !output;
        case SUBGROUP_ID:
        case NUM_SUBGROUPS:
            return has_workgroups(stage) && !output;
        case NONE:
            return false;
    }
}

<* True for the stages that run in workgroups: compute, task, and mesh. *>
fn bool has_workgroups(Stage stage) => stage == COMPUTE || stage == TASK || stage == MESH;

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
        case CULL_PRIMITIVE:
            return type == BOOL_TYPE;
        case SAMPLE_MASK:
            return type == self.types.array(UINT_TYPE, 1);
        case PRIMITIVE_LINE_INDICES:
            return type == self.types.vector(UINT_TYPE, 2);
        case PRIMITIVE_TRIANGLE_INDICES:
            return type == self.types.vector(UINT_TYPE, 3);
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
        case FRONT_FACING:
        case CULL_PRIMITIVE:
            return "bool";
        case SAMPLE_MASK: return "uint[1]";
        default: return "uint";
    }
}

fn String stage_name(Stage stage) {
    switch (stage) {
        case VERTEX: return "vertex";
        case FRAGMENT: return "fragment";
        case COMPUTE: return "compute";
        case TASK: return "task";
        case MESH: return "mesh";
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
    if (has_workgroups(info.stage)) {
        self.read_local_size(function, local_size, name_span);
        if (info.result != VOID_TYPE && info.result != POISON_TYPE) {
            self.error(name_span, "a %s entry point returns 'void'", stage_name(info.stage));
        }
    } else if (local_size) {
        self.error(local_size.span, "'@LocalSize' is only for compute, task, and mesh entry points");
    }
    Tag* limits = self.find_tag(info.attributes, "c3sl.mesh_limits");
    if (info.stage == MESH) {
        self.read_mesh_limits(function, limits, name_span);
    } else if (limits) {
        self.error(limits.span, "'@MeshLimits' is only for mesh entry points");
    }
    self.functions.get_ref(function).mesh_index_count = 3;
    self.functions.get_ref(function).mesh_parts_start = (uint)self.mesh_parts.len();
    bool has_push = false;
    for (uint i = 0; i < info.params_count; i++) {
        ParamInfo* param = self.params.get_ref((sz)(info.params_start + i));
        if (param.type == POISON_TYPE) continue;
        Tag* stage_io = self.find_tag(param.attributes, "c3sl.io");
        if (stage_io) {
            self.add_stage_param(function, i, stage_io);
            continue;
        }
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
    if (info.result != VOID_TYPE && info.result != POISON_TYPE && !has_workgroups(info.stage)) {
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
        Stage stage = self.functions[function].stage;
        self.error(name_span, "a %s entry point needs '@LocalSize(x, y, z)'", stage_name(stage));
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

fn void Checker.read_mesh_limits(&self, uint function, Tag* limits, SourceSpan name_span) {
    if (!limits) {
        self.error(name_span, "a mesh entry point needs '@MeshLimits(vertices, primitives)'");
        return;
    }
    for (uint i = 0; i < 2; i++) {
        ConstValue value = self.list_element(limits.value, i);
        if (value.kind != INT || value.integer < 1 || value.integer > uint::max) {
            self.error(limits.span, "each limit of '@MeshLimits' must be an integer of 1 or more");
            return;
        }
        self.functions.get_ref(function).mesh_limits[i] = (uint)value.integer;
    }
}

<* The attribute that gives the `c3sl.io` tag `kind`, for a message. *>
fn String stage_io_attribute(String kind) {
    switch {
        case kind == "mesh_vertices": return "@MeshVertices";
        case kind == "mesh_triangles": return "@MeshTriangles";
        case kind == "mesh_primitives": return "@MeshPrimitives";
        case kind == "task_payload": return "@TaskPayload";
        case kind == "ray_payload": return "@RayPayload";
        case kind == "hit_attribute": return "@HitAttribute";
        default: return "@CallableData";
    }
}

<* A parameter of a mesh or a task entry point with a `c3sl.io` tag: an output array of a mesh shader, or the
   task payload (language, section 8.4). It becomes a module variable of the entry point. *>
fn void Checker.add_stage_param(&self, uint function, uint index, Tag* tag) {
    FunctionInfo info = self.functions[function];
    ParamInfo* param = self.params.get_ref((sz)(info.params_start + index));
    String attribute = stage_io_attribute(tag.value.text);
    if (self.find_tag(param.attributes, "c3sl.push") || self.find_tag(param.attributes, "c3sl.builtin") ||
        self.find_tag(param.attributes, "c3sl.location")) {
        self.error(param.span, "the parameter '%s' with '%s' cannot have another interface attribute", param.name,
            attribute);
        return;
    }
    for (uint i = 0; i < index; i++) {
        Tag* other = self.find_tag(self.params[(sz)(info.params_start + i)].attributes, "c3sl.io");
        if (other && other.value.text == tag.value.text) {
            self.error(param.span, "an entry point has at most one '%s' parameter", attribute);
            return;
        }
    }
    if (tag.value.text == "task_payload") {
        self.add_task_payload(function, param);
        return;
    }
    bool vertices = tag.value.text == "mesh_vertices";
    bool primitives = tag.value.text == "mesh_primitives";
    if (!vertices && !primitives && tag.value.text != "mesh_triangles") {
        self.error(param.span, "'%s' is only for ray tracing entry points", attribute);
        return;
    }
    if (info.stage != MESH) {
        self.error(param.span, "'%s' is only for mesh entry points", attribute);
        return;
    }
    TypeInfo array = *self.types.get(param.type);
    if (array.kind != ARRAY || array.length != 0) {
        self.error(param.span, "'%s' takes a slice, such as 'Vertex[] %s'", attribute, param.name);
        return;
    }
    uint limit = info.mesh_limits[vertices ? 0 : 1];
    if (limit == 0) return;
    uint parts_start = (uint)self.mesh_parts.len();
    IoVar io = { .name = param.name, .type = array.element, .output = true, .member = -1, .span = param.span };
    if (!vertices && !primitives) {
        TypeInfo element = *self.types.get(array.element);
        uint count = array.element == UINT_TYPE ? 1 : element.kind == VECTOR && element.element == UINT_TYPE ?
            element.length : 0;
        if (count == 0 || count == 4) {
            self.error(
                param.span, "'@MeshTriangles' takes 'uint[<3>][]' for triangles, 'uint[<2>][]' for lines, or "
                "'uint[]' for points, not '%s[]'", self.types.name(array.element));
            return;
        }
        BuiltinValue[3] indices = { PRIMITIVE_POINT_INDICES, PRIMITIVE_LINE_INDICES, PRIMITIVE_TRIANGLE_INDICES };
        io.builtin = indices[count - 1];
        self.functions.get_ref(function).mesh_index_count = count;
        self.mesh_parts.push(io);
    } else if (!self.add_mesh_struct(function, io, primitives)) {
        return;
    }
    self.globals.push({
        .symbol      = info.symbol,
        .name        = param.name,
        .type        = self.types.array(array.element, limit),
        .kind        = MESH_OUTPUT,
        .parts_start = parts_start,
        .parts_count = (uint)self.mesh_parts.len() - parts_start,
    });
    param.type = self.types.array(array.element, limit);
    param.role = MESH_OUTPUT;
    param.global = (uint)self.globals.len();
}

<* The outputs of the vertex struct or the primitive struct of a mesh shader: one for each member, which has
   a built-in attribute or `@Location(n)`. *>
fn bool Checker.add_mesh_struct(&self, uint function, IoVar io, bool primitives) {
    String what = primitives ? "primitive" : "vertex";
    if (self.types.kind(io.type) != STRUCT) {
        self.error(io.span, "the %s output of a mesh shader is a slice of a struct, not of '%s'", what,
            self.types.name(io.type));
        return false;
    }
    if (!self.complete(io.type)) return false;
    TypeInfo info = *self.types.get(io.type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    Context context = self.decl_context(info.decl, info.args_count > 0 ? io.type : POISON_TYPE);
    MemberInfo[] members = self.types.members_of(io.type);
    uint before = self.diagnostics.error_count;
    foreach (index, member_id : tree.ids(decl.members)) {
        if (index >= members.len) break;
        AttributeSet attributes = self.read_attributes(context, tree.member((MemberId)member_id).attributes);
        IoVar part = io;
        part.name = members[index].name;
        part.type = members[index].type;
        part.member = (int)index;
        part.span = members[index].span;
        part.per_primitive = primitives;
        part.interpolation = self.interpolation_of(attributes);
        self.add_mesh_part(function, part, attributes);
    }
    return self.diagnostics.error_count == before;
}

fn void Checker.add_mesh_part(&self, uint function, IoVar part, AttributeSet attributes) {
    Tag* builtin = self.find_tag(attributes, "c3sl.builtin");
    Tag* location = self.find_tag(attributes, "c3sl.location");
    if (!builtin && !location) {
        self.error(part.span, "'%s' needs '@Location(n)' or a built-in value", part.name);
        return;
    }
    if (builtin && location) {
        self.error(part.span, "'%s' cannot have both a built-in attribute and '@Location'", part.name);
        return;
    }
    if (part.interpolation != 0 && (builtin || part.per_primitive)) {
        self.error(part.span, "'%s' takes no interpolation attribute", part.name);
        return;
    }
    if ((part.interpolation & INTERPOLATION_PER_PRIMITIVE) != 0) {
        self.error(part.span, "'@PerPrimitive' is for a fragment input; a member of the primitive struct is "
            "per-primitive already");
        return;
    }
    IoVar[] others = self.mesh_parts.array_view()[self.functions[function].mesh_parts_start..];
    if (builtin) {
        part.builtin = builtin_named(builtin.value.text);
        BuiltinValue value = part.builtin;
        bool allowed = part.per_primitive ? value == PRIMITIVE_ID || value == CULL_PRIMITIVE :
            value == POSITION || value == POINT_SIZE || value == CLIP_DISTANCE;
        if (!allowed) {
            self.error(
                part.span, "'%s' is not a built-in value of a mesh %s", builtin.value.text,
                part.per_primitive ? "primitive" : "vertex");
            return;
        }
        if (!self.builtin_type_ok(value, part.type)) {
            self.error(
                part.span, "the built-in value '%s' has the type '%s', not '%s'", builtin.value.text,
                self.builtin_type_text(value), self.types.name(part.type));
            return;
        }
        foreach (&other : others) {
            if (other.builtin == value) {
                self.error(part.span, "the built-in value '%s' is already an output", builtin.value.text);
                return;
            }
        }
        self.mesh_parts.push(part);
        return;
    }
    if (location.value.kind != INT || location.value.integer < 0 || location.value.integer > 1023) {
        self.error(location.span, "'@Location' needs an integer from 0 to 1023");
        return;
    }
    part.location = (uint)location.value.integer;
    if (!self.location_type_ok(part)) return;
    foreach (&other : others) {
        if (other.builtin == NONE && other.location == part.location) {
            self.error(part.span, "location %d already has an output", part.location);
            return;
        }
    }
    self.mesh_parts.push(part);
}

<* The task payload: a pointer parameter of a task shader, or a value parameter of a mesh shader, to a struct.
   *>
fn void Checker.add_task_payload(&self, uint function, ParamInfo* param) {
    Stage stage = self.functions[function].stage;
    if (stage != TASK && stage != MESH) {
        self.error(param.span, "'@TaskPayload' is only for task and mesh entry points");
        return;
    }
    TypeId payload = param.type;
    if (stage == TASK) {
        if (self.types.kind(param.type) != POINTER) {
            self.error(
                param.span, "a task shader writes the payload through a pointer, such as 'Payload* %s'", param.name);
            return;
        }
        payload = self.types.get(param.type).element;
    } else if (self.types.kind(param.type) == POINTER) {
        self.error(param.span, "a mesh shader reads the payload as a value, such as 'Payload %s'", param.name);
        return;
    }
    if (self.types.kind(payload) != STRUCT) {
        self.error(param.span, "the task payload must be a struct, not '%s'", self.types.name(payload));
        return;
    }
    self.globals.push({
        .symbol = self.functions[function].symbol,
        .name   = param.name,
        .type   = payload,
        .kind   = TASK_PAYLOAD,
    });
    param.role = TASK_PAYLOAD;
    param.global = (uint)self.globals.len();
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
            case "per_primitive": bits |= INTERPOLATION_PER_PRIMITIVE;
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
    if (has_workgroups(stage)) {
        self.error(
            io.span, "a %s entry point has no '@Location' values%s", stage_name(stage),
            stage == MESH ? "; its outputs are in the slices with '@MeshVertices' and '@MeshPrimitives'" : "");
        return;
    }
    if (!self.location_type_ok(io)) return;
    TypeKind kind = self.types.kind(self.types.scalar_of(self.types.flat(io.type)));
    bool interpolated = (stage == VERTEX && io.output) || (stage == FRAGMENT && !io.output);
    if (io.interpolation != 0 && !interpolated) {
        self.error(io.span, "interpolation applies only to a vertex or mesh output, or a fragment input");
        return;
    }
    if ((io.interpolation & INTERPOLATION_PER_PRIMITIVE) != 0 && stage != FRAGMENT) {
        self.error(io.span, "'@PerPrimitive' is only for a fragment input");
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

<* True when the type of a `@Location` value is a 32-bit scalar or vector; otherwise report it. *>
fn bool Checker.location_type_ok(&self, IoVar io) {
    TypeId scalar = self.types.scalar_of(self.types.flat(io.type));
    TypeKind kind = self.types.kind(scalar);
    if ((kind == INTEGER || kind == FLOAT) && self.types.get(scalar).size == 4) return true;
    self.error(
        io.span, "a '@Location' value is a 32-bit 'int', 'uint', or 'float', or a vector of one, not '%s'",
        self.types.name(io.type));
    return false;
}

<* Report an entry point that reaches a built-in of another stage: `discard()`, `ddx`, `ddy`, or `fwidth`
   outside a fragment shader, `set_mesh_outputs` outside a mesh shader, or `emit_mesh_tasks` outside a task
   shader. *>
fn void Checker.check_stage_uses(&self) {
    foreach (index, &info : self.functions) {
        if (info.stage == NONE) continue;
        for (uint k = 0; k < 3; k++) {
            StageUse kind = StageUse::from_ordinal(k);
            Stage owner = kind == FRAGMENT_ONLY ? Stage.FRAGMENT : kind == MESH_ONLY ? Stage.MESH : Stage.TASK;
            if (info.stage == owner) continue;
            List{uint} seen;
            seen.tinit();
            String use = self.stage_use((uint)index, kind, &seen);
            if (use.len == 0) continue;
            SyntaxTree* tree = self.tree(info.decl.file);
            self.error(
                tree.span(tree.decl(info.decl.decl).name), "a %s entry point reaches '%s', which only a %s shader "
                "can use", stage_name(info.stage), use, stage_name(owner));
        }
    }
}

<* The first built-in of the kind `kind` that `function` uses, directly or through a call, or "". *>
fn String Checker.stage_use(&self, uint function, StageUse kind, List{uint}* seen) {
    if (array::contains(seen.array_view(), function)) return "";
    seen.push(function);
    FunctionInfo info = self.functions[function];
    if (info.stage_uses[kind.ordinal].len > 0) return info.stage_uses[kind.ordinal];
    for (uint i = 0; i < info.calls_count; i++) {
        String use = self.stage_use(self.calls[(sz)(info.calls_start + i)], kind, seen);
        if (use.len > 0) return use;
    }
    return "";
}

fn void Checker.note_fragment_use(&self, String name) => self.note_stage_use(FRAGMENT_ONLY, name);

fn void Checker.note_stage_use(&self, StageUse kind, String name) {
    FunctionInfo* info = self.functions.get_ref(self.current.function);
    if (info.stage_uses[kind.ordinal].len == 0) info.stage_uses[kind.ordinal] = name;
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
