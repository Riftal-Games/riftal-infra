<?php

/**
 * @name ReadProbe
 * @main riftal\infra\pittime\probe\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalPitTime
 */

// Loaded by selftest.sh beside RiftalPitTime, or alone as the control. It logs
// the time of the levels named pit and other under the boot's variant name: at
// enable, in each load event, ten ticks in and thirty ticks in. The
// softdepend enables it after RiftalPitTime, so its first read is the one a
// later plugin gets. PITTIME_SELFTEST_LOAD names a level it loads ten ticks in,
// the way a plugin loads a level at runtime. A level's first reading is kept,
// and the last line says whether its clock has moved since.

declare(strict_types=1);

namespace riftal\infra\pittime\probe;

use pocketmine\event\EventPriority;
use pocketmine\event\world\WorldLoadEvent;
use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use function getenv;
use function implode;
use function sprintf;

final class Main extends PluginBase{

	private const LEVELS = ["pit", "other"];

	/** @var array<string, int> */
	private array $first = [];

	protected function onEnable() : void{
		$variant = getenv("PITTIME_SELFTEST_VARIANT");
		$load = getenv("PITTIME_SELFTEST_LOAD");
		$log = function(string $line) use ($variant) : void{
			$this->getLogger()->info(sprintf("probe[%s] %s", $variant === false ? "unset" : $variant, $line));
		};
		$worlds = $this->getServer()->getWorldManager();

		$this->getServer()->getPluginManager()->registerEvent(
			WorldLoadEvent::class,
			function(WorldLoadEvent $event) use ($log) : void{
				$log(sprintf("load-event %s=%d", $event->getWorld()->getFolderName(), $event->getWorld()->getTime()));
			},
			EventPriority::MONITOR,
			$this
		);

		$log("enabled " . $this->describe());

		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() use ($log, $load, $worlds) : void{
			if($load !== false && $load !== ""){
				if(!$worlds->loadWorld($load)){
					throw new \RuntimeException("level $load did not load");
				}
			}
			$log("loaded " . $this->describe());
		}), 10);
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask(function() use ($log, $worlds) : void{
			foreach(self::LEVELS as $name){
				$world = $worlds->getWorldByName($name);
				if($world !== null){
					$log(sprintf("after %s time=%d moved=%s", $name, $world->getTime(), $world->getTime() !== $this->first[$name] ? "yes" : "no"));
				}
			}
			$this->getServer()->shutdown();
		}), 30);
	}

	/** Each loaded level's time, and none for one that is not loaded. */
	private function describe() : string{
		$parts = [];
		foreach(self::LEVELS as $name){
			$world = $this->getServer()->getWorldManager()->getWorldByName($name);
			if($world === null){
				$parts[] = $name . "=none";
				continue;
			}
			$this->first[$name] ??= $world->getTime();
			$parts[] = sprintf("%s=%d", $name, $world->getTime());
		}
		return implode(" ", $parts);
	}
}
