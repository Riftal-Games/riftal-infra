<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\TestCase;
use riftal\infra\feedback\Alerts;
use riftal\infra\feedback\Database;
use riftal\infra\feedback\Digest;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Log;
use riftal\infra\feedback\Transport;
use riftal\infra\feedback\Webhook;

/** The daily digest of spec 040 section 14, without a database or Discord. */
final class DigestTest extends TestCase{

	/** @return array{content: string, embeds: list<array{description: string}>, allowed_mentions: array{parse: list<string>}} */
	private static function body(string $digest, int $hours = 24) : array{
		return json_decode(Digest::body($digest, $hours), true, flags: JSON_THROW_ON_ERROR);
	}

	/** A summary that was steered, as the database may hold it: markup, mentions, links, controls and length. */
	public function testAHostileSummaryIsOneFlatLineOfPlainText() : void{
		$hostile = ["@everyone <@123456> <#1> **bold** __u__ ~~s~~ ||spoiler|| `code` > quote\n# head [a](http://evil.example) [b]: c \\ - d\u{202e}\x1b[2J",
			str_repeat("long ", 2000), "[x](y)\r\n\r\n- new line", "plain"];
		$body = self::body((string) json_encode(["areas" => [["area" => "mi*nes", "severity" => "high\n@here", "players" => 2]], "plain" => 0, "injections" => 0, "summaries" => $hostile]));
		self::assertSame(["parse" => []], $body["allowed_mentions"]);
		$lines = explode("\n", $body["embeds"][0]["description"]);
		self::assertCount(1 + 2 + 4, $lines);
		self::assertSame('mi\*nes, high here: 2 players', $lines[0]);
		foreach(array_slice($lines, 3) as $line){
			self::assertStringStartsWith("AI summary, unchecked: ", $line);
			$text = substr($line, strlen("AI summary, unchecked: "));
			self::assertLessThanOrEqual(2 * 200, strlen($text));
			self::assertSame(0, preg_match('/(?<!\\\\)[*_~|`><#\[\]()@:-]|[^\x20-\x7e]/', $text), $text);
		}
	}

	public function testAnEmptyDayAndAnUnreadableAnswerStillMakeAPost() : void{
		foreach(['{"areas":null,"summaries":null,"plain":0,"injections":0}', "not json", '{"areas":"x","summaries":[1,[],null],"plain":"7"}'] as $digest){
			$lines = explode("\n", self::body($digest)["embeds"][0]["description"]);
			self::assertSame(["0 saved as plain text", "0 tries to steer the AI"], array_slice($lines, 0, 2));
		}
	}

	/** Worst first, then the more players, and what is left out of the areas is counted and never a summary. */
	public function testItFitsDiscordsLimitsAndKeepsTheWorstFirst() : void{
		$areas = [["area" => "mines", "severity" => "low", "players" => 40], ["area" => "pvp", "severity" => "critical", "players" => 1],
			["area" => "gangs", "severity" => "critical", "players" => 2], ["area" => "plots", "severity" => "high", "players" => 9]];
		for($i = 0; $i < 300; $i++){
			$areas[] = ["area" => "other", "severity" => "none", "players" => 1];
		}
		$body = self::body((string) json_encode(["areas" => $areas, "plain" => 5, "injections" => 1, "summaries" => array_fill(0, 30, str_repeat("a", 200))]));
		self::assertLessThanOrEqual(2000, strlen($body["content"]));
		$lines = explode("\n", $body["embeds"][0]["description"]);
		self::assertLessThanOrEqual(4000, strlen($body["embeds"][0]["description"]));
		self::assertSame(["gangs, critical: 2 players", "pvp, critical: 1 player", "plots, high: 9 players", "mines, low: 40 players"], array_slice($lines, 0, 4));
		self::assertMatchesRegularExpression('/\A\d+ more\z/', $lines[array_key_last($lines) - 12]);
		self::assertCount(10, array_filter($lines, static fn(string $line) : bool => str_starts_with($line, "AI summary, unchecked: ")));
	}

	/** The heading names the hours the digest covers, and a start, a late post or a failed one lose none of them. */
	public function testItCoversTheHoursSinceTheLastPost() : void{
		self::assertSame("Riftal feedback, the last 48 hours", self::body("{}", 48)["content"]);
		$log = new Log(fopen("php://memory", "w+"));
		$alerts = new Alerts(new Database("127.0.0.1", 1, "x", "x", "x"),
			new Webhook(new KeyFile("/none", $log, "alert_webhook", "webhook"), new Transport(5), $log, ""), $log);
		$first = (float) gmmktime(8, 0, 5, 12, 14, 2026);
		self::assertSame(48, $alerts->hours($first));
		self::assertSame(48, $alerts->hours($first + 20 * 3600));
		$alerts->digested(1, $first);
		self::assertSame(24, $alerts->hours($first + 24 * 3600));
		self::assertSame(24, $alerts->hours($first + 23.5 * 3600));
		self::assertSame(25, $alerts->hours($first + 24 * 3600 + 60));
		self::assertSame(72, $alerts->hours($first + 72 * 3600 - 1));
		$alerts->digested(2, $first + 24 * 3600 + 7200);
		self::assertSame(24, $alerts->hours($first + 48 * 3600 + 7200));
	}

	/** Nothing but the wall clock decides it: a start posts none, a failed post leaves the day due, and midnight is no turn of the day. */
	public function testItGoesOnceADayOverARestartAndMidnight() : void{
		$now = gmmktime(7, 0, 0, 12, 14, 2026);
		$clock = static function() use (&$now) : float{
			return (float) $now;
		};
		$log = new Log(fopen("php://memory", "w+"));
		$new = static fn() : Alerts => new Alerts(new Database("127.0.0.1", 1, "x", "x", "x"),
			new Webhook(new KeyFile("/none", $log, "alert_webhook", "webhook"), new Transport(5), $log, ""), $log, 1.0, $clock, $clock);
		$alerts = $new();
		self::assertNull($alerts->digestDue());
		$now = gmmktime(7, 59, 59, 12, 14, 2026);
		self::assertNull($alerts->digestDue());
		$now = gmmktime(8, 0, 1, 12, 14, 2026);
		$day = $alerts->digestDue();
		self::assertNotNull($day);
		foreach([[23, 59, 59, 14], [0, 0, 1, 15], [7, 59, 59, 15]] as [$hour, $minute, $second, $date]){
			$now = gmmktime($hour, $minute, $second, 12, $date, 2026);
			self::assertSame($day, $alerts->digestDue());
		}
		$alerts->digested($day);
		self::assertNull($alerts->digestDue());
		$now = gmmktime(8, 30, 0, 12, 14, 2026);
		self::assertNull($new()->digestDue());
		$now = gmmktime(8, 0, 0, 12, 15, 2026);
		self::assertSame($day + 1, $alerts->digestDue());
		$restarted = $new();
		self::assertNull($restarted->digestDue());
		$now = gmmktime(8, 0, 0, 12, 16, 2026);
		self::assertSame($day + 2, $restarted->digestDue());
	}
}
