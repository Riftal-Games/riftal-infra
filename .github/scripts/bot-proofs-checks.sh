#!/usr/bin/env bash
# The checks ADR 024 item 3 and ADR 052 item 2a put before any container starts
# in the bot-proofs job. Each one has a single timing, reads one source, and
# refuses with an ::error:: when the source is unreadable, times out, or says
# stop. Sourced by the bot-proofs job, one step per check, and by
# bot-proofs-selftest.sh.
# merge_base_script is not one of them: it fetches, and runs after the pending
# write.

JQ_BIN="${JQ_BIN:-/usr/bin/jq}"
CURL_BIN="${CURL_BIN:-/usr/bin/curl}"

# bots-stopped-file calls jq and curl by absolute path and is the only job in
# this workflow that files the stop, so a runner without them must fail here,
# on a run that can still be read, and not when a filing is needed. Each runner
# has its own filesystem, so this shows the tools on the runner this job is on
# and not on the one bots-stopped-file lands on.
runner_tools_present() {
  local tool
  printf 'runner %s\n' "${RUNNER_NAME:-unknown}"
  for tool in "$JQ_BIN" "$CURL_BIN"; do
    if [ ! -f "$tool" ] || [ ! -x "$tool" ]; then
      printf '::error::%s is not an executable file on runner %s, so bots-stopped-file could not file a stop\n' "$tool" "${RUNNER_NAME:-unknown}"
      return 1
    fi
  done
  printf 'jq and curl present\n'
}

# ADR 052 item 2a. The runner shares its sidecar's network namespace, so these
# read the kernel's tables from /proc as the runner's own uid and the sidecar's
# daemon with docker, and judge that the namespace is a sidecar's with nothing
# else in it. PROC and SYS are overridable only for the self-test. A read that
# fails, comes back empty or holds a line the judge cannot parse refuses.
PROC="${PROC:-/proc}"
SYS="${SYS:-/sys}"
SIDECAR_API_PORT_HEX=0948
SIDECAR_MIN_SERVER=29.1.3
# The kernel creates these in every namespace. They are admitted only down.
# This is the kernel's generic list, standing in until it is replaced by what a
# real sidecar run of these reads prints.
SIDECAR_FALLBACK_DEVICES=" tunl0 sit0 ip6tnl0 ip6_vti0 ip_vti0 ip6gre0 gre0 gretap0 erspan0 "

# The kernel prints an IPv4 address in /proc/net as eight hex digits, its
# bytes in host order.
SIDECAR_AWK='
function hex(s,  i, n) { n = 0; s = tolower(s); for (i = 1; i <= length(s); i++) n = n * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1; return n }
function addr(s) { return hex(substr(s, 7, 2)) * 16777216 + hex(substr(s, 5, 2)) * 65536 + hex(substr(s, 3, 2)) * 256 + hex(substr(s, 1, 2)) }
function bit(n, k) { return int(n / (2 ^ k)) % 2 }
'

# $1 the variable to fill, $2 a path under $PROC.
proc_into() {
  local -n dest="$1"
  local out
  if out="$(timeout 10 cat "$PROC/$2" 2>/dev/null)" && [ -n "$out" ]; then
    dest="$out"
    return 0
  fi
  printf '::error::cannot read %s/%s\n' "$PROC" "$2"
  return 1
}

# Every Uid field non-zero and CapEff zero, so the later reads rest on a job
# that holds no capability in the sidecar's namespace.
sidecar_job_identity() {
  local status
  proc_into status self/status || return 1
  if ! awk '
      $1 == "Uid:" { uids++; if (NF != 5 || $2 == 0 || $3 == 0 || $4 == 0 || $5 == 0) bad = 1 }
      $1 == "CapEff:" { caps++; if ($2 !~ /^0+$/) bad = 1 }
      END { exit !(uids == 1 && caps == 1 && !bad) }' <<<"$status"; then
    printf '::error::the job runs as uid 0 or with an effective capability, which the sidecar proofs forbid: %s\n' "$(grep -E '^(Uid|CapEff):' <<<"$status" | tr '\n\t' '  ')"
    return 1
  fi
  printf 'job identity: %s\n' "$(grep -E '^(Uid|CapEff):' <<<"$status" | tr '\n\t' '  ')"
}

