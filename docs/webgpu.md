# WebGPU target: assessment and plan

**Status: assessment, not a decision.** This document asks what c3sl needs
to write shaders for WebGPU. A future library, not `gpu.c3l`, would use
them. Nothing here changes the design. Each item in section 2 needs the
agreement of the repository owner before work starts.

## 1. Summary

WebGPU takes shaders in WGSL, a text language. A browser accepts only WGSL.
Native implementations can also accept SPIR-V, but only as an option. So a
WebGPU target means a second back end: `c3slc` writes WGSL from the c3sl IR.

The IR is a good start. It is already structured: blocks, `if`, loops, and
`switch`, with labelled exits already lowered to plain structured exits. Most
of the work is in three other places:

- **What WebGPU does not have.** WebGPU has no buffer device address, no
  64-bit, 16-bit, or 8-bit integers, no arrays of resources, no mesh or ray
  tracing stages, and no texel buffers or input attachments. A WebGPU target
  must reject these in the checker, with a source position.
- **The layout.** WGSL can place struct members at explicit offsets with
  `@align` and `@size`, but each type keeps a minimum alignment. Some C3
  layouts cannot be written in WGSL. A WebGPU layout profile must reject
  them, as the `std430` profile does for Vulkan.
- **Atomics.** WGSL allows an atomic operation only on a value of the type
  `atomic<u32>` or `atomic<i32>`. c3sl has the C3 type `Atomic{Type}`,
  which maps to it directly. But c3sl, like C3, also does atomic operations,
  such as `atomic::fetch_add`, on plain integers. For those, the WGSL writer
  must find the members that atomic operations use and declare them atomic.

The recommended path is a WGSL writer from the IR (section 4, option A),
with `naga` as the validator of the output in the tests, as `spirv-val` is
for SPIR-V.

## 2. Conflicts with the design rules

These rules of `AGENTS.md` and `docs/architecture.md` change. Each needs the
owner's agreement.

| Rule | Change for a WebGPU target |
|---|---|
| `c3slc` knows only Vulkan and SPIR-V. | `c3slc` also knows WebGPU and WGSL. The conventions of the future library stay library code, as those of `gpu.c3l` do. |
| One SPIR-V file for each entry point. | One WGSL file for each entry point, or one for each module. A WGSL module can hold several entry points. One file for each entry point keeps one rule for both targets. |
| `c3slc` writes SPIR-V itself. No GLSL step exists. | Unchanged in spirit: WGSL is an output, not a step. The IR stays the boundary. |
| The C3 layout is the only layout. | Unchanged. WGSL layout rules become a validation profile, as `std430` is. A C3 layout that WGSL cannot write is an error under that profile. |
| The reflection uses Vulkan values. | `ReflectedBinding.descriptor_type` is a `VkDescriptorType`, and `DeviceFeatures` lists Vulkan features. A WebGPU target needs its own binding kinds (the members of `GPUBindGroupLayoutEntry`) and its own feature list (`GPUFeatureName`). |
| The tests need no GPU. | Unchanged. The tests need a WGSL validator instead: `naga` (section 6). |

## 3. c3sl features against WGSL

The "Outcome" column has three values:

- **Direct**: WGSL has the feature.
- **Lower**: `c3slc` can write it in WGSL with more work.
- **Reject**: the checker gives an error under a WebGPU target.

Section 7 lists the sources. "Not checked" marks a statement that the
sources read for this document do not confirm.

### 3.1 Types and memory

