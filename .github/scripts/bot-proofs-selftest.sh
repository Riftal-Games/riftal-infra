#!/usr/bin/env bash
# Self-test for bot-proofs-checks.sh and images/devtools-image.sh (riftal-infra#1225).
# Fakes stand in for docker and curl, and fixture /proc and /sys trees for the kernel, so every refusal can be shown
# without a daemon, a token or a network, and the committed pin's file shape is
# the only real input.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/bot-proofs-checks.sh"
. "$DIR/../../images/devtools-image.sh"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=97
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
PATH="$work/bin:$PATH"

# $1 command name, the script body is read from stdin.
fake() {
  { printf '#!/bin/sh\n'; cat; } > "$work/bin/$1"
  chmod +x "$work/bin/$1"
}

# $1 case, $2 expected status (ok or refused), $3 text the output must hold
expect() {
  local what="$1" want="$2" text="$3" out status=0
  shift 3
  out="$("$@" 2>&1)" || status=$?
  if [ "$want" = ok ] && [ "$status" -eq 0 ] && grep -qF "$text" <<<"$out"; then
    pass "$what: $out"
  elif [ "$want" = refused ] && [ "$status" -ne 0 ] && grep -qF '::error::' <<<"$out" && grep -qF "$text" <<<"$out"; then
    pass "$what is refused: $out"
  else
    fail "$what: wanted $want with \"$text\", got status $status: $out"
  fi
}

# A sidecar's kernel tables as ADR 052 item 2a reads them: eth0 on 172.18.0.2/16
# behind 172.18.0.1, one daemon bridge, loopback
# sockets only and the daemon API on 0.0.0.0:2376 and [::]:2376 as uid 0.
PROC="$work/proc"
UDP_HEAD='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops'
TCP_HEAD='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
ROW='00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 5 2 0000000000000000 0'
LISTEN='00000000:0000 0A 00000000:00000000 00:00000000 00000000'
v6_head='00000000000000000000000000000000 00 00000000000000000000000000000000 00'
proc_fixture() {
  mkdir -p "$PROC/self" "$PROC/net"
  printf 'Name:\tnode\nUid:\t1001\t1001\t1001\t1001\nCapEff:\t0000000000000000\n' > "$PROC/self/status"
  printf 'Inter-|   Receive\n face |bytes\n    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0\n  eth0: 200 2 0 0 0 0 0 0 300 3 0 0 0 0 0 0\ndocker0: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' > "$PROC/net/dev"
  printf 'Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n' > "$PROC/net/route"
  printf 'eth0\t00000000\t010012AC\t0003\t0\t0\t0\t00000000\t0\t0\t0\n' >> "$PROC/net/route"
  printf 'eth0\t000012AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
  printf 'docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
  printf 'Main:\n  +-- 0.0.0.0/0 3 0 5\n     |-- 0.0.0.0\n        /0 universe UNICAST\nLocal:\n  +-- 0.0.0.0/0 3 0 5\n     +-- 127.0.0.0/8 2 0 2\n        |-- 127.0.0.1\n           /32 host LOCAL\n        |-- 127.255.255.255\n           /32 link BROADCAST\n     +-- 172.17.0.0/16 2 0 2\n        |-- 172.17.0.1\n           /32 host LOCAL\n     +-- 172.18.0.0/16 2 0 2\n        |-- 172.18.0.2\n           /32 host LOCAL\n        |-- 172.18.255.255\n           /32 link BROADCAST\n' > "$PROC/net/fib_trie"
  printf '00000000000000000000000000000001 01 80 10 80       lo\nfe80000000000000a0b1c2fffe030405 02 40 20 80     eth0\n' > "$PROC/net/if_inet6"
  printf '%s ffffffff 00000001 00000000 00200200       lo\n' "$v6_head" > "$PROC/net/ipv6_route"
  printf 'fe800000000000000000000000000000 40 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\n' >> "$PROC/net/ipv6_route"
  printf '%s\n  1: 0B00007F:A1B2 %s\n' "$UDP_HEAD" "$ROW" > "$PROC/net/udp"
  printf '%s\n' "$UDP_HEAD" > "$PROC/net/udp6"
  printf '%s\n   0: 00000000:0948 %s     0        0 11 1 0\n   1: 0100007F:1F90 %s  1001        0 12 1 0\n' "$TCP_HEAD" "$LISTEN" "$LISTEN" > "$PROC/net/tcp"
  printf '%s\n   0: 00000000000000000000000000000000:0948 %s     0        0 14 1 0\n' "$TCP_HEAD" "$LISTEN" > "$PROC/net/tcp6"
  printf 'sk RefCnt Type Proto Iface R Rmem User Inode\n' > "$PROC/net/packet"
  printf '  sl  local_address rem_address\n' > "$PROC/net/raw"
  printf '  sl  local_address rem_address\n' > "$PROC/net/raw6"
}
# $1 file under $PROC, $2 a sed expression applied to a fresh fixture.
broken() { proc_fixture; sed -i "$2" "$PROC/$1"; }

