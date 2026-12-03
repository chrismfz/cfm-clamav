#!/bin/bash
# --------------------------------------------------------------------------
# cfm-custom-sigs — fetch third-party ClamAV databases one by one.
#
# freshclam handles the official DBs and our own (cfm.myip.gr). Everything from
# third parties goes through here instead, because:
#   * one dead DatabaseCustomURL makes freshclam abort and skip every database
#     listed after it (urlhaus 410, 2026);
#   * a third-party DB gets more checks before clamd ever sees it.
#
# Each URL is independent. A new copy is installed only if it:
#   1. answers HTTP 200 with a non-empty body that is not an HTML page,
#   2. is not much smaller than the copy in use (truncation/poisoning guard),
#   3. loads in clamscan on its own,
#   4. flags nothing in the canary directories (known-good files).
# On any failure the copy in use is kept and the run exits non-zero, so the
# systemd unit shows as failed.
#
# Lists:  /etc/cfm-clamav/cfm-custom-sigs.conf        (shipped by the package)
#         /etc/cfm-clamav/cfm-custom-sigs.local.conf  (optional, per node)
# Tuning: /etc/sysconfig/cfm-custom-sigs (EL) or /etc/default/cfm-custom-sigs (Debian) (CANARY_DIRS, MIN_SIZE_PCT, ...)
# --------------------------------------------------------------------------
set -uo pipefail

CONF=${CONF:-/etc/cfm-clamav/cfm-custom-sigs.conf}
LOCAL_CONF=${LOCAL_CONF:-/etc/cfm-clamav/cfm-custom-sigs.local.conf}
FRESHCLAM_CONF=${FRESHCLAM_CONF:-/etc/cfm-clamav/freshclam.conf}
CLAMD_CONF=${CLAMD_CONF:-/etc/cfm-clamav/clamd.conf}
DBDIR=${DBDIR:-/usr/local/share/clamav}
CLAMSCAN=${CLAMSCAN:-/usr/local/bin/clamscan}
CLAMDSCAN=${CLAMDSCAN:-/usr/local/bin/clamdscan}
CLAMD_UNIT=${CLAMD_UNIT:-cfm-clamd.service}
# Known-good files every new DB is tried against. Add e.g. a WordPress core
# checkout via /etc/sysconfig/cfm-custom-sigs (EL) or /etc/default/cfm-custom-sigs (Debian).
CANARY_DIRS=${CANARY_DIRS:-/usr/local/share/doc/ClamAV /usr/local/bin}
# Refuse a new copy smaller than this % of the copy in use.
MIN_SIZE_PCT=${MIN_SIZE_PCT:-50}
LOCK=${LOCK:-/run/cfm-custom-sigs.lock}
STATE=$DBDIR/.cfm-custom-sigs.managed
UA="cfm-custom-sigs/1.0 (ClamAV)"

log() { logger -t cfm-custom-sigs -- "$*" 2>/dev/null; echo "$*"; }

exec 9>"$LOCK"
flock -n 9 || { log "another run is in progress"; exit 0; }

[ -r "$CONF" ] || { log "ERROR: $CONF missing; nothing done"; exit 1; }
[ -d "$DBDIR" ] || { log "ERROR: $DBDIR missing; nothing done"; exit 1; }

