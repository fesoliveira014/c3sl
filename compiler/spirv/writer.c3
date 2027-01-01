module c3slc::spirv;
import std::collections::list, std::collections::map;
import c3sl, c3slc, c3slc::check @public, c3slc::ir @public;

<* The most bytes of source text in one OpSource or OpSourceContinued, so that the instruction stays under
   65535 words. *>
const uint MAX_SOURCE_CHUNK = 260000;
// In `Writer.mesh_members`: a mesh output that is a variable of its own, not a member of a Block struct.
const uint NO_MEMBER = uint::max;

<* The kind of memory of an atomic instruction, which selects the device feature that it needs: BUFFER for GPU
   memory, SHARED for a workgroup variable and the task payload, IMAGE for a texel. *>
enum AtomicMemory {
    BUFFER,
    SHARED,
    IMAGE,
}

struct PointerType {
    uint storage;
    uint pointee;
    uint id;
}

<* What a constant of the module is. `bits` is its value, or the place of its elements in `Module.constants`. *>
struct ConstantKey {
    uint type;
    bool is_null;
    ulong bits;
}

struct FunctionType {
    uint result;
    uint params_start;
    uint params_count;
    uint id;
}

<* The targets of `break` and `continue`. A switch has an entry too, for `break`; its `next` is the one of the
   enclosing loop. *>
struct LoopLabels {
    uint merge;
    uint next;
    bool is_switch;
}

<* The labels of the blocks that end with a `continue` or a `break` of a loop, one for each such item in the order of
   the code, or 0 when the item emits no branch. They give the parents of the MERGE values (ir.c3, Op). *>
struct LoopEdges {
    List{uint} continues;
    List{uint} breaks;
}

<* A pointer that the current block made from a GPU address, for the next load from the same record. *>
struct CachedPointer {
    uint type;
    uint address;
    uint pointer;
}

<* An OpPhi of a loop header: `position` is the place of its back value in `Writer.code`. *>
struct HeaderPhi {
    sz position;
    ValueId merge;
}

<* The labels of the bodies of a switch that the writer is in, in `Writer.switch_labels`, and the body that it
   writes. `exits` is where its edges to the code after it start in `Writer.switch_exits`. *>
struct SwitchLabels {
    uint start;
    uint body;
    uint exits;
}

<* One leaf member of the flat push block: its type, and its offset in the push struct. *>
struct PushMember {
    TypeId type;
    uint offset;
}

<* A member of a struct or an element of an array, and its offset in the C3 layout. *>
struct CompositePart {
    TypeId type;
    uint   offset;
}

<* Where a load or a store goes. The alignment is that of an address in GPU memory, and 0 in a buffer. *>
struct MemoryPlace {
    uint storage;
    uint pointer;
    uint alignment;
    bool non_uniform;
}

<* The state of one SPIR-V module: the words of each section, and the ids that it already declared. All
   lists use the temporary allocator. *>
struct Writer {
    ir::Module* program;
    TypeTable* types;
    uint next_id;
    List{uint} capabilities;
    c3sl::DeviceFeatures features;
    List{uint} names;
    List{uint} decorations;
    List{uint} globals;
    List{uint} code;
    List{uint} plain_types;
    List{uint} explicit_types;
    List{uint} read_only_types;
    List{uint} matrix_structs;
    List{WideConstant} wide_constants;
    uint pair_struct;
    List{PointerType} pointers;
    HashMap{ConstantKey, uint} constants;
    List{FunctionType} function_types;
    List{uint} function_type_params;
    List{uint} interface_variables;
    List{uint} function_ids;
    List{uint} io_variables;
    List{SampledImageType} sampled_types;
    List{SampledImageType} depth_types;
    uint glsl_std;
    uint entry;
    uint push_variable;
    List{uint} global_variables;
    List{uint} atomic_image_variables;
    List{uint} buffer_blocks;
    List{SampledImageType} atomic_image_types;
    List{uint} mesh_variables;
    List{uint} mesh_members;
    List{String} extensions;
    uint matrix_4x3;
    List{PushMember} push_members;
    ir::Function* function;
    List{uint} values;
    List{uint} slot_variables;
    List{uint} param_ids;
    List{LoopLabels} loops;
    List{LoopEdges} loop_edges;
    uint current_label;
    List{uint} incoming;
    List{CachedPointer} record_pointers;
    List{bool} whole_uses;
    List{uint} parts_start;
    List{uint} parts;
    List{SwitchLabels} switches;
    List{uint} switch_labels;
    List{uint} switch_exits;
    bool terminated;
    SourceMap* sources;
    List{uint} debug;
    List{uint} debug_sources;
    uint debug_set;
    uint debug_none;
    uint debug_unit;
    uint debug_function;
    uint debug_expression;
    List{DebugType} debug_types;
    bool debug_scope_open;
    uint line_file;
    uint line_number;
    uint line_column;
}

fn bool ConstantKey.equals(self, ConstantKey other) @operator(==) {
    return self.type == other.type && self.is_null == other.is_null && self.bits == other.bits;
}

fn uint ConstantKey.hash(self) => (self.bits ^ ((ulong)self.type << 32)).hash();

<* The SPIR-V module of one entry point: the entry function and the functions that it calls. With `sources`,
   the module also holds the path and the text of each source file of these functions, and the source line
   of each statement (architecture, section 8).
   @param [&in] program : "The IR."
   @param entry : "The index of an entry point function in `program.functions`."
   @param sources : "The source files of the compilation, or null for a module without line information."
   @param features : "Receives the optional device features that the module needs, or null."
   @return "The words of the module, in the temporary allocator." *>
fn uint[] write_entry_point(
    ir::Module* program,
    uint entry,
    SourceMap* sources = null,
    c3sl::DeviceFeatures* features = null
) {
    Writer writer = { .program = program, .types = program.types, .next_id = 1, .sources = sources };
    writer.init_lists();
    writer.add_capability(CAPABILITY_SHADER);
    List{uint} order;
    order.tinit();
    writer.collect_calls(entry, &order);
    writer.entry = entry;
    Stage stage = program.functions[(sz)entry].stage;
    if (stage == TASK || stage == MESH) writer.use_mesh_shading();
    if (check::is_ray_tracing(stage)) writer.use_ray_tracing();
    writer.declare_io(program.functions.get_ref((sz)entry));
    foreach (index : order) writer.function_ids.set(index, writer.new_id());
    if (sources) writer.start_debug_info(entry);
    foreach (index : order) writer.write_function(index, index == entry);
    uint[] words = writer.assemble(entry);
    if (features) *features = writer.features;
    return words;
}

fn void Writer.init_lists(&self) {
    self.capabilities.tinit();
    self.extensions.tinit();
    self.names.tinit();
    self.decorations.tinit();
    self.globals.tinit();
    self.code.tinit();
    self.plain_types.tinit();
    self.explicit_types.tinit();
    self.read_only_types.tinit();
    self.matrix_structs.tinit();
    self.wide_constants.tinit();
    self.record_pointers.tinit();
    self.constants.tinit();
    self.function_types.tinit();
    self.function_type_params.tinit();
    self.interface_variables.tinit();
    self.function_ids.tinit();
    self.io_variables.tinit();
    self.sampled_types.tinit();
    self.depth_types.tinit();
    self.push_members.tinit();
    self.values.tinit();
    self.slot_variables.tinit();
    self.global_variables.tinit();
    foreach (g : self.program.globals) self.global_variables.push(0);
    self.atomic_image_variables.tinit();
    foreach (g : self.program.globals) self.atomic_image_variables.push(0);
    self.buffer_blocks.tinit();
    foreach (g : self.program.globals) self.buffer_blocks.push(0);
    self.atomic_image_types.tinit();
    self.mesh_variables.tinit();
    self.mesh_members.tinit();
    foreach (p : self.program.mesh_parts) {
        self.mesh_variables.push(0);
        self.mesh_members.push(NO_MEMBER);
    }
    self.param_ids.tinit();
    self.loops.tinit();
    self.loop_edges.tinit();
    self.incoming.tinit();
    self.whole_uses.tinit();
    self.parts_start.tinit();
    self.parts.tinit();
    self.switches.tinit();
    self.switch_labels.tinit();
    self.switch_exits.tinit();
    foreach (f : self.program.functions) self.function_ids.push(0);
    self.debug.tinit();
    self.debug_sources.tinit();
    self.debug_types.tinit();
    if (self.sources) {
        foreach (file : self.sources.files) self.debug_sources.push(0);
    }
}

<* Add `function` and every function that it calls, directly or not, to `order`, each one time. *>
fn void Writer.collect_calls(&self, uint function, List{uint}* order) {
    foreach (index : *order) {
        if (index == function) return;
    }
    order.push(function);
    ir::Function* f = self.program.functions.get_ref((sz)function);
    foreach (&inst : f.insts) {
        if (inst.op == CALL) self.collect_calls(inst.a, order);
    }
}

fn uint Writer.new_id(&self) => self.next_id++;

<* Use the extension SPV_EXT_mesh_shader and its capability. *>
fn void Writer.use_mesh_shading(&self) {
    self.add_capability(CAPABILITY_MESH_SHADING_EXT);
    self.add_extension("SPV_EXT_mesh_shader");
}

fn void Writer.add_extension(&self, String name) {
    if (!array::contains(self.extensions.array_view(), name)) self.extensions.push(name);
}

fn void Writer.add_capability(&self, uint capability) {
    foreach (existing : self.capabilities) {
        if (existing == capability) return;
    }
    self.capabilities.push(capability);
    switch (capability) {
        case CAPABILITY_INT64: self.features.shader_int64 = true;
        case CAPABILITY_INT16: self.features.shader_int16 = true;
        case CAPABILITY_INT8: self.features.shader_int8 = true;
        case CAPABILITY_FLOAT64: self.features.shader_float64 = true;
        case CAPABILITY_FLOAT16: self.features.shader_float16 = true;
        case CAPABILITY_SAMPLE_RATE_SHADING: self.features.sample_rate_shading = true;
        case CAPABILITY_CLIP_DISTANCE: self.features.shader_clip_distance = true;
        case CAPABILITY_DRAW_PARAMETERS: self.features.shader_draw_parameters = true;
        case CAPABILITY_GEOMETRY: self.features.geometry_shader = true;
        case CAPABILITY_RUNTIME_DESCRIPTOR_ARRAY: self.features.runtime_descriptor_array = true;
        case CAPABILITY_RAY_QUERY_KHR: self.features.ray_query = true;
        case CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES: self.features.buffer_device_address = true;
        case CAPABILITY_SAMPLED_CUBE_ARRAY: self.features.image_cube_array = true;
        case CAPABILITY_SHADER_LAYER: self.features.shader_output_layer = true;
        case CAPABILITY_DEMOTE_TO_HELPER_INVOCATION: self.features.shader_demote_to_helper_invocation = true;
        case CAPABILITY_SHADER_VIEWPORT_INDEX: self.features.shader_output_viewport_index = true;
        case CAPABILITY_MULTI_VIEWPORT: self.features.multi_viewport = true;
        case CAPABILITY_MULTI_VIEW: self.features.multiview = true;
        case CAPABILITY_FRAGMENT_BARYCENTRIC_KHR: self.features.fragment_shader_barycentric = true;
        case CAPABILITY_IMAGE_GATHER_EXTENDED: self.features.shader_image_gather_extended = true;
        case CAPABILITY_UNIFORM_BUFFER_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_uniform_buffer_array_dynamic_indexing = true;
        case CAPABILITY_SAMPLED_IMAGE_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_sampled_image_array_dynamic_indexing = true;
        case CAPABILITY_STORAGE_BUFFER_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_storage_buffer_array_dynamic_indexing = true;
        case CAPABILITY_STORAGE_IMAGE_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_storage_image_array_dynamic_indexing = true;
        case CAPABILITY_UNIFORM_BUFFER_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_uniform_buffer_array_non_uniform_indexing = true;
        case CAPABILITY_SAMPLED_IMAGE_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_sampled_image_array_non_uniform_indexing = true;
        case CAPABILITY_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_storage_buffer_array_non_uniform_indexing = true;
        case CAPABILITY_STORAGE_IMAGE_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_storage_image_array_non_uniform_indexing = true;
        case CAPABILITY_UNIFORM_TEXEL_BUFFER_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_uniform_texel_buffer_array_dynamic_indexing = true;
        case CAPABILITY_STORAGE_TEXEL_BUFFER_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_storage_texel_buffer_array_dynamic_indexing = true;
        case CAPABILITY_UNIFORM_TEXEL_BUFFER_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_uniform_texel_buffer_array_non_uniform_indexing = true;
        case CAPABILITY_STORAGE_TEXEL_BUFFER_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_storage_texel_buffer_array_non_uniform_indexing = true;
        case CAPABILITY_INPUT_ATTACHMENT_ARRAY_DYNAMIC_INDEXING:
            self.features.shader_input_attachment_array_dynamic_indexing = true;
        case CAPABILITY_INPUT_ATTACHMENT_ARRAY_NON_UNIFORM_INDEXING:
            self.features.shader_input_attachment_array_non_uniform_indexing = true;
        default: break;
    }
}

