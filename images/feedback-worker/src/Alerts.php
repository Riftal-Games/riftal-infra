<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Closure;
use Fiber;
use Throwable;
use function count;
use function is_array;
use function json_decode;
use function json_encode;
use function max;
use function hrtime;
use const JSON_THROW_ON_ERROR;

/**
 * What the worker tells Nasir, whether or not it has an API key: the alert for
 * safety records (spec 040 section 5) and the probe that says the alert can go
 * out. Each runs in a fiber, so a slow or failing Discord holds up no turn and
 * no heartbeat.
 */
final class Alerts{

	/** Seconds between two posts of the alert, between a failed task and its retry, and between probes. */
	private const SPACING = 120.0;
	private const RETRY = 30.0;
	private const PROBE = 300.0;

	/** Whether a probe has passed that no heartbeat has carried to the database yet. */
	public bool $probed = false;

	/** @var array<string, Fiber<void, void, void, void>> */
	private array $running = [];

	/** @var array<string, float> when each task runs next */
	private array $due = [];

	/** @var array<string, true> the tasks whose failure the log has said */
	private array $failing = [];

	/** @var Closure() : float */
	private readonly Closure $clock;

	/** @param float $scale divides every spacing, and only the canary webhook allows more than 1 */
	public function __construct(private readonly Database $database, private readonly Webhook $webhook, private readonly Log $log, private readonly float $scale = 1.0, ?Closure $clock = null){
		// Monotonic, so that a clock set back cannot put an alert off.
		$this->clock = $clock ?? static fn() : float => hrtime(true) / 1e9;
	}

	/** One pass: reads the webhook file, starts what is due and moves the posts on. */
	public function step(bool $running) : void{
		$now = ($this->clock)();
		if($running && $now >= ($this->due["file"] ?? 0)){
			$this->due["file"] = $now + 60;
			$this->webhook->refresh();
		}
		if($running && $this->webhook->ready()){
			foreach(["alert" => $this->alert(...), "probe" => $this->probe(...)] as $name => $task){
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
		[$items] = $this->database->call("feedback_alert_next", [], 1);
		$records = $items === null ? null : json_decode($items, true);
		if(!is_array($records) || $records === []){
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
}
