<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use mysqli;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Model;

/**
 * worker.php itself, on riftal-game's migrations and grants in a real MySQL and
 * a stand-in API, all on one loopback with no way out. Root stands in for time,
 * for other instances and for what the database does to a worker.
 */
abstract class WorkerCase extends TestCase{

	protected const API = "127.0.0.1:8901";
	protected const HOOK = "127.0.0.1:8902";
	/** Divides the alert's 2 minutes, 30 seconds and 5 minutes, which the canary webhook allows. */
	protected const SCALE = 30;
	protected const GOOD = ["verdict" => "accept", "kind" => "bug", "ask" => "NONE", "summary" => "Player says it.", "severity" => "low", "area" => "mines",
		"language" => "en", "personal_details" => false, "safety" => "none", "injection" => false];
	protected const USAGE = ["input_tokens" => 620, "cache_creation_input_tokens" => 2500, "cache_read_input_tokens" => 0, "output_tokens" => 350];

	protected static string $folder;
	/** @var resource */
	private static $api;
	/** @var resource */
	private static $hook;
	protected static mysqli $root;
	protected static mysqli $plugin;

	/** @var ?resource */
	protected $worker = null;

	/** What FEEDBACK_ALERT_SCALE is for the next start(). The digest's day is 86400 seconds over it. */
	protected int $scale = self::SCALE;

