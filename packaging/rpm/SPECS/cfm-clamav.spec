Name:           cfm-clamav
Version:        1.5.5
Release:        %{?build_release}%{!?build_release:1}%{?dist}
Summary:        ClamAV repackaged with CFM paths, configs, and systemd units
License:        GPL-2.0-or-later
URL:            https://github.com/chrismfz/cfm-clamav
Source0:        %{name}-%{version}.tar.gz
BuildArch:      x86_64

Requires:       systemd
Requires(post): systemd
Requires(preun): systemd
Requires(postun): systemd

Provides:       nixpal-clamav = %{version}-%{release}
Obsoletes:      nixpal-clamav < %{version}-%{release}
Conflicts:      clamav clamav-update clamav-server
# The SpamAssassin plugins moved here (since 1.5.5). There is deliberately no
# Requires on SpamAssassin or Perl: see %%posttrans.
Obsoletes:      nixpal-clamav-spamd <= 1.1.0

# Debian/Ubuntu build hosts lack the systemd rpm macros — fall back to
# the standard unit dir so `make rpm` works there too.
%{!?_unitdir: %global _unitdir /usr/lib/systemd/system}

# We ship prebuilt upstream binaries — disable rpath checks, perl dep
# autogeneration, and debug package generation.
%global debug_package %{nil}
%global __brp_check_rpaths %{nil}
%global __brp_check_rpaths_error %{nil}
%global __perl_requires %{nil}
%global __perl_provides %{nil}
# The two lines above do nothing on a current rpm: without these, rpmbuild reads
# our SpamAssassin plugins and adds Requires: perl(Mail::SpamAssassin), so dnf
# refuses the package (or pulls SpamAssassin in) on a server without it.
%global __requires_exclude_from ^/usr/share/cfm-clamav/.*$
%global __provides_exclude_from ^/usr/share/cfm-clamav/.*$

%description
ClamAV repackaged by CFM. Installs the upstream ClamAV binaries under
/usr/local with CFM-managed configuration in /etc/cfm-clamav/, systemd
units (cfm-clamd.service, cfm-freshclam.service + .timer), the
cfm-custom-sigs fetcher for third-party signature databases (validated one
by one before clamd sees them) and a ModSecurity clamd-scan wrapper. On a
server with SpamAssassin it also installs CFM's SpamAssassin plugins.
Replaces the legacy nixpal-clamav package.

%prep
%setup -q

%build
# Binary repackage — nothing to compile.

%install
# 1. Ship the upstream payload exactly as extracted (/usr/local and the
#    /usr/lib/.build-id entries the upstream RPM provides).
mkdir -p %{buildroot}
cp -a usr %{buildroot}/

# 2. CFM config root
install -d -m 0755 %{buildroot}%{_sysconfdir}/cfm-clamav
install -m 0644 etc/cfm-clamav/clamd.conf      %{buildroot}%{_sysconfdir}/cfm-clamav/clamd.conf
install -m 0644 etc/cfm-clamav/freshclam.conf  %{buildroot}%{_sysconfdir}/cfm-clamav/freshclam.conf
# Not %config: the shipped third-party list is replaced on every update;
# per-node extras go in cfm-custom-sigs.local.conf.
install -m 0644 etc/cfm-clamav/cfm-custom-sigs.conf %{buildroot}%{_sysconfdir}/cfm-clamav/cfm-custom-sigs.conf

# 3. Systemd units (in /usr/lib/systemd/system — distro-package location)
install -d -m 0755 %{buildroot}%{_unitdir}
install -m 0644 etc/systemd/system/cfm-clamd.service     %{buildroot}%{_unitdir}/cfm-clamd.service
install -m 0644 etc/systemd/system/cfm-freshclam.service %{buildroot}%{_unitdir}/cfm-freshclam.service
install -m 0644 etc/systemd/system/cfm-freshclam.timer   %{buildroot}%{_unitdir}/cfm-freshclam.timer
install -m 0644 etc/systemd/system/cfm-custom-sigs.service %{buildroot}%{_unitdir}/cfm-custom-sigs.service
install -m 0644 etc/systemd/system/cfm-custom-sigs.timer   %{buildroot}%{_unitdir}/cfm-custom-sigs.timer

# 4. ModSecurity scan helper
install -d -m 0755 %{buildroot}/usr/local/bin
install -m 0755 usr/local/bin/cfm-modsec-clam-scan.sh \
    %{buildroot}/usr/local/bin/cfm-modsec-clam-scan.sh