// --- Encoding ---

fn void emit(List{uint}* section, ushort op, uint[] operands) {
    section.push(((uint)(operands.len + 1) << 16) | op);
    foreach (word : operands) section.push(word);
}

<* The words of a literal string: UTF-8, ended by a zero byte, padded to a whole word. *>
fn void add_string(List{uint}* words, String text) {
    uint word = 0;
    usz index = 0;
    foreach (c : text) {
        word |= (uint)c << (8 * (index % 4));
        index++;
        if (index % 4 == 0) {
            words.push(word);
            word = 0;
        }
    }
    words.push(word);
}

fn void emit_with_string(List{uint}* section, ushort op, uint[] before, String text, uint[] after = {}) {
    List{uint} operands;
    operands.tinit();
    foreach (word : before) operands.push(word);
    add_string(&operands, text);
    foreach (word : after) operands.push(word);
    emit(section, op, operands.array_view());
}

fn void Writer.name(&self, uint id, String text) {
    if (text.len > 0) emit_with_string(
        section: &self.names,
        op:      OP_NAME,
        before:  { id },
        text:    text,
    );
}

// --- Types ---

<* The type that SPIR-V sees: the backing type of a typedef, an enum, a constdef, or a bitstruct, and `ulong`
   for a `GpuPtr`. *>
fn TypeId Writer.flat(&self, TypeId type) {
    while (true) {
        TypeInfo* info = self.types.get(type);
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

<* The SPIR-V type of a struct that a `GpuConstPtr` reads: a copy of the struct type with the C3 layout, with
   `NonWritable` on each member, as glslang writes a `readonly` buffer reference (language, section 17.1).
   Another type has no decoration, so it is the type with the C3 layout. *>
fn uint Writer.read_only_type(&self, TypeId type) {
    type = self.flat(type);
    if (self.types.kind(type) != STRUCT) return self.type_id(type, true);
    while (self.read_only_types.len() <= (sz)type) self.read_only_types.push(0);
    if (self.read_only_types[(sz)type] != 0) return self.read_only_types[(sz)type];
    MemberInfo[] members = self.types.members_of(type);
    List{uint} operands;
    operands.tinit();
    uint id = self.new_id();
    operands.push(id);
    foreach (member : members) operands.push(self.type_id(member.type, true));
    emit(&self.globals, OP_TYPE_STRUCT, operands.array_view());
    self.name(id, string::tformat("%s_read_only", self.types.name(type)));
    foreach (index, member : members) {
        emit(&self.decorations, OP_MEMBER_DECORATE, { id, (uint)index, DECORATION_OFFSET, member.offset });
        emit(&self.decorations, OP_MEMBER_DECORATE, { id, (uint)index, DECORATION_NON_WRITABLE });
        self.decorate_matrix(id, (uint)index, member.type);
    }
    self.read_only_types.set((sz)type, id);
    return id;
}

fn bool Writer.is_composite(&self, TypeId type) {
    TypeKind kind = self.types.kind(self.flat(type));
    return kind == STRUCT || kind == ARRAY;
}

<* The part at `index` of a struct or an array. *>
fn CompositePart Writer.part(&self, TypeId type, uint index) {
    TypeId flat = self.flat(type);
    if (self.types.kind(flat) == STRUCT) {
        MemberInfo member = self.types.members_of(flat)[index];
        return { member.type, member.offset };
    }
    TypeId element = self.types.get(flat).element;
    return { element, index * self.types.get(element).size };
}

<* `value`, which was loaded from a buffer or the push block, as a value of the type without decorations: a struct or an
   array part by part. `OpCopyLogical` does this in one instruction, but a driver of AMD for Windows crashed on
   shaders with it (architecture, section 5). *>
fn uint Writer.without_layout(&self, TypeId type, uint value) {
    if (!self.is_composite(type)) return value;
    List{uint} parts;
    parts.tinit();
    for (uint i = 0; i < (uint)self.part_count(type); i++) {
        TypeId part = self.part(type, i).type;
        parts.push(self.without_layout(part, self.op(OP_COMPOSITE_EXTRACT, self.type_id(part, true), { value, i })));
    }
    return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(type), parts.array_view());
}

<* The place of the member or the element `index`, which is `part`, of the struct or the array at `place`. *>
fn MemoryPlace Writer.part_place(&self, MemoryPlace place, CompositePart part, uint index) {
    uint pointer_type = self.pointer_id(place.storage, self.type_id(part.type, true));
    place.pointer = self.op(OP_ACCESS_CHAIN, pointer_type, { place.pointer, self.uint_constant(index) });
    if (place.non_uniform) self.non_uniform(place.pointer);
    // The largest power of two that divides the offset.
    if (part.offset && place.alignment) place.alignment = min(place.alignment, part.offset & (~part.offset + 1));
    return place;
}

<* Load the `type` at `place` in GPU memory, which has the C3 layout, as a value of the type without decorations: a
   struct or an array part by part. AMD's drivers for Windows crash on a load of a whole one (architecture,
   section 5). *>
fn uint Writer.load_value(&self, MemoryPlace place, TypeId type) {
    if (self.is_composite(type)) {
        return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(type), self.load_parts(place, type).array_view());
    }
    return self.op(OP_LOAD, self.type_id(type), { place.pointer, MEMORY_ACCESS_ALIGNED, place.alignment });
}

<* The value of each part of the struct or the array `type` at `place` in GPU memory, as load_value loads it. *>
fn List{uint} Writer.load_parts(&self, MemoryPlace place, TypeId type) {
    List{uint} values;
    values.tinit();
    for (uint i = 0; i < (uint)self.part_count(type); i++) {
        CompositePart part = self.part(type, i);
        values.push(self.load_value(self.part_place(place, part, i), part.type));
    }
    return values;
}

<* Store `value` at `place`, which holds a `type` in the C3 layout: a struct or an array part by part. AMD's drivers
   for Windows crash on a store of a whole one (architecture, section 5). *>
fn void Writer.store_parts(&self, MemoryPlace place, TypeId type, uint value) {
    if (!self.is_composite(type)) {
        if (place.alignment) {
            emit(&self.code, OP_STORE, { place.pointer, value, MEMORY_ACCESS_ALIGNED, place.alignment });
        } else {
            emit(&self.code, OP_STORE, { place.pointer, value });
        }
        return;
    }
    for (uint i = 0; i < (uint)self.part_count(type); i++) {
        CompositePart part = self.part(type, i);
        MemoryPlace part_place = self.part_place(place, part, i);
        self.store_parts(part_place, part.type, self.op(OP_COMPOSITE_EXTRACT, self.type_id(part.type), { value, i }));
    }
}

<* The SPIR-V type of `type`. With `explicit_layout`, a struct or an array has the C3 layout as `Offset` and
   `ArrayStride` decorations, for GPU memory and the push block. *>
fn uint Writer.type_id(&self, TypeId type, bool explicit_layout = false) {
    type = self.flat(type);
    TypeInfo info = *self.types.get(type);
    bool layout = explicit_layout && (info.kind == STRUCT || info.kind == ARRAY);
    List{uint}* cache = layout ? &self.explicit_types : &self.plain_types;
    while (cache.len() <= (sz)type) cache.push(0);
    if ((*cache)[(sz)type] != 0) return (*cache)[(sz)type];
    uint id;
    switch (info.kind) {
        case VOID:
            id = self.new_id();
            emit(&self.globals, OP_TYPE_VOID, { id });
        case BOOL:
            id = self.new_id();
            emit(&self.globals, OP_TYPE_BOOL, { id });
        case INTEGER:
            if (info.size == 8 && self.program.narrow_addresses) {
                id = self.halves_type();
                break;
            }
            id = self.new_id();
            uint width = info.size * 8;
            if (width == 8) self.add_capability(CAPABILITY_INT8);
            if (width == 16) self.add_capability(CAPABILITY_INT16);
            if (width == 64) self.add_capability(CAPABILITY_INT64);
            emit(&self.globals, OP_TYPE_INT, { id, width, info.is_signed ? 1 : 0 });
        case FLOAT:
            id = self.new_id();
            uint width = info.size * 8;
            if (width == 16) self.add_capability(CAPABILITY_FLOAT16);
            if (width == 64) self.add_capability(CAPABILITY_FLOAT64);
            emit(&self.globals, OP_TYPE_FLOAT, { id, width });
        case VECTOR:
            uint element = self.type_id(info.element);
            id = self.new_id();
            emit(&self.globals, OP_TYPE_VECTOR, { id, element, info.length });
        case MATRIX:
            uint column = self.type_id(info.element);
            id = self.new_id();
            emit(&self.globals, OP_TYPE_MATRIX, { id, column, info.length });
        case RESOURCE:
            id = self.resource_type(type, false);
        case RAY_QUERY:
            id = self.new_id();
            emit(&self.globals, OP_TYPE_RAY_QUERY_KHR, { id });
            self.use_ray_query();
        case ARRAY:
            uint element = self.type_id(info.element, layout);
            if (info.length == 0) {
                id = self.new_id();
                emit(&self.globals, OP_TYPE_RUNTIME_ARRAY, { id, element });
                self.add_capability(CAPABILITY_RUNTIME_DESCRIPTOR_ARRAY);
                break;
            }
            uint length = self.uint_constant(info.length);
            id = self.new_id();
            emit(&self.globals, OP_TYPE_ARRAY, { id, element, length });
            if (layout) {
                uint stride = self.types.get(info.element).size;
                emit(&self.decorations, OP_DECORATE, { id, DECORATION_ARRAY_STRIDE, stride });
            }
        case STRUCT:
            MemberInfo[] members = self.types.members_of(type);
            List{uint} operands;
            operands.tinit();
            operands.push(0);
            foreach (member : members) operands.push(self.type_id(member.type, layout));
            id = self.new_id();
            operands.set(0, id);
            emit(&self.globals, OP_TYPE_STRUCT, operands.array_view());
            self.name(id, layout ? string::tformat("%s_layout", info.name) : info.name);
            foreach (index, member : members) {
                if (layout) {
                    emit(&self.decorations, OP_MEMBER_DECORATE, { id, (uint)index, DECORATION_OFFSET, member.offset });
                    self.decorate_matrix(id, (uint)index, member.type);
                }
                emit_with_string(
                    section: &self.names,
                    op:      OP_MEMBER_NAME,
                    before:  { id, (uint)index },
                    text:    member.name,
                );
            }
        default:
            unreachable("the writer got a type that the checker does not allow in a shader");
    }
    cache.set((sz)type, id);
    return id;
}

<* A struct member in explicit layout that is a matrix, or an array of them, has `ColMajor` and a
   `MatrixStride` of one column: the C3 layout has no padding between the columns. *>
fn void Writer.decorate_matrix(&self, uint structure, uint index, TypeId type) {
    if (!self.is_matrix_data(type)) return;
    uint stride = self.types.get(self.types.get(self.innermost(type)).element).size;
    emit(&self.decorations, OP_MEMBER_DECORATE, { structure, index, DECORATION_COL_MAJOR });
    emit(&self.decorations, OP_MEMBER_DECORATE, { structure, index, DECORATION_MATRIX_STRIDE, stride });
}

<* The type of the elements of an array, also of an array of arrays, or `type` itself when it is no array. *>
fn TypeId Writer.innermost(&self, TypeId type) {
    type = self.flat(type);
    while (self.types.kind(type) == ARRAY) type = self.flat(self.types.get(type).element);
    return type;
}

<* True for a matrix and for an array of matrices. *>
fn bool Writer.is_matrix_data(&self, TypeId type) => self.types.kind(self.innermost(type)) == MATRIX;

<* A struct whose one member, at offset 0, is `type`, a matrix or an array of matrices in the C3 layout. SPIR-V
   puts the `MatrixStride` on a struct member only, so a pointer into GPU memory to such a type goes through this
   struct (architecture, section 5). *>
