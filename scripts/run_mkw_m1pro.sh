#!/usr/bin/env bash
set -euo pipefail

# Mario Kart World (0400C3F00006E000) M1 Pro profile runner, env configurator, and telemetry analyzer.
# Preserves v0 and 1.8.0 (v917504) compatibility; touches no game files or host binaries.

TITLE_ID="0400C3F00006E000"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_SUP="${HOME}/Library/Application Support/nxnative/${TITLE_ID}"
LOG_DEFAULT="${HOME}/Library/Logs/nxnative/${TITLE_ID}.log"
DEFAULT_APP="/Applications/Games/Mario Kart World.app"

PROFILE="fluency"
ACTION="run"
APP_PATH="${DEFAULT_APP}"
BUILD_DIR=""
ANALYZE_LOG=""
TSV_PATH=""
ENABLE_HUD="1"
ENABLE_LONGFRAME="0"
DRY_RUN="0"
EXTRA_ENV=()

usage() {
  cat <<'EOF'
Usage: scripts/run_mkw_m1pro.sh [options]

Profiles (--profile):
  fluency       60 fps target: Handheld (DM_OPMODE=0), MetalFX NDSR (DM_UPSCALER=metalfx),
                no second present upscale, 16 GB cache hygiene, DM_NVN_CUT=64, streaming on.
  stability     30 fps locked: Docked 1080p (DM_OPMODE=1, DM_DISPLAY_RES=1080), MetalFX NDSR,
                DM_FPS_TARGET=30, DM_FPS_HOLD=on, consistent frame pacing.
  stability-fg  Same as stability plus DM_FRAMEGEN=1 (synthesizes 60 fps display output).

Actions:
  --run                   Launch app/build with the selected profile and print summary on exit (default).
  --bench                 Run via scripts/bench.py (requires --build <0400C3F00006E000_build>).
  --apply-env             Write the selected profile to ~/Library/Application Support/nxnative/0400C3F00006E000/env.txt
                          (saves a timestamped backup first).
  --analyze [LOG]         Analyze an nxnative log (default: ~/Library/Logs/nxnative/0400C3F00006E000.log)
                          and optional --tsv <frames.tsv> for p50/p95 frame, GPU, memory, and PSO compiles.

Options:
  -p, --profile NAME      fluency | stability | stability-fg (default: fluency)
  -a, --app PATH          Path to Mario Kart World.app (default: /Applications/Games/Mario Kart World.app)
  -b, --build DIR         Path to <id>_build directory (for dmhost or --bench)
  -t, --tsv PATH          Write per-frame timing TSV (DM_NVN_TSV, DM_NVN_TSV_CALLS=0)
  --no-hud                Disable Metal performance HUD (DM_METAL_HUD=0)
  --longframe             Enable DM_LONGFRAME=1 for detailed stall diagnostics
  --env KEY=VALUE         Override/append an environment variable (repeatable)
  --dry-run               Print resolved command and environment without executing
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile)
      [[ $# -ge 2 ]] || { echo "error: --profile requires a value" >&2; exit 2; }
      PROFILE="$2"; shift 2 ;;
    --run) ACTION="run"; shift ;;
    --bench) ACTION="bench"; shift ;;
    --apply-env) ACTION="apply-env"; shift ;;
    --analyze)
      ACTION="analyze"
      if [[ $# -ge 2 && "${2}" != -* ]]; then
        ANALYZE_LOG="$2"; shift 2
      else
        shift
      fi ;;
    -a|--app)
      [[ $# -ge 2 ]] || { echo "error: --app requires a path" >&2; exit 2; }
      APP_PATH="$2"; shift 2 ;;
    -b|--build)
      [[ $# -ge 2 ]] || { echo "error: --build requires a path" >&2; exit 2; }
      BUILD_DIR="$2"; shift 2 ;;
    -t|--tsv)
      [[ $# -ge 2 ]] || { echo "error: --tsv requires a path" >&2; exit 2; }
      TSV_PATH="$2"; shift 2 ;;
    --no-hud) ENABLE_HUD="0"; shift ;;
    --longframe) ENABLE_LONGFRAME="1"; shift ;;
    --env)
      [[ $# -ge 2 ]] || { echo "error: --env requires KEY=VALUE" >&2; exit 2; }
      EXTRA_ENV+=("$2"); shift 2 ;;
    --dry-run) DRY_RUN="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option '$1'" >&2; usage >&2; exit 2 ;;
  esac
done

case "$PROFILE" in
  fluency|fluidez) PROFILE="fluency" ;;
  stability|estabilidade) PROFILE="stability" ;;
  stability-fg) PROFILE="stability-fg" ;;
  *) echo "error: unknown profile '$PROFILE' (expected fluency, stability, or stability-fg)" >&2; exit 2 ;;
