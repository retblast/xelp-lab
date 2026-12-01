"""Sample host and PAYDAY 3 telemetry without privileges or game hooks."""

import csv
import json
import os
import re
import sys
import time
from pathlib import Path


def read(path):
	try:
		return path.read_text(errors="replace").strip()
	except OSError:
		return ""


def game_process():
	executable = "payday3-win64-shipping.exe"
	for process in Path("/proc").iterdir():
		if not process.name.isdecimal():
			continue
		try:
			if process.stat().st_uid != os.getuid():
				continue
			if read(process / "comm").lower().startswith("payday3-win64"):
				return process
			# Wine can rename the main thread after the game starts.
			argv0 = (process / "cmdline").read_bytes().split(b"\0", 1)[0]
			name = os.fsdecode(argv0).replace("\\", "/").rsplit("/", 1)[-1].lower()
			if name == executable or Path(os.readlink(process / "exe")).name.lower() == executable:
				return process
		except OSError:
			continue
	return None


def render_time(process):
	clients = {}
	try:
		fds = list((process / "fd").iterdir())
	except OSError:
		return "", ""
	for fd in fds:
		try:
			if not os.readlink(fd).startswith("/dev/dri/"):
				continue
		except OSError:
			continue
		info = read(process / "fdinfo" / fd.name)
		client = re.search(r"^drm-client-id:\s*(\d+)", info, re.M)
		render = re.search(r"^drm-engine-render:\s*(\d+) ns", info, re.M)
		if client and render:
			clients[client[1]] = int(render[1])
	return (sum(clients.values()), "+".join(sorted(clients))) if clients else ("", "")


def process_stat(path):
	return read(path).rpartition(")")[2].split()


def sample_threads(process, previous):
	"""Track CPU ticks per thread and report the three largest deltas."""
	current = {}
	active = []
	try:
		tasks = list((process / "task").iterdir())
	except OSError:
		return current, active
	for thread in tasks:
		fields = process_stat(thread / "stat")
		if len(fields) < 20:
			continue
		key = (thread.name, fields[19])
		ticks = int(fields[11]) + int(fields[12])
		current[key] = ticks
		delta = ticks - previous.get(key, ticks)
		if delta > 0:
			active.append((delta, thread))
	active.sort(key=lambda entry: entry[0], reverse=True)
	return current, [(thread.name, read(thread / "comm"), delta) for delta, thread in active[:3]]


def frame_anchors(directory, anchored, writer):
	"""Pair MangoHud elapsed time with the matching file-write clock."""
	for path in directory.glob("*.csv"):
		if path.name in anchored or path.name.endswith("_summary.csv"):
			continue
		try:
			with path.open("rb") as log:
				before = os.fstat(log.fileno())
				head = log.read(4096)
				log.seek(max(0, before.st_size - 4096))
				tail = log.read()
				after = os.fstat(log.fileno())
			if before.st_mtime_ns != after.st_mtime_ns or before.st_size != after.st_size:
				continue
			if not tail.endswith(b"\n"):
				continue
			# Find the elapsed column by name in the header, as the summarizers do.
			header = next((names for names in (line.split(b",") for line in head.split(b"\n")[:-1])
				       if b"frametime" in names and b"elapsed" in names), None)
			if header is None:
				continue
			fields = tail.splitlines()[-1].split(b",")
			column = header.index(b"elapsed")
			if len(fields) != len(header) or not fields[column].isdigit():
				continue
			# mtime is realtime. Convert with the current clock offsets.
			# MangoHud's elapsed runs on CLOCK_MONOTONIC_RAW.
			wall = time.time_ns()
			mono = time.monotonic_ns()
			raw = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
			writer.writerow((path.name, before.st_mtime_ns, int(fields[column]), mono - wall, raw - wall))
			anchored.add(path.name)
		except OSError:
			continue


def capture_settings(out):
	steamapps = Path.home() / ".local/share/Steam/steamapps"
	compat = Path(os.getenv("STEAM_COMPAT_DATA_PATH") or steamapps / "compatdata/1272080")
	build = re.search(r'"buildid"\s+"(\d+)"', read(steamapps / "appmanifest_1272080.acf"))
	root = compat / "pfx/drive_c/users/steamuser/AppData/Local/PAYDAY3/Saved/Config"
	allowed = re.compile(r"(?:sg\.\w+|ResolutionSize[XY]|FullscreenMode|FrameRateLimit|bUseVSync|"
			     r"Upscaler|UpscalingMode|UpscalingSharpness|ScreenPercentage|bUseDynamicResolution)"
			     r"=[a-zA-Z0-9_.+-]+")
	with (out / "settings.txt").open("w") as log:
		if build:
			print(f"steam_buildid={build[1]}", file=log)
		for path in root.glob("*/GameUserSettings.ini"):
			for line in read(path).splitlines():
				if allowed.fullmatch(line.strip()):
					print(line.strip(), file=log)


