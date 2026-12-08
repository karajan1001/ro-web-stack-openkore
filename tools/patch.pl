#!/usr/bin/env perl

use strict;
use warnings;

use Cwd;
use Encode;
use File::Copy;
use Getopt::Long;
use LWP::UserAgent;
use Net::FTP;
use YAML::Syck;

$|++;

sub ftp;

my $ua = LWP::UserAgent->new;

# Default options are for iRO.
# TODO: Consider putting the server-specific options in servers.txt (some of them are there already).
my $opt = get_options(
	{
		allow_url         => 'http://patch.1.online.ragnarok.warpportal.net/patch02/patch_allow.txt',
		list_url          => 'http://patch.1.online.ragnarok.warpportal.net/patch02/patch2.txt',
		download_base_url => 'ftp://ropatch2.gravityus.com/patch',
		git_dir           => "$ENV{HOME}/git/openkore/tables/iRO/official",
		download_dir      => "$ENV{HOME}/patches/iRO",
	}, {
		'allow_url=s'         => 'the "is patching currently allowed" URL',
		'check_files'         => 'force re-check of previously downloaded files',
		'download_base_url=s' => 'FTP URL to the patch server',
		'download_dir=s'      => 'directory for temporary downloaded files',
		'force|f'             => 'force download even if the allow-url says we are not allowed to',
		'git_dir=s'           => 'the files OpenKore cares about will be placed in this directory',
		'list_url=s'          => 'URL to the list of patch files',
	}
);

if ( !patch_allowed() ) {
	print "Patching is not currently allowed. You may use --force to force patching.\n";
	exit;
}

if ( !grep { -f "$_/grf_extract" } split ':', $ENV{PATH} ) {
	print "This program requires grf_extract. Please make sure it is in your \$PATH.\n";
	print "grf_extract is available at https://github.com/OpenKore/grf\n";
	exit;
}

mkdir $opt->{download_dir};

print 'Checking patch list... ';
my $patches = patch_list();
printf "done. Found [%d] patches.\n", scalar @$patches;

if ( $opt->{check_files} ) {
	print "Checking whether files have changed on the server.\n";
	foreach ( @$patches ) {
		my $file = "$opt->{download_dir}/$_";

		next if !-f $file;

		if ( ftp_data( $_ )->{size} && -s $file != ftp_data( $_ )->{size} ) {
			print "File [$_] has changed size. Renaming to [$_.bak] and downloading a new copy.\n";
			rename $file => "$file.bak";
			unlink "$file.yml";
		} elsif ( ftp_data( $_ )->{time} && ftp_data( $_ )->{time} != ( stat( $file ) )[9] ) {
			print "File [$_] has changed modification date. Renaming to [$_.bak] and downloading a new copy.\n";
			rename $file => "$file.bak";
			unlink "$file.yml";
		}
	}
}

my $recent_patches = [ grep {$_} ( reverse @$patches )[ 0 .. 40 ] ];

my $downloaded = 0;
foreach ( reverse @$recent_patches ) {
	my $url  = "$opt->{download_base_url}/$_";
	my $file = "$opt->{download_dir}/$_";

	next if -f $file;

	unlink "$file.yml";

	print "Downloading file [$file]... ";
	ftp->get( $_ => $file );
	print "done.\n";

	my $time = ftp_data( $_ )->{time};
	utime $time, $time, $file;
	$downloaded++;
}
print "No new files found.\n" if !$downloaded;

# Extract file lists from each gpf.
foreach ( reverse @$recent_patches ) {
	my $file = "$opt->{download_dir}/$_";

	next if $file !~ /\.g[pr]f$/o;
	next if !-f $file;
	next if -f "$file.yml";

	# Extract file list.
	my $data = backticks( 'grf_extract', $file );
	my @lines = split /\n/, $data;

	shift @lines;    # Loading GRF: ...
	shift @lines;    # # of files: ...

	my $files = { map {/^  (.*) \((\d+)\)/o} @lines };
	YAML::Syck::DumpFile( "$file.yml", $files );
}

