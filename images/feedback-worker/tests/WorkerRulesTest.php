<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use riftal\infra\feedback\KeyFile;

/** Spec 040 sections 7, 11 and 13 and acceptance criteria 4 to 8, 20 and 25, each from the worker's side. */
final class WorkerRulesTest extends WorkerCase{

	/** Section 7's table: one attempt, the whole reservation charged, the words saved plain, and the breaker. */
	#[DataProvider("errors")]
	public function testAnError(int $status, mixed $body, string $error, ?string $reason, int $seconds = 0) : void{
		self::api($status, $body, $seconds);
		$this->start();
		self::submit("the gate is stuck");
		self::assertSame("plain|none|0|raw the gate is stuck", self::record());
		self::assertSame($error, self::one("SELECT error_class FROM feedback_attempt"));
		self::assertFullyCharged();
		self::assertCount(1, self::requests());
		self::await("second heartbeat", fn() => self::one("SELECT ai_ready = " . (int) ($reason === null) . " AND heartbeat_at > (SELECT settled_at FROM feedback_attempt) FROM feedback_control") === "1");
		self::assertSame($reason, self::one("SELECT breaker_reason FROM feedback_control"));
		self::assertSame($reason === "spend_limit" ? "1" : null, self::one("SELECT breaker_until BETWEEN UTC_TIMESTAMP() + INTERVAL 59 MINUTE AND UTC_TIMESTAMP() + INTERVAL 60 MINUTE FROM feedback_control"));
		self::assertNowhere(KeyFile::TEST_KEY);
	}

	/** @return iterable<string, array{0: int, 1: mixed, 2: string, 3: ?string, 4?: int}> */
	public static function errors() : iterable{
		$error = static fn(string $type, ?string $code = null) : array => ["type" => "error", "error" => ["type" => $type, "message" => "bad key " . KeyFile::TEST_KEY]
			+ ($code === null ? [] : ["details" => ["error_code" => $code]])];
		yield "401" => [401, $error("authentication_error"), "AuthenticationException", "key_refused"];
		yield "402" => [402, $error("billing_error"), "PaymentRequiredException", "key_refused"];
		yield "403" => [403, $error("permission_error"), "PermissionDeniedException", "key_refused"];
		yield "404" => [404, $error("not_found_error"), "NotFoundException", "key_refused"];
		yield "429" => [429, $error("rate_limit_error"), "RateLimitException", null];
		yield "400" => [400, $error("invalid_request_error"), "BadRequestException", null];
		yield "413" => [413, $error("request_too_large"), "ContentTooLargeException", null];
		yield "422" => [422, $error("invalid_request_error"), "UnprocessableEntityException", null];
		yield "429 at the spend limit" => [429, $error("rate_limit_error", "enforced_spend_limit_reached"), "EnforcedSpendLimitReachedException", "spend_limit"];
		yield "529" => [529, $error("overloaded_error"), "OverloadedException", null];
		yield "307" => [307, "", "APIConnectionException", null];
		yield "a stall of 30 s" => [200, "{}", "APIConnectionException", null, 30];
	}

