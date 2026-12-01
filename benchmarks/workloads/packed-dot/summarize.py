"""Check 12 complete packed-dot timing blocks and summarize their GPU intervals."""

import csv
import math
import statistics
import sys
from pathlib import Path


def main(root):
	variants = ("packed", "scalar", "control")
	blocks = range(1, 13)
	samples = {}
	clocks = set()
	with (root / "timestamps.csv").open(newline="") as source:
		for row in csv.DictReader(source):
			key = int(row["block"]), row["variant"]
			workload = tuple(int(row[name]) for name in ("invocations", "local_size", "iterations"))
			value = float(row["gpu_ns"])
			if (key in samples or row["variant"] not in variants or workload != (32768, 32, 64)
			    or not math.isfinite(value) or value <= 0):
				raise ValueError(f"Invalid timing record {key}")
			clocks.add((row["timestamp_bits"], row["timestamp_period_ns"]))
			samples[key] = value / 1000

	if samples.keys() != {(block, variant) for block in blocks for variant in variants}:
		raise ValueError("Expected 12 complete blocks of packed, scalar and control samples")
	if len(clocks) != 1:
		raise ValueError("Expected the same timestamp clock in every sample")

	writer = csv.writer(sys.stdout)
	writer.writerow(("variant", "p50_us", "min_us", "max_us"))
	for variant in variants:
		values = [samples[block, variant] for block in blocks]
		writer.writerow((variant, *(f"{value:.3f}" for value in
				 (statistics.median(values), min(values), max(values)))))
	writer.writerow(())
	# Each block runs all three variants, so the ratios pair samples from one block.
	faster = sum(samples[block, "packed"] < samples[block, "scalar"] for block in blocks)
	scalar = statistics.median([samples[block, "scalar"] / samples[block, "packed"] for block in blocks])
	control = statistics.median([samples[block, "packed"] / samples[block, "control"] for block in blocks])
	writer.writerow(("blocks", "packed_faster_blocks", "median_scalar_over_packed",
			 "median_packed_over_control"))
	writer.writerow((len(blocks), faster, f"{scalar:.3f}", f"{control:.3f}"))


if __name__ == "__main__":
	main(Path(sys.argv[1]))