fn uint Writer.matrix_struct(&self, TypeId type) {
    type = self.flat(type);
    while (self.matrix_structs.len() <= (sz)type) self.matrix_structs.push(0);
    if (self.matrix_structs[(sz)type] != 0) return self.matrix_structs[(sz)type];
    uint member = self.type_id(type, true);
    uint id = self.new_id();
    emit(&self.globals, OP_TYPE_STRUCT, { id, member });
    self.name(id, string::tformat("%s_in_memory", self.types.name(type)));
    emit(&self.decorations, OP_MEMBER_DECORATE, { id, 0, DECORATION_OFFSET, 0 });
    self.decorate_matrix(id, 0, type);
    self.matrix_structs.set((sz)type, id);
    return id;
}

<* A pointer type. A pointer into GPU memory adds the capability PhysicalStorageBufferAddresses, which needs the
   bufferDeviceAddress feature: a module without one uses the Logical addressing model (architecture, section
   5). *>
fn uint Writer.pointer_id(&self, uint storage, uint pointee) {
    foreach (entry : self.pointers) {
        if (entry.storage == storage && entry.pointee == pointee) return entry.id;
    }
    if (storage == STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER) self.add_capability(CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES);
    uint id = self.new_id();
    emit(&self.globals, OP_TYPE_POINTER, { id, storage, pointee });
    self.pointers.push({ storage, pointee, id });
    return id;
}

fn uint Writer.function_type_id(&self, uint result, uint[] params) {
    foreach (entry : self.function_types) {
        if (entry.result != result || entry.params_count != params.len) continue;
        bool same = true;
        foreach (index, param : params) {
            if (self.function_type_params[(sz)entry.params_start + index] != param) same = false;
        }
        if (same) return entry.id;
    }
    uint id = self.new_id();
    List{uint} operands;
    operands.tinit();
    operands.push(id);
    operands.push(result);
    foreach (param : params) operands.push(param);
    emit(&self.globals, OP_TYPE_FUNCTION, operands.array_view());
    uint start = (uint)self.function_type_params.len();
    foreach (param : params) self.function_type_params.push(param);
    self.function_types.push({ result, start, (uint)params.len, id });
    return id;
}

<* Add the capabilities that 8-bit and 16-bit values need in the storage class `storage`: GPU memory, a
   storage buffer, a uniform buffer, or the push block. *>
fn void Writer.note_storage(&self, TypeId type, uint storage) {
    type = self.flat(type);
    TypeInfo info = *self.types.get(type);
    switch (info.kind) {
        case INTEGER:
        case FLOAT:
            if (info.size != 1 && info.size != 2) break;
            bool narrow = info.size == 1;
            switch (storage) {
                case STORAGE_CLASS_PUSH_CONSTANT:
                    self.add_capability(narrow ? CAPABILITY_STORAGE_PUSH_CONSTANT8 : CAPABILITY_STORAGE_PUSH_CONSTANT16);
                case STORAGE_CLASS_UNIFORM:
                    self.add_capability(
                        narrow ? CAPABILITY_UNIFORM_AND_STORAGE_BUFFER8_BIT_ACCESS
                               : CAPABILITY_UNIFORM_AND_STORAGE_BUFFER16_BIT_ACCESS);
                default:
                    self.add_capability(narrow ? CAPABILITY_STORAGE_BUFFER8_BIT_ACCESS : CAPABILITY_STORAGE_BUFFER16_BIT_ACCESS);
            }
        case VECTOR:
        case ARRAY:
        case MATRIX:
            self.note_storage(info.element, storage);
        case STRUCT:
            foreach (member : self.types.members_of(type)) self.note_storage(member.type, storage);
        default:
            break;
    }
}

// --- Constants ---

<* The id of a constant that the module already has, or 0. An array that the writer takes apart needs a constant for
   each index, so this must not search all of them. *>
fn uint Writer.constant_bits(&self, uint type, ulong bits, bool is_null) {
    return self.constants.get({ .type = type, .is_null = is_null, .bits = bits }) ?? 0;
}

fn uint Writer.uint_constant(&self, uint value) {
    return self.constant_id(check::UINT_TYPE, check::int_value(value));
}

fn uint Writer.constant_id(&self, TypeId type, ConstValue value) {
    if (value.kind == NONE) return self.null_id(type);
    if (value.kind == LIST) return self.composite_constant(type, value);
    type = self.flat(type);
    TypeInfo info = *self.types.get(type);
    uint type_id = self.type_id(type);
    ulong bits;
    switch (info.kind) {
        case BOOL:
            bits = value.boolean ? 1 : 0;
        case INTEGER:
            bits = (ulong)value.integer;
            if (info.size == 8 && self.program.narrow_addresses) return self.wide_constant(bits);
            if (info.size < 8) bits &= ((ulong)1 << (info.size * 8)) - 1;
        case FLOAT:
            switch (info.size) {
                case 2: bits = half_bits((float)value.real);
                case 4: bits = bitcast((float)value.real, uint);
                default: bits = bitcast(value.real, ulong);
            }
        default:
            unreachable("a constant of this type does not exist");
    }
    uint found = self.constant_bits(type_id, bits, false);
    if (found != 0) return found;
    uint id = self.new_id();
    if (info.kind == BOOL) {
        emit(&self.globals, value.boolean ? OP_CONSTANT_TRUE : OP_CONSTANT_FALSE, { type_id, id });
    } else if (info.size == 8) {
        emit(&self.globals, OP_CONSTANT, { type_id, id, (uint)bits, (uint)(bits >> 32) });
    } else {
        ulong word = bits;
        if (info.kind == INTEGER && info.is_signed && info.size < 4 && (bits >> (info.size * 8 - 1)) != 0) {
            word |= ~(((ulong)1 << (info.size * 8)) - 1);
        }
        emit(&self.globals, OP_CONSTANT, { type_id, id, (uint)word });
    }
    self.constants.set({ .type = type_id, .bits = bits }, id);
    return id;
}

<* `OpConstantComposite` for a LIST constant: an array, a vector, or a struct. Its elements are in
   `Module.constants`. *>
fn uint Writer.composite_constant(&self, TypeId type, ConstValue value) {
    type = self.flat(type);
    TypeInfo info = *self.types.get(type);
    uint type_id = self.type_id(type);
    uint found = self.constant_bits(type_id, value.list_start, false);
    if (found != 0) return found;
    List{uint} operands;
    operands.tinit();
    operands.push(type_id);
    operands.push(0);
    for (uint i = 0; i < value.list_count; i++) {
        TypeId element = info.kind == STRUCT ? self.types.members_of(type)[i].type : info.element;
        operands.push(self.constant_id(element, self.program.constants[(sz)(value.list_start + i)]));
    }
    uint id = self.new_id();
    operands[1] = id;
    emit(&self.globals, OP_CONSTANT_COMPOSITE, operands.array_view());
    self.constants.set({ .type = type_id, .bits = value.list_start }, id);
    return id;
}

fn uint Writer.null_id(&self, TypeId type) {
    uint type_id = self.type_id(type);
    uint found = self.constant_bits(type_id, 0, true);
    if (found != 0) return found;
    uint id = self.new_id();
    emit(&self.globals, OP_CONSTANT_NULL, { type_id, id });
    self.constants.set({ .type = type_id, .is_null = true }, id);
    return id;
}

<* The IEEE half-precision bits of `value`, rounded to the nearest value. *>
fn ushort half_bits(float value) {
    uint bits = bitcast(value, uint);
    uint sign = (bits >> 16) & 0x8000;
    int exponent = (int)((bits >> 23) & 0xff) - 127 + 15;
    uint mantissa = bits & 0x7fffff;
    if (((bits >> 23) & 0xff) == 0xff) return (ushort)(sign | 0x7c00 | (mantissa != 0 ? 0x200 : 0));
    if (exponent >= 31) return (ushort)(sign | 0x7c00);
    if (exponent <= 0) {
        if (exponent < -10) return (ushort)sign;
        mantissa |= 0x800000;
        uint shift = (uint)(14 - exponent);
        uint half = mantissa >> shift;
        if ((mantissa >> (shift - 1)) & 1) half++;
        return (ushort)(sign | half);
    }
    uint result = sign | ((uint)exponent << 10) | (mantissa >> 13);
    if (mantissa & 0x1000) result++;
    return (ushort)result;
}

// --- Functions ---

fn void Writer.write_function(&self, uint index, bool entry) {
    ir::Function* f = self.program.functions.get_ref((sz)index);
    self.function = f;
    uint result = self.type_id(entry ? check::VOID_TYPE : f.result);
    List{uint} param_types;
    param_types.tinit();
    if (!entry) {
        foreach (&param : f.params) {
            uint type = self.type_id(param.type);
            param_types.push(param.by_pointer ? self.pointer_id(STORAGE_CLASS_FUNCTION, type) : type);
        }
    }
    uint function_type = self.function_type_id(result, param_types.array_view());
    uint id = self.function_ids[(sz)index];
    self.name(id, f.name);
    if (self.sources) self.debug_function = self.debug_function_of(f, entry);
    emit(&self.code, OP_FUNCTION, { result, id, 0, function_type });
    self.param_ids.clear();
    foreach (index2, type : param_types) {
        uint param = self.new_id();
        emit(&self.code, OP_FUNCTION_PARAMETER, { type, param });
        self.name(param, f.params[index2].name);
        self.param_ids.push(param);
    }
    self.current_label = self.new_id();
    emit(&self.code, OP_LABEL, { self.current_label });
    self.record_pointers.clear();
    self.line_file = 0;
    self.slot_variables.clear();
    foreach (&slot : f.slots) {
        if (slot.pointer_param != 0) {
            self.slot_variables.push(self.param_ids[(sz)slot.pointer_param - 1]);
            continue;
        }
        if (self.types.kind(slot.type) == POINTER || slot.type == check::VOID_TYPE) {
            self.slot_variables.push(0);
            continue;
        }
        uint pointer = self.pointer_id(STORAGE_CLASS_FUNCTION, self.type_id(slot.type));
        uint variable = self.new_id();
        emit(&self.code, OP_VARIABLE, { pointer, variable, STORAGE_CLASS_FUNCTION });
        self.name(variable, slot.name);
        self.slot_variables.push(variable);
    }
    self.debug_scope_open = false;
    if (self.sources) self.define_debug_function(id);
    self.values.clear();
    foreach (i : f.insts) self.values.push(0);
    self.find_uses(f, entry);
    self.terminated = false;
    self.write_block(f.body);
    if (!self.terminated) {
        if (entry || f.result == check::VOID_TYPE) {
            emit(&self.code, OP_RETURN, {});
        } else {
            emit(&self.code, OP_UNREACHABLE, {});
        }
    }
    emit(&self.code, OP_FUNCTION_END, {});
}

<* A switch: `OpSwitch` in a selection construct. Its bodies follow in source order, so a body can fall
   through to the next one with NEXTCASE. `break` in a body goes to the merge block, and `continue` to the
   enclosing loop. *>
fn void Writer.write_switch(&self, Item* item) {
    ir::Function* f = self.function;
    SwitchInfo info = f.switches[(sz)item.index];
    uint merge = self.new_id();
    uint start = (uint)self.switch_labels.len();
    for (uint body = 0; body < info.bodies_count; body++) self.switch_labels.push(self.new_id());
    uint default_label = info.default_body >= 0 ? self.switch_labels[(sz)start + info.default_body] : merge;
    TypeId selector = self.flat(f.type_of(item.value));
    bool wide = self.types.get(selector).size == 8;
    List{uint} operands;
    operands.tinit();
    operands.push(self.value(item.value));
    operands.push(default_label);
    for (uint t = 0; t < info.targets_count; t++) {
        SwitchTarget target = f.switch_targets[(sz)(info.targets_start + t)];
        operands.push((uint)target.literal);
        if (wide) operands.push((uint)(target.literal >> 32));
        operands.push(self.switch_labels[(sz)(start + target.body)]);
    }
    uint entry = info.default_body >= 0 ? 0 : self.edge_label();
    emit(&self.code, OP_SELECTION_MERGE, { merge, 0 });
    emit(&self.code, OP_SWITCH, operands.array_view());
    self.terminated = true;
    self.loops.push({ merge, self.loops.len() > 0 ? self.loops[^1].next : 0, true });
    uint exits = (uint)self.switch_exits.len();
    self.switches.push({ start, 0, exits });
    for (uint body = 0; body < info.bodies_count; body++) {
        self.switches[^1].body = body;
        self.label(self.switch_labels[(sz)(start + body)]);
        self.write_block(f.switch_bodies[(sz)(info.bodies_start + body)]);
        self.switch_exits.push(self.edge_label());
        self.branch(merge);
    }
    self.switches.pop()!!;
    self.loops.pop()!!;
    self.switch_labels.size = start;
    self.label(merge);
    self.incoming.clear();
    self.incoming.push(entry);
    for (sz i = exits; i < self.switch_exits.len(); i++) self.incoming.push(self.switch_exits[i]);
    self.switch_exits.size = exits;
}

