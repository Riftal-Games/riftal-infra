<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Anthropic\Client;
use Anthropic\ContractSpendLimitReachedException;
use Anthropic\Core\Exceptions\APIException;
use Anthropic\Core\Exceptions\APIStatusException;
use Anthropic\Core\Exceptions\APITimeoutException;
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
use function method_exists;
use function microtime;
use function preg_replace;
use function rtrim;
use function strrchr;
use function substr;
use function usleep;
use const CURLE_OPERATION_TIMEDOUT;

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

	/** Help's own: a request's time limit, its failed-call breaker and its key's client. No transport while the plugin carries no help files. */
	private readonly ?Transport $helpTransport;
	private readonly Breaker $helpBreaker;
	private ?Client $helpClient = null;

	/** @var list<Fiber<void, void, void, void>> */
	private array $calls = [];

	/** @var list<Fiber<void, void, void, void>> help's calls, counted apart from feedback's */
	private array $helpCalls = [];

	/** @var array<string, float> when each timed task runs next */
	private array $due = [];

	private ?float $stopAt = null;

	/** @var array<string, true> turns whose safety flag the database has not taken yet */
	private array $flagged = [];

	/** @var array<string, true> help turns whose safety flag the database has not taken yet */
	private array $helpFlagged = [];

	/** @param int $stopSeconds how long calls in flight and their answers have left after a stop */
	public function __construct(
		private readonly Model $model,
		private readonly Database $database,
		private readonly KeyFile $key,
		private readonly Log $log,
		private readonly Alerts $alerts,
		private readonly string $baseUrl,
		private readonly int $stopSeconds,
		private readonly ?HelpModel $help = null
	){
		$this->transport = new Transport($model->number("seconds", "http_timeout"));
		$this->breaker = new Breaker();
		$this->helpTransport = $help === null ? null : new Transport(HelpModel::SECONDS);
		$this->helpBreaker = new Breaker();
	}

	/** Counted from before the statement it came during, or from now when none was running. */
	public function stop() : void{
		$this->stopAt ??= $this->database->listened + $this->stopSeconds;
		$this->database->hurry($this->stopAt);
	}

	public function run() : void{
		$this->log->write("started");
		// An item whose post is out finishes inside the stop time, so that a stop does not fall between its post and its stamp.
		while($this->stopAt === null || ($this->calls !== [] || $this->helpCalls !== [] || $this->alerts->busy()) && microtime(true) < $this->stopAt){
			$this->database->listen();
			$this->every("key", 60, $this->readKey(...));
			// The first one a stuck database holds up ends them for this pass, or the replies that wait would time out.
			$this->every("sweep", 5, fn() => $this->database->call("feedback_sweep", [$this->model->number("seconds", "turn_sweep"), $this->model->number("seconds", "question_sweep")]))
				&& $this->every("purge", 3600, fn() => $this->database->call("feedback_purge", [$this->model->number("purge_days")]))
				&& $this->every("heartbeat", 5, $this->heartbeat(...))
				&& $this->every("claim", 0.25, $this->claim(...))
				// After feedback's, so a text waiting for feedback is never behind a question.
				&& ($this->help === null || $this->every("help claim", 0.25, $this->claimHelp(...)));
			// Before the alerts, whose own database call can hold the pass up for as long as a task above did.
			$this->tick();
			$this->alerts->step($this->stopAt === null);
			$this->calls = array_values(array_filter($this->calls, static fn(Fiber $call) : bool => !$call->isTerminated()));
			$this->helpCalls = array_values(array_filter($this->helpCalls, static fn(Fiber $call) : bool => !$call->isTerminated()));
			$this->tick();
			foreach([...$this->calls, ...$this->helpCalls] as $call){
				$call->resume();
				$this->tick();
			}
			usleep(20_000);
		}
		foreach($this->flagged + $this->helpFlagged as $turn => $_){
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
		$this->helpBreaker->keyChanged();
		$this->client = $this->helpClient = null;
		if($this->key->key === null){
			return;
		}
		if(rtrim($this->baseUrl, "/") !== self::API && $this->key->key !== KeyFile::TEST_KEY){
			$this->log->write("the key is not sent to another address than the API's");
			return;
		}
		$this->client = new Client(apiKey: $this->key->key, baseUrl: $this->baseUrl,
			requestOptions: ["transporter" => $this->transport, "maxRetries" => 0], openTelemetry: false);
		if($this->helpTransport !== null){
			$this->helpClient = new Client(apiKey: $this->key->key, baseUrl: $this->baseUrl,
				requestOptions: ["transporter" => $this->helpTransport, "maxRetries" => 0], openTelemetry: false);
		}
	}

	private function tick() : void{
		$this->transport->tick();
		$this->helpTransport?->tick();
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
			$this->tick();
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
			$this->trip($e, $probe, $this->breaker);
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

	private function claimHelp() : void{
		$help = $this->help;
		while($help !== null && $this->stopAt === null && $this->helpClient !== null && $this->helpBreaker->ready()){
			$probe = $this->helpBreaker->reason !== null;
			if(count($this->helpCalls) >= ($probe ? 1 : HelpModel::IN_FLIGHT)){
				return;
			}
			[$turn, $claim, $sha, $text, $context] = $this->database->call("help_claim", [], 5);
			if($turn === null){
				return;
			}
			$call = new Fiber(fn() => $this->workHelp($help, (string) $turn, (string) $claim, (string) $sha, (string) $text, $context === null ? null : (string) $context, $probe));
			$this->helpCalls[] = $call;
			$call->start();
			$this->tick();
		}
	}

	/** Takes one claimed question to its end: the model's picks, or the matcher's answer. */
	private function workHelp(HelpModel $help, string $turn, string $claim, string $sha, string $text, ?string $context, bool $probe) : void{
		try{
			$failed = $this->attemptHelp($help, $turn, $claim, $sha, $text, $context, $probe);
		}catch(Throwable $e){
			$this->log->write("help turn failed", ["turn" => $turn, "error" => Log::where($e)]);
			$failed = "error";
		}
		if($failed === null){
			return;
		}
		try{
			[$outcome] = $this->persist($turn, fn() => $this->database->call("help_fail", [$turn, $claim, $failed], 1));
			$this->log->write("help plain, $outcome", ["turn" => $turn, "error" => $failed]);
		}catch(mysqli_sql_exception $e){
			$this->log->write("help left to the sweep", ["turn" => $turn, "error" => "mysql {$e->getCode()}"]);
		}
	}

	/** @return ?string why the matcher answers, as help_fail names it, or null when the question has its answer or nothing more can be done */
	private function attemptHelp(HelpModel $help, string $turn, string $claim, string $sha, string $text, ?string $context, bool $probe) : ?string{
		$client = $this->helpClient;
		if($client === null){
			return "error";
		}
		// A question asked under another book than this worker holds could be answered with ids that mean other entries.
		if($sha !== $help->sha){
			return "book_version";
		}
		$message = $help->message($context, $text);
		$reserved = $help->reservation($message);
		[$attempt, $outcome] = $this->persist($turn, fn() => $this->database->call("help_reserve", [$turn, $reserved, $help->number("caps", "day_micro_dollars"), $help->number("caps", "month_micro_dollars"),
			$this->model->number("caps", "day_micro_dollars"), $this->model->number("caps", "month_micro_dollars")], 2));
		if($attempt === null){
			$this->log->write("help not reserved, $outcome", ["turn" => $turn]);
			return $outcome === "gone" ? null : "error";
		}

		$started = hrtime(true);
		$reply = $tokens = $request = $error = null;
		$failure = "error";
		try{
			$response = $client->messages->raw->create([
				"model" => $help->model,
				"maxTokens" => $help->maxTokens,
				"system" => [["type" => "text", "text" => $help->system, "cacheControl" => ["type" => "ephemeral"]]],
				"messages" => [["role" => "user", "content" => $message]],
				"outputConfig" => ["effort" => $help->effort, "format" => ["type" => "json_schema", "schema" => $help->schema]],
			]);
			$request = $response->getRequestID();
			$reply = $response->parse();
			$tokens = Model::tokens($reply);
			$this->helpBreaker->succeeded($probe);
		}catch(Throwable $e){
			$error = self::type($e);
			$request = $e instanceof APIException ? $e->getRequestID() : null;
			$failure = self::timedOut($e) ? "timeout" : "error";
			$this->trip($e, $probe, $this->helpBreaker);
		}
		$ms = intdiv(hrtime(true) - $started, 1_000_000);
		$cost = $tokens === null ? null : Model::cost(...$tokens);
		if($cost > $reserved){
			$this->helpBreaker->openUntilRestart("over_reserve");
		}
		$stop = $reply->stopReason ?? null;
		$checked = $stop !== "end_turn" ? null : HelpReply::read(implode("", array_map(static fn(object $block) : string => $block->text ?? "", $reply->content ?? [])), $help->ids);
		// A flag is acted on before the settle, whose rows every other call locks too, and whatever else the reply holds.
		if($checked?->flagged()){
			$this->helpFlagged[$turn] = true;
			try{
				$this->answerHelp($turn, $claim, $checked);
			}catch(mysqli_sql_exception $e){
				$this->log->write("a safety flag was refused by the database", ["turn" => $turn, "error" => "mysql {$e->getCode()}"]);
			}
			unset($this->helpFlagged[$turn]);
		}
		$request = $request === null ? null : substr((string) preg_replace('/[^\w-]/', "", $request), 0, 64);
		[$settled] = $this->persist($turn, fn() => $this->database->call("help_settle", [$attempt, $cost, ...($tokens ?? [null, null, null, null]), $request, $error], 1));
		[$input, $write, $read, $output] = $tokens ?? [null, null, null, null];
		$this->log->write("help call $settled", ["turn" => $turn, "error" => $error, "request" => $request, "ms" => $ms,
			"input" => $input, "cache_write" => $write, "cache_read" => $read, "output" => $output]);
		return match(true){
			$checked?->flagged() === true => null,
			$reply === null => $failure,
			$stop === "refusal" => "refusal",
			$stop !== "end_turn" => $stop === "max_tokens" ? "invalid" : "error",
			$checked === null => "invalid",
			default => $this->answerHelp($turn, $claim, $checked),
		};
	}

	private function answerHelp(string $turn, string $claim, HelpReply $reply) : ?string{
		[$outcome] = $this->persist($turn, fn() => $this->database->call("help_answer", [$turn, $claim, $reply->status, $reply->entries[0] ?? null, $reply->entries[1] ?? null,
			$reply->language, $reply->safety, (int) $reply->personal, (int) $reply->injection], 1));
		$this->log->write("help answered, $outcome", ["turn" => $turn]);
		return null;
	}

	/** Whether the request ran out of its time, which the SDK reports as a lost connection. */
	private static function timedOut(Throwable $e) : bool{
		for($cause = $e; $cause !== null; $cause = $cause->getPrevious()){
			if($cause instanceof APITimeoutException || method_exists($cause, "getHandlerContext") && ($cause->getHandlerContext()["errno"] ?? 0) === CURLE_OPERATION_TIMEDOUT){
				return true;
			}
		}
		return false;
	}

	/**
	 * The breaker's part of spec 040 section 7. The key and the spend limit are
	 * the account's, so they close feedback and help both. Any other failure
	 * closes only the path that made the call.
	 */
	private function trip(Throwable $e, bool $probe, Breaker $own) : void{
		match(true){
			$e instanceof EnforcedSpendLimitReachedException, $e instanceof ContractSpendLimitReachedException => $this->openBoth(static fn(Breaker $breaker) => $breaker->open("spend_limit", 3600)),
			$e instanceof APIStatusException && in_array($e->getType(), self::KEY_ERRORS, true) => $this->openBoth(static fn(Breaker $breaker) => $breaker->openUntilKeyChange("key_refused")),
			default => $own->failed($probe),
		};
	}

	/** @param Closure(Breaker) : void $open */
	private function openBoth(Closure $open) : void{
		$open($this->breaker);
		$open($this->helpBreaker);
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
