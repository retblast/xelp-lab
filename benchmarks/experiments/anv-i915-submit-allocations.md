# ANV i915 submission cost from live allocations

## Hypothesis and controls

The i915 backend adds every live Vulkan memory allocation to its relocation-free
execbuffer object list. It resolves slab children to their parent and deduplicates
objects as it goes. CPU time can therefore grow with allocation count even if
the submitted rendering does not use the memory and the kernel object list grows
much less. If the unused allocations did not change submission time or the
object list, this workload would not support prioritizing the path.

The verified Mesa 26.3.1 ANV control ran on Alder Lake GT2 PCI 8086:46a6,
Linux 7.3.5-zen1, AC power, balanced profile and CPU 2. The benchmark
reuses eight primary command buffers, each rendering to the same 320×180
area of one 1920×1080 target with explicit color access barriers
(`benchmarks/workloads/offscreen/scene.c` lines 272 and 373–375 at commit
5bf7972). Each sample submits all eight
buffers either separately or as one chained batch, then waits on one fence.
Only the last buffer changes the shader result from the preflight. Readback
after the loop checks all 57,600 final pixels against a CPU reference.

The workload holds 0, 128 or 512 extra 4 KiB buffers and their separate
Vulkan allocations alive during submission. No draw or dependency references
them. The test excludes their allocation time. Six independent trials rotate
allocation counts and alternate the two submit modes within each trial.
Each trial discards 16 warmup samples and records 64 samples per mode.
CPU time measures the calling thread. Wall time measures the submit calls.
Completion time includes the fence wait. Strace and validation run separately.

## Results

Medians of the six trial medians, in microseconds per group of eight draws.

| Unused Vulkan allocations | Separate submits, CPU | Batched submit, CPU | Separate submits, wall | Batched submit, wall |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 27.58 | 5.44 | 27.76 | 5.63 |
| 128 | 36.22 | 6.64 | 36.41 | 6.84 |
| 512 | 55.11 | 9.20 | 55.32 | 9.39 |

With 512 unused allocations, separate submission wall time was about twice
the zero-allocation result. Trial medians ranged from 27.60 to 27.96 µs
for zero allocations and 55.05 to 55.77 µs for 512. The batched ranges
were 5.60–5.81 and 9.30–9.65 µs. An earlier pilot showed the same ordering
and about the same ratio. Two short samples in the confirmation reported
zero thread CPU time. They are included in the CPU summary. Wall time
is the primary result.

Completion medians were 273.4 and 292.4 µs for separate submits at zero
and 512 allocations. Batched medians were 163.1 and 163.6 µs. The
completion result includes fence wakeups and does not report GPU-only time
or predict application FPS. In a further repeat, separate-submit wall
time was 27.88 versus 55.35 µs, but zero-allocation completion time
rose to 819 µs. Treat completion timing as sensitive to run conditions.

The separate traces recorded 648 timed-loop and warmup execbuffer calls in
each run, plus three setup and readback calls. Each loop execbuffer listed
14 GEM objects with zero spare allocations and 30 with 512. The count was
decoded from bytes 8–11 of the ioctl request structure on this x86-64 host.
This agrees with ANV's slab-parent deduplication: 512 extra Vulkan memory
objects increased the kernel list by only 16 objects. A traced execbuffer
median rose from 7 to 9 µs. Traced wall times cannot isolate how much of the
untraced overhead is in the kernel.

Source observations at Mesa 26.3.1 commit
`fec8830e9c94b1d67f3d8469467d5529fb2978cd`:

- `setup_execbuf_for_cmd_buffers` loops over `device->memory_objects`
  for each execbuffer. Its comment cites descriptor indexing updates and
  sparse resources. `anv_execbuf_add_bo` normalizes to the real BO and
  deduplicates afterward. [i915 execbuffer builder][i915]
- `anv_queue_submit_cmd_buffers_locked` chains compatible command buffers.
  `anv_queue_submit` holds `device->mutex` over that path. Allocation
  and free update the memory list under the same mutex. [Submit path][submit]
  [Memory lifetime][memory]
- `drm_i915_gem_execbuffer2` places `buffer_count` after the 64-bit
  object pointer. [Pinned i915 UAPI][uapi]

All 18 timed trials and both traced runs passed the distinct final output
check. Khronos synchronization validation passed with both submission
modes. The probe shows a repeatable driver-side scaling opportunity.
It does not establish overhead in a game, and omitting allocations would
require separate proof of correct late descriptor and sparse binding behavior.

## Reproduce

```sh
out=benchmarks/experiments/local/submit-repro
mkdir -p "$out"
# Set VK_ADD_LAYER_PATH to the pinned Khronos validation manifest directory.
nix develop -j 1 --cores 2 -c taskset -c 2 \
  benchmarks/workloads/offscreen/submit.sh result-mesa-control "$out"
nix develop -j 1 --cores 2 -c python3 \
  benchmarks/workloads/offscreen/summarize-submit.py "$out/submit.csv"
```

[i915]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/i915/anv_batch_chain.c#L385
[submit]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_batch_chain.c#L1520
[memory]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/anv_device.c#L2089
[uapi]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/include/drm-uapi/i915_drm.h#L1385
