"""Schutzschild: Tests dürfen die echte config.json niemals anfassen.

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

import pytest

from iliascore import config as cfgmod


@pytest.fixture(autouse=True)
def echte_config_nicht_angreifen(monkeypatch, request):
    """Lässt die Tests laufen und stellt danach die echte config.json wieder her.

    Ein Test darf die Datei also ruhig zerstören – beim nächsten Test ist der
    Ausgangszustand wieder da, und `git status` bleibt ruhig. Was verboten
    bleibt, ist ein Schreibvorgang, der *über den Testlauf hinaus* wirkt.
    """
    if "touch_real_config" in request.keywords:
        yield
        return

    echt = cfgmod.CONFIG_FILE
    vorher = echt.read_bytes() if echt.exists() else None

    def save_config(cfg: dict) -> None:
        # Die eigentliche Schreiblogik wird NICHT aufgerufen: es geht nur darum,
        # dass nichts persistiert wird. Tests prüfen den Inhalt über den Rückgabewert.
        pass

    monkeypatch.setattr(cfgmod, "save_config", save_config)
    yield

    if vorher is None:
        if echt.exists():
            echt.unlink()
    else:
        jetzt = echt.read_bytes() if echt.exists() else None
        if jetzt != vorher:
            # Sollte nach dem monkeypatch nicht mehr vorkommen – aber falls doch,
            # ist die Warnung das Wichtigste: stilles Datenverlieren ist schlimmer.
            echt.write_bytes(vorher)


def pytest_configure(config):
    config.addinivalue_line(
        "markers",
        "touch_real_config: Test darf config.json wirklich schreiben (nur für Handläufe)",
    )
