# Alder Lake graphics errata and kernel workarounds

## Intel specification update

[12th Generation Intel Core Processor Specification Update](https://edc.intel.com/output/DownloadPdfDocument?id=11788), Intel, document 682436 revision 041, 2026-10-01. The local PDF has SHA-256 `fd9a1a7765d25aef72bf5883b9524f8652e4af5d088b033a01b4d0fd598a02a7`. Its 75 pages and the text extracted with `pdftotext -layout` are under `research/references/local/` as `intel-682436-r041.pdf` and `intel-682436-r041.txt`. The layout extract preserves the summary table columns. Page numbers below are printed page numbers.

| Entry | Intel evidence | Applicability and confidence |
| --- | --- | --- |
| ADL051 | Summary p. 21, detail p. 53. Intel reports that some high-bandwidth graphics workloads can hang when asynchronous compute is enabled. The H/P column reads “No Fix.” The detail mentions a possible feature disable in a driver release. | Documented hardware erratum for the laptop's H/P processor line. Linux queue patterns that trigger it, the Linux workaround, and local reproduction remain unknown. The Windows release cited by Intel does not establish behavior for ANV or i915. |
| ADL054 | Summary p. 22, heading and detail pp. 54–55. Intel describes idle display flicker associated with low system agent voltage and lists a possible BIOS workaround. The H/P column reads “Fixed.” | Documented historical erratum. The table defines “Fixed” to include hardware, firmware, or software changes. There is no observation of this symptom on the laptop. |

## Linux source evidence

The following entries are code observations from the [Zen i915 render engine workaround table](https://github.com/zen-kernel/zen-kernel/blob/27ec9933d051d2d3b6ce15ab5776f1c0495f5080/drivers/gpu/drm/i915/gt/intel_workarounds.c#L2279). The source proves that the driver applies these settings on Alder Lake-P. The complete hardware failure modes are unknown from this source.

| Workaround | Applicable path |
| --- | --- |
| `Wa_1606700617`, `Wa_22010271021` and `Wa_14010826681` | Alder Lake-P and other listed Gen12 platforms set the fixed-function DOP clock gate disable field. |
| `Wa_1606931601` | Alder Lake-P and related Gen12 platforms enable the early-read disable field. |
| `Wa_14010919138` | Alder Lake-P and related Gen12 platforms set the tessellation DOP gate disable field. |
| `Wa_1406941453` | Alder Lake-P and related Gen12 platforms enable the small PL field of the sampler mode register. |
| `Wa_1409804808` and `Wa_14010229206` | Alder Lake-P and other listed Gen12 platforms set the push constant dereference hold disable and TDL push disable fields. |
| `Wa_1607297627` | Alder Lake-P, Rocket Lake and Tiger Lake set render-ring power state controls. The comment records conflicting stepping scopes for Tiger Lake and Rocket Lake and the driver's rationale for the broad scope there. |

Keep these workarounds in place during baseline and performance studies.
