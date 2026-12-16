<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use Fiber;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Log;
use riftal\infra\feedback\Transport;
use riftal\infra\feedback\Webhook;

final class WebhookTest extends TestCase{

	/** Only an https address of Discord's own hosts is a webhook, and the file may end in a line break. */
	#[DataProvider("addresses")]
	public function testWhichAddressesAreWebhooks(string $address, bool $ready) : void{
		$folder = sys_get_temp_dir() . "/" . uniqid("hook");
		mkdir($folder);
		file_put_contents("$folder/alert_webhook", "$address\n");
		$log = fopen("php://memory", "w+");
		$hook = new Webhook(new KeyFile($folder, new Log($log), "alert_webhook", "webhook"), new Transport(5), new Log($log), "");
		$hook->refresh();
		self::assertSame($ready, $hook->ready());
		unlink("$folder/alert_webhook");
		rmdir($folder);
	}

	/** Discord names the wait in seconds, or in milliseconds in older versions, and no answer puts a retry off past 2 minutes. */
	public function testARateLimitsWait() : void{
		self::assertSame(1.5, Webhook::wait("", '{"retry_after":1.5}'));
		self::assertSame(3.0, Webhook::wait("3", "not json"));
		self::assertSame(120.0, Webhook::wait("", '{"retry_after":1500}'));
		self::assertSame(120.0, Webhook::wait("9999999", ""));
		self::assertSame(0.0, Webhook::wait("-4", '{"retry_after":-2}'));
		self::assertSame(0.0, Webhook::wait("x", '{"retry_after":"x"}'));
	}

	/**
	 * Sends one post to the stand-in Discord and reads back what it logged.
	 *
	 * @return array{string, array<string, mixed>} the id of the answer and the logged request
	 */
	private static function exchange(string $json, ?string $file) : array{
		$folder = sys_get_temp_dir() . "/" . uniqid("hook");
		mkdir($folder);
		file_put_contents("$folder/reply", json_encode(["status" => 200, "headers" => [], "body" => ["id" => "123456"]]));
		file_put_contents("$folder/alert_webhook", Webhook::TEST_ADDRESS);
		touch("$folder/requests");
		$server = proc_open([PHP_BINARY, __DIR__ . "/api.php", "127.0.0.1:8903", $folder], [], $pipes);
		try{
			for($end = microtime(true) + 30; @fsockopen("tcp://127.0.0.1:8903") === false; usleep(50_000)){
				self::assertLessThan($end, microtime(true), "no stand-in Discord");
			}
			$log = fopen("php://memory", "w+");
			$hook = new Webhook(new KeyFile($folder, new Log($log), "alert_webhook", "webhook"), new Transport(5), new Log($log), "http://127.0.0.1:8903");
			$hook->refresh();
			$fiber = new Fiber(static fn() => $hook->send("POST", "?wait=true", $json, $file));
			$fiber->start();
			while(!$fiber->isTerminated()){
				$hook->tick();
				$fiber->resume();
			}
			$requests = file("$folder/requests", FILE_IGNORE_NEW_LINES);
			self::assertCount(1, $requests);
			return [(string) $fiber->getReturn()->id, json_decode($requests[0], true)];
		}finally{
			Processes::end($server);
			foreach(glob("$folder/*") as $path){
				unlink($path);
			}
			rmdir($folder);
		}
	}

	/** A file goes as multipart/form-data with payload_json and files[0], as Discord documents, and the stand-in reads both parts back whole. */
	public function testAFileGoesAsMultipart() : void{
		$json = '{"content":"Feedback from x","allowed_mentions":{"parse":[]}}';
		$file = "caf\u{e9} \u{1f600}\r\n--not a boundary\n";
		[$id, $request] = self::exchange($json, $file);
		self::assertSame("123456", $id);
		self::assertSame("/api/webhooks/1234567890/canary-test-token?wait=true", $request["path"]);
		self::assertMatchesRegularExpression('~\Amultipart/form-data; boundary=[\w.-]+\z~', $request["type"]);
		self::assertSame([
			["name" => "payload_json", "filename" => null, "type" => "application/json", "body" => $json],
			["name" => "files[0]", "filename" => "feedback.txt", "type" => "text/plain; charset=utf-8", "body" => $file],
		], $request["parts"]);
	}

	/** A request with no file stays a JSON body. */
	public function testNoFileStaysJson() : void{
		[, $request] = self::exchange('{"content":"x"}', null);
		self::assertSame(["application/json", '{"content":"x"}', null], [$request["type"], $request["body"], $request["parts"]]);
	}

	/** @return iterable<string, array{string, bool}> */
	public static function addresses() : iterable{
		yield "discord.com" => ["https://discord.com/api/webhooks/123/abc-DEF_9", true];
		yield "discordapp.com" => ["https://discordapp.com/api/webhooks/123/abc", true];
		yield "ptb" => ["https://ptb.discord.com/api/v10/webhooks/123/abc", true];
		yield "http" => ["http://discord.com/api/webhooks/123/abc", false];
		yield "a longer host" => ["https://discord.com.evil.example/api/webhooks/123/abc", false];
		yield "a login before the host" => ["https://discord.com@evil.example/api/webhooks/123/abc", false];
		yield "another host that ends in discord.com" => ["https://evildiscord.com/api/webhooks/123/abc", false];
		yield "a port" => ["https://discord.com:8443/api/webhooks/123/abc", false];
		yield "no token" => ["https://discord.com/api/webhooks/123", false];
		yield "a query" => ["https://discord.com/api/webhooks/123/abc?x=1", false];
		yield "a path inside the path" => ["https://discord.com/api/webhooks/123/abc/../../x", false];
		yield "the test address" => [Webhook::TEST_ADDRESS, true];
	}
}
