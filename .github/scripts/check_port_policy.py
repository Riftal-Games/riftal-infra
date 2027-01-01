#!/usr/bin/env python3
"""Enforce this repo's port rules on one compose file.

Reads the compose model `docker compose config --format json` prints for the
file on stdin, so interpolation, anchors, short and long port syntax and port
ranges arrive already resolved by compose itself. A `${VAR:-127.0.0.1}` bind is
judged by its default, the address the stack takes when nobody widens it.

BEDROCK_TCP_PUBLISH. Bedrock is RakNet over UDP. A publish of 19132 that is not
udp gives a container that looks healthy and that no client can join. Compose
reads a publish with no protocol as tcp, so the mistake is silent. The one
exception is the alpha publisher's 19132/tcp below, which is NetherNet
signaling and is judged there.

LOOPBACK_BIND_REQUIRED. Instances run with xbox-auth off, so a publish on any
address wider than 127.0.0.1 lets whoever reaches it claim any identity. A
publish with no address binds every interface.

HOST_NETWORK_MODE. network_mode: host puts every listening port on every
interface and leaves no ports list for the rule above to read.

With --alpha, for a compose file under deploy/alpha/, one service authenticates
its own players, so LOOPBACK_BIND_REQUIRED's reason does not hold for it and the
policy states the invariant that does. A publishing service is refused unless
its POCKETMINE_ARGS, as the model resolves it from env_file, carries each of
--xbox-auth=true (ALPHA_PUBLISH_XBOX_AUTH), --auto-report.enabled=0
(ALPHA_PUBLISH_CRASH_UPLOAD), --anonymous-statistics.enabled=0
(ALPHA_PUBLISH_USAGE_REPORT), --enable-ipv6=0 (ALPHA_PUBLISH_IPV6) and
--transport.name=nethernet,raknet (ALPHA_PUBLISH_TRANSPORT) exactly once and no
other value of it, the list core defaults to, spelled out so a core whose
default moves cannot change the listeners unseen. Core reads a repeated option as an array, which getPropertyBool
casts to true and getConfigBool reads as false, so a flag given twice is
refused even when both tokens agree. The crash upload and usage report flags
are 0 because core casts the string false to true. ALPHA_PUBLISH_VERIFY_XUID is any
--player.verify-xuid token, which stays at core's default.
ALPHA_PUBLISH_DEV_BOTS is --riftal-dev-bots in that value or in its command,
and ALPHA_PUBLISH_DEV_ENV is RIFTAL_DEV_ENV anywhere in its environment.
ALPHA_PUBLISH_PORT is a publish of anything but 19132/udp (RakNet), 19132/tcp
(NetherNet signaling at server-port) and 19140 to 19160/udp (WebRTC media), each
on its own number, or the absence of one of them. Every one binds the loopback
default like any other publish, and LAN discovery on 7551 is not among them.
ALPHA_PUBLISH_ICE is RIFTAL_NETHERNET_ICE_UDP_MUX and RIFTAL_NETHERNET_ICE_PORTS
that are not, as a pair, false with 19140-19160 or true with 19140-19140.
ALPHA_PUBLISH_CAP is the pair false with 19140-19160, whose ports carry 21
NetherNet connections, beside a --max-players above 21.
ALPHA_PUBLISH_ADVERTISE is a RIFTAL_NETHERNET_ADVERTISE that resolves to
anything but 127.0.0.1. ALPHA_PUBLISH_NETHERNET_SETTING is any
--transport.nethernet token in POCKETMINE_ARGS or command, which would set
advertise-addresses, ice-servers, signaling TLS, builtin-signaling.port,
reverse-proxy or another NetherNet setting past the start path and core.
ALPHA_MULTIPLE_PUBLISHERS is a file with more than one publishing service. The
loopback default holds there too.

With --production, for a compose file under deploy/production/, the one
publishing service is named `instance`, and every alpha publisher rule above
judges it, since it authenticates its own clients. A publish on any other
service, MySQL included, is PRODUCTION_PUBLISHER_NOT_INSTANCE.

Usage: docker compose -f FILE config --format json |
         check_port_policy.py [--alpha | --production] FILE
Exit 0 when clean, 1 when there are findings, 2 when the input is unreadable.
"""

