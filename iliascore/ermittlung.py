"""Welche Dateiendungen bietet **diese** Quellen-Bindung tatsächlich an?

Die Datei-Regeln zeigen Endungen an, die diese eine Quelle wirklich liefert –
nicht eine globale Liste und nicht eine Schätzung pro Quellen-Plugin. Der
Unterschied ist nicht kosmetisch: ein ILIAS-Kurs mit Übungsblättern hat `.zip`
und `.py`, ein zweiter nur `.pdf`. Eine Liste je Plugin kann beides nicht
abbilden, weil derselbe Plugin beliebig viele Bindungen bedient.

Deshalb hängt das Ergebnis an der **Bindung** (Quelle + Kurs-ID bzw. Link)
und wird pro Bindung gecacht. Es ist eine reine Information für die
Oberfläche:

* Es wird **nichts heruntergeladen** – nur die Auflistung der Quelle wird
  gelesen (PROPFIND, ILIAS-Kursbaum, Link-Liste der Seite).
* Bestehende Anmeldung und Sitzungen werden weiterverwendet, es wird also kein
  zweiter Login aufgebaut.
* ``config.json`` wird **nicht** angefasst. Weder ``endungen: null`` noch
  ``include_stichworte: false`` ändern hier ihre Bedeutung – die Discovery
  füllt nur diesen Cache, nie eine Datei-Regel.

Ablauf in der Praxis:

#. Beim Anlegen einer Bindung – damit das Fenster sofort etwas zeigt.
#. **Nach jedem Sync, ohne Zusatzaufwand**: Der Sync läuft die Auflistung der
   Quelle ohnehin ab, und die Plugins melden, was sie dabei gesehen haben
   (``beobachte``). Das ist der Regelfall und kostet keinen zweiten Zugriff.
#. Auf Wunsch im Dialog („Neu ermitteln"), falls der Cache abgelaufen ist.
   Das ist der einzige Weg, der die Quelle ein zweites Mal abfragt.

Zwischen den Läufen gilt der Cache; nach ``TTL`` wird er neu geholt. Schlägt
das Ermitteln fehl (offline, kein Login, 403), bleibt der **letzte
erfolgreiche** Stand stehen und wird als veraltet gemeldet – die Oberfläche
zeigt dann die globale Liste mit einem Hinweis, statt eine leere Auswahl zu
erfinden.
"""
from __future__ import annotations

import hashlib
import json
import time
from pathlib import Path

from .filetypes import endung_aus_name, normalisiere_endungen, typen_fuer

# Der Cache liegt bewusst neben config.json und nicht darin: die
# Endungen-Ermittlung ist ein Nebenprodukt, keine Konfiguration. config.json
# bleibt damit byteweise das, was der Nutzer zuletzt bestätigt hat.
CACHE_DATEI = Path(__file__).resolve().parent.parent / ".endungen_cache.json"

# Wie lange ein ermittelter Stand gilt. Wochen sind hier der richtige
# Maßstab: ein Semester lang ist die Dateiliste eines Kurses stabil, und nach
# dem Sync wird ohnehin neu geprüft.
TTL_STD = 7 * 24 * 3600

# Obergrenze gegen kaputte Cache-Dateien (jemand hat die Datei von Hand auf
# 500 MB gesetzt oder ein Backup davorkopiert).
MAX_CACHE_BYTES = 4 * 1024 * 1024

# Formatversion des Caches. Sie schützt vor stumm falschen Treffern: Ein alter
# Stand, dessen Cache-Schlüssel nach einer Änderung anders gebaut wird, läge
# sonst als unlesbarer Ballast herum – und eine unlesbare Datei ist schlimmer
# als eine weggeworfene. Der Cache ist reines Nebenprodukt und wird im Zweifel
# neu ermittelt, also ist Wegwerfen hier in Ordnung.
VERSION = 2


class ErmittlungFehler(RuntimeError):
    """Die Endungen konnten nicht ermittelt werden (Login, Netz, Server)."""


