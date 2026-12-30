#!/bin/sh
# cfm-clamav-spamassassin.sh — put CFM's SpamAssassin plugins where there is a
# SpamAssassin, and do nothing anywhere else.
#
#   install [--quiet]  put the plugins in place (the package runs this)
#   remove             take them out again (the package runs this on uninstall)
#   status             say what was found and what is installed
#
# cfm-clamav is also for servers without SpamAssassin (mailcow, ngm: rspamd; or
# only clamd). The package does not depend on SpamAssassin, and this script
# never fails a package transaction: `install` and `remove` always exit 0.
#
# A plugin is tried first in a private copy of the config directory, with the
# server's own SpamAssassin. One that does not load there (a missing Perl
# module) is left out and the live directory is not touched: a broken plugin
# in it would stop spamd from starting.
#
# Installed SpamAssassin later? Run `cfm-clamav-spamassassin.sh install`.

R="${CFM_SA_ROOT:-}"          # tests only
SRC="$R/usr/share/cfm-clamav/spamassassin"
PLUGINS="CFM_Phishing clamav"
QUIET=""

say() { [ -n "$QUIET" ] || echo "cfm-clamav: $*"; }

# Sets SA (the spamassassin program) and DIR (its site config directory).
find_sa() {
    SA="" DIR=""
    for b in /usr/local/cpanel/3rdparty/bin/spamassassin \
             /usr/bin/spamassassin /usr/local/bin/spamassassin; do
        [ -x "$R$b" ] && { SA="$R$b"; break; }
    done
    [ -n "$SA" ] || return 1
    # EL, cPanel, DirectAdmin; then Debian / Ubuntu.
    for d in /etc/mail/spamassassin /etc/spamassassin; do
        [ -d "$R$d" ] && { DIR="$R$d"; return 0; }
    done
    return 1
}

# Does this server's SpamAssassin load plugin $1? Tried with its .pre files
# (they load the check engine) and nothing else of its config, so an unrelated
# problem in the server's rules does not count against us.
loads() {
    t="$(mktemp -d)" || return 1
    cp -L "$DIR"/*.pre "$t/" 2>/dev/null
    cp "$SRC/$1.pm" "$SRC/$1.cf" "$t/"
    if command -v timeout >/dev/null 2>&1; then
        LINT="$(timeout 120 "$SA" --lint --siteconfigpath="$t" -p /dev/null 2>&1 </dev/null)"
    else
        LINT="$("$SA" --lint --siteconfigpath="$t" -p /dev/null 2>&1 </dev/null)"
    fi
    rc=$?
    rm -rf "$t"
    return $rc
}

same() { cmp -s "$1" "$2"; }

# Write next to the target and rename: spamd never reads half a file.
put() {
    cp "$1" "$2.cfm-new" && chmod 0644 "$2.cfm-new" && mv -f "$2.cfm-new" "$2"
}

# Only a spamd that is running is restarted; one that is off stays off.
restart_spamd() {
    [ -z "$R" ] || { echo restart >> "$R/restarts"; return 0; }
    command -v systemctl >/dev/null 2>&1 || return 0
    for u in spamd spamassassin; do
        if systemctl is-active --quiet "$u.service" 2>/dev/null; then
            systemctl restart "$u.service" >/dev/null 2>&1 \
                || echo "cfm-clamav: WARNING: $u did not restart; check: systemctl status $u" >&2
            return 0
        fi
    done
}

do_install() {
    find_sa || { say "no SpamAssassin on this server: its plugins are not installed"; return 0; }
    changed=""
    for p in $PLUGINS; do
        [ -f "$SRC/$p.pm" ] && [ -f "$SRC/$p.cf" ] || continue
        same "$SRC/$p.pm" "$DIR/$p.pm" && same "$SRC/$p.cf" "$DIR/$p.cf" && continue
        if ! loads "$p"; then
            echo "cfm-clamav: WARNING: SpamAssassin plugin $p does not load here, left as it was:" >&2
            echo "$LINT" | head -n 5 | sed 's/^/    /' >&2
            continue
        fi
        # .pm first: a .cf without its plugin is an error, the reverse is not.
        if put "$SRC/$p.pm" "$DIR/$p.pm" && put "$SRC/$p.cf" "$DIR/$p.cf"; then
            say "SpamAssassin plugin $p installed in ${DIR#"$R"}"
            changed=1
        else
            echo "cfm-clamav: WARNING: cannot write $p to ${DIR#"$R"}" >&2
        fi
    done
    # Left behind by nixpal-clamav-spamd: a plugin whose every line was
    # commented out. Only the exact files it shipped.
    drop Phishing2.cf 9d98dfa8df52cdc751926eef4993664c
    drop Phishing2.pm 45f030d05d841095ac4df186f9863d72
    [ -z "$changed" ] || restart_spamd
    return 0
}

drop() {
    [ -f "$DIR/$1" ] || return 0
    [ "$(md5sum < "$DIR/$1" | cut -d' ' -f1)" = "$2" ] && rm -f "$DIR/$1"
    return 0
}

do_remove() {
    find_sa || return 0
    changed=""
    for p in $PLUGINS; do
        # .cf first, see above. A file that is not ours stays.
        if [ -f "$DIR/$p.cf" ] && same "$SRC/$p.cf" "$DIR/$p.cf"; then
            rm -f "$DIR/$p.cf"; changed=1
            same "$SRC/$p.pm" "$DIR/$p.pm" && rm -f "$DIR/$p.pm"
        fi
    done
    [ -z "$changed" ] || restart_spamd
    return 0
}

do_status() {
    if ! find_sa; then echo "SpamAssassin: not found (nothing to install)"; return 0; fi
    echo "SpamAssassin: ${SA#"$R"}, config in ${DIR#"$R"}"
    for p in $PLUGINS; do
        if same "$SRC/$p.pm" "$DIR/$p.pm" && same "$SRC/$p.cf" "$DIR/$p.cf"; then s="installed"
        elif [ -f "$DIR/$p.cf" ]; then s="another version is in place"
        else s="not installed"; fi
        echo "  $p: $s"
    done
}

[ "$2" = "--quiet" ] && QUIET=1
case "$1" in
    install) do_install; exit 0 ;;
    remove)  do_remove;  exit 0 ;;
    status)  do_status;  exit 0 ;;
    *) echo "usage: ${0##*/} install [--quiet] | remove | status" >&2; exit 2 ;;
esac
