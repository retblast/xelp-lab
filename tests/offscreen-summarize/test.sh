#!/usr/bin/env bash
# Check the offscreen summarizers and the IMC collector against hand-computable fixtures.
set -euo pipefail
export LC_ALL=C PYTHONDONTWRITEBYTECODE=1 PYTHON_COLORS=0 NO_COLOR=1
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
scene=$(cd -- "$here/../../benchmarks/workloads/offscreen" && pwd)
expected=$here/expected
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; exit 1; }

# Run a command that must succeed and compare its output, without CR, with an expected file.
check_output() {
	local name=$1 want=$2
	shift 2
	"$@" > "$work/out" 2> "$work/err" || { cat "$work/err" >&2; fail "$name: the command failed"; }
	tr -d '\r' < "$work/out" | diff -u "$want" - >&2 || fail "$name: unexpected output"
}

# Run a command that must fail with a status and print one exact line on stderr.
check_error() {
	local name=$1 status=$2 line=$3 code=0
	shift 3
	"$@" > "$work/out" 2> "$work/err" || code=$?
	[[ $code == "$status" ]] || { cat "$work/err" >&2; fail "$name: exit status $code, expected $status"; }
	grep -Fqx -- "$line" "$work/err" || { cat "$work/err" >&2; fail "$name: stderr lacks: $line"; }
	pass "$name"
}

# Copy a fixture's frames.csv and write a setup.txt with the given lines.
setup_case() {
	local name=$1 source=$2
	shift 2
	mkdir "$work/$name"
	cp "$fx/$source/frames.csv" "$work/$name/"
	printf '%s\n' "Linux 7.3.5-zen1" "driver=/nix/store/fixture-mesa" "$@" > "$work/$name/setup.txt"
}

# Run Python with imc.py imported and its power-supply directory replaced.
imc_call() {
	local supplies=$1 statement=$2
	shift 2
	python3 -I -B -c "import sys; from pathlib import Path; sys.path.insert(0, sys.argv[1]); import imc
imc.POWER_SUPPLY = Path(sys.argv[2])
$statement" "$scene" "$supplies" "$@"
}

wait_for_ready() {
	for _ in {1..200}; do
		if [[ -e $1/ready ]]; then return 0; fi
		sleep 0.05
	done
	fail "collect created no ready marker in $1"
}

fx=$work/fx
python3 -B "$here/make-fixtures.py" "$fx"
summarize=(python3 -B "$scene/summarize.py")

# A frame takes 100 us per case number, 2 us more per block and 30 us more at frames 1, 5, 9, 13 and 17.
for kind in traffic traffic-sweep traffic-sweep-reuse traffic-sweep-reuse-controlled traffic-regions sync-probe; do
	check_output "summarize.py $kind" "$expected/$kind.csv" "${summarize[@]}" "$fx/$kind/frames.csv"
	pass "summarize.py $kind matches its expected summary"
done
check_output "summarize.py arithmetic" "$expected/default.csv" "${summarize[@]}" "$fx/arithmetic/frames.csv"
pass "summarize.py default arithmetic mode"
sed 's/^--traffic-regions,,/--traffic-regions-noccs,noccs,/' "$expected/traffic-regions.csv" > "$work/noccs.csv"
check_output "summarize.py noccs" "$work/noccs.csv" "${summarize[@]}" "$fx/traffic-regions-noccs/frames.csv"
pass "summarize.py names INTEL_DEBUG=noccs in its second column"
sed 's/^--traffic-regions,,/--traffic-regions-batched,,/' "$expected/traffic-regions.csv" > "$work/batched.csv"
check_output "summarize.py batched" "$work/batched.csv" "${summarize[@]}" "$fx/traffic-regions-batched/frames.csv"
pass "summarize.py names the mode of a run from the same family"
check_output "summarize.py --by-position" "$expected/by-position.csv" \
	"${summarize[@]}" --by-position 4 "$fx/traffic-regions-batched/frames.csv"
pass "summarize.py --by-position 4 reports the slower first draw of each four"
check_output "summarize.py graphics-cache" "$expected/graphics-cache.csv" \
	"${summarize[@]}" "$fx/graphics-cache/graphics-cache.csv"
