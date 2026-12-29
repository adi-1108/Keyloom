import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
import migrate


class ImportTest(unittest.TestCase):
    def test_convert(self):
        codes = {105: "f13", 0: "a", 8: "c"}
        macro = {
            "UID": "x",
            "Name": "Example",
            "Triggers": [{"MacroTriggerType": "HotKey", "KeyCode": 0, "Modifiers": 0}],
            "Actions": [
                {"MacroActionType": "SimulateKeystroke", "KeyCode": 8, "Modifiers": 256}
            ],
        }
        group = {
            "Name": "App",
            "Macros": [macro],
            "Activate": "OnceWithPalette",
            "KeyCode": 105,
            "Targeting": {
                "Targeting": "Included",
                "TargetingApps": [{"BundleIdentifier": "test.App"}],
            },
        }
        rows = migrate.macros([group], codes, "20000101-000000")
        self.assertEqual(len(rows), 1)
        self.assertEqual(
            (rows[0]["scope"], rows[0]["leader"], rows[0]["trigger"]),
            ("test.App", "f13", "a"),
        )
        self.assertEqual(rows[0]["actions"], [{"kind": "key", "value": "cmd+c"}])
        group["IsActive"] = False
        self.assertFalse(
            migrate.macros([group], codes, "20000101-000000")[0]["enabled"]
        )

    def test_native(self):
        table = {
            "ClipboardHistorySwitcher": "history",
            "WindowSwitcher": "switchWindow",
            "ProgramSwitcher": "switchApp",
            "TriggerByName": "findMacro",
            "ClipboardSwitcherPaste": "savedClips",
            "Search": "webSearch",
        }
        for old, new in table.items():
            m = {"Actions": [{"MacroActionType": old}], "Triggers": []}
            self.assertEqual(migrate.translate(m, {}, {}, "")[0]["kind"], new)
        m = {
            "Actions": [
                {"MacroActionType": "QuickMacro", "KeyCode": 122, "Modifiers": 2048}
            ],
            "Triggers": [],
        }
        self.assertEqual(
            migrate.translate(m, {122: "f1"}, {}, ""),
            [{"kind": "quick", "value": "opt+f1"}],
        )
        with self.assertRaises(ValueError):
            migrate.translate(
                {"Actions": [{"MacroActionType": "Unknown"}], "Triggers": []},
                {},
                {},
                "",
            )

    def test_embedded_image(self):
        m = {
            "Actions": [
                {
                    "MacroActionType": "MouseMoveAndClick",
                    "Relative": "Image",
                    "Image": b"tiff",
                    "Fuzz": 15,
                    "VerticalPositionExpression": "50",
                    "HorizontalPositionExpression": "30",
                    "MouseDrag": "None",
                    "ClickCount": 1,
                }
            ],
            "Triggers": [],
        }
        self.assertEqual(
            migrate.translate(m, {}, {}, ""),
            [{"kind": "imageClick", "value": "30,50,15,dGlmZg=="}],
        )

    def test_device(self):
        d = {
            "identifiers": {"vendor_id": 1, "product_id": 2, "is_keyboard": True},
            "simple_modifications": [
                {
                    "from": {"key_code": "keypad_hyphen"},
                    "to": [{"pointing_button": "button4"}],
                }
            ],
        }
        rows = migrate.karabiner(
            {"profiles": [{"name": "test", "selected": True, "devices": [d]}]}
        )
        self.assertEqual(
            (rows[0]["trigger"], rows[0]["device"], rows[0]["target"]),
            ("keypadMinus", "1:2", "button4"),
        )

    def test_unknown_input_fails_closed(self):
        with self.assertRaises(ValueError):
            migrate.chord({"KeyCode": 901}, {})
        with self.assertRaises(ValueError):
            migrate.chord({"KeyCode": 1, "Modifiers": 1}, {1: "s"})


if __name__ == "__main__":
    unittest.main()
