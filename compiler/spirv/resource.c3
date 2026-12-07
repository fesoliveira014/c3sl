module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

struct SampledImageType {
    uint image;
    uint id;
}

<* The SPIR-V type of a resource type: `OpTypeSampler`, `OpTypeAccelerationStructureKHR`, or an `OpTypeImage`
   with the format of `@Format`, or `Unknown`. A texture is sampled (1) and an image is a storage image (2). A
   layered type is `Arrayed`; a cube texture with layers needs `SampledCubeArray`. `depth` gives the form that depth comparison
   needs, as glslang writes it. *>
fn uint Writer.resource_type(&self, TypeId type, bool depth) {
    TypeInfo info = *self.types.get(type);
    uint id = self.new_id();
    if (info.resource == SAMPLER) {
        emit(&self.globals, OP_TYPE_SAMPLER, { id });
        return id;
    }
    if (info.resource == ACCELERATION_STRUCTURE) {
        emit(&self.globals, OP_TYPE_ACCELERATION_STRUCTURE_KHR, { id });
        return id;
    }
    uint multisampled = info.resource == TEXTURE_2D_MS || info.resource == INPUT_ATTACHMENT_MS ? 1 : 0;
    uint sampled = info.resource.is_image() || info.resource.is_input_attachment() ? 2 : 1;
    if (info.resource.is_input_attachment()) self.add_capability(CAPABILITY_INPUT_ATTACHMENT);
    uint arrayed = info.resource.is_layered() ? 1 : 0;
    if (info.resource == TEXTURE_CUBE_ARRAY) self.add_capability(CAPABILITY_SAMPLED_CUBE_ARRAY);
    if (info.resource == TEXTURE_BUFFER) self.add_capability(CAPABILITY_SAMPLED_BUFFER);
    if (info.resource == IMAGE_BUFFER) self.add_capability(CAPABILITY_IMAGE_BUFFER);
    if (check::is_extended_format(info.format)) self.add_capability(CAPABILITY_STORAGE_IMAGE_EXTENDED_FORMATS);
    uint texel = self.type_id(info.element);
    emit(&self.globals, OP_TYPE_IMAGE, {
        id, texel, image_dim(info.resource), depth ? 1 : 0, arrayed, multisampled, sampled, info.format });
    return id;
}

<* The depth form of a texture type, made one time. `SampledImageType.image` holds the TypeId here. *>
fn uint Writer.depth_image_type(&self, TypeId texture) {
    foreach (entry : self.depth_types) {
        if (entry.image == (uint)texture) return entry.id;
    }
    uint id = self.resource_type(texture, true);
    self.depth_types.push({ (uint)texture, id });
    return id;
}

fn uint Writer.sampled_image_type(&self, uint image) {
    foreach (entry : self.sampled_types) {
        if (entry.image == image) return entry.id;
    }
    uint id = self.new_id();
    emit(&self.globals, OP_TYPE_SAMPLED_IMAGE, { id, image });
    self.sampled_types.push({ image, id });
    return id;
}

<* A `UniformConstant` variable at its descriptor set and binding. A storage image is `NonWritable` when the
   entry point does not change it, as a storage buffer is. *>
fn uint Writer.resource_variable(&self, uint index) {
    ir::Global global = self.program.globals[(sz)index];
    uint pointer = self.pointer_id(STORAGE_CLASS_UNIFORM_CONSTANT, self.type_id(global.type));
    uint variable = self.new_id();
    emit(&self.globals, OP_VARIABLE, { pointer, variable, STORAGE_CLASS_UNIFORM_CONSTANT });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_DESCRIPTOR_SET, global.set });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BINDING, global.binding });
    if (self.types.get(self.types.resource_of(global.type)).resource.is_input_attachment()) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_INPUT_ATTACHMENT_INDEX, global.attachment_index });
    }
    if (self.is_storage_image(global.type)) self.decorate_writes(index, variable);
    self.name(variable, global.name);
    self.interface_variables.push(variable);
    self.global_variables.set((sz)index, variable);
    if (self.atomic_image_variables[(sz)index] != 0) self.alias_images(index);
    return variable;
}

fn bool Writer.is_storage_image(&self, TypeId type) {
    TypeId resource = self.types.resource_of(type);
    if (resource == check::POISON_TYPE) return false;
    return self.types.get(resource).resource.is_image();
}

