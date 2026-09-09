import json
import os
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

import autosync
from autosync import _erledigt_key, offener_slot, setze_erledigt


def plan(**tage):
    return {"id": 1, "plan": tage}


class OffenerSlotTest(unittest.TestCase):
    """Slot-basierte Fälligkeit: verpasste Termine verfallen nicht."""

    def test_ohne_plan_nie(self):
        sonntag = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(), {}, sonntag))

    def test_kaputte_zeit_kein_slot(self):
        sonntag = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(sonntag="08"), {}, sonntag))
        self.assertIsNone(offener_slot(plan(sonntag="99:99"), {}, sonntag))

    def test_slot_erreicht_ist_offen(self):
        now = datetime(2026, 9, 6, 12, 30)  # Sonntag
        occ = offener_slot(plan(sonntag="09:00"), {}, now)
        self.assertEqual(occ, datetime(2026, 9, 6, 9, 0))

    def test_vor_zeit_mit_erledigtem_vorherigen_slot(self):
        # Sonntag 08:00, Slot ist 09:00 → Vorwochen-Slot; erledigt → nichts offen
        state = {"1": _erledigt_key(datetime(2026, 8, 30, 9, 0))}
        now = datetime(2026, 9, 6, 8, 0)
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))

    def test_verschlafter_slot_wird_nachgeholt(self):
        # Montag 09:00, Plan war Sonntag 09:00, nicht erledigt → offen
        now = datetime(2026, 9, 7, 9, 0)  # Montag
        occ = offener_slot(plan(sonntag="09:00"), {}, now)
        self.assertEqual(occ, datetime(2026, 9, 6, 9, 0))

    def test_erledigter_slot_kein_nachholen(self):
        now = datetime(2026, 9, 7, 9, 0)  # Montag
        state = {"1": _erledigt_key(datetime(2026, 9, 6, 9, 0))}
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))

    def test_mehrere_tage_nur_offener_slot(self):
        # Do 2026-09-10: Mi-Slot (09.09.) erledigt, Mo-Slot (07.09.) offen
        state = {"1": _erledigt_key(datetime(2026, 9, 9, 8, 0))}
        now = datetime(2026, 9, 10, 9, 0)
        occ = offener_slot(plan(montag="08:00", mittwoch="08:00"), state, now)
        self.assertEqual(occ, datetime(2026, 9, 7, 8, 0))

    def test_setze_erledigt_wieder_zerstoert(self):
        now = datetime(2026, 9, 7, 9, 0)
        state = {}
        occ = offener_slot(plan(sonntag="09:00"), state, now)
        setze_erledigt(state, 1, occ)
        self.assertEqual(state["1"], _erledigt_key(datetime(2026, 9, 6, 9, 0)))
        self.assertIsNone(offener_slot(plan(sonntag="09:00"), state, now))


class LockPacingTest(unittest.TestCase):
    """Globaler Sync-Mutex + 30s-Takt (geteilt mit der App)."""

    def _patch(self, d, sperre_ok=True):
        cm = mock.patch.object(autosync, "MARKER_DIR", Path(d.name))
        self.addCleanup(cm.stop)
        cm.start()
        autosync.SYNC_LOCK = Path(d.name) / ".sync_lock"
        autosync.SYNC_PACE = Path(d.name) / ".autosync_pace.json"
        if not sperre_ok:
            Path(d.name, ".sync_lock").write_text("fremd")

    def test_lock_ist_exklusiv(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self._patch(d)
        self.assertTrue(autosync._sperre(1))
        self.assertFalse(autosync._sperre(2))  # belegt → ablehnen
        autosync._freigeben()
        self.assertFalse(Path(d.name, ".sync_lock").exists())

    def test_veralteter_lock_wird_uebernommen(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self._patch(d, sperre_ok=False)
        alter_zeit = __import__("time").time() - autosync.LOCK_VERALTET_SEKUNDEN - 60
        os.utime(Path(d.name, ".sync_lock"), (alter_zeit, alter_zeit))
        self.assertTrue(autosync._sperre(3))
        autosync._freigeben()

    def test_takt_registriert_start(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self._patch(d)
        self.assertTrue(autosync._sperre(1))
        autosync._warte_takt()
        pace = json.loads(Path(d.name, ".autosync_pace.json").read_text())
        self.assertIn("letzter_start", pace)
        autosync._freigeben()


if __name__ == "__main__":
    unittest.main()