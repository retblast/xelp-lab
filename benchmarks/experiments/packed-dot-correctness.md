# Packed integer dot execution check

The test asks whether ANV produces the correct result for six packed SPIR-V operations on Alder Lake-P GT2. Any mismatch with the CPU reference fails the test.

The shader dispatches eight single-invocation workgroups. Each workgroup reads two packed words and an accumulator from a storage buffer. It writes signed, unsigned, and mixed dot products, with and without saturating accumulation. The input cases cover zero, distinct lane values, signed byte boundaries, and accumulators at signed or unsigned limits. The CPU decodes each lane and calculates the sum and saturation with 64-bit arithmetic. A compute-to-host memory barrier and a fence precede the comparison.

| Driver | Device | Result |
| --- | --- | --- |
| ANV Mesa 26.3.1 | 8086:46a6 | 48 of 48 matched |
| ANV Mesa 26.2.6 | 8086:46a6 | 48 of 48 matched |

The test checks only the chosen inputs. It does not measure elapsed GPU time. A larger, output-checked workload is needed to distinguish instruction throughput from launch cost.

The results above used the first eight rows of the case table. Those rows cannot detect saturation applied after each lane instead of once at the end, a sum one past a saturation limit, or a zero dot that discards the accumulator. The checked-in test now has 16 rows and 96 comparisons, and the run prints `PASS: 96 packed dot results match the CPU reference`. The added rows have not run on the lab GPU yet. See the [independent review](../../reports/independent-review.md).

Run in the pinned development shell. The runner validates SPIR-V before it submits work.

```sh
benchmarks/workloads/packed-dot/run.sh \
  /run/opengl-driver/share/vulkan/icd.d/intel_icd.x86_64.json --execute
```

See the [SPIR-V integer dot extension](https://github.khronos.org/SPIRV-Registry/extensions/KHR/SPV_KHR_integer_dot_product.html) for the operand and saturation rules.
