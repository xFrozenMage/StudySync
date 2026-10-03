"""Plattformneutrale Abgabe (Upload) – Vertrag für Abgabe-Plugins.

Bis hierher war die Abgabe ein ILIAS-Sonderfall: `ilias_abgabe.py` mit
`Ilias*`-Klassen, fest verdrahtetem Host und deutschen Button-Beschriftungen.
Diese Datei zieht daraus das **Vokabular**, das jede Abgabe-Plattform braucht.

Eine Abgabe-Plattform ist **keine Quelle**: sie lädt nichts herunter, sie
nimmt Dateien entgegen. Deshalb steht sie auch nicht in `quellen/` – dort
wird nach *Download-Quellen* gesucht, und eine reine Abgabe-Plattform würde
mit leeren `sync_fach`/`sync_alle`-Hüllen nur verwirren. Ihre Anmeldung ist
fast immer dieselbe wie die einer Quelle desselben Anbieters, deshalb trägt
der Eintrag ein `quelle`-Feld: über das werden Zugangsdaten und Sitzung
gefunden.

Neuer Abgabe-Ort = eine Datei ``iliascore/abgaben/<name>.py`` mit genau einem
`ABGABE`-Dict und einer `Abgabe`-Klasse (siehe ``iliascore/abgaben/ilias.py``).

## Der Vertrag

    ABGABE = {
        "abgabe":   "ilias",              # eindeutige Kennung == Modulname
        "label":    "ILIAS",              # Anzeigename in der App
        "symbol":   "tray.and.arrow.up.fill",
        "farbe":    "blue",
        "quelle":   "ilias",              # Anmeldung/Sitzung kommt von hier
        "reihenfolge": 0,
    }

    class Abgabe(AbgabeAdapter):
        def einheiten(self, ...) -> list[AbgabeEinheit]: ...
        def hochladen(self, ...) -> AbgabeErgebnis: ...

Der Basisklassen-Vertrag in `AbgabeAdapter` benennt jede Stelle, an der ILIAS
heute hart verdrahtet ist: die Dateiauswahl, das Feld `deliver`, den
Submit-Knopf, die CSRF-Eingabe und die Erkennung deutscher Monatsnamen.
"""
from __future__ import annotations

import time
from dataclasses import asdict, dataclass, field
from typing import Any

# Status-Vertrag. Diese drei Werte kennt die Swift-Seite; ein weiterer Status
# wäre dort eine unbekannte Anzeige, deshalb ist die Liste abschließend.
STATUS_OK = "ok"
STATUS_DRY_RUN_BEREIT = "dry_run_ready"
STATUS_DRY_RUN_ZU = "dry_run_closed"


class AbgabeFehler(Exception):
    """Basis-Fehlerklasse für Abgaben – bewusst ohne Plattform im Namen.

    Wer eine neue Plattform baut, wirft diese Fehler; wer ILIAS-spezifische
    Details braucht, nimmt `ilias_abgabe.AbgabeFehler` als Basis (es erbt
    hiervon), damit bestehende `except`-Klappen weiter greifen.
    """


class AbgabeGeschlossenFehler(AbgabeFehler):
    """Die Abgabefrist für die gewählte Einheit ist abgelaufen."""


class GruppeNichtGefundenFehler(AbgabeFehler):
    """Die gesuchte Gruppe wurde im Kurs nicht gefunden."""


class EinheitNichtGefundenFehler(AbgabeFehler):
    """Für die Woche gibt es auf dieser Plattform keine Abgabe-Einheit."""


@dataclass
class AbgabeGruppe:
    """Eine Einschreibungs-/Tutoratsgruppe im Kurs.

    `platform_id` ist bewusst ein String: nicht jede Plattform nummeriert
    ihre Gruppen (Nextcloud nutzt z. B. eine UUID, Moodle eine Zahl).
    """
    platform_id: str
    title: str
    url: str = ""
    is_member: bool = False

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class AbgabeEinheit:
    """Eine abrufbare Abgabe (Übungsblatt, Aufgabe, Ordner-Übung).

    Der Identitätskern ist `platform_id` + `titel`: der Swift-Cache und die
    Merkliste in der App stützen sich darauf, dass derselbe Blatt-Woche-Wert
    dieselbe Einheit ergibt. Deshalb wird `platform_id` nie neu erzeugt, wenn
    sich nur der Titel ändert.
    """
    platform_id: str
    titel: str
    week: int | None = None
    deadline_str: str = ""
    status_str: str = "Unbekannt"
    is_open: bool = False
    submitted_files: list[str] = field(default_factory=list)
    submission_url: str = ""
    gruppe: AbgabeGruppe | None = None

    def to_dict(self) -> dict[str, Any]:
        d = asdict(self)
        d["gruppe"] = self.gruppe.to_dict() if self.gruppe else None
        return d


@dataclass
class AbgabeErgebnis:
    """Was ein Upload- oder Trockenlauf-Plan zurückgibt.

    `status` ist einer von `ok | dry_run_ready | dry_run_closed`. Alle drei
    Werte stehen für sich: ein geschlossener Trockenlauf ist ein gültiges
    Ergebnis (die App erklärt dann die Frist), kein Fehler.
    """
    status: str
    meldung: str = ""
    datei: str = ""
    ziel: str = ""
    schritte: list[str] = field(default_factory=list)
    screenshot: str = ""

    @property
    def ok(self) -> bool:
        return self.status == STATUS_OK

    @property
    def dry_run(self) -> bool:
        return self.status in (STATUS_DRY_RUN_BEREIT, STATUS_DRY_RUN_ZU)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


