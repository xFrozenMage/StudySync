"""Dateityp-Erkennung und unterstützte Formate.

Erweitert StudySync über reine PDFs hinaus auf alle üblichen universitären
Dateitypen (Folien, Übungen, Quellcode, Archive, Notizen).
"""
from __future__ import annotations

from pathlib import Path

# Unterstützte Endungen (inklusive führendem Punkt, kleingeschrieben)
SUPPORTED_EXTENSIONS = {
    # Dokumente & Präsentationen
    ".pdf", ".pptx", ".ppt", ".docx", ".doc", ".xlsx", ".xls",
    ".odt", ".odp", ".ods", ".key", ".pages", ".numbers",
    # Archive & Bundles (Starter Code, Datensätze)
    ".zip", ".tar.gz", ".tgz", ".gz", ".7z", ".rar", ".bz2",
    # Code & Notebooks
    ".py", ".ipynb", ".cpp", ".c", ".cc", ".cxx", ".h", ".hpp",
    ".java", ".rs", ".go", ".sh", ".r", ".m", ".sql", ".tex", ".bib",
    # Daten & Text
    ".txt", ".csv", ".tsv", ".json", ".xml", ".yaml", ".yml", ".md",
    # Abbildungen / Diagramme
    ".png", ".jpg", ".jpeg", ".svg", ".gif",
}

# Medienformate: nie herunterladen. Video/Audio ist genau der Fall, in dem
# ein nachträglicher Skip den Download nicht mehr einspart, sondern nur
# die Ausgabe verzögert – der volle Transfer ist da schon gelaufen.
MEDIA_EXTENSIONS = {
    ".mp4", ".m4v", ".mov", ".avi", ".mkv", ".webm", ".flv", ".wmv",
    ".mpg", ".mpeg", ".3gp", ".ogv", ".mts", ".m2ts",
    ".mp3", ".m4a", ".wav", ".aac", ".flac", ".ogg", ".opus", ".wma",
}

MEDIA_MIME_PREFIXES = ("video/", "audio/")


def is_media_file(name_or_path: str | Path, content_type: str = "") -> bool:
    """True, wenn die Datei mit hoher Wahrscheinlichkeit Audio/Video ist.

    Wird VOR dem Download geprüft, damit ein nicht unterstütztes Format
    übersprungen wird, ohne es vorher vollständig zu übertragen. Genau
    andersherum lief es früher: der Skip kam erst nach dem GET.
    """
    s = str(name_or_path).strip().lower()
    if Path(s).suffix in MEDIA_EXTENSIONS:
        return True
    ct = (content_type or "").split(";")[0].strip().lower()
    return ct.startswith(MEDIA_MIME_PREFIXES)


# Zuordnung bekannter MIME-Types zu Dateiendungen
MIME_TO_EXTENSION = {
    "application/pdf": ".pdf",
    "application/zip": ".zip",
    "application/x-zip-compressed": ".zip",
    "application/x-tar": ".tar.gz",
    "application/gzip": ".gz",
    "application/x-gzip": ".gz",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation": ".pptx",
    "application/vnd.ms-powerpoint": ".ppt",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document": ".docx",
    "application/msword": ".doc",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": ".xlsx",
    "application/vnd.ms-excel": ".xls",
    "text/plain": ".txt",
    "text/csv": ".csv",
    "application/json": ".json",
    "application/x-ipynb+json": ".ipynb",
}


def get_supported_extension(name_or_path: str | Path) -> str:
    """Ermittelt die unterstützte Dateiendung (z.B. '.tar.gz' oder '.pdf').

    Gibt einen leeren String zurück, falls keine unterstützte Endung vorliegt.
    """
    s = str(name_or_path).strip().lower()
    if s.endswith(".tar.gz"):
        return ".tar.gz"
    suffix = Path(s).suffix
    if suffix in SUPPORTED_EXTENSIONS:
        return suffix
    return ""


def is_supported_file(name_or_path: str | Path) -> bool:
    """True, wenn der Dateiname oder Pfad eine unterstützte Endung hat."""
    return bool(get_supported_extension(name_or_path))


