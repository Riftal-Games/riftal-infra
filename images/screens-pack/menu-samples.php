<?php
/**
 * Prints menu-samples.json: the title and the row texts riftal-game's lib writes for the
 * Prison Menu, with the words each row carries, which the pack self-test draws through the
 * pack's own visibility tests and measures against the smallest window.
 *
 * Usage: php menu-samples.php <riftal-game checkout>/lib <its commit> > menu-samples.json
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

use RiftalGames\Lib\Screen\MenuIcon;
use RiftalGames\Lib\Screen\MenuRow;
use RiftalGames\Lib\Screen\ScreenText;

$rows = [
	["Auction house", "buy and sell with players", MenuIcon::AuctionHouse, "24 for sale", false],
	["Auction house", "buy and sell with players", MenuIcon::AuctionHouse, "3 waiting", true],
	["Gang", "your team", MenuIcon::Gang, "Iron Row", false],
	["Gang", "your team", MenuIcon::Gang, "2 want to join", true],
	["Gang", "your team", MenuIcon::Gang, "Iron Row Mining Co", false],
	["Gang", "your team", MenuIcon::Gang, "", false],
	["Plot", "your land outside the gate", MenuIcon::Plot, "3 of 25 squares", false],
	["Plot", "your land outside the gate", MenuIcon::Plot, "not claimed", false],
	["Help", "answers, reports, your say", MenuIcon::Help, "", false],
	["Help", "answers, reports, your say", MenuIcon::Help, "1 question", true],
	["Settings", "sound, screen, guide", MenuIcon::Settings, "", false],
];
$out = ["source" => "riftal-game " . $argv[2] . ", lib/src/RiftalGames/Lib/Screen/MenuRow.php", "title" => MenuRow::title("Prison Menu"), "rows" => []];
foreach($rows as [$name, $small, $icon, $right, $news]){
	$row = new MenuRow($name, $small, $icon, $right, $news);
	$out["rows"][] = [
		"name" => $name, "small" => $small, "right" => $right, "icon" => $icon->value, "news" => $news && $right !== "",
		"text" => $row->text,
	];
}
echo json_encode($out, JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), "\n";
