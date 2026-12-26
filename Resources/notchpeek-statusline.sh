#!/bin/sh
set -u

APP_SUPPORT="${HOME}/Library/Application Support/NotchPeek"
CAPTURE_FILE="${APP_SUPPORT}/claude-usage.json"
ORIGINAL_FILE="${APP_SUPPORT}/claude-statusline-original.json"
PYTHON_BIN="${PYTHON_BIN:-$(command -v python3 || true)}"

mkdir -p "$APP_SUPPORT"
INPUT_FILE="$(mktemp "${TMPDIR:-/tmp}/notchpeek-statusline.XXXXXX")" || exit 1
ORIGINAL_OUTPUT_FILE=""
trap 'rm -f "$INPUT_FILE" "$ORIGINAL_OUTPUT_FILE"' EXIT HUP INT TERM
cat > "$INPUT_FILE"

SELF_PATH="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")"
ORIGINAL_COMMAND=""
PRINTED_ORIGINAL=0

if [ -n "$PYTHON_BIN" ] && [ -f "$ORIGINAL_FILE" ]; then
    ORIGINAL_COMMAND="$("$PYTHON_BIN" -I - "$ORIGINAL_FILE" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        config = json.load(handle)
    command = config.get("original_command") or ""
    print(command)
except Exception:
    print("")
PY
)"
fi

if [ -n "$ORIGINAL_COMMAND" ] && [ "$ORIGINAL_COMMAND" != "$SELF_PATH" ]; then
    ORIGINAL_OUTPUT_FILE="$(mktemp "${TMPDIR:-/tmp}/notchpeek-statusline-output.XXXXXX")" || exit 1
    if /bin/sh -c "$ORIGINAL_COMMAND" < "$INPUT_FILE" > "$ORIGINAL_OUTPUT_FILE" 2>/dev/null; then
        if [ -s "$ORIGINAL_OUTPUT_FILE" ]; then
            cat "$ORIGINAL_OUTPUT_FILE"
            PRINTED_ORIGINAL=1
        fi
    fi
fi

if [ -n "$PYTHON_BIN" ]; then
    "$PYTHON_BIN" -I - "$CAPTURE_FILE" "$PRINTED_ORIGINAL" "$INPUT_FILE" <<'PY'
import datetime
import json
import os
import sys
import tempfile

capture_file = sys.argv[1]
printed_original = sys.argv[2] == "1"
input_file = sys.argv[3]

def read_payload(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except Exception:
        return {}

def value_at(obj, path):
    current = obj
    for part in path:
        if not isinstance(current, dict):
            return None
        current = current.get(part)
    return current

def number_or_none(value):
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        return value
    if isinstance(value, str):
        try:
            return float(value)
        except ValueError:
            return None
    return None

payload = read_payload(input_file)
previous_capture = read_payload(capture_file)
now = datetime.datetime.now(datetime.timezone.utc)

captured = {
    "captured_at": int(now.timestamp()),
    "captured_at_iso": now.isoformat().replace("+00:00", "Z"),
}

for key in ("session_id", "cwd"):
    value = payload.get(key)
    if value:
        captured[key] = value

model_name = value_at(payload, ("model", "display_name"))
if model_name:
    captured["model"] = {"display_name": model_name}

context_pct = number_or_none(value_at(payload, ("context_window", "used_percentage")))
if context_pct is not None:
    captured["context_window"] = {"used_percentage": context_pct}

rate_limits = {}
for source_key, target_key in (("five_hour", "five_hour"), ("seven_day", "seven_day")):
    used = number_or_none(value_at(payload, ("rate_limits", source_key, "used_percentage")))
    reset = number_or_none(value_at(payload, ("rate_limits", source_key, "resets_at")))
    window = {}
    if used is not None:
        window["used_percentage"] = used
    if reset is not None:
        window["resets_at"] = int(reset)
    if window:
        rate_limits[target_key] = window

previous_rate_limits = previous_capture.get("rate_limits")
if isinstance(previous_rate_limits, dict):
    merged_rate_limits = dict(previous_rate_limits)
else:
    merged_rate_limits = {}

for key, window in rate_limits.items():
    merged_rate_limits[key] = window

for key, window in list(merged_rate_limits.items()):
    reset = number_or_none(value_at(window, ("resets_at",)))
    if not isinstance(window, dict) or (reset is not None and reset <= now.timestamp()):
        del merged_rate_limits[key]

if merged_rate_limits:
    captured["rate_limits"] = merged_rate_limits
    if rate_limits:
        captured["rate_limits_captured_at"] = captured["captured_at"]
        captured["rate_limits_captured_at_iso"] = captured["captured_at_iso"]
    else:
        for key in ("rate_limits_captured_at", "rate_limits_captured_at_iso"):
            value = previous_capture.get(key)
            if value:
                captured[key] = value

directory = os.path.dirname(capture_file)
os.makedirs(directory, exist_ok=True)
fd, temp_path = tempfile.mkstemp(prefix=".claude-usage-", suffix=".json", dir=directory)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(captured, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.replace(temp_path, capture_file)
finally:
    if os.path.exists(temp_path):
        os.unlink(temp_path)

if not printed_original:
    label = model_name or "Claude Code"
    cwd = payload.get("cwd") or value_at(payload, ("workspace", "current_dir")) or ""
    folder = os.path.basename(cwd.rstrip("/")) if cwd else ""
    context_text = ""
    if context_pct is not None:
        context_text = f" | {int(round(context_pct))}% context"
    if folder:
        print(f"[{label}] {folder}{context_text}")
    else:
        print(f"[{label}]{context_text}")
PY
else
    if [ "$PRINTED_ORIGINAL" -eq 0 ]; then
        echo "[Claude Code]"
    fi
fi
