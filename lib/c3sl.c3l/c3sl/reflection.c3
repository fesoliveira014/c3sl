module c3sl;

<* One `@Binding` variable that an entry point uses. `count` is the length of a resource array, 1 for one
   resource, and 0 for an array without a length. `descriptor_type` is a VkDescriptorType value. *>
struct ReflectedBinding {
    uint set;
    uint binding;
    uint count;
    uint descriptor_type;
}

<* The reflection data of one entry point. c3slc writes it in the generated binding as `<ENTRY>_REFLECTION`,
   and `c3slc::compile_shaders` returns it (architecture, section 8). This file is host code: c3slc does not
   read it.
   `stage` is a VkShaderStageFlagBits value. `local_size` is zero for a stage without a workgroup.
   `push_size` is 0 when the entry point has no push block. `subgroup_operations` holds
   VkSubgroupFeatureFlagBits. `layout_hash` identifies the layout of the shared structs that the entry point
   uses in GPU memory. `bindings` is in the order of the set and then the binding. *>
struct EntryReflection {
    uint stage;
    uint[3] local_size;
    uint push_size;
    uint workgroup_memory_size;
    uint subgroup_operations;
    bool needs_scalar_block_layout;
    ulong layout_hash;
    ReflectedBinding[] bindings;
}
