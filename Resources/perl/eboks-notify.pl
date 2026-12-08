#!/usr/bin/perl
# Fetch new e-Boks and Digital Post messages and e-mail them via Apple Mail.
# PostBud: credentials arrive on STDIN (CPR, then password), one per line.
#
# e-Boks ("Post fra virksomheder") is read through Net::Eboks.
# Digital Post ("Post fra det offentlige": kommune, Skat and other public
# authorities) is read from the state's Digital Post API with the login that
# eboks-auth-mitid stores in digitalpost.json. Reading it changes nothing:
# letters stay unread there.
use strict;
use warnings;
use utf8;
use Net::Eboks;
# PostBud: use macOS's current CA list. The CA list bundled with the system perl
# no longer verifies login.nemlog-in.dk, which made the MitID login fail with
# "SSL connect attempt failed".
use IO::Socket::SSL ();
IO::Socket::SSL::set_defaults(SSL_ca_file => '/etc/ssl/cert.pem') if -r '/etc/ssl/cert.pem';
use File::Path qw(make_path);
use POSIX qw(strftime);
use Encode ();
use JSON::XS qw(decode_json encode_json);
use HTTP::Request;
use HTTP::Request::Common ();
use IO::Lambda::HTTP::UserAgent;
use Time::Local qw(timegm);

my $TO     = $ENV{EBOKS_MAIL_TO} // '';   # empty: save to the folder only
my $HOME   = $ENV{HOME};
my $DIR    = $ENV{POSTBUD_DIR} // "$HOME/Library/Application Support/PostBud";
my $SEEN   = "$DIR/seen.txt";
my $STORE  = $ENV{POSTBUD_STORE} || "$DIR/documents";
my $DPFILE = "$DIR/digitalpost.json";
my $DPSEEN = "$DIR/seen-digitalpost.txt";
my $DPEXPIRED = "$DIR/digitalpost.expired";
my $DPAPI  = 'https://gateway.digitalpost.dk/apis/v1';
my $FOLDERS  = "$DIR/folders.tsv";
my $MAILFAIL = "$DIR/mail-failures";
my $mail_failed_this_run = 0;
my $DPFIRST_DAYS = 14;   # first Digital Post run: send letters from the last two weeks

sub log_msg { print strftime('%Y-%m-%d %H:%M:%S ', localtime), @_, "\n" }

sub applescript_str {
	my $s = shift // '';
	$s =~ s/\\/\\\\/g;
	$s =~ s/"/\\"/g;
	return qq("$s");
}

sub fs { Encode::encode_utf8(shift) }   # character path -> file system bytes

sub notify {
	my ($title, $subtitle) = @_;
	my $note = "display notification " . applescript_str($title) .
		" with title \"PostBud\" subtitle " . applescript_str($subtitle);
	if (open my $osa, '|-', 'sh', '-c', 'exec osascript - >/dev/null') { binmode $osa, ':utf8'; print $osa $note; close $osa }
}

