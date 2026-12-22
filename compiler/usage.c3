module c3slc;
import std::collections::list, std::sort;
import c3sl, c3slc::check @public, c3slc::ir;

<* The resource usages of the entry point `entry`: one for each resource, member, and pointer that the access
   analysis found, with the modes of all their accesses (language, section 7). They are sorted, and their strings
   are in `allocator`. *>
fn c3sl::ResourceUsage[] entry_usages(BindingWriter* writer, uint entry, Allocator allocator) {
    ir::Module* program = &writer.compilation.program;
    List{c3sl::ResourceUsage} usages;
    usages.tinit();
    foreach (use : program.functions[(sz)entry].accesses) add_usage(&usages, usage_of(writer, use));
    sort::quicksort(usages.array_view(), &compare_usages);
    if (usages.len() == 0) return {};
    c3sl::ResourceUsage[] result = alloc::alloc_array(allocator, c3sl::ResourceUsage, usages.len());
    foreach (index, usage : usages) {
        usage.pointer_path = copy_text(usage.pointer_path, allocator);
        usage.struct_name = copy_text(usage.struct_name, allocator);
        usage.member_path = copy_text(usage.member_path, allocator);
        usage.format = copy_text(usage.format, allocator);
        result[index] = usage;
    }
    return result;
}

<* Free the strings and the array of `usages`, which entry_usages made in `allocator`. *>
fn void free_usages(c3sl::ResourceUsage[] usages, Allocator allocator) {
    foreach (usage : usages) {
        if (usage.pointer_path.len > 0) alloc::free(allocator, usage.pointer_path.ptr);
        if (usage.struct_name.len > 0) alloc::free(allocator, usage.struct_name.ptr);
        if (usage.member_path.len > 0) alloc::free(allocator, usage.member_path.ptr);
        if (usage.format.len > 0) alloc::free(allocator, usage.format.ptr);
    }
    if (usages.len > 0) alloc::free(allocator, usages.ptr);
}

<* The access hash of the sorted `usages`: the 64-bit FNV-1a hash of a text with one line for each usage, with
   every field but `offset` and `push_offset`, which belong to the layout hash. *>
fn ulong access_hash(c3sl::ResourceUsage[] usages) {
    ulong hash = FNV_OFFSET_BASIS;
    @pool() {
        foreach (usage : usages) {
            String line = string::tformat(
                "%s %d.%d %s|%s|%s %s %d.%d %x %s %s %s %s %s %x %d\n", usage.origin, usage.origin_set,
                usage.origin_binding, usage.pointer_path, usage.struct_name, usage.member_path, usage.kind, usage.set,
                usage.binding, (uint)usage.access, usage.dimension, usage.texel_kind, usage.multisampled,
                usage.format, usage.resolution, (char)usage.reach, usage.array_count);
            foreach (c : line) {
                hash ^= c;
                hash *= FNV_PRIME;
            }
        }
    };
    return hash;
}

fn String copy_text(String text, Allocator allocator) => text.len == 0 ? "" : text.copy(allocator);

<* Add `usage` to `usages`, or add its modes to the usage of the same place and the same resource. *>
fn void add_usage(List{c3sl::ResourceUsage}* usages, c3sl::ResourceUsage usage) {
    foreach (&other : *usages) {
        if (!same_usage(other, &usage)) continue;
        other.access = (c3sl::AccessFlags)((uint)other.access | (uint)usage.access);
        if (usage.resolution.ordinal > other.resolution.ordinal) other.resolution = usage.resolution;
        other.reach.conditional &= usage.reach.conditional;
        other.reach.bounded |= usage.reach.bounded;
        other.reach.indirect |= usage.reach.indirect;
        return;
    }
    usages.push(usage);
}