from __future__ import annotations

import json
import sys

BEDROCK_PORTS = {19132}
LOOPBACK_BIND = "127.0.0.1"
ALPHA_REQUIRED_FLAGS = (
    ("ALPHA_PUBLISH_XBOX_AUTH", "--xbox-auth", "true"),
    ("ALPHA_PUBLISH_CRASH_UPLOAD", "--auto-report.enabled", "0"),
    ("ALPHA_PUBLISH_USAGE_REPORT", "--anonymous-statistics.enabled", "0"),
    ("ALPHA_PUBLISH_IPV6", "--enable-ipv6", "0"),
    ("ALPHA_PUBLISH_TRANSPORT", "--transport.name", "nethernet,raknet"),
)
ALPHA_VERIFY_XUID_FLAG = "--player.verify-xuid"
ALPHA_ICE_KEYS = ("RIFTAL_NETHERNET_ICE_UDP_MUX", "RIFTAL_NETHERNET_ICE_PORTS")
ALPHA_ICE_PAIRS = (("false", "19140-19160"), ("true", "19140-19140"))
ALPHA_CAP_FLAG = "--max-players"
ALPHA_MUX_OFF_CAP = 21
ALPHA_ADVERTISE_KEY = "RIFTAL_NETHERNET_ADVERTISE"
ALPHA_NETHERNET_FLAG = "--transport.nethernet"
ALPHA_SIGNALING = (19132, "tcp")
ALPHA_PUBLISHES = (
    (19132, 19132, "udp"),
    (19132, 19132, "tcp"),
    (19140, 19160, "udp"),
)
ALPHA_DEV_BOTS_FLAG = "--riftal-dev-bots"
ALPHA_DEV_ENV = "RIFTAL_DEV_ENV"
PRODUCTION_PUBLISHER = "instance"


class Finding:
    def __init__(self, code, path, where, detail):
        self.code = code
        self.path = path
        self.where = where
        self.detail = detail

    def __str__(self):
        return f"{self.path}: {self.code}: {self.where}: {self.detail}"


def check_publish(findings, path, where, port, alpha_publisher=False):
    target = port.get("target")
    proto = str(port.get("protocol") or "tcp").lower()
    host_ip = port.get("host_ip") or ""

    signaling = alpha_publisher and one_to_one(port) == [ALPHA_SIGNALING]
    if target in BEDROCK_PORTS and proto != "udp" and not signaling:
        findings.append(
            Finding(
                "BEDROCK_TCP_PUBLISH",
                path,
                where,
                f"port {target} published as {proto}. Bedrock is RakNet over UDP; "
                f"declare it as {target}/udp or no client can join.",
            )
        )

    if host_ip != LOOPBACK_BIND:
        findings.append(
            Finding(
                "LOOPBACK_BIND_REQUIRED",
                path,
                where,
                f"publishes {target}/{proto} on {host_ip or 'every interface'}. "
                f"A publish binds {LOOPBACK_BIND} and nothing wider.",
            )
        )


def one_to_one(port):
    """The (host port, protocol) pairs a publish maps onto the same container
    ports, or None when it is anything else: no host port, a different target,
    or a host range onto one target."""
    proto = str(port.get("protocol") or "tcp").lower()
    published = str(port.get("published") or "")
    target = str(port.get("target") or "")
    if published != target:
        return None
    low, _, high = published.partition("-")
    high = high or low
    if not (low.isdigit() and high.isdigit()) or int(high) < int(low):
        return None
    return [(number, proto) for number in range(int(low), int(high) + 1)]


def alpha_allowed():
    return {
        (number, proto)
        for low, high, proto in ALPHA_PUBLISHES
        for number in range(low, high + 1)
    }