fake docker <<'EOF'
[ "${FAKE_DOCKER_FAIL:-}" = "$1" ] && exit 1
[ "${FAKE_DOCKER_FAIL:-}" = "$1 $2" ] && exit 1
case "$1" in
  ps) printf '%s' "${FAKE_CONTAINERS:-}" ;;
  network)
    case "$2" in
      ls) printf 'bridge\nhost\nnone\n%s' "${FAKE_NETWORK:-}" ;;
      inspect)
        id=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        printf 'bridge;bridge;%s;docker0;172.17.0.0/16|172.17.0.1,\nhost;host;%s;;\nnone;null;%s;;\n' "$id" "$id" "$id"
        [ -z "${FAKE_INSPECT_EXTRA:-}" ] || printf '%s\n' "$FAKE_INSPECT_EXTRA" ;;
    esac ;;
  info) printf '%s\n' "${FAKE_INFO:-29.1.3 iptables}" ;;
esac
EOF

# A user-defined network whose id begins 0123456789ab, so the daemon names its
# bridge br-0123456789ab.
HELD_NET="userA;bridge;0123456789ab$(printf 'c%.0s' $(seq 1 52));;172.19.0.0/16|172.19.0.1,"
BRIDGE_DEV=' br-0123456789ab: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n'
BRIDGE_ROUTE='br-0123456789ab\t000013AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n'

proc_fixture
expect "a job with no capability and a non-zero uid" ok "Uid: 1001 1001 1001 1001 CapEff: 0000000000000000" sidecar_job_identity
broken self/status 's/^Uid:.*/Uid:\t1001\t0\t1001\t1001/'
expect "a job with a saved uid 0" refused "runs as uid 0" sidecar_job_identity
broken self/status 's/^CapEff:.*/CapEff:\t0000000000000400/'
expect "a job holding a capability" refused "runs as uid 0 or with an effective capability" sidecar_job_identity
proc_fixture; : > "$PROC/self/status"
expect "an empty status" refused "cannot read $PROC/self/status" sidecar_job_identity

proc_fixture
expect "one eth0 address" ok "172.18.0.2" eth0_address
proc_fixture; printf '        |-- 172.18.0.3\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
expect "two eth0 addresses" refused "exactly one IPv4 address" eth0_address
broken net/fib_trie 's/172\.18\.0\.2/172.17.0.1/'
expect "no address in eth0's subnet" refused "exactly one IPv4 address" eth0_address
broken net/route '/^eth0\t000012AC/d'
expect "no connected route on eth0" refused "no single connected IPv4 route" eth0_address
proc_fixture; printf '        |-- 127.0.0.2\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
expect "another loopback address" ok "172.18.0.2" eth0_address
proc_fixture; printf '        |-- 172.17.0.5\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
expect "an address inside a daemon bridge's subnet that is not its gateway" refused "a device a sidecar does not have: 172.17.0.5" eth0_address
proc_fixture; printf '        |-- 172.19.0.1\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "the gateway of a second network the daemon holds" ok "172.18.0.2" eth0_address
expect "the gateway of a network the daemon does not hold" refused "a device a sidecar does not have: 172.19.0.1" eth0_address
FAKE_DOCKER_FAIL="network inspect" expect "unreadable networks while recording the address" refused "cannot read the bridges of the sidecar daemon's networks" eth0_address
proc_fixture; printf '        |-- 192.0.2.5\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
expect "an address on neither eth0 nor a bridge" refused "a local address that is not loopback, in eth0's subnet or the gateway of a daemon bridge network" eth0_address

