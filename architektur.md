# StudySync – Architektur

**Zweck dieses Dokuments:** Es richtet sich an KI-Agenten (und Menschen), die an
diesem Projekt weiterbauen. Es beschreibt, *wo die Wahrheit über ein Thema
liegt*, *welche Invarianten* man nicht brechen darf und *wie man vorgeht*, wenn
man etwas ändern will.

**Sprache:** Bezeichner, Kommentare, Docstrings, Testnamen und Commit-Betreffer
sind **Deutsch**. Fachbegriffe, die der Nutzer in der UI sieht (`Folien`,
`Uebungen`, `Woche 01`), sind deutsche Literale und dürfen nicht übersetzt werden.

*Commit-Stil:* `typ(bereich): deutscher Betreff` – z. B. `feat(quellen): …`,
`fix(versions): …`, `refactor(fachordner): …`. Der Betreff wird in
`AppUpdate.swift` als Update-Meldung angezeigt und muss als Satz lesbar sein.

**Stand:** 2026-10-01. Python 8 321 Zeilen in Produktion (`iliascore/` 5 514 –
davon `iliascore/quellen/` 1 696 –, `run.py` 2 490, `autosync.py` 317), dazu
4 634 Zeilen Tests. Swift 14 700 Zeilen in 36 Dateien, 306 Tests.

### Wie dieses Dokument verankert ist

**Es nennt keine Zeilennummern.** Statt `run.py:1031` steht `run.py: cmd_sync`.
Zeilennummern veralten bei jeder Änderung – eine ganze erste Fassung dieses
Dokuments war nach einem Tag zu rund einem Drittel falsch, und niemand merkte
es. Ein Symbolname ist über `grep -n` in zwei Sekunden aufgelöst und bleibt
stabil.