# Extract file lists from each rgz.
foreach ( reverse @$recent_patches ) {
	my $file = "$opt->{download_dir}/$_";

	next if $file !~ /\.rgz$/o;
	next if !-f $file;
	next if -f "$file.yml";

	# Extract file list.
	my $data = backticks( 'rgz.pl', '-l', $file );
	my @lines = split /\n/, $data;

	my $files = { map { /^f\s+(\d+)\s+(.*)$/o ? ( $2 => $1 ) : () } @lines };
	YAML::Syck::DumpFile( "$file.yml", $files );
}

# Merge the gpf file lists together to find the latest version of each file.
my $latest = {};
foreach my $p ( reverse @$patches ) {
	my $yml = "$opt->{download_dir}/$p.yml";

	next if !-f $yml;

	my $files = YAML::Syck::LoadFile( $yml );
	$latest->{$_} ||= $p foreach keys %$files;
}
YAML::Syck::DumpFile( "$opt->{download_dir}/latest.yml", $latest );

# Extract the latest version of interesting files.
my $extracted = eval { YAML::Syck::LoadFile( "$opt->{download_dir}/extracted_files.yml" ) } || {};
my $extract_dir = "$opt->{download_dir}/extracted_files";
mkdir $extract_dir if !-d $extract_dir;
foreach ( sort keys %$latest ) {
	next if !/\.(txt|lua|lub|gat|gnd|rsw)$/;

	my ( $base ) = m{([^/\\]+)$};
	next if $extracted->{$_} && $latest->{$_} eq $extracted->{$_} && -f "$extract_dir/$base";

	if ( $latest->{$_} =~ /\.g[pr]f$/ ) {
		system 'grf_extract', "$opt->{download_dir}/$latest->{$_}", $_ => "$extract_dir/$base";
	} elsif ( $latest->{$_} =~ /\.rgz$/ ) {
		system 'rgz.pl', '-x', "$opt->{download_dir}/$latest->{$_}", $_ => "$extract_dir/$base";
	}

	# GRF files typically have a screwed up mix of UCS-2 and UTF-8. Fix them.
	fix_unicode_file( "$extract_dir/$base" ) if $base =~ /txt$/;

	$extracted->{$_} = $latest->{$_};
}

# New clients use iteminfo.lub instead of idnum2*.txt files. If we have an iteminfo.lub file, extract it.
convert_iteminfo_lub();

# The way we do this is by wrapping the lub in a piece of lua code which loads the lub, then writes out the data structures the lub sets up.
# We use https://github.com/ROClientSide/Translation/tree/master/Dev/Tools/SeperateItemInfo to extract the files.
sub convert_iteminfo_lub {
	return if !-f "$extract_dir/iteminfo.lub";

	my $separator_url  = 'https://github.com/ROClientSide/Translation/blob/master/Dev/Tools/SeperateItemInfo/SeperateItemInfo.lua?raw=true';
	my $separator_data = $ua->get( $separator_url );
	if ( $separator_data && $separator_data->is_success && $separator_data->content ) {
		open FP, '>', "$extract_dir/SeparateItemInfo.lua";
		print FP $separator_data->content;
		close FP;
	}

	return if !-f "$extract_dir/SeparateItemInfo.lua";

	# SeparateItemInfo.lua requires:
	#   1. Must be run with a 32-bit lua.
	#   2. iteminfo.lub must be named "itemInfo.lub" (case sensitive!).
	#   3. Must be run in the same directory as itemInfo.lub.
	my $cwd = Cwd::cwd;

	return if !chdir $extract_dir;
	rename 'iteminfo.lub' => 'itemInfo.lub';
	system 'lua32', 'SeparateItemInfo.lua';
	rename 'itemInfo.lub' => 'iteminfo.lub';
	chdir $cwd;

	if ( !-d "$extract_dir/idnum" ) {
		print "SeperateItemInfo.lua failed to extract data from itemInfo.lub.\n";
		return;
	}

	# Move all of the files from $extract_dir/idnum into $extract_dir, and delete the now-empty directory.
	opendir DIR, "$extract_dir/idnum";
	rename "$extract_dir/idnum/$_" => "$extract_dir/$_" foreach grep { -f "$extract_dir/idnum/$_" } readdir DIR;
	closedir DIR;
	rmdir "$extract_dir/idnum";

	# Replace all spaces with underscores in the item name table.
	local $/;
	open FP, '<', "$extract_dir/idnum2itemdisplaynametable.txt";
	my $txt = <FP>;
	close FP;
	$txt =~ s/ /_/gos;
	open FP, '>', "$extract_dir/idnum2itemdisplaynametable.txt";
	print FP $txt;
	close FP;

	# Fix unicode characters.
	fix_unicode_file( "$extract_dir/idnum2itemdisplaynametable.txt" );
	fix_unicode_file( "$extract_dir/idnum2itemdesctable.txt" );

	# Remove unnecessary zero-slot entries from itemslotcounttable.txt.
	local $/;
	open FP, '<', "$extract_dir/itemslotcounttable.txt";
	$txt = <FP>;
	close FP;
	$txt =~ s/^(\d+)#0#\n//gmos;
	open FP, '>', "$extract_dir/itemslotcounttable.txt";
	print FP $txt;
	close FP;
}

