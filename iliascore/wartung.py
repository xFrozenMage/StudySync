"""Erkennt Wartungs-/Verfügbarkeitsseiten und merkt sich das Wartungsfenster.

Wenn eine Quelle (v. a. ILIAS) wegen Wartung nicht erreichbar ist, liefert sie
statt der erwarteten Seite eine Verfügbarkeits- oder Wartungsseite. Der Sync
soll dann nicht alle 30 Sekunden weiterprobieren – die App merkt sich das Ende
des Wartungsfensters und überspringt die Quelle bis dahin.

Die Erkennung ist absichtlich mehrgleisig und sprachunabhängig, damit sie nicht
an einer einzelnen Formulierung hängt:

* HTTP-Status 503 (typisch für Wartung),
* URL- oder Titel-Merkmale („Verfügbarkeit“, „availability“, „Wartung“, …),
* Textmerkmale in Gruppen (Wartung, nicht verfügbar, Update, Störung, später
  erneut versuchen) auf Deutsch, Englisch und Französisch.

Aus dem Text wird – wenn genannt – das Ende des Fensters gelesen
(„von 14:00 bis ca. 15:00 Uhr“, „de 14h00 à 15h00“, „from 14:00 to 15:00“).
Fehlt eine Zeitangabe, gilt eine kurze Standardpause. Das Ergebnis landet in
``.wartung.json`` (pro Host), die App und ``autosync.py`` lesen dieselbe Datei.
"""
from __future__ import annotations

import html as _html
import json
import os
import re
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
# Über die Umgebungsvariable lässt sich eine andere Datei erzwingen – für Tests
# und zum Ausprobieren, ohne das echte Wartungsfenster zu verändern.
DATEI = Path(os.environ.get("STUDYSYNC_WARTUNG") or (HERE / ".wartung.json"))

STANDARD_DUER = timedelta(minutes=15)
# Kleiner Puffer nach dem genannten Ende: Die Seite sagt „bis ca. 15:00“ –
# ein Versuch um 15:00:05 liefe sonst direkt wieder in die Wartung.
PUFFER = timedelta(minutes=2)
# Obergrenze gegen kaputte oder weit in der Zukunft liegende Angaben.
MAX_DAUER = timedelta(hours=24)

# Textmerkmale, nach Gruppen getrennt. Jede getroffene Gruppe zählt einmal –
# ein Kursinhalt, der nur „Update“ oder nur „Wartung“ erwähnt, erreicht damit
# noch keine Wartungsseite.
_GRUPPEN: dict[str, re.Pattern[str]] = {
    "verfuegbarkeit": re.compile(
        r"verfügbarkeit|verfuegbarkeit|\bavailability\b|disponibilit", re.I),
    "wartung": re.compile(
        r"wartungsarbeiten|\bwartung\b|maintenance|instandhaltung|reparatur", re.I),
    "nicht_verfuegbar": re.compile(
        r"nicht verfügbar|nicht verfuegbar|nicht erreichbar|nicht möglich|"
        r"vorübergehend nicht|momentan nicht|derzeit nicht|außer betrieb|"
        r"temporarily unavailable|currently unavailable|\bnot available\b|"
        r"\bunavailable\b|indisponible|temporairement", re.I),
    "update": re.compile(
        r"sicherheitsupdate|security update|systemupdate|system\s+update|"
        r"softwareupdate|upgrade|mise à jour|mise a jour|mettre à jour|"
        r"mettre a jour|wird aktualisiert|werden aktualisiert|"
        r"being updated|updating our systems", re.I),
    "stoerung": re.compile(
        r"\bstörung\b|\bstoerung\b|\boutage\b|\bdowntime\b|\bausfall\b", re.I),
    "spaeter": re.compile(
        r"später erneut|spaeter erneut|bitte versuchen sie es später|"
        r"versuchen sie es in kürze|try again later|please try again later|"
        r"réessayer plus tard|reessayer plus tard", re.I),
}

# Merkmale in URL-Pfad oder Seitentitel: Verfügbarkeits- bzw. Wartungsseiten.
_URL_MUSTER = re.compile(
    r"(verfuegbarkeit|verfügbarkeit|availability|disponibilit|wartung|"
    r"maintenance|stoerung|störung|outage|statusseite|wartungsseite|"
    r"service[-_ ]?status|systemstatus)", re.I)

