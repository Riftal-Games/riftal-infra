<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use RuntimeException;
use function array_filter;
use function array_key_exists;
use function array_map;
use function array_push;
use function array_slice;
use function count;
use function implode;
use function in_array;
use function intdiv;
use function is_array;
use function is_int;
use function is_string;
use function json_decode;
use function json_encode;
use function preg_match_all;
use function preg_replace;
use function preg_split;
use function strlen;
use function strtr;
use function usort;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;
use const JSON_UNESCAPED_UNICODE;
use const PREG_SPLIT_NO_EMPTY;

/**
 * The Discord message of one saved feedback item, from what feedback_post_next
 * returns and the question wording of the feedback plugin. It reads no clock,
 * no database and no network.
 */
final class Item{

	/** Discord's embed description holds 4096 UTF-16 units. */
	private const LONGEST = 4000;

	/** What a line may hold that Discord reads as markup, a mention, a link, an invite, an emoji code or a timestamp. */
	private const MARKUP = '/[\\\\*_~|`>#<\[\]()@:\/-]/';

	/** Control, format, line and paragraph separator characters, as deploy/feedback-report.sh has them. */
	private const UNSEEN = '/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/u';

	private const NO_EVENT = "something that just happened";
	private const DELETED = "The words were deleted because they held personal details.";