# 4b. Third-party signature fetcher
install -d -m 0755 %{buildroot}/usr/local/sbin
install -m 0755 usr/local/sbin/cfm-custom-sigs.sh \
    %{buildroot}/usr/local/sbin/cfm-custom-sigs.sh

# 4c. SpamAssassin plugins: passive files here; the script puts them in place
install -m 0755 usr/local/sbin/cfm-clamav-spamassassin.sh \
    %{buildroot}/usr/local/sbin/cfm-clamav-spamassassin.sh

# 5. Auto-generated filelist for the upstream payload under /usr/local.
#    Excludes the files we declare explicitly in %files so they aren't
#    listed twice. Survives any ClamAV version bump without spec edits.
find %{buildroot}/usr/local \( -type f -o -type l \) \
    ! -path "%{buildroot}/usr/local/bin/cfm-modsec-clam-scan.sh" \
    ! -path "%{buildroot}/usr/local/sbin/cfm-custom-sigs.sh" \
    ! -path "%{buildroot}/usr/local/sbin/cfm-clamav-spamassassin.sh" \
    | sed "s|%{buildroot}||" | sort > %{_builddir}/%{name}-files.txt
find %{buildroot}/usr/local -mindepth 1 -type d \
    | sed "s|%{buildroot}|%%dir |" | sort >> %{_builddir}/%{name}-files.txt
# Upstream .build-id entries, if present
if [ -d "%{buildroot}/usr/lib/.build-id" ]; then
    find %{buildroot}/usr/lib/.build-id \( -type f -o -type l \) \
        | sed "s|%{buildroot}||" | sort >> %{_builddir}/%{name}-files.txt
fi

%pre
# Upgrade path from legacy nixpal-clamav: stop+disable the old units
# before our payload lands so we don't race for the socket.
for u in nixpal-clamav.service nixpal-freshclam.timer nixpal-freshclam.service \
         nixpal-custom-sigs.timer nixpal-custom-sigs.service; do
    if systemctl list-unit-files "$u" >/dev/null 2>&1; then
        systemctl disable --now "$u" >/dev/null 2>&1 || :
    fi
done

%post
# Migrate legacy /usr/local/etc confs once, preserving admin edits as
# *.from-nixpal next to the new conf so the operator can diff & merge.
for f in clamd.conf freshclam.conf; do
    legacy="/usr/local/etc/$f"
    target="%{_sysconfdir}/cfm-clamav/$f.from-nixpal"
    if [ -f "$legacy" ] && [ ! -f "$target" ]; then
        cp -a "$legacy" "$target" || :
    fi
done

# nixpal-custom-sigs carry-over: the per-node list, and the record of which
# databases the script installed (so ones dropped later are still pruned).
if [ -f /usr/local/etc/nixpal-custom-sigs.local.conf ] && \
   [ ! -f %{_sysconfdir}/cfm-clamav/cfm-custom-sigs.local.conf ]; then
    cp -a /usr/local/etc/nixpal-custom-sigs.local.conf \
          %{_sysconfdir}/cfm-clamav/cfm-custom-sigs.local.conf || :
fi
if [ -f /usr/local/share/clamav/.nixpal-custom-sigs.managed ] && \
   [ ! -f /usr/local/share/clamav/.cfm-custom-sigs.managed ]; then
    mv /usr/local/share/clamav/.nixpal-custom-sigs.managed \
       /usr/local/share/clamav/.cfm-custom-sigs.managed || :
fi

# Run-time dirs
install -d -m 0755 /usr/local/share/clamav
install -d -m 0755 /var/log/cfm-clamav/quarantine

# Bootstrap signatures on first install only.
if [ $1 -eq 1 ]; then
    if [ ! -f /usr/local/share/clamav/main.cvd ] && [ ! -f /usr/local/share/clamav/main.cld ]; then
        /usr/local/bin/freshclam \
            --config-file=%{_sysconfdir}/cfm-clamav/freshclam.conf \
            --quiet || :
    fi
fi

systemctl daemon-reload || :
if [ $1 -ge 1 ]; then
    systemctl enable --now cfm-clamd.service     >/dev/null 2>&1 || :
    systemctl enable --now cfm-freshclam.timer   >/dev/null 2>&1 || :
    systemctl enable --now cfm-custom-sigs.timer >/dev/null 2>&1 || :
    systemctl is-active --quiet cfm-clamd.service && \
        systemctl restart cfm-clamd.service || :
    # Fetch the third-party databases now (they left freshclam.conf); in the
    # background so the package transaction does not wait on downloads.
    systemctl start --no-block cfm-custom-sigs.service >/dev/null 2>&1 || :
