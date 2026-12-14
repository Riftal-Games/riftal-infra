<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Closure;
use function array_filter;
use function array_slice;
use function count;
use function gmdate;
use function microtime;
use function min;
use const INF;

/**
 * Stops calls after the errors of spec 040 section 7. Once its time is up it is
 * ready for every caller, so whoever makes the calls keeps to one while a
 * reason stands. That call is the probe, and its success closes the breaker.
 */
final class Breaker{

	/** Later than any clock, and before INF, which only a restart ends. */
	private const KEY_CHANGE = 1e15;

	private const FAILURES = 5;
	private const OF_LAST = 10;

	/** Seconds after failed calls. Each failed probe doubles the wait, since each costs its whole reservation. */
	private const FIRST_WAIT = 120;
	private const LONGEST_WAIT = 1800;

	public ?string $reason = null;

	private float $until = 0.0;

	private int $wait = self::FIRST_WAIT;

	/** @var list<bool> whether each of the last calls succeeded */
	private array $recent = [];

	/** @var Closure() : float */
	private readonly Closure $clock;

	/** @param ?Closure() : float $clock Unix time, the system's when null */
	public function __construct(?Closure $clock = null){
		$this->clock = $clock ?? static fn() : float => microtime(true);
	}

	/** An earlier end never replaces a later one, so a slow call cannot shorten what a worse error set. */
	public function open(string $reason, float $seconds) : void{
		$until = $seconds >= self::KEY_CHANGE ? $seconds : ($this->clock)() + $seconds;
		if($until > $this->until){
			$this->reason = $reason;
			$this->until = $until;
		}
	}

	public function openUntilKeyChange(string $reason) : void{
		$this->open($reason, self::KEY_CHANGE);
	}

	public function openUntilRestart(string $reason) : void{
		$this->open($reason, INF);
	}

	public function keyChanged() : void{
		if($this->until === self::KEY_CHANGE){
			$this->close();
		}
	}

	public function succeeded(bool $probe) : void{
		$this->note(true);
		if($probe && $this->ready()){
			$this->close();
		}
	}

	public function failed(bool $probe) : void{
		$this->note(false);
		if($probe || count($this->recent) - count(array_filter($this->recent)) >= self::FAILURES){
			$this->open("api_errors", $this->wait);
			$this->wait = min(2 * $this->wait, self::LONGEST_WAIT);
			$this->recent = [];
		}
	}

	/** Whether a call may be made, a probe included. */
	public function ready() : bool{
		return $this->until <= ($this->clock)();
	}

	/** When it lets a probe through, or null when closed or when no clock ends it. */
	public function until() : ?string{
		return $this->reason === null || $this->until >= self::KEY_CHANGE ? null : gmdate("Y-m-d H:i:s", (int) $this->until);
	}

	private function note(bool $success) : void{
		$this->recent = array_slice([...$this->recent, $success], -self::OF_LAST);
	}

	private function close() : void{
		$this->reason = null;
		$this->until = 0.0;
		$this->wait = self::FIRST_WAIT;
		$this->recent = [];
	}
}
