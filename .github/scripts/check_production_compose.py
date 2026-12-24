#!/usr/bin/env python3
"""Lint one compose file under deploy/production/, read as written.

The launch topology is one release-image instance and MySQL, so this lint reads
the YAML an operator wrote, not the model compose resolves, and refuses
whatever would let the file drift from that. Which service may publish, on
which address and with which flags is check_port_policy.py --production's.

  PRODUCTION_SERVICE_UNEXPECTED   a service other than mysql, instance, backup
                                  and migrate
  PRODUCTION_SERVICE_MISSING      one of those four is absent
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
  PRODUCTION_OPS_TAG_MISMATCH     backup or migrate is not a literal name:tag
                                  outside the instance's repository at the tag
                                  instances/<id>/image records
  PRODUCTION_MIGRATE_PROFILE      migrate is not under profiles: [ops] alone,
                                  so `up` would run it
  PRODUCTION_LOG_LIMITS           mysql, instance, backup or migrate has no
                                  logging: with the json-file or local driver
                                  and a literal max-size and max-file, so its
                                  log can grow until the disk is full
  PRODUCTION_BACKUP_WIRING        no coordinated set could be taken on a
                                  schedule: the instance's /data volume is not
                                  at /worlds/<volume>:ro in backup, no named
                                  volume at /backups, riftal-capture not
                                  writable in backup and read-only in the
                                  instance, or no restart: unless-stopped
  PRODUCTION_INSTANCE_NO_STDIN    the instance lacks stdin_open: true, so `stop`
                                  cannot be typed at it
  PRODUCTION_INSTANCE_RESTART     the instance's restart is not unless-stopped,
                                  so a host reboot leaves the game down
  PRODUCTION_SECRET_SCOPE         mysql, backup or instance reads a password
                                  that is not its own
  PRODUCTION_DEV_PATH             riftal_dev, RIFTAL_DEV_ENV, riftal-dev-bots,
                                  DevTools, DESIGNBRIDGE_TOKEN or
                                  RIFTAL_CLIENT_PILOT in the compose file or in
                                  the instance's definition
  PRODUCTION_FEEDBACK_FOLDER      a mount on any of the four whose source is the
                                  feedback secrets folder, a folder above it or
                                  a path inside it
  PRODUCTION_MOUNT_INTERPOLATED   a mount on any of the four whose source holds
                                  a $, which this lint cannot read
  PRODUCTION_CREDENTIAL_NAME      a name holding API_KEY or WEBHOOK on any of
                                  the four, as an environment key or a ${NAME}
                                  reference, or in the instance's definition,
                                  except RIFTAL_CUSTODY_WEBHOOK_URL on the
                                  instance (ADR 055)
  PRODUCTION_MOUNT_BIND           a mount on any of the four whose source is a host
                                  path
  PRODUCTION_KEY_UNLISTED         a key outside what that service uses, such as
                                  extends, secrets, configs or volumes_from
  PRODUCTION_TOP_LEVEL            a top-level key other than services and volumes
  PRODUCTION_VOLUME_DRIVER        a declared volume with driver_opts or a driver
                                  other than local
  PRODUCTION_WORKER_PASSWORD      the feedback worker's password named anywhere in
                                  a service but migrate, by name or by reference

The file feedback.compose.yaml is judged by its own closed rule instead of the
four-service rule above. It defines the feedback worker and nothing else
(ADR 067 item 4), and is compared with the compose.yaml beside it:

  FEEDBACK_TOP_LEVEL              a top-level key other than services
  FEEDBACK_SERVICES               a service other than feedback, or no feedback
  FEEDBACK_KEY                    a key of the service outside the closed list:
                                  image, command, user, environment, volumes,
                                  healthcheck, restart, stop_grace_period,
                                  mem_limit, cpus, logging
  FEEDBACK_IMAGE                  not the literal image of the instance in
                                  compose.yaml
  FEEDBACK_COMMAND                not the worker's script
  FEEDBACK_USER                   not 1000:1000
  FEEDBACK_RESTART                not unless-stopped
  FEEDBACK_STOP_GRACE             stop_grace_period not 30s
  FEEDBACK_LIMITS                 no literal memory or CPU limit
  FEEDBACK_LOG_LIMITS             the same rule as PRODUCTION_LOG_LIMITS
  FEEDBACK_HEALTHCHECK            not disabled
  FEEDBACK_ENVIRONMENT            a name or value other than the database's
                                  host, port, schema and login, a stop grace of
                                  30 and the login's password as a required
                                  variable
  FEEDBACK_VOLUMES                anything but the read-only bind of the secrets
                                  folder, with create_host_path off, and tmpfs
                                  at /data and /plugins

Usage: check_production_compose.py --root DIR FILE
DIR is the tree that holds deploy/production/ and instances/.
Exit 0 when clean, 1 when there are findings, 2 when the input is unreadable.
"""

