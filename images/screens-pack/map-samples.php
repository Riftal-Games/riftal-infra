<?php
/**
 * Prints map-samples.json: the title, body and 25 square texts riftal-game's lib writes for the
 * plot map, with the field table, which the pack self-test compares with fields.json and draws
 * through the pack's own visibility tests.
 *
 * Usage: php map-samples.php <riftal-game checkout>/lib <its commit> > map-samples.json
 */
declare(strict_types=1);

$lib = $argv[1];
spl_autoload_register(function(string $c) use ($lib) : void{
	$p = "RiftalGames\\Lib\\";
	if(str_starts_with($c, $p)){
		$f = $lib . "/src/RiftalGames/Lib/" . str_replace("\\", "/", substr($c, strlen($p))) . ".php";
		if(is_file($f)){
			require $f;
		}
	}
});

use RiftalGames\Lib\Screen\MapSquare;

$out = ["source" => "riftal-game " . $argv[2] . ", lib/src/RiftalGames/Lib/Screen/MapSquare.php", ...MapSquare::samples()];
echo json_encode($out, JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), "\n";