def describe_pairs(pairs):
    """Consecutive ports of one protocol as 19140-19160/udp."""
    parts = []
    for proto in sorted({p for _, p in pairs}):
        numbers = sorted(n for n, p in pairs if p == proto)
        start = previous = numbers[0]
        for number in numbers[1:] + [None]:
            if number is not None and number == previous + 1:
                previous = number
                continue
            span = str(start) if start == previous else f"{start}-{previous}"
            parts.append(f"{span}/{proto}")
            start = previous = number
    return ", ".join(parts)


def option_tokens(tokens, name):
    return [t for t in tokens if t == name or t.startswith(name + "=")]


def command_text(service):
    command = service.get("command") or ""
    if isinstance(command, list):
        return " ".join(str(part) for part in command)
    return str(command)


def check_alpha_publisher(findings, path, where, service):
    environment = service.get("environment") or {}
    args = environment.get("POCKETMINE_ARGS") or ""
    tokens = args.split()

    for code, name, value in ALPHA_REQUIRED_FLAGS:
        given = option_tokens(tokens, name)
        if given != [f"{name}={value}"]:
            findings.append(
                Finding(
                    code,
                    path,
                    where,
                    f"publishes a port but its POCKETMINE_ARGS "
                    f"({args or 'unset'}) does not carry {name}={value} "
                    f"exactly once and no other value of {name}.",
                )
            )

    if option_tokens(tokens, ALPHA_VERIFY_XUID_FLAG):
        findings.append(
            Finding(
                "ALPHA_PUBLISH_VERIFY_XUID",
                path,
                where,
                f"publishes a port and names {ALPHA_VERIFY_XUID_FLAG} in its "
                "POCKETMINE_ARGS. It stays at core's default.",
            )
        )

    allowed = alpha_allowed()
    covered = set()
    refused = []
    for port in service.get("ports") or []:
        pairs = one_to_one(port)
        if pairs is None or not set(pairs) <= allowed:
            refused.append(
                f"{port.get('published') or 'unset'}:{port.get('target')}/"
                f"{str(port.get('protocol') or 'tcp').lower()}"
            )
        else:
            covered.update(pairs)
    missing = allowed - covered
    if refused or missing:
        detail = []
        if refused:
            detail.append(f"publishes {', '.join(refused)}")
        if missing:
            detail.append(f"does not publish {describe_pairs(missing)}")
        expected = ", ".join(
            f"{low if low == high else f'{low}-{high}'}/{proto}"
            for low, high, proto in ALPHA_PUBLISHES
        )
        findings.append(
            Finding(
                "ALPHA_PUBLISH_PORT",
                path,
                where,
                f"{' and '.join(detail)}. The publishes are exactly {expected}, "
                "each on the same number inside and outside.",
            )
        )

    if ALPHA_DEV_BOTS_FLAG in args or ALPHA_DEV_BOTS_FLAG in command_text(service):
        findings.append(
            Finding(
                "ALPHA_PUBLISH_DEV_BOTS",
                path,
                where,
                f"publishes a port and names {ALPHA_DEV_BOTS_FLAG} in its "
                "POCKETMINE_ARGS or command.",
            )
        )

    ice = tuple(str(environment.get(key) or "") for key in ALPHA_ICE_KEYS)
    if ice not in ALPHA_ICE_PAIRS:
        findings.append(
            Finding(
                "ALPHA_PUBLISH_ICE",
                path,
                where,
                f"publishes a port with {ALPHA_ICE_KEYS[0]}={ice[0] or 'unset'} "
                f"and {ALPHA_ICE_KEYS[1]}={ice[1] or 'unset'}. The pair is false "
                "with 19140-19160 or true with 19140-19140.",
            )
        )

    if ice == ALPHA_ICE_PAIRS[0]:
        over = [
            token
            for token in option_tokens(tokens, ALPHA_CAP_FLAG)
            if not token.partition("=")[2].isdigit()
            or int(token.partition("=")[2]) > ALPHA_MUX_OFF_CAP
        ]
        if over:
            findings.append(
                Finding(
                    "ALPHA_PUBLISH_CAP",
                    path,
                    where,
                    f"publishes a port with {ALPHA_ICE_KEYS[0]}=false and "
                    f"{ALPHA_ICE_KEYS[1]}=19140-19160, which carry "
                    f"{ALPHA_MUX_OFF_CAP} NetherNet connections, and names "
                    f"{', '.join(over)}. The cap is at most {ALPHA_MUX_OFF_CAP} "
                    "while mux is off.",
                )
            )

    advertise = environment.get(ALPHA_ADVERTISE_KEY, LOOPBACK_BIND)
    if advertise != LOOPBACK_BIND:
        findings.append(
            Finding(
                "ALPHA_PUBLISH_ADVERTISE",
                path,
                where,
                f"{ALPHA_ADVERTISE_KEY} resolves to {advertise!r}. Its default "
                f"is {LOOPBACK_BIND} and nothing else.",
            )
        )

    if ALPHA_NETHERNET_FLAG in args or ALPHA_NETHERNET_FLAG in command_text(service):
        findings.append(
            Finding(
                "ALPHA_PUBLISH_NETHERNET_SETTING",
                path,
                where,
                f"names a {ALPHA_NETHERNET_FLAG} setting in its POCKETMINE_ARGS "
                "or command. No NetherNet setting is committed as a flag.",
            )
        )

    if ALPHA_DEV_ENV in environment:
        findings.append(
            Finding(
                "ALPHA_PUBLISH_DEV_ENV",
                path,
                where,
                f"publishes a port and sets {ALPHA_DEV_ENV} in its environment.",
            )
        )