from __future__ import annotations

import posixpath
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
    DEV_NAMES,
    env_file_keys,
    env_files,
    environment_keys,
    image_tag,
    mounts,
    read_definition_image,
    read_text,
)
from check_port_policy import Finding

SERVICES = {"mysql", "instance", "backup", "migrate"}
OPS_SERVICES = ("backup", "migrate")
SECRET_REF_RE = re.compile(r"\$\{?([A-Za-z0-9_]*PASSWORD[A-Za-z0-9_]*)")
BACKUP_SECRET = "RIFTAL_DB_PASSWORD_BACKUP"
MYSQL_DIGEST_RE = re.compile(r"^mysql@sha256:[0-9a-f]{64}$")
DEV_PATH_RE = re.compile(r"riftal_dev|RIFTAL_DEV_ENV|riftal-dev-bots|DevTools|" + DEV_NAMES, re.I)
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

OVERLAY_NAME = "feedback.compose.yaml"
SECRETS_FOLDER = "/etc/riftal/production/feedback"
SECRETS_TARGET = "/run/secrets/feedback"
SECRETS_SOURCE = "${FEEDBACK_SECRETS_DIR:-" + SECRETS_FOLDER + "}"
WORKER_SECRET = "RIFTAL_DB_PASSWORD_FEEDBACK_WORKER"
WORKER_COMMAND = ["php", "/opt/riftal/feedback-worker/worker.php"]
WORKER_USER = "1000:1000"
WORKER_LITERALS = {
    "MYSQL_HOST": "mysql",
    "MYSQL_PORT": "3306",
    "MYSQL_DATABASE": "riftal_alpha",
    "MYSQL_USER": "feedback_worker",
    "FEEDBACK_STOP_GRACE_SECONDS": "30",
}
WORKER_KEYS = (
    "image",
    "command",
    "user",
    "environment",
    "volumes",
    "healthcheck",
    "restart",
    "stop_grace_period",
    "mem_limit",
    "cpus",
    "logging",
)
WORKER_VOLUMES = (
    {
        "type": "bind",
        "source": SECRETS_SOURCE,
        "target": SECRETS_TARGET,
        "read_only": True,
        "bind": {"create_host_path": False},
    },
    {"type": "tmpfs", "target": "/data"},
    {"type": "tmpfs", "target": "/plugins"},
)
WORKER_SECRET_ENTRY_RE = re.compile(r"^\$\{" + WORKER_SECRET + r":\?[^}]+\}$")
CREDENTIAL_NAME_RE = re.compile(r"[A-Za-z0-9_]*(?:API_KEY|WEBHOOK)[A-Za-z0-9_]*")
REFERENCE_RE = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")
CUSTODY_WEBHOOK = "RIFTAL_CUSTODY_WEBHOOK_URL"
# Every key a base service may set. Anything else, extends, secrets, configs
# and volumes_from among them, could bring the secrets folder in.
SERVICE_KEYS = {
    "mysql": ("image", "build", "command", "entrypoint", "healthcheck", "environment",
              "ports", "volumes", "restart", "mem_limit", "cpus", "logging"),
    "instance": ("image", "build", "command", "entrypoint", "healthcheck", "volumes_from",
                 "env_file", "environment", "ports", "volumes", "depends_on", "stdin_open",
                 "restart", "stop_grace_period", "mem_limit", "cpus", "logging"),
    "backup": ("image", "build", "environment", "ports", "volumes", "depends_on",
               "restart", "mem_limit", "cpus", "logging"),
    "migrate": ("image", "build", "command", "environment", "ports", "profiles",
                "depends_on", "mem_limit", "cpus", "logging"),
}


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


