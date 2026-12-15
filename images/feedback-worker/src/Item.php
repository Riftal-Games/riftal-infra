<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Closure;
use RuntimeException;
use function array_filter;
use function array_key_exists;
use function array_map;
use function array_push;
use function array_slice;
use function array_values;
use function count;
use function gmdate;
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
use function rtrim;
use function strlen;
use function strtr;
use function substr;
use function usort;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;
use const JSON_UNESCAPED_UNICODE;
use const PREG_SPLIT_NO_EMPTY;

/**
 * The Discord message of one saved feedback item, and the file that carries its
 * words when they do not fit, from what feedback_post_next returns and the
 * question wording of the feedback plugin. It reads no clock, no database and
 * no network.
 */
final class Item{

	/** Discord's embed description holds 4096 UTF-16 units, and all the embeds of a message 6000. */
	private const LONGEST = 4000;

	/** What a line may hold that Discord reads as markup, a mention, a link, an invite, an emoji code or a timestamp. */
	private const MARKUP = '/[\\\\*_~|`>#<\[\]()@:\/-]/';

	/** Control, format, line and paragraph separator characters, as deploy/feedback-report.sh has them. */
	private const UNSEEN = '/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/u';

	private const NO_EVENT = "something that just happened";
	private const DELETED = "The words were deleted because they held personal details.";
	private const NOTE = "The full text is in the attached file.";

	/**
	 * An item that fits in one embed is only that message. One that does not fit
	 * has its conversation cut from its start where the embed ends, and carries
	 * the whole of it as a file.
	 *
	 * @param array<string, mixed> $item the decoded answer of feedback_post_next
	 * @param array<string, string> $questions a question's code and its wording
	 * @throws RuntimeException when the item cannot be shown
	 */
	public static function post(array $item, array $questions) : Post{
		$safety = ($item["source"] ?? null) === "safety";
		$context = is_string($item["context"] ?? null) ? json_decode($item["context"], true) : ($item["context"] ?? null);
		$context = is_array($context) ? $context : [];
		$name = self::line($item["name"] ?? "unknown");
		$kind = ($item["safety"] ?? null) === "harm_by_other" ? "harm by another person" : "distress";
		$events = self::events($context);
		$at = is_int($item["at"] ?? null) ? $item["at"] : null;
		$text = is_string($item["text"] ?? null) ? $item["text"] : null;
		$parts = self::parts($item, $text, $questions, $events[0][0] ?? null);

		$top = self::top($context, $events, $at === null ? null : "<t:$at:f>", self::line(...));
		$foot = self::foot($item, $safety, self::line(...));
		$words = self::said($parts);
		$description = implode("\n", [...$top, "", ...$words, "", ...$foot]);
		$file = null;
		if(self::units($description) > self::LONGEST){
			$description = self::start($top, $foot, implode("\n", $words));
			$file = self::file($item, $safety, $kind, $context, $events, $at, $parts);
		}
		return new Post(json_encode([
			"content" => $safety ? "**SAFETY, read now:** $kind, from $name" : "Feedback from $name",
			"embeds" => [["description" => $description, "color" => $safety ? 0xED4245 : 0x95A5A6]],
			"allowed_mentions" => ["parse" => []],
		], JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE), $file);
	}

	/** What goes out in place of an item that cannot be shown. */
	public static function fixed(bool $safety) : Post{
		return new Post(json_encode([
			"content" => $safety ? "Riftal: a SAFETY report could not be shown here. Run the report." : "Riftal: a feedback item could not be shown here. Run the report.",
			"allowed_mentions" => ["parse" => []],
		], JSON_THROW_ON_ERROR));
	}

	/** Length in UTF-16 units, which is how Discord counts. */
	public static function units(string $text) : int{
		return (int) preg_match_all('/[^\x80-\xBF]/', $text) + (int) preg_match_all('/[\xF0-\xF7]/', $text);
	}

	/**
	 * The words from their start, as many characters as leave room for the note
	 * that the rest is in the file and for the AI line. The words are cut after
	 * they are escaped, so the cut is made whole characters at a time.
	 *
	 * @param list<string> $top
	 * @param list<string> $foot
	 */
	private static function start(array $top, array $foot, string $words) : string{
		$characters = preg_split('//u', $words, -1, PREG_SPLIT_NO_EMPTY);
		if($characters === false){
			throw new RuntimeException("no words to cut");
		}
		$render = static function(int $keep) use ($top, $foot, $characters) : string{
			$kept = implode("", array_slice($characters, 0, $keep));
			if($keep < count($characters)){
				// An escape that the cut leaves at the end would escape what follows it.
				$kept = (strlen($kept) - strlen(rtrim($kept, "\\"))) % 2 === 1 ? substr($kept, 0, -1) : $kept;
				$kept .= "…";
			}
			return implode("\n", [...$top, "", $kept, "", self::NOTE, ...$foot]);
		};
		$low = 0;
		$high = count($characters);
		while($low < $high){
			$middle = intdiv($low + $high + 1, 2);
			if(self::units($render($middle)) > self::LONGEST){
				$high = $middle - 1;
			}else{
				$low = $middle;
			}
		}
		if(self::units($render($low)) > self::LONGEST){
			throw new RuntimeException("the facts alone are too long");
		}
		return $render($low);
	}