fn bool same_usage(c3sl::ResourceUsage* a, c3sl::ResourceUsage* b) {
    return a.origin == b.origin && a.origin_set == b.origin_set && a.origin_binding == b.origin_binding
        && a.pointer_path == b.pointer_path && a.struct_name == b.struct_name && a.member_path == b.member_path
        && a.kind == b.kind && a.set == b.set && a.binding == b.binding && a.format == b.format
        && a.dimension == b.dimension && a.texel_kind == b.texel_kind && a.multisampled == b.multisampled;
}

fn int compare_usages(c3sl::ResourceUsage* a, c3sl::ResourceUsage* b) {
    if (a.origin != b.origin) return a.origin.ordinal < b.origin.ordinal ? -1 : 1;
    if (a.origin_set != b.origin_set) return a.origin_set < b.origin_set ? -1 : 1;
    if (a.origin_binding != b.origin_binding) return a.origin_binding < b.origin_binding ? -1 : 1;

    int order = a.pointer_path.compare_to(b.pointer_path);
    if (order == 0) order = a.struct_name.compare_to(b.struct_name);
    if (order == 0) order = a.member_path.compare_to(b.member_path);
    if (order != 0) return order;

    if (a.kind != b.kind) return a.kind.ordinal < b.kind.ordinal ? -1 : 1;
    if (a.set != b.set) return a.set < b.set ? -1 : 1;
    if (a.binding != b.binding) return a.binding < b.binding ? -1 : 1;
    if (a.dimension != b.dimension) return a.dimension.ordinal < b.dimension.ordinal ? -1 : 1;
    if (a.texel_kind != b.texel_kind) return a.texel_kind.ordinal < b.texel_kind.ordinal ? -1 : 1;
    if (a.multisampled != b.multisampled) return a.multisampled ? 1 : -1;

    return a.format.compare_to(b.format);
}

<* The usage of one access, with its strings in the temporary allocator. *>
fn c3sl::ResourceUsage usage_of(BindingWriter* writer, ir::AccessUse use) {
    ir::Module* program = &writer.compilation.program;
    c3sl::ResourceUsage usage = { .access = use.access, .array_count = 1, .reach.conditional = use.conditional };
    switch (use.kind) {
        case RESOURCE:
            ir::Global* global = program.globals.get_ref((sz)use.global);
            describe_resource(program.types, global, &usage);
            if (use.origin == ir::NO_ORIGIN || !place_usage(writer, use.origin, &usage)) {
                descriptor_usage(program.types, global, &usage);
                if (use.origin == ir::CONSTANT_ORIGIN) {
                    if (use.combined) usage.resolution = CONSERVATIVE;
                } else if (use.origin != ir::NO_ORIGIN) {
                    usage.resolution = UNRESOLVED;
                }
            } else if (use.combined && usage.resolution == EXACT) {
                usage.resolution = CONSERVATIVE;
            }
        case MEMORY:
            usage.kind = BUFFER;
            if (use.origin != ir::UNKNOWN_ORIGIN && place_usage(writer, program.access.get(use.origin).base, &usage)) {
                break;
            }
            usage.origin = GPU_POINTER;
            usage.struct_name = type_text(writer, use.type);
            usage.resolution = UNRESOLVED;
        case BUFFER:
            ir::Global* global = program.globals.get_ref((sz)use.global);
            usage.kind = BUFFER;
            descriptor_usage(program.types, global, &usage);
            usage.set = global.set;
            usage.binding = global.binding;
    }
    if (usage.origin == GPU_POINTER) {
        usage.reach.indirect = usage.pointer_path.contains("[]") || usage.pointer_path.contains("...");
    }
    return usage;
}

<* The full name of `type` as a host name, as text only: the binding gets no import for it. *>
fn String type_text(BindingWriter* writer, TypeId type) {
    sz imports = writer.modules.len();
    String name = writer.host_name(type);
    while (writer.modules.len() > imports) writer.modules.pop()!!;
    return name;
}