def own_secret(service_name, secret):
    """Whether a service may read the password. migrate provisions every login."""
    if service_name == "mysql":
        return secret == "MYSQL_ROOT_PASSWORD"
    if service_name == "backup":
        return secret == BACKUP_SECRET
    if service_name == "instance":
        return secret.startswith("RIFTAL_DB_PASSWORD_") and secret != BACKUP_SECRET
    return True


def lint_ops(services, recorded, add):
    """backup and migrate, and what a coordinated set needs of the instance."""
    for name in OPS_SERVICES:
        if name not in services:
            continue
        image = services[name].get("image")
        tag = image_tag(image)
        if tag is None or (
            recorded is not None
            and (
                tag != image_tag(recorded)
                or image.rpartition(":")[0] == recorded.rpartition(":")[0]
            )
        ):
            add(
                "PRODUCTION_OPS_TAG_MISMATCH",
                f"services.{name}",
                f"image {image!r} is not the ops image under the tag of {recorded}.",
            )

    migrate = services.get("migrate")
    if migrate is not None and migrate.get("profiles") != ["ops"]:
        add(
            "PRODUCTION_MIGRATE_PROFILE",
            "services.migrate",
            "is not under profiles: [ops], so `up` would run it.",
        )

    for name, service in services.items():
        environment = str(service.get("environment") or "")
        for secret in sorted(set(SECRET_REF_RE.findall(environment))):
            if not own_secret(name, secret):
                add(
                    "PRODUCTION_SECRET_SCOPE",
                    f"services.{name}",
                    f"reads {secret}, which is not its own.",
                )

    instance = services.get("instance")
    if instance is None:
        return
    if instance.get("stdin_open") is not True:
        add(
            "PRODUCTION_INSTANCE_NO_STDIN",
            "services.instance",
            "lacks stdin_open: true, so `stop` cannot be typed at it.",
        )
    if instance.get("restart") != "unless-stopped":
        add(
            "PRODUCTION_INSTANCE_RESTART",
            "services.instance",
            f"restart is {instance.get('restart', 'unset')!r}, not unless-stopped: "
            "a host reboot stops the game with exit 0 and on-failure leaves it down.",
        )

    backup = services.get("backup")
    if backup is None:
        return

    def wired(detail):
        add("PRODUCTION_BACKUP_WIRING", "services.backup", detail)

    held = mounts(backup)
    own = mounts(instance)
    for mount in own:
        volume = mount["source"]
        if mount["target"] == "/data" and not any(
            h["source"] == volume
            and h["target"] == f"/worlds/{volume}"
            and h["read_only"]
            for h in held
        ):
            wired(f"has no {volume}:/worlds/{volume}:ro.")
    if not any(
        h["target"] == "/backups" and h["source"] and not h["bind"] for h in held
    ):
        wired("mounts no named volume at /backups.")
    writes = any(
        h["source"] == CAPTURE_VOLUME and not h["read_only"] for h in held
    )
    reads = any(m["source"] == CAPTURE_VOLUME and m["read_only"] for m in own)
    if not (writes and reads):
        wired(f"{CAPTURE_VOLUME} is not writable here and read-only on the instance.")
    if backup.get("restart") != "unless-stopped":
        wired("restart is not unless-stopped, so a reboot ends the schedule.")


def mount_source(entry):
    """The source of one volumes: entry in either syntax, or None."""
    if isinstance(entry, dict):
        source = entry.get("source")
        return None if source is None else str(source)
    parts = str(entry).split(":")
    return parts[0] if len(parts) > 1 else None


def reaches_secrets_folder(source):
    """Whether an absolute mount source is the folder, one above it or one inside it."""
    absolute = posixpath.normpath(source)
    return (
        absolute == SECRETS_FOLDER
        or SECRETS_FOLDER.startswith(absolute.rstrip("/") + "/")
        or absolute.startswith(SECRETS_FOLDER + "/")
    )


