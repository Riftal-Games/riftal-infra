import hashlib
import os
import subprocess
from pathlib import Path

import pytest

from designer import phar, stack


def _pins(monkeypatch: pytest.MonkeyPatch, bodies: dict[str, bytes]) -> dict[str, bytes]:
    served = {f"https://example.test/{name}": body for name, body in bodies.items()}
    monkeypatch.setattr(phar, "PHARYNX", phar.Pin("pharynx.phar", "https://example.test/pharynx", hashlib.sha256(bodies["pharynx"]).hexdigest()))
    monkeypatch.setattr(phar, "COMPOSER", phar.Pin("composer.phar", "https://example.test/composer", hashlib.sha256(bodies["composer"]).hexdigest()))
    return served


def test_the_pins_are_riftal_games_ci_and_the_rig_build_pins() -> None:
    assert phar.PHARYNX.url.endswith("/0.3.8/pharynx.phar")
    assert phar.PHARYNX.sha256 == "de84964df51d595a9d521ee42df010cf6e817b1e5ceef17de6ef884c41b28133"
    assert phar.COMPOSER.url.endswith("/2.10.3/composer.phar")
    assert len(phar.COMPOSER.sha256) == 64


def test_fetch_tools_downloads_each_pin_once_and_checks_its_sha(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    served = {"https://example.test/pharynx": b"p", "https://example.test/composer": b"c"}
    _pins(monkeypatch, {"pharynx": b"p", "composer": b"c"})
    calls: list[str] = []

    def download(url: str) -> bytes:
        calls.append(url)
        return served[url]

    assert phar.fetch_tools(tmp_path, download) == tmp_path
    assert (tmp_path / "pharynx.phar").read_bytes() == b"p" and (tmp_path / "composer.phar").read_bytes() == b"c"
    phar.fetch_tools(tmp_path, download)
    assert calls == ["https://example.test/pharynx", "https://example.test/composer"]


def test_a_cached_tool_that_fails_its_pin_is_fetched_again(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _pins(monkeypatch, {"pharynx": b"p", "composer": b"c"})
    (tmp_path / "pharynx.phar").write_bytes(b"tampered")
    (tmp_path / "composer.phar").write_bytes(b"c")
    phar.fetch_tools(tmp_path, lambda url: b"p")
    assert (tmp_path / "pharynx.phar").read_bytes() == b"p"


def test_a_download_that_fails_its_pin_refuses_and_writes_nothing(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _pins(monkeypatch, {"pharynx": b"p", "composer": b"c"})
    with pytest.raises(phar.PharError, match="not the pinned"):
        phar.fetch_tools(tmp_path, lambda url: b"substituted")
    assert list(tmp_path.iterdir()) == []


def _args(runtime: str = "docker", name: str = "riftal_smoke_designbridge_build") -> list[str]:
    return phar.run_args(runtime, "local-pocketmine-mp", name, Path("/g"), Path("/t"), Path("/o"), ["--memory", "2G", "--cpus", "2"])


@pytest.mark.parametrize("runtime", ["wslc", "docker"])
def test_the_build_container_is_a_removed_smoke_named_run_with_no_published_port(runtime: str) -> None:
    argv = _args(runtime)
    assert argv[:4] == ["run", "--rm", "--name", "riftal_smoke_designbridge_build"]
    assert "-p" not in argv and "--publish" not in argv and "-d" not in argv
    assert argv[argv.index("-v") + 1] == "/g:/src:ro"
    assert "/t:/tools:ro" in argv and "/o:/out" in argv
    assert argv[-4] == "local-pocketmine-mp" and argv[-3:-1] == ["bash", "-c"]


@pytest.mark.parametrize("name", ["designbridge_build", "riftal_smoke_", "riftal_smoke_Build", "riftal_smoke_a b", "riftal_smoke_a;b"])
def test_a_name_that_is_not_a_smoke_name_is_refused(name: str) -> None:
    with pytest.raises(phar.PharError, match="riftal_smoke_"):
        _args(name=name)


def test_docker_runs_as_the_callers_uid_and_wslc_does_not(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(os, "getuid", lambda: 4242, raising=False)
    monkeypatch.setattr(os, "getgid", lambda: 4343, raising=False)
    docker = _args("docker")
    assert docker[docker.index("--user") + 1] == "4242:4343"
    assert "--user" not in _args("wslc")


def test_the_script_builds_a_no_dev_pharynx_phar_from_a_copy_and_checks_its_plugin_yml() -> None:
    script = phar.SCRIPT
    assert "composer.phar install" in script and "--no-dev" in script
    assert 'pharynx.phar -i . -c "-p=$work/out/DesignBridge.phar"' in script
    assert "plugin.yml" in script and "tar -C" in script and "--exclude=./vendor" in script and "--exclude=./composer.lock" in script
    assert "/src/" in script and "> /src" not in script


def test_build_designbridge_runs_the_container_and_answers_the_phar(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    game, plugins = tmp_path / "game", tmp_path / "plugins"
    (game / "designbridge").mkdir(parents=True)
    plugins.mkdir()
    seen: list[list[str]] = []

    def run(argv: list[str], **kwargs: object) -> subprocess.CompletedProcess[str]:
        seen.append(list(argv))
        (plugins / "DesignBridge.phar").write_bytes(b"phar")
        return subprocess.CompletedProcess(argv, 0, stdout="", stderr="")

    monkeypatch.setattr(subprocess, "run", run)
    built = stack.build_designbridge("wslc", game_dir=game, plugins_dir=plugins, tools_dir=tmp_path)
    assert built == plugins / "DesignBridge.phar"
    argv = seen[0]
    assert argv[:5] == ["wslc", "run", "--rm", "--name", "riftal_smoke_designbridge_build"]
    assert argv[argv.index("--memory") + 1] == "2G" and argv[argv.index("--cpus") + 1] == "2"
    assert f"{game.as_posix()}:/src:ro" in argv and f"{plugins.as_posix()}:/out" in argv


def test_build_designbridge_refuses_a_missing_source_before_any_engine_call(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    def run(*_: object, **__: object) -> None:
        raise AssertionError("the engine was called")

    monkeypatch.setattr(subprocess, "run", run)
    with pytest.raises(stack.StackError, match="no DesignBridge source"):
        stack.build_designbridge("docker", game_dir=tmp_path, plugins_dir=tmp_path, tools_dir=tmp_path)


def test_build_designbridge_refuses_a_clean_exit_that_left_no_phar(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    (tmp_path / "designbridge").mkdir()
    monkeypatch.setattr(subprocess, "run", lambda argv, **kw: subprocess.CompletedProcess(argv, 0, stdout="", stderr=""))
    with pytest.raises(stack.StackError, match="does not exist"):
        stack.build_designbridge("docker", game_dir=tmp_path, plugins_dir=tmp_path, tools_dir=tmp_path)


def test_the_stack_compose_mounts_no_designbridge_source_folder() -> None:
    text = stack.COMPOSE_FILE.read_text(encoding="utf-8")
    assert "DESIGNBRIDGE_SRC" not in text
    service = stack.load_service(env={})
    assert not [v for v in service.volumes if "designbridge" in v.lower()], service.volumes
    assert not [v for v in service.volumes if ":/plugins/" in v and "RiftalDevBots" not in v], service.volumes
