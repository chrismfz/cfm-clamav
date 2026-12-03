# cfm-clamav

ClamAV repackaged for CFM infrastructure — CFM-managed configuration in
`/etc/cfm-clamav/`, systemd units (`cfm-clamd.service`,
`cfm-freshclam.service` + `.timer`), the `cfm-custom-sigs` fetcher for
third-party signature databases, and the ModSecurity clamd-scan helper. Replaces the legacy `nixpal-clamav` package via RPM
`Obsoletes`/`Provides`.

The Makefile fetches the upstream ClamAV `.rpm`, extracts it, overlays
the CFM configs and units, rebuilds it as `cfm-clamav-X.Y.Z-<date>.rpm`
**and/or** `cfm-clamav_X.Y.Z-<date>_amd64.deb`, and optionally rsyncs
it to a remote repo.

## Quick start

```sh
make fetch URL=https://www.clamav.net/downloads/production/clamav-1.5.5.linux.x86_64.rpm
make rpm
# → rpmbuild/RPMS/x86_64/cfm-clamav-1.5.5-YYYYMMDD.HHMMSS.x86_64.rpm
make deb
# → build/deb/cfm-clamav_1.5.5-YYYYMMDD.HHMMSS_amd64.deb

# or all-in-one (RPM + DEB):
make all URL=https://www.clamav.net/downloads/production/clamav-1.5.5.linux.x86_64.rpm
```

## Layout

| Path                                            | Purpose                              |
|-------------------------------------------------|--------------------------------------|
| `/etc/cfm-clamav/clamd.conf`                    | Daemon config (`%config(noreplace)`) |
| `/etc/cfm-clamav/freshclam.conf`                | Signature-updater config (official + cfm.myip.gr only) |
| `/etc/cfm-clamav/cfm-custom-sigs.conf`          | Third-party DB list (replaced on every update) |
| `/etc/cfm-clamav/cfm-custom-sigs.local.conf`    | Per-node extra DB URLs (optional, yours) |
| `/usr/lib/systemd/system/cfm-clamd.service`     | Daemon unit                          |
| `/usr/lib/systemd/system/cfm-freshclam.service` | One-shot signature update            |
| `/usr/lib/systemd/system/cfm-freshclam.timer`   | Runs the update every 4 hours        |
| `/usr/lib/systemd/system/cfm-custom-sigs.service` | One-shot third-party DB fetch + checks |
| `/usr/lib/systemd/system/cfm-custom-sigs.timer` | Runs it hourly at :30                |
| `/usr/local/sbin/cfm-custom-sigs.sh`            | Third-party DB fetcher               |
| `/usr/local/bin/cfm-modsec-clam-scan.sh`        | ModSecurity scan wrapper             |
| `/run/cfm-clamd.sock`                           | clamd UNIX socket                    |
| `/run/cfm-clamd.pid`                            | clamd PID file                       |
| `/var/log/cfm-clamd.log`                        | clamd log                            |
| `/var/log/cfm-freshclam.log`                    | freshclam log                        |
| `/var/log/cfm-clamav/quarantine/`               | ModSecurity quarantine area          |

The upstream ClamAV payload (binaries, libraries, man pages, docs)
ships at `/usr/local/` unchanged.

## Versioning

- `Version:` tracks the upstream ClamAV release (e.g. `1.5.5`).
- `Release:` is `YYYYMMDD.HHMMSS` — every rebuild against the same
  upstream version is a newer RPM as far as `dnf` is concerned, so
  config-only or signature-only rebuilds work cleanly without bumping
  the upstream version. Override on the command line if you need a
  custom release string:

  ```sh
  make rpm RPM_RELEASE=20260515.1
  ```

The `.deb` uses the same scheme as its Debian revision
(`1.5.5-YYYYMMDD.HHMMSS`), so `apt`/`dpkg` likewise treat every rebuild
as an upgrade. `RPM_RELEASE=` overrides both.

## Debian package

`make deb` packs the **same staged tree** (upstream `linux.x86_64.rpm`
payload + CFM overlay) with `dpkg-deb`. The upstream ClamAV binaries are
self-contained under `/usr/local` (bundled `lib64/` libraries via
RPATH), so the exact payload runs unmodified on Debian/Ubuntu.

