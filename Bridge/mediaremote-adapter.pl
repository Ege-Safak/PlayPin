#!/usr/bin/perl
# Copyright (c) 2025 Jonas van den Berg
# BSD 3-Clause. PlayPin uses only the player stream and transport commands.

use strict;
use warnings;
use DynaLoader;

my ($framework, $operation, @args) = @ARGV;
die "Expected a framework and operation\n" unless defined $operation;
my $symbol;
if ($operation eq 'players' && !@args) {
    $symbol = 'adapter_players';
} elsif ($operation eq 'command' && (@args == 2 || @args == 3)) {
    my ($target, $command, $position) = @args;
    die "Invalid player target\n" if length($target) && $target !~ /\A[1-9][0-9]*:/;
    die "Invalid command\n" unless $command =~ /\A(?:0|1|2|4|5|12|13|24)\z/;
    if ($command == 24) {
        die "Invalid position\n" unless defined $position && $position =~ /\A[0-9]+\z/ && $position < 1e15;
    } elsif (defined $position) {
        die "Unexpected position\n";
    }
    $ENV{PLAYPIN_TARGET} = $target;
    $ENV{PLAYPIN_COMMAND} = $command;
    $ENV{PLAYPIN_POSITION} = $position // '';
    $symbol = 'adapter_command';
} else {
    die "Invalid operation\n";
}

my $handle = DynaLoader::dl_load_file("$framework/MediaRemoteAdapter", 0)
    or die "Failed to load MediaRemoteAdapter\n";
my $entry = DynaLoader::dl_find_symbol($handle, $symbol)
    or die "Missing entry point $symbol\n";
DynaLoader::dl_install_xsub('main::run_adapter', $entry);
run_adapter();