fn void Writer.label(&self, uint id) {
    emit(&self.code, OP_LABEL, { id });
    self.current_label = id;
    self.record_pointers.clear();
    self.terminated = false;
    self.line_file = 0;
    self.debug_scope_open = false;
}

fn void Writer.branch(&self, uint target) {
    if (self.terminated) return;
    emit(&self.code, OP_BRANCH, { target });
    self.terminated = true;
}

fn void Writer.write_block(&self, BlockId block) {
    ir::Function* f = self.function;
    ItemId id = f.block(block).first;
    while (id != ir::NO_ITEM) {
        Item item = *f.item(id);
        id = item.next;
        self.line(item.span);
        switch (item.kind) {
            case INST:
                self.write_inst(item.value);
            case IF:
                uint then_label = self.new_id();
                uint merge = self.new_id();
                uint else_label = item.second != ir::NO_BLOCK ? self.new_id() : merge;
                emit(&self.code, OP_SELECTION_MERGE, { merge, 0 });
                emit(&self.code, OP_BRANCH_CONDITIONAL, { self.value(item.value), then_label, else_label });
                uint else_end = self.current_label;
                self.label(then_label);
                self.write_block(item.first);
                uint then_end = self.edge_label();
                self.branch(merge);
                if (item.second != ir::NO_BLOCK) {
                    self.label(else_label);
                    self.write_block(item.second);
                    else_end = self.edge_label();
                    self.branch(merge);
                }
                self.label(merge);
                self.incoming.clear();
                self.incoming.push(then_end);
                self.incoming.push(else_end);
            case LOOP:
                uint header = self.new_id();
                uint test = self.new_id();
                uint body = self.new_id();
                uint next = self.new_id();
                uint merge = self.new_id();
                uint entry = self.edge_label();
                self.branch(header);
                self.label(header);
                List{HeaderPhi} header_phis = self.header_phis(item.first, entry);
                emit(&self.code, OP_LOOP_MERGE, { merge, next, 0 });
                self.branch(test);
                self.label(test);
                self.write_block(item.first);
                uint test_end = 0;
                if (item.value != ir::NO_VALUE) {
                    test_end = self.current_label;
                    emit(&self.code, OP_BRANCH_CONDITIONAL, { self.value(item.value), body, merge });
                    self.terminated = true;
                } else {
                    self.branch(body);
                }
                self.loops.push({ merge, next, false });
                LoopEdges edges;
                edges.continues.tinit();
                edges.breaks.tinit();
                self.loop_edges.push(edges);
                self.label(body);
                self.write_block(item.second);
                edges = self.loop_edges.pop()!!;
                self.incoming.clear();
                foreach (label : edges.continues) self.incoming.push(label);
                self.incoming.push(self.edge_label());
                self.branch(next);
                self.label(next);
                self.write_block(item.third);
                self.loops.pop()!!;
                uint back = self.edge_label();
                self.finish_header_phis(header_phis.array_view(), back);
                if (item.back != ir::NO_VALUE) {
                    emit(&self.code, OP_BRANCH_CONDITIONAL, { self.value(item.back), header, merge });
                    self.terminated = true;
                } else {
                    self.branch(header);
                }
                self.label(merge);
                self.incoming.clear();
                self.incoming.push(test_end);
                foreach (label : edges.breaks) self.incoming.push(label);
                self.incoming.push(item.back != ir::NO_VALUE ? back : 0);
            case SWITCH:
                self.write_switch(&item);
            case NEXTCASE:
                SwitchLabels current = self.switches[^1];
                self.branch(self.switch_labels[(sz)(current.start + current.body + 1)]);
            case BREAK:
                if (self.loops[^1].is_switch) {
                    self.switch_exits.push(self.edge_label());
                } else {
                    self.loop_edges[^1].breaks.push(self.edge_label());
                }
                self.branch(self.loops[^1].merge);
            case CONTINUE:
                self.loop_edges[^1].continues.push(self.edge_label());
                self.branch(self.loops[^1].next);
            case RETURN:
                if (self.function == self.program.functions.get_ref((sz)self.entry)) {
                    if (item.value != ir::NO_VALUE) self.write_outputs(item.value);
                    emit(&self.code, OP_RETURN, {});
                } else if (item.value != ir::NO_VALUE) {
                    emit(&self.code, OP_RETURN_VALUE, { self.value(item.value) });
                } else {
                    emit(&self.code, OP_RETURN, {});
                }
                self.terminated = true;
        }
    }
}

fn uint Writer.value(&self, ValueId id) => self.values[(sz)id];

<* A pointer of the type `type` to the GPU address `address`, made once in each block. *>
fn uint Writer.record_pointer(&self, uint type, uint address) {
    foreach (cached : self.record_pointers) {
        if (cached.type == type && cached.address == address) return cached.pointer;
    }
    uint pointer = self.address_pointer(type, address);
    self.record_pointers.push({ type, address, pointer });
    return pointer;
}

<* A pointer to the part `path` of the `record` at the GPU address `address`. The part has the type `type`; without a
   path it is the whole record. A record that is a matrix or an array of matrices is the member of its
   `matrix_struct`. `read_only` is true for a read through a `GpuConstPtr`. *>
fn uint Writer.gpu_pointer(
    &self,
    uint address,
    TypeId record,
    TypeId type,
    uint[] path = {},
    bool read_only = false
) {
    bool in_struct = self.is_matrix_data(record);
    uint pointee = in_struct ? self.matrix_struct(record)
        : read_only ? self.read_only_type(record) : self.type_id(record, true);
    uint record_type = self.pointer_id(STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER, pointee);
    if (path.len == 0 && !in_struct) return self.address_pointer(record_type, address);
    List{uint} operands;
    operands.tinit();
    operands.push(self.record_pointer(record_type, address));
    if (in_struct) operands.push(self.uint_constant(0));
    foreach (step : path) operands.push(self.value((ValueId)step));
    uint part_type = self.pointer_id(STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER, self.type_id(type, true));
    return self.op(OP_ACCESS_CHAIN, part_type, operands.array_view());
}

<* The label of the block that a branch here leaves, or 0 when the block has ended and no branch follows. *>
fn uint Writer.edge_label(&self) => self.terminated ? 0 : self.current_label;

<* Write the OpPhi of each MERGE at the start of `test`, the condition block of a loop, in the loop header. The second
   parent is the end of the continue block, which is not written yet: finish_header_phis fills it. *>
fn List{HeaderPhi} Writer.header_phis(&self, BlockId test, uint entry) {
    ir::Function* f = self.function;
    List{HeaderPhi} phis;
    phis.tinit();
    ItemId id = f.block(test).first;
    while (id != ir::NO_ITEM && f.item(id).kind == INST && f.inst(f.item(id).value).op == MERGE) {
        ValueId merge = f.item(id).value;
        uint[] args = f.args_of(f.inst(merge));
        if (entry == 0 || args[0] == (uint)ir::NO_VALUE) unreachable("a loop header without an entry value");
        uint result = self.new_id();
        self.values.set((sz)merge, result);
        emit(&self.code, OP_PHI, { self.value_type(merge), result, self.value((ValueId)args[0]), entry, 0, 0 });
        phis.push({ (sz)self.code.len() - 2, merge });
        id = f.item(id).next;
    }
    return phis;
}

<* Fill the second parent of each phi of header_phis: the value at the end of the continue block, which ends in the
   block `back`. *>
fn void Writer.finish_header_phis(&self, HeaderPhi[] phis, uint back) {
    if (phis.len == 0) return;
    if (back == 0) unreachable("a loop header without a back edge");
    foreach (phi : phis) {
        uint[] args = self.function.args_of(self.function.inst(phi.merge));
        if (args[1] == (uint)ir::NO_VALUE) unreachable("a loop header without a back value");
        self.code.set(phi.position, self.value((ValueId)args[1]));
        self.code.set(phi.position + 1, back);
    }
}

fn uint Writer.value_type(&self, ValueId id) => self.type_id(self.function.type_of(id));

