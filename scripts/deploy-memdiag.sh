#!/bin/bash
# Deploy the [WASM Mem] diagnostics build to a GX device.
#
# gui-v2 is served by the GX, not by the MFD: the Axiom only loads it over
# HTTP. So HOST here is the GX's address, and every client of that GX picks up
# the change, not just the MFD under test.
#
# Mirrors the upload half of build-wasm.sh, plus a backup of whatever is on the
# device first, because /var/www/venus/gui-v2 is not restored until the next
# firmware update.
#
# Usage: scripts/deploy-memdiag.sh <gx-host> [ssh-port]

set -e

HOST="${1:?Usage: deploy-memdiag.sh <gx-host> [ssh-port]}"
SSH_PORT="${2:-22}"
BASE_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )/.." &> /dev/null && pwd )"
FILES_DIR="${BASE_DIR}/build-wasm_files_to_copy/wasm"
TARGET=/var/www/venus/gui-v2
SSH="ssh -p ${SSH_PORT} -o ConnectTimeout=8"

if [ ! -f "${FILES_DIR}/index.html" ]; then
    echo "No staged bundle at ${FILES_DIR}. Build first." >&2
    exit 1
fi
if ! grep -q 'WASM Mem' "${FILES_DIR}/index.html"; then
    echo "Staged index.html has no [WASM Mem] instrumentation. Wrong bundle?" >&2
    exit 1
fi

echo -n "Reaching ${HOST}:${SSH_PORT}... "
nc -z -G 5 -w 5 "${HOST}" "${SSH_PORT}" || { echo "unreachable."; exit 1; }
echo "ok."

# Confirm this is actually a GX before writing anything to it.
echo -n "Confirming Venus OS... "
${SSH} "root@${HOST}" "test -d /opt/victronenergy && test -d ${TARGET}" \
    || { echo "not a GX, or ${TARGET} is missing."; exit 1; }
# BusyBox head needs -n 1; "head -1" is a GNU-ism and fails on the GX.
VERSION=$(${SSH} "root@${HOST}" "head -n 1 /opt/victronenergy/version 2>/dev/null")
echo "ok (${VERSION})."

echo "Making filesystem writable..."
${SSH} "root@${HOST}" "/opt/victronenergy/swupdate-scripts/remount-rw.sh"

# Back up to this machine, not to the device. A GX root filesystem runs at
# 98-99% full with gui-v2 itself accounting for ~16MB, so copying the directory
# aside on the device fills the disk instead of protecting anything.
BACKUP="${HOME}/Developer/victronenergy/gx-gui-v2-backups/${HOST}-$(date +%Y%m%d-%H%M%S)"
echo "Backing up current gui-v2 to ${BACKUP}..."
mkdir -p "${BACKUP}"
scp -P "${SSH_PORT}" -q -r "root@${HOST}:${TARGET}/*" "${BACKUP}/"

# The shell is small enough to keep on the device too, which makes the common
# rollback a one-liner that needs nothing from here.
${SSH} "root@${HOST}" "cd ${TARGET} && { test -f index.html.orig || cp index.html index.html.orig; }"

echo -n "Free space on the device before upload: "
${SSH} "root@${HOST}" "df -h / | tail -n 1 | awk '{print \$4}'"

echo "Uploading..."
scp -P "${SSH_PORT}" -r "${FILES_DIR}/"* "root@${HOST}:${TARGET}/"

echo -n "Verifying instrumentation... "
${SSH} "root@${HOST}" "grep -q 'WASM Mem' ${TARGET}/index.html" \
    || { echo "index.html on the device has no instrumentation."; exit 1; }
echo "ok."

# A truncated wasm transfer leaves a shell that loads and a module that does
# not, so check the payload rather than just the file size.
echo -n "Verifying wasm integrity... "
${SSH} "root@${HOST}" "cd ${TARGET} && test \"\$(gunzip -c venus-gui-v2.wasm.gz | sha256sum | cut -d' ' -f1)\" = \"\$(cut -d' ' -f1 venus-gui-v2.wasm.sha256)\"" \
    || { echo "checksum mismatch; the upload is incomplete."; exit 1; }
echo "ok."

# The MFD app builds the Remote Console iframe URL itself, so ?memdiag cannot be
# added from there. /debug is read from the server root, and nginx serves
# /var/www/venus, so this one file turns the logging on for every load.
echo -n "Enabling diagnostics via /debug... "
${SSH} "root@${HOST}" "printf 'gui-v2 wasm diagnostics enabled\n' > /var/www/venus/debug"
echo "ok."

echo
echo "Done. Every load now logs [WASM Mem]; no URL parameter needed."
echo "Roll back the shell:  ssh -p ${SSH_PORT} root@${HOST} 'cd ${TARGET} && cp index.html.orig index.html'"
echo "Roll back everything: scp -P ${SSH_PORT} -r ${BACKUP}/* root@${HOST}:${TARGET}/"
echo "Turn diagnostics off: ssh -p ${SSH_PORT} root@${HOST} 'rm /var/www/venus/debug'"
