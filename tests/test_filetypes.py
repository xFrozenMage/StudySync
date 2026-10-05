import unittest
from pathlib import Path

from iliascore import filetypes


class FiletypesTest(unittest.TestCase):
    def test_supported_extensions(self):
        self.assertTrue(filetypes.is_supported_file("skript.pdf"))
        self.assertTrue(filetypes.is_supported_file("exercise.zip"))
        self.assertTrue(filetypes.is_supported_file("archive.tar.gz"))
        self.assertTrue(filetypes.is_supported_file("notebook.ipynb"))
        self.assertTrue(filetypes.is_supported_file("main.cpp"))
        self.assertTrue(filetypes.is_supported_file("solution.py"))
        self.assertTrue(filetypes.is_supported_file("slides.pptx"))
        self.assertTrue(filetypes.is_supported_file("data.csv"))

    def test_unsupported_extensions(self):
        self.assertFalse(filetypes.is_supported_file("video.mp4"))
        self.assertFalse(filetypes.is_supported_file("audio.mp3"))
        self.assertFalse(filetypes.is_supported_file("program.exe"))
        self.assertFalse(filetypes.is_supported_file(""))

    def test_get_supported_extension(self):
        self.assertEqual(filetypes.get_supported_extension("path/to/archive.tar.gz"), ".tar.gz")
        self.assertEqual(filetypes.get_supported_extension("code.py"), ".py")
        self.assertEqual(filetypes.get_supported_extension("unknown.xyz"), "")

    def test_detect_magic_bytes(self):
        self.assertEqual(filetypes.detect_magic_bytes(b"%PDF-1.4..."), ".pdf")
        self.assertEqual(filetypes.detect_magic_bytes(b"PK\x03\x04\x14\x00"), ".zip")
        self.assertEqual(filetypes.detect_magic_bytes(b"\x1f\x8b\x08"), ".gz")
        self.assertIsNone(filetypes.detect_magic_bytes(b"hello world"))


if __name__ == "__main__":
    unittest.main()


class MedienErkennungTest(unittest.TestCase):
    """Regression: Mediendateien müssen VOR dem Download erkannt werden.

    Vorher lief der Skip erst nach dem vollständigen GET, wodurch Videos bei
    jedem Sync erneut komplett übertragen und dann verworfen wurden.
    """

    def test_video_endungen(self):
        for name in ("VL01.mp4", "VL01.MOV", "aufzeichnung.mkv", "clip.webm",
                     "vortrag.m4v", "stream.wmv", "handy.mts"):
            self.assertTrue(filetypes.is_media_file(name), name)

    def test_audio_endungen(self):
        for name in ("A1.mp3", "A1.m4a", "ton.wav", "aufnahme.flac", "lied.opus"):
            self.assertTrue(filetypes.is_media_file(name), name)

    def test_mime_type_allein_reicht(self):
        self.assertTrue(filetypes.is_media_file("datei_ohne_endung", "video/mp4"))
        self.assertTrue(filetypes.is_media_file("x", "audio/mpeg; charset=binary"))
        self.assertTrue(filetypes.is_media_file("x", "VIDEO/MP4"))

    def test_pdfs_und_archiv_sind_keine_medien(self):
        for name in ("B01.pdf", "code.zip", "folien.pptx", "notebook.ipynb", "bild.png"):
            self.assertFalse(filetypes.is_media_file(name), name)

    def test_pdfs_mit_fremdem_content_type_bleiben_medienfrei(self):
        self.assertFalse(filetypes.is_media_file("folien.pdf", "application/pdf"))
        self.assertFalse(filetypes.is_media_file("daten.zip", "application/zip"))

    def test_leerer_content_type(self):
        self.assertFalse(filetypes.is_media_file("folien.pdf", ""))
        self.assertFalse(filetypes.is_media_file("", ""))


