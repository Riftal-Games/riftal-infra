<?php

/*
 * Ruling D7's one live call: the worker's own help request, with the book's
 * full enum of ids, sent once with the key the worker holds.
 *   php d7.php [RiftalFeedback.phar] [secrets folder]
 * The environment is worker.php's. Prints the model, whether the schema was accepted, the
 * HTTP status, the error's type, the parsed status and entries, the token
 * counts and the request id, and nothing else: no key, no word of the request,
 * no message of the API. The call is reserved and settled in help's budget
 * like a turn's, as an attempt with no turn. Exit status 0 when the API
 * accepted the schema, 1 for any other answer, 2 when nothing was sent.
 */

declare(strict_types=1);

namespace riftal\infra\feedback;

use Anthropic\Client;
use Throwable;
use function error_get_last;
use function getenv;
use function implode;
use function in_array;
use function ini_set;
use function is_file;
use function register_shutdown_function;
use function rtrim;
use const E_COMPILE_ERROR;
use const E_CORE_ERROR;
use const E_ERROR;
use const E_PARSE;
use const PHP_EOL;
use const STDERR;

ini_set("display_errors", "0");
ini_set("log_errors", "0");
ini_set("zend.exception_ignore_args", "1");

require __DIR__ . "/vendor/autoload.php";

// The key file's own lines go to stderr, so that stdout holds the report alone.
$log = new Log(STDERR);
register_shutdown_function(static function() use ($log) : void{
	$type = error_get_last()["type"] ?? null;
	if(in_array($type, [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR], true)){
		$log->write("died", ["error" => "php $type"]);
	}
});

$refuse = static function(string $why) : never{
	echo "not sent: $why", PHP_EOL;
	exit(2);
};

try{
	$env = static fn(string $name, string $default) : string => getenv($name) ?: $default;
	$resources = "phar://" . ($argv[1] ?? "/opt/riftal/plugins/RiftalFeedback.phar") . "/resources";
	if(!is_file("$resources/help/worker.yml")){
		$refuse("the plugin carries no help files");
	}
	$model = new Model($resources);
	try{
		$help = new HelpModel("$resources/help", $model->number("schema_tokens"));
	}catch(HelpUnavailable){
		$refuse("the help caps are missing or not whole numbers above 0");
	}
	$key = new KeyFile($argv[2] ?? "/run/secrets/feedback", $log);
	$key->read();
	if($key->key === null){
		$refuse("the secrets folder holds no usable key");
	}
	$base = $env("ANTHROPIC_BASE_URL", Worker::API);
	if(rtrim($base, "/") !== Worker::API && $key->key !== KeyFile::TEST_KEY){
		$refuse("the key is not sent to another address than the API's");
	}
	$transport = new Transport(HelpModel::SECONDS);
	$client = new Client(apiKey: $key->key, baseUrl: $base, requestOptions: ["transporter" => $transport, "maxRetries" => 0], openTelemetry: false);
	$database = new Database($env("MYSQL_HOST", "mysql"), (int) $env("MYSQL_PORT", "3306"), $env("MYSQL_DATABASE", ""),
		$env("MYSQL_USER", "feedback_worker"), $env("RIFTAL_DB_PASSWORD_FEEDBACK_WORKER", ""));
	[$status, $lines] = (new D7Call($help, $model, $database, $client, $transport))->run();
	echo implode(PHP_EOL, $lines), PHP_EOL;
	exit($status);
}catch(Throwable $e){
	$log->write("died", ["error" => Log::where($e)]);
	echo "stopped before the report: ", Log::where($e), PHP_EOL;
	exit(1);
}