| c3sl feature | WGSL | Outcome |
|---|---|---|
| `bool`, `int`, `uint`, `float`, vectors, matrices of `float` | `bool`, `i32`, `u32`, `f32`, `vecN`, `matCxR` (WGSL 6.2) | Direct |
| `float16` | `f16`, with `enable f16;` (WGSL 6.2.4) and the device feature `shader-f16` | Direct, behind a feature |
| `long`, `ulong`, `short`, `ushort`, `ichar`, `char`, `double` | No 64-bit, 16-bit, or 8-bit integer and no 64-bit float (WGSL 6.2.5) | Reject. `char` arrays could later be packed in `u32`. |
| `GpuPtr`, `GpuConstPtr`, `GpuAddress` | A pointer is not storable, and no integer converts to a pointer (WGSL 6.5.10) | Reject. The future library uses buffer bindings. |
| Local pointers (`int* p = &x`) | Pointers in the function address space; a function cannot return one (WGSL 6.5.10) | Direct for parameters and locals. The IR already removes most of them. |
| `@Uniform`, `@Storage` | `var<uniform>`, `var<storage, read>`, `var<storage, read_write>` (WGSL 7.3) | Direct |
| A storage buffer of an array without a length | A runtime-sized array as the last member (WGSL 6.2.9) | Direct |
| `@Dynamic` | `hasDynamicOffset` (WebGPU 8.1.1); at most 8 uniform and 4 storage buffers with one in a pipeline layout (WebGPU 3.6.2) | Direct |
| `@BufferArray`, arrays of resources | No `binding_array` and no arrays of textures or samplers in the core language (WGSL 6.2.9) | Reject. Native `wgpu` has binding array features, but they are not WebGPU. |
| `@Push` | The `immediate` address space, with the language extension `immediate_address_space` (WGSL 7.3); `maxImmediateSize` 64 bytes (WebGPU 3.6.2) | Direct when available. Otherwise lower to a uniform buffer in a reserved bind group. |
| `@Workgroup` | `var<workgroup>` (WGSL 7.3); `maxComputeWorkgroupStorageSize` 16384 bytes (WebGPU 3.6.2) | Direct |

**The layout.** WGSL `@align(n)` must be a positive power of two. For a
non-uniform address space, n must be a multiple of the required alignment of
the type (WGSL 12.1). So WGSL can raise an alignment but never lower it. A C3
struct whose layout puts a member below the WGSL alignment of its type cannot
be written directly. The writer could write such a member as an array of
scalars and build the value at each load, or the profile could reject it.
The uniform address space has more rules, which the language extension
`uniform_buffer_standard_layout` relaxes (WGSL 4.1.2). The text of the uniform
rules (WGSL 14.4.5) and of `@size` (WGSL 12.13) was not read: not checked.
The first step of the layout work is to read them and write the profile.

### 3.2 Operations and control flow

| c3sl feature | WGSL | Outcome |
|---|---|---|
| `Atomic{uint}` and `Atomic{int}` | `atomic<u32>` and `atomic<i32>`, in `workgroup` or `read_write` `storage` memory (WGSL 6.2.8) | Direct |
| Atomic operations on a plain `uint` or `int`, such as `atomic::fetch_add(&x, 1)` | Only on an atomic type (WGSL 6.2.8) | Lower: declare each member that an atomic operation reaches as atomic, and write each other access with `atomicLoad` and `atomicStore`. A struct that is atomic in one place and plain in another needs two WGSL forms. Or reject, and ask for `Atomic{Type}`. |
| Atomics on `long`, `float`, and images | Not found in WGSL. `atomic<vec2<u32>>` with `atomic_vec2u_min_max` is the only 64-bit form (WGSL 6.2.8). | Reject |
| `switch` with `nextcase` | No fallthrough (WGSL 9.4.2) | Lower: copy the next body, or use a loop with a state value |
| Labelled `break` and `continue` | No labels (WGSL 9.4.6, 9.4.8) | Direct: the IR already writes them as structured exits |
| `defer` | None | Direct: the IR already places the deferred code |
| `discard()` | `discard`, fragment only (WGSL 9.4.11) | Direct. Whether WGSL `discard` keeps the invocation as a helper was not checked. |
| `demote()`, `is_helper_invocation()` | Not found in WGSL | Reject |
| Derivatives, `sample`, `sample_compare`, `sample_bias` | Must be in uniform control flow. The checks `derivative_uniformity` and `subgroup_uniformity` are errors by default, and a `diagnostic` directive can turn them off (WGSL 2.3.2, 2.3.3). | Lower: `c3slc` runs the same analysis and reports it with a c3sl source position. It must not hide the error with a diagnostic directive. |
| Barriers | The WGSL introduction says barriers need uniform control flow. The barrier rules (WGSL 15) were not read: not checked. | Likely direct: c3sl already checks barriers in uniform control flow. |
| Subgroup functions | `enable subgroups;` and the feature `subgroups` (WGSL 3.8.5; WebGPU 3.6.1.1) | Direct for the functions WGSL has. Which c3sl functions WGSL lacks (for example rotate and clustered forms) was not checked. |
| Math, `std::math` subset | The WGSL built-in functions (WGSL 17, not read) | Not checked, function by function |

