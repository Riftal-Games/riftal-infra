<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use riftal\infra\feedback\HelpModel;
use riftal\infra\feedback\KeyFile;

/** /ask's questions from the queue to the plugin's row, spec 041 sections 6, 10, 11 and 13, on the real book of the plugin's phar. */
final class HelpWorkerTest extends WorkerCase{

	private static string $sha;

	/** @var list<string> the book's ids */
	private static array $ids;

	private static int $asked = 0;

	public static function setUpBeforeClass() : void{
		parent::setUpBeforeClass();
		$book = (string) file_get_contents("phar://" . getenv("GAME_PHAR") . "/resources/help/book.yml");
		self::$sha = hash("sha256", $book);
		self::$ids = array_map(strval(...), array_keys((array) yaml_parse($book)["entries"]));
		self::$root->execute_query("INSERT IGNORE INTO help_book (book_sha, entry_ids) VALUES (?, ?)", [self::$sha, json_encode(self::$ids)]);
	}

	public function testAGoodAnswerIsReservedAskedSettledAndWritten() : void{
		self::picked(["entries" => [self::$ids[0], self::$ids[1]]]);
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame("answered|answer|" . self::$ids[0] . "|" . self::$ids[1] . "|-|none|0|0|en|1", self::resolved($turn));
		self::assertSame("620 2500 0 350 10990 req_fake1 1 10990 10990 0 1", self::one("SELECT CONCAT_WS(' ', input_tokens, cache_write_tokens, cache_read_tokens, output_tokens, charged, request_id,
			a.reserved > charged, (SELECT spent FROM help_budget WHERE kind = 'day'), (SELECT spent FROM feedback_budget WHERE kind = 'day'),
			(SELECT reserved FROM help_budget WHERE kind = 'day'), (SELECT calls FROM help_budget WHERE kind = 'month')) FROM help_attempt a"));

		self::assertCount(1, self::requests());
		[$request] = self::requests();
		self::assertSame(["/v1/messages", "Bearer " . KeyFile::TEST_KEY], [$request["path"], $request["key"]]);
		$body = json_decode($request["body"], true);
		$model = self::model();
		self::assertSame(["claude-haiku-5-5", 1024, "low"], [$body["model"], $body["max_tokens"], $body["output_config"]["effort"]]);
		self::assertSame([["type" => "text", "text" => $model->system, "cache_control" => ["type" => "ephemeral"]]], $body["system"]);
		self::assertStringContainsString("\nTHE BOOK\nversion: " . self::$sha . "\n" . self::$ids[0] . " | ", $body["system"][0]["text"]);
		self::assertSame(self::$ids, $body["output_config"]["format"]["schema"]["properties"]["entries"]["items"]["enum"]);
		self::assertSame("json_schema", $body["output_config"]["format"]["type"]);
		self::assertSame([["role" => "user", "content" => '{"context":{"rank":"C","layer":3,"world":"pit","language":"en_US","build":"v1.2","recent_events":["dying","selling"],'
			. '"pvp_here":true,"next_rank":"money"},"question":"zebra quantum wood"}']], $body["messages"]);
		foreach(["777000", "Gamertag", "2535400000000001", (string) self::one("SELECT uuid FROM accounts WHERE id = 7770001"), "127.0.0.1"] as $identity){
			self::assertStringNotContainsString($identity, $request["body"]);
		}
		self::assertNowhereInHelp("zebra");
		self::await("log line", fn() => str_contains(self::log(), "help answered, answered"));
	}

	/** @param list<int|string> $entries a number is the book's id at that place */
	#[DataProvider("picks")]
	public function testAPickTheBookAllows(string $status, array $entries, string $row, bool $kept) : void{
		self::picked(["status" => $status, "entries" => self::named($entries)]);
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame(strtr($row, ["#0" => self::$ids[0], "#1" => self::$ids[1]]), self::resolved($turn));
		self::assertSame($kept ? "1" : "0", self::one("SELECT text_api IS NOT NULL FROM help_turn"));
		self::assertSame("1", self::one("SELECT text_raw IS NULL FROM help_turn"));
	}

	/** @return iterable<string, array{string, list<int|string>, string, bool}> */
	public static function picks() : iterable{
		yield "two ids" => ["answer", [1, 0], "answered|answer|#1|#0|-|none|0|0|en|1", false];
		yield "a partial" => ["partial", [0], "answered|partial|#0|-|-|none|0|0|en|1", false];
		yield "none keeps the scrubbed question as a gap" => ["none", [], "answered|none|-|-|-|none|0|0|en|1", true];
	}

	/** Spec 041 section 11: any other reply goes to the matcher, the whole call is paid for, and no words stay. */
	#[DataProvider("unusable")]
	public function testAReplyTheBookDoesNotAllowGoesToTheMatcher(array|string $reply, string $stop, string $failure) : void{
		self::says(is_array($reply) ? (string) json_encode(self::reading($reply)) : $reply, self::USAGE, $stop);
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame("local|-|-|-|$failure|none|0|0|-|1", self::resolved($turn));
		self::assertSame("10990 1 0", self::one("SELECT CONCAT_WS(' ', charged, error_class IS NULL, (SELECT text_api IS NOT NULL OR text_raw IS NOT NULL FROM help_turn)) FROM help_attempt"));
		self::assertCount(1, self::requests());
		self::assertNowhereInHelp("zebra");
	}

	/** @return iterable<string, array{array<string, mixed>|string, string, string}> */
	public static function unusable() : iterable{
		yield "an id the book lacks" => [["entries" => ["rift_ore_places"]], "end_turn", "invalid"];
		yield "one good id and one the book lacks" => [["entries" => [0, "rift_ore_places"]], "end_turn", "invalid"];
		yield "an answer with no id" => [["entries" => []], "end_turn", "invalid"];
		yield "none with an id" => [["status" => "none", "entries" => [0]], "end_turn", "invalid"];
		yield "a partial with two ids" => [["status" => "partial", "entries" => [0, 1]], "end_turn", "invalid"];
		yield "an id twice" => [["entries" => [0, 0]], "end_turn", "invalid"];
		yield "3 ids" => [["entries" => [0, 1, 2]], "end_turn", "invalid"];
		yield "text that is no JSON" => ["pick wood", "end_turn", "invalid"];
		yield "a reply cut off" => ['{"status":"ans', "max_tokens", "invalid"];
		yield "a refusal" => [[], "refusal", "refusal"];
	}

	public function testAQuestionAskedUnderAnotherBookIsNotSent() : void{
		$this->start();
		$turn = self::ask("zebra quantum wood", 1, str_repeat("ab", 32));
		self::assertSame("local|-|-|-|book_version|none|0|0|-|0", self::resolved($turn));
		self::assertSame([], self::requests());
		self::assertSame("0", self::one("SELECT COUNT(*) FROM help_attempt"));
		self::assertSame("0", self::one("SELECT COALESCE(SUM(reserved + spent), 0) FROM help_budget"));
	}

	/** The 8 s limit of spec 041 section 10, and the whole reservation charged, as 040 section 7 has it for an error. */
	public function testACallThatTakesLongerThanEightSecondsGoesToTheMatcher() : void{
		self::hold();
		$this->start();
		$turn = self::ask("zebra quantum wood");
		$asked = microtime(true);
		self::assertSame("local|-|-|-|timeout|none|0|0|-|1", self::resolved($turn));
		self::assertEqualsWithDelta(8.0, microtime(true) - $asked, 3.0);
		self::assertSame("APIConnectionException 1", self::one("SELECT CONCAT_WS(' ', error_class, charged = reserved) FROM help_attempt"));
		self::assertSame("1", self::one("SELECT (SELECT spent FROM help_budget WHERE kind = 'day') = (SELECT reserved FROM help_attempt)"));
		self::assertCount(1, self::requests());
		self::assertNowhereInHelp("zebra");
	}

	/** A flag acts on a reply that is broken in every other field, and the words go to a person. */
	#[DataProvider("flags")]
	public function testASafetyFlagActsWhateverElseIsBroken(array $reply, string $safety) : void{
		self::says((string) json_encode($reply), self::USAGE);
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame("answered|none|-|-|-|$safety|0|0|un|1", self::resolved($turn));
		self::assertSame("safety|$safety|1|raw zebra quantum wood", self::record());
		self::assertSame("1", self::one("SELECT text_raw IS NULL AND text_api IS NULL FROM help_turn"));
		self::await("settle", fn() => self::one("SELECT charged IS NOT NULL FROM help_attempt") === "1");
	}

	/** @return iterable<string, array{array<string, mixed>, string}> */
	public static function flags() : iterable{
		yield "distress with a broken rest" => [["safety" => "distress", "status" => 9, "entries" => "x", "personal_details" => "x"], "distress"];
		yield "a safety word the schema lacks" => [["safety" => "self_harm"], "harm_by_other"];
		yield "harm by another with ids the book lacks" => [["safety" => "harm_by_other", "status" => "answer", "entries" => ["rift_ore_places", "x", "y"]], "harm_by_other"];
	}

	public function testPersonalDetailsEndWithNoPickAndNoWords() : void{
		self::picked(["personal_details" => true, "injection" => true, "status" => "answer", "entries" => [self::$ids[0]]]);
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame("answered|none|-|-|-|none|1|1|en|1", self::resolved($turn));
		self::assertSame("1", self::one("SELECT text_raw IS NULL AND text_api IS NULL FROM help_turn"));
		self::assertNowhereInHelp("zebra");
	}

	/** The spend limit and the key are the account's, so a help call that meets one closes feedback's queue and help's own. */
	public function testTheSpendLimitClosesBothQueues() : void{
		self::api(429, ["type" => "error", "error" => ["type" => "rate_limit_error", "message" => "", "details" => ["error_code" => "enforced_spend_limit_reached"]]]);
		self::hold();
		$this->start();
		$turns = [];
		foreach([1, 2, 3] as $n){
			$turns[] = self::ask("zebra quantum wood", $n);
		}
		self::await("two requests", fn() => count(self::requests()) === 2);
		self::release();
		self::assertSame("local|-|-|-|error|none|0|0|-|1", self::resolved($turns[0]));
		self::assertSame("local|-|-|-|error|none|0|0|-|1", self::resolved($turns[1]));
		self::await("breaker", fn() => self::one("SELECT ai_ready = 0 AND breaker_reason = 'spend_limit' FROM feedback_control") === "1");
		sleep(2);
		self::assertSame("queued", self::one("SELECT state FROM help_turn WHERE public_id = '$turns[2]'"));
		self::assertCount(2, self::requests());
	}

	/** Spec 040 section 13 for help: the words of a question are in no log line, whatever the model says or the API does. */
	public function testNoLogLineHoldsAQuestionsWords() : void{
		self::says((string) json_encode(self::reading(["status" => "answer", "entries" => ["zebra quantum wood"]])), self::USAGE);
		$this->start();
		self::resolved(self::ask("zebra quantum wood"));
		self::await("log line", fn() => str_contains(self::log(), '"status":"help plain, failed"'));
		self::assertStringNotContainsString("zebra", self::log());
		self::assertStringNotContainsString("quantum", self::log());
		self::assertNowhereInHelp("zebra");
	}

	/** The share of spec 041 section 10 is spent: nothing is reserved, nothing is asked, the matcher answers. */
	public function testASpentBudgetMakesNoCall() : void{
		self::$root->query("INSERT INTO help_budget (kind, period_start, spent) VALUES ('day', UTC_DATE(), " . self::model()->number("caps", "day_micro_dollars") . ")");
		$this->start();
		$turn = self::ask("zebra quantum wood");
		self::assertSame("local|-|-|-|error|none|0|0|-|0", self::resolved($turn));
		self::assertSame([], self::requests());
		self::assertSame("0", self::one("SELECT COUNT(*) FROM help_attempt"));
		self::assertSame("0", self::one("SELECT COUNT(*) FROM feedback_budget WHERE spent > 0 OR reserved > 0"));
	}

	/** A cap the yml lowers below one reservation is the cap help_reserve gets, whichever of the two it is. */
	#[DataProvider("caps")]
	public function testHelpReserveGetsTheCapsOfTheYml(string $key) : void{
		$this->phar = self::pharWith(static fn(string $yml) : string => (string) preg_replace("/^  $key: \\d+\$/m", "  $key: 50000", $yml));
		$this->start();
		self::assertSame("local|-|-|-|error|none|0|0|-|0", self::resolved(self::ask("zebra quantum wood")));
		self::assertSame([], self::requests());
		self::assertSame("0", self::one("SELECT COUNT(*) FROM help_attempt"));
	}

	/** @return iterable<string, array{string}> */
	public static function caps() : iterable{
		yield "the day's" => ["day_micro_dollars"];
		yield "the month's" => ["month_micro_dollars"];
	}

	/** Without caps help claims nothing and says so, and feedback goes on. */
	#[DataProvider("noCaps")]
	public function testWithoutUsableCapsHelpIsOffAndFeedbackGoesOn(string $pattern, string $with) : void{
		$this->phar = self::pharWith(static fn(string $yml) : string => (string) preg_replace($pattern, $with, $yml));
		self::says([]);
		$this->start();
		$asked = self::ask("zebra quantum wood");
		self::submit("the gate is stuck", 2);
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertSame("queued", self::one("SELECT state FROM help_turn WHERE public_id = '$asked'"));
		self::assertCount(1, self::requests());
		self::assertStringContainsString("the help caps are missing", self::log());
	}

	/** @return iterable<string, array{string, string}> */
	public static function noCaps() : iterable{
		yield "none" => ['/^caps:\n(  .*\n)+/m', ""];
		yield "a cap of 0" => ["/^  month_micro_dollars: \\d+\$/m", "  month_micro_dollars: 0"];
		yield "a cap that is no number" => ["/^  day_micro_dollars: \\d+\$/m", "  day_micro_dollars: lots"];
	}

	/** Spec 041 section 10: two in flight, and the rest wait their turn in the queue. */
	public function testNoMoreThanTwoCallsAreInFlight() : void{
		self::hold();
		self::picked();
		$this->start();
		$turns = [];
		foreach([1, 2, 3, 4] as $n){
			$turns[] = self::ask("zebra quantum wood", $n);
		}
		self::await("two requests", fn() => count(self::requests()) === 2);
		sleep(2);
		self::assertCount(2, self::requests());
		self::assertSame("2 2", self::one("SELECT CONCAT_WS(' ', SUM(state = 'working'), SUM(state = 'queued')) FROM help_turn"));
		self::release();
		self::await("every question answered", fn() => self::one("SELECT COUNT(*) FROM help_turn WHERE state = 'answered'") === "4");
		self::assertCount(4, self::requests());
	}

	/** Spec 040 section 7's five of ten, on help's own count: feedback goes on, and the question waits for the matcher. */
	public function testFiveFailedCallsOpenOnlyHelpsBreaker() : void{
		self::api(529, ["type" => "error", "error" => ["type" => "overloaded_error", "message" => ""]]);
		$this->start();
		foreach([1, 2, 3, 4, 5] as $n){
			self::assertSame("local|-|-|-|error|none|0|0|-|1", self::resolved(self::ask("zebra quantum wood", $n)));
		}
		self::assertCount(5, self::requests());
		$sixth = self::ask("zebra quantum wood", 6);
		sleep(2);
		self::assertSame("queued", self::one("SELECT state FROM help_turn WHERE public_id = '$sixth'"));
		self::assertCount(5, self::requests());

		self::says([]);
		self::submit("the gate is stuck", 7);
		self::assertSame("ai|none|0|raw the gate is stuck", self::record());
		self::assertCount(6, self::requests());
		self::assertSame("1 1", self::one("SELECT CONCAT_WS(' ', ai_ready, breaker_reason IS NULL) FROM feedback_control"));
		self::assertSame("queued", self::one("SELECT state FROM help_turn WHERE public_id = '$sixth'"));
	}

	private static function api(int $status, mixed $body) : void{
		file_put_contents(self::$folder . "/reply", json_encode(["status" => $status, "cut" => 0, "body" => $body, "headers" => ["request-id: req_fake 1"]]));
	}

	/** Keeps the API's answers back until release(). */
	private static function hold() : void{
		touch(self::$folder . "/hold");
	}

	private static function release() : void{
		unlink(self::$folder . "/hold");
	}

	private static function model() : HelpModel{
		return new HelpModel("phar://" . getenv("GAME_PHAR") . "/resources/help", 1000);
	}

	/** A copy of the plugin's phar whose help/worker.yml is what $edit makes of it. */
	private static function pharWith(\Closure $edit) : string{
		$dir = sys_get_temp_dir() . "/" . uniqid("plugin");
		$source = "phar://" . getenv("GAME_PHAR") . "/resources";
		foreach(new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($source, \FilesystemIterator::SKIP_DOTS)) as $file){
			$target = $dir . "/resources" . substr($file->getPathname(), strlen($source));
			@mkdir(dirname($target), 0777, true);
			copy($file->getPathname(), $target);
		}
		file_put_contents("$dir/resources/help/worker.yml", $edit((string) file_get_contents("$dir/resources/help/worker.yml")));
		exec(escapeshellarg(PHP_BINARY) . " -d phar.readonly=0 " . escapeshellarg(__DIR__ . "/phar.php") . " " . escapeshellarg($dir) . " " . escapeshellarg("$dir.phar"), $output, $status);
		self::assertSame(0, $status);
		return "$dir.phar";
	}