# --- Cache -------------------------------------------------------------

def _pfad(pfad: Path | str | None = None) -> Path:
    return Path(pfad) if pfad is not None else CACHE_DATEI


def cache_laden(pfad: Path | str | None = None) -> dict:
    """Der ganze Cache als Dict; eine kaputte Datei ist ein leerer Cache."""
    p = _pfad(pfad)
    try:
        if not p.exists() or p.stat().st_size > MAX_CACHE_BYTES:
            return {}
        daten = json.loads(p.read_text(encoding="utf-8"))
        # Primitives JSON (null, [], …) ist KEIN Dict: ohne die isinstance-
        # Prüfung schlüge daten.get(…) mit AttributeError fehl, obwohl eine
        # kaputte Datei ausdrücklich ein „leerer Cache" sein soll (Bug 36).
        if not isinstance(daten, dict) or daten.get("version") != VERSION:
            return {}
        eintraege = daten.get("bindungen")
        return eintraege if isinstance(eintraege, dict) else {}
    except (OSError, ValueError, TypeError):
        return {}


def cache_speichern(eintraege: dict, pfad: Path | str | None = None) -> None:
    """Atomar schreiben, damit ein Abbruch mitten im Sync nichts zerstört."""
    from .config import atomic_write_text
    from .versions import _datei_sperre

    p = _pfad(pfad)
    try:
        with _datei_sperre(p):
            alt = cache_laden(pfad)
            alt.update({k: v for k, v in eintraege.items() if isinstance(v, dict)})
            atomic_write_text(p, json.dumps(
                {"version": VERSION, "bindungen": alt}, indent=2, sort_keys=True))
    except OSError:
        # Ohne Cache ist die Discovery nur teurer, nicht kaputt.
        pass


def _sicht_von(fach: dict, bindung: dict) -> dict:
    """Bringt Fach + Bindung auf genau die Felder, aus denen der Schlüssel
    entsteht.

    Der Umweg über ``config.fuer_quelle`` ist Absicht und nicht Kosmetik: Der
    Schlüssel wird aus einer Sicht berechnet, weil das die Form ist, die ein
    Quellen-Plugin beim Sync sieht. Würde der Fach-Weg anders rechnen als der
    Plugin-Weg, bekäme dieselbe Bindung zwei Schlüssel – der Sync schriebe in
    eine Leere und die App zeigte dauerhaft „nicht ermittelt".
    """
    # Immer über fuer_quelle, auch ohne fach["quellen"]: fehlt der Schlüssel,
    # vergibt quelle_bindung_id die Bindungs-Kennung "0" – genauso, wie die
    # Plugin-Sicht es tut. Vorher fiel _sicht_von auf das unveränderte Fach
    # zurück (ohne "bindung"), und ein Altbestand-Fach bekam einen anderen
    # Cache-Schlüssel als der Live-Sync desselben Faches (Bug 49).
    #
    # Ausnahme: Ist `fach` bereits die Plugin-Sicht (hat also schon eine
    # Bindungs-Kennung), liefern wir sie unverändert zurück. Ein zweiter Gang
    # durch fuer_quelle würde die Kennung neu aus dem "quellen"-Feld ableiten
    # – das Sichten hat aber kein solches Feld, und alle Kurs-IDs liefen auf
    # der Kennung "0" zusammen.
    if fach.get("bindung") is not None:
        return fach
    from .config import fuer_quelle

    sicht = fuer_quelle(fach, bindung)
    return sicht if sicht is not None else fach