### 3.3 Stages, built-ins, and resources

| c3sl feature | WGSL | Outcome |
|---|---|---|
| Compute, vertex, fragment | `@compute`, `@vertex`, `@fragment` | Direct |
| Task, mesh, and the ray tracing stages, `RayQuery` | Not found in WGSL or WebGPU | Reject |
| `@Position`, `@VertexIndex`, `@InstanceIndex`, `@FrontFacing`, `@FragDepth`, `@SampleIndex`, `@SampleMask`, the compute ids | `position`, `vertex_index`, `instance_index`, `front_facing`, `frag_depth`, `sample_index`, `sample_mask`, `global_invocation_id` and the others (WGSL 3.8.2) | Direct. Whether `vertex_index` includes the base vertex, as the Vulkan value does, was not checked. |
| `@ClipDistance`, `@PrimitiveId`, subgroup values | `clip_distances`, `primitive_index`, `subgroup_size`, and others, each behind an enable extension (WGSL 3.8.2) | Direct, behind a feature |
| `@Layer`, `@ViewportIndex`, `@ViewIndex`, `@BaseVertex`, `@BaseInstance`, `@PointCoord`, `@PointSize`, `@HelperInvocation`, `@DrawIndex`, `@BaryCoord`, `@BaryCoordNoPersp` | Not in the WGSL list (WGSL 3.8.2) | Reject |
| `Texture2d`, `Texture3d`, `TextureCube`, `Texture2dArray`, `TextureCubeArray`, `Texture2dMs` | `texture_2d<T>` and the others, `texture_multisampled_2d<T>` (WGSL 6.6.2, 6.6.3) | Direct |
| `sample_compare` on a `Texture2d{float}` | A separate type, `texture_depth_2d`, and a separate sampler type, `sampler_comparison` (WGSL 6.6.6) | Lower: one binding that only comparisons use becomes a depth texture. A binding used both ways is an error. The same holds for a `Sampler`. |
| `Image2d`, `Image3d`, `Image2dArray` | `texture_storage_2d<format, access>` and the others (WGSL 6.6.5). Each needs a format from a short list (WGSL 6.6.1). `read` and `read_write` need the language extension `readonly_and_readwrite_storage_textures`. | Direct with `@Format`. An image without `@Format`, or with a format outside the list, is an error. |
| Image atomic methods | Not found | Reject |
| `TextureBuffer`, `ImageBuffer`, `InputAttachment` | Not found | Reject |
| `@EarlyFragmentTests` | Not found | Reject |
| `-g` debug information | None | Leave out |

## 4. Architecture options

**Option A: a WGSL writer from the c3sl IR.** A new module, such as
`compiler/wgsl/`, reads the same IR as `compiler/spirv/`. The checker gets a
target, such as `--target webgpu`, that turns on the rejections of section 3
and the WGSL layout profile. The binding embeds the WGSL text with `$embed`,
as it embeds the SPIR-V now. This option keeps the IR as the boundary, gives
each error a c3sl source position, and needs no new tool at run time.

**Option B: translate the SPIR-V with `naga` or Tint.** Both read SPIR-V
and write WGSL. The Tint SPIR-V reader validates its input against Vulkan
1.1 rules before it translates. `c3slc` writes SPIR-V 1.6 for Vulkan 1.3,
with the scalar block layout and, in many shaders, buffer device address. So
a large part of the output would fail, and each error would name SPIR-V, not
the c3sl source. This option is useful as a test oracle, not as the path.

**Option C: native WebGPU with SPIR-V input.** `wgpu` accepts SPIR-V through
`ShaderSource::SpirV` and translates it with `naga`. `webgpu.h` has the
optional chained struct `WGPUShaderSourceSPIRV`, behind the instance feature
`ShaderSourceSPIRV`. This needs no compiler work, but it excludes the
browser, and `naga` would still reject the features of section 3.

