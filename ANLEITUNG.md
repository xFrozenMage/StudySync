# ILIAS Uni Freiburg Downloader (Playwright)

Einmal einloggen, danach synchronisiert das Skript alle Kurse automatisch –
ohne Passwort-Speicherung und ohne erneutes Einloggen.

## Erster Start (einmalig, mit Login)

```bash
./ilias.sh login
```

Ein Browserfenster öffnet sich mit der ILIAS-Loginseite. Logge dich dort
manuell ein (Kürzel + Passwort). Das Skript erkennt den Login automatisch,
speichert die Session (`session.json`) und zeigt dir danach deine Kurse.

> Die Session wird gespeichert (Cookies), **nicht** dein Passwort.

## Kurse anzeigen / auswählen

```bash
./ilias.sh list      # zeigt alle Kurse
./ilias.sh select    # interaktive Auswahl in config.json speichern
```

## Downloads starten

```bash
./ilias.sh sync          # nutzt die Auswahl aus select
./ilias.sh sync --all    # lädt ALLE Kurse
```

## Diagnose (falls etwas nicht klappt)

```bash
./ilias.sh inspect
```
zeigt die echte Link-Struktur der eingeloggten Seite – damit kann der Aufbau
der Download-Logik geprüft/an die ILIAS-Oberfläche angepasst werden.

## Hinweise

- Zielordner: `downloads/` im Projektordner (änderbar in `config.json` /
  `download_dir`).
- Bereits vorhandene Dateien werden nicht erneut geladen.
- Die Sitzung hält so lange, bis die ILIAS-Session abläuft; dann öffnet
  `ilias.sh login` einmalig das Fenster zum Re-Login.