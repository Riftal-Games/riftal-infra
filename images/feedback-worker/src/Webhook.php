<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use GuzzleHttp\Psr7\Request;
use Throwable;
use function intdiv;
use function is_array;
use function is_float;
use function is_int;
use function json_decode;
use function max;
use function min;
use function preg_match;
use function rtrim;
use function substr;

/**
 * Discord's webhook for alerts. Its address is read from a file and goes to no
 * log, row or error. Neither does anything Discord answers, apart from how
 * long to wait.
 */
final class Webhook{

	/** The one address tests use. Only with it may another origin than Discord's be named. */
	public const TEST_ADDRESS = "https://discord.com/api/webhooks/1234567890/canary-test-token";

	private const ADDRESS = '~\Ahttps://(?:(?:canary\.|ptb\.)?discord(?:app)?\.com)(/api(?:/v\d+)?/webhooks/\d+/[\w-]+)\z~';

	/** The most a rate limit's answer can put a retry off, in seconds. Older versions of Discord's API name the wait in milliseconds. */
	private const LONGEST_WAIT = 120;

	private ?string $url = null;
	private bool $test = false;

	public function __construct(private readonly KeyFile $file, private readonly Transport $transport, private readonly Log $log, private readonly string $testOrigin){}

	/** Reads the file when it has changed, and says whether it had. */
	public function refresh() : bool{
		if(!$this->file->read()){
			return false;
		}
		$address = $this->file->key;
		$this->url = null;
		$this->test = false;
		if($address === null){
			return true;
		}
		if(preg_match(self::ADDRESS, $address, $parts) !== 1){
			$this->log->write("the webhook is not an https address of Discord's");
			return true;
		}
		$this->test = $address === self::TEST_ADDRESS;
		if($this->testOrigin !== "" && !$this->test){
			$this->log->write("the webhook is not posted to another origin than Discord's");
			return true;
		}
		$this->url = $this->test && $this->testOrigin !== "" ? rtrim($this->testOrigin, "/") . $parts[1] : $address;
		return true;
	}

	/** Moves the requests on. */
	public function tick() : void{
		$this->transport->tick();
	}

	public function ready() : bool{
		return $this->url !== null;
	}

	/** Whether the address is the canary tests use, which also lets them speed the pacing up. */
	public function isTest() : bool{
		return $this->test;
	}

	/**
	 * Posts $json, or reads the webhook when it is null. Runs in a fiber, which
	 * the transport suspends while the request is out.
	 *
	 * @return array{bool, float} whether Discord took it, and how long it asked to wait
	 */
	public function send(?string $json) : array{
		if($this->url === null){
			return [false, 0.0];
		}
		try{
			// Without wait=true a message Discord does not save still answers with success.
			$response = $this->transport->sendRequest(new Request($json === null ? "GET" : "POST", $json === null ? $this->url : "$this->url?wait=true",
				["Content-Type" => "application/json", "User-Agent" => "riftal-feedback-worker"], $json));
			$status = $response->getStatusCode();
			$wait = $status === 429 ? self::wait($response->getHeaderLine("Retry-After"), substr((string) $response->getBody(), 0, 4096)) : 0.0;
		}catch(Throwable){
			return [false, 0.0];
		}
		return [intdiv($status, 100) === 2, $wait];
	}

	/** @param string $header the Retry-After header, seconds */
	public static function wait(string $header, string $body) : float{
		$answer = json_decode($body, true);
		$seconds = is_array($answer) ? $answer["retry_after"] ?? null : null;
		$seconds = is_int($seconds) || is_float($seconds) ? $seconds : (preg_match('/\A\d+(\.\d+)?\z/', $header) === 1 ? (float) $header : 0.0);
		return max(0.0, min((float) $seconds, self::LONGEST_WAIT));
	}
}
