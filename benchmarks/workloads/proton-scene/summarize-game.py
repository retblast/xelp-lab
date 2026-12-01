"""Summarize a MangoHud frame log, including optional elapsed-time windows."""

import argparse
import bisect
import csv
import math
import os
import statistics
import sys
from pathlib import Path


def frames(path):
	"""Return [elapsed ns, frame ms, repaired, segment start ns] for each frame record.

	Rows that are not complete frame records are skipped. A repeated header starts another
	logging segment, joined after the previous one. A frame time longer than the log takes
	the elapsed step from the previous record of its segment.
	"""
	with path.open(newline="", errors="replace") as source:
		lines = source.readlines()
	# MangoHud ends each record with a newline. A last line without one was cut off.
	skipped = 0 if not lines or lines[-1].endswith("\n") else 1
	rows = csv.reader(lines[:len(lines) - skipped])
	for header in rows:
		if {"frametime", "elapsed"} <= set(header):
			break
	else:
		raise ValueError("Missing MangoHud frame columns")
	frame, elapsed = header.index("frametime"), header.index("elapsed")
	samples, segments, start = [], 1, 0
	for row in rows:
		if row == header:
			# MangoHud appended another log to this file. Its elapsed restarts at zero.
			segments += 1
			skipped += 1
			start = samples[-1][0] if samples else 0
			continue
		if len(row) != len(header):
			skipped += 1
			continue
		try:
			samples.append([start + int(row[elapsed]), float(row[frame]), False, start])
		except ValueError:
			skipped += 1
	if len(samples) < 2 or any(a[0] >= b[0] for a, b in zip(samples, samples[1:])):
		raise ValueError("Need two or more strictly ordered frame samples")
	# The record after a swapchain creation carries the time since boot as its frame time.
	clip_ms = samples[-1][0] / 1e6
	for previous, sample in zip(samples, samples[1:]):
		if sample[1] > clip_ms and previous[3] == sample[3]:
			sample[1], sample[2] = (sample[0] - previous[0]) / 1e6, True
	repaired = sum(sample[2] for sample in samples)
	if skipped:
		print(f"{path.name}: skipped {skipped} rows that are not complete frame records", file=sys.stderr)
	if segments > 1:
		print(f"{path.name}: joined {segments} logging segments; the time between them is not in the log",
		      file=sys.stderr)
	if repaired:
		print(f"{path.name}: replaced {repaired} frame times longer than the log with the elapsed step",
		      file=sys.stderr)
	return samples


def summary(samples, begin, end):
	window = [sample for sample in samples if begin <= sample[0] / 1e9 <= end]
	if len(window) < 2:
		raise ValueError(f"Window {begin:g} to {end:g} contains fewer than two frames")
	clip_ms = samples[-1][0] / 1e6
	values = sorted(frame for _, frame, _, _ in window if math.isfinite(frame) and 0 < frame <= clip_ms)
	if not values:
		raise ValueError("Window contains no plausible frame intervals")
	count = len(values)
	slowest = values[-math.ceil(count / 100):]
	# Count frames that end in the window and divide by the window clipped to the log.
	first, last = max(begin, samples[0][0] / 1e9), min(end, samples[-1][0] / 1e9)
	fps = sum(first < stamp / 1e9 <= last for stamp, _, _, _ in window) / (last - first)
	return (f"{begin:g}", f"{end:g}", len(window), len(window) - count,
		f"{fps:.2f}", f"{1000 / statistics.mean(slowest):.2f}",
		*(f"{values[math.ceil(count * q) - 1]:.2f}" for q in (0.50, 0.95, 0.99)),
		sum(frame > 50 for frame in values), sum(frame > 100 for frame in values),
		sum(repaired for _, _, repaired, _ in window))