pass "summarize.py graphics-cache.csv: medians, paired reduction, faster blocks"

check_error "summarize.py without an argument prints usage" 2 \
	"usage: summarize.py [-h] [--by-position N] CSV" "${summarize[@]}"
mkdir "$work/no-setup"
cp "$fx/traffic-sweep/frames.csv" "$work/no-setup/"
check_error "summarize.py names a missing setup.txt" 1 \
	"Missing $work/no-setup/setup.txt: the summary reads the mode and INTEL_DEBUG lines of the run from it" \
	"${summarize[@]}" "$work/no-setup/frames.csv"
setup_case no-mode traffic-sweep "INTEL_DEBUG="
check_error "summarize.py names a setup.txt without a mode" 1 \
	"$work/no-mode/setup.txt has no mode= line" "${summarize[@]}" "$work/no-mode/frames.csv"
# run.sh at commit 635f3b5 wrote only uname and driver= before its snapshot.
setup_case first-runner arithmetic
sed 's/^arithmetic,,/arithmetic,unrecorded,/' "$expected/default.csv" > "$work/first-runner.csv"
check_output "summarize.py reads a setup.txt from the first runner" "$work/first-runner.csv" \
	"${summarize[@]}" "$work/first-runner/frames.csv"
pass "summarize.py reads a setup.txt without mode and INTEL_DEBUG lines as the first, arithmetic-only runner"
setup_case first-runner-traffic traffic
check_error "summarize.py rejects a traffic table beside a first-runner setup.txt" 1 \
	"$work/first-runner-traffic/frames.csv has columns block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns, but mode arithmetic writes block,width,height,iterations,frame,gpu_ns" \
	"${summarize[@]}" "$work/first-runner-traffic/frames.csv"
setup_case typo traffic-sweep "mode=--traffic-sweeps-typo" "INTEL_DEBUG="
check_error "summarize.py rejects an unknown mode" 1 \
	"$work/typo/setup.txt names mode --traffic-sweeps-typo, which writes no frame table" \
	"${summarize[@]}" "$work/typo/frames.csv"
setup_case reuse-as-controlled traffic-sweep-reuse "mode=--traffic-sweep-reuse-controlled" "INTEL_DEBUG="
check_error "summarize.py names a case outside the mode's table" 1 \
	"$work/reuse-as-controlled/frames.csv has width=1536 height=864 fetches=0 target_bytes=16 texture_side=256 targets=3 in block 1, which mode --traffic-sweep-reuse-controlled does not run" \
	"${summarize[@]}" "$work/reuse-as-controlled/frames.csv"
setup_case regions-as-traffic traffic-regions "mode=--traffic" "INTEL_DEBUG="
check_error "summarize.py names columns that the mode does not write" 1 \
	"$work/regions-as-traffic/frames.csv has columns block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns,region_case, but mode --traffic writes block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns" \
	"${summarize[@]}" "$work/regions-as-traffic/frames.csv"
setup_case traffic-as-regions traffic "mode=--traffic-regions" "INTEL_DEBUG="
check_error "summarize.py names columns that the mode needs" 1 \
	"$work/traffic-as-regions/frames.csv has columns block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns, but mode --traffic-regions writes block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns,region_case" \
	"${summarize[@]}" "$work/traffic-as-regions/frames.csv"
setup_case missing-frame arithmetic "mode=arithmetic" "INTEL_DEBUG="
sed -i '/^3,1920,1080,0,7,/d' "$work/missing-frame/frames.csv"
check_error "summarize.py names a missing frame" 1 \
	"$work/missing-frame/frames.csv: width=1920 height=1080 iterations=0 block 3: expected frame 7, found frame 8" \
	"${summarize[@]}" "$work/missing-frame/frames.csv"
awk -F, -v OFS=, '$1 == 5 && $2 == "candidate" && $3 == 2 { $5 = 0 } 1' \
	"$fx/graphics-cache/graphics-cache.csv" > "$work/graphics-cache.csv"
check_error "summarize.py requires a cache hit in every graphics-cache.csv row" 1 \
	"$work/graphics-cache.csv: block 5 candidate call 2: expected app_cache_hit 1, found 0" \
	"${summarize[@]}" "$work/graphics-cache.csv"
