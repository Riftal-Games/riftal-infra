<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Closure;
use Fiber;
use Throwable;
use function count;
use function floor;
use function is_array;
use function json_decode;
use function json_encode;
use function hrtime;
use function max;
use function microtime;
use const JSON_THROW_ON_ERROR;

/**
 * What the worker tells Nasir, whether or not it has an API key: the alert for
 * safety records (spec 040 section 5), the probe that says the alert can go
 * out, and the daily digest (section 14). Each runs in a fiber, so a slow or
 * failing Discord holds up no turn and no heartbeat.
 */
final class Alerts{

	/** Seconds between two posts of the alert, between a failed task and its retry, and between probes. */
	private const SPACING = 120.0;
	private const RETRY = 30.0;
	private const PROBE = 300.0;
	private const DAY = 86400.0;

	/** When the digest goes out, in seconds after midnight UTC. */
	private const DIGEST_AT = 8 * 3600.0;

	/** Whether a probe has passed that no heartbeat has carried to the database yet. */
	public bool $probed = false;

	/** @var array<string, Fiber<void, void, void, void>> */
	private array $running = [];

	/** @var array<string, float> when each task runs next */
	private array $due = [];

	/** @var array<string, true> the tasks whose failure the log has said */
	private array $failing = [];

	/** The latest day whose digest is posted, null until the first look. */
	private ?int $digested = null;

	/** When the data of the last digest was read, Unix time, null until one is posted. */
	private ?float $digestedAt = null;

	/** Whether safety records wait for an alert, which the digest never goes before. */
	private bool $alerting = false;

	/** @var Closure() : float */
	private readonly Closure $clock;

	/** @var Closure() : float */
	private readonly Closure $wall;

	/**
	 * @param float $scale divides every spacing, and only the canary webhook allows more than 1
	 * @param ?Closure() : float $clock seconds from any start, monotonic by default, for every spacing
	 * @param ?Closure() : float $wall Unix time, for the day of the digest
	 */
	public function __construct(private readonly Database $database, private readonly Webhook $webhook, private readonly Log $log, private readonly float $scale = 1.0, ?Closure $clock = null, ?Closure $wall = null){
		// Monotonic, so that a clock set back cannot put an alert off.
		$this->clock = $clock ?? static fn() : float => hrtime(true) / 1e9;
		$this->wall = $wall ?? static fn() : float => microtime(true);
	}

	/** One pass: reads the webhook file, starts what is due and moves the posts on. */
	public function step(bool $running) : void{
		$now = ($this->clock)();
		if($running && $now >= ($this->due["file"] ?? 0)){
			$this->due["file"] = $now + 60;
			if($this->webhook->refresh()){
				// A pass that was read from another address, or from none, says nothing of this one, and the new one is read at once.
				$this->probed = false;
				$this->due["probe"] = 0;
			}
		}
		if($running && $this->webhook->ready()){
			foreach(["alert" => $this->alert(...), "probe" => $this->probe(...), "digest" => $this->digest(...)] as $name => $task){
				if(!isset($this->running[$name]) && $now >= ($this->due[$name] ?? 0)){
					$this->running[$name] = new Fiber($this->guarded($name, $task));
					$this->running[$name]->start();
				}
			}
		}
		$this->webhook->tick();
		foreach($this->running as $name => $fiber){
			if(!$fiber->isTerminated()){
				$fiber->resume();
			}
			if($fiber->isTerminated()){
				unset($this->running[$name]);
			}
			$this->webhook->tick();
		}
	}

	/** The day a time belongs to, which turns over at DIGEST_AT. */
	public function day(float $time) : int{
		$scale = $this->scale();
		return (int) floor(($time - self::DIGEST_AT / $scale) / (self::DAY / $scale));
	}

	/** The day whose digest is due, or null when it is posted. The first look counts the day it is made in as posted, so a start posts none. */
	public function digestDue() : ?int{
		$day = $this->day(($this->wall)());
		$this->digested ??= $day;
		return $day > $this->digested ? $day : null;
	}