def endung_aus_name(name_or_url: str | Path) -> str:
    """Die Endung, die in einem Dateinamen, Pfad oder Download-Link steht.

    Für die Endungs-Ermittlung – bewusst **nicht** ``is_supported_file``:
    dort zählt auch eine Endung, die der Sync gar nicht laden kann. Ein
    Nextcloud-Share mit einem ``.mp4`` muss das anzeigen, sonst kann der
    Nutzer die Datei nicht bewusst einschalten.

    Gegenüber ``Path(...).suffix`` zwei Unterschiede, beide nötig:

    * ``.tar.gz`` bleibt ganz. ``Path`` liefert ``.gz`` – eine Auswahl, die auf
      ``.gz`` zeigt, würde aber auch ``Blatt.tar.gz`` durchlassen.
    * Query-Strings und Fragmente fallen weg. ILIAS verlinkt Dateien als
      ``…/Blatt.pdf?download=1``; ohne das Abschneiden wäre die Endung ``.pdf?download=1``.

    Eine Datei ganz ohne Endung ergibt ``""`` – das ist „gibt es nicht",
    nicht „``.``".
    """
    s = str(name_or_url or "").strip().lower()
    s = s.split("#", 1)[0].split("?", 1)[0]
    name = s.rsplit("/", 1)[-1]
    if name.endswith(".tar.gz"):
        return ".tar.gz"
    return Path(name).suffix


def detect_magic_bytes(header: bytes) -> str | None:
    """Erkennt Dateitypen anhand der ersten Bytes (Magic Bytes)."""
    if not header:
        return None
    if header.startswith(b"%PDF"):
        return ".pdf"
    if header.startswith(b"PK\x03\x04"):
        return ".zip"
    if header.startswith(b"\x1f\x8b"):
        return ".gz"
    if header.startswith(b"7z\xbc\xaf\x27\x1c"):
        return ".7z"
    if header.startswith(b"Rar!\x1a\x07"):
        return ".rar"
    return None


# --- Dateiendungen für die Auswahl in der Oberfläche ------------------
#
# Die App zeigt die Endungen nach Typ sortiert an, damit ein langer Kurs
# (Rapper) nicht als flache Liste wirkt. Diese Gruppen sind die einzige
# Wahrheit über die Zuordnung Endung -> Typ; Python und Swift lesen beide
# dieselbe Liste aus `run.py quellen list --json`.

TYPEN = (
    "dokument", "text", "programmierung", "tabelle", "bild", "video",
    "audio", "archiv", "sonstiges",
)

# Geordnet nach Typ – die Reihenfolge hier ist die Reihenfolge in der App.
# `.tar.gz` steht bewusst bei den Archiven und wird auch dort erkannt.
ENDUNGEN_NACH_TYP: dict[str, tuple[str, ...]] = {
    "dokument": (".pdf", ".pptx", ".ppt", ".docx", ".doc", ".odt", ".odp",
                 ".key", ".pages", ".numbers", ".tex", ".bib"),
    "text": (".txt", ".md", ".rtf", ".log"),
    "programmierung": (".py", ".ipynb", ".cpp", ".c", ".cc", ".cxx", ".h",
                       ".hpp", ".java", ".rs", ".go", ".sh", ".r", ".m",
                       ".sql", ".js", ".ts", ".json", ".xml", ".yaml",
                       ".yml", ".html", ".css", ".swift", ".kt", ".lua"),
    "tabelle": (".csv", ".tsv", ".xlsx", ".xls", ".ods"),
    "bild": (".png", ".jpg", ".jpeg", ".svg", ".gif", ".bmp", ".tiff",
             ".webp", ".heic"),
    "video": (".mp4", ".m4v", ".mov", ".avi", ".mkv", ".webm", ".flv",
              ".wmv", ".mpg", ".mpeg", ".3gp", ".ogv", ".mts", ".m2ts"),
    "audio": (".mp3", ".m4a", ".wav", ".aac", ".flac", ".ogg", ".opus",
              ".wma"),
    "archiv": (".zip", ".tar.gz", ".tgz", ".gz", ".7z", ".rar", ".bz2",
               ".xz"),
    "sonstiges": (".epub", ".mobi", ".ics", ".vcf"),
}

_ALLE_ENDUNGEN: frozenset[str] = frozenset(
    e for gruppe in ENDUNGEN_NACH_TYP.values() for e in gruppe
)
# Endungen, die es in SUPPORTED_EXTENSIONS nicht gibt, aber die die App
# anbieten darf: sie werden vorher nie geladen, sondern erst jetzt freigegeben.
NUR_AUSWAHL = _ALLE_ENDUNGEN - SUPPORTED_EXTENSIONS

