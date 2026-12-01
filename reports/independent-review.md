# Independent review of the lab at commit 5bf7972

This review checked the workloads, scripts, records, and upstream source claims of the lab at commit `5bf79727b93486739cf4508c0c3be328a178f4a4`. It ran on a desktop with an NVIDIA RTX 2060, not on the lab's Alder Lake-P GT2. Runs on that desktop checked control flow, Vulkan validity, pixel checks, and test logic only. **No timing below comes from this host, and no number in the lab records was re-derived from raw data**, because the raw data is not in the repository.

Upstream source references use the lab's pins: Mesa 26.3.1 at `fec8830e9c94b1d67f3d8469467d5529fb2978cd` and the Zen kernel at `27ec9933d051d2d3b6ce15ab5776f1c0495f5080`.

## Findings that affect conclusions or plans

### U1: the shader-heap patch has costs that its gates cannot see

- **Documented.** The pinned i915 driver backs an object with huge pages only when a 2 MiB page fits inside it. Graphics version 11 and later use a `within_size` huge mount ([i915_gem_shmem.c:672-675][shmem], [drm_gem.c:103][drmgem]). Mesa forces its state pools to at least 2 MiB on the same hardware for that reason ([anv_allocator.c:486, 670-671][alloc]). A 256 KiB or 512 KiB first chunk can never be huge-page backed.
- **Documented.** Every allocated shader-heap buffer enters every i915 execbuffer ([i915/anv_batch_chain.c:365, 434][batch]).
- **Measured in a host-only harness.** Built from `anv_shader_heap.c`, the harness gives the patch 3 buffers against 1 at 750 KiB of shader code, 5 against 2 at 3.3 MiB, and 10 against 7 at 68 MiB.
- **Inferred.** That is two or more extra objects in each submit for the life of a device. The record's own trace attributes about 2 µs per execbuffer to 16 objects ([submit record](../benchmarks/experiments/anv-i915-submit-allocations.md)). The one-time gain of about 300 µs would be repaid after roughly a thousand submits. This has not been measured.
- **Measured by the lab.** The candidate's scalar packed-dot median was 278.0 µs against 267.8 µs on the control, which is 3.8% slower ([shader buffer record](../benchmarks/experiments/anv-first-shader-buffer.md)). The record dismissed this as overlapping ranges. The three control medians on record span 267.7 to 267.9 µs.
- **Documented.** On a base without the span-upload fix, the patch corrupts shader code that spans buffers. The fix is in 26.3.0, 26.2.1, and 26.1.8. [patches/README.md](../patches/README.md) now records the base revision and this requirement.

Add these U1 gates before choosing a size: huge-page state at boot, GPU time with shader code inside the first 2 MiB, and submit time after heap growth.

### U2: the submission experiment does not isolate ANV's memory-object walk

- **Documented.** In the pinned Mesa, a 4 KiB allocation takes a 64 KiB aux-map-aligned slab entry in a 2 MiB parent ([intel_aux_map.c:163][aux], [anv_slab_bo.c:338][slab]). That is 32 entries per parent, and 512 allocations make exactly the 16 extra kernel objects the record reports.
- **Inferred.** The design varies allocations and kernel objects together. Wall time grew 1.99-fold (27.76 to 55.32 µs) while the kernel list grew 2.14-fold (14 to 30 objects). The record's traced figures put about 2 of the 3.45 µs added per execbuffer inside the ioctl. A cache of the unique list cannot remove that part.
- **Documented.** Allocations above 1 MiB get their own buffer each. With a game's large allocations, the unique list is as long as the memory list, and the planned cache saves nothing.

Add arms that vary one count without the other before prototyping: dedicated 2 MiB allocations, or the pinned slab switch.

### M8: three method problems and one model

- **Observed, by simulating run.sh at 5bf7972 (lines 151 and 154).** The variant order followed the size instead of rotating.
  - In the reuse sweep, the one-target trial ran first in 6, 2, 4, 4, 2, 6, and 0 of the 7 blocks.
  - In the controlled and regions sweeps, the largest case ran only in orders 123 and 321.
  - This affects the rows argued from small differences, such as the 1080p rows and 0.380 against 0.314 ms. It does not affect the 5 to 8 times gaps.
