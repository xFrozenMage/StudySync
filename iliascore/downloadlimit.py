"""Obergrenze für einzelne Downloads.

Ein ILIAS-Kurs lädt nicht Blatt für Blatt, sondern als ZIP – und ein ZIP eines
ganzen Semesters kommt leicht über 15 MB. Solche Dateien kosten Minuten
Downloadzeit, belegen Platz und werden danach selten gebraucht: Das Übungsblatt
daraus liegt einzeln ohnehin im Ordner.

Deshalb gilt eine Grenze, und zwar an zwei Stellen:

* **Vorher.** Steht die Größe im ``Content-Length``, wird gar nicht erst
  angefangen. Das ist der Normalfall, und genau das ist „gar nicht ganz
  abfragen".
* **Währenddessen.** Server ohne ``Content-Length`` (Chunked Transfer) liefern
  erst beim Lesen. Dann wird nach :func:`MAX_DOWNLOAD_BYTES` abgebrochen; der
  unvollständige Rest wird nicht geschrieben, also entsteht erst gar keine
  Datei.

Der Abbruch ist kein Fehler: `ZuGrossError` ist eine eigene Ausnahme, damit
Aufrufer sie als „übersprungen" melden und nicht als gescheitert. Nichts wird
angelegt, nichts protokolliert, nichts auf später verschoben.

Die Grenze ist eine Modulkonstante und keine Magic Number im Aufrufer: wer sie
anheben will, ändert hier eine Zeile – oder setzt ``STUDYSYNC_MAX_DOWNLOAD_MB``.
"""

from __future__ import annotations

import math
import os

#: Grenze für eine einzelne Datei. Alles darüber wird nicht geladen.
MAX_DOWNLOAD_BYTES: int = 15 * 1024 * 1024

#: Obergrenze für Verzeichnis- und Seitenantworten (PROPFIND, Kurslisten,
#: HTML-Seiten). Kein Download, aber ebenso unbegrenzt lesbar: Eine einzige
#: kaputte oder absurde Antwort darf den Speicher nicht leerfressen. Deutlich
#: über dem, was je eine echte Liste braucht – 20 MB Text sind etwa eine
#: Million Einträge.
LISTUNG_MAX_BYTES: int = 20 * 1024 * 1024

_ENV = "STUDYSYNC_MAX_DOWNLOAD_MB"

#: Blockgröße beim Lesen. Groß genug, dass der Socket nicht für jedes Stück
#: eine Systemcall-Kette bekommt, klein genug, dass der Abbruch schnell greift.
_CHUNK = 256 * 1024


class ZuGrossError(Exception):
    """Die Datei ist größer als die Download-Grenze.

    `groesse` ist die Zahl der Bytes, die der Server *mindestens* zugesagt hat
    bzw. die schon gelesen wurden – für die Meldung wichtig, weil beim
    Abbruch während des Lesens der Endstand unbekannt ist.
    """

    def __init__(self, groesse: int, grenze: int = MAX_DOWNLOAD_BYTES):
        self.groesse = int(groesse)
        self.grenze = int(grenze)
        super().__init__(
            f"{self.groesse / (1024 * 1024):.0f} MB überschreitet die Grenze "
            f"von {self.grenze / (1024 * 1024):.0f} MB")


def grenze() -> int:
    """Die Grenze dieses Laufs – aus der Umgebung, sonst der Standardwert."""
    roh = os.environ.get(_ENV, "").strip()
    if not roh:
        return MAX_DOWNLOAD_BYTES
    try:
        mb = float(roh)
    except ValueError:
        return MAX_DOWNLOAD_BYTES
    if not math.isfinite(mb) or mb <= 0:
        return MAX_DOWNLOAD_BYTES
    zaehler, nenner = mb.as_integer_ratio()
    return max(1, (zaehler * 1024 * 1024) // nenner)


def ist_zu_gross(groesse, grenze_bytes: int | None = None) -> bool:
    """Überschreitet eine *bekannte* Größe die Grenze?

    Eine unbekannte Größe (0 oder None – etwa bei Chunked Transfer) zählt
    nicht als zu groß: das entscheidet dann der Abbruch beim Lesen.
    """
    grenze_bytes = grenze_bytes if grenze_bytes is not None else grenze()
    if not grenze_bytes:
        return False
    try:
        groesse = int(groesse or 0)
    except (TypeError, ValueError):
        return False
    return 0 < groesse > grenze_bytes


class AbgebrochenError(Exception):
    """Der Aufrufer hat den Download abgebrochen (nicht das Netz versagt).

    Kommt vor, wenn ein anderer Teil des Programms den Vorgang nicht mehr
    braucht – etwa nach einem Timeout in der Warteschlange. Ohne dieses
    Signal läuft der Thread bis zum Ende des Körpers weiter, obwohl niemand
    sein Ergebnis mehr liest.
    """


def lies_mit_grenze(resp, grenze_bytes: int | None = None, stopp=None):
    """Liest einen Response-Body und bricht bei der Grenze ab.

    Gibt die vollständigen Bytes zurück oder wirft :class:`ZuGrossError`.
    Beides entscheidet sich vor dem Schreiben – ein zu großer Download hinterlässt
    deshalb keine halbe Datei.

    ``stopp`` ist ein `threading.Event` (oder alles mit ``is_set()``): Es wird
    vor jedem Chunk geprüft, der Thread verlässt die Schleife also spätestens
    nach der laufenden Übertragung und nicht erst nach dem gesamten Body.
    """
    grenze_bytes = grenze_bytes if grenze_bytes is not None else grenze()
    # Was der Server zusagt, wird geglaubt, wenn es die Grenze übersteigt: dann
    # muss man kein Byte lesen, um das zu entscheiden.
    angekündigt = _content_length(resp)
    if ist_zu_gross(angekündigt, grenze_bytes):
        raise ZuGrossError(angekündigt, grenze_bytes)

    teile: list[bytes] = []
    gelesen = 0
    while True:
        if stopp is not None and stopp.is_set():
            raise AbgebrochenError()
        stueck = resp.read(_CHUNK)
        if not stueck:
            break
        gelesen += len(stueck)
        if ist_zu_gross(gelesen, grenze_bytes):
            raise ZuGrossError(gelesen, grenze_bytes)
        teile.append(stueck)
    if angekündigt > 0 and gelesen != angekündigt:
        raise OSError(f"Unvollständige Antwort: {gelesen} von {angekündigt} Bytes")
    return b"".join(teile)


def lies_listung(resp) -> bytes:
    """Body einer Seiten- oder Verzeichnisantwort mit harter Obergrenze.

    Gleiche Entscheidung wie bei Downloads, aber mit
    :data:`LISTUNG_MAX_BYTES`: zu groß ist kein Netzwerkfehler, sondern ein
    schlicht unbrauchbares Dokument. :class:`ZuGrossError` wird bewusst
    durchgereicht – wer eine Seite nicht lesen kann, soll das sagen und nicht
    raten.
    """
    return lies_mit_grenze(resp, LISTUNG_MAX_BYTES)


def _content_length(resp) -> int:
    roh = ""
    try:
        roh = resp.headers.get("Content-Length", "") or ""
    except Exception:  # noqa: BLE001 - Header fehlen dürfen nie einen Absturz kosten
        return 0
    try:
        return max(0, int(str(roh).strip()))
    except (TypeError, ValueError):
        return 0