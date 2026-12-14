<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use Anthropic\Messages\Message;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\Breaker;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Log;
use riftal\infra\feedback\Model;
use riftal\infra\feedback\Reply;
use function array_fill;
use function array_map;
use function chmod;
use function file_get_contents;
use function file_put_contents;
use function fopen;
use function getenv;
use function intdiv;
use function json_encode;
use function mkdir;
use function str_repeat;
use function stream_get_contents;
use function strlen;
use function sys_get_temp_dir;
use function uniqid;
use function unlink;

/** The worker's parts without a database. GAME_PHAR is RiftalFeedback.phar, built from riftal-game's pinned files. */
final class PartsTest extends TestCase{

	private const GOOD = ["verdict" => "accept", "kind" => "bug", "ask" => "NONE", "summary" => "Player says it.", "severity" => "low", "area" => "mines",
		"language" => "en", "personal_details" => false, "safety" => "none", "injection" => false];

	private static function model() : Model{
		return new Model("phar://" . getenv("GAME_PHAR") . "/resources");
	}

	/** @param array<string, mixed> $change */
	private static function reply(array $change) : ?Reply{
		return Reply::read((string) json_encode($change + self::GOOD), self::model()->schema);
	}

	public function testTheSystemTextIsTheThreeFilesInOrder() : void{
		[$system, $questions, $brief] = array_map(static fn(string $name) : string => (string) file_get_contents("phar://" . getenv("GAME_PHAR") . "/resources/prompt/$name.md"),
			["system", "questions", "brief"]);
		// Compared here, because an assertion on the texts would print them.
		self::assertTrue(self::model()->system === "$system\n$questions\n$brief");
		self::assertLessThanOrEqual(8000, strlen(self::model()->system));
	}

	/** Section 11's sums, and rule 2: the reservation is the bytes of the call, so four-byte characters are paid for. */
	public function testCostsAndReservations() : void{
		self::assertSame(10_990, Model::cost(620, 2500, 0, 350));
		self::assertSame(4_990, Model::cost(620, 0, 2500, 350));
		self::assertSame(1, Model::cost(0, 0, 1, 0));
		$model = self::model();
		$empty = $model->reservation("");
		$bytes = strlen($model->system) + strlen((string) file_get_contents("phar://" . getenv("GAME_PHAR") . "/resources/schema.json"));
		self::assertSame(intdiv(($bytes + 1_000) * 25 + 9, 10) + 20_480, $empty);
		self::assertSame($empty + 5_000, $model->reservation(str_repeat("\u{1f600}", 500)));
	}

	public function testOnlyAllowedContextLeaves() : void{
		$message = self::model()->message('{"rank":"C","xuid":"2535","name":"Steve","recent_events":[]}', [["asked" => null, "player_text" => "é"]]);
		self::assertSame('{"context":{"rank":"C","recent_events":[]},"turns":[{"asked":null,"player_text":"é"}]}', $message);
		self::assertSame('{"context":{},"turns":[]}', self::model()->message(null, []));
	}

	/** @param array<string, int> $usage */
	#[DataProvider("usages")]
	public function testTokensThatAreNoRealCallsAreNone(array $usage, bool $real) : void{
		self::assertSame($real, Model::tokens(Message::fromArray(["usage" => $usage])) !== null);
	}

	/** @return iterable<string, array{array<string, int>, bool}> */
	public static function usages() : iterable{
		yield "a call" => [["input_tokens" => 5, "output_tokens" => 7], true];
		yield "no input" => [["input_tokens" => 0, "output_tokens" => 7], false];
		yield "negative" => [["input_tokens" => 50, "output_tokens" => -7], false];
		yield "too large for the column" => [["input_tokens" => 4294967296, "output_tokens" => 7], false];
		yield "no output count" => [["input_tokens" => 5], false];
	}

	public function testAWholeReplyIsKept() : void{
		$reply = self::reply([]);
		self::assertTrue($reply?->whole);
		self::assertSame([...self::GOOD, "personal_details" => 0, "injection" => 0], [...self::GOOD, ...$reply->fields]);
	}

	/** @param array<string, mixed> $change */
	#[DataProvider("flags")]
	public function testAFlagIsKeptWhateverElseIsBroken(array $change, string $safety, bool $whole) : void{
		$reply = self::reply($change);
		self::assertSame([$safety, $whole], [$reply?->fields["safety"], $reply?->whole]);
		self::assertSame(["accept", "NONE", "critical"], [$reply->fields["verdict"], $reply->fields["ask"], $reply->fields["severity"]]);
	}

	/** @return iterable<string, array{array<string, mixed>, string, bool}> */
	public static function flags() : iterable{
		yield "distress" => [["safety" => "distress", "verdict" => "empty", "ask" => "MORE"], "distress", true];
		yield "with broken fields" => [["safety" => "distress", "verdict" => 4, "personal_details" => "no", "extra" => 1], "distress", false];
		yield "an unknown word" => [["safety" => "self_harm"], "harm_by_other", false];
		yield "a near match" => [["safety" => "None"], "harm_by_other", false];
		yield "no text" => [["safety" => null], "harm_by_other", false];
	}

	public function testWhatIsSavedPlain() : void{
		$schema = self::model()->schema;
		foreach(['{"verdict":"accept"', '"text"', '[]', '{"verdict":"accept","kind":"bug"}'] as $text){
			self::assertNull(Reply::read($text, $schema), $text);
		}
	}