# Text ohne Tags: Skripte und Stile fliegen zuerst raus, danach bleiben Zeilen.
_TITEL_RE = re.compile(r"<title[^>]*>(.*?)</title>", re.I | re.S)
_SKRIPT_RE = re.compile(r"<(script|style|noscript)[^>]*>.*?</\1>", re.I | re.S)
_TAG_RE = re.compile(r"<[^>]+>")

# Eine Uhrzeit in den üblichen Schreibweisen: 15:00, 15.00, 15h00, 15h, 15 Uhr.
_ZEIT_TOKEN = re.compile(
    r"(?<![\d.])(\d{1,2})(?:[:.](\d{2})|\s*h\s*(\d{2})?|\s*uhr\b)", re.I)
_ZEIT_TRENNER = re.compile(
    r"(?:uhr)?\s*(?:bis|to|à|-|–|—)\s*"
    r"(?:ca\.?|approx\.?|circa|etwa|gegen|environ|~)?\s*$", re.I)
_ENDE_DAVOR = re.compile(
    r"(?:bis|until|till|à)\s*"
    r"(?:ca\.?|approx\.?|circa|etwa|gegen|environ|~)?\s*$", re.I)
_WIEDER_AB = re.compile(
    r"(?:verfügbar|verfuegbar|available|disponible|erreichbar)\s+"
    r"(?:wieder\s+)?(?:ab|from|à partir de|dès)\s*$", re.I)
_WIEDER_DANACH = re.compile(
    r"^\s*(?:uhr)?\s*(?:wieder\s+)?(?:verfügbar|verfuegbar|erreichbar|"
    r"available again|back online)", re.I)
_DATUM_ZAHL = re.compile(r"\b(\d{1,2})\.\s*(\d{1,2})\.\s*(\d{2,4})\b")
_MONATE = {
    "januar": 1, "january": 1, "janvier": 1,
    "februar": 2, "february": 2, "février": 2, "fevrier": 2,
    "märz": 3, "maerz": 3, "march": 3, "mars": 3,
    "april": 4, "avril": 4,
    "mai": 5, "may": 5,
    "juni": 6, "june": 6, "juin": 6,
    "juli": 7, "july": 7, "juillet": 7,
    "august": 8, "août": 8, "aout": 8,
    "september": 9, "septembre": 9,
    "oktober": 10, "october": 10, "octobre": 10,
    "november": 11, "novembre": 11,
    "dezember": 12, "december": 12, "décembre": 12, "decembre": 12,
}
_DATUM_WORT = re.compile(
    r"\b(\d{1,2})\.?\s+(" + "|".join(sorted(_MONATE, key=len, reverse=True)) + r")\b",
    re.I)

_GEMELDET: set[tuple[str, str]] = set()


@dataclass
class Wartungsbefund:
    host: str
    grund: str
    bis: datetime
    erkannt: datetime
    text: str = ""

    def meldung(self, label: str | None = None,
                jetzt: datetime | None = None) -> str:
        name = label or self.host
        jetzt = jetzt or datetime.now(self.bis.tzinfo)
        if self.bis.date() == jetzt.date():
            wann = f"{self.bis:%H:%M} Uhr"
        else:
            wann = f"{self.bis:%d.%m.%Y %H:%M} Uhr"
        grund = (self.grund or "Wartungsarbeiten").strip()
        if not grund.endswith((".", "!", "?")):
            grund += "."
        return (f"{name} ist gerade in Wartung ({grund}) "
                f"Voraussichtlich wieder ab {wann} – StudySync versucht es dann "
                f"erneut, sobald ein Sync fällig ist.")

    def als_dict(self) -> dict:
        return {
            "host": self.host,
            "bis": self.bis.isoformat(timespec="seconds"),
            "erkannt": self.erkannt.isoformat(timespec="seconds"),
            "grund": self.grund,
            "text": self.text[:500],
        }


class WartungFehler(Exception):
    """Die Quelle zeigt gerade eine Wartungs-/Verfügbarkeitsseite."""

    def __init__(self, befund: Wartungsbefund):
        self.befund = befund
        super().__init__(befund.meldung())

    def __str__(self) -> str:
        return self.befund.meldung()


# --- Text aus HTML -----------------------------------------------------

def text_aus_html(roh: str) -> tuple[str, str]:
    """(Titel, sichtbarer Text) aus rohem HTML – für Antworten ohne Browser."""
    if not roh:
        return "", ""
    titel = ""
    m = _TITEL_RE.search(roh)
    if m:
        titel = _html.unescape(_TAG_RE.sub(" ", m.group(1))).strip()
    ohne_skripte = _SKRIPT_RE.sub(" ", roh)
    text = _html.unescape(_TAG_RE.sub(" ", ohne_skripte))
    text = re.sub(r"[ \t\r\f\v]+", " ", text)
    text = re.sub(r"\n\s*\n+", "\n", text).strip()
    return re.sub(r"\s+", " ", titel), text


