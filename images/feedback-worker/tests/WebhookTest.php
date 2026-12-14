<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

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