<* The `Dim` operand of `OpTypeImage` for a texture or an image kind. *>
fn uint image_dim(ResourceKind kind) {
    switch (kind) {
        case TEXTURE_3D:
        case IMAGE_3D:
            return DIM_3D;
        case TEXTURE_CUBE:
        case TEXTURE_CUBE_ARRAY:
            return DIM_CUBE;
        case TEXTURE_BUFFER:
        case IMAGE_BUFFER:
            return DIM_BUFFER;
        case INPUT_ATTACHMENT:
        case INPUT_ATTACHMENT_MS:
            return DIM_SUBPASS_DATA;
        default:
            return DIM_2D;
    }
}

<* The image type of the atomic methods of the image type `image`: the type with the format `R32ui`, `R32i`,
   or `R32f` of its texel, which `OpImageTexelPointer` needs (language, section 17.2). *>
fn uint Writer.atomic_image_type(&self, TypeId image) {
    if (self.types.get(image).format != check::NO_FORMAT) return self.type_id(image);
    foreach (entry : self.atomic_image_types) {
        if (entry.image == (uint)image) return entry.id;
    }
    TypeInfo info = *self.types.get(image);
    TypeId texel = self.flat(info.element);
    uint format = texel == check::FLOAT_TYPE ? IMAGE_FORMAT_R32F
        : texel == check::INT_TYPE ? IMAGE_FORMAT_R32I : IMAGE_FORMAT_R32UI;
    uint arrayed = info.resource.is_layered() ? 1 : 0;
    uint texel_type = self.type_id(texel);
    uint id = self.new_id();
    emit(&self.globals, OP_TYPE_IMAGE, { id, texel_type, image_dim(info.resource), 0, arrayed, 0, 2, format });
    self.atomic_image_types.push({ (uint)image, id });
    return id;
}

<* The second variable of the image module variable `index`, with the set and the binding of the first one and
   the image type with a format. *>
fn uint Writer.atomic_image_variable(&self, uint index) {
    if (self.atomic_image_variables[(sz)index] != 0) return self.atomic_image_variables[(sz)index];
    ir::Global global = self.program.globals[(sz)index];
    if (self.types.get(self.types.resource_of(global.type)).format != check::NO_FORMAT) {
        return self.global_variable(index);
    }
    TypeInfo info = *self.types.get(global.type);
    uint type;
    if (info.kind == ARRAY) {
        uint element = self.atomic_image_type(info.element);
        type = self.new_id();
        if (info.length == 0) {
            emit(&self.globals, OP_TYPE_RUNTIME_ARRAY, { type, element });
            self.add_capability(CAPABILITY_RUNTIME_DESCRIPTOR_ARRAY);
        } else {
            emit(&self.globals, OP_TYPE_ARRAY, { type, element, self.uint_constant(info.length) });
        }
    } else {
        type = self.atomic_image_type(global.type);
    }
    uint variable = self.new_id();
    uint pointer = self.pointer_id(STORAGE_CLASS_UNIFORM_CONSTANT, type);
    emit(&self.globals, OP_VARIABLE, { pointer, variable, STORAGE_CLASS_UNIFORM_CONSTANT });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_DESCRIPTOR_SET, global.set });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BINDING, global.binding });
    self.decorate_writes(index, variable);
    self.name(variable, string::tformat("%s_atomic", global.name));
    self.interface_variables.push(variable);
    self.atomic_image_variables.set((sz)index, variable);
    if (self.global_variables[(sz)index] != 0) self.alias_images(index);
    return variable;
}

<* Decorate both variables of the image module variable `index` `Aliased`, as the Vulkan specification asks
   for two variables with one set and binding (chapter "Shader Interfaces"). *>
fn void Writer.alias_images(&self, uint index) {
    emit(&self.decorations, OP_DECORATE, { self.global_variables[(sz)index], DECORATION_ALIASED });
    emit(&self.decorations, OP_DECORATE, { self.atomic_image_variables[(sz)index], DECORATION_ALIASED });
}

<* An atomic method of an image: `OpImageTexelPointer` on the second variable of the image, then the atomic
   instruction on that texel (language, section 17.2). `inst` holds the variable in `b` and the index in `c`,
   as the lowering writes them; `args` holds NO_VALUE, the coordinate, and the values. *>
