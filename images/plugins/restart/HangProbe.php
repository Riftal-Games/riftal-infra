<?php

/**
 * @name HangProbe
 * @main riftal\infra\restart\HangProbe
 * @version 0.1.0
 * @api 5.0.0
 * @description selftest.sh's probe: blocks the main thread for the seconds written to HANG, and stops the server when STOP exists.
 */

// Lives in this subdirectory so no instance loads it; selftest.sh copies it
// beside RiftalHeartbeat.php for its own boot of the core.

declare(strict_types=1);

namespace riftal\infra\restart;

use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use function file_get_contents;
use function is_file;
use function sleep;
use function unlink;

final class HangProbe extends PluginBase{

	public const HANG = "/tmp/hang-probe-hang";
	public const STOP = "/tmp/hang-probe-stop";

	protected function onEnable() : void{
		$this->getScheduler()->scheduleRepeatingTask(new ClosureTask(function() : void{
			if(is_file(self::STOP)){
				unlink(self::STOP);
				$this->getLogger()->info("hang-probe stopping the server");
				$this->getServer()->shutdown();
				return;
			}
			if(is_file(self::HANG)){
				$seconds = (int) file_get_contents(self::HANG);
				unlink(self::HANG);
				$this->getLogger()->info("hang-probe blocking the main thread for $seconds s");
				sleep($seconds);
				$this->getLogger()->info("hang-probe released the main thread");
			}
		}), 1);
	}
}
