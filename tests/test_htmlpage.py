import unittest

from iliascore import htmlpage
from iliascore import weblink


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

    def test_direct_pdf_entry(self):
        e = htmlpage._direct_pdf_entry("https://x.y/skript/folien/vorlesung-01.pdf")
        self.assertIsNotNone(e)
        folder, name, url = e
        self.assertEqual(folder, "skript/folien")
        self.assertEqual(name, "vorlesung-01.pdf")

    def test_direct_pdf_entry_rejected(self):
        self.assertIsNone(htmlpage._direct_pdf_entry("https://x.y/kursseite"))
        self.assertIsNone(htmlpage._direct_pdf_entry("relative/pfad.pdf"))


if __name__ == "__main__":
    unittest.main()