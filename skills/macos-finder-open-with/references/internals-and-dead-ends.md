# Internals, verification and dead ends

Material from building this on macOS 26.7 / OpenInTerminal 2.3.8. Read when the
standard workflow fails or a deeper mechanism needs explaining.

## OpenInTerminal configuration map

App Group plist:
`~/Library/Group Containers/group.wang.jianing.app.OpenInTerminal/Library/Preferences/group.wang.jianing.app.OpenInTerminal.plist`

| Key | Type | Meaning |
|---|---|---|
| `CustomMenuOptions` | Data (UTF-8 JSON) | `[{"name":"<app name>","type":"editor"|"terminal"}]` |
| `CustomMenuApplyToContext` | Bool | Show entries in the Finder right-click menu |
| `CustomMenuApplyToToolbar` | Bool | Show entries in the Finder toolbar dropdown |
| `CustomMenuIconOption` | String | `no` / `simple` / `original` |
| `DefaultEditor` / `DefaultTerminal` | String | App name used by the default actions and hotkeys |
| `OIT_DefaultEditorShortcut` | Dict | SRShortcut dictionary (hotkey for default editor) |
| `OIT_DefaultTerminalShortcut` | Dict | Same, for default terminal |
| `OIT_CopyPathShortcut` | Dict | Same, for copy-path |
| `LaunchAtLogin` | Bool | Main app must run; keep enabled |

The `defaults` CLI cannot read or write this App Group domain. Use Python
`plistlib` against the file path, then flush `cfprefsd`.

Source map (repo Ji4n1ng/OpenInTerminal, tag v2.3.8):

- `OpenInTerminalCore/App.swift` — the `App` Codable model for menu entries;
  fields are only `name`, `path?`, `bundleId?`, `type`. No shortcut field
  exists, which is why per-menu-item hotkeys are impossible.
- `OpenInTerminalCore/DefaultsManager.swift` — JSON encode/decode of
  `CustomMenuOptions` and every settings accessor.
- `OpenInTerminal/AppDelegate.swift` — `bindShortcuts()` registers exactly the
  three `ShortcutAction` global hotkeys via ShortcutRecorder's
  `GlobalShortcutMonitor`.
- `OpenInTerminal/StatusMenuController.swift` — reads shortcut dicts with
  `Shortcut(dictionary:)` and sets `NSMenuItem.keyEquivalent`; proves the
  stored form is a plain dictionary, not an `NSKeyedArchiver` blob.
- `OpenInTerminal/Constants.swift` — the `OIT_*Shortcut` key names.

### Generating the shortcut dictionary without guessing

The dictionary is `SRShortcut.dictionaryRepresentation` from the
ShortcutRecorder classes embedded in the main binary. Generate the real thing
through dlopen (AppKit toolchain, no entitlements needed):

```objc
#import <AppKit/AppKit.h>
#import <dlfcn.h>
@interface SRShortcut : NSObject
- (instancetype)initWithCode:(unsigned short)code modifierFlags:(NSEventModifierFlags)flags
                   characters:(NSString *)chars charactersIgnoringModifiers:(NSString *)ignoring;
- (NSDictionary *)dictionaryRepresentation;
@end
// dlopen("/Applications/OpenInTerminal.app/Contents/MacOS/OpenInTerminal", RTLD_NOW)
// with DYLD_FRAMEWORK_PATH=/Applications/OpenInTerminal.app/Contents/Frameworks
// flags = NSEventModifierFlagControl | NSEventModifierFlagCommand; code = kVK_ANSI_*
```

Output for ⌃⌘S:
`{"characters":"s","charactersIgnoringModifiers":"s","keyCode":1,"modifierFlags":1310720}`.

## Dead end: self-built Finder Sync extension

The official mechanism for blank-area menus is a Finder Sync appex
(`FIFinderSync.menu(for:)` with `FIMenuKind.contextualMenuForContainer`, using
`FIFinderSyncController.default().targetedURL()` for the current folder).
On macOS 26 a hand-built appex is never discovered by LaunchServices/pluginkit:

- Ad-hoc signing, a trusted self-signed code-signing certificate, hardened
  runtime, and the `com.apple.security.app-sandbox` entitlement each failed
  independently; `lsregister -f <appex>` returns `-10811
  kLSNotAnApplicationErr` (this same error also appears for perfectly valid
  installed appex when scanned standalone, so it is not diagnostic by itself).
- Decisive swap test: a working third-party appex, re-signed with no Team ID
  and dropped into a working host app, immediately disappears from
  `pluginkit -mAvv -p com.apple.FinderSync`. Discovery requires a real Team ID
  (paid developer account, or a 7-day personal Apple ID certificate).
- A minimal valid appex Info.plist needs `CFBundleInfoDictionaryVersion=6.0`,
  `CFBundleSupportedPlatforms=[MacOSX]`, `NSPrincipalClass=NSApplication`,
  `NSExtension.{NSExtensionAttributes:{},NSExtensionPointIdentifier=com.apple.FinderSync,
  NSExtensionPrincipalClass}`, package type `XPC!`.

## Alternative: Finder Quick Actions (selected items only)

`~/Library/Services/<Name>.workflow` Quick Actions work for right-clicking
files and folders but never appear on blank space. Three `document.wflow`
formats exist side by side:

1. Directory form `document.wflow/workflow` — seen on older exports; some are
   malformed XML that fails `plutil -lint`.
2. Zip form (a zip containing a same-named XML entry) — what Automator saves
   today; the `automator` CLI cannot run these.
3. **Flat XML file form** — hand-build with this one: `plutil -lint` passes and
   `automator -i <path> <workflow>` actually executes it.

Also required: `Info.plist` with `NSServices → NSMenuItem.default` and
`NSMessage=runWorkflowAsService`, plus workflow metadata
`workflowTypeIdentifier=com.apple.Automator.servicesMenu` and
`serviceApplications=[com.apple.finder]`. Register with
`/System/Library/CoreServices/pbs -flush`; verify with
`pbs -dump_pboard | grep <name>`. A Run Shell Script action uses
`inputMethod=1` (arguments) and `for f in "$@"`.

## Verification cookbook

- Extension enabled: `pluginkit -m -i wang.jianing.app.OpenInTerminal.OpenInTerminalFinderExtension`
  (leading `+` means enabled).
- Effective config: `configure_oit.py list` (reads the same App Group plist).
- Right-click menu content: accessibility tree of a Finder window shows
  `AXMenu → AXMenuItem` entries with id `executePlugInCommand:` after a
  contextual-menu action; the toolbar OIT dropdown exposes the same items and
  is easier to drive programmatically.
- End-to-end open action: check the Sublime session file
  `~/Library/Application Support/Sublime Text/Local/Auto Save Session.sublime_session`
  for the target path (Sublime closes file handles immediately, so `lsof` is
  useless).
- Global hotkeys cannot be exercised by synthetic background CG events —
  Carbon `RegisterEventHotKey` only sees hardware-level events. Ask the user to
  press the physical combo to confirm.
