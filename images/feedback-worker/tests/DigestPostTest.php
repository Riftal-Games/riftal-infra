<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Webhook;

/** Spec 040 section 14 and acceptance criterion 18, with a stand-in for Discord that never leaves the loopback. */
final class DigestPostTest extends WorkerCase{

	private const PATH = "/api/webhooks/1234567890/canary-test-token?wait=true";

	/** Fifteen seconds make a day, so the first digest comes within them. */
	protected int $scale = 5760;

	/** @return list<array<string, mixed>> */
	private static function digests() : array{
		return array_values(array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "POST" && str_contains($request["body"], '"embeds"')));
	}

	private static function alerts() : int{
		return count(array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "POST" && !str_contains($request["body"], '"embeds"')));
	}

	private static function posted() : bool{
		return str_contains(self::log(), '"status":"digest posted"');
	}

	private static function fixture(int $n, string $source, ?string $area, string $severity, ?string $summary, string $text) : void{
		self::$root->execute_query("INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question) VALUES (?, ?, 'i1', 'ai', 'saved', 'MORE')",
			[self::id($n), 7770000 + $n]);
		self::$root->execute_query("INSERT INTO feedback_record (conversation_id, account_id, source, kind, area, severity, summary, text, language) VALUES (?, ?, ?, 'bug', ?, ?, ?, ?, 'en')",
			[self::id($n), 7770000 + $n, $source, $area, $severity, $summary, $text]);
	}

	/** A day with records of every kind and a safety record: the digest counts and quotes, and holds none of the words, and the alert goes first. */
	public function testTheDigestHoldsNoSafetyRecordAndNoTypedText() : void{
		self::fixture(1, "ai", "mines", "high", "Mines do not reset. @everyone **now** [x](http://evil.example)", "xqzv typed text one");
		self::fixture(2, "ai", "mines", "high", "Mine three stuck.", "xqzv typed text two");
		self::fixture(3, "ai", "ranks", "low", "Rank cost unclear.", "xqzv typed text three");
		self::fixture(4, "plain", null, "none", null, "xqzv typed plain text");
		self::distress("xqzv canary distress words", 5);
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("digest", fn() => self::posted());
		$alert = array_values(array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "POST"));
		self::assertStringContainsString("Riftal: 1 feedback items need a person", $alert[0]["body"]);
		self::assertCount(1, self::digests());
		$body = json_decode(self::digests()[0]["body"], true);
		self::assertSame(["parse" => []], $body["allowed_mentions"]);
		self::assertSame(self::PATH, self::digests()[0]["path"]);
		$lines = explode("\n", $body["embeds"][0]["description"]);
		self::assertSame(["mines, high: 2 players", "ranks, low: 1 player", "1 saved as plain text", "0 tries to steer the AI"], array_slice($lines, 0, 4));
		self::assertCount(3, array_filter($lines, static fn(string $line) : bool => str_starts_with($line, "AI summary, unchecked: ")));
		self::assertStringContainsString('Mines do not reset. everyone \*\*now\*\* \[x\]', $lines[4] . $lines[5] . $lines[6]);
		self::assertStringNotContainsString("xqzv", self::digests()[0]["body"] . self::log());
	}

	/** One digest a day over a post that failed and a day with nothing in it, and none again within the day. */
	public function testAFailedDigestIsPostedAgainAndOnlyOnce() : void{
		self::discord(500, ["message" => "canary-test-token"]);
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::await("two tries", fn() => count(self::digests()) >= 2);
		self::assertFalse(self::posted());
		self::discord(200, ["id" => "1"]);
		self::await("digest", fn() => self::posted());
		$posts = count(self::digests());
		self::assertStringContainsString("0 saved as plain text", self::digests()[0]["body"]);
		self::await("the rest of the day", function() : bool{
			$all = self::digests();
			return microtime(true) - (float) $all[array_key_last($all)]["at"] > 6;
		});
		self::assertCount($posts, self::digests());
		self::assertNowhere("canary-test-token");
	}

	/** While an alert is out the digest waits, and goes once the alert is taken. */
	public function testAlertsGoBeforeTheDigest() : void{
		self::distress("xqzv canary distress words");
		touch(self::$folder . "/discord/hold");
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("alert", fn() => self::alerts() >= 1);
		// More than a day of 15 seconds.
		$until = microtime(true) + 17;
		self::await("a day", fn() => microtime(true) > $until);
		self::assertSame([], self::digests());
		unlink(self::$folder . "/discord/hold");
		self::await("digest", fn() => self::posted());
	}

	/** A read of the alerts that fails says nothing of the records it did not see, so the digest waits for it. */
	public function testAFailedAlertReadHoldsTheDigest() : void{
		self::$root->query("REVOKE EXECUTE ON PROCEDURE feedback_alert_next FROM riftal_role_feedback_worker");
		try{
			$this->start("", 0, Webhook::TEST_ADDRESS);
			// More than a day of 15 seconds.
			$until = microtime(true) + 17;
			self::await("a day", fn() => microtime(true) > $until);
			self::assertStringContainsString('"status":"alert failed"', self::log());
			self::assertSame([], self::digests());
		}finally{
			self::$root->query("GRANT EXECUTE ON PROCEDURE feedback_alert_next TO riftal_role_feedback_worker");
		}
		self::await("digest", fn() => self::posted());
	}

	/** The first digest after a start covers 48 hours, so that a post that was missed loses none. */
	public function testTheFirstDigestAfterAStartCoversTwoDays() : void{
		self::fixture(1, "ai", "gangs", "high", "Gang chest is empty.", "xqzv typed text");
		self::$root->query("UPDATE feedback_record SET created_at = UTC_TIMESTAMP(3) - INTERVAL 30 HOUR WHERE account_id = " . (7770000 + 1));
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("digest", fn() => self::posted());
		$body = json_decode(self::digests()[0]["body"], true);
		self::assertSame("Riftal feedback, the last 48 hours", $body["content"]);
		self::assertStringContainsString("gangs, high: 1 ", $body["embeds"][0]["description"]);
	}

	/** A digest that Discord holds out takes neither a turn nor the heartbeat with it. */
	public function testASlowDigestHoldsUpNothing() : void{
		touch(self::$folder . "/discord/hold");
		self::says([]);
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::await("digest", fn() => self::digests() !== []);
		$beat = self::one("SELECT heartbeat_at FROM feedback_control");
		self::submit("the gate is stuck", 2);
		self::await("turn", fn() => self::one("SELECT COUNT(*) FROM feedback_record WHERE source = 'ai'") === "1", 8);
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at FROM feedback_control") !== $beat, 8);
		self::assertFalse(self::posted());
	}
}
