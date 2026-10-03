"""Abgabe-Plugin-System.

Eine Abgabe-Plattform (ILIAS, Moodle, Nextcloud-Upload, …) ist **keine
Quelle**: sie lädt nichts herunter, sie nimmt Dateien entgegen. Deshalb ein
eigenes, schlankes Registry – geklont nach `quellen/`, aber ohne Download-
Pflicht und ohne Kursliste.

Jede Datei `iliascore/abgaben/<name>.py` stellt genau ein `ABGABE`-Dict und
eine Klasse `Abgabe` bereit, die von `abgabe.AbgabeAdapter` erbt::

    ABGABE = {
        "abgabe":      "ilias",                 # == Schlüssel in config.json
        "label":       "ILIAS",                 # Anzeigename in der App
        "symbol":      "tray.and.arrow.up.fill",
        "farbe":       "blue",
        "quelle":      "ilias",                 # Anmeldung/Sitzung von hier
        "reihenfolge": 0,
    }

    class Abgabe(abgabe.AbgabeAdapter):
        abgabe_id = "ilias"
        def einheiten(self, ...): ...
        def hochladen(self, ...): ...

Der `quelle`-Schlüssel ist der ganze Trick: Anmeldung, Sitzung und
Playwright-Anbindung bleiben bei der Download-Quelle, eine Abgabe-Plattform
mußt davon nichts wissen. Eine Plattform ganz ohne Login (etwa ein
Nextcloud-Upload per Web-Formular) trägt trotzdem denselben Schlüssel – der
Wert ist nur die Herkunft der Sitzung, nicht die Identität der Plattform.

Vertrag (`_validiere`): Pflicht sind die sechs Schlüssel oben, eine erlaubte
Farbe, ganzzahliges `reihenfolge` und eine ``Abgabe``-Klasse, die von
``abgabe.AbgabeAdapter`` erbt und `abgabe_id` setzt. Fehlt `einheiten` oder
`hochladen`, ist das ein Ladefehler – eine deklarierte, aber unbedienbare
Fähigkeit ist genau der Zustand, den §12.2 der Architektur beseitigen soll.
"""
from __future__ import annotations

import importlib
import pkgutil
from pathlib import Path
from types import ModuleType

# `iliascore.abgabe` liegt eine Ebene höher als dieses Paket – der absolute
# Import über den Paketnamen ist hier der einzige, der nicht mit dem
# gleichnamigen Unterpaket `abgaben` kollidiert.
from .. import abgabe

_ERFORDERLICH = ("abgabe", "label", "symbol", "farbe", "quelle", "reihenfolge")
_FARBEN = ("blue", "indigo", "teal", "orange", "purple", "green", "red")

_MODULE: dict[str, ModuleType] = {}
_FEHLER: dict[str, str] = {}
_GELADEN = False


def _validiere(name: str, mod: ModuleType) -> None:
    """Wirft ValueError mit sprechendem Text, wenn der Vertrag verletzt ist."""
    a = getattr(mod, "ABGABE", None)
    if not isinstance(a, dict):
        raise ValueError("ABGABE-Dict fehlt")
    fehlend = [k for k in _ERFORDERLICH if k not in a]
    if fehlend:
        raise ValueError("ABGABE unvollständig, fehlt: " + ", ".join(fehlend))
    if a["farbe"] not in _FARBEN:
        raise ValueError(f'unbekannte farbe={a["farbe"]!r} (erlaubt: {", ".join(_FARBEN)})')
    if not isinstance(a["reihenfolge"], int):
        raise ValueError('"reihenfolge" muss eine ganze Zahl sein')
    for methode in ("einheiten", "hochladen"):
        if not callable(getattr(mod, methode, None)):
            raise ValueError(f"{methode}() fehlt")
    klasse = getattr(mod, "Abgabe", None)
    if not isinstance(klasse, type) or not issubclass(klasse, abgabe.AbgabeAdapter):
        raise ValueError("Abgabe-Klasse fehlt oder erbt nicht von abgabe.AbgabeAdapter")


def _lade_alle() -> None:
    global _GELADEN
    if _GELADEN:
        return
    _GELADEN = True
    for info in pkgutil.iter_modules([str(Path(__file__).resolve().parent)]):
        name = info.name
        if name.startswith("_"):
            continue
        try:
            mod = importlib.import_module(f"{__name__}.{name}")
            _validiere(name, mod)
            _MODULE[mod.ABGABE["abgabe"]] = mod
        except Exception as e:  # noqa: BLE001
            # Wie bei den Quellen: ein defektes Plugin darf den Rest nicht
            # killen, muss aber laut werden.
            _FEHLER[name] = str(e)


def plugin(abgabe_id: str) -> ModuleType:
    """Plugin-Modul für einen Abgabe-Ort; KeyError bei unbekanntem."""
    _lade_alle()
    mod = _MODULE.get(abgabe_id)
    if mod is None:
        bekannte = ", ".join(sorted(_MODULE)) or "(keine)"
        raise KeyError(f'Unbekannter Abgabe-Ort {abgabe_id!r}. Bekannt: {bekannte}')
    return mod


def plugins() -> dict[str, ModuleType]:
    """Alle gültigen Abgabe-Plugins als {abgabe: modul}, sortiert nach ABGABE."""
    _lade_alle()
    return dict(sorted(
        _MODULE.items(),
        key=lambda kv: (kv[1].ABGABE["reihenfolge"], kv[1].ABGABE["label"]),
    ))


def metadaten() -> list[dict]:
    """Die Registry als JSON-serialisierbare Liste – das, was die App liest."""
    return [dict(mod.ABGABE, fehler=_FEHLER.get(a)) for a, mod in plugins().items()]


def fehler() -> dict[str, str]:
    """Plugins, die beim Laden kaputt waren: {modulname: meldung}."""
    _lade_alle()
    return dict(_FEHLER)


def kann_abgeben(fach: dict) -> ModuleType | None:
    """Das Abgabe-Plugin, über das dieses Fach abgegeben wird – oder None.

    Der Ort steht in ``fach["abgaben"]`` und ist damit unabhängig von den
    Download-Quellen. Das macht einen ILIAS-Upload für ein Daphne- oder
    Website-Fach möglich und erlaubt neue Upload-Plugins ohne Änderung an
    einer Quelle.
    """
    from .. import config

    bindung = config.abgabe_bindung(fach)
    if not bindung:
        return None
    direkt = _MODULE.get(str(bindung.get("abgabe") or ""))
    if direkt is not None:
        return direkt
    # Vor v2 war `abgabe` ein Bool an einer Quellen-Bindung. Diese Fassung
    # bleibt während der Migration vollständig benutzbar.
    quelle = bindung.get("quelle")
    return next((m for m in plugins().values()
                 if m.ABGABE.get("quelle") == quelle), None)


__all__ = [
    "fehler", "kann_abgeben", "metadaten", "plugin", "plugins",
]