- **Observed in code.** Every timed group in all three synchronization modes starts with an `ALL_COMMANDS` to `ALL_GRAPHICS` barrier that warm-up groups do not have (`benchmarks/workloads/offscreen/scene.c` lines 597-610 at 5bf7972).
  - **Documented.** Mesa adds a CS stall when the source stage is set and the destination includes stages that need one ([genX_cmd_buffer.c:2181-2185][csstall]).
  - **Inferred.** The probe compared a 4 to 1 reduction of stalls, not their removal, so it did not test a pure color-scope interval.
- **Observed with mutants on this host.** The pixel check verifies values the warm-up draws already wrote. Timed draws sent to the wrong image or region still pass in the rotate, reuse, and split-image modes. The indexing is correct by reading, so no published number is shown wrong.
- **Inferred from the record's numbers.** The 2.7× ordering result is set by the batching run length, not by a driver property. The penalty per switch is the same in both orders: 1.165 − 0.164 = 1.00 ms alternating, and (0.425 − 0.164) × 4 = 1.04 ms batched.
- **Inferred, as a working model.** One model fits the M7 and M8 slow-path numbers:
  - The fast path ends between a working set (regions × area × bytes per pixel) of 15.8 MiB and 17.8 MiB, for both formats, next to the 18 MiB L3.
  - Past that point, time per draw matches bytes divided by about 12,300 to 15,200 MiB/s. Examples: 31.64 MiB in 2.462 ms, 14.06 MiB in 1.022 ms, 17.80 MiB in 1.415 ms.
  - The memory counters measured 13,148 to 14,601 MiB/s of writes.
  - The [memory-counter record](../benchmarks/experiments/anv-imc-ac.md)'s own hypothesis, a rate limit, is not supported by its table. Its bytes-per-draw estimate is.

### Validation and correctness checks

- **Observed.** The validation verdict was the absence of three strings in a log, with layer settings inherited from the caller. Seven of nine inherited settings tested let a build with a seeded hazard print PASS. Among them were a log file, a debug action, report flags, a message filter, layer disables, and a stray `vk_layer_settings.txt`.
- **Observed on this host.** `VK_LAYER_VALIDATE_SYNC` is a name the layer reads (layer 1.4.357), and a seeded hazard is reported. The sync validation claims in the records stand, subject to the inherited settings above.
- **Observed on this host.** 16 of 38 wrong-operation shaders passed all 48 packed-dot comparisons. The surviving shaders saturated after each lane, missed a limit by one, or dropped the accumulator for a zero dot.
- **Measured by the lab.** One output-checked scalar sample took 97.3 µs against a median of 267.9 µs ([timing record](../benchmarks/experiments/packed-dot-timing.md)). The 3.1× packed-to-scalar ratio depends on an unrecorded GPU state. Packed and the add control are equal at about 86 µs, which is a floor that does not depend on `dp4a`.

### Game capture

- **Documented in MangoHud 0.8.4.** The frame logged after each swapchain creation carries the time since boot as its frame time. This likely explains the roughly 35-hour durations that the [DX11 baseline](../benchmarks/baselines/payday3-dx11.md) excluded. The summarizer dropped those frames from every tail metric, so the published tails leave out 11, 4, and 6 real intervals in sessions A, B, and C.
- **Observed in the records.** The three sessions ran ANV 26.2.6 in Steam Runtime 4. The M2 provenance checks covered Sniper. Neither the driver nor the runtime matches anything the lab's provenance checks verified.
- **Observed with stand-ins.**
  - One byte that is not UTF-8 in `/proc` stopped the sampler with no warning.
  - The timeline skipped host intervals in which no frame ended. Those are the stalls it exists to explain.
  - The sampler kept running after its wrapper was killed.

### Tools

- **Observed.** `verify-mesa` printed `Verified` when the library was only initialized. Four cases were reproduced:
  - a manifest pointing at an empty library while another driver drew;
  - a child process under another driver selection;
  - GLX falling back to llvmpipe;
  - an inherited forced GLX vendor.
- **Documented.** Mesa 24.2 removed `LIBGL_DRIVERS_PATH` (docs/relnotes/24.2.0.rst:58 in the pinned tree). In `with-mesa`, only `LD_LIBRARY_PATH` selects the GLX driver.
- **Observed.** The inventory's GL filter dropped the vendor, renderer, and version lines.
- **Observed.** The inventory ran its probes under inherited driver selection without naming it. That is how the profile once recorded 26.2.6.

