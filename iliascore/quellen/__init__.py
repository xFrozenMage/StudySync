"""Quellen-Plugin-System.

Jede Quelle (ILIAS, DaphneTF, Nextcloud, Website, ...) ist genau eine Datei in
diesem Paket. Eine neue Quelle braucht keine Änderung an run.py, an der
config.py oder in der Swift-App - nur diese eine Datei. Anleitung mit
vollständigem Beispiel: README.md, Kapitel „Für Entwickler: Eine neue Quelle
hinzufügen“.

## Plugin-Vertrag

Pflicht in jeder Datei ``quellen/<quelle>.py``::

    QUELLE = {
        "quelle":      "moodle",          # eindeutige Kennung == Modulname
        "label":       "Moodle",          # Anzeigename in der App
        "symbol":      "graduationcap.fill",  # SF-Symbol (Swift)
        "farbe":       "orange",          # SF-Farbe (Swift)
        "reihenfolge": 5,                 # Sortierung in der App
        "auth":        "form_login",      # keine | form_login | browser_login
        "oeffentlicher_zugriff": True,     # geht es ohne Anmeldung (auch nur teilweise)?
        "felder":      [...],             # siehe unten
        "faehigkeiten": ["download"],      # download | abgabe | kursliste
    }

    def is_supported(text: str) -> bool: ...

Zwei Wege, seine Fächer zu syncen – einfache Quellen reichen die erste:

1. ``sync_fach(fach, target_root, on_file=None, pw=None)`` – ein Fach,
   keine eigene Sitzung (Nextcloud, Website).
2. ``sync_alle(faecher, cfg, opts) -> bool`` – alle Fächer der Quelle in
   einem Aufruf, damit die Quelle ihre Sitzung nur einmal aufbaut und die
   Quelle bei Fehlern selbst entscheidet, ob der Rest weiterläuft
   (ILIAS, DaphneTF). ``True`` heißt: kein Fehler.

``opts`` enthält: ``creds`` (benutzer, passwort), ``pw`` (Playwright oder
None), ``on_file`` (Callback oder None), ``no_browser`` (bool).

``"oeffentlicher_zugriff"`` beantwortet eine Frage, die nur die Quelle kennen
kann: Kommt der Nutzer ohne Anmeldung überhaupt noch zu Dateien? ILIAS
sagt hier ``False`` – ohne Login scheitert die ganze Quelle, die App muss
das klar sagen. DaphneTF sagt ``True`` – öffentliche Dateien gehen, nur
geschützte fehlen. Die App nutzt das für den Wortlaut ihrer Hinweise.

Optional, nur wo es die Fähigkeiten verlangen::

    def list_eintraege(creds=None) -> list[dict]: ...   # für "kursliste"
    def pruefe_login(creds) -> tuple[bool, str]: ...   # für auth != "keine"

Optional, für die Datei-Regeln::

    def ermittle_endungen(fach, opts) -> list[str]: ...

## Der Hook ``ermittle_endungen``

Die Datei-Regeln sollen je Bindung nur die Endungen zeigen, die dort
tatsächlich vorkommen. Das weiß nur die Quelle selbst – und zwar nur für
**eine** Bindung, nicht für die Quelle als Ganzes: derselbe Plugin bedient
beliebig viele ILIAS-Kurse, und die haben völlig verschiedene Dateien.

``fach`` ist die Plugin-Sicht aus ``config.fuer_quelle`` (enthält ``id`` bzw.
``link`` und ``dateiregeln``), ``opts`` wie bei ``sync_alle`` (``creds``,
``pw``). Die Regeln sind Absicht: Ein Plugin meldet, was **es** anbietet –
eine Dateiendung, die der eigene Sync ohnehin nie herunterlädt, gehört nicht
in die Liste. Ein Fehler wird mit ``raise`` gemeldet; der Aufrufer behält
dann den letzten gültigen Stand.

Der Aufwand muss gering bleiben: vorhandene Sitzung weiterverwenden, nur
Metadaten lesen, **nichts herunterladen**. Aufrufer ist
``iliascore.ermittlung``, das das Ergebnis pro Bindung cacht.

## Feld-Typen für ``QUELLE["felder"]``

    {"typ": "name"}       Pflicht: Anzeigename des Faches
    {"typ": "link"}       Pflicht: URL (wird per is_supported geprüft)
    {"typ": "kursliste"}  Auswahl aus list_eintraege(); liefert die Fach-ID
    {"typ": "passwort"}   Optionales Feld; nur bei auth != "keine" sinnvoll

Ein ``id``-Feld gibt es bewusst nicht: ILIAS nimmt die Kurs-ID aus
``kursliste`` (oder ``--id`` auf der CLI), alle anderen Quellen eine aus
Link+Name abgeleitete stabile ID.
"""
from __future__ import annotations

import importlib
import pkgutil
from pathlib import Path
from types import ModuleType

# Vertrag: welche Schlüssel muss QUELLE haben, welche Werte sind erlaubt.
_ERFORDERLICH = ("quelle", "label", "symbol", "farbe", "reihenfolge", "auth",
                "oeffentlicher_zugriff", "felder", "faehigkeiten")
