<?php

/**
 * @name StopProbe
 * @main riftal\infra\nethernet\probe\Main
 * @version 0.1.0
 * @api 5.0.0
 */

// Loaded by selftest.sh beside the plugin: it stops the server once the network
// interfaces have started, so a boot ends cleanly with no input.

declare(strict_types=1);

namespace riftal\infra\nethernet\probe;

use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;

final class Main extends PluginBase{

	protected function onEnable() : void{
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() : void{
			$this->getServer()->shutdown();
		}), 40);
	}
}
