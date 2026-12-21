<?php

/*
 * The feedback worker, spec 040 and ADR 067 in riftal-pm. Runs until SIGTERM.
 *   php worker.php [RiftalFeedback.phar] [secrets folder]
 * MYSQL_HOST, MYSQL_PORT, MYSQL_DATABASE, MYSQL_USER and
 * RIFTAL_DB_PASSWORD_FEEDBACK_WORKER say where the database is.
 * FEEDBACK_STOP_GRACE_SECONDS is the container's stop grace, 10 when unset.
 * The same loop answers /ask questions, spec 041, when the plugin's phar holds
 * resources/help.
 * DISCORD_BASE_URL and FEEDBACK_ALERT_SCALE are for tests: they take effect
 * only when the webhook file holds Webhook::TEST_ADDRESS.
 */

declare(strict_types=1);

namespace riftal\infra\feedback;

use Throwable;
use function error_get_last;
use function getenv;
use function in_array;
use function ini_set;
use function is_file;
use function max;
use function pcntl_signal;
use function register_shutdown_function;
use const E_COMPILE_ERROR;
use const E_CORE_ERROR;
use const E_ERROR;
use const E_PARSE;
use const SIGINT;
use const SIGTERM;

// An error's text and a trace's arguments can hold the key or a typed word.
ini_set("display_errors", "0");
ini_set("log_errors", "0");
ini_set("zend.exception_ignore_args", "1");

require __DIR__ . "/vendor/autoload.php";

$log = new Log();
register_shutdown_function(static function() use ($log) : void{
	$type = error_get_last()["type"] ?? null;
	if(in_array($type, [E_ERROR, E_PARSE, E_CORE_ERROR, E_COMPILE_ERROR], true)){
		$log->write("died", ["error" => "php $type"]);
	}
});

try{
	$env = static fn(string $name, string $default) : string => getenv($name) ?: $default;
	$database = new Database($env("MYSQL_HOST", "mysql"), (int) $env("MYSQL_PORT", "3306"), $env("MYSQL_DATABASE", ""),
		$env("MYSQL_USER", "feedback_worker"), $env("RIFTAL_DB_PASSWORD_FEEDBACK_WORKER", ""));
	$resources = "phar://" . ($argv[1] ?? "/opt/riftal/plugins/RiftalFeedback.phar") . "/resources";
	$model = new Model($resources);
	$help = null;
	if(!is_file("$resources/help/worker.yml")){
		$log->write("the plugin carries no help files, so /ask is left to the matcher");
	}else{
		try{
			$help = new HelpModel("$resources/help", $model->number("schema_tokens"));
		}catch(HelpUnavailable){
			$log->write("the help caps are missing or not whole numbers above 0, so /ask is left to the matcher");
		}
	}
	$folder = $argv[2] ?? "/run/secrets/feedback";
	$alerts = new Alerts($database, new Webhook(new KeyFile($folder, $log, "alert_webhook", "webhook"), new Transport($model->number("seconds", "http_timeout")), $log,
		$env("DISCORD_BASE_URL", "")), $log, (float) $env("FEEDBACK_ALERT_SCALE", "1"), questions: $model->questions());
	$worker = new Worker($model, $database, new KeyFile($folder, $log), $log, $alerts, $env("ANTHROPIC_BASE_URL", Worker::API),
		// A last statement may still take 3 seconds, and the last lines have to be written before the grace ends.
		max(1, (int) $env("FEEDBACK_STOP_GRACE_SECONDS", "10") - 4), $help);
	foreach([SIGTERM, SIGINT] as $signal){
		pcntl_signal($signal, $worker->stop(...));
	}
	$worker->run();
}catch(Throwable $e){
	$log->write("died", ["error" => Log::where($e)]);
	exit(1);
}
