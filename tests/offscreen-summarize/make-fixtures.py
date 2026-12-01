"""Write offscreen runner outputs with hand-computable timings for the summary tests.

Rows follow the order of run.sh, submit.sh, graphics-cache.sh and imc.py at commit 5bf7972.
A frame time is 100 us times the case number, plus 2 us for each block after the first,
plus 30 us for frames 1, 5, 9, 13 and 17. Synchronization groups add the 30 us to group 1.
"""

import sys
from pathlib import Path


SETUP = ("Linux 7.3.5-zen1\ndriver=/nix/store/fixture-mesa\nmode={mode}\nINTEL_DEBUG={intel_debug}\n"
	 "2026-11-30T00:00:00Z\n0.10 0.10 0.10 1/100 100\n/sys/class/power_supply/AC0/online 1\n")
# Scene arguments as run.sh lists them: target words, not target bytes.
ARITHMETIC = ((640, 360, 0), (1280, 720, 0), (1920, 1080, 0), (1280, 720, 32), (1280, 720, 128))
TRAFFIC = ((1280, 720, 1, 1, 2048), (1280, 720, 4, 1, 2048), (1280, 720, 8, 1, 2048), (1280, 720, 8, 1, 256),
	   (1920, 1080, 0, 1, 256), (1920, 1080, 0, 2, 256), (1920, 1080, 0, 4, 256), (1280, 720, 0, 4, 256))
SWEEP = tuple((width, height, 0, 4, 256) for width, height in
	      ((1280, 720), (1440, 810), (1536, 864), (1600, 900), (1664, 936), (1792, 1008), (1920, 1080)))
CONTROLLED = tuple((width, height, 0, 4, 256) for width, height in
		   ((960, 540), (1120, 630), (1200, 675), (1280, 720), (1360, 765), (1440, 810), (1920, 1080)))
REGIONS = ((960, 540, 0, 4, 256), (1120, 630, 0, 4, 256), (1280, 720, 0, 4, 256), (1440, 810, 0, 4, 256),
	   (1120, 630, 0, 2, 256), (1280, 720, 0, 2, 256), (1440, 810, 0, 2, 256))


def variants(mode, block, index):
	"""Return the variants of one trial position in the order run.sh runs them."""
	if mode == "--traffic-sweep-reuse":
		return (3, 1) if (block + index) % 2 else (1, 3)
	if mode == "--traffic-sweep-reuse-controlled" or mode.startswith("--traffic-regions"):
		order = (block + index - 1) % 3
		result = (1 + order, 1 + (order + 1) % 3, 1 + (order + 2) % 3)
		return result[::-1] if block % 2 == 0 else result
	return (None,)


def write_frames(out, mode, intel_debug=""):
	out.mkdir()
	(out / "setup.txt").write_text(SETUP.format(mode=mode, intel_debug=intel_debug))
	header = "block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns"
	cases = TRAFFIC
	if mode == "arithmetic":
		header, cases = "block,width,height,iterations,frame,gpu_ns", ARITHMETIC
	elif mode.startswith("--traffic-sweep"):
		cases = CONTROLLED if mode == "--traffic-sweep-reuse-controlled" else SWEEP
	elif mode.startswith("--traffic-regions"):
		cases = REGIONS
	if mode.startswith("--traffic-sweep-reuse"):
		header += ",targets"
	if mode.startswith("--traffic-regions"):
		header += ",region_case"
	# Case numbers follow the summary: run.sh case order, then ascending variant.
	numbers = {}
	for case in cases:
		for variant in sorted(variants(mode, 1, 0), key=str):
			numbers[case, variant] = len(numbers) + 1
	lines = [header]
	for block in range(1, len(cases) + 1):
		for index in range(len(cases)):
			case = cases[(index + block - 1) % len(cases)]
			printed = case if len(case) == 3 else (*case[:3], 4 * case[3], case[4])
			for variant in variants(mode, block, index):
				for frame in range(1, 21):
					value = 100_000 * numbers[case, variant] + 2_000 * (block - 1) + 30_000 * (frame % 4 == 1)
					suffix = "" if variant is None else f",{variant}"
					lines.append(",".join(map(str, (block, *printed, frame))) + f",{value:.3f}{suffix}")
	(out / "frames.csv").write_text("\n".join(lines) + "\n")


def write_sync(out):
	out.mkdir()
	(out / "setup.txt").write_text(SETUP.format(mode="--sync-probe", intel_debug=""))
	scopes = ("broad", "color", "grouped")
	sizes = ((1280, 720), (1920, 1080))
	lines = ["block,width,height,scope,group,gpu_ns_per_draw"]
	for block in range(1, 4):
		for number, (width, height) in enumerate(sizes):
			for index in range(3):
				scope = scopes[(index + block - 1) % 3]
				base = 100_000 * (3 * number + scopes.index(scope) + 1)
				for group in range(1, 7):
					value = base + 2_000 * (block - 1) + 30_000 * (group == 1)
					lines.append(f"{block},{width},{height},{scope},{group},{value:.3f}")
	(out / "frames.csv").write_text("\n".join(lines) + "\n")


