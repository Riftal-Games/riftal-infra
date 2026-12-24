# dev-stack: the second instance, `instance-b`

`images/compose.yaml` defines two instances on one image tag and one `mysql`.
`dev-stack.ps1` starts only the first, so `instance-b` is started by hand with
the command below, once `/dev-stack` has the rest running.

## Second instance (`instance-b`)

Run this alongside the primary instance, on the same
`riftal-dev` network and against the same `riftal-mysql`. Nothing here
starts a second database: `instance-b` reaches the one `mysql` service the
same way `instance` does, by network alias.

`INSTANCE_B_BIND` and `INSTANCE_B_ID` come from `images/.env`, and
`INSTANCE_B_BIND` stays `127.0.0.1`. From Git Bash in this repository, load the
file first, and again after an edit:

```sh
export MSYS_NO_PATHCONV=1
INFRA="$(cygpath -m "$PWD")"
set -a; . images/.env; set +a
```

```sh
wslc run -d -i --name riftal-instance-b --network riftal-dev \
  --memory 2G --cpus 2 \
  --health-cmd "php /plugins/restart/raknet-ping.php" \
  --health-interval 30s --health-timeout 10s --health-retries 3 \
  --health-start-period 180s \
  -p "${INSTANCE_B_BIND:-127.0.0.1}:19133:19132/udp" \
  -v riftal-world-b:/data -v "$INFRA/images/plugins:/plugins" \
  -v riftal-capture:/capture:ro \
  -v "$INFRA/designer/world_index.json:/etc/riftal/world_index.json:ro" \
  -v "$INFRA/designer/pit:/etc/riftal/pit:ro" \
  -e "INSTANCE_ID=${INSTANCE_B_ID}" \
  -e "RIFTAL_DEV_ENV=1" \
  -e "RIFTAL_DB_PASSWORD_ACCOUNTS=${RIFTAL_DB_PASSWORD_ACCOUNTS}" \
  -e "RIFTAL_DB_PASSWORD_ECONOMY=${RIFTAL_DB_PASSWORD_ECONOMY}" \
  -e "RIFTAL_DB_PASSWORD_PLOTS=${RIFTAL_DB_PASSWORD_PLOTS}" \
  -e "RIFTAL_DB_PASSWORD_EFFECTS=${RIFTAL_DB_PASSWORD_EFFECTS}" \
  -e "RIFTAL_DB_PASSWORD_ITEMS=${RIFTAL_DB_PASSWORD_ITEMS}" \
  -e "POCKETMINE_ARGS=--level-name=plots_b --level-type=flat --xbox-auth=false --motd=riftal-dev-b --riftal-dev-bots=on --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 --memory.global-limit=1536" \
  local-pocketmine-mp bash /plugins/restart/boot-gate.sh \
  bash /plugins/deliver-world-index.sh bash /plugins/deliver-pit-index.sh \
  bash /plugins/require-accounts.sh bash /plugins/require-items.sh \
  bash /plugins/require-custody.sh \
  bash /plugins/instance-b/start.sh

wslc logs riftal-instance-b
```

This mirrors `images/compose.yaml`'s `instance-b` service definition, and CI
fails when the two disagree on any flag, the RakNet healthcheck's five
`--health-*` flags included (`.github/scripts/wslc-drift.sh`). Two things in
the service `wslc run` cannot carry, and so are not compared
(riftal-infra#578): its `restart: on-failure` policy, and its `depends_on:
mysql: condition: service_healthy`, so start `riftal-mysql` and wait for it
yourself first.

`instance-b` differs from `instance` in these ways: same image tag,
`19133/udp` published instead of `19132/udp`
(the container still listens on `19132` internally, `19133` is only where the
host maps it), its own volume `riftal-world-b` instead of `riftal-world`,
its own `INSTANCE_ID` value from `INSTANCE_B_ID` instead of `INSTANCE_ID`,
and a distinct world and generator (`plots_b`/`flat`, against the primary
instance's `pit`/`normal`) so the split is exercised against two genuinely
different worlds rather than one world cloned onto a second port.
`RIFTAL_DEV_ENV=1` is the same on both: `images/plugins/RiftalDevBots.php`
admits bots only with it set, alongside `--riftal-dev-bots=on` and
`--xbox-auth=false`, so an `instance-b` created without it refuses every bot.
The command chain is the same as compose's too, `boot-gate.sh` first, though
with no restart policy behind it a crashed `riftal-instance-b` is not started
again on its own, so the gate sees no boot loop. Starting the same container
by hand boots normally: the gate keeps its start times in the container's
writable layer, and a manual start comes long after the last one
(`images/plugins/restart/boot-gate.sh:11-13`).
`require-custody.sh` stops the boot before PocketMine when
`images/plugins/RiftalCustody.phar` is missing or
empty, so build it first (`images/README.md`, RiftalCustody), and
`require-accounts.sh` does the same for `RiftalAccounts.phar`,
`contracts.phar` and `RIFTAL_DB_PASSWORD_ACCOUNTS` (`images/README.md`,
RiftalAccounts), and `require-items.sh` for `RiftalItems.phar`
(`images/README.md`, RiftalItems), whose login `instance-b` takes from
`RIFTAL_DB_PASSWORD_ITEMS`. `images/plugins/instance-b/start.sh` loads
`RiftalEconomy.phar`, `RiftalPlots.phar` and `RiftalEffects.phar` from
`images/plugins/instance-only/` once built, and then stops the boot without
`RIFTAL_DB_PASSWORD_ECONOMY`, `RIFTAL_DB_PASSWORD_PLOTS` or
`RIFTAL_DB_PASSWORD_EFFECTS`, as on `instance`.
`plots_b` is not the `plots` level, so `instance-b` hosts no plot grid; spec
017 criterion 4 has a claim there written to the shared database, teleporting
nobody.

- [ ] The log reaches `Done (` for `riftal-instance-b`, same checks as the
      primary instance: no `[.../CRITICAL]`, `[.../EMERGENCY]`,
      `[.../ALERT]` or `[.../ERROR]` line, `Online mode is disabled` present.
- [ ] `wslc inspect riftal-instance-b` shows `INSTANCE_ID=dev-2` (or whatever
      `INSTANCE_B_ID` was set to), distinct from the primary instance's
      `dev-1`.
- [ ] The boot log shows `Preparing world "plots_b"`, not `pit`.
- [ ] A RakNet ping against `19133` answers with a distinct MOTD
      (`riftal-dev-b`) from the primary instance's `riftal-dev` on `19132`,
      same protocol number.
- [ ] A write made against one instance's shared-database rows is visible
      from a separate connection, proving both instances reach the same
      `mysql`, not a copy each. There is no gameplay plugin that writes a
      shared row yet (riftal-infra#129), so this is exercised directly at
      the database level: insert a row tagged one instance's `INSTANCE_ID`
      from one `mysql` client connection, read it back from a second,
      independent connection. Use a throwaway table only, and drop it
      afterward.

Tear down the same way as the primary instance (`wslc stop -t 60
riftal-instance-b`, confirm the shutdown log line and exit code 0, then
`wslc remove riftal-instance-b`). `riftal-world-b` is a named volume, same
rule as `riftal-world`: leave it, removing it is a reset and never the
routine ending.
