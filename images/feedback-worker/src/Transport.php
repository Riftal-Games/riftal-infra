<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use Fiber;
use GuzzleHttp\Client;
use GuzzleHttp\Exception\TransferException;
use GuzzleHttp\Handler\CurlMultiHandler;
use GuzzleHttp\HandlerStack;
use GuzzleHttp\Promise\PromiseInterface;
use Psr\Http\Client\ClientInterface;
use Psr\Http\Message\RequestInterface;
use Psr\Http\Message\ResponseInterface;
use function intdiv;
use const CURLOPT_FORBID_REUSE;
use const CURLOPT_FRESH_CONNECT;

/** Guzzle for the SDK, suspending the calling fiber while a request runs, so one process has several in flight. */
final class Transport implements ClientInterface{

	private readonly CurlMultiHandler $curl;
	private readonly Client $guzzle;

	public function __construct(int $timeout){
		$this->curl = new CurlMultiHandler(["select_timeout" => 0.05]);
		// A new connection each time: curl sends a request again by itself when the connection it reuses has died.
		$this->guzzle = new Client(["handler" => HandlerStack::create($this->curl), "timeout" => $timeout, "http_errors" => false, "allow_redirects" => false,
			"curl" => [CURLOPT_FRESH_CONNECT => true, CURLOPT_FORBID_REUSE => true]]);
	}

	public function sendRequest(RequestInterface $request) : ResponseInterface{
		$promise = $this->guzzle->sendAsync($request);
		while($promise->getState() === PromiseInterface::PENDING){
			Fiber::suspend();
		}
		$response = $promise->wait();
		// The SDK would send the words again, to whatever address the reply names.
		if(intdiv($response->getStatusCode(), 100) === 3){
			throw new TransferException("redirected");
		}
		return $response;
	}

	/** Moves every request on, waiting up to 50 ms for one to have news. */
	public function tick() : void{
		$this->curl->tick();
	}
}
