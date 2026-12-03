#!/usr/bin/perl
# Loads Cove's Now Playing reader (libCoveNowPlaying.dylib) into this perl.
# /usr/bin/perl is signed by Apple, so it may read MediaRemote where Cove
# itself may not (macOS 15.4 and later). See cove_now_playing.c.
#
#   /usr/bin/perl cove-now-playing.pl /path/to/libCoveNowPlaying.dylib
use strict;
use warnings;
use DynaLoader;

my $library = shift @ARGV;
die "usage: cove-now-playing.pl LIBRARY\n" unless defined $library && -e $library;
my $handle = DynaLoader::dl_load_file($library, 0) or die "cannot load $library\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "cove_now_playing_run")
  or die "cove_now_playing_run not found in $library\n";
DynaLoader::dl_install_xsub("main::run", $symbol);
main::run();
