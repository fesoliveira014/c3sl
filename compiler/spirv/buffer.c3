module c3slc::spirv;
import std::collections::list;
import c3sl, c3slc::check @public, c3slc::ir @public;

fn bool is_buffer(GlobalKind kind) => kind == UNIFORM_BUFFER || kind == STORAGE_BUFFER;

fn uint buffer_storage(GlobalKind kind) => kind == UNIFORM_BUFFER ? STORAGE_CLASS_UNIFORM : STORAGE_CLASS_STORAGE_BUFFER;

<* The variable of a buffer binding (language, section 9.1): a `Block` struct whose one member, at offset 0, has
   the type of the buffer in the C3 layout, in the `StorageBuffer` or `Uniform` storage class. The wrapper
   struct keeps the `Block` decoration off the shared struct, which a `GpuPtr` can also point to. An array of
   buffers is an array of the `Block` struct, or a runtime array of it without a length. *>
fn uint Writer.buffer_variable(&self, uint index) {
    ir::Global global = self.program.globals[(sz)index];
    uint storage = buffer_storage(global.kind);
    TypeInfo info = *self.types.get(global.type);
    TypeId type = info.is_buffer_array ? info.element : global.type;
    self.note_storage(type, storage);
    uint member;
    if (self.types.is_runtime_array(type)) {
        TypeId element = self.types.get(type).element;
        member = self.new_id();
        emit(&self.globals, OP_TYPE_RUNTIME_ARRAY, { member, self.type_id(element, true) });
        emit(&self.decorations, OP_DECORATE, { member, DECORATION_ARRAY_STRIDE, self.types.get(element).size });
    } else {
        member = self.type_id(type, true);
    }
    uint block = self.new_id();
    emit(&self.globals, OP_TYPE_STRUCT, { block, member });
    emit(&self.decorations, OP_DECORATE, { block, DECORATION_BLOCK });
    emit(&self.decorations, OP_MEMBER_DECORATE, { block, 0, DECORATION_OFFSET, 0 });
    self.decorate_matrix(block, 0, type);
    self.name(block, string::tformat("%s.block", global.name));
    self.buffer_blocks.set((sz)index, block);
    uint variable_type = block;
    if (info.is_buffer_array) {
        variable_type = self.new_id();
        if (info.length == 0) {
            emit(&self.globals, OP_TYPE_RUNTIME_ARRAY, { variable_type, block });
            self.add_capability(CAPABILITY_RUNTIME_DESCRIPTOR_ARRAY);
        } else {
            emit(&self.globals, OP_TYPE_ARRAY, { variable_type, block, self.uint_constant(info.length) });
        }
    }
    uint variable = self.new_id();
    emit(&self.globals, OP_VARIABLE, { self.pointer_id(storage, variable_type), variable, storage });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_DESCRIPTOR_SET, global.set });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BINDING, global.binding });
    if (global.kind == STORAGE_BUFFER) self.decorate_writes(index, variable);
    self.name(variable, global.name);
    self.interface_variables.push(variable);
    self.global_variables.set((sz)index, variable);
    return variable;
}

fn bool Writer.is_buffer_array(&self, uint global) {
    return self.types.get(self.program.globals[(sz)global].type).is_buffer_array;
}

<* True when the entry point, or a function that it calls, changes the module variable `global`: a store or an
   atomic operation that is not a load, on a storage buffer; or the `store` method or an atomic method, on an
   image. *>
fn bool Writer.writes_global(&self, uint global) {
    List{uint} order;
    order.tinit();
    self.collect_calls(self.entry, &order);
    foreach (index : order) {
        ir::Function* function = self.program.functions.get_ref((sz)index);
        foreach (&inst : function.insts) {
            switch (inst.op) {
                case GLOBAL_STORE:
                    if (inst.a == global) return true;
                case GLOBAL_ATOMIC:
                    if (inst.a == global && AtomicKind::from_ordinal(inst.b) != LOAD) return true;
                case RESOURCE_METHOD:
                    ResourceMethod method = ResourceMethod::from_ordinal(inst.a & 0xFF);
                    if (method == ATOMIC && inst.b == global) return true;
                    if (method == STORE && function.inst((ValueId)function.args_of(inst)[0]).a == global) return true;
                default:
                    break;
            }
        }
    }
    return false;
}

<* Decorate the storage buffer or the storage image `global`, whose variable is `variable`, `NonWritable` when
   the entry point does not change it. Vulkan requires the decoration on each of them in a vertex or a fragment
   entry point without vertexPipelineStoresAndAtomics or fragmentStoresAndAtomics
   (VUID-RuntimeSpirv-NonWritable-06340 and 06341). A change in such an entry point lists that feature. *>
fn void Writer.decorate_writes(&self, uint global, uint variable) {
    if (!self.writes_global(global)) {
        emit(&self.decorations, OP_DECORATE, { variable, DECORATION_NON_WRITABLE });
        return;
    }
    Stage stage = self.program.functions[(sz)self.entry].stage;
    if (stage == VERTEX) self.features.vertex_pipeline_stores_and_atomics = true;
    if (stage == FRAGMENT) self.features.fragment_stores_and_atomics = true;
}

