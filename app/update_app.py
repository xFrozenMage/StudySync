"""Baut ein Fast-forward-Update separat und prüft den Start des installierten Bundles."""
import datetime
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True, timeout=90).strip()


def clean_main(repo):
    return (git(repo, "symbolic-ref", "--short", "HEAD") == "main"
            and not git(repo, "status", "--porcelain", "--untracked-files=no"))


def install(repo, status, target, shutdown):
    if not clean_main(repo):
        raise ValueError("Lokale Änderungen oder anderer Zweig. Update angehalten.")
    old = git(repo, "rev-parse", "HEAD")
    git(repo, "fetch", "--quiet", "origin")
    new = git(repo, "rev-parse", "origin/main")
    if new == old:
        return "Die installierte Version ist aktuell."
    git(repo, "merge-base", "--is-ancestor", old, new)
    if target.name != "StudySync.app" or not target.is_dir():
        raise ValueError("Die gestartete StudySync.app konnte nicht bestimmt werden.")
    if not os.access(target.parent, os.W_OK):
        raise ValueError(f"Fehlendes Schreibrecht für {target.parent}.")
    requirements_changed = bool(git(repo, "diff", "--name-only", old, new, "--", "requirements.txt"))
    env = dict(os.environ, STUDYSYNC_BUILD_ONLY="1", STUDYSYNC_PROJECT_DIR=str(repo),
               STUDYSYNC_INSTALL_TARGET=str(target), STUDYSYNC_INSTALL_RESTART="0",
               STUDYSYNC_KEEP_PREVIOUS="1")
    advanced = installed = False
    token = str(uuid.uuid4()).upper()
    old_bundle = target.with_name(f".{target.name}.{token}.old")
    env["STUDYSYNC_INSTALL_PREVIOUS"] = str(old_bundle)
    venv = repo / "venv"
    neue_umgebung = repo / f".studysync-update-{token}.venv"
    alte_umgebung = repo / f".studysync-update-{token}.old"
    umgebung_gewechselt = False
    receipt = status.parent / token
    with tempfile.TemporaryDirectory(prefix="studysync-update-") as stage:
        checkout = Path(stage) / "source"
        git(repo, "worktree", "add", "--detach", str(checkout), new)
        try:
            subprocess.run(["bash", checkout / "app/build_app.sh"], env=env, check=True)
            if requirements_changed:
                subprocess.run(["bash", checkout / "app/install_engine.sh", checkout, neue_umgebung], check=True)
            if shutdown.exists():
                raise RuntimeError("Update wegen des Herunterfahrens verschoben.")
            if not clean_main(repo) or git(repo, "rev-parse", "HEAD") != old:
                raise ValueError("Projekt während des Builds geändert.")
            git(repo, "merge", "--ff-only", "--no-overwrite-ignore", new)
            advanced = True
            if requirements_changed:
                venv.rename(alte_umgebung)
                try:
                    neue_umgebung.rename(venv)
                except OSError:
                    alte_umgebung.rename(venv)
                    raise
                umgebung_gewechselt = True
            python = venv / "bin/python"
            subprocess.run([python, "-m", "pip", "check"], check=True)
            subprocess.run([python, repo / "run.py", "--help"], check=True)
            subprocess.run(["bash", checkout / "app/install_bundle.sh",
                            checkout / "app/build/StudySync.app"], env=env, check=True)
            installed = True
            if shutdown.exists():
                return "Update installiert. Der Start wird wegen des Herunterfahrens verschoben."
            subprocess.run(["open", "-n", target, "--args", "--update-start", token], check=True)
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                if receipt.exists() and Path(receipt.read_text()).resolve() == target.resolve():
                    shutil.rmtree(old_bundle, ignore_errors=True)
                    if umgebung_gewechselt:
                        shutil.rmtree(alte_umgebung, ignore_errors=True)
                    return "Neue App gestartet und Python-Umgebung geprüft."
                time.sleep(0.25)
            raise RuntimeError("Die neue App hat ihren Start nicht bestätigt.")
        except Exception as error:
            if advanced:
                if not clean_main(repo) or git(repo, "rev-parse", "HEAD") != new:
                    raise RuntimeError(f"{error} – Projekt inzwischen geändert. Sicherung: {old_bundle}") from error
                git(repo, "reset", "--keep", old)
                if umgebung_gewechselt:
                    venv.rename(neue_umgebung)
                    alte_umgebung.rename(venv)
                if installed:
                    if not old_bundle.is_dir():
                        raise RuntimeError(f"{error} – Vorgängerpaket fehlt.") from error
                    subprocess.run(["bash", checkout / "app/install_bundle.sh", old_bundle],
                                   env=dict(env, STUDYSYNC_KEEP_PREVIOUS="0",
                                            STUDYSYNC_INSTALL_PREVIOUS=str(old_bundle.with_suffix(".failed"))),
                                   check=True)
                    shutil.rmtree(old_bundle, ignore_errors=True)
                if installed and not shutdown.exists():
                    subprocess.run(["open", target], check=True)
            raise
        finally:
            receipt.unlink(missing_ok=True)
            shutil.rmtree(neue_umgebung, ignore_errors=True)
            subprocess.run(["git", "-C", repo, "worktree", "remove", "--force", checkout],
                           check=False, timeout=30)


def main():
    os.umask(0o077)
    status = Path(os.environ["STATUS"])
    status.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (status.parent / "update.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        try:
            message = install(Path(os.environ["REPO"]), status, Path(os.environ["TARGET"]),
                              Path(os.environ["SHUTDOWN"]))
            result = "ok"
        except Exception as error:
            result, message = "fehler", str(error)
        with tempfile.NamedTemporaryFile("w", dir=status.parent, delete=False) as output:
            json.dump(dict(status=result, zeit=datetime.datetime.now().isoformat(), meldung=message), output)
        os.replace(output.name, status)
        subprocess.run(["osascript", "-l", "JavaScript", "-e",
                        'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObject("de.studysync.updateFertig", null)'])


if __name__ == "__main__":
    main()
