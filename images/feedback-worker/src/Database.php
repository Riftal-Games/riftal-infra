<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use mysqli;
use mysqli_result;
use mysqli_sql_exception;
use SensitiveParameter;
use function array_fill;
use function array_map;
use function count;
use function implode;
use function in_array;
use function range;
use const MYSQLI_NUM;
use const MYSQLI_OPT_CONNECT_TIMEOUT;
use const MYSQLI_OPT_READ_TIMEOUT;

/** The worker's one connection, opened when it is needed and again after it is lost. */
final class Database{

	/** A server shutting down, and a session it ended. Every client error, 2000 to 2999, is a lost connection too. */
	private const LOST = [1053, 3169, 4031];

	/** A lock wait, a deadlock and a statement someone ended, which leave the connection up. */
	private const ENDED = [1205, 1213, 1317];

	private ?mysqli $link = null;

	public function __construct(
		private readonly string $address,
		private readonly int $port,
		private readonly string $schema,
		private readonly string $user,
		#[SensitiveParameter] private readonly string $password
	){}

	/**
	 * @param list<string|int|null> $values
	 * @return list<list<string|int|null>>
	 * @throws DatabaseBusy when the same statement may succeed later, mysqli_sql_exception when it will not
	 */
	public function query(string $sql, array $values = []) : array{
		$connected = false;
		try{
			$this->link ??= $this->connect();
			$connected = true;
			$result = $this->link->execute_query($sql, $values);
			return $result instanceof mysqli_result ? $result->fetch_all(MYSQLI_NUM) : [];
		}catch(mysqli_sql_exception $e){
			$code = (int) $e->getCode();
			$lost = !$connected || $code >= 2000 && $code < 3000 || in_array($code, self::LOST, true);
			if($lost){
				$this->link = null;
			}
			throw $lost || in_array($code, self::ENDED, true) ? new DatabaseBusy("", $code) : $e;
		}
	}

	/**
	 * @param list<string|int|null> $in
	 * @return list<string|int|null> the procedure's $out OUT values
	 */
	public function call(string $procedure, array $in, int $out = 0) : array{
		$names = $out === 0 ? [] : array_map(static fn(int $n) : string => "@o$n", range(1, $out));
		$this->query("CALL $procedure(" . implode(", ", [...array_fill(0, count($in), "?"), ...$names]) . ")", $in);
		return $names === [] ? [] : $this->query("SELECT " . implode(", ", $names))[0];
	}

	private function connect() : mysqli{
		$link = new mysqli();
		$link->options(MYSQLI_OPT_CONNECT_TIMEOUT, 5);
		$link->options(MYSQLI_OPT_READ_TIMEOUT, 10);
		$link->real_connect($this->address, $this->user, $this->password, $this->schema, $this->port);
		$link->set_charset("utf8mb4");
		// Shorter than the read timeout, so a lock ends as a lock and not as a lost connection.
		$link->query("SET time_zone = '+00:00', innodb_lock_wait_timeout = 5");
		return $link;
	}
}