	public static function setUpBeforeClass() : void{
		self::$folder = sys_get_temp_dir() . "/" . uniqid("fake");
		mkdir(self::$folder);
		mkdir(self::$folder . "/discord");
		self::$api = proc_open([PHP_BINARY, __DIR__ . "/api.php", self::API, self::$folder], [], $pipes);
		self::$hook = proc_open([PHP_BINARY, __DIR__ . "/api.php", self::HOOK, self::$folder . "/discord"], [], $pipes);
		self::$root = new mysqli("127.0.0.1", "root", "root", (string) getenv("MYSQL_DATABASE"));
		self::$root->multi_query("INSERT IGNORE INTO accounts (id, uuid, username, created_at) WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 9)
			SELECT 7770000 + i, UUID(), CONCAT('Gamertag', i), '2026-01-01' FROM n; SET SESSION transaction_isolation = 'READ-COMMITTED'");
		self::$root->next_result();
		self::$plugin = new mysqli("127.0.0.1", "feedback", "feedback", (string) getenv("MYSQL_DATABASE"));
	}

	public static function tearDownAfterClass() : void{
		Processes::end(self::$api);
		Processes::end(self::$hook);
	}

	protected function setUp() : void{
		foreach(["conversation", "attempt", "account", "limit", "budget", "message"] as $table){
			self::$root->query("DELETE FROM feedback_$table");
		}
		foreach(["turn", "attempt", "limit", "budget"] as $table){
			self::$root->query("DELETE FROM help_$table");
		}
		self::$root->query("UPDATE feedback_control SET heartbeat_at = NULL, ai_ready = 0, breaker_reason = NULL, breaker_until = NULL");
		foreach(["requests", "hold", "log", "key/anthropic_api_key", "key/alert_webhook", "discord/requests", "discord/hold"] as $file){
			@unlink(self::$folder . "/$file");
		}
		@mkdir(self::$folder . "/key", 0700);
		touch(self::$folder . "/requests");
		touch(self::$folder . "/discord/requests");
		self::discord(200, ["id" => "auto"]);
		self::$root->query("UPDATE feedback_control SET alert_ok_at = NULL, alert_unsent_since = NULL");
	}

	protected function tearDown() : void{
		self::$root->rollback();
		$this->end(SIGKILL);
	}

	/**
	 * Starts worker.php and waits until it says whether it is ready.
	 *
	 * @param ?string $webhook what the webhook file holds, no file when null
	 */
	protected function start(string $key = KeyFile::TEST_KEY, int $ready = 1, ?string $webhook = null) : void{
		file_put_contents(self::$folder . "/key/anthropic_api_key", $key);
		$webhook === null || file_put_contents(self::$folder . "/key/alert_webhook", $webhook);
		$this->worker = proc_open([PHP_BINARY, __DIR__ . "/../worker.php", (string) getenv("GAME_PHAR"), self::$folder . "/key"],
			[1 => ["file", self::$folder . "/log", "a"], 2 => ["file", self::$folder . "/log", "a"]], $pipes, null, getenv() + ["ANTHROPIC_BASE_URL" => "http://" . self::API,
				"DISCORD_BASE_URL" => "http://" . self::HOOK, "FEEDBACK_ALERT_SCALE" => (string) $this->scale]);
		self::await("stand-in API", fn() => @fsockopen("tcp://" . self::API) !== false);
		self::await("stand-in Discord", fn() => @fsockopen("tcp://" . self::HOOK) !== false);
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at IS NOT NULL AND ai_ready = $ready FROM feedback_control") === "1");
	}

	protected function end(int $signal) : void{
		if($this->worker !== null){
			Processes::end($this->worker, $signal);
			$this->worker = null;
		}
	}

	/** A minute, because the runner is shared with other jobs. Only a failing test waits it out. */
	protected static function await(string $what, \Closure $true, float $seconds = 60) : void{
		for($end = microtime(true) + $seconds; !$true(); usleep(50_000)){
			if(microtime(true) > $end){
				self::fail("no $what in $seconds s; the worker's log: " . @file_get_contents(self::$folder . "/log"));
			}
		}
	}

	protected static function one(string $sql) : ?string{
		$value = self::$root->query($sql)->fetch_row()[0] ?? null;
		return $value === null ? null : (string) $value;
	}

	/** @return list<array<string, mixed>> */
	protected static function requests() : array{
		return array_map(static fn(string $line) : array => json_decode($line, true), file(self::$folder . "/requests", FILE_IGNORE_NEW_LINES));
	}

	/** @param array<string, mixed>|string $reply what the model says */
	protected static function says(array|string $reply, ?array $usage = self::USAGE, string $stop = "end_turn") : void{
		file_put_contents(self::$folder . "/reply", json_encode(["status" => 200, "headers" => ["request-id: req_fake 1\u{e9}"], "body" => ["id" => "msg_1", "type" => "message", "role" => "assistant", "model" => Model::NAME, "stop_reason" => $stop, "stop_sequence" => null,
			"content" => [["type" => "text", "text" => is_array($reply) ? json_encode($reply + self::GOOD) : $reply]]] + ($usage === null ? [] : ["usage" => $usage])]));
	}

	/** Any answer of the API. $cut is the share of 100 of it that is never sent. */
	protected static function api(int $status, mixed $body, int $cut = 0) : void{
		file_put_contents(self::$folder . "/reply", json_encode(["status" => $status, "cut" => $cut, "body" => $body,
			"headers" => ["request-id: req_fake 1\u{e9}", "Location: http://" . self::API . "/elsewhere"]]));
	}

	/** Keeps the API's answers back until release(), so that a test sets the order and no clock does. */
	protected static function hold() : void{
		touch(self::$folder . "/hold");
	}

	protected static function release() : void{
		unlink(self::$folder . "/hold");
	}

	/** Discord's next answer. $cut is the share of 100 of it that is never sent. */
	protected static function discord(int $status, mixed $body, int $cut = 0, string ...$headers) : void{
		file_put_contents(self::$folder . "/discord/reply", json_encode(["status" => $status, "cut" => $cut, "body" => $body, "headers" => $headers]));
	}

	/** @return list<array<string, mixed>> what Discord was sent, oldest first */
	protected static function sent() : array{
		return array_map(static fn(string $line) : array => json_decode($line, true), file(self::$folder . "/discord/requests", FILE_IGNORE_NEW_LINES));
	}

	/** Sends a safety text as the plugin does, under the conversation of account $n. */
	protected static function distress(string $text, int $n = 1, int $seq = 1) : void{
		self::$plugin->execute_query("CALL feedback_submit(?, ?, 'i1', ?, ?, ?, '{}', '[]', 'distress', 0, 'MORE', 0, 0, 0, 0, 0, 0, 0, 0, @o)",
			[self::id($n), 7770000 + $n, $seq, $text, $text]);
	}

	/** Submits a text as the plugin does. Conversation N is account N's. */
	protected static function submit(string $text, int $n = 1, int $seq = 1, string $context = '{"rank": "C", "layer": 3, "xuid": "2535400000000001", "account_id": 7770001}') : void{
		self::$plugin->execute_query("CALL feedback_submit(?, ?, 'i1', ?, ?, ?, ?, '[7770002]',
			'none', 0, 'MORE', 1, 20, 30, 0, 300, 12, 30, 600, @o)", [self::id($n), 7770000 + $n, $seq, "raw $text", $text, $context]);
		self::assertSame("queued", self::$plugin->query("SELECT @o")->fetch_row()[0]);
	}

	/** A saved conversation with a record and no turn, as a root login can leave it. */
	protected static function fixture(int $n, string $source, ?string $area, string $severity, ?string $summary, string $text) : void{
		self::$root->execute_query("INSERT INTO feedback_conversation (public_id, account_id, instance_id, mode, state, first_question) VALUES (?, ?, 'i1', 'ai', 'saved', 'MORE')",
			[self::id($n), 7770000 + $n]);
		self::$root->execute_query("INSERT INTO feedback_record (conversation_id, account_id, source, kind, area, severity, summary, text, language) VALUES (?, ?, ?, 'bug', ?, ?, ?, ?, 'en')",
			[self::id($n), 7770000 + $n, $source, $area, $severity, $summary, $text]);
	}

	/** @return list<array<string, mixed>> what Discord was sent by POST with $needle in its body, oldest first */
	protected static function postsOf(string $needle) : array{
		return array_values(array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "POST" && str_contains($request["body"], $needle)));
	}

