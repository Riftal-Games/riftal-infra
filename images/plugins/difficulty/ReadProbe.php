<?php

/**
 * @name ReadProbe
 * @main riftal\infra\difficulty\probe\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalDifficulty
 */

// Loaded by selftest.sh beside RiftalDifficulty, or alone as the control. It
// reads World::getDifficulty(), which hunger, healing and the join packet read,
// and logs what it sees under the boot's variant name. The softdepend enables it
// after RiftalDifficulty, so its first read is the one a later plugin gets.
//
// beta is loaded 20 ticks in, after every plugin has enabled, the way a plugin
// loads a level at runtime. The MONITOR listener reads each level core reports
// loaded once every other listener has run.

declare(strict_types=1);

namespace riftal\infra\difficulty\probe;

use pocketmine\event\EventPriority;
use pocketmine\event\world\WorldLoadEvent;
use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use function getenv;
use function sprintf;

final class Main extends PluginBase{

	protected function onEnable() : void{
		$variant = getenv("DIFFICULTY_SELFTEST_VARIANT");
		$log = function(string $line) use ($variant) : void{
			$this->getLogger()->info(sprintf("probe[%s] %s", $variant === false ? "unset" : $variant, $line));
		};
		$server = $this->getServer();
		$worlds = $server->getWorldManager();

		$server->getPluginManager()->registerEvent(
			WorldLoadEvent::class,
			function(WorldLoadEvent $event) use ($log) : void{
				$log(sprintf("load-event %s=%d", $event->getWorld()->getFolderName(), $event->getWorld()->getDifficulty()));
			},
			EventPriority::MONITOR,
			$this
		);

		$alpha = $worlds->getDefaultWorld();
		if($alpha === null){
			throw new \RuntimeException("core loaded no default level");
		}
		$log(sprintf("enabled alpha=%d server=%d", $alpha->getDifficulty(), $server->getDifficulty()));

		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() use ($log, $worlds) : void{
			if(!$worlds->loadWorld("beta")){
				throw new \RuntimeException("level beta did not load");
			}
			$beta = $worlds->getWorldByName("beta");
			if($beta === null){
				throw new \RuntimeException("level beta is not loaded");
			}
			$log(sprintf("later beta=%d", $beta->getDifficulty()));
		}), 20);
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() : void{
			$this->getServer()->shutdown();
		}), 40);
	}
}