def write_graphics_cache(out):
	out.mkdir()
	(out / "setup.txt").write_text("Linux 7.3.5-zen1\n2026-11-30T00:00:00Z\nCpus_allowed_list:\t2\n"
				       "control=/nix/store/fixture-control\ncandidate=/nix/store/fixture-candidate\n")
	lines = ["block,driver,call,wall_ns,app_cache_hit"]
	for block in range(1, 13):
		control = 300_000 + 10_000 * block
		times = {("control", 1): control, ("candidate", 1): control // 4 if block <= 6 else control // 5,
			 ("control", 2): 4_000, ("candidate", 2): 3_000 if block <= 10 else 5_000}
		for driver in ("control", "candidate") if block % 2 else ("candidate", "control"):
			for call in (1, 2):
				lines.append(f"{block},{driver},{call},{times[driver, call]},1")
	(out / "graphics-cache.csv").write_text("\n".join(lines) + "\n")


def write_submit(out):
	out.mkdir()
	(out / "setup.txt").write_text("Linux 7.3.5-zen1\n2026-11-30T00:00:00Z\ndriver=/nix/store/fixture-mesa\n")
	counts = (0, 128, 512)
	lines = ["block,unused_allocations,batch_size,sample,cpu_ns,wall_ns,complete_ns"]
	for block in range(1, 7):
		for index in range(3):
			count = counts[(block - 1 + index) % 3]
			for sample in range(128):
				batch = 8 if sample % 2 else 1
				cpu = 10_000 + 1_000 * counts.index(count) + 100 * (batch == 8) + 10 * block
				wall = cpu + 300
				complete = wall + 40_000
				if (block, count, sample) == (2, 128, 33):
					cpu = 0
				if (block, count, sample) == (3, 0, 102):
					cpu = wall + 1
				lines.append(f"{block},{count},{batch},{sample},{cpu},{wall},{complete}")
	(out / "submit.csv").write_text("\n".join(lines) + "\n")


def write_imc(out):
	"""Write the rates of the anv-imc-ac.md table with 0.2 s intervals and 2 s windows."""
	out.mkdir()
	origin = 1_000_000_000_000
	# Phase, read MiB/s, write MiB/s, draws, window ns. The 1080p windows give 434.413 and
	# 417.896 draws/s, which the record rounds to 434 and 418.
	phases = (("idle-1", 2042, 405, 0, 2_000_000_000), ("720p-1", 1790, 14601, 9818, 2_000_000_000),
		  ("1080p-1", 1844, 13779, 869, 2_000_400_000), ("idle-2", 1330, 319, 0, 2_000_000_000),
		  ("1080p-2", 1935, 13594, 836, 2_000_500_000), ("720p-2", 2112, 13148, 5314, 2_000_000_000),
		  ("idle-3", 2832, 1944, 0, 2_000_000_000))
	windows = ["phase,start_ns,end_ns,draws"]
	for number, (phase, _, _, draws, length) in enumerate(phases):
		start = origin + 50_000_000 + 2_400_000_000 * number
		windows.append(f"{phase},{start},{start + length},{draws}")
	lines = []
	for interval in range(1, 85):
		# Phase n holds intervals 12n + 2 to 12n + 9. The others carry 9999 MiB per controller.
		# One idle-1 sample ran half the interval and one sample between phases was not counted.
		number, offset = divmod(interval - 2, 12)
		rates = phases[number][1:3] if interval >= 2 and offset < 8 else (99_990, 99_990)
		for controller in "01":
			for direction, rate in zip(("read", "write"), rates):
				event = f"uncore_imc_free_running_{controller}/data_{direction}/"
				value, running = f"{rate / 10:.2f}", "200000000;100.00"
				if (interval, controller, direction) == (4, "1", "write"):
					value, running = "99999.00", "100000000;50.00"
				if (interval, controller, direction) == (11, "0", "read"):
					value, running = "<not counted>", "0;0.00"
				lines.append(f"{0.2 * interval:.9f};{value};MiB;{event};{running};;")
	(out / "imc.csv").write_text("\n".join(lines) + "\n")
	(out / "windows.csv").write_text("\n".join(windows) + "\n")
	(out / "anchor-ns").write_text(f"{origin}\n")


if __name__ == "__main__":
	root = Path(sys.argv[1])
	root.mkdir(exist_ok=True)
	for mode in ("arithmetic", "--traffic", "--traffic-sweep", "--traffic-sweep-reuse",
		     "--traffic-sweep-reuse-controlled", "--traffic-regions", "--traffic-regions-batched"):
		write_frames(root / mode.removeprefix("--"), mode)
	write_frames(root / "traffic-regions-noccs", "--traffic-regions-noccs", "noccs")
	write_sync(root / "sync-probe")
	write_graphics_cache(root / "graphics-cache")
	write_submit(root / "submit")
	write_imc(root / "imc")