class MedienSkipWirktTest(unittest.TestCase):
    """Die Zusage, die das Ausgrauen der Medien in der Oberfläche trägt.

    Die App zeigt Audio und Video grau und nicht angeklickt – mit der
    Begründung, sie würden ohnehin nicht übertragen. Das stimmt nur, solange
    `run.py` den Medien-Skip erreicht, und der hängt an genau zwei Bedingungen:

    1. ``get_supported_extension`` liefert für eine Mediendatei **nichts** –
       das Feld ``sfx`` in ``download_one`` bleibt also leer.
    2. ``MIME_TO_EXTENSION`` führt **keine** Video-/Audio-Typen – sonst würde
       der Content-Type des Servers ``sfx`` doch noch setzen.

    Trägt jemand eine ``video/mp4``-Zeile in ``MIME_TO_EXTENSION`` ein, ist
    ``sfx`` gesetzt, der Skip greift nicht mehr, und jedes Semester wird das
    komplette Video übertragen und danach verworfen. Genau das war der
    ursprüngliche Fehler, und genau diese Zusage wäre danach falsch.
    """

    def test_medien_haben_keine_unterstuetzte_endung(self):
        """Bedingung 1: `sfx` bleibt leer, damit der Skip greift."""
        for name in ("VL01.mp4", "A1.mp3", "ton.wav", "clip.mkv", "vl.mov"):
            self.assertEqual(filetypes.get_supported_extension(name), "", name)
            self.assertFalse(filetypes.is_supported_file(name), name)

    def test_mime_tabelle_enthält_keine_medien(self):
        """Bedingung 2: kein Content-Type darf `sfx` für Medien setzen."""
        medien = [mime for mime in filetypes.MIME_TO_EXTENSION
                  if mime.startswith(("video/", "audio/"))]
        self.assertEqual(medien, [], medien)

    def test_keine_mediendatei_ist_unterstuetzt(self):
        """Gegenprobe über die ganze Liste: `.mp4` darf nirgends auftauchen."""
        self.assertEqual(
            filetypes.MEDIA_EXTENSIONS & filetypes.SUPPORTED_EXTENSIONS,
            set())


# --- Vorgabe-Verhalten der Datei-Regeln -------------------------------
#
# Kernversprechen: wer nichts anklickt, bekommt exakt den Stand von vor den
# Datei-Regeln. Medien gehören nicht dazu – sie waren vorher ausgeschlossen,
# und ein Update, das sie von selbst mitnimmt, holt GB statt Übungsblätter.

class TestDateiRegeln(unittest.TestCase):

    def test_ohne_regeln_ist_alles_wie_vorher(self):
        for name in ("Blatt03.pdf", "notebook.ipynb", "daten.csv", "main.py"):
            self.assertIsNone(filetypes.datei_ueberspringen(name, {}))
            self.assertIsNone(filetypes.datei_ueberspringen(name, None))

    def test_medien_sind_ohne_auswahl_ausgeschlossen(self):
        # Wichtig ist die Schichtung: der Ausschluss von Medien ist Sache der
        # Quelle (is_supported_file / is_media_file), NICHT der Nutzer-Auswahl.
        # Deshalb ist `datei_ueberspringen` ohne Regeln neutral.
        for name in ("Loesung03.mp4", "vorlesung.MOV", "ton.mp3"):
            self.assertFalse(filetypes.endung_erlaubt(name))
            self.assertIsNone(filetypes.datei_ueberspringen(name, {}))

    def test_auswahl_schaltet_medien_ein(self):
        regeln = {"endungen": [".pdf", ".mp4"]}
        self.assertIsNone(filetypes.datei_ueberspringen("Loesung03.mp4", regeln))
        self.assertIsNone(filetypes.datei_ueberspringen("Blatt03.pdf", regeln))
        self.assertIsNotNone(filetypes.datei_ueberspringen("ton.mp3", regeln))

    def test_leere_auswahl_lässt_nichts_durch(self):
        regeln = {"endungen": []}
        self.assertIsNotNone(filetypes.datei_ueberspringen("Blatt03.pdf", regeln))

    def test_leere_auszahl_ist_kein_verzeichnisfehler(self):
        self.assertIsNone(filetypes.datei_ueberspringen("Blatt03.pdf",
                                                        {"endungen": None}))

    def test_stichwort_trifft_auch_den_ordnerpfad(self):
        # Der Ordnername trägt die Information (ueberspringgrund reicht den
        # relativen Pfad durch), deshalb zählt "Uebungsblaetter/Loesung03.pdf".
        regeln = {"ausschluss_stichworte": ["loesung"]}
        self.assertIsNotNone(
            filetypes.datei_ueberspringen("Uebungsblaetter/Loesung03.pdf", regeln))
        self.assertIsNone(filetypes.datei_ueberspringen("Uebungsblaetter/Blatt03.pdf",
                                                          regeln))

    def test_auswahl_sperrt_nicht_gewaehlte_endungen(self):
        regeln = {"endungen": [".pdf"]}
        self.assertIsNotNone(filetypes.datei_ueberspringen("scan.psb", regeln))
        self.assertIsNone(filetypes.datei_ueberspringen("Blatt03.pdf", regeln))

    def test_unbekannte_gewahlte_endung_ist_erlaubt(self):
        """Wer .psb ankreuzt, meint es – eine stille Regel, die die Auswahl
        verwirft, wäre schlimmer als eine unbekannte Endung."""
        regeln = {"endungen": [".psb"]}
        self.assertIsNone(filetypes.datei_ueberspringen("scan.psb", regeln))
