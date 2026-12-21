<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use function array_filter;
use function array_search;
use function array_values;
use function count;
use function implode;
use function is_array;
use function is_int;
use function is_string;
use function json_decode;
use function json_encode;
use function preg_replace;
use function strlen;
use function substr;
use function usort;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;

/** The daily post of spec 040 section 14, from what feedback_digest returns: counts, and no typed text or summary. */
final class Digest{

	/** An embed's description holds 4096 characters. */
	private const LONGEST = 4000;

	private const SEVERITIES = ["critical", "high", "medium", "low", "none"];

	/** What Discord reads as markup in a line. */
	private const MARKUP = '/[\\\\*_~|`>#<\[\]()@:-]/';

	/**
	 * A summary is text anyone can steer. It is cleaned again, and every mark
	 * Discord reads is escaped, so that it stays one flat line of plain text.
	 */
	public static function escape(string $text) : string{
		return (string) preg_replace(self::MARKUP, '\\\\$0', Reply::clean($text));
	}

	/** The body of the post. Mentions are off, whatever the text holds. */
	public static function body(string $digest, int $hours) : string{
		$digest = json_decode($digest, true);
		$digest = is_array($digest) ? $digest : [];
		$areas = array_values(array_filter(is_array($digest["areas"] ?? null) ? $digest["areas"] : [], is_array(...)));
		usort($areas, static fn(array $a, array $b) : int => [self::rank($a), -self::count($a["players"] ?? null), self::text($a["area"] ?? null)]
			<=> [self::rank($b), -self::count($b["players"] ?? null), self::text($b["area"] ?? null)]);
		$tail = [self::count($digest["plain"] ?? null) . " saved as plain text", self::count($digest["injections"] ?? null) . " tries to steer the AI"];
		if(is_array($digest["help"] ?? null)){
			$tail[] = self::help($digest["help"]);
		}
		// The counts keep their room, and the areas, worst first, fill what is left.
		$room = self::LONGEST - strlen(implode("\n", $tail)) - 40;
		$lines = [];
		foreach($areas as $i => $area){
			$players = self::count($area["players"] ?? null);
			$line = self::escape(self::text($area["area"] ?? null)) . ", " . self::escape(self::text($area["severity"] ?? null)) . ": $players " . ($players === 1 ? "player" : "players");
			$room -= strlen($line) + 1;
			if($room < 0){
				$lines[] = (count($areas) - $i) . " more";
				break;
			}
			$lines[] = $line;
		}
		return json_encode([
			"content" => "Riftal feedback, the last $hours hours",
			"embeds" => [["description" => substr(implode("\n", [...$lines, ...$tail]), 0, self::LONGEST)]],
			"allowed_mentions" => ["parse" => []],
		], JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES);
	}

	/**
	 * Spec 041 section 10's line for /ask, counts only. It is the line
	 * deploy/feedback-report.sh prints, and the digest carries it once the
	 * database returns a "help" object.
	 *
	 * @param array<mixed> $help
	 */
	private static function help(array $help) : string{
		return "help: " . self::count($help["asked"] ?? null) . " asked, " . self::count($help["ai"] ?? null) . " AI answers, " . self::count($help["local"] ?? null)
			. " local answers, " . self::count($help["none"] ?? null) . " no answer, " . self::count($help["steering"] ?? null) . " steering attempts";
	}

	/** A value of the digest that is not text is nothing. */
	private static function text(mixed $value) : string{
		return is_string($value) ? $value : "";
	}

	private static function count(mixed $value) : int{
		return is_int($value) && $value > 0 ? $value : 0;
	}

	/** @param array<mixed> $area */
	private static function rank(array $area) : int{
		$rank = array_search(self::text($area["severity"] ?? null), self::SEVERITIES, true);
		return $rank === false ? count(self::SEVERITIES) : $rank;
	}
}