Wo dieses Dokument trotzdem genauer wird, nennt es die **Reihenfolge im Code**
(„Schritt 1 → 2 → 3") oder das **Format einer Zeile**, weil dort das
Protokoll hängt, nicht die Position.

**Beim Erweitern:** Wenn du eine Fähigkeit hinzufügst, die hier noch nicht
steht, ergänze §0 (Navigations-Tabelle). Das Dokument soll eine Liste von
Aufgaben sein, keine Bestandsaufnahme.

---

## 0. Schnellnavigation

**Was will ich ändern?** Diese Tabelle ist der wichtigste Teil des Dokuments.

| Aufgabe | Erst lesen | Dann anfassen |
|---|---|---|
| Neue **Download-Quelle** (Plattform) | §5 | `iliascore/quellen/<name>.py` anlegen. Für eine Standardquelle **null** Swift-Zeilen. |
| Neues **Feld an einer Quelle** (z. B. Semester-Auswahl) | §5.2 | `QUELLE["felder"]` in der Quelle, `_FELD_TYPEN` prüfen, `Feld.Typ` in `QuellenModell.swift`, Darstellung in `FachHinzufuegenView.swift`. |
| Quelle **vom ILIAS-Login lösen** (Formularlogin o. ä.) | §5.2, §13 | `auth` in `QUELLE` setzen, `pruefe_login` implementieren. |
| **Oberfläche** ändern (Fenster, Panels, Dialoge) | §9 | Datei in `app/Sources/StudySync/`. Zustand nach `AppModel` oder eigenes `ObservableObject`, **nie** in die View. |
| Dialog **„Fach hinzufügen“** | §9.4 | `FachHinzufuegenView.swift`, Zustand in `AppModel.addFach`. |
| **Termin-Erkennung** (Abgabedatum aus PDF) | §8 | `TerminExtraktor.swift`, optional `KiTerminExtraktor.swift`. Reine Swift-Logik, kein Python. |
| **Sync-Verhalten** (was geladen wird) | §1.3, §7 | `run.py: cmd_sync` → `iliascore/quellen/`. |
| **ILIAS-Navigation beschleunigen** | `iliascore/navigationcache.py`, `run.py: _sammle_eintraege`. Endgültige Ordner-URL nach ILIAS-Weiterleitung merken. Pro Ordner frisch per HTTP prüfen; bei identischer, zuvor gegen das Browser-DOM verifizierter Liste Seitenaufbau sparen. Änderungen, leere/dynamische Listen und Fehler fallen auf Browsernavigation zurück. Nach 30 Tagen neu verifizieren (auch wöchentliche Syncs profitieren). Cache atomar pro URL in `.navigation_cache/`, überschreibbar mit `STUDYSYNC_NAVIGATION_CACHE_DIR`; keine Cookies/Passwörter. Server-Drosselung/Retry-After gilt auch für den Schnellweg. |
| **ILIAS-Kursübersicht / langsamer Sync-Start** | `run.py: MEIN_BEREICH_URL` zeigt auf `ilMembershipOverviewGUI`; der alte PersonalDesktop-Endpunkt liefert 404. `get_courses` liest alle Titelvarianten in einem DOM-Pass, ohne Timeouts pro Kurs, mit Fallback für klassische Kurs-/Gruppenlinks. |
| **Ordnerstruktur / Ablage** ändern | §3.2, §13 | `iliascore/organize.py` – **Achtung `ist_fachordner`**, siehe §4.1. |
| **Klassifizierung** (Folie/Übung/Sonstiges) | §3.1 | `iliascore/classify.py`, `weekdetect.py`. Reihenfolge: Ausschluss schlägt immer. |
| **Auto-Sync** (Zeitplan, Backoff, Login-Item) | §7 | `AppModel.swift` (`startAutoTimer`, `pruefeAutomatik`). `autosync.py` ist die CLI-Variante. |
| **Abgabe-Upload** (Plattformwechsel) | §12.2 | Die offene Baustelle: Fähigkeit `abgabe` ist deklariert, hat aber keinen Hook. |
| **Altklausuren / KlaDaBa** | §12.4 | `iliascore/fachschaft_db.py` (1 410 Zeilen, nicht modular), `AltklausurenPanel.swift`. |
| **Selbstupdate** | §10.3 | `AppUpdate.swift`, `build_app.sh`. |
| **Neues stdout-Kommando** | §6 | `run.py: main` (argparse) + Parser in `EngineClient.swift`. Beide Seiten, sonst sieht die App nichts. |
| **Neues `config.json`-Feld am Fach** | §3.1, §6.4 | `Models.swift` (tolerant dekodieren!), `iliascore/config.py`, ggf. `run.py: cmd_fach`. |
| **Neue Zustandsdatei** | §3.3 | `atomic_write_text` benutzen, Pfad über `STUDYSYNC_*` überschreibbar. |
| **Benachrichtigung / Erinnerung** | §8.2 | `Benachrichtigung.swift`, `ErinnerungenStore.swift`. |
| **Drag & Drop** | §9.5 | `DropFlow.swift` – Zustandsmaschine, nicht ad hoc erweitern. |
| **Tests** | §11 | Bestehende Datei erweitern statt neue anlegen. |

### Wo die Wahrheit über ein Thema liegt

Wenn zwei Dateien dasselbe aussagen, ist eine davon falsch. Diese Tabelle nennt
die maßgebliche.

| Thema | Wahrheit | Die andere Stelle … |
|---|---|---|
| Welche Quellen es gibt | `iliascore/quellen/__init__.py` (Discovery) | `QuellenModell.swift: Quellen.offline` ist nur der Rückfall, wenn `quellen list` nicht antwortet – **dupliziert alle vier `QUELLE`-Dicts** und muss von Hand mitgepflegt werden. |
| Wohin eine Datei gehört | `iliascore/organize.py` | `Models.swift: zielordner(pfad:standard:)` bildet **nur den Fachordner** ab. Beide müssen denselben Pfad nennen. |
| Wer eine Datei besitzt | `iliascore/versions.py` | `iliascore/manifest.py` liest nur. Nie umgekehrt. |
| Fach-Definition | `iliascore/config.py` | `run.py: load_config`/`save_config` ist ein **Duplikat ohne Env-Override**. Siehe §4.6. |
| Was die App von `run.py` liest | `run.py` (Emittenten) + `EngineClient.swift` (Konsumenten) | Beides muss geändert werden. Das stdout-Protokoll ist der Vertrag, siehe §6. |

---

## 1. Was ist das?

Eine macOS-App (SwiftUI), die Materialien aus Lernplattformen (ILIAS, DaphneTF,
Nextcloud, beliebige Websites) und aus der Fachschaft-Klausurdatenbank in eine
feste, klassifizierte Ordnerstruktur synchronisiert – inklusive Versionierung,
Klausur-Archiv und Übungsblatt-Abgabe.

Der **Abruf** ist ein dünner SwiftUI-Wrapper: Die App startet `run.py` als
Subprozess und parst dessen stdout. **Alles andere passiert lokal in Swift** –
und das ist der größere Teil des Codes (14 700 Swift- gegen 8 321 Python-Zeilen):

| Verantwortung | Ort | Technik |
|---|---|---|
| PDF-Volltext für Suche, Termine, Vorschau, Diff | `SuchService.swift`, `TerminExtraktor.swift` (`pdfText`), `Timeline.swift` (`scan`), `DateiDiffView.swift` | PDFKit, offline |
| Abgabetermin-Erkennung | `TerminExtraktor.swift`, `KiTerminExtraktor.swift` | Regex → Foundation Models |
| Erinnerungen in der Erinnerungen-App | `ErinnerungenStore.swift` | EventKit |
| Benachrichtigungen | `Benachrichtigung.swift` | UserNotifications + AppleScript-Fallback |
| Zugangsdaten | `Schluesselbund.swift` | Security, Konto `quellen.<quelle>.<benutzer>` |
| Automatischer Sync | `AppModel.swift` (`startAutoTimer`), `AppEinstellungen.swift` (`stellSicherLoginItem`) | 30-s-`Timer` + `SMAppService`-Login-Item |
| Drag & Drop auf das Status-Item | `DropFlow.swift` | `NSView`-Overlay + Popover-Zustandsmaschine |
| Selbstupdate inkl. Rollback | `AppUpdate.swift` | `git fetch`/`pull` + `build_app.sh` + `reset --hard` |

### 1.1 Die Trennung

**Download, Klassifizierung, Versionierung und Abgabe-Upload sind Python.**
**Termin-Erkennung, Erinnerungen, Oberfläche, Einstellungen und Update sind
Swift.** `run.py` kennt kein PDFKit – es prüft PDFs nur über Magic Bytes
(`iliascore/filetypes.py`).

Es gibt **keinen Webserver und keine HTTP-Routen**. Das „API"-Format ist das
**stdout-Protokoll** plus **argparse-Subkommandos**. (`run.py: cmd_daphne` ist
*DaphneTF*, eine Kursquelle – nicht der ASGI-Server.) `socket` wird nur für
einen TCP-Erreichbarkeitstest benutzt.

Es gibt **kein HTML-Rendering in Python**. Die GUI ist SwiftUI. HTML wird nur
*gelesen*, per Regex über `href`-Attribute – kein DOM-Parser.

```
┌──────────────────────────────┐        stdout-Text / JSON / NDJSON
│  macOS App (SwiftUI)         │  ◄──────────────────────────────  ┐
│  app/Sources/StudySync/*.swift│                                     │
│  36 Dateien · Zustand: AppModel│                                     │
└──────────────────────────────┘                                     │
               │ Process + stdin (JSON-Zugangsdaten)                    │
               ▼                                                         │
┌──────────────────────────────────────────────────┐   ┌─────────────────┐
│  run.py  – CLI / Orchestrierung                   │──►│  iliascore/     │
│  argparse + cmd_* + stdout-Protokoll             │   │  Domänenlogik   │
└──────────────────────────────────────────────────┘   │  + Plugin-Host  │
                       ▲                                 └─────────────────┘
          ┌────────────┼────────────┐                              ▲
          │            │            │                              │
    ┌─────┴─────┐ ┌────┴─────┐ ┌────┴──────────┐          ┌────────┴────────┐
    │ iliascore │ │          │ │ autosync.py   │          │ iliascore/      │
    │ /quellen/ │ │  (Swift  │ │ (Plan-Slots,  │          │ quellen/*.py    │
    │ *.py      │ │  App,    │ │  Backoff,     │          │ 4 Plugin-Dateien│
    │ 4 Plugins │ │  Timer)  │ │  CLI-One-Shot)│          │ je 1 Plattform  │
    └───────────┘ └──────────┘ └───────────────┘          └────────────────┘
      Quellen-Plugins (Capability: download)              ziel-Erweiterung
```

Der Sync-Scheduler sitzt in der **App** (Swift-Timer), nicht in `autosync.py`
– siehe §7.

### 1.2 Reihenfolge des Downloads (ILIAS)

```
iliascore/quellen/ilias.py: sync_alle
  └─ run.ensure_logged_in(pw, …)            run.py
       1. session.json wiederverwenden
       2. try_auto_login (Shibboleth)
       3. sichtbarer Browser, 30-Min-Timeout
       4. sonst AutoLoginFehler
  └─ run.get_courses(page)                   run.py
       parst .il-item, Fallback a[href*='_crs_']
  └─ je Fach: run.download_course_sorted     run.py
       ├─ organize.Sorter(fach, target_root)
       └─ run.download_item_recursive        run.py
            Phase 1: EIN DOM-Durchlauf        (`.il_ContainerItemTitle`)
            Phase 2: je Datei ein Thread, 60-s-Hart-Timeout
            Phase 3: in Ordner rekursieren, Tiefengrenze 20
  └─ opportunistischer Abgabe-Scan
```

### 1.3 Der Normalfall: `run.py sync --faechtner`

```
run.py: main
  ├─ sys.stdout.reconfigure(line_buffering=True)   ← Pflicht! ohne das
  │                                                 erscheint Fortschritt
  │                                                 erst beim Prozessende
  ├─ argparse-Baum (13 Top-Level-Kommandos, 46 inkl. aller Unterbefehle)
  └─ Dispatch: quellen/fach/daphne/altklausuren/abgabe/autosync/sortieren
       laufen OHNE Playwright-Browser; nur login/list/kurse/inspect/select
       starten sync_playwright()

run.py: cmd_sync(pw, faechtner=True)
  ├─ Fächer nach --fach-id filtern
  ├─ nach Quelle gruppieren          ← die zentrale Stelle
  ├─ unbekannte Quellen raus + Fehler melden (config.json wird nie mutiert)
  ├─ Sortierung nach QUELLE["reihenfolge"]
  ├─ host_von(fach) → TCP-Precheck Port 443
  ├─ opts = {creds, pw, on_file, no_browser}
  └─ quellen.sync_quelle(faecher, cfg, opts)
         │
         ├─ sync_alle(faecher, cfg, opts)   bevorzugt (ILIAS, DaphneTF)
         │     → Quelle baut ihre Sitzung genau einmal
         └─ sonst Adapter-Schleife: sync_fach(fach, ziel, on_file=, pw=)
  ├─ _schreibe_sync_marker() nur bei fehlerfreiem Lauf
  ├─ versions.aufraeumen()
  └─ Exit-Code 0 ⟺ kein Fehler            ← load-bearing, siehe §4.3
```

**Pro Quelle genau ein `sync_quelle`-Aufruf.** Deshalb der Kommentar direkt
über der Gruppierung: so baut jede Quelle ihre Sitzung nur einmal auf.

### 1.4 Der Weg beim Anlegen eines Fachs

```
Swift: FachHinzufuegenView → AppModel.addFach
  └─ run.py fach add --quelle <q> --name <n> [--link …] [--kurs <id>] [--feld k=v] [--pfad …]
       └─ cmd_fach: Quelle aus --link ableiten bzw. --quelle erzwingen
            → _loese_kurs_id (bei Kurslisten-Quellen)
            → config.add_fach(...) → save_config
  └─ optional: run.py fach vorlage-anwenden --name <n>
```

---

## 2. Ausführungsmodell und Prozessgrenze

`app/Sources/StudySync/EngineClient.swift` ist die **einzige** Prozessgrenze.
`Process` + `venv/bin/python` + `run.py`, stdin = JSON-Zugangsdaten, stdout =
Zeilen. Es gibt kein `URLSession`, kein `NSXPC`, sonst nirgends eine Prozessgrenze.

**Zustand:** Alles Fachbezogene liegt in `AppModel` (`@MainActor`,
`@Published`). Was fachübergreifend ist (Quellen, Termine, Einstellungen), hat
ein eigenes `ObservableObject` mit `@AppStorage` oder eigener Datei.

```
View (liest @Published von AppModel bzw. @EnvironmentObject)
   │  Klick/Timer → Methode an AppModel
   ▼
AppModel ──► EngineClient.run(["sync", …], stdinText: json)  ──►  run.py
   ▲                                                              │
   └── Zeilenklassifikation:  [ok] [neu] [version]  MANIFEST=  ───┘
```

**Invariante:** kein Zustand in Views außer vorübergehendem `@State`
(Auswahl, Hover, offene Popover). Ausnahmen, die bestehen: `AltklausurenZustand`
und `KartenFaecherStore` – beide sind bewusst `ObservableObject`, weil die Views
bei Tab-Wechsel neu aufgebaut werden und ein `@State` das nicht überlebt.

---

## 3. Datenmodell

### 3.1 `config.json` (gitignored, überschreibbar per `STUDYSYNC_CONFIG`)

```json
{
  "download_dir": "/…/downloads",
  "selected_courses": [],
  "kurse": [{"id": 4128504, "name": "Technische Informatik | SoSe 26"}],
  "fach": [
    {
      "id": 4128504,           // = Kurs-ID der Quelle
      "name": "Mathematik I",
      "quelle": "ilias",       // Plugin-Kennung
      "plan":   {"montag": ["10:00"], …},
      "regeln": {"folie": […], "uebung": […], "ausschluss": [], "eigene": [{"ordner","stichworte"}]},
      "ziel":   {"uebung": "Uebungen", "folie": "Folien"},
      "extraktion": {"suchbegriffe": ["Abgabe"]},
      "link": "https://…",     // nur bei Link-Quellen
      "pfad": "/…",            // optional, eigener übergeordneter Zielordner
      "felder": {"semester": "ws2526"}   // quellenspezifisch
    }
  ]
}
```

`load_config()` wirft **jede** Exception weg und liefert `{}` – siehe §4.6.
`migrate()` füllt fehlende Legacy-Schlüssel auf und persistiert das als
Nebenwirkung.

`link_id(link, name)` leitet eine stabile positive ID ab. **Mit** Namen fließt
der Name ein – derselbe Link mit anderem Namen wird ein eigenes Fach statt still
zu überschreiben.

**Der Zielordner (`pfad`).** Leer oder fehlend → `<download_dir>/<Fachname>`.
Gesetzt → der gewählte Ordner ist der **übergeordnete**, der Fachordner heißt
`<pfad>/<Fachname>`. Einzige Ausnahme: ist `pfad` selbst schon ein Fachordner-Gerüst
(`Folien/` **und** `Uebungen/`), gilt er selbst als Fachordner; das ist die
Rückwärtskompatibilität zu älteren Ständen. Die Regel liegt in `organize.py:
course_dir`, ihre Swift-Spiegelung in `Models.swift: zielordner(pfad:standard:)`.
**Beide müssen dieselbe Antwort geben** – sonst zeigt die App einen anderen
Ordner an, als der Sync beschreibt, und der Sync legt seine Dateien ins Leere.

`add_fach` trägt einen `pfad` beim Anlegen direkt ein und verschiebt **nichts**
– ein frisches Fach hat noch keinen Ordner. Verschieben bleibt `fach set-pfad`
vorbehalten, das den Besitzstand mitnimmt (siehe §4.1).

### 3.2 Die Fachordner-Struktur

```
<Ziel>/<Fachname>/
├── Folien/<Datei>.pdf
├── Uebungen/Woche 01/<Datei>.pdf     (wenn Woche erkennbar)
├── Uebungen/<Datei>.pdf              (sonst)
├── Sonstiges/<Datei>.pdf
└── <eigene Ordner>/<Datei>.pdf      (Regel „eigene": ohne Wochenunterordner)

Altklausuren & Pruefungsmaterial/    (KlaDaBa)
├── Altklausuren/<Semester>/
├── Gedaechtnisprotokolle/<Semester>/
├── Zusammenfassungen & Material/<Semester>/
└── Alle Altklausuren (Übersicht)/     ← Symlinks auf alle echten Dateien
```

Die Zuordnung Text → `uebung`/`folie`/`sonstiges`/`eigen` macht
`iliascore/classify.py`; die Wochennummer für `Uebungen/Woche NN/` liefert
`weekdetect.py` (6 Regexe, erster Treffer gewinnt). **Ausschluss schlägt immer,
Übung vor Folie.**

### 3.3 Zustandsdateien (alle gitignored)

| Datei | Eigentümer | Zweck |
|---|---|---|
| `config.json` | `config.py` | Fächer, Kurse, Download-Root |
| `session.json` | `run.py` | Playwright-Storage-State (ILIAS) |
| `session_daphne.json` | `daphne.py` | Cookie-Dict, 0600 |
| `session_fachschaft_db.json` | `fachschaft_db.py` | Cookie-Liste, 0600 |
| `.datei_hashes.json` (+ `.lock`) | `versions.py` | **Der Besitzstand** – nicht nur ein Cache |
| `ilias_abgaben_cache.json` | `ilias_abgabe.py` | Abgabe-Einheiten, adaptives TTL |
| `kladaba_katalog_cache.json` | `fachschaft_db.py` | Katalog + Fingerabdruck |
| `courses_*.json`, `lecturers_*.json` | `fachschaft_db.py` | 479 Kurse, 315 Dozenten |
| `.autosync_ausgefuehrt.json` | **Swift `AppModel` *und* `autosync.py`** | Slot-Dedup + Backoff, gemeinsames Format (§7) |
| `.abgaben_bestaetigt.json` | Swift (`AbgabenSpeicher`) | Frist-Bestätigungen |
| `.abgaben_log.txt` | Swift (`Benachrichtigung`) | App-Log, **ohne Rotation** |
| `logs/letzter_sync.txt` | `run.py: _schreibe_sync_marker` | Sync-Marker für die Menüleiste |
| `logs/autosync.log` | `autosync.py` | Log der CLI-One-Shot-Variante |

`UserDefaults` (`de.studysync`) liegt in `~/Library/Preferences` und ist das
Eigentum der Swift-Seite: Auto-Sync An/Aus, Download-Root, Benutzernamen je
Quelle, Login-Item-Zustand, Tooltip-Meldungen. Passwörter stehen dort **nicht**,
sondern im Schlüsselbund (`quellen.<quelle>.<benutzer>`).

Eine Datei liegt außerhalb des Projektordners:
`~/Library/Application Support/StudySync/update_status.json` – das Ergebnis des
Selbstupdates, das die App beim nächsten Start einmalig zeigt (§10.3).

`STUDYSYNC_CONFIG` und `STUDYSYNC_HASH_CACHE` überschreiben Pfade.
`ABGABE_CACHE_FILE` in `ilias_abgabe.py` ist **fest verdrahtet** – Tests
monkeypatchen es.

---

## 4. Invarianten – nicht brechen

### 4.1 Besitzstands-Logik (`versions.py` + `manifest.py`)

> **Ein Cache-Eintrag ist die einzige Erlaubnis, eine Datei zu überschreiben.**

Das ist das sicherheitskritischste Konzept des Projekts. Ablauf:

1. `versions.registriere_bestand(pfad)` schreibt SHA-256 (oder `symlink:<ziel>`).
2. `versions.ist_sync_eigentum(pfad)` – **Existenz eines Eintrags**, nicht der
   Inhalt – entscheidet: Datei ohne Eintrag gehört dem Nutzer und wird nie
   angefasst.
3. `versions.ersetze_mit_version(tmp, dest)` liefert
   `neu`/`update`/`unveraendert`/`parallel`.
4. `manifest.eigene_dateien(fach, cdir)` erzeugt die Löschkandidaten-Liste.

**Fallstricke, die die Tests festnageln:**

- `sichere_vorgaenger` registriert die **Backup-Kopie** als StudySync-Eigentum –
  sonst bliebe sie beim Entfernen des Fachs als „Nutzerdatei" liegen.
- Symlinks werden mit `symlink:`-Präfix gespeichert und **nie aufgelöst**
  (`manifest.py`, `eigene_dateien`) – `stat`/`open` sähe das Ziel und würde es
  doppelt löschen.
- `move_file` bei `src.samefile(dst)` → `"skip"` **ohne** `unlink` – auf
  case-insensitive APFS ist das dieselbe Datei; `os.unlink` würde sie physisch
  vernichten.
- `bach`-/`pfad`-Änderungen müssen `versions.besitz_verschieben` mitnehmen
  (`organize.py: verschiebe_fach_ordner`), sonst werden Dateien am neuen Ort zu
  „Nutzerdateien".
- „darf nicht überschreiben": `versions._datei_sperre` lockt eine **separate
  `.lock`-Datei**, nicht die Cache-Datei selbst – `flock` hängt am Inode, nach
  `os.replace` wäre die Sperre auf dem alten.
- `DateiHashCache._schreibe` macht **Merge-dann-Write**: unter dem Lock neu laden,
  eigene Änderungen anwenden, schreiben. Ohne das überschriebe ein Prozess die
  Einträge eines anderen.

`versions.holen()` ist ein **prozessweiter Singleton**. Wer eine zweite
Instanz baut, umgeht den Lock.

### 4.2 `run.py` darf nicht nach stdout puffern

`sys.stdout.reconfigure(line_buffering=True)` in `main()` ist Pflicht. Ohne das
erscheint der Sync-Fortschritt erst beim Prozessende. Auch `stderr`.

### 4.3 Exit-Code 0 ist load-bearing

`cmd_sync` gibt 0 **nur** bei einem vollständig sauberen Lauf. Darauf verlassen
sich `autosync.py` und die App für den Slot-Dedup
(`.autosync_ausgefuehrt.json`). `cmd_kurse` gibt ebenfalls den Erfolg als Code
zurück – sonst meldet die App einen fehlgeschlagenen Login als Erfolg.

### 4.4 Fehler dürfen den Rest nie fressen

- `download_course_sorted` fängt den Abgabe-Scan-Fehler mit
  `except Exception: pass` – ein Abgabe-Problem darf den Datei-Download nie
  beeinträchtigen.
- `ilias.py: sync_alle`: Nur ILIAS leidet unter `AutoLoginFehler`; Link-Quellen
  laufen weiter. Trotzdem `return False`, damit die App es anzeigt.
- Läuft die gemeinsame Session mitten im Lauf ab, wird der **Rest abgebrochen**,
  nicht stillschweigend „unverändert" gemeldet.
- Ein defektes Quellen-Plugin darf den Rest nicht killen: der Discovery-Fehler
  landet in `_FEHLER` und wird über `quellen fehler` bzw. im `fehler`-Feld der
  JSON-Ausgabe sichtbar. `test_quellen.py` prüft explizit: **kein `Traceback`**
  in der Ausgabe.

### 4.5 Credentials kommen über stdin, nie über argv

`support.zugangsdaten(quelle)` liest **eine** JSON-Zeile
`{"ilias": {"benutzer": …, "passwort": …}}`. Pro Quelle getrennt; eine unbekannte
Quelle ergibt `("","")` und **nie** die einer anderen. Legacy: zwei Zeilen → `"*"`
für alle. Müll auf stdin bricht nicht ab. Ein Schlüsselbund-Eintrag pro Quelle,
in Swift verwaltet (`Schluesselbund.konto`).

### 4.6 Tests fassen die echten Zustandsdateien nicht an

`tests/conftest.py` hat zwei **autouse** Wächter:

- `echte_config_nicht_angreifen` – ersetzt `cfgmod.save_config` durch einen
  No-op und stellt die Originalbytes wieder her. Ausnahme:
  `@pytest.mark.touch_real_config`.
- `echter_hash_cache_nicht_verschmutzen` – leitet den Cache nach `tmp_path` um.
  Ausnahme: `@pytest.mark.touch_real_state`.

**Grund (Docstring dort):** `config.json` ist gitignored. Ein Test, der sie
überschreibt, fällt bei `git status` nicht auf – die Fächer des Nutzers sind weg
und die App startet mit *„The data couldn't be read because it is missing"*.
Genau das ist am 29.09.2026 passiert.

**Konsequenz für Refactorings:** `run.py` hat eine **zweite**, eigene
`load_config`/`save_config` **ohne** den Env-Override und **außerhalb** dieses
Wächters. Wer sie aus `run.py` herauszieht, muss beachten, dass der Wächter dann
greift – und umgekehrt.

### 4.7 Import-Zyklus `run.py ↔ quellen/ilias.py`

`ilias.py: _run()` macht ein **aufgeschobenes** `import run`, weil `run.py`
schon `iliascore.quellen` importiert. Deshalb sind ~16 Imports in `run.py`
**funktionslokal**.

### 4.8 Der Import-Zyklus darf nicht importiert werden

`import run` muss als Top-Level-Modul funktionieren – `tests/test_run_helpers.py`
macht das modulweit (64 Tests), und Tests monkeypatchen `run.ensure_logged_in`,
`run.get_courses`, `run.get_stdin_credentials`. **Diese Symbole müssen als
Modul-Globale in `run.py` auflösbar bleiben**, nicht als lokale Bindungen.

---

## 5. Das Quellen-Plugin-System

### 5.1 Registry

Discovery über `pkgutil.iter_modules` (`quellen/__init__.py: _lade_alle`). Datei
`iliascore/quellen/moodle.py` → Modul → `_validiere()` → `QUELLE["quelle"]` als
Schlüssel in `_MODULE`. **Der Schlüssel ist die Kennung aus `QUELLE`, nicht der
Modulname** – deshalb heißt `nextcloud.py` intern `"web"` und alte
`config.json`-Kennungen bleiben gültig. `_GELADEN` ist ein prozessweites Latch.

Registry-API:

| Funktion | Zweck |
|---|---|
| `plugins()` | `{quelle: modul}`, sortiert nach `(reihenfolge, label)` |
| `plugin(quelle)` | wirft `KeyError` mit Liste bekannter Quellen |
| `metadaten()` | JSON-serialisierbare Liste + `fehler` je Eintrag → **das, was die App liest** |
| `fehler()` | `{modulname: message}` defekter Plugins |
| `quellen_mit_faehigkeit(f)` | Filter |
| `erkenn_quelle(text)` | Link → Quelle. `fallback:True`-Quellen **zuletzt** befragt. |
| `host_von(fach)` | Plugin-`host()`, sonst URL-Hostname, sonst ILIAS |
| `sync_quelle(faecher, cfg, opts)` | generischer Dispatch |

### 5.2 Pflichtvertrag

Der Docstring oben in `quellen/__init__.py` ist die **normative Spezifikation**.
Kurzfassung:

```python
QUELLE = {
    "quelle": "moodle",              # eindeutig, == Schlüssel in config.json
    "label": "Moodle",              # Anzeigename in der App
    "symbol": "graduationcap.fill",  # SF-Symbol (Swift)
    "farbe": "blue|indigo|teal|orange|purple|green|red",
    "reihenfolge": 5,               # Sortierung in der App UND Sync-Reihenfolge
    "auth": "form_login",           # keine | form_login | browser_login
    "oeffentlicher_zugriff": True,  # geht es ohne Anmeldung (auch nur teilweise)?
    "felder": [...],                # siehe unten
    "faehigkeiten": ["download"],   # download | abgabe | kursliste
}

def is_supported(text: str) -> bool: ...     # Pflicht, für Link-Erkennung
```

Sync – **eine** von beiden:

```python
def sync_fach(fach, target_root, on_file=None, pw=None) -> int:
    """Ein Fach, keine eigene Sitzung. (Nextcloud, Website)"""

def sync_alle(faecher, cfg, opts) -> bool:
    """Alle Fächer in EINEM Aufruf, damit die Quelle ihre Sitzung nur einmal
    aufbaut und bei Fehlern selbst entscheidet, ob der Rest weiterläuft.
    True = kein Fehler. (ILIAS, DaphneTF)"""
```

`opts` enthält: `creds` = `(benutzer, passwort)`, `pw` (Playwright oder `None`),
`on_file` (Callback oder `None`), `no_browser` (bool).

Optional, nur wo die Fähigkeiten es verlangen:

```python
def list_eintraege(creds=None) -> list[dict]: ...   # Pflicht für "kursliste"
def pruefe_login(creds) -> tuple[bool, str]: ...    # für auth != "keine"
```

**Feldtypen** für `QUELLE["felder"]` (`_FELD_TYPEN`): `name` (Pflicht) · `link`
(Pflicht, per `is_supported` geprüft) · `kursliste` (aus `list_eintraege()`, liefert
die Fach-ID) · `passwort` (optional). Ein `id`-Feld gibt es **bewusst nicht** –
die Fach-ID ist die Kurs-ID.

### 5.3 Was generisch ist – und was nicht

**Generisch (keine Änderung an einer neuen Quelle nötig):**
Quellen-Aufzählung, Reihenfolge, Labels, Hosts, Sync-Dispatch, Link-Erkennung,
Capability-Filter, Kursliste. Es gibt **keine** if/elif-Kette über Quellennamen
im Python-Code.

**Noch hart verdrahtet:**

| Stelle | Problem |
|---|---|
| `autosync.py: _host_von_fach` | eigene Host-Auflösung mit `if quelle in ("web","html")`, Registry umgangen. **Eine neue Quelle ist für den Scheduler unsichtbar.** |
| `quellen/__init__.py: host_von`, `run.py: cmd_sync`, `cmd_fach`, `cmd_altklausuren`, `config.py`, `AppModel.swift` (4 Stellen) | `"ilias"` als universeller Default |
| `run.py: main` | quellenbenannte CLI-Kommandos (`daphne`, `altklausuren`, `abgabe`) |
| `ilias_abgabe.py`, `run.py`, `quellen/ilias.py`, `autosync.py` | `ilias.uni-freiburg.de` viermal |
| `ilias_abgabe.py`, `run.py: download_course_sorted` | Abgabe-Scan nur wenn `"ilias" in url` |
| `QuellenModell.swift: Quellen.offline` | dupliziert alle vier `QUELLE`-Dicts |
| `run.py` (ca. 700 Zeilen) | echte ILIAS-Logik liegt im CLI, nicht im Plugin |
| `ilias_abgabe.py`, `fachschaft_db.py` | komplette Subsysteme außerhalb des Plugin-Systems |

### 5.4 Was das System noch nicht kann

- **`"abgabe"` ist deklariert, aber nicht bedienbar.** `_FAEHIGKEITEN` führt es,
  `_validiere` verlangt dafür aber – anders als für `"kursliste" → list_eintraege`
  – **keine** Funktion. Es gibt keinen Plugin-Hook, der sie dispatcht. Weg:
  §12.2.
- **Ein `fach` hat genau eine `quelle`** (ein String in `config.json`). Mehrere
  Quellen pro Fach sind nicht darstellbar. Weg: §12.3.
- **Nichts ist typisiert.** `cfg`, `opts`, `fach`, `QUELLE`, `fach["felder"]`
  sind überall nackte `dict`s.
- **Die Discovery ist nicht echt getestet.** `test_quellen.py` injiziert
  direkt in `quellen._MODULE` und beweist damit *nicht*, dass „Datei reinlegen
  genügt".

---

## 6. Die Schnittstelle zur App

### 6.1 Was die App parst

| Protokoll | Erzeuger | Konsument |
|---|---|---|
| `MANIFEST={json}` – eine Zeile | `run.py: cmd_fach` (`fach dateien`) | `AppModel.swift` |
| `ERGEBNIS=ok\|umbenannt\|duplikat\|fehler` | `run.py: cmd_sortieren` | `DropFlow.swift` |
| `  [version] … datei=… pfad=…` | `run.py: _finish_download` | `AppModel.swift` |
| `  [ok] ` / `  [neu] ` (mit 2 Leerzeichen) | `run.py` | `AppModel.swift` |
| `[fehler]` / `[ok]` / `[i]` | diverse | `EngineClient.swift` |
| NDJSON-Zeilen (`{"event":…}`) | `run.py: cmd_altklausuren` (`emit`) | `EngineClient.swift` → `AltklausurEreignis` |
| `{"quellen":[…]}` | `run.py: cmd_quellen` | `EngineClient.swift: holeQuellen` |

**Achtung:** Die Einrückung ist Teil des Protokolls (`  [version]` mit **zwei**
Leerzeichen, weil die Zeile in eine Fach-Überschrift eingerückt ist). Rund 100
`print`-Aufrufe in `run.py` hängen daran.

### 6.2 Kommandoübersicht

| Kommando | Handler | Playwright | Rückgabe |
|---|---|---|---|
| `sync [--all --faechtner --fach-id --auto-login --no-browser]` | `cmd_sync` | bedingt | Zeilenpräfixe, **Exit-Code** |
| `quellen list [--json] / fehler / test-login` | `cmd_quellen` | nur test-login | Text / JSON, rc 0/1 |
| `fach add/list/remove/dateien/set-*/umbenennen/vorlage-*` | `cmd_fach` | nein | Text, teils `MANIFEST=` |
| `sortieren [--fach --datei --ziel --dry-run --ausfuehren]` | `cmd_sortieren` | nein | Plan / `ERGEBNIS=` |
| `abgabe list/upload [-c -w -f -g --dry-run --json]` | `cmd_abgabe` | ja | Text / JSON |
| `altklausuren search/list/download` | `cmd_altklausuren` | nein | JSON / NDJSON |
| `daphne list/login` | `cmd_daphne` | nein | Text |
| `kurse / login / list / inspect / select` | diverse | ja | Text, teils rc |
| `autosync run` | → `import autosync` | via Kindprozess | Text |

`cmd_autosync` ist **kein** Thread und **kein** Kindprozess an dieser Stelle,
sondern ein **lokaler `import` + Aufruf**. `autosync.main()` startet dann je
Fach `run.py sync --faechtner --fach-id <id>` als Subprozess.

`cmd_fach` ist eine 266-zeilige if/elif-Kette – der schlechteste Block der
Codebase. Neue Fach-Unterbefehle kommen dort hin, bis sie jemand extrahiert.

### 6.3 Eine Änderung am Protokoll braucht zwei Stellen

Wenn du eine stdout-Zeile änderst oder hinzufügst:

1. `run.py` (Emittent) – und überlege, ob die Einrückung noch stimmt.
2. `EngineClient.swift` (Konsument) bzw. die aufrufende View.

Sonst sieht die App nichts. Und wenn ein Python-Symbol verschoben wird, das
`test_run_helpers.py` oder `test_quellen.py` per `monkeypatch.setattr(run, …)`
anspricht, muss es als Modul-Globale auflösbar bleiben (§4.8).

### 6.4 Ein neues `config.json`-Feld am Fach

Vier Stellen, sonst wird es nur zur Hälfte gelesen:

1. `iliascore/config.py` – schreiben (`add_fach`, `set_pfad`, o. ä.)
2. `Models.swift: Fach` – **tolerant** dekodieren: `decodeIfPresent` mit Default,
   `init(from:)` mit Defaults, `encodeIfPresent` in `encode(to:)`. Sonst wirft
   ein alter Wischstand die ganze Konfiguration weg.
3. `run.py: cmd_fach` – wenn es ein Unterbefehl braucht (`fach set-…`)
4. Tests in `tests/test_config.py`

---

## 7. Der automatische Sync (Scheduler)

Der Scheduler lebt in der **App**. `autosync.py` ist ausdrücklich die
CLI-One-Shot-Variante. Es gibt **keinen LaunchAgent mehr**; `install.sh`/
`uninstall.sh` entfernen nur noch Reste des Labels `de.studysync.autosync` aus
alten Versionen.

```
AppModel.init
   ├─ startAutoTimer()
   │    Timer(timeInterval: 30, repeats: true) → RunLoop.main, Mode .common
   │    └─ jeder Tick → pruefeAutomatik()
   │         ├─ Wächter: AppEinstellungen.autoSyncAktiv && !syncRunning && !autoLaeuft
   │         ├─ leseAutoState()   ← .autosync_ausgefuehrt.json
   │         ├─ je Fach: offenerSlot(fach)
   │         │    └─ jüngster erreichter Slot > autoState["<id>"] ?
   │         │         └─ Backoff bis?  → Fach überspringen (Slot bleibt offen)
   │         ├─ kandidaten der Reihe nach → erster erreichbarer Host
   │         │    (nur EIN Fach pro Durchlauf; toter Host blockiert nicht)
   │         └─ Task: netzErreichbarFuer?(NWPathMonitor, sonst NWConnection :443, 5 s)
   │              ├─ nicht erreichbar → überspringen, KEIN Backoff
   │              └─ syncFach(id:) → EngineClient "sync --faechtner --fach-id N"
   │                   ├─ Erfolg: Slot markieren, Backoff löschen, pruefeAutomatik()
   │                   └─ Fehler: Backoff fortschreiben, Slot offen lassen
   │                        (außer die App beendet sich gerade → kein Backoff)
   ├─ starteNetzMonitor()
   │    NWPathMonitor: Übergang „kein Netz → Netz" → pruefeAutomatik()
   └─ NSWorkspace.didWakeNotification (AppDelegate)
        → pruefeAutomatikNachAufwachen()
```

**Slot statt „heute".** Beide Implementierungen vergleichen auf den
*Plan-Zeitpunkt*, nicht auf das aktuelle Datum: `AppModel.erreichteSlots` und
`autosync._alle_slots` nehmen je Plan-Eintrag den jüngsten **bereits
verstrichenen** Slot; ist der heutige Termin noch nicht erreicht, wird der der
Vorwoche genommen. Ein am Termintag verschlafener Sync bleibt damit offen und
wird beim nächsten 30-s-Tick nachgeholt.

Verglichen wird der **jüngste** erreichte Slot mit dem zuletzt erledigten
(`AppModel.offenerSlot`, `autosync.offener_slot`). Alles davor gilt als
abgedeckt, weil ein späterer Sync den früheren Inhalt mitgeladen hat. Ohne diese
Regel würden sich bei mehreren Terminen pro Woche/Tag die Slots nach jedem
Erfolg gegenseitig wieder als offen markieren – die App würde endlos
abwechselnd synchronisieren.

**Geteilter Zustand.** `.autosync_ausgefuehrt.json` im Projektordner wird von
beiden Seiten gelesen und geschrieben, mit identischem Format:

| Schlüssel | Bedeutung |
|---|---|
| `"<fachId>"` | zuletzt erledigter Slot, z. B. `"2026-09-08T21:57"` (`AppModel.erledigtKey` = `autosync._erledigt_key`) |
| `"<fachId>_backoff_bis"` | ISO-Sekunden (`yyyy-MM-ddTHH:mm:ss`) |
| `"<fachId>_backoff_versuche"` | Zähler |
| `"<fachId>_backoff_letzte"` | Zeitpunkt des letzten Fehlschlags |
| `"auto_login_fehlschlaege"` | nur von der Python-Variante |

**Backoff.** 1 min, 5 min, 15 min, 30 min, 1 h (`autosync.BACKOFF_STUFEN`,
`AppModel.backoffStufen`). Der Zähler wird verworfen, wenn der letzte Fehlschlag
älter als 24 h ist. Der Backoff ist nur eine zusätzliche Bremse: der Plan-Slot
wird **ausschließlich bei Erfolg** markiert, sonst wird der Slot beim nächsten
Lauf erneut versucht.

**Kein Backoff ohne Versuch.** Ein nicht erreichbarer Host (Laptop zugeklappt,
kein Internet) ist kein Fehlschlag: `pruefeAutomatik` überspringt das Fach,
ohne den Zähler hochzuzählen (`autosync.py` ebenso). Sonst wartete die App nach
der Rückkehr des Netzes bis zu einer Stunde. Ebenso zählt ein Abbruch durch das
Beenden der App nicht als Fehlschlag (`AppModel.markiereAppBeendet`). Nach dem
Aufwachen (`NSWorkspace.didWakeNotification`) und beim Übergang „kein Netz →
Netz" (`NWPathMonitor`) wird sofort geprüft, statt bis zum nächsten 30-s-Tick zu
warten.

**Netz-Precheck.** Swift prüft per `NWPathMonitor` (billig) und danach per
`NWConnection` auf Port 443 mit 5 s Timeout
(`AppModel.hostErreichbar`); der Host kommt aus `fach.link`, wenn die Quelle ein
Link-Feld hat, sonst ist es der feste ILIAS-Host (`hostFuer`). Python hat
dieselbe Prüfung als Kopie (`autosync._host_erreichbar`). Der Host-Check ist
dreifach dupliziert (`run.py`, `autosync.py`, `quellen/_support.py`) plus die
Swift-Variante – siehe §13.

**Zugangsdaten.** `AppModel.stdinZugangsdaten()` baut
`{"<quelle>": {"benutzer":…, "passwort":…}}` und schreibt das als **eine**
JSON-Zeile auf stdin. `--auto-login` kommt nur ins Kommando, wenn mindestens
eine beteiligte Quelle wirklich ein Passwort im Schlüsselbund hat
(`syncArgumente`); `--no-browser` ist **immer** dabei, damit ein Hintergrundlauf
nie ein Browserfenster aufreißt. Schlägt der Schlüsselbund mehrfach
hintereinander fehl, pausiert der Zugriff 15 Minuten.

**Login-Item.** `SMAppService.mainApp.register()` in
`AppEinstellungen.stellSicherLoginItem`, das beim Start nachzieht, sofern der
Nutzer es nicht selbst abgewählt hat (`loginItemManuellAus`). Manuell setzen und
löschen macht das `LoginItem`-Enum (`setzen`/`loeschen`). `uninstall.sh` ruft
vorher `StudySync --login-item-unregister` auf, damit kein verwaister Eintrag in
den Anmeldeobjekten zurückbleibt.

**Was der CLI-Weg nicht mehr kann.** `autosync._holeAutoLoginDaten` liest
`defaults read de.studysync autoLoginAktiv` / `autoLoginBenutzer` und dann den
Schlüsselbund mit Konto `<benutzer>`. Die App schreibt heute **weder** diese
UserDefaults-Schlüssel **noch** ein Konto ohne Quellen-Präfix. Der
CLI-Automatik-Pfad läuft deshalb immer anonym weiter – wer ihn nutzt, muss sich
bei einer abgelaufenen Sitzung selbst anmelden.

---

## 8. Die Abgabetermin-Pipeline (Swift)

Sie läuft **nach jedem Sync** (`AppModel.benachrichtigeBeiNeuenAbgaben`, für die
Liste und je Fach einzeln) und beim App-Start 4 s später über alle Fächer
(`vorschlageTermineFuerAlleFaecher`) – komplett lokal, ohne Python.

```
<Ziel>/<Fach>/Uebungen/**/*.pdf
  └─ TerminExtraktor.extrahiereUebungen(in:ordner, fach:, nurDatei:)
       ├─ pdfText(url)                     PDFKit-Volltext, kein OCR
       ├─ istUebungsBlatt(rel)             nur Übungsblätter
       └─ je Blatt, erste erfolgreiche Stufe gewinnt:
            1. fach-spezifische Stichworte, deterministisch
               (config: extraktion.suchbegriffe)
            2. globale Regex, Blattkopf + Fließtext       parse(_:quelle:)
            3. KI mit Kontext um die Stichworte            terminMitStichwortenKI
            → sonst: Blatt kommt in `offeneBlätter`
       └─ Nachlauf nur für offene Blätter:
            Foundation Models, `#if canImport` + `#available(macOS 26.0, *)`
            und nur wenn kiIstSinnvoll(text) – das Blatt braucht ein
            Frist-/Datums-Indiz, sonst halluziniert das Modell
       └─ markiereJahresAnomalien(&ergebnisse)   Jahreszahl-Tippfehler über Kontext
       └─ sortiert nach Datum
```

**Alle Stufen liegen in `TerminExtraktor.swift`** – `terminMitStichwortenDeterministisch`,
`parse(_:quelle:)`, `terminMitStichwortenKI`, `kiIstSinnvoll`,
`kiTermin(text:quelle:)`. `KiTerminExtraktor.swift` ist nur der dünne Wrapper um
das Foundation-Modell selbst (`extrahiere(text:)`, `extrahiere(konfigKopf:kontext:)`,
`fokussiere`, `bauePrompt`, `holeDatum`, `parseDatum`, `parseUhrzeit`).

**Warum die KI hinten an der Regex-Stufe hängt** (Kommentar in
`extrahiereUebungen`): Eine Formulierung wie „Abgabe: Nächsten Freitag, 1600"
löst die Regex exakt auf; ein KI-Raten darf diese sichere Auflösung nicht
überstimmen.

```
Abgabetermin ─► AppModel.stelleNeueVorschlaegeZu(fach:termine:speicher:)
                    └─ speicher.ausstehende(fachId:termine)  filtert nach Quelle
                    ├─ "Erinnerungen automatisch anlegen" (Standard an, Einstellungen)
                    │      speicher.markiereBestaetigt(...)
                    │      ErinnerungenStore.bestaetige(aktiviereApp: false)
                    │      → Benachrichtigung.senden (nur Rückmeldung: angelegt / nicht angelegt)
                    └─ sonst: speicher.markiereVorgeschlagen(...)  → genau einmal
                    └─ Benachrichtigung.sendeAbgabenVorschlag (Kategorie "ABGABEN")
                         ├─ "Hinzufügen"  → hinzufuegenReminder
                         │      extrahiereUebungen(nurDatei:) erneut →
                         │      ErinnerungenStore.bestaetige (EventKit) →
                         │      speicher.markiereBestaetigt
                         ├─ "Bearbeiten"  → ErinnerungenStore.oeffneNeueErinnerung
                         ├─ "Löschen"      → speicher.markiereVerworfen
                         └─ "Vorschau"    → VorschauFenster.shared.zeige
                    └─ DashboardView: nur Termine mit gültigem Datum
```

**Fallstricke:**

- Die Identität eines Termins ist `termin.quelle` = Pfad relativ zu `Uebungen/`
  (`Abgabetermin.id`; `AbgabenSpeicher` filtert darauf). **Wird eine PDF
  umbenannt, gilt sie als neuer Termin** und wird erneut vorgeschlagen.
- Die Scans laufen in `Task.detached(priority: .utility)`, damit PDFKit nicht
  den MainActor blockiert. Ausnahme: die Reaktion auf eine Benachrichtigung läuft
  in einem `Task` **auf dem MainActor** – dort wird genau ein Blatt neu
  ausgewertet, der Ordner aber nie komplett.
- Kannt das Blatt nur die Stunde („Abgabe 02.11.2026 um 14 Uhr"), nimmt
  `uhrzeitNach` 14:00 an. Ohne diesen Zweig blieb `hour` nil und die Erinnerung
  hieß fälschlich „ganztags“, obwohl eine Frist auf der Uhr steht.
- Fehlt ein Datum, bleibt der Termin ohne Dashboard-Eintrag, wird aber trotzdem
  vorgeschlagen (und im automatischen Modus nicht eingetragen).
- Jede KI-Extraktion landet in `.abgaben_log.txt` – ohne Rotation.
- Die Aktionen der Benachrichtigung („Hinzufügen"/„Bearbeiten"/„Löschen"/
  „Vorschau") stehen in `Benachrichtigung.registriereKategorien`, die Handler
  in `AppModel.verarbeiteAbgabenAktion`.

---

## 9. Oberfläche (Swift)

### 9.1 Zustand und Prozessgrenze

Siehe §2. Hier die Landkarte der 36 Dateien. **Es gibt keine
Xcode-Projektdatei**; `app/` ist ein reines SwiftPM-Paket mit einem
`executableTarget`. Alle Dateien liegen flach in einem Target, es gibt keine
Modulgrenzen – die Organisation ist rein thematisch (und über Kommentare
dokumentiert).

| Datei | Rolle |
|---|---|
| `AppModel.swift` | `@MainActor final class AppModel`. **Der gesamte App-Zustand.** Start, Reload der `config.json`, Sync-Orchestrierung, 30-s-Scheduler, Backoff, Netz-Precheck, Deadline-Scan, KlaDaBa-Suche, Statistik. |
| `EngineClient.swift` | Die Prozessgrenze (§2). |
| `Models.swift` | `Konfig`, `Fach`, `Plan`, `Kurs`, `zielordner`. Tolerant dekodiert. |
| `QuellenModell.swift` | Quellenliste der App + `Quellen.offline` als Rückfall. |
| `AbgabenSpeicher.swift` | Zustand je Fach: vorgeschlagen / bestätigt / verworfen. |
| `ErinnerungenStore.swift` | EventKit: legt bestätigte Termine in der Erinnerungen-App an, wählt die Zielliste. |
| `Schluesselbund.swift` | Passwörter je Quelle und Benutzer; Konto `quellen.<quelle>.<benutzer>`, `ThisDeviceOnly`. |
| `LaufendeProzesse.swift` | Buchführung über laufende Prozesse. |
| `FachDetailView.swift` | Detailseite eines Fachs mit Tabs. Auch die Pfad-Verwaltung (`frageNachVerschieben`, `setzePfadMitOrdner`/`setzePfadOhneOrdner`). |
| `Timeline.swift` | Wochenübersicht über alle Fächer; liest PDF-Volltext für die Vorschau. |
| `AltklausurenPanel.swift` | KlaDaBa-Browser. Enthält das Suchfeld-mit-Trefferliste-Muster, an dem sich neue Auswahlen orientieren. |
| `IliasAbgabePanel.swift` / `IliasAbgabeModel.swift` | Abgabe-Oberfläche (dry run, Screenshot, Upload). |
| `EinstellungenView.swift` | Einstellungen-Fenster, 4 Tabs. |
| `AppEinstellungen.swift` | Alle Einstellungen in `UserDefaults`; Login-Item über `SMAppService`. |
| `WillkommenView.swift` | Onboarding-Wizard. |
| `EinstellungenOeffnen.swift` | Öffnet das Einstellungen-Fenster (Menubefehl → Fenster). |
| `AppEntry.swift` | `@main`, `AppDelegate`: Menüleiste (Status-Item), Einladungs-Popover, `UNUserNotificationCenterDelegate`, `ShutdownMarke`. CLI-Flags `--login-item-unregister`, `--simulate-shutdown`. |
| `FachListeView.swift` | Seitenleiste/Liste, öffnet den Dialog „Fach hinzufügen". |
| `FachHinzufuegenView.swift` | Dialog „Fach hinzufügen" (§9.4). |
| `DropFlow.swift` | Drag-&-Drop auf dem Status-Item (§9.5). |
| `DashboardView.swift` | Startseite mit anstehenden Terminen. |
| `DateiDiffView.swift` | Textdiff zweier PDF-Versionen. |
| `RegelChips.swift` | Darstellung der Sortierregeln + `FlowLayout` (das umbrechende Chip-Layout, das auch „Quelle" im Dialog benutzt). |
| `LiquidGlass.swift` / `LiquidGlassCapsuleSlider.swift` | System-Liquid-Glas-Wrapper. |
| `StatistikView.swift` | Statistik. |
| `SuchService.swift` | Volltextsuche in Dateinamen **und** PDF-Text (PDFKit, offline). |
| `PlanEditor.swift` | Wochenplan-Editor. |
| `VorschauFenster.swift` | Eigenes Fenster für die PDF-/Dateivorschau. |
| `FachSucheErgebnisView.swift` | Trefferliste. |
| `TerminExtraktor.swift` / `KiTerminExtraktor.swift` | Termin-Extraktion (§8). |
| `KlaDaBaModel.swift` | Katalogzustand + NDJSON-Ereignisse. |
| `Benachrichtigung.swift` | Senden von UN-Benachrichtigungen, AppleScript-Fallback, Log. |
| `AppUpdate.swift` | Git-Prüfung und Selbstupdate mit Rollback (§10.3). |

### 9.2 Der Rahmen

`Package.swift`: `swift-tools-version:5.9`, Deployment Target **macOS 14**,
**kein Test-Target**. KI-Funktionen trotzdem immer mit `#if canImport(...)`
**und** `#available(macOS 26.0, *)` absichern, weil Foundation Models erst dort
existiert.

**Es gibt keine Tests für die Swift-Seite.** Weder ein XCTest-Target noch ein
Test-Target. Jede Swift-Änderung wird über die laufende App geprüft
(`build_app.sh` + `open`), nicht automatisiert.

### 9.3 Eine neue Swift-Datei

Kein Xcode-Projekt nötig: sie liegt einfach in `app/Sources/StudySync/`. Es gibt
aber auch keine automatische Prüfung – nach dem Build muss die App von Hand
gestartet und angesehen werden.

### 9.4 Der Dialog „Fach hinzufügen"

Der Dialog baut sich **aus der Quellen-Registry**. Es gibt hier keine Kennung,
die auf eine Quelle zeigt: Welche Quellen es gibt, welche Felder sie brauchen
und ob eine Kursliste kommt, liefert `run.py quellen list --json`. Eine neue
Quelle erscheint in diesem Dialog automatisch, ohne dass die App neu gebaut
wird.

Ablauf:

1. Kopf, Quellen-Chips (`FlowLayout`, eine Zeile oder zwei je nach Quellenzahl).
2. Formular in **fester Höhe**: bei `hatKursliste` ein Suchfeld plus
   Trefferliste über `model.kurse`, sonst die Textfelder aus
   `QUELLE["felder"]` plus Hinweistext.
3. Speicherort-Wahl, identisch für alle Quellentypen: bei ILIAS also unter dem
   Kurs-Dropdown, bei den Link-Quellen mit Abstand unter dem Website-Kasten.
   Zeigt den **fertigen** Zielordner (`<pfad>/<Fachname>`), nicht den rohen
   Pfad – siehe §3.1.
4. Aktionen: „Kurse aktualisieren" (nur bei Kurslisten-Quellen),
   „Vorlage übernehmen", Abbrechen, Hinzufügen.
5. Bei Kurslisten-Quellen fragt ein Alert nach dem **frei wählbaren Namen**; er
   ist vorbelegt mit dem ILIAS-Namen und wird zugleich der Ordnername.

**Die feste Höhe ist Absicht.** Kurslisten- und Formular-Quellen liefern
unterschiedlich hohe Inhalte; ohne festen Rahmen springt der Dialog beim Wechsel
der Chips.

### 9.5 Drag & Drop

`DropFlowModel` ist eine Zustandsmaschine: `dragGesehen` → `fangDropAb` →
`fachGewaehlt` → `waehleZiel` → `reset`. `DropZielView` ist ein `NSView`-Overlay
(kein SwiftUI-View) für das Status-Item. Der Watchdog darf das Popover nur in
den Zuständen B–D automatisch schließen – `fangDropAb` ist der einzige Moment,
in dem das Overlay aktiv ist, aber noch kein Ziel steht.

---

## 10. Build, Installation und Selbstupdate

### 10.1 Paket und Bundle

```
app/                     SwiftPM-Paket (Package.swift: tools 5.9, macOS 14)
  └─ app/build_app.sh    swift build -c release → .app-Bundle → Icon → Codesign
       └─ /Applications/StudySync.app   (Fallback ~/Applications/StudySync.app)
            └─ open  →  AppEntry/AppDelegate, LSUIElement → nur Menüleiste
```

Es gibt **kein `.xcodeproj`, kein `xcodebuild`, kein Test-Target und keine
Notarisierung**. `build_app.sh` macht alles von Hand:

1. `swift build -c release`; Binary aus `swift build --show-bin-path`.
2. Bundle anlegen, Icon notfalls mit `make_icon.swift` + `sips`/`iconutil`.
3. `Info.plist` schreiben: `CFBundleIdentifier de.studysync`,
   `CFBundleShortVersionString`/`CFBundleVersion` **0.2**, `LSUIElement` (kein
   Dock-Symbol), Usage-Strings für Erinnerungen/Kalender/AppleEvents und –
   entscheidend – **`ILIASProjectDir`**, der absolute Projektpfad.
4. Atomarer Tausch: Bundle nach `<ziel>.new`, `mv` alt → `.old`, `mv` neu →
   Ziel, `.old` weg. Es gibt kein Zeitfenster ohne `/Applications/StudySync.app`.
5. `xattr -cr` und `.DS_Store` löschen, dann `codesign --force --deep` – mit
   Apple-Development-Zertifikat, sonst ad-hoc; danach `lsregister -u/-f`.

Die Signatur ist **keine Kosmetik**: ohne gültige Signatur verweigern
Benachrichtigungen und die EventKit-/TCC-Anfragen die Zustellung.

### 10.2 Installation

**Der Projektordner muss stehen bleiben.** `EngineClient.defaultProjectDir`
liest `ILIASProjectDir` aus der `Info.plist`; fehlt der Key, greift der Fallback
`~/Desktop/StudySync`. Im Projektordner liegen `run.py`, `iliascore/`, `venv/`,
`config.json` und alle Zustandsdateien. Verschiebt man das Repository, muss
`build_app.sh` erneut laufen, sonst findet die installierte App ihr `run.py`
nicht. `venv/` und `.build/` sind gitignored – **nach einem `git clone` ist
`install.sh` Pflicht**, bevor die App startet.

`install.sh`: venv + pip + Playwright-Chromium, dann `build_app.sh`, dann
Rest-LaunchAgent entfernen. Erster Start: Rechtsklick ▸ Öffnen (nicht notarisiert).

`uninstall.sh` (6 Schritte): Login-Item deregistrieren, App aus `/Applications`
und `~/Applications` löschen, `app/build`, `venv`, `logs`. Nur mit `--alles` werden
eigene Daten gelöscht: `config.json`, `session.json`, `.abgaben_bestaetigt.json`,
`.abgaben_log.txt`, `.autosync_ausgefuehrt.json`, `downloads/`. **Nicht** gelöscht
werden `.datei_hashes.json` (der Besitzstand!) sowie die Quellen-Sessions und
die KlaDaBa-Dateien – siehe §13.

`ilias.sh` ist die CLI-Kurzform: `exec ./venv/bin/python run.py "$@"`.

**Was sich durch eine Swift-Änderung ändert:** nichts an `run.py` – aber die
App braucht `build_app.sh`, sonst läuft die alte Binärdatei. Umgekehrt braucht
eine Python-Änderung **nur einen App-Neustart**, weil die App `run.py` und
`iliascore/` live aus `ILIASProjectDir` liest.

### 10.3 Selbstupdate (`AppUpdate.swift`)

Zwei Schritte, **zwei Prozesse**:

1. **Prüfen.** `GitUpdateInfo.pruefe` ruft `git fetch --quiet origin` und
   vergleicht `HEAD` mit `origin/main` (`rev-list --count HEAD..origin/main`).
   Der Betreff der letzten Commit-Meldung (`git log -1 --format=%s`) ist Teil des
   Ergebnisses – deshalb muss er lesbar sein, das erklärt die Commit-Konvention
   in §14. Ein Fehlschlag (offline) lässt den bisherigen Zustand bewusst
   unangetastet; Mindestabstand zwischen zwei Prüfungen: 5 Minuten.
2. **Anwenden.** `ladeHerunderUndStarteNeu` startet ein **getrenntes**
   `bash -lc`-Skript (nohup-artig, es wartet nicht auf `Process`-Ende), weil das
   Skript die App mit `pkill` beendet, die sich sonst selbst mit abrissen
   würde. Ablauf:

   ```
   config.json → config.json.bak-<Zeitstempel>
   git pull --ff-only origin main
   app/build_app.sh
   [ShutdownMarke vorhanden?] → nur Status melden, kein Neustart
   pkill -x StudySync; sleep 2; open /Applications/StudySync.app; sleep 5
   pgrep -x StudySync  →  Health-Check
   jeder Fehler  →  git reset --hard <alter Commit>  →  build_app.sh  →  open
   ```

   Das Ergebnis schreibt das Skript nach `UpdateStatus.pfad`; die App liest es
   beim nächsten Start, zeigt es als Benachrichtigung und löscht die Datei
   (`zeigeStatusBeimStart`). Log: `/tmp/studysync-update.log`. `ShutdownMarke`
   wird gesetzt, wenn der Mac herunterfährt (`AppEntry` kennt
   `--simulate-shutdown` zum Testen).

### 10.4 Cachelöschung aus der App

`EngineClient.loescheCaches` löscht `session.json`,
`ilias_abgaben_cache.json`, `kladaba_katalog_cache.json` und **`kurse.json`** –
einen Namen, den es nirgends gibt. Der Besitzstand `.datei_hashes.json` und die
Quellen-Sessions bleiben absichtlich unangetastet.

---

## 11. Tests

```bash
./venv/bin/python -m pytest tests -q          # 306 Tests, ~9 s
./venv/bin/python run.py quellen list --json  # Registry-Vertrag, wie die App ihn liest
```

`pytest.ini` setzt nur `pythonpath = .`. Die Testsuite ist **reines
`unittest`** (kein pytest-Fixture-Autorinnen-Zwang, `unittest.TestCase` als
Basisklasse), läuft aber über `pytest`.

Die Spalte *Tests* zählt **collecte Tests** aus `pytest --collect-only`, nicht
`def test_`-Funktionen. Wo beides auseinanderläuft, arbeitet `@pytest.mark.parametrize`
– deshalb ist `test_quellen.py` 30 Funktionen, aber 35 Tests, und
`test_manifest.py` 22 Funktionen, aber 23 Tests. Die Summe der Spalte ist 306.

| Datei | Tests | pinnt fest |
|---|---:|---|
| `test_run_helpers.py` | 64 | **der Extraktionsvertrag**: `run.sanitize`, `classify_link`, `_is_valid_pdf`-Alias, `_finish_download`, `_drop_ziel`, `cmd_sortieren`, `_umbenenne_fach` (3-arg), `download_one` (Medien-Frühausstieg), `cmd_fach add/set-pfad` |
| `test_fachschaft_db.py` | 39 | Katalog-Cache-Anfrageleiter (0/1/N), Namens-Matching, Kategorisierung |
| `test_quellen.py` | 35 | **die Plugin-Spezifikation**, siehe unten |
| `test_organize.py` | 34 | Pfadberechnung, `move_file`, `verschiebe_fach_ordner`, Besitzstand-Umzug |
| `test_manifest.py` | 23 | Besitzstand vs. Ordnerzuordnung |
| `test_config.py` | 20 | Fach-CRUD (inkl. `pfad` beim Anlegen), Validierung, Ordnerpriorität |
| `test_classify.py` | 15 | Ordnerpriorität |
| `test_versions.py` | 15 | `ersetze_mit_version`, Merge-Verhalten, Parallelpfad |
| `test_autosync.py` | 14 | Slot-/Backoff-Logik |
| `test_filetypes.py` | 10 | Erweiterungen, Medien, Magic-Bytes |
| `test_daphne.py` / `test_htmlpage.py` | 9 / 9 | Plugin-Details |
| `test_weekdetect.py` | 7 | Wochenregexen |
| `test_ilias_abgabe.py` | 6 | nur reine Funktionen + Cache-Roundtrip |
| `test_tls.py` | 6 | Retry-Politik |

### `test_quellen.py` ist die Plugin-Spezifikation

- `test_alle_quellen_erfuellen_vertrag` – `quellen.fehler() == {}`
- `test_vier_eingebaute_quellen_vorhanden` – exakt `{ilias, daphne, web, html}`
- `test_metadaten_sind_json_serialisierbar` – alle Pflichtschlüssel, erlaubte Werte
- `test_kursliste_verlangt_list_eintraege` – Capability ohne Funktion → `ValueError`
- `test_fallback_quelle_wird_nur_zuletzt_gefragt` – Erkennungs-Reihenfolge
- `test_adapter_ruft_sync_fach_je_fach` / `test_sync_quelle_bevorzugt_eigenes_sync_alle`
- `test_ilias_sync_scheitert_still_ohne_anmeldung` – **kein Traceback**
- `test_oeffentlicher_zugriff_muss_bool_sein` – Typprüfung

**Bekannte Lücke:** `test_neue_quelle_wird_automatisch_erkannt` injiziert in
`quellen._MODULE` statt echtes Discovery zu provozieren. Das zentrale Versprechen
der Registry („Datei reinlegen genügt") ist damit **nicht** end-to-end getestet.

### Konventionen

- Testmethoden heißen `test_*` (pytest-üblich), **keine** `…Test`-Suffixe.
- Testklassen heißen `<Thema>Test` als `unittest.TestCase`-Subklassen, z. B.
  `ConfigTest`, `OrganizeTest`, `SetPfadTest`. Nur in `test_manifest.py` und
  `test_run_helpers.py` (`TestCLI`) steht das `Test` als **Präfix**.
- Kommentare auf Deutsch, oft ausführlicher als der Code.
- Fixtures bauen Konfiguration **im Speicher** und geben sie an Funktionen
  weiter – sie schreiben nie in `config.json`.
- `MagicMock` für Playwright; es gibt **keine** Playwright-Fakes.

---

## 12. Erweiterungspunkte

### 12.1 Eine neue **Quelle** (Download)

1. `cp iliascore/quellen/website.py iliascore/quellen/<name>.py`
2. `QUELLE`-Dict + `is_supported` + `sync_fach` oder `sync_alle`
3. `./venv/bin/python run.py quellen list` prüfen
4. App neu starten – **kein Build nötig**, die App liest `run.py` und
   `iliascore/` aus dem Projektordner.

Für eine Standardquelle: **null** Swift-Arbeit. Nur über den Vertrag hinaus: neuer
Feldtyp (`Feld.Typ` + `FachHinzufuegenView`), neue Fähigkeit mit eigener UI, neue
Auth-Art.

### 12.2 Eine neue **Abgabe-Plattform** (Upload) — der offene Punkt

Die Fähigkeit `"abgabe"` ist deklariert, hat aber **keinen Hook**. Der Weg dorthin:

1. Neutrale Dataclasses in `iliascore/abgabe.py` (`AbgabeZiel`, `AbgabeErgebnis`)
   statt der `Ilias*`-Klassen. Der Status-Vertrag
   `ok | dry_run_ready | dry_run_closed` ist bereits plattformneutral.
2. `AbgabeAdapter`-Basisklasse mit den **Stellen, an denen ILIAS heute hart
   verdrahtet ist**: Datei-Input-Selektor (`ilias_abgabe.py`), ILIAS-Feldname
   `deliver`, Submit-Selektor (deutsches Button-Label), CSRF-Hook (**fehlt heute
   komplett** – es gibt kein `input[type=hidden]`-Scraping), Statuserkennung
   (deutsche Monatsnamen und Statuswörter).
3. `iliascore/ilias_abgabe.py` wird Plugin-Hook in `quellen/ilias.py`.
4. Cache-Key von `kurs_id` auf `(quelle, kurs_id)` erweitern – heute kollidieren
   zwei Quellen mit derselben Kurs-ID.
5. `run.py: download_course_sorted` `if "ilias" in url` →
   `if "abgabe" in mod.QUELLE["faehigkeiten"]`.
6. `cmd_abgabe` von `--course` auf `--quelle`/`--fach-id` umstellen.
7. Swift: `IliasAbgabePanel`/`IliasAbgabeModel` werden generisch; `kannAbgabe`
   kommt wirklich aus der Registry statt `fach.quelle == "ilias"`.

Danach kostet jede weitere Plattform **eine Datei** ohne Änderung an `run.py`,
`config.py` oder Swift.

### 12.3 Mehrere Quellen pro Fach

Blocker: `fach["id"]` **ist** die Kurs-ID der Quelle und `fach["quelle"]` ein
String. Nötig ist eine interne, stabile Fach-ID plus eine Liste von Bindungen:

```json
{"id": 4711, "name": "Rechnernetze",
 "quellen": [{"quelle": "ilias", "kurs_id": 4011801},
             {"quelle": "daphne", "link": "https://…"}]}
```

Alles darunter ist bereits quellenneutral und braucht **keine** Änderung:
`organize.Sorter`, `versions`, `manifest`, `classify`, `filetypes`, `weekdetect`,
`tls` und die Plugins selbst.

Offene Entscheidung: was passiert, wenn zwei Quellen dieselbe Datei liefern?
`versions.ersetze_mit_version` erzeugt heute `parallel`/`update` – bei zwei
Quellen ist das still, aber chaotisch. Vorschlag: Vorrang nach
`QUELLE["reihenfolge"]`, erste Quelle gewinnt.

### 12.4 `fachschaft_db.py` als Plugin

1 410 Zeilen Kernlogik ohne Plugin-Hülle. Ein `quellen/kladaba.py` mit
`faehigkeiten: ["download", "katalog"]` würde `cmd_altklausuren` generisch machen.

---

## 13. Bekannte Fallen

| Falle | Wo | Folge |
|---|---|---|
| `titel.quelle` vs. Paket `iliascore.fachschaft_db` | überall | „Fach" = Kurs, „fachschaft_db" = Fachschaft |
| `"ilias"` als Default | 8+ Stellen | jede andere Quelle erbt stillschweigend ILIAS-Semantik |
| `EinfacheSitzung` unbenutzt | `_support.py` | **toter Code** – 211 Zeilen Datei, aber kein Plugin erbt mehr davon (nur der Docstring erwähnt es). Neue Quellen bauen ihre Sitzung selbst |
| `DaphneSession` ≈ `EinfacheSitzung` ≈ `FachschaftDBSession` | 3 Stellen | dieselbe Logik dreimal |
| 4× kopierter Status-Block (`parallel`/`update`/`unveraendert`) | `website`, `nextcloud`, `daphne`, `run.py:_finish_download` | Änderungen an einer Stelle fehlen an den anderen |
| `ABGABE_CACHE_FILE` fest verdrahtet | `ilias_abgabe.py` | nur per Monkeypatch umgehbar |
| `age_seconds` wird **persistiert** | `ilias_abgabe.py` | zeitabhängiges Feld in der Datei; ein neues Feld wirft `TypeError` beim Einlesen → **ganzer Cache wird verworfen** |
| `save_cached_abgabe_info` ohne Lock | `ilias_abgabe.py` | Read-Modify-Write-Race zwischen Sync-Scan und `abgabe list` |
| Cache-Key nur `course_id` | `ilias_abgabe.py` | keine Quellendimension |
| `gruppe_id`/`tutorat` nie geschrieben | in `cmd_sync` gelesen, von `add_fach` nie gesetzt | immer „erste Gruppe gewinnt" |
| `GruppeNichtGefundenFehler` | `ilias_abgabe.py` | **wird nie geworfen** |
| `is_member` | `ilias_abgabe.py` | geschrieben, nie `True` gesetzt, nie gelesen |
| `subprocess` nie importiert | `run.py` (nur `launchctl` in `cmd_autosync`) | `NameError`, in `except Exception` geschluckt → `launchctl` still No-op |
| `CONTAINER_INDICATORS`, `resolve_course_link` | `run.py` | toter Code |
| `_host_von_fach` in `run.py` | dort | tot, verdrängt von `quellen.host_von` |
| `_host_erreichbar` dreifach | `run.py`, `autosync.py`, `quellen/_support.py` | drei Kopien plus eine in Swift |
| `sanitize` zweifach | `run.py`, `organize.py` | bewusst identisch, aber zwei Orte |
| `.abgaben_log.txt` ohne Rotation | `Benachrichtigung.logg` | wachsend |
| `loescheCaches` löscht `kurse.json` | `EngineClient.loescheCaches` | Datei existiert nicht (echt: `courses_fachschaft_db.json`, `lecturers_fachschaft_db.json`) → der Löschen-Button tut hier nichts |
| `uninstall.sh --alles` lässt Besitzstand und Quellen-Sessions liegen | `uninstall.sh` | `.datei_hashes.json` überlebt → nach Neuinstallation gelten alle Dateien als StudySync-Eigentum; `session_*.json` der Quellen ebenfalls |
| `ILIASProjectDir` ist ein Build-Zeitpunkt-Schnappschuss | `build_app.sh` + `EngineClient.defaultProjectDir` | Nach einem Umzug/Neubau muss neu gebaut werden, sonst findet die App `run.py` nicht (Fallback `~/Desktop/StudySync`) |
| keine Swift-Tests | `Package.swift` | Regressionen in Swift fallen nur beim manuellen Start auf |
| `Quellen.offline` dupliziert die Registry | `QuellenModell.swift` | neue Quelle erscheint erst nach einem erfolgreichen `quellen list`, sonst nicht |

---

## 14. Konventionen für neue Arbeit

**Python**

- Deutsche Bezeichner, Docstrings und Kommentare. Type-Hints auf neuen öffentlichen
  Funktionen (`from __future__ import annotations` steht in `run.py` und
  `quellen/__init__.py`).
- Kommentare erklären **warum**, nicht was. Das Projekt hat eine starke Tradition
  ausführlicher Begründungskommentare – diese Tradition ist Teil der Qualität.
- Neue Zustandsdateien: `atomic_write_text` benutzen und den Pfad über eine
  `STUDYSYNC_*`-Variable überschreibbar machen.
- Kein Schreiben auf die echten Zustandsdateien aus Tests (§4.6).

**Swift**

- Kein Zustand in Views. Alles über `AppModel` (`@Published`).
- `run.py`-Aufrufe ausschließlich über `EngineClient`. stdout-Protokoll-Änderungen
  brauchen immer eine Swift-Gegenstelle (§6.3).
- `QuellenEintrag` bei neuen Fähigkeiten erweitern, aber die Dekodierung tolerant
  halten (`decodeIfPresent`, `init(from:)` mit Defaults).
- KI-Funktionen immer mit `#if canImport(...)` **und** `#available(macOS 26.0, *)`
  absichern, das Deployment Target ist macOS 14.
- Feste Höhen in Dialogen, wenn der Inhalt je Quelle unterschiedlich hoch ist –
  sonst springt das UI beim Wechsel.

**Vor dem Abschluss**

```bash
./venv/bin/python -m pytest tests -q
./venv/bin/python run.py quellen list
app/build_app.sh          # nur wenn Swift geändert wurde
```

Bei einer Änderung an `run.py` zusätzlich: ist ein Symbol verschoben worden,
das `test_run_helpers.py` oder `test_quellen.py` per `monkeypatch.setattr(run, …)`
anspricht? Diese Symbole müssen als Modul-Globale in `run.py` auflösbar bleiben.

Wenn du etwas hinzugefügt hast, das hier nicht beschrieben ist: **§0
ergänzen.** Eine Aufgabe, die nicht in der Navigation steht, ist für den nächsten
Agenten unsichtbar.

**Commit-Stil:** `feat(bereich): …` / `fix(bereich): …` / `refactor(bereich): …`,
deutscher Betreff, Imperativ, kurzer Fließtext-Body wenn nötig. Der Betreff
wird in `AppUpdate.swift` als Update-Meldung angezeigt – er muss als Satz
lesbar sein.