def main(out):
	parent = os.getppid()
	capture_settings(out)
	drm = Path("/sys/class/drm")
	card = next((p for p in sorted(drm.glob("card*")) if p.name[4:].isdigit()
		     and read(p / "device/vendor") == "0x8086" and (p / "gt_act_freq_mhz").exists()), None)
	hwmon = next((p for p in Path("/sys/class/hwmon").glob("hwmon*")
		      if read(p / "name") == "coretemp"), None)
	thermal = next((p.with_name(p.name.replace("_label", "_input"))
			for p in hwmon.glob("temp*_label") if read(p).startswith("Package id")), None) if hwmon else None
	power = Path("/sys/class/power_supply")
	ac = sorted(power.glob("*/online"))
	battery = next((p for p in power.glob("BAT*")), None)
	energy = Path("/sys/class/powercap/intel-rapl:0/energy_uj")
	allowed_maps = re.compile(r"(?:libvulkan_intel\.so|libMangoHud\.so|(?:d3d11|dxgi|d3d12core)\.dll)$", re.I)
	process = None
	started = None
	mappings = set()
	next_maps = 0
	previous_threads = {}
	anchored = set()
	with (out / "telemetry.csv").open("w", newline="", buffering=1) as log, \
	     (out / "frame-anchors.csv").open("w", newline="", buffering=1) as anchors:
		writer = csv.writer(log)
		anchor_writer = csv.writer(anchors)
		anchor_writer.writerow(("frame_log", "mtime_unix_ns", "frame_elapsed_ns", "monotonic_minus_unix_ns",
					"monotonic_raw_minus_unix_ns"))
		writer.writerow(("unix_ns", "monotonic_ns", "game_pid", "game_user_ticks", "game_system_ticks",
				 "game_rss_pages", "drm_render_ns", "gpu_actual_mhz", "gpu_requested_mhz",
				 "package_millic", "package_energy_uj", "ac_online", "battery_power_uw",
				 "mem_available_kib", "cpu_total_ticks", "cpu_idle_ticks",
				 "drm_client_ids", "top_threads", "game_major_faults",
				 "game_storage_read_bytes", "sample_cost_us", "monotonic_raw_ns"))
		# A new parent means the wrapper is gone.
		while os.getppid() == parent:
			now = time.monotonic_ns()
			game = []
			try:
				wall = time.time_ns()
				raw = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
				game = process_stat(process / "stat") if process else []
				# A different start time means the PID now belongs to another process.
				if process is None or len(game) <= 21 or game[19] != started:
					try:
						process = game_process()
					except OSError:
						process = None
					previous_threads = {}
					game = process_stat(process / "stat") if process else []
					started = game[19] if len(game) > 21 else None
				threads = []
				render_ns, clients = "", ""
				storage = None
				if len(game) > 21:
					previous_threads, threads = sample_threads(process, previous_threads)
					render_ns, clients = render_time(process)
					storage = re.search(r"^read_bytes:\s*(\d+)$", read(process / "io"), re.M)
				else:
					game = []
				if process and now >= next_maps:
					next_maps = now + 10_000_000_000
					for line in read(process / "maps").splitlines():
						fields = line.split(maxsplit=5)
						if len(fields) == 6 and allowed_maps.search(fields[-1]) and fields[-1] not in mappings:
							mappings.add(fields[-1])
							with (out / "driver-maps.txt").open("a") as maps:
								print(fields[-1], file=maps)
				system = [int(tick) for tick in read(Path("/proc/stat")).splitlines()[0].split()[1:9]]
				memory = re.search(r"^MemAvailable:\s*(\d+)", read(Path("/proc/meminfo")), re.M)
				sample = (wall, now, process.name if game else "",
						 game[11] if game else "", game[12] if game else "", game[21] if game else "",
						 render_ns,
						 read(card / "gt_act_freq_mhz") if card else "",
						 read(card / "gt_cur_freq_mhz") if card else "", read(thermal) if thermal else "",
						 read(energy), max((read(p) for p in ac), default=""),
						 read(battery / "power_now") if battery else "", memory[1] if memory else "",
						 sum(system), sum(system[3:5]), clients, json.dumps(threads),
						 game[9] if game else "", storage[1] if storage else "")
				frame_anchors(out / "frames", anchored, anchor_writer)
				elapsed = time.monotonic_ns() - now
				writer.writerow((*sample, elapsed // 1000, raw))
			except Exception as error:
				# Report and skip one failed sample. Keep sampling.
				print(f"monotonic_ns={now} sample skipped: {error!r}", file=sys.stderr)
			time.sleep(max(0, (0.25 if game else 1) - (time.monotonic_ns() - now) / 1e9))


if __name__ == "__main__":
	main(Path(sys.argv[1]))