# The hat effect data source file is only in the kRO grf file. Grab a copy from github.
my $hat_url  = 'https://raw.githubusercontent.com/ROClientSide/kRO-RAW-Mains/master/data/luafiles514/lua%20files/hateffectinfo/hateffectinfo.lua';
my $hat_data = $ua->get( $hat_url );
if ( $hat_data && $hat_data->is_success && $hat_data->content ) {
	open FP, '>', "$extract_dir/hateffectinfo.lua";
	print FP $hat_data->content;
	close FP;
	$extracted->{'data\luafiles514\lua files\hateffectinfo\hateffectinfo.lua'} = $hat_url;
}
YAML::Syck::DumpFile( "$opt->{download_dir}/extracted_files.yml", $extracted );

# Convert the hat effect data into the files we need for OpenKore.
if ( -f "$extract_dir/hateffectinfo.lua" ) {
	convert_hat_effect_file( "$extract_dir/hateffectinfo.lua", "$extract_dir/hateffect_id_handle.txt", "$extract_dir/hateffect_name.txt" );
}

# Copy the files into the git directory.
my $map = {
	'idnum2itemdesctable.txt'        => 'itemsdescriptions.txt',
	'idnum2itemdisplaynametable.txt' => 'items.txt',
	'itemslotcounttable.txt'         => 'itemslotcounttable.txt',
	'mapnametable.txt'               => 'maps.txt',
	'questid2display.txt'            => 'quests.txt',
	'resnametable.txt'               => 'resnametable.txt',
	'skillnametable.txt'             => 'skillnametable.txt',
	'hateffect_id_handle.txt'        => '../../hateffect_id_handle.txt',
	'hateffect_name.txt'             => '../../hateffect_name.txt',
};
foreach ( sort keys %$map ) {
	next if !-f "$extract_dir/$_";
	printf "Copying [%s] to [%s].\n", $_, $map->{$_};
	File::Copy::cp "$extract_dir/$_" => "$opt->{git_dir}/$map->{$_}";
}

sub convert_hat_effect_file {
	my ( $lua_file, $id_file, $name_file ) = @_;

	return if !open FP, '<', $lua_file;
	local $/;
	binmode FP;
	my $data = <FP>;
	close FP;

	# Parse out the ids.
	my ( $enum_block ) = $data =~ /HatEFID = \{(.*?)\}/os;
	return if !$enum_block;
	my $ids = {};
	$ids->{$1} = $2 while $enum_block =~ /(\w+)\s*=\s*(\d+)/g;

	# Write the hat effect id file.
	open FP, '>', $id_file;
	print FP "$ids->{$_} $_\n" foreach sort { $ids->{$a} <=> $ids->{$b} } keys %$ids;
	close FP;

	# Also write a default name file, which is just the effect id without HAT_EF.
	open FP, '>', $name_file;
	foreach ( sort { $ids->{$a} <=> $ids->{$b} } keys %$ids ) {
		my $name = $_;
		$name =~ s/HAT_EF_//os;
		print FP "$_ $name\n";
	}
	close FP;
}

sub patch_allowed {
	$opt->{force} || $ua->get( $opt->{allow_url} )->content eq 'allow';
}