fi

# Self-install of the modsec scan helper (creates log dirs, perms)
if [ -x /usr/local/bin/cfm-modsec-clam-scan.sh ]; then
    /usr/local/bin/cfm-modsec-clam-scan.sh >/dev/null 2>&1 || :
fi

%preun
# $1 == 0 on uninstall, >= 1 on upgrade
if [ $1 -eq 0 ]; then
    systemctl disable --now cfm-clamd.service     >/dev/null 2>&1 || :
    systemctl disable --now cfm-freshclam.timer   >/dev/null 2>&1 || :
    systemctl disable --now cfm-freshclam.service >/dev/null 2>&1 || :
    systemctl disable --now cfm-custom-sigs.timer   >/dev/null 2>&1 || :
    systemctl disable --now cfm-custom-sigs.service >/dev/null 2>&1 || :
    /usr/local/sbin/cfm-clamav-spamassassin.sh remove || :
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || :

%posttrans
# SpamAssassin plugins, only where there is a SpamAssassin. In %%posttrans, not
# %%post: nixpal-clamav-spamd is removed after our %%post, and its %%preun
# deletes /etc/mail/spamassassin/clamav.{pm,cf}.
/usr/local/sbin/cfm-clamav-spamassassin.sh install || :

%files -f %{_builddir}/%{name}-files.txt
%dir %{_sysconfdir}/cfm-clamav
%config(noreplace) %{_sysconfdir}/cfm-clamav/clamd.conf
%config(noreplace) %{_sysconfdir}/cfm-clamav/freshclam.conf
%{_sysconfdir}/cfm-clamav/cfm-custom-sigs.conf
%{_unitdir}/cfm-clamd.service
%{_unitdir}/cfm-freshclam.service
%{_unitdir}/cfm-freshclam.timer
%{_unitdir}/cfm-custom-sigs.service
%{_unitdir}/cfm-custom-sigs.timer
/usr/local/bin/cfm-modsec-clam-scan.sh
/usr/local/sbin/cfm-custom-sigs.sh
/usr/local/sbin/cfm-clamav-spamassassin.sh
%dir /usr/share/cfm-clamav
/usr/share/cfm-clamav/spamassassin

%changelog
* Wed Dec 30 2026 Chris <chris@cfm.gr> - 1.5.5-1
- The SpamAssassin plugins (clamav, CFM_Phishing) move here from
  nixpal-clamav-spamd, which this package replaces. They are installed only
  where there is a SpamAssassin; elsewhere nothing happens.
- CFM_Phishing asks cfm-web about each URL once, keeps the answers, and stops
  when told to (429). Its .cf no longer carries a token.
- clamav plugin: a clamdscan killed by a signal reads "Error", not "No"; no
  more "clamdscan exit 72057594037927935" at every spamd start.
- cfm-custom-sigs: drop Sanesecurity shelter.ldb, whose BPFDoor signature
  matched clean binaries. Nodes delete their copy on the next run.
* Thu Dec 03 2026 Chris <chris@cfm.gr> - 1.5.5-1
- ClamAV 1.5.5.
- Parity with nixpal-clamav 1.5.5: third-party databases (Sanesecurity,
  InterServer, R-fx/maldet via the cfm.myip.gr mirror) move out of
  freshclam.conf to cfm-custom-sigs — fetched one by one, validated (HTTP,
  HTML, size, load, canary FP scan) before install, hourly timer.
- freshclam.conf keeps official + cfm.myip.gr only: drop urlhaus (410), add
  cfm.ign2 and cfm.ldb, twinclams.ldb now served by cfm-web.
- make check-sigs (run by make stage): a dead freshclam URL fails the build.
- Upgrade from nixpal-clamav carries over nixpal-custom-sigs.local.conf and
  the managed-DB record.
* Fri May 15 2026 Chris <chris@cfm.gr> - 1.5.2-1
- Renamed nixpal-clamav -> cfm-clamav; Obsoletes/Provides nixpal-clamav.
- Config moved to /etc/cfm-clamav/ with %%config(noreplace) semantics.
- Systemd units renamed: cfm-clamd, cfm-freshclam (.service + .timer).
- Freshclam timer now runs every 4 hours (was hourly).
- Units installed to %%{_unitdir} instead of /etc/systemd/system.
- Spec no longer sed-patched at build time; rpmbuild --define passes
  version and release.
- Self-generated %%files list survives upstream ClamAV version bumps.
