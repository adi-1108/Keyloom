"""Convert a private configuration snapshot. Never edits or executes the source apps."""

import argparse
import base64
import json
import os
import plistlib
import subprocess
from collections import Counter
from pathlib import Path

MOD = [(4096, "ctrl"), (2048, "opt"), (512, "shift"), (256, "cmd")]
NAMES = {
    "keypad_hyphen": "keypadMinus",
    "keypad_plus": "keypadPlus",
    "caps_lock": "caps",
    "return_or_enter": "return",
    "delete_or_backspace": "delete",
}
FILTERS = {
    "OCRImage": "ocr",
    "InsertText": "display",
    "ResizeImage": "resize",
    "OpenURL": "translate",
}
FALLBACK = {
    "Search": "Search the web",
    "TriggerByName": "Trigger macro by name",
    "ClipboardSwitcherPaste": "Paste from clipboard switcher",
    "WindowSwitcher": "Window switcher",
    "ProgramSwitcher": "Application switcher",
    "ClipboardHistorySwitcher": "Clipboard history",
}


def chord(item, codes):
    bits = item.get("Modifiers", 0)
    code = item["KeyCode"]
    # Carbon numeric keypad and function indicators are reconstructed on output.
    if code not in codes or bits & ~(0x30000 | sum(k for k, _ in MOD)):
        raise ValueError(f"Unrecognized physical key {code}, modifiers {bits}")
    return "+".join([name for k, name in MOD if bits & k] + [codes[code]])


def karabiner(cfg):
    result = []
    for p in cfg["profiles"]:
        if p.get("complex_modifications", {}).get("rules") or p.get("fn_function_keys"):
            raise ValueError("This profile needs a complex mapping translator.")
        for d in [p] + p.get("devices", []):
            dev = d.get("identifiers")
            scope = f"{dev['vendor_id']}:{dev['product_id']}" if dev else ""
            for item in d.get("simple_modifications", []):
                if (
                    list(item["from"]) != ["key_code"]
                    or len(item["to"]) != 1
                    or len(item["to"][0]) != 1
                ):
                    raise ValueError("Mapping requires manual review")
                source = item["from"]["key_code"]
                dest = item["to"][0]
                target = dest.get("key_code") or dest["pointing_button"]
                source = NAMES.get(source, source)
                target = NAMES.get(target, target)
                name = (
                    f"Mouse button {target[6:]}"
                    if target.startswith("button")
                    else target.upper()
                )
                result.append(
                    {
                        "id": f"ke-{len(result) + 1}-{source}",
                        "kind": "remap",
                        "name": f"{source} → {name}",
                        "enabled": p.get("selected", False),
                        "device": scope,
                        "trigger": source,
                        "target": target,
                        "group": p["name"],
                    }
                )
    return result


def act(kind, value):
    return {"kind": kind, "value": value}


