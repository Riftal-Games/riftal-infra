<?php

// Run by selftest.sh inside the pinned core image:
// php ConfigureTest.php <RiftalNetherNetTimeout.php>

declare(strict_types=1);

require "phar:///opt/pocketmine/PocketMine-MP.phar/vendor/autoload.php";
require $argv[1];

use pocketmine\nethernet\identity\AssertionIdentityVerifier;
use pocketmine\nethernet\identity\SelfSignedIdentityProvider;
use pocketmine\nethernet\identity\ServerIdentity;
use pocketmine\nethernet\server\ServerConfiguration;
use pocketmine\nethernet\transport\ConnectionBudgetConfiguration;
use pocketmine\nethernet\transport\webrtc\WebRtcTransportFactory;
use riftal\infra\nethernet\ChannelTimeoutConfigurator;

// Every value differs from its constructor default, so a field the configurator
// leaves out comes back different.
$given = [
	"identityProvider" => new SelfSignedIdentityProvider(ServerIdentity::generate(), "selftest"),
	"logger" => new SimpleLogger(),
	"identityVerifier" => new AssertionIdentityVerifier(allowAnonymous: true),
	"transportFactory" => new WebRtcTransportFactory(mtu: WebRtcTransportFactory::MIN_MTU),
	"budget" => new ConnectionBudgetConfiguration(),
	"gatheringTimeout" => 3.5,
	"channelTimeout" => ServerConfiguration::DEFAULT_CHANNEL_TIMEOUT,
	"maxRemoteCandidates" => 7,
	"maxNegotiations" => 11,
	"maxNegotiationsPerAddress" => 3,
	"advertisedAddresses" => ["192.0.2.1"],
];

$failures = [];
$parameters = array_map(
	static fn(ReflectionParameter $p) : string => $p->getName(),
	(new ReflectionClass(ServerConfiguration::class))->getConstructor()->getParameters()
);
if($parameters !== array_keys($given)){
	$failures[] = "ServerConfiguration takes " . implode(",", $parameters) . ", which this test does not set one for one";
}

$defaults = new ServerConfiguration(...$given);
$result = (new ChannelTimeoutConfigurator())->configure($defaults);

if($result->channelTimeout !== 30.0){
	$failures[] = "channelTimeout is " . var_export($result->channelTimeout, true) . ", not 30.0";
}
$before = get_object_vars($defaults);
$after = get_object_vars($result);
if(array_keys($before) !== array_keys($after)){
	$failures[] = "the result holds other properties than the defaults";
}
foreach($before as $name => $value){
	if($name !== "channelTimeout" && ($after[$name] ?? null) !== $value){
		$failures[] = "$name is not the default's";
	}
}

if($failures !== []){
	foreach($failures as $failure){
		echo "configure-test: FAIL: $failure", PHP_EOL;
	}
	exit(1);
}
echo "configure-test: PASS: channelTimeout 30.0, ", count($before) - 1, " other fields identical", PHP_EOL;