# --- Zeitpunkt aus dem Text --------------------------------------------

def _minuten_aus_token(m: re.Match[str]) -> int | None:
    stunde = int(m.group(1))
    if m.group(2) is not None:
        minute = int(m.group(2))
    elif m.group(3) is not None:
        minute = int(m.group(3))
    else:
        minute = 0
    if not (0 <= minute < 60):
        return None
    if stunde == 24 and minute == 0:
        stunde = 0
    if not (0 <= stunde < 24):
        return None
    return stunde * 60 + minute


def zeiten_aus_text(text: str) -> tuple[int | None, int | None]:
    """(Start, Ende) in Minuten seit Mitternacht aus einem Wartungstext.

    Bevorzugt einen Zeitraum („14:00 bis ca. 15:00“), sonst eine ausdrückliche
    Ende-Angabe („bis 15:00 Uhr“). Ohne erkennbare Uhrzeit: (None, None).
    """
    if not text:
        return None, None
    norm = re.sub(r"\s+", " ", text)
    treffer = [t for t in _ZEIT_TOKEN.finditer(norm)
               if _minuten_aus_token(t) is not None]
    if not treffer:
        return None, None

    # 1) Zeitraum: zwei Uhrzeiten, dazwischen ein Trenner wie „bis“ oder „–“.
    for a, b in zip(treffer, treffer[1:]):
        zwischen = norm[a.end():b.start()]
        if len(zwischen) <= 40 and _ZEIT_TRENNER.search(zwischen):
            return _minuten_aus_token(a), _minuten_aus_token(b)

    # 2) Ausdrückliches Ende vor einer Uhrzeit.
    for t in treffer:
        davor = norm[max(0, t.start() - 40):t.start()]
        if _ENDE_DAVOR.search(davor):
            return None, _minuten_aus_token(t)

    # 3) „wieder verfügbar ab 15:00“ – Ende steht vor der Uhrzeit.
    for t in treffer:
        davor = norm[max(0, t.start() - 70):t.start()]
        if _WIEDER_AB.search(davor):
            return None, _minuten_aus_token(t)

    # 4) „15:00 Uhr wieder verfügbar“ – Ende steht nach der Uhrzeit.
    for t in treffer:
        danach = norm[t.end():t.end() + 40]
        if _WIEDER_DANACH.search(danach):
            return None, _minuten_aus_token(t)

    return None, None


def _datum_aus_text(text: str) -> date | None:
    if not text:
        return None
    m = _DATUM_ZAHL.search(text)
    if m:
        tag, monat, jahr = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if jahr < 100:
            jahr += 2000
        try:
            return date(jahr, monat, tag)
        except ValueError:
            pass
    m = _DATUM_WORT.search(text)
    if m:
        tag = int(m.group(1))
        monat = _MONATE.get(m.group(2).lower())
        if monat:
            jahr = datetime.now().year
            try:
                return date(jahr, monat, tag)
            except ValueError:
                pass
    return None