_AUTH_ARTEN = ("keine", "form_login", "browser_login")
_FELD_TYPEN = ("name", "link", "kursliste", "passwort")
_FAEHIGKEITEN = ("download", "abgabe", "kursliste")

# Gecachte Plugins (Discovery läuft genau einmal pro Prozess). Schlüssel ist
# die Kennung aus QUELLE["quelle"] – nicht der Modulname: die Datei darf
# anders heißen (z. B. nextcloud.py für die Kennung "web"), damit config.json
# und die App ihre alten Kennungen behalten.
_MODULE: dict[str, ModuleType] = {}
_FEHLER: dict[str, str] = {}
_GELADEN = False


def _validiere(quelle: str, mod: ModuleType) -> None:
    """Wirft ValueError mit sprechendem Text, wenn der Vertrag verletzt ist."""
    q = getattr(mod, "QUELLE", None)
    if not isinstance(q, dict):
        raise ValueError("QUELLE-Dict fehlt")
    fehlend = [k for k in _ERFORDERLICH if k not in q]
    if fehlend:
        raise ValueError("QUELLE unvollständig, fehlt: " + ", ".join(fehlend))
    if q["auth"] not in _AUTH_ARTEN:
        raise ValueError(f'unbekannte auth={q["auth"]!r} (erlaubt: {", ".join(_AUTH_ARTEN)})')
    if not isinstance(q["oeffentlicher_zugriff"], bool):
        raise ValueError('"oeffentlicher_zugriff" muss True oder False sein')
    if q["auth"] == "keine" and not q["oeffentlicher_zugriff"]:
        # Quellen ohne Anmeldung sind per Definition öffentlich erreichbar.
        raise ValueError('auth="keine" verlangt "oeffentlicher_zugriff": True')
    if not isinstance(q["felder"], list):
        raise ValueError('"felder" muss eine Liste sein')
    for f in q["felder"]:
        if not isinstance(f, dict) or f.get("typ") not in _FELD_TYPEN:
            raise ValueError(
                f'Ungültiges Feld {f!r} (typ muss einer von {", ".join(_FELD_TYPEN)} sein)')
    if not isinstance(q["faehigkeiten"], list) or not q["faehigkeiten"]:
        raise ValueError('"faehigkeiten" muss eine nicht-leere Liste sein')
    for f in q["faehigkeiten"]:
        if f not in _FAEHIGKEITEN:
            raise ValueError(f'Unbekannte Fähigkeit {f!r} (erlaubt: {", ".join(_FAEHIGKEITEN)})')
    if "kursliste" in q["faehigkeiten"] and not hasattr(mod, "list_eintraege"):
        raise ValueError('Fähigkeit "kursliste" ohne list_eintraege()')
    if not callable(getattr(mod, "is_supported", None)):
        raise ValueError("is_supported() fehlt")
    if not any(callable(getattr(mod, fn, None)) for fn in ("sync_fach", "sync_alle")):
        raise ValueError("sync_fach() oder sync_alle() fehlt")
    hook = getattr(mod, "ermittle_endungen", None)
    if hook is not None and not callable(hook):
        raise ValueError("ermittle_endungen ist vorhanden, aber nicht aufrufbar")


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
            _MODULE[mod.QUELLE["quelle"]] = mod
        except Exception as e:  # noqa: BLE001
            # Defektes Plugin darf den Rest nicht killen – aber es muss laut
            # werden, sonst merkt es niemand bis zum ersten Sync.
            _FEHLER[name] = str(e)


def _lade(quelle: str) -> ModuleType | None:
    _lade_alle()
    return _MODULE.get(quelle)


def plugins() -> dict[str, ModuleType]:
    """Alle gültigen Plugins als {quelle: modul}, sortiert nach QUELLE."""
    _lade_alle()
    return dict(sorted(
        _MODULE.items(),
        key=lambda kv: (kv[1].QUELLE["reihenfolge"], kv[1].QUELLE["label"]),
    ))


def plugin(quelle: str) -> ModuleType:
    """Plugin-Modul für eine Quelle; wirft KeyError bei unbekannter Quelle."""
    mod = _lade(quelle)
    if mod is None:
        bekannte = ", ".join(sorted(_MODULE)) or "(keine)"
        raise KeyError(f'Unbekannte Quelle {quelle!r}. Bekannt: {bekannte}')
    return mod


def metadaten() -> list[dict]:
    """Die Registry als JSON-serialisierbare Liste, sortiert für die App."""
    _lade_alle()
    out = [dict(mod.QUELLE, fehler=None) for mod in plugins().values()]
    for eintrag, mod in zip(out, plugins().values()):
        # Was die App über die Discovery wissen muss (Knopf „Neu ermitteln“) –
        # als boolesches Flag statt als Zahl. Die Endungen selbst stehen hier
        # *nicht*: sie hängen an der Bindung, nicht an der Quelle.
        eintrag["endungen_ermitteln"] = callable(
            getattr(mod, "ermittle_endungen", None))
    # Auch kaputte Plugins sichtbar machen: sie stehen nur in _FEHLER, nicht
    # in plugins() – ohne diese Zeilen könnte metadaten()["fehler"] nie von
    # einem echten Wert gefüllt werden (Bug 66).
    for name, f_msg in _FEHLER.items():
        out.append({
            "quelle": name,
            "label": name,
            "fehler": f_msg,
            "faehigkeiten": [],
            "endungen_ermitteln": False,
        })
    return out


