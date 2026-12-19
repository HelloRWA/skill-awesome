# skill-awesome

Personal collection of reusable agent Skills. Each skill is a self-contained
folder under [`skills/`](skills) with a required `SKILL.md` (YAML frontmatter
`name` + `description`, then Markdown instructions) and optional `scripts/`,
`references/`, and `assets/` directories.

## Skills

| Skill | What it does |
|---|---|
| [`macos-finder-open-with`](skills/macos-finder-open-with) | Add/remove apps in the macOS Finder right-click menu (including blank-area "open current folder") and bind a global editor hotkey, via OpenInTerminal's App Group configuration. Includes a deterministic Python config script and the signing/Quick-Action internals needed for troubleshooting. |
| [`exercise-break`](skills/exercise-break) | macOS 久坐锻炼提醒：每 30 分钟显示 2 分钟全屏倒计时，检测到会议、微信语音、麦克风、摄像头、直播或录屏软件时自动顺延，支持暂停、恢复、预览和卸载。 |

## Layout

```text
skills/
└── <skill-name>/
    ├── SKILL.md            # frontmatter + instructions (loaded on use)
    ├── scripts/            # executable helpers, stdlib-only where possible
    ├── references/         # deep docs read only when the task needs them
    └── assets/             # files copied into outputs, not instructions
```

## Adding a new skill

1. Create `skills/<lowercase-hyphen-name>/SKILL.md` with a discriminating
   `description` (what it does, when it applies, and what it does *not* cover).
2. Put repeatable mechanics in `scripts/`, mode-specific detail in
   `references/`. Keep `SKILL.md` short; avoid generic advice an agent already
   knows.
3. Validate locally:
   `python3 -m`-free check with the Cindy skill validator
   (`quick_validate.py <skill-folder>` from the `cindy-skill-creator` skill).
4. Commit and push.

## Local use

Symlink any skill into `~/.agents/skills/` so local agent sessions
(Claude Code, Codex, Pi) discover it:

```bash
ln -s "$PWD/skills/macos-finder-open-with" "$HOME/.agents/skills/"
```

New or restarted sessions pick up changes automatically.