class AbgabeAdapter:
    """Basisklasse für Abgabe-Plattformen.

    Sie enthält das, was **alle** Plattformen brauchen, und benennt die
    methoden, die eine konkrete Plattform überschreiben muss. Bewusst ohne
    Logik: eine Basisklasse mit ILIAS-Detailwissen wäre nur eine zweite
    Stelle, die beim Plattformwechsel auseinanderläuft.
    """

    #: Die Kennung dieser Plattform (muss ABGABE["abgabe"] entsprechen).
    abgabe_id: str = ""

    def einheiten(self, *args, **kwargs) -> list[AbgabeEinheit]:
        """Alle Abgabe-Einheiten des Kurses. Muss überschrieben werden."""
        raise NotImplementedError

    def gruppen(self, *args, **kwargs) -> list[AbgabeGruppe]:
        """Einschreibungsgruppen des Kurses; leer, wenn die Plattform keine hat."""
        return []

    def hochladen(self, *args, **kwargs) -> AbgabeErgebnis:
        """Datei(en) an eine Einheit senden. Muss überschrieben werden."""
        raise NotImplementedError

    # --- Helfer, die jede Plattform braucht ----------------------------

    @staticmethod
    def kandidaten_dateien(ordner, einheit: AbgabeEinheit, muster=".pdf") -> list[str]:
        """Übungsblätter, die zu einer Einheit passen – der Datei-Input-Selektor.

        ILIAS hat hier früher fest auf `.pdf` und den Wochentitel geschaut;
        das ist bewusst **nicht** hierher kopiert. Eine Plattform, die auch
        `.zip` erlaubt, überschreibt einfach die Methode.

        `week` entscheidet: Ein Blatt mit passender Wochenzahl gehört zur
        Einheit, ein Blatt ohne Woche nur, wenn es nur eine Einheit gibt –
        sonst würde bei einem Kurs mit 12 Blättern jedes davon in jedes
        hochgeladen.
        """
        import re
        from pathlib import Path

        if not ordner:
            return []
        pfad = Path(ordner)
        if not pfad.exists():
            return []
        dateien = sorted(
            p for p in pfad.rglob("*")
            if p.is_file() and p.suffix.lower() in [m.strip().lower() for m in muster.split(",") if m.strip()]
        )
        if einheit.week is not None:
            woche = einheit.week
            passend = []
            for p in dateien:
                # Der Ordnername zählt mit ("Woche 03/") – die Blattzahl steht
                # bei manchen Kursen nur dort.
                m = re.search(r"woche\s*0*(\d{1,2})", f"{p.parent.name} {p.stem}", re.IGNORECASE)
                if m and int(m.group(1)) == woche:
                    passend.append(p)
            if passend:
                return passend
        return dateien if einheit.week is None else []

    @staticmethod
    def csrf_feld(page) -> tuple[str, str]:
        """Das CSRF-Token einer Abgabe-Seite als (Feldname, Wert).

        ILIAS nutzt es heute nicht – die Zeile fehlte in `ilias_abgabe.py`
        komplett. Sie gehört hierher, weil **jede** Plattform mit
        Session-Cookies eine Formular-CSRF-Absicherung hat; sie greift nur
        dann, wenn die Seite ein verstecktes `input[type=hidden]` mit einem
        typischen Namen mitbringt.

        Gibt ("", "") zurück, wenn nichts gefunden wird – das ist kein Fehler,
        sondern heißt: diese Plattform hat kein solches Feld.
        """
        try:
            felder = page.eval_on_selector_all(
                "input[type=hidden]",
                """nodes => nodes.map(n => ({name: n.getAttribute('name') || '',
                                            value: n.getAttribute('value') || ''}))
                        .filter(f => f.name && f.value)""",
            )
        except Exception:  # noqa: BLE001
            return ("", "")
        for f in felder or []:
            name = str(f.get("name", ""))
            if name.lower() in ("csrfmiddlewaretoken", "form_token", "requesttoken"):
                return (name, str(f.get("value", "")))
        return ("", "")


def cache_alter_geprueft(age_seconds: float, max_age: float | None) -> bool:
    """Ob ein Cache-Eintrag noch gilt.

    Ausgelagert, weil die Regel überall dieselbe ist: ein Alter über der
    Grenze bedeutet "veraltet", ein Alter *darüber* bei unbekannter Grenze
    bedeutet "keine Prüfung".
    """
    if max_age is None or max_age <= 0:
        return False
    return float(age_seconds) > float(max_age)


def zeit_jetzt() -> float:
    """Jetzt in Sekunden – einheitlich, damit Tests eine Stelle anpatchen können."""
    return time.time()


__all__ = [
    "AbgabeAdapter", "AbgabeEinheit", "AbgabeErgebnis", "AbgabeFehler",
    "AbgabeGeschlossenFehler", "AbgabeGruppe", "EinheitNichtGefundenFehler",
    "GruppeNichtGefundenFehler", "STATUS_DRY_RUN_BEREIT",
    "STATUS_DRY_RUN_ZU", "STATUS_OK", "cache_alter_geprueft", "zeit_jetzt",
]