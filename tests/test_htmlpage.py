import unittest
import urllib.error
import urllib.request

from iliascore.quellen import website as htmlpage
from iliascore import tls
from iliascore.quellen import nextcloud as weblink


class HtmlpageTest(unittest.TestCase):
    def test_is_supported(self):
        self.assertTrue(htmlpage.is_supported("http://x.de/kurs"))
        self.assertTrue(htmlpage.is_supported("https://wiki.uni-freiburg.de/teaching/Kurs"))
        self.assertFalse(htmlpage.is_supported("ilias.uni-freiburg.de/kurs"))
        self.assertFalse(htmlpage.is_supported(""))

    def test_nextcloud_kein_html(self):
        # Nextcloud-Shares gehören zum weblink-Modul, nicht zu htmlpage.
        link = "https://nc.informatik.uni-freiburg.de/index.php/s/X9y4R5pETa7q9eS"
        self.assertTrue(weblink.is_supported(link))
        self.assertFalse(weblink.is_supported("https://wiki.uni-freiburg.de/teaching/Kurs"))

    def test_parse_pdf_links(self):
        html = """
        <html><body>
          <a href="folien/vorlesung-01.pdf">Folien</a>
          <a href="https://ex.org/uebungen/blatt-01.pdf">Blatt</a>
          <a href="/docs/datei.PDF">Grosse Endung</a>
          <a href="datei.pdf?token=abc">Query-Suffix</a>
          <a href="seite.html?file=skript.pdf">Kein direkter PDF-Link</a>
          <a href="video.mp4">kein PDF</a>
        </body></html>
        """
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual(len(result), 4)
        urls = {u for _, _, u in result}
        self.assertIn("https://ex.org/kurs/folien/vorlesung-01.pdf", urls)
        self.assertIn("https://ex.org/kurs/datei.pdf?token=abc", urls)
        # Ordner werden aus dem URL-Pfad abgeleitet
        folders = {f for f, _, _ in result}
        self.assertIn("kurs/folien", folders)
        self.assertIn("uebungen", folders)

    def test_parse_multi_format_links(self):
        html = """
        <html><body>
          <a href="code/starter.zip">Starter Code</a>
          <a href="uebung.py">Python Skript</a>
          <a href="demo.ipynb">Jupyter Notebook</a>
          <a href="code/isrs_blatt5.reti">RETI-Code</a>
          <a href="audio.mp3">Ignoriertes Audio</a>
        </body></html>
        """
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual(len(result), 4)
        names = {name for _, name, _ in result}
        self.assertIn("starter.zip", names)
        self.assertIn("uebung.py", names)
        self.assertIn("demo.ipynb", names)
        self.assertIn("isrs_blatt5.reti", names)
        self.assertNotIn("audio.mp3", names)

    def test_direct_pdf_entry(self):
        e = htmlpage._direct_pdf_entry("https://x.y/skript/folien/vorlesung-01.pdf")
        self.assertIsNotNone(e)
        folder, name, url = e
        self.assertEqual(folder, "skript/folien")
        self.assertEqual(name, "vorlesung-01.pdf")

    def test_direct_pdf_entry_rejected(self):
        self.assertIsNone(htmlpage._direct_pdf_entry("https://x.y/kursseite"))
        self.assertIsNone(htmlpage._direct_pdf_entry("relative/pfad.pdf"))

    def test_parse_ignoriert_html_kommentare(self):
        # Vorlesungsseiten legen kommende Blätter als auskommentierte Zeilen an
        # (z.B. home.mathematik.uni-freiburg.de/klemm/WS26/Logik.html). Diese
        # Links existieren noch nicht und dürfen keine 404-Fehler erzeugen.
        html = """
        <html><body>
          <a href="Blatt0.pdf">Blatt 0</a>
          <!-- <a href="Blatt2.pdf">Blatt 2</a>
               <a href="Blatt3.pdf">Blatt 3</a> -->
          <a href="Skript.pdf">Skript</a>
          <!-- <a href="Blatt 1.pdf">Blatt 1</a> -->
        </body></html>
        """
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual({n for _, n, _ in result}, {"Blatt0.pdf", "Skript.pdf"})

    def test_parse_nicht_geschlossener_kommentar(self):
        html = '<a href="ok.pdf">ok</a><!-- <a href="weg.pdf">weg</a>'
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual([n for _, n, _ in result], ["ok.pdf"])

    def test_parse_kodiert_leerzeichen(self):
        # "Blatt 1.pdf" ist als href ungültig und ließ urllib mit InvalidURL
        # scheitern, bevor ein Request rausging.
        html = '<a href="Blatt 1.pdf">Blatt 1</a>'
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual(
            result,
            [("kurs", "Blatt 1.pdf", "https://ex.org/kurs/Blatt%201.pdf")],
        )

    def test_parse_kodiert_nicht_doppelt(self):
        html = '<a href="Blatt%201.pdf">Blatt 1</a>'
        result = htmlpage.parse_pdf_links(html, "https://ex.org/kurs/")
        self.assertEqual(result[0][2], "https://ex.org/kurs/Blatt%201.pdf")


