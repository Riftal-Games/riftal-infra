<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Webhook;

/** Spec 040 section 5 and acceptance criteria 2, 3 and 32, with a stand-in for Discord that never leaves the loopback. */
final class AlertsTest extends WorkerCase{

	private const PATH = "/api/webhooks/1234567890/canary-test-token";
	private const WORDS = "xqzv canary distress words";
	private const FIXED = ["content" => "SAFETY: 1 report needs a person now. The words are posted in this channel. If they are not, run the report.", "allowed_mentions" => ["parse" => []]];

	/** @return list<array<string, mixed>> the alerts, which are the posts that say a person is needed now */
	private static function posts() : array{
		return self::postsOf("a person now");
	}

	private static function alerted() : bool{
		return self::one("SELECT notified_at IS NOT NULL AND unsent_since IS NULL FROM feedback_record") === "1";
	}

	private static function holdDiscord() : void{
		touch(self::$folder . "/discord/hold");
	}

	private static function releaseDiscord() : void{
		unlink(self::$folder . "/discord/hold");
	}

	/** With no API key, one fixed line leaves for the record, no typed word with it, and the API is never called. */
	public function testARecordIsAlertedWithNoKey() : void{
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("alert", fn() => self::alerted());
		self::assertCount(1, self::posts());
		self::assertSame(self::PATH . "?wait=true", self::posts()[0]["path"]);
		self::assertSame(self::FIXED, json_decode(self::posts()[0]["body"], true));
		self::assertSame([], self::requests());
		self::assertStringNotContainsString("xqzv", self::log() . self::posts()[0]["body"]);
		self::assertNowhere("canary-test-token");
	}

	/** Until Discord accepts, the record stays unsent and the post is made again, never faster than every 30 seconds. */
	public function testAFailingWebhookIsTriedAgainUntilItAccepts() : void{
		self::discord(500, ["message" => "canary-test-token"], 0, "Location: http://" . self::API . "/elsewhere");
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("three tries", fn() => count(self::posts()) >= 3);
		self::assertSame("1", self::one("SELECT notified_at IS NULL AND unsent_since IS NOT NULL FROM feedback_record"));
		self::discord(200, ["id" => "1"]);
		self::await("alert", fn() => self::alerted());
		$at = array_column(self::posts(), "at");
		foreach(array_keys($at) as $i){
			$i === 0 || self::assertGreaterThan(30 / self::SCALE - 0.1, $at[$i] - $at[$i - 1]);
		}
		self::assertSame([], self::requests());
		self::assertNowhere("canary-test-token");
	}

	/** An answer that is a redirect is a failure, and the words are not sent on to where it points. */
	public function testARedirectIsNotFollowed() : void{
		self::discord(302, "", 0, "Location: http://" . self::API . "/v1/messages");
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("two tries", fn() => count(self::posts()) >= 2);
		self::assertSame([], self::requests());
		self::assertSame("1", self::one("SELECT notified_at IS NULL FROM feedback_record"));
	}

	public function testARateLimitIsWaitedOut() : void{
		self::discord(429, ["message" => "canary-test-token", "retry_after" => 3.0, "global" => false], 0, "Retry-After: 3");
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("first try", fn() => count(self::posts()) === 1);
		self::discord(200, ["id" => "1"]);
		self::await("alert", fn() => self::alerted());
		[$first, $second] = array_column(self::posts(), "at");
		self::assertGreaterThan(2.9, $second - $first);
		self::assertNowhere("canary-test-token");
	}

	/** Discord has the post and the answer is lost: a second alert is better than none. */
	public function testALostAnswerIsPostedAgain() : void{
		self::discord(200, ["id" => "1"], 100);
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("two tries", fn() => count(self::posts()) >= 2);
		self::assertSame("1", self::one("SELECT notified_at IS NULL FROM feedback_record"));
		self::discord(200, ["id" => "1"]);
		self::await("alert", fn() => self::alerted());
	}

