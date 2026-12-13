<?php

/**
 * @name SeedProbe
 * @main riftal\infra\difficulty\seed\Main
 * @version 0.1.0
 * @api 5.0.0
 */

// Loaded by selftest.sh in a first boot with --difficulty=0. The default level
// core generates then stores peaceful, and this plugin generates a second level
// that stores hard. It saves both and stops the server, leaving a data folder
// whose levels store a difficulty other than normal.

declare(strict_types=1);

namespace riftal\infra\difficulty\seed;

use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use pocketmine\world\generator\Flat;
use pocketmine\world\World;
use pocketmine\world\WorldCreationOptions;
use function sprintf;

final class Main extends PluginBase{

	protected function onEnable() : void{
		$worlds = $this->getServer()->getWorldManager();
		$options = WorldCreationOptions::create()
			->setGeneratorClass(Flat::class)
			->setDifficulty(World::DIFFICULTY_HARD);
		if(!$worlds->generateWorld("beta", $options, false)){
			throw new \RuntimeException("level beta was not generated");
		}
		$alpha = $worlds->getDefaultWorld();
		$beta = $worlds->getWorldByName("beta");
		if($alpha === null || $beta === null){
			throw new \RuntimeException("levels alpha and beta are not both loaded");
		}
		$this->getLogger()->info(sprintf("seed-probe stored alpha=%d beta=%d", $alpha->getDifficulty(), $beta->getDifficulty()));
		if(!$worlds->unloadWorld($beta)){
			throw new \RuntimeException("level beta was not unloaded");
		}
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() : void{
			$this->getServer()->shutdown();
		}), 20);
	}
}