## What this branch changes

| Area | Change | Effect on earlier results |
| --- | --- | --- |
| All runners | Shared `benchmarks/workloads/common.sh`. Refuse a non-empty output directory, clear inherited layer and driver variables, name each failed check, and record the environment, lab commit, source hashes, and a conditions snapshot with GPU clocks. | Old outputs still summarize. A timed run no longer picks up an inherited layer or driver option. |
| Offscreen `run.sh` | Variant order keyed on the case number. `plan.csv` and `run.sh --plan` show the design. | Same trials, arguments, and log names. Only the variant order changes in the reuse, controlled, and regions modes. |
| Offscreen validation | Settings come from a file the runner writes. A seeded-hazard build must be reported. A salted build proves that the timed draws wrote every checked pixel. | Timed builds are unchanged: byte-identical SPIR-V, and the preprocessed C differs only in argument checks and the new `config,` line. |
| Summarizers | Mode and `INTEL_DEBUG` columns, block means, `--by-position`, a `graphics-cache.csv` summary, `--summary` for pipeline caches, a packed-dot summarizer, and memory-counter estimates. Validation runs before any output. | Every table that the records computed by hand now comes from a script. |
| Packed-dot | Eight new correctness rows. The timed rows keep the original eight as their seed. The timing script refuses reuse, records conditions, and checks that only the packed capture contains `dp4a`. | The timed input buffer is byte-identical. Correctness runs print 96 comparisons instead of 48. |
| Game capture | Swapchain frames repaired from the `elapsed` step. Cut rows skipped. Window FPS counts frames over the window length. The timeline covers every host interval. The sampler survives bad bytes and exits with its wrapper. The session records its environment. | Re-running the DX11 baseline's commands gives different tail metrics and window FPS. The published tables predate the repair. |
| Scripts | `verify-mesa` warns about driver libraries initialized outside the prefix. `with-mesa` guards on the GLX library it checks and exports both ICD variables. Inventory filters and privacy fixes. | Verdicts and exit codes for the lab's prefixes are unchanged. |
| Records | Corrections where the text contradicted the code, the upstream source, or its own arithmetic. | No measured value changed. |

## What stands on verified ground

- **Pins.** All four pins match their tags. The flake lock hash matches the pinned archive. The five manual checksums match Intel's files.
- **Patch.** It applies at the pin and on Mesa main. Its gate covers the 31 PCI IDs of Mesa's Alder Lake platform (S, P, and N) on i915. Mesa main still uses the same heap sizes and the same execbuffer walk, so the work is not moot.
- **Source anchors.** 24 of 25 pinned anchors in the records were exact. This branch corrects the 25th.
- **U2 source facts.** Every source fact behind U2 is correct.
- **Workload validity.** `scene.c` passes validation in every mode on this host, including `--imc` and the graphics-cache path, which the lab never validated.
- **Correctness reference.** The packed-dot CPU reference matches the SPIR-V extension.
- **Statistics.** The summarizers compute the statistics their labels name.

## Needs the lab machine

- Run `tests/run-all.sh` and every `--validate*` mode in the pinned shell. This confirms that layer 1.4.363 honors the runner's settings file and reports the seeded hazard.
- Run the 16-row packed-dot check on both ANV builds.
- Re-run the rows that relied on small differences with the corrected order, sampling GPU frequency. Re-summarize the DX11 sessions with the repaired summarizer.
- Check the boot journal for "Using Transparent Hugepages". Then run the U1 gates above and the U2 decoupling arm.
- Confirm that `verify-mesa` prints no warning on `/run/opengl-driver`, `/run/opengl-driver-32`, and `result-mesa-control`.

[shmem]: https://github.com/zen-kernel/zen-kernel/blob/27ec9933d051d2d3b6ce15ab5776f1c0495f5080/drivers/gpu/drm/i915/gem/i915_gem_shmem.c#L672-L675
[drmgem]: https://github.com/zen-kernel/zen-kernel/blob/27ec9933d051d2d3b6ce15ab5776f1c0495f5080/drivers/gpu/drm/drm_gem.c#L103
[alloc]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_allocator.c#L486
[batch]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/i915/anv_batch_chain.c#L365
[aux]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/common/intel_aux_map.c#L163
[slab]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_slab_bo.c#L338
[csstall]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/genX_cmd_buffer.c#L2181-L2185
