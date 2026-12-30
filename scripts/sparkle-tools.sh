#!/usr/bin/env bash
# Print the Sparkle distribution root for both build-app.sh and release signing tools.
set -euo pipefail

# Keep in sync with the Sparkle binary target in apps/apple/Package.swift.
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
sparkle_bin_digest=d83cfc0bf8c162862081d1ebd876ce619a81bd91f78ae384f4c08173f12e66e2
sign_update_digest=43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b
cache="${SCENA_SPARKLE_CACHE:-${HOME}/Library/Caches/scena/sparkle}"
archive="Sparkle-${version}.tar.xz"
distribution="${cache}/${version}"
faber_cache="${HOME}/Library/Caches/faber/sparkle"
faber_distribution="${faber_cache}/${version}"
faber_archive="${faber_cache}/${archive}"

verify_distribution() {
    local dir="$1"
    [[ -s "${dir}/LICENSE" && -x "${dir}/Sparkle.framework/Sparkle" &&
       -x "${dir}/bin/sign_update" && -x "${dir}/bin/generate_keys" &&
       -x "${dir}/bin/generate_appcast" ]]
}

verify_archive_digest() {
    local file="$1"
    [[ -f "${file}" && "$(shasum -a 256 "${file}" | awk '{print $1}')" == "${digest}" ]]
}

verify_extracted_digests() {
    local dir="$1"
    local fw_bin="${dir}/Sparkle.framework/Versions/B/Sparkle"
    local sign_bin="${dir}/bin/sign_update"
    [[ -f "${fw_bin}" && -f "${sign_bin}" &&
       "$(shasum -a 256 "${fw_bin}" | awk '{print $1}')" == "${sparkle_bin_digest}" &&
       "$(shasum -a 256 "${sign_bin}" | awk '{print $1}')" == "${sign_update_digest}" ]]
}

# Reuse Faber's already-downloaded Sparkle 2.11.0 cache when verified to keep local builds fast.
if [[ -z "${SCENA_SPARKLE_CACHE:-}" ]] && verify_distribution "${faber_distribution}"; then
    faber_verified=0
    if [[ -f "${faber_archive}" ]]; then
        if verify_archive_digest "${faber_archive}" && verify_extracted_digests "${faber_distribution}"; then
            faber_verified=1
        fi
    elif verify_extracted_digests "${faber_distribution}"; then
        faber_verified=1
    fi
    if [[ "${faber_verified}" == "1" ]]; then
        plist_ver="$(/usr/bin/defaults read "${faber_distribution}/Sparkle.framework/Resources/Info.plist" CFBundleShortVersionString 2>/dev/null || true)"
        if [[ "${plist_ver}" == "${version}" ]]; then
            printf '%s\n' "${faber_distribution}"
            exit 0
        fi
    fi
fi

mkdir -p "${cache}"
stage="$(mktemp -d "${cache}/.${version}.XXXXXXXX")"
trap 'rm -rf "${stage}"' EXIT
if [[ ! -f "${cache}/${archive}" ]]; then
    curl --fail --location --proto '=https' --silent --show-error --retry 2 \
        "https://github.com/sparkle-project/Sparkle/releases/download/${version}/${archive}" \
        -o "${stage}/${archive}"
    mv "${stage}/${archive}" "${cache}/${archive}"
fi
if ! verify_archive_digest "${cache}/${archive}"; then
    echo "ERROR: SHA-256 mismatch for ${cache}/${archive}. Remove the cached archive and retry." >&2
    exit 1
fi

if [[ ! -d "${distribution}" ]]; then
    tar -xf "${cache}/${archive}" -C "${stage}" Sparkle.framework LICENSE bin
    # A concurrent build may have published the same distribution first.
    python3 - "${stage}" "${distribution}" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PY
fi
if ! verify_distribution "${distribution}" || ! verify_extracted_digests "${distribution}"; then
    echo "ERROR: Incomplete or tampered Sparkle distribution at ${distribution}" >&2
    exit 1
fi
printf '%s\n' "${distribution}"