def lint_credentials(name, service, definition_file, add):
    """What no base service may mount or name, since the secrets folder belongs
    to the feedback worker alone (ADR 067 item 5)."""
    where = f"services.{name}"
    for key in sorted(set(service) - set(SERVICE_KEYS.get(name, service))):
        add("PRODUCTION_KEY_UNLISTED", where, f"sets {key}, which this service does not use.")
    for entry in service.get("volumes") or []:
        source = mount_source(entry)
        if source is None:
            continue
        if "$" in source:
            add(
                "PRODUCTION_MOUNT_INTERPOLATED",
                where,
                f"mounts {source!r}, a source this lint cannot read.",
            )
        elif source.startswith("/") and reaches_secrets_folder(source):
            add(
                "PRODUCTION_FEEDBACK_FOLDER",
                where,
                f"mounts {source}, which is or holds the feedback secrets folder.",
            )
        elif (
            "/" in source
            or source.startswith(("~", "."))
            or (isinstance(entry, dict) and entry.get("type") == "bind")
        ):
            add(
                "PRODUCTION_MOUNT_BIND",
                where,
                f"mounts the host path {source}; only declared volumes are mounted.",
            )

    names = environment_keys(service) | set(REFERENCE_RE.findall(str(service)))
    if name == "instance" and definition_file is not None:
        names |= env_file_keys(definition_file)
        names |= set(REFERENCE_RE.findall(read_text(definition_file)))
    for found in sorted(n for n in names if CREDENTIAL_NAME_RE.fullmatch(n)):
        if name == "instance" and found == CUSTODY_WEBHOOK:
            continue
        add(
            "PRODUCTION_CREDENTIAL_NAME",
            where,
            f"names {found}. A key or a webhook is a file in the feedback "
            "secrets folder, never an environment variable.",
        )

    if name != "migrate" and (WORKER_SECRET in names or WORKER_SECRET in str(service)):
        add(
            "PRODUCTION_WORKER_PASSWORD",
            where,
            f"names {WORKER_SECRET}, the feedback worker's own password, which "
            "only migrate and the worker may read.",
        )


def environment_map(service):
    """name -> value of environment: in either syntax, or None when unreadable."""
    environment = service.get("environment")
    if isinstance(environment, dict):
        return {str(k): "" if v is None else str(v) for k, v in environment.items()}
    if isinstance(environment, list):
        pairs = [str(item).partition("=") for item in environment]
        return {key: value for key, _, value in pairs}
    return None


def literal_limit(value):
    try:
        return "$" not in str(value) and float(str(value).rstrip("MmGg")) > 0
    except ValueError:
        return False


def log_limited(service):
    """True when logging: names a rotating driver and literal size and count limits."""
    logging = service.get("logging")
    if not isinstance(logging, dict) or logging.get("driver") not in ("json-file", "local"):
        return False
    options = logging.get("options")
    if not isinstance(options, dict):
        return False
    size, count = options.get("max-size"), options.get("max-file")
    return (
        isinstance(size, str)
        and re.fullmatch(r"[1-9][0-9]*[kmg]", size) is not None
        and isinstance(count, (str, int))
        and not isinstance(count, bool)
        and re.fullmatch(r"[1-9][0-9]*", str(count)) is not None
    )


