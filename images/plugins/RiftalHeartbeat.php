<?php

/**
 * @name RiftalHeartbeat
 * @main riftal\infra\heartbeat\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalCustody
 * @description Touches a file from the main thread every second, so the instance's healthcheck can tell a hung main thread from a running one.
 */

// The softdepend keeps RiftalCustody enabled until this plugin has disabled
// (ADR 013, item 2).
//
// RakLib answers unconnected pings on its own thread, so a pong alone reads a
// hung main thread as healthy. restart/raknet-ping.php also requires this
// file to be fresh, and only a scheduler task, which runs only while the main
// thread ticks, keeps it fresh (riftal-infra#1106).

declare(strict_types=1);

namespace riftal\infra\heartbeat;

use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use function touch;

final class Main extends PluginBase{

	// In the container's writable layer, like boot-gate.sh's start times: a
	// new container starts with no heartbeat, and nothing durable is written.
	// restart/raknet-ping.php reads the same path.
	public const PATH = "/tmp/riftal-main-thread-heartbeat";

	public const INTERVAL_TICKS = 20;

	private bool $failing = false;

	protected function onEnable() : void{
		$this->getScheduler()->scheduleRepeatingTask(new ClosureTask(function() : void{
			$touched = @touch(self::PATH);
			if(!$touched && !$this->failing){
				$this->getLogger()->warning("cannot touch " . self::PATH . ", so the healthcheck reads this instance unhealthy");
			}elseif($touched && $this->failing){
				$this->getLogger()->info("main thread heartbeat written again at " . self::PATH);
			}
			$this->failing = !$touched;
		}), self::INTERVAL_TICKS);
		$this->getLogger()->info("main thread heartbeat every " . self::INTERVAL_TICKS . " ticks at " . self::PATH);
	}
}
