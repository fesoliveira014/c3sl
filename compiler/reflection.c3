module c3slc;
import std::collections::list, std::sort;
import c3sl;
import c3slc::check @public, c3slc::ir @public, c3slc::spirv;

const ulong FNV_OFFSET_BASIS = 0xcbf29ce484222325;
const ulong FNV_PRIME = 0x100000001b3;

// VkShaderStageFlagBits and VkDescriptorType, from vulkan_core.h of the Vulkan SDK 1.4.357.
const uint VK_SHADER_STAGE_VERTEX_BIT = 0x1;
const uint VK_SHADER_STAGE_FRAGMENT_BIT = 0x10;
const uint VK_SHADER_STAGE_COMPUTE_BIT = 0x20;
const uint VK_SHADER_STAGE_TASK_BIT_EXT = 0x40;
const uint VK_SHADER_STAGE_MESH_BIT_EXT = 0x80;
const uint VK_SHADER_STAGE_RAYGEN_BIT_KHR = 0x100;
const uint VK_SHADER_STAGE_ANY_HIT_BIT_KHR = 0x200;
const uint VK_SHADER_STAGE_CLOSEST_HIT_BIT_KHR = 0x400;
const uint VK_SHADER_STAGE_MISS_BIT_KHR = 0x800;
const uint VK_SHADER_STAGE_INTERSECTION_BIT_KHR = 0x1000;
const uint VK_SHADER_STAGE_CALLABLE_BIT_KHR = 0x2000;
const uint VK_DESCRIPTOR_TYPE_SAMPLER = 0;
const uint VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE = 2;
const uint VK_DESCRIPTOR_TYPE_STORAGE_IMAGE = 3;
const uint VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER = 4;
const uint VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER = 5;
const uint VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT = 10;
const uint VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER = 6;
const uint VK_DESCRIPTOR_TYPE_STORAGE_BUFFER = 7;
const uint VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC = 8;
const uint VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC = 9;
const uint VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR = 1000150000;

<* The reflection data of the entry point `entry` (architecture, section 8). `bindings` and `push_pointers` are in
   `allocator`.
   @param [&in] compilation : "A compilation after lower_modules."
   @param entry : "The index of an entry point in `compilation.program.functions`."
   @param allocator : "Allocator for the bindings and the push pointers." *>
fn c3sl::EntryReflection entry_reflection(Compilation* compilation, uint entry, Allocator allocator) {
    ir::Module* program = &compilation.program;
    ir::Function* function = program.functions.get_ref(entry);
    c3sl::EntryReflection reflection = {
        .stage               = stage_flag(function.stage),
        .subgroup_operations = entry_subgroup_groups(program, entry),
    };
    switch (function.stage) {
        case COMPUTE:
        case TASK:
        case MESH:
            reflection.local_size = function.local_size;
        default:
            break;
    }
    List{c3sl::ReflectedPointer} pointers;
    pointers.tinit();
    // The writer declares the block on INPUT. An unused parameter can survive without that instruction.
    foreach (&inst : function.insts) {
        if (inst.op != INPUT) continue;
        ir::Param* param = function.params.get_ref(inst.a);
        if (param.role != PUSH) continue;
        reflection.push_size = push_block_end(program.types, param.type, 0);
        add_push_pointers(
            pointers: &pointers,
            types:    program.types,
            type:     param.type,
            offset:   0,
        );
        break;
    }
    if (pointers.len() > 0) {
        reflection.push_pointers = alloc::alloc_array(allocator, c3sl::ReflectedPointer, pointers.len());
        reflection.push_pointers[..] = pointers.array_view()[..];
    }
    List{c3sl::ReflectedBinding} bindings;
    bindings.tinit();
    foreach (global : entry_globals(program, entry)) {
        ir::Global* info = program.globals.get_ref(global);
        switch (info.kind) {
            case WORKGROUP:
                reflection.workgroup_memory_size += program.types.get(info.type).size;
            case RESOURCE:
                bindings.push(reflected_binding(program.types, info));
            case UNIFORM_BUFFER:
            case STORAGE_BUFFER:
                TypeInfo* type = program.types.get(info.type);
                bindings.push({
                    .set             = info.set,
                    .binding         = info.binding,
                    .count           = type.is_buffer_array ? type.length : 1,
                    .descriptor_type = buffer_descriptor_type(info),
                });
            default:
                break;
        }
    }
    sort::quicksort(bindings.array_view(), &compare_bindings);
    if (bindings.len() > 0) {
        reflection.bindings = alloc::alloc_array(allocator, c3sl::ReflectedBinding, bindings.len());
        reflection.bindings[..] = bindings.array_view()[..];
    }
    BindingWriter writer = { .compilation = compilation, .types = program.types };
    writer.modules.tinit();
    writer.seen.tinit();
    writer.checked.tinit();
    reflection.needs_scalar_block_layout = writer.add_entry_point(entry);
    @pool() {
        spirv::write_entry_point(program, entry, features: &reflection.features);
    };
    reflection.layout_hash = writer.layout_hash();
    reflection.resources = entry_usages(&writer, entry, allocator);
    reflection.access_hash = access_hash(reflection.resources);
    reflection.features.uniform_buffer_standard_layout = needs_uniform_standard_layout(program, entry);
    return reflection;
}

