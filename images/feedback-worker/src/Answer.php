<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use function intdiv;

/** What Discord answered a request: no body, no header and no address, only what the worker acts on. */
final class Answer{

	/**
	 * @param int $status 0 when nothing came back
	 * @param float $wait seconds a 429 asks for
	 * @param ?string $id of the message a post made, when the answer holds one of 1 to 20 digits
	 * @param ?int $code Discord's own, of an error answer
	 */
	public function __construct(public readonly int $status, public readonly float $wait = 0.0, public readonly ?string $id = null, public readonly ?int $code = null){}

	public function taken() : bool{
		return intdiv($this->status, 100) === 2;
	}
}
