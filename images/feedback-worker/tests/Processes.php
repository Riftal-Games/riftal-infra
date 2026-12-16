<?php

declare(strict_types=1);

namespace riftal\infra\feedback\tests;

use function microtime;
use function proc_close;
use function proc_get_status;
use function proc_terminate;
use function usleep;
use const SIGKILL;
use const SIGTERM;

final class Processes{

	/**
	 * Returns once $process is gone, so its port is free and the next test cannot meet it.
	 * One that has not ended after $seconds is killed, since proc_close() waits for it for ever.
	 *
	 * @param resource $process
	 */
	public static function end($process, int $signal = SIGTERM, float $seconds = 10) : void{
		proc_terminate($process, $signal);
		for($end = microtime(true) + $seconds; proc_get_status($process)["running"] && microtime(true) < $end; usleep(10_000)){
		}
		if(proc_get_status($process)["running"]){
			proc_terminate($process, SIGKILL);
		}
		proc_close($process);
	}
}