class TlsFetchRetryTest(unittest.TestCase):
    """tls.fetch wiederholt transiente Fehler (503/Timeout) mit Backoff."""

    class FakeAntwort:
        def __init__(self, status: int, data: bytes, headers=None):
            self.status = status
            self._data = data
            self.headers = headers or {}

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self):
            return self._data

    def _patche_urlopen(self, codes):
        """tls.urlopen durch stub ersetzen: erste Status hier, dann Erfolg."""
        self._aufrufe = []

        def urlopen_stub(req, timeout):
            self._aufrufe.append(timeout)
            code = codes.pop(0) if codes else 200
            if code != 200:
                raise urllib.error.HTTPError(
                    req.full_url if hasattr(req, "full_url") else "url",
                    code, "Fehler", {"Content-Type": "text/plain"}, None,
                )
            return self.FakeAntwort(code, b"%PDF-ok", {"Content-Type": "text/plain"})

        tls.urlopen = urlopen_stub

    def tearDown(self):
        tls.urlopen = urllib.request.urlopen

    def test_503_wird_wiederholt_dann_erfolg(self):
        self._patche_urlopen([503, 503, 200])
        req = urllib.request.Request("https://x.example/blatt.pdf")
        status, data, _ = tls.fetch(req, timeout=30.0)
        self.assertEqual(status, 200)
        self.assertEqual(data, b"%PDF-ok")
        self.assertEqual(len(self._aufrufe), 3)

    def test_404_wird_sofort_durchgereicht(self):
        self._patche_urlopen([404])
        req = urllib.request.Request("https://x.example/fehlt.pdf")
        with self.assertRaises(urllib.error.HTTPError):
            tls.fetch(req, timeout=30.0)
        self.assertEqual(len(self._aufrufe), 1)

    def test_timeout_wird_wiederholt(self):
        were = {"zeit": [0.0]}

        def urlopen_timeout(req, timeout):
            were["zeit"][0] += 1
            if were["zeit"][0] < 3:
                raise TimeoutError("Sockettimeout")
            return self.FakeAntwort(200, b"ok")

        tls.urlopen = urlopen_timeout
        req = urllib.request.Request("https://x.example/lang.pdf")
        status, data, _ = tls.fetch(req, timeout=5.0)
        self.assertEqual(status, 200)
        self.assertEqual(were["zeit"][0], 3)


if __name__ == "__main__":
    unittest.main()

def test_html_parser_dekodiert_echte_anker_und_basis():
    html = """
        <base href = "/material/">
        <a data-href="/falsch.pdf">Ohne echten Link</a>
        <a href = Übung.pdf?x=1&amp;y=2>Material</a>
        <a href="video.mp4">Video</a>
    """
    links = htmlpage.parse_pdf_links(html, "https://example.org/kurs/", {".pdf", ".mp4"})
    assert {name: url for _, name, url in links} == {
        "Übung.pdf": "https://example.org/material/%C3%9Cbung.pdf?x=1&y=2",
        "video.mp4": "https://example.org/material/video.mp4",
    }