proc_fixture
expect "a sidecar namespace" ok "eth0 172.18.0.2" sidecar_namespace
broken net/dev '/^  eth0:/d'
expect "no eth0" refused "no eth0 interface" sidecar_namespace
proc_fixture; printf 'enp3s0: 1 1 0 0 0 0 0 0 1 1 0 0 0 0 0 0\n' >> "$PROC/net/dev"
expect "a host interface" refused "interface enp3s0 is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture; printf "$BRIDGE_DEV" >> "$PROC/net/dev"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "the bridge of a network the daemon holds" ok "eth0 172.18.0.2" sidecar_namespace
expect "a bridge no network of the daemon names" refused "interface br-0123456789ab is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture; printf ' br-ffffffffffff: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' >> "$PROC/net/dev"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "a stray bridge beside a held network's" refused "interface br-ffffffffffff is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture; printf 'veth1a2b3c4: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' >> "$PROC/net/dev"
expect "a veth while the daemon holds no container" refused "interface veth1a2b3c4 is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture
FAKE_DOCKER_FAIL="network inspect" expect "unreadable networks in the namespace" refused "cannot read the bridges of the sidecar daemon's networks" sidecar_namespace
proc_fixture; printf ' sit0: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' >> "$PROC/net/dev"
expect "a fallback tunnel that is down" refused "interface sit0 is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture; printf 'tunl0: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n' >> "$PROC/net/dev"
expect "another tunnel device" refused "interface tunl0 is not lo, eth0 or a bridge" sidecar_namespace
proc_fixture; sed -i 's/010012AC/016433C6/; s/000012AC/006433C6/; s/0000FFFF/00FFFFFF/' "$PROC/net/route"; sed -i 's/172\.18\.0\.2/198.51.100.7/' "$PROC/net/fib_trie"
expect "eth0 on a public address" refused "198.51.100.7, which is not RFC 1918" sidecar_namespace
proc_fixture; printf '        |-- 192.0.2.5\n           /32 host LOCAL\n' >> "$PROC/net/fib_trie"
expect "an address on a fallback device" refused "so it is on eth0 or a device a sidecar does not have: 192.0.2.5" sidecar_namespace
proc_fixture; printf '20010db8000000000000000000000001 02 40 00 80     eth0\n' >> "$PROC/net/if_inet6"
expect "a global IPv6 address" refused "global IPv6 address" sidecar_namespace
proc_fixture; : > "$PROC/net/if_inet6"
expect "an unreadable IPv6 address table" refused "cannot read $PROC/net/if_inet6" sidecar_namespace

proc_fixture
expect "the default, eth0's subnet and a bridge" ok "routes: one default through eth0" sidecar_routes
proc_fixture; printf 'eth0\t00000000\t010012AC\t0003\t0\t0\t0\t00000000\t0\t0\t0\n' >> "$PROC/net/route"
expect "a second default route" refused "default routes: 2" sidecar_routes
proc_fixture; printf 'enp3s0\t0000A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n' >> "$PROC/net/route"
expect "a route on another interface" refused "enp3s0" sidecar_routes
proc_fixture; printf "$BRIDGE_ROUTE" >> "$PROC/net/route"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "a second bridge for a network the daemon holds" ok "routes: one default through eth0" sidecar_routes
proc_fixture; printf 'docker0\t000013AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "a held network's subnet on the wrong bridge" refused "docker0	000013AC" sidecar_routes
proc_fixture; printf 'br-ffffffffffff\t000013AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "a held network's subnet on a stray bridge" refused "br-ffffffffffff	000013AC" sidecar_routes
proc_fixture; printf 'br-0123456789ab\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
FAKE_NETWORK=userA FAKE_INSPECT_EXTRA="$HELD_NET" expect "the default network's subnet on another network's bridge" refused "br-0123456789ab	000011AC" sidecar_routes
proc_fixture
FAKE_INSPECT_EXTRA='odd;bridge;short;;172.20.0.0/16|172.20.0.1,' expect "a network whose id names no bridge" refused "names no bridge" sidecar_routes
proc_fixture; printf 'docker0\t0000A8C0\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n' >> "$PROC/net/route"
expect "a bridge route to a destination no network holds" refused "docker0	0000A8C0" sidecar_routes
broken net/route 's/^docker0\t000011AC\t\(.*\)0000FFFF/docker0\t000011AC\t\100FFFFFF/'
expect "a bridge route to a network's address with another mask" refused "docker0	000011AC" sidecar_routes
proc_fixture
FAKE_DOCKER_FAIL="network inspect" expect "unreadable network subnets" refused "cannot read the bridges of the sidecar daemon's networks" sidecar_routes
broken net/route 's/^eth0\t00000000\t010012AC/enp3s0\t00000000\t010012AC/'
expect "the default through another interface" refused "enp3s0" sidecar_routes
proc_fixture; printf '%s fe800000000000000000000000000001 00000100 00000001 00000000 00000003     eth0\n' "$v6_head" >> "$PROC/net/ipv6_route"
expect "an IPv6 route with a gateway" refused "IPv6 route has a gateway" sidecar_routes
proc_fixture; printf '20010db8000000000000000000000000 20 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\n' >> "$PROC/net/ipv6_route"
expect "an IPv6 route to a global prefix" refused "global prefix" sidecar_routes

