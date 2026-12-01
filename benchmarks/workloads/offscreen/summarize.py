"""Summarize offscreen workload timings with one independent sample per block."""

import argparse
import csv
import math
import statistics
import sys
from pathlib import Path


GRAPHICS_CACHE = ["block", "driver", "call", "wall_ns", "app_cache_hit"]
SYNC = ["block", "width", "height", "scope", "group", "gpu_ns_per_draw"]


def read_setup(path):
	"""Return the mode and INTEL_DEBUG values that run.sh wrote to setup.txt beside path."""
	setup = path.with_name("setup.txt")
	if not setup.is_file():
		raise ValueError(f"Missing {setup}: the summary reads the mode and INTEL_DEBUG lines "
				 "of the run from it")
	lines = setup.read_text().splitlines()
	settings = {}
	for key in ("mode", "INTEL_DEBUG"):
		settings[key] = next((line.removeprefix(f"{key}=") for line in lines if line.startswith(f"{key}=")), None)
	# run.sh at commit 635f3b5 had only the arithmetic mode and wrote neither line.
	if settings["mode"] is None and settings["INTEL_DEBUG"] is None and any(line.startswith("driver=") for line in lines):
		return "arithmetic", "unrecorded"
	for key, value in settings.items():
		if value is None:
			raise ValueError(f"{setup} has no {key}= line")
	return settings["mode"], settings["INTEL_DEBUG"]


def check_columns(path, header, mode, columns):
	"""Reject a table whose header differs from the one run.sh writes in mode."""
	if header != columns:
		raise ValueError(f"{path} has columns {','.join(header) or 'none'}, "
				 f"but mode {mode} writes {','.join(columns)}")


def describe(fields, case):
	"""Return a case as the name=value pairs of its columns."""
	return " ".join(f"{name}={value}" for name, value in zip(fields, case))


def summarize_sync(rows, mode, intel_debug):
	batches = {}
	for row in rows:
		key = int(row["width"]), int(row["height"]), row["scope"], int(row["block"])
		samples = batches.setdefault(key, [])
		value = float(row["gpu_ns_per_draw"])
		if int(row["group"]) != len(samples) + 1 or not math.isfinite(value) or value <= 0:
			raise ValueError(f"Invalid draw sample for {key}")
		samples.append(value / 1_000_000)

	cases = ((1280, 720), (1920, 1080))
	scopes = ("broad", "color", "grouped")
	expected = {(*case, scope, block) for case in cases for scope in scopes for block in range(1, 4)}
	if batches.keys() != expected or any(len(samples) != 6 for samples in batches.values()):
		raise ValueError("Expected three blocks of six groups for each synchronization case")

	writer = csv.writer(sys.stdout)
	writer.writerow(("mode", "intel_debug", "width", "height", "scope", "p50_ms", "min_block_p50_ms",
			 "max_block_p50_ms", "median_block_mean_ms", "min_block_mean_ms", "max_block_mean_ms"))
	for case in cases:
		for scope in scopes:
			runs = [batches[(*case, scope, block)] for block in range(1, 4)]
			medians = [statistics.median(values) for values in runs]
			means = [statistics.fmean(values) for values in runs]
			writer.writerow((mode, intel_debug, *case, scope, *(f"{value:.6f}" for value in
					 (statistics.median(medians), min(medians), max(medians),
					  statistics.median(means), min(means), max(means)))))


