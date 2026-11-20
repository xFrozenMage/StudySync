"""Selbstupdate mit lokalen Test-Repositories. Keine App wird installiert."""

import subprocess

import pytest

from app import update_app


@pytest.fixture
def repo(tmp_path, monkeypatch):
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", "/dev/null")
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    root = tmp_path / "projekt"
    root.mkdir()
    git = update_app.git
    git(root, "init", "-b", "main")
    git(root, "config", "user.name", "StudySync Test")
    git(root, "config", "user.email", "test@example.invalid")
    (root / "datei.txt").write_text("alt")
    git(root, "add", "datei.txt")
    git(root, "commit", "-m", "Ausgangsstand")
    return root


def test_update_bewahrt_uncommittete_dateien(repo, tmp_path):
    lokal = repo / "datei.txt"
    lokal.write_text("lokale Korrektur")
    vorher = update_app.git(repo, "rev-parse", "HEAD")

    with pytest.raises(ValueError, match="Lokale Änderungen"):
        update_app.install(repo, tmp_path / "status", tmp_path / "StudySync.app", tmp_path / "shutdown")

    assert lokal.read_text() == "lokale Korrektur"
    assert update_app.git(repo, "rev-parse", "HEAD") == vorher


def test_fehlgeschlagener_abruf_laesst_head_und_ignored_dateien_stehen(repo, tmp_path):
    vorher = update_app.git(repo, "rev-parse", "HEAD")
    lokal = repo / "config.json"
    (repo / ".git/info/exclude").write_text("config.json\n")
    lokal.write_text("persönliche Einstellungen")
    update_app.git(repo, "remote", "add", "origin", str(tmp_path / "kein-remote"))

    with pytest.raises(subprocess.CalledProcessError):
        update_app.install(repo, tmp_path / "status", tmp_path / "StudySync.app", tmp_path / "shutdown")

    assert lokal.read_text() == "persönliche Einstellungen"
    assert update_app.git(repo, "rev-parse", "HEAD") == vorher


def test_fehlgeschlagener_build_aendert_projekt_und_bundle_nicht(repo, tmp_path):
    git = update_app.git
    vorher = git(repo, "rev-parse", "HEAD")
    git(repo, "checkout", "-b", "naechste-version")
    (repo / "app").mkdir()
    (repo / "app/build_app.sh").write_text("exit 45\n")
    git(repo, "add", "app/build_app.sh")
    git(repo, "commit", "-m", "Nächste Version")
    neu = git(repo, "rev-parse", "HEAD")
    git(repo, "checkout", "main")
    remote = tmp_path / "remote"
    subprocess.run(["git", "clone", "--bare", str(repo), str(remote)], check=True)
    git(remote, "update-ref", "refs/heads/main", neu)
    git(repo, "remote", "add", "origin", str(remote))
    ziel = tmp_path / "StudySync.app"
    ziel.mkdir()
    (ziel / "version").write_text("alt")

    with pytest.raises(subprocess.CalledProcessError) as exc:
        update_app.install(repo, tmp_path / "status", ziel, tmp_path / "shutdown")

    assert exc.value.returncode == 45
    assert git(repo, "rev-parse", "HEAD") == vorher
    assert len(git(repo, "worktree", "list").splitlines()) == 1
    assert (ziel / "version").read_text() == "alt"


def test_fehlgeschlagener_neustart_stellt_bundle_und_head_wieder_her(repo, tmp_path, monkeypatch):
    git = update_app.git
    vorher = git(repo, "rev-parse", "HEAD")
    git(repo, "checkout", "-b", "naechste-version")
    (repo / "app").mkdir()
    (repo / "app/build_app.sh").write_text(
        'cd "$(dirname "$0")"\n'
        'mkdir -p build/StudySync.app\n'
        'echo neu > build/StudySync.app/version\n'
    )
    (repo / "app/install_bundle.sh").write_text(
        'set -e\n'
        'mv "$STUDYSYNC_INSTALL_TARGET" "$STUDYSYNC_INSTALL_PREVIOUS"\n'
        'cp -R "$1" "$STUDYSYNC_INSTALL_TARGET"\n'
    )
    git(repo, "add", "app")
    git(repo, "commit", "-m", "Nächste Version")
    neu = git(repo, "rev-parse", "HEAD")
    git(repo, "checkout", "main")
    remote = tmp_path / "remote"
    subprocess.run(["git", "clone", "--bare", str(repo), str(remote)], check=True)
    git(remote, "update-ref", "refs/heads/main", neu)
    git(repo, "remote", "add", "origin", str(remote))
    ziel = tmp_path / "StudySync.app"
    ziel.mkdir()
    (ziel / "version").write_text("alt")
    python = repo / "venv/bin/python"
    python.parent.mkdir(parents=True)
    python.write_text("#!/bin/sh\nexit 0\n")
    python.chmod(0o700)

    run = subprocess.run
    starts = []

    def simuliere_open(args, **kwargs):
        if args[0] == "open":
            starts.append((ziel / "version").read_text().strip())
            if args[1] == "-n":
                raise subprocess.CalledProcessError(1, args)
            return subprocess.CompletedProcess(args, 0)
        return run(args, **kwargs)

    monkeypatch.setattr(subprocess, "run", simuliere_open)
    with pytest.raises(subprocess.CalledProcessError):
        update_app.install(repo, tmp_path / "status", ziel, tmp_path / "shutdown")

    assert starts == ["neu", "alt"]
    assert git(repo, "rev-parse", "HEAD") == vorher
    assert (ziel / "version").read_text() == "alt"