def timeline(writer, samples, log, directory):
	with (directory / "frame-anchors.csv").open(newline="") as source:
		anchor = next((row for row in csv.DictReader(source) if row["frame_log"] == log.name), None)
	if anchor is None:
		raise ValueError(f"No clock anchor for {log.name}")
	with (directory / "telemetry.csv").open(newline="") as source:
		reader = csv.DictReader(source)
		host = list(reader)
	# MangoHud's elapsed runs on CLOCK_MONOTONIC_RAW. Older sessions recorded CLOCK_MONOTONIC only.
	if anchor.get("monotonic_raw_minus_unix_ns") and "monotonic_raw_ns" in reader.fieldnames:
		clock, offset = "monotonic_raw_ns", "monotonic_raw_minus_unix_ns"
	else:
		clock, offset = "monotonic_ns", "monotonic_minus_unix_ns"
	# The anchor dates the logging segment that holds its elapsed value.
	anchored = int(anchor["frame_elapsed_ns"])
	segment = next((begin for stamp, _, _, begin in samples if stamp - begin == anchored), samples[0][3])
	origin = int(anchor["mtime_unix_ns"]) + int(anchor[offset]) - anchored - segment
	aligned = [sample for sample in samples if sample[3] == segment]
	if len(aligned) < len(samples):
		print(f"{log.name}: {len(samples) - len(aligned)} frames in other logging segments are not aligned",
		      file=sys.stderr)
	stamps = [int(row[clock]) for row in host]
	buckets = {}
	clip_ms = samples[-1][0] / 1e6
	for elapsed, frame, repaired, _ in aligned:
		stamp = origin + elapsed
		index = bisect.bisect_left(stamps, stamp)
		if 0 < index < len(stamps):
			buckets.setdefault(index, []).append((frame, repaired))
	outside = len(aligned) - sum(len(entries) for entries in buckets.values())
	if outside:
		print(f"{log.name}: {outside} frames fell outside the sampled range", file=sys.stderr)

	writer.writerow(("start_s", "end_s", "frames", "invalid_frames", "over_50_ms", "over_100_ms",
			 "worst_ms", "render_busy_pct", "game_cpu_cores", "gpu_actual_mhz",
			 "package_millic", "top_threads", "major_faults", "storage_read_bytes", "sample_cost_us",
			 "repaired_frames"))
	# Emit every host interval that overlaps the log, including intervals without frames.
	log_start, log_end = origin + segment, origin + aligned[-1][0]
	for index in range(1, len(stamps)):
		a, b = host[index - 1:index + 1]
		start, end = stamps[index - 1:index + 1]
		if end <= log_start or start >= log_end:
			continue
		entries = buckets.get(index, [])
		values = [frame for frame, _ in entries]
		duration = end - start
		valid = [value for value in values if math.isfinite(value) and 0 < value <= clip_ms]
		cpu, busy, faults, storage = "", "", "", ""
		if duration > 0 and a["game_pid"] and a["game_pid"] == b["game_pid"]:
			ticks = sum(int(b[key]) - int(a[key]) for key in ("game_user_ticks", "game_system_ticks"))
			if ticks >= 0:
				cpu = f"{ticks * 1e9 / duration / os.sysconf('SC_CLK_TCK'):.2f}"
			if a["drm_client_ids"] and a["drm_client_ids"] == b["drm_client_ids"]:
				render = int(b["drm_render_ns"]) - int(a["drm_render_ns"])
				if render >= 0:
					busy = f"{100 * render / duration:.1f}"
			if a["game_major_faults"] and b["game_major_faults"]:
				faults = max(0, int(b["game_major_faults"]) - int(a["game_major_faults"]))
			if a["game_storage_read_bytes"] and b["game_storage_read_bytes"]:
				storage = max(0, int(b["game_storage_read_bytes"]) - int(a["game_storage_read_bytes"]))
		writer.writerow((f"{(start - origin) / 1e9:.3f}", f"{(end - origin) / 1e9:.3f}",
				 len(values), len(values) - len(valid), sum(value > 50 for value in valid),
				 sum(value > 100 for value in valid), f"{max(valid):.2f}" if valid else "",
				 busy, cpu, b["gpu_actual_mhz"], b["package_millic"],
				 b["top_threads"], faults, storage, b["sample_cost_us"],
				 sum(repaired for _, repaired in entries)))


if __name__ == "__main__":
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("log", type=Path)
	mode = parser.add_mutually_exclusive_group()
	mode.add_argument("--window", type=float, nargs=2, action="append", metavar=("START", "END"))
	mode.add_argument("--timeline", type=Path, metavar="SESSION_DIR")
	args = parser.parse_args()
	samples = frames(args.log)
	writer = csv.writer(sys.stdout)
	if args.timeline:
		timeline(writer, samples, args.log, args.timeline)
	else:
		writer.writerow(("start_s", "end_s", "frames", "invalid_intervals", "logged_fps",
				 "valid_1pct_low_fps", "p50_ms", "p95_ms", "p99_ms", "over_50_ms", "over_100_ms",
				 "repaired_intervals"))
		for begin, end in args.window or [(0, samples[-1][0] / 1e9)]:
			writer.writerow(summary(samples, begin, end))
