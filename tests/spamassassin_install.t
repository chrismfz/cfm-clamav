#!/usr/bin/perl
# cfm-clamav-spamassassin.sh on servers with and without a SpamAssassin. Uses
# the SpamAssassin of this machine, behind the paths each panel has.
#   prove tests/spamassassin_install.t
use strict;
use warnings;
use FindBin;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Test::More;

my $TOP = "$FindBin::Bin/..";
my $SH  = "$TOP/custom-confs/cfm-clamav-spamassassin.sh";
my ($PRE) = grep { -e "$_/v320.pre" } '/etc/spamassassin', '/etc/mail/spamassassin';
plan skip_all => 'no SpamAssassin here' unless $PRE && -x '/usr/bin/spamassassin';

# A server: which spamassassin, and which config directory.
sub server {
    my ($bin, $dir) = @_;
    my $r = tempdir(CLEANUP => 1);
    make_path("$r/usr/share/cfm-clamav/spamassassin");
    copy($_, "$r/usr/share/cfm-clamav/spamassassin/") for glob("$TOP/spamassassin/*");
    if ($bin) { (my $d = "$r$bin") =~ s{/[^/]+$}{}; make_path($d); symlink '/usr/bin/spamassassin', "$r$bin"; }
    if ($dir) { make_path("$r$dir"); copy($_, "$r$dir/") for glob("$PRE/*.pre"); }
    return $r;
}
sub run { my ($r, @a) = @_; my $o = `CFM_SA_ROOT='$r' sh '$SH' @a 2>&1`; return ($? >> 8, $o); }
sub restarts { my $f = "$_[0]/restarts"; open my $h, '<', $f or return 0; my @l = <$h>; return scalar @l; }
sub put { open my $h, '>', $_[0] or die "$_[0]: $!"; print $h $_[1]; close $h; }

my $EL = '/etc/mail/spamassassin';

# No SpamAssassin (mailcow, ngm), or one without a config directory.
for (['nothing'], ['a program only', '/usr/bin/spamassassin'], ['a directory only', undef, $EL]) {
    my ($what, $bin, $dir) = @$_;
    my $r = server($bin, $dir);
    my ($rc, $out) = run($r, 'install');
    is($rc, 0, "$what: exit 0");
    like($out, qr/no SpamAssassin on this server/, "$what: says so");
    is_deeply([ glob("$r/etc/mail/spamassassin/{clamav,CFM}*") ], [], "$what: installs nothing");
    is(restarts($r), 0, "$what: restarts nothing");
    is((run($r, 'remove'))[0], 0, "$what: remove exits 0");
}

for (['cPanel', '/usr/local/cpanel/3rdparty/bin/spamassassin', $EL],
     ['DirectAdmin', '/usr/bin/spamassassin', $EL],
     ['Debian', '/usr/bin/spamassassin', '/etc/spamassassin']) {
    my ($what, $bin, $dir) = @$_;
    my $r = server($bin, $dir);
    my ($rc, $out) = run($r, 'install');
    is($rc, 0, "$what: exit 0") or diag $out;
    is(scalar(() = glob("$r$dir/{clamav,CFM_Phishing}.{pm,cf}")), 4, "$what: both plugins") or diag $out;
    is(restarts($r), 1, "$what: one restart");
    run($r, 'install');
    is(restarts($r), 1, "$what: an update that changes nothing restarts nothing");
    like((run($r, 'status'))[1], qr/CFM_Phishing: installed\n\s+clamav: installed/, "$what: status");
    my $lint = `/usr/bin/spamassassin --lint --siteconfigpath='$r$dir' -p /dev/null 2>&1`;
    is($?, 0, "$what: SpamAssassin accepts the result") or diag $lint;
    run($r, 'remove');
    is_deeply([ glob("$r$dir/{clamav,CFM}*") ], [], "$what: remove takes them out");
}

# The old package's files are replaced; its dead Phishing2 goes only if untouched.
{
    my $r = server('/usr/bin/spamassassin', $EL);
    put("$r$EL/CFM_Phishing.cf", "cfm_phishing_token old\n");
    put("$r$EL/Phishing2.cf", "body MINE /x/\n");
    run($r, 'install');
    open my $h, '<', "$r$EL/CFM_Phishing.cf"; my $cf = join '', <$h>;
    unlike($cf, qr/^\s*cfm_phishing_token/m, 'the old .cf and its token are replaced');
    ok(-e "$r$EL/Phishing2.cf", 'a changed Phishing2.cf stays');
}

# A plugin that does not load is left out, the live directory untouched, the
# other one installed, and the package still installs.
{
    my $r = server('/usr/bin/spamassassin', $EL);
    put("$r$EL/CFM_Phishing.pm", "old\n");
    put("$r/usr/share/cfm-clamav/spamassassin/CFM_Phishing.pm", "package X; use No::Such::Module; 1;\n");
    my ($rc, $out) = run($r, 'install');
    is($rc, 0, 'a plugin that does not load: exit 0');
    like($out, qr/WARNING: SpamAssassin plugin CFM_Phishing does not load.*No.*Such/s, 'says why');
    open my $h, '<', "$r$EL/CFM_Phishing.pm"; is(<$h>, "old\n", 'the live file is untouched');
    ok(!-e "$r$EL/CFM_Phishing.cf", 'and not half installed');
    ok(-e "$r$EL/clamav.cf", 'the other plugin is installed');
}

# A problem already in the server's own rules is not ours.
{
    my $r = server('/usr/bin/spamassassin', $EL);
    put("$r$EL/zz.cf", "this is not a rule\n");
    run($r, 'install');
    ok(-e "$r$EL/CFM_Phishing.cf", 'installs beside a broken local rule');
}

# remove keeps a file somebody changed.
{
    my $r = server('/usr/bin/spamassassin', $EL);
    run($r, 'install');
    put("$r$EL/clamav.cf", "# mine\n");
    run($r, 'remove');
    ok(-e "$r$EL/clamav.cf" && -e "$r$EL/clamav.pm", 'remove leaves a changed plugin alone');
}

# This repository and the packages are public.
is(`grep -nE '^[^#]*(token|secret|passw)[^ ]* +[^ ]+' $TOP/spamassassin/*.cf`, '', 'no credential in a .cf');

done_testing();
