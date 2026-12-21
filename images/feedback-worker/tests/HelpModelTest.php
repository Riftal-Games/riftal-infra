<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\HelpModel;
use riftal\infra\feedback\HelpUnavailable;
use riftal\infra\feedback\Model;
use RuntimeException;

/** What the cached block holds and what the user message may carry, from a book of two entries. */
final class HelpModelTest extends TestCase{

	private const BOOK = "entries:\n  start:\n    title: \"First steps\"\n    text: [\"Follow the goal line.\", \"It names the next step.\"]\n    asks: [\"im new\", \"what do i do first\"]\n"
		. "  wood:\n    title: \"Wood\"\n    text: [\"Break logs by a bridge.\"]\n    asks: [\"where is wood\", \"where are the trees\"]\n";

	private const WORKER = "model: claude-haiku-5-5\nfallback: claude-sonnet-5-5\nmax_tokens: 1024\neffort: low\ncaps:\n  day_micro_dollars: 1500\n  month_micro_dollars: 25000\n"
		. "context: [rank, layer, world, language, build, last_entries, recent_events, pvp_here, next_rank]\n"
		. "recent_events: [dying, selling, \"the riot\"]\nnext_rank: [money, blocks, both, none, top]\nbytes:\n  rules: 100\n";

	private const SCHEMA = '{"type":"object","properties":{"status":{"type":"string"},"entries":{"type":"array","items":{"type":"string"}}}}';

	private string $folder;

	protected function setUp() : void{
		$this->folder = sys_get_temp_dir() . "/" . uniqid("help");
		mkdir($this->folder);
		$this->files(["book.yml" => self::BOOK, "worker.yml" => self::WORKER, "system.md" => "RULES", "brief.md" => "BRIEF", "schema.json" => self::SCHEMA]);
	}

	protected function tearDown() : void{
		array_map(unlink(...), glob($this->folder . "/*") ?: []);
		rmdir($this->folder);
	}

	public function testTheSystemBlockIsTheRulesTheBriefAndTheBookUnderItsVersion() : void{
		$model = $this->model();
		self::assertSame("RULES\nBRIEF\nTHE BOOK\nversion: " . hash("sha256", self::BOOK) . "\n"
			. "start | First steps | Follow the goal line. It names the next step. | im new | what do i do first\n"
			. "wood | Wood | Break logs by a bridge. | where is wood | where are the trees\n", $model->system);
		self::assertSame(hash("sha256", self::BOOK), $model->sha);
		self::assertSame(["start", "wood"], $model->ids);
		self::assertSame(["claude-haiku-5-5", 1024, "low"], [$model->model, $model->maxTokens, $model->effort]);
	}

	public function testTheSchemaNamesOnlyTheBooksIds() : void{
		self::assertSame(["type" => "array", "items" => ["type" => "string", "enum" => ["start", "wood"]]], $this->model()->schema["properties"]["entries"]);
	}

	/** Every key the plugin sends and the file does not list stays out, and so does every value its rule refuses. */
	public function testTheMessageHoldsOnlyListedKeysWithAllowedValues() : void{
		$context = ["rank_letter" => "C", "layer" => 3, "world" => "pit", "client_language" => "en_US", "build" => "v1.2-a", "shown_1" => "wood", "shown_2" => "nope",
			"recent_events" => "dying,selling,the moon", "pvp_here" => true, "next_rank" => "blocks", "xuid" => "2535400000000001", "account_id" => 7770001];
		self::assertSame('{"context":{"rank":"C","layer":3,"world":"pit","language":"en_US","build":"v1.2-a","last_entries":["wood"],"recent_events":["dying","selling"],'
			. "\"pvp_here\":true,\"next_rank\":\"blocks\"},\"question\":\"where is \u{e9} wood\"}", $this->model()->message((string) json_encode($context), "where is \u{e9} wood"));
	}

	public function testAValueOutsideItsRuleIsLeftOut() : void{
		$context = ["rank_letter" => "cc", "layer" => 15, "world" => "Moon", "client_language" => "en", "build" => "a b", "shown_1" => null, "recent_events" => "the moon",
			"pvp_here" => "yes", "next_rank" => "rich"];
		self::assertSame('{"context":{},"question":"q"}', $this->model()->message((string) json_encode($context), "q"));
		self::assertSame('{"context":{},"question":"q"}', $this->model()->message(null, "q"));
		self::assertSame('{"context":{},"question":"q"}', $this->model()->message("not json", "q"));
	}