# Der Vorrat, den die Oberfläche zeigt: alle bekannten Endungen, absteigend
# nach Typ. Medien sind enthalten – sie sind genau die, die man aus Performance-
# Gründen normalerster abwählt, deshalb müssen sie wählbar sein.
AUSWAHL_ENDUNGEN: tuple[str, ...] = tuple(
    e for gruppe in ENDUNGEN_NACH_TYP.values() for e in gruppe
)


def endungen_nach_typ() -> list[dict]:
    """Die Auswahlliste für die Oberfläche als JSON: [{typ, endungen}].

    Sortiert nach der Reihenfolge in ``TYPEN`` – die App muss diese Reihenfolge
    nicht selbst kennen, sonst driftet sie beim nächsten Python-Update auseinander.
    """
    return [{"typ": typ, "endungen": list(ENDUNGEN_NACH_TYP.get(typ, ()))}
            for typ in TYPEN if ENDUNGEN_NACH_TYP.get(typ)]


def typen_fuer(endungen) -> list[dict]:
    """Eine beliebige Endungsmenge nach Typ gruppieren: [{typ, endungen}].

    Dieselbe Form wie ``endungen_nach_typ()``, nur für eine konkrete Liste –
    etwa die, die eine Quellen-Bindung tatsächlich anbietet. Die Reihenfolge
    der Typen bleibt die aus ``TYPEN``, damit ein Fenster mit drei Endungen
    genauso sortiert ist wie eines mit neunzig.

    Endungen, die keinem Typ zugeordnet sind (etwa ``.psb`` aus einer
    Discovery), landen unter „sonstiges" – sie zu verwerfen wäre stiller
    Datenverlust: der Nutzer soll wählen können, was die Quelle hergibt.
    """
    menge = set(normalisiere_endungen(endungen))
    if not menge:
        return []
    gruppen: list[dict] = []
    for typ in TYPEN:
        treffer = [e for e in ENDUNGEN_NACH_TYP.get(typ, ()) if e in menge]
        if treffer:
            gruppen.append({"typ": typ, "endungen": treffer})
    bekannt = {e for g in gruppen for e in g["endungen"]}
    unbekannt = sorted(menge - bekannt)
    if unbekannt:
        # Nur-unbekannte Mengen landen hier ohne bekannte Gruppe – vorher
        # verhinderte `if not gruppen: return []` genau das (Datenverlust:
        # die Endungen verschwanden still aus der Auswahl).
        sonstiges_gruppe = next((g for g in gruppen if g["typ"] == "sonstiges"), None)
        if sonstiges_gruppe:
            sonstiges_gruppe["endungen"].extend(unbekannt)
        else:
            gruppen.append({"typ": "sonstiges", "endungen": unbekannt})
    return gruppen


def typ_der_endung(endung: str) -> str:
    """Der Typ einer Endung; unbekannte Endungen ergeben "sonstiges"."""
    e = normalisiere_endung(endung)
    for typ, gruppe in ENDUNGEN_NACH_TYP.items():
        if e in gruppe:
            return typ
    return "sonstiges"


def normalisiere_endung(endung: str) -> str:
    """.PDF / pdf / .pdf -> .pdf. Mehrteilige Endungen bleiben ganz (.tar.gz)."""
    e = str(endung or "").strip().lower()
    if not e:
        return ""
    if not e.startswith("."):
        e = "." + e
    # .tar.gz ist eine Endung, aber Path.suffix liefert nur ".gz"
    if e.endswith(".tar.gz"):
        return ".tar.gz"
    return e


def normalisiere_endungen(endungen) -> list[str]:
    """Endungen bereinigen: kleinschreiben, Punkt ergänzen, Dubletten raus.

    Reihenfolge bleibt erhalten, weil die Oberfläche sie in der von hier
    gelieferten Reihenfolge anzeigt.
    """
    gut: list[str] = []
    gesehen: set[str] = set()
    for roh in endungen or []:
        e = normalisiere_endung(roh)
        if not e or e in gesehen:
            continue
        gesehen.add(e)
        gut.append(e)
    return gut


