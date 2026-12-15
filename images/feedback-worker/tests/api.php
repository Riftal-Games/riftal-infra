<?php

/*
 * A stand-in for the Messages API and for Discord's webhook: php api.php
 * <address> <folder>. The core image's PHP has no `php -S`. <folder>/reply
 * holds the next answer as JSON: status, headers, body and the share of 100 of
 * it that is never sent. <folder>/requests gains a line for each request. No
 * answer is sent while <folder>/hold is there. A "rules" list in the reply
 * gives the first rule whose "match" the request's body holds, and its own
 * status, headers and body, the place of the reply's. A body whose "id" is
 * "auto" gets an id of its own for each request. A multipart/form-data body is
 * also logged as "parts", each with its name, filename, type and body, and
 * "parts" is null for a body that is not one or is not well formed.
 */

declare(strict_types=1);

/** @return ?list<array{name: string, filename: ?string, type: ?string, body: string}> */
function multipart(string $type, string $body) : ?array{
	if(preg_match('/\Amultipart\/form-data; boundary=([\w.-]+)\z/', $type, $boundary) !== 1){
		return null;
	}
	$pieces = explode("--$boundary[1]", $body);
	if(array_shift($pieces) !== "" || array_pop($pieces) !== "--\r\n"){
		return null;
	}
	$parts = [];
	foreach($pieces as $piece){
		if(!str_starts_with($piece, "\r\n") || !str_ends_with($piece, "\r\n") || !str_contains($piece, "\r\n\r\n")){
			return null;
		}
		[$head, $content] = explode("\r\n\r\n", substr($piece, 2, -2), 2);
		if(preg_match('/^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?/mi', $head, $disposition) !== 1){
			return null;
		}
		preg_match('/^Content-Type: (.*)$/mi', $head, $kind);
		$parts[] = ["name" => $disposition[1], "filename" => $disposition[2] ?? null, "type" => isset($kind[1]) ? trim($kind[1]) : null, "body" => $content];
	}
	return $parts;
}

$folder = $argv[2];
$server = stream_socket_server("tcp://$argv[1]");
pcntl_signal(SIGCHLD, SIG_IGN);
while(true){
	$socket = @stream_socket_accept($server, -1);
	if($socket === false || pcntl_fork() !== 0){
		continue;
	}
	// Or a stalled answer would hold the address after this script has ended.
	fclose($server);
	$head = "";
	while(!str_ends_with($head, "\r\n\r\n")){
		$line = fgets($socket);
		if($line === false){
			exit;
		}
		$head .= $line;
	}
	preg_match('/^(POST|GET|DELETE) (\S+)/', $head, $line);
	preg_match('/^authorization: (.*)\r$/mi', $head, $key);
	preg_match('/^content-length: (\d+)/mi', $head, $length);
	preg_match('/^content-type: (.*)\r$/mi', $head, $type);
	$reply = json_decode((string) file_get_contents("$folder/reply"), true);
	$body = (string) stream_get_contents($socket, (int) ($length[1] ?? 0));
	foreach($reply["rules"] ?? [] as $rule){
		if(str_contains($body, $rule["match"])){
			$reply = $rule + $reply;
			break;
		}
	}
	if(is_array($reply["body"]) && ($reply["body"]["id"] ?? null) === "auto"){
		$reply["body"]["id"] = (string) hrtime(true);
	}
	file_put_contents("$folder/requests", json_encode(["method" => $line[1], "path" => $line[2], "key" => $key[1] ?? "", "type" => $type[1] ?? "", "body" => $body,
		"parts" => multipart($type[1] ?? "", $body), "at" => microtime(true)]) . "\n", FILE_APPEND | LOCK_EX);
	for(; is_file("$folder/hold"); clearstatcache()){
		usleep(10_000);
	}
	$text = is_string($reply["body"]) ? $reply["body"] : (string) json_encode($reply["body"]);
	$lines = ["HTTP/1.1 {$reply["status"]} Fake", "Content-Type: application/json", "Content-Length: " . strlen($text), "Connection: close", ...$reply["headers"]];
	$answer = implode("\r\n", $lines) . "\r\n\r\n$text";
	fwrite($socket, substr($answer, 0, intdiv(strlen($answer) * (100 - ($reply["cut"] ?? 0)), 100)));
	exit;
}
