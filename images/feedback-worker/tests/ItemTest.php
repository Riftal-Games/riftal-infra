<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\Item;
use riftal\infra\feedback\Post;
use RuntimeException;

/** The Discord message of one item, and the file that carries a long one, without a database or Discord. */
final class ItemTest extends TestCase{

	private const QUESTIONS = ["MORE" => "Can you say a bit more? One example helps.", "ABOUT" => "Is this about {event}? Tell us what happened."];

	/** @param array<string, mixed> $change */
	private static function post(array $change) : Post{
		return Item::post($change + ["id" => "1", "revision" => 1, "name" => "Gamertag1", "at" => 1_797_339_840, "context" => ["rank" => "C", "layer" => 3],
			"source" => "plain", "kind" => null, "area" => null, "severity" => null, "summary" => null, "needs_human" => 0, "safety" => "none", "safety_source" => null,
			"text" => "words", "turns" => []], self::QUESTIONS);
	}

	/**
	 * @param array<string, mixed> $change
	 * @return array{content: string, embeds: list<array{description: string, color: int}>, allowed_mentions: array{parse: list<string>}}
	 */
	private static function message(array $change) : array{
		return json_decode(self::post($change)->json, true, flags: JSON_THROW_ON_ERROR);
	}

	/** @return list<string> */
	private static function lines(array $message) : array{
		return explode("\n", $message["embeds"][0]["description"]);
	}

	/**
	 * A conversation of up to three answers, the first to no question and the others each to its own.
	 *
	 * @param list<string> $texts
	 * @return array<string, mixed>
	 */
	private static function conversation(array $texts) : array{
		$asked = [null, "MORE", "ABOUT"];
		return ["source" => "ai", "summary" => "Says the shop is confusing.", "text" => implode("\n", $texts),
			"turns" => array_map(static fn(int $i) : array => ["seq" => $i + 1, "asked" => $asked[$i], "text" => $texts[$i]], array_keys($texts))];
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
		$post = self::post(["source" => "ai", "text" => "$text\n$text\n$text",
			"turns" => [["seq" => 1, "asked" => null, "text" => $text], ["seq" => 2, "asked" => "MORE", "text" => $text], ["seq" => 3, "asked" => "ABOUT", "text" => $text]]]);
		$description = json_decode($post->json, true)["embeds"][0]["description"];
		self::assertLessThanOrEqual(4096, Item::units($description));
		self::assertSame(3, substr_count($description, "> $text"));
		self::assertNull($post->file);
	}

	/** An item that fits is one message and no file. */
	public function testAShortItemCarriesNoFile() : void{
		$post = self::post(["text" => "words", "turns" => [["seq" => 1, "asked" => null, "text" => "words"]]]);
		self::assertNull($post->file);
		$message = json_decode($post->json, true);
		self::assertSame("Feedback from Gamertag1", $message["content"]);
		self::assertSame(["**They wrote**", "> words"], array_slice(explode("\n", $message["embeds"][0]["description"]), 3, 2));
		self::assertStringNotContainsString("attached file", $post->json);
	}

	/** Three answers of about 10,000 characters: the message holds the start and says where the rest is, and the file holds every word and every question. */
	public function testALongConversationKeepsItsStartAndCarriesAllOfItInAFile() : void{
		$texts = ["first " . str_repeat("a1", 4998) . " end1", "second " . str_repeat("b2", 4997) . " end2", "third " . str_repeat("c3", 4998) . " end3"];
		$post = self::post(self::conversation($texts));
		$message = json_decode($post->json, true);
		$description = $message["embeds"][0]["description"];
		self::assertLessThanOrEqual(4096, Item::units($description));
		self::assertLessThanOrEqual(6000, Item::units($description));
		self::assertLessThanOrEqual(2000, Item::units($message["content"]));
		self::assertSame(["parse" => []], $message["allowed_mentions"]);
		self::assertCount(1, $message["embeds"]);

		$lines = explode("\n", $description);
		self::assertMatchesRegularExpression('/\A<t:\d+:f>\z/', $lines[0]);
		self::assertSame(["Rank C, layer 3", "", "**They wrote**"], array_slice($lines, 1, 3));
		self::assertStringStartsWith("> first a1a1", $lines[4]);
		self::assertStringEndsWith("…", $lines[4]);
		self::assertSame(["", "The full text is in the attached file.", "AI: Says the shop is confusing. (unchecked)"], array_slice($lines, -3));
		self::assertStringNotContainsString("end3", $description);

		self::assertNotNull($post->file);
		self::assertTrue(mb_check_encoding($post->file, "UTF-8"));
		$at = 0;
		foreach([$texts[0], "Asked: Can you say a bit more? One example helps.", $texts[1], "Asked: Is this about something that just happened? Tell us what happened.", $texts[2]] as $piece){
			$found = strpos($post->file, $piece, $at);
			self::assertNotFalse($found, "the file lacks " . substr($piece, 0, 30));
			$at = $found + strlen($piece);
		}
		self::assertStringStartsWith("Feedback from Gamertag1\n" . gmdate("Y-m-d H:i:s", 1_797_339_840) . " UTC\nRank C, layer 3\n\nThey wrote:\nfirst a1a1", $post->file);
		self::assertStringEndsWith(" end3\n\nAI: Says the shop is confusing. (unchecked)\n", $post->file);
	}