sub patch_list {

	#   [ grep {$_} map { m{^(?://)?(\d+)\s+([^/\s]+)$} && $2 } split /[\r\n]+/, $ua->get( $opt->{list_url} )->content ];
	[ grep {$_} map { m{^(\d+)\s+([^/\s]+)$} && $2 } split /[\r\n]+/, $ua->get( $opt->{list_url} )->content ];
}

sub ftp {
	our $ftp;
	if ( !$ftp ) {
		my $uri = URI->new( $opt->{download_base_url} );
		$ftp = Net::FTP->new( $uri->host, Debug => 1, Passive => 1 );
		$ftp->login;
		$ftp->binary;
		$ftp->cwd( $uri->path );
	}
	$ftp;
}

sub ftp_data {
	our $ftp_data_cache ||= {};
	$ftp_data_cache->{ $_[0] } ||= {    #
		time => ftp->mdtm( $_[0] ) || 0,
		size => ftp->size( $_[0] ) || 0,
	};
}

sub backticks {
	my ( @cmd ) = @_;

	my $pid = open( my $fp, '-|' );

	if ( !$pid ) {
		( $>, $) ) = ( $<, $( );
		exec( @cmd ) || die "Unable to exec program @cmd: $!\n";
	}

	local $/;
	my $output = <$fp>;
	close( $fp );

	$output;
}

sub fix_unicode_file {
	my ( $file ) = @_;

	# Read the GRF file.
	local $/;
	open FP, '<', $file;
	binmode FP;
	my $data = <FP>;
	close FP;

	$data = fix_unicode( $data );

	# Ensure exactly one trailing newline.
	$data =~ s/\n*$/\n/os;

	# Write the file out.
	open FP, '>', $file;
	binmode( FP, ':utf8' );
	print FP $data;
	close FP;
}

sub fix_unicode {
	my $text = Encode::decode('UTF-8', $_[0], Encode::FB_CROAK | Encode::LEAVE_SRC);
	die "NUL in patch text\n" if $text =~ /\0/;

	$text =~ s/^\x{FEFF}//;
	$text =~ s/\r\n?/\n/g;
	return join "\n", map { s/[\x09\x0B\x0C ]+$//; $_ } split "\n", $text;
}

sub get_options {
	my ( $opt_def, $opt_str ) = @_;

	# Add some default options.
	$opt_str = {
		'help|h' => 'this help',
		%$opt_str,
	};

	# Auto-convert underscored long names to dashed long names.
	foreach ( keys %$opt_str ) {
		my ( $name, $type ) = split '=';
		my @opts = split /\|/, $name;
		my ( $underscored ) = grep {/_/} @opts;
		my ( $dashed )      = grep {/-/} @opts;
		if ( $underscored && !$dashed ) {
			$dashed = $underscored;
			$dashed =~ s/_/-/g;
			splice @opts, ( length( $opts[-1] ) == 1 ? $#opts : @opts ), 0, $dashed;
			my $key = join '|', @opts;
			$key .= "=$type" if $type;
			$opt_str->{$key} = $opt_str->{$_};
			delete $opt_str->{$_};
		}
	}

	my $opt = {%$opt_def};
	my $success = GetOptions( $opt, keys %$opt_str );
	usage( $opt_def, $opt_str ) if $opt->{help} || !$success;

	$opt;
}

sub usage {
	my ( $opt_def, $opt_str ) = @_;
	my $maxlen = 0;
	my $opt    = {};
	foreach ( keys %$opt_str ) {
		my ( $name, $type ) = split '=';
		my ( $var ) = split /\|/, $name;
		my ( $long ) = reverse grep { length $_ != 1 } split /\|/, $name;
		my ( $short ) = grep { length $_ == 1 } split /\|/, $name;
		$maxlen = length $long if $long && $maxlen < length $long;
		$opt->{ $long || $short || '' } = {
			short   => $short,
			long    => $long,
			desc    => $opt_str->{$_},
			default => $opt_def->{$var}
		};
	}
	print "Usage: $0 [options]\n";
	foreach ( map { $opt->{$_} } sort keys %$opt ) {
		printf "  %2s %-*s  %s%s\n",    #
			$_->{short} ? "-$_->{short}" : '', $maxlen + 2, $_->{long} ? "--$_->{long}" : '', $_->{desc}, $_->{default} ? " (default: $_->{default})" : "";
	}
	exit;
}
