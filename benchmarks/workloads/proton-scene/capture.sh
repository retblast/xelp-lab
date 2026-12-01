#!/usr/bin/env bash
# Run a Steam title or runtime probe with local logs and isolated driver caches.
set -euo pipefail
if [[ $# -lt 5 || $4 != -- || ! -d $1 || ! -d $2 ]]; then
	printf 'Usage: %s LOG_DIR CACHE_DIR {manual|auto|identify} -- COMMAND [ARGS...]\n' "$0" >&2
	exit 2
fi
# Record the command line and the inherited environment before changing it.
inherited=$(
	printf 'command:'
	printf ' %q' "$0" "$@"
	printf '\n'
	env | LC_ALL=C grep -E '^(VK_|MESA_|INTEL_|ANV_|XELP_|DXVK_|VKD3D_|PROTON_|MANGOHUD|LD_PRELOAD=|LD_LIBRARY_PATH=|DRI_PRIME=|__GL|__EGL|mesa_glthread=|vblank_mode=)' |
		LC_ALL=C sort || :
)
logs=$(realpath -- "$1")
cache=$(realpath -- "$2")
mode=$3
shift 4
mkdir -p "$cache"/{mesa,dxvk,vkd3d}
export MESA_SHADER_CACHE_DIR=$cache/mesa
export DXVK_SHADER_CACHE_PATH=$cache/dxvk
export VKD3D_SHADER_CACHE_PATH=$cache/vkd3d
unset VK_DRIVER_FILES VK_ICD_FILENAMES VK_ADD_DRIVER_FILES VK_LOADER_DRIVERS_SELECT VK_LOADER_DRIVERS_DISABLE \
	MESA_SHADER_CACHE_DISABLE
unset MANGOHUD_CONFIGFILE MANGOHUD DISABLE_MANGOHUD

case $mode in
	identify)
		export PROTON_LOG=1 PROTON_LOG_DIR=$logs VK_LOADER_DEBUG=driver
		;;
	manual|auto)
		# MangoHud splits MANGOHUD_CONFIG values at these characters.
		if [[ $logs == *[,:\;=]* ]]; then
			printf 'MangoHud cannot log to a path that contains , : ; or =: %s\n' "$logs" >&2
			exit 2
		fi
		export PROTON_LOG=0 MANGOHUD=1
		unset VK_LOADER_DEBUG DXVK_HUD
		config=toggle_logging=Shift_L+F2,log_interval=0,permit_upload=0
		if [[ $mode == auto ]]; then
			config="$config,autostart_log=1,log_duration=3"
		else
			config="$config,log_duration=30"
		fi
		export MANGOHUD_CONFIG="$config,output_folder=$logs"
		;;
	*)
		printf 'Unknown capture mode: %s\n' "$mode" >&2
		exit 2
		;;
esac
printf '%s\n' "$inherited" > "$logs/environment.txt"
exec "$@"
