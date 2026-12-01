# Initial hardware and driver profile

Collected 2026-11-30 UTC using unprivileged probes. The full inventory stays in the ignored system-profile directory.

| Item | Observed |
| --- | --- |
| CPU | Core i5-12500H. Linux exposed 12 online logical CPUs and one thread per reported core. |
| GPU | Intel Alder Lake-P GT2, Xe-LP, PCI 8086:46a6 revision 0c, subsystem 1043:13e3. Active kernel driver i915. |
| GPU topology | The i915 topology query returned one slice mask, five enabled subslices and 80 enabled execution units. |
| Memory | 24 GiB installed from EDAC reports of 8 GiB and 16 GiB DDR4. Linux exposed 24,289,720 KiB. Speed and controller interleave mode remain unknown. |
| NixOS | 26.11.20261121.2786a2a. Nixpkgs 2786a2a72088ecf32aea5b3ec52099e6a7cff78f. Nix 2.35.6. |
| Kernel | 7.3.5-zen1. i915 is a module. CONFIG_DRM_XE is unset. |
| OpenGL | GLX identified accelerated ADL GT2. Mesa 26.3.1 exposed OpenGL 4.6 core and compatibility and OpenGL ES 3.2. |
| Vulkan | Inherited VK_DRIVER_FILES selected ANV 26.2.6. An explicit system ICD and dynamic-linker trace verified ANV 26.3.1. Both system graphics prefixes exist for 64-bit and 32-bit. |
| GPU frequency | i915 reported range 100–1300 MHz, RP1 300 MHz. These are reported limits and a reference value, separate from sustained frequency. |
| Display | DRM reported eDP-1 and HDMI-A-1 connected. Xwayland reported active modes of 1920x1200 at 59.96 Hz and 2560x1600 at 59.94 Hz respectively. Physical timing was not independently measured. |
| Telemetry | i915 and power PMUs were visible. Access to specific OA streams and RAPL data must be checked before use. |
| Local Proton markers | Experimental 11.0 dated 2026-11-12, Proton 10.0-4b, and Proton 9.0-4f. These markers do not identify the runtime used by a game. |
| Unresolved | DIMM controller interleave, DIMM speed, Steam Runtime 4 container driver provenance, and DXVK/VKD3D builds of other games. [Sniper probes](../benchmarks/experiments/vulkan-driver-provenance.md) verified the system Mesa 26.3.1 drivers inside Sniper. The [PAYDAY 3 baseline](../benchmarks/baselines/payday3-dx11.md) recorded that game's DXVK build and showed it running ANV 26.2.6 in Steam Runtime 4. |

No hardware throughput or sustained thermal conclusion follows from feature flags or instantaneous sysfs values. The Vulkan capability matrix and compile evidence are in the benchmark and research notes.
