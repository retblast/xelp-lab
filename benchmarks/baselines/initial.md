# Initial baseline · 2026-11-30 UTC

Target: 8086:46a6 rev 0c. Kernel: 7.3.5-zen1 with i915. See [hardware profile](../../hardware/capabilities.md) for platform, memory, and firmware.

| Probe | Result |
| --- | --- |
| Default Vulkan discovery | Inherited VK_DRIVER_FILES selected ANV Mesa 26.2.6. Loader debug output named its absolute ICD and driver library. |
| System native Vulkan | The launch wrapper selected the Intel ICD under the 64-bit system driver prefix. The trace matched dynamic linker initialization of its ANV 26.3.1 library. |
| System native GLX | The trace matched the system Mesa 26.3.1 GLX vendor library. GLX reported an accelerated ADL GT2 renderer. |
| Negative control | The verifier rejected a process that ran without initializing ANV. |
| Shader integer dot reporting | Both ANV versions reported the feature and acceleration for signed, unsigned, and mixed packed 4×8-bit inputs. Both reported acceleration for the corresponding accumulating-saturating packed cases. The ordinary unpacked signed and unsigned 8-bit fields reported false. |
| Compiler proof | Both ANV versions produced one SIMD8 `dp4a` for the checked-in signed packed SPIR-V shader. The case compiled without dispatch. |
| 32-bit presence | Nix realized the pinned 32-bit Mesa output. The system prefix points at that same store path. 32-bit process loading was unverified when this baseline was recorded. The [driver provenance report](../experiments/vulkan-driver-provenance.md) later verified a native 32-bit probe. |

The full local reports and assembly captures are excluded from Git. The acceleration flags describe operations under the [Vulkan specification](https://docs.vulkan.org/refpages/latest/refpages/source/VkPhysicalDeviceShaderIntegerDotProductProperties.html). They do not measure application or pipeline performance.

Available host tools include vulkaninfo, glxinfo, vkcube, strace, and intel_gpu_top. An unprivileged device listing recognized the ADL-P render node. A live OA stream, CTS run, and hardware time series remain untested. The pinned shell adds C and SPIR-V development tools. Use the [measurement protocol](../README.md) before comparing performance.
