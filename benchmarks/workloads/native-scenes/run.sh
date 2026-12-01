#!/usr/bin/env bash
# Collect short, refresh-paced GLX and Vulkan scene baselines.
set -euo pipefail
export LC_ALL=C
if [[ $# != 3 || ! -d $1 || ! -d $2 || ! -d $3 ]]; then
	printf 'Usage: %s STOCK_MESA LAB_MESA EMPTY_OUTPUT_DIRECTORY\n' "$0" >&2
	exit 2
fi
workload=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$workload/../../..")
source "$workload/../common.sh"
xelp_trap_errors
out=$(realpath -- "$3")
xelp_require_empty_dir "$out"
# MangoHud splits MANGOHUD_CONFIG values at these characters.
if [[ $out == *[,:\;=]* ]]; then
	xelp_die "MangoHud cannot log to a path that contains , : ; or =: $out"
fi
stock=$(realpath -- "$1")
lab=$(realpath -- "$2")
hud=${MANGOHUD_BIN:-mangohud}
config=autostart_log=1,log_duration=6,log_interval=0,permit_upload=0
xelp_scrub_env
unset DISABLE_MANGOHUD
export MESA_SHADER_CACHE_DISABLE=true

bounded_gears() {
	local status=0
	timeout 9s "$@" glxgears -swapinterval 1 -geometry 800x600+30+30 || status=$?
	[[ $status == 0 || $status == 124 ]]
}

{
	uname -sr
	printf 'stock=%s\nlab=%s\n' "$stock" "$lab"
	"$hud" --version
	for program in vkcube glxgears; do readlink -f "$(command -v "$program")"; done
	if command -v xrandr >/dev/null; then xrandr --current 2>/dev/null | awk '/ connected|\*/'; fi
	xelp_source_identity "$repo" "$workload/run.sh" "$workload/summarize.py" "$workload/../common.sh" \
		"$repo/scripts/verify-mesa" "$repo/scripts/with-mesa"
	xelp_record_env
} > "$out/setup.txt"

for name in stock lab; do
	driver=${!name}
	"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- vkcube --wsi xcb \
		--present_mode 2 --gpu_number 0 --width 800 --height 600 --c 8 \
		>"$out/$name-vulkan-provenance.log" 2>&1
	grep -Fq 'ADL GT2' "$out/$name-vulkan-provenance.log"
	"$repo/scripts/verify-mesa" "$driver" glx 64 -- bash -c '
		status=0
		timeout 7s glxgears -info -swapinterval 1 -geometry 800x600+30+30 || status=$?
		[[ $status == 0 || $status == 124 ]]
	' >"$out/$name-glx-provenance.log" 2>&1
	grep -Fq 'ADL GT2' "$out/$name-glx-provenance.log"
done

for api in vulkan glx; do
	block=0
	for name in stock lab lab stock stock lab; do
		block=$((block + 1))
		driver=${!name}
		run="$out/$api-$block-$name"
		mkdir -- "$run"
		xelp_snapshot > "$run/conditions.txt"
		export MANGOHUD_CONFIG="$config,output_folder=$run"
		if [[ $api == vulkan ]]; then
			timeout 20s "$hud" "$repo/scripts/with-mesa" "$driver" vulkan 64 -- \
				vkcube --wsi xcb --present_mode 2 --gpu_number 0 --width 800 --height 600 --c 540 \
				>"$run/app.log" 2>&1
		else
			bounded_gears "$hud" "$repo/scripts/with-mesa" "$driver" glx 64 -- \
				>"$run/app.log" 2>&1
		fi
		xelp_snapshot >> "$run/conditions.txt"
	done
done
python3 "$workload/summarize.py" "$out" | tee "$out/runs.csv"