# Prints "<network> <mask>" of eth0's one connected IPv4 route, as integers.
eth0_subnet() {
  local route out
  proc_into route net/route || return 1
  out="$(awk "$SIDECAR_AWK"'
    $1 == "eth0" && $3 == "00000000" && addr($8) != 0 { n++; net = addr($2); mask = addr($8) }
    END { if (n == 1) printf "%.0f %.0f\n", net, mask }' <<<"$route")"
  if [ -z "$out" ]; then
    printf '::error::eth0 has no single connected IPv4 route\n'
    return 1
  fi
  printf '%s\n' "$out"
}

# Prints "<interface> <subnet> <gateway>" for each IPv4 subnet of each bridge
# network the sidecar daemon holds, and "<interface> - -" for one with none.
# The interface is the name the daemon gives the bridge: the network's
# bridge-name option, else docker0 for the default network and br- with the
# first 12 hex of the network id for any other. The gateway is "-" unless the
# daemon's IPAM puts it inside the subnet. A network that cannot be read or
# parsed refuses, since an interface it cannot name is one it cannot admit.
sidecar_bridges() {
  local names inspected out
  if ! names="$(timeout 30 docker network ls --format '{{.Name}}' 2>&1)" || [ -z "$names" ] \
      || ! inspected="$(timeout 30 docker network inspect --format '{{.Name}};{{.Driver}};{{.Id}};{{index .Options "com.docker.network.bridge.name"}};{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}},{{end}}' $names 2>&1)"; then
    printf '::error::cannot read the bridges of the sidecar daemon'"'"'s networks: %s\n' "${inspected:-$names}"
    return 1
  fi
  if ! out="$(awk -F';' '
    function ip(s,  o) { split(s, o, "."); return o[1] * 16777216 + o[2] * 65536 + o[3] * 256 + o[4] }
    {
      if (NF != 5) { bad = 1; next }
      if ($2 != "bridge") next
      if (length($3) != 64 || $3 !~ /^[0-9a-f]+$/) { bad = 1; next }
      iface = $4
      if (iface == "") iface = ($1 == "bridge") ? "docker0" : "br-" substr($3, 1, 12)
      else if (iface !~ /^[A-Za-z0-9_.-]+$/ || length(iface) > 15) { bad = 1; next }
      printed = 0
      n = split($5, e, ",")
      for (i = 1; i <= n; i++) {
        if (e[i] == "") continue
        split(e[i], p, "|")
        if (p[1] ~ /:/) continue
        if (p[1] !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) { bad = 1; continue }
        split(p[1], c, "/")
        if (c[2] > 32) { bad = 1; continue }
        net = ip(c[1]); last = net + 2 ^ (32 - c[2]) - 1
        gw = "-"
        if (p[2] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && ip(p[2]) >= net && ip(p[2]) <= last) gw = p[2]
        list = list iface " " p[1] " " gw "\n"
        printed = 1
      }
      if (!printed) list = list iface " - -\n"
    }
    END { if (bad || list == "") exit 1; printf "%s", list }' <<<"$inspected")"; then
    printf '::error::a network of the sidecar daemon came back in a form that names no bridge: %s\n' "$(tr '\n' ' ' <<<"$inspected")"
    return 1
  fi
  printf '%s\n' "$out"
}

