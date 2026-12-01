"""Check complete pipeline trials and summarize their host timings.

With --summary, print the medians over the six trials that the records quote.
"""

import argparse
import csv
import math
import statistics
import sys
from pathlib import Path


def summarize_probe(root, summary):
	# The fresh batches wrote the probed caches, so they must be valid misses too.
	load_batches(root, ("fresh",))
	phases = ("read", "import1", "first1", "same1", "distinct1", "import2",
		  "first2", "same2", "distinct2")
	times = {}
	with (root / "probe.csv").open(newline="") as source:
		for row in csv.DictReader(source):
			key = (int(row["block"]), row["driver"], row["phase"])
			ns = int(row["wall_ns"])
			expect_hit = "" if row["phase"] in ("read", "import1", "import2") else "1"
			if key in times or ns <= 0 or row["app_cache_hit"] != expect_hit:
				raise ValueError(f"Invalid probe record {key}")
			times[key] = ns / 1000

	expected = {(block, driver, phase) for block in range(1, 7)
		    for driver in ("stock", "lab") for phase in phases}
	if times.keys() != expected:
		raise ValueError("Expected six complete import probes per driver")
	writer = csv.writer(sys.stdout)
	if summary:
		# Each block pairs one stock and one lab probe.
		writer.writerow(("phase", "reduction_pct"))
		for phase in phases:
			reductions = [100 * (1 - times[block, "lab", phase] / times[block, "stock", phase])
				      for block in range(1, 7)]
			writer.writerow((phase, f"{statistics.median(reductions):.3f}"))
		return
	writer.writerow(("driver", "phase", "p50_us", "min_us", "max_us"))
	for driver in ("stock", "lab"):
		for phase in phases:
			values = [times[block, driver, phase] for block in range(1, 7)]
			writer.writerow((driver, phase, *(f"{value:.3f}" for value in
					 (statistics.median(values), min(values), max(values)))))


def load_batches(root, caches):
	"""Validate every batch of the given cache states before anything is printed."""
	trials = {}
	with (root / "pipelines.csv").open(newline="") as source:
		for row in csv.DictReader(source):
			key = (int(row["block"]), row["driver"], row["cache"])
			trials.setdefault(key, []).append(row)

	sizes = {}
	with (root / "cache-sizes.csv").open(newline="") as source:
		for row in csv.DictReader(source):
			key = (int(row["block"]), row["driver"], row["cache"])
			if key in sizes:
				raise ValueError(f"Duplicate cache record for {key}")
			sizes[key] = (int(row["initial_bytes"]), int(row["result_bytes"]))

	expected = {(block, driver, cache) for block in range(1, 7)
		    for driver in ("stock", "lab") for cache in caches}
	if trials.keys() != expected or sizes.keys() != expected:
		raise ValueError(f"Expected six {'/'.join(caches)} trials per driver")

	counts = {len(rows) for rows in trials.values()}
	if len(counts) != 1:
		raise ValueError("Expected the same pipeline count in each batch")
	count = counts.pop()
	if count not in (48, 1536):
		raise ValueError(f"Unexpected pipeline count {count}")
	batches = {}
	for key, rows in trials.items():
		variants = [int(row["variant"]) for row in rows]
		if variants not in (list(range(count)), list(range(count - 1, -1, -1))):
			raise ValueError(f"Incomplete or reordered pipeline batch {key}")
		elapsed = [int(row["wall_ns"]) / 1000 for row in rows]
		if any(value <= 0 for value in elapsed):
			raise ValueError(f"Nonpositive pipeline time in {key}")
		block, driver, cache = key
		if any(int(row["feedback_valid"]) != 1 for row in rows):
			raise ValueError(f"Invalid creation feedback in {key}")
		expect_hit = int(cache == "reuse")
		if any(int(row["app_cache_hit"]) != expect_hit for row in rows):
			raise ValueError(f"Expected an application cache {'hit' if expect_hit else 'miss'}"
					 f" for every call in {key}")
		valid = sum(int(row["feedback_valid"]) for row in rows)
		hits = sum(int(row["app_cache_hit"]) for row in rows)
		initial, final = sizes[key]
		if cache == "fresh":
			if initial or final <= 0:
				raise ValueError(f"Invalid fresh cache sizes in {key}")
		elif initial != sizes[block, driver, "fresh"][1]:
			raise ValueError(f"Warm input size differs from fresh output in {key}")
		batches[key] = (elapsed, valid, hits, initial, final)
	return batches


def call_statistics(elapsed):
	"""Return per-call p50 and nearest-rank p99 in microseconds and the total in milliseconds."""
	ordered = sorted(elapsed)
	return statistics.median(elapsed), ordered[math.ceil(0.99 * len(ordered)) - 1], sum(elapsed) / 1000


def summarize(root, summary):
	batches = load_batches(root, ("fresh", "reuse"))
	writer = csv.writer(sys.stdout)
	if summary:
		totals = {}
		writer.writerow(("driver", "cache", "calls", "hits", "p50_us", "p99_us", "total_ms"))
		for driver in ("stock", "lab"):
			for cache in ("fresh", "reuse"):
				trials = [batches[block, driver, cache] for block in range(1, 7)]
				p50, p99, total = zip(*(call_statistics(trial[0]) for trial in trials))
				totals[driver, cache] = total
				writer.writerow((driver, cache, sum(len(trial[0]) for trial in trials),
						 sum(trial[2] for trial in trials),
						 f"{statistics.median(p50):.3f}", f"{statistics.median(p99):.3f}",
						 f"{statistics.median(total):.4f}"))
		writer.writerow(())
		# Each block pairs a fresh and a reuse batch from the same driver.
		writer.writerow(("driver", "fresh_over_reuse"))
		for driver in ("stock", "lab"):
			ratios = [fresh / reuse for fresh, reuse in zip(totals[driver, "fresh"], totals[driver, "reuse"])]
			writer.writerow((driver, f"{statistics.median(ratios):.3f}"))
		return
	writer.writerow(("block", "driver", "cache", "valid", "hits", "first_us",
			 "p50_us", "p99_us", "total_ms", "input_bytes", "output_bytes"))
	for key, (elapsed, valid, hits, initial, final) in batches.items():
		p50, p99, total = call_statistics(elapsed)
		writer.writerow((*key, valid, hits, f"{elapsed[0]:.3f}", f"{p50:.3f}", f"{p99:.3f}",
				 f"{total:.4f}", initial, final))


if __name__ == "__main__":
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("directory", type=Path)
	parser.add_argument("--summary", action="store_true",
			    help="print medians over the six trials instead of one row per trial")
	args = parser.parse_args()
	if (args.directory / "probe.csv").exists():
		summarize_probe(args.directory, args.summary)
	else:
		summarize(args.directory, args.summary)
