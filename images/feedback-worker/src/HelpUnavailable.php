<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use RuntimeException;

/** The plugin's help files do not say what /ask may spend, so the worker answers no help question. */
final class HelpUnavailable extends RuntimeException{}
