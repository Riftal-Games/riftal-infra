<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use PHPUnit\Framework\TestCase;

final class ProcessesTest extends TestCase{

	private const ADDRESS = "127.0.0.1:8904";

	private string $folder;

	protected function setUp() : void{
		$this->folder = sys_get_temp_dir() . "/" . uniqid("processes");
		mkdir($this->folder);
	}

	protected function tearDown() : void{
		foreach(glob("{$this->folder}/*") as $path){
			unlink($path);
		}
		rmdir($this->folder);
	}

	/**
	 * Starts a server on ADDRESS that runs $onTerm when it is told to end, and waits until it answers.
	 *
	 * @return resource
	 */
	private function serve(string $onTerm){
		file_put_contents("{$this->folder}/server.php", '<?php
			pcntl_async_signals(true);
			$server = stream_socket_server("tcp://' . self::ADDRESS . '");
			pcntl_signal(SIGTERM, static function() : void{ ' . $onTerm . ' });
			while(true){
				@stream_socket_accept($server, 1);
			}');
		$process = proc_open([PHP_BINARY, "{$this->folder}/server.php"], [], $pipes);
		for($end = microtime(true) + 30; @fsockopen("tcp://" . self::ADDRESS) === false; usleep(50_000)){
			self::assertLessThan($end, microtime(true), "no server");
		}
		return $process;
	}

	/** A server that needs a second to end has let go of its port by the time end() returns. */
	public function testItWaitsForASlowServerToEnd() : void{
		$server = $this->serve('usleep(1_000_000); exit;');
		$start = microtime(true);
		Processes::end($server);
		self::assertGreaterThanOrEqual(0.9, microtime(true) - $start);
		self::assertFalse(@fsockopen("tcp://" . self::ADDRESS), "the port still answers");
	}

	/** A server that ignores the signal is killed after the wait, and the call returns. */
	public function testItKillsAServerThatIgnoresTheSignal() : void{
		$server = $this->serve('');
		$start = microtime(true);
		Processes::end($server, seconds: 1);
		self::assertLessThan(10, microtime(true) - $start);
		self::assertGreaterThanOrEqual(0.9, microtime(true) - $start);
		self::assertFalse(@fsockopen("tcp://" . self::ADDRESS), "the port still answers");
	}

	/** The stand-in's child, held on a request, has closed the listening socket, so it neither holds the port nor makes proc_close() wait. */
	public function testAStandInWithARequestInFlightLetsGoOfItsPort() : void{
		file_put_contents("{$this->folder}/reply", json_encode(["status" => 200, "headers" => [], "body" => "x"]));
		file_put_contents("{$this->folder}/hold", "");
		touch("{$this->folder}/requests");
		$server = proc_open([PHP_BINARY, __DIR__ . "/api.php", self::ADDRESS, $this->folder], [], $pipes);
		for($end = microtime(true) + 30; ($client = @fsockopen("tcp://" . self::ADDRESS)) === false; usleep(50_000)){
			self::assertLessThan($end, microtime(true), "no stand-in");
		}
		fwrite($client, "GET / HTTP/1.1\r\nContent-Length: 0\r\n\r\n");
		for($end = microtime(true) + 30; (int) filesize("{$this->folder}/requests") === 0; usleep(50_000), clearstatcache()){
			self::assertLessThan($end, microtime(true), "the request is not held");
		}
		$start = microtime(true);
		Processes::end($server);
		self::assertLessThan(5, microtime(true) - $start);
		self::assertFalse(@fsockopen("tcp://" . self::ADDRESS), "the port still answers");
		unlink("{$this->folder}/hold");
		fclose($client);
	}
}