<* Fill the fields of a usage of the binding `global` itself. *>
fn void descriptor_usage(TypeTable* types, ir::Global* global, c3sl::ResourceUsage* usage) {
    usage.origin = DESCRIPTOR;
    usage.origin_set = global.set;
    usage.origin_binding = global.binding;
    TypeInfo* info = types.get(types.flat(global.type));
    bool array = info.kind == ARRAY && (global.kind == RESOURCE || info.is_buffer_array);
    usage.array_count = array ? info.length : 1;
}

<* Fill the fields that the resource variable `global` gives a usage: its kind, its binding, and its image. *>
fn void describe_resource(TypeTable* types, ir::Global* global, c3sl::ResourceUsage* usage) {
    usage.set = global.set;
    usage.binding = global.binding;
    TypeInfo* info = types.get(types.flat(global.type));
    if (info.kind == ARRAY) info = types.get(types.flat(info.element));

    switch (info.resource) {
        case SAMPLER:
            usage.kind = SAMPLER;
        case ACCELERATION_STRUCTURE:
            usage.kind = ACCELERATION_STRUCTURE;
        case TEXTURE_2D:
        case TEXTURE_2D_MS:
            usage.kind = TEXTURE;
            usage.dimension = IMAGE_2D;
        case TEXTURE_3D:
            usage.kind = TEXTURE;
            usage.dimension = IMAGE_3D;
        case TEXTURE_CUBE:
            usage.kind = TEXTURE;
            usage.dimension = IMAGE_CUBE;
        case TEXTURE_2D_ARRAY:
            usage.kind = TEXTURE;
            usage.dimension = IMAGE_2D_ARRAY;
        case TEXTURE_CUBE_ARRAY:
            usage.kind = TEXTURE;
            usage.dimension = IMAGE_CUBE_ARRAY;
        case IMAGE_2D:
            usage.kind = STORAGE_IMAGE;
            usage.dimension = IMAGE_2D;
        case IMAGE_3D:
            usage.kind = STORAGE_IMAGE;
            usage.dimension = IMAGE_3D;
        case IMAGE_2D_ARRAY:
            usage.kind = STORAGE_IMAGE;
            usage.dimension = IMAGE_2D_ARRAY;
        case TEXTURE_BUFFER:
            usage.kind = UNIFORM_TEXEL_BUFFER;
            usage.dimension = TEXEL_BUFFER;
        case IMAGE_BUFFER:
            usage.kind = STORAGE_TEXEL_BUFFER;
            usage.dimension = TEXEL_BUFFER;
        case INPUT_ATTACHMENT:
        case INPUT_ATTACHMENT_MS:
            usage.kind = INPUT_ATTACHMENT;
            usage.dimension = SUBPASS;
        case NONE:
            unreachable("the binding '%s' is not a resource", global.name);
    }

    if (usage.dimension != NONE) {
        TypeId scalar = types.flat(info.element);
        if (types.is_float(scalar)) {
            usage.texel_kind = FLOAT;
        } else {
            usage.texel_kind = types.is_signed(scalar) ? c3sl::TexelKind.SINT : c3sl::TexelKind.UINT;
        }
    }

    usage.multisampled = info.resource == TEXTURE_2D_MS || info.resource == INPUT_ATTACHMENT_MS;

    foreach (entry : check::IMAGE_FORMATS) {
        if (info.format != check::NO_FORMAT && entry.value == info.format) usage.format = entry.name;
    }
}

<* Fill the fields that name the member of the origin `origin`: a member of the push block, of a buffer binding,
   or of a struct in GPU memory. False for another origin, which the compiler cannot place. *>
