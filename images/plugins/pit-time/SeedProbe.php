<?php

/**
 * @name SeedProbe
 * @main riftal\infra\pittime\seed\Main
 * @version 0.1.0
 * @api 5.0.0
 */

// Loaded by selftest.sh in a first boot whose default level is pit. It leaves a
// data folder whose pit stores 5000 and a second level named other stores 7000,
// neither the time RiftalPitTime holds. The pit's clock is stopped first so that
// the save, which writes the time the level has then, stores exactly 5000.

declare(strict_types=1);

namespace riftal\infra\pittime\seed;

use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use pocketmine\world\generator\Flat;
use pocketmine\world\WorldCreationOptions;
use function sprintf;

final class Main extends PluginBase{

	protected function onEnable() : void{
		$worlds = $this->getServer()->getWorldManager();
		$options = WorldCreationOptions::create()->setGeneratorClass(Flat::class);
		if(!$worlds->generateWorld("other", $options, false)){
			throw new \RuntimeException("level other was not generated");
		}
		$pit = $worlds->getWorldByName("pit");
		$other = $worlds->getWorldByName("other");
		if($pit === null || $other === null){
			throw new \RuntimeException("levels pit and other are not both loaded");
		}
		$pit->stopTime();
		$pit->setTime(5000);
		$other->stopTime();
		$other->setTime(7000);
		$this->getLogger()->info(sprintf("seed-probe stored pit=%d other=%d", $pit->getTime(), $other->getTime()));
		if(!$worlds->unloadWorld($other)){
			throw new \RuntimeException("level other was not unloaded");
		}
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() : void{
			$this->getServer()->shutdown();
		}), 20);
	}
}
