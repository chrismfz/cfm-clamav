#!/usr/bin/perl
# The clamav plugin, run by a real SpamAssassin with a fake clamdscan.
#   prove tests/clamav.t
use strict;
use warnings;
no warnings 'once';
use FindBin;
use File::Temp qw(tempdir);
use POSIX ':sys_wait_h';
use Test::More;
use Mail::SpamAssassin;

my $dir = tempdir(CLEANUP => 1);
my $sa  = Mail::SpamAssassin->new({
    dont_copy_prefs => 1, local_tests_only => 1, use_bayes => 0, userstate_dir => $dir,
    rules_filename  => $dir, site_rules_filename => $dir,
    config_text     => <<"CF",
loadplugin Mail::SpamAssassin::Plugin::Check
util_rb_tld com net org
loadplugin ClamAV $FindBin::Bin/../spamassassin/clamav.pm
full CLAMAV eval:check_clamav()
score CLAMAV 5
CF
});

$sa->init(1);    # loads the plugin now, so that it does not reset $CLAMD_SCAN later

# What the plugin says when clamdscan does $_[0] (a line of sh).
sub scan {
    my ($sh) = @_;
    if (defined $sh) {
        open my $h, '>', "$dir/scan" or die $!;
        print $h "#!/bin/sh\nfor f; do :; done\n$sh\n";    # \$f = the mail
        close $h; chmod 0755, "$dir/scan";
    }
    $ClamAV::CLAMD_SCAN = defined $sh ? "$dir/scan" : "$dir/none";
    my $mail = $sa->parse("From: a\@example.com\nSubject: t\n\nhello\n");
    my $st   = $sa->check($mail);
    my @r    = ($st->get_tag('CLAMAVRESULT'), $st->get_names_of_tests_hit);
    $st->finish; $mail->finish;
    return @r;
}

my %case = (
    clean   => ['echo "$f: OK"; exit 0',                          qr/^No$/,                         0],
    virus   => ['echo "$f: Eicar-Test FOUND"; exit 1',            qr/^Yes \(Eicar-Test\)$/,         1],
    error   => ['echo "ERROR: Could not connect" >&2; exit 2',    qr/^Error \(ERROR: Could not/,    0],
    killed  => ['kill -9 $$',                                     qr/^Error \(clamdscan killed by/, 0],
    missing => [undef,                                            qr/^Error \(/,                    0],
);
for my $handler (0, 1) {
    # spamd's parent: a SIGCHLD handler that reaps every child.
    local $SIG{CHLD} = $handler ? sub { 1 while waitpid(-1, WNOHANG) > 0 } : 'DEFAULT';
    my $where = $handler ? 'in the spamd parent' : 'in a child';
    for my $c (sort keys %case) {
        my ($sh, $want, $hit) = @{ $case{$c} };
        my ($tag, $names) = scan($sh);
        like($tag, $want, "$c, $where");
        is(($names =~ /CLAMAV/ ? 1 : 0), $hit, "$c, $where: " . ($hit ? 'scores' : 'no score'));
    }
    is(ref $SIG{CHLD}, $handler ? 'CODE' : '', "$where: the SIGCHLD handler is put back");
}
is_deeply([ glob("/tmp/*.eml") ], [], 'no copy of a mail is left in /tmp');

done_testing();
