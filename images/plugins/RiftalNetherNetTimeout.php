<?php

/**
 * @name RiftalNetherNetTimeout
 * @main riftal\infra\nethernet\Main
 * @version 0.1.0
 * @api 5.0.0
 * @softdepend RiftalCustody
 * @description Gives a NetherNet negotiation 30 s to open its data channels, so a first join is not lost while the client asks whether to trust the server, and lets one address hold six unfinished ones.
 */

// The softdepend keeps RiftalCustody enabled until this plugin has disabled
// (ADR 013, item 2).
//
// Core runs the configurator on the NetherNet thread, which inherits no class
// from the main thread and has no class loader path to a script plugin.
// pmmpthread copies the configurator's class there with the object, and
// nethernet-timeout/selftest.sh boots the core to hold that.

declare(strict_types=1);

namespace riftal\infra\nethernet;

use pocketmine\nethernet\server\ServerConfiguration;
use pocketmine\network\mcpe\nethernet\NetherNetServerConfigurator;
use pocketmine\network\mcpe\nethernet\NetherNetTransport;
use pocketmine\plugin\PluginBase;
use function sprintf;

final class ChannelTimeoutConfigurator extends NetherNetServerConfigurator{

	// A client joining a server key it has not seen sends its offer and then
	// waits on a "Trust this server?" dialog, so the default 5 s ends the first
	// join while a person is still reading. Each pending negotiation holds one of
	// a limited number of slots for this long, so it is no longer than a person
	// plausibly needs (PocketMine-MP#289).
	public const CHANNEL_TIMEOUT = 30.0;

	// How many negotiations one address may have unfinished. A connection whose
	// data channels are open is finished and holds no place. NetherNet blocks an
	// address that asks for one more for 5 minutes, so six leaves room for a
	// home where four people join for the first time together and two of them
	// have to try again within CHANNEL_TIMEOUT.
	public const MAX_NEGOTIATIONS_PER_ADDRESS = 6;

	public function configure(ServerConfiguration $defaults) : ServerConfiguration{
		return new ServerConfiguration(
			identityProvider: $defaults->identityProvider,
			logger: $defaults->logger,
			identityVerifier: $defaults->identityVerifier,
			transportFactory: $defaults->transportFactory,
			budget: $defaults->budget,
			gatheringTimeout: $defaults->gatheringTimeout,
			channelTimeout: self::CHANNEL_TIMEOUT,
			maxRemoteCandidates: $defaults->maxRemoteCandidates,
			maxNegotiations: $defaults->maxNegotiations,
			maxNegotiationsPerAddress: self::MAX_NEGOTIATIONS_PER_ADDRESS,
			advertisedAddresses: $defaults->advertisedAddresses
		);
	}
}

final class Main extends PluginBase{

	protected function onEnable() : void{
		// Core registers the transport whether or not transport.name lists it,
		// and reads the configurator only when NetherNet starts.
		$transport = $this->getServer()->getNetwork()->getTransport(NetherNetTransport::NAME);
		if(!$transport instanceof NetherNetTransport){
			throw new \LogicException("Core registers no NetherNet transport");
		}
		$transport->setConfigurator(new ChannelTimeoutConfigurator());
		$this->getLogger()->info(sprintf(
			"NetherNet channel timeout %.1F s, %d unfinished negotiations per address",
			ChannelTimeoutConfigurator::CHANNEL_TIMEOUT,
			ChannelTimeoutConfigurator::MAX_NEGOTIATIONS_PER_ADDRESS
		));
	}
}
