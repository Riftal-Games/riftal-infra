<?php

/**
 * @name RiftalPitTime
 * @main riftal\infra\pittime\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalCustody
 * @description Holds the level named pit at late afternoon, on the server and in each client, so its top is bright and warm instead of black at night.
 */

// The softdepend keeps RiftalCustody enabled until this plugin has disabled
// (ADR 013, item 2).
//
// 12000 of 24000 is the sun about 12 degrees above the horizon: sky brightness
// is still about 93 percent of noon and the sunset colour about 44 percent
// blended. 500 ticks earlier the sky has no warmth, 500 later it dims to about
// 66 percent. pit-time/selftest.sh boots the core to hold the value.
//
// Core saves a level's time but not whether it is stopped, so the clock is
// stopped on every boot. Core sends a client the time only when it enters a
// level and every 200 ticks, and never sends the daylight cycle game rule, so
// a stopped server clock alone leaves each client advancing its own sky for ten
// seconds and snapping back. A player in the pit is therefore also told to stop
// its own cycle, and to start it again on leaving for another level. Both are
// sent at MONITOR, so a cancelled or redirected teleport has settled first.
// Entering a level, core sends its time after the move, which follows the rule.
// A join sends the time itself, after the rule, so drift gathered while the
// client loaded is corrected at once.
//
// Script plugins enable after core has loaded every level the instance names
// and before it opens a network interface, so the sweep in onEnable() reaches
// the pit before anyone joins. A level loaded later fires WorldLoadEvent. An
// instance without a level named pit does nothing and sends nothing.

declare(strict_types=1);

namespace riftal\infra\pittime;

use pocketmine\event\entity\EntityTeleportEvent;
use pocketmine\event\EventPriority;
use pocketmine\event\player\PlayerJoinEvent;
use pocketmine\event\world\WorldLoadEvent;
use pocketmine\network\mcpe\protocol\GameRulesChangedPacket;
use pocketmine\network\mcpe\protocol\types\BoolGameRule;
use pocketmine\player\Player;
use pocketmine\plugin\PluginBase;
use pocketmine\world\World;
use function sprintf;

final class Main extends PluginBase{

	public const LEVEL = "pit";
	public const TIME = 12000;
	public const RULE = "dodaylightcycle";

	/**
	 * What a client's own day cycle should become when its player moves from
	 * the level folder $from, null on a join, to the level folder $to: false
	 * on reaching the pit, true on leaving it, null where nothing changes.
	 */
	public static function dayCycle(?string $from, string $to) : ?bool{
		$leaving = $from === self::LEVEL;
		if($to === self::LEVEL){
			return $leaving ? null : false;
		}
		return $leaving ? true : null;
	}

	protected function onEnable() : void{
		$events = $this->getServer()->getPluginManager();
		$events->registerEvent(
			WorldLoadEvent::class,
			function(WorldLoadEvent $event) : void{
				$this->hold($event->getWorld());
			},
			EventPriority::LOWEST,
			$this
		);
		$events->registerEvent(
			PlayerJoinEvent::class,
			function(PlayerJoinEvent $event) : void{
				$this->onJoin($event->getPlayer());
			},
			EventPriority::MONITOR,
			$this
		);
		$events->registerEvent(
			EntityTeleportEvent::class,
			function(EntityTeleportEvent $event) : void{
				$this->onTeleport($event);
			},
			EventPriority::MONITOR,
			$this
		);
		foreach($this->getServer()->getWorldManager()->getWorlds() as $world){
			$this->hold($world);
		}
	}

	private function hold(World $world) : void{
		if($world->getFolderName() !== self::LEVEL){
			return;
		}
		$stored = $world->getTime();
		$world->setTime(self::TIME);
		$world->stopTime();
		$this->getLogger()->info(sprintf(
			"level %s: stored time %d, held at %d",
			$world->getFolderName(),
			$stored,
			$world->getTime()
		));
	}

	private function onJoin(Player $player) : void{
		if(!$player->isConnected()){
			return;
		}
		$world = $player->getWorld();
		$cycle = self::dayCycle(null, $world->getFolderName());
		if($cycle === null){
			return;
		}
		$this->send($player, $cycle);
		$player->getNetworkSession()->syncWorldTime($world->getTime());
	}

	private function onTeleport(EntityTeleportEvent $event) : void{
		$player = $event->getEntity();
		if(!$player instanceof Player || !$player->isConnected()){
			return;
		}
		$cycle = self::dayCycle(
			$event->getFrom()->getWorld()->getFolderName(),
			$event->getTo()->getWorld()->getFolderName()
		);
		if($cycle !== null){
			$this->send($player, $cycle);
		}
	}

	private function send(Player $player, bool $cycle) : void{
		$player->getNetworkSession()->sendDataPacket(
			GameRulesChangedPacket::create([self::RULE => new BoolGameRule($cycle, false)])
		);
	}
}