def translate(m, codes, index, batch, param=None):
    actions = [a for a in m["Actions"] if a.get("IsActive", True)]

    standalone = {
        "ClipboardHistorySwitcher": "history",
        "WindowSwitcher": "switchWindow",
        "ProgramSwitcher": "switchApp",
        "TriggerByName": "findMacro",
        "ClipboardSwitcherPaste": "savedClips",
        "Search": "webSearch",
    }

    if any(t["MacroTriggerType"] == "ClipboardFilter" for t in m["Triggers"]):
        if any(a["MacroActionType"] == "OpenURL" for a in actions):
            return [act("filter", "translate")]
        ops = []
        for a in actions:
            op = (
                a.get("TransformAction")
                or a.get("ResizeAction")
                or a.get("Action")
                or FILTERS.get(a["MacroActionType"])
            )
            if a["MacroActionType"] == "InsertText":
                op = "display"
            if not op:
                raise ValueError("Unsupported clipboard filter")
            ops.append(act("filter", op))
        return ops
    steps = []
    for a in actions:
        kind = a["MacroActionType"]
        if kind == "SimulateKeystroke" and a.get("TargetingType", "Front") == "Front":
            steps.append(act("key", chord(a, codes)))
        elif kind == "ActivateApplication":
            steps.append(act("app", a["Application"]["BundleIdentifier"]))
        elif (
            kind == "SafariControl"
            and a.get("WebBrowser") == "Google Chrome"
            and a["Command"] == "NewTab"
        ):
            steps.append(act("chrome", a["Argument"]))
        elif kind == "SwitchToLastApplication":
            steps.append(act("previous", ""))
        elif kind == "Pause" and a["Unit"] == "Hundredths":
            steps.append(act("wait", str(int(a["Time"]) * 10)))
        elif kind == "SetClipboardToText" and a["Text"] == "%Variable%EffectName%":
            steps.append(
                act("clipboard", param if param is not None else "%Parameter%")
            )
        elif kind == "ExecuteSubroutine" and param is None:
            target = index[a["MacroUID"]]
            sub = translate(target, codes, index, batch, a["Parameters"][0])
            steps.extend(sub)
        elif kind in standalone:
            if kind == "Search" and a.get("URL") not in (
                None,
                "http://www.google.com/search?q=%Search%",
                "https://www.google.com/search?q=%Search%",
            ):
                raise ValueError("Custom search URL needs review")
            steps.append(act(standalone[kind], ""))
        elif kind == "QuickMacro":
            steps.append(act("quick", chord(a, codes)))
        elif kind == "SetVariableToText" and a.get("Text") == "%CurrentMouse%":
            # The runner saves the pointer at the beginning of a drag workflow.
            continue
        elif (
            kind == "MouseMoveAndClick"
            and not a.get("Button")
            and not a.get("Modifiers")
        ):
            x, y = (
                int(a["HorizontalPositionExpression"]),
                int(a["VerticalPositionExpression"]),
            )
            if (
                a["Relative"] == "Image"
                and a["MouseDrag"] == "None"
                and a["ClickCount"] == 1
            ):
                blob = base64.b64encode(a["Image"]).decode("ascii")
                steps.append(act("imageClick", f"{x},{y},{a['Fuzz']},{blob}"))
            elif a["Relative"] == "Absolute" and a["MouseDrag"] == "Hold":
                steps.append(act("dragFrom", f"{x},{y}"))
            elif a["Relative"] == "Absolute" and a["MouseDrag"] == "None":
                steps.append(act("clickAt", f"{x},{y},{a['ClickCount']}"))
            else:
                raise ValueError("Unsupported mouse gesture")
        elif kind == "InsertText" and a.get("Action") == "ByPasting":
            steps.extend([act("clipboard", a["Text"]), act("key", "cmd+v")])
        elif (
            kind == "UseVariable"
            and a.get("Action") == "SetMouse"
            and steps
            and steps[-1]["kind"] == "dragFrom"
        ) or (
            kind == "PauseUntil"
            and steps
            and steps[-1]["kind"] == "dragFrom"
            and a["Conditions"]["ConditionList"]
            == [{"Pressed": False, "ConditionType": "MouseButton", "Button": 0}]
        ):
            continue
        else:
            raise ValueError(f"Unsupported macro action {kind}")
    if not steps:
        raise ValueError("Empty macro")
    return steps