def summarize_graphics_cache(path, rows):
	blocks = range(1, 13)
	drivers = ("control", "candidate")
	times = {}
	for row in rows:
		key = int(row["block"]), row["driver"], int(row["call"])
		where = f"{path}: block {key[0]} {key[1]} call {key[2]}"
		if key[0] not in blocks or key[1] not in drivers or key[2] not in (1, 2):
			raise ValueError(f"{where}: expected blocks 1-12, drivers control and candidate, "
					 "and calls 1 and 2")
		if key in times:
			raise ValueError(f"{where}: expected one row, found a second")
		if row["app_cache_hit"] != "1":
			raise ValueError(f"{where}: expected app_cache_hit 1, found {row['app_cache_hit']}")
		wall = int(row["wall_ns"])
		if wall <= 0:
			raise ValueError(f"{where}: expected a positive wall_ns, found {wall}")
		times[key] = wall / 1000
	for key in ((block, driver, call) for block in blocks for driver in drivers for call in (1, 2)):
		if key not in times:
			raise ValueError(f"{path}: block {key[0]} {key[1]} call {key[2]} is missing; "
					 "expected 12 blocks with both drivers and calls 1 and 2")

	writer = csv.writer(sys.stdout)
	writer.writerow(("call", "control_p50_us", "control_min_us", "control_max_us",
			 "candidate_p50_us", "candidate_min_us", "candidate_max_us",
			 "median_paired_reduction_pct", "candidate_faster_blocks"))
	# Each block pairs one control and one candidate process.
	for call in (1, 2):
		control, candidate = ([times[block, driver, call] for block in blocks] for driver in drivers)
		reductions = [1 - new / old for old, new in zip(control, candidate)]
		writer.writerow((call, *(f"{value:.3f}" for values in (control, candidate)
				   for value in (statistics.median(values), min(values), max(values))),
				 f"{100 * statistics.median(reductions):.2f}",
				 sum(new < old for old, new in zip(control, candidate))))


