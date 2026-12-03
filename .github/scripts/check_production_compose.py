#!/usr/bin/env python3
"""Lint one compose file under deploy/production/, read as written.

The launch topology is one release-image instance and MySQL, so this lint reads
the YAML an operator wrote, not the model compose resolves, and refuses
whatever would let the file drift from that. Which service may publish, on
which address and with which flags is check_port_policy.py --production's.

  PRODUCTION_SERVICE_UNEXPECTED   a service other than mysql and instance
  PRODUCTION_SERVICE_MISSING      no mysql or no instance
  PRODUCTION_MYSQL_NOT_DIGEST     mysql's image is anything but a literal
                                  mysql@sha256:<64 hex>, so a moving tag such
                                  as mysql:8 cannot reach production
  PRODUCTION_MYSQL_BINLOG         mysql's command: lacks one of
                                  --binlog-format=ROW, --binlog-row-image=FULL,
                                  --binlog-expire-logs-seconds=2592000 and
                                  --binlog-expire-logs-auto-purge=ON, finally
                                  sets one to another value, or turns the binary
                                  log off, in any spelling mysqld accepts; or
                                  mysql sets entrypoint:, which could start
                                  mysqld with other flags. So retention is never
                                  left to an image default
  PRODUCTION_INSTANCE_UNPINNED    the instance's image is not a literal
                                  name:tag, or the tag is latest
  PRODUCTION_INSTANCE_NO_DEFINITION  no env_file: entry is an
                                  instances/<id>/instance.env of this tree
  PRODUCTION_INSTANCE_TAG_MISMATCH   its image is not the line of
                                  instances/<id>/image
  PRODUCTION_INSTANCE_ENV_FILE_EXTRA an env_file: entry other than its
                                  definition's instance.env
  PRODUCTION_INSTANCE_OWNED_KEY   command:, entrypoint:, healthcheck: or
                                  volumes_from: on the instance, which the
                                  release image owns, or POCKETMINE_ARGS,
                                  RIFTAL_LEVEL_ZONES or a
                                  RIFTAL_NETHERNET_ICE_ key in its environment:,
                                  which would override the definition
  PRODUCTION_ADVERTISE            the instance's environment: does not set
                                  RIFTAL_NETHERNET_ADVERTISE to exactly
                                  ${INSTANCE_ADVERTISE:-127.0.0.1}, or its
                                  definition sets it, which would commit an
                                  address
  PRODUCTION_BUILD_KEY            a build: key. An image is a tag or a digest.
  PRODUCTION_VOLUME_NOT_EXTERNAL  a named data volume, other than riftal-capture,
                                  not declared external: true, so a compose
                                  command could remove it
  PRODUCTION_DEV_PATH             riftal_dev, RIFTAL_DEV_ENV, riftal-dev-bots or
                                  DevTools in the compose file or in the
                                  instance's definition

Usage: check_production_compose.py --root DIR FILE
DIR is the tree that holds deploy/production/ and instances/.
Exit 0 when clean, 1 when there are findings, 2 when the input is unreadable.
"""

from __future__ import annotations

import re
import shlex
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.stderr.write("check_production_compose.py needs PyYAML\n")
    raise SystemExit(2)

sys.dont_write_bytecode = True

from check_alpha_compose import (
    CAPTURE_VOLUME,
    env_file_keys,
    env_files,
    environment_keys,
    image_tag,
    mounts,
    read_definition_image,
)
from check_port_policy import Finding

