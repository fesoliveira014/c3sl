module c3slc::spirv;
import std::collections::list;
import c3sl, c3slc::check @public, c3slc::ir @public;

fn bool is_buffer(GlobalKind kind) => kind == UNIFORM_BUFFER || kind == STORAGE_BUFFER;

fn uint buffer_storage(GlobalKind kind) => kind == UNIFORM_BUFFER ? STORAGE_CLASS_UNIFORM : STORAGE_CLASS_STORAGE_BUFFER;

<* The variable of a buffer binding (language, section 9.1): a `Block` struct whose one member, at offset 0, has
   the type of the buffer in the C3 layout, in the `StorageBuffer` or `Uniform` storage class. The wrapper
   struct keeps the `Block` decoration off the shared struct, which a `GpuPtr` can also point to. *>
fn uint Writer.buffer_variable(&self, uint index) {
    ir::Global global = self.program.globals[(sz)index];
    uint storage = buffer_storage(global.kind);
    self.note_storage(global.type, storage);
    uint member;
    if (self.types.is_runtime_array(global.type)) {
        TypeId element = self.types.get(global.type).element;
        member = self.new_id();
        emit(&self.globals, OP_TYPE_RUNTIME_ARRAY, { member, self.type_id(element, true) });
        emit(&self.decorations, OP_DECORATE, { member, DECORATION_ARRAY_STRIDE, self.types.get(element).size });
    } else {
        member = self.type_id(global.type, true);
    }
    uint block = self.new_id();
    emit(&self.globals, OP_TYPE_STRUCT, { block, member });
    emit(&self.decorations, OP_DECORATE, { block, DECORATION_BLOCK });
    emit(&self.decorations, OP_MEMBER_DECORATE, { block, 0, DECORATION_OFFSET, 0 });
    self.decorate_matrix(block, 0, global.type);
    self.name(block, string::tformat("%s.block", global.name));
    uint variable = self.new_id();
    emit(&self.globals, OP_VARIABLE, { self.pointer_id(storage, block), variable, storage });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_DESCRIPTOR_SET, global.set });
    emit(&self.decorations, OP_DECORATE, { variable, DECORATION_BINDING, global.binding });
    if (global.kind == STORAGE_BUFFER) self.decorate_writes(index, variable);
    self.name(variable, global.name);
    self.interface_variables.push(variable);
    self.global_variables.set((sz)index, variable);
    return variable;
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

<* A pointer to the part `path` of the buffer `global`, which has the type `type` in the C3 layout. The first
   step selects the one member of the `Block` struct. *>
fn uint Writer.buffer_pointer(&self, uint global, TypeId type, uint[] path) {
    ir::Global info = self.program.globals[(sz)global];
    List{uint} operands;
    operands.tinit();
    operands.push(self.global_variable(global));
    operands.push(self.uint_constant(0));
    foreach (step : path) operands.push(self.value((ValueId)step));
    uint pointer_type = self.pointer_id(buffer_storage(info.kind), self.type_id(type, true));
    return self.op(OP_ACCESS_CHAIN, pointer_type, operands.array_view());
}

<* Load the part `path` of a buffer. A struct or an array is loaded in the C3 layout and converted to the type
   without decorations with `OpCopyLogical`, as a load from GPU memory is. *>
fn uint Writer.buffer_load(&self, uint global, TypeId type, uint[] path) {
    uint pointer = self.buffer_pointer(global, type, path);
    uint value = self.op(OP_LOAD, self.type_id(type, true), { pointer });
    if (self.is_composite(type)) value = self.op(OP_COPY_LOGICAL, self.type_id(type), { value });
    return value;
}

fn void Writer.buffer_store(&self, uint global, TypeId type, uint[] path, uint value) {
    if (self.is_composite(type)) value = self.op(OP_COPY_LOGICAL, self.type_id(type, true), { value });
    emit(&self.code, OP_STORE, { self.buffer_pointer(global, type, path), value });
}

<* The length of the array without a length of the storage buffer `global`: `OpArrayLength` on the member of
   the `Block` struct. *>
fn uint Writer.array_length(&self, uint global) {
    return self.op(OP_ARRAY_LENGTH, self.type_id(check::UINT_TYPE), { self.global_variable(global), 0 });
}
