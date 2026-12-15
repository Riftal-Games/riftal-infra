<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

/** One request to the webhook: the message, and the file that goes with it when the words do not fit in it. */
final class Post{

	public const FILE_NAME = "feedback.txt";

	public function __construct(public readonly string $json, public readonly ?string $file = null){}
}