SERVICES = {"mysql", "instance"}
MYSQL_DIGEST_RE = re.compile(r"^mysql@sha256:[0-9a-f]{64}$")
DEV_PATH_RE = re.compile(r"riftal_dev|RIFTAL_DEV_ENV|riftal-dev-bots|DevTools", re.I)
# Keyed by the normalised option name. Each value is what
# deploy/binlog-check.sh reads back from the running server.
BINLOG_FLAGS = {
    "binlog-format": ("ROW",),
    "binlog-row-image": ("FULL",),
    "binlog-expire-logs-seconds": ("2592000",),
    "binlog-expire-logs-auto-purge": ("ON", "1", "TRUE"),
}
OWNED_KEYS = ("command", "entrypoint", "healthcheck", "volumes_from")
OWNED_ENVIRONMENT = (
    "POCKETMINE_ARGS",
    "RIFTAL_LEVEL_ZONES",
    "RIFTAL_NETHERNET_ICE_PORTS",
    "RIFTAL_NETHERNET_ICE_UDP_MUX",
)
ADVERTISE_KEY = "RIFTAL_NETHERNET_ADVERTISE"
ADVERTISE_ENTRY = "${INSTANCE_ADVERTISE:-127.0.0.1}"


def read_text(path):
    try:
        return Path(path).read_text(encoding="utf-8")
    except OSError:
        return ""


def option(token):
    """Return (name, value) as mysqld reads a --option token, else None.

    mysqld reads _ as -, drops a leading loose-, reads skip- and disable- as the
    option off and enable- as it on, and a boolean given no value as on.
    """
    if not token.startswith("--"):
        return None
    name, equals, value = token[2:].partition("=")
    name = name.replace("_", "-")
    if name.startswith("loose-"):
        name = name[len("loose-"):]
    for prefix, state in (("skip-", "OFF"), ("disable-", "OFF"), ("enable-", "ON")):
        if name.startswith(prefix):
            return name[len(prefix):], state
    return name, value.upper() if equals else "ON"


def command_flags(command):
    """Map each normalised option name to the value mysqld ends up with."""
    if isinstance(command, str):
        try:
            tokens = shlex.split(command)
        except ValueError:
            tokens = []
    elif isinstance(command, list):
        tokens = [str(token) for token in command]
    else:
        tokens = []
    flags = {}
    for token in tokens:
        parsed = option(token)
        if parsed is not None:
            flags[parsed[0]] = parsed[1]
    return flags


def environment_value(service, key):
    environment = service.get("environment")
    if isinstance(environment, dict):
        return environment.get(key)
    values = [
        str(item).partition("=")[2]
        for item in environment or []
        if str(item).partition("=")[0] == key
    ]
    return values[-1] if values else None