check_error "summarize.py rejects --by-position for graphics-cache.csv" 1 \
	"--by-position applies only to tables with a frame column" \
	"${summarize[@]}" --by-position 4 "$fx/graphics-cache/graphics-cache.csv"
check_error "summarize.py rejects --by-position above 20" 2 \
	"summarize.py: error: --by-position N must be between 1 and 20" \
	"${summarize[@]}" --by-position 21 "$fx/arithmetic/frames.csv"

submit=(python3 -B "$scene/summarize-submit.py")
check_output "summarize-submit.py" "$expected/submit.csv" "${submit[@]}" "$fx/submit/submit.csv"
printf '%s\n' "CPU clock reported zero for 1 samples" "CPU time exceeded wall time for 1 samples" |
	diff -u - "$work/err" >&2 || fail "summarize-submit.py: unexpected stderr"
pass "summarize-submit.py keeps a sample with CPU time above wall time and counts it"
awk -F, -v OFS=, '$1 == 4 && $2 == 0 && $4 == 7 { $7 = $6 - 1 } 1' "$fx/submit/submit.csv" > "$work/complete.csv"
check_error "summarize-submit.py names a completion before the wall time" 1 \
	"ValueError: Block 4 sample 7: expected complete_ns of at least wall_ns 10440, found 10439" \
	"${submit[@]}" "$work/complete.csv"
awk -F, -v OFS=, '$1 == 5 && $2 == 512 && $4 == 9 { $4 = 11 } 1' "$fx/submit/submit.csv" > "$work/order.csv"
check_error "summarize-submit.py names a sample out of order" 1 \
	"ValueError: Block 5 sample 11: expected sample 9 for 512 unused allocations and batch size 8, found sample 11" \
	"${submit[@]}" "$work/order.csv"
awk -F, '!($1 == 6 && $2 == 128 && $4 == 126)' "$fx/submit/submit.csv" > "$work/short.csv"
check_error "summarize-submit.py names a short block" 1 \
	"ValueError: Block 6 with 128 unused allocations and batch size 1: expected 64 samples, found 63" \
	"${submit[@]}" "$work/short.csv"

# The fixture holds the rates and draw rates of the anv-imc-ac.md table. Rounded to two
# decimals, the estimates are the record's 2.89-2.91, 30.79-30.98, 27.88-31.77 and 4.22-4.83.
check_output "imc.py summarize" "$expected/imc.csv" python3 -B "$scene/imc.py" summarize "$fx/imc"
[[ $(< "$work/err") == "Rejected 2 counter samples that perf did not count for the whole interval" ]] ||
	{ cat "$work/err" >&2; fail "imc.py summarize: unexpected stderr"; }
pass "imc.py summarize: idle-subtracted writes per draw and two rejected samples"
cp -r "$fx/imc" "$work/imc-anchor"
printf '%s\n' 1000000000000 last_empty_poll_ns=999999000000 first_data_poll_ns=1000200000000 > "$work/imc-anchor/anchor-ns"
check_output "imc.py summarize three-line anchor" "$expected/imc.csv" python3 -B "$scene/imc.py" summarize "$work/imc-anchor"
pass "imc.py summarize reads the anchor from the first line of a three-line anchor-ns"
cp -r "$fx/imc" "$work/imc-late-idle"
sed -i '/^idle-1,/d' "$work/imc-late-idle/windows.csv"
python3 -B "$scene/imc.py" summarize "$work/imc-late-idle" > "$work/out" 2> "$work/err" ||
	{ cat "$work/err" >&2; fail "imc.py summarize without a leading idle phase: the command failed"; }
tr -d '\r' < "$work/out" > "$work/late-idle.csv"
grep -Fqx "720p-1,8,4909.000,1790.000,14601.000,,2.909" "$work/late-idle.csv" &&
	grep -Fqx "1080p-1,8,434.413,1844.000,13779.000,,30.984" "$work/late-idle.csv" ||
	{ cat "$work/late-idle.csv" >&2; fail "imc.py summarize without a leading idle phase"; }
pass "imc.py summarize leaves an estimate empty when no idle phase precedes the load"
check_error "imc.py without arguments prints usage" 1 \
	"Usage: imc.py collect DIR COMMAND [ARGS...] | summarize DIR" python3 -B "$scene/imc.py"

