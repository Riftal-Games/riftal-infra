<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use riftal\infra\feedback\HelpModel;
use riftal\infra\feedback\KeyFile;

/** d7.php, the one live call of ruling D7, run as an owner runs it against the stand-in API and the real book of the plugin's phar. */
final class D7CallTest extends WorkerCase{

	private const FAKE_ID = "req_fake1";

	/** @var list<string> the book's ids */
	private static array $ids;

	public static function setUpBeforeClass() : void{
		parent::setUpBeforeClass();
		self::$ids = array_map(strval(...), array_keys((array) yaml_parse((string) file_get_contents("phar://" . getenv("GAME_PHAR") . "/resources/help/book.yml"))["entries"]));
	}

	public function testAnAcceptedSchemaIsReportedAndSpentThroughTheBudget() : void{
		self::says((string) json_encode(["status" => "answer", "entries" => [self::$ids[1], self::$ids[0]], "language" => "en", "personal_details" => false, "safety" => "none", "injection" => false]), self::USAGE);
		[$status, $out, $err] = self::d7();
		self::assertSame(["model: claude-haiku-5-5", "schema: accepted", "http: 200", "status: answer", "entries: " . self::$ids[1] . ", " . self::$ids[0],
			"tokens: input 620, cache_write 2500, cache_read 0, output 350", "request: " . self::FAKE_ID], explode("\n", rtrim($out)));
		self::assertSame(0, $status);

		self::assertCount(1, self::requests());
		[$request] = self::requests();
		self::assertSame(["/v1/messages", "Bearer " . KeyFile::TEST_KEY], [$request["path"], $request["key"]]);
		$body = json_decode($request["body"], true);
		$help = new HelpModel("phar://" . getenv("GAME_PHAR") . "/resources/help", 1000);
		self::assertSame([["type" => "text", "text" => $help->system, "cache_control" => ["type" => "ephemeral"]]], $body["system"]);
		self::assertSame(self::$ids, $body["output_config"]["format"]["schema"]["properties"]["entries"]["items"]["enum"]);
		self::assertSame([["role" => "user", "content" => '{"context":{"rank":"A","layer":1,"world":"pit","language":"en_US","build":"d7-call","recent_events":["selling"],'
			. '"pvp_here":false,"next_rank":"money"},"question":"How do I sell the stone I mined?"}']], $body["messages"]);

		self::assertSame("0 0 0", self::one("SELECT CONCAT_WS(' ', (SELECT COUNT(*) FROM help_turn), (SELECT COUNT(*) FROM feedback_turn), (SELECT COUNT(*) FROM feedback_attempt))"));
		self::assertSame("620 2500 0 350 10990 " . self::FAKE_ID . " 1 1 10990 0 1 10990", self::one("SELECT CONCAT_WS(' ', input_tokens, cache_write_tokens, cache_read_tokens, output_tokens, charged, request_id,
			turn_id IS NULL, a.reserved > charged, (SELECT spent FROM help_budget WHERE kind = 'day'), (SELECT reserved FROM help_budget WHERE kind = 'day'),
			(SELECT calls FROM help_budget WHERE kind = 'month'), (SELECT spent FROM feedback_budget WHERE kind = 'month')) FROM help_attempt a"));
		self::assertNoKey($out . $err);
	}

	public function testARefusedSchemaIsNamedByItsTypeAndNeverByItsMessage() : void{
		self::api(400, ["type" => "error", "error" => ["type" => "invalid_request_error", "message" => "output_config.format.schema: the zebra quantum enum is too large"]]);
		[$status, $out, $err] = self::d7();
		self::assertSame(["model: claude-haiku-5-5", "schema: refused", "http: 400", "error: invalid_request_error", "tokens: none", "request: " . self::FAKE_ID], explode("\n", rtrim($out)));
		self::assertSame(1, $status);
		self::assertStringNotContainsString("zebra", $out . $err);
		self::assertCount(1, self::requests());
		self::assertSame("1 1 invalid_request_error " . self::FAKE_ID, self::one("SELECT CONCAT_WS(' ', charged = reserved, settled_at IS NOT NULL, error_class, request_id) FROM help_attempt"));
		self::assertSame("1", self::one("SELECT spent = (SELECT reserved FROM help_attempt) FROM help_budget WHERE kind = 'day'"));
		self::assertNoKey($out . $err);
	}

	public function testARefusalThatDoesNotNameTheSchemaIsNotReadAsOne() : void{
		self::api(400, ["type" => "error", "error" => ["type" => "invalid_request_error", "message" => "the account has no credit"]]);
		[$status, $out] = self::d7();
		self::assertStringStartsWith("model: claude-haiku-5-5\nschema: unknown, the call failed before the schema was judged\nhttp: 400\nerror: invalid_request_error\n", $out);
		self::assertSame(1, $status);
	}

	public function testAKeyErrorSaysNothingOfTheSchema() : void{
		self::api(401, ["type" => "error", "error" => ["type" => "authentication_error", "message" => "invalid x-api-key"]]);
		[$status, $out, $err] = self::d7();
		self::assertSame(["model: claude-haiku-5-5", "schema: unknown, the call failed before the schema was judged", "http: 401", "error: authentication_error", "tokens: none", "request: " . self::FAKE_ID], explode("\n", rtrim($out)));
		self::assertSame(1, $status);
		self::assertCount(1, self::requests());
		self::assertSame("authentication_error", self::one("SELECT error_class FROM help_attempt"));
		self::assertStringNotContainsString("x-api-key", $out . $err);
		self::assertNoKey($out . $err);
	}

	public function testASpentBudgetSendsNothing() : void{
		self::$root->query("INSERT INTO help_budget (kind, period_start, spent) VALUES ('day', UTC_DATE(), " . (new HelpModel("phar://" . getenv("GAME_PHAR") . "/resources/help", 1000))->number("caps", "day_micro_dollars") . ")");
		[$status, $out] = self::d7();
		self::assertSame("not sent: the budget answered over_cap\n", $out);
		self::assertSame(2, $status);
		self::assertSame([], self::requests());
		self::assertSame("0", self::one("SELECT COUNT(*) FROM help_attempt"));
	}

	public function testAKeyIsNeverSentToAnotherAddressThanTheApis() : void{
		[$status, $out, $err] = self::d7("sk-ant-not-a-test-value");
		self::assertSame("not sent: the key is not sent to another address than the API's\n", $out);
		self::assertSame(2, $status);
		self::assertSame([], self::requests());
		self::assertStringNotContainsString("sk-ant-not-a-test-value", $out . $err);
	}

	public function testNoKeyMeansNoCall() : void{
		[$status, $out] = self::d7("");
		self::assertSame("not sent: the secrets folder holds no usable key\n", $out);
		self::assertSame(2, $status);
		self::assertSame([], self::requests());
	}

	private static function api(int $status, mixed $body) : void{
		file_put_contents(self::$folder . "/reply", json_encode(["status" => $status, "cut" => 0, "body" => $body, "headers" => ["request-id: req_fake 1"]]));
	}

	/** @return array{int, string, string} the exit status, what d7.php printed and what it wrote to stderr */
	private static function d7(string $key = KeyFile::TEST_KEY) : array{
		file_put_contents(self::$folder . "/key/anthropic_api_key", $key);
		self::await("stand-in API", fn() => @fsockopen("tcp://" . self::API) !== false);
		$process = proc_open([PHP_BINARY, __DIR__ . "/../d7.php", (string) getenv("GAME_PHAR"), self::$folder . "/key"], [1 => ["pipe", "w"], 2 => ["pipe", "w"]], $pipes, null,
			getenv() + ["ANTHROPIC_BASE_URL" => "http://" . self::API]);
		$out = (string) stream_get_contents($pipes[1]);
		$err = (string) stream_get_contents($pipes[2]);
		return [proc_close($process), $out, $err];
	}

	private static function assertNoKey(string $text) : void{
		self::assertStringNotContainsString(KeyFile::TEST_KEY, $text);
		self::assertStringNotContainsString("sk-ant", $text);
	}
}
