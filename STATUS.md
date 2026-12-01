# Project status

## 2026-11-30 UTC · Foundation and first compiler probe

- Created the repository, read-only inventory, pinned Nix environment, 64-bit and 32-bit Mesa outputs, opt-in Mesa module, and per-process driver verification.
- Recorded the Alder Lake-P GT2 PCI revision, i915 topology, active firmware, graphics packages, and available telemetry. Read graphics and kernel module wiring in the local NixOS config.
- Found a Vulkan environment override that selected Mesa 26.2.6. Verified native system Vulkan and GLX under Mesa 26.3.1. The pinned full Mesa packages match the system store paths for both widths.
- Indexed Intel reference manuals, Linux and Mesa sources, and other upstream projects. Saved five targeted Tiger Lake PRM volumes and the Alder Lake errata PDF with text extracts in ignored local directories. Mapped Mesa paths and the i915/Xe probe and scheduling paths.
- Compiled the validated signed packed dot shader on both ANV builds and captured a SIMD8 `dp4a`. This verified instruction selection for the test. No driver patch, GPU dispatch, or performance comparison was required for this question.
- Traced one historical i915 fence regression and verified its fix in the matching upstream Zen tag. Recorded a local HDMI hotplug polling event and the Intel ADL051 erratum separately. The active kernel does not include Xe.

## Verification scope

Flake evaluation, opt-in module evaluation, pinned dev shell, baseline package realization, native driver loader checks, i915 topology query, and the SPIR-V compiler probe ran locally. The Intel-only Mesa packages, debug build, and separate kernel are development outputs. The experimental Mesa dry run required custom compilation. No experimental build or boot was used for these baseline results.

At the time, Steam pressure-vessel, 32-bit application loads, EGL, wider execution correctness, performance, memory speed and interleave, and game-specific shader paths remained open. M2 later verified pressure-vessel and 32-bit loading for the probes, and M1 and M6 to M8 measured performance.

## Packed-dot execution check

- Both local ANV builds passed 48 output comparisons against a scalar CPU reference. The test covers signed, unsigned, and mixed inputs with and without saturating accumulation. The GPU ran one dispatch of eight single-invocation workgroups per driver.
- This closes the initial execution check for the selected cases. It does not replace CTS or establish throughput. See [correctness results](benchmarks/experiments/packed-dot-correctness.md).

## Packed-dot timing baseline

M1 is complete. The signed packed recurrence took about 85–86 µs at the median. The equivalent scalar recurrence took about 268 µs. All output checks passed. The packed shader ran faster in all 24 paired blocks. Assembly confirmed distinct arithmetic paths. This result supports native lowering for this workload. It does not establish peak instruction throughput. See the [timing report](benchmarks/experiments/packed-dot-timing.md).

## Vulkan driver provenance

M2 is complete. The native i386 probe and both Sniper probes selected the matching system ANV 26.3.1 libraries for PCI 8086:46a6. Sniper's i386 device draw check passed. These results cover the probes and selected runtime. Verify actual driver and device selection for each game. See the [provenance report](benchmarks/experiments/vulkan-driver-provenance.md).

## Intel-only Mesa control

M3 is complete. The 64-bit lab package built from the pinned Mesa 26.3.1 source with the ANV and Iris drivers. The package disables the Gallium VA frontend because the selected drivers do not support it. The loader checks and all 48 packed-dot output checks passed. Use the ignored `result-mesa-control` link for a patch comparison. See the [build report](reports/mesa-intel-control.md).

## Native scenes and Steam capture

M4 is in progress. The native Vulkan cube and GLX gears baselines each ran three times per Mesa output with 800×600 requested windows. The actual processes loaded the intended libraries. Both scenes held about 60 FPS, and their per-run p99 ranges overlapped. See the [native baseline](benchmarks/baselines/native-scenes.md).

