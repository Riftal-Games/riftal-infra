<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use function clearstatcache;
use function file_get_contents;
use function is_executable;
use function preg_match;
use function stat;
use function trim;

/** A secret of the secrets folder, read again from its file so that replacing or emptying the file is the switch. */
final class KeyFile{

	/** The one key tests use, and the only one ever sent to an address that is not Anthropic's. */
	public const TEST_KEY = "sk-ant-fake-test-value";

	/** The value, or null when the file is absent, empty or holds anything but one run of printable characters. */
	public ?string $key = null;

	private ?string $seen = null;

	/** @param string $what how the log names the secret, "key" or "webhook" */
	public function __construct(private readonly string $folder, private readonly Log $log, private readonly string $file = "anthropic_api_key", private readonly string $what = "key"){}

	/** Whether the file was replaced, filled, emptied or removed since the last call. The first call always says so. */
	public function read() : bool{
		clearstatcache();
		$path = "$this->folder/$this->file";
		// PHP calls a file in a closed folder absent, so a wrong owner would look like no key yet.
		$open = is_executable($this->folder);
		$stat = $open ? @stat($path) : false;
		$value = $stat === false ? "" : trim((string) @file_get_contents($path));
		$seen = $open ? ($stat === false ? "absent" : "{$stat["ino"]} {$stat["mtime"]} $value") : "closed";
		if($seen === $this->seen){
			return false;
		}
		$this->seen = $seen;
		$this->key = preg_match('/\A[\x21-\x7e]+\z/', $value) === 1 ? $value : null;
		$this->log->write(match(true){
			!$open => "the secrets folder cannot be entered: it must be mounted, mode 0700 and owned by 1000:1000 as the container sees it",
			$this->key !== null => "$this->what read",
			$value === "" => "no $this->what",
			default => "the $this->what file holds no usable $this->what",
		});
		return true;
	}
}
