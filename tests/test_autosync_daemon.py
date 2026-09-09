import json
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

import autosync as amod
import autosync_daemon as daemon
from autosync import _erledigt_key


def schreibe_config(inhalt):
    d = tempfile.TemporaryDirectory()
    cfg = Path(d.name) / "config.json"
    cfg.write_text(json.dumps(inhalt))
    return d, cfg


class DaemonTest(unittest.TestCase):
    def test_termin_aus_config(self):
        d, cfg = schreibe_config({
            "fach": [{"id": 1, "plan": {"dienstag": "08:00"}}],
        })
        try:
            with mock.patch.object(daemon, "CONFIG", cfg):
                now = datetime(2026, 9, 6, 12, 0)  # Sonntag
                nxt = daemon.naechster_termin(now)
                self.assertIsNotNone(nxt)
                self.assertGreater(nxt, now)
                self.assertEqual(nxt.weekday(), 1)  # Dienstag
                self.assertEqual(nxt.strftime("%H:%M"), "08:00")
        finally:
            d.cleanup()

    def test_kein_plan_kein_termin(self):
        d, cfg = schreibe_config({"fach": [{"id": 1, "plan": {}}]})
        try:
            with mock.patch.object(daemon, "CONFIG", cfg):
                self.assertIsNone(daemon.naechster_termin(datetime(2026, 9, 6, 12, 0)))
        finally:
            d.cleanup()

    def test_run_einmal_ohne_offenem_slot_kein_sync(self):
        # Sonntag, Plan=Di: der letzte Di-Slot (01.09. 08:00) ist erledigt → nichts tun
        d, cfg = schreibe_config({
            "fach": [{"id": 1, "name": "Test", "plan": {"dienstag": "08:00"}}],
        })
        state_path = Path(d.name) / "state.json"
        state_path.write_text(json.dumps(
            {"1": _erledigt_key(datetime(2026, 9, 1, 8, 0))}))
        try:
            with mock.patch.object(daemon, "CONFIG", cfg), \
                 mock.patch.object(daemon, "STATE", state_path), \
                 mock.patch.object(amod, "STATE", state_path), \
                 mock.patch.object(amod, "MARKER_DIR", Path(d.name)), \
                 mock.patch.object(amod, "SYNC_LOCK", Path(d.name) / ".sync_lock"), \
                 mock.patch.object(amod, "SYNC_PACE", Path(d.name) / ".autosync_pace.json"), \
                 mock.patch.object(amod, "LOG", Path(d.name) / "autosync.log"), \
                 mock.patch.object(daemon.subprocess, "run") as run:
                daemon._run_einmal(datetime(2026, 9, 6, 12, 0))
                run.assert_not_called()
        finally:
            d.cleanup()

    def test_verschlafter_slot_wird_nachgeholt(self):
        # Mittwoch 09:00, Plan=Di 08:00 nicht erledigt → Sync läuft (Marker + State)
        d, cfg = schreibe_config({
            "fach": [{"id": 1, "name": "Test", "plan": {"dienstag": "08:00"}}],
        })
        state_path = Path(d.name) / "state.json"
        state_path.write_text(json.dumps({}))
        try:
            with mock.patch.object(daemon, "CONFIG", cfg), \
                 mock.patch.object(daemon, "STATE", state_path), \
                 mock.patch.object(amod, "STATE", state_path), \
                 mock.patch.object(amod, "MARKER_DIR", Path(d.name)), \
                 mock.patch.object(amod, "SYNC_LOCK", Path(d.name) / ".sync_lock"), \
                 mock.patch.object(amod, "SYNC_PACE", Path(d.name) / ".autosync_pace.json"), \
                 mock.patch.object(amod, "LOG", Path(d.name) / "autosync.log"), \
                 mock.patch.object(daemon, "_holeAutoLoginDaten", return_value=None), \
                 mock.patch.object(daemon.subprocess, "run") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = "sync ok\n"
                daemon._run_einmal(datetime(2026, 9, 9, 9, 0))  # Mittwoch
                run.assert_called_once()
                args = run.call_args.args[0]
                self.assertIn("--fach-id", args)
                self.assertTrue(args[args.index("--fach-id") + 1] == "1")
                state = json.loads(state_path.read_text())
                self.assertEqual(state["1"], _erledigt_key(datetime(2026, 9, 8, 8, 0)))
        finally:
            d.cleanup()


if __name__ == "__main__":
    unittest.main()