def main(path, positions=None):
	batches = {}
	with path.open(newline="") as source:
		rows = csv.DictReader(source)
		header = rows.fieldnames or []
		if header == GRAPHICS_CACHE:
			if positions:
				raise ValueError("--by-position applies only to tables with a frame column")
			summarize_graphics_cache(path, rows)
			return
		mode, intel_debug = read_setup(path)
		if mode == "--sync-probe":
			if positions:
				raise ValueError("--by-position applies only to tables with a frame column")
			check_columns(path, header, mode, SYNC)
			summarize_sync(rows, mode, intel_debug)
			return
		controlled_reuse = mode == "--traffic-sweep-reuse-controlled"
		regions = ("--traffic-regions", "--traffic-regions-noccs", "--traffic-regions-fixed-area",
			   "--traffic-regions-batched")
		if mode in ("--traffic-sweep", "--traffic-sweep-fixed", "--traffic-sweep-reuse",
			    "--traffic-sweep-reuse-controlled"):
			fields = ("width", "height", "fetches", "target_bytes", "texture_side")
			sizes = ((1280, 720), (1440, 810), (1536, 864), (1600, 900),
				 (1664, 936), (1792, 1008), (1920, 1080))
			if controlled_reuse:
				sizes = ((960, 540), (1120, 630), (1200, 675), (1280, 720),
					 (1360, 765), (1440, 810), (1920, 1080))
			cases = tuple((width, height, 0, 16, 256) for width, height in sizes)
		elif mode in regions:
			fields = ("width", "height", "fetches", "target_bytes", "texture_side")
			cases = tuple((width, height, 0, size, 256)
				      for width, height, size in ((960, 540, 16), (1120, 630, 16),
				      (1280, 720, 16), (1440, 810, 16), (1120, 630, 8),
				      (1280, 720, 8), (1440, 810, 8)))
		elif mode in ("--traffic", "--traffic-discard"):
			fields = ("width", "height", "fetches", "target_bytes", "texture_side")
			cases = ((1280, 720, 1, 4, 2048), (1280, 720, 4, 4, 2048),
				 (1280, 720, 8, 4, 2048), (1280, 720, 8, 4, 256),
				 (1920, 1080, 0, 4, 256), (1920, 1080, 0, 8, 256),
				 (1920, 1080, 0, 16, 256), (1280, 720, 0, 16, 256))
		elif mode == "arithmetic":
			fields = ("width", "height", "iterations")
			cases = ((640, 360, 0), (1280, 720, 0), (1920, 1080, 0),
				 (1280, 720, 32), (1280, 720, 128))
		else:
			raise ValueError(f"{path.with_name('setup.txt')} names mode {mode}, "
					 "which writes no frame table")
		block_count = len(cases)
		columns = ["block", *fields, "frame", "gpu_ns"]
		if mode.startswith("--traffic-sweep-reuse"):
			fields = (*fields, "targets")
			columns.append("targets")
			target_counts = (1, 2, 3) if controlled_reuse else (1, 3)
			cases = tuple((*case, count) for case in cases for count in target_counts)
		if mode in regions:
			fields = (*fields, "region_case")
			columns.append("region_case")
			cases = tuple((*case, variant) for case in cases for variant in (1, 2, 3))
		check_columns(path, header, mode, columns)
		blocks = range(1, block_count + 1)
		expected = {(*case, block) for case in cases for block in blocks}
		for row in rows:
			case = tuple(int(row[name]) for name in fields)
			block = int(row["block"])
			if (*case, block) not in expected:
				raise ValueError(f"{path} has {describe(fields, case)} in block {block}, "
						 f"which mode {mode} does not run")
			samples = batches.setdefault((*case, block), [])
			frame = int(row["frame"])
			value = float(row["gpu_ns"])
			if frame != len(samples) + 1:
				raise ValueError(f"{path}: {describe(fields, case)} block {block}: "
						 f"expected frame {len(samples) + 1}, found frame {frame}")
			if not math.isfinite(value) or value <= 0:
				raise ValueError(f"{path}: {describe(fields, case)} block {block} frame {frame}: "
						 f"expected a positive gpu_ns, found {row['gpu_ns']}")
			samples.append(value / 1_000_000)

	for case in cases:
		for block in blocks:
			count = len(batches.get((*case, block), ()))
			if count != 20:
				raise ValueError(f"{path}: {describe(fields, case)} block {block}: "
						 f"expected 20 frames, found {count}")

	writer = csv.writer(sys.stdout)
	if positions:
		# Position P covers frames P, P + N, P + 2N and so on within each block.
		writer.writerow(("mode", "intel_debug", *fields, "position", "p50_ms",
				 "min_block_p50_ms", "max_block_p50_ms"))
		for case in cases:
			for position in range(positions):
				medians = [statistics.median(batches[(*case, block)][position::positions])
					   for block in blocks]
				summary = statistics.median(medians), min(medians), max(medians)
				writer.writerow((mode, intel_debug, *case, position + 1,
						 *(f"{value:.6f}" for value in summary)))
		return
	writer.writerow(("mode", "intel_debug", *fields, "p50_ms", "min_block_p50_ms",
			 "max_block_p50_ms", "median_block_p95_ms", "median_block_mean_ms",
			 "min_block_mean_ms", "max_block_mean_ms"))
	for case in cases:
		runs = [sorted(batches[(*case, block)]) for block in blocks]
		medians = [statistics.median(values) for values in runs]
		p95 = [values[math.ceil(0.95 * len(values)) - 1] for values in runs]
		means = [statistics.fmean(values) for values in runs]
		summary = (statistics.median(medians), min(medians), max(medians), statistics.median(p95),
			   statistics.median(means), min(means), max(means))
		writer.writerow((mode, intel_debug, *case, *(f"{value:.6f}" for value in summary)))


if __name__ == "__main__":
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("table", type=Path, metavar="CSV",
			    help="frames.csv from run.sh with setup.txt beside it, or graphics-cache.csv")
	parser.add_argument("--by-position", type=int, metavar="N",
			    help="report each case at every frame position modulo N, from 1 to 20, instead")
	args = parser.parse_args()
	if args.by_position is not None and not 1 <= args.by_position <= 20:
		parser.error("--by-position N must be between 1 and 20")
	try:
		main(args.table, args.by_position)
	except ValueError as error:
		sys.exit(str(error))
