# Eine neue Quelle hinzufügen

Jede Quelle (ILIAS, DaphneTF, Nextcloud, Website) ist **genau eine Python-Datei**
unter `iliascore/quellen/`. Die App kennt keine Quellen hart verdrahtet – sie
liest die Liste zur Laufzeit aus dem Backend. Eine neue Quelle braucht deshalb
**keine Änderung an `run.py`, `config.py` oder am Swift-Code und keinen
App-Rebuild.**

Der vollständige Vertrag steht im Docstring von
[`iliascore/quellen/__init__.py`](iliascore/quellen/__init__.py). Eine
Übersicht der Architektur gibt [architektur.md](architektur.md).

## 1. Datei anlegen

```sh
cp iliascore/quellen/website.py iliascore/quellen/moodle.py   # Vorlage
```

Der Dateiname muss der Kennung entsprechen, die du in `config.json` als
`"quelle"` speicherst (`iliascore/quellen/nextcloud.py` nutzt z. B. `"web"` –
die Kennung darf vom Dateinamen abweichen, die alten Kennungen bleiben so
erhalten).

## 2. Pflichtbestandteile

```python
QUELLE = {
    "quelle":      "moodle",              # eindeutig, == Kennung in config.json
    "label":       "Moodle",              # Anzeigename in der App
    "symbol":      "graduationcap.fill",  # SF-Symbol (SwiftUI)
    "farbe":       "orange",              # blue | indigo | teal | orange | purple | green | red
    "reihenfolge": 5,                     # Sortierung in der App
    "auth":        "form_login",          # keine | form_login | browser_login
    "oeffentlicher_zugriff": True,        # geht es ohne Anmeldung (auch nur teilweise)?
    "felder": [
        {"typ": "name", "platzhalter": "z. B. Algorithmentheorie"},
        {"typ": "link", "platzhalter": "https://moodle.uni-freiburg.de/c/1"},
    ],
    "faehigkeiten": ["download"],          # download | kursliste
}

def is_supported(text: str) -> bool:
    """Wird benutzt, um einen eingefügten Link automatisch zuzuordnen."""
    return "moodle.uni-freiburg.de" in (text or "")
```

**Felder für das Formular** (`"typ"`):

| Typ | Bedeutung |
|---|---|
| `name` | Anzeigename des Faches (Pflicht) |
| `link` | URL, wird per `is_supported` geprüft |
| `kursliste` | Auswahl aus `list_eintraege()` statt Freitextfeld |
| `passwort` | optionales Feld, nur bei `auth != "keine"` sinnvoll |

`"oeffentlicher_zugriff"` beantwortet die Frage, die nur die Quelle kennen kann:
Kommt der Nutzer ohne Anmeldung überhaupt noch zu Dateien? `False` heißt, die
ganze Quelle ist ohne Login dicht (ILIAS), `True` heißt, öffentlich geht und nur
geschützte Dateien fehlen (DaphneTF). Die App formuliert ihre Hinweise danach.

## 3. Dateien holen

Einfache Quellen reichen **eine** Funktion:

```python
def sync_fach(fach, target_root, on_file=None, pw=None) -> int:
    """Ein Fach, keine eigene Sitzung. Gibt die Anzahl Dateien zurück."""
```

Quellen, die eine eigene Sitzung brauchen oder mehrere Fächer in einem Aufruf
verarbeiten (ILIAS, DaphneTF), nehmen `sync_alle`:

```python
def sync_alle(faecher, cfg, opts) -> bool:
    """Alle Fächer der Quelle in einem Aufruf. True = kein Fehler."""
```

`opts` enthält `creds` (Benutzer, Passwort), `pw` (Playwright oder `None`),
`on_file` (Callback oder `None`) und `no_browser` (bool). `opts["creds"]` kommt
aus dem Apple-Schlüsselbund über stdin – **nie** als Kommandozeilenargument.
Gibt es in `opts` kein `no_browser`, poppt kein Browser auf, wenn etwas fehlt:
Die Quelle meldet sich mit einer lesbaren Meldung und lässt die übrigen Quellen
weiterlaufen.

Optional und nur wo die Fähigkeiten es verlangen:

```python
def list_eintraege(creds=None) -> list[dict]:   # für "kursliste"
def pruefe_login(creds) -> tuple[bool, str]:     # für auth != "keine" (Button "Verbindung testen")
```

## 4. Prüfen

```sh
./venv/bin/python run.py quellen list            # Liste + Vertragsfehler
./venv/bin/python run.py quellen list --json     # genau das, was die App liest
./venv/bin/python -m pytest tests -q             # Vertragstests
```

Fehlt ein Pflichtschlüssel oder ist ein Wert unbekannt, meldet die Registry das
als **Fehler der Quelle** (`fehler` in der JSON-Ausgabe, sichtbar in der App) –
statt sie zu überspringen.

## 5. App neu starten

Danach genügt ein Neustart der App: Sie liest die Registry beim Start und beim
Öffnen der Einstellungen neu ein. Es ist **kein Build und keine Installation**
nötig, weil die App `run.py` und `iliascore/` aus dem Projektordner verwendet.

## Was noch Swift-Arbeit braucht

Für eine Standardquelle: **nichts**. Nur wenn du über den Vertrag hinauswillst:

| Wunsch | Aufwand |
|---|---|
| eigener Feldtyp im Formular (z. B. Semester, Dozent) | `QuellenEintrag.Feld.Typ` + Formular in `FachHinzufuegenView` |
| neue Auth-Art | `auth` in `_AUTH_ARTEN`, Sitzungsaufbau, Keychain-Zuordnung |
