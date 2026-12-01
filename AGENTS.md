# XeLP Lab engineering instructions

The target is Alder Lake-P GT2, PCI `8086:46a6` rev `0c`, with i915. Check `/sys/class/drm/card*/device/{vendor,device,revision}` first. On any other host, limit work to sources, documents, analysis, and `tests/`, and record nothing as observed or measured.

Read STATUS.md and use ROADMAP.md to select the next investigation. Then read what the task touches:

| Task | Read first |
| --- | --- |
| Time or compare anything | benchmarks/README.md and the newest record for that workload in benchmarks/experiments/ |
| Build or select a Mesa | nix/README.md, reports/mesa-intel-control.md |
| Write or change a patch | patches/README.md, reports/mesa-adl-development-plan.md |
| Cite hardware behavior | hardware/, research/errata/README.md, research/references/index.md |
| Read driver or kernel source | research/source-map/, upstream/README.md |
| Run a Steam runtime or a game | benchmarks/workloads/proton-scene/README.md |
| Plan a kernel boot | reports/kernel-recovery.md |

- Use primary sources. Record revision, scope, and exact code or document location.
- Mark claims as observed, measured, documented, inferred, hypothesized, or unknown. Distinguish a related platform from the target PCI ID and stepping.
- Keep the installed system read-only. Use per-process Mesa selection and verify the actual loaded driver. Obtain explicit approval for privileged, system-wide, or disruptive operations. Preserve a known-good boot entry. Never bypass workarounds, fabricate capabilities, or change firmware, clocks, voltages, thermal safeguards, or undocumented registers.
- When the loaded driver is not the build you intended, stop and record the mismatch at the top of STATUS.md.
- Establish a baseline, state a falsifier, change one variable, check correctness, and quantify repeatability before claiming a speedup.
- Produce every reported number with a checked-in script and give the command in the record. Extend the summarizer before reporting a new statistic.
- Record source and patch revisions, the lab commit, build settings, workload, driver path, and conditions. Preserve negative results.
- After changing a workload, runner, summarizer, or script, run `tests/run-all.sh` and add a check for the defect you fixed.
- Keep raw host data, large documents, captures, build outputs, and upstream checkouts out of Git. Review samples before publishing. Do not submit patches or publish findings without approval.
- At session end, update STATUS.md to the present state, with a link for each result. Use `git grep` to find other documents that state a fact the session changed, and correct them.
