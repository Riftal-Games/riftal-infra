<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\HelpReply;

/** Spec 041 section 11: the ids and the count are checked again, and a safety flag stands whatever else is broken. */
final class HelpReplyTest extends TestCase{

	private const IDS = ["start", "wood", "rankup"];

	private const GOOD = ["status" => "answer", "entries" => ["wood"], "language" => "en", "personal_details" => false, "safety" => "none", "injection" => false];

	/** @param array<string, mixed> $reply */
	#[DataProvider("whole")]
	public function testAReplyThatFitsTheBook(array $reply, string $status, array $entries) : void{
		$read = HelpReply::read((string) json_encode($reply + self::GOOD), self::IDS);
		self::assertNotNull($read);
		self::assertSame([$status, $entries, "none", false], [$read->status, $read->entries, $read->safety, $read->flagged()]);
	}

	/** @return iterable<string, array{array<string, mixed>, string, list<string>}> */
	public static function whole() : iterable{
		yield "one id" => [[], "answer", ["wood"]];
		yield "two ids" => [["entries" => ["wood", "start"]], "answer", ["wood", "start"]];
		yield "a partial" => [["status" => "partial"], "partial", ["wood"]];
		yield "none" => [["status" => "none", "entries" => []], "none", []];
	}

	/** @param array<string, mixed>|string $reply */
	#[DataProvider("broken")]
	public function testAReplyTheMatcherAnswers(array|string $reply) : void{
		self::assertNull(HelpReply::read(is_array($reply) ? (string) json_encode($reply + self::GOOD) : $reply, self::IDS));
	}

	/** @return iterable<string, array{array<string, mixed>|string}> */
	public static function broken() : iterable{
		yield "an id the book lacks" => [["entries" => ["rift_ore"]]];
		yield "one good id and one the book lacks" => [["entries" => ["wood", "rift_ore"]]];
		yield "three ids" => [["entries" => ["wood", "start", "rankup"]]];
		yield "an id twice" => [["entries" => ["wood", "wood"]]];
		yield "an answer with no id" => [["entries" => []]];
		yield "a partial with two" => [["status" => "partial", "entries" => ["wood", "start"]]];
		yield "none with an id" => [["status" => "none"]];
		yield "an unknown status" => [["status" => "maybe"]];
		yield "a status that is no text" => [["status" => 1]];
		yield "entries that are no list" => [["entries" => ["a" => "wood"]]];
		yield "entries that are one text" => [["entries" => "wood"]];
		yield "an id that is no text" => [["entries" => [7]]];
		yield "personal details that are no boolean" => [["personal_details" => "no"]];
		yield "no personal details" => ['{"status":"answer","entries":["wood"],"safety":"none"}'];
		yield "no safety field" => ['{"status":"answer","entries":["wood"],"personal_details":false}'];
		yield "no JSON" => ["the player wants wood"];
		yield "JSON that is no object" => ["7"];
	}

	/** @param array<string, mixed> $reply */
	#[DataProvider("flagged")]
	public function testAFlagStandsWhateverElseIsBroken(array $reply, string $safety) : void{
		$read = HelpReply::read((string) json_encode($reply), self::IDS);
		self::assertNotNull($read);
		self::assertSame([true, $safety, "none", []], [$read->flagged(), $read->safety, $read->status, $read->entries]);
	}

	/** @return iterable<string, array{array<string, mixed>, string}> */
	public static function flagged() : iterable{
		yield "distress with a broken rest" => [["safety" => "distress", "status" => 9, "entries" => ["rift_ore", "x", "y"], "personal_details" => "x"], "distress"];
		yield "harm by another" => [["safety" => "harm_by_other"] + self::GOOD, "harm_by_other"];
		yield "a word the schema lacks" => [["safety" => "self_harm"] + self::GOOD, "harm_by_other"];
		yield "a safety value that is no text" => [["safety" => 7], "harm_by_other"];
		yield "only a safety field" => [["safety" => "distress"], "distress"];
	}

	public function testPersonalDetailsEndInNoPick() : void{
		$read = HelpReply::read((string) json_encode(["personal_details" => true, "status" => "answer", "entries" => ["wood"]] + self::GOOD), self::IDS);
		self::assertNotNull($read);
		self::assertSame([true, "none", [], false], [$read->personal, $read->status, $read->entries, $read->flagged()]);
	}

	public function testALanguageThatIsNotTwoSmallLettersIsUnknownAndInjectionNeedsATrue() : void{
		$read = HelpReply::read((string) json_encode(["language" => "english", "injection" => "yes"] + self::GOOD), self::IDS);
		self::assertNotNull($read);
		self::assertSame(["un", false], [$read->language, $read->injection]);
		$read = HelpReply::read((string) json_encode(["language" => "es", "injection" => true] + self::GOOD), self::IDS);
		self::assertSame(["es", true], [$read?->language, $read?->injection]);
	}
}
