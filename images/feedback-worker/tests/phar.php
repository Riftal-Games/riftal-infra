<?php

/*
 * Packs riftal-game's feedback/resources as RiftalFeedback.phar holds it.
 *   php -d phar.readonly=0 phar.php <riftal-game>/feedback <out.phar>
 */

declare(strict_types=1);

$phar = new Phar($argv[2]);
$phar->buildFromDirectory($argv[1], '~/resources/~');
$phar->setStub("<?php __HALT_COMPILER();");
