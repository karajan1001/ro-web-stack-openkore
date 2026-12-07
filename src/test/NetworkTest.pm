# Unit test for Network
package NetworkTest;

use strict;
use Encode qw(encode);
use FileParsers qw(parseRecvpackets);
use FindBin qw($RealBin);
use Test::More;
use Misc;
use Network::Receive;
use Network::Send;

sub start {
	my %tests = (
		'Network::Receive' => [
			{
				switches => ['quest_update_mission_hunt'],
				mobs => [
					{questID => 1001, mobID => 2001, count => 10},
					{questID => 1002, mobID => 2002, count => 100},
				]
			},
		],
		'Network::Send' => [
			{
				switches => ['reconstruct_master_login', 'parse_master_login'],
				version => 1,
				master_version => 123456,
				username => 'username',
				password => 'password',
			},
			{
				switches => ['reconstruct_buy_bulk_vender', 'parse_buy_bulk_vender'],
				items => [
					{itemIndex => 0, amount => 1},
					{itemIndex => 2, amount => 30000},
				]
			},
		],
	);

	for my $serverType (qw(
		0
		bRO
		cRO
		idRO
		iRO
		kRO
		rRO
		Sakray
		tRO
		twRO
		Zero
		kRO_RagexeRE_0
	)) {
		subtest "serverType $serverType" => sub {
			for my $module (keys %tests) {
				SKIP: {
					# kRO has too many base classes (more than 100), and perl dies trying to load it
					skip 'known to be broken', 1 if $serverType =~ /^(rRO)$/;
					my $instance = eval { $module->create(undef, $serverType) };
					ok($instance, "create $module") or skip 'failed', 1;

					skip 'broken packet_list', 1 if $serverType =~ /^(rRO)$/;

					for (keys %{$instance->{packet_lut}}) {
						subtest sprintf('$_{packet_list}{$_{packet_lut}{%s}}', $_) => sub { SKIP: {
							ok(my $handler = $instance->{packet_list}{$instance->{packet_lut}{$_}}, 'exists') or skip 'failed', 1;
							is($_, $handler->[0], 'matches');
							done_testing();
						}}
					}

					# do not test kRO tree further
					next if $serverType =~ /^kRO/;

					for my $expected (@{$tests{$module}}) {
						subtest "@{$expected->{switches}}" => sub { SKIP: {
							my @callbacks;

							subtest 'callbacks exist' => sub {
								for my $switch (@{$expected->{switches}}) {
									ok(push @callbacks, $instance->can($switch), $switch);
								}
								done_testing();
							} or skip 'failed', 1;
							
							if ( $serverType =~ /^(bRO|idRO|tRO)$/) { # different login packet. Parser is not implemented 2021-02-15
								done_testing();
								next;
							}
							my $got = Storable::dclone($expected);
							for my $callback (@callbacks) {
								$instance->$callback($got);
							}

							# there may be additional keys after reconstruct_callback
							$got = reduce_struct($got, $expected);					
							is_deeply($got, $expected, 'test data');
							done_testing();
						}}
					}
				}
			}
			done_testing();
		}
	}
	test_item_move_failed();
	test_utf8_name_fields();
}

sub reduce_struct {
	my ($got, $expected) = @_;

	ref $got eq 'HASH' ? {map { exists $expected->{$_} ? ($_ => reduce_struct($got->{$_}, $expected->{$_})) : () } keys %$got}
	: ref $got eq 'ARRAY' ? [List::MoreUtils::pairwise { reduce_struct($a, $b) } @$got, @$expected]
	: $got
}


