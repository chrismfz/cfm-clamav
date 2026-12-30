package ClamAV;
use strict;
use warnings;
use File::Temp qw(tempfile);
use IPC::Open3;
use Symbol 'gensym';

our $CLAMD_SCAN = "/usr/local/bin/clamdscan";

# clamd config to hand clamdscan, first readable wins. clamdscan finds the
# clamd socket through it; without --config-file it reads its compiled-in
# default (/usr/local/etc/clamd.conf), which only nixpal-clamav ships.
#   cfm-clamav:    /etc/cfm-clamav/clamd.conf  (/run/cfm-clamd.sock)
#   nixpal-clamav: /usr/local/etc/clamd.conf   (/run/nixpal-clamd.sock)
our @CLAMD_CONFS = ("/etc/cfm-clamav/clamd.conf", "/usr/local/etc/clamd.conf");

use Mail::SpamAssassin;
use Mail::SpamAssassin::Plugin;
use Mail::SpamAssassin::Logger;

our @ISA = qw(Mail::SpamAssassin::Plugin);

sub new {
    my ($class, $mailsa) = @_;
    $class = ref($class) || $class;
    my $self = $class->SUPER::new($mailsa);
    bless($self, $class);
    $self->register_eval_rule("check_clamav");
    return $self;
}

sub check_clamav {
    my ($self, $pms, $fulltext) = @_;
    my $isspam = 0;
    my $header;

    dbg("ClamAV: Creating temporary file for scanning...");

    # Create a temp file to write the email content
    my ($fh, $filename) = tempfile(SUFFIX => '.eml', UNLINK => 0);  # Do not auto-unlink
    print $fh $$fulltext;
    close($fh);

    dbg("ClamAV: Temp file created: $filename");

    my @cmd = ($CLAMD_SCAN, "--no-summary", "--stdout");
    my ($conf) = grep { -r $_ } @CLAMD_CONFS;
    push @cmd, "--config-file=$conf" if defined $conf;
    push @cmd, $filename;
    dbg("ClamAV: Running command: @cmd");

    # List form: no shell. clamdscan's stderr is a line or two, so reading
    # stdout to EOF first cannot deadlock.
    my ($output, $errout, $exit, $signal) = ("", "");
    # At its start spamd scans a message of its own in the parent, whose SIGCHLD
    # handler reaps every child: it took clamdscan's exit status before the
    # waitpid below, which then read -1.
    local $SIG{CHLD} = 'DEFAULT';
    my ($in, $out, $err) = (undef, undef, gensym);
    my $pid = eval { open3($in, $out, $err, @cmd) };
    if ($pid) {
        close($in);
        local $/;
        $output = <$out> // "";
        $errout = <$err> // "";
        if (waitpid($pid, 0) == $pid) {
            $exit = $? >> 8;
            $signal = $? & 127;
        }
    }

    # clamdscan: 0 = clean, 1 = virus found, 2 = error (no socket, no config,
    # unreadable file...). An error must not read as "No", and neither must a
    # clamdscan that was killed: its exit code is 0.
    if (!defined $exit) {
        $header = "Error (cannot run $CLAMD_SCAN)";
        info("ClamAV: scan failed: cannot run $CLAMD_SCAN");
    } elsif ($signal) {
        $header = "Error (clamdscan killed by signal $signal)";
        info("ClamAV: scan failed: clamdscan killed by signal $signal");
    } elsif ($exit == 1 && $output =~ /: (.+) FOUND/) {
        my $virus_name = $1;
        dbg("ClamAV: Virus detected ($virus_name)");
        $header = "Yes ($virus_name)";
        $isspam = 1;
        $pms->test_log($virus_name);
    } elsif ($exit == 0) {
        dbg("ClamAV: No virus detected");
        $header = "No";
    } else {
        my $why = ($errout . $output) =~ /(ERROR:?\s*[^\n]+)/ ? $1 : "clamdscan exit $exit";
        $why =~ s/\s+$//;
        info("ClamAV: scan failed: $why");
        $header = "Error ($why)";
    }

    dbg("ClamAV: Final result - $header");
    $pms->set_tag('CLAMAVRESULT', $header);
    $pms->{msg}->put_metadata('X-Spam-Virus', $header);

    # **Explicitly delete the temp file**
    if (-e $filename) {
        unlink $filename or warn "ClamAV: Failed to delete temp file $filename: $!";
    }

    return $isspam;
}

1;
