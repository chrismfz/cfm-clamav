#!/usr/bin/perl
# The nodes' SpamAssassin plugin, run by a real SpamAssassin against a fake
# cfm-web on loopback. Needs: spamassassin, libwww-perl, libhttp-daemon-perl.
#   prove tests/cfm_phishing.t
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use HTTP::Daemon;
use HTTP::Response;
use Test::More;
use Mail::SpamAssassin;
no warnings 'once';

my $PLUGIN = "$FindBin::Bin/../spamassassin/CFM_Phishing.pm";
my $dir    = tempdir(CLEANUP => 1);
my $BAD    = 'http://bad.example.net/a%2Fb&c+d/login';

# --- the fake cfm-web: logs "<connection> <url>", answers as $dir/mode says
my $srv = HTTP::Daemon->new(LocalAddr => '127.0.0.1', Listen => 20) or die "daemon: $!";
my $api = $srv->url . 'api/check-phish';
my $pid = fork // die;
if (!$pid) {
    my $n = 0;
    while (my $c = $srv->accept) {
        $n++;
        while (my $req = $c->get_request) {
            my ($v) = $req->content =~ /^url=(.*)$/s;
            $v =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
            open my $l, '>>', "$dir/log"; print $l "$n $v\n"; close $l;
            open my $m, '<', "$dir/mode"; chomp(my $mode = <$m>); close $m;
            my $res = HTTP::Response->new(200);
            $res->content($v eq $BAD ? '{"result":true}' : '{"result":"miss"}');
            if ($mode eq '429') { $res = HTTP::Response->new(429); $res->header('Retry-After' => 30); }
            if ($mode eq '500') { $res = HTTP::Response->new(500); }
            $res->header('Content-Length' => length($res->content // ''));
            $c->send_response($res);
        }
        $c->close;
    }
    exit 0;
}
END { if ($pid) { local $?; kill 'TERM', $pid; waitpid $pid, 0; } }

my $sa = Mail::SpamAssassin->new({
    dont_copy_prefs  => 1, local_tests_only => 1, debug => 'info', use_bayes => 0, userstate_dir => $dir,
    rules_filename   => $dir, site_rules_filename => $dir,
    config_text      => <<"CF",
loadplugin Mail::SpamAssassin::Plugin::Check
util_rb_tld com net org
loadplugin Mail::SpamAssassin::Plugin::CFM_Phishing $PLUGIN
cfm_phishing_api   $api
cfm_phishing_max_lookups 20
body     URI_CFM_PHISHING eval:check_cfm_phishing()
describe URI_CFM_PHISHING phishing
score    URI_CFM_PHISHING 3.5
CF
});

our (%CACHE, $PAUSED_UNTIL);
*CACHE        = \%Mail::SpamAssassin::Plugin::CFM_Phishing::CACHE;
*PAUSED_UNTIL = \$Mail::SpamAssassin::Plugin::CFM_Phishing::PAUSED_UNTIL;

my @LOG;
Mail::SpamAssassin::Logger::add(method => 'Testlog');
Mail::SpamAssassin::Logger::remove('stderr');

sub mode  { open my $m, '>', "$dir/mode"; print $m "$_[0]\n"; close $m; }
sub fresh {
    unlink "$dir/log"; @LOG = ();
    %CACHE = () unless $_[0];
    $PAUSED_UNTIL = 0 unless $_[0];
}
sub asked {
    my @l;
    if (open my $l, '<', "$dir/log") { chomp(@l = <$l>); @l = map { [split / /, $_, 2] } @l; }
    return @l;
}
sub scan {
    my $body = join "\n", map { "<a href=\"$_\">x</a>" } @_;
    my $mail = $sa->parse("From: a\@example.com\nTo: b\@example.com\nSubject: t\nMIME-Version: 1.0\n"
        . "Content-Type: text/html; charset=us-ascii\n\n<html><body>hello\n$body\n</body></html>\n");
    my $st   = $sa->check($mail);
    my @r    = ($st->get_names_of_tests_hit, $st->get_score);
    $st->finish; $mail->finish;
    return @r;
}

mode('ok');

# The eBay mails: the same page with another query, over and over.
fresh();
scan(map { "http://shop.example.org/sch/i.html?_nkw=$_" } 1 .. 40);
is(scalar(asked()), 1, 'a URL is asked once per mail, whatever its query');

scan(map { "http://shop.example.org/sch/i.html?_nkw=$_" } 50 .. 60);
is(scalar(asked()), 1, 'the next mail in this child uses the kept answer');

# A match, and the URL reaching cfm-web unchanged.
fresh();
(my $href = $BAD) =~ s/&/&amp;/g;
my ($names, $score) = scan('http://ok.example.org/', $href);
like($names, qr/URI_CFM_PHISHING/, 'a listed URL hits the rule');
cmp_ok(abs($score - 3.5), '<', 0.01, "and scores it once ($score)");
ok((grep { $_->[1] eq $BAD } asked()), 'the URL arrives as it is in the mail');

unlink "$dir/log";
($names) = scan($href);
like($names, qr/URI_CFM_PHISHING/, 'a kept hit still hits');
is(scalar(asked()), 0, 'without asking again');

# The cap, and a phishing link behind many links to another site.
fresh();
($names) = scan((map { "http://aaa.example.org/p$_" } 1 .. 60), $href);
like($names, qr/URI_CFM_PHISHING/, 'a phishing link is not hidden behind 60 links to one site');

fresh();
scan(map { "http://aaa.example.org/p$_" } 1 .. 60);
my @a = asked();
is(scalar(@a), 20, 'at most cfm_phishing_max_lookups per mail');
my %conn = map { $_->[0] => 1 } @a;
is(scalar(keys %conn), 1, 'over one connection');
ok((grep { /40 link\(s\) NOT checked: more links/ } @LOG), 'and what was not checked is logged');

# 429: stop at once, for the next mails too, and never keep it as an answer.
fresh(); mode('429');
scan(map { "http://h$_.example.org/" } 1 .. 10);
is(scalar(asked()), 1, 'a 429 stops the asking');
ok((grep { /10 link\(s\) NOT checked: cfm-web rate limit/ } @LOG), 'and is logged');
mode('ok');
scan('http://h1.example.org/');
is(scalar(asked()), 1, 'the pause covers the next mail');
$PAUSED_UNTIL = 0;
scan('http://h1.example.org/');
is(scalar(asked()), 2, 'after it the URL is asked: the 429 was not kept as a miss');

# cfm-web broken: two tries, not one per link.
fresh(); mode('500');
scan(map { "http://h$_.example.org/" } 1 .. 10);
is(scalar(asked()), 2, 'a broken cfm-web is asked twice per mail');
ok((grep { /10 link\(s\) NOT checked: cfm-web does not answer/ } @LOG), 'and is logged');

done_testing();

package Mail::SpamAssassin::Logger::Testlog;
BEGIN { $INC{'Mail/SpamAssassin/Logger/Testlog.pm'} = __FILE__; }
sub new         { return bless {}, shift; }
sub log_message { push @LOG, $_[2]; return 1; }
sub close_log   { }