fn uint Writer.image_atomic(&self, Inst* inst, uint[] args) {
    AtomicKind kind = AtomicKind::from_ordinal((inst.a >> 8) & 0xFF);
    bool non_uniform = (inst.a & ir::IMAGE_ATOMIC_NON_UNIFORM) != 0;
    bool uniform_index = (inst.a & ir::IMAGE_ATOMIC_UNIFORM_INDEX) != 0;
    ir::Global global = self.program.globals[(sz)inst.b];
    TypeId image = self.types.resource_of(global.type);
    TypeId texel = self.flat(self.types.get(image).element);
    uint image_pointer = self.atomic_image_variable(inst.b);
    if (inst.c != (uint)ir::NO_VALUE) {
        uint pointer_type = self.pointer_id(STORAGE_CLASS_UNIFORM_CONSTANT, self.atomic_image_type(image));
        image_pointer = self.op(OP_ACCESS_CHAIN, pointer_type, { image_pointer, self.value((ValueId)inst.c) });
    }
    uint texel_pointer_type = self.pointer_id(STORAGE_CLASS_IMAGE, self.type_id(texel));
    uint[3] operands = { image_pointer, self.value((ValueId)args[1]), self.uint_constant(0) };
    uint texel_pointer = self.op(OP_IMAGE_TEXEL_POINTER, texel_pointer_type, operands[..]);
    if (non_uniform) {
        self.non_uniform(image_pointer);
        self.non_uniform(texel_pointer);
    }
    if (non_uniform || uniform_index) self.index_resources(self.types.get(image).resource, uniform_index);
    return self.atomic(
        kind:    kind,
        memory:  IMAGE,
        pointer: texel_pointer,
        type:    texel,
        values:  args[2..],
    );
}

fn void Writer.non_uniform(&self, uint id) {
    emit(&self.decorations, OP_DECORATE, { id, DECORATION_NON_UNIFORM });
}

fn bool Writer.is_non_uniform(&self, uint value) {
    Inst* inst = self.function.inst((ValueId)value);
    return inst.op == RESOURCE && inst.c == 1;
}

<* Load a resource. An element of an array of resources is loaded through `OpAccessChain`. When its index
   is not a constant (`c` is 1), the pointer and the loaded value are `NonUniform`, as the Vulkan
   specification requires for a resource that is not dynamically uniform. An index marked with `c3sl::uniform`
   (`c` is 2) needs only the dynamic indexing capability. *>
fn uint Writer.resource_value(&self, Inst* inst) {
    uint type = self.type_id(inst.type);
    uint variable = self.global_variable(inst.a);
    if (inst.b == (uint)ir::NO_VALUE) return self.op(OP_LOAD, type, { variable });
    uint pointer_type = self.pointer_id(STORAGE_CLASS_UNIFORM_CONSTANT, type);
    uint pointer = self.op(OP_ACCESS_CHAIN, pointer_type, { variable, self.value((ValueId)inst.b) });
    uint value = self.op(OP_LOAD, type, { pointer });
    if (inst.c == 1) {
        self.non_uniform(pointer);
        self.non_uniform(value);
    }
    if (inst.c != 0) self.index_resources(self.types.get(inst.type).resource, inst.c == 2);
    return value;
}

<* Add the capabilities of an index into an array of resources of `kind` that is not a constant. A uniform
   index needs only the dynamic indexing capability. An acceleration structure has no such capability. *>
fn void Writer.index_resources(&self, ResourceKind kind, bool uniform_index) {
    switch (kind) {
        case ACCELERATION_STRUCTURE:
            if (!uniform_index) self.add_capability(CAPABILITY_SHADER_NON_UNIFORM);
        case INPUT_ATTACHMENT:
        case INPUT_ATTACHMENT_MS:
            self.index_descriptors(
                dynamic:       CAPABILITY_INPUT_ATTACHMENT_ARRAY_DYNAMIC_INDEXING,
                non_uniform:   CAPABILITY_INPUT_ATTACHMENT_ARRAY_NON_UNIFORM_INDEXING,
                uniform_index: uniform_index,
            );
        case TEXTURE_BUFFER:
            self.index_descriptors(
                dynamic:       CAPABILITY_UNIFORM_TEXEL_BUFFER_ARRAY_DYNAMIC_INDEXING,
                non_uniform:   CAPABILITY_UNIFORM_TEXEL_BUFFER_ARRAY_NON_UNIFORM_INDEXING,
                uniform_index: uniform_index,
            );
        case IMAGE_BUFFER:
            self.index_descriptors(
                dynamic:       CAPABILITY_STORAGE_TEXEL_BUFFER_ARRAY_DYNAMIC_INDEXING,
                non_uniform:   CAPABILITY_STORAGE_TEXEL_BUFFER_ARRAY_NON_UNIFORM_INDEXING,
                uniform_index: uniform_index,
            );
        case IMAGE_2D:
        case IMAGE_3D:
        case IMAGE_2D_ARRAY:
            self.index_descriptors(
                dynamic:       CAPABILITY_STORAGE_IMAGE_ARRAY_DYNAMIC_INDEXING,
                non_uniform:   CAPABILITY_STORAGE_IMAGE_ARRAY_NON_UNIFORM_INDEXING,
                uniform_index: uniform_index,
            );
        default:
            self.index_descriptors(
                dynamic:       CAPABILITY_SAMPLED_IMAGE_ARRAY_DYNAMIC_INDEXING,
                non_uniform:   CAPABILITY_SAMPLED_IMAGE_ARRAY_NON_UNIFORM_INDEXING,
                uniform_index: uniform_index,
            );
    }
}