def macros(groups, codes, batch):
    index = {m["UID"]: m for g in groups for m in g.get("Macros", [])}
    result = []
    for g in groups:
        if not g.get("Macros"):
            continue
        target = g["Targeting"]
        if target["Targeting"] == "All":
            scope = ""
        elif target["Targeting"] == "Included" and len(target["TargetingApps"]) == 1:
            scope = target["TargetingApps"][0]["BundleIdentifier"]
        else:
            raise ValueError("Review multi-app or excluded scopes")
        leader = chord(g, codes) if g["Activate"] == "OnceWithPalette" else ""
        if not leader and g["Activate"] != "Normal":
            raise ValueError("Unsupported activation")
        for m in g["Macros"]:
            for trigger in m["Triggers"]:
                if (
                    trigger["MacroTriggerType"]
                    not in {"Subroutine", "HotKey", "ClipboardFilter", "StatusMenu"}
                    or trigger.get("FireType", "Pressed") != "Pressed"
                ):
                    raise ValueError("Unsupported trigger, review before importing")
            actions = translate(m, codes, index, batch)
            hotkeys = [
                chord(t, codes)
                for t in m["Triggers"]
                if t["MacroTriggerType"] == "HotKey"
            ]
            helper = any(t["MacroTriggerType"] == "Subroutine" for t in m["Triggers"])
            prefix = leader if not helper else ""
            kind = m["Actions"][0]["MacroActionType"]
            name = m.get("Name") or FALLBACK.get(kind, kind)
            row = {
                "id": "km-" + m["UID"].lower(),
                "kind": "macro" if hotkeys or prefix else "command",
                "enabled": bool(g.get("IsActive", True) and m.get("IsActive", True)),
                "name": name,
                "trigger": hotkeys[0] if hotkeys else "",
                "leader": prefix,
                "scope": scope,
                "actions": actions,
                "group": g["Name"],
                "columns": g.get("Theme", {}).get("Columns", 2),
                "alternates": hotkeys[1:],
                "menu": bool(g.get("DisplayInMenuBar", {}).get("Display"))
                or any(t["MacroTriggerType"] == "StatusMenu" for t in m["Triggers"]),
            }
            result.append(row)
    return result


def main():
    p = argparse.ArgumentParser()
    p.add_argument("snapshot", type=Path)
    p.add_argument(
        "--upgrade",
        type=Path,
        help="Upgrade linked actions in this library without changing other rules",
    )
    p.add_argument("--output", type=Path)
    p.add_argument(
        "--exe",
        type=Path,
        default=Path.home() / "Applications/Keyloom.app/Contents/MacOS/Keyloom",
    )
    args = p.parse_args()
    os.umask(0o077)
    folder = args.snapshot
    codes = {
        k["code"]: k["name"]
        for k in json.loads(subprocess.check_output([args.exe, "keys"], timeout=5))
    }
    groups = plistlib.loads((folder / "Keyboard Maestro Macros.plist").read_bytes())[
        "MacroGroups"
    ]
    km = macros(groups, codes, folder.name)
    ke = karabiner(json.loads((folder / "karabiner.json").read_bytes()))
    old = json.loads((folder / "Keyloom-before.json").read_bytes())
    ids = {r["id"] for r in km + ke}
    existing = [r for r in old["rules"] if r["id"] not in ids]
    new = {"version": 1, "rules": km + ke + existing}
    if len(ids) != len(km) + len(ke):
        raise ValueError("Duplicate imports")
    if args.upgrade:
        new = json.loads(args.upgrade.read_bytes())
        by_id = {r["id"]: r for r in km}
        replaced = 0
        for row in new["rules"]:
            for i, step in reversed(list(enumerate(row.get("actions", [])))):
                if step["kind"] != "maestro":
                    continue
                if step["value"].lower() != folder.name + "/" + row["id"].removeprefix(
                    "km-"
                ):
                    raise ValueError("This link belongs to a different import")
                row["actions"][i : i + 1] = by_id[row["id"]]["actions"]
                replaced += 1
        print("Replaced linked actions", replaced)
    with (args.output or folder / "converted.json").open("x") as f:
        json.dump(new, f, ensure_ascii=False, indent=2)
    print(
        "KM",
        len(km),
        "enabled",
        sum(r["enabled"] for r in km),
        "groups",
        len({r["group"] for r in km}),
    )
    print(
        "Karabiner",
        len(ke),
        "buttons",
        sum(r["target"].startswith("button") for r in ke),
    )
    print("Keyloom preserved", len(existing))
    print("First operation", dict(Counter(r["actions"][0]["kind"] for r in km)))
    print(
        "Palette macros",
        sum(bool(r["leader"]) for r in km),
        "aliases",
        sum(len(r["alternates"]) for r in km),
    )


if __name__ == "__main__":
    main()