def schluessel(fach: dict, bindung: dict) -> str:
    """Stabile Kennung **einer** Bindung.

    Bewusst nicht der Fachname: wird ein Fach umbenannt, ist es dieselbe
    Bindung, und die Ermittlung wäre umsonst neu. Umgekehrt sind zwei
    ILIAS-Kurse am selben Fach zwei verschiedene Schlüssel – deshalb die
    Kurs-ID und nicht die Position in der Liste.

    ``bindung`` darf leer sein, wenn ``fach`` selbst eine Sicht ist (siehe
    :func:`_sicht_von`) – genau das braucht ``beobachte``, weil ein Plugin
    beim Sync nur die Sicht bekommt.
    """
    sicht = _sicht_von(fach, bindung)
    roh = "|".join([
        str(sicht.get("quelle") or ""),
        str(sicht.get("kurs_id") if sicht.get("kurs_id") is not None
            else (sicht.get("fach_id") or sicht.get("id") or "")),
        str(sicht.get("link") or ""),
        str(sicht.get("bindung") or ""),
    ])
    return hashlib.sha1(roh.encode("utf-8")).hexdigest()[:16]


def _leer_stand(quelle: str, schluessel_: str, unterstuetzt: bool) -> dict:
    return {
        "quelle": str(quelle or ""),
        "schluessel": schluessel_,
        "endungen": None,
        "typen": [],
        "geprueft": 0.0,
        "fehler": None,
        "veraltet": False,
        "unterstuetzt": bool(unterstuetzt),
    }


def stand(fach: dict, bindung: dict, pfad: Path | str | None = None) -> dict:
    """Der gecachte Stand einer Bindung, ohne Netzzugriff.

    Ein nie ermittelter Eintrag kommt mit ``endungen: None`` zurück – das
    heißt „nicht ermittelt", nicht „keine Endungen".
    """
    k = schluessel(fach, bindung)
    roh = cache_laden(pfad).get(k)
    if not isinstance(roh, dict):
        from .quellen import kann_endungen_ermitteln

        return _leer_stand(bindung.get("quelle"),
                           k, kann_endungen_ermitteln(str(bindung.get("quelle"))))
    basis = _leer_stand(roh.get("quelle") or bindung.get("quelle"), k,
                        bool(roh.get("unterstuetzt")))
    basis.update({k2: v for k2, v in roh.items() if k2 != "version"})
    return basis


# --- Ermitteln ---------------------------------------------------------

def _opts_fuer_quelle(opts: dict | None, quelle: str) -> dict:
    """Die Aufruf-Optionen mit den Zugangsdaten **dieser** Quelle.

    ``opts["creds"]`` darf ein Paar oder ein Dict je Quelle sein. Der zweite
    Fall ist der normale: ein Lauf über alle Fächer hat mit mehreren Quellen zu
    tun, und ILIAS-Zugangsdaten dürfen niemals bei Nextcloud landen.

    ``no_browser`` ist hier **Vorgabe**, nicht Wahl: die Ermittlung läuft im
    Hintergrund einer App oder eines Syncs. Ein sichtbares Fenster, das sich
    der Nutzer erst suchen muss, wäre schlimmer als eine Zeile „nicht
    ermittelt" – und der Weg über die Schaltfläche „Neu ermitteln" bleibt offen.
    """
    opts = dict(opts or {})
    opts.setdefault("no_browser", True)
    creds = opts.get("creds")
    if isinstance(creds, dict):
        opts["creds"] = creds.get(quelle) or ("", "")
    return opts


def _ermittle_roh(fach_sicht: dict, opts: dict) -> list[str]:
    """Der Plugin-Hook. Wirft ErmittlungFehler, wenn es nicht klappt."""
    from .quellen import plugin

    mod = plugin(str(fach_sicht.get("quelle") or ""))
    hook = getattr(mod, "ermittle_endungen", None)
    if not callable(hook):
        raise ErmittlungFehler(
            f"{mod.QUELLE['label']} kann Endungen nicht ermitteln.")
    roh = hook(fach_sicht, opts)
    return list(roh or [])