# Stores one letter, translates it if asked, and mails it (or notifies).
# parts: [ [file name, bytes], ... ]. Returns true when delivered.
sub deliver {
	my %a = @_;
	my $source = $a{source};
	my $date = substr($a{received} || strftime('%Y-%m-%dT', localtime), 0, 10);
	(my $title = $a{title} // 'post') =~ s{[/:\\]}{-}g;
	$title = substr($title, 0, 80);
	# A letter that failed to send is retried at the next check. Reuse the
	# folder made the first time, so retries don't pile up copies.
	my $folders = read_folders();
	my $out = $folders->{$a{id}};
	my $reused = defined $out && -d fs($out);
	unless ($reused) {
		$out = "$STORE/$date $title";
		my $n = 2;
		$out = "$STORE/$date $title (" . $n++ . ")" while -e fs($out);
		make_path(fs($out));
		add_folder($a{id}, $out);
	}

	my @files;
	for (@{ $a{parts} }) {
		my ($fn, $body) = @$_;
		next unless defined $body;
		$fn =~ s{[/:]}{_}g;
		Encode::_utf8_off($body);
		if ($reused && -e fs("$out/$fn")) { push @files, "$out/$fn"; next }
		open my $fh, '>:raw', fs("$out/$fn") or next;
		print $fh $body;
		close $fh;
		push @files, "$out/$fn";
	}

	# Optional machine translation by the PostBud app.
	my $tsubj;
	my $lang = $ENV{POSTBUD_TRANSLATE} // '';
	if ($reused && length $lang) {
		# translated before: attach what is there instead of translating again
		if (opendir my $dh, fs($out)) {
			for (sort readdir $dh) {
				my $f = Encode::decode_utf8($_);
				push @files, "$out/$f" if $f =~ /\(\Q$lang\E\)\.pdf$/;
			}
			closedir $dh;
		}
		if (open my $sf, '<:utf8', fs("$out/.subject")) { chomp($tsubj = <$sf> // ''); close $sf; undef $tsubj unless length $tsubj }
	}
	if (length $lang && $ENV{POSTBUD_BIN} && !grep { /\(\Q$lang\E\)\.pdf$/ } @files) {
		if (open my $t, '-|', $ENV{POSTBUD_BIN}, '--translate', fs($out), $ENV{POSTBUD_TRANSLATE}, fs($a{title} // '')) {
			binmode $t, ':utf8';
			while (my $l = <$t>) {
				chomp $l;
				my ($k, $v) = split /\t/, $l, 2;
				next unless defined $v;
				$tsubj = $v if $k eq 'SUBJECT';
				push @files, $v if $k eq 'FILE';
			}
			close $t;
			log_msg("translation failed for $a{id} (status " . ($? >> 8) . ")") if $?;
			if (defined $tsubj && open my $sf, '>:utf8', fs("$out/.subject")) { print $sf "$tsubj\n"; close $sf }
		}
	}

	my $sender  = $a{sender} // 'ukendt afsender';
	my $subject = "$source: " . ($tsubj // $a{title} // 'ny post') . " ($sender)";

	unless (length $TO) {
		notify(($tsubj // $a{title} // 'Ny post') . " – $sender", "Ny post i $source");
		log_msg("saved: " . ($a{title} // '') . " ($sender) -> $out");
		return 1;
	}

	my $body = "Ny post i $source\n\nFra: $sender\nEmne: " . ($a{title} // '') .
		"\nModtaget: " . ($a{received} // '') . "\nMappe: " . ($a{folder} // '') . "\n" .
		($a{reply_by} ? "Svarfrist: $a{reply_by}\n" : "") .
		(defined $tsubj ? "Oversat emne / translated subject: $tsubj\n" : "") . "\n" .
		"Dokumenterne er vedhæftet og gemt i $out\n";

	# Mail answers within seconds when it is well. If it does not (for
	# example an alert is waiting), give up after a minute and try again at
	# the next check, removing the half-made message if Mail lets us.
	my $as = "with timeout of 60 seconds\ntell application \"Mail\"\n" .
		"set m to make new outgoing message with properties {subject:" . applescript_str($subject) .
		", content:" . applescript_str($body) . ", visible:false}\n" .
		"tell m\nmake new to recipient at end of to recipients with properties {address:" . applescript_str($TO) . "}\n";
	$as .= "make new attachment with properties {file name:(POSIX file " . applescript_str($_) . ")} at after the last paragraph\n" for @files;
	$as .= "end tell\ndelay 2\ntry\nsend m\non error e\ntry\ndelete m\nend try\nerror e\nend try\nend tell\nend timeout\n";
	open my $osa, '|-', 'sh', '-c', 'exec osascript - >/dev/null' or die "osascript: $!";
	binmode $osa, ':utf8';
	print $osa $as;
	unless (close $osa) {
		log_msg("mail failed for $a{id}");
		mail_failed();
		return 0;
	}
	unlink $MAILFAIL;
	log_msg("sent: $subject (" . scalar(@files) . " files)");
	return 1;
}

# Which folder each letter was saved in, so a retry can reuse it.
sub read_folders {
	my %f;
	if (open my $fh, '<:utf8', $FOLDERS) {
		while (<$fh>) { chomp; my ($id, $dir) = split /\t/, $_, 2; $f{$id} = $dir if defined $dir }
		close $fh;
	}
	return \%f;
}

sub add_folder {
	my ($id, $dir) = @_;
	open my $fh, '>>:utf8', $FOLDERS or return;
	print $fh "$id\t$dir\n";
	close $fh;
}

# Counts runs in a row in which Mail would not send. After the third, the
# Mac shows a notification, once a day, so a stuck Mail does not go unnoticed.
sub mail_failed {
	return if $mail_failed_this_run++;
	my ($count, $last) = (0, 0);
	if (open my $fh, '<', $MAILFAIL) { ($count, $last) = split ' ', (<$fh> // ''); close $fh }
	$count = ($count // 0) + 1;
	$last //= 0;
	if ($count >= 3 && time - $last > 86400) {
		notify('Mail is not sending your letters. Open Mail and look for a dialog.', 'PostBud could not send');
		$last = time;
	}
	if (open my $fh, '>', $MAILFAIL) { print $fh "$count $last\n"; close $fh }
}

sub read_seen {
	my $file = shift;
	my %s;
	if (open my $f, '<', $file) { chomp(my @l = <$f>); @s{@l} = (); close $f }
	return \%s;
}

sub add_seen {
	my ($file, $id) = @_;
	open my $f, '>>', $file or die "$file: $!";
	print $f "$id\n";
	close $f;
}

sub iso_epoch {
	my $t = shift // return;
	return unless $t =~ /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)/;
	return timegm($6, $5, $4, $3, $2 - 1, $1);
}

# ---------------------------------------------------------------- Digital Post

sub save_dp_tokens {
	my $t = shift;
	my $old = umask 077;
	open my $fh, '>', "$DPFILE.part" or do { umask $old; return log_msg("digital post: cannot save login: $!") };
	print $fh encode_json($t);
	close $fh;
	chmod 0600, "$DPFILE.part";
	rename "$DPFILE.part", $DPFILE;
	umask $old;
}

sub digitalpost {
	return 0 unless -f $DPFILE;
	my $tokens = eval { open my $f, '<', $DPFILE or die; local $/; decode_json(<$f>) };
	unless ($tokens && $tokens->{refresh_token}) {
		log_msg("digital post: $DPFILE is not a Digital Post login");
		return 0;
	}

	my $ua = IO::Lambda::HTTP::UserAgent->new;
	my $client = 'ZS1ib2tzLW1vYmls' . 'ZTp5MHZLUktvVnZx' . 'TyVOM0hCREswVDVi' . 'Ynpxb19lWnNJMA==';

	# Renew the access token (20 minutes). The refresh token does not rotate.
	my $resp = $ua->request( HTTP::Request::Common::POST(
		'https://digitalpost.dk/auth/oauth/token', [
			grant_type    => 'refresh_token',
			refresh_token => $tokens->{refresh_token},
			client_id     => 'e-boks-mobile',
		],
		Authorization     => "Basic $client",
		'Accept-Encoding' => 'identity',
	))->wait;
	unless (ref $resp && $resp->is_success) {
		my $status = ref $resp ? $resp->status_line : ($resp // 'no answer');
		if (ref $resp && $resp->code =~ /^40[01]$/) {
			log_msg("digital post: the login has expired ($status). Open PostBud and log in with MitID again.");
			unless (-f $DPEXPIRED) {
				notify('Log in to PostBud again with MitID', 'Digital Post login expired');
				if (open my $f, '>', $DPEXPIRED) { close $f }
			}
		} else {
			log_msg("digital post: cannot renew login: $status");
		}
		return 0;
	}
	unlink $DPEXPIRED;
	my $renewed = eval { decode_json($resp->content) };
	unless ($renewed && $renewed->{access_token}) {
		log_msg("digital post: unexpected answer when renewing the login");
		return 0;
	}
	$renewed->{refresh_token} //= $tokens->{refresh_token};
	$renewed->{saved_at} = time;
	save_dp_tokens($renewed);
	my $access = $renewed->{access_token};

	my $get = sub {
		my ($path, $raw) = @_;
		my $r;
		for my $try (1 .. 4) {
			$r = $ua->request( HTTP::Request->new( GET => "$DPAPI$path", [
				Authorization     => "Bearer $access",
				Accept            => ($raw ? '*/*' : 'application/json'),
				'Accept-Encoding' => 'identity',
			]))->wait;
			last unless ref $r && $r->code == 429;   # rate limited: wait and retry
			sleep(($r->header('Retry-After') // 0) =~ /^(\d+)$/ ? ($1 > 60 ? 60 : $1) : 5 * $try);
		}
		return (undef, ref $r ? $r->status_line : ($r // 'no answer')) unless ref $r && $r->is_success;
		return ($r->content) if $raw;
		my $j = eval { decode_json($r->content) };
		return $j ? ($j) : (undef, 'bad JSON');
	};

	my ($mb, $err) = $get->('/mailboxes/');
	unless ($mb && ref $mb->{mailboxes} eq 'ARRAY') {
		log_msg("digital post: mailboxes: " . ($err // 'unexpected answer'));
		return 0;
	}

	my $first = ! -f $DPSEEN;
	my $seen  = read_seen($DPSEEN);
	my $since = time - $DPFIRST_DAYS * 86400;
	my ($new, $marked) = (0, 0);

	for my $box (@{ $mb->{mailboxes} }) {
		my $m = $box->{id} or next;
		my $owner = $box->{ownerType} && $box->{ownerType} eq 'ORGANISATION' ? ($box->{ownerName} // 'firma') : undef;

		my ($fo, $ferr) = $get->("/mailboxes/$m/folders/?size=1000");
		my (%skip, %fname);
		if ($fo && ref $fo->{folders} eq 'ARRAY') {
			for (@{ $fo->{folders} }) {
				$fname{$_->{id}} = $_->{name} // $_->{folderType} // '';
				$skip{$_->{id}} = 1 if ($_->{folderType} // '') =~ /^(SENT|DRAFTS|DELETED)$/;
			}
		} else {
			log_msg("digital post: folders: " . ($ferr // 'unexpected answer'));
		}

		my ($list, $lerr) = $get->("/mailboxes/$m/messages/?page=0&size=100&sortFields=receivedDateTime:desc");
		unless ($list && ref $list->{messages} eq 'ARRAY') {
			log_msg("digital post: messages: " . ($lerr // 'unexpected answer'));
			next;
		}

		for my $msg (reverse @{ $list->{messages} }) {   # oldest first
			my $id  = $msg->{id} or next;
			my $key = "$m/$id";
			next if exists $seen->{$key};
			next unless $msg->{receivedDateTime};                       # written by you
			next if $msg->{folderId} && $skip{$msg->{folderId}};

			if ($first && (iso_epoch($msg->{receivedDateTime}) // 0) < $since) {
				add_seen($DPSEEN, $key); $seen->{$key} = undef; $marked++;
				next;
			}

			my ($full, $merr) = $get->("/mailboxes/$m/messages/$id");
			unless ($full) { log_msg("digital post: fetch $id: $merr"); next }

			my (@parts, $failed);
			for my $doc (@{ $full->{documents} // [] }) {
				for my $file (@{ $doc->{files} // [] }) {
					my ($bytes, $cerr) = $get->("/mailboxes/$m/messages/$id/documents/$doc->{id}/files/$file->{id}/content", 1);
					unless (defined $bytes) { log_msg("digital post: file of $id: $cerr"); $failed = 1; next }
					my $fn = $file->{filename};
					unless (defined $fn && length $fn) {
						my $ext = ($file->{encodingFormat} // '') =~ m{/(pdf|html|xml|plain)} ? ($1 eq 'plain' ? 'txt' : $1) : 'bin';
						$fn = ($doc->{label} // $full->{label} // 'dokument') . ".$ext";
					}
					my ($stem, $ext) = $fn =~ /^(.*?)(\.[^.]*)?$/;
					my $k = 2;
					while (grep { $_->[0] eq $fn } @parts) {
						$fn = "$stem ($k)" . ($ext // '');
						$k++;
					}
					push @parts, [ $fn, $bytes ];
				}
			}
			next if $failed;   # try again next time

			my $sender = $full->{sender}->{label} // $msg->{sender}->{label};
			my $folder = $fname{ $full->{folderId} // $msg->{folderId} // '' } // '';
			$folder = "$owner / $folder" if $owner;
			next unless deliver(
				source   => 'Digital Post',
				id       => $id,
				title    => $full->{label} // $msg->{label},
				sender   => $sender,
				received => $full->{receivedDateTime} // $msg->{receivedDateTime},
				reply_by => $full->{replyByDateTime},
				folder   => $folder,
				parts    => \@parts,
			);
			add_seen($DPSEEN, $key); $seen->{$key} = undef;
			$new++;
		}
	}
	log_msg("digital post: first run, marked $marked letters older than $DPFIRST_DAYS days as seen") if $first && $marked;
	return $new;
}

# ---------------------------------------------------------------- main

binmode STDOUT, ":utf8";

chomp(my $cpr = <STDIN> // "");
chomp(my $password = <STDIN> // "");

# Digital Post first: it does not depend on the e-Boks login.
my $dp_new = eval { digitalpost() } // do { log_msg("digital post: $@") if $@; 0 };

die "missing credentials\n" unless length $cpr and length $password;
$cpr =~ s/-//g;

my $e = Net::Eboks->new( cpr => $cpr, password => $password );
my ($uname, $error) = $e->fetch_request($e->login_nemid)->wait;
die "login error: $error\n" if defined $error;

my $folders;
($folders, $error) = $e->fetch_request($e->folders)->wait;
die "folders error: $error\n" if defined $error;

my $first_run = ! -f $SEEN;
my %seen = %{ read_seen($SEEN) };

my $new = 0;
for my $fname (sort keys %$folders) {
	next if $fname =~ /^(Slettet|Deleted|Papirkurv)/i;
	my $list;
	($list, $error) = $e->list_all_messages(undef, $folders->{$fname}->{id})->wait;
	if (defined $error) { log_msg("list $fname: $error"); next }
	for my $id (sort { ($list->{$a}->{receivedDateTime} // '') cmp ($list->{$b}->{receivedDateTime} // '') } keys %$list) {
		next if exists $seen{$id};
		my $m = $list->{$id};
		unless ($first_run) {
			my $msg;
			($msg, $error) = $e->fetch_message_and_attachments($m)->wait;
			if (defined $error) { log_msg("fetch $id: $error"); next }

			my @parts;
			push @parts, [ $e->filename($msg->{message}), $msg->{body} ] if exists $msg->{body};
			my $atts = $e->attachments($msg->{message}) // {};
			push @parts, [ $e->filename($atts->{$_}), $msg->{attachments}->{$_} ] for sort keys %$atts;

			my $sender = $e->first_value($msg->{message}->{Sender});
			$sender = $sender->{content} if ref($sender) eq 'HASH';

			next unless deliver(
				source   => 'e-Boks',
				id       => $id,
				title    => $m->{name},
				sender   => $sender,
				received => $m->{receivedDateTime},
				folder   => $fname,
				parts    => \@parts,
			);
			$new++;
		}
		$seen{$id} = undef;
		add_seen($SEEN, $id);
	}
}
log_msg($first_run ? "first run: marked " . scalar(keys %seen) . " existing messages as seen" : "done, $new new" . ($dp_new ? " in e-Boks, $dp_new new in Digital Post" : ""));