TMP=$(mktemp -d /var/tmp/cfm-custom-sigs.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
: >"$TMP/empty"

changed=0
failed=0
declare -A listed=()

mapfile -t urls < <(cat "$CONF" "$LOCAL_CONF" 2>/dev/null |
    sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -v '^$')

for url in "${urls[@]}"; do
    f=$(basename "${url%%\?*}")
    case "$f" in
    *.ndb | *.hdb | *.hsb | *.mdb | *.msb | *.ldb | *.cdb | *.crb | *.idb | \
        *.fp | *.sfp | *.ign | *.ign2 | *.ftm | *.pdb | *.gdb | *.wdb | *.yar | *.yara) ;;
    *) log "SKIP $url: not a ClamAV database extension"; failed=1; continue ;;
    esac
    if [ -n "${listed[$f]:-}" ]; then
        log "SKIP $url: $f is already listed from another URL"; failed=1; continue
    fi
    listed[$f]=1

    dst=$DBDIR/$f
    new=$TMP/$f
    zopt=()
    [ -s "$dst" ] && zopt=(-z "$dst")

    if ! code=$(curl -sSL --max-time 180 --retry 2 --retry-delay 5 -A "$UA" \
        "${zopt[@]}" -o "$new" -w '%{http_code}' "$url" 2>"$TMP/curl.err"); then
        log "FAIL $f: $(head -c 200 "$TMP/curl.err") — keeping the copy in use"
        failed=1; continue
    fi
    case "$code" in
    304) continue ;;
    200) ;;
    *) log "FAIL $f: HTTP $code from $url — keeping the copy in use"; failed=1; continue ;;
    esac
    [ -s "$new" ] || { log "FAIL $f: empty body — keeping the copy in use"; failed=1; continue; }
    # Mirrors that ignore If-Modified-Since: nothing to do if identical.
    if [ -f "$dst" ] && cmp -s "$new" "$dst"; then continue; fi

    if head -c 1024 "$new" | grep -qiE '<(!doctype|html|head|body)[ >]'; then
        log "BAD $f: body looks like an HTML page — keeping the copy in use"
        failed=1; continue
    fi
    if [ -s "$dst" ]; then
        old_sz=$(stat -c %s "$dst")
        new_sz=$(stat -c %s "$new")
        if ((new_sz * 100 < old_sz * MIN_SIZE_PCT)); then
            log "BAD $f: shrank from $old_sz to $new_sz bytes — keeping the copy in use"
            failed=1; continue
        fi
    fi
    if ! out=$("$CLAMSCAN" --no-summary -d "$new" "$TMP/empty" 2>&1); then
        log "BAD $f: does not load: $(printf '%s' "$out" | grep -m1 -iE 'error|malformed' | head -c 200)"
        failed=1; continue
    fi
    case "$f" in
    *.fp | *.sfp | *.ign | *.ign2 | *.ftm) ;; # allowlists / filetypes flag nothing
    *)
        # The ignore/allowlist files in use (cfm.ign2, sigwhitelist.ign2,
        # whitelist.fp, ...) apply here too, so a signature silenced
        # fleet-wide in cfm.ign2 no longer blocks its database. They must be
        # loaded BEFORE the database: with several -d, an .ign2 only drops
        # signatures loaded after it (clamd loading the whole dir gets it right).
        allow=()
        for a in "$DBDIR"/*.ign2 "$DBDIR"/*.ign "$DBDIR"/*.fp "$DBDIR"/*.sfp; do
            [ -s "$a" ] && allow+=(-d "$a")
        done
        # shellcheck disable=SC2086 # CANARY_DIRS is a space-separated list
        hits=$("$CLAMSCAN" --no-summary -r -i --max-filesize=25M "${allow[@]}" -d "$new" \
            $CANARY_DIRS 2>/dev/null | grep ' FOUND$')
        if [ -n "$hits" ]; then
            log "BAD $f: $(printf '%s\n' "$hits" | wc -l) false positive(s) on canary files, e.g. $(printf '%s' "$hits" | head -n1) — keeping the copy in use"
            failed=1; continue
        fi
        ;;
    esac

    if install -m 0644 "$new" "$DBDIR/.$f.new" && mv -f "$DBDIR/.$f.new" "$dst"; then
        log "UPDATED $f ($(stat -c %s "$dst") bytes)"
        changed=1
    else
        log "FAIL $f: could not install into $DBDIR"; failed=1
    fi
done

# Remove databases this script installed earlier that are no longer listed,
# unless freshclam now owns that name.
if [ -f "$STATE" ]; then
    while read -r f; do
        [ -n "$f" ] && [ -z "${listed[$f]:-}" ] || continue
        grep -qE "^[[:space:]]*DatabaseCustomURL[[:space:]].*/${f//./\\.}([?[:space:]]|$)" \
            "$FRESHCLAM_CONF" 2>/dev/null && continue
        if [ -f "$DBDIR/$f" ]; then
            rm -f "$DBDIR/$f" && log "REMOVED $f (no longer listed)" && changed=1
        fi
    done <"$STATE"
fi
if ((${#listed[@]})); then
    printf '%s\n' "${!listed[@]}" | sort >"$STATE.tmp" && mv -f "$STATE.tmp" "$STATE"
else
    : >"$STATE"
fi

if ((changed)) && systemctl is-active --quiet "$CLAMD_UNIT" 2>/dev/null; then
    "$CLAMDSCAN" --config-file="$CLAMD_CONF" --reload >/dev/null 2>&1 ||
        log "WARN: clamd reload failed (SelfCheck will pick the change up)"
fi

exit "$failed"