	/** Words that join the record while its post is out are not covered by it, and the next post carries them. */
	public function testWordsThatJoinBetweenNextAndSentAreAlertedNext() : void{
		self::holdDiscord();
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("post", fn() => count(self::posts()) === 1);
		self::distress("more canary words", 1, 2);
		self::releaseDiscord();
		self::await("second post", fn() => count(self::posts()) === 2 && self::alerted());
		[$first, $second] = array_column(self::posts(), "at");
		self::assertGreaterThan(120 / self::SCALE - 0.1, $second - $first);
	}

	/** A worker that dies after Discord took the post and before the stamp posts the record again. */
	public function testARestartBetweenPostAndStampPostsAgain() : void{
		self::holdDiscord();
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("post", fn() => count(self::posts()) === 1);
		$this->end(SIGKILL);
		self::releaseDiscord();
		self::assertSame("1", self::one("SELECT notified_at IS NULL FROM feedback_record"));
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("alert", fn() => count(self::posts()) === 2 && self::alerted());
	}

	/** A post that Discord holds out takes neither a turn nor the heartbeat with it. */
	public function testASlowDiscordHoldsUpNothing() : void{
		self::holdDiscord();
		self::says([]);
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("post", fn() => count(self::posts()) === 1);
		$beat = self::one("SELECT heartbeat_at FROM feedback_control");
		self::submit("the gate is stuck", 2);
		self::await("turn", fn() => self::one("SELECT COUNT(*) FROM feedback_record WHERE source = 'ai'") === "1", 8);
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at FROM feedback_control") !== $beat, 8);
		self::assertSame("1", self::one("SELECT notified_at IS NULL FROM feedback_record WHERE source = 'safety'"));
	}

	/** The probe reads and never posts, and only a read that Discord answers stamps the time. */
	public function testTheProbeReadsWithoutPosting() : void{
		self::discord(500, "");
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::await("two reads", fn() => count(self::sent()) >= 2);
		$beat = self::one("SELECT heartbeat_at FROM feedback_control");
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at FROM feedback_control") !== $beat);
		self::assertNull(self::one("SELECT alert_ok_at FROM feedback_control"));
		self::discord(200, ["id" => "1"]);
		self::await("stamp", fn() => self::one("SELECT alert_ok_at IS NOT NULL FROM feedback_control") === "1");
		self::assertSame(["GET"], array_unique(array_column(self::sent(), "method")));
		self::assertSame(self::PATH, self::sent()[0]["path"]);
	}

	/** No address, one that is not Discord's over https, or a real one with a test origin set: no post, no probe, no address in a log. */
	#[DataProvider("addresses")]
	public function testNoPostGoesToAnythingButDiscord(?string $webhook, string $logged) : void{
		$this->start(KeyFile::TEST_KEY, 1, $webhook);
		self::distress(self::WORDS);
		self::await("log line", fn() => str_contains(self::log(), $logged));
		$beat = self::one("SELECT heartbeat_at FROM feedback_control");
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at FROM feedback_control") !== $beat);
		self::assertSame([], self::sent());
		self::assertSame("1", self::one("SELECT notified_at IS NULL FROM feedback_record"));
		self::assertNull(self::one("SELECT alert_ok_at FROM feedback_control"));
		self::assertNowhere("canary-secret");
	}

	/** @return iterable<string, array{?string, string}> */
	public static function addresses() : iterable{
		yield "no file" => [null, '"status":"no webhook"'];
		yield "an empty file" => ["", '"status":"no webhook"'];
		yield "not https" => ["http://discord.com/api/webhooks/1/canary-secret", "not an https address of Discord"];
		yield "another host" => ["https://discord.com.evil.example/api/webhooks/1/canary-secret", "not an https address of Discord"];
		yield "a real address with a test origin set" => ["https://discord.com/api/webhooks/1/canary-secret", "not posted to another origin"];
	}
}