- Same paths as the RPM: configs in `/etc/cfm-clamav/` (dpkg conffiles ≈
  `%config(noreplace)`), units in `/usr/lib/systemd/system/`, payload in
  `/usr/local/`.
- The maintainer scripts (`preinst`/`postinst`/`prerm`/`postrm` under
  `packaging/debian/DEBIAN/`) mirror the RPM scriptlets: nixpal unit
  cleanup, legacy conf migration, first-install freshclam bootstrap,
  unit enable/restart. Keep them in sync with the spec when you change
  either.
- `Conflicts: clamav, clamav-daemon, clamav-freshclam` keeps the distro
  ClamAV out of the way.
- Build needs only `rpm2cpio`, `cpio`, `rpm` (for the version fallback)
  and `dpkg-deb` ≥ 1.19 — all present on Debian/Ubuntu (`apt install rpm`)
  and on EL hosts (`dnf install dpkg`), so both packages can be built
  from either side. No `fakeroot` needed (`--root-owner-group`).

## Signature databases

`freshclam` carries only the official databases and our own
(`https://cfm.myip.gr/clamav/…`). A single dead `DatabaseCustomURL` makes
freshclam abort and skip every database listed after it (urlhaus answered
410 in 2026), so **every third-party database** (Sanesecurity, InterServer,
R-fx/maldet via the cfm.myip.gr mirror) goes through `cfm-custom-sigs`
instead. It fetches each URL on its own and installs a new copy only if it:

1. answers HTTP 200 with a non-empty body that is not an HTML page,
2. is not much smaller than the copy in use (`MIN_SIZE_PCT`, default 50),
3. loads in `clamscan` on its own,
4. flags nothing in the canary directories (`CANARY_DIRS`, known-good files).

On any failure the copy in use is kept and the unit shows as failed. A
database dropped from the list is removed, unless freshclam now owns that
name. Tuning (`CANARY_DIRS`, `MIN_SIZE_PCT`, …) goes in
`/etc/sysconfig/cfm-custom-sigs` (EL) or `/etc/default/cfm-custom-sigs`
(Debian); add e.g. a WordPress core checkout to `CANARY_DIRS`.

`make check-sigs` (run by `make stage`) checks every URL: a dead one in
`freshclam.conf` fails the build, one in `cfm-custom-sigs.conf` is a
warning. Skip with `SKIP_SIG_CHECK=1`.

## Upgrade from `nixpal-clamav`

`dnf upgrade` is enough. The spec `Obsoletes` the old package; the
`%pre` scriptlet disables `nixpal-clamav.service`,
`nixpal-freshclam.timer`, and `nixpal-freshclam.service` before the
new payload lands; the `%post` scriptlet copies any existing
`/usr/local/etc/{clamd,freshclam}.conf` to
`/etc/cfm-clamav/<name>.from-nixpal` so admin edits can be diffed and
merged into the new conf. `nixpal-custom-sigs` is replaced the same way: its
units are disabled, `/usr/local/etc/nixpal-custom-sigs.local.conf` is copied
to `/etc/cfm-clamav/cfm-custom-sigs.local.conf`, and its record of installed
databases is taken over.

The clamd socket moves from `/run/nixpal-clamd.sock` to
`/run/cfm-clamd.sock`: on a CFM node set `CLAMD_SOCKET = /run/cfm-clamd.sock`
in `/etc/cfm/cfm.conf` (the cfm default) and restart cfm. Check anything else
that talks to the old socket (e.g. nixpal-clamav-spamd).

## Make targets

```
make help          # list targets
make fetch URL=…   # download upstream RPM into original-rpm/
make check-sigs    # verify signature URLs (run by make stage)
make stage         # extract + overlay (intermediate)
make rpm           # build binary RPM
make srpm          # build source RPM
make deb           # build Debian package
make sync          # rsync newest RPM + DEB (whichever exist) to REMOTE_HOST
make release       # rpm + deb + sync
make all URL=…     # fetch + clean-stage + rpm + deb
make clean         # drop build artifacts (keeps SPECS/ and original-rpm/)
make distclean     # also delete original-rpm/
```
