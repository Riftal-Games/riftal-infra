<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use Fiber;
use GuzzleHttp\Psr7\Request;
use PHPUnit\Framework\TestCase;
use Psr\Http\Client\ClientExceptionInterface;
use riftal\infra\feedback\Transport;

final class TransportTest extends TestCase{

	/**
	 * A server that answers the first request and drops the connection at the
	 * next one on it. Curl would send that one again by itself, a second call
	 * for one reservation.
	 */
	public function testARequestIsNeverSentTwice() : void{
		$server = stream_socket_server("tcp://127.0.0.1:0");
		self::assertNotFalse($server);
		$transport = new Transport(60);
		$open = [];
		$served = [];
		$requests = 0;
		for($call = 1; $call <= 2; $call++){
			$fiber = new Fiber(static function() use ($transport, $server) : void{
				try{
					$transport->sendRequest(new Request("POST", "http://" . stream_socket_get_name($server, false), [], "words"));
				}catch(ClientExceptionInterface){
				}
			});
			$fiber->start();
			while(!$fiber->isTerminated()){
				$transport->tick();
				$read = [$server, ...$open];
				$none = null;
				stream_select($read, $none, $none, 0);
				foreach($read as $socket){
					if($socket === $server){
						$open[] = stream_socket_accept($server);
						continue;
					}
					$id = (int) $socket;
					$data = fread($socket, 8192);
					if($data !== false && str_contains($data, "POST ")){
						$requests++;
						if(!isset($served[$id])){
							$served[$id] = true;
							fwrite($socket, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}");
							continue;
						}
					}
					if($data === "" || isset($served[$id]) && str_contains((string) $data, "POST ")){
						fclose($socket);
						$open = array_values(array_filter($open, static fn($other) : bool => $other !== $socket));
					}
				}
				$fiber->resume();
			}
		}
		self::assertSame(2, $requests);
	}
}
