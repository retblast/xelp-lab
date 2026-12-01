#!/usr/bin/env bash
# Check the frame-capture tools against fixtures. Needs no GPU, MangoHud, or game.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd -- "$here/../.." && pwd)
proton=$repo/benchmarks/workloads/proton-scene
native=$repo/benchmarks/workloads/native-scenes
fixtures=$here/fixtures
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export TMPDIR=$work PYTHONDONTWRITEBYTECODE=1 HOME=$work/home
mkdir "$HOME"
umask 022
trap 'printf "FAIL line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

ok() { printf 'ok   %s\n' "$1"; }
fail() {
	printf 'FAIL %s\n' "$1" >&2
	[[ $# -lt 2 ]] || printf '%s\n' "$2" >&2
	exit 1
}
# Compare an actual value with the expected one.
same() {
	[[ $2 == "$3" ]] || fail "$1" "$(printf 'expected:\n%s\nactual:\n%s' "$2" "$3")"
	ok "$1"
}
contains() {
	[[ $2 == *"$3"* ]] || fail "$1" "$(printf 'expected to find: %s\nin:\n%s' "$3" "$2")"
	ok "$1"
}
# The summarizers write CSV with CRLF line ends.
game() { python3 -B "$proton/summarize-game.py" "$@" | tr -d '\r'; }
header=start_s,end_s,frames,invalid_intervals,logged_fps,valid_1pct_low_fps,p50_ms,p95_ms,p99_ms,over_50_ms,over_100_ms,repaired_intervals

# Ten 40 ms records ending at 0.04 ... 0.4 s, then a cut record. FPS is the nine
# frames that end after the first record over 0.36 s.
out=$(game "$fixtures/cut-row.csv" 2>"$work/err")
same "summarize-game skips a cut row" "$header
0,0.4,10,0,25.00,25.00,40.00,40.00,40.00,0,0,0" "$out"
contains "summarize-game reports the cut row" "$(<"$work/err")" "skipped 1 rows"

# Two segments of five 40 ms records. The second starts after the first, so the
# result matches the ten-record log above.
out=$(game "$fixtures/second-header.csv" 2>"$work/err")
same "summarize-game joins a second header block" "$header
0,0.4,10,0,25.00,25.00,40.00,40.00,40.00,0,0,0" "$out"
contains "summarize-game reports the header rows" "$(<"$work/err")" "skipped 3 rows"
contains "summarize-game reports the joined segments" "$(<"$work/err")" "joined 2 logging segments"

# The record at 360 ms follows the one at 160 ms and becomes a 200 ms frame. The
# first record has no predecessor and stays invalid. Nine valid frames end after
# 0.04 s within 0.52 s: 17.31 FPS. p95 and p99 are the 200 ms frame.
out=$(game "$fixtures/swapchain.csv" 2>"$work/err")
same "summarize-game repairs the swapchain frame" "$header
0,0.56,10,1,17.31,5.00,40.00,200.00,200.00,1,1,1" "$out"
contains "summarize-game reports the repair" "$(<"$work/err")" "replaced 1 frame times"

# 100 ms frames to 1 s, a 1000 ms frame ending at 2 s, 100 ms frames to 3 s.
# 0-1.5 s: 9 frames after the first record at 0.1 s over 1.4 s. 1.5-3 s: 11 frames
# over 1.5 s. Whole clip: 20 frames over 2.9 s.
out=$(game "$fixtures/stall.csv" --window 0 1.5 --window 1.5 3 --window 0 3 2>/dev/null)
same "summarize-game divides windowed FPS by the window length" "$header
0,1.5,10,0,6.43,10.00,100.00,100.00,100.00,10,0,0
1.5,3,11,0,7.33,1.00,100.00,1000.00,1000.00,11,1,0
0,3,21,0,6.90,1.00,100.00,100.00,1000.00,21,1,0" "$out"

# Log start is raw 1000 s. Host intervals end at 1000.25 ... 1002.75 s. The interval
# from 1001.25 to 1001.75 s has no frame. The three frames after 1002.75 s are outside.
# Field 9 is CPU cores, which depends on the host's clock ticks per second.
timeline_header=start_s,end_s,frames,invalid_frames,over_50_ms,over_100_ms,worst_ms,render_busy_pct,gpu_actual_mhz,package_millic,top_threads,major_faults,storage_read_bytes,sample_cost_us,repaired_frames
timeline="$timeline_header
-1.000,0.250,2,0,2,0,100.00,50.0,1300,60000,[],0,0,100,0
0.250,0.750,5,0,5,0,100.00,50.0,1300,60000,[],0,0,100,0
0.750,1.250,3,0,3,0,100.00,50.0,1300,60000,[],0,0,100,0
1.250,1.750,0,0,0,0,,90.0,1300,60000,[],12,65536,100,0
1.750,2.250,3,0,3,1,1000.00,50.0,1300,60000,[],0,0,100,0
2.250,2.750,5,0,5,0,100.00,50.0,1300,60000,[],0,0,100,0"
out=$(game "$fixtures/stall.csv" --timeline "$fixtures/session-raw" 2>"$work/err")
same "timeline emits every host interval, aligned on the raw clock" "$timeline" "$(cut -d, -f1-8,10- <<<"$out")"
same "timeline reports CPU during the stall" "$(awk -v hz="$(getconf CLK_TCK)" 'BEGIN {printf "%.2f %.2f", 100 / hz, 200 / hz}')" \
	"$(awk -F, 'NR == 2 || NR == 5 {printf "%s%s", sep, $9; sep = " "}' <<<"$out")"
contains "timeline reports frames outside the sampled range" "$(<"$work/err")" "3 frames fell outside the sampled range"
out=$(game "$fixtures/stall.csv" --timeline "$fixtures/session-mono" 2>/dev/null)
same "timeline aligns an older session on CLOCK_MONOTONIC" "$timeline" "$(cut -d, -f1-8,10- <<<"$out")"

# Load the sampler as a module. Its file name is not an identifier.
sampler() {
	python3 -B - "$proton/payday3-telemetry.py" "$@" <<-'EOF'
	import importlib.util, sys
	spec = importlib.util.spec_from_file_location("sampler", sys.argv[1])
	sampler = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(sampler)
	exec(sys.argv[2], {"sampler": sampler, "args": sys.argv[3:]})
	EOF
}

# Find elapsed by name, and skip a cut record, a header-only log, and a summary.
mkdir "$work/frames"
printf 'fps,elapsed,frametime\n25,40000000,40\n25,80000000,40\n' > "$work/frames/reordered.csv"
head -n 13 "$fixtures/cut-row.csv" > "$work/frames/standard.csv"
{ head -n 13 "$fixtures/cut-row.csv"; printf '25,40,0,0,0,0,0,0,0,0,0,0,0,0,0,4400'; } > "$work/frames/partial.csv"
head -n 3 "$fixtures/cut-row.csv" > "$work/frames/header.csv"
cp "$work/frames/standard.csv" "$work/frames/standard_summary.csv"
out=$(sampler '
import csv, pathlib, sys
sampler.frame_anchors(pathlib.Path(args[0]), set(), csv.writer(sys.stdout, lineterminator="\n"))
' "$work/frames" | cut -d, -f1,3 | sort)
same "sampler finds the elapsed column by header name" "reordered.csv,80000000
standard.csv,400000000" "$out"

# Latin-1 comm, a thread name cut inside a UTF-8 character, and a UTF-16 file.
printf 'caf\xe9\n' > "$work/latin1"
printf 'RenderThread_x\xc3' > "$work/cut"
printf '\xff\xfe[\0/\0S\0' > "$work/utf16"
out=$(sampler '
import pathlib
print(*(ascii(sampler.read(pathlib.Path(path))) for path in args))
' "$work/latin1" "$work/cut" "$work/utf16")
same "sampler read() replaces undecodable bytes" "'caf\ufffd' 'RenderThread_x\ufffd' '\ufffd\ufffd[\x00/\x00S\x00'" "$out"

# Run the sampling loop with a fake game process. The second sample fails, the
# game's start time changes before the third, and the parent changes after five.
mkdir -p "$work/proc/4242/fd" "$work/proc/4242/fdinfo" "$work/session/frames"
printf '4242 (game) S 1 4242 4242 0 -1 4194560 100 0 7 0 111 22 0 0 20 0 9 0 5555 1000000 3752 0 0 0\n' \
	> "$work/proc/4242/stat"
out=$(sampler '
import os, pathlib, time
process, out = map(pathlib.Path, args)
calls, checks, parent = [], [0], os.getppid()
real_read = sampler.read
def read(path):
	if path.name == "meminfo" and checks[0] == 3:
		raise RuntimeError("injected")
	return real_read(path)
def getppid():
	checks[0] += 1
	if checks[0] == 4:
		stat = process / "stat"
		stat.write_text(stat.read_text().replace(" 5555 ", " 6666 "))
	return parent if checks[0] <= 6 else 1
def game_process():
	calls.append(1)
	return process
sampler.read, sampler.game_process, os.getppid, time.sleep = read, game_process, getppid, lambda seconds: None
sampler.main(out)
print(len(calls))
' "$work/proc/4242" "$work/session" 2>"$work/err")
same "sampler stops when its parent changes and rescans on a new start time" "2" "$out"
same "sampler keeps the four good samples" "4 4242" \
	"$(awk -F, 'NR > 1 {n++; pid = $3} END {print n, pid}' "$work/session/telemetry.csv")"
same "sampler reports the failed sample" "1" "$(grep -c "sample skipped: RuntimeError('injected')" "$work/err")"

# 360 records of 16.6667 ms. Record 181, on line 184, carries a time since boot.
native_log() {
	awk -v bad="$1" 'BEGIN {
		print "os,cpu,gpu,ram,kernel,driver,cpuscheduler"
		print "Linux,CPU,GPU,16000000,6.0,26.3.1,"
		print "fps,frametime,cpu_load,cpu_power,gpu_load,cpu_temp,gpu_temp,gpu_core_clock,gpu_mem_clock,gpu_vram_used,gpu_power,ram_used,swap_used,process_rss,cpu_mhz,elapsed"
		for (i = 1; i <= 360; i++)
			printf "60,%s,0,0,0,0,0,0,0,0,0,0,0,0,0,%d\n", i == bad ? "1.26e+08" : "16.6667", i * 16666667
	}'
}
native_log 0 > "$work/native.csv"
same "native summarizer reports the elapsed span" "frames,fps,p50_ms,p95_ms,p99_ms,one_percent_low_fps,elapsed_span_s
360,60.000,16.667,16.667,16.667,60.000,5.983" "$(python3 -B "$native/summarize.py" "$work/native.csv" | tr -d '\r')"
native_log 181 > "$work/swapchain.csv"
if python3 -B "$native/summarize.py" "$work/swapchain.csv" >/dev/null 2>"$work/err"; then
	fail "native summarizer rejects the swapchain frame"
fi
contains "native summarizer rejects the swapchain frame" "$(<"$work/err")" "on line 184 of"

# MangoHud splits its configuration at , : ; and =.
mkdir "$work/logs:a" "$work/cache" "$work/native,out"
if bash "$proton/capture.sh" "$work/logs:a" "$work/cache" manual -- touch "$work/ran" 2>"$work/err"; then
	fail "capture.sh refuses a log path with a delimiter"
fi
[[ ! -e $work/ran ]] || fail "capture.sh refuses a log path with a delimiter" "the command ran"
contains "capture.sh refuses a log path with a delimiter" "$(<"$work/err")" "contains , : ; or ="
bash "$proton/capture.sh" "$work/logs:a" "$work/cache" identify -- touch "$work/ran"
[[ -e $work/ran ]] || fail "capture.sh identify mode accepts the same path"
ok "capture.sh identify mode accepts the same path"
if XELP_PAYDAY3_ROOT=$work/payday3=a bash "$proton/payday3.sh" touch "$work/ran-payday3" 2>"$work/err"; then
	fail "payday3.sh refuses a session root with a delimiter"
fi
[[ ! -e $work/ran-payday3 && ! -e $work/payday3=a ]] ||
	fail "payday3.sh refuses a session root with a delimiter" "the command ran or the root exists"
contains "payday3.sh refuses a session root with a delimiter" "$(<"$work/err")" "contains , : ; or ="
if bash "$native/run.sh" "$work" "$work" "$work/native,out" 2>"$work/err"; then
	fail "native-scenes run.sh refuses an output path with a delimiter"
fi
[[ -z $(ls -A "$work/native,out") ]] || fail "native-scenes run.sh refuses an output path with a delimiter" "it wrote files"
contains "native-scenes run.sh refuses an output path with a delimiter" "$(<"$work/err")" "contains , : ; or ="

# The wrappers record the inherited environment. capture.sh clears the loader driver filters.
mkdir "$work/identify"
VK_LOADER_DRIVERS_SELECT='*nvidia*' VK_DRIVER_FILES=/old/intel_icd.json \
	bash "$proton/capture.sh" "$work/identify" "$work/cache" identify -- sh -c 'env > "$1"' sh "$work/identify-env"
grep -q '^VK_LOADER_DRIVERS_SELECT=' "$work/identify-env" && fail "capture.sh clears the loader driver filter"
ok "capture.sh clears the loader driver filter"
contains "capture.sh records the inherited environment" "$(<"$work/identify/environment.txt")" "VK_LOADER_DRIVERS_SELECT=*nvidia*"
if XELP_PYTHON=$work/missing/python3 XELP_PAYDAY3_ROOT=$work/nopython bash "$proton/payday3.sh" true 2>"$work/err"; then
	fail "payday3.sh explains a missing Python"
fi
contains "payday3.sh explains a missing Python" "$(<"$work/err")" "Python not found"
VK_DRIVER_FILES=/old/intel_icd.json XELP_PAYDAY3_ROOT=$work/payday3 \
	bash "$proton/payday3.sh" sh -c 'umask > "$1"' sh "$work/game-umask" 2>"$work/err"
session=$(<"$work/payday3/latest.txt")
contains "payday3.sh records the command and the inherited override" "$(<"$session/environment.txt")" "VK_DRIVER_FILES=/old/intel_icd.json"
same "payday3.sh keeps its own files private and the game's umask inherited" "600 0022" \
	"$(stat -c %a "$session/environment.txt") $(<"$work/game-umask")"
# A sampler that exits at once is reported at the end of the session.
XELP_PYTHON=$(command -v false) XELP_PAYDAY3_ROOT=$work/dead \
	bash "$proton/payday3.sh" python3 -B -c 'import time; time.sleep(0.5)' 2>"$work/err"
contains "payday3.sh reports a sampler that stopped early" "$(<"$work/err")" "sampler had already exited with status 1"
session=$(<"$work/dead/latest.txt")
contains "payday3.sh records the stopped sampler" "$(<"$session/sampler-errors.txt")" "already exited"
