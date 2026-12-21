<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use RuntimeException;
use function array_filter;
use function array_map;
use function array_values;
use function explode;
use function file_get_contents;
use function hash;
use function implode;
use function in_array;
use function is_array;
use function is_bool;
use function is_int;
use function is_string;
use function json_decode;
use function json_encode;
use function preg_match;
use function str_contains;
use function strlen;
use function strval;
use function yaml_parse;
use const ARRAY_FILTER_USE_BOTH;
use const JSON_INVALID_UTF8_SUBSTITUTE;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;
use const JSON_UNESCAPED_UNICODE;

/**
 * What /ask's call tells the model and what it may answer, from the plugin's
 * resources/help folder: spec 041 section 11 and riftal-game's
 * feedback/docs/model-files.md, which give the layout built here.
 */
final class HelpModel{

	/** Help's own HTTP timeout, spec 041 section 10. */
	public const SECONDS = 8;

	/** Calls in flight at once. */
	public const IN_FLIGHT = 2;

	/** Help's share of the money in micro-dollars, spec 041 section 10: $1.50 a UTC day and $25 a UTC month. */
	public const DAY_MICRO_DOLLARS = 1500000;
	public const MONTH_MICRO_DOLLARS = 25000000;

	/** The only models a worker.yml may name. */
	private const MODELS = ["claude-haiku-5-5", "claude-sonnet-5-5"];

	private const EFFORTS = ["low", "medium", "high", "xhigh", "max"];

	/** The worlds help_turn.world holds. */
	private const WORLDS = ["pit", "plots", "lumber", "quarry"];

	public readonly string $model;
	public readonly int $maxTokens;
	public readonly string $effort;

	/** sha256 of the book's bytes, the version the plugin stores on a turn. */
	public readonly string $sha;

	/** The cached system block: rules, brief, then the book under its version. */
	public readonly string $system;

	/** @var array<string, mixed> the schema file with its entries closed to the book's ids */
	public readonly array $schema;

	/** @var list<string> the book's ids in its order */
	public readonly array $ids;

	private readonly int $fixedBytes;

	/** @var array<string, mixed> */
	private readonly array $numbers;

	/**
	 * @param string $resources the plugin's resources/help folder, inside its phar
	 * @param int $schemaTokens the allowance for what the API adds to a schema, as worker.yml gives feedback's reservation
	 */
	public function __construct(string $resources, private readonly int $schemaTokens){
		$file = static fn(string $name) : string => ($text = @file_get_contents("$resources/$name")) !== false && $text !== "" ? $text : throw new RuntimeException("help/$name is missing or empty");
		$numbers = yaml_parse($file("worker.yml"));
		$this->numbers = is_array($numbers) ? $numbers : throw new RuntimeException("help/worker.yml holds no settings");
		$model = $this->numbers["model"] ?? null;
		$fallback = $this->numbers["fallback"] ?? null;
		$effort = $this->numbers["effort"] ?? null;
		$tokens = $this->numbers["max_tokens"] ?? null;
		$this->model = is_string($model) && in_array($model, self::MODELS, true) ? $model : throw new RuntimeException("help/worker.yml names a model the worker refuses");
		if($fallback !== null && !in_array($fallback, self::MODELS, true)){
			throw new RuntimeException("help/worker.yml names a fallback the worker refuses");
		}
		$this->effort = is_string($effort) && in_array($effort, self::EFFORTS, true) ? $effort : throw new RuntimeException("help/worker.yml names an effort the API lacks");
		$this->maxTokens = is_int($tokens) && $tokens > 0 ? $tokens : throw new RuntimeException("help/worker.yml lacks max_tokens");

		$bytes = $file("book.yml");
		$this->sha = hash("sha256", $bytes);
		$entries = @yaml_parse($bytes);
		$entries = is_array($entries) && is_array($entries["entries"] ?? null) && $entries["entries"] !== [] ? $entries["entries"] : throw new RuntimeException("help/book.yml holds no entries");
		$lines = ["THE BOOK", "version: $this->sha"];
		$ids = [];
		foreach($entries as $id => $row){
			$fields = [(string) $id, ...self::texts($row, (string) $id)];
			if(array_filter($fields, static fn(string $field) : bool => str_contains($field, "|")) !== []){
				throw new RuntimeException("help/book.yml's $id holds a \"|\"");
			}
			$ids[] = (string) $id;
			$lines[] = implode(" | ", $fields);
		}
		$this->ids = $ids;

		$rules = $file("system.md") . "\n" . $file("brief.md");
		if(strlen($rules) > $this->number("bytes", "rules")){
			throw new RuntimeException("help/system.md and brief.md are larger than help/worker.yml allows");
		}
		$this->system = $rules . "\n" . implode("\n", $lines) . "\n";

		$schema = json_decode($file("schema.json"), true, flags: JSON_THROW_ON_ERROR);
		if(!is_array($schema) || ($schema["properties"]["entries"] ?? null) !== ["type" => "array", "items" => ["type" => "string"]]){
			throw new RuntimeException("help/schema.json's entries are not a list of plain texts");
		}
		$schema["properties"]["entries"]["items"]["enum"] = $ids;
		$this->schema = $schema;
		$this->fixedBytes = strlen($this->system) + strlen((string) json_encode($schema));
	}