def lint(path, root, document, findings):
    compose_dir = Path(path).resolve().parent
    definitions = (Path(root) / "instances").resolve()
    services = document.get("services") or {}
    declared = document.get("volumes") or {}

    def add(code, where, detail):
        findings.append(Finding(code, path, where, detail))

    for name in sorted(set(services) - SERVICES):
        add(
            "PRODUCTION_SERVICE_UNEXPECTED",
            f"services.{name}",
            "the launch topology is mysql and instance, and nothing else.",
        )
    for name in sorted(SERVICES - set(services)):
        add("PRODUCTION_SERVICE_MISSING", "services", f"no {name} service.")

    not_external = set()
    for name, service in services.items():
        where = f"services.{name}"
        if "build" in service:
            add("PRODUCTION_BUILD_KEY", where, "a build: key. An image is pulled.")
        for mount in mounts(service):
            source = mount["source"]
            if mount["bind"] or source is None or source == CAPTURE_VOLUME:
                continue
            volume = declared.get(source)
            if not (isinstance(volume, dict) and volume.get("external")):
                if source not in not_external:
                    not_external.add(source)
                    add(
                        "PRODUCTION_VOLUME_NOT_EXTERNAL",
                        f"volumes.{source}",
                        "holds data and is not declared external: true.",
                    )

    mysql = services.get("mysql")
    if mysql is not None:
        image = mysql.get("image")
        if not isinstance(image, str) or not MYSQL_DIGEST_RE.match(image):
            add(
                "PRODUCTION_MYSQL_NOT_DIGEST",
                "services.mysql",
                f"image {image!r} is not a literal mysql@sha256:<64 hex>.",
            )

        flags = command_flags(mysql.get("command"))
        for name, accepted in BINLOG_FLAGS.items():
            if flags.get(name) not in accepted:
                add(
                    "PRODUCTION_MYSQL_BINLOG",
                    "services.mysql",
                    f"command: does not finally set --{name}={accepted[0]}.",
                )
        if flags.get("log-bin") == "OFF":
            add(
                "PRODUCTION_MYSQL_BINLOG",
                "services.mysql",
                "command: turns the binary log off.",
            )
        if "entrypoint" in mysql:
            add(
                "PRODUCTION_MYSQL_BINLOG",
                "services.mysql",
                "sets entrypoint:, so the flags in command: are not the ones "
                "mysqld starts with.",
            )

    instance = services.get("instance")
    definition_file = None
    if instance is not None:
        where = "services.instance"
        files = env_files(instance, compose_dir)
        definition_files = [
            f for f in files if f.name == "instance.env" and f.parent.parent == definitions
        ]
        if not definition_files:
            add(
                "PRODUCTION_INSTANCE_NO_DEFINITION",
                where,
                "no env_file: entry is an instances/<id>/instance.env of this "
                "tree, so its tag cannot be compared with a definition.",
            )
        else:
            definition_file = definition_files[0]
            for extra in files:
                if extra != definition_file:
                    add(
                        "PRODUCTION_INSTANCE_ENV_FILE_EXTRA",
                        where,
                        f"env_file: lists {extra}, and its definition's "
                        "instance.env is the only source of its flags.",
                    )

        image = instance.get("image")
        if image_tag(image) is None:
            add(
                "PRODUCTION_INSTANCE_UNPINNED",
                where,
                f"image {image!r} is not a literal name:tag, and latest is not "
                "a tag.",
            )
        elif definition_file is not None:
            recorded = read_definition_image(definitions, definition_file.parent.name)
            if recorded != image:
                add(
                    "PRODUCTION_INSTANCE_TAG_MISMATCH",
                    where,
                    f"image {image} is not the {recorded} that "
                    f"instances/{definition_file.parent.name}/image records.",
                )

        owned = [key for key in OWNED_KEYS if key in instance]
        owned += [key for key in OWNED_ENVIRONMENT if key in environment_keys(instance)]
        for key in owned:
            add(
                "PRODUCTION_INSTANCE_OWNED_KEY",
                where,
                f"sets {key}, which the release image or the instance "
                "definition owns.",
            )

    if instance is not None:
        if environment_value(instance, ADVERTISE_KEY) != ADVERTISE_ENTRY:
            add(
                "PRODUCTION_ADVERTISE",
                "services.instance",
                f"environment: does not set {ADVERTISE_KEY} to {ADVERTISE_ENTRY}.",
            )
        if definition_file is not None and ADVERTISE_KEY in env_file_keys(
            definition_file
        ):
            add(
                "PRODUCTION_ADVERTISE",
                "services.instance",
                f"its definition sets {ADVERTISE_KEY}. No address is committed.",
            )

    text = read_text(path)
    if definition_file is not None:
        text += "\n" + read_text(definition_file)
    if DEV_PATH_RE.search(text):
        add(
            "PRODUCTION_DEV_PATH",
            "file",
            "names a dev-only path, which a production file does not carry.",
        )


def main(argv):
    args = argv[1:]
    if len(args) != 3 or args[0] != "--root":
        sys.stderr.write(__doc__)
        return 2
    root, path = args[1], args[2]
    try:
        with open(path, encoding="utf-8") as handle:
            document = yaml.safe_load(handle)
    except (OSError, yaml.YAMLError) as exc:
        sys.stderr.write(f"{path}: cannot read the compose file: {exc}\n")
        return 2
    if not isinstance(document, dict):
        sys.stderr.write(f"{path}: the compose file is not a mapping\n")
        return 2

    findings = []
    lint(path, root, document, findings)
    for finding in findings:
        print(f"::error file={finding.path}::{finding}")
    print(f"{len(findings)} production lint finding(s) in {path}")
    return 1 if findings else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
