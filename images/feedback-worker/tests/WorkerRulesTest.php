<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use mysqli;
use PHPUnit\Framework\Attributes\DataProvider;
use riftal\infra\feedback\KeyFile;

/** Spec 040 sections 7, 11 and 13 and acceptance criteria 4 to 8, 20 and 25, each from the worker's side. */
final class WorkerRulesTest extends WorkerCase{

	/** Section 7's table: one attempt, the whole reservation charged, the words saved plain, and the breaker. */
	#[DataProvider("errors")]
	public function testAnError(int $status, mixed $body, string $error, ?string $reason, int $cut = 0, bool $held = false) : void{
		self::api($status, $body, $cut);
		$held && self::hold();
		$this->start();
		self::submit("the gate is stuck");
		self::assertSame("plain|none|0|raw the gate is stuck", self::record());
		self::assertSame($error, self::one("SELECT error_class FROM feedback_attempt"));
		self::assertFullyCharged();
		self::assertCount(1, self::requests());
		self::await("second heartbeat", fn() => self::one("SELECT ai_ready = " . (int) ($reason === null) . " AND heartbeat_at > (SELECT settled_at FROM feedback_attempt) FROM feedback_control") === "1");
		self::assertSame($reason, self::one("SELECT breaker_reason FROM feedback_control"));
		self::assertSame($reason === "spend_limit" ? "1" : null, self::one("SELECT breaker_until BETWEEN UTC_TIMESTAMP() + INTERVAL 50 MINUTE AND UTC_TIMESTAMP() + INTERVAL 60 MINUTE FROM feedback_control"));
		self::assertNowhere(KeyFile::TEST_KEY);
	}

