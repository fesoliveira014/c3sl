module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

struct SampledImageType {
    uint image;
    uint id;
}

<* The SPIR-V type of a resource type: `OpTypeSampler`, `OpTypeAccelerationStructureKHR`, or an `OpTypeImage`
   with an `Unknown` format. A texture is sampled (1) and an image is a storage image (2). `depth` gives the
   form that depth comparison needs, as glslang writes it. *>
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
    uint dim = DIM_2D;
    if (info.resource == TEXTURE_3D || info.resource == IMAGE_3D) dim = DIM_3D;
    if (info.resource == TEXTURE_CUBE) dim = DIM_CUBE;
    uint multisampled = info.resource == TEXTURE_2D_MS ? 1 : 0;
    uint sampled = info.resource == IMAGE_2D || info.resource == IMAGE_3D ? 2 : 1;
    uint texel = self.type_id(info.element);
    emit(&self.globals, OP_TYPE_IMAGE, {
        id, texel, dim, depth ? 1 : 0, 0, multisampled, sampled, IMAGE_FORMAT_UNKNOWN });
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

<* A `UniformConstant` variable at its descriptor set and binding. *>
fn uint Writer.resource_variable(&self, uint index) {
    ir::Global global = self.program.globals[(sz)index];
    uint pointer = self.pointer_id(STORAGE_CLASS_UNIFORM_CONSTANT, self.type_id(global.type));
    uint variable = self.new_id();
    emit(&self.globals, OP_VARIABLE, { pointer, variable, STORAGE_CLASS_UNIFORM_CONSTANT });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_DESCRIPTOR_SET, global.set });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BINDING, global.binding });
    self.name(variable, global.name);
    self.interface_variables.push(variable);
    self.global_variables.set((sz)index, variable);
    return variable;
}

fn void Writer.non_uniform(&self, uint id) {
    emit(&self.decorations, OP_DECORATE, { id, DECORATION_NON_UNIFORM });
}

fn bool Writer.is_non_uniform(&self, uint value) {
    Inst* inst = self.function.inst((ValueId)value);
    return inst.op == RESOURCE && inst.c == 1;
}

<* Load a resource. An element of an array of resources is loaded through `OpAccessChain`. When its index
   is not a constant, the pointer and the loaded value are `NonUniform`, as the Vulkan specification
   requires for a resource that is not dynamically uniform. *>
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
        self.add_capability(CAPABILITY_SHADER_NON_UNIFORM);
        ResourceKind kind = self.types.get(inst.type).resource;
        bool storage = kind == IMAGE_2D || kind == IMAGE_3D;
        if (kind != ACCELERATION_STRUCTURE) {
            self.add_capability(
                storage ? CAPABILITY_STORAGE_IMAGE_ARRAY_NON_UNIFORM_INDEXING
                        : CAPABILITY_SAMPLED_IMAGE_ARRAY_NON_UNIFORM_INDEXING);
        }
    }
    return value;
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
    uint result = self.type_id(inst.type);
    uint resource = self.value((ValueId)args[0]);
    ResourceKind kind = self.types.get(self.function.type_of((ValueId)args[0])).resource;
    switch (ResourceMethod::from_ordinal(inst.a)) {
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
            uint operand = kind == TEXTURE_2D_MS ? IMAGE_OPERANDS_SAMPLE : IMAGE_OPERANDS_LOD;
            uint[] operands = { resource, self.value((ValueId)args[1]), operand, self.value((ValueId)args[2]) };
            return self.op(OP_IMAGE_FETCH, result, operands);
        case SIZE:
            self.add_capability(CAPABILITY_IMAGE_QUERY);
            if (args.len == 1) return self.op(OP_IMAGE_QUERY_SIZE, result, { resource });
            return self.op(OP_IMAGE_QUERY_SIZE_LOD, result, { resource, self.value((ValueId)args[1]) });
        case LOAD:
            self.add_capability(CAPABILITY_STORAGE_IMAGE_READ_WITHOUT_FORMAT);
            return self.op(OP_IMAGE_READ, result, { resource, self.value((ValueId)args[1]) });
        case STORE:
            self.add_capability(CAPABILITY_STORAGE_IMAGE_WRITE_WITHOUT_FORMAT);
            emit(&self.code, OP_IMAGE_WRITE, { resource, self.value((ValueId)args[1]), self.value((ValueId)args[2]) });
            return 0;
    }
}
