<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Throwable;
use function array_flip;
use function array_intersect_key;
use function basename;
use function fwrite;
use function gmdate;
use function json_encode;
use function preg_replace;
use const JSON_INVALID_UTF8_SUBSTITUTE;
use const JSON_UNESCAPED_SLASHES;
use const STDOUT;

/** One JSON line per event, holding the fields of spec 040 section 13 and no other. */
final class Log{

	private const FIELDS = ["turn", "error", "request", "ms", "input", "cache_write", "cache_read", "output"];

	/** @param resource $stream */
	public function __construct(private $stream = STDOUT){}

	/** @param array<string, string|int|null> $fields */
	public function write(string $status, array $fields = []) : void{
		$line = ["at" => gmdate("Y-m-d\\TH:i:s\\Z"), "status" => $status] + array_intersect_key($fields, array_flip(self::FIELDS));
		fwrite($this->stream, self::redact((string) json_encode($line, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE)) . "\n");
	}

	public static function redact(string $text) : string{
		return (string) preg_replace(['/sk-ant-[\w-]*/', '~https?://[^\s"]*webhook[^\s"]*~i'], "[redacted]", $text);
	}

	/** Where an exception came from, since its text can quote a header, a row or a typed word. */
	public static function where(Throwable $e) : string{
		return $e::class . " " . basename($e->getFile()) . ":" . $e->getLine();
	}
}