def bis_aus_text(text: str, jetzt: datetime | None = None,
                 standard: timedelta = STANDARD_DUER) -> datetime | None:
    """Ende des Wartungsfensters aus dem Text, sonst None (Aufrufer nimmt Standard)."""
    jetzt = jetzt or datetime.now().astimezone()
    start_min, ende_min = zeiten_aus_text(text)
    if ende_min is None:
        return None
    tag = _datum_aus_text(text) or jetzt.date()
    ende = datetime.combine(tag, time(ende_min // 60, ende_min % 60),
                            tzinfo=jetzt.tzinfo)
    # Über Mitternacht: „von 23:00 bis 01:00“ – das Ende liegt am Folgetag.
    if start_min is not None and start_min > ende_min and ende <= jetzt:
        ende += timedelta(days=1)
    bis = ende + PUFFER
    if bis <= jetzt:
        # Die Angabe liegt in der Vergangenheit (alte Seite, falsches Datum).
        return None
    if bis > jetzt + MAX_DAUER:
        return None
    return bis


# --- Erkennung ---------------------------------------------------------

_STARKE_GRUPPEN = ("wartung", "update", "stoerung", "nicht_verfuegbar", "spaeter")


def _grund_satz(text: str, titel: str, status: int | None) -> str:
    """Ein kurzer, lesbarer Grund – am liebsten der Satz mit dem Hinweis."""
    def saetze(roh: str) -> list[str]:
        # „ca.“, „approx.“ und „z. B.“ sind keine Satzenden – sonst würde
        # aus „bis ca. 15:00 Uhr“ nur „bis ca.“.
        geschuetzt = re.sub(r"\b(ca|approx|z\.\s?B|bzw|etc|nr|vgl)\.",
                            lambda m: m.group(1) + "\u0000", roh or "")
        teile = re.split(r"(?<=[.!?])\s+(?=[A-ZÄÖÜÀ-Ý])|\n+", geschuetzt)
        return [t.replace("\u0000", ".").strip() for t in teile if t.strip()]

    def kuerzen(satz: str) -> str:
        if len(satz) > 200:
            return satz[:197].rstrip() + "…"
        return satz

    alle = saetze(text)
    for name in _STARKE_GRUPPEN:
        muster = _GRUPPEN[name]
        for satz in alle:
            if muster.search(satz):
                return kuerzen(satz)
    for satz in alle:
        if any(m.search(satz) for m in _GRUPPEN.values()):
            return kuerzen(satz)
    if titel and _URL_MUSTER.search(titel):
        return kuerzen(titel)
    if alle:
        return kuerzen(alle[0])
    if status == 503:
        return "Dienst vorübergehend nicht verfügbar (HTTP 503)"
    if titel:
        return kuerzen(titel)
    return "Wartungsarbeiten"


def _befund_aus_daten(host: str, url: str, titel: str, text: str,
                      status: int | None, min_punkte: int,
                      jetzt: datetime | None) -> Wartungsbefund | None:
    punkte = 0
    if status == 503:
        punkte += 3
    elif status in (502, 504):
        punkte += 1
    if url and _URL_MUSTER.search(url):
        punkte += 2
    if titel and _URL_MUSTER.search(titel):
        punkte += 2
    gesamt = f"{text} {titel}"
    treffer = False
    for muster in _GRUPPEN.values():
        if muster.search(gesamt):
            punkte += 1
            treffer = True
    if punkte < min_punkte:
        return None
    jetzt = jetzt or datetime.now().astimezone()
    bis = bis_aus_text(gesamt, jetzt) or (jetzt + STANDARD_DUER)
    if status == 503 and not treffer:
        grund = "Dienst vorübergehend nicht verfügbar (HTTP 503)"
    else:
        grund = _grund_satz(text, titel, status)
    return Wartungsbefund(
        host=host,
        grund=grund,
        bis=bis,
        erkannt=jetzt,
        text=text[:500],
    )


def befund_aus_daten(host: str, url: str = "", titel: str = "", text: str = "",
                      status: int | None = None, min_punkte: int = 3,
                      jetzt: datetime | None = None) -> Wartungsbefund | None:
    """Erkennt eine Wartungsseite aus bereits vorliegenden Seitendaten."""
    return _befund_aus_daten(host, url, titel, text, status, min_punkte, jetzt)


def befund_aus_html(body: bytes | str | None, host: str, *,
                    status: int | None = None, content_type: str = "",
                    url: str = "", min_punkte: int = 3,
                    jetzt: datetime | None = None) -> Wartungsbefund | None:
    """Erkennt eine Wartungsseite in einer rohen HTTP-Antwort.

    Nur HTML/Text wird untersucht – eine echte Datei (PDF, ZIP, …) kann keine
    Wartungsseite sein und wird gar nicht erst gelesen.
    """
    if not body:
        return None
    ct = (content_type or "").lower()
    if ct and not any(t in ct for t in ("html", "text/plain", "text/html")):
        return None
    if isinstance(body, bytes):
        if len(body) > 500_000:
            return None
        if b"<" not in body[:4096]:
            return None
        roh = body.decode("utf-8", "replace")
    else:
        if len(body) > 500_000:
            return None
        roh = body
    titel, text = text_aus_html(roh)
    return _befund_aus_daten(host, url, titel, text, status, min_punkte, jetzt)


def befund_aus_seite(page, host: str, *, status: int | None = None,
                     min_punkte: int = 3, jetzt: datetime | None = None) -> Wartungsbefund | None:
    """Erkennt eine Wartungsseite an einer Playwright-Seite.

    Aufrufer sollen das nur tun, wenn die Seite ohnehin nicht das Erwartete
    zeigt (nicht eingeloggt, keine Kursliste, leerer Ordner) – so kann eine
    normale Kursseite mit dem Wort „Wartung“ im Inhalt nie anschlagen.
    """
    url = titel = text = ""
    try:
        roh = page.url
        url = roh if isinstance(roh, str) else ""
    except Exception:  # noqa: BLE001
        pass
    try:
        roh = page.title()
        titel = roh if isinstance(roh, str) else ""
    except Exception:  # noqa: BLE001
        pass
    try:
        roh = page.evaluate(
            "() => document.body ? (document.body.innerText || document.body.textContent || '') : ''"
        )
        text = roh if isinstance(roh, str) else ""
    except Exception:  # noqa: BLE001
        try:
            roh = page.content()
            text = text_aus_html(roh if isinstance(roh, str) else "")[1]
        except Exception:  # noqa: BLE001
            text = ""
    if titel and titel not in text:
        text = f"{titel}\n{text}"
    return _befund_aus_daten(host, url, titel, text, status, min_punkte, jetzt)


# --- Datei: aktive Wartungsfenster -------------------------------------

def _lade() -> dict:
    try:
        roh = DATEI.read_text(encoding="utf-8")
        daten = json.loads(roh)
        hosts = daten.get("hosts") if isinstance(daten, dict) else None
        return hosts if isinstance(hosts, dict) else {}
    except (OSError, ValueError, TypeError):
        return {}


def _speichere(hosts: dict) -> None:
    from .config import atomic_write_text

    try:
        DATEI.parent.mkdir(parents=True, exist_ok=True)
        atomic_write_text(DATEI, json.dumps(
            {"version": 1, "hosts": hosts}, indent=2,
            ensure_ascii=False, sort_keys=True))
    except OSError:
        # Das Wartungsfenster ist eine Optimierung; scheitert das Schreiben,
        # soll der Sync trotzdem sauber mit Fehler enden.
        pass


def melde_wartung(befund: Wartungsbefund) -> None:
    """Merkt das Wartungsfenster und meldet es einmalig auf stdout.

    Die Zeile ``[wartung] …`` ist für den Nutzer, ``[wartung-json] …`` für die
    App. Geschrieben wird nach ``.wartung.json``, damit App und ``autosync.py``
    das Fenster auch ohne diese Ausgabe kennen.
    """
    hosts = _lade()
    eintrag = befund.als_dict()
    alt = hosts.get(befund.host) or {}
    if alt.get("bis") != eintrag["bis"] or alt.get("grund") != eintrag["grund"]:
        hosts[befund.host] = eintrag
        _speichere(hosts)
    schluessel = (befund.host, eintrag["bis"])
    if schluessel in _GEMELDET:
        return
    _GEMELDET.add(schluessel)
    print(f"[wartung] {befund.meldung()}", flush=True)
    print("[wartung-json] " + json.dumps(eintrag, ensure_ascii=False), flush=True)


def aktive_wartung(host: str, jetzt: datetime | None = None) -> Wartungsbefund | None:
    """Das noch laufende Wartungsfenster für host, sonst None."""
    if not host:
        return None
    jetzt = jetzt or datetime.now().astimezone()
    if jetzt.tzinfo is None:
        jetzt = jetzt.astimezone()
    hosts = _lade()
    eintrag = hosts.get(host)
    if not isinstance(eintrag, dict):
        return None
    try:
        bis = datetime.fromisoformat(str(eintrag.get("bis") or ""))
    except ValueError:
        return None
    if bis.tzinfo is None:
        bis = bis.replace(tzinfo=jetzt.tzinfo)
    if jetzt >= bis:
        return None
    try:
        erkannt = datetime.fromisoformat(str(eintrag.get("erkannt") or ""))
    except ValueError:
        erkannt = jetzt
    if erkannt.tzinfo is None:
        erkannt = erkannt.replace(tzinfo=jetzt.tzinfo)
    return Wartungsbefund(
        host=host,
        grund=str(eintrag.get("grund") or "Wartungsarbeiten"),
        bis=bis,
        erkannt=erkannt,
        text=str(eintrag.get("text") or ""),
    )


def wartung_beendet(host: str) -> None:
    """Entfernt ein Wartungsfenster (Quelle war wieder normal erreichbar)."""
    hosts = _lade()
    if host in hosts:
        hosts.pop(host, None)
        _speichere(hosts)
    for key in [k for k in _GEMELDET if k[0] == host]:
        _GEMELDET.discard(key)
