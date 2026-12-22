#!/bin/bash
# Sourced, never run. The dev and test plugins no release may carry or load.
# deploy/release-image.sh reads this file before it builds, and the image
# carries it at /opt/riftal/boot for start-release.sh to read on every boot.
# deploy/riftal-deploy.sh is copied to a host as one file, so it holds a copy of
# the block below, and dev-plugins-selftest.sh fails when the two differ.

# dev-plugins begin
# RiftalCapture itself ships: every backup needs it (ADR 015).
DEV_PLUGINS=('RiftalDev*' 'RiftalCapture?*' 'DesignBridge*' 'DevTools*' 'DevFaults*' '*Probe*' 'CustodyShutdown*')

# $1 a plugin's file name or declared name. Succeeds when it is a dev plugin's,
# in any letter case.
dev_plugin() {
  local name="${1,,}" pattern
  name="${name%.phar}"
  name="${name%.php}"
  for pattern in "${DEV_PLUGINS[@]}"; do
    # shellcheck disable=SC2053
    if [[ "$name" == ${pattern,,} ]]; then return 0; fi
  done
  return 1
}

# Reads "<file><tab><declared name>" lines and prints one line for each that is
# a dev plugin.
dev_plugin_matches() {
  local file name
  while IFS=$'\t' read -r file name; do
    if dev_plugin "$file"; then
      printf '%s\n' "$file"
    elif dev_plugin "$name"; then
      printf '%s, which declares the name %s\n' "$file" "$name"
    fi
  done
}

# PHP for `php -r`, with a plugin folder as its argument. Prints a
# "<file><tab><declared name>" line for each entry, the name as core reads it:
# from plugin.yml in a phar, from the @name lines of a script. Exits 1, with the
# reason on stderr, for a folder it cannot list, one that holds nothing and a
# plugin whose name it cannot read.
DEV_PLUGIN_SCAN='
$dir = $argv[1] ?? "";
$files = is_dir($dir) ? array_diff(scandir($dir), [".", ".."]) : [];
if ($files === []) {
  fwrite(STDERR, "no plugin can be listed in \"$dir\"\n");
  exit(1);
}
$status = 0;
foreach ($files as $file) {
  $names = [""];
  $kind = strtolower(pathinfo($file, PATHINFO_EXTENSION));
  if ($kind === "phar") {
    $text = @file_get_contents("phar://$dir/$file/plugin.yml");
    $yml = $text === false ? null : @yaml_parse($text);
    $names = [is_array($yml) ? ($yml["name"] ?? null) : null];
  } elseif ($kind === "php") {
    $text = (string) @file_get_contents("$dir/$file");
    preg_match_all("~(*ANYCRLF)^[\\t ]*(?:/?\\*+[\\t ]*)?@name[\\t ]+(.+?)[\\t ]*(?:\\*/)?[\\t ]*$~m", $text, $found);
    $names = $found[1] === [] ? [null] : $found[1];
  }
  foreach ($names as $name) {
    if ($name !== "" && (!is_scalar($name) || preg_match("~^[A-Za-z0-9 _.-]+$~D", (string) $name) !== 1)) {
      fwrite(STDERR, "$file: its plugin name cannot be read\n");
      $status = 1;
      continue;
    }
    echo $file, "\t", $name, "\n";
  }
}
exit($status);
'
# dev-plugins end