esac

profile_env_lines() {
  local p="$1"
  cat <<'COMMON'
DM_NVN_SUB_STREAM=1
DM_NVN_ENC_THREAD=1
DM_NVN_CUT=64
DM_NVN_CUT_BUSY=1
DM_NVN_PASS_SPLIT=256
DM_NVN_RT_RECYCLE=1
DM_NVN_RT_DEAD=1
DM_NVN_TEX_EVICT_IDLE=1
DM_NVN_UPLOAD_IDLE_MS=2000
DM_NVN_GPU_TS=segment
DM_GPU_KEEP=1
DM_FULLSCREEN=1
COMMON
  case "$p" in
    fluency)
      cat <<'EOF'
DM_OPMODE=0
DM_UPSCALER=metalfx
DM_PRESENT_UPSCALE=off
DM_FPS_TARGET=60
DM_FPS_HOLD=off
EOF
      ;;
    stability)
      cat <<'EOF'
DM_OPMODE=1
DM_DISPLAY_RES=1080
DM_UPSCALER=metalfx
DM_PRESENT_UPSCALE=off
DM_FPS_TARGET=30
DM_FPS_HOLD=on
EOF
      ;;
    stability-fg)
      cat <<'EOF'
DM_OPMODE=1
DM_DISPLAY_RES=1080
DM_UPSCALER=metalfx
DM_PRESENT_UPSCALE=off
DM_FPS_TARGET=30
DM_FPS_HOLD=on
DM_FRAMEGEN=1
EOF
      ;;
  esac
}

analyze_metrics() {
  local log_file="$1"
  local tsv_file="${2:-}"
  python3 - "$log_file" "$tsv_file" <<'PY'
import math, re, sys
from pathlib import Path

log_path = Path(sys.argv[1])
tsv_path = Path(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] else None

if not log_path.is_file():
    print(f"error: log file not found: {log_path}", file=sys.stderr)
    sys.exit(1)

lines = log_path.read_text(errors='replace').splitlines()

def pct(xs, p):
    if not xs:
        return None
    s = sorted(xs)
    return s[min(len(s) - 1, max(0, math.ceil(p / 100.0 * len(s)) - 1))]

frame_p50s, frame_p95s, gpu_p50s, gpu_p95s, sub_p50s = [], [], [], [], []
mfx_p50s, mfx_p95s = [], []
res_mbs, gpu_alloc_mbs = [], []
speeds = []
rt_compile_frames, rt_compile_psos, rt_compile_ms = 0, 0, 0.0
prewarm_line = None
red_lines = 0

re_timing = re.compile(
    r"frame time p50 ([0-9.]+) / p95 ([0-9.]+) / max ([0-9.]+) ms.*?"
    r"NVN submit\+present p50 ([0-9.]+) / p95 ([0-9.]+) / max ([0-9.]+) ms.*?"
    r"GPU p50 ([0-9.]+) / p95 ([0-9.]+) / max ([0-9.]+) ms"
)
re_mfx = re.compile(r"through MetalFX: p50 ([0-9.]+) ms, p95 ([0-9.]+) ms")
re_mem = re.compile(r"memory up to frame \d+: resident (\d+) MB, GPU allocated (\d+) MB")
re_lf = re.compile(r"\[longframe\] .*?new pipelines (\d+) \+ shader libraries (\d+), ([0-9.]+) ms in all")
re_spd = re.compile(r"frame step: game time [\d.]+ s in [\d.]+ s \(([\d.]+) of real time\)")

for ln in lines:
    if "[RED]" in ln:
        red_lines += 1
    if "pipeline prewarm done:" in ln or "pipeline prepare:" in ln:
        prewarm_line = ln
    if m := re_timing.search(ln):
        frame_p50s.append(float(m.group(1)))
        frame_p95s.append(float(m.group(2)))
        sub_p50s.append(float(m.group(4)))
        gpu_p50s.append(float(m.group(7)))
        gpu_p95s.append(float(m.group(8)))
    if m := re_mfx.search(ln):
        mfx_p50s.append(float(m.group(1)))
        mfx_p95s.append(float(m.group(2)))
    if m := re_mem.search(ln):
        res_mbs.append(int(m.group(1)))
        gpu_alloc_mbs.append(int(m.group(2)))
    if m := re_lf.search(ln):
        np, nl, ms = int(m.group(1)), int(m.group(2)), float(m.group(3))
        if np > 0 or nl > 0:
            rt_compile_frames += 1
            rt_compile_psos += np
            rt_compile_ms += ms
    if m := re_spd.search(ln):
        speeds.append(float(m.group(1)))

print(f"=== MKW M1 Pro Telemetry ({log_path}) ===")
if prewarm_line:
    print(f"Prewarm: {prewarm_line}")
if frame_p50s:
    print(
        f"Windowed Log Summaries ({len(frame_p50s)} x 300-frame windows):\n"
        f"  Frame time p50 median: {pct(frame_p50s, 50):.2f} ms (~{1000.0 / pct(frame_p50s, 50):.1f} fps) | "
        f"p95 median: {pct(frame_p95s, 50):.2f} ms (worst window p95: {max(frame_p95s):.2f} ms)\n"
        f"  GPU time   p50 median: {pct(gpu_p50s, 50):.2f} ms | "
        f"p95 median: {pct(gpu_p95s, 50):.2f} ms (worst window p95: {max(gpu_p95s):.2f} ms)\n"
        f"  Submit+Present p50 median: {pct(sub_p50s, 50):.2f} ms"
    )
if mfx_p50s:
    print(f"  MetalFX Present GPU overhead: p50 median {pct(mfx_p50s, 50):.2f} ms | p95 median {pct(mfx_p95s, 50):.2f} ms")
if res_mbs:
    print(
        f"Memory:\n"
        f"  Resident:      start {res_mbs[0]} MB | peak {max(res_mbs)} MB | end {res_mbs[-1]} MB\n"
        f"  GPU allocated: start {gpu_alloc_mbs[0]} MB | peak {max(gpu_alloc_mbs)} MB | end {gpu_alloc_mbs[-1]} MB"
    )
if speeds:
    print(f"Game speed ratio (game_time / real_time): min {min(speeds):.3f}x | median {pct(speeds, 50):.3f}x | max {max(speeds):.3f}x")
print(f"Real-time pipeline compiles (in [longframe]): {rt_compile_psos} PSOs across {rt_compile_frames} frames ({rt_compile_ms:.1f} ms total)")
print(f"[RED] log lines: {red_lines}")

if tsv_path and tsv_path.is_file():
    rows = {}
    with tsv_path.open(errors='replace') as fh:
        for ln in fh:
            c = ln.rstrip('\n').split('\t')
            if len(c) == 3 and c[1].startswith('@'):
                try:
                    rows.setdefault(int(c[0]), {})[c[1]] = float(c[2])
                except ValueError:
                    pass
    ft = [r['@frame_ms'] for r in rows.values() if r.get('@frame_ms', 0) > 0]
    gt = [r['@gpu_ms'] for r in rows.values() if r.get('@gpu_ms', -1) >= 0]
    if ft:
        print(
            f"Per-frame TSV ({tsv_path}, {len(ft)} frames):\n"
            f"  Frame ms: p50 {pct(ft, 50):.2f} | p95 {pct(ft, 95):.2f} | p99 {pct(ft, 99):.2f} | max {max(ft):.2f} (~{1000.0 / pct(ft, 50):.1f} fps)"
        )
    if gt:
        print(f"  GPU ms:   p50 {pct(gt, 50):.2f} | p95 {pct(gt, 95):.2f} | p99 {pct(gt, 99):.2f} | max {max(gt):.2f}")
PY
}

