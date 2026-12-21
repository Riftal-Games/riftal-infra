<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use function array_is_list;
use function array_key_exists;
use function count;
use function in_array;
use function is_array;
use function is_string;
use function json_decode;
use function preg_match;

/**
 * A model's reply to an /ask question, checked again against the book as spec
 * 041 section 11 asks. A safety flag stands whatever else is broken, and every
 * other reply is whole or is no reply.
 */
final class HelpReply{

	private const SAFETY = ["none", "distress", "harm_by_other"];

	/**
	 * @param string $status none, with no entries, for a flagged reply or one with personal details, whatever else it said
	 * @param list<string> $entries
	 */
	private function __construct(
		public readonly string $status,
		public readonly array $entries,
		public readonly string $language,
		public readonly bool $personal,
		public readonly string $safety,
		public readonly bool $injection
	){}

	public function flagged() : bool{
		return $this->safety !== "none";
	}

	/**
	 * Null for a reply that is no JSON object or has no safety field, and for an
	 * unflagged one whose status, ids or count the book does not allow. Any other
	 * safety value than the schema's may be a sign of danger in other words, so it
	 * counts as a flag.
	 *
	 * @param list<string> $ids the book's ids
	 */
	public static function read(string $text, array $ids) : ?self{
		$reply = json_decode($text, true);
		if(!is_array($reply) || !array_key_exists("safety", $reply)){
			return null;
		}
		$safety = in_array($reply["safety"], self::SAFETY, true) ? $reply["safety"] : "harm_by_other";
		$language = is_string($reply["language"] ?? null) && preg_match('/\A[a-z]{2}\z/', $reply["language"]) === 1 ? $reply["language"] : "un";
		$personal = ($reply["personal_details"] ?? null) === true;
		$injection = ($reply["injection"] ?? null) === true;
		if($safety !== "none" || $personal){
			return new self("none", [], $language, $personal, $safety, $injection);
		}
		$entries = $reply["entries"] ?? null;
		$status = $reply["status"] ?? null;
		if(($reply["personal_details"] ?? null) !== false || !is_array($entries) || !array_is_list($entries) || !is_string($status)){
			return null;
		}
		$seen = [];
		foreach($entries as $id){
			if(!is_string($id) || !in_array($id, $ids, true) || in_array($id, $seen, true)){
				return null;
			}
			$seen[] = $id;
		}
		$fits = match($status){
			"answer" => count($seen) === 1 || count($seen) === 2,
			"partial" => count($seen) === 1,
			"none" => $seen === [],
			default => false,
		};
		return $fits ? new self($status, $seen, $language, false, "none", $injection) : null;
	}
}