def ermittle(fach: dict, bindung: dict, opts: dict | None = None,
             ttl: float = TTL_STD, refresh: bool = False,
             pfad: Path | str | None = None) -> dict:
    """Die Endungen einer Bindung – aus dem Cache oder frisch ermittelt.

    Wirft nie: ein Fehler landet als ``fehler`` im Ergebnis, damit ein
    discovery-Fehler nie einen Fach-Sync oder eine Oberfläche umhaut. Der
    letzte erfolgreiche Stand bleibt dabei erhalten und wird als ``veraltet``
    markiert.
    """
    from .quellen import kann_endungen_ermitteln

    quelle = str(bindung.get("quelle") or "")
    k = schluessel(fach, bindung)
    alt = stand(fach, bindung, pfad)

    if not kann_endungen_ermitteln(quelle):
        return _leer_stand(quelle, k, False)

    geprueft = float(alt.get("geprueft") or 0.0)
    frisch = geprueft > 0 and (time.time() - geprueft) < ttl
    # Ein **fehlgeschlagener** Versuch zählt nicht als frisch. Er wird wohl
    # deshalb gecacht, damit die Oberfläche den Grund zeigen kann („nicht
    # ermittelt: kein Login") statt eines Grundlosen „nicht ermittelt" – aber
    # er darf den nächsten Versuch nicht blockieren, sonst bliebe eine Quelle
    # nach einem Login-Fehler eine Woche lang stehen.
    if frisch and not refresh and not alt.get("fehler"):
        alt["veraltet"] = False
        return alt

    from .config import fuer_quelle

    sicht = fuer_quelle(fach, bindung) or {}
    try:
        endungen = normalisiere_endungen(
            _ermittle_roh(sicht, _opts_fuer_quelle(opts, quelle)))
    except Exception as e:  # noqa: BLE001
        # Ein defektes Plugin darf nicht den Aufrufer killen – die App zeigt
        # dann die globale Liste mit Hinweis. Der letzte erfolgreiche Stand
        # bleibt erhalten und wird als „veraltet" gemeldet, damit der Nutzer
        # sieht, dass das hier eine ältere Zahl ist.
        basis = dict(alt)
        basis.update({
            "quelle": quelle, "schluessel": k, "geprueft": time.time(),
            "fehler": _kurz(e), "veraltet": bool(alt.get("endungen")),
            "unterstuetzt": True,
        })
        cache_speichern({k: basis}, pfad)
        return basis

    eintrag = {
        "quelle": quelle,
        "schluessel": k,
        "endungen": endungen,
        "typen": typen_fuer(endungen),
        "geprueft": time.time(),
        "fehler": None,
        "veraltet": False,
        "unterstuetzt": True,
    }
    cache_speichern({k: eintrag}, pfad)
    return eintrag


def ermittle_alle(faecher: list[dict], opts: dict | None = None,
                  ttl: float = TTL_STD, nur_fehlende: bool = True,
                  refresh: bool = False,
                  pfad: Path | str | None = None) -> list[dict]:
    """Alle Bindungen aller Fächer prüfen; gibt einen Bericht zurück.

    ``nur_fehlende`` heißt: nur die Bindungen anfassen, deren Cache fehlt oder
    abgelaufen ist. Nach einem Sync ist das der **Rückfall**, nicht der
    Normalfall: Die Quellen-Plugins legen das, was sie beim Auflisten gesehen
    haben, selbst im Cache ab (``beobachte``), und eine frisch beobachtete
    Bindung wird hier übersprungen. Nur was ein Plugin nicht meldet – ein
    Quelltyp ohne Auflistung oder ein abgebrochener Lauf – wird ermittelt.
    ``refresh`` erzwingt dagegen für alles eine Neuermittlung und ist damit
    der teure Weg: er fragt die Quelle ein zweites Mal ab.
    """
    from .config import fach_quellen
    from .quellen import kann_endungen_ermitteln

    bericht: list[dict] = []
    for fach in faecher or []:
        for bindung in fach_quellen(fach):
            quelle = str(bindung.get("quelle") or "")
            if not kann_endungen_ermitteln(quelle):
                continue
            alt = stand(fach, bindung, pfad)
            geprueft = float(alt.get("geprueft") or 0.0)
            # Frisch **und** fehlerfrei: ein stehengebliebener Versuch wird
            # wiederholt, ein beobachteter oder ermittelter Stand nicht.
            if (nur_fehlende and not refresh and geprueft > 0
                    and not alt.get("fehler")
                    and (time.time() - geprueft) < ttl):
                continue
            eintrag = ermittle(fach, bindung, opts, ttl=ttl, refresh=refresh,
                               pfad=pfad)
            bericht.append({
                "fach": str(fach.get("name") or ""),
                "quelle": quelle,
                "endungen": eintrag.get("endungen"),
                "anzahl": len(eintrag.get("endungen") or []),
                "fehler": eintrag.get("fehler"),
            })
    return bericht


