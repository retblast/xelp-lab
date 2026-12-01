# Packed signed dot product on ANV

**Question.** Does ANV emit the native packed dot instruction for explicit,
data-dependent SPIR-V on the lab's Alder Lake GT2? If the captured Intel
assembly contains only an arithmetic expansion, the native emission
hypothesis fails for this shader and driver build.

**Evidence.** Vulkan distinguishes four packed 8-bit inputs in a 32-bit
integer from an unpacked 8-bit vector. Its acceleration property describes
the implementation of that operation. A performance claim for a complete
shader requires separate timing. SPIR-V defines signed packed
`OpSDot` and its required capabilities. [Khronos Vulkan properties][props]
[SPIR-V integer dot product, rev. 3][spv]

## Experiment and result

On 2026-11-29 local time, both ANV builds identified the device as Intel
Iris Xe Graphics (ADL GT2), PCI `8086:46a6`. Each run selected one 64-bit
Intel ICD explicitly. The checked-in shader loads two signed 32-bit words
from a storage buffer, computes one packed dot and stores the output. Each
word holds four signed 8-bit lanes. The memory inputs keep the compiler from
replacing the arithmetic with a constant. The workgroup has one invocation.
SPIRV-Tools assembled and validated the shader for Vulkan 1.3. The tool
used the [pipeline executable properties extension, rev. 1][executables]
to retrieve the compiled NIR and GEN assembly. It issued no dispatch and
disabled the Mesa disk shader cache.

| ANV driver report | Selection | Final NIR | GEN assembly |
| --- | --- | --- | --- |
| Mesa 26.2.6 | Intel manifest discovered by the default `vulkaninfo`, then passed explicitly to the probe | `sdot_4x8_iadd` | One `dp4a (8)` |
| Mesa 26.3.1 | Intel manifest from `/run/opengl-driver` | `sdot_4x8_iadd` | One `dp4a (8)` |

The same instruction appeared in both final captures:

```text
dp4a (8) r3:d r1<0>:d r2:d r3<1>:d {$0.dst}
```

**Disposition.** ANV generated native `DP4A` for this shader on both local
builds. This rules out a blanket absence of native packed signed dot lowering.
The historical XeSS workload has no captured shader, so its path remains
unknown. Execution correctness for selected cases is tracked in the [execution check](../../benchmarks/experiments/packed-dot-correctness.md). The
[timing baseline](../../benchmarks/experiments/packed-dot-timing.md) measured
GPU time for one output-checked dependent workload in packed,
scalar-equivalent and add-control forms. Peak instruction throughput and game
performance remain unmeasured. See the [Mesa source trace](../source-map/mesa.md)
for the generation gates and a prior saturating destination-type fix.

## Reproduce

Run from the repository root. To test another build, pass that build's
Intel manifest. Use the first output line to check the driver and device
reported by Vulkan.

```bash
nix develop -j 2 --cores 2 -c ./benchmarks/workloads/packed-dot/run.sh \
  /run/opengl-driver/share/vulkan/icd.d/intel_icd.x86_64.json
```

The script exits with a failure if it cannot capture `dp4a` in GEN assembly.
A different ANV version can change the names of its internal representations
or its disassembly format. Read the printed capture if this assertion fails.

## Next decision

Run a small set of packed signed, unsigned, mixed, and saturating CTS cases
before changing lowering. The
[timing baseline](../../benchmarks/experiments/packed-dot-timing.md)
completed the packed and scalar-equivalent timestamp comparison and recorded
final SIMD width and instructions, but not register use or spills. Also
capture one reproducible upscaler workload and identify its actual shader
path. Pursue a compiler patch only if the selected code path shows a
repeatable inefficiency.

[props]: https://docs.vulkan.org/refpages/latest/refpages/source/VkPhysicalDeviceShaderIntegerDotProductProperties.html
[spv]: https://github.khronos.org/SPIRV-Registry/extensions/KHR/SPV_KHR_integer_dot_product.html
[executables]: https://docs.vulkan.org/refpages/latest/refpages/source/VK_KHR_pipeline_executable_properties.html
