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
   or the samples of the resource. A depth comparison sets both `sampled` and `comparison` on the
   texture and the sampler. The compiler infers `comparison` without a separate attribute. *>
bitstruct AccessFlags : uint {
    bool sampled;
    bool read;
    bool write;
    bool atomic;
    bool indirect;
    bool query;
    bool comparison;
}

<* Where the member of a resource usage is (language, section 7). DESCRIPTOR: a descriptor binding, which is the
   resource, or a buffer binding that holds the member. PUSH_CONSTANT: the push block. GPU_POINTER: a struct
   that a GPU pointer reaches. *>
enum UsageOrigin : char {
    DESCRIPTOR,
    PUSH_CONSTANT,
    GPU_POINTER,
}

<* What a resource usage reads or writes. BUFFER is a buffer binding or GPU memory. The others are the
   descriptor types of the same name. *>
enum UsageKind : char {
    BUFFER,
    TEXTURE,
    STORAGE_IMAGE,
    SAMPLER,
    ACCELERATION_STRUCTURE,
    INPUT_ATTACHMENT,
    UNIFORM_TEXEL_BUFFER,
    STORAGE_TEXEL_BUFFER,
}

<* The dimension of an image of a resource usage, or NONE for another kind. *>
enum ResourceDimension : char {
    NONE,
    IMAGE_2D,
    IMAGE_3D,
    IMAGE_CUBE,
    IMAGE_2D_ARRAY,
    IMAGE_CUBE_ARRAY,
    TEXEL_BUFFER,
    SUBPASS,
}

<* The numeric class of a texture, storage image, texel buffer or input attachment.
   It is NONE exactly when the resource dimension is NONE. *>
enum TexelKind : char {
    NONE,
    FLOAT,
    UINT,
    SINT,
}

<* How well the compiler knows the member of a resource usage. EXACT: only this member selects the resource.
   CONSERVATIVE: this member may select it, and other values may too. UNRESOLVED: run-time data that the compiler
   cannot follow selects it, so the host must treat every resource of the binding as used. *>
enum AccessResolution : char {
    EXACT,
    CONSERVATIVE,
    UNRESOLVED,
}

<* How a resource usage reaches its resource or memory (language, section 7). `conditional`: every access runs
   only under a condition, so the entry point may not use it. `bounded`: a run-time index selects in an array of
   `array_count` elements, so the usage stands for each of them. `indirect`: a chain of GPU pointers with a
   run-time index, or a chain that repeats a type, reaches the struct, so the usage stands for each struct that
   the chain can reach. *>
bitstruct AccessReach : char {
    bool conditional;
    bool bounded;
    bool indirect;
}

<* One resource or memory that an entry point uses, and the member that selects it (language, section 7).
   `origin` says where the member is. A DESCRIPTOR usage with an empty `member_path` is the binding
   `origin_set`, `origin_binding` itself; with a path, it is a member of that buffer binding. A PUSH_CONSTANT
   usage is a member of the push block, at `push_offset`. A GPU_POINTER usage is a member of the struct at the
   end of `pointer_path`, the chain of pointer members from the push block or a buffer binding, as
   `scene->instances[]`; `push_offset` is the offset of the first pointer when the chain starts in the push block.
   `struct_name` is the full name of the type that `member_path` starts in, and `offset` the offset of the member
   in it. `[]` in a path marks a run-time index. `kind` is what the usage reads or writes; a resource has its
   binding in `set` and `binding`. `dimension`, `texel_kind`, `multisampled` and `format` describe an image or
   texel buffer. `format` is the `@Format` name of a storage image or storage texel buffer, or empty.
   `reach` says how the usage reaches the resource. `array_count` is the length of the array that a run-time index
   selects in, or 1, or for a DESCRIPTOR usage without a path the count of the binding (0 for an array without a
   length). *>
struct ResourceUsage {
    UsageOrigin origin;
    uint origin_set;
    uint origin_binding;
    uint push_offset;
    String pointer_path;
    String struct_name;
    String member_path;
    uint offset;
    UsageKind kind;
    uint set;
    uint binding;
    AccessFlags access;
    ResourceDimension dimension;
    TexelKind texel_kind;
    bool multisampled;
    String format;
    AccessResolution resolution;
    AccessReach reach;
    uint array_count;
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
   `push_pointers` has one element for each pointer in the push block, in the order of the offset. `resources`
   lists the resources and the memory that the entry point uses, with the member that selects each one
   (language, section 7). `access_hash` identifies `resources` without the offsets: it changes when the accesses
   change, and `layout_hash` changes when the layout changes. *>
struct EntryReflection {
    uint stage;
    uint[3] local_size;
    uint push_size;
    uint workgroup_memory_size;
    uint subgroup_operations;
    DeviceFeatures features;
    bool needs_scalar_block_layout;
    ulong layout_hash;
    ulong access_hash;
    ReflectedBinding[] bindings;
    ReflectedPointer[] push_pointers;
    ResourceUsage[] resources;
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

<* True when the entry point may read the contents of the resource or memory: a sampled access, a storage read, or
   an atomic operation, which reads and writes. A query of the size alone is not a read. *>
fn bool ResourceUsage.reads(&self) => self.access.sampled || self.access.read || self.access.atomic;

<* True when the entry point may write the resource or memory: a storage write or an atomic operation. *>
fn bool ResourceUsage.writes(&self) => self.access.write || self.access.atomic;

<* True when the compiler follows each value that selects the resource: a member, or a literal for a usage
   without a member path. An UNRESOLVED usage comes from run-time data that the compiler cannot follow. *>
fn bool ResourceUsage.is_resolved(&self) => self.resolution != UNRESOLVED;

<* True when the usage stands for more than one resource, so the host must make each of them ready. Every
   resource of the binding: an UNRESOLVED usage, or a DESCRIPTOR usage without a member path on a resource array,
   where a literal selects an element that the table does not name. Every element of the array: a bounded usage.
   The struct at the end of each chain: an indirect usage. A conditional usage, or a CONSERVATIVE usage of a
   member, needs only the resource of its member. *>
fn bool ResourceUsage.requires_conservative_tracking(&self) {
    if (self.resolution == UNRESOLVED || self.reach.bounded || self.reach.indirect) return true;
    return self.origin == DESCRIPTOR && self.member_path.len == 0 && self.array_count != 1;
}
