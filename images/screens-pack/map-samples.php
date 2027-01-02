<?php
/**
 * Prints map-samples.json: the title, body and 25 square texts riftal-game's lib writes for the
 * plot map, with the field table, and the 26th button the map sends while no square is chosen,
 * gold and with a reason in its place. The pack self-test compares the field table with
 * fields.json and draws the texts through the pack's own visibility tests. A map without the
 * 26th button is the 25 squares alone.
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
use RiftalGames\Lib\Screen\PageRow;
use RiftalGames\Lib\Screen\RowButton;
use RiftalGames\Lib\Screen\ScreenButton;

$make = static fn(RowButton $button) : string => ScreenButton::hand(null, new PageRow("Make a shop chest", $button))->text;
$out = ["source" => "riftal-game " . $argv[2] . ", lib/src/RiftalGames/Lib/Screen/MapSquare.php", ...MapSquare::samples(),
	"make" => $make(RowButton::gold("Make a shop chest")),
	"make_refused" => $make(RowButton::cannot("Walk out of the main gate first.")),
	"make_label" => "Make a shop chest", "make_reason" => "Walk out of the main gate first."];
echo json_encode($out, JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), "\n";