<* True when a uniform buffer of the entry point `entry` has a type that passes the std430 rules but not the
   std140 rules, so the device must enable uniformBufferStandardLayout (language, section 9.1). A type that
   does not pass the std430 rules needs scalarBlockLayout instead, which covers uniform buffers too. *>
fn bool needs_uniform_standard_layout(ir::Module* program, uint entry) {
    List{GpuUse} uses;
    uses.tinit();
    entry_uses(program, entry, &uses);
    foreach (use : uses) {
        if (!use.uniform || program.types.std430_problem(use.type).message.len > 0) continue;
        if (program.types.std430_problem(use.type, uniform: true).message.len > 0) return true;
    }
    return false;
}

<* Append to `pointers` each `GpuPtr` and `GpuConstPtr` in a push parameter of type `type` at `offset`, in the
   order of the offset, with the C3 alignment of the type that it points to. A load or a store through the pointer
   uses that alignment, so the address must be a multiple of it. *>
fn void add_push_pointers(List{c3sl::ReflectedPointer}* pointers, TypeTable* types, TypeId type, uint offset) {
    TypeId flat = types.flat(type);
    TypeInfo* info = types.get(flat);
    if (info.is_gpu_ptr) {
        pointers.push({ .offset = offset, .alignment = types.get(types.args_of(flat)[0]).alignment });
        return;
    }
    switch (info.kind) {
        case STRUCT:
            foreach (member : types.members_of(flat)) {
                add_push_pointers(pointers, types, member.type, offset + member.offset);
            }
        case ARRAY:
            uint stride = types.get(info.element).size;
            for (uint i = 0; i < info.length; i++) {
                add_push_pointers(pointers, types, info.element, offset + i * stride);
            }
        default:
            break;
    }
}

<* The end of the push block of a push parameter of type `type` at `offset`: the end of its last leaf member.
   The SPIR-V writer replaces each struct member by its members (language, section 8.1), so the block has no
   tail padding, and it can be smaller than the C3 size of the push struct. *>
fn uint push_block_end(TypeTable* types, TypeId type, uint offset) {
    TypeId flat = types.flat(type);
    TypeInfo* info = types.get(flat);
    if (info.kind != STRUCT || info.is_gpu_ptr) return offset + info.size;
    uint end = offset;
    foreach (member : types.members_of(flat)) {
        uint member_end = push_block_end(types, member.type, offset + member.offset);
        if (member_end > end) end = member_end;
    }
    return end;
}

<* The VkShaderStageFlagBits value of a stage. *>
fn uint stage_flag(Stage stage) {
    switch (stage) {
        case VERTEX: return VK_SHADER_STAGE_VERTEX_BIT;
        case FRAGMENT: return VK_SHADER_STAGE_FRAGMENT_BIT;
        case COMPUTE: return VK_SHADER_STAGE_COMPUTE_BIT;
        case TASK: return VK_SHADER_STAGE_TASK_BIT_EXT;
        case MESH: return VK_SHADER_STAGE_MESH_BIT_EXT;
        case RAY_GENERATION: return VK_SHADER_STAGE_RAYGEN_BIT_KHR;
        case MISS: return VK_SHADER_STAGE_MISS_BIT_KHR;
        case CLOSEST_HIT: return VK_SHADER_STAGE_CLOSEST_HIT_BIT_KHR;
        case ANY_HIT: return VK_SHADER_STAGE_ANY_HIT_BIT_KHR;
        case INTERSECTION: return VK_SHADER_STAGE_INTERSECTION_BIT_KHR;
        case CALLABLE: return VK_SHADER_STAGE_CALLABLE_BIT_KHR;
        case NONE: unreachable("a function that is not an entry point has no stage");
    }
}

