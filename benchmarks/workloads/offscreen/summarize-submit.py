"""Summarize independently started trials of the ANV submission probe."""

import csv
import statistics
import sys
from pathlib import Path


counts = (0, 128, 512)
batches = (1, 8)
trials = range(1, 7)
fields = ("cpu_ns", "wall_ns", "complete_ns")
blocks = {}
zero_cpu_samples = 0
cpu_above_wall_samples = 0
with Path(sys.argv[1]).open(newline="") as source:
	for row in csv.DictReader(source):
		unused, batch, block, sample = (int(row[key]) for key in
						("unused_allocations", "batch_size", "block", "sample"))
		where = f"Block {block} sample {sample}"
		if block not in trials or unused not in counts or batch not in batches:
			raise ValueError(f"{where}: expected block 1-6 with 0, 128 or 512 unused allocations "
					 f"and batch size 1 or 8, found block {block} with {unused} unused "
					 f"allocations and batch size {batch}")
		samples = blocks.setdefault((unused, batch, block), [])
		index = 2 * len(samples) + (batch == 8)
		cpu, wall, complete = values = tuple(int(row[key]) for key in fields)
		if sample != index:
			raise ValueError(f"{where}: expected sample {index} for {unused} unused allocations "
					 f"and batch size {batch}, found sample {sample}")
		if cpu < 0:
			raise ValueError(f"{where}: expected a nonnegative cpu_ns, found {cpu}")
		if wall <= 0:
			raise ValueError(f"{where}: expected a positive wall_ns, found {wall}")
		if complete < wall:
			raise ValueError(f"{where}: expected complete_ns of at least wall_ns {wall}, "
					 f"found {complete}")
		samples.append(values)
		zero_cpu_samples += cpu == 0
		# The CPU clock reads nest inside the wall clock reads, so this counts clock disagreement.
		cpu_above_wall_samples += cpu > wall

for count in counts:
	for batch in batches:
		for block in trials:
			found = len(blocks.get((count, batch, block), ()))
			if found != 64:
				raise ValueError(f"Block {block} with {count} unused allocations and batch size "
						 f"{batch}: expected 64 samples, found {found}")

if zero_cpu_samples:
	print(f"CPU clock reported zero for {zero_cpu_samples} samples", file=sys.stderr)
if cpu_above_wall_samples:
	print(f"CPU time exceeded wall time for {cpu_above_wall_samples} samples", file=sys.stderr)

writer = csv.writer(sys.stdout)
writer.writerow(("unused_allocations", "batch_size", "cpu_us", "cpu_min_us", "cpu_max_us",
		 "wall_us", "wall_min_us", "wall_max_us", "complete_us", "complete_min_us", "complete_max_us"))
for count in counts:
	for batch in batches:
		medians = [tuple(statistics.median(v) for v in zip(*blocks[count, batch, block]))
			   for block in trials]
		summary = [metric(values) / 1000 for values in zip(*medians)
			   for metric in (statistics.median, min, max)]
		writer.writerow((count, batch, *(f"{value:.3f}" for value in summary)))
