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
	protected const GOOD = ["verdict" => "accept", "kind" => "bug", "ask" => "NONE", "summary" => "Player says it.", "severity" => "low", "area" => "mines",
		"language" => "en", "personal_details" => false, "safety" => "none", "injection" => false];
	protected const USAGE = ["input_tokens" => 620, "cache_creation_input_tokens" => 2500, "cache_read_input_tokens" => 0, "output_tokens" => 350];

	protected static string $folder;
	/** @var resource */
	private static $api;
	protected static mysqli $root;
	protected static mysqli $plugin;

	/** @var ?resource */
	private $worker = null;

	public static function setUpBeforeClass() : void{
		self::$folder = sys_get_temp_dir() . "/" . uniqid("fake");
		mkdir(self::$folder);
		self::$api = proc_open([PHP_BINARY, __DIR__ . "/api.php", self::API, self::$folder], [], $pipes);
		self::$root = new mysqli("127.0.0.1", "root", "root", (string) getenv("MYSQL_DATABASE"));
		self::$root->multi_query("INSERT IGNORE INTO accounts (id, uuid, username, created_at) WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 9)
			SELECT 7770000 + i, UUID(), CONCAT('Gamertag', i), '2026-01-01' FROM n; SET SESSION transaction_isolation = 'READ-COMMITTED'");
		self::$root->next_result();
		self::$plugin = new mysqli("127.0.0.1", "feedback", "feedback", (string) getenv("MYSQL_DATABASE"));
	}

	public static function tearDownAfterClass() : void{
		proc_terminate(self::$api);
	}

	protected function setUp() : void{
		foreach(["conversation", "attempt", "account", "limit", "budget"] as $table){
			self::$root->query("DELETE FROM feedback_$table");
		}
		self::$root->query("UPDATE feedback_control SET heartbeat_at = NULL, ai_ready = 0, breaker_reason = NULL, breaker_until = NULL");
		foreach(["requests", "log", "key/anthropic_api_key"] as $file){
			@unlink(self::$folder . "/$file");
		}
		@mkdir(self::$folder . "/key", 0700);
		touch(self::$folder . "/requests");
	}

	protected function tearDown() : void{
		self::$root->rollback();
		$this->end(SIGKILL);
	}

	/** Starts worker.php and waits until it says whether it is ready. */
	protected function start(string $key = KeyFile::TEST_KEY, int $ready = 1) : void{
		file_put_contents(self::$folder . "/key/anthropic_api_key", $key);
		$this->worker = proc_open([PHP_BINARY, __DIR__ . "/../worker.php", (string) getenv("GAME_PHAR"), self::$folder . "/key"],
			[1 => ["file", self::$folder . "/log", "a"], 2 => ["file", self::$folder . "/log", "a"]], $pipes, null, getenv() + ["ANTHROPIC_BASE_URL" => "http://" . self::API]);
		self::await("stand-in API", fn() => @fsockopen("tcp://" . self::API) !== false);
		self::await("heartbeat", fn() => self::one("SELECT heartbeat_at IS NOT NULL AND ai_ready = $ready FROM feedback_control") === "1");
	}

	protected function end(int $signal) : void{
		if($this->worker !== null){
			proc_terminate($this->worker, $signal);
			for($i = 0; proc_get_status($this->worker)["running"] && $i < 200; $i++){
				usleep(50_000);
			}
			$this->worker = null;
		}
	}

	protected static function await(string $what, \Closure $true, float $seconds = 20) : void{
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

	protected static function log() : string{
		return (string) file_get_contents(self::$folder . "/log");
	}

	/** @return list<array<string, mixed>> */
	protected static function requests() : array{
		return array_map(static fn(string $line) : array => json_decode($line, true), file(self::$folder . "/requests", FILE_IGNORE_NEW_LINES));
	}

	/** @param array<string, mixed>|string $reply what the model says */
	protected static function says(array|string $reply, ?array $usage = self::USAGE, string $stop = "end_turn", int $seconds = 0) : void{
		self::api(200, ["id" => "msg_1", "type" => "message", "role" => "assistant", "model" => Model::NAME, "stop_reason" => $stop, "stop_sequence" => null,
			"content" => [["type" => "text", "text" => is_array($reply) ? json_encode($reply + self::GOOD) : $reply]]] + ($usage === null ? [] : ["usage" => $usage]), $seconds);
	}

	protected static function api(int $status, mixed $body, int $seconds = 0) : void{
		file_put_contents(self::$folder . "/reply.new", json_encode(["seconds" => $seconds, "status" => $status, "headers" => ["request-id: req_fake 1\u{e9}", "Location: http://" . self::API . "/elsewhere"], "body" => $body]));
		rename(self::$folder . "/reply.new", self::$folder . "/reply");
	}

	/** Submits a text as the plugin does. Conversation N is account N's. */
	protected static function submit(string $text, int $n = 1, int $seq = 1) : void{
		self::$plugin->execute_query("CALL feedback_submit(?, ?, 'i1', ?, ?, ?, '{\"rank\": \"C\", \"layer\": 3, \"xuid\": \"2535400000000001\", \"account_id\": 7770001}', '[7770002]',
			'none', 0, 'MORE', 1, 20, 30, 0, 300, 12, 30, 600, @o)", [self::id($n), 7770000 + $n, $seq, "raw $text", $text]);
		self::assertSame("queued", self::$plugin->query("SELECT @o")->fetch_row()[0]);
	}

	protected static function id(int $n) : string{
		return sprintf("00000000-0000-4000-8000-%012d", $n);
	}

	/** Another instance's sweep, $seconds from now. */
	protected static function sweep(int $seconds) : void{
		self::$plugin->query("SET timestamp = " . (time() + $seconds));
		self::$plugin->query("CALL feedback_sweep(20, 600)");
		self::$plugin->query("SET timestamp = DEFAULT");
	}

	protected static function settled(int $count = 1) : void{
		self::await("$count settled", fn() => self::one("SELECT COUNT(*) FROM feedback_attempt WHERE settled_at IS NOT NULL") === (string) $count);
	}

	/** The one record: its source, flag, whether a person must read it, and its text. */
	protected static function record() : string{
		self::await("record", fn() => self::one("SELECT COUNT(*) FROM feedback_record") === "1");
		return (string) self::one("SELECT CONCAT_WS('|', source, safety, needs_human, text) FROM feedback_record");
	}

	protected static function assertFullyCharged() : void{
		self::assertSame("1 1 1", self::one("SELECT CONCAT_WS(' ', charged = a.reserved, (SELECT COUNT(*) FROM feedback_budget WHERE spent = a.reserved AND reserved = 0) = 2, calls)
			FROM feedback_attempt a JOIN feedback_budget b ON b.kind = 'day'"));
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