<* A pointer to the part `path` of the buffer `global`, which has the type `type` in the C3 layout. In an array
   of buffers, the first step selects the buffer. The next step selects the one member of the `Block` struct.
   The pointer is `NonUniform` when the buffer index is not a constant and not `uniform_index`. *>
fn uint Writer.buffer_pointer(&self, uint global, TypeId type, uint[] path, bool uniform_index) {
    ir::Global info = self.program.globals[(sz)global];
    List{uint} operands;
    operands.tinit();
    operands.push(self.global_variable(global));
    bool array = self.is_buffer_array(global);
    if (array) operands.push(self.value((ValueId)path[0]));
    operands.push(self.uint_constant(0));
    foreach (step : path[(array ? 1 : 0)..]) operands.push(self.value((ValueId)step));
    uint pointer_type = self.pointer_id(buffer_storage(info.kind), self.type_id(type, true));
    uint pointer = self.op(OP_ACCESS_CHAIN, pointer_type, operands.array_view());
    if (array) {
        self.index_buffers(
            global:  global,
            index:   path[0],
            pointer: pointer,
            marked:  uniform_index,
        );
    }
    return pointer;
}

<* Mark `pointer`, which selects one buffer of the array of buffers `global` by the index `index`,
   `NonUniform` when the index is not a constant and does not come from `c3sl::uniform` (`marked`, see
   `ir::mark_uniform_indexes`), and declare the capabilities of the index. *>
fn void Writer.index_buffers(&self, uint global, uint index, uint pointer, bool marked) {
    if (self.is_constant_index(index)) return;
    if (!marked) self.non_uniform(pointer);
    bool uniform = self.program.globals[(sz)global].kind == UNIFORM_BUFFER;
    self.index_descriptors(
        dynamic:       uniform ? CAPABILITY_UNIFORM_BUFFER_ARRAY_DYNAMIC_INDEXING
                               : CAPABILITY_STORAGE_BUFFER_ARRAY_DYNAMIC_INDEXING,
        non_uniform:   uniform ? CAPABILITY_UNIFORM_BUFFER_ARRAY_NON_UNIFORM_INDEXING
                               : CAPABILITY_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING,
        uniform_index: marked,
    );
}

<* Declare the capabilities of an index into an array of descriptors that is not a constant: `dynamic`, which
   any index that is not a constant needs (VUID-StandaloneSpirv-UniformBufferArrayDynamicIndexing-10127 to
   10130), and `non_uniform` with `ShaderNonUniform`, because c3slc treats such an index as non-uniform. An
   index marked with `c3sl::uniform` (`uniform_index`) needs only `dynamic`. *>
fn void Writer.index_descriptors(&self, uint dynamic, uint non_uniform, bool uniform_index = false) {
    self.add_capability(dynamic);
    if (uniform_index) return;
    self.add_capability(CAPABILITY_SHADER_NON_UNIFORM);
    self.add_capability(non_uniform);
}

<* Load the part `path` of a buffer. A struct or an array is loaded in the C3 layout and converted to the type
   without decorations with `without_layout`, as a load from GPU memory is. *>
fn uint Writer.buffer_load(&self, uint global, TypeId type, uint[] path, bool uniform_index) {
    uint pointer = self.buffer_pointer(
        global:        global,
        type:          type,
        path:          path,
        uniform_index: uniform_index,
    );
    uint value = self.op(OP_LOAD, self.type_id(type, true), { pointer });
    return self.without_layout(type, value);
}

fn void Writer.buffer_store(&self, uint global, TypeId type, uint[] path, uint value, bool uniform_index) {
    uint pointer = self.buffer_pointer(
        global:        global,
        type:          type,
        path:          path,
        uniform_index: uniform_index,
    );
    MemoryPlace place = {
        .storage     = buffer_storage(self.program.globals[(sz)global].kind),
        .pointer     = pointer,
        .non_uniform = self.is_buffer_array(global) && !uniform_index && !self.is_constant_index(path[0]),
    };
    self.store_parts(place, type, value);
}

fn bool Writer.is_constant_index(&self, uint index) {
    Op op = self.function.inst((ValueId)index).op;
    return op == CONSTANT || op == ZERO;
}

<* The length of the array without a length of the storage buffer `global`: `OpArrayLength` on the member of
   the `Block` struct. In an array of buffers, `path` holds the index of the buffer. *>
fn uint Writer.array_length(&self, uint global, uint[] path, bool uniform_index) {
    uint block = self.global_variable(global);
    if (path.len > 0) {
        uint storage = buffer_storage(self.program.globals[(sz)global].kind);
        uint pointer_type = self.pointer_id(storage, self.buffer_blocks[(sz)global]);
        block = self.op(OP_ACCESS_CHAIN, pointer_type, { block, self.value((ValueId)path[0]) });
        self.index_buffers(
            global:  global,
            index:   path[0],
            pointer: block,
            marked:  uniform_index,
        );
    }
    return self.op(OP_ARRAY_LENGTH, self.type_id(check::UINT_TYPE), { block, 0 });
}