fn bool place_usage(BindingWriter* writer, uint origin, c3sl::ResourceUsage* usage) {
    ir::Module* program = &writer.compilation.program;
    ir::Origin value = program.access.get(origin);
    uint[] steps = program.access.words_of(value.steps);
    switch (value.kind) {
        case PUSH:
            TypeId type = program.functions[(sz)value.function].params[(sz)value.root].type;
            usage.origin = PUSH_CONSTANT;
            place_member(writer, type, steps, usage);
            usage.push_offset = usage.offset;
        case BUFFER:
            ir::Global* global = program.globals.get_ref((sz)value.root);
            usage.origin = DESCRIPTOR;
            usage.origin_set = global.set;
            usage.origin_binding = global.binding;
            place_member(writer, global.type, steps, usage);
        case MEMORY:
            ir::Origin address = program.access.get(value.base);
            TypeId pointee = ir::pointee_type(program, address.base);
            usage.origin = GPU_POINTER;
            usage.pointer_path = pointer_path(writer, address, &usage.push_offset);
            if (pointee == check::POISON_TYPE) {
                usage.struct_name = type_text(writer, value.type);
                usage.resolution = CONSERVATIVE;
                break;
            }
            List{uint} members;
            members.tinit();
            if (!ir::memory_steps(program, value, &members)) usage.resolution = CONSERVATIVE;
            place_member(writer, pointee, members.array_view(), usage);
        default:
            return false;
    }
    return true;
}

<* Fill `struct_name`, `member_path`, `offset`, and `array_count` for the member at `steps` in `type`. *>
fn void place_member(BindingWriter* writer, TypeId type, uint[] steps, c3sl::ResourceUsage* usage) {
    TypeTable* types = writer.types;
    usage.struct_name = type_text(writer, type);
    DString path;
    path.tinit();
    ir::write_steps(&writer.compilation.program, type, steps, &path);
    usage.member_path = path.len() > 0 && path[0] == '.' ? path.str_view()[1..] : path.str_view();
    uint offset = 0;
    foreach (step : steps) {
        if (type == check::POISON_TYPE) break;
        TypeId flat = types.flat(type);
        TypeInfo* info = types.get(flat);
        if (info.kind == STRUCT && !info.is_gpu_ptr && step < (uint)info.members.len) {
            offset += types.members_of(flat)[step].offset;
        } else if ((info.kind == ARRAY || info.kind == VECTOR) && step == ir::DYNAMIC_STEP) {
            usage.array_count = info.length;
            usage.reach.bounded = info.length > 0;
        } else if (info.kind == ARRAY || info.kind == VECTOR) {
            offset += step * types.get(info.element).size;
        }
        type = ir::step_type(types, type, step);
    }
    usage.offset = offset;
}

<* The chain of pointer members that reaches the address `address`, as `scene->instances[]`, in the temporary
   allocator. `push_offset` gets the offset of the first pointer when the chain starts in the push block. *>
fn String pointer_path(BindingWriter* writer, ir::Origin address, uint* push_offset) {
    ir::Module* program = &writer.compilation.program;
    DString text;
    text.tinit();
    ir::Origin pointer = program.access.get(address.base);
    uint[] steps = program.access.words_of(pointer.steps);
    switch (pointer.kind) {
        case PUSH:
            c3sl::ResourceUsage member;
            place_member(writer, program.functions[(sz)pointer.function].params[(sz)pointer.root].type, steps, &member);
            text.append(member.member_path);
            *push_offset = member.offset;
        case BUFFER:
            ir::Global* global = program.globals.get_ref((sz)pointer.root);
            text.append(global.name);
            ir::write_steps(program, global.type, steps, &text);
        case MEMORY:
            ir::Origin outer = program.access.get(pointer.base);
            text.append(pointer_path(writer, outer, push_offset));
            text.append("->");
            TypeId pointee = ir::pointee_type(program, outer.base);
            List{uint} members;
            members.tinit();
            (void)ir::memory_steps(program, pointer, &members);
            DString member;
            member.tinit();
            ir::write_steps(program, pointee, members.array_view(), &member);
            text.append(member.len() > 0 && member[0] == '.' ? member.str_view()[1..] : member.str_view());
        default:
            text.append("?");
    }
    if (address.indexed) text.append("[]");
    if (address.repeated) text.append("...");
    return text.str_view();
}
