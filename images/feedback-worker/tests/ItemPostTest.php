<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use riftal\infra\feedback\Item;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Webhook;

/** Every saved item in full in Discord (riftal-infra#1812), with a stand-in for Discord that never leaves the loopback. */
final class ItemPostTest extends WorkerCase{

	private const PATH = "/api/webhooks/1234567890/canary-test-token";
	private const WORDS = "xqzv canary distress words";
	private const CONTEXT = '{"rank": "C", "layer": 3, "world": "pit", "device": "phone", "input": "touch", "version": "1.26.60", "language": "en_US", "session": "10-30",
		"recent_events": [{"event": "selling", "seconds_ago": 12}]}';

	private static function alerted() : bool{
		return self::one("SELECT notified_at IS NOT NULL AND unsent_since IS NULL FROM feedback_record WHERE source = 'safety'") === "1";
	}

	private static function stamped() : bool{
		return self::one("SELECT COUNT(*) FROM feedback_record WHERE posted_revision = revision") === self::one("SELECT COUNT(*) FROM feedback_record");
	}

	/** @return list<array<string, mixed>> */
	private static function deletes() : array{
		return array_values(array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "DELETE"));
	}

	private static function pause(float $seconds) : void{
		$until = microtime(true) + $seconds;
		self::await("the time to pass", fn() => microtime(true) > $until, $seconds + 5);
	}

	/** A first text, a question, an answer and the AI's reading: one post holds all of it, and neither time nor a restart makes a second. */
	public function testAConversationIsPostedOnceInFull() : void{
		self::says(["verdict" => "ask", "ask" => "BUG_DOING"]);
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::submit("the shop is confusing", 1, 1, self::CONTEXT);
		self::await("the first answer", fn() => self::one("SELECT COUNT(*) FROM feedback_turn WHERE state = 'answered'") === "1");
		self::says(["verdict" => "accept", "kind" => "bug", "area" => "selling", "severity" => "high", "summary" => "Player says selling coal paid nothing."]);
		self::submit("i sold 64 coal and the money did not change", 1, 2, self::CONTEXT);
		self::await("the item", fn() => count(self::items()) === 1 && self::stamped(), 30);

		[$item] = self::items();
		self::assertSame(self::PATH . "?wait=true", $item["path"]);
		self::assertSame(["parse" => []], $item["allowed_mentions"]);
		self::assertSame(["application/json", []], [$item["type"], $item["files"]]);
		self::assertSame("Feedback from Gamertag1", $item["content"]);
		$lines = explode("\n", $item["embeds"][0]["description"]);
		self::assertMatchesRegularExpression('/\A<t:\d+:f>\z/', array_shift($lines));
		self::assertSame(['Rank C, layer 3, pit, phone, touch, version 1.26.60, en\_US, played 10\\-30 min', "Just before: selling (12 s ago)", "",
			"**They wrote**", "> raw the shop is confusing",
			"**Asked: What were you doing just before it happened?**", "> raw i sold 64 coal and the money did not change", "",
			"AI: bug, selling, high. Player says selling coal paid nothing. (unchecked)"], $lines);
		self::assertSame([], self::postsOf("a person now"));

		self::pause(10);
		self::assertCount(1, self::items());
		$this->end(SIGTERM);
		$this->start(KeyFile::TEST_KEY, 1, Webhook::TEST_ADDRESS);
		self::pause(5);
		self::assertCount(1, self::items());
		self::assertSame("1", self::one("SELECT COUNT(*) FROM feedback_message"));
		self::assertNowhere("canary-test-token");
	}

	/** With no API key a safety text still arrives twice, as the alert and in full, and the alert stamps the record as it always did. */
	public function testASafetyTextIsAlertedAndPostedInFull() : void{
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::distress(self::WORDS);
		self::await("the alert and the item", fn() => self::alerted() && count(self::items()) === 1 && self::stamped());
		self::assertSame(["content" => "SAFETY: 1 report needs a person now. The words are posted in this channel. If they are not, run the report.", "allowed_mentions" => ["parse" => []]],
			json_decode(self::postsOf("a person now")[0]["body"], true));
		[$item] = self::items();
		self::assertSame("**SAFETY, read now:** distress, from Gamertag1", $item["content"]);
		self::assertSame(15548997, $item["embeds"][0]["color"]);
		self::assertStringContainsString("**They wrote**\n> " . self::WORDS, $item["embeds"][0]["description"]);
	}

	/** Discord refuses the full safety item: its fixed line goes out, the alert is unharmed, and the next item is posted. */
	public function testARefusedItemGoesOutAsAFixedLineAndHoldsUpNothing() : void{
		file_put_contents(self::$folder . "/discord/reply", json_encode(["status" => 200, "cut" => 0, "headers" => [], "body" => ["id" => "auto"],
			"rules" => [["match" => "SAFETY, read now", "status" => 400, "body" => ["code" => 50035, "message" => "Invalid Form Body"]]]]));
		self::fixture(2, "ai", "mines", "high", "Mine three stuck.", "xqzv typed text two");
		self::distress(self::WORDS);
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("the three posts", fn() => self::alerted() && count(self::postsOf("could not be shown here")) === 1 && count(self::postsOf('"content":"Feedback from Gamertag2')) === 1 && self::stamped());
		self::assertCount(1, self::postsOf("SAFETY, read now"));
		$fixed = self::postsOf("could not be shown here")[0];
		self::assertSame(["content" => "Riftal: a SAFETY report could not be shown here. Run the report.", "allowed_mentions" => ["parse" => []]], json_decode($fixed["body"], true));
		self::assertStringNotContainsString("xqzv", $fixed["body"]);
		self::assertLessThan(self::postsOf('"content":"Feedback from Gamertag2')[0]["at"], $fixed["at"]);
		self::assertSame("2", self::one("SELECT COUNT(*) FROM feedback_message"));
		self::assertNowhere("canary-test-token");
	}

	/** Personal details found after the post: the old message goes at once, and the new one holds none of the words. */
	public function testAMessageIsDeletedWhenItsWordsAreCleared() : void{
		self::fixture(1, "ai", "mines", "high", "Mine three stuck.", "xqzv typed text one");
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("the post", fn() => count(self::items()) === 1 && self::stamped());
		$old = (string) self::one("SELECT message_id FROM feedback_message");
		self::$root->query("UPDATE feedback_record SET text = NULL");
		self::await("the new post", fn() => count(self::items()) === 2 && self::stamped());
		self::await("the delete", fn() => count(self::deletes()) === 1 && self::one("SELECT COUNT(*) FROM feedback_message WHERE message_id = '$old'") === "0");
		self::assertSame(self::PATH . "/messages/$old", self::deletes()[0]["path"]);
		self::assertStringContainsString("The words were deleted because they held personal details.", self::items()[1]["embeds"][0]["description"]);
		self::assertStringNotContainsString("xqzv", self::items()[1]["embeds"][0]["description"]);
		self::assertSame("1", self::one("SELECT COUNT(*) FROM feedback_message"));
		self::assertNowhere("canary-test-token");
	}

	/** A record the purge removed: its message is deleted by the id the row holds, and then the row is gone. */
	public function testAPurgedRecordsMessageIsDeleted() : void{
		self::fixture(1, "ai", "mines", "high", "Mine three stuck.", "xqzv typed text one");
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("the post", fn() => count(self::items()) === 1 && self::stamped());
		$id = (string) self::one("SELECT message_id FROM feedback_message");
		self::discord(204, "");
		self::$root->query("UPDATE feedback_conversation SET created_at = UTC_TIMESTAMP(3) - INTERVAL 60 DAY");
		self::$root->query("CALL feedback_purge(55)");
		self::assertSame("0", self::one("SELECT COUNT(*) FROM feedback_record"));
		self::await("the delete and the row", fn() => count(self::deletes()) >= 1 && self::one("SELECT COUNT(*) FROM feedback_message") === "0");
		self::assertSame(self::PATH . "/messages/$id", self::deletes()[0]["path"]);
		self::assertCount(1, self::items());
	}

	/** @return list<string> three answers of 10,000 characters */
	private static function longAnswers() : array{
		return ["first " . str_repeat("a1", 4998) . " end1", "second " . str_repeat("b2", 4997) . " end2", "third " . str_repeat("c3", 4998) . " end3"];
	}

	/** A text too long for one message is one request: the start in the message, the whole text in feedback.txt, one stored id, and the purge deletes the message and with it the file. */
	public function testALongItemIsOneRequestWithItsFileAndThePurgeDeletesBoth() : void{
		$answers = self::longAnswers();
		self::fixture(1, "ai", "mines", "high", "Mine three stuck.", implode("\n", $answers));
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("the post", fn() => count(self::items()) === 1 && self::stamped());
		self::assertCount(1, array_filter(self::sent(), static fn(array $request) : bool => $request["method"] === "POST"));
		[$item] = self::items();
		self::assertSame(self::PATH . "?wait=true", $item["path"]);
		self::assertMatchesRegularExpression('~\Amultipart/form-data; boundary=[\w.-]+\z~', $item["type"]);
		self::assertSame(["parse" => []], $item["allowed_mentions"]);
		self::assertLessThanOrEqual(4096, Item::units($item["embeds"][0]["description"]));
		self::assertStringContainsString("\n\nThe full text is in the attached file.\nAI: bug, mines, high. Mine three stuck. (unchecked)", $item["embeds"][0]["description"]);
		self::assertCount(1, $item["files"]);
		[$file] = $item["files"];
		self::assertSame(["files[0]", "feedback.txt", "text/plain; charset=utf-8"], [$file["name"], $file["filename"], $file["type"]]);
		foreach($answers as $answer){
			self::assertStringContainsString("\n$answer\n", $file["body"]);
		}
		self::assertSame("1", self::one("SELECT COUNT(*) FROM feedback_message"));

		$id = (string) self::one("SELECT message_id FROM feedback_message");
		self::discord(204, "");
		self::$root->query("UPDATE feedback_conversation SET created_at = UTC_TIMESTAMP(3) - INTERVAL 60 DAY");
		self::$root->query("CALL feedback_purge(55)");
		self::await("the delete and the row", fn() => count(self::deletes()) >= 1 && self::one("SELECT COUNT(*) FROM feedback_message") === "0");
		self::assertSame(self::PATH . "/messages/$id", self::deletes()[0]["path"]);
		self::assertNowhere("canary-test-token");
	}

	/** Discord refuses the upload: the fixed line goes out with no file and no word, and the next item is not held up. */
	public function testARefusedUploadGoesOutAsAFixedLine() : void{
		file_put_contents(self::$folder . "/discord/reply", json_encode(["status" => 200, "cut" => 0, "headers" => [], "body" => ["id" => "auto"],
			"rules" => [["match" => "feedback.txt", "status" => 400, "body" => ["code" => 50035, "message" => "Invalid Form Body"]]]]));
		self::fixture(1, "ai", "mines", "high", "Mine three stuck.", implode("\n", self::longAnswers()));
		self::fixture(2, "ai", "mines", "high", "Mine four stuck.", "xqzv typed text two");
		$this->start("", 0, Webhook::TEST_ADDRESS);
		self::await("both posts", fn() => count(self::postsOf("could not be shown here")) === 1 && count(self::postsOf('"content":"Feedback from Gamertag2')) === 1 && self::stamped());
		self::assertCount(1, self::postsOf("feedback.txt"));
		$fixed = self::postsOf("could not be shown here")[0];
		self::assertSame("application/json", $fixed["type"]);
		self::assertNull($fixed["parts"]);
		self::assertStringNotContainsString("a1a1", $fixed["body"]);
		self::assertSame("2", self::one("SELECT COUNT(*) FROM feedback_message"));
	}
}
