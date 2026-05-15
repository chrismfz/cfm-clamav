# cfm-clamav

ClamAV repackaged for CFM infrastructure — CFM-managed configuration in
`/etc/cfm-clamav/`, systemd units (`cfm-clamd.service`,
`cfm-freshclam.service` + `.timer`), and the ModSecurity clamd-scan
helper. Replaces the legacy `nixpal-clamav` package via RPM
`Obsoletes`/`Provides`.

The Makefile fetches the upstream ClamAV `.rpm`, extracts it, overlays
the CFM configs and units, rebuilds it as `cfm-clamav-X.Y.Z-<date>.rpm`,
and optionally rsyncs it to a remote repo.

## Quick start

```sh
make fetch URL=https://www.clamav.net/downloads/production/clamav-1.5.2.linux.x86_64.rpm
make rpm
# → rpmbuild/RPMS/x86_64/cfm-clamav-1.5.2-YYYYMMDD.HHMMSS.x86_64.rpm

# or all-in-one:
make all URL=https://www.clamav.net/downloads/production/clamav-1.5.2.linux.x86_64.rpm
```

## Layout

| Path                                            | Purpose                              |
|-------------------------------------------------|--------------------------------------|
| `/etc/cfm-clamav/clamd.conf`                    | Daemon config (`%config(noreplace)`) |
| `/etc/cfm-clamav/freshclam.conf`                | Signature-updater config             |
| `/usr/lib/systemd/system/cfm-clamd.service`     | Daemon unit                          |
| `/usr/lib/systemd/system/cfm-freshclam.service` | One-shot signature update            |
| `/usr/lib/systemd/system/cfm-freshclam.timer`   | Runs the update every 4 hours        |
| `/usr/local/bin/cfm-modsec-clam-scan.sh`        | ModSecurity scan wrapper             |
| `/run/cfm-clamd.sock`                           | clamd UNIX socket                    |
| `/run/cfm-clamd.pid`                            | clamd PID file                       |
| `/var/log/cfm-clamd.log`                        | clamd log                            |
| `/var/log/cfm-freshclam.log`                    | freshclam log                        |
| `/var/log/cfm-clamav/quarantine/`               | ModSecurity quarantine area          |

The upstream ClamAV payload (binaries, libraries, man pages, docs)
ships at `/usr/local/` unchanged.

## Versioning

- `Version:` tracks the upstream ClamAV release (e.g. `1.5.2`).
- `Release:` is `YYYYMMDD.HHMMSS` — every rebuild against the same
  upstream version is a newer RPM as far as `dnf` is concerned, so
  config-only or signature-only rebuilds work cleanly without bumping
  the upstream version. Override on the command line if you need a
  custom release string:

  ```sh
  make rpm RPM_RELEASE=20260515.1
  ```

## Upgrade from `nixpal-clamav`

`dnf upgrade` is enough. The spec `Obsoletes` the old package; the
`%pre` scriptlet disables `nixpal-clamav.service`,
`nixpal-freshclam.timer`, and `nixpal-freshclam.service` before the
new payload lands; the `%post` scriptlet copies any existing
`/usr/local/etc/{clamd,freshclam}.conf` to
`/etc/cfm-clamav/<name>.from-nixpal` so admin edits can be diffed and
merged into the new conf.

## Make targets

```
make help          # list targets
make fetch URL=…   # download upstream RPM into original-rpm/
make stage         # extract + overlay (intermediate)
make rpm           # build binary RPM
make srpm          # build source RPM
make sync          # rsync newest RPM to REMOTE_HOST
make release       # rpm + sync
make all URL=…     # fetch + clean-stage + rpm
make clean         # drop build artifacts (keeps SPECS/ and original-rpm/)
make distclean     # also delete original-rpm/
```