<* Write one instruction of the IR and record the SPIR-V id of its value. *>
fn void Writer.write_inst(&self, ValueId id) {
    ir::Function* f = self.function;
    Inst inst = *f.inst(id);
    uint[] args = f.args_of(&inst);
    uint result;
    switch (inst.op) {
        case CONSTANT:
            result = self.constant_id(inst.type, self.program.constants[(sz)inst.a]);
        case ZERO:
            result = self.null_id(inst.type);
        case PARAM:
            result = self.param_ids[(sz)inst.a];
        case INPUT:
            result = self.input(id, inst.a);
        case LOAD:
            uint pointer = self.slot_pointer(inst.a, inst.type, args);
            result = self.op(OP_LOAD, self.type_id(inst.type), { pointer });
        case STORE:
            uint pointer = self.slot_pointer(inst.a, f.type_of((ValueId)inst.b), args);
            emit(&self.code, OP_STORE, { pointer, self.value((ValueId)inst.b) });
        case GLOBAL_LOAD:
            if (self.program.globals[(sz)inst.a].kind == MESH_OUTPUT) {
                result = self.mesh_output(inst.a, inst.type, args, 0);
                break;
            }
            if (is_buffer(self.program.globals[(sz)inst.a].kind)) {
                result = self.buffer_load(
                    global:        inst.a,
                    type:          inst.type,
                    path:          args,
                    uniform_index: inst.uniform_index,
                );
                break;
            }
            uint pointer = self.global_pointer(inst.a, inst.type, args);
            result = self.op(OP_LOAD, self.type_id(inst.type), { pointer });
        case GLOBAL_STORE:
            if (self.program.globals[(sz)inst.a].kind == MESH_OUTPUT) {
                self.mesh_output(inst.a, f.type_of((ValueId)inst.b), args, self.value((ValueId)inst.b));
                break;
            }
            if (is_buffer(self.program.globals[(sz)inst.a].kind)) {
                self.buffer_store(
                    global:        inst.a,
                    type:          f.type_of((ValueId)inst.b),
                    path:          args,
                    value:         self.value((ValueId)inst.b),
                    uniform_index: inst.uniform_index,
                );
                break;
            }
            uint pointer = self.global_pointer(inst.a, f.type_of((ValueId)inst.b), args);
            emit(&self.code, OP_STORE, { pointer, self.value((ValueId)inst.b) });
        case GPU_ATOMIC:
            TypeId type = self.atomic_type(&inst, args);
            uint pointer_type = self.pointer_id(STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER, self.type_id(type));
            uint pointer = self.address_pointer(pointer_type, self.value((ValueId)inst.a));
            result = self.atomic(
                kind:    AtomicKind::from_ordinal(inst.b),
                memory:  BUFFER,
                pointer: pointer,
                type:    type,
                values:  args,
            );
        case GLOBAL_ATOMIC:
            uint[] values = args[inst.c..];
            TypeId type = self.atomic_type(&inst, values);
            bool buffer = self.program.globals[(sz)inst.a].kind == STORAGE_BUFFER;
            uint pointer = buffer
                ? self.buffer_pointer(
                    global:        inst.a,
                    type:          type,
                    path:          args[:inst.c],
                    uniform_index: inst.uniform_index,
                )
                : self.global_pointer(inst.a, type, args[:inst.c]);
            result = self.atomic(
                kind:    AtomicKind::from_ordinal(inst.b),
                memory:  buffer ? AtomicMemory.BUFFER : AtomicMemory.SHARED,
                pointer: pointer,
                type:    type,
                values:  values,
            );
        case ARRAY_LENGTH:
            result = self.array_length(inst.a, args, inst.uniform_index);
        case SLOT_POINTER:
            result = self.slot_variables[(sz)inst.a];
        case RESOURCE:
            result = self.resource_value(&inst);
        case RESOURCE_METHOD:
            result = self.resource_method(&inst, args);
        case RAY_QUERY_METHOD:
            result = self.ray_query_method(&inst, args);
        case RAY_FUNCTION:
            result = self.ray_function(&inst, args);
        case MATH:
            result = self.math(&inst, args);
        case SUBGROUP:
            result = self.subgroup(&inst, args);
        case DISCARD:
            emit(&self.code, OP_KILL, {});
            self.label(self.new_id());
        case DEMOTE:
            self.add_capability(CAPABILITY_DEMOTE_TO_HELPER_INVOCATION);
            emit(&self.code, OP_DEMOTE_TO_HELPER_INVOCATION, {});
        case UNIFORM:
            result = self.value((ValueId)inst.a);
        case IS_HELPER_INVOCATION:
            self.add_capability(CAPABILITY_DEMOTE_TO_HELPER_INVOCATION);
            self.add_extension("SPV_EXT_demote_to_helper_invocation");
            result = self.op(OP_IS_HELPER_INVOCATION_EXT, self.type_id(inst.type), {});
        case MESH_OUTPUTS:
            emit(&self.code, OP_SET_MESH_OUTPUTS_EXT, { self.value((ValueId)inst.a), self.value((ValueId)inst.b) });
        case EMIT_MESH_TASKS:
            List{uint} operands;
            operands.tinit();
            foreach (count : (uint[3]){ inst.a, inst.b, inst.c }) operands.push(self.value((ValueId)count));
            foreach (&param : self.program.functions[(sz)self.entry].params) {
                if (param.role == TASK_PAYLOAD) operands.push(self.global_variable(param.global - 1));
            }
            emit(&self.code, OP_EMIT_MESH_TASKS_EXT, operands.array_view());
            self.label(self.new_id());
        case DERIVATIVE:
            ushort op = inst.b == 0 ? OP_DPDX : inst.b == 1 ? OP_DPDY : OP_FWIDTH;
            result = self.op(op, self.type_id(inst.type), { self.value((ValueId)inst.a) });
        case BARRIER:
            uint semantics = self.uint_constant(inst.b | MEMORY_SEMANTICS_ACQUIRE_RELEASE);
            if (inst.a == 1) {
                uint workgroup = self.uint_constant(SCOPE_WORKGROUP);
                emit(&self.code, OP_CONTROL_BARRIER, { workgroup, workgroup, semantics });
            } else if (inst.a == 2) {
                self.add_capability(CAPABILITY_GROUP_NON_UNIFORM);
                uint subgroup = self.uint_constant(SCOPE_SUBGROUP);
                emit(&self.code, OP_CONTROL_BARRIER, { subgroup, subgroup, semantics });
            } else {
                emit(&self.code, OP_MEMORY_BARRIER, { self.uint_constant(SCOPE_DEVICE), semantics });
            }
        case GPU_LOAD:
            self.note_storage(inst.type, STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER);
            bool part = args.len > 0;
            if (part) self.note_storage(inst.record, STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER);
            MemoryPlace place = {
                .storage   = STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER,
                .pointer   = self.gpu_pointer(
                    address:   self.value((ValueId)inst.a),
                    record:    part ? inst.record : inst.type,
                    type:      inst.type,
                    path:      args,
                    read_only: inst.c == 1,
                ),
                .alignment = inst.b,
            };
            result = self.is_composite(inst.type)
                ? self.build(id, inst.type, self.load_parts(place, inst.type).array_view())
                : self.load_value(place, inst.type);
        case GPU_STORE:
            TypeId type = f.type_of((ValueId)inst.b);
            self.note_storage(type, STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER);
            MemoryPlace place = {
                .storage   = STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER,
                .pointer   = self.gpu_pointer(address: self.value((ValueId)inst.a), record: type, type: type),
                .alignment = inst.c,
            };
            self.store_parts(place, type, self.value((ValueId)inst.b));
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
            if (self.types.kind(self.flat(f.type_of((ValueId)inst.a))) == MATRIX) {
                result = self.matrix_arithmetic(&inst);
                break;
            }
            if (self.is_wide(inst.type)) {
                uint a = self.value((ValueId)inst.a);
                uint b = self.value((ValueId)inst.b);
                switch (inst.op) {
                    case ADD:
                    case SUB:
                        result = self.wide_add(inst.op, a, b);
                    case MUL:
                        result = self.wide_mul(a, b);
                    default:
                        unreachable("the checker allows only '+' and '-' on a 64-bit value without shaderInt64");
                }
                break;
            }
            result = self.op(self.arithmetic_op(inst.op, inst.type), self.type_id(inst.type),
                { self.value((ValueId)inst.a), self.value((ValueId)inst.b) });
            if (inst.no_contraction && self.component_kind(inst.type) == FLOAT) self.forbid_contraction(result);
        case EQ:
        case NE:
        case LT:
        case LE:
        case GT:
        case GE:
            if (self.is_wide(f.type_of((ValueId)inst.a))) {
                result = self.wide_compare(inst.op, self.value((ValueId)inst.a), self.value((ValueId)inst.b));
                break;
            }
            result = self.comparison(inst.op, (ValueId)inst.a, (ValueId)inst.b, inst.type);
        case NEG:
            if (self.types.kind(self.flat(inst.type)) == MATRIX) {
                result = self.matrix_arithmetic(&inst);
                break;
            }
            ushort op = self.component_kind(inst.type) == FLOAT ? OP_F_NEGATE : OP_S_NEGATE;
            result = self.op(op, self.type_id(inst.type), { self.value((ValueId)inst.a) });
        case BIT_NOT:
            result = self.op(OP_NOT, self.type_id(inst.type), { self.value((ValueId)inst.a) });
        case NOT:
            result = self.op(OP_LOGICAL_NOT, self.type_id(inst.type), { self.value((ValueId)inst.a) });
        case CONVERT:
            result = self.convert(self.value((ValueId)inst.a), f.type_of((ValueId)inst.a), inst.type);
        case SPLAT:
            uint length = self.types.get(self.flat(inst.type)).length;
            uint scalar = self.value((ValueId)inst.a);
            uint[4] parts = { scalar, scalar, scalar, scalar };
            result = self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(inst.type), parts[:length]);
        case EXTRACT:
            uint start = self.parts_start[(sz)inst.a];
            if (start != 0) {
                result = self.parts[(sz)(start - 1 + inst.b)];
                break;
            }
            result = self.op(OP_COMPOSITE_EXTRACT, self.type_id(inst.type), { self.value((ValueId)inst.a), inst.b });
        case EXTRACT_DYNAMIC:
            result = self.op(OP_VECTOR_EXTRACT_DYNAMIC, self.type_id(inst.type),
                { self.value((ValueId)inst.a), self.value((ValueId)inst.b) });
        case SHUFFLE:
            List{uint} operands;
            operands.tinit();
            operands.push(self.value((ValueId)inst.a));
            operands.push(self.value((ValueId)inst.b));
            foreach (component : args) operands.push(component);
            result = self.op(OP_VECTOR_SHUFFLE, self.type_id(inst.type), operands.array_view());
        case CONSTRUCT:
            if (self.types.get(inst.type).is_gpu_ptr) {
                result = self.value((ValueId)args[0]);
                break;
            }
            List{uint} operands;
            operands.tinit();
            foreach (arg : args) operands.push(self.value((ValueId)arg));
            if (args.len == self.part_count(inst.type)) {
                result = self.build(id, inst.type, operands.array_view());
                break;
            }
            result = self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(inst.type), operands.array_view());
        case CALL:
            List{uint} operands;
            operands.tinit();
            operands.push(self.function_ids[(sz)inst.a]);
            foreach (arg : args) operands.push(self.value((ValueId)arg));
            result = self.op(OP_FUNCTION_CALL, self.type_id(inst.type), operands.array_view());
        case MERGE:
            if (self.values[(sz)id] != 0) return;
            List{uint} operands;
            operands.tinit();
            foreach (index, arg : args) {
                uint parent = index < self.incoming.len() ? self.incoming[index] : 0;
                if (parent == 0) continue;
                if (arg == (uint)ir::NO_VALUE) unreachable("a merge value without a value for an edge");
                operands.push(self.value((ValueId)arg));
                operands.push(parent);
            }
            if (operands.len() == 0) {
                result = self.op(OP_UNDEF, self.value_type(id), {});
            } else {
                result = self.op(OP_PHI, self.value_type(id), operands.array_view());
            }
        case NONE:
            unreachable("an empty instruction");
    }
    self.values.set((sz)id, result);
}

<* Mark the arithmetic result so the driver preserves its separate rounding. *>
fn void Writer.forbid_contraction(&self, uint result) {
    emit(&self.decorations, OP_DECORATE, { result, DECORATION_NO_CONTRACTION });
}

<* Emit an instruction with a result type and a result id; the result id goes after the type. *>
fn uint Writer.op(&self, ushort op, uint type, uint[] operands) {
    uint id = self.new_id();
    List{uint} words;
    words.tinit();
    words.push(type);
    words.push(id);
    foreach (word : operands) words.push(word);
    emit(&self.code, op, words.array_view());
    return id;
}

fn uint Writer.slot_pointer(&self, uint slot, TypeId type, uint[] path) {
    return self.chain(
        variable: self.slot_variables[(sz)slot],
        storage:  STORAGE_CLASS_FUNCTION,
        type:     type,
        path:     path,
    );
}

fn uint Writer.global_pointer(&self, uint global, TypeId type, uint[] path) {
    return self.chain(
        variable: self.global_variable(global),
        storage:  global_storage(self.program.globals[(sz)global].kind),
        type:     type,
        path:     path,
    );
}

<* The storage class of a module variable that is not a resource or a mesh output. *>
fn uint global_storage(GlobalKind kind) {
    switch (kind) {
        case TLOCAL: return STORAGE_CLASS_PRIVATE;
        case TASK_PAYLOAD: return STORAGE_CLASS_TASK_PAYLOAD_WORKGROUP_EXT;
        case RAY_PAYLOAD: return STORAGE_CLASS_RAY_PAYLOAD_KHR;
        case INCOMING_RAY_PAYLOAD: return STORAGE_CLASS_INCOMING_RAY_PAYLOAD_KHR;
        case HIT_ATTRIBUTE: return STORAGE_CLASS_HIT_ATTRIBUTE_KHR;
        case CALLABLE_DATA: return STORAGE_CLASS_CALLABLE_DATA_KHR;
        case INCOMING_CALLABLE_DATA: return STORAGE_CLASS_INCOMING_CALLABLE_DATA_KHR;
        default: return STORAGE_CLASS_WORKGROUP;
    }
}

<* A pointer to the part `path` of `variable`, which has the type `type`. *>
fn uint Writer.chain(&self, uint variable, uint storage, TypeId type, uint[] path) {
    if (path.len == 0) return variable;
    List{uint} operands;
    operands.tinit();
    operands.push(variable);
    foreach (step : path) operands.push(self.value((ValueId)step));
    uint pointer_type = self.pointer_id(storage, self.type_id(type));
    return self.op(OP_ACCESS_CHAIN, pointer_type, operands.array_view());
}

<* Load (`value` 0) or store `value` in the part `path` of the mesh output `global`, which has the type `type`.
   A vertex or a primitive struct has one variable for each member, so a whole element, or the whole array of
   them, is loaded or stored member by member. *>
fn uint Writer.mesh_output(&self, uint global, TypeId type, uint[] path, uint value) {
    ir::Global info = self.program.globals[(sz)global];
    if (self.mesh_variables[(sz)info.parts_start] == 0) self.declare_mesh_output(global);
    bool members = self.program.mesh_parts[(sz)info.parts_start].member >= 0;
    uint element = path.len > 0 ? self.value((ValueId)path[0]) : 0;
    int member = -1;
    uint rest = 1;
    if (members && path.len > 1) {
        Inst* constant = self.function.inst((ValueId)path[1]);
        member = (int)self.program.constants[(sz)constant.a].integer;
        rest = 2;
    }
    List{uint} steps;
    steps.tinit();
    if (path.len > rest) {
        foreach (step : path[rest..]) steps.push(self.value((ValueId)step));
    }
    return self.mesh_part(
        global:  global,
        type:    type,
        element: element,
        member:  member,
        steps:   steps.array_view(),
        value:   value,
    );
}

<* The same as mesh_output, with SPIR-V ids: `element` is the element index, or 0 for the whole array; `member`
   is the member of the element struct, or -1 for the whole element; `steps` select a part below that. *>