# Prints the one IPv4 address on eth0, which every socket listing of the run
# is judged against. fib_trie names no interface, so every LOCAL /32 is judged:
# loopback, the one address in eth0's connected subnet, or the gateway of one
# of the daemon's bridge networks. An address anywhere else belongs to eth0 or
# to a fallback device, and refuses.
eth0_address() {
  local subnet trie bridges gateways out stray
  subnet="$(eth0_subnet)" || { printf '%s\n' "$subnet"; return 1; }
  proc_into trie net/fib_trie || return 1
  bridges="$(sidecar_bridges)" || { printf '%s\n' "$bridges"; return 1; }
  gateways="$(awk '$3 != "-" { printf "%s ", $3 }' <<<"$bridges")"
  out="$(awk -v subnet="$subnet" -v gateways="$gateways" '
    BEGIN { split(subnet, s, " "); ng = split(gateways, g, " "); for (i = 1; i <= ng; i++) gw[g[i]] = 1 }
    function within(n, net, mask) { return n >= net && n <= net + 4294967295 - mask }
    $1 == "|--" { last = $2; next }
    $1 == "/32" && $2 == "host" && $3 == "LOCAL" {
      split(last, o, ".")
      n = o[1] * 16777216 + o[2] * 65536 + o[3] * 256 + o[4]
      if (last == "" || (last in seen)) next
      seen[last] = 1
      if (within(n, 2130706432, 4278190080)) next
      if (within(n, s[1], s[2])) { count++; found = last; next }
      if (!(last in gw)) print "stray " last
    }
    /^[ \t]*\// { last = "" }
    END { print "count " count + 0; if (count == 1) print "address " found }' <<<"$trie")"
  stray="$(sed -n 's/^stray //p' <<<"$out" | tr '\n' ' ')"
  if [ -n "$stray" ]; then
    printf '::error::a local address that is not loopback, in eth0'"'"'s subnet or the gateway of a daemon bridge network, so it is on eth0 or a fallback device: %s\n' "$stray"
    return 1
  fi
  if [ "$(sed -n 's/^count //p' <<<"$out")" != 1 ]; then
    printf '::error::eth0 does not hold exactly one IPv4 address in its subnet\n'
    return 1
  fi
  sed -n 's/^address //p' <<<"$out"
}