def _kurz(e: Exception) -> str:
    """Eine Fehlermeldung, die in der Oberfläche Platz hat."""
    text = str(e).strip() or e.__class__.__name__
    return text if len(text) <= 200 else text[:197] + "..."


# --- Aus dem Sync heraus beobachten -------------------------------------

def beobachte(fach_sicht: dict, endungen,
              pfad: Path | str | None = None) -> dict | None:
    """Übernimmt, was der Sync beim Auflisten dieser Bindung gesehen hat.

    Das ist der eigentliche Grund, warum die Ermittlung fast nichts kostet:
    Der Sync läuft die Auflistung der Quelle ohnehin ab – ILIAS-Kursbaum,
    ein PROPFIND aufs Share, die Linkliste der Seite. Was dabei an Namen
    auftaucht, ist genau das, wonach die Datei-Regeln fragen. Es wird also
    **nichts ein zweites Mal abgefragt** und nichts heruntergeladen.

    Gegenüber ``ermittle`` mit ``refresh=True`` ist das der einzige Weg, der
    wirklich nichts kostet: ``refresh`` würde die Quelle ein zweites Mal
    abfragen, also genau das, was hier vermieden werden soll.

    ``fach_sicht`` ist die Sicht, die das Plugin beim Sync ohnehin bekommt
    (``config.fuer_quelle``); der Cache-Schlüssel daraus ist derselbe wie im
    Fach-Bindungen-Weg, weil ``schluessel`` dieselben Felder liest.

    Eine leere Beobachtung ist ein Ergebnis, kein Fehler: „die Quelle hat
    nichts gefunden" wird als leere Liste gespeichert, damit die Oberfläche
    das von „nicht ermittelt" unterscheiden kann. Fehler werden bewusst
    geschluckt – die Auflistung darf nie an einem Nebenprodukt scheitern.
    """
    sicht = fach_sicht or {}
    quelle = str(sicht.get("quelle") or "")
    if not quelle:
        return None
    k = schluessel(sicht, {})
    norm = normalisiere_endungen(endungen)
    eintrag = {
        "quelle": quelle,
        "schluessel": k,
        "endungen": norm,
        "typen": typen_fuer(norm),
        "geprueft": time.time(),
        "fehler": None,
        "veraltet": False,
        "unterstuetzt": True,
    }
    cache_speichern({k: eintrag}, pfad)
    return eintrag


def beobachte_namen(fach_sicht: dict, namen,
                    pfad: Path | str | None = None) -> dict | None:
    """Wie :func:`beobachte`, nimmt aber Datei**namen** statt Endungen.

    Der übliche Fall in einem Plugin: die Auflistung liefert Pfade oder
    Dateinamen, und das Erkennen der Endung ist Sache dieser einen Stelle –
    sonst müssten vier Plugins `.tar.gz` und Query-Strings selbst richtig
    machen.
    """
    return beobachte(fach_sicht, [endung_aus_name(n) for n in namen or []],
                     pfad)


__all__ = [
    "CACHE_DATEI", "ErmittlungFehler", "TTL_STD", "beobachte", "beobachte_namen",
    "cache_laden", "cache_speichern", "ermittle", "ermittle_alle", "schluessel",
    "stand",
]
