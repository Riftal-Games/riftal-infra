<?php

declare(strict_types=1);

namespace riftal\infra\feedback;

use RuntimeException;

/** The database did not take a statement that it may take later. The code is MySQL's, and there is no text. */
final class DatabaseBusy extends RuntimeException{}
