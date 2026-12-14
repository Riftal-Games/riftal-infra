<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use Closure;
use riftal\infra\feedback\Alerts;
use riftal\infra\feedback\Database;
use riftal\infra\feedback\KeyFile;
use riftal\infra\feedback\Log;
use riftal\infra\feedback\Transport;
use riftal\infra\feedback\Webhook;

/** Alerts in this process, on a clock the test sets, so that its spacings are crossed in no time. */
final class AlertsStateTest extends WorkerCase{

	private float $now = 1000.0;

	/** @var resource */
	private $stream;

	private Alerts $alerts;

	protected function setUp() : void{
		parent::setUp();
		$this->stream = fopen("php://memory", "w+");
		$log = new Log($this->stream);
		file_put_contents(self::$folder . "/key/alert_webhook", Webhook::TEST_ADDRESS);
		$this->alerts = new Alerts(new Database((string) getenv("MYSQL_HOST"), 3306, (string) getenv("MYSQL_DATABASE"), "feedback_worker", (string) getenv("RIFTAL_DB_PASSWORD_FEEDBACK_WORKER")),
			new Webhook(new KeyFile(self::$folder . "/key", $log, "alert_webhook", "webhook"), new Transport(5), $log, "http://" . self::HOOK), $log, (float) self::SCALE, fn() : float => $this->now);
	}

	/** Steps the alerts, with real time for the requests, until $done. */
	private function until(Closure $done) : void{
		self::await("a state of the alerts", function() use ($done) : bool{
			$this->alerts->step(true);
			usleep(5_000);
			return $done();
		}, 10);
	}

	private function logged(string $status) : int{
		rewind($this->stream);
		return substr_count((string) stream_get_contents($this->stream), "\"status\":\"$status\"");
	}

	/** A pass that no heartbeat carried must not outlive a failing read, or the next heartbeat would stamp a webhook that cannot be read. */
	public function testAFailedProbeClearsAnEarlierPass() : void{
		$this->until(fn() => $this->alerts->probed);
		self::discord(500, "");
		$this->now += 300;
		$this->until(fn() => $this->logged("probe failed") === 1);
		self::assertFalse($this->alerts->probed);
	}

	/** A webhook file that is replaced is not the one the pass was read from. */
	public function testAReplacedWebhookFileClearsAPass() : void{
		$this->until(fn() => $this->alerts->probed);
		file_put_contents(self::$folder . "/key/alert_webhook", "");
		$this->now += 60;
		$this->until(fn() => !$this->alerts->probed);
		self::assertFalse($this->alerts->probed);
	}

	/** Once the list is empty again, a later failure is logged again. */
	public function testAnEmptyListClearsTheFailingMark() : void{
		self::discord(500, "");
		self::distress("xqzv canary distress words");
		$this->until(fn() => $this->logged("alert failed") === 1);
		self::$root->query("DELETE FROM feedback_conversation");
		$this->now += 5;
		$this->until(fn() => $this->logged("alert works again") === 1);
		self::distress("xqzv more canary words", 2);
		$this->now += 5;
		$this->until(fn() => $this->logged("alert failed") === 2);
		self::assertSame(2, $this->logged("alert failed"));
	}
}