	/** @return iterable<string, array{0: int, 1: mixed, 2: string, 3: ?string, 4?: int, 5?: bool}> */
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
		yield "a stall" => [200, "{}", "APIConnectionException", null, 0, true];
		yield "a connection cut in the middle of the reply" => [200, str_repeat(" ", 1000) . "{}", "APIConnectionException", null, 30];
		yield "a connection closed without a byte" => [200, "{}", "APIConnectionException", null, 100];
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
			AND breaker_until BETWEEN UTC_TIMESTAMP() + INTERVAL 30 SECOND AND UTC_TIMESTAMP() + INTERVAL 120 SECOND FROM feedback_control") === "1");
	}

	/** The API worked, and a player can bring either about, so neither may close the queue to the others. */
	public function testARefusalAndACutOffReplyAreNoFailures() : void{
		$this->start();
		foreach(["refusal", "refusal", "refusal", "max_tokens", "max_tokens", "max_tokens"] as $i => $stop){
			self::says([], self::USAGE, $stop);
			self::submit("the gate is stuck", $i + 1);
			self::await("plain record", fn() => self::one("SELECT COUNT(*) FROM feedback_record WHERE source = 'plain'") === (string) ($i + 1));
		}
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at > (SELECT MAX(settled_at) FROM feedback_attempt) FROM feedback_control") === "1");
		self::assertSame("1 1", self::one("SELECT CONCAT_WS(' ', ai_ready, breaker_reason IS NULL) FROM feedback_control"));
		self::assertCount(6, self::requests());
	}

	/** A reply with usage costs its usage, whether or not it can be used. */
	#[DataProvider("replies")]
	public function testAReply(array|string $reply, string $stop, string $record, string $log = "answered, ") : void{
		self::says($reply, self::USAGE, $stop);
		$this->start();
		self::submit("he is here");
		self::assertSame($record, self::record());
		self::settled();
		self::assertSame("10990", self::one("SELECT charged FROM feedback_attempt"));
		self::await("log line", fn() => str_contains(self::log(), $log));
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
		self::says([], null);
		self::hold();
		$this->start();
		self::$root->query("INSERT INTO feedback_budget (kind, period_start, spent) VALUES ('day', UTC_DATE(), 5000000 - 100000), ('month', UTC_DATE() - INTERVAL DAYOFMONTH(UTC_DATE()) - 1 DAY, 0)");
		foreach([1, 2, 3, 4] as $n){
			self::submit("the gate is stuck", $n);
		}
		self::await("two plain records", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "2");
		self::release();
		self::await("records", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "4");
		self::settled(2);
		self::assertCount(2, self::requests());
		self::assertSame("2 1 1", self::one("SELECT CONCAT_WS(' ', (SELECT COUNT(*) FROM feedback_record WHERE source = 'plain'), spent <= 5000000, reserved = 0) FROM feedback_budget WHERE kind = 'day'"));
	}

	public function testAtMostFourCallsAreInFlight() : void{
		self::says([]);
		self::hold();
		$this->start();
		foreach(range(1, 6) as $n){
			self::submit("the gate is stuck", $n);
		}
		self::await("four requests", fn() => count(self::requests()) === 4);
		// A heartbeat later the worker has had many chances to claim a fifth.
		$beat = self::one("SELECT heartbeat_at FROM feedback_control");
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at FROM feedback_control") !== $beat);
		self::assertCount(4, self::requests());
		self::release();
		self::await("records", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "6");
	}

	/** An attempt reserved before midnight: its rows become yesterday's while the call runs. */
	public function testASettleLandsOnTheDayItsAttemptNames() : void{
		self::says([]);
		self::hold();
		$this->start();
		self::submit("the gate is stuck");
		self::await("request", fn() => self::requests() !== []);
		self::$root->query("UPDATE feedback_attempt SET budget_day = budget_day - INTERVAL 1 DAY");
		self::$root->query("UPDATE feedback_budget SET period_start = period_start - INTERVAL 1 DAY WHERE kind = 'day'");
		self::$root->query("INSERT INTO feedback_budget (kind, period_start) VALUES ('day', UTC_DATE())");
		self::release();
		self::settled();
		self::assertSame("10990 0, 0 0", self::one("SELECT GROUP_CONCAT(spent, ' ', reserved ORDER BY period_start SEPARATOR ', ') FROM feedback_budget WHERE kind = 'day'"));
	}

	/** The player logs out while the call runs, and in the second case another instance's sweep saves the turn first. */
	#[DataProvider("late")]
	public function testALateReplyStillActsOnItsFlag(bool $swept, array $reply, string $record) : void{
		self::says($reply);
		self::hold();
		$this->start();
		self::submit("canary one");
		self::await("request", fn() => self::requests() !== []);
		self::$plugin->execute_query("CALL feedback_close(?, 7770001)", [self::id(1)]);
		if($swept){
			self::sweep(21);
			self::assertSame("plain|none|0|raw canary one", self::record());
		}
		self::release();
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
		self::says(["safety" => "distress"]);
		self::hold();
		$this->start();
		self::submit("i cannot go on");
		self::await("request", fn() => self::requests() !== []);
		self::$root->begin_transaction();
		// More rows changed than the answer has, so the answer is the one MySQL ends.
		self::$root->query("UPDATE accounts SET created_at = created_at + INTERVAL 1 SECOND WHERE id > 7770000");
		self::$root->query($fault === "deadlock" ? "SELECT 1 FROM feedback_turn FOR UPDATE" : "SELECT 1 FROM feedback_conversation FOR UPDATE");
		self::release();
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

	/** Submits a text and leaves the worker waiting for a lock on $table in the middle of that turn. Returns its connection. */
	private function stick(string $table) : string{
		$lock = static function() use ($table) : void{
			self::$root->begin_transaction();
			self::$root->query("SELECT 1 FROM $table FOR UPDATE");
		};
		self::hold();
		$this->start();
		if($table === "feedback_budget"){
			self::$root->query("INSERT INTO feedback_budget (kind, period_start) VALUES ('day', UTC_DATE()), ('month', UTC_DATE() - INTERVAL DAYOFMONTH(UTC_DATE()) - 1 DAY)");
			$lock();
			self::submit("the gate is stuck");
		}else{
			self::submit("the gate is stuck");
			self::await("request", fn() => self::requests() !== []);
			$lock();
		}
		self::release();
		self::await("blocked step", fn() => self::blocked() !== null);
		return (string) self::blocked();
	}

	/** The reserve and the settle, whose repeat books nothing twice. */
	#[DataProvider("booked")]
	public function testABookingIsMadeAgainAfterALostConnection(string $table) : void{
		self::says([]);
		self::$root->query("KILL " . $this->stick($table));
		self::await("lost connection", fn() => str_contains(self::log(), '"error":"mysql 2'));
		self::$root->rollback();
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertCount(1, self::requests());
		self::assertSame("1 10990 10990 0", self::one("SELECT CONCAT_WS(' ', COUNT(*), MAX(a.charged), MAX(b.spent), MAX(b.reserved)) FROM feedback_attempt a JOIN feedback_budget b ON b.kind = 'day'"));
	}

	/** @return iterable<string, array{string}> */
	public static function booked() : iterable{
		yield "reserve" => ["feedback_budget"];
		yield "settle" => ["feedback_attempt"];
	}

	/** Killed at each step of a turn, with what it was doing undone: the sweep answers the turn and no money is below the reservation. */
	#[DataProvider("steps")]
	public function testAWorkerKilledAtAnyStep(?string $table, int $attempts) : void{
		self::says([]);
		if($table === null){
			self::hold();
			$this->start();
			self::submit("the gate is stuck");
			self::await("request", fn() => self::requests() !== []);
			$this->end(SIGKILL);
		}else{
			$connection = $this->stick($table);
			$this->end(SIGKILL);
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
		self::says([]);
		self::hold();
		$this->start();
		self::submit("the gate is stuck");
		self::await("request", fn() => self::requests() !== []);
		proc_terminate($this->worker, SIGTERM);
		self::release();
		$this->end(SIGTERM);
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertSame("0", self::one("SELECT ai_ready FROM feedback_control"));
		self::assertStringEndsWith("\"status\":\"stopped\"}\n", self::log());
	}

	/** The stop comes while the reservation waits for a lock, and the worker still reads what it reserved. */
	public function testAStopDuringAReservationKeepsItsResult() : void{
		self::says([]);
		$this->stick("feedback_budget");
		proc_terminate($this->worker, SIGTERM);
		self::$root->rollback();
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
	}

	/**
	 * Four flagged replies are read and the database is stuck when the stop
	 * comes. They are stored once it is free again, or said to be lost before
	 * the grace ends, and a stuck budget holds none of them up.
	 */
	#[DataProvider("stops")]
	public function testAStopKeepsFlaggedAnswersTrying(string $table, int $grace, bool $freed, string $record, int $lost) : void{
		self::says(["safety" => "distress"]);
		self::hold();
		putenv("FEEDBACK_STOP_GRACE_SECONDS=$grace");
		$this->start();
		putenv("FEEDBACK_STOP_GRACE_SECONDS");
		foreach([1, 2, 3, 4] as $n){
			self::submit("i cannot go on", $n);
		}
		self::await("four requests", fn() => count(self::requests()) === 4);
		self::$root->begin_transaction();
		self::$root->query("SELECT 1 FROM $table FOR UPDATE");
		self::release();
		self::await("four stuck turns", fn() => preg_match_all('/"database busy","turn":"(\d+)"/', self::log(), $busy) !== 0 && count(array_unique($busy[1])) === 4);
		$stopped = microtime(true);
		proc_terminate($this->worker, SIGTERM);
		if($freed){
			$tries = substr_count(self::log(), "database busy");
			self::await("another try", fn() => substr_count(self::log(), "database busy") > $tries);
			self::$root->rollback();
		}
		self::await("end", fn() => !proc_get_status($this->worker)["running"]);
		self::assertLessThan($grace, microtime(true) - $stopped);
		self::$root->rollback();
		self::sweep(130);
		self::assertSame("4 $record", self::one("SELECT CONCAT_WS(' ', COUNT(*), GROUP_CONCAT(DISTINCT source, '|', safety)) FROM feedback_record"));
		if($table !== "feedback_conversation"){
			self::assertSame("4", self::one("SELECT COUNT(*) FROM feedback_attempt WHERE settled_at IS NOT NULL AND charged = reserved"));
		}
		self::assertSame($lost, substr_count(self::log(), '"status":"a safety flag was lost at a stop"'));
		self::assertStringEndsWith("\"status\":\"stopped\"}\n", self::log());
	}

	/** @return iterable<string, array{string, int, bool, string, int}> */
	public static function stops() : iterable{
		// Docker's own 10 seconds where the worker has to give up in time, and more where it has to succeed on a busy runner.
		yield "answers held for a while" => ["feedback_conversation", 30, true, "safety|distress", 0];
		yield "answers held past the grace" => ["feedback_conversation", 10, false, "plain|none", 4];
		yield "settles held past the grace" => ["feedback_attempt", 10, false, "safety|distress", 0];
		yield "budget held past the grace" => ["feedback_budget", 10, false, "safety|distress", 0];
	}

	/** An error no repeat ends, as of a full table. The words are saved for a person to read, and the call is settled. */
	public function testAFlagTheDatabaseRefusesIsLogged() : void{
		self::$root->query("CREATE TRIGGER no_safety BEFORE UPDATE ON feedback_record FOR EACH ROW
			BEGIN IF NEW.source = 'safety' THEN SIGNAL SQLSTATE 'HY000' SET MYSQL_ERRNO = 1114; END IF; END");
		try{
			self::says(["safety" => "distress"]);
			$this->start();
			self::submit("i cannot go on");
			self::assertSame("plain|none|1|raw i cannot go on", self::record());
		}finally{
			self::$root->query("DROP TRIGGER no_safety");
		}
		self::assertSame("10990", self::one("SELECT charged FROM feedback_attempt"));
		self::assertStringContainsString('"status":"a safety flag was refused by the database","turn":', self::log());
	}

	/**
	 * Every timed task is stuck while a reply waits. The worker reads it after
	 * the first of them, since after two its 12 seconds would be over.
	 */
	public function testStuckTasksHoldUpNoReply() : void{
		self::says([]);
		self::hold();
		$this->start();
		// The timed tasks run together every 5 seconds from the heartbeat. A request made just before the next run has most of its 12 seconds left for them to be stuck in.
		self::await("a moment before the next run", function() : bool{
			$into = microtime(true) - (float) self::one("SELECT UNIX_TIMESTAMP(heartbeat_at) FROM feedback_control");
			return $into > 4.0 && $into < 4.6;
		});
		self::submit("the gate is stuck");
		self::await("request", fn() => self::requests() !== []);
		self::whileLocked("feedback_control", static function(mysqli $other) : void{
			$other->query("LOCK TABLES feedback_conversation WRITE");
			self::release();
			self::await("read reply", fn() => str_contains(self::log(), "database busy"));
		});
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertSame("10990", self::one("SELECT charged FROM feedback_attempt"));
	}

	/** A stuck sweep takes longer than the 5 seconds after which it runs again, and the heartbeat still gets its turn. */
	public function testAStuckSweepDoesNotShutOutTheHeartbeat() : void{
		$this->start();
		self::whileLocked("feedback_conversation", static function() : void{
			self::await("failed sweep", fn() => str_contains(self::log(), "sweep failed"));
			self::await("tried heartbeat", fn() => str_contains(self::log(), "heartbeat failed"));
		});
		self::assertLessThan(strpos(self::log(), "heartbeat failed"), strpos(self::log(), "sweep failed"));
	}

	/** Locks $table, waits until the worker is stuck on it and runs $then with another connection. */
	private static function whileLocked(string $table, \Closure $then) : void{
		$other = new mysqli("127.0.0.1", "root", "root", (string) getenv("MYSQL_DATABASE"));
		self::$root->query("LOCK TABLES $table WRITE");
		try{
			self::await("stuck task", fn() => $other->query("SELECT 1 FROM information_schema.processlist WHERE state = 'Waiting for table metadata lock'")->num_rows > 0);
			$then($other);
		}finally{
			$other->close();
			self::$root->query("UNLOCK TABLES");
		}
	}

	private static function settled(int $count = 1) : void{
		self::await("$count settled", fn() => self::one("SELECT COUNT(*) FROM feedback_attempt WHERE settled_at IS NOT NULL") === (string) $count);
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

	private static function log() : string{
		return (string) file_get_contents(self::$folder . "/log");
	}

	/** Any answer of the API. $cut is the share of 100 of it that is never sent. */
	private static function api(int $status, mixed $body, int $cut = 0) : void{
		file_put_contents(self::$folder . "/reply", json_encode(["status" => $status, "cut" => $cut, "body" => $body,
			"headers" => ["request-id: req_fake 1\u{e9}", "Location: http://" . self::API . "/elsewhere"]]));
	}

	/** Keeps the API's answers back until release(), so that a test sets the order and no clock does. */
	private static function hold() : void{
		touch(self::$folder . "/hold");
	}

	private static function release() : void{
		unlink(self::$folder . "/hold");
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
