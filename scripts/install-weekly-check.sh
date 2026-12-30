#!/usr/bin/env bash
set -euo pipefail

LABEL="com.lixiaolai.scena.weekly-plugin-check"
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

cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PY_BIN}</string>
        <string>${CHECK_SCRIPT}</string>
        <string>--refresh-imdb</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Weekday</key>
        <integer>0</integer>
        <key>Hour</key>
        <integer>7</integer>
        <key>Minute</key>
        <integer>0</integer>
    </dict>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>${LOG_PATH}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_PATH}</string>
    <key>RunAtLoad</key>
    <false/>
</dict>
</plist>
EOF

plutil -lint "${PLIST_PATH}"

DOMAIN="gui/$(id -u)"
launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
if ! launchctl bootstrap "${DOMAIN}" "${PLIST_PATH}"; then
    launchctl unload "${PLIST_PATH}" >/dev/null 2>&1 || true
    launchctl load "${PLIST_PATH}"
fi

echo "Installed and loaded ${LABEL} at ${PLIST_PATH}"