	public function digested(int $day, ?float $read = null) : void{
		$this->digested = max($this->digested ?? $day, $day);
		$this->digestedAt = $read ?? $this->digestedAt;
	}

	/**
	 * The hours a digest read at $at covers: since the last one, rounded up, so
	 * that a late post or a restart loses none, and 48 for the first after a start.
	 */
	public function hours(float $at) : int{
		if($this->digestedAt === null){
			return 48;
		}
		return max(1, (int) ceil(($at - $this->digestedAt) * $this->scale() / 3600));
	}

	private function scale() : float{
		return $this->webhook->isTest() ? max(1.0, $this->scale) : 1.0;
	}

	private function after(string $name, float $seconds) : void{
		$this->due[$name] = max($this->due[$name] ?? 0, ($this->clock)() + $seconds / $this->scale());
	}

	/** A task that throws is tried again after the failure spacing, and its failure is logged once. */
	private function guarded(string $name, Closure $task) : Closure{
		return function() use ($name, $task) : void{
			try{
				$task();
			}catch(Throwable $e){
				$this->fail($name, Log::where($e));
				$this->after($name, self::RETRY);
			}
		};
	}

	private function fail(string $name, string $error) : void{
		if(!isset($this->failing[$name])){
			$this->failing[$name] = true;
			$this->log->write("$name failed", ["error" => $error]);
		}
	}

	private function succeed(string $name) : void{
		if(isset($this->failing[$name])){
			unset($this->failing[$name]);
			$this->log->write("$name works again");
		}
	}

	/**
	 * Posts one fixed line for the safety records with words no alert covers,
	 * and only once Discord has taken it gives the list back whole. A worker
	 * that dies between the two posts again, since a second alert is better
	 * than none.
	 */
	private function alert() : void{
		/** @var ?string $items */
		// A read that fails leaves the digest held back, since the records it did not see may be waiting.
		$this->alerting = true;
		[$items] = $this->database->call("feedback_alert_next", [], 1);
		$records = $items === null ? null : json_decode($items, true);
		if(!is_array($records) || $records === []){
			$this->alerting = false;
			$this->succeed("alert");
			$this->after("alert", 1);
			return;
		}
		$body = json_encode(["content" => "Riftal: " . count($records) . " feedback items need a person. Run the report.", "allowed_mentions" => ["parse" => []]], JSON_THROW_ON_ERROR);
		[$taken, $wait] = $this->webhook->send($body);
		if(!$taken){
			$this->fail("alert", "not taken");
			// $wait is Discord's own seconds, and after() divides what it is given by the scale.
			$this->after("alert", max(self::RETRY, $wait * $this->scale()));
			return;
		}
		$this->succeed("alert");
		$this->after("alert", self::SPACING);
		while(true){
			try{
				$this->database->call("feedback_alert_sent", [$items]);
				return;
			}catch(DatabaseBusy){
				$until = ($this->clock)() + 1;
				while(($this->clock)() < $until){
					Fiber::suspend();
				}
			}
		}
	}

	/** Reads the webhook without posting. The next heartbeat carries a pass to the database. */
	private function probe() : void{
		[$passed] = $this->webhook->send(null);
		if($passed){
			$this->probed = true;
			$this->succeed("probe");
			$this->after("probe", self::PROBE);
			return;
		}
		$this->probed = false;
		$this->fail("probe", "not read");
		$this->after("probe", self::RETRY);
	}

	/** Posts the digest of a day that has none, once the alerts have gone out. */
	private function digest() : void{
		$day = $this->digestDue();
		if($day === null || $this->alerting || ($this->running["alert"] ?? null)?->isTerminated() === false){
			$this->after("digest", 1);
			return;
		}
		$read = ($this->wall)();
		$hours = $this->hours($read);
		[$digest] = $this->database->call("feedback_digest", [$hours, 10], 1);
		[$taken, $wait] = $this->webhook->send(Digest::body((string) $digest, $hours));
		if(!$taken){
			$this->fail("digest", "not taken");
			$this->after("digest", max(self::RETRY, $wait * $this->scale()));
			return;
		}
		$this->succeed("digest");
		$this->digested($day, $read);
		$this->log->write("digest posted");
	}
}
