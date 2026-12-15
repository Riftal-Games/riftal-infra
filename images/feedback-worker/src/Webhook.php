<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use GuzzleHttp\Psr7\MultipartStream;
use GuzzleHttp\Psr7\Request;
use Throwable;
use function intdiv;
use function is_array;
use function is_float;
use function is_int;
use function is_string;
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

	/** A posted message is answered with all of it, which holds at most 4,000 characters. */
	private const LONGEST_BODY = 262144;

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
	 * Makes one request to the webhook, or reads it with a GET. Runs in a fiber,
	 * which the transport suspends while the request is out.
	 *
	 * @param string $suffix what follows the address: a query, or a path
	 * @param ?string $file the text of a file to attach to the message, which then goes as multipart/form-data
	 */
	public function send(string $method, string $suffix = "", ?string $json = null, ?string $file = null) : Answer{
		if($this->url === null){
			return new Answer(0);
		}
		try{
			$headers = ["Content-Type" => "application/json", "User-Agent" => "riftal-feedback-worker"];
			$body = $json;
			if($file !== null){
				$body = new MultipartStream([
					["name" => "payload_json", "contents" => (string) $json, "headers" => ["Content-Type" => "application/json"]],
					["name" => "files[0]", "contents" => $file, "filename" => Post::FILE_NAME, "headers" => ["Content-Type" => "text/plain; charset=utf-8"]],
				]);
				$headers["Content-Type"] = "multipart/form-data; boundary=" . $body->getBoundary();
			}
			$response = $this->transport->sendRequest(new Request($method, $this->url . $suffix, $headers, $body));
			$status = $response->getStatusCode();
			$body = substr((string) $response->getBody(), 0, self::LONGEST_BODY);
		}catch(Throwable){
			return new Answer(0);
		}
		$answer = json_decode($body, true);
		$answer = is_array($answer) ? $answer : [];
		$id = $answer["id"] ?? null;
		$id = $method === "POST" && intdiv($status, 100) === 2 && (is_string($id) || is_int($id)) && preg_match('/\A\d{1,20}\z/', (string) $id) === 1 ? (string) $id : null;
		$code = $answer["code"] ?? null;
		return new Answer($status, $status === 429 ? self::wait($response->getHeaderLine("Retry-After"), $body) : 0.0, $id, is_int($code) ? $code : null);
	}

	/** @param string $header the Retry-After header, seconds */
	public static function wait(string $header, string $body) : float{
		$answer = json_decode($body, true);
		$seconds = is_array($answer) ? $answer["retry_after"] ?? null : null;
		$seconds = is_int($seconds) || is_float($seconds) ? $seconds : (preg_match('/\A\d+(\.\d+)?\z/', $header) === 1 ? (float) $header : 0.0);
		return max(0.0, min((float) $seconds, self::LONGEST_WAIT));
	}
}