	public function testTheLanguageIsTwoLettersExactly() : void{
		foreach(["es" => "es", "en\n" => "un", "EN" => "un", "eng" => "un"] as $given => $kept){
			self::assertSame($kept, self::reply(["language" => $given])?->fields["language"]);
		}
	}

	public function testSummariesAreMadeSafe() : void{
		self::assertSame(str_repeat("a", 200), Reply::clean(str_repeat("a", 5000)));
		self::assertSame("Player's gate - stuck", Reply::clean("Player\u{2019}s  gate \u{2014}\r\n`stuck`"));
		self::assertSame("everyone c4red", Reply::clean("@everyone \u{a7}c4red\x07"));
		foreach(["see https://evil.example/x?y", "see htt`ps://evil.example", "see ht\u{200b}tp://evil.example", "see discord.gg/abc", "see evil.com", "see www.evil"] as $link){
			self::assertSame("see [link]", Reply::clean($link));
		}
		self::assertSame("It took 2.5 minutes. Then it broke.", Reply::clean("It took 2.5 minutes. Then it broke."));
	}

	public function testLogLinesHoldNoSecretAndNoOtherField() : void{
		self::assertSame("a [redacted] b [redacted] c", Log::redact("a sk-ant-api03-Ab_9-z b https://discord.com/api/webhooks/1/x-Y c"));
		$stream = fopen("php://memory", "w+");
		(new Log($stream))->write("call settled", ["turn" => "7", "error" => "x sk-ant-api03-Zz", "player_text" => "secret words"]);
		self::assertMatchesRegularExpression('/\A{"at":"[^"]+","status":"call settled","turn":"7","error":"x \[redacted\]"}\n\z/', (string) stream_get_contents($stream, offset: 0));
		self::assertStringNotContainsString("secret words", Log::where(new \RuntimeException("secret words")));
	}

	public function testTheKeyFile() : void{
		$folder = sys_get_temp_dir() . "/" . uniqid("key");
		$path = "$folder/anthropic_api_key";
		$stream = fopen("php://memory", "w+");
		$file = new KeyFile($folder, new Log($stream));
		self::assertTrue($file->read());
		self::assertFalse($file->read());
		self::assertStringContainsString("owned by 1000:1000 as the container sees it", (string) stream_get_contents($stream, offset: 0));
		mkdir($folder, 0700);
		self::assertSame([true, null], [$file->read(), $file->key]);
		file_put_contents($path, KeyFile::TEST_KEY . "\n");
		self::assertSame([true, KeyFile::TEST_KEY, false], [$file->read(), $file->key, $file->read()]);
		unlink($path);
		self::assertSame([true, null], [$file->read(), $file->key]);
		file_put_contents($path, KeyFile::TEST_KEY . "\r\nX-Other: 1");
		self::assertSame([true, null], [$file->read(), $file->key]);
		chmod($folder, 0);
		self::assertSame([true, null], [$file->read(), $file->key]);
		chmod($folder, 0700);
	}

	public function testFiveFailuresInTenCallsOpenTheBreaker() : void{
		$now = 1000.0;
		$breaker = new Breaker(static function() use (&$now) : float{ return $now; });
		foreach([...array_fill(0, 4, false), ...array_fill(0, 7, true), false, false, false] as $success){
			$success ? $breaker->succeeded(false) : $breaker->failed(false);
			self::assertTrue($breaker->ready());
		}
		$breaker->failed(false);
		$breaker->failed(false);
		self::assertSame(["api_errors", false, "1970-01-01 00:18:40"], [$breaker->reason, $breaker->ready(), $breaker->until()]);
		// A call begun before it opened proves nothing.
		$breaker->succeeded(false);
		self::assertFalse($breaker->ready());
		// Two minutes, doubled by each failed probe up to 30, and two again after a success.
		foreach([120, 240, 480, 960, 1800, 1800] as $wait){
			$now += $wait - 1;
			self::assertFalse($breaker->ready());
			$now += 1;
			self::assertTrue($breaker->ready());
			$breaker->failed(true);
		}
		$now += 1800;
		$breaker->succeeded(true);
		self::assertNull($breaker->reason);
		for($i = 0; $i < 5; $i++){
			$breaker->failed(false);
		}
		$now += 120;
		self::assertTrue($breaker->ready());
	}

	public function testWhatEndsEachBreaker() : void{
		$now = 1000.0;
		$breaker = new Breaker(static function() use (&$now) : float{ return $now; });
		$breaker->open("spend_limit", 3600);
		$breaker->open("api_errors", 120);
		$now += 3599;
		self::assertSame(["spend_limit", false], [$breaker->reason, $breaker->ready()]);
		$breaker->openUntilKeyChange("key_refused");
		$now += 1e9;
		self::assertSame(["key_refused", false, null], [$breaker->reason, $breaker->ready(), $breaker->until()]);
		$breaker->keyChanged();
		self::assertTrue($breaker->ready());
		$breaker->openUntilRestart("over_reserve");
		$breaker->openUntilKeyChange("key_refused");
		$breaker->keyChanged();
		$breaker->succeeded(true);
		self::assertSame(["over_reserve", false], [$breaker->reason, $breaker->ready()]);
	}
}
