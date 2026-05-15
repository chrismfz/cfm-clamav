# FOR CPANEL

export PERL_MM_USE_DEFAULT=1
/usr/local/cpanel/3rdparty/perl/536/bin/perl -MCPAN -e 'install ClamAV::Client'
/usr/local/cpanel/3rdparty/perl/536/bin/perl -MCPAN -e 'CPAN::Shell->notest("install", "File::Scan::ClamAV")'

/usr/local/cpanel/3rdparty/perl/536/bin/cpanm --notest File::Scan::ClamAV
/usr/local/cpanel/3rdparty/perl/536/bin/cpanm --notest ClamAV::Client

yum install cpanel-perl-536-file-scan-clamav.noarch -y


# FOR DA / VMIN / VANILLA:


yum install perl-App-cpanminus -y
yum install perl-LWP-Protocol-https -y

cpanm --notest File::Scan::ClamAV
cpanm --notest ClamAV::Client