	/**
	 * @param array<string, mixed> $request one line of what Discord was sent
	 * @return array<string, mixed> its message, from payload_json when the request is multipart
	 */
	protected static function message(array $request) : array{
		$json = $request["body"];
		foreach($request["parts"] ?? [] as $part){
			if($part["name"] === "payload_json"){
				$json = $part["body"];
			}
		}
		return json_decode($json, true, flags: JSON_THROW_ON_ERROR);
	}

	/** @return list<array<string, mixed>> the full items, ordinary and safety, as Discord got them and oldest first, each with its path and its files */
	protected static function items() : array{
		return array_values(array_map(static fn(array $request) : array => self::message($request) + ["path" => $request["path"], "type" => $request["type"],
			"files" => array_values(array_filter($request["parts"] ?? [], static fn(array $part) : bool => $part["filename"] !== null))],
			array_filter(self::postsOf('"content":"'), static fn(array $request) : bool => preg_match('/"content":"(Feedback from|\*\*SAFETY, read now)/', $request["body"]) === 1)));
	}

	protected static function id(int $n) : string{
		return sprintf("00000000-0000-4000-8000-%012d", $n);
	}

	/** The one record: its source, flag, whether a person must read it, and its text. */
	protected static function record() : string{
		self::await("record", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "1");
		return (string) self::one("SELECT CONCAT_WS('|', source, safety, needs_human, text) FROM feedback_record");
	}

	protected static function log() : string{
		return (string) file_get_contents(self::$folder . "/log");
	}

	/** No row of a feedback table and no log line holds $canary. */
	protected static function assertNowhere(string $canary) : void{
		$rows = "";
		foreach(["conversation", "turn", "attempt", "record", "account", "limit", "budget", "control"] as $table){
			$rows .= json_encode(self::$root->query("SELECT * FROM feedback_$table")->fetch_all());
		}
		self::assertStringNotContainsString($canary, $rows . self::log());
	}
}
