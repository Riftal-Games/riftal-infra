<?php

declare(strict_types=1);

// The instances' healthcheck, run inside the container with the image's own
// php. It sends one RakNet unconnected ping to the server's UDP port and
// requires an unconnected pong carrying the offline magic and an MCPE status
// string. A container parked by boot-gate.sh, or a server with no listener yet,
// answers nothing and so reads as unhealthy. Streams rather than the
// sockets extension, which php:8.3-cli-alpine, the image the self-test runs
// this in, does not ship. It lives in a subdirectory because PocketMine loads
// every top-level /plugins/*.php as a script plugin.
//
// RakLib answers the ping on its own thread, so a pong also needs the main
// thread's heartbeat, the file RiftalHeartbeat.php touches every second from a
// scheduler task, no older than HEARTBEAT_MAX_AGE (riftal-infra#1106). A tick
// that takes seconds, such as an autosave, is lag and not a hang, so the bound
// is a minute. The third and fourth arguments move the file and the bound for
// selftest.sh only.

const MAGIC = "\x00\xff\xff\x00\xfe\xfe\xfe\xfe\xfd\xfd\xfd\xfd\x12\x34\x56\x78";
const HEARTBEAT = '/tmp/riftal-main-thread-heartbeat';
const HEARTBEAT_MAX_AGE = 60;

$target = sprintf('udp://%s:%d', $argv[1] ?? '127.0.0.1', (int) ($argv[2] ?? 19132));
$heartbeat = $argv[3] ?? HEARTBEAT;
$maxAge = (int) ($argv[4] ?? HEARTBEAT_MAX_AGE);

$socket = @stream_socket_client($target);
if ($socket === false) {
	fwrite(STDERR, "cannot open $target\n");
	exit(1);
}
stream_set_timeout($socket, 3);

fwrite($socket, "\x01" . pack('J', (int) (microtime(true) * 1000)) . MAGIC . pack('J', random_int(0, PHP_INT_MAX)));
$pong = (string) @fread($socket, 2048);

// 0x1c, send time (8), server GUID (8), magic (16), string length (2), string.
if (strlen($pong) < 40 || $pong[0] !== "\x1c" || substr($pong, 17, 16) !== MAGIC
	|| !str_starts_with(substr($pong, 35), 'MCPE;')) {
	fwrite(STDERR, "no RakNet pong from $target\n");
	exit(1);
}

$touched = @filemtime($heartbeat);
if ($touched === false) {
	fwrite(STDERR, "no main thread heartbeat at $heartbeat\n");
	exit(1);
}
$age = time() - $touched;
if ($age > $maxAge) {
	fwrite(STDERR, "main thread heartbeat at $heartbeat is $age s old, over $maxAge s\n");
	exit(1);
}
echo substr($pong, 35), "\n";