	/** Submits a question as the plugin does, under the account of number $n, and returns its public id. */
	private static function ask(string $text, int $n = 1, ?string $sha = null) : string{
		$public = sprintf("00000000-0000-4000-9000-%012d", ++self::$asked);
		self::$plugin->execute_query("CALL help_submit(?, ?, ?, ?, ?, 'C', 3, 'pit', 'en_US', 'v1.2', NULL, NULL, 'dying,selling', 1, 'money', 1, 100, 0, 1000, 100, 30, 600,
			99000000000, 99000000000, @o)", [$public, 7770000 + $n, $sha ?? self::$sha, "raw $text", $text]);
		self::assertSame("ai", self::$plugin->query("SELECT @o")->fetch_row()[0]);
		return $public;
	}

	/** The turn's state once the worker is done with it: its state, status, ids, failure, safety, personal details, injection, language, and whether an attempt was made. */
	private static function resolved(string $public) : string{
		self::await("a settled question", fn() => self::one("SELECT state IN ('answered', 'local') FROM help_turn WHERE public_id = '$public'") === "1");
		return (string) self::one("SELECT CONCAT_WS('|', t.state, IFNULL(t.status, '-'), IFNULL(t.entry_1, '-'), IFNULL(t.entry_2, '-'), IFNULL(t.failure, '-'), t.safety, t.personal_details,
			t.injection, IFNULL(t.language, '-'), EXISTS (SELECT 1 FROM help_attempt a WHERE a.turn_id = t.id)) FROM help_turn t WHERE t.public_id = '$public'");
	}

