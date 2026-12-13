<?php

/**
 * @name RuleProbe
 * @main riftal\infra\pittime\rule\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalPitTime
 */

// Loaded by selftest.sh beside RiftalPitTime, in a boot whose default level is
// pit. It stands in for a client's session and logs what core would have sent
// it when RiftalPitTime handles a join or a teleport between the two levels,
// each event fired through the core's own event dispatch. The player is built
// without its constructor and has no socket: the packets are the objects core
// would encode, not bytes a client has decoded.

declare(strict_types=1);

namespace riftal\infra\pittime\rule;

use Closure;
use pocketmine\event\entity\EntityTeleportEvent;
use pocketmine\event\EventPriority;
use pocketmine\event\player\PlayerJoinEvent;
use pocketmine\network\mcpe\NetworkSession;
use pocketmine\network\mcpe\protocol\ClientboundPacket;
use pocketmine\network\mcpe\protocol\GameRulesChangedPacket;
use pocketmine\network\mcpe\protocol\SetTimePacket;
use pocketmine\network\mcpe\protocol\types\BoolGameRule;
use pocketmine\player\Player;
use pocketmine\plugin\PluginBase;
use pocketmine\scheduler\ClosureTask;
use pocketmine\world\Position;
use pocketmine\world\World;
use ReflectionClass;
use RuntimeException;
use function count;
use function implode;
use function sprintf;

/** Records the game rules and times core sends, in the order it sends them. */
final class RecordingSession extends NetworkSession{

	/** @var list<string> */
	public array $sent = [];

	public function __construct(){
	}

	public function sendDataPacket(ClientboundPacket $packet, bool $immediate = false) : bool{
		if($packet instanceof GameRulesChangedPacket){
			foreach($packet->gameRules as $name => $rule){
				$this->sent[] = sprintf("rule %s=%s", $name, $rule instanceof BoolGameRule ? ($rule->getValue() ? "1" : "0") : "other");
			}
		}elseif($packet instanceof SetTimePacket){
			$this->sent[] = sprintf("time %d", $packet->time);
		}
		return true;
	}
}

final class ProbePlayer extends Player{

	public RecordingSession $probeSession;

	public World $probeWorld;

	public bool $probeConnected = true;

	public function getNetworkSession() : NetworkSession{
		return $this->probeSession;
	}

	public function isConnected() : bool{
		return $this->probeConnected;
	}

	public function getWorld() : World{
		return $this->probeWorld;
	}

	public function __destruct(){
	}
}

final class Main extends PluginBase{

	private bool $refuse = false;

	protected function onEnable() : void{
		$this->getServer()->getPluginManager()->registerEvent(
			EntityTeleportEvent::class,
			function(EntityTeleportEvent $event) : void{
				if($this->refuse){
					$event->cancel();
				}
			},
			EventPriority::HIGHEST,
			$this
		);
		$this->getScheduler()->scheduleDelayedTask(new ClosureTask($this->probe(...)), 10);
	}

	private function probe() : void{
		$worlds = $this->getServer()->getWorldManager();
		if(!$worlds->loadWorld("other")){
			throw new RuntimeException("level other did not load");
		}
		$pit = $worlds->getWorldByName("pit");
		$other = $worlds->getWorldByName("other");
		if($pit === null || $other === null){
			throw new RuntimeException("levels pit and other are not both loaded");
		}

		$join = static function(ProbePlayer $player) : void{
			(new PlayerJoinEvent($player, ""))->call();
		};
		$move = static function(World $from, World $to) : Closure{
			return static function(ProbePlayer $player) use ($from, $to) : void{
				(new EntityTeleportEvent($player, new Position(0.5, 64.0, 0.5, $from), new Position(0.5, 64.0, 0.5, $to)))->call();
			};
		};

		$this->trial("join-pit", $pit, $join);
		$this->trial("join-other", $other, $join);
		$this->trial("join-pit-disconnected", $pit, $join, false);
		$this->trial("pit-to-other", $pit, $move($pit, $other));
		$this->trial("other-to-pit", $other, $move($other, $pit));
		$this->trial("pit-to-pit", $pit, $move($pit, $pit));
		$this->refuse = true;
		$this->trial("other-to-pit-refused", $other, $move($other, $pit));
		$this->refuse = false;

		$table = [];
		foreach([[null, "pit"], [null, "other"], ["pit", "pit"], ["pit", "other"], ["other", "pit"], ["other", "third"]] as [$from, $to]){
			$cycle = \riftal\infra\pittime\Main::dayCycle($from, $to);
			$table[] = sprintf("%s>%s=%s", $from ?? "join", $to, $cycle === null ? "none" : ($cycle ? "1" : "0"));
		}
		$this->getLogger()->info("rule-probe table " . implode(" ", $table));
		$this->getServer()->shutdown();
	}

	private function trial(string $label, World $start, Closure $act, bool $connected = true) : void{
		$player = (new ReflectionClass(ProbePlayer::class))->newInstanceWithoutConstructor();
		$player->probeSession = new RecordingSession();
		$player->probeWorld = $start;
		$player->probeConnected = $connected;
		$act($player);
		$this->getLogger()->info(sprintf(
			"rule-probe %s sent=%s",
			$label,
			count($player->probeSession->sent) === 0 ? "none" : implode(",", $player->probeSession->sent)
		));
	}
}