def check_compose(path, model, findings, alpha=False, production=False):
    services = model.get("services") or {}
    publishers = [name for name, s in services.items() if s.get("ports")]
    if production:
        for name in publishers:
            if name != PRODUCTION_PUBLISHER:
                findings.append(
                    Finding(
                        "PRODUCTION_PUBLISHER_NOT_INSTANCE",
                        path,
                        f"services.{name}",
                        f"publishes a port. Only {PRODUCTION_PUBLISHER} does; "
                        "every other service stays on the compose network.",
                    )
                )
    if alpha and len(publishers) > 1:
        findings.append(
            Finding(
                "ALPHA_MULTIPLE_PUBLISHERS",
                path,
                "services",
                f"{len(publishers)} services publish a port "
                f"({', '.join(publishers)}). Only the one instance may.",
            )
        )

    for name, service in services.items():
        where = f"services.{name}"

        if service.get("network_mode") == "host":
            findings.append(
                Finding(
                    "HOST_NETWORK_MODE",
                    path,
                    where,
                    "network_mode: host puts every listening port on every "
                    "interface and bypasses the publish rules entirely.",
                )
            )

        judged_as_alpha = alpha or (production and name == PRODUCTION_PUBLISHER)
        for index, port in enumerate(service.get("ports") or []):
            check_publish(
                findings, path, f"{where}.ports[{index}]", port, judged_as_alpha
            )

        if judged_as_alpha and service.get("ports"):
            check_alpha_publisher(findings, path, where, service)


def main(argv):
    args = argv[1:]
    alpha = "--alpha" in args
    production = "--production" in args
    args = [a for a in args if a not in ("--alpha", "--production")]
    if len(args) != 1 or (alpha and production):
        sys.stderr.write(__doc__)
        return 2
    path = args[0]
    try:
        model = json.load(sys.stdin)
    except json.JSONDecodeError as exc:
        sys.stderr.write(f"{path}: no compose model on stdin: {exc}\n")
        return 2
    if not isinstance(model, dict):
        sys.stderr.write(f"{path}: the compose model is not a mapping\n")
        return 2

    findings = []
    check_compose(path, model, findings, alpha, production)
    for finding in findings:
        print(f"::error file={finding.path}::{finding}")
    print(f"{len(findings)} finding(s) in {path}")
    return 1 if findings else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
