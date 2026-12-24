#!/usr/bin/perl
# Turns a script(1) recording into readable text.
# Usage: clean-log.pl RAW_LOG "Title" "What this run shows" > CLEAN.txt
# Removes only terminal mechanics (colour/cursor codes, carriage-return redraws, the gh spinner)
# and shortens Terraform's plan text for Gateway API CRDs (their full OpenAPI schemas).
use strict;
use warnings;

my ($raw, $title, $summary) = @ARGV;
open my $fh, '<:raw', $raw or die "cannot read $raw: $!";
my $t = do { local $/; <$fh> };
close $fh;
(my $base = $raw) =~ s{.*/}{};

$t =~ s/\e\][^\a\e]*(?:\a|\e\\)//g;     # OSC, e.g. the "]11;?" background-colour query
$t =~ s/\e\[[0-9;?]*[ -\/]*[@-~]//g;     # CSI: colours, cursor movement, erase line
$t =~ s/\e[()][0-9A-Za-z]//g;
$t =~ s/\e[=>78]//g;
$t =~ s/\r+\n/\n/g;                      # script(1) records CRLF (sometimes CR CR LF) line endings
$t =~ s/\r+\z//;
# A bare CR sends the cursor to column 0: keep what the terminal ended up showing.
$t = join "\n", map { my @p = split /\r/, $_, -1; @p ? $p[-1] : '' } split /\n/, $t, -1;
$t =~ s/\^D\x08\x08//g;                  # "^D" echoed then erased: script's stdin was closed
$t =~ s/[\x00-\x08\x0b-\x1f\x7f]//g;     # any other leftover control characters
$t =~ s/Working\.\.\.\n?//g;              # gh's spinner, erased on a real terminal

my (@out, $skip, $n);
for my $l (split /\n/, $t, -1) {
    if ($skip) {
        if ($l =~ /^  # \S/ || $l =~ /^Plan: /) {
            push @out, "      ... ($n lines of CustomResourceDefinition schema shortened here; full text in raw/$base)", '';
            $skip = 0;
        } else {
            $n++;
            next;
        }
    }
    push @out, $l;
    if ($l =~ /^  # kubernetes_manifest\.gateway_api\["CustomResourceDefinition\/[^"]+"\] will be created/) {
        ($skip, $n) = (1, 0);
    }
}

my $body = join "\n", @out;
$body =~ s/\A\s+//;
$body =~ s/\n{3,}/\n\n/g;
print "# $title\n# $summary\n",
      "# Cleaned copy of raw/$base: terminal control codes and spinner text removed",
      ($raw =~ /1205/ ? ", Gateway API CRD schemas shortened" : ""),
      ". Nothing else changed.\n\n", $body, "\n";
