# Mesa source map

Source observations below use upstream Mesa 26.3.1, commit
`fec8830e9c94b1d67f3d8469467d5529fb2978cd`. The installed probe also tested
Mesa 26.2.6, whose upstream tag resolves to
`8e87a503ebd91408c88596d1b9eeb5f4c0b2088d`. Package builds may carry
downstream patches. [Mesa 26.3.1 tree][tree]

| Area | Files and entry points | Source observation |
| --- | --- | --- |
| Platform identification | `include/pci_ids/iris_pci_ids.h`, `src/intel/dev/intel_device_info.c` | PCI ID `0x46a6` maps to `adl_gt2`. `intel_device_info_adl_gt2` uses `GFX12_GT_CONFIG(2)` and `INTEL_PLATFORM_ADL`. Use runtime topology queries for the actual fused configuration. |
| ANV discovery and properties | `src/intel/vulkan/anv_instance.c`, `anv_physical_device.c` | ANV registers `anv_physical_device_try_create` as its DRM discovery callback. The properties code sets the packed dot acceleration flags for graphics version 12 and later. |
| ANV submission | `src/intel/vulkan/anv_batch_chain.c`, `i915/anv_batch_chain.c`, `xe/anv_batch_chain.c` | `anv_queue_submit` is the common submission entry point. The i915 and Xe directories contain the kernel-specific paths. |
| i915 submission objects | `src/intel/vulkan/i915/anv_batch_chain.c`, `anv_device.c`, `anv_private.h` | `setup_execbuf_for_cmd_buffers` walks `device->memory_objects` under the device mutex. `anv_execbuf_add_bo` deduplicates after `anv_bo_get_real` resolves the slab parent. [Submission experiment](../../benchmarks/experiments/anv-i915-submit-allocations.md) |
| ANV barriers and dynamic state | `src/intel/vulkan/genX_cmd_buffer.c`, `genX_gfx_state.c`, `genX_shader.c` | `genX(CmdPipelineBarrier2)` is an entry point for explicit barriers. Static shader state, which `genX(shader_emit)` packs when a shader is created, and dynamic graphics state are distinct emission paths. |
| ANV shader compilation | `src/intel/vulkan/anv_shader_compile.c` | `anv_shader_compile` is the driver compiler callback. The file selects stage-specific NIR options and contains shader lowering. NIR is Mesa's intermediate representation. |
| Vulkan application pipeline cache | `src/vulkan/runtime/vk_pipeline.c`, `vk_pipeline_cache.c` | `vk_pipeline_compile_compute_stage` looks up the cached shader. The cache can deserialize a raw object on lookup. `vk_create_compute_pipeline` publishes valid hit feedback for a successful application-cache lookup. |
| ANV shader heap | `src/intel/vulkan/anv_device.c`, `anv_shader.c`, `anv_shader_heap.c` | `anv_state_pools_init` sets the chunk sizes. The first `anv_shader_heap_alloc` maps backing buffers on demand. `anv_shader_heap_upload` copies each span to its buffer. See the [Alder Lake experiment](../../benchmarks/experiments/anv-first-shader-buffer.md). |
| Intel BRW compute backend | `src/intel/compiler/brw/brw_compile_cs.cpp`, `brw_shader.cpp`, `brw_schedule_instructions.cpp` | `brw_compile_cs` compiles compute shaders. `brw_allocate_registers` tries scheduling modes before register allocation. `brw_schedule_instructions_post_ra` is the scheduler pass after register allocation. |
| Iris draw and shader states | `src/gallium/drivers/iris/iris_draw.c`, `iris_program.c`, `iris_state.c` | `iris_draw_vbo` updates compiled graphics shaders through `iris_update_compiled_shaders`. `iris_launch_grid` updates the compute shader through `iris_update_compiled_compute_shader`. |
| Resource layouts and transfers | `src/intel/vulkan/anv_image.c`, `src/gallium/drivers/iris/iris_resource.c`, `src/intel/isl/isl.c` | Start with `anv_image_init` for Vulkan image layout and auxiliary surfaces. Iris uses `isl_surf_init_s` for resource layouts and `iris_transfer_map` for CPU mappings. ISL is the shared Intel Surface Layout library. |

## Packed 4 × 8-bit dot product path

1. [ANV physical-device features][features] advertise
   `shaderIntegerDotProduct`. In the [properties][anv], packed signed,
   unsigned, and mixed-signedness acceleration flags use
   `pdevice->info.ver >= 12`, including saturating accumulation. The unpacked
   8-bit acceleration flags are false.
2. [SPIR-V translation][vtn] handles packed signed `OpSDot` through
   `nir_sdot_4x8_iadd` with an accumulator of zero. The [BRW options][opts]
   enable packed dot operations starting with graphics version 12.
3. [BRW instruction selection][isel] emits `DP4A` with signed destination and
   signed inputs. The unsigned and mixed-signed branches select their operand
   types separately. The saturating cases set the hardware saturation flag.
   [The encoding table][encoding] assigns opcode 88 for graphics version 12
   and later, and the [binary emitter][binary] checks that generation floor.

These branches show why the packed form is a useful first probe. A shader can
express four signed 8-bit lanes in each 32-bit input without requiring native
8-bit scalar types at its storage interface. See the
[compile results](../hypotheses/packed-dot.md) for the live observation.

## Relevant implementation history

- Mesa 21.3 lists the original Intel compiler DP4A support. The later
  destination typing fix identifies that initial commit as `0f809dbf404`.
  [Mesa 21.3 release notes][initial]
- On 2022-03-16, Ian Romanick's fix for the 22.0 staging branch explained that
  a wrong destination type can produce incorrect saturation. It lists
  packed and unpacked Vulkan CTS cases to use as correctness coverage.
  [Destination type fix and test names][sat]
- Mesa 23.3 lists the addition of DP4A to SIMD-width lowering.
  [Mesa 23.3 release notes][simd]

[tree]: https://gitlab.freedesktop.org/mesa/mesa/-/tree/fec8830e9c94b1d67f3d8469467d5529fb2978cd
[features]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_physical_device.c#L824
[anv]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_physical_device.c#L1522
[vtn]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/compiler/spirv/vtn_alu.c#L1385
[opts]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/compiler/brw/brw_compiler.c#L188
[isel]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/compiler/brw/brw_from_nir.cpp#L1608
[encoding]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/compiler/brw/brw_eu.c#L250
[binary]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/compiler/brw/brw_to_binary.cpp#L1557
[initial]: https://docs.mesa3d.org/relnotes/21.3.0.html
[sat]: https://gitlab.freedesktop.org/mesa/mesa/-/commit/8772f1bb5b708b99158213fa374f527089803270
[simd]: https://docs.mesa3d.org/relnotes/23.3.0.html
