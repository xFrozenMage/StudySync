# StudySync

> Dein Uni-Begleiter für macOS (Universität Freiburg): Vorlesungsfolien und
> Übungen automatisch im richtigen Ordner, Fristen in den Apple-Erinnerungen –
> und eine Dynamic Island am oberen Bildschirmrand für Ablage, Dateien und
> Sync-Status.

StudySync prüft deine Kurse im Hintergrund, lädt neue Materialien herunter und
sortiert sie in eine feste Ordnerstruktur. Alles läuft lokal auf deinem Mac.

## Installation

Voraussetzung: **macOS 14+**, Xcode Command Line Tools, **Python 3.10+**.

```sh
git clone https://github.com/xFrozenMage/StudySync.git
cd StudySync
./install.sh
```

Eine Schritt-für-Schritt-Anleitung für einen frischen Mac (inkl. Fehlertabelle)
steht in **[INSTALL.md](INSTALL.md)**. Statt `./install.sh` geht auch ein
Doppelklick im Finder auf **`Installieren.command`**.

## Was es kann

**Automatischer Sync**
ILIAS, DaphneTF, Nextcloud-Shares und Dozenten-Websites – einzeln oder nach
eigenem Zeitplan (pro Wochentag, mehrere Uhrzeiten). Neue Dateien werden
gemeldet, korrigierte Fassungen erkannt und vergleichbar gemacht. Fächer lassen
sich archivieren, ohne ihre Dateien zu löschen.

**Ordnerstruktur statt Download-Chaos**

```text
downloads/
├── Algorithmen und Datenstrukturen/
│   ├── Folien/
│   ├── Uebungen/Woche 01/…
│   └── Altklausuren & Pruefungsmaterial/
└── Mathematik II/…
```

Pro Fach gibt es frei benannte Zielordner (mit Stichworten, Reihenfolge =
Priorität) – z. B. „Muster & Vorlagen“ oder „Prüfungsvorbereitung“. Sie gelten
für neue Downloads; bereits abgelegte Dateien rückt „Sortieren“ in der
Dateien-Ansicht um.

**Altklausuren**
Die Klausurendatenbank der Fachschaft TF (KlaDaBa) lässt sich pro Fach
durchsuchen: Kurs wählen, Dozenten filtern, Altklausuren und
Gedächtnisprotokolle herunterladen.

**Fristen**
Übungs-PDFs werden nach Abgabedaten durchsucht; ein Klick übernimmt die Frist
in Apple Erinnerungen und Kalender, inklusive Benachrichtigung vor Ablauf.

**Dynamic Island** (⌥D)
Ablage, Dateien und Sync-Status direkt an der Notch, ohne das Hauptfenster.

**Menüleiste**
Klick auf das StudySync-Symbol: „Letztes Übungsblatt“ und „Letzte Folie“ (jeweils
als Untermenü mit deinen Fächern), „App öffnen“ und „App schließen“. Liegt ein
Update aus dem Repository bereit, steht es als grüner Eintrag ganz oben und
installiert es auf Klick.

## Dynamic Island

| Taste | Wirkung |
|---|---|
| `⌥D` | Insel öffnen/schließen |
| `1`–`9` | Plugin wählen |
| `Esc` | schließen |

- **Ablage** – Dateien kurz ablegen und später wiederfinden. Über das
  macOS-Teilen-Menü („Zu Island hinzufügen“) landet auch, was gerade offen ist,
  in der Ablage.
- **Dateien** – alle Fächerdateien durchsuchen, nach Fach filtern und Dateien
  per Drag direkt einem Fach und einer Kategorie zuordnen.
- **Sync-Ring** – laufender Sync und Downloads erscheinen als Ring an der
  Notch. Alles davon lässt sich in den Einstellungen abschalten.

## Erste Schritte

1. **App starten** – sie hat kein Dock-Symbol, sondern lebt in der Menüleiste.
2. **Anmeldungen** (Zahnrad → Anmeldungen): RZ-Benutzername und Passwort pro
   Quelle eintragen. Die Passwörter liegen im **Schlüsselbund**.
3. **Fächer hinzufügen** – unten in der Seitenleiste, aus deinen ILIAS-Kursen
   oder per Link (DaphneTF, Nextcloud, Website).
4. **Fertig** – StudySync synchronisiert ab jetzt im Hintergrund.

Namen aus ILIAS sind lang; du kannst sie beim Anlegen, per Rechtsklick in der
Seitenleiste oder per Doppelklick auf die Überschrift kürzen. Der Ordner zieht
dabei mit, damit keine Dateien zurückbleiben.

## Wo die Daten liegen

| Was | Wo |
|---|---|
| Downloads | `downloads/` im Projektordner |
| Fächer, Regeln, Zeiten | `config.json` im Projektordner |
| Zugangsdaten | macOS-Schlüsselbund (nicht in einer Datei) |
| Python-Umgebung | `venv/` im Projektordner |

> Den Projektordner nicht verschieben: Die App startet die Engine über
> `<Projekt>/venv/bin/python`. Nach einem Umzug `./install.sh` erneut ausführen.

## Datenschutz

StudySync läuft zu 100 % lokal: kein Zwischenserver, kein Tracking, keine
Telemetrie. Nach außen gehen nur die Abrufe bei den Kursseiten selbst.

## Für Entwickler

Eine neue Quelle ist **eine Python-Datei** unter `iliascore/quellen/` – ohne
Swift-Änderung und ohne Rebuild. Details: **[QUELLEN.md](QUELLEN.md)**.
Aufbau der App: [architektur.md](architektur.md).