# ZC_MOVE_ITEM_FAILED (0AA7) is defined independently in ServerType0 and
# kRO::Sakexe_0; verify both protocol families with captured failure packets.
sub test_item_move_failed {
	for my $serverType (0, 'kRO_Sakexe_0', 'kRO_RagexeRE_2021_11_03') {
		subtest "0AA7 serverType $serverType" => sub {
			my $receiver = Network::Receive->create(undef, $serverType);
			ok($receiver, 'receive parser created');

			is_deeply($receiver->{packet_list}{'0AA7'},
				['item_move_failed', 'v2', [qw(index amount)]],
				'item move failure maps to two 16-bit fields');

			for my $case ([2, 12], [3, 14], [4, 2]) {
				my ($index, $amount) = @$case;
				subtest "index=$index amount=$amount" => sub {
					my @warnings;
					local *Network::Receive::warning = sub { push @warnings, $_[0]; };

					my $args = $receiver->parse(pack('v3', 0x0AA7, $index, $amount), $receiver);
					ok($args, 'packet recognized and handled');
					is($args->{switch}, '0AA7', 'packet ID');
					is($args->{index}, $index, 'decoded item index');
					is($args->{amount}, $amount, 'decoded item quantity');
					is_deeply(\@warnings,
						["Item move failed (index: $index, amount: $amount).\n"],
						'server rejection reported');
					done_testing();
				};
			}
			done_testing();
		};
	}
}

sub test_utf8_name_fields {
	subtest 'RO Web Stack fixed-width name fields' => sub {
		local $I18N::masterServer = {serverEncoding => 'UTF-8'};
		local $Network::Send::masterServer = $I18N::masterServer;
		local %Network::PacketParser::rpackets;
		parseRecvpackets("$RealBin/../../tables/kRO/Ragexe_2021_11_03/recvpackets.txt", \%Network::PacketParser::rpackets);
		my $sender = Network::Send->create(undef, 'kRO_RagexeRE_2021_11_03');
		my $packet;
		local *Network::Send::sendToServer = sub { $packet = $_[1]; };

		my @cases = (
			['ASCII at 23 bytes', 'a' x 23, 'a' x 23],
			['ASCII above 23 bytes', 'a' x 24, 'a' x 23],
			['Chinese at 23 bytes', ('a' x 20) . "\x{4e2d}", ('a' x 20) . "\x{4e2d}"],
			['Chinese across byte 23', ('a' x 22) . "\x{4e2d}", 'a' x 22],
			['Korean across byte 23', ("\x{d55c}" x 8), "\x{d55c}" x 7],
			['four-byte code point across byte 23', ('a' x 21) . "\x{1f600}", 'a' x 21],
		);
		for my $case (@cases) {
			my ($label, $name, $expected_name) = @$case;
			my $expected = pack('Z24', encode('UTF-8', $expected_name));
			$sender->sendCharCreate(3, $name, 2, 1, 0, 0);
			is(length($packet), 36, "$label: character creation packet size");
			is(substr($packet, 2, 24), $expected, "$label: character creation name");
			is(unpack('C', substr($packet, 26, 1)), 3, "$label: slot follows the name field");
			$sender->sendPrivateMsg($name, "\x{4e2d}\x{d55c} hi");
			is(substr($packet, 4, 24), $expected, "$label: whisper recipient");
			is(substr($packet, 28), encode('UTF-8', "\x{4e2d}\x{d55c} hi\0"), "$label: whisper body");
			is(unpack('v', substr($packet, 2, 2)), length($packet), "$label: whisper byte length");
		}

		for my $case (['Western', 'cp1252', "Caf\x{e9}"], ['Korean', 'cp949', "\x{d55c}\x{ad6d}"], ['GBK', 'GBK', "\x{4e2d}\x{6587}"]) {
			my ($encoding, $codepage, $name) = @$case;
			$I18N::masterServer->{serverEncoding} = $encoding;
			my $expected = pack('Z24', encode($codepage, $name));
			$sender->sendCharCreate(3, $name, 2, 1, 0, 0);
			is(substr($packet, 2, 24), $expected, "$encoding character creation name");
			$sender->sendPrivateMsg($name, 'hello');
			is(substr($packet, 4, 24), $expected, "$encoding whisper recipient");
		}
	};
}

1;
