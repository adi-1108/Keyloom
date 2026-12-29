"""Local contract tests. Each case gets an isolated library and never posts a key."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

EXE = os.environ.get(
    "KEYLOOM_TEST_EXE",
    str(
        Path(__file__).resolve().parent.parent
        / ".build/Keyloom.app/Contents/MacOS/Keyloom"
    ),
)


class Contract(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)

    def cli(self, *args, data=None, status=0):
        p = subprocess.run(
            [EXE, *args],
            input=json.dumps(data) if data is not None else "",
            text=True,
            capture_output=True,
            timeout=5,
            check=False,
            env=dict(os.environ, KEYLOOM_HOME=self.home.name),
        )
        self.assertEqual(p.returncode, status, p.stderr or p.stdout)
        return json.loads(p.stderr if status else p.stdout)

    def test_agent_snapshot_and_conflicting_writer(self):
        snap = self.cli("snapshot")
        self.assertEqual(snap["library"], self.cli("export"))
        self.assertIn("snapshot", self.cli("capabilities")["commands"])
        self.cli("enable", "quick-note", "--expect", snap["revision"])
        self.cli(
            "apply", "-", "--expect", snap["revision"], data=snap["library"], status=1
        )
        self.assertTrue(self.cli("snapshot")["library"]["rules"][0]["enabled"])

    def test_doctor_sanitizes_invalid_library(self):
        doc = self.cli("export")
        doc["rules"][0].update(name="secret identifier", trigger="bad")
        (Path(self.home.name) / "rules.json").write_text(json.dumps(doc))
        result = self.cli("doctor", status=1)
        self.assertNotIn("secret", json.dumps(result))

    def test_isolation_blocks_all_live_commands(self):
        for args in [
            ("--live-check",),
            ("pause",),
            ("start",),
            ("stop",),
            ("run", "quick-note", "--expect", "abc"),
            ("live-check",),
        ]:
            with self.subTest(args=args):
                self.assertIn("KEYLOOM_HOME", self.cli(*args, status=1)["error"])

    def test_isolation_never_launches_menu_bar(self):
        for args in [
            ("--menu-bar",),
            ("--menu-bar", "unused"),
            ("--menu-bar-after-quit", "99999"),
            ("--menu-bar-after-quit", "99999", "00000000-0000-0000-0000-000000000001"),
            ("--after-quit", "99999", "00000000-0000-0000-0000-000000000001"),
        ]:
            self.assertIn("error", self.cli(*args, status=1))

    def test_doctor_is_read_only_and_private(self):
        doc = self.cli("export")
        root = Path(self.home.name)
        doc["rules"] = [
            dict(
                doc["rules"][0],
                name="do not expose",
                enabled=True,
                scope="test.keyloom.missing",
                actions=[{"kind": "text", "value": "sensitive text"}],
            ),
            dict(doc["rules"][1], device="65534:65533", enabled=True, target="button4"),
        ]
        (root / "rules.json").write_text(json.dumps(doc))
        before = (root / "rules.json").read_bytes()
        check = self.cli("doctor")
        self.assertEqual(check["missingApps"], ["test.keyloom.missing"])
        self.assertFalse(check["appRunning"])
        self.assertEqual(check["permissions"]["accessibility"], "unknown")
        self.assertFalse(check["ready"])
        self.assertEqual(
            next(k for k in check["devices"] if k["id"] == "65534:65533")["state"],
            "Disconnected",
        )
        self.assertNotIn("sensitive text", json.dumps(check))
        self.assertNotIn("do not expose", json.dumps(check))
        self.assertEqual(list(root.iterdir()), [root / "rules.json"])
        self.assertEqual((root / "rules.json").read_bytes(), before)

    def test_hold_settings(self):
        r = {
            "id": "pad",
            "kind": "remap",
            "name": "Pad",
            "trigger": "2",
            "device": "123:456",
            "enabled": True,
            "target": "f16",
            "hold": "leftShift",
            "holdMS": 250,
            "scope": "org.example.Edit",
        }
        doc = {"version": 1, "rules": [r]}
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        self.assertEqual(self.cli("plan", "pad")["holdMS"], 250)
        self.assertFalse(self.cli("simulate", "2", "--device", "123:456")["matched"])
        hit = self.cli("simulate", "2", "--device", "123:456", "org.example.Edit")
        self.assertEqual(
            (hit["target"], hit["hold"], hit["holdMS"]), ("f16", "leftShift", 250)
        )
        for bad in [
            {"device": ""},
            {"hold": "bad"},
            {"holdMS": 99},
            {"holdMS": 1500},
            {"hold": ""},
            {"hold": "f16"},
            {"kind": "macro", "target": "", "device": ""},
        ]:
            self.assertIn(
                "error",
                self.cli(
                    "validate", "-", data=dict(doc, rules=[dict(r, **bad)]), status=1
                ),
            )
        doc["rules"].append(dict(r, id="other", scope=""))
        self.assertIn("error", self.cli("validate", "-", data=doc, status=1))

    def test_examples(self):
        library = self.cli("export")
        self.assertEqual(library["version"], 1)
        self.assertTrue(all(not r["enabled"] for r in library["rules"]))
        self.assertTrue(self.cli("validate", "-", data=library)["valid"])
        self.assertFalse((Path(self.home.name) / "rules.json").exists())
        self.assertGreater(len(self.cli("keys")), 95)

    def test_transaction(self):
        revision = self.cli("status")["revision"]
        library = self.cli("export")
        library["rules"][0]["enabled"] = True
        self.assertTrue(
            self.cli("apply", "-", "--expect", revision, data=library)["saved"]
        )
        self.assertIn(
            "error",
            self.cli("apply", "-", "--expect", revision, data=library, status=1),
        )
        self.assertEqual(self.cli("export"), library)
        self.assertEqual(
            (Path(self.home.name) / "rules.json").stat().st_mode & 0o777, 0o600
        )
        plan = self.cli("plan", library["rules"][0]["id"])
        self.assertGreater(len(plan["steps"]), 0)

    def test_malformed(self):
        doc = self.cli("export")
        doc["rules"][0]["actions"][0]["kind"] = "shell"
        self.assertIn("error", self.cli("validate", "-", data=doc, status=1))
        self.assertIn(
            "error",
            self.cli(
                "validate", "-", data={"version": 1, "rules": [], "typo": 1}, status=1
            ),
        )
        self.assertFalse((Path(self.home.name) / "rules.json").exists())

    def test_quick_recording(self):
        doc = self.cli("export")
        main = doc["rules"][0]
        main.update(
            enabled=True,
            trigger="ctrl+f1",
            actions=[{"kind": "quick", "value": "opt+f1"}],
        )
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        self.assertEqual(self.cli("simulate", "ctrl+f1")["steps"][0]["op"], "quick")
        self.assertEqual(self.cli("simulate", "opt+f1")["operation"], "replay")
        main["actions"] = [{"kind": "maestro", "value": "obsolete"}]
        self.assertIn("error", self.cli("validate", "-", data=doc, status=1))

    def test_native_interactive(self):
        doc = self.cli("export")
        main = doc["rules"][0]
        for op in [
            "history",
            "savedClips",
            "webSearch",
            "findMacro",
            "switchApp",
            "switchWindow",
        ]:
            main["actions"] = [{"kind": op, "value": ""}]
            self.assertTrue(self.cli("validate", "-", data=doc)["valid"])
        main["scope"] = "org.test.Editor"
        main["actions"] = [
            {"kind": "imageClick", "value": "10,20,15,AAAAAAAAAAAAAAAAAAAA"}
        ]
        self.assertIn("error", self.cli("validate", "-", data=doc, status=1))

    def test_palette(self):
        doc = self.cli("export")
        macro = dict(
            doc["rules"][0],
            trigger="a",
            leader="f13",
            group="Tools",
            alternates=["z"],
            enabled=True,
        )
        click = dict(macro, id="click", trigger="", alternates=[])
        doc["rules"] = [macro, click]
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        self.assertEqual(self.cli("simulate", "f13")["members"], [macro["id"], "click"])
        self.assertEqual(self.cli("simulate", "f13 z")["id"], macro["id"])
        self.assertFalse(self.cli("simulate", "f13 b")["matched"])
        doc["rules"].append(dict(click, id="bad", leader="", trigger="f13"))
        self.assertIn("conflictId", self.cli("validate", "-", data=doc, status=1))

    def test_palette_uses_compiled_leader_and_scope(self):
        doc = self.cli("export")
        base = dict(
            doc["rules"][0],
            enabled=True,
            group="Tools",
            leader="ctrl+opt+k",
            trigger="a",
        )
        doc["rules"] = [
            dict(base, id="hidden", enabled=False),
            base,
            dict(base, id="alias", leader="opt+ctrl+k", trigger="", alternates=["z"]),
            dict(base, id="click", trigger=""),
            dict(base, id="local", scope="com.apple.Notes"),
        ]
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        self.assertEqual(
            self.cli("simulate", "ctrl+opt+k")["members"],
            [base["id"], "alias", "click"],
        )
        self.assertEqual(self.cli("simulate", "opt+ctrl+k z")["id"], "alias")
        self.assertEqual(
            self.cli("simulate", "ctrl+opt+k", "com.apple.Notes")["members"], ["local"]
        )

    def test_routing(self):
        doc = self.cli("export")
        r = doc["rules"][0]
        r.update(enabled=True, trigger="cmd+shift+k")
        doc["rules"] = [r, dict(r, id="local", scope="com.apple.Notes")]
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        self.assertEqual(
            self.cli("simulate", "shift+cmd+k", "com.apple.Notes")["id"], "local"
        )
        self.assertEqual(self.cli("simulate", "cmd+shift+k")["id"], r["id"])
        self.assertFalse(self.cli("simulate", "cmd+g")["matched"])

    def test_invalid_does_not_replace(self):
        doc = self.cli("export")
        doc["rules"][0]["enabled"] = True
        doc["rules"].append(dict(doc["rules"][0], id="duplicate"))
        self.assertIn(
            "error",
            self.cli(
                "apply",
                "-",
                "--expect",
                self.cli("status")["revision"],
                data=doc,
                status=1,
            ),
        )
        self.assertFalse((Path(self.home.name) / "rules.json").exists())

    def test_minimal_agent_document(self):
        library = {
            "version": 1,
            "rules": [
                {
                    "id": "quiet",
                    "name": "Quiet",
                    "kind": "macro",
                    "trigger": "f14",
                    "actions": [{"kind": "text", "value": "hi"}],
                },
                {
                    "id": "caps",
                    "name": "Escape",
                    "kind": "remap",
                    "trigger": "caps",
                    "target": "escape",
                },
            ],
        }
        revision = self.cli("status")["revision"]
        self.cli("apply", "-", "--expect", revision, data=library)
        stored = self.cli("export")
        self.assertEqual(self.cli("status")["enabled"], 0)
        self.assertFalse(stored["rules"][0]["enabled"])
        self.assertEqual(stored["rules"][1]["scope"], "")
        self.assertEqual(stored["rules"][1]["actions"], [])
        self.assertFalse(self.cli("simulate", "f14")["matched"])

    def test_device_scoped_simulation(self):
        doc = self.cli("export")
        r = next(rule for rule in doc["rules"] if rule["kind"] == "remap")
        r.update(enabled=True, device="123:456")
        self.cli("apply", "-", "--expect", self.cli("status")["revision"], data=doc)
        match = self.cli("simulate", "caps", "--device", "123:456")
        self.assertTrue(match["matched"])
        self.assertEqual(match["name"], r["name"])
        self.assertEqual(match["target"], "escape")
        self.assertFalse(self.cli("simulate", "caps", "--device", "123:457")["matched"])

    def test_named_conflict(self):
        doc = self.cli("export")
        original = doc["rules"][0]
        original.update(id="3404d907-6fba-4142-a90b-764e3a02d911", enabled=True)
        doc["rules"].append(dict(original, name="Second rule", id="second"))
        error = self.cli("validate", "-", data=doc, status=1)["error"]
        self.assertIn(original["name"], error)

    def test_web_address_error_has_location(self):
        doc = self.cli("export")
        doc["rules"][0]["actions"][1] = {
            "kind": "url",
            "value": "https://a:b@example.org",
        }
        error = self.cli("validate", "-", data=doc, status=1)["error"]
        self.assertIn(doc["rules"][0]["name"], error)
        self.assertIn("Step 2", error)

    def test_nested_unknown_field(self):
        doc = self.cli("export")
        doc["rules"][0]["actions"][0]["timeoutt"] = 12
        self.assertIn("error", self.cli("validate", "-", data=doc, status=1))

    def test_device_catalog_and_schema(self):
        self.assertIsInstance(self.cli("devices"), list)
        schema = self.cli("schema")
        self.assertNotIn("enabled", schema["$defs"]["rule"]["required"])
        self.assertFalse(schema["$defs"]["action"]["additionalProperties"])

    def test_schema_contract(self):
        try:
            from jsonschema import Draft202012Validator
        except ImportError:
            self.skipTest("Install jsonschema for the optional schema comparison")
        validator = Draft202012Validator(self.cli("schema"))
        validator.validate(self.cli("export"))
        rule = {
            "id": "p",
            "kind": "remap",
            "name": "Pad",
            "trigger": "1",
            "target": "f14",
            "scope": "app.example",
            "hold": "leftShift",
            "holdMS": 300,
            "device": "12:34",
        }
        for changes, allowed in [
            ({}, True),
            ({"holdMS": 99}, False),
            ({"hold": ""}, False),
            ({"device": ""}, False),
            ({"hold": "", "holdMS": 0, "scope": ""}, True),
        ]:
            document = {"version": 1, "rules": [dict(rule, **changes)]}
            self.assertEqual(validator.is_valid(document), allowed)
            self.cli("validate", "-", data=document, status=0 if allowed else 1)

    def test_oversized_library_is_rejected(self):
        doc = {"version": 1, "rules": [], "padding": "z" * 1048576}
        self.assertIn("1 MiB", self.cli("validate", "-", data=doc, status=1)["error"])

    def test_agent_mutation_and_backup(self):
        r = {
            "id": "esc",
            "kind": "remap",
            "name": "ESC",
            "trigger": "f15",
            "target": "escape",
        }
        revision = self.cli("status")["revision"]
        saved = self.cli("upsert", "-", "--expect", revision, data=r)
        self.assertFalse(self.cli("simulate", "f15", "--device", "0:0")["matched"])
        on = self.cli("enable", "esc", "--expect", saved["revision"])
        self.assertTrue(self.cli("simulate", "f15", "--device", "0:0")["matched"])
        off = self.cli("disable", "esc", "--expect", on["revision"])
        self.cli("remove", "esc", "--expect", off["revision"])
        previous = json.loads(
            (Path(self.home.name) / "rules.previous.json").read_text()
        )
        self.assertEqual(previous["rules"][-1]["id"], "esc")
        self.assertFalse(previous["rules"][-1]["enabled"])
        self.assertEqual(len(self.cli("export")["rules"]), len(previous["rules"]) - 1)

    def test_structured_error(self):
        doc = self.cli("export")
        doc["rules"][0]["actions"][0] = {"kind": "wait", "value": "-3"}
        error = self.cli("validate", "-", data=doc, status=1)
        self.assertEqual((error["ruleId"], error["step"]), ("quick-note", 1))


if __name__ == "__main__":
    unittest.main()