	/**
	 * Every fact, question and word, in order, as plain text.
	 *
	 * @param array<string, mixed> $item
	 * @param array<mixed> $context
	 * @param list<array{string, ?int}> $events
	 * @param list<array{?string, ?string}> $parts
	 */
	private static function file(array $item, bool $safety, string $kind, array $context, array $events, ?int $at, array $parts) : string{
		$name = self::clean($item["name"] ?? "unknown");
		$lines = [$safety ? "SAFETY, read now: $kind, from $name" : "Feedback from $name",
			...self::top($context, $events, $at === null ? null : gmdate("Y-m-d H:i:s", $at) . " UTC", self::clean(...)), ""];
		foreach($parts as [$question, $words]){
			if($question === null && $words === null){
				$lines[] = self::DELETED;
			}else{
				$lines[] = $question === null ? "They wrote:" : "Asked: " . self::clean($question);
				if($words !== null){
					array_push($lines, ...self::plain($words));
				}
			}
			$lines[] = "";
		}
		array_push($lines, ...self::foot($item, $safety, self::clean(...)));
		return implode("\n", $lines) . "\n";
	}

	/**
	 * The time, the facts and the events before, one line each.
	 *
	 * @param array<mixed> $context
	 * @param list<array{string, ?int}> $events
	 * @param Closure(mixed): string $show how a client's or a person's text is written
	 * @return list<string>
	 */
	private static function top(array $context, array $events, ?string $time, Closure $show) : array{
		$facts = self::facts($context, $show);
		return [...($time === null ? [] : [$time]), ...($facts === [] ? [] : [implode(", ", $facts)]),
			...($events === [] ? [] : ["Just before: " . implode(", ", array_map(static fn(array $e) : string => $show($e[0]) . ($e[1] === null ? "" : " ($e[1] s ago)"), $events))])];
	}

	/**
	 * @param array<mixed> $context
	 * @param Closure(mixed): string $show
	 * @return list<string>
	 */
	private static function facts(array $context, Closure $show) : array{
		$fact = static fn(string $key, string $before = "", string $after = "") : ?string => is_string($context[$key] ?? null) ? $before . $show($context[$key]) . $after : null;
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
	 * A part is a question and its words, the words alone, or nothing but a text that was deleted.
	 *
	 * @param array<string, mixed> $item
	 * @param array<string, string> $questions
	 * @return list<array{?string, ?string}>
	 */
	private static function parts(array $item, ?string $text, array $questions, ?string $event) : array{
		$turns = array_filter(is_array($item["turns"] ?? null) ? $item["turns"] : [], is_array(...));
		usort($turns, static fn(array $a, array $b) : int => (int) ($a["seq"] ?? 0) <=> (int) ($b["seq"] ?? 0));
		$texts = array_map(static fn(array $turn) : mixed => $turn["text"] ?? null, $turns);
		$whole = $text !== null && $turns !== [] && count(array_filter($texts, is_string(...))) === count($texts)
			&& self::characters(implode("\n", $texts)) === self::characters($text);
		$parts = [];
		foreach($turns as $turn){
			$code = $turn["asked"] ?? null;
			$question = is_string($code) ? strtr($questions[$code] ?? $code, ["{event}" => $event ?? self::NO_EVENT]) : null;
			if($whole){
				$parts[] = [$question, (string) $turn["text"]];
			}elseif($question !== null){
				$parts[] = [$question, null];
			}
		}
		if(!$whole){
			$parts[] = [null, $text];
		}
		return $parts;
	}

	/**
	 * @param list<array{?string, ?string}> $parts
	 * @return list<string>
	 */
	private static function said(array $parts) : array{
		$lines = [];
		foreach($parts as [$question, $words]){
			if($question === null && $words === null){
				$lines[] = self::DELETED;
				continue;
			}
			$lines[] = $question === null ? "**They wrote**" : "**Asked: " . self::line($question) . "**";
			if($words !== null){
				array_push($lines, ...self::quote($words));
			}
		}
		return $lines;
	}

	/**
	 * @param array<string, mixed> $item
	 * @param Closure(mixed): string $show
	 * @return list<string>
	 */
	private static function foot(array $item, bool $safety, Closure $show) : array{
		$lines = [];
		if($safety && ($item["safety_source"] ?? null) !== "model"){
			$lines[] = "Flagged by the word list, not read by the AI.";
		}elseif($safety || ($item["source"] ?? null) === "ai"){
			$field = static fn(string $key) : ?string => is_string($item[$key] ?? null) ? $show($item[$key]) : null;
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
		return array_map(static fn(string $line) : string => "> " . self::line($line), self::split($text));
	}

	/** @return list<string> */
	private static function plain(string $text) : array{
		return array_map(self::clean(...), self::split($text));
	}

	/** @return list<string> */
	private static function split(string $text) : array{
		$lines = preg_split('/\R/u', $text);
		if($lines === false){
			throw new RuntimeException("not valid UTF-8");
		}
		return $lines;
	}

	/** One line of what a person, a client or the AI wrote, for the message: unseen characters become a space, and Discord's marks are escaped. */
	private static function line(mixed $text) : string{
		return preg_replace(self::MARKUP, '\\\\$0', self::clean($text)) ?? throw new RuntimeException("not valid UTF-8");
	}

	/** One line of what a person, a client or the AI wrote, as plain text: unseen characters become a space. */
	private static function clean(mixed $text) : string{
		return preg_replace(self::UNSEEN, " ", is_string($text) || is_int($text) ? (string) $text : "") ?? throw new RuntimeException("not valid UTF-8");
	}

	private static function characters(string $text) : int{
		return strlen($text) - (int) preg_match_all('/[\x80-\xBF]/', $text);
	}
}
