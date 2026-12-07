#########################################################################
#  OpenKore - UTF-8 text reader
#
#  Copryight (c) 2006 OpenKore Development Team
#
#  This software is open source, licensed under the GNU General Public
#  License, version 2.
#  Basically, this means that you're allowed to modify and distribute
#  this software. However, if you distribute modified versions, you MUST
#  also distribute the source code.
#  See http://www.gnu.org/licenses/gpl.html for the full license.
#########################################################################
##
# MODULE DESCRIPTION: UTF-8 text reader.
#
# A convenience class for reading text files encoded in UTF-8. If you're
# not familiar with UTF-8, Unicode or character encoding in general, then you
# should read <a href="http://www.joelonsoftware.com/articles/Unicode.html">this article
# by Joel on Software</a>.
#
# Invalid UTF-8 raises an exception with the file and line number.
#
# This class is to be used as follows:
# <pre class="example">
# use Utils::TextReader;
#
# my $reader = new Utils::TextReader("file.txt");
# while (!$reader->eof()) {
#    print $reader->readLine();
# }
# </pre>
package Utils::TextReader;

use strict;
use Encode qw(decode FB_CROAK);
use Translation qw( T TF );
use Utils::Exceptions;

##
# Utils::TextReader->new(String filename)
# Throws: FileNotFoundException, IOException
#
# Create a new TextReader and open the given file for reading.
sub new {
	my ($class, $file, $options) = @_;

	my $self = bless {}, $class;
	$self->{files} = [];
	$self->add( $file );
	$self->{process_includes} = defined $options->{process_includes} ? $options->{process_includes} : 1;
	$self->{hide_includes} = defined $options->{hide_includes} ? $options->{hide_includes} : 1;
	$self->{hide_comments} = defined $options->{hide_comments} ? $options->{hide_comments} : 1;

	$self;
}

sub DESTROY {
	close $_->{handle} foreach @{ $_[0]->{files} };
}

##
# void $TextReader->add($file)
# Throws: FileNotFoundException, IOException
#
# Add a file to the list of files to be processed. Files are processed in a LIFO manner.
sub add {
	my ( $self, $file, $options ) = @_;

	if ( @{ $self->{files} } ) {
		my ( $vol, $dir ) = File::Spec->splitpath( $self->{files}->[-1]->{file} );
		$file = File::Spec->catpath( $vol, $dir, $file );
	}

	if ( grep { $_->{file} eq $file } @{ $self->{files} } ) {
		IOException->throw( TF( 'File [%s] cannot include itself.', $file ) );
	}

	my $handle;
	if (! -e $file && $options->{create_if_missing}) {
		if (!open($handle, '>', $file)) {
			IOException->throw( TF( 'File [%s] cannot be created: $!', $file, $! ) );
		}
	} elsif (! -e $file) {
		FileNotFoundException->throw( error => TF( 'File [%s] does not exist.', $file ), filename => $file );
	} elsif (!open($handle, "<", $file)) {
		IOException->throw(error => $!);
	}

	push @{ $self->{files} }, { file => $file, line => 0, handle => $handle };
}

sub currentFile {
	$_[0]->{files}->[-1]->{file};
}

##
# boolean $TextReader->eof()
#
# Check whether end-of-file has been reached.
sub eof {
	my $self = shift;
	while (@{ $self->{files} } && eof $self->{files}->[-1]->{handle}) {
		my $file = pop @{ $self->{files} }; 
		close($file->{handle});
	}
	!@{ $self->{files} };
}

##
# String $TextReader->readLine()
# Requires: !$TextReader->eof()
# Throws: UTF8MalformedException
#
# Read one line from the file, including a possible newline character.
# UTF-8 BOM characters are automatically stripped.
sub readLine {
	my $self = $_[0];

	return if $self->eof;

	# Attempt to read a line from the current file.
	my $handle = $self->{files}->[-1]->{handle};
	my $line = <$handle>;
	$self->{files}->[-1]->{line}++;

	my $text = eval { decode('UTF-8', $line, FB_CROAK) };
	unless (defined $text && $text !~ /\0/) {
		my $file = $self->{files}->[-1];
		UTF8MalformedException->throw(
			error => "Malformed UTF-8 data at line $file->{line}.",
			textfileline => $file->{line},
			textfile => $file->{file},
		);
	}
	$line = $text;
	$line =~ s/\x{FEFF}//g;

	# Handle "!include".
	if ( $self->{process_includes} && $line =~ /^\s*!include\s+(.*?)\s*$/os ) {
		$self->add( "$1" );
		$line = $self->readLine if $self->{hide_includes};
	}
	if ( $self->{process_includes} && $line =~ /^\s*!include_create_if_missing\s+(.*?)\s*$/os ) {
		$self->add( "$1", { create_if_missing => 1 } );
		$line = $self->readLine if $self->{hide_includes};
	}

	# Hide comments and blank lines.
	if ( $self->{hide_comments} && $line =~ /^\s*(#|$)/os ) {
		$line = $self->readLine;
	}

	return $line;
}

1;
