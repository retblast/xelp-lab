#!/usr/bin/env bash
# Collect a local PAYDAY 3 session without redirecting existing shader caches.
set -euo pipefail
if [[ $# -eq 0 ]]; then
	printf 'Use as a Steam launch option followed by %%command%% -dx11.\n' >&2
	exit 2
fi
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
python=${XELP_PYTHON:-python3}
if ! command -v "$python" >/dev/null; then
	printf 'Python not found: %s. Set XELP_PYTHON to the absolute path of python3.\n' "$python" >&2
	exit 1
fi
root=$(realpath -m -- "${XELP_PAYDAY3_ROOT:-$here/../../baselines/local/payday3}")
# MangoHud splits MANGOHUD_CONFIG values at these characters.
if [[ $root == *[,:\;=]* ]]; then
	printf 'MangoHud cannot log to a path that contains , : ; or =: %s\n' "$root" >&2
	exit 2
fi
# Keep the wrapper's files private. The game runs with the inherited umask.
game_umask=$(umask)
umask 077
mkdir -p "$root"
logs=$(mktemp -d "$root/session-$(date -u +%Y%m%dT%H%M%SZ)-XXXX")
logs=$(realpath "$logs")
mkdir "$logs"/{frames,dxvk}
printf '%s\n' "$logs" > "$root/latest.txt"
# Record the command line and the inherited environment before changing it.
{
	printf 'command:'
	printf ' %q' "$0" "$@"
	printf '\n'
	env | LC_ALL=C grep -E '^(VK_|MESA_|INTEL_|ANV_|XELP_|DXVK_|VKD3D_|PROTON_|MANGOHUD|LD_PRELOAD=|LD_LIBRARY_PATH=|DRI_PRIME=|__GL|__EGL|mesa_glthread=|vblank_mode=)' |
		LC_ALL=C sort || :
} > "$logs/environment.txt"
export MANGOHUD=1 PROTON_LOG=0 DXVK_LOG_LEVEL=info DXVK_LOG_PATH="$logs/dxvk"
unset MANGOHUD_CONFIGFILE DISABLE_MANGOHUD VK_LOADER_DEBUG
export MANGOHUD_CONFIG="fps_only,toggle_logging=Shift_L+F2,autostart_log=1,log_duration=0,log_interval=0,permit_upload=0,output_folder=$logs/frames"
for arg in "$@"; do
	if [[ ${arg##*/} == proton && -f ${arg%/*}/version ]]; then
		head -n 1 "${arg%/*}/version" > "$logs/proton-version.txt"
		break
	fi
done
"$python" "$here/payday3-telemetry.py" "$logs" 2>"$logs/sampler-errors.txt" &
sampler=$!
stop_sampler() {
	local code=0
	if ! kill -0 "$sampler" 2>/dev/null; then
		wait "$sampler" 2>/dev/null || code=$?
		printf 'Telemetry sampler had already exited with status %s. Telemetry ends early.\n' "$code" |
			tee -a "$logs/sampler-errors.txt" >&2
		return
	fi
	kill "$sampler" 2>/dev/null || :
	wait "$sampler" 2>/dev/null || :
}
trap stop_sampler EXIT
status=0
umask "$game_umask"
"$@" || status=$?
umask 077
stop_sampler
trap - EXIT
shopt -s nullglob
for frame in "$logs"/frames/*.csv; do
	name=${frame##*/}
	[[ $name != *_summary.csv ]] || continue
	timeline=$logs/${name%.csv}-timeline.csv
	if errors=$("$python" "$here/summarize-game.py" "$frame" --timeline "$logs" 2>&1 >"$timeline"); then
		[[ -z $errors ]] || printf '%s\n' "$errors" >> "$logs/sampler-errors.txt"
	else
		rm -f -- "$timeline"
		reason=${errors##*$'\n'}
		printf '%s\n' "$errors" >> "$logs/sampler-errors.txt"
		printf 'Discarded %s: %s\n' "${timeline##*/}" "${reason:-summarize-game.py failed}" |
			tee -a "$logs/sampler-errors.txt" >&2
	fi
done
exit "$status"
