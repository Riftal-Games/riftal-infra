<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\Item;

/** The Discord message of one item, without a database or Discord. */
final class ItemTest extends TestCase{

	private const QUESTIONS = ["MORE" => "Can you say a bit more? One example helps.", "ABOUT" => "Is this about {event}? Tell us what happened."];

	/**
	 * @param array<string, mixed> $change
	 * @return array{content: string, embeds: list<array{description: string, color: int}>, allowed_mentions: array{parse: list<string>}}
	 */
	private static function message(array $change) : array{
		$body = Item::body($change + ["id" => "1", "revision" => 1, "name" => "Gamertag1", "at" => 1_797_339_840, "context" => ["rank" => "C", "layer" => 3],
			"source" => "plain", "kind" => null, "area" => null, "severity" => null, "summary" => null, "needs_human" => 0, "safety" => "none", "safety_source" => null,
			"text" => "words", "turns" => []], self::QUESTIONS);
		return json_decode($body, true, flags: JSON_THROW_ON_ERROR);
	}

	/** @return list<string> */
	private static function lines(array $message) : array{
		return explode("\n", $message["embeds"][0]["description"]);
	}

	/**
	 * What Discord would read as a mention, a link, an invite, an emoji code, a timestamp or a heading is turned off, and a line break makes a new quoted line.
	 *
	 * @param list<string> $quoted
	 */
	#[DataProvider("hostile")]
	public function testWhatAPersonTypesIsInertAndWhole(string $text, array $quoted) : void{
		$message = self::message(["text" => $text, "turns" => [["seq" => 1, "asked" => null, "text" => $text]]]);
		self::assertSame(["parse" => []], $message["allowed_mentions"]);
		$lines = self::lines($message);
		self::assertSame($quoted, array_slice($lines, array_search("**They wrote**", $lines, true) + 1, count($quoted)));
	}

	/** @return iterable<string, array{string, list<string>}> */
	public static function hostile() : iterable{
		yield "a mention" => ["hi @everyone <@123456> <#1>", ['> hi \@everyone \<\@123456\> \<\#1\>']];
		yield "a markdown link" => ["[click](https://evil.example/x)", ['> \[click\]\(https\:\/\/evil.example\/x\)']];
		yield "a bare invite" => ["join discord.gg/abc123 now", ['> join discord.gg\/abc123 now']];
		yield "a forged timestamp" => ["<t:1:R> is it", ['> \<t\:1\:R\> is it']];
		yield "a line break and a heading" => ["one\r\n# two\n- three\u{2028}four\x1b[2J", ['> one', '> \# two', '> \- three', '> four \[2J']];
		yield "other alphabets" => ["\u{43f}\u{440}\u{438}\u{432}\u{435}\u{442} \u{1f600}", ["> \u{43f}\u{440}\u{438}\u{432}\u{435}\u{442} \u{1f600}"]];
	}

	/** Discord's limit is 4096 UTF-16 units, and three texts of 500 emoji, which are two units each, stay whole. */
	public function testThreeTextsOfEmojiFit() : void{
		$text = str_repeat("\u{1f600}", 500);
		$message = self::message(["source" => "ai", "text" => "$text\n$text\n$text",
			"turns" => [["seq" => 1, "asked" => null, "text" => $text], ["seq" => 2, "asked" => "MORE", "text" => $text], ["seq" => 3, "asked" => "ABOUT", "text" => $text]]]);
		self::assertLessThanOrEqual(4096, Item::units($message["embeds"][0]["description"]));
		self::assertSame(3, substr_count($message["embeds"][0]["description"], "> $text"));
	}

	/** A safety text other texts have joined keeps its facts, its flag line and its newest words, and says how much is only in the report. */
	public function testALongSafetyTextKeepsItsNewestWords() : void{
		$text = str_repeat("\u{1f600}# ", 6_666) . "the newest words";
		$message = self::message(["source" => "safety", "safety" => "harm_by_other", "safety_source" => "list", "text" => $text]);
		$description = $message["embeds"][0]["description"];
		self::assertLessThanOrEqual(4096, Item::units($description));
		self::assertSame(["**SAFETY, read now:** harm by another person, from Gamertag1", 15548997], [$message["content"], $message["embeds"][0]["color"]]);
		$lines = self::lines($message);
		self::assertSame("Rank C, layer 3", $lines[1]);
		self::assertSame("Flagged by the word list, not read by the AI.", $lines[array_key_last($lines)]);
		self::assertStringEndsWith("\u{1f600}\\# the newest words\n\nFlagged by the word list, not read by the AI.", $description);
		self::assertMatchesRegularExpression('/^(\d+) earlier characters are only in the report\.$/m', $description);
		preg_match('/^(\d+) earlier characters/m', $description, $cut);
		self::assertGreaterThan(15_000, (int) $cut[1]);
		self::assertLessThan(20_014, (int) $cut[1]);
	}
}
