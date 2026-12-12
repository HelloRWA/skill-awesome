#!/usr/bin/env python3
"""Configure OpenInTerminal's Finder context menu and global editor shortcut.

OpenInTerminal is a signed Finder Sync extension that adds app entries to the
Finder right-click menu (including blank-area clicks, which macOS Services /
Quick Actions cannot do). Its configuration lives in an App Group plist and is
not exposed by a CLI; this script is the deterministic way to edit it.

Only writes the App Group plist (with a timestamped backup). Restarting
cfprefsd / Finder is disruptive, so it is opt-in via --restart; otherwise the
exact commands are printed.

Requires: macOS with OpenInTerminal installed in /Applications.
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import plistlib
import shutil
import subprocess
import sys

APP_GROUP_PLIST = os.path.expanduser(
    "~/Library/Group Containers/group.wang.jianing.app.OpenInTerminal/"
    "Library/Preferences/group.wang.jianing.app.OpenInTerminal.plist"
)
OIT_APP = "/Applications/OpenInTerminal.app"
APPEX_ID = "wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension"

# Shortcut storage keys (from OpenInTerminal 2.3.x source: Constants.swift).
KEY_CUSTOM_MENU = "CustomMenuOptions"          # Data: JSON array of app dicts
KEY_APPLY_CONTEXT = "CustomMenuApplyToContext"  # Bool: show in Finder right-click
KEY_APPLY_TOOLBAR = "CustomMenuApplyToToolbar"  # Bool: show in toolbar dropdown
KEY_DEFAULT_EDITOR = "DefaultEditor"            # String: app name
KEY_EDITOR_SHORTCUT = "OIT_DefaultEditorShortcut"  # Dict: SRShortcut representation

# NSEvent modifier flags.
MODIFIERS = {
    "control": 1 << 18,  # 262144
    "ctrl": 1 << 18,
    "option": 1 << 19,   # 524288
    "alt": 1 << 19,
    "shift": 1 << 17,    # 131072
    "command": 1 << 20,  # 1048576
    "cmd": 1 << 20,
}

# kVK_ANSI_* key codes (HIToolbox Events.h), letters/digits/common punctuation.
KEY_CODES = {
    "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05,
    "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C,
    "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12,
    "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
    "9": 0x19, "7": 0x1A, "-": 0x1B, "0": 0x1D, "]": 0x1E, "o": 0x1F,
    "u": 0x20, "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26,
    "'": 0x27, "k": 0x28, ";": 0x2A, "\\": 0x2B, ",": 0x2C, "/": 0x2D,
    "m": 0x2E, ".": 0x2F,
}

RESTART_CMDS = """\
# Apply changes (quits OIT, flushes the preferences cache, restarts the extension & Finder):
killall OpenInTerminal 2>/dev/null || true
killall cfprefsd
killall OpenInTerminalFinderExtension 2>/dev/null || true
killall Finder
open -a OpenInTerminal"""


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def require_oit() -> None:
    if not os.path.isdir(OIT_APP):
        die(f"OpenInTerminal not found at {OIT_APP}. Install it first "
            "(https://github.com/Ji4n1ng/OpenInTerminal).")
    if not os.path.isfile(APP_GROUP_PLIST):
        die(f"config plist missing: {APP_GROUP_PLIST}\n"
            "Launch OpenInTerminal once so it creates its App Group container.")


def load() -> dict:
    with open(APP_GROUP_PLIST, "rb") as f:
        return plistlib.load(f)


def save(d: dict) -> str:
    backup = f"{APP_GROUP_PLIST}.bak-{datetime.datetime.now():%Y%m%d%H%M%S}"
    shutil.copy2(APP_GROUP_PLIST, backup)
    with open(APP_GROUP_PLIST, "wb") as f:
        plistlib.dump(d, f)
    return backup


def menu_options(d: dict) -> list[dict]:
    raw = d.get(KEY_CUSTOM_MENU)
    if not raw:
        return []
    try:
        opts = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        die(f"{KEY_CUSTOM_MENU} is not valid JSON; restore from a .bak file")
    return opts if isinstance(opts, list) else []


def write_menu_options(d: dict, opts: list[dict]) -> None:
    d[KEY_CUSTOM_MENU] = json.dumps(opts, separators=(",", ":")).encode("utf-8")
    d[KEY_APPLY_CONTEXT] = True
    d[KEY_APPLY_TOOLBAR] = True


def maybe_restart(do_restart: bool) -> None:
    if not do_restart:
        print("\n" + RESTART_CMDS)
        return
    for cmd in (["killall", "OpenInTerminal"], ["killall", "cfprefsd"],
                ["killall", "OpenInTerminalFinderExtension"],
                ["killall", "Finder"]):
        subprocess.run(cmd, capture_output=True)
    subprocess.run(["open", "-a", "OpenInTerminal"], check=True)
    print("\nrestarted cfprefsd, Finder extension and Finder")


def cmd_list(_args: argparse.Namespace) -> None:
    require_oit()
    d = load()
    print("custom menu:")
    for opt in menu_options(d):
        print(f"  - {opt.get('name')} ({opt.get('type')})")
    print(f"default editor: {d.get(KEY_DEFAULT_EDITOR, '(unset)')}")
    sc = d.get(KEY_EDITOR_SHORTCUT)
    if sc:
        flags = sc.get("modifierFlags", 0)
        mods = [name for name, bit in MODIFIERS.items()
                if name in ("control", "option", "shift", "command") and flags & bit]
        print(f"editor shortcut: {'+'.join(mods)}+{sc.get('characters')} "
              f"(keyCode={sc.get('keyCode')}, modifierFlags={flags})")
    else:
        print("editor shortcut: (unset)")


def cmd_add(args: argparse.Namespace) -> None:
    require_oit()
    d = load()
    opts = menu_options(d)
    if any(o.get("name") == args.name for o in opts):
        die(f"'{args.name}' is already in the custom menu")
    opts.append({"name": args.name, "type": args.type})
    write_menu_options(d, opts)
    backup = save(d)
    print(f"added '{args.name}' ({args.type}); backup: {backup}")
    maybe_restart(args.restart)


def cmd_remove(args: argparse.Namespace) -> None:
    require_oit()
    d = load()
    opts = menu_options(d)
    remaining = [o for o in opts if o.get("name") != args.name]
    if len(remaining) == len(opts):
        die(f"'{args.name}' is not in the custom menu")
    write_menu_options(d, remaining)
    backup = save(d)
    print(f"removed '{args.name}'; backup: {backup}")
    maybe_restart(args.restart)


def cmd_default_editor(args: argparse.Namespace) -> None:
    require_oit()
    d = load()
    d[KEY_DEFAULT_EDITOR] = args.name
    backup = save(d)
    print(f"default editor = '{args.name}'; backup: {backup}")
    maybe_restart(args.restart)


def build_shortcut(modifier_names: list[str], key: str) -> dict:
    flags = 0
    for m in modifier_names:
        bit = MODIFIERS.get(m.lower())
        if bit is None:
            die(f"unknown modifier '{m}' (use control, option, shift, command)")
        flags |= bit
    code = KEY_CODES.get(key.lower())
    if code is None:
        die(f"unsupported key '{key}'; supported: letters a-z, digits, "
            "and - = [ ] ; ' , . / \\")
    return {
        "characters": key.lower(),
        "charactersIgnoringModifiers": key.lower(),
        "keyCode": code,
        "modifierFlags": flags,
    }


def cmd_shortcut(args: argparse.Namespace) -> None:
    require_oit()
    shortcut = build_shortcut(args.modifiers, args.key)
    d = load()
    d[KEY_EDITOR_SHORTCUT] = shortcut
    # The hotkey fires the "default editor" action, so keep it consistent.
    if args.editor:
        d[KEY_DEFAULT_EDITOR] = args.editor
    backup = save(d)
    print(f"editor shortcut = {'+'.join(args.modifiers)}+{args.key} "
          f"{shortcut}; backup: {backup}")
    if args.editor:
        print(f"default editor = '{args.editor}'")
    print("note: verify the combo is not already used by Finder "
          "(e.g. ^⌘S toggles the sidebar); pick another combo if it conflicts")
    maybe_restart(args.restart)


def cmd_clear_shortcut(args: argparse.Namespace) -> None:
    require_oit()
    d = load()
    if KEY_EDITOR_SHORTCUT not in d:
        die("no editor shortcut is set")
    del d[KEY_EDITOR_SHORTCUT]
    backup = save(d)
    print(f"cleared editor shortcut; backup: {backup}")
    maybe_restart(args.restart)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    l = sub.add_parser("list", help="show current custom menu, default editor and shortcut")
    l.set_defaults(func=cmd_list)

    a = sub.add_parser("add", help="add an app to the Finder right-click menu")
    a.add_argument("name", help="exact app name in /Applications, e.g. 'Sublime Text'")
    a.add_argument("--type", choices=["editor", "terminal"], default="editor")
    a.add_argument("--restart", action="store_true", help="restart services now")
    a.set_defaults(func=cmd_add)

    r = sub.add_parser("remove", help="remove an app from the right-click menu")
    r.add_argument("name")
    r.add_argument("--restart", action="store_true")
    r.set_defaults(func=cmd_remove)

    e = sub.add_parser("default-editor", help="set the app used by the editor hotkey/menu")
    e.add_argument("name")
    e.add_argument("--restart", action="store_true")
    e.set_defaults(func=cmd_default_editor)

    s = sub.add_parser("shortcut", help="set the global default-editor hotkey")
    s.add_argument("modifiers", nargs="+",
                   help="modifiers, e.g. control option (control/option/shift/command)")
    s.add_argument("key", help="single key, e.g. s")
    s.add_argument("--editor", help="also set DefaultEditor to this app name")
    s.add_argument("--restart", action="store_true")
    s.set_defaults(func=cmd_shortcut)

    c = sub.add_parser("clear-shortcut", help="remove the default-editor hotkey")
    c.add_argument("--restart", action="store_true")
    c.set_defaults(func=cmd_clear_shortcut)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