<* The module variables that the entry point `entry` and the functions that it calls use, in the temporary
   allocator. *>
fn uint[] entry_globals(ir::Module* program, uint entry) {
    List{uint} reached;
    reached.tinit();
    collect_functions(program, entry, &reached);
    List{uint} globals;
    globals.tinit();
    foreach (index : reached) {
        foreach (&inst : program.functions.get_ref(index).insts) {
            switch (inst.op) {
                case GLOBAL_LOAD:
                case GLOBAL_STORE:
                case GLOBAL_ATOMIC:
                case ARRAY_LENGTH:
                case RESOURCE:
                    if (!array::contains(globals.array_view(), inst.a)) globals.push(inst.a);
                case RESOURCE_METHOD:
                    bool atomic = ResourceMethod::from_ordinal(inst.a & 0xFF) == ATOMIC;
                    if (atomic && !array::contains(globals.array_view(), inst.b)) globals.push(inst.b);
                default:
                    break;
            }
        }
    }
    return globals.array_view();
}

<* The descriptor type of a buffer binding: a uniform or a storage buffer, dynamic with `@Dynamic`. The
   SPIR-V is the same for both forms (Vulkan specification, "Shader Resource and Descriptor Type
   Correspondence"). *>
fn uint buffer_descriptor_type(ir::Global* global) {
    if (global.kind == UNIFORM_BUFFER) {
        return global.dynamic ? VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC : VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
    }
    return global.dynamic ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC : VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
}

fn c3sl::ReflectedBinding reflected_binding(TypeTable* types, ir::Global* global) {
    c3sl::ReflectedBinding binding = { .set = global.set, .binding = global.binding, .count = 1 };
    TypeInfo* info = types.get(types.flat(global.type));
    if (info.kind == ARRAY) {
        binding.count = info.length;
        info = types.get(types.flat(info.element));
    }
    switch (info.resource) {
        case SAMPLER:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_SAMPLER;
        case IMAGE_2D:
        case IMAGE_3D:
        case IMAGE_2D_ARRAY:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
        case ACCELERATION_STRUCTURE:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR;
        case TEXTURE_2D:
        case TEXTURE_3D:
        case TEXTURE_CUBE:
        case TEXTURE_2D_MS:
        case TEXTURE_2D_ARRAY:
        case TEXTURE_CUBE_ARRAY:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
        case TEXTURE_BUFFER:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER;
        case IMAGE_BUFFER:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER;
        case INPUT_ATTACHMENT:
        case INPUT_ATTACHMENT_MS:
            binding.descriptor_type = VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT;
        case NONE:
            unreachable("the binding '%s' is not a resource", global.name);
    }
    return binding;
}

fn int compare_bindings(c3sl::ReflectedBinding* a, c3sl::ReflectedBinding* b) {
    if (a.set != b.set) return a.set < b.set ? -1 : 1;
    if (a.binding != b.binding) return a.binding < b.binding ? -1 : 1;
    if (a.descriptor_type != b.descriptor_type) return a.descriptor_type < b.descriptor_type ? -1 : 1;
    if (a.count != b.count) return a.count < b.count ? -1 : 1;
    return 0;
}

fn int compare_text(String* a, String* b) => (*a).compare_to(*b);

<* The layout hash of the structs in `checked`: the 64-bit FNV-1a hash of one text block for each struct, in
   the order of their full names. A block has the full name and the size, then one line for each member with
   its offset, its type, and its name (architecture, section 8). *>
fn ulong BindingWriter.layout_hash(&self) {
    List{String} blocks;
    blocks.tinit();
    foreach (checked : self.checked) {
        DString block;
        block.tinit();
        block.appendf("%s %d\n", self.host_name(checked), self.types.get(checked).size);
        foreach (member : self.types.members_of(checked)) {
            block.appendf("  %d %s %s\n", member.offset, self.host_name(member.type), member.name);
        }
        blocks.push(block.str_view());
    }
    sort::quicksort(blocks.array_view(), &compare_text);
    ulong hash = FNV_OFFSET_BASIS;
    foreach (block : blocks) {
        foreach (c : block) {
            hash ^= c;
            hash *= FNV_PRIME;
        }
    }
    return hash;
}
