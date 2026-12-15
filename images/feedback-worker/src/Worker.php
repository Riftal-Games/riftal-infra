<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Anthropic\Client;
use Anthropic\ContractSpendLimitReachedException;
use Anthropic\Core\Exceptions\APIException;
use Anthropic\Core\Exceptions\APIStatusException;
use Anthropic\EnforcedSpendLimitReachedException;
use Closure;
use Fiber;
use mysqli_sql_exception;
use Throwable;
use function array_filter;
use function array_key_last;
use function array_map;
use function array_values;
use function count;
use function hrtime;
use function implode;
use function in_array;
use function intdiv;
use function microtime;
use function preg_replace;
use function rtrim;
use function strrchr;
use function substr;
use function usleep;

/**
 * The loop of spec 040 section 3: each claimed turn is a fiber that reserves
 * its cost, asks the model once, settles and writes the answer. The database
 * ends whatever this process leaves unfinished.
 */
final class Worker{

	public const API = "https://api.anthropic.com";

	/** Error types that stay until the key or its account changes. */
	private const KEY_ERRORS = ["authentication_error", "billing_error", "permission_error", "not_found_error"];

	private readonly Transport $transport;
	private readonly Breaker $breaker;
	private ?Client $client = null;

	/** @var list<Fiber<void, void, void, void>> */
	private array $calls = [];

	/** @var array<string, float> when each timed task runs next */
	private array $due = [];

	private ?float $stopAt = null;

	/** @var array<string, true> turns whose safety flag the database has not taken yet */
	private array $flagged = [];

	/** @param int $stopSeconds how long calls in flight and their answers have left after a stop */
	public function __construct(
		private readonly Model $model,
		private readonly Database $database,
		private readonly KeyFile $key,
		private readonly Log $log,
		private readonly Alerts $alerts,
		private readonly string $baseUrl,
		private readonly int $stopSeconds
	){
		$this->transport = new Transport($model->number("seconds", "http_timeout"));
		$this->breaker = new Breaker();
	}

	/** Counted from before the statement it came during, or from now when none was running. */
	public function stop() : void{
		$this->stopAt ??= $this->database->listened + $this->stopSeconds;
		$this->database->hurry($this->stopAt);
	}

	public function run() : void{
		$this->log->write("started");
		// An item whose post is out finishes inside the stop time, so that a stop does not fall between its post and its stamp.
		while($this->stopAt === null || ($this->calls !== [] || $this->alerts->busy()) && microtime(true) < $this->stopAt){
			$this->database->listen();
			$this->every("key", 60, $this->readKey(...));
			// The first one a stuck database holds up ends them for this pass, or the replies that wait would time out.
			$this->every("sweep", 5, fn() => $this->database->call("feedback_sweep", [$this->model->number("seconds", "turn_sweep"), $this->model->number("seconds", "question_sweep")]))
				&& $this->every("purge", 3600, fn() => $this->database->call("feedback_purge", [$this->model->number("purge_days")]))
				&& $this->every("heartbeat", 5, $this->heartbeat(...))
				&& $this->every("claim", 0.25, $this->claim(...));
			// Before the alerts, whose own database call can hold the pass up for as long as a task above did.
			$this->transport->tick();
			$this->alerts->step($this->stopAt === null);
			$this->calls = array_values(array_filter($this->calls, static fn(Fiber $call) : bool => !$call->isTerminated()));
			$this->transport->tick();
			foreach($this->calls as $call){
				$call->resume();
				$this->transport->tick();
			}
			usleep(20_000);
		}
		foreach($this->flagged as $turn => $_){
			$this->log->write("a safety flag was lost at a stop", ["turn" => (string) $turn]);
		}
		// New texts are saved plain at once, not after the heartbeat has aged.
		$this->every("last heartbeat", 0, $this->heartbeat(...));
		$this->log->write("stopped");
	}

	/** Runs $task when it is due, again after 5 seconds when it failed. False when the database was stuck or away. Timed by a clock that cannot be set back. */
	private function every(string $name, float $seconds, Closure $task) : bool{
		$now = hrtime(true) / 1e9;
		if($now < ($this->due[$name] ?? 0)){
			return true;
		}
		$this->due[$name] = $now + $seconds;
		try{
			$task();
		}catch(DatabaseBusy | mysqli_sql_exception $e){
			$this->due[$name] = hrtime(true) / 1e9 + 5;
			$this->log->write("$name failed", ["error" => "mysql {$e->getCode()}"]);
			return !$e instanceof DatabaseBusy;
		}
		return true;
	}