if [[ "$ACTION" == "analyze" ]]; then
  analyze_metrics "${ANALYZE_LOG:-$LOG_DEFAULT}" "$TSV_PATH"
  exit 0
fi

if [[ "$ACTION" == "apply-env" ]]; then
  mkdir -p "$APP_SUP"
  ENV_FILE="$APP_SUP/env.txt"
  if [[ -f "$ENV_FILE" ]]; then
    BACKUP="${ENV_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
    if [[ "$DRY_RUN" == "1" ]]; then
      echo "[dry-run] cp '$ENV_FILE' '$BACKUP'"
    else
      cp "$ENV_FILE" "$BACKUP"
      echo "Backed up existing env.txt to: $BACKUP"
    fi
  fi
  CONTENT="# Mario Kart World (0400C3F00006E000) - Apple M1 Pro profile: $PROFILE
# Generated by scripts/run_mkw_m1pro.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ)
$(profile_env_lines "$PROFILE")
"
  if [[ ${#EXTRA_ENV[@]} -gt 0 ]]; then
    for kv in "${EXTRA_ENV[@]}"; do
      CONTENT+="${kv}"$'\n'
    done
  fi
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "[dry-run] Would write $ENV_FILE:"
    printf '%s' "$CONTENT"
  else
    printf '%s' "$CONTENT" > "$ENV_FILE"
    echo "Updated $ENV_FILE with profile '$PROFILE'."
  fi
  exit 0
fi

if [[ "$ACTION" == "bench" ]]; then
  if [[ -z "$BUILD_DIR" ]]; then
    echo "error: --bench requires --build <path/to/0400C3F00006E000_build>" >&2
    exit 2
  fi
  [[ -d "$BUILD_DIR" ]] || { echo "error: build directory not found: $BUILD_DIR" >&2; exit 1; }
  BENCH_CMD=(python3 "$REPO_ROOT/scripts/bench.py" "$BUILD_DIR")
  while IFS= read -r kv; do
    [[ -n "$kv" ]] && BENCH_CMD+=(--env "$kv")
  done < <(profile_env_lines "$PROFILE")
  if [[ ${#EXTRA_ENV[@]} -gt 0 ]]; then
    for kv in "${EXTRA_ENV[@]}"; do
      BENCH_CMD+=(--env "$kv")
    done
  fi
  [[ "$ENABLE_HUD" == "0" ]] && BENCH_CMD+=(--no-hud)
  [[ "$ENABLE_LONGFRAME" == "1" ]] && BENCH_CMD+=(--env "DM_LONGFRAME=1")
  if [[ "$DRY_RUN" == "1" ]]; then
    printf '[dry-run]'
    printf ' %q' "${BENCH_CMD[@]}"
    echo
    exit 0
  fi
  exec "${BENCH_CMD[@]}"
fi

# ACTION == run
ENV_ARGS=()
while IFS= read -r kv; do
  [[ -n "$kv" ]] && ENV_ARGS+=("$kv")
done < <(profile_env_lines "$PROFILE")
ENV_ARGS+=("DM_METAL_HUD=${ENABLE_HUD}")
if [[ "$ENABLE_LONGFRAME" == "1" ]]; then
  ENV_ARGS+=("DM_LONGFRAME=1")
fi
if [[ -z "$TSV_PATH" ]]; then
  mkdir -p "${APP_SUP}/bench_logs"
  TSV_PATH="${APP_SUP}/bench_logs/frames_${PROFILE}_$(date +%Y%m%d-%H%M%S).tsv"
fi
ENV_ARGS+=("DM_NVN_TSV=${TSV_PATH}" "DM_NVN_TSV_CALLS=0")
if [[ ${#EXTRA_ENV[@]} -gt 0 ]]; then
  for kv in "${EXTRA_ENV[@]}"; do
    ENV_ARGS+=("$kv")
  done
fi

if [[ -n "$BUILD_DIR" ]]; then
  HOST_BIN="$BUILD_DIR/tools/dmhost"
  PATCHED_DIR="$(ls -d "$BUILD_DIR"/patched_v* 2>/dev/null | sort -V | tail -n 1 || true)"
  [[ -x "$HOST_BIN" && -n "$PATCHED_DIR" ]] || { echo "error: expected tools/dmhost and patched_v* in $BUILD_DIR" >&2; exit 1; }
  RUN_LOG="${TSV_PATH%.tsv}.log"
  if [[ "$DRY_RUN" == "1" ]]; then
    printf '[dry-run] env'
    printf ' %q' "${ENV_ARGS[@]}"
    printf ' %q %q\n' "$HOST_BIN" "$PATCHED_DIR"
    exit 0
  fi
  echo "Launching dmhost ($PROFILE) -> log: $RUN_LOG | tsv: $TSV_PATH"
  env "${ENV_ARGS[@]}" "$HOST_BIN" "$PATCHED_DIR" 2>&1 | tee "$RUN_LOG"
  analyze_metrics "$RUN_LOG" "$TSV_PATH"
  exit 0
fi

# Launch via .app launcher binary directly so env vars & stdout/log are captured cleanly
HOST_BIN="${APP_PATH}/Contents/MacOS/Mario Kart World"
if [[ ! -x "$HOST_BIN" ]]; then
  HOST_BIN="${APP_PATH}/Contents/MacOS/dmhost"
fi
if [[ ! -x "$HOST_BIN" ]]; then
  echo "error: app executable not found under '$APP_PATH'. Pass --app <path/to/Mario Kart World.app> or --build <dir>." >&2
  exit 1
fi

RUN_LOG="${TSV_PATH%.tsv}.log"
if [[ "$DRY_RUN" == "1" ]]; then
  printf '[dry-run] env'
  printf ' %q' "${ENV_ARGS[@]}"
  printf ' %q\n' "$HOST_BIN"
  exit 0
fi

echo "Launching '$HOST_BIN' (profile: $PROFILE) -> tsv: $TSV_PATH"
env "${ENV_ARGS[@]}" "$HOST_BIN" 2>&1 | tee "$RUN_LOG"
# Launcher writes detailed host log to ~/Library/Logs/nxnative/0400C3F00006E000.log if invoked as app
if [[ -s "$LOG_DEFAULT" && ! -s "$RUN_LOG" ]]; then
  analyze_metrics "$LOG_DEFAULT" "$TSV_PATH"
else
  analyze_metrics "$RUN_LOG" "$TSV_PATH"
fi