	/** Four-byte characters count two units each, and none is cut in two or lost from the file. */
	public function testFourByteCharactersAreCutWholeAndKeptInTheFile() : void{
		$emoji = str_repeat("\u{1f600}", 10_000);
		$post = self::post(self::conversation([$emoji, $emoji, $emoji]));
		$description = json_decode($post->json, true)["embeds"][0]["description"];
		self::assertLessThanOrEqual(4096, Item::units($description));
		self::assertTrue(mb_check_encoding($description, "UTF-8"));
		self::assertSame(30_000, substr_count((string) $post->file, "\u{1f600}"));
		self::assertGreaterThan(1_800, substr_count(explode("\n", $description)[4], "\u{1f600}"));
	}

	/** A cut that falls inside an escape drops the escape, so the one after the cut does not escape the line break. */
	public function testACutNeverLeavesAnEscapeAtTheEnd() : void{
		// A fact one character longer moves the cut by one, so it falls both between and inside the pairs an escape makes.
		foreach([1, 2, 3, 4] as $length){
			$lines = self::lines(self::message(self::conversation([str_repeat("*", 12_000)]) + ["context" => ["rank" => "C", "layer" => 3, "world" => str_repeat("w", $length)]]));
			$kept = $lines[array_search("**They wrote**", $lines, true) + 1];
			self::assertStringEndsWith("…", $kept);
			self::assertSame("*", $kept[strlen($kept) - strlen("…") - 1]);
		}
	}

	/** The file is plain text: no escapes, and no control or hidden character, though line breaks stay. */
	public function testTheFileHasNoMarkdownEscapesAndNoHiddenCharacters() : void{
		$words = "hi @everyone [x](https://example.com) \x1b[2J\u{202e}rtl\r\nsecond line\n" . str_repeat("y", 5_000);
		$post = self::post(["source" => "safety", "safety" => "harm_by_other", "safety_source" => "list", "name" => "Game_tag*", "text" => $words,
			"turns" => [["seq" => 1, "asked" => null, "text" => $words]]]);
		self::assertSame("**SAFETY, read now:** harm by another person, from Game\\_tag\\*", json_decode($post->json, true)["content"]);
		$file = (string) $post->file;
		self::assertStringStartsWith("SAFETY, read now: harm by another person, from Game_tag*\n", $file);
		self::assertStringContainsString("hi @everyone [x](https://example.com)  [2J rtl\nsecond line\nyyyy", $file);
		self::assertSame(0, preg_match('/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u', str_replace("\n", "", $file)));
		self::assertStringNotContainsString("\\", $file);
		self::assertStringContainsString("Flagged by the word list, not read by the AI.", $file);
	}

	/** A text that was deleted is one line, with no file. */
	public function testADeletedTextHasNoFile() : void{
		$post = self::post(["text" => null, "turns" => []]);
		self::assertNull($post->file);
		self::assertStringContainsString("The words were deleted because they held personal details.", json_decode($post->json, true)["embeds"][0]["description"]);
	}

	/** Answers that are not the whole text, which a root login can leave, keep their questions and the text, in the message and in the file. */
	public function testQuestionsAndTextAreKeptWhenTheTurnsAreNotTheText() : void{
		$post = self::post(["text" => str_repeat("z", 6_000), "turns" => [["seq" => 1, "asked" => "MORE", "text" => "short"]]]);
		$lines = explode("\n", json_decode($post->json, true)["embeds"][0]["description"]);
		self::assertSame(["**Asked: Can you say a bit more? One example helps.**", "**They wrote**"], array_slice($lines, 3, 2));
		self::assertStringContainsString("Asked: Can you say a bit more? One example helps.\n\nThey wrote:\nzzzz", (string) $post->file);
	}

	/** An item whose facts alone do not fit cannot be shown, and goes out as the fixed line. */
	public function testFactsThatAloneAreTooLongCannotBeShown() : void{
		$this->expectException(RuntimeException::class);
		self::post(["context" => ["world" => str_repeat("w", 4_100)], "text" => str_repeat("x", 5_000)]);
	}
}
