package Mail::SpamAssassin::Plugin::CFM_Phishing;

# Asks cfm-web (/api/check-phish) whether a link of the mail is on the phishing
# list. Installed by cfm-clamav where there is a SpamAssassin
# (cfm-clamav-spamassassin.sh); never edit the copy on a node.
#
# It asks as little as it can. A burst of link-heavy mail once made ~2,800
# requests a minute, used up the node's API rate limit on cfm-web and had the
# node reported down (orion, 2026-12-30). So:
#   - a URL is asked once per mail, and its answer is kept in the spamd child;
#   - one mail asks at most cfm_phishing_max_lookups URLs, one of every host
#     before a second one of any;
#   - a 429 stops the asking for as long as cfm-web says, and repeated failures
#     stop it for this mail. What was not asked is logged: a mail that could not
#     be checked is not a clean one.

use strict;
use warnings;
use re 'taint';
use LWP::UserAgent;
use JSON::PP;
use Mail::SpamAssassin::Plugin;
use Mail::SpamAssassin::Logger ();

our @ISA = qw(Mail::SpamAssassin::Plugin);

use constant {
    CACHE_MAX    => 5000,  # URLs one spamd child remembers
    MAX_FAILURES => 2,     # failed requests before this mail stops asking
    BACKOFF_MAX  => 60,    # seconds; cfm-web's window is one minute
};

# Both belong to one spamd child: children do not share memory.
our %CACHE;                # url => [expires, is_phishing]
our $PAUSED_UNTIL = 0;     # after a 429

sub dbg  { Mail::SpamAssassin::Logger::dbg("CFM_PHISHING: $_[0]"); }
sub info { Mail::SpamAssassin::Logger::info("CFM_PHISHING: $_[0]"); }

sub new {
    my ($class, $mailsa) = @_;
    $class = ref($class) || $class;

    my $self = $class->SUPER::new($mailsa);
    bless($self, $class);

    $self->set_config($mailsa->{conf});
    $self->register_eval_rule("check_cfm_phishing");
    dbg("Plugin initialized");

    return $self;
}

sub set_config {
    my ($self, $conf) = @_;
    my @cmds = ({
        setting  => 'cfm_phishing_api',
        default  => '',
        type     => $Mail::SpamAssassin::Conf::CONF_TYPE_STRING,
        is_admin => 1,
    }, {
        # Not needed: /api/check-phish is public. Kept so that a .cf that sets
        # it still parses.
        setting  => 'cfm_phishing_token',
        default  => '',
        type     => $Mail::SpamAssassin::Conf::CONF_TYPE_STRING,
        is_admin => 1,
    }, {
        # Most URLs one mail may ask about. Fleet mail: median 5, p99 76.
        setting  => 'cfm_phishing_max_lookups',
        default  => 100,
        type     => $Mail::SpamAssassin::Conf::CONF_TYPE_NUMERIC,
        is_admin => 1,
    }, {
        # Seconds an answer is kept. 0 = no cache.
        setting  => 'cfm_phishing_cache_ttl',
        default  => 600,
        type     => $Mail::SpamAssassin::Conf::CONF_TYPE_NUMERIC,
        is_admin => 1,
    });

    $conf->{parser}->register_commands(\@cmds);
}