fn uint Writer.mesh_part(&self, uint global, TypeId type, uint element, int member, uint[] steps, uint value) {
    ir::Global info = self.program.globals[(sz)global];
    bool members = self.program.mesh_parts[(sz)info.parts_start].member >= 0;
    List{uint} parts;
    parts.tinit();
    if (members && (element == 0 || member < 0)) {
        TypeInfo whole = *self.types.get(self.flat(type));
        uint count = element == 0 ? whole.length : (uint)self.types.members_of(type).len;
        for (uint i = 0; i < count; i++) {
            TypeId part_type = element == 0 ? whole.element : self.types.members_of(type)[i].type;
            uint part_value = 0;
            if (value != 0) part_value = self.op(OP_COMPOSITE_EXTRACT, self.type_id(part_type), { value, i });
            parts.push(self.mesh_part(
                global:  global,
                type:    part_type,
                element: element == 0 ? self.uint_constant(i) : element,
                member:  element == 0 ? -1 : (int)i,
                steps:   {},
                value:   part_value,
            ));
        }
        if (value != 0) return 0;
        return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(type), parts.array_view());
    }
    uint slot = info.parts_start + (member < 0 ? 0 : (uint)member);
    if (element != 0) parts.push(element);
    if (self.mesh_members[(sz)slot] != NO_MEMBER) parts.push(self.uint_constant(self.mesh_members[(sz)slot]));
    foreach (step : steps) parts.push(step);
    uint pointer = self.mesh_variables[(sz)slot];
    if (parts.len() > 0) {
        List{uint} operands;
        operands.tinit();
        operands.push(pointer);
        foreach (part : parts) operands.push(part);
        uint pointer_type = self.pointer_id(STORAGE_CLASS_OUTPUT, self.type_id(type));
        pointer = self.op(OP_ACCESS_CHAIN, pointer_type, operands.array_view());
    }
    if (value != 0) {
        emit(&self.code, OP_STORE, { pointer, value });
        return 0;
    }
    return self.op(OP_LOAD, self.type_id(type), { pointer });
}

<* Declare the Output variables of the mesh output `global`: one array of a Block struct for its built-in
   values, as in `gl_MeshPerVertexEXT`, and one array for each other value. *>
fn void Writer.declare_mesh_output(&self, uint global) {
    ir::Global info = self.program.globals[(sz)global];
    uint limit = self.types.get(info.type).length;
    IoVar[] parts = self.program.mesh_parts.array_view()[info.parts_start:info.parts_count];
    List{uint} block_words;
    block_words.tinit();
    uint block = self.new_id();
    block_words.push(block);
    foreach (&part : parts) {
        if (part.member >= 0 && part.builtin != NONE) block_words.push(self.type_id(part.type));
    }
    uint block_variable = 0;
    if (block_words.len() > 1) {
        emit(&self.globals, OP_TYPE_STRUCT, block_words.array_view());
        emit(&self.decorations, OP_DECORATE, { block, DECORATION_BLOCK });
        self.name(block, string::tformat("%s.builtins", self.types.name(self.types.get(info.type).element)));
        uint array = self.new_id();
        emit(&self.globals, OP_TYPE_ARRAY, { array, block, self.uint_constant(limit) });
        block_variable = self.output_variable(array, info.name);
    }
    uint member = 0;
    foreach (i, &part : parts) {
        uint slot = info.parts_start + (uint)i;
        uint capability = part.builtin == NONE ? 0 : builtin_capability(part.builtin, MESH);
        if (capability != 0) self.add_capability(capability);
        if (part.member >= 0 && part.builtin != NONE) {
            uint builtin = builtin_decoration(part.builtin, MESH);
            emit(&self.decorations, OP_MEMBER_DECORATE, { block, member, DECORATION_BUILT_IN, builtin });
            if (part.per_primitive) {
                emit(&self.decorations, OP_MEMBER_DECORATE, { block, member, DECORATION_PER_PRIMITIVE_EXT });
            }
            emit_with_string(section: &self.names, op: OP_MEMBER_NAME, before: { block, member }, text: part.name);
            self.mesh_variables.set((sz)slot, block_variable);
            self.mesh_members.set((sz)slot, member++);
            continue;
        }
        String name = part.member >= 0 ? string::tformat("%s.%s", info.name, part.name) : info.name;
        uint variable = self.output_variable(self.type_id(self.types.array(part.type, limit)), name);
        self.mesh_variables.set((sz)slot, variable);
        if (part.builtin != NONE) {
            uint builtin = builtin_decoration(part.builtin, MESH);
            emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BUILT_IN, builtin });
            continue;
        }
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_LOCATION, part.location });
        if (part.per_primitive) emit(&self.decorations, OP_DECORATE, { variable, DECORATION_PER_PRIMITIVE_EXT });
        self.decorate_interpolation(variable, part.interpolation);
    }
}

<* An Output variable of the SPIR-V type `type`, listed by the entry point. *>
fn uint Writer.output_variable(&self, uint type, String name) {
    uint variable = self.new_id();
    emit(&self.globals, OP_VARIABLE, { self.pointer_id(STORAGE_CLASS_OUTPUT, type), variable, STORAGE_CLASS_OUTPUT });
    self.name(variable, name);
    self.interface_variables.push(variable);
    return variable;
}

<* The variable of a module variable, declared at its first use. A `tlocal` variable is `Private` and starts
   with its initializer or zero. A workgroup variable starts at zero unless it has `@noinit`. A SPIR-V 1.4 or
   later entry point lists every module variable that it uses. *>
fn uint Writer.global_variable(&self, uint index) {
    if (self.global_variables[(sz)index] != 0) return self.global_variables[(sz)index];
    ir::Global global = self.program.globals[(sz)index];
    if (global.kind == RESOURCE) return self.resource_variable(index);
    if (is_buffer(global.kind)) return self.buffer_variable(index);
    bool private = global.kind == TLOCAL;
    uint storage = global_storage(global.kind);
    uint pointer = self.pointer_id(storage, self.type_id(global.type));
    uint initializer = 0;
    if (global.constant != 0) {
        initializer = self.constant_id(global.type, self.program.constants[(sz)global.constant - 1]);
    } else if (private || (global.kind == WORKGROUP && !global.noinit)) {
        initializer = self.null_id(global.type);
    }
    uint variable = self.new_id();
    if (initializer != 0) {
        emit(&self.globals, OP_VARIABLE, { pointer, variable, storage, initializer });
    } else {
        emit(&self.globals, OP_VARIABLE, { pointer, variable, storage });
    }
    self.name(variable, global.name);
    self.interface_variables.push(variable);
    self.global_variables.set((sz)index, variable);
    return variable;
}


<* An atomic instruction on `pointer`, with the device scope and relaxed semantics, as glslang writes them for
   GLSL (language, section 16.3). `type` is the type of the target, and `memory` the kind of memory that holds
   it. *>
fn uint Writer.atomic(&self, AtomicKind kind, AtomicMemory memory, uint pointer, TypeId type, uint[] values) {
    uint result_type = self.type_id(type);
    if (self.types.get(self.flat(type)).size == 8) {
        self.add_capability(CAPABILITY_INT64_ATOMICS);
        if (memory == SHARED) {
            self.features.shader_shared_int64_atomics = true;
        } else {
            self.features.shader_buffer_int64_atomics = true;
        }
    }
    bool real = self.component_kind(type) == FLOAT;
    if (real) self.note_float_atomic(kind, memory);
    bool signed = self.component_signed(type);
    uint scope = self.uint_constant(SCOPE_DEVICE);
    uint relaxed = self.uint_constant(0);
    switch (kind) {
        case LOAD:
            return self.op(OP_ATOMIC_LOAD, result_type, { pointer, scope, relaxed });
        case STORE:
            emit(&self.code, OP_ATOMIC_STORE, { pointer, scope, relaxed, self.value((ValueId)values[0]) });
            return 0;
        case COMPARE_EXCHANGE:
            uint compare = self.value((ValueId)values[0]);
            uint value = self.value((ValueId)values[1]);
            uint[6] operands = { pointer, scope, relaxed, relaxed, value, compare };
            return self.op(OP_ATOMIC_COMPARE_EXCHANGE, result_type, operands[..]);
        default:
            break;
    }
    if (real && kind != EXCHANGE) {
        uint value = self.value((ValueId)values[0]);
        if (kind == SUB) value = self.op(OP_F_NEGATE, result_type, { value });
        ushort op = kind == MIN ? OP_ATOMIC_F_MIN_EXT : kind == MAX ? OP_ATOMIC_F_MAX_EXT : OP_ATOMIC_F_ADD_EXT;
        return self.op(op, result_type, { pointer, scope, relaxed, value });
    }
    ushort op;
    switch (kind) {
        case ADD: op = OP_ATOMIC_I_ADD;
        case SUB: op = OP_ATOMIC_I_SUB;
        case AND: op = OP_ATOMIC_AND;
        case OR: op = OP_ATOMIC_OR;
        case XOR: op = OP_ATOMIC_XOR;
        case MIN: op = signed ? OP_ATOMIC_S_MIN : OP_ATOMIC_U_MIN;
        case MAX: op = signed ? OP_ATOMIC_S_MAX : OP_ATOMIC_U_MAX;
        default: op = OP_ATOMIC_EXCHANGE;
    }
    return self.op(op, result_type, { pointer, scope, relaxed, self.value((ValueId)values[0]) });
}

<* Declare what an atomic operation `kind` on a `float` in `memory` needs: the capability and the extension of
   an add or of a minimum or maximum, and the device feature (language, section 17.2). *>
fn void Writer.note_float_atomic(&self, AtomicKind kind, AtomicMemory memory) {
    switch (kind) {
        case ADD:
        case SUB:
            self.add_capability(CAPABILITY_ATOMIC_FLOAT32_ADD_EXT);
            self.add_extension("SPV_EXT_shader_atomic_float_add");
            switch (memory) {
                case BUFFER: self.features.shader_buffer_float32_atomic_add = true;
                case SHARED: self.features.shader_shared_float32_atomic_add = true;
                case IMAGE: self.features.shader_image_float32_atomic_add = true;
            }
        case MIN:
        case MAX:
            self.add_capability(CAPABILITY_ATOMIC_FLOAT32_MIN_MAX_EXT);
            self.add_extension("SPV_EXT_shader_atomic_float_min_max");
            switch (memory) {
                case BUFFER: self.features.shader_buffer_float32_atomic_min_max = true;
                case SHARED: self.features.shader_shared_float32_atomic_min_max = true;
                case IMAGE: self.features.shader_image_float32_atomic_min_max = true;
            }
        default:
            switch (memory) {
                case BUFFER: self.features.shader_buffer_float32_atomics = true;
                case SHARED: self.features.shader_shared_float32_atomics = true;
                case IMAGE: self.features.shader_image_float32_atomics = true;
            }
    }
}

<* The type of the target of an atomic instruction: its result, or the stored value for STORE. *>
fn TypeId Writer.atomic_type(&self, Inst* inst, uint[] values) {
    return inst.type != check::VOID_TYPE ? inst.type : self.function.type_of((ValueId)values[^1]);
}

// --- Operations ---

<* The scalar kind of a type or of the components of a vector type: BOOL, INTEGER, or FLOAT. *>
fn TypeKind Writer.component_kind(&self, TypeId type) {
    return self.types.kind(self.flat(self.types.scalar_of(self.flat(type))));
}

fn bool Writer.component_signed(&self, TypeId type) {
    return self.types.get(self.flat(self.types.scalar_of(self.flat(type)))).is_signed;
}

fn ushort Writer.arithmetic_op(&self, Op op, TypeId type) {
    TypeKind kind = self.component_kind(type);
    bool signed = self.component_signed(type);
    bool real = kind == FLOAT;
    switch (op) {
        case ADD: return real ? OP_F_ADD : OP_I_ADD;
        case SUB: return real ? OP_F_SUB : OP_I_SUB;
        case MUL: return real ? OP_F_MUL : OP_I_MUL;
        case DIV: return real ? OP_F_DIV : signed ? OP_S_DIV : OP_U_DIV;
        case REM: return real ? OP_F_REM : signed ? OP_S_REM : OP_U_MOD;
        case BIT_AND: return kind == BOOL ? OP_LOGICAL_AND : OP_BITWISE_AND;
        case BIT_OR: return kind == BOOL ? OP_LOGICAL_OR : OP_BITWISE_OR;
        case BIT_XOR: return kind == BOOL ? OP_LOGICAL_NOT_EQUAL : OP_BITWISE_XOR;
        case SHL: return OP_SHIFT_LEFT_LOGICAL;
        case SHR: return signed ? OP_SHIFT_RIGHT_ARITHMETIC : OP_SHIFT_RIGHT_LOGICAL;
        default: unreachable("not an arithmetic operation");
    }
}

<* A comparison. Two vectors are equal when all their components are equal (C3 `==` on vectors). A vector
   `result` keeps one bool for each component, as the `comp_*` methods need. *>