proc_fixture
expect "loopback sockets and the daemon API" ok "no socket off loopback but the daemon API on :2376" sidecar_baseline_listing
proc_fixture; printf '  2: 0200000A:1234 %s\n' "$ROW" >> "$PROC/net/udp"
expect "a UDP socket on a private address" refused "socket off loopback in /proc/net/udp" sidecar_baseline_listing
proc_fixture; printf '   2: 00000000:4A7C %s     0        0 13 1 0\n' "$LISTEN" >> "$PROC/net/tcp"
expect "a TCP listener on another port" refused "tcp LISTEN 00000000:4A7C" sidecar_baseline_listing
broken net/tcp '/:0948 /d'; sed -i '/:0948 /d' "$PROC/net/tcp6"
expect "no daemon API listener" refused "0 TCP listeners on the wildcard address" sidecar_baseline_listing
broken net/tcp 's/\(00000000:0948 .*00000000     \)0 /\11001 /'
expect "a daemon API listener owned by another uid" refused "tcp LISTEN 00000000:0948" sidecar_baseline_listing
broken net/tcp '/:0948 /d'
expect "the daemon API on the IPv6 wildcard alone" ok "no socket off loopback but the daemon API" sidecar_baseline_listing
proc_fixture; printf '   2: 00000000000000000000000000000000:4A7C %s     0        0 15 1 0\n' "$LISTEN" >> "$PROC/net/tcp6"
expect "a TCP listener on another port of the IPv6 wildcard" refused "tcp LISTEN 00000000000000000000000000000000:4A7C" sidecar_baseline_listing
broken net/tcp6 's/\(00000000:0948 .*00000000     \)0 /\11001 /'
expect "an IPv6 daemon API listener owned by another uid" refused "tcp LISTEN 00000000000000000000000000000000:0948" sidecar_baseline_listing
proc_fixture; printf '   2: 00000000000000000000000000000000:0948 %s     0        0 15 1 0\n' "$LISTEN" >> "$PROC/net/tcp6"
expect "two daemon API listeners on the IPv6 wildcard" refused "once per address family" sidecar_baseline_listing
proc_fixture; printf '  1: 00000000:0001 00000000:0000 07\n' >> "$PROC/net/raw"
expect "a raw socket" refused "a socket in /proc/net/raw" sidecar_baseline_listing
proc_fixture; printf '1 2 3 4 5 6 7 8 9\n' >> "$PROC/net/packet"
expect "a packet socket" refused "a socket in /proc/net/packet" sidecar_baseline_listing
proc_fixture; : > "$PROC/net/tcp"
expect "an unreadable TCP table" refused "cannot read $PROC/net/tcp" sidecar_baseline_listing

expect "an empty daemon of a supported version" ok "server 29.1.3, firewall backend iptables" sidecar_daemon
FAKE_CONTAINERS=abc123 expect "a container on the daemon" refused "holds containers" sidecar_daemon
FAKE_NETWORK=riftal_smoke_old_net expect "a leftover network" refused "not exactly bridge, host and none" sidecar_daemon
FAKE_DOCKER_FAIL=ps expect "an unreadable container list" refused "cannot list the sidecar daemon's containers" sidecar_daemon
FAKE_DOCKER_FAIL="network ls" expect "an unreadable network list" refused "cannot list the sidecar daemon's networks" sidecar_daemon
FAKE_INFO="29.1.2 iptables" expect "a daemon older than 29.1.3" refused "needs 29.1.3 or later" sidecar_daemon
FAKE_INFO="30.0.0 nftables" expect "the nftables backend" refused "on the iptables backend" sidecar_daemon
FAKE_DOCKER_FAIL=info expect "an unreadable daemon version" refused "cannot read the sidecar daemon version" sidecar_daemon