	/**
	 * @param array<string, mixed> $item the decoded answer of feedback_post_next
	 * @param array<string, string> $questions a question's code and its wording
	 * @throws RuntimeException when the item cannot be shown
	 */
	public static function body(array $item, array $questions) : string{
		$safety = ($item["source"] ?? null) === "safety";
		$context = is_string($item["context"] ?? null) ? json_decode($item["context"], true) : ($item["context"] ?? null);
		$context = is_array($context) ? $context : [];
		$name = self::line($item["name"] ?? "unknown");
		$kind = ($item["safety"] ?? null) === "harm_by_other" ? "harm by another person" : "distress";
		$facts = self::facts($context);
		$events = self::events($context);
		$top = [...(is_int($item["at"] ?? null) ? ["<t:{$item["at"]}:f>"] : []), ...($facts === [] ? [] : [implode(", ", $facts)]),
			...($events === [] ? [] : ["Just before: " . implode(", ", array_map(static fn(array $e) : string => self::line($e[0]) . ($e[1] === null ? "" : " ($e[1] s ago)"), $events))])];
		$foot = self::foot($item, $safety);
		$text = is_string($item["text"] ?? null) ? $item["text"] : null;

		$description = implode("\n", [...$top, "", ...self::words($item, $text, $questions, $events[0][0] ?? null), "", ...$foot]);
		if(self::units($description) > self::LONGEST){
			$description = self::newest($top, $foot, $text);
		}
		return json_encode([
			"content" => $safety ? "**SAFETY, read now:** $kind, from $name" : "Feedback from $name",
			"embeds" => [["description" => $description, "color" => $safety ? 0xED4245 : 0x95A5A6]],
			"allowed_mentions" => ["parse" => []],
		], JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
	}

	/** What goes out in place of an item that cannot be shown. */
	public static function fixed(bool $safety) : string{
		return json_encode([
			"content" => $safety ? "Riftal: a SAFETY report could not be shown here. Run the report." : "Riftal: a feedback item could not be shown here. Run the report.",
			"allowed_mentions" => ["parse" => []],
		], JSON_THROW_ON_ERROR);
	}

	/** Length in UTF-16 units, which is how Discord counts. */
	public static function units(string $text) : int{
		return (int) preg_match_all('/[^\x80-\xBF]/', $text) + (int) preg_match_all('/[\xF0-\xF7]/', $text);
	}

	/**
	 * Words too long for one message: the facts and the AI line stay, and the
	 * words are cut from their start, whole characters before they are escaped.
	 *
	 * @param list<string> $top
	 * @param list<string> $foot
	 */
	private static function newest(array $top, array $foot, ?string $text) : string{
		$characters = preg_split('//u', (string) $text, -1, PREG_SPLIT_NO_EMPTY);
		if($characters === false || $text === null){
			throw new RuntimeException("no words to cut");
		}
		$render = static fn(int $cut) : string => implode("\n", [...$top, "", "**They wrote**",
			...($cut === 0 ? [] : ["$cut earlier characters are only in the report."]), ...self::quote(implode("", array_slice($characters, $cut))), "", ...$foot]);
		$low = 1;
		$high = count($characters);
		while($low < $high){
			$middle = intdiv($low + $high, 2);
			if(self::units($render($middle)) > self::LONGEST){
				$low = $middle + 1;
			}else{
				$high = $middle;
			}
		}
		while(self::units($render($low)) > self::LONGEST){
			if($low >= count($characters)){
				throw new RuntimeException("the facts alone are too long");
			}
			$low++;
		}
		return $render($low);
	}

	/**
	 * @param array<mixed> $context
	 * @return list<string>
	 */
	private static function facts(array $context) : array{
		$fact = static fn(string $key, string $before = "", string $after = "") : ?string => is_string($context[$key] ?? null) ? $before . self::line($context[$key]) . $after : null;
		$layer = !array_key_exists("layer", $context) ? null : (is_int($context["layer"]) ? "layer {$context["layer"]}" : "no layer");
		return array_values(array_filter([$fact("rank", "Rank "), $layer, $fact("world"), $fact("device"), $fact("input"), $fact("version", "version "), $fact("language"),
			$fact("session", "played ", " min"), $fact("build", "build ")], is_string(...)));
	}

	/**
	 * @param array<mixed> $context
	 * @return list<array{string, ?int}> each event and how many seconds ago, newest first
	 */
	private static function events(array $context) : array{
		$events = [];
		foreach(is_array($context["recent_events"] ?? null) ? $context["recent_events"] : [] as $event){
			if(is_array($event) && is_string($event["event"] ?? null)){
				$events[] = [$event["event"], is_int($event["seconds_ago"] ?? null) ? $event["seconds_ago"] : null];
			}
		}
		return $events;
	}

	/**
	 * The turns when they are the whole text, otherwise the questions and then the text itself.
	 *
	 * @param array<string, mixed> $item
	 * @param array<string, string> $questions
	 * @return list<string>
	 */
	private static function words(array $item, ?string $text, array $questions, ?string $event) : array{
		$turns = array_filter(is_array($item["turns"] ?? null) ? $item["turns"] : [], is_array(...));
		usort($turns, static fn(array $a, array $b) : int => (int) ($a["seq"] ?? 0) <=> (int) ($b["seq"] ?? 0));
		$ask = static function(mixed $code) use ($questions, $event) : ?string{
			if(!is_string($code)){
				return null;
			}
			return "**Asked: " . self::line(strtr($questions[$code] ?? $code, ["{event}" => $event ?? self::NO_EVENT])) . "**";
		};
		$texts = array_map(static fn(array $turn) : mixed => $turn["text"] ?? null, $turns);
		$whole = $text !== null && $turns !== [] && count(array_filter($texts, is_string(...))) === count($texts)
			&& self::characters(implode("\n", $texts)) === self::characters($text);
		$lines = [];
		foreach($turns as $turn){
			$question = $ask($turn["asked"] ?? null);
			if($whole){
				$lines[] = $question ?? "**They wrote**";
				array_push($lines, ...self::quote((string) $turn["text"]));
			}elseif($question !== null){
				$lines[] = $question;
			}
		}
		if(!$whole){
			array_push($lines, ...($text === null ? [self::DELETED] : ["**They wrote**", ...self::quote($text)]));
		}
		return $lines;
	}

	/**
	 * @param array<string, mixed> $item
	 * @return list<string>
	 */
	private static function foot(array $item, bool $safety) : array{
		$lines = [];
		if($safety && ($item["safety_source"] ?? null) !== "model"){
			$lines[] = "Flagged by the word list, not read by the AI.";
		}elseif($safety || ($item["source"] ?? null) === "ai"){
			$field = static fn(string $key) : ?string => is_string($item[$key] ?? null) ? self::line($item[$key]) : null;
			$read = implode(". ", array_filter([implode(", ", array_filter(array_map($field, ["kind", "area", "severity"]))), $field("summary")]));
			$lines[] = "AI: " . ($read === "" ? "no reading" : $read) . " (unchecked)";
		}else{
			$lines[] = "Saved without the AI.";
		}
		if(!$safety && in_array($item["needs_human"] ?? null, [1, true, "1"], true)){
			$lines[] = "The AI could not read this one.";
		}
		return $lines;
	}

	/** @return list<string> */
	private static function quote(string $text) : array{
		$lines = preg_split('/\R/u', $text);
		if($lines === false){
			throw new RuntimeException("not valid UTF-8");
		}
		return array_map(static fn(string $line) : string => "> " . self::line($line), $lines);
	}

	/** One line of what a person, a client or the AI wrote: unseen characters become a space, and Discord's marks are escaped. */
	private static function line(mixed $text) : string{
		$line = preg_replace(self::UNSEEN, " ", is_string($text) || is_int($text) ? (string) $text : "");
		$line = $line === null ? null : preg_replace(self::MARKUP, '\\\\$0', $line);
		return $line ?? throw new RuntimeException("not valid UTF-8");
	}

	private static function characters(string $text) : int{
		return strlen($text) - (int) preg_match_all('/[\x80-\xBF]/', $text);
	}
}