def lint_overlay(path, document, findings):
    """feedback.compose.yaml: the feedback worker, as ADR 067 item 4 lists it."""

    def add(code, where, detail):
        findings.append(Finding(code, path, where, detail))

    extra = sorted(set(document) - {"services"})
    if extra:
        add("FEEDBACK_TOP_LEVEL", "file", f"has {', '.join(extra)}; the overlay has services: and nothing else.")
    services = document.get("services")
    services = services if isinstance(services, dict) else {}
    extra = sorted(set(services) - {"feedback"})
    if extra or "feedback" not in services:
        add("FEEDBACK_SERVICES", "services", f"has {extra or 'no feedback'}; the overlay defines feedback alone.")
    worker = services.get("feedback")
    if not isinstance(worker, dict):
        return
    where = "services.feedback"

    extra = sorted(set(worker) - set(WORKER_KEYS))
    if extra:
        add("FEEDBACK_KEY", where, f"sets {', '.join(extra)}, which the closed rule does not list.")

    expected = None
    try:
        base = yaml.safe_load(Path(path).with_name("compose.yaml").read_text(encoding="utf-8"))
        expected = base["services"]["instance"]["image"]
    except (OSError, yaml.YAMLError, KeyError, TypeError):
        pass
    image = worker.get("image")
    if image_tag(image) is None or image != expected:
        add(
            "FEEDBACK_IMAGE",
            where,
            f"image {image!r} is not the literal {expected!r} of the instance "
            "in the compose.yaml beside it.",
        )

    if worker.get("command") != WORKER_COMMAND:
        add("FEEDBACK_COMMAND", where, f"command is not {WORKER_COMMAND}.")
    if str(worker.get("user")) != WORKER_USER:
        add("FEEDBACK_USER", where, f"user is not {WORKER_USER}.")
    if worker.get("restart") != "unless-stopped":
        add("FEEDBACK_RESTART", where, "restart is not unless-stopped.")
    # The worker stops itself four seconds before its grace ends, from
    # FEEDBACK_STOP_GRACE_SECONDS, so the two must name the same 30 seconds.
    if worker.get("stop_grace_period") != "30s":
        add("FEEDBACK_STOP_GRACE", where, "stop_grace_period is not 30s.")
    if not (literal_limit(worker.get("mem_limit")) and literal_limit(worker.get("cpus"))):
        add("FEEDBACK_LIMITS", where, "mem_limit and cpus are not both literal and above zero.")
    if not log_limited(worker):
        add("FEEDBACK_LOG_LIMITS", where, "has no logging: with a rotating driver and literal max-size and max-file.")
    if worker.get("healthcheck") != {"disable": True}:
        add(
            "FEEDBACK_HEALTHCHECK",
            where,
            "healthcheck is not disable: true. The image's check pings the game.",
        )

    environment = environment_map(worker)
    if environment is None:
        add("FEEDBACK_ENVIRONMENT", where, "environment: is not a mapping or a list.")
    else:
        problems = [
            f"sets {name}, which the worker does not take"
            for name in sorted(set(environment) - set(WORKER_LITERALS) - {WORKER_SECRET})
        ]
        problems += [
            f"{name} is not {value}"
            for name, value in WORKER_LITERALS.items()
            if environment.get(name) != value
        ]
        if not WORKER_SECRET_ENTRY_RE.match(environment.get(WORKER_SECRET, "")):
            problems.append(f"{WORKER_SECRET} is not a required ${{{WORKER_SECRET}:?...}}")
        if problems:
            add("FEEDBACK_ENVIRONMENT", where, "; ".join(problems) + ".")

    volumes = worker.get("volumes")
    entries = volumes if isinstance(volumes, list) else []
    problems = [f"mounts {entry!r}" for entry in entries if entry not in WORKER_VOLUMES]
    problems += [
        f"does not mount {wanted['target']} as the closed rule has it, once"
        for wanted in WORKER_VOLUMES
        if entries.count(wanted) != 1
    ]
    if problems:
        add("FEEDBACK_VOLUMES", where, "; ".join(problems) + ".")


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
            "the launch topology is mysql, instance, backup and migrate.",
        )
    for name in sorted(SERVICES - set(services)):
        add("PRODUCTION_SERVICE_MISSING", "services", f"no {name} service.")

    for key in sorted(set(document) - {"services", "volumes"}):
        add("PRODUCTION_TOP_LEVEL", "file", f"has {key}, and the file has services: and volumes: only.")
    for volume, settings in declared.items():
        if isinstance(settings, dict) and (
            settings.get("driver_opts") or settings.get("driver") not in (None, "local")
        ):
            add(
                "PRODUCTION_VOLUME_DRIVER",
                f"volumes.{volume}",
                "sets a driver other than local or driver_opts, which could mount a host path.",
            )

    not_external = set()
    for name, service in services.items():
        where = f"services.{name}"
        if name in SERVICES and not log_limited(service):
            add(
                "PRODUCTION_LOG_LIMITS",
                where,
                "has no logging: with the json-file or local driver and a literal max-size and max-file.",
            )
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

    recorded = (
        read_definition_image(definitions, definition_file.parent.name)
        if definition_file is not None
        else None
    )
    lint_ops(services, recorded, add)
    for name, service in services.items():
        lint_credentials(name, service, definition_file, add)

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
    if Path(path).name == OVERLAY_NAME:
        lint_overlay(path, document, findings)
    else:
        lint(path, root, document, findings)
    for finding in findings:
        print(f"::error file={finding.path}::{finding}")
    print(f"{len(findings)} production lint finding(s) in {path}")
    return 1 if findings else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