	/** A number of help/worker.yml. */
	public function number(string ...$keys) : int{
		$value = $this->numbers;
		foreach($keys as $key){
			$value = is_array($value) ? $value[$key] ?? null : null;
		}
		return is_int($value) && $value > 0 ? $value : throw new RuntimeException("help/worker.yml lacks a number at " . implode(".", $keys));
	}

	/**
	 * The user message: the context keys help/worker.yml lists, each only with a
	 * value its rule allows, then the question. No key the plugin sent that is not
	 * listed, and no value of another kind, ever reaches the model.
	 *
	 * @param ?string $context help_claim's JSON, by column name
	 */
	public function message(?string $context, string $question) : string{
		$row = json_decode($context ?? "", true);
		$row = is_array($row) ? $row : [];
		$text = static fn(string $key, string $pattern) : ?string => is_string($row[$key] ?? null) && preg_match($pattern, $row[$key]) === 1 ? $row[$key] : null;
		$layer = $row["layer"] ?? null;
		$shown = array_values(array_filter([$row["shown_1"] ?? null, $row["shown_2"] ?? null], fn(mixed $id) : bool => is_string($id) && in_array($id, $this->ids, true)));
		$events = is_string($row["recent_events"] ?? null) ? explode(",", $row["recent_events"]) : [];
		$world = $row["world"] ?? null;
		$next = $row["next_rank"] ?? null;
		$facts = [
			"rank" => $text("rank_letter", '/\A[A-Z]\z/'),
			"layer" => is_int($layer) && $layer >= 1 && $layer <= 14 ? $layer : null,
			"world" => is_string($world) && in_array($world, self::WORLDS, true) ? $world : null,
			"language" => $text("client_language", '/\A[a-z]{2}_[A-Z]{2}\z/'),
			"build" => $text("build", '/\A[A-Za-z0-9._-]{1,64}\z/'),
			"last_entries" => $shown === [] ? null : $shown,
			"recent_events" => array_values(array_filter($events, fn(string $event) : bool => in_array($event, (array) ($this->numbers["recent_events"] ?? []), true))) ?: null,
			"pvp_here" => is_bool($row["pvp_here"] ?? null) ? $row["pvp_here"] : null,
			"next_rank" => is_string($next) && in_array($next, (array) ($this->numbers["next_rank"] ?? []), true) ? $next : null,
		];
		$listed = (array) ($this->numbers["context"] ?? []);
		$context = array_filter($facts, static fn(mixed $value, string $key) : bool => $value !== null && in_array($key, $listed, true), ARRAY_FILTER_USE_BOTH);
		return json_encode(["context" => (object) $context, "question" => $question],
			JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
	}

	/**
	 * The most a call with this message can cost, in micro-dollars, by feedback's
	 * rule: every byte a token written to the cache and every output token spent.
	 * Priced at Sonnet's rates for either model, since Haiku's are not confirmed
	 * and Sonnet's are never below them.
	 */
	public function reservation(string $message) : int{
		return Model::cost(0, $this->fixedBytes + strlen($message) + $this->schemaTokens, 0, $this->maxTokens);
	}

	/**
	 * The strings of an entry: its title, its text joined by a space, then its asks.
	 *
	 * @return list<string>
	 */
	private static function texts(mixed $row, string $id) : array{
		$row = is_array($row) ? $row : [];
		$title = $row["title"] ?? null;
		$text = $row["text"] ?? null;
		$asks = $row["asks"] ?? null;
		$strings = static fn(mixed $list) : bool => is_array($list) && $list !== [] && array_values($list) === array_values(array_filter($list, is_string(...)));
		if(!is_string($title) || !$strings($text) || !$strings($asks)){
			throw new RuntimeException("help/book.yml's $id lacks a title, text or asks");
		}
		return [$title, implode(" ", $text), ...array_map(strval(...), $asks)];
	}
}