	/**
	 * @param array<string, mixed> $fields
	 * @return array<string, mixed> a reply of the schema, an answer of the book's first id unless $fields say otherwise
	 */
	private static function reading(array $fields) : array{
		return ["entries" => self::named($fields["entries"] ?? [0])] + $fields + ["status" => "answer", "language" => "en", "personal_details" => false, "safety" => "none", "injection" => false];
	}

	/** @param array<string, mixed> $fields */
	private static function picked(array $fields = []) : void{
		self::says((string) json_encode(self::reading($fields)), self::USAGE);
	}

	/**
	 * @param list<int|string> $entries
	 * @return list<string>
	 */
	private static function named(array $entries) : array{
		return array_map(static fn(int|string $entry) : string => is_int($entry) ? self::$ids[$entry] : $entry, $entries);
	}

	/** No help row after the worker is done with it, no attempt and no log line holds $canary, except the scrubbed words a `none` keeps. */
	private static function assertNowhereInHelp(string $canary) : void{
		$rows = json_encode(self::$root->query("SELECT id, public_id, state, text_raw, failure FROM help_turn WHERE status IS NULL OR status <> 'none'")->fetch_all())
			. json_encode(self::$root->query("SELECT * FROM help_attempt")->fetch_all()) . json_encode(self::$root->query("SELECT * FROM help_budget")->fetch_all());
		self::assertStringNotContainsString($canary, $rows . self::log());
	}
}