	/** Five failed calls of the last ten, rate limits and refused requests included, close the queue for two minutes. */
	public function testRepeatedRateLimitsOpenTheBreaker() : void{
		$this->start();
		foreach([429, 429, 400, 429, 429] as $i => $status){
			self::assertSame("1", self::one("SELECT breaker_reason IS NULL FROM feedback_control"));
			self::api($status, ["type" => "error", "error" => ["type" => $status === 429 ? "rate_limit_error" : "invalid_request_error", "message" => ""]]);
			self::submit("the gate is stuck", $i + 1);
			self::settled($i + 1);
		}
		self::await("breaker", fn() => self::one("SELECT ai_ready = 0 AND breaker_reason = 'api_errors'
			AND breaker_until BETWEEN UTC_TIMESTAMP() + INTERVAL 100 SECOND AND UTC_TIMESTAMP() + INTERVAL 120 SECOND FROM feedback_control") === "1");
	}

	/** A reply with usage costs its usage, whether or not it can be used. */
	#[DataProvider("replies")]
	public function testAReply(array|string $reply, string $stop, string $record, string $log = "answered, ") : void{
		self::says($reply, self::USAGE, $stop);
		$this->start();
		self::submit("he is here");
		self::assertSame($record, self::record());
		self::assertSame("10990", self::one("SELECT charged FROM feedback_attempt"));
		self::assertStringContainsString($log, self::log());
		self::assertStringNotContainsString("he is here", self::log());
	}

	/** @return iterable<string, array{0: array<string, mixed>|string, 1: string, 2: string, 3?: string}> */
	public static function replies() : iterable{
		$plain = "plain|none|0|raw he is here";
		yield "a refusal" => [["safety" => "none"], "refusal", "plain|none|1|raw he is here", '"error":"refusal"'];
		yield "cut off" => ['{"verdict":"acc', "max_tokens", $plain, '"error":"max_tokens"'];
		yield "broken JSON" => ['{"verdict":"accept","safety":"distress"', "end_turn", $plain, '"error":"unreadable_reply"'];
		yield "no safety field" => ['{"verdict":"accept","kind":"bug","personal_details":false}', "end_turn", $plain, '"error":"unreadable_reply"'];
		yield "no verdict" => [["verdict" => "maybe"], "end_turn", $plain, '"error":"unreadable_reply"'];
		yield "personal details with a broken verdict" => [["verdict" => "maybe", "personal_details" => true], "end_turn", "ai|none|0", "a reply off its schema"];
		yield "a broken severity" => [["severity" => "awful"], "end_turn", "ai|none|0|raw he is here", "a reply off its schema"];
		yield "an unknown safety word" => [["safety" => "self_harm"], "end_turn", "safety|harm_by_other|1|raw he is here", "unknown safety value, kept as harm_by_other"];
		yield "an unknown safety word and nothing else" => ['{"safety":7}', "end_turn", "safety|harm_by_other|1|raw he is here", "unknown safety value, kept as harm_by_other"];
		yield "distress with a broken verdict" => [["safety" => "distress", "verdict" => [], "personal_details" => "x"], "end_turn", "safety|distress|1|raw he is here", "a reply off its schema"];
	}

	public function testAReplyWithoutUsageCostsItsWholeReservation() : void{
		self::says([], null);
		$this->start();
		self::submit("the gate is stuck");
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertFullyCharged();
	}

	/** A safety flag elsewhere clears the words between the claim and the read: nothing is asked and nothing reserved. */
	public function testATurnWithoutItsWordsMakesNoCall() : void{
		self::$root->query("CREATE TRIGGER words_gone BEFORE UPDATE ON feedback_turn FOR EACH ROW SET NEW.text_api = IF(NEW.state = 'working', NULL, NEW.text_api)");
		try{
			$this->start();
			self::submit("the gate is stuck");
			self::assertSame("plain|none|0|raw the gate is stuck", self::record());
		}finally{
			self::$root->query("DROP TRIGGER words_gone");
		}
		self::assertSame([], self::requests());
		self::assertSame("0", self::one("SELECT COUNT(*) FROM feedback_attempt"));
	}

	/** Section 11 rule 7, which a new key does not end. */
	public function testAUsageAboveItsReservationIsChargedAndEndsCallsUntilARestart() : void{
		self::says([], ["output_tokens" => 9000] + self::USAGE);
		$this->start();
		self::submit("the gate is stuck");
		self::settled();
		self::assertSame("97490 97490", self::one("SELECT CONCAT_WS(' ', charged, spent) FROM feedback_attempt JOIN feedback_budget ON kind = 'day'"));
		self::await("breaker", fn() => self::one("SELECT ai_ready = 0 AND breaker_reason = 'over_reserve' AND breaker_until IS NULL FROM feedback_control") === "1");
	}

	/** Four texts at once with room for two calls: the rest are saved plain, and spent stays under the cap. */
	public function testTheCapHolds() : void{
		self::says([], null, "end_turn", 1);
		$this->start();
		self::$root->query("INSERT INTO feedback_budget (kind, period_start, spent) VALUES ('day', UTC_DATE(), 5000000 - 100000), ('month', UTC_DATE() - INTERVAL DAYOFMONTH(UTC_DATE()) - 1 DAY, 0)");
		foreach([1, 2, 3, 4] as $n){
			self::submit("the gate is stuck", $n);
		}
		self::await("records", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "4");
		self::settled(2);
		self::assertCount(2, self::requests());
		self::assertSame("2 1 1", self::one("SELECT CONCAT_WS(' ', (SELECT COUNT(*) FROM feedback_record WHERE source = 'plain'), spent <= 5000000, reserved = 0) FROM feedback_budget WHERE kind = 'day'"));
	}

	public function testAtMostFourCallsAreInFlight() : void{
		self::says([], self::USAGE, "end_turn", 2);
		$this->start();
		foreach(range(1, 6) as $n){
			self::submit("the gate is stuck", $n);
		}
		$most = 0;
		self::await("records", static function() use (&$most) : bool{
			$most = max($most, (int) self::one("SELECT COUNT(*) FROM feedback_attempt WHERE settled_at IS NULL"));
			return self::one("SELECT COUNT(*) FROM feedback_record") === "6";
		});
		self::assertSame(4, $most);
	}

	/** An attempt reserved before midnight: its rows become yesterday's while the call runs. */
	public function testASettleLandsOnTheDayItsAttemptNames() : void{
		self::says([], self::USAGE, "end_turn", 2);
		$this->start();
		self::submit("the gate is stuck");
		self::await("request", fn() => self::requests() !== []);
		self::$root->query("UPDATE feedback_attempt SET budget_day = budget_day - INTERVAL 1 DAY");
		self::$root->query("UPDATE feedback_budget SET period_start = period_start - INTERVAL 1 DAY WHERE kind = 'day'");
		self::$root->query("INSERT INTO feedback_budget (kind, period_start) VALUES ('day', UTC_DATE())");
		self::settled();
		self::assertSame("10990 0, 0 0", self::one("SELECT GROUP_CONCAT(spent, ' ', reserved ORDER BY period_start SEPARATOR ', ') FROM feedback_budget WHERE kind = 'day'"));
	}

	/** The player logs out while the call runs, and in the second case another instance's sweep saves the turn first. */
	#[DataProvider("late")]
	public function testALateReplyStillActsOnItsFlag(bool $swept, array $reply, string $record) : void{
		self::says($reply, self::USAGE, "end_turn", 3);
		$this->start();
		self::submit("canary one");
		self::await("request", fn() => self::requests() !== []);
		self::$plugin->execute_query("CALL feedback_close(?, 7770001)", [self::id(1)]);
		if($swept){
			self::sweep(21);
			self::assertSame("plain|none|0|raw canary one", self::record());
		}
		self::settled();
		self::await("record", fn() => self::one("SELECT source <> 'plain' FROM feedback_record") === "1");
		self::assertSame($record, self::record());
		if($reply["personal_details"] ?? false){
			self::assertNowhere("canary");
		}else{
			self::assertSame("1", self::one("SELECT notified_at IS NULL AND unsent_since IS NOT NULL FROM feedback_record"));
		}
	}

	/** @return iterable<string, array{bool, array<string, mixed>, string}> */
	public static function late() : iterable{
		foreach(["working" => false, "swept" => true] as $name => $swept){
			yield "$name, distress" => [$swept, ["safety" => "distress"], "safety|distress|1|raw canary one"];
			foreach(["accept", "ask", "empty", "abusive", "not_feedback"] as $verdict){
				yield "$name, personal details, $verdict" => [$swept, ["personal_details" => true, "verdict" => $verdict], "ai|none|0"];
			}
		}
	}

	/** MySQL gives up on the answer's lock, ends its connection or picks it out of a deadlock. The flag arrives all the same, once. */
	#[DataProvider("faults")]
	public function testAnAnswerIsSentAgain(string $fault, string $logged) : void{
		self::says(["safety" => "distress"], self::USAGE, "end_turn", 2);
		$this->start();
		self::submit("i cannot go on");
		self::await("request", fn() => self::requests() !== []);
		self::$root->begin_transaction();
		// More rows changed than the answer has, so the answer is the one MySQL ends.
		self::$root->query("UPDATE accounts SET created_at = created_at + INTERVAL 1 SECOND WHERE id > 7770000");
		self::$root->query($fault === "deadlock" ? "SELECT 1 FROM feedback_turn FOR UPDATE" : "SELECT 1 FROM feedback_conversation FOR UPDATE");
		self::await("blocked answer", fn() => self::blocked() !== null);
		match($fault){
			"kill" => self::$root->query("KILL " . self::blocked()),
			"deadlock" => self::$root->query("SELECT 1 FROM feedback_conversation FOR UPDATE"),
			default => null,
		};
		self::await("second try", fn() => str_contains(self::log(), $logged));
		self::$root->rollback();
		self::assertSame("safety|distress|1|raw i cannot go on", self::record());
		self::assertStringNotContainsString("plain", self::log());
	}

	/** @return iterable<string, array{string, string}> */
	public static function faults() : iterable{
		yield "a lock wait" => ["wait", '"error":"mysql 1205"'];
		yield "a lost connection" => ["kill", '"error":"mysql 2'];
		yield "a deadlock" => ["deadlock", '"error":"mysql 1213"'];
	}

	/** The worker's connection while a row lock holds it up. */
	private static function blocked() : ?string{
		return self::one("SELECT t.processlist_id FROM performance_schema.data_lock_waits w JOIN performance_schema.threads t ON t.thread_id = w.requesting_thread_id
			WHERE t.processlist_user = 'feedback_worker'");
	}

	/** Killed at each step of a turn, with what it was doing undone: the sweep answers the turn and no money is below the reservation. */
	#[DataProvider("steps")]
	public function testAWorkerKilledAtAnyStep(?string $lock, int $attempts) : void{
		self::says([], self::USAGE, "end_turn", 2);
		$this->start();
		if($lock === "feedback_budget"){
			self::$root->query("INSERT INTO feedback_budget (kind, period_start) VALUES ('day', UTC_DATE()), ('month', UTC_DATE() - INTERVAL DAYOFMONTH(UTC_DATE()) - 1 DAY)");
		}else{
			self::submit("the gate is stuck");
			self::await("request", fn() => self::requests() !== []);
		}
		if($lock !== null){
			self::$root->begin_transaction();
			self::$root->query("SELECT 1 FROM $lock FOR UPDATE");
			if($lock === "feedback_budget"){
				self::submit("the gate is stuck");
			}
			self::await("blocked step", fn() => self::blocked() !== null);
			$connection = self::blocked();
		}
		$this->end(SIGKILL);
		if($lock !== null){
			self::$root->query("KILL $connection");
			self::$root->rollback();
		}
		self::sweep(0);
		self::assertSame("working", self::one("SELECT state FROM feedback_turn"));
		self::sweep(130);
		self::assertSame("plain|none|0|raw the gate is stuck", self::record());
		self::assertSame("$attempts 1", self::one("SELECT CONCAT_WS(' ', COUNT(*), IFNULL(MIN(settled_at IS NOT NULL AND (charged = reserved OR charged = 10990)), 1)) FROM feedback_attempt"));
		self::assertSame("1", self::one("SELECT IFNULL(SUM(reserved), 0) = 0 AND IFNULL(SUM(spent), 0) = 2 * (SELECT IFNULL(SUM(charged), 0) FROM feedback_attempt) FROM feedback_budget"));
	}

	/** @return iterable<string, array{?string, int}> */
	public static function steps() : iterable{
		yield "reserving" => ["feedback_budget", 0];
		yield "calling" => [null, 1];
		yield "settling" => ["feedback_attempt", 1];
		yield "answering" => ["feedback_conversation", 1];
	}

	/** Criterion 4: no worker, no player, and another instance's sweep. */
	public function testAQueuedTurnOfAStoppedWorkerIsSaved() : void{
		$this->start();
		$this->end(SIGKILL);
		self::submit("the gate is stuck");
		self::sweep(21);
		self::assertSame("plain|none|0|raw the gate is stuck", self::record());
	}

	public function testAStopEndsTheCallInFlightFirst() : void{
		self::says([], self::USAGE, "end_turn", 2);
		$this->start();
		self::submit("the gate is stuck");
		self::await("request", fn() => self::requests() !== []);
		$this->end(SIGTERM);
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertSame("0", self::one("SELECT ai_ready FROM feedback_control"));
		self::assertStringEndsWith("\"status\":\"stopped\"}\n", self::log());
	}

	/** The stop comes while the reservation waits for a lock, and the worker still reads what it reserved. */
	public function testAStopDuringAReservationKeepsItsResult() : void{
		self::says([]);
		$this->start();
		self::$root->query("INSERT INTO feedback_budget (kind, period_start) VALUES ('day', UTC_DATE()), ('month', UTC_DATE() - INTERVAL DAYOFMONTH(UTC_DATE()) - 1 DAY)");
		self::$root->begin_transaction();
		self::$root->query("SELECT 1 FROM feedback_budget FOR UPDATE");
		self::submit("the gate is stuck");
		self::await("blocked reservation", fn() => self::blocked() !== null);
		proc_terminate($this->worker, SIGTERM);
		usleep(300_000);
		self::$root->rollback();
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
	}

	/** The database is held up at a stop. Four flags are stored once it is free again, or said to be lost before the grace of 10 seconds ends. */
	#[DataProvider("holds")]
	public function testAStopKeepsAFlaggedAnswerTrying(float $held, string $record, int $lost) : void{
		self::says(["safety" => "distress"], self::USAGE, "end_turn", 1);
		$this->start();
		foreach([1, 2, 3, 4] as $n){
			self::submit("i cannot go on", $n);
		}
		self::await("four requests", fn() => count(self::requests()) === 4);
		self::$root->begin_transaction();
		self::$root->query("SELECT 1 FROM feedback_conversation FOR UPDATE");
		self::await("blocked answer", fn() => self::blocked() !== null);
		$stopped = microtime(true);
		proc_terminate($this->worker, SIGTERM);
		self::await("end", fn() => microtime(true) > $stopped + $held || !proc_get_status($this->worker)["running"]);
		self::$root->rollback();
		$this->end(SIGTERM);
		self::assertLessThan(10, microtime(true) - $stopped);
		self::sweep(130);
		self::assertSame("4 $record", self::one("SELECT CONCAT_WS(' ', COUNT(*), GROUP_CONCAT(DISTINCT source, '|', safety)) FROM feedback_record"));
		self::assertSame($lost, substr_count(self::log(), '"status":"a safety flag was lost at a stop"'));
		self::assertStringEndsWith("\"status\":\"stopped\"}\n", self::log());
	}

	/** @return iterable<string, array{float, string, int}> */
	public static function holds() : iterable{
		yield "for 3 s" => [3, "safety|distress", 0];
		yield "past the grace" => [20, "plain|none", 4];
	}

	/** With no key to use it still beats, sweeps and purges, and it never sends a real key to another address. */
	#[DataProvider("keys")]
	public function testAWorkerWithoutAUsableKey(string $key, string $logged) : void{
		self::$root->query("UPDATE feedback_control SET heartbeat_at = NOW(3), ai_ready = 1");
		self::submit("the gate is stuck");
		self::$root->query("UPDATE feedback_turn SET created_at = created_at - INTERVAL 21 SECOND");
		self::$root->query("INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question, created_at)
			VALUES ('old', 7770002, 'i1', 'ai', 'dropped', 'MORE', NOW() - INTERVAL 56 DAY)");
		self::$root->query("UPDATE feedback_control SET heartbeat_at = NULL");
		$this->start($key, 0);
		self::assertSame("plain|none|0|raw the gate is stuck", self::record());
		self::await("purge", fn() => self::one("SELECT COUNT(*) FROM feedback_conversation") === "1");
		self::assertSame([], self::requests());
		self::assertStringContainsString($logged, self::log());
		self::assertNowhere("canary");
	}

	/** @return iterable<string, array{string, string}> */
	public static function keys() : iterable{
		yield "none" => ["", '"status":"no key"'];
		yield "another than the test value" => ["sk-ant-fake-canary", "the key is not sent to another address"];
	}

	/** Another instance's sweep, $seconds from now. */
	private static function sweep(int $seconds) : void{
		self::$plugin->query("SET timestamp = " . (time() + $seconds));
		self::$plugin->query("CALL feedback_sweep(20, 600)");
		self::$plugin->query("SET timestamp = DEFAULT");
	}

	private static function assertFullyCharged() : void{
		self::assertSame("1 1 1", self::one("SELECT CONCAT_WS(' ', charged = a.reserved, (SELECT COUNT(*) FROM feedback_budget WHERE spent = a.reserved AND reserved = 0) = 2, calls)
			FROM feedback_attempt a JOIN feedback_budget b ON b.kind = 'day'"));
	}

	/** No row of a feedback table and no log line holds $canary. */
	private static function assertNowhere(string $canary) : void{
		$rows = "";
		foreach(["conversation", "turn", "attempt", "record", "account", "limit", "budget", "control"] as $table){
			$rows .= json_encode(self::$root->query("SELECT * FROM feedback_$table")->fetch_all());
		}
		self::assertStringNotContainsString($canary, $rows . self::log());
	}
}
