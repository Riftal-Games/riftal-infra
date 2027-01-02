<?php
/**
 * Prints price-samples.json: the titles, bodies and button texts riftal-game's lib and economy
 * write for the price page, the count pages and the stack in the hand, which the pack self-test
 * draws through the pack's own visibility tests.
 *
 * Usage: php price-samples.php <riftal-game checkout>/lib <its commit> > price-samples.json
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

use RiftalGames\Lib\Screen\BoxLine;
use RiftalGames\Lib\Screen\PageRow;
use RiftalGames\Lib\Screen\RowButton;
use RiftalGames\Lib\Screen\ScreenButton;
use RiftalGames\Lib\Screen\ScreenLayout;

function row(string $name, RowButton $b, string $small, string $right, ?int $item = null, array $lines = [], array $about = []) : PageRow{
	return new PageRow($name, $b, $small, $right, $lines, null, $about, $item);
}

$coin = "\u{E300}";
$out = ["source" => "riftal-game " . $argv[2] . ", lib/src/RiftalGames/Lib/Screen"];
$out["price_rows"] = [
	ScreenButton::pageRow("p1", row("$coin 450", RowButton::gold("Sell for $coin 405"), "450 each", "Pay office pays", 306 * 65536, [new BoxLine("You get", 405), new BoxLine("Tax", 45)], ["Listed until it sells."]))->text,
	ScreenButton::pageRow("p2", row("$coin 300", RowButton::gold("Sell for $coin 270"), "just under the cheapest", "sells first", 306 * 65536))->text,
	ScreenButton::pageRow("p3", row("Sell now: $coin 64", RowButton::gold("Sell now"), "a buyer pays 8 each", "at once", null))->text,
];
$out["back"] = ScreenButton::back("b")->text;
$out["tab"] = ScreenButton::tab("t", "Usual")->text;
$out["tab_in_use"] = ScreenButton::tab("t", "Usual", true)->text;
$out["hand_sell"] = ScreenButton::hand("h", row("64 Cobblestone", RowButton::gold("Sell this"), "In your hand", "", 4 * 65536, [], ["Sell it to other players for coins."]))->text;
$out["hand_cannot"] = ScreenButton::hand("h", row("64 Cobblestone", RowButton::cannot("This item can't be sold"), "In your hand", "", 4 * 65536, [], ["Sell it to other players for coins."]))->text;
$out["hand_bare"] = ScreenButton::hand("h", row("Stone Sword", RowButton::gold("Sell this"), "In your hand", "", null, [], ["Sell it to other players for coins."]))->text;
$out["tile_gang"] = ScreenButton::pageRow("g", row("Marrow", RowButton::none(), "member", "online"))->text;

$cases = [
	[ScreenLayout::Price, false, "", "Pick a price. You can take it back until it sells."],
	[ScreenLayout::Price, true, "No price to pick here. Try Usual.", ""],
	[ScreenLayout::Count, false, "", "Pick how many."],
	[ScreenLayout::Count, true, "Nothing to pick.", ""],
	[ScreenLayout::Listings, false, "", ""],
	[ScreenLayout::Listings, true, "", ""],
];
$heads = [];
foreach($cases as [$l, $empty, $when, $hint]){
	[$title, $body] = $l->head(1234, $empty, null, $when, $hint);
	$heads[] = ["layout" => $l->name, "empty" => $empty, "title" => $title, "body" => $body];
}
$out["heads"] = $heads;
echo json_encode($out, JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES), "\n";