fn uint Writer.comparison(&self, Op op, ValueId a, ValueId b, TypeId result) {
    TypeId type = self.function.type_of(a);
    if (self.types.kind(self.flat(type)) == MATRIX) return self.matrix_comparison(op, a, b);
    TypeKind kind = self.component_kind(type);
    bool signed = self.component_signed(type);
    ushort code;
    switch (kind) {
        case FLOAT:
            switch (op) {
                case EQ: code = OP_F_ORD_EQUAL;
                case NE: code = OP_F_UNORD_NOT_EQUAL;
                case LT: code = OP_F_ORD_LESS_THAN;
                case LE: code = OP_F_ORD_LESS_THAN_EQUAL;
                case GT: code = OP_F_ORD_GREATER_THAN;
                default: code = OP_F_ORD_GREATER_THAN_EQUAL;
            }
        case BOOL:
            code = op == EQ ? OP_LOGICAL_EQUAL : OP_LOGICAL_NOT_EQUAL;
        default:
            switch (op) {
                case EQ: code = OP_I_EQUAL;
                case NE: code = OP_I_NOT_EQUAL;
                case LT: code = signed ? OP_S_LESS_THAN : OP_U_LESS_THAN;
                case LE: code = signed ? OP_S_LESS_THAN_EQUAL : OP_U_LESS_THAN_EQUAL;
                case GT: code = signed ? OP_S_GREATER_THAN : OP_U_GREATER_THAN;
                default: code = signed ? OP_S_GREATER_THAN_EQUAL : OP_U_GREATER_THAN_EQUAL;
            }
    }
    TypeInfo* info = self.types.get(self.flat(type));
    if (info.kind != VECTOR) return self.op(code, self.type_id(check::BOOL_TYPE), { self.value(a), self.value(b) });
    uint bools = self.type_id(self.types.vector(check::BOOL_TYPE, info.length));
    uint each = self.op(code, bools, { self.value(a), self.value(b) });
    if (self.types.kind(result) == VECTOR) return each;
    return self.op(op == EQ ? OP_ALL : OP_ANY, self.type_id(check::BOOL_TYPE), { each });
}

<* The integer type with `bytes` bytes and the signedness `signed`, as a vector of `length` when it is not 0. *>
fn TypeId Writer.integer_type(&self, uint bytes, bool signed, uint length) {
    TypeId scalar;
    switch (bytes) {
        case 1: scalar = signed ? check::ICHAR_TYPE : check::CHAR_TYPE;
        case 2: scalar = signed ? check::SHORT_TYPE : check::USHORT_TYPE;
        case 4: scalar = signed ? check::INT_TYPE : check::UINT_TYPE;
        default: scalar = signed ? check::LONG_TYPE : check::ULONG_TYPE;
    }
    return length == 0 ? scalar : self.types.vector(scalar, length);
}

<* Convert a value between two numeric or bool types with the same number of components, or between an array
   and a vector with the same elements. *>
fn uint Writer.convert(&self, uint value, TypeId from, TypeId to) {
    if (self.is_wide(from) || self.is_wide(to)) return self.wide_convert(value, from, to);
    uint target = self.type_id(to);
    if (self.type_id(from) == target) return value;
    TypeInfo source = *self.types.get(self.flat(from));
    TypeInfo goal = *self.types.get(self.flat(to));
    if (source.kind == ARRAY || goal.kind == ARRAY) {
        List{uint} parts;
        parts.tinit();
        uint element = self.type_id(source.element);
        for (uint i = 0; i < source.length; i++) parts.push(self.op(OP_COMPOSITE_EXTRACT, element, { value, i }));
        return self.op(OP_COMPOSITE_CONSTRUCT, target, parts.array_view());
    }
    uint length = goal.kind == VECTOR ? goal.length : 0;
    TypeKind from_kind = self.component_kind(from);
    TypeKind to_kind = self.component_kind(to);
    TypeInfo from_scalar = *self.types.get(self.flat(self.types.scalar_of(self.flat(from))));
    TypeInfo to_scalar = *self.types.get(self.flat(self.types.scalar_of(self.flat(to))));
    switch {
        case from_kind == BOOL:
            TypeId scalar = self.types.scalar_of(self.flat(to));
            // As in C3, a true component of a vector becomes an integer with all bits set, and a single bool 1.
            ConstValue unit = to_kind == FLOAT ? check::float_value(1) : check::int_value(length > 0 ? -1 : 1);
            uint one = self.constant_id(scalar, unit);
            uint zero = self.null_id(scalar);
            if (length > 0) {
                uint[4] ones = { one, one, one, one };
                uint[4] zeros = { zero, zero, zero, zero };
                one = self.op(OP_COMPOSITE_CONSTRUCT, target, ones[:length]);
                zero = self.op(OP_COMPOSITE_CONSTRUCT, target, zeros[:length]);
            }
            return self.op(OP_SELECT, target, { value, one, zero });
        case to_kind == BOOL:
            ushort op = from_kind == FLOAT ? OP_F_UNORD_NOT_EQUAL : OP_I_NOT_EQUAL;
            return self.op(op, target, { value, self.null_id(from) });
        case from_kind == INTEGER && to_kind == INTEGER:
            if (from_scalar.size != to_scalar.size) {
                TypeId step = self.integer_type(to_scalar.size, from_scalar.is_signed, length);
                ushort op = from_scalar.is_signed ? OP_S_CONVERT : OP_U_CONVERT;
                value = self.op(op, self.type_id(step), { value });
                if (self.type_id(step) == target) return value;
            }
            return self.op(OP_BITCAST, target, { value });
        case from_kind == INTEGER:
            return self.op(from_scalar.is_signed ? OP_CONVERT_S_TO_F : OP_CONVERT_U_TO_F, target, { value });
        case to_kind == INTEGER:
            return self.op(to_scalar.is_signed ? OP_CONVERT_F_TO_S : OP_CONVERT_F_TO_U, target, { value });
        default:
            return self.op(OP_F_CONVERT, target, { value });
    }
}

// --- Entry point inputs ---

<* The SPIR-V built-in of a value. A fragment input `@Position` is the fragment coordinate. *>
fn uint builtin_decoration(BuiltinValue value, Stage stage) {
    switch (value) {
        case GLOBAL_INVOCATION_ID: return BUILT_IN_GLOBAL_INVOCATION_ID;
        case LOCAL_INVOCATION_ID: return BUILT_IN_LOCAL_INVOCATION_ID;
        case LOCAL_INVOCATION_INDEX: return BUILT_IN_LOCAL_INVOCATION_INDEX;
        case WORK_GROUP_ID: return BUILT_IN_WORKGROUP_ID;
        case NUM_WORK_GROUPS: return BUILT_IN_NUM_WORKGROUPS;
        case POSITION: return stage == FRAGMENT ? BUILT_IN_FRAG_COORD : BUILT_IN_POSITION;
        case POINT_SIZE: return BUILT_IN_POINT_SIZE;
        case CLIP_DISTANCE: return BUILT_IN_CLIP_DISTANCE;
        case VERTEX_INDEX: return BUILT_IN_VERTEX_INDEX;
        case INSTANCE_INDEX: return BUILT_IN_INSTANCE_INDEX;
        case DRAW_INDEX: return BUILT_IN_DRAW_INDEX;
        case FRONT_FACING: return BUILT_IN_FRONT_FACING;
        case SAMPLE_INDEX: return BUILT_IN_SAMPLE_ID;
        case PRIMITIVE_ID: return BUILT_IN_PRIMITIVE_ID;
        case FRAG_DEPTH: return BUILT_IN_FRAG_DEPTH;
        case SAMPLE_MASK: return BUILT_IN_SAMPLE_MASK;
        case CULL_PRIMITIVE: return BUILT_IN_CULL_PRIMITIVE_EXT;
        case PRIMITIVE_POINT_INDICES: return BUILT_IN_PRIMITIVE_POINT_INDICES_EXT;
        case PRIMITIVE_LINE_INDICES: return BUILT_IN_PRIMITIVE_LINE_INDICES_EXT;
        case PRIMITIVE_TRIANGLE_INDICES: return BUILT_IN_PRIMITIVE_TRIANGLE_INDICES_EXT;
        case SUBGROUP_SIZE: return BUILT_IN_SUBGROUP_SIZE;
        case SUBGROUP_INVOCATION_ID: return BUILT_IN_SUBGROUP_LOCAL_INVOCATION_ID;
        case SUBGROUP_ID: return BUILT_IN_SUBGROUP_ID;
        case NUM_SUBGROUPS: return BUILT_IN_NUM_SUBGROUPS;
        case LAUNCH_ID: return BUILT_IN_LAUNCH_ID_KHR;
        case LAUNCH_SIZE: return BUILT_IN_LAUNCH_SIZE_KHR;
        case WORLD_RAY_ORIGIN: return BUILT_IN_WORLD_RAY_ORIGIN_KHR;
        case WORLD_RAY_DIRECTION: return BUILT_IN_WORLD_RAY_DIRECTION_KHR;
        case OBJECT_RAY_ORIGIN: return BUILT_IN_OBJECT_RAY_ORIGIN_KHR;
        case OBJECT_RAY_DIRECTION: return BUILT_IN_OBJECT_RAY_DIRECTION_KHR;
        case RAY_TMIN: return BUILT_IN_RAY_TMIN_KHR;
        case RAY_TMAX: return BUILT_IN_RAY_TMAX_KHR;
        case INSTANCE_CUSTOM_INDEX: return BUILT_IN_INSTANCE_CUSTOM_INDEX_KHR;
        case INSTANCE_ID: return BUILT_IN_INSTANCE_ID;
        case HIT_KIND: return BUILT_IN_HIT_KIND_KHR;
        case INCOMING_RAY_FLAGS: return BUILT_IN_INCOMING_RAY_FLAGS_KHR;
        case RAY_GEOMETRY_INDEX: return BUILT_IN_RAY_GEOMETRY_INDEX_KHR;
        case OBJECT_TO_WORLD: return BUILT_IN_OBJECT_TO_WORLD_KHR;
        case WORLD_TO_OBJECT: return BUILT_IN_WORLD_TO_OBJECT_KHR;
        case LAYER: return BUILT_IN_LAYER;
        case VIEWPORT_INDEX: return BUILT_IN_VIEWPORT_INDEX;
        case VIEW_INDEX: return BUILT_IN_VIEW_INDEX;
        case HELPER_INVOCATION: return BUILT_IN_HELPER_INVOCATION;
        case BASE_VERTEX: return BUILT_IN_BASE_VERTEX;
        case BASE_INSTANCE: return BUILT_IN_BASE_INSTANCE;
        case POINT_COORD: return BUILT_IN_POINT_COORD;
        case BARY_COORD: return BUILT_IN_BARY_COORD_KHR;
        case BARY_COORD_NO_PERSP: return BUILT_IN_BARY_COORD_NO_PERSP_KHR;
        case NONE: unreachable("not a built-in value");
    }
}

<* The capability that a built-in value needs, or 0. A mesh shader writes `@Layer` and `@ViewportIndex` with
   `MeshShadingEXT`; a vertex shader needs `ShaderLayer` or `ShaderViewportIndex`, and a fragment shader reads
   them with `Geometry` or `MultiViewport`, as `glslang` writes them. *>
fn uint builtin_capability(BuiltinValue value, Stage stage) {
    switch (value) {
        case CLIP_DISTANCE: return CAPABILITY_CLIP_DISTANCE;
        case DRAW_INDEX:
        case BASE_VERTEX:
        case BASE_INSTANCE:
            return CAPABILITY_DRAW_PARAMETERS;
        case LAYER:
            if (stage == VERTEX) return CAPABILITY_SHADER_LAYER;
            return stage == FRAGMENT ? CAPABILITY_GEOMETRY : 0;
        case VIEWPORT_INDEX:
            if (stage == VERTEX) return CAPABILITY_SHADER_VIEWPORT_INDEX;
            return stage == FRAGMENT ? CAPABILITY_MULTI_VIEWPORT : 0;
        case VIEW_INDEX: return CAPABILITY_MULTI_VIEW;
        case BARY_COORD:
        case BARY_COORD_NO_PERSP:
            return CAPABILITY_FRAGMENT_BARYCENTRIC_KHR;
        case SAMPLE_INDEX: return CAPABILITY_SAMPLE_RATE_SHADING;
        case PRIMITIVE_ID: return stage == FRAGMENT ? CAPABILITY_GEOMETRY : 0;
        case SUBGROUP_SIZE:
        case SUBGROUP_INVOCATION_ID:
        case SUBGROUP_ID:
        case NUM_SUBGROUPS:
            return CAPABILITY_GROUP_NON_UNIFORM;
        default: return 0;
    }
}

fn bool is_transform(BuiltinValue value) => value == OBJECT_TO_WORLD || value == WORLD_TO_OBJECT;

<* The SPIR-V type of the variable of an interface value. The object-to-world and world-to-object matrices are
   4 columns of 3 floats, and the shader sees them as a `Mat4f`. *>
fn uint Writer.io_type_id(&self, IoVar* io) => is_transform(io.builtin) ? self.matrix_4x3_id() : self.type_id(io.type);

