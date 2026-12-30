#!/usr/bin/env bash
set -euo pipefail

LABEL="com.scenaplayer.app.weekly-plugin-check"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${LAUNCH_AGENTS_DIR}/${LABEL}.plist"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPORT_DIR="${HOME}/Library/Application Support/Scena/reports"
LOG_PATH="${REPORT_DIR}/weekly-check.log"
CHECK_SCRIPT="${SCRIPT_DIR}/weekly-plugin-cover-check.py"
if [[ ! -f "${CHECK_SCRIPT}" ]]; then
    echo "ERROR: Missing check script at ${CHECK_SCRIPT}" >&2
    exit 1
fi

if [[ -x "/opt/homebrew/bin/python3" ]]; then
    PY_BIN="/opt/homebrew/bin/python3"
elif command -v python3 >/dev/null 2>&1; then
    PY_BIN="$(command -v python3)"
else
    echo "ERROR: python3 not found" >&2
    exit 1
fi

if ! "${PY_BIN}" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)'; then
    echo "ERROR: ${PY_BIN} must be Python >= 3.10" >&2
    exit 1
fi

mkdir -p "${LAUNCH_AGENTS_DIR}" "${REPORT_DIR}"

"${PY_BIN}" - "${PLIST_PATH}" "${LABEL}" "${PY_BIN}" "${CHECK_SCRIPT}" "${LOG_PATH}" <<'PY'
import plistlib
import sys

plist_path, label, py_bin, check_script, log_path = sys.argv[1:6]
doc = {
    "Label": label,
    "ProgramArguments": [py_bin, check_script, "--refresh-imdb"],
    "EnvironmentVariables": {
        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    },
    "StartCalendarInterval": {
        "Weekday": 0,
        "Hour": 7,
        "Minute": 0,
    },
    "ProcessType": "Background",
    "StandardOutPath": log_path,
    "StandardErrorPath": log_path,
    "RunAtLoad": False,
}
with open(plist_path, "wb") as fh:
    plistlib.dump(doc, fh, fmt=plistlib.FMT_XML, sort_keys=False)
PY

plutil -lint "${PLIST_PATH}"

DOMAIN="gui/$(id -u)"
launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
if ! launchctl bootstrap "${DOMAIN}" "${PLIST_PATH}"; then
    launchctl unload "${PLIST_PATH}" >/dev/null 2>&1 || true
    launchctl load "${PLIST_PATH}"
fi

echo "Installed and loaded ${LABEL} at ${PLIST_PATH}"
