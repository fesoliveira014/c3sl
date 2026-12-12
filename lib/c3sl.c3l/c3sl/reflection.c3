module c3sl;

<* The optional Vulkan features that an entry point needs (language, section 14). Each member is the Vulkan
   feature of the same name in snake case: `shader_int64` is `shaderInt64`. The stage features, such as
   `meshShader`, are not here: `EntryReflection.stage` implies them. *>
bitstruct DeviceFeatures : ulong {
    bool shader_int64;
    bool shader_int16;
    bool shader_int8;
    bool shader_float64;
    bool shader_float16;
    bool shader_buffer_int64_atomics;
    bool shader_shared_int64_atomics;
    bool shader_buffer_float32_atomics;
    bool shader_buffer_float32_atomic_add;
    bool shader_buffer_float32_atomic_min_max;
    bool shader_shared_float32_atomics;
    bool shader_shared_float32_atomic_add;
    bool shader_shared_float32_atomic_min_max;
    bool shader_image_float32_atomics;
    bool shader_image_float32_atomic_add;
    bool shader_image_float32_atomic_min_max;
    bool shader_subgroup_rotate;
    bool shader_subgroup_rotate_clustered;
    bool sample_rate_shading;
    bool shader_clip_distance;
    bool shader_draw_parameters;
    bool geometry_shader;
    bool runtime_descriptor_array;
    bool ray_query;
    bool buffer_device_address;
    bool vertex_pipeline_stores_and_atomics;
    bool fragment_stores_and_atomics;
    bool uniform_buffer_standard_layout;
    bool shader_uniform_buffer_array_dynamic_indexing;
    bool shader_sampled_image_array_dynamic_indexing;
    bool shader_storage_buffer_array_dynamic_indexing;
    bool shader_storage_image_array_dynamic_indexing;
    bool shader_uniform_buffer_array_non_uniform_indexing;
    bool shader_sampled_image_array_non_uniform_indexing;
    bool shader_storage_buffer_array_non_uniform_indexing;
    bool shader_storage_image_array_non_uniform_indexing;
    bool image_cube_array;
    bool shader_image_gather_extended;
    bool shader_output_layer;
    bool shader_output_viewport_index;
    bool multi_viewport;
    bool multiview;
    bool shader_demote_to_helper_invocation;
    bool shader_uniform_texel_buffer_array_dynamic_indexing;
    bool shader_storage_texel_buffer_array_dynamic_indexing;
    bool shader_uniform_texel_buffer_array_non_uniform_indexing;
    bool shader_storage_texel_buffer_array_non_uniform_indexing;
    bool shader_input_attachment_array_dynamic_indexing;
    bool shader_input_attachment_array_non_uniform_indexing;
    bool fragment_shader_barycentric;
}

<* A set of access modes of a resource or of GPU memory (language, section 7). A struct member declares them with
   the access attributes, and c3slc infers them from the operations of an entry point. `sampled` is a read through
   a texture, a uniform texel buffer, or an input attachment, or the use of a sampler. `read`, `write`, and
   `atomic` are operations on a storage image, a storage texel buffer, or memory. `indirect` is only declared:
   run-time data selects the resource. `query` is only inferred: the entry point reads only the size, the levels,
   or the samples of the resource. *>
bitstruct AccessFlags : uint {
    bool sampled;
    bool read;
    bool write;
    bool atomic;
    bool indirect;
    bool query;
}

<* One `@Binding` variable that an entry point uses. `count` is the length of a resource array, 1 for one
   resource, and 0 for an array without a length. `descriptor_type` is a VkDescriptorType value. *>
struct ReflectedBinding {
    uint set;
    uint binding;
    uint count;
    uint descriptor_type;
}

<* One pointer in the push block of an entry point: a `GpuPtr` or `GpuConstPtr` at `offset` bytes from the
   start of the block. The shader loads and stores through it with `alignment`, the C3 alignment of the type that
   it points to. So the address that the host writes there must be a multiple of `alignment` (language,
   section 4.4). *>
struct ReflectedPointer {
    uint offset;
    uint alignment;
}

<* The reflection data of one entry point. c3slc writes it in the generated binding as `<ENTRY>_REFLECTION`,
   and `c3slc::compile_shaders` returns it (architecture, section 8). This file is host code: c3slc does not
   read it.
   `stage` is a VkShaderStageFlagBits value. `local_size` is zero for a stage without a workgroup.
   `push_size` is 0 when the entry point has no push block. `subgroup_operations` holds
   VkSubgroupFeatureFlagBits. `features` holds the optional device features that the SPIR-V needs, apart from
   `scalarBlockLayout`, which is `needs_scalar_block_layout`. `layout_hash` identifies the layout of the shared structs that the entry point
   uses in GPU memory. `bindings` is in the order of the set and then the binding.
   `push_pointers` has one element for each pointer in the push block, in the order of the offset. *>
struct EntryReflection {
    uint stage;
    uint[3] local_size;
    uint push_size;
    uint workgroup_memory_size;
    uint subgroup_operations;
    DeviceFeatures features;
    bool needs_scalar_block_layout;
    ulong layout_hash;
    ReflectedBinding[] bindings;
    ReflectedPointer[] push_pointers;
}

<* True when each pointer of `push`, the bytes of a push block of this entry point, holds a multiple of its
   alignment. The zero address passes. A host can call it before a draw or a dispatch, because the shader can read
   wrong values through a misaligned address, and no compiler can see the address.
   @require push.len >= self.push_size : "push holds the whole push block" *>
fn bool EntryReflection.push_is_aligned(&self, char[] push) {
    foreach (pointer : self.push_pointers) {
        char[8] bytes = push[pointer.offset:8];
        if (pointer.alignment > 1 && bitcast(bytes, ulong) % pointer.alignment != 0) return false;
    }
    return true;
}
