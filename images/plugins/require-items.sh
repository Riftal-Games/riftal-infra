#!/bin/bash
# Runs ahead of each instance's start script and stops the boot when
# RiftalItems.phar is not built, then execs the command it was given. An
# instance without RiftalItems registers no riftal: id, so it decodes a stored
# item of one as air (riftal-pm
# docs/specs/036-custom-item-registrar-and-items.md, criterion 4). The item
# list, items.yml, is a resource inside the phar. Both instances load every
# plugin at the top of /plugins, so the phar here is in each roster. It depends
# on contracts.phar, which require-accounts.sh checks.
set -euo pipefail

phar=/plugins/RiftalItems.phar
if [ ! -s "$phar" ]; then
	echo "require-items.sh: $phar is not built; every instance loads RiftalItems (spec 036). See images/README.md, RiftalItems." >&2
	exit 1
fi

exec "$@"