# A fake sysfs power-supply class with symlinked entries, as sysfs has.
power=$work/power
mkdir -p "$power"/devices/{ADP1,BAT0,ucsi} "$power"/{online,offline,battery}
printf 'Mains\n' > "$power/devices/ADP1/type"
printf 'Battery\n' > "$power/devices/BAT0/type"
printf 'USB\n' > "$power/devices/ucsi/type"
printf '1\n' > "$power/devices/ucsi/online"
for tree in online offline battery; do ln -s ../devices/BAT0 "$power/$tree/BAT0"; done
for tree in online offline; do ln -s ../devices/ucsi "$power/$tree/ucsi"; done
cp -r "$power/devices/ADP1" "$power/devices/ADP1-off"
printf '1\n' > "$power/devices/ADP1/online"
printf '0\n' > "$power/devices/ADP1-off/online"
ln -s ../devices/ADP1 "$power/online/ADP1"
ln -s ../devices/ADP1-off "$power/offline/ADP1"
[[ $(imc_call "$power/online" 'imc.check_ac(); print("online")') == online ]] || fail "imc.py: Mains ADP1 online"
pass "imc.py finds the Mains supply ADP1 by its type"
check_error "imc.py reports AC offline when only USB power is online" 1 \
	"RuntimeError: AC disconnected during capture" imc_call "$power/offline" 'imc.check_ac()'
check_error "imc.py fails without a Mains supply" 1 \
	"RuntimeError: No Mains power supply under $power/battery" imc_call "$power/battery" 'imc.check_ac()'

collect='imc.collect(Path(sys.argv[3]), sys.argv[4:])'
mkdir "$work/perf-error"
imc_call "$power/online" "$collect" "$work/perf-error" false > /dev/null 2> "$work/perf-error.err" &
pid=$!
wait_for_ready "$work/perf-error"
started=$SECONDS
printf '%s\n' "event syntax error: 'uncore_imc_free_running_0/data_read/'" \
	'                     \___ Bad event or PMU' > "$work/perf-error/imc.csv"
code=0
wait "$pid" || code=$?
(( code != 0 && SECONDS - started <= 5 )) || fail "imc.py collect: status $code after $((SECONDS - started)) s"
grep -Fqx "RuntimeError: perf wrote no interval data to $work/perf-error/imc.csv:" "$work/perf-error.err" &&
	grep -Fq 'Bad event or PMU' "$work/perf-error.err" || { cat "$work/perf-error.err" >&2; fail "imc.py collect: perf text"; }
[[ ! -e $work/perf-error/anchor-ns ]] || fail "imc.py collect wrote an anchor after a perf error"
pass "imc.py collect stops within seconds and shows the perf error text"

mkdir "$work/anchor"
imc_call "$power/online" "$collect" "$work/anchor" false > /dev/null 2> "$work/anchor.err" &
pid=$!
wait_for_ready "$work/anchor"
sleep 0.2
printf '0.200000000;1.00;MiB;uncore_imc_free_running_0/data_read/;200000000;100.00;;\n' > "$work/anchor/imc.csv"
code=0
wait "$pid" || code=$?
# The fake workload `false` fails the first load phase after the anchor and the idle phase.
grep -Fq 'CalledProcessError' "$work/anchor.err" || { cat "$work/anchor.err" >&2; fail "imc.py collect: status $code"; }
[[ -e $work/anchor/anchor-ns ]] || fail "imc.py collect wrote no anchor-ns"
mapfile -t anchor < "$work/anchor/anchor-ns"
[[ ${#anchor[@]} == 3 && ${anchor[1]} == last_empty_poll_ns=* && ${anchor[2]} == first_data_poll_ns=* ]] ||
	fail "imc.py collect anchor-ns: ${anchor[*]}"
empty=${anchor[1]#*=}
seen=${anchor[2]#*=}
# The first sample has stamp 0.2 s, so the anchor is the first data poll time minus 0.2 s.
(( empty < seen && seen - empty < 1000000000 && anchor[0] == seen - 200000000 )) ||
	fail "imc.py collect anchor-ns: ${anchor[*]}"
pass "imc.py collect stores the last empty and first data poll times after the anchor"
