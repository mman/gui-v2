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

# Keep one backup; a second run must not overwrite the pristine copy with an
# already-instrumented one.
echo -n "Backing up current gui-v2 on the device... "
${SSH} "root@${HOST}" "test -d ${TARGET}.orig || cp -a ${TARGET} ${TARGET}.orig"
echo "at ${TARGET}.orig"

echo "Uploading..."
scp -P "${SSH_PORT}" -r "${FILES_DIR}/"* "root@${HOST}:${TARGET}/"

echo -n "Verifying... "
${SSH} "root@${HOST}" "grep -q 'WASM Mem' ${TARGET}/index.html" \
    || { echo "index.html on the device has no instrumentation."; exit 1; }
echo "ok."

echo
echo "Done. Load http://${HOST}/gui-v2/?memdiag for the full trace,"
echo "or just http://${HOST}/gui-v2/ for the two summary lines."
echo "To roll back: ssh -p ${SSH_PORT} root@${HOST} \\"
echo "  '/opt/victronenergy/swupdate-scripts/remount-rw.sh && rm -rf ${TARGET} && mv ${TARGET}.orig ${TARGET}'"
