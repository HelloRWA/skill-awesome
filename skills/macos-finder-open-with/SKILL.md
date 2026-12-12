---
name: macos-finder-open-with
description: Add or remove apps (editors/terminals) in the macOS Finder right-click menu, including blank-area clicks that open the current folder, and bind a global hotkey via the installed OpenInTerminal Finder extension. Use when asked for an "open with X" context menu entry, Finder blank-area context menu, or a hotkey that opens the current Finder directory in an app. Does not cover Dock/menu-bar launchers or building a custom Finder Sync extension from scratch.
---

# macOS Finder "Open with …" menu & hotkey

## Why OpenInTerminal

Opening something from a **blank-area** Finder right-click requires a Finder Sync
extension (`FIFinderSync` contextual menu for containers). macOS Services /
Automator Quick Actions only appear for selected items, never for blank space.

Building a custom Finder Sync `.appex` is a dead end on modern macOS without a
paid Apple Developer team: LaunchServices/pluginkit only discover appex signed
with a real Team ID. Ad-hoc signatures, trusted self-signed certificates,
hardened runtime and sandbox entitlements were all verified not to work — see
[references/internals-and-dead-ends.md](references/internals-and-dead-ends.md)
before attempting one.

The supported route is **OpenInTerminal** (already used on this machine;
install from https://github.com/Ji4n1ng/OpenInTerminal otherwise). It is a
properly signed Finder Sync extension whose Custom Menu can list arbitrary
`/Applications` apps in the Finder right-click menu and toolbar dropdown.

## Prerequisites

1. OpenInTerminal installed at `/Applications/OpenInTerminal.app`, its Finder
   extension enabled (System Settings → Privacy & Security → Extensions →
   Added Extensions, or `pluginkit -m -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension`).
2. The main app running — the appex only posts a notification; the main app
   performs the open action. It sets `LaunchAtLogin` by default.
3. Config lives in an App Group plist (the `defaults` CLI cannot read this
   domain; edit the file directly with `plistlib`):
   `~/Library/Group Containers/group.wang.jianing.app.OpenInTerminal/Library/Preferences/group.wang.jianing.app.OpenInTerminal.plist`

All routine edits are wrapped by `scripts/configure_oit.py` (stdlib only), which
backs up the plist before every write. Prefer it over hand-editing.

## Workflow 1 — add/remove a right-click menu app

```bash
python3 scripts/configure_oit.py list
python3 scripts/configure_oit.py add "Sublime Text"                 # editor type by default
python3 scripts/configure_oit.py add "Warp" --type terminal
python3 scripts/configure_oit.py remove "Trae CN"
```

- The name must match the app's name in `/Applications`; it is also the menu
  label (custom labels are not supported).
- Stored as JSON in the `CustomMenuOptions` data key:
  `[{"name":"Sublime Text","type":"editor"}]`. Only `name` and `type` are
  supported — extra fields such as `shortcut` are silently ignored.
- Blank-area click opens the displayed folder; clicking with selected items
  opens the selection.

## Workflow 2 — global hotkey for the default editor

Only three global hotkeys exist in OpenInTerminal 2.3.x: default terminal,
**default editor**, copy path. There is no per-custom-menu-item hotkey. To make
a hotkey open an app, set that app as the default editor and bind the editor
hotkey:

```bash
python3 scripts/configure_oit.py shortcut control command s --editor "Sublime Text"
python3 scripts/configure_oit.py clear-shortcut
```

- Stored under `OIT_DefaultEditorShortcut` as a dictionary (not archived data):
  `{characters, charactersIgnoringModifiers, keyCode, modifierFlags}` —
  modifier flags are control=262144, option=524288, shift=131072, command=1048576.
- **Check Finder conflicts before settling on a combo.** E.g. ⌃⌘S is Finder's
  Show/Hide Sidebar equivalent. If the physical key press triggers the Finder
  action instead, switch to an unused combo such as ⌃⌥S.
- Background/synthetic key events cannot trigger Carbon global hotkeys, so the
  hotkey can only be verified with a real physical key press — never claim it
  works from automation alone. The right-click menu itself can be verified via
  the accessibility tree (AXMenuItem under the Finder window's AXMenu).

## Applying changes (mandatory restart dance)

Writing the plist is not enough while `cfprefsd` and the extension hold cached
state. Either pass `--restart` to the script or run:

```bash
killall OpenInTerminal
killall cfprefsd
killall OpenInTerminalFinderExtension
killall Finder
open -a OpenInTerminal
```

This briefly closes all Finder windows. Verify afterwards with
`configure_oit.py list` and, for menu entries, a real or accessibility-driven
right-click in a Finder window.

## Rollback

Every write creates a `*.bak-<timestamp>` next to the plist. Restore by copying
a backup over the plist, then run the restart dance. The menu label cannot be
renamed; remove and re-add under the app's real name instead.