	private function readKey() : void{
		if(!$this->key->read()){
			return;
		}
		$this->breaker->keyChanged();
		$this->client = null;
		if($this->key->key === null){
			return;
		}
		if(rtrim($this->baseUrl, "/") !== self::API && $this->key->key !== KeyFile::TEST_KEY){
			$this->log->write("the key is not sent to another address than the API's");
			return;
		}
		$this->client = new Client(apiKey: $this->key->key, baseUrl: $this->baseUrl,
			requestOptions: ["transporter" => $this->transport, "maxRetries" => 0], openTelemetry: false);
	}

	private function heartbeat() : void{
		$ready = $this->stopAt === null && $this->client !== null && $this->breaker->ready();
		$probed = $this->alerts->probed;
		$this->database->call("feedback_heartbeat", [(int) $ready, $this->breaker->reason, $this->breaker->until(), (int) $probed]);
		// Only a pass this heartbeat carried is cleared, since the call can fail and a probe is not made again for minutes.
		$this->alerts->probed = $this->alerts->probed && !$probed;
	}

	private function claim() : void{
		while($this->stopAt === null && $this->client !== null && $this->breaker->ready()){
			$probe = $this->breaker->reason !== null;
			if(count($this->calls) >= ($probe ? 1 : $this->model->number("calls", "in_flight"))){
				return;
			}
			[$turn, $claim] = $this->database->call("feedback_claim", [$this->model->number("seconds", "claim_age")], 2);
			if($turn === null){
				return;
			}
			$call = new Fiber(fn() => $this->work((string) $turn, (string) $claim, $probe));
			$this->calls[] = $call;
			$call->start();
			$this->transport->tick();
		}
	}

	/** Takes one claimed turn to its end: an answer, or a plain record. */
	private function work(string $turn, string $claim, bool $probe) : void{
		$refused = false;
		try{
			$failed = $this->attempt($turn, $claim, $probe, $refused);
		}catch(Throwable $e){
			$this->log->write("turn failed", ["turn" => $turn, "error" => Log::where($e)]);
			$failed = self::type($e);
		}
		if($failed === null){
			return;
		}
		try{
			[$outcome] = $this->persist($turn, fn() => $this->database->call("feedback_fail", [$turn, $claim, $failed, (int) $refused], 1));
			$this->log->write("plain, $outcome", ["turn" => $turn, "error" => $failed]);
		}catch(mysqli_sql_exception $e){
			$this->log->write("left to the sweep", ["turn" => $turn, "error" => "mysql {$e->getCode()}"]);
		}
	}

