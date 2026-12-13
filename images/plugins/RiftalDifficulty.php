<?php

/**
 * @name RiftalDifficulty
 * @main riftal\infra\difficulty\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalCustody
 * @description Runs every level on normal difficulty whatever its own level.dat stores, so hunger and healing behave the same in every level.
 */

// The softdepend keeps RiftalCustody enabled until this plugin has disabled
// (ADR 013, item 2).
//
// Core reads a level's difficulty from the level's own stored data. Hunger,
// natural healing and the join packet all take it from there, and the
// server.properties value only sets it for a level core generates itself, so a
// server.properties line or a flag cannot make a loaded level normal.
//
// Script plugins enable after core has loaded every level the instance names
// and before it opens a network interface, so no one joins ahead of the sweep
// in onEnable(). A level loaded later fires WorldLoadEvent, which is handled
// first so that no other listener reads the stored value. The stored data is
// changed in memory only; core writes it back to the level's own folder when it
// saves that level, as it does for the level's time.
// difficulty/selftest.sh boots the core to hold both paths.

declare(strict_types=1);

namespace riftal\infra\difficulty;

use pocketmine\event\EventPriority;
use pocketmine\event\world\WorldLoadEvent;
use pocketmine\plugin\PluginBase;
use pocketmine\world\World;
use function sprintf;

final class Main extends PluginBase{

	public const DIFFICULTY = World::DIFFICULTY_NORMAL;

	protected function onEnable() : void{
		$this->getServer()->getPluginManager()->registerEvent(
			WorldLoadEvent::class,
			function(WorldLoadEvent $event) : void{
				$this->pin($event->getWorld());
			},
			EventPriority::LOWEST,
			$this
		);
		foreach($this->getServer()->getWorldManager()->getWorlds() as $world){
			$this->pin($world);
		}
	}

	private function pin(World $world) : void{
		$stored = $world->getDifficulty();
		if($stored !== self::DIFFICULTY){
			$world->setDifficulty(self::DIFFICULTY);
		}
		$this->getLogger()->info(sprintf(
			"level %s: stored difficulty %d, running difficulty %d",
			$world->getFolderName(),
			$stored,
			$world->getDifficulty()
		));
	}
}