# The namespace holds lo, eth0 on one RFC 1918 address, no global IPv6 address
# and no interface but the bridges of the daemon's own networks and the
# kernel's fallback devices, which are down. No veth is admitted: this runs
# while the daemon holds no container, and a veth is a container's. A host
# network fails here, since its interfaces carry public addresses.
sidecar_namespace() {
  local dev ifaces name flags address if6 bridges bridge_names
  proc_into dev net/dev || return 1
  ifaces="$(awk '/^[ \t]*[^ \t:|]+:/ { n = $1; sub(/:.*/, "", n); print n }' <<<"$dev")"
  for name in lo eth0; do
    if ! grep -qx "$name" <<<"$ifaces"; then
      printf '::error::no %s interface, so this namespace is not a sidecar'"'"'s\n' "$name"
      return 1
    fi
  done
  bridges="$(sidecar_bridges)" || { printf '%s\n' "$bridges"; return 1; }
  bridge_names=" $(awk '{ print $1 }' <<<"$bridges" | sort -u | tr '\n' ' ')"
  while read -r name; do
    if [ "$name" = lo ] || [ "$name" = eth0 ] || [[ $bridge_names == *" $name "* ]]; then
      continue
    fi
    if [[ $SIDECAR_FALLBACK_DEVICES != *" $name "* ]]; then
      printf '::error::interface %s is not lo, eth0, a bridge of the sidecar daemon'"'"'s own networks or a kernel fallback device, so this namespace is not a sidecar'"'"'s\n' "$name"
      return 1
    fi
    if ! flags="$(timeout 10 cat "$SYS/class/net/$name/flags" 2>&1)" || ! [[ $flags =~ ^0x[0-9a-fA-F]+$ ]] || [ $((flags & 1)) -ne 0 ]; then
      printf '::error::fallback device %s is up or its flags are unreadable\n' "$name"
      return 1
    fi
  done <<<"$ifaces"
  if ! address="$(eth0_address)"; then
    printf '%s\n' "$address"
    return 1
  fi
  if ! [[ $address =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    printf '::error::eth0 holds %s, which is not RFC 1918 space, so this namespace is not a sidecar'"'"'s\n' "$address"
    return 1
  fi
  proc_into if6 net/if_inet6 || return 1
  if [ -n "$(awk '$4 == "00"' <<<"$if6")" ]; then
    printf '::error::an interface holds a global IPv6 address\n'
    return 1
  fi
  printf 'namespace: interfaces %s; eth0 %s\n' "$(tr '\n' ' ' <<<"$ifaces")" "$address"
}

# IPv4: the default route through eth0, eth0's subnet, and one per subnet of a
# daemon network, on that network's own bridge and no other. IPv6: no gateway
# route and none to a global prefix, the kernel's reject entries aside.
sidecar_routes() {
  local subnet route routes6 bad bridges pairs
  subnet="$(eth0_subnet)" || { printf '%s\n' "$subnet"; return 1; }
  proc_into route net/route || return 1
  proc_into routes6 net/ipv6_route || return 1
  bridges="$(sidecar_bridges)" || { printf '%s\n' "$bridges"; return 1; }
  pairs="$(awk '$2 != "-" { printf "%s %s;", $1, $2 }' <<<"$bridges")"
  bad="$(awk -v subnet="$subnet" -v pairs="$pairs" "$SIDECAR_AWK"'
    BEGIN {
      split(subnet, s, " ")
      nb = split(pairs, c, ";") - 1
      for (i = 1; i <= nb; i++) {
        split(c[i], q, " "); split(q[2], p, "/"); split(p[1], o, ".")
        bif[i] = q[1]
        bnet[i] = o[1] * 16777216 + o[2] * 65536 + o[3] * 256 + o[4]
        bmask[i] = 4294967295 - (2 ^ (32 - p[2]) - 1)
      }
    }
    NR == 1 { next }
    {
      d = addr($2); m = addr($8)
      if ($2 == "00000000" && $8 == "00000000") {
        defaults++
        if ($1 != "eth0" || $3 == "00000000" || addr($3) < s[1] || addr($3) > s[1] + 4294967295 - s[2]) print
      } else if ($1 == "eth0") {
        if ($3 != "00000000" || d != s[1] || m != s[2]) print
      } else {
        ok = 0
        for (i = 1; i <= nb; i++) if ($1 == bif[i] && d == bnet[i] && m == bmask[i]) ok = 1
        if ($3 != "00000000" || !ok) print
      }
    }
    END { if (defaults != 1) print "default routes: " defaults + 0 }' <<<"$route")"
  if [ -n "$bad" ]; then
    printf '::error::an IPv4 route is not the default through eth0, eth0'"'"'s subnet or a daemon network'"'"'s subnet on that network'"'"'s own bridge:\n%s\n' "$bad"
    return 1
  fi
  bad="$(awk "$SIDECAR_AWK"'
    { f = hex($9); if (bit(f, 9)) next
      if (bit(f, 1) || substr($1, 1, 1) ~ /[23]/) print }' <<<"$routes6")"
  if [ -n "$bad" ]; then
    printf '::error::an IPv6 route has a gateway or a global prefix:\n%s\n' "$bad"
    return 1
  fi
  printf 'routes: one default through eth0, eth0 subnet, bridges for the daemon networks only; no IPv6 gateway or global route\n'
}

# No UDP socket and no TCP listener off loopback, but the daemon's API: one
# TCP LISTEN on 0.0.0.0:2376 or [::]:2376 owned by uid 0. No socket in raw, raw6 or packet.
sidecar_baseline_listing() {
  local table text bad api=0 over=0 n found
  for table in udp udp6 tcp tcp6; do
    proc_into text "net/$table" || return 1
    found="$(awk -v table="$table" -v api="$SIDECAR_API_PORT_HEX" '
      function loopback(a) {
        if (length(a) == 8) return toupper(substr(a, 7, 2)) == "7F"
        a = toupper(a)
        return a == "00000000000000000000000001000000" || (substr(a, 1, 24) == "0000000000000000FFFF0000" && substr(a, 31, 2) == "7F")
      }
      BEGIN { wild["tcp"] = "00000000"; wild["tcp6"] = "00000000000000000000000000000000" }
      NR == 1 { next }
      {
        split($2, l, ":")
        if (loopback(l[1])) next
        if (table ~ /^udp/) print "udp " $2
        else if ($4 == "0A") {
          if (table ~ /^tcp6?$/ && $2 == wild[table] ":" api && $8 == 0) apis++
          else print "tcp LISTEN " $2
        }
      }
      END { print "api " apis + 0 }' <<<"$text")"
    bad="$(grep -v '^api ' <<<"$found" || true)"
    if [ -n "$bad" ]; then
      printf '::error::a socket off loopback in /proc/net/%s:\n%s\n' "$table" "$bad"
      return 1
    fi
    n="$(sed -n 's/^api //p' <<<"$found")"
    [ "$n" -le 1 ] || over=1
    api=$((api + n))
  done
  if [ "$api" -lt 1 ] || [ "$over" -ne 0 ]; then
    printf '::error::%s TCP listeners on the wildcard address, port %d, owned by uid 0, wanted the daemon API once per address family\n' "$api" "$((16#$SIDECAR_API_PORT_HEX))"
    return 1
  fi
  for table in raw raw6 packet; do
    proc_into text "net/$table" || return 1
    if [ "$(wc -l <<<"$text")" -gt 1 ]; then
      printf '::error::a socket in /proc/net/%s\n' "$table"
      return 1
    fi
  done
  printf 'baseline listing: no socket off loopback but the daemon API on :%d; no raw or packet socket\n' "$((16#$SIDECAR_API_PORT_HEX))"
}

# No container in any state and no network but the defaults, so the namespace
# is this run's alone, then a daemon version and firewall backend that
# install the drop for traffic routed straight to a container.
sidecar_daemon() {
  local containers networks extra info version backend
  if ! containers="$(timeout 30 docker ps -aq 2>&1)"; then
    printf '::error::cannot list the sidecar daemon'"'"'s containers: %s\n' "$containers"
    return 1
  fi
  if [ -n "$containers" ]; then
    printf '::error::the sidecar daemon holds containers, so another job or a cancelled run shares it: %s\n' "$(tr '\n' ' ' <<<"$containers")"
    return 1
  fi
  if ! networks="$(timeout 30 docker network ls --format '{{.Name}}' 2>&1)"; then
    printf '::error::cannot list the sidecar daemon'"'"'s networks: %s\n' "$networks"
    return 1
  fi
  extra="$(grep -vxE 'bridge|host|none' <<<"$networks" || true)"
  if [ -n "$extra" ] || [ "$(grep -cxE 'bridge|host|none' <<<"$networks")" -ne 3 ]; then
    printf '::error::the sidecar daemon networks are not exactly bridge, host and none: %s\n' "$(tr '\n' ' ' <<<"$networks")"
    return 1
  fi
  if ! info="$(timeout 30 docker info --format '{{.ServerVersion}} {{.FirewallBackend.Driver}}' 2>&1)"; then
    printf '::error::cannot read the sidecar daemon version and firewall backend: %s\n' "$info"
    return 1
  fi
  version="${info% *}" backend="${info#* }"
  if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || [ "$backend" != iptables ] \
      || [ "$(printf '%s\n%s\n' "$SIDECAR_MIN_SERVER" "$version" | sort -V | head -n 1)" != "$SIDECAR_MIN_SERVER" ]; then
    printf '::error::the sidecar daemon is "%s", and the drop ADR 016 judged needs %s or later on the iptables backend\n' "$info" "$SIDECAR_MIN_SERVER"
    return 1
  fi
  printf 'sidecar daemon: empty, networks bridge host none, server %s, firewall backend %s\n' "$version" "$backend"
}

# $1 the shape line `docker inspect` printed for an instance, $2 its job
# network. One port key and one published binding under it, no privilege, no
# added capability, no device, no host PID mode, and only that network.
instance_shape() {
  if ! grep -qE " Shape=Privileged=false,PublishAll=false,CapAdd=null,Devices=(null|\[\]),PidMode=,Bindings=1,Published=1,NetMode=$2,Networks=1$" <<<"$1"; then
    printf '::error::the instance is not one binding on 19132/udp with no privilege, capability, device or host PID mode on only %s: %s\n' "$2" "$1"
    return 1
  fi
}

# Every proof of ADR 052 item 2a that precedes the first container, in order.
sidecar_proofs() {
  sidecar_job_identity && sidecar_namespace && sidecar_routes && sidecar_baseline_listing && sidecar_daemon
}

# Reads with the job's own GITHUB_TOKEN, which holds issues: read. The issues
# endpoint also lists pull requests, so those are filtered out. A full page
# refuses, since a second page would go unread.
bots_stopped_clear() {
  local api="${GITHUB_API_URL:-https://api.github.com}" body counts total count
  if ! body="$(timeout 30 curl -fsS \
      -H "Authorization: Bearer ${GITHUB_TOKEN:?}" \
      -H 'Accept: application/vnd.github+json' \
      "$api/repos/${GITHUB_REPOSITORY:?}/issues?labels=bots-stopped&state=open&per_page=100")"; then
    printf '::error::cannot read the open bots-stopped issues\n'
    return 1
  fi
  if ! counts="$(jq -er '"\(length) \(map(select(.pull_request == null)) | length)"' <<<"$body")"; then
    printf '::error::the open bots-stopped issues came back unreadable\n'
    return 1
  fi
  total="${counts% *}"
  count="${counts#* }"
  if [ "$total" -ge 100 ]; then
    printf '::error::a full page of bots-stopped items came back; refusing rather than leave a second page unread\n'
    return 1
  fi
  if [ "$count" -ne 0 ]; then
    printf '::error::%s open bots-stopped issue(s): an exposure finding or an overrule stops every bot run until the steward or Nasir closes it\n' "$count"
    return 1
  fi
  printf 'no open bots-stopped issue\n'
}

# $1 the head sha of the PR, or of the push, $2 a directory that does not exist
# yet. Writes main's merge base with that head to $2/sha and its deploy/backup.sh
# to $2/backup.sh. It reads through the API with the job's own read token, so no
# git fetch and no credential in .git/config. The base is main's and not the PR's base branch, which can carry
# the capture request the control must not.
merge_base_script() {
  local api="${GITHUB_API_URL:-https://api.github.com}/repos/${GITHUB_REPOSITORY:?}" base
  if ! base="$(timeout 30 curl -fsS -H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H 'Accept: application/vnd.github+json' \
      "$api/compare/main...$1?per_page=1" | jq -er '.merge_base_commit.sha')" || ! [[ $base =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::cannot read the merge base of %s with main\n' "$1"
    return 1
  fi
  mkdir "$2" || return 1
  if ! timeout 30 curl -fsS -H "Authorization: Bearer ${GITHUB_TOKEN:?}" -H 'Accept: application/vnd.github.raw+json' \
      "$api/contents/deploy/backup.sh?ref=$base" -o "$2/backup.sh" || ! [ -s "$2/backup.sh" ]; then
    printf '::error::cannot read deploy/backup.sh at %s\n' "$base"
    return 1
  fi
  printf '%s\n' "$base" >"$2/sha"
  printf 'merge base of %s with main is %s, %s bytes of deploy/backup.sh\n' "$1" "$base" "$(wc -c <"$2/backup.sh")"
}
