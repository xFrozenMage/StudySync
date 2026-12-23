"""Schutzschild: Tests dürfen die echten Zustandsdateien niemals anfassen.

`config.json` liegt in .gitignore. Ein Test, der sie überschreibt, fällt
beim nächsten `git status` nicht auf – die Fächer des Nutzers sind weg und
man merkt es erst, wenn die App mit "The data couldn't be read because it
is missing" startet. Genau das ist am 29.09.2026 passiert.

Deshalb wird jede echte Schreiboperation abgefangen. Tests, die
config.json wirklich brauchen, bauen ihre Konfiguration im Speicher und
geben sie an die Funktionen weiter (so wie test_run_helpers.UmbenennenTest
es jetzt macht) – oder sie umgehen diesen Wächter bewusst mit
`touch_real_config`.
"""

import threading

import pytest

from iliascore import config as cfgmod
from iliascore import ermittlung
from iliascore import gueltigkeit
from iliascore import hostlimiter
from iliascore import versions


@pytest.fixture(autouse=True)
def echte_config_nicht_angreifen(monkeypatch, request, tmp_path):
    """Lässt die Tests laufen und stellt danach die echte config.json wieder her.

    Ein Test darf die Datei also ruhig zerstören – beim nächsten Test ist der
    Ausgangszustand wieder da, und `git status` bleibt ruhig. Was verboten
    bleibt, ist ein Schreibvorgang, der *über den Testlauf hinaus* wirkt.
    """
    if "touch_real_config" in request.keywords:
        yield
        return

    pfad = tmp_path / "config.json"
    monkeypatch.setenv("STUDYSYNC_CONFIG", str(pfad))
    monkeypatch.setattr(cfgmod, "CONFIG_FILE", pfad)
    yield


@pytest.fixture(autouse=True)
def echter_hash_cache_nicht_verschmutzen(monkeypatch, tmp_path_factory, request):
    """Gleiche Wache für `.datei_hashes.json` – nur rigoroser.

    Der Cache ist der Besitzstand: Er sagt, welche Dateien StudySync geschrieben
    hat, und er entscheidet damit, was beim Entfernen eines Faches gelöscht wird.
    Ein Test, der hineinschreibt, hinterlässt Pfade zu Temp-Verzeichnissen, die
    es beim nächsten Lauf nicht mehr gibt. 172 solcher Einträge hatten sich
    angesammelt, weil hier niemand hinsah; der Cache wächst dann unbegrenzt und
    die Aussage "gehört mir" wird unbrauchbar.

    Statt die echte Datei nur zu beschützen, bekommt jeder Test einen eigenen
    Cache: Verhalten wird ehrlicher geprüft statt nur gemockt. Ein Restore ist
    dafür nicht nötig – der echte Pfad wird nie erreicht.
    """
    if "touch_real_state" in request.keywords:
        yield
        return

    cache_dir = tmp_path_factory.mktemp("besitzstand")
    monkeypatch.setattr(versions, "standard_pfad", lambda: cache_dir / "datei_hashes.json")
    # Der Singleton muss neu gebaut werden, sonst zeigt er weiter auf die
    # Pfade des vorherigen Tests.
    monkeypatch.setattr(versions, "_CACHE", None)
    monkeypatch.setattr(versions, "_CACHE_LOCK", threading.Lock())
    yield


@pytest.fixture(autouse=True)
def echter_http_meta_cache_nicht_beschmutzen(monkeypatch, tmp_path, request):
    """Gleiche Wache für `.http_meta.json` (ETag/Last-Modified-Cache).

    Reiner Cache statt Besitzstand – aber dieselbe Gefahr wie die anderen
    Zustandsdateien: ein Test, der die Validatoren echter URLs hineinschreibt,
    hinterlässt Einträge, die im nächsten Lauf echte Anfragen verhindern
    würden („kürzlich geprüft, unverändert"). Jeder Test bekommt deshalb
    eine eigene Datei, und der Singleton wird neu gebaut.
    """
    if "touch_real_state" in request.keywords:
        yield
        return

    monkeypatch.setattr(gueltigkeit, "standard_pfad", lambda: tmp_path / "http_meta.json")
    monkeypatch.setattr(gueltigkeit, "_CACHE", None)
    monkeypatch.setattr(gueltigkeit, "_CACHE_LOCK", threading.Lock())
    yield


@pytest.fixture(autouse=True)
def drosselung_aus(monkeypatch, tmp_path, request):
    """Schaltet die Host-Drosselung ab und legt die Sperrdateien ins tmp.

    Der Mindestabstand ist bewusst prozess-global (App und LaunchAgent sollen
    sich spüren), das würde jeden Test um 0,5–0,7 s je Host und Navigation
    verteuern und zusätzlich durch den Zufalls-Jitter Zeitmessungen
    unvorhersehbar machen. Getestet wird die Drosselung selbst mit
    expliziten Werten in `tests/test_hostlimiter.py`.
    """
    if "touch_real_state" in request.keywords:
        yield
        return

    vorher = hostlimiter.LIMITER.min_abstand
    hostlimiter.LIMITER.setze_min_abstand(0.0)
    hostlimiter.LIMITER._sperrverz = tmp_path / "limiter"
    yield
    hostlimiter.LIMITER.setze_min_abstand(vorher)
    hostlimiter.LIMITER._sperrverz = None


@pytest.fixture(autouse=True)
def echter_endungen_cache_nicht_beschmutzen(monkeypatch, tmp_path, request):
    """Gleiche Wache für `.endungen_cache.json` – aus demselben Grund.

    Der Endungen-Cache behauptet gegenüber der App, was in einem Kurs liegt.
    Ein Testlauf, der dort eine Mock-Klausel einträgt, macht der App etwas
    glauben, was nicht stimmt: der Nutzer sieht im Dialog Dateiendungen, die
    es nie gab, und nach einem echten Sync fällt es nicht mal auf, weil der
    Eintrag eine gültige Prüfzeit trägt. Deshalb bekommt jeder Test seinen
    eigenen Pfad – der echte wird nie erreicht.
    """
    if "touch_real_state" in request.keywords:
        yield
        return

    monkeypatch.setattr(ermittlung, "CACHE_DATEI", tmp_path / "endungen_cache.json")
    yield


def pytest_configure(config):
    config.addinivalue_line(
        "markers",
        "touch_real_config: Test darf config.json wirklich schreiben (nur für Handläufe)",
    )
    config.addinivalue_line(
        "markers",
        "touch_real_state: Test darf .datei_hashes.json und .endungen_cache.json wirklich schreiben (nur für Handläufe)",
    )


@pytest.fixture(autouse=True)
def echter_navigation_cache_nicht_beschmutzen(monkeypatch, tmp_path):
    monkeypatch.setenv("STUDYSYNC_NAVIGATION_CACHE_DIR", str(tmp_path / "navigation"))


@pytest.fixture(autouse=True)
def echter_wartungsstate_nicht_beschmutzen(monkeypatch, tmp_path, request):
    """Gleiche Wache für `.wartung.json`.

    Ein Test, der eine Wartung erkennt, würde sonst ein echtes Wartungsfenster
    für ILIAS hinterlassen – die App übersprünge danach den Auto-Sync. Jeder
    Test bekommt deshalb eine eigene Datei.
    """
    if "touch_real_state" in request.keywords:
        yield
        return
    from iliascore import wartung
    monkeypatch.setattr(wartung, "DATEI", tmp_path / ".wartung.json")
    monkeypatch.setattr(wartung, "_GEMELDET", set())
    yield
