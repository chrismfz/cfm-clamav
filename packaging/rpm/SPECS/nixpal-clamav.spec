Name:           nixpal-clamav
Version:        1.5.2
Release:        20260406.145546
Summary:        ClamAV repackaged with custom paths, configs, and systemd units
License:        GPL
Source0:        nixpal-clamav-1.5.2.tar.gz
BuildArch:      x86_64

Requires:       systemd

%global debug_package %{nil}
%global __brp_check_rpaths %{nil}
%global __brp_check_rpaths_error %{nil}
%global __perl_requires %{nil}
%global __perl_provides %{nil}

%description
ClamAV repackaged by Nixpal. Installs to /usr/local with custom configurations,
custom systemd units (nixpal-clamav.service, nixpal-freshclam.timer), and the
ModSecurity ClamAV scan wrapper (nixpal-modsec-clam-scan.sh).

%prep
%setup -q

%build
# Nothing to compile — binary repackage

%install
# Copy entire /usr/local payload from the upstream RPM
mkdir -p %{buildroot}/usr/local/
cp -a usr/local/* %{buildroot}/usr/local/

# Install our custom systemd units
mkdir -p %{buildroot}/etc/systemd/system/
install -m 0644 etc/systemd/system/nixpal-clamav.service    %{buildroot}/etc/systemd/system/
install -m 0644 etc/systemd/system/nixpal-freshclam.service %{buildroot}/etc/systemd/system/
install -m 0644 etc/systemd/system/nixpal-freshclam.timer   %{buildroot}/etc/systemd/system/

# Auto-generate filelist — works for any ClamAV version without spec edits.
# Files and symlinks under /usr/local:
find %{buildroot}/usr/local \( -type f -o -type l \) \
    | sed "s|%{buildroot}||" | sort > %{_builddir}/nixpal-clamav-filelist.txt
# Directories under /usr/local (as %%dir so RPM doesn't claim /usr/local itself):
find %{buildroot}/usr/local -mindepth 1 -type d \
    | sed "s|%{buildroot}|%%dir |" | sort >> %{_builddir}/nixpal-clamav-filelist.txt
# Systemd units (outside /usr/local — explicit):
echo "/etc/systemd/system/nixpal-clamav.service"    >> %{_builddir}/nixpal-clamav-filelist.txt
echo "/etc/systemd/system/nixpal-freshclam.service" >> %{_builddir}/nixpal-clamav-filelist.txt
echo "/etc/systemd/system/nixpal-freshclam.timer"   >> %{_builddir}/nixpal-clamav-filelist.txt

%post
mkdir -p /usr/local/share/clamav
mkdir -p /var/log/nixpal-clamav/quarantine

if [ ! -f /usr/local/share/clamav/main.cvd ] && [ ! -f /usr/local/share/clamav/main.cld ]; then
    echo "Running initial freshclam..."
    /usr/local/bin/freshclam --quiet || :
fi

systemctl daemon-reload
systemctl enable --now nixpal-clamav.service      || :
systemctl enable --now nixpal-freshclam.timer     || :
systemctl is-active --quiet nixpal-clamav.service  && systemctl restart nixpal-clamav.service  || :
systemctl is-active --quiet nixpal-freshclam.timer && systemctl restart nixpal-freshclam.timer || :

if [ -x /usr/local/bin/nixpal-modsec-clam-scan.sh ]; then
    /usr/local/bin/nixpal-modsec-clam-scan.sh || :
fi

%preun
if [ $1 -eq 0 ]; then
    systemctl disable --now nixpal-clamav.service    || :
    systemctl disable --now nixpal-freshclam.timer   || :
    systemctl disable --now nixpal-freshclam.service || :
fi

%postun
systemctl daemon-reload || :

%files -f %{_builddir}/nixpal-clamav-filelist.txt

%changelog
* Sat Apr 06 2024 Chris <chris@nixpal.com> - 1.5.2-20260406
- Auto-generate %%files from buildroot — survives any ClamAV version bump
- Version tracks upstream ClamAV; Release is YYYYMMDD.HHMMSS for config-only rebuilds
