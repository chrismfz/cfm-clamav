#!/bin/sh

LOGDIR="/var/log/nixpal-clamav"
LOGFILE="$LOGDIR/modsec_clam_scan.log"
QUAR_DIR="$LOGDIR/quarantine"

# -------------------------------------------------------
# SELF-INSTALLATION MODE:
# If called with no args AND running as root, auto-create
# directories, permissions, log files.
# -------------------------------------------------------
if [ -z "$1" ] && [ "$(id -u)" = "0" ]; then
    echo "[modsec-clam-scan] Auto-setup starting..."

    # Create dirs
    mkdir -p "$LOGDIR" "$QUAR_DIR"
    echo "Created: $LOGDIR and $QUAR_DIR"

    # Set ownership: root:nobody (or apache)
    APACHE_USER="nobody"

    if id "$APACHE_USER" >/dev/null 2>&1; then
        chown root:"$APACHE_USER" "$LOGDIR" "$QUAR_DIR"
        chmod 0770 "$LOGDIR" "$QUAR_DIR"
        echo "Set perms: chown root:$APACHE_USER, chmod 0770"
    else
        echo "WARNING: Apache user '$APACHE_USER' not found! Adjust manually."
    fi

    # Create or fix logfile
    touch "$LOGFILE"
    chown root:"$APACHE_USER" "$LOGFILE"
    chmod 0660 "$LOGFILE"
    echo "Logfile ready: $LOGFILE"

    echo "[modsec-clam-scan] Setup complete."
    exit 0
fi

# ----------------------
# normal scanning logic
# ----------------------

echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") called FILE=$1" >> /tmp/modsec_clam_debug.log

# Prefer clamdscan (faster) else fallback to clamscan
if command -v clamdscan >/dev/null 2>&1; then
    SCANNER="clamdscan"
    SCANNER_OPTS="--fdpass --no-summary"
elif command -v clamscan >/dev/null 2>&1; then
    SCANNER="clamscan"
    SCANNER_OPTS="--no-summary"
else
    TS="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    echo "$TS scanner=none status=error msg=\"no clamdscan/clamscan found\"" >> "$LOGFILE"
    exit 0
fi

FILE="$1"

# --- QUARANTINE COPY BEFORE THE FILE DISAPPEARS ---
TS_SEC="$(date -u +%s)"
BASENAME="$(basename "$FILE")"
QFILE="$QUAR_DIR/${TS_SEC}_${BASENAME}"

if cp "$FILE" "$QFILE" 2>/dev/null; then
    QSTATUS="saved"
else
    QSTATUS="failed"
fi

# Extract metadata from env
IP="${MODSEC_REMOTE_ADDR:-$REMOTE_ADDR}"
XFF="${MODSEC_XFF:-}"
HOST="${MODSEC_HOST:-$HTTP_HOST}"
URI="${MODSEC_REQUEST_URI:-$REQUEST_URI}"
METHOD="${MODSEC_REQUEST_METHOD:-$REQUEST_METHOD}"
UA="${MODSEC_USER_AGENT:-$HTTP_USER_AGENT}"
REF="${MODSEC_REFERER:-$HTTP_REFERER}"
REQID="${MODSEC_UNIQUE_ID:-}"
FNAME="${MODSEC_FILENAME:-}"
FSIZE="${MODSEC_FILESIZE:-}"
SCRIPT="${MODSEC_SCRIPT_PATH:-}"
CTYPE="${MODSEC_CONTENT_TYPE:-}"

TS="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# Run scanner
OUT="$($SCANNER $SCANNER_OPTS "$FILE" 2>&1)"
RET="$?"

VERDICT="CLEAN"
SIG=""
RAW_OUT=$(printf '%s' "$OUT" | tr '\n' ' ')

if echo "$OUT" | grep -q "FOUND"; then
    VERDICT="INFECTED"
    SIG="$(echo "$OUT" | awk -F': ' '/FOUND/ {sub(/ FOUND.*/,"",$2); print $2; exit}')"
fi

{
    printf '%s ' "$TS"
    printf 'scanner=%s verdict=%s ' "$SCANNER" "$VERDICT"
    [ -n "$SIG" ] && printf 'sig="%s" ' "$SIG"
    printf 'file="%s" quarantine="%s" qstatus=%s ' "$FILE" "$QFILE" "$QSTATUS"
    [ -n "$FNAME" ] && printf 'filename="%s" ' "$FNAME"
    [ -n "$FSIZE" ] && printf 'filesize=%s ' "$FSIZE"
    [ -n "$HOST" ]  && printf 'host="%s" ' "$HOST"
    [ -n "$URI" ]   && printf 'uri="%s" ' "$URI"
    [ -n "$METHOD" ]&& printf 'method=%s ' "$METHOD"
    [ -n "$IP" ]    && printf 'ip=%s ' "$IP"
    [ -n "$XFF" ]   && printf 'xff="%s" ' "$XFF"
    [ -n "$UA" ]    && printf 'ua="%s" ' "$UA"
    [ -n "$REF" ]   && printf 'referer="%s" ' "$REF"
    [ -n "$SCRIPT" ]&& printf 'script="%s" ' "$SCRIPT"
    [ -n "$REQID" ] && printf 'reqid=%s ' "$REQID"
    [ -n "$CTYPE" ] && printf 'ctype="%s" ' "$CTYPE"
    printf 'raw="%s"' "$RAW_OUT"
    printf '\n'
} >> "$LOGFILE"

exit 0