	public function testTheFileDecidesWhichKeysAreSent() : void{
		$this->files(["worker.yml" => str_replace("context: [rank, layer, world, language, build, last_entries, recent_events, pvp_here, next_rank]", "context: [rank]", self::WORKER)]);
		self::assertSame('{"context":{"rank":"C"},"question":"q"}', $this->model()->message('{"rank_letter":"C","layer":3}', "q"));
	}

	public function testAReservationCoversEveryByteAsACacheWriteAndEveryOutputToken() : void{
		$model = $this->model();
		$message = $model->message("{}", "q");
		$expected = Model::cost(0, strlen($model->system) + strlen((string) json_encode($model->schema)) + strlen($message) + 1000, 0, 1024);
		self::assertSame($expected, $model->reservation($message));
		self::assertGreaterThan($expected, $model->reservation($message . str_repeat("a", 100)));
	}

	public function testTheCapsAreTheNumbersOfTheFile() : void{
		$model = $this->model();
		self::assertSame([1500, 25000, 100], [$model->number("caps", "day_micro_dollars"), $model->number("caps", "month_micro_dollars"), $model->number("bytes", "rules")]);
	}

	/** A cap the worker cannot use leaves help off, which is not a broken file: feedback goes on without it. */
	#[DataProvider("unusableCaps")]
	public function testCapsTheWorkerCannotUseLeaveHelpUnavailable(string $caps) : void{
		$this->files(["worker.yml" => str_replace("caps:\n  day_micro_dollars: 1500\n  month_micro_dollars: 25000\n", $caps, self::WORKER)]);
		$this->expectException(HelpUnavailable::class);
		$this->model();
	}

	/** @return iterable<string, array{string}> */
	public static function unusableCaps() : iterable{
		yield "none" => [""];
		yield "no month" => ["caps:\n  day_micro_dollars: 1500\n"];
		yield "a cap of 0" => ["caps:\n  day_micro_dollars: 0\n  month_micro_dollars: 25000\n"];
		yield "a cap that is no number" => ["caps:\n  day_micro_dollars: 1500\n  month_micro_dollars: lots\n"];
	}

	/** @param array<string, string> $files */
	#[DataProvider("refused")]
	public function testAFileTheWorkerRefuses(array $files, string $why) : void{
		$this->files($files);
		$this->expectException(RuntimeException::class);
		$this->expectExceptionMessage($why);
		$this->model();
	}

	/** @return iterable<string, array{array<string, string>, string}> */
	public static function refused() : iterable{
		yield "another model" => [["worker.yml" => str_replace("model: claude-haiku-5-5", "model: claude-opus-5-5", self::WORKER)], "a model the worker refuses"];
		yield "an effort the API lacks" => [["worker.yml" => str_replace("effort: low", "effort: none", self::WORKER)], "an effort the API lacks"];
		yield "no output limit" => [["worker.yml" => str_replace("max_tokens: 1024\n", "", self::WORKER)], "lacks max_tokens"];
		yield "rules over their bytes" => [["brief.md" => str_repeat("a", 100)], "larger than help/worker.yml allows"];
		yield "a bar in an entry" => [["book.yml" => str_replace("Wood\"", "Wo|od\"", self::BOOK)], "holds a \"|\""];
		yield "an entry without asks" => [["book.yml" => str_replace("asks: [\"where is wood\", \"where are the trees\"]", "", self::BOOK)], "lacks a title, text or asks"];
		yield "no entries" => [["book.yml" => "entries: []\n"], "holds no entries"];
		yield "an empty file" => [["system.md" => ""], "system.md is missing or empty"];
		yield "entries that are not plain texts" => [["schema.json" => '{"properties":{"entries":{"type":"array","items":{"type":"integer"}}}}'], "not a list of plain texts"];
	}

	/** @param array<string, string> $files */
	private function files(array $files) : void{
		foreach($files as $name => $text){
			file_put_contents("$this->folder/$name", $text);
		}
	}

	private function model() : HelpModel{
		return new HelpModel($this->folder, 1000);
	}
}