proc_fixture
expect "every proof of item 2a in a sidecar" ok "sidecar daemon: empty" sidecar_proofs
broken self/status 's/^Uid:.*/Uid:\t0\t0\t0\t0/'
FAKE_CONTAINERS=abc123 expect "the first refusal ends the proofs" refused "runs as uid 0" sidecar_proofs
out="$(FAKE_CONTAINERS=abc123 sidecar_proofs 2>&1)" || true
if ! grep -qF "holds containers" <<<"$out"; then
  pass "the first refusal stops the proofs before the daemon is read"
else
  fail "a later proof ran after the first refusal"
fi


net=riftal_smoke_ci_1_1_net
shape() { printf 'HostIp=127.0.0.1 HostPort=40001 Memory=2147483648 Env=[] Shape=Privileged=false,PublishAll=false,CapAdd=null,Devices=null,PidMode=,Bindings=%s,Published=%s,NetMode=%s,Networks=1' "$1" "$2" "${3:-$net}"; }
expect "an instance with one binding on 19132/udp" ok "" instance_shape "$(shape 1 1)" "$net"
expect "an instance with two port keys" refused "is not one binding on 19132/udp" instance_shape "$(shape 2 1)" "$net"
expect "an instance with two bindings under 19132/udp" refused "is not one binding on 19132/udp" instance_shape "$(shape 1 2)" "$net"
expect "an instance with no binding under 19132/udp" refused "is not one binding on 19132/udp" instance_shape "$(shape 1 0)" "$net"
expect "an instance on the host network" refused "is not one binding on 19132/udp" instance_shape "$(shape 1 1 host)" "$net"
expect "an instance privileged" refused "is not one binding on 19132/udp" instance_shape "$(shape 1 1 | sed 's/Privileged=false/Privileged=true/')" "$net"

tools="$work/tools"
mkdir "$tools" "$tools/a-directory"
printf '#!/bin/sh\n' > "$tools/jq"
printf '#!/bin/sh\n' > "$tools/curl"
chmod 755 "$tools/jq" "$tools/curl"
printf '#!/bin/sh\n' > "$tools/not-executable"
chmod 644 "$tools/not-executable"
export RUNNER_NAME=fixture-runner
JQ_BIN="$tools/jq" CURL_BIN="$tools/curl" expect "jq and curl both executable" ok "jq and curl present" runner_tools_present
JQ_BIN="$tools/absent" CURL_BIN="$tools/curl" expect "a missing jq" refused "$tools/absent is not an executable file" runner_tools_present
JQ_BIN="$tools/jq" CURL_BIN="$tools/absent" expect "a missing curl" refused "$tools/absent is not an executable file" runner_tools_present
JQ_BIN="$tools/jq" CURL_BIN="$tools/a-directory" expect "a directory in place of curl" refused "$tools/a-directory is not an executable file" runner_tools_present
JQ_BIN="$tools/not-executable" CURL_BIN="$tools/curl" expect "a mode 0644 file in place of jq" refused "$tools/not-executable is not an executable file" runner_tools_present

export GITHUB_TOKEN=unused GITHUB_REPOSITORY=Riftal-Games/riftal-infra
fake curl <<'EOF'
printf '[]'
EOF
expect "no open bots-stopped issue" ok "no open bots-stopped issue" bots_stopped_clear
fake curl <<'EOF'
printf '[{"number":9,"pull_request":{}}]'
EOF
expect "a pull request carrying the label" ok "no open bots-stopped issue" bots_stopped_clear
fake curl <<'EOF'
printf '[{"number":9}]'
EOF
expect "an open bots-stopped issue" refused "1 open bots-stopped" bots_stopped_clear
fake curl <<'EOF'
printf '<html>'
EOF
expect "an issue list that is not JSON" refused "came back unreadable" bots_stopped_clear
fake curl <<'EOF'
jq -nc '[range(100) | {number: ., pull_request: {}}]'
EOF
expect "a full page of items" refused "full page" bots_stopped_clear
fake curl <<'EOF'
exit 22
EOF
expect "an unreadable issue list" refused "cannot read the open" bots_stopped_clear

head_sha=fedcba9876543210fedcba9876543210fedcba98
base=89abcdef0123456789abcdef0123456789abcdef
export FAKE_CURL_LOG="$work/curl.log"
fake curl <<'EOF'
url="" out=""
while [ $# -gt 0 ]; do
  case "$1" in http*) url="$1" ;; -o) out="$2" ;; esac
  shift