<* Declare one Input or Output variable for each interface value of the entry point `f`. In a fragment
   shader, an integer input is `Flat`; the checker makes sure that a user input says so. *>
fn void Writer.declare_io(&self, ir::Function* f) {
    foreach (&io : f.io) {
        uint storage = io.output ? STORAGE_CLASS_OUTPUT : STORAGE_CLASS_INPUT;
        uint variable = self.new_id();
        uint pointer = self.pointer_id(storage, self.io_type_id(io));
        emit(&self.globals, OP_VARIABLE, { pointer, variable, storage });
        self.name(variable, io.name);
        self.interface_variables.push(variable);
        self.io_variables.push(variable);
        if (io.builtin != NONE) {
            uint builtin = builtin_decoration(io.builtin, f.stage);
            emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BUILT_IN, builtin });
            uint capability = builtin_capability(io.builtin, f.stage);
            if (capability != 0) self.add_capability(capability);
            if (capability == CAPABILITY_FRAGMENT_BARYCENTRIC_KHR) {
                self.add_extension("SPV_KHR_fragment_shader_barycentric");
            }
        } else {
            emit(&self.decorations, OP_DECORATE, { variable, DECORATION_LOCATION, io.location });
        }
        bool integer = self.types.kind(self.types.scalar_of(self.types.flat(io.type))) == INTEGER;
        uint interpolation = io.interpolation;
        if (f.stage == FRAGMENT && !io.output && integer) interpolation |= check::INTERPOLATION_FLAT;
        self.decorate_interpolation(variable, interpolation);
    }
}

<* The decorations of the INTERPOLATION_* bits `interpolation` on an interface variable. *>
fn void Writer.decorate_interpolation(&self, uint variable, uint interpolation) {
    if (interpolation & check::INTERPOLATION_FLAT) emit(&self.decorations, OP_DECORATE, { variable, DECORATION_FLAT });
    if (interpolation & check::INTERPOLATION_NO_PERSPECTIVE) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_NO_PERSPECTIVE });
    }
    if (interpolation & check::INTERPOLATION_CENTROID) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_CENTROID });
    }
    if (interpolation & check::INTERPOLATION_SAMPLE) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_SAMPLE });
        self.add_capability(CAPABILITY_SAMPLE_RATE_SHADING);
    }
    if (interpolation & check::INTERPOLATION_PER_PRIMITIVE) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_PER_PRIMITIVE_EXT });
        self.use_mesh_shading();
    }
}

<* The value of parameter `index` of the entry point, the INPUT `id`: the push block, or its interface inputs. A
   struct parameter with an input for each member is built from them. *>
fn uint Writer.input(&self, ValueId id, uint index) {
    ir::Param param = self.function.params[(sz)index];
    if (param.role == INTERFACE) {
        List{uint} parts;
        parts.tinit();
        foreach (i, &io : self.function.io) {
            if (io.output || io.param != index) continue;
            uint value = self.op(OP_LOAD, self.io_type_id(io), { self.io_variables[i] });
            if (is_transform(io.builtin)) value = self.affine_matrix(value);
            if (io.member < 0) return value;
            parts.push(value);
        }
        return self.build(id, param.type, parts.array_view());
    }
    if (self.push_variable == 0) self.declare_push_block(param.type, param.name);
    uint leaf = 0;
    return self.push_value(param.type, &leaf, id);
}

<* Store the result `value` of the entry point in its outputs. *>
fn void Writer.write_outputs(&self, ValueId value) {
    uint start = self.parts_start[(sz)value];
    foreach (i, &io : self.function.io) {
        if (!io.output) continue;
        uint part;
        if (io.member < 0) {
            part = self.value(value);
        } else if (start != 0) {
            part = self.parts[(sz)start - 1 + (sz)io.member];
        } else {
            part = self.op(OP_COMPOSITE_EXTRACT, self.type_id(io.type), { self.value(value), (uint)io.member });
        }
        emit(&self.code, OP_STORE, { self.io_variables[i], part });
    }
}

<* The composite `type` with the parts `parts`, for the value `id`. When the optimizer ran and the code only takes
   the value apart, the writer keeps the parts for EXTRACT and emits nothing: the result is 0. *>
fn uint Writer.build(&self, ValueId id, TypeId type, uint[] parts) {
    if (!self.program.optimized || self.whole_uses[(sz)id]) {
        return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(type), parts);
    }
    self.parts_start.set((sz)id, (uint)self.parts.len() + 1);
    foreach (part : parts) self.parts.push(part);
    return 0;
}

<* The number of parts of a struct, an array, or a vector, or 0 for another type. *>
fn usz Writer.part_count(&self, TypeId type) {
    TypeId flat = self.flat(type);
    TypeInfo* info = self.types.get(flat);
    switch (info.kind) {
        case STRUCT: return self.types.members_of(flat).len;
        case ARRAY:
        case VECTOR: return info.length;
        default: return 0;
    }
}

<* Mark each value of `f` that a use needs whole. A constant EXTRACT needs only one part, and so does the RETURN of
   the entry point when each output is one member of the result. *>
fn void Writer.find_uses(&self, ir::Function* f, bool entry) {
    self.whole_uses.clear();
    self.parts_start.clear();
    self.parts.clear();
    foreach (i : f.insts) {
        self.whole_uses.push(false);
        self.parts_start.push(0);
    }
    foreach (&inst : f.insts) {
        if (inst.op == NONE) continue;
        ir::ValueFields fields = ir::value_fields(inst.op);
        if (fields.a && inst.op != EXTRACT) self.whole_uses.set((sz)inst.a, true);
        if (fields.b) self.whole_uses.set((sz)inst.b, true);
        if (fields.c) self.whole_uses.set((sz)inst.c, true);
        if (fields.args) foreach (arg : f.args_of(inst)) self.whole_uses.set((sz)arg, true);
    }
    bool split_outputs = entry;
    foreach (&io : f.io) {
        if (io.output && io.member < 0) split_outputs = false;
    }
    foreach (&item : f.items) {
        switch (item.kind) {
            case IF:
            case SWITCH:
                self.whole_uses.set((sz)item.value, true);
            case LOOP:
                if (item.value != ir::NO_VALUE) self.whole_uses.set((sz)item.value, true);
                if (item.back != ir::NO_VALUE) self.whole_uses.set((sz)item.back, true);
            case RETURN:
                if (item.value != ir::NO_VALUE && !split_outputs) self.whole_uses.set((sz)item.value, true);
            default:
                break;
        }
    }
}

<* Collect the leaf members of a push struct, in order: a member that is a struct is replaced by its members
   (language, section 8.1). *>
fn void Writer.flatten_push(&self, TypeId type, uint offset) {
    TypeId flat = self.flat(type);
    if (self.types.kind(flat) != STRUCT) {
        self.push_members.push({ type, offset });
        return;
    }
    foreach (member : self.types.members_of(flat)) self.flatten_push(member.type, offset + member.offset);
}

fn void Writer.declare_push_block(&self, TypeId type, String name) {
    self.flatten_push(type, 0);
    self.note_storage(type, STORAGE_CLASS_PUSH_CONSTANT);
    List{uint} operands;
    operands.tinit();
    operands.push(0);
    foreach (member : self.push_members) operands.push(self.type_id(member.type, true));
    uint block = self.new_id();
    operands.set(0, block);
    emit(&self.globals, OP_TYPE_STRUCT, operands.array_view());
    emit(&self.decorations, OP_DECORATE, { block, DECORATION_BLOCK });
    foreach (index, member : self.push_members) {
        emit(&self.decorations, OP_MEMBER_DECORATE, { block, (uint)index, DECORATION_OFFSET, member.offset });
        self.decorate_matrix(block, (uint)index, member.type);
    }
    self.name(block, string::tformat("%s_push_block", self.types.name(type)));
    uint variable = self.new_id();
    uint pointer = self.pointer_id(STORAGE_CLASS_PUSH_CONSTANT, block);
    emit(&self.globals, OP_VARIABLE, { pointer, variable, STORAGE_CLASS_PUSH_CONSTANT });
    self.name(variable, name);
    self.interface_variables.push(variable);
    self.push_variable = variable;
}

<* The value of a push struct, made from the leaf members of the push block from `*leaf` on. `id` is the INPUT of
   the whole push struct, or NO_VALUE for a struct inside it. *>
fn uint Writer.push_value(&self, TypeId type, uint* leaf, ValueId id = ir::NO_VALUE) {
    TypeId flat = self.flat(type);
    if (self.types.kind(flat) == STRUCT) {
        List{uint} parts;
        parts.tinit();
        foreach (member : self.types.members_of(flat)) parts.push(self.push_value(member.type, leaf));
        if (id != ir::NO_VALUE) return self.build(id, flat, parts.array_view());
        return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(flat), parts.array_view());
    }
    uint index = (*leaf)++;
    uint layout = self.type_id(type, true);
    uint pointer = self.op(OP_ACCESS_CHAIN, self.pointer_id(STORAGE_CLASS_PUSH_CONSTANT, layout),
        { self.push_variable, self.uint_constant(index) });
    return self.without_layout(type, self.op(OP_LOAD, layout, { pointer }));
}

// --- The module ---

fn uint[] Writer.assemble(&self, uint entry) {
    ir::Function* f = self.program.functions.get_ref((sz)entry);
    List{uint} words;
    words.tinit();
    words.push(MAGIC);
    words.push(VERSION_1_6);
    words.push(0);
    words.push(self.next_id);
    words.push(0);
    foreach (capability : self.capabilities) emit(&words, OP_CAPABILITY, { capability });
    foreach (name : self.extensions) emit_with_string(section: &words, op: OP_EXTENSION, before: {}, text: name);
    if (self.glsl_std != 0) {
        emit_with_string(section: &words, op: OP_EXT_INST_IMPORT, before: { self.glsl_std }, text: "GLSL.std.450");
    }
    if (self.debug_set != 0) {
        emit_with_string(
            section: &words,
            op:      OP_EXT_INST_IMPORT,
            before:  { self.debug_set },
            text:    "NonSemantic.Shader.DebugInfo.100",
        );
    }
    bool addresses = array::contains(self.capabilities.array_view(), CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES);
    uint addressing = addresses ? ADDRESSING_MODEL_PHYSICAL_STORAGE_BUFFER64 : ADDRESSING_MODEL_LOGICAL;
    emit(&words, OP_MEMORY_MODEL, { addressing, MEMORY_MODEL_GLSL450 });
    uint id = self.function_ids[(sz)entry];
    uint model = EXECUTION_MODEL_GL_COMPUTE;
    if (f.stage == VERTEX) model = EXECUTION_MODEL_VERTEX;
    if (f.stage == FRAGMENT) model = EXECUTION_MODEL_FRAGMENT;
    if (f.stage == TASK) model = EXECUTION_MODEL_TASK_EXT;
    if (f.stage == MESH) model = EXECUTION_MODEL_MESH_EXT;
    if (check::is_ray_tracing(f.stage)) model = ray_tracing_model(f.stage);
    emit_with_string(
        section: &words,
        op:      OP_ENTRY_POINT,
        before:  { model, id },
        text:    f.name,
        after:   self.interface_variables.array_view(),
    );
    if (f.stage == COMPUTE || f.stage == TASK || f.stage == MESH) {
        uint[3] size = f.local_size;
        emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_LOCAL_SIZE, size[0], size[1], size[2] });
    }
    if (f.stage == MESH) {
        emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_OUTPUT_VERTICES, f.mesh_limits[0] });
        emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_OUTPUT_PRIMITIVES_EXT, f.mesh_limits[1] });
        uint[3] modes = {
            EXECUTION_MODE_OUTPUT_POINTS, EXECUTION_MODE_OUTPUT_LINES_EXT, EXECUTION_MODE_OUTPUT_TRIANGLES_EXT
        };
        emit(&words, OP_EXECUTION_MODE, { id, modes[f.mesh_index_count - 1] });
    }
    if (f.stage == FRAGMENT) {
        emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_ORIGIN_UPPER_LEFT });
        if (f.early_fragment_tests) emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_EARLY_FRAGMENT_TESTS });
        if (f.depth_less) emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_DEPTH_LESS });
        foreach (&io : f.io) {
            if (io.builtin == FRAG_DEPTH) emit(&words, OP_EXECUTION_MODE, { id, EXECUTION_MODE_DEPTH_REPLACING });
        }
    }
    foreach (word : self.debug) words.push(word);
    foreach (word : self.names) words.push(word);
    foreach (word : self.decorations) words.push(word);
    foreach (word : self.globals) words.push(word);
    foreach (word : self.code) words.push(word);
    return words.array_view();
}
