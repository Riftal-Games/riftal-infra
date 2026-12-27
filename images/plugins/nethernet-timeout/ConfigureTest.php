<?php

// Run by selftest.sh inside the pinned core image:
// php ConfigureTest.php <RiftalNetherNetTimeout.php>

declare(strict_types=1);

require "phar:///opt/pocketmine/PocketMine-MP.phar/vendor/autoload.php";
require $argv[1];

use pocketmine\nethernet\identity\AssertionIdentityVerifier;
use pocketmine\nethernet\identity\SelfSignedIdentityProvider;
use pocketmine\nethernet\identity\ServerIdentity;
use pocketmine\nethernet\negotiation\NegotiationException;
use pocketmine\nethernet\negotiation\TransportNegotiator;
use pocketmine\nethernet\protocol\ErrorCode;
use pocketmine\nethernet\protocol\Reliability;
use pocketmine\nethernet\server\ServerConfiguration;
use pocketmine\nethernet\transport\ConnectionBudgetConfiguration;
use pocketmine\nethernet\transport\MessageChannel;
use pocketmine\nethernet\transport\PeerTransport;
use pocketmine\nethernet\transport\PeerTransportFactory;
use pocketmine\nethernet\transport\TransportState;
use pocketmine\nethernet\transport\webrtc\WebRtcTransportFactory;
use pocketmine\nethernet\utils\InternetAddress;
use riftal\infra\nethernet\ChannelTimeoutConfigurator;

const HOME = "192.0.2.10";
const SDP = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n"
	. "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\n"
	. "a=ice-ufrag:abcd\r\na=ice-pwd:abcdefghijklmnopqrstuvwx\r\na=setup:actpass\r\n"
	. "a=fingerprint:sha-256 AA:BB:CC:DD\r\na=max-message-size:262144\r\n"
	. "a=candidate:1 1 UDP 2122260223 " . HOME . " 5000 typ host\r\n";

final class OpenChannel implements MessageChannel{
	public function __construct(private readonly Reliability $reliability){}
	public function getLabel() : string{ return $this->reliability->getChannelLabel(); }
	public function getReliability() : ?Reliability{ return $this->reliability; }
	public function isOpen() : bool{ return true; }
	public function isClosed() : bool{ return false; }
	public function getMaxMessageSize() : int{ return 262144; }
	public function send(string $message) : void{}
	public function receive() : ?string{ return null; }
	public function getBufferedAmount() : int{ return 0; }
	public function getAvailableAmount() : int{ return 0; }
	public function getQueuedMessageCount() : int{ return 0; }
	public function close() : void{}
}

// A client that opens its data channels once $accepted is set.
final class ClientTransport implements PeerTransport{
	public bool $accepted = false;
	public bool $closed = false;

	public function setRemoteOffer(string $sdp) : void{}
	public function getLocalDescription() : ?string{ return SDP; }
	public function isGatheringComplete() : bool{ return true; }
	public function addRemoteCandidate(string $candidate) : void{}
	public function pollLocalCandidates() : array{ return []; }
	public function pollChannels() : array{
		return $this->accepted ? [new OpenChannel(Reliability::RELIABLE), new OpenChannel(Reliability::UNRELIABLE)] : [];
	}
	public function getState() : TransportState{
		return $this->closed ? TransportState::CLOSED : ($this->accepted ? TransportState::CONNECTED : TransportState::CONNECTING);
	}
	public function hasLostConnectivity() : bool{ return false; }
	public function getRemoteAddress() : ?InternetAddress{ return new InternetAddress(HOME, 5000, 4); }
	public function getRoundTripTime() : ?int{ return null; }
	public function getBytesSent() : int{ return 0; }
	public function getBytesReceived() : int{ return 0; }
	public function close() : void{ $this->closed = true; }
}

final class ClientTransportFactory implements PeerTransportFactory{
	/** @var list<ClientTransport> */
	public array $made = [];

	public function create(ConnectionBudgetConfiguration $budget) : PeerTransport{
		return $this->made[] = new ClientTransport();
	}
}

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
if($result->maxNegotiationsPerAddress !== 6){
	$failures[] = "maxNegotiationsPerAddress is " . var_export($result->maxNegotiationsPerAddress, true) . ", not 6";
}
$before = get_object_vars($defaults);
$after = get_object_vars($result);
if(array_keys($before) !== array_keys($after)){
	$failures[] = "the result holds other properties than the defaults";
}
foreach($before as $name => $value){
	if($name !== "channelTimeout" && $name !== "maxNegotiationsPerAddress" && ($after[$name] ?? null) !== $value){
		$failures[] = "$name is not the default's";
	}
}

// The library's own negotiator, with the configured numbers, clients that share
// one address and a clock this test moves.
$clients = new ClientTransportFactory();
$home = (new ChannelTimeoutConfigurator())->configure(new ServerConfiguration(
	identityProvider: $given["identityProvider"],
	logger: $given["logger"],
	identityVerifier: $given["identityVerifier"],
	transportFactory: $clients
));
$negotiator = new TransportNegotiator(
	$home->identityProvider, $home->identityVerifier, $home->transportFactory, $home->budget,
	$home->gatheringTimeout, $home->channelTimeout, $home->maxRemoteCandidates,
	$home->maxNegotiations, $home->maxNegotiationsPerAddress, $home->logger
);
$join = static fn(string $address = HOME) => $negotiator->beginNegotiation(SDP, "1", peerAddress: $address);
// The first tick answers the offers, the second starts the channel timeout.
$answer = static function(float $now) use ($negotiator) : void{
	$negotiator->tick($now);
	$negotiator->tick($now);
};
$expect = static function(string $what, mixed $want, mixed $got) use (&$failures) : void{
	if($got !== $want){
		$failures[] = "$what: " . var_export($got, true) . ", not " . var_export($want, true);
	}
};
$unfinished = static fn(array $joins) : int => count(array_filter($joins, static fn($n) => !$n->isFinished()));
try{
	$first = array_map(static fn() => $join(), range(1, 6));
	$answer(100.0);
	$negotiator->tick(129.0);
	$expect("clients of one address still waiting after 29 s", 6, $unfinished($first));

	foreach($clients->made as $client){
		$client->accepted = true;
	}
	$negotiator->tick(129.5);
	$expect("connections opened from one address", 6, count($negotiator->takeEstablished()));

	$second = array_map(static fn() => $join(), range(1, 6));
	$expect("addresses over their share with 6 open and 6 unfinished", [], $negotiator->takeFloodingAddresses());
	$answer(130.0);
	$refused = null;
	try{
		$join();
	}catch(NegotiationException $e){
		$refused = $e->getErrorCode();
	}
	$expect("a 7th unfinished negotiation", ErrorCode::INCOMING_CONNECTION_IGNORED, $refused);
	$join("192.0.2.11");

	$negotiator->tick(160.5);
	$expect("clients still waiting after 30.5 s", 0, $unfinished($second));
	$expect("transports closed at the timeout", 6, count(array_filter($clients->made, static fn($c) => $c->closed)));
	$join();
}catch(NegotiationException $e){
	$failures[] = "a join the limit allows was refused: " . $e->getMessage();
}

if($failures !== []){
	foreach($failures as $failure){
		echo "configure-test: FAIL: $failure", PHP_EOL;
	}
	exit(1);
}
echo "configure-test: PASS: channelTimeout 30.0, maxNegotiationsPerAddress 6, ", count($before) - 2, " other fields identical", PHP_EOL;
