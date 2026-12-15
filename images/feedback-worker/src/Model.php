<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Anthropic\Messages\Message;
use RuntimeException;
use Throwable;
use function array_flip;
use function array_intersect_key;
use function array_map;
use function array_sum;
use function file_get_contents;
use function implode;
use function intdiv;
use function is_array;
use function is_int;
use function is_string;
use function json_decode;
use function json_encode;
use function max;
use function min;
use function strlen;
use function yaml_parse;
use const JSON_INVALID_UTF8_SUBSTITUTE;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;
use const JSON_UNESCAPED_UNICODE;

/** What the model is told and what a call costs, from the files riftal-game's feedback/docs/model-files.md lists. */
final class Model{

	public const NAME = "claude-sonnet-5-5";
	public const MAX_TOKENS = 2048;

	/** Every context key of spec 040 section 6. Anything else a row holds stays here. */
	private const CONTEXT = ["rank", "layer", "world", "device", "input", "version", "build", "language", "session", "utc", "recent_events"];

	/** The most one INT UNSIGNED column of feedback_attempt holds. */
	private const MOST_TOKENS = 4294967295;

	public readonly string $system;

	/** @var array<string, mixed> */
	public readonly array $schema;

	private readonly int $fixedBytes;

	private readonly mixed $numbers;

	/** @var array<string, string> a question's code and its wording, from the plugin's questions.yml */
	private readonly array $questions;

	/** @param string $resources the plugin's resources folder, inside its phar */
	public function __construct(string $resources){
		$file = static function(string $name) use ($resources) : string{
			$text = file_get_contents("$resources/$name");
			return is_string($text) && $text !== "" ? $text : throw new RuntimeException("$name is missing or empty");
		};
		$this->numbers = yaml_parse($file("worker.yml"));
		$questions = [];
		foreach((array) yaml_parse($file("questions.yml")) as $code => $question){
			if(is_string($code) && is_array($question) && is_string($question["text"] ?? null)){
				$questions[$code] = $question["text"];
			}
		}
		$this->questions = $questions !== [] ? $questions : throw new RuntimeException("questions.yml holds no question");
		$this->system = implode("\n", array_map($file, ["prompt/system.md", "prompt/questions.md", "prompt/brief.md"]));
		$schema = $file("schema.json");
		if(strlen($this->system) > $this->number("bytes", "system") || strlen($schema) > $this->number("bytes", "schema")){
			throw new RuntimeException("the system text or the schema is larger than worker.yml allows");
		}
		$this->schema = (array) json_decode($schema, true, flags: JSON_THROW_ON_ERROR);
		$this->fixedBytes = strlen($this->system) + strlen($schema);
	}

	/** @return array<string, string> a question's code and its wording, with {event} where the plugin puts a recent event */
	public function questions() : array{
		return $this->questions;
	}

	/** A number of worker.yml. */
	public function number(string ...$keys) : int{
		$value = $this->numbers;
		foreach($keys as $key){
			$value = is_array($value) ? $value[$key] ?? null : null;
		}
		return is_int($value) && $value > 0 ? $value : throw new RuntimeException("worker.yml lacks a number at " . implode(".", $keys));
	}

	/** @param list<array{asked: ?string, player_text: string}> $turns oldest first */
	public function message(?string $context, array $turns) : string{
		$facts = json_decode($context ?? "", true);
		return json_encode([
			"context" => (object) array_intersect_key(is_array($facts) ? $facts : [], array_flip(self::CONTEXT)),
			"turns" => $turns,
		], JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
	}

	/**
	 * The most a call with this message can cost, in micro-dollars: every byte
	 * a token written to the cache, and every output token spent.
	 */
	public function reservation(string $message) : int{
		return self::cost(0, $this->fixedBytes + strlen($message) + $this->number("schema_tokens"), 0, self::MAX_TOKENS);
	}

	/** Micro-dollars, rounded up, at $2, $2.50, $0.10 and $10 for a million tokens. */
	public static function cost(int $input, int $cacheWrite, int $cacheRead, int $output) : int{
		return intdiv(20 * $input + 25 * $cacheWrite + $cacheRead + 100 * $output + 9, 10);
	}

	/**
	 * A reply's tokens in the order cost() takes them. Null when they cannot be
	 * the count of a real call, which is then charged its whole reservation.
	 *
	 * @return array{int, int, int, int}|null
	 */
	public static function tokens(Message $message) : ?array{
		// Reading a count the reply lacks throws, since the SDK leaves the property unset.
		try{
			$usage = $message->usage;
			$tokens = [$usage->inputTokens, $usage->cacheCreationInputTokens ?? 0, $usage->cacheReadInputTokens ?? 0, $usage->outputTokens];
		}catch(Throwable){
			return null;
		}
		return min($tokens) < 0 || max($tokens) > self::MOST_TOKENS || array_sum($tokens) === $tokens[3] ? null : $tokens;
	}
}
