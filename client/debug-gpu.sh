#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" == --help ]]; then
    echo 'Usage: ./client/debug-gpu.sh [normal client arguments]'
    echo 'Collects validation, recent frame history, build metadata and shader binaries.'
    echo 'Optional: YONDER_GPU_TRACE_DRAWS=1, YONDER_GPU_COLD_CACHE=1, YONDER_GPU_CAPTURE=1.'
    echo 'Isolation: YONDER_GPU_SKIP=water|transparent|flame|shadows|terrain|scenery; YONDER_GPU_CAMERA="x y z yaw pitch".'
    echo 'Defaults to RelWithDebInfo; use YONDER_BUILD_TYPE=Release for unchanged optimization.'
    exit 0
fi
report="$(mktemp -d "${TMPDIR:-/tmp}/yonder-gpu.XXXXXX")"
export YONDER_GPU_TRACE="$report/gpu-frames.log"
export YONDER_BUILD_TYPE="${YONDER_BUILD_TYPE:-RelWithDebInfo}"
if [[ "${YONDER_GPU_CAPTURE:-0}" == 1 ]]; then
    # Keep capture and shader dumping separate: the bundled MoltenVK can
    # incorrectly use the shader dump directory as its capture output path.
    unset MVK_CONFIG_SHADER_DUMP_DIR
    export MTL_CAPTURE_ENABLED=1
    export MVK_CONFIG_AUTO_GPU_CAPTURE_SCOPE=1
    export MVK_CONFIG_AUTO_GPU_CAPTURE_OUTPUT_FILE="$report/capture.gputrace"
else
    export MVK_CONFIG_SHADER_DUMP_DIR="$report/metal-shaders"
fi
{
    date -u
    uname -a
    git -C "$project_root" rev-parse HEAD
    git -C "$project_root" status --short
    echo "build_type=$YONDER_BUILD_TYPE"
    echo "draw_trace=${YONDER_GPU_TRACE_DRAWS:-0} cold_cache=${YONDER_GPU_COLD_CACHE:-0} capture=${YONDER_GPU_CAPTURE:-0}"
    echo "skip=${YONDER_GPU_SKIP:-none} camera=${YONDER_GPU_CAMERA:-live}"
} > "$report/build.txt"
echo "GPU diagnostic report: $report"
# Do not log the command line: positional arguments can contain a password.
set +e
"$project_root/client/run.sh" "$@" --validation 2>&1 | tee "$report/client.log"
client_status=${PIPESTATUS[0]}
set -e
if [[ "${YONDER_GPU_CAPTURE:-0}" == 1 && ! -f "$report/capture.gputrace/metadata" ]]; then
    echo 'Warning: Metal capture did not finalize; see client.log for startup errors or interrupted shutdown.' >&2
fi
# macOS GPU resets have a separate driver report, often richer than VK_ERROR_DEVICE_LOST.
# Restrict collection to this application's reports written during this run.
if [[ "$(uname -s)" == Darwin ]]; then
    for reset_report in /Library/Logs/DiagnosticReports/*.gpuRestart; do
        if [[ -f "$reset_report" && "$reset_report" -nt "$report/build.txt" ]] &&
            grep -Eq '^Application:[[:space:]]+yonder_client[[:space:]]*$' "$reset_report"; then
            cp "$reset_report" "$report/" || echo 'Warning: GPU reset report could not be copied.' >&2
        fi
    done
fi
build_dir="${YONDER_BUILD_DIR:-$project_root/client/build}"
if [[ -d "$build_dir/shaders" ]]; then
    if cp -R "$build_dir/shaders" "$report/shaders"; then
        (cd "$report/shaders" && cksum ./*.spv) > "$report/shader-checksums.txt" ||
            echo 'Warning: shader checksums could not be collected.' >&2
    else
        echo 'Warning: shader binaries could not be collected; logs are still available.' >&2
    fi
fi
echo "exit_status=$client_status" >> "$report/build.txt"
echo "GPU diagnostic report saved: $report (client exit $client_status)"
exit "$client_status"
