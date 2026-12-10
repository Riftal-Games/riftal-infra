#!/bin/bash
# The `instance-b` service's command in images/compose.yaml. instance-b loads
# RiftalEconomy, so a sale made on its plots settles against the same shared
# balance ledger as one made on `instance` (spec 017 criterion 20, ADR 022,
# riftal-infra#348). It loads RiftalPlots too, so a claim made there is written
# to the shared database through the plots login (spec 017 criterion 4,
# riftal-infra#345); it hosts `plots_b`, never the `plots` level. RiftalEffects
# loads on every instance, so a preference chosen on one holds on the other
# (spec 030). RiftalMines, RiftalRanks and RiftalGangs serve `instance`'s
# worlds alone and stay off it.
#
# start-instance.sh loads whichever of its optional phars sit beside it, on top
# of every plugin at the top of /plugins. A copy staged in this container's own
# filesystem with RiftalEconomy, RiftalPlots and RiftalEffects alone beside it
# gives instance-b that roster, with the same config copy and the same refusal
# of a missing RIFTAL_DB_PASSWORD_<NAME> as `instance`, and writes nothing into
# the ./plugins bind both instances share. RiftalItems is at the top of /plugins
# and so in both rosters; only its config has to be staged.
set -euo pipefail

only=/plugins/instance-only
staged="$(mktemp -d)"
cp "$only/start-instance.sh" "$staged/"
if [ -f "$only/RiftalEconomy.phar" ]; then
	cp "$only/RiftalEconomy.phar" "$only/RiftalEconomy.config.yml" "$staged/"
fi
if [ -f "$only/RiftalPlots.phar" ]; then
	cp "$only/RiftalPlots.phar" "$only/RiftalPlots.config.yml" "$staged/"
fi
if [ -f "$only/RiftalEffects.phar" ]; then
	cp "$only/RiftalEffects.phar" "$only/RiftalEffects.config.yml" "$staged/"
fi
if [ -f "$only/RiftalItems.config.yml" ]; then
	cp "$only/RiftalItems.config.yml" "$staged/"
fi
exec bash "$staged/start-instance.sh"