done
printf '%s\n' "$url" >> "$FAKE_CURL_LOG"
case "$url" in
  */compare/*) [ -z "${FAKE_NO_COMPARE:-}" ] || exit 22; printf '%s' "$FAKE_COMPARE" ;;
  */contents/*) printf '%s' "${FAKE_FILE:-}" > "$out" ;;
esac
EOF
export FAKE_COMPARE="{\"merge_base_commit\":{\"sha\":\"$base\"}}" FAKE_FILE=body
expect "a merge base with a script" ok "is $base, 4 bytes" merge_base_script "$head_sha" "$work/m1"
if [ "$(cat "$work/m1/backup.sh")" = body ] && [ "$(cat "$work/m1/sha")" = "$base" ] \
    && grep -qxF "https://api.github.com/repos/$GITHUB_REPOSITORY/compare/main...$head_sha?per_page=1" "$FAKE_CURL_LOG" \
    && grep -qxF "https://api.github.com/repos/$GITHUB_REPOSITORY/contents/deploy/backup.sh?ref=$base" "$FAKE_CURL_LOG"; then
  pass "the script is read at the merge base of main with the head"
else
  fail "the requests were not main...head and the script at its merge base: $(cat "$FAKE_CURL_LOG")"
fi
FAKE_NO_COMPARE=1 expect "an unreadable comparison" refused "cannot read the merge base" merge_base_script "$head_sha" "$work/m2"
FAKE_COMPARE='{"merge_base_commit":{"sha":"main"}}' expect "a merge base that is not a sha" refused "cannot read the merge base" merge_base_script "$head_sha" "$work/m3"
FAKE_FILE='' expect "an empty script" refused "cannot read deploy/backup.sh at $base" merge_base_script "$head_sha" "$work/m4"

sha=0123456789abcdef0123456789abcdef01234567
printf '%s\n' "$sha" > "$work/pin.sha"
log="$work/docker.log"
fake docker <<EOF
printf '%s\n' "\$*" >> "$log"
case "\$1" in
  cp) [ -z "\${FAKE_FAIL_CP:-}" ] || exit 1 ;;
  create) [ -z "\${FAKE_FAIL_CREATE:-}" ] || exit 1 ;;
esac
case "\$1 \$2" in
  "image inspect") [ "\${FAKE_TAG:-yes}" = yes ] && { [ "\$3" = --format ] && echo sha256:abc; exit 0; }; exit 1 ;;
esac
exit 0
EOF
export GITHUB_RUN_ID=77 GITHUB_RUN_ATTEMPT=2
expect "a present tag" ok "riftal-devtools:$sha (sha256:abc)" devtools_extract "$work/out" "$work/pin.sha"
if grep -qE '^create --rm -m 1g --cpus 1 --name riftal_smoke_ci_77_2_devtools riftal-devtools:' "$log" \
    && grep -qE '^rm -v riftal_smoke_ci_77_2_devtools$' "$log"; then
  pass "the container is created limited and removed with -v"
else
  fail "the docker calls were not a limited create and an rm -v: $(cat "$log")"
fi
: > "$log"
FAKE_TAG=no expect "a tag not on the daemon" refused "is not on this Docker daemon" devtools_extract "$work/out" "$work/pin.sha"
if [ ! -s "$log" ] || ! grep -qE '^(pull|create) ' "$log"; then
  pass "a missing tag is never pulled or created"
else
  fail "a missing tag reached pull or create: $(cat "$log")"
fi
: > "$log"
FAKE_FAIL_CREATE=1 expect "a failing docker create" refused "cannot create a container" devtools_extract "$work/out" "$work/pin.sha"
: > "$log"
FAKE_FAIL_CP=1 expect "a failing docker cp" refused "cannot copy /devtools" devtools_extract "$work/out" "$work/pin.sha"
if grep -qE '^rm -v riftal_smoke_ci_77_2_devtools$' "$log"; then
  pass "a failed copy still removes the container"
else
  fail "a failed copy left the container: $(cat "$log")"
fi
mkdir "$work/there"
expect "a destination that exists" refused "already exists" devtools_extract "$work/there" "$work/pin.sha"
expect "an unreadable pin file" refused "cannot read the pinned" devtools_image "$work/absent.sha"
printf 'latest\n' > "$work/pin.sha"
expect "a pin that is not a sha" refused "not a full 40-character" devtools_image "$work/pin.sha"

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed: the bot-proofs checks refuse or pass as written.\n' "$PASSES"
