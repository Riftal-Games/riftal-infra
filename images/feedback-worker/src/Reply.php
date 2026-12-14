<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use function array_diff_key;
use function array_key_exists;
use function in_array;
use function is_array;
use function is_bool;
use function is_string;
use function json_decode;
use function preg_match;
use function preg_replace;
use function strtr;
use function substr;
use function trim;

/** A model's reply, checked again against the schema and made safe to store. A field that fails is null. */
final class Reply{

	private const DASHES_AND_QUOTES = ["\u{2018}" => "'", "\u{2019}" => "'", "\u{201c}" => '"', "\u{201d}" => '"', "\u{2013}" => "-", "\u{2014}" => "-", "\u{2026}" => "..."];

	private const LINK = '~[a-z][a-z0-9+.-]*://\S*|\bwww\.\S*|\b(?:[a-z0-9-]+\.)+(?:[a-z]{2,}/\S*|(?:com|net|org|gg|io|me|co|xyz|app|dev|link|ly|tv|tk)\b)~i';

	/** @param array<string, string|int|null> $fields by their names in the schema, a boolean as 0 or 1 */
	private function __construct(public readonly array $fields, public readonly bool $whole, public readonly bool $unknownSafety){}

	/**
	 * Null for a reply to save as plain text: one that is no JSON object or has
	 * no safety field. Any other safety value than the schema's may be a sign of
	 * danger in other words, so it counts as a flag, and a flag is kept whatever
	 * else in the reply is broken.
	 *
	 * @param array<string, mixed> $schema
	 */
	public static function read(string $text, array $schema) : ?self{
		$reply = json_decode($text, true);
		if(!is_array($reply) || !array_key_exists("safety", $reply)){
			return null;
		}
		$whole = array_diff_key($reply, $schema["properties"]) === [];
		$fields = [];
		foreach($schema["properties"] as $name => $rule){
			$value = $reply[$name] ?? null;
			$valid = $rule["type"] === "boolean" ? is_bool($value) : is_string($value) && in_array($value, $rule["enum"] ?? [$value], true);
			$fields[$name] = !$valid ? null : (is_bool($value) ? (int) $value : $value);
			$whole = $whole && $valid;
		}
		$unknownSafety = $fields["safety"] === null;
		$fields["safety"] ??= "harm_by_other";
		if($fields["safety"] !== "none"){
			$fields = ["verdict" => "accept", "ask" => "NONE", "severity" => "critical"] + $fields;
		}
		$fields["summary"] = self::clean((string) $fields["summary"]);
		$fields["language"] = preg_match('/\A[a-z]{2}\z/', (string) $fields["language"]) === 1 ? $fields["language"] : "un";
		return new self($fields, $whole, $unknownSafety);
	}

	/** At most 200 printable ASCII characters with no link, mention or code mark. */
	public static function clean(string $summary) : string{
		$text = (string) preg_replace('/[\x00-\x1f\x7f]+/', " ", strtr($summary, self::DASHES_AND_QUOTES));
		// Before the links, so that no mark inside one hides it.
		$text = (string) preg_replace('/[^\x20-\x7e]|[@`]/', "", $text);
		$text = (string) preg_replace(self::LINK, "[link]", $text);
		return trim(substr((string) preg_replace('/ {2,}/', " ", $text), 0, 200));
	}
}