def fehler() -> dict[str, str]:
    """Plugins, die beim Laden kaputt waren: {modulname: fehlermeldung}."""
    _lade_alle()
    return dict(_FEHLER)


def quellen_mit_faehigkeit(faehigkeit: str) -> list[ModuleType]:
    return [m for m in plugins().values() if faehigkeit in m.QUELLE["faehigkeiten"]]


def kann_endungen_ermitteln(quelle: str) -> bool:
    """Kann dieses Plugin für eine konkrete Bindung Endungen ermitteln?

    Nur Information für die Oberfläche: sie darf eine Discovery anbieten,
    ohne vorher einen Aufruf zu riskieren, den das Plugin gar nicht kann.
    """
    mod = _lade(quelle)
    return mod is not None and callable(getattr(mod, "ermittle_endungen", None))


def erkenn_quelle(text: str) -> ModuleType | None:
    """Erste Quelle, deren is_supported() auf text passt.

    Quellen mit QUELLE["fallback"] == True (nur die generische Website) werden
    erst danach befragt: Sie passen auf praktisch jeden Link und würden sonst
    jede spezifischere Quelle verdecken.
    """
    kandidaten = list(plugins().values())
    zuerst = [m for m in kandidaten if not m.QUELLE.get("fallback")]
    spaeter = [m for m in kandidaten if m.QUELLE.get("fallback")]
    for mod in zuerst + spaeter:
        try:
            if mod.is_supported(text):
                return mod
        except Exception:  # noqa: BLE001
            continue
    return None


def host_von(fach: dict) -> str:
    """Netzwerk-Host eines Faches: vom Plugin bestimmt, sonst aus dem Link."""
    mod = _lade(fach.get("quelle") or "")
    if mod is not None:
        eigene = getattr(mod, "host", None)
        if callable(eigene):
            try:
                return eigene(fach)
            except Exception:  # noqa: BLE001
                pass
    import urllib.parse

    link = fach.get("link")
    if link:
        try:
            host = urllib.parse.urlparse(link).hostname
            if host:
                return host
        except Exception:  # noqa: BLE001
            pass
    return "ilias.uni-freiburg.de"


def sync_quelle(faecher: list[dict], cfg: dict, opts: dict) -> bool:
    """Alle Fächer einer Quelle syncen. True = kein Fehler.

    Das Plugin entscheidet selbst, ob es eine Sitzung braucht (``sync_alle``)
    oder ob ``sync_fach`` pro Fach genügt – Letzteres läuft hier durch den
    Adapter, damit einfache Quellen nur eine Funktion schreiben müssen.
    """
    if not faecher:
        return True
    quelle = faecher[0].get("quelle")
    mod = _lade(quelle)
    if mod is None:
        print(f"[fehler] Unbekannte Quelle {quelle!r} – Fächer übersprungen.")
        return False

    faecher = [_mit_kurs_id(mod, f) for f in faecher]

    eigene = getattr(mod, "sync_alle", None)
    if callable(eigene):
        return bool(eigene(faecher, cfg, opts))

    ziel = Path(cfg["download_dir"])
    on_file = opts.get("on_file")
    pw = opts.get("pw")
    gescheitert = False
    for fach in faecher:
        try:
            mod.sync_fach(fach, ziel, on_file=on_file, pw=pw)
        except Exception as e:  # noqa: BLE001
            print(f"[fehler] {mod.QUELLE['label']}-Fach {fach.get('name')}: {e}")
            gescheitert = True
    return not gescheitert


def _mit_kurs_id(mod: ModuleType, fach: dict) -> dict:
    """Sorgt dafür, dass eine Kurslisten-Quelle ihre Kurs-ID in `id` findet.

    Im Mehrquellen-Schema liegt die Kurs-ID an der Bindung, nicht am Fach.
    Plugins lesen aber seit jeher `fach["id"]`. Nur Quellen mit einer
    Kursliste brauchen sie; für die anderen wäre eine Zahl ohne Bedeutung.
    """
    if "kursliste" in mod.QUELLE.get("faehigkeiten", ()):
        if fach.get("id") is None:
            roh = fach.get("fach_id")
            if str(roh or "").lstrip("-").isdigit():
                fach = dict(fach)
                fach["id"] = int(roh)
    return fach


__all__ = [
    "QUELLE", "erkenn_quelle", "fehler", "host_von", "kann_endungen_ermitteln",
    "metadaten", "plugin", "plugins", "quellen_mit_faehigkeit", "sync_quelle",
]