def erlaubte_endungen(erlaubt=None) -> set[str] | None:
    """Welche Endungen ein Download zulässt.

    ``None`` (Vorgabe) heißt: der Nutzer hat nichts gewählt – der Aufrufer
    entscheidet dann selbst über seinen Default (``is_supported_file`` bzw. die
    eigene Menge des Quellen-Plugins). Bewusst *kein* stiller Default hier:
    ein Feature darf das Verhalten vor den Datei-Regeln nicht verändern,
    sonst hätte der erste Sync nach dem Update plötzlich alle Videos mit.
    Eine leere Liste heißt: nichts herunterladen (die Quelle liefert dann
    nur noch Ordnerstruktur).
    """
    if erlaubt is None:
        return None
    gewaehlt = set(normalisiere_endungen(erlaubt))
    # Unbekannte Endungen durchlassen statt still zu verwerfen: sie sind
    # entweder ein Tippfehler oder eine neue Sorte Datei, die SUPPORTED_
    # EXTENSIONS noch nicht kennt – beides soll der Nutzer entscheiden, nicht
    # eine stille Filterregel.
    return gewaehlt


def endung_erlaubt(name: str, erlaubt=None) -> bool:
    """Darf genau diese Datei geladen werden?

    Ohne Auswahl gilt exakt ``is_supported_file``, also das Verhalten von vor
    den Datei-Regeln. Medien zählen bewusst nicht dazu: Videos und Audio waren
    vorher ausgeschlossen, und eine Vorauswahl, die von selbst welche
    mitnimmt, wäre eine Verhaltensänderung ohne Zutun des Nutzers.
    """
    if erlaubt is None:
        return is_supported_file(name)
    menge = erlaubte_endungen(erlaubt)
    # erlaubte_endungen liefert nur None, wenn erlaubt None ist – das ist
    # oben bereits ausgeschlossen, menge ist also immer eine Menge.
    name = str(name or "").lower()
    # Längere Endungen zuerst: bei ".tar.gz" muss ".gz" nicht gewinnen.
    for e in sorted(menge, key=len, reverse=True):
        if name.endswith(e):
            return True
    return False


# --- Stichwort-Ausschluss --------------------------------------------
#
# Dateien, die gar nicht erst geladen werden sollen. Getrennt von der
# Endungsauswahl, weil beides verschiedene Gründe hat: eine Endung schließt
# eine ganze Sorte aus, ein Stichwort nur einzelne Dateien (Lösung_03.pdf).

_AUSSCHUSS_TREFFER = "ausschluss"


def normalisiere_stichworte(stichworte) -> list[str]:
    """Stichworte bereinigen: kleinschreiben, Leerzeichen straffen, Dubletten raus."""
    gut: list[str] = []
    gesehen: set[str] = set()
    for roh in stichworte or []:
        w = " ".join(str(roh or "").strip().lower().split())
        if not w or w in gesehen:
            continue
        gesehen.add(w)
        gut.append(w)
    return gut


def stichwort_ausgeschlossen(text: str, stichworte) -> bool:
    """Trifft eines der Stichworte den Dateinamen (oder -pfad)?

    Verglichen wird case-insensitiv über den **ganzen** Pfad, nicht nur über
    den Dateinamen: "Loesungen" steht bei vielen Kursen im Ordnernamen.
    """
    ziel = " ".join(str(text or "").strip().lower().split())
    if not ziel:
        return False
    for w in normalisiere_stichworte(stichworte):
        if w in ziel:
            return True
    return False


def datei_ueberspringen(name: str, regeln: dict | None) -> str | None:
    """Darf die Datei geladen werden? None = ja, sonst ein kurzer Grund.

    Der Grund landet als `[überspringen]`-Zeile in der Sync-Ausgabe, damit
    sichtbar bleibt, warum eine Datei fehlt, die man sonst für vermisst hält.

    ``regeln`` ist die Bindungs-Regel einer Quelle:
      {"endungen": [...], "ausschluss_stichworte": [...], "include_stichworte": bool}
    """
    regeln = regeln or {}
    endungen = regeln.get("endungen")
    if endungen is not None and not endung_erlaubt(name, endungen):
        return f"Endung {get_supported_extension(name) or Path(name).suffix or '?'} nicht ausgewählt"

    ausschluss_stichworte = regeln.get("ausschluss_stichworte")
    include_stichworte = regeln.get("include_stichworte", False)

    name_match_ausgeschlossen = stichwort_ausgeschlossen(
        name, ausschluss_stichworte
    ) if ausschluss_stichworte else False

    if include_stichworte:
        if stichwort_ausgeschlossen(name, ausschluss_stichworte):
            return None
        return "Stichwort-Ausschluss"

    if name_match_ausgeschlossen:
        return "Stichwort-Ausschluss"
    return None
