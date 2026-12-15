<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Closure;
use Fiber;
use RuntimeException;
use Throwable;
use function count;
use function floor;
use function is_array;
use function json_decode;
use function json_encode;
use function hrtime;
use function in_array;
use function max;
use function microtime;
use function preg_match;
use const JSON_THROW_ON_ERROR;

/**
 * What the worker tells Nasir, whether or not it has an API key: the alert for
 * safety records (spec 040 section 5), every saved item in full and the
 * removal of the messages of items that are gone, the probe that says the
 * alert can go out, and the daily digest (section 14). Each runs in a fiber,
 * so a slow or failing Discord holds up no turn and no heartbeat.
 */
final class Alerts{

	/** Seconds between two posts of the alert, between a failed task and its retry, and between probes. */
	private const SPACING = 120.0;
	private const RETRY = 30.0;
	private const PROBE = 300.0;
	private const DAY = 86400.0;

	/** Between two item posts, which leaves Discord's limit room for the alert, between two deletes, and between two looks at an empty list of stale messages. */
	private const PACE = 5.0;

	/** Between two looks at the list of items due. */
	private const POSTS_LOOK = 2.0;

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

	/** The item whose post Discord refused as a message that cannot be shown, and the revision of it: the fixed line goes out for it next. */
	private ?string $refused = null;

	/** Whether a task of this pass found the database busy or away. */
	private bool $stuck = false;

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
	 * @param array<string, string> $questions the wording of every question, for the items posted
	 */
	public function __construct(private readonly Database $database, private readonly Webhook $webhook, private readonly Log $log, private readonly float $scale = 1.0, ?Closure $clock = null, ?Closure $wall = null,
		private readonly array $questions = []){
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
			$this->stuck = false;
			foreach(["alert" => $this->alert(...), "post" => $this->post(...), "remove" => $this->remove(...), "probe" => $this->probe(...), "digest" => $this->digest(...)] as $name => $task){
				// A database that held up one task would hold up each of the others for as long, and a reply that waits has only so long.
				if(!isset($this->running[$name]) && $now >= ($this->due[$name] ?? 0) && !($this->stuck && $name !== "probe")){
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

	/** Whether an item is being posted, which a stop waits for so that it does not fall between the post and its stamp. */
	public function busy() : bool{
		return isset($this->running["post"]);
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
				$this->stuck = $this->stuck || $e instanceof DatabaseBusy;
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
		$count = count($records);
		$body = json_encode(["content" => "SAFETY: " . ($count === 1 ? "1 report needs" : "$count reports need") . " a person now. The words are posted in this channel. If they are not, run the report.",
			"allowed_mentions" => ["parse" => []]], JSON_THROW_ON_ERROR);
		// Without wait=true a message Discord does not save still answers with success.
		$answer = $this->webhook->send("POST", "?wait=true", $body);
		if(!$answer->taken()){
			$this->fail("alert", "not taken");
			// The wait is Discord's own seconds, and after() divides what it is given by the scale.
			$this->after("alert", max(self::RETRY, $answer->wait * $this->scale()));
			return;
		}
		$this->succeed("alert");
		$this->after("alert", self::SPACING);
		$this->untilBusyEnds(fn() => $this->database->call("feedback_alert_sent", [$items]));
	}

	/**
	 * Posts the item that is due in full. The one that cannot be built, and the
	 * one Discord refuses for itself, go out as a fixed line, so that none holds
	 * up the next.
	 */
	private function post() : void{
		/** @var ?string $json */
		[$json] = $this->database->call("feedback_post_next", [], 1);
		$item = $json === null ? null : json_decode($json, true);
		if(!is_array($item)){
			$this->succeed("post");
			$this->after("post", self::POSTS_LOOK);
			return;
		}
		$safety = ($item["source"] ?? null) === "safety";
		$id = (string) ($item["id"] ?? "");
		$revision = (int) ($item["revision"] ?? 0);
		$key = "$id/$revision";
		$fixed = $this->refused === $key;
		try{
			$post = $fixed ? Item::fixed($safety) : Item::post($item, $this->questions);
		}catch(Throwable $e){
			$this->log->write("an item could not be built", ["error" => Log::where($e)]);
			$fixed = true;
			$post = Item::fixed($safety);
		}
		$answer = $this->webhook->send("POST", "?wait=true", $post->json, $post->file);
		if(!$answer->taken()){
			$other = $answer->status >= 400 && $answer->status < 500 && !in_array($answer->status, [401, 403, 404, 429], true);
			if($other && !$fixed){
				$this->refused = $key;
				$this->log->write("an item was refused by Discord and goes out as a fixed line");
				$this->after("post", self::PACE);
				return;
			}
			if(!$other){
				$this->fail("post", "not taken");
				$this->after("post", max(self::RETRY, $answer->wait * $this->scale()));
				return;
			}
			$this->log->write("the fixed line of an item was refused by Discord");
		}elseif($answer->id === null){
			$this->log->write("the answer to a post held no message id");
		}
		$this->succeed("post");
		$this->refused = null;
		$this->after("post", self::PACE);
		$this->untilBusyEnds(fn() => $this->database->call("feedback_post_sent", [$id, $revision, $answer->id]));
	}

	/** Deletes the message of an item that is gone or changed, and forgets it once it is gone. */
	private function remove() : void{
		/** @var ?string $message */
		[$message] = $this->database->call("feedback_post_stale", [], 1);
		if($message === null){
			$this->succeed("remove");
			$this->after("remove", self::PACE);
			return;
		}
		if(preg_match('/\A\d{1,20}\z/', (string) $message) !== 1){
			throw new RuntimeException("a stale message id is not a number");
		}
		$answer = $this->webhook->send("DELETE", "/messages/$message");
		// 10008 is Discord's code for a message that is not there, so it is as good as deleted.
		if(!$answer->taken() && !($answer->status === 404 && $answer->code === 10008)){
			$this->fail("remove", "not deleted");
			$this->after("remove", max(self::RETRY, $answer->wait * $this->scale()));
			return;
		}
		$this->succeed("remove");
		$this->after("remove", self::PACE);
		$this->untilBusyEnds(fn() => $this->database->call("feedback_post_gone", [$message]));
	}

	/** Repeats $call each second while the database is busy, since what it stamps cannot be asked of Discord again. */
	private function untilBusyEnds(Closure $call) : void{
		while(true){
			try{
				$call();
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
		if($this->webhook->send("GET")->taken()){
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
		$answer = $this->webhook->send("POST", "?wait=true", Digest::body((string) $digest, $hours));
		if(!$answer->taken()){
			$this->fail("digest", "not taken");
			$this->after("digest", max(self::RETRY, $answer->wait * $this->scale()));
			return;
		}
		$this->succeed("digest");
		$this->digested($day, $read);
		$this->log->write("digest posted");
	}
}
