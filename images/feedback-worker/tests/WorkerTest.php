<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Model;

/** A text from its queue to its record, and a conversation to its end. */
final class WorkerTest extends WorkerCase{

	public function testACallIsSentOnceReservedSettledAndAnswered() : void{
		self::says(["summary" => "See https://evil.example " . str_repeat("a", 5000)]);
		$this->start();
		self::submit("mine 3 never reset");
		self::assertSame("ai|none|0|raw mine 3 never reset", self::record());
		self::assertSame("See [link] " . str_repeat("a", 189), self::one("SELECT summary FROM feedback_record"));
		self::assertSame("620 2500 0 350 10990 req_fake1 1 10990 0", self::one("SELECT CONCAT_WS(' ', input_tokens, cache_write_tokens, cache_read_tokens, output_tokens, charged, request_id,
			a.reserved > charged, spent, b.reserved) FROM feedback_attempt a JOIN feedback_budget b ON b.kind = 'month'"));

		self::assertCount(1, self::requests());
		[$request] = self::requests();
		self::assertSame(["/v1/messages", "Bearer " . KeyFile::TEST_KEY], [$request["path"], $request["key"]]);
		$model = new Model("phar://" . getenv("GAME_PHAR") . "/resources");
		self::assertEquals([
			"model" => "claude-sonnet-5-5",
			"max_tokens" => 2048,
			"system" => [["type" => "text", "text" => $model->system, "cache_control" => ["type" => "ephemeral"]]],
			"messages" => [["role" => "user", "content" => '{"context":{"rank":"C","layer":3},"turns":[{"asked":null,"player_text":"mine 3 never reset"}]}']],
			"output_config" => ["effort" => "low", "format" => ["type" => "json_schema", "schema" => $model->schema]],
		], json_decode($request["body"], true));
		foreach(["777000", "Gamertag", "2535400000000001", "0000-4000-8000", (string) self::one("SELECT uuid FROM accounts WHERE id = 7770001"), "127.0.0.1"] as $identity){
			self::assertStringNotContainsString($identity, $request["body"]);
		}
	}

	/** Two questions at most, three calls, and each call holds every turn so far. A code of another kind never reaches a form. */
	public function testAConversationOfThreeCalls() : void{
		self::says(["verdict" => "ask", "ask" => "IDEA_WHAT"]);
		$this->start();
		foreach(["first", "second", "third"] as $i => $text){
			self::submit($text, 1, $i + 1);
			self::settled($i + 1);
			self::await("answer", fn() => self::one("SELECT COUNT(*) FROM feedback_turn WHERE state = 'answered'") === (string) ($i + 1));
			if($i === 0){
				self::assertSame("MORE server", self::one("SELECT CONCAT_WS(' ', next_question, picked_by) FROM feedback_turn"));
				self::says(["verdict" => "ask", "ask" => "BUG_DOING"]);
			}
		}
		self::assertSame("MORE BUG_DOING -", self::one("SELECT GROUP_CONCAT(IFNULL(next_question, '-') ORDER BY seq SEPARATOR ' ') FROM feedback_turn"));
		self::assertSame('[{"asked":null,"player_text":"first"},{"asked":"MORE","player_text":"second"},{"asked":"BUG_DOING","player_text":"third"}]',
			json_encode(json_decode(json_decode(self::requests()[2]["body"], true)["messages"][0]["content"], true)["turns"]));
		self::assertSame("ai|none|0|raw first\nraw second\nraw third", self::record());
		self::assertSame("3", self::one("SELECT COUNT(DISTINCT turn_id) FROM feedback_attempt"));
	}
}