**Recommendation: option A.** It is the only option that works in a browser
and keeps the c3sl error positions. Option B can check the writer in the
tests where `naga` accepts the input.

## 5. Plan

Each step ends with a commit and passing checks, as the phases of the
roadmap do.

1. **Decisions and the tool.** Agree on the rule changes of section 2. Add
   `naga` (the `naga-cli` package, which validates a WGSL file) to the
   development environment and to the check scripts. No WGSL validator is
   installed on the development machine today.
2. **The target in the checker.** Add `--target webgpu`. Each rejection of
   section 3 is a diagnostic with a source position. Add conformance cases
   that `c3c` accepts and the WebGPU target rejects.
3. **The WGSL layout profile.** Read WGSL 12 and 14.4, write the profile,
   and check it with `naga` as `scripts/check_layouts.py` checks the Vulkan
   profiles with `spirv-val`.
4. **A compute subset of the writer.** Scalars, vectors, matrices, structs
   with `@align` and `@size`, storage and uniform buffers, workgroup
   variables, functions, the control flow of the IR, and the math functions.
   The binding embeds the WGSL. Each test shader of this subset passes
   `naga`.
5. **Atomics.** The analysis that declares atomic members, and the two
   forms of a struct.
6. **Graphics.** Vertex and fragment interfaces, textures and samplers,
   the depth texture and comparison sampler split, storage textures, the
   uniformity analysis for sampling and derivatives, and `nextcase`.
7. **Push data and dynamic offsets.** The `immediate` address space, or the
   uniform buffer fallback.
8. **Features.** `f16`, `subgroups`, `clip_distances`, `primitive_index`,
   and `dual_source_blending`, each with its enable directive.
9. **The reflection.** WebGPU binding kinds, the `GPUFeatureName` values,
   and the limits that an entry point needs, such as its workgroup memory
   and its storage buffer count against the defaults of WebGPU 3.6.2.

Steps 2 and 3 are the largest parts of the checker work. Step 4 is the
largest part of the writer. The other steps are smaller and independent.

## 6. Open questions for the owner

1. Is the future library for the browser, for native WebGPU, or both? Only
   the browser needs WGSL; native WebGPU could start with option C.
2. Which c3sl features does that library need? A compute-only start makes
   steps 4, 5, and 9 enough for a first user.
3. Is WebGPU a separate target, chosen per build, or a second output of one
   build? A second output means each shader must pass both checkers.
4. Must one `.c3sl` file compile for both Vulkan and WebGPU? If so, the
   library must avoid `GpuPtr`, which is the base of the `gpu.c3l`
   conventions, or provide a second form of them.
5. Should a C3 layout that WGSL cannot write be an error, or should the
   writer copy such members through arrays of scalars?
6. Should an atomic operation on a plain integer be lowered (section 3.2),
   or should the WebGPU target require `Atomic{Type}`?

## 7. What was checked

- **WGSL:** the W3C Candidate Recommendation Draft of 28 November 2026,
  <https://www.w3.org/TR/WGSL/>, and the editor's draft of 4 December 2026.
  Sections 1 to 12.4 were read. Sections 12.5 and later were not available:
  `@size` (12.13), the built-ins of each stage (13.3.1.1), the address
  spaces in detail (14.3), the uniform layout (14.4.5), the uniformity
  analysis of barriers (15), and the built-in functions (17). The statements
  that need them say "not checked".
- **WebGPU:** the W3C Candidate Recommendation Draft of 16 November 2026,
  <https://www.w3.org/TR/webgpu/>, sections 3, 4, 6, 8, 9, and 10. The
  statement that `createShaderModule` takes only WGSL comes from a summary
  of section 9.1.1, not from its full text.
- **Native implementations:** the `wgpu` documentation of `ShaderSource`
  and `Features`, the `naga` README, `webgpu.h` of the webgpu-native headers,
  and the Dawn documentation of the Tint SPIR-V reader. The `wgpu`
  `Features` page and `webgpu.h` were read only in part.
- Nothing in this document was compiled or validated. No WGSL tool is
  installed on the development machine.