	/** @return ?string why the turn has no answer, or null when it has one */
	private function attempt(string $turn, string $claim, bool $probe, bool &$refused) : ?string{
		$rows = $this->persist($turn, fn() => $this->database->query("SELECT t.asked, t.text_api, c.context FROM feedback_turn own
			JOIN feedback_turn t ON t.conversation_id = own.conversation_id AND t.seq <= own.seq
			JOIN feedback_conversation c ON c.public_id = own.conversation_id WHERE own.id = ? ORDER BY t.seq", [$turn]));
		// A safety flag can clear the words between the claim and this read.
		if($rows === [] || $rows[array_key_last($rows)][1] === null){
			return "text_gone";
		}
		$turns = [];
		foreach($rows as [$asked, $text]){
			if($text !== null){
				$turns[] = ["asked" => $asked, "player_text" => (string) $text];
			}
		}
		$client = $this->client;
		if($client === null){
			return "no_key";
		}
		$message = $this->model->message($rows[0][2], $turns);
		$reserved = $this->model->reservation($message);
		[$attempt, $outcome] = $this->persist($turn, fn() => $this->database->call("feedback_reserve",
			[$turn, $reserved, $this->model->number("caps", "day_micro_dollars"), $this->model->number("caps", "month_micro_dollars")], 2));
		if($attempt === null){
			return (string) $outcome;
		}

		$started = hrtime(true);
		$reply = $tokens = $request = $error = null;
		try{
			$response = $client->messages->raw->create([
				"model" => Model::NAME,
				"maxTokens" => Model::MAX_TOKENS,
				"system" => [["type" => "text", "text" => $this->model->system, "cacheControl" => ["type" => "ephemeral"]]],
				"messages" => [["role" => "user", "content" => $message]],
				"outputConfig" => ["effort" => "low", "format" => ["type" => "json_schema", "schema" => $this->model->schema]],
			]);
			$request = $response->getRequestID();
			$reply = $response->parse();
			$tokens = Model::tokens($reply);
			$this->breaker->succeeded($probe);
		}catch(Throwable $e){
			$error = self::type($e);
			$request = $e instanceof APIException ? $e->getRequestID() : null;
			$this->trip($e, $probe);
		}
		$ms = intdiv(hrtime(true) - $started, 1_000_000);
		$cost = $tokens === null ? null : Model::cost(...$tokens);
		if($cost > $reserved){
			$this->breaker->openUntilRestart("over_reserve");
		}
		// Before the content, which a refusal or a cut-off reply leaves unfinished.
		$stop = $reply->stopReason ?? null;
		$checked = $stop !== "end_turn" ? null : Reply::read(implode("", array_map(static fn(object $block) : string => $block->text ?? "", $reply->content ?? [])), $this->model->schema);
		$flagged = ($checked->fields["safety"] ?? "none") !== "none";
		$failed = null;
		if($flagged){
			// Before the settle, whose rows every other call locks too.
			$this->flagged[$turn] = true;
			try{
				$failed = $this->answer($turn, $claim, $checked);
			}catch(mysqli_sql_exception $e){
				$failed = "mysql {$e->getCode()}";
				// A settle the database refuses too ends this call before $refused is set after it, and a person has to read the words.
				$refused = true;
				$this->log->write("a safety flag was refused by the database", ["turn" => $turn, "error" => $failed]);
			}
			unset($this->flagged[$turn]);
		}
		$request = $request === null ? null : substr((string) preg_replace('/[^\w-]/', "", $request), 0, 64);
		[$settled] = $this->persist($turn, fn() => $this->database->call("feedback_settle", [$attempt, $cost, ...($tokens ?? [null, null, null, null]), $request, $error], 1));
		[$input, $write, $read, $output] = $tokens ?? [null, null, null, null];
		$this->log->write("call $settled", ["turn" => $turn, "error" => $error, "request" => $request, "ms" => $ms,
			"input" => $input, "cache_write" => $write, "cache_read" => $read, "output" => $output]);
		if($reply === null || $flagged){
			// A person has to read the words of a flag the database refused.
			$refused = $failed !== null;
			return $failed ?? $error;
		}
		if($stop !== "end_turn"){
			$refused = $stop === "refusal";
			return $refused || $stop === "max_tokens" ? $stop : "stop_reason";
		}
		return $this->answer($turn, $claim, $checked);
	}

	private function answer(string $turn, string $claim, ?Reply $reply) : ?string{
		if($reply === null){
			return "unreadable_reply";
		}
		if(!$reply->whole){
			$this->log->write($reply->unknownSafety ? "unknown safety value, kept as harm_by_other" : "a reply off its schema", ["turn" => $turn]);
		}
		$f = $reply->fields;
		$personal = $f["personal_details"];
		if($f["safety"] === "none" && $personal !== 1 && ($personal === null || $f["verdict"] === null)){
			return "unreadable_reply";
		}
		// Sent again until the database takes it: a plain record would lose a flag.
		[$outcome] = $this->persist($turn, fn() => $this->database->call("feedback_answer", [$turn, $claim, $f["verdict"], $f["kind"], $f["ask"], $f["summary"],
			$f["severity"], $f["area"], $f["language"], (int) $personal, $f["safety"], (int) $f["injection"],
			$this->model->number("calls", "questions"), $this->model->number("seconds", "abuse_block")], 1));
		$this->log->write("answered, $outcome", ["turn" => $turn]);
		return null;
	}

	/** The breaker's part of spec 040 section 7. */
	private function trip(Throwable $e, bool $probe) : void{
		match(true){
			$e instanceof EnforcedSpendLimitReachedException, $e instanceof ContractSpendLimitReachedException => $this->breaker->open("spend_limit", 3600),
			$e instanceof APIStatusException && in_array($e->getType(), self::KEY_ERRORS, true) => $this->breaker->openUntilKeyChange("key_refused"),
			default => $this->breaker->failed($probe),
		};
	}

	/**
	 * Repeats $call each second while the database is busy or away.
	 *
	 * @param Closure() : list<mixed> $call
	 * @return list<mixed>
	 */
	private function persist(string $turn, Closure $call) : array{
		while(true){
			try{
				return $call();
			}catch(DatabaseBusy $e){
				$this->log->write("database busy", ["turn" => $turn, "error" => "mysql {$e->getCode()}"]);
				$again = microtime(true) + 1;
				while(microtime(true) < $again){
					Fiber::suspend();
				}
			}
		}
	}

	/** Fits feedback_attempt.error_class, and is never an exception's text. */
	private static function type(Throwable $e) : string{
		return substr((string) strrchr("\\" . $e::class, "\\"), 1, 64);
	}
}