sub normalize_uri {
    my ($uri) = @_;
    $uri =~ s/[\?#].*$//s;    # strip ? and # and anything after

    if ($uri =~ m{^(https?://)([^/]+)(/?.*)}is) {
        return $1 . lc($2) . $3;    # the trailing slash stays
    }
    return $uri;
}

# The distinct URLs to ask about, one per host first, then the second of each
# host, and so on: a mail cannot hide its phishing link behind a hundred links
# to another site.
sub candidates {
    my ($uris) = @_;

    my (%seen, %by_host);
    foreach my $uri (sort keys %$uris) {
        next unless $uri =~ m{^https?://}i;
        next if $uri =~ /\.(png|jpe?g|gif|webp|bmp|svg)(?:[\?#].*)?$/i;

        foreach my $cleaned (@{ $uris->{$uri}->{cleaned} || [] }) {
            my $norm = normalize_uri($cleaned);
            next unless $norm && !$seen{$norm}++;
            my ($host) = $norm =~ m{^https?://([^/]+)}i;
            push @{ $by_host{ defined $host ? $host : '' } }, $norm;
        }
    }

    my @out;
    my @queues = map { $by_host{$_} } sort keys %by_host;
    while (@queues) {
        push @out, shift @$_ for @queues;
        @queues = grep { @$_ } @queues;
    }
    return @out;
}

sub cache_get {
    my ($url, $now) = @_;
    my $e = $CACHE{$url} or return undef;
    return $e->[1] if $e->[0] > $now;
    delete $CACHE{$url};
    return undef;
}

sub cache_put {
    my ($url, $hit, $now, $ttl) = @_;
    return if $ttl <= 0;
    if (keys %CACHE >= CACHE_MAX) {
        delete @CACHE{ grep { $CACHE{$_}[0] <= $now } keys %CACHE };
        %CACHE = () if keys %CACHE >= CACHE_MAX;
    }
    $CACHE{$url} = [ $now + $ttl, $hit ];
}

# One request. Returns (1|0) for an answer, (undef, retry_after) for a 429 and
# (undef) for any other failure.
sub ask {
    my ($ua, $conf, $url) = @_;

    # The URL is a form value: unescaped, a '&', '+' or '%' in it reached
    # cfm-web as another URL.
    my $value = $url;
    utf8::encode($value) if utf8::is_utf8($value);
    $value =~ s/([^A-Za-z0-9\-._~])/sprintf('%%%02X', ord($1))/ge;

    my $res = $ua->post(
        $conf->{cfm_phishing_api},
        'Content-Type' => 'application/x-www-form-urlencoded',
        'Accept'       => 'application/json',
        ($conf->{cfm_phishing_token} ? ('Token' => $conf->{cfm_phishing_token}) : ()),
        Content        => "url=$value",
    );

    if ($res->code == 429) {
        my $wait = $res->header('Retry-After');
        $wait = BACKOFF_MAX unless defined $wait && $wait =~ /^\d+$/ && $wait <= BACKOFF_MAX;
        return (undef, $wait || 1);
    }

    # 400: cfm-web answered, and says this is no URL it could ever list.
    return 0 if $res->code == 400;

    if (!$res->is_success) {
        dbg("API request failed: " . $res->status_line);
        return undef;
    }

    my $data = eval { decode_json($res->content) };
    unless ($data && ref $data eq 'HASH' && defined $data->{result}) {
        dbg("Invalid answer from API");
        return undef;
    }
    my $r = $data->{result};
    return (JSON::PP::is_bool($r) ? $r : $r eq 'true') ? 1 : 0;
}

sub check_cfm_phishing {
    my ($self, $pms) = @_;

    my $conf = $self->{main}->{conf};
    return 0 unless $conf->{cfm_phishing_api};

    my $ttl  = $conf->{cfm_phishing_cache_ttl};
    my $left = $conf->{cfm_phishing_max_lookups};

    my (@ask, $ua);
    foreach my $url (candidates($pms->get_uri_detail_list())) {
        my $known = cache_get($url, time);
        return $self->hit($pms, $url) if $known;
        push @ask, $url unless defined $known;
    }

    my ($failures, $stopped) = (0, '');
    while (@ask) {
        if    (time < $PAUSED_UNTIL)      { $stopped = 'cfm-web rate limit'; }
        elsif ($failures >= MAX_FAILURES) { $stopped = 'cfm-web does not answer'; }
        elsif ($left-- <= 0)              { $stopped = 'more links than cfm_phishing_max_lookups'; }
        last if $stopped;

        my $url = shift @ask;
        info("Checking URL: $url");

        # keep_alive: one TLS connection per mail, not one per link.
        $ua ||= LWP::UserAgent->new(timeout => 2, keep_alive => 1);
        my ($hit, $retry_after) = ask($ua, $conf, $url);

        if (!defined $hit) {
            push @ask, $url;    # still unanswered: asked again last, or counted
            if ($retry_after) { $PAUSED_UNTIL = time + $retry_after; }
            else              { $failures++; }
            next;
        }

        cache_put($url, $hit, time, $ttl);
        return $self->hit($pms, $url) if $hit;
    }

    info(scalar(@ask) . " link(s) NOT checked: $stopped") if $stopped;
    return 0;
}

sub hit {
    my ($self, $pms, $url) = @_;
    my $note = "CFM API full match: $url";
    dbg("Got full match: $url");
    $pms->test_log($note);
    $pms->got_hit("URI_CFM_PHISHING", "", score => undef, ruletag => $note);
    return 1;
}

1;