<* A sampled image from a texture and a sampler. It is `NonUniform` when either of them is. *>
fn uint Writer.sampled_image(&self, uint[] args, bool depth) {
    TypeId texture = self.function.type_of((ValueId)args[0]);
    uint image = depth ? self.depth_image_type(texture) : self.type_id(texture);
    uint sampled_type = self.sampled_image_type(image);
    uint id = self.op(OP_SAMPLED_IMAGE, sampled_type, { self.value((ValueId)args[0]), self.value((ValueId)args[1]) });
    if (self.is_non_uniform(args[0]) || self.is_non_uniform(args[1])) self.non_uniform(id);
    return id;
}

<* A built-in method of a resource (language, section 9). `args` holds the resource, then the arguments. *>
fn uint Writer.resource_method(&self, Inst* inst, uint[] args) {
    ResourceMethod method = ResourceMethod::from_ordinal(inst.a & 0xFF);
    if (method == ATOMIC) return self.image_atomic(inst, args);
    uint result = self.type_id(inst.type);
    uint resource = self.value((ValueId)args[0]);
    ResourceKind kind = self.types.get(self.function.type_of((ValueId)args[0])).resource;
    switch (method) {
        case SAMPLE:
            uint sampled = self.sampled_image(args, false);
            return self.op(OP_IMAGE_SAMPLE_IMPLICIT_LOD, result, { sampled, self.value((ValueId)args[2]) });
        case SAMPLE_LOD:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), IMAGE_OPERANDS_LOD, self.value((ValueId)args[3]) };
            return self.op(OP_IMAGE_SAMPLE_EXPLICIT_LOD, result, operands);
        case SAMPLE_COMPARE:
            uint sampled = self.sampled_image(args, true);
            uint[] operands = { sampled, self.value((ValueId)args[2]), self.value((ValueId)args[3]) };
            return self.op(OP_IMAGE_SAMPLE_DREF_IMPLICIT_LOD, result, operands);
        case SAMPLE_COMPARE_LOD:
            uint sampled = self.sampled_image(args, true);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), self.value((ValueId)args[3]), IMAGE_OPERANDS_LOD,
                self.value((ValueId)args[4]),
            };
            return self.op(OP_IMAGE_SAMPLE_DREF_EXPLICIT_LOD, result, operands);
        case FETCH:
            uint coord = self.value((ValueId)args[1]);
            if (kind == TEXTURE_BUFFER) return self.op(OP_IMAGE_FETCH, result, { resource, coord });
            uint operand = kind == TEXTURE_2D_MS ? IMAGE_OPERANDS_SAMPLE : IMAGE_OPERANDS_LOD;
            uint[] operands = { resource, coord, operand, self.value((ValueId)args[2]) };
            return self.op(OP_IMAGE_FETCH, result, operands);
        case SIZE:
            self.add_capability(CAPABILITY_IMAGE_QUERY);
            if (args.len == 1) return self.op(OP_IMAGE_QUERY_SIZE, result, { resource });
            return self.op(OP_IMAGE_QUERY_SIZE_LOD, result, { resource, self.value((ValueId)args[1]) });
        case LOAD:
            if (kind.is_input_attachment()) return self.attachment_load(result, resource, args);
            bool unknown = self.types.get(self.function.type_of((ValueId)args[0])).format == check::NO_FORMAT;
            if (unknown) self.add_capability(CAPABILITY_STORAGE_IMAGE_READ_WITHOUT_FORMAT);
            return self.op(OP_IMAGE_READ, result, { resource, self.value((ValueId)args[1]) });
        case STORE:
            bool unknown = self.types.get(self.function.type_of((ValueId)args[0])).format == check::NO_FORMAT;
            if (unknown) self.add_capability(CAPABILITY_STORAGE_IMAGE_WRITE_WITHOUT_FORMAT);
            emit(&self.code, OP_IMAGE_WRITE, { resource, self.value((ValueId)args[1]), self.value((ValueId)args[2]) });
            return 0;
        case GATHER:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = { sampled, self.value((ValueId)args[2]), self.value((ValueId)args[3]) };
            return self.op(OP_IMAGE_GATHER, result, operands);
        case GATHER_OFFSET:
            uint sampled = self.sampled_image(args, false);
            self.add_capability(CAPABILITY_IMAGE_GATHER_EXTENDED);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), self.value((ValueId)args[3]), self.offset_operand(args[4]),
                self.value((ValueId)args[4]),
            };
            return self.op(OP_IMAGE_GATHER, result, operands);
        case GATHER_COMPARE:
            uint sampled = self.sampled_image(args, true);
            return self.op(
                OP_IMAGE_DREF_GATHER, result, { sampled, self.value((ValueId)args[2]), self.value((ValueId)args[3]) });
        case SAMPLE_GRAD:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), IMAGE_OPERANDS_GRAD, self.value((ValueId)args[3]),
                self.value((ValueId)args[4]),
            };
            return self.op(OP_IMAGE_SAMPLE_EXPLICIT_LOD, result, operands);
        case SAMPLE_BIAS:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), IMAGE_OPERANDS_BIAS, self.value((ValueId)args[3]) };
            return self.op(OP_IMAGE_SAMPLE_IMPLICIT_LOD, result, operands);
        case SAMPLE_OFFSET:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), IMAGE_OPERANDS_CONST_OFFSET, self.value((ValueId)args[3]) };
            return self.op(OP_IMAGE_SAMPLE_IMPLICIT_LOD, result, operands);
        case SAMPLE_LOD_OFFSET:
            uint sampled = self.sampled_image(args, false);
            uint[] operands = {
                sampled, self.value((ValueId)args[2]), IMAGE_OPERANDS_LOD | IMAGE_OPERANDS_CONST_OFFSET,
                self.value((ValueId)args[3]), self.value((ValueId)args[4]),
            };
            return self.op(OP_IMAGE_SAMPLE_EXPLICIT_LOD, result, operands);
        case LEVELS:
            self.add_capability(CAPABILITY_IMAGE_QUERY);
            return self.op(OP_IMAGE_QUERY_LEVELS, result, { resource });
        case SAMPLES:
            self.add_capability(CAPABILITY_IMAGE_QUERY);
            return self.op(OP_IMAGE_QUERY_SAMPLES, result, { resource });
        case QUERY_LOD:
            self.add_capability(CAPABILITY_IMAGE_QUERY);
            uint sampled = self.sampled_image(args, false);
            return self.op(OP_IMAGE_QUERY_LOD, result, { sampled, self.value((ValueId)args[2]) });
        case ATOMIC:
            unreachable("image_atomic writes the atomic methods");
    }
}

<* The image operand of the offset `value` of `gather_offset`: `ConstOffset` for a constant, and `Offset`
   for another value. *>
fn uint Writer.offset_operand(&self, uint value) {
    Op op = self.function.inst((ValueId)value).op;
    return op == CONSTANT || op == ZERO ? IMAGE_OPERANDS_CONST_OFFSET : IMAGE_OPERANDS_OFFSET;
}

<* `load` of an input attachment: `OpImageRead` at the coordinate (0, 0), which SPIR-V reads relative to the
   position of the fragment, with the `Sample` operand on an `InputAttachmentMs`. *>
fn uint Writer.attachment_load(&self, uint result, uint resource, uint[] args) {
    uint coord = self.null_id(self.types.vector(check::INT_TYPE, 2));
    if (args.len == 1) return self.op(OP_IMAGE_READ, result, { resource, coord });
    return self.op(OP_IMAGE_READ, result, { resource, coord, IMAGE_OPERANDS_SAMPLE, self.value((ValueId)args[1]) });
}