A separate Sniper cube run verified the [game capture wrapper](benchmarks/workloads/proton-scene/) with 180 frame intervals and the system ANV adapter. PAYDAY 3 is a candidate, but no unattended game replay was confirmed. The game scene and fresh versus reused game-run cache comparison are still open.
A dedicated [PAYDAY 3 DX11 capture](benchmarks/workloads/proton-scene/README.md#payday-3-dx11-co-op-capture) now logs per-frame timing, selected host metrics and DXVK provenance with normal caches. The Sniper smoke test and three DX11 captures passed. The third capture also verified process and DRM render-engine telemetry. See the [mixed-session baseline](benchmarks/baselines/payday3-dx11.md). The captures used different startup settings and unmarked phases. A controlled game-scene comparison remains open.
The capture now samples the active game every 250 ms, records the busiest threads and I/O counters, and writes an aligned slow-frame timeline. Validation uses a Sniper cube and a host process fixture. The next game capture will verify the new sampler under Proton.

## Headless pipeline cache

M5 is complete. Both ANV 26.3.1 builds reported hits for every reused application-cache pipeline and no hits for the fresh batches. The median paired reduction in creation time was about 56–57× across the 48-call ascending batches. The first call remained the slowest with the variants reversed. The sample dispatches passed the CPU checks. See the [headless cache baseline](benchmarks/experiments/pipeline-cache.md).

## ANV first shader allocation

The first pipeline cache hit maps an ANV shader buffer on the lab's i915 system. An isolated Mesa patch reduced its first chunk from 2 MiB to 256 KiB. First-hit medians fell from 363.8 to 58.8 µs and from 299.3 to 58.1 µs with driver order reversed. All 1,536 variants passed output checks in the growth test, and median paired fresh batch time changed by +0.2%. The patch remains experimental. Use the [experiment report](benchmarks/experiments/anv-first-shader-buffer.md) for scope and reproduction.

## Offscreen ANV baseline

M6 is complete. Both headless GPU timing runs measured about 0.098 ms at 720p with no shader iterations and 1.200 ms with 128 dependent iterations. The resolution sweep confirmed a separate per-pixel cost. All pixel checks and the separate Vulkan synchronization validation run passed. A three-scene VKMark pilot also ran on the same verified ANV output. See the [graphics baselines](benchmarks/experiments/anv-offscreen-baseline.md).

## ANV render traffic

M7 is complete. At 720p, eight texture fetches took 0.300 ms with a 2048-square texture and 0.179 ms with a 256-square texture. At 1080p, the 16-byte target took about 2.47 ms with or without a clear. A 16-byte 720p draw remained fast even inside the same 1080p allocation. All pixel checks and separate Vulkan synchronization validation passed. See the [traffic results](benchmarks/experiments/anv-render-traffic.md).

## Battery synchronization probe

M8 is in progress. Narrowing attachment synchronization and grouping four draws reduced emitted stall and render-target flush commands. The 1080p medians still ranged from 2.46 to 2.71 ms per draw with overlapping block ranges. All pixel and synchronization checks passed. The unprivileged memory-controller counter open returned EACCES. See the [battery results](benchmarks/experiments/anv-render-sync-battery.md).

The [AC memory-counter capture](benchmarks/experiments/anv-imc-ac.md) found similar aggregate write rates at 720p and 1080p. Estimated added writes per draw rose from 2.9–4.8 MiB to 27.9–31.8 MiB. All pixel checks passed. The mechanism and peak bandwidth remain unknown.

The [AC target reuse sweep](benchmarks/experiments/anv-target-reuse.md) measured 0.173 ms at 720p with one target and 1.022 ms when rotating among three targets. The ranges overlapped at 1080p. All pixel checks and the separate Vulkan synchronization validation passed.

The [fixed-allocation test](benchmarks/experiments/anv-target-reuse-controlled.md) held three images allocated. At 720p, one active image took 0.217 ms per draw and two active images took 0.922 ms. The result rules out allocation count alone. All 147 trials and the separate synchronization validation passed.

The [region and ordering tests](benchmarks/experiments/anv-target-regions.md) reproduced the 720p penalty within one image, with CCS disabled, and with a fixed render area. Grouping four independent draws per region reduced the median block mean from 1.165 to 0.425 ms. All 735 measured trials passed their pixel checks.

The [cached graphics confirmation](benchmarks/experiments/anv-graphics-cache-first-use.md) reproduced the first shader-heap allocation cost in graphics. First hit fell from 361.7 to 64.4 µs in 12 confirmation pairs. The [Mesa development plan](reports/mesa-adl-development-plan.md) covers the patch and regression gates.

The [i915 submission probe](benchmarks/experiments/anv-i915-submit-allocations.md) measured about twice the CPU submission wall time for eight draws with 512 unused Vulkan allocations. The kernel list grew by only 16 objects. U2 targets repeated ANV memory-object traversal while preserving the object set.

## Independent review · 2026-12-01 UTC

An [independent review](reports/independent-review.md) of commit 5bf7972 ran on a host without the target GPU. It checked code, records, and upstream source claims. Nothing on that host is a lab result.

- U1 needs gates that the current plan lacks. A sub-2 MiB first chunk cannot be huge-page backed on i915, and every extra heap buffer enters every execbuffer (documented). The candidate's 3.8% slower scalar median was not explained.
- The U2 experiment changed allocations and kernel objects together, and part of the added time is inside the ioctl (inferred). It needs an arm that varies one without the other.
- In the M8 sweeps the variant order followed the size, and the synchronization probe's timed groups all began with a broad barrier. The rows argued from small differences need a rerun. The 5 to 8 times gaps stand.
- The PAYDAY 3 tail metrics leave out the frame after each swapchain change, and the sessions ran ANV 26.2.6 in Steam Runtime 4.
- The tooling now refuses reused output directories, clears and records inherited driver and layer variables, records the lab commit and GPU clocks, checks validation with a seeded hazard, salts the validation draws, and tests the packed-dot saturation limits. `tests/run-all.sh` checks the tooling without a GPU. The timed command streams and inputs are unchanged.

## Next work

Run `tests/run-all.sh` and every `--validate*` mode on the lab machine. Run the 16-row packed-dot check on both ANV builds. Then rerun the order-sensitive M8 rows and re-summarize the DX11 sessions, as the [review](reports/independent-review.md) lists.

Confirm the ordering effect with sustained, cycle-aligned runs and sample GPU frequency. Then inspect dependencies and attachment formats in a reproducible native workload for a legal optimization. No ANV patch is justified by the synchronization data. Advance U1 through the chunk-size and graphics growth gates. For U2, time ANV memory-object traversal before prototyping its cache. M4 remains open for a repeatable Proton game scene.
