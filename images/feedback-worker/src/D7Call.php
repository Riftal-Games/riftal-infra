<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Anthropic\Client;
use Anthropic\Core\Exceptions\APIStatusException;
use Fiber;
use mysqli_sql_exception;
use Throwable;
use function array_map;
use function implode;
use function preg_match;
use function preg_replace;
use function sleep;
use function str_contains;
use function strrchr;
use function strtolower;
use function substr;

/**
 * The one live call of ruling D7: the worker's own help request with the book's
 * full enum, a fixed question and fixed context, spent through help_reserve and
 * help_settle as a turn's call is. Nothing a player typed is ever sent, and the
 * report holds no word of the request or of the API's message.
 *
 * @phpstan-type Answer array{http: ?int, error: ?string, named: bool, reply: ?HelpReply, tokens: ?array{int, int, int, int}, request: ?string}
 */
final class D7Call{

	public const QUESTION = "How do I sell the stone I mined?";

	/** help_claim's column names, as HelpModel::message reads them. */
	public const CONTEXT = '{"rank_letter":"A","layer":1,"world":"pit","client_language":"en_US","build":"d7-call","recent_events":"selling","pvp_here":false,"next_rank":"money"}';

	/** The settle is tried this often before the sweep is left to charge the reservation. */
	private const SETTLES = 3;

	public function __construct(
		private readonly HelpModel $help,
		private readonly Model $model,
		private readonly Database $database,
		private readonly Client $client,
		private readonly Transport $transport
	){}

	/**
	 * @return array{int, list<string>} the exit status, 0 for an accepted schema, 1 for any other answer and 2 when nothing was sent, and the report's lines
	 */
	public function run() : array{
		$message = $this->help->message(self::CONTEXT, self::QUESTION);
		$reserved = $this->help->reservation($message);
		[$attempt, $outcome] = $this->database->call("help_reserve", [null, $reserved, $this->help->number("caps", "day_micro_dollars"), $this->help->number("caps", "month_micro_dollars"),
			$this->model->number("caps", "day_micro_dollars"), $this->model->number("caps", "month_micro_dollars")], 2);
		if($attempt === null){
			return [2, ["not sent: the budget answered " . preg_replace('/[^a-z_]/', "", (string) $outcome)]];
		}

		$answer = null;
		$fiber = new Fiber(function() use ($message, &$answer) : void{
			$answer = $this->ask($message);
		});
		$fiber->start();
		while(!$fiber->isTerminated()){
			$this->transport->tick();
			$fiber->resume();
		}
		/** @var Answer $answer */

		$cost = $answer["tokens"] === null ? null : Model::cost(...$answer["tokens"]);
		$settled = $this->settle((string) $attempt, $cost, $answer);

		$lines = ["model: " . $this->help->model, "schema: " . match(true){
			$answer["http"] === 200 => "accepted",
			$answer["named"] => "refused",
			default => "unknown, the call failed before the schema was judged",
		}];
		$lines[] = "http: " . ($answer["http"] ?? "none");
		if($answer["error"] !== null){
			$lines[] = "error: " . $answer["error"];
		}
		if($answer["http"] === 200){
			$lines[] = "status: " . ($answer["reply"]?->status ?? "unreadable");
			$lines[] = "entries: " . ($answer["reply"] === null || $answer["reply"]->entries === [] ? "none" : implode(", ", $answer["reply"]->entries));
		}
		$names = ["input", "cache_write", "cache_read", "output"];
		$lines[] = "tokens: " . ($answer["tokens"] === null ? "none" : implode(", ", array_map(static fn(string $name, int $count) : string => "$name $count", $names, $answer["tokens"])));
		$lines[] = "request: " . ($answer["request"] ?? "none");
		if(!$settled){
			$lines[] = "the budget was not settled, so the worker's sweep charges the whole reservation within 2 minutes";
		}
		return [$answer["http"] === 200 ? 0 : 1, $lines];
	}

	/** @return Answer */
	private function ask(string $message) : array{
		$answer = ["http" => null, "error" => null, "named" => false, "reply" => null, "tokens" => null, "request" => null];
		try{
			$response = $this->client->messages->raw->create([
				"model" => $this->help->model,
				"maxTokens" => $this->help->maxTokens,
				"system" => [["type" => "text", "text" => $this->help->system, "cacheControl" => ["type" => "ephemeral"]]],
				"messages" => [["role" => "user", "content" => $message]],
				"outputConfig" => ["effort" => $this->help->effort, "format" => ["type" => "json_schema", "schema" => $this->help->schema]],
			]);
			$answer["http"] = $response->getStatusCode();
			$answer["request"] = $response->getRequestID();
			$reply = $response->parse();
			$answer["tokens"] = Model::tokens($reply);
			$text = implode("", array_map(static fn(object $block) : string => $block->text ?? "", $reply->content ?? []));
			$answer["reply"] = ($reply->stopReason ?? null) === "end_turn" ? HelpReply::read($text, $this->help->ids) : null;
		}catch(Throwable $e){
			if($e instanceof APIStatusException){
				$answer["http"] = $e->status;
				$answer["request"] = $e->getRequestID();
				$type = $e->getType();
				$answer["error"] = $type !== null && preg_match('/\A[a-z_]{1,64}\z/', $type) === 1 ? $type : "unnamed";
				// Read here and never printed: the wording is the API's and can quote the request.
				$answer["named"] = $e->status === 400 && str_contains(strtolower((string) $e->getAPIMessage()), "schema");
			}else{
				$answer["error"] = substr((string) strrchr("\\" . $e::class, "\\"), 1, 64);
			}
		}
		$request = substr((string) preg_replace('/[^\w-]/', "", (string) $answer["request"]), 0, 64);
		$answer["request"] = $request === "" ? null : $request;
		return $answer;
	}

	/**
	 * @param Answer $answer
	 * @return bool whether the budget now holds the call's cost
	 */
	private function settle(string $attempt, ?int $cost, array $answer) : bool{
		for($try = 1; $try <= self::SETTLES; $try++){
			try{
				$this->database->call("help_settle", [$attempt, $cost, ...($answer["tokens"] ?? [null, null, null, null]), $answer["request"], $answer["error"]], 1);
				return true;
			}catch(DatabaseBusy | mysqli_sql_exception){
				sleep(1);
			}
		}
		return false;
	}
}
