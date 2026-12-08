#########################################################################
#  OpenKore - Ragnarok Online Assistent
#
#  This software is open source, licensed under the GNU General Public
#  License, version 2.
#  Basically, this means that you're allowed to modify and distribute
#  this software. However, if you distribute modified versions, you MUST
#  also distribute the source code.
#  See http://www.gnu.org/licenses/gpl.html for the full license.
#
#  $Revision$
#  $Id$
#
#########################################################################
##
# MODULE DESCRIPTION: Internationalization support
#
# This module provides functions for internationalization support
# (conversion between character sets).

package I18N;

use strict;
use base qw(Exporter);
use Encode qw(encode decode FB_CROAK LEAVE_SRC);
use Plugins;

our @EXPORT_OK = qw(bytesToString stringToBytes UTF8ToString);

# Decode UTF-8 text received from the server before notifying plugins.
sub bytesToString {
	my $string = UTF8ToString($_[0]);
	Plugins::callHook('bytesToString', { string => \$string });
	return $string;
}

# Encode UTF-8 packet text, retaining a complete character prefix if bounded.
sub stringToBytes {
	my ($string, $byteLimit) = @_;
	return '' if defined $byteLimit && $byteLimit <= 0;
	my $bytes = encode('UTF-8', $string, FB_CROAK | LEAVE_SRC);
	return $bytes unless defined $byteLimit && length($bytes) > $byteLimit;

	$byteLimit-- while substr($bytes, $byteLimit, 1) =~ /[\x80-\xBF]/;
	return substr($bytes, 0, $byteLimit);
}

sub UTF8ToString {
	return decode('UTF-8', $_[0], FB_CROAK | LEAVE_SRC);
}

1;
