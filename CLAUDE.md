# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A macOS push-to-talk dictation tool: hold a hotkey, speak Latvian, get text pasted at the cursor. One Gemini API call does transcription + translation (`translate` mode, ⌃⌥D) or transcription + cleanup (`clean` mode, ⌃⌥L, stays in Latvian).

No package.json, no dependencies, no build, no test suite. Plain Node ESM using built-in `fetch`/`AbortSignal.timeout` (Node 18+).

## Architecture — two halves, both in this repo

| Piece | Role |
|---|---|
| `lv-dictate.lua` | Hammerspoon side: hotkeys, ffmpeg recording, menu-bar indicator, clipboard paste, error notifications |
| `lv-dictate.mjs` | CLI side: `<audio-file> [translate\|clean]` → Gemini → text on stdout, errors on stderr + non-zero exit |

Hammerspoon loads the Lua half straight out of this checkout. The only file outside version control is `~/.hammerspoon/init.lua`, a two-line bootstrap:

```lua
package.path = os.getenv("HOME") .. "/Documents/git/whiteoak-macos-dictate/?.lua;" .. package.path
require("lv-dictate")
```

That is the single hardcoded path in the system. `lv-dictate.lua` derives its own directory from `debug.getinfo(1, "S").source` and resolves `lv-dictate.mjs` relative to it, so the repo can be cloned anywhere — don't reintroduce an absolute `SCRIPT` path. (Note this breaks if the Lua file is ever symlinked into `~/.hammerspoon/` instead: Lua reports the symlink path, not the target.)

The contract between the halves is the process boundary: Hammerspoon runs `zsh -lc "node <SCRIPT> <file> <mode>"` (login shell so `GEMINI_API_KEY` from `~/.zshenv` and nvm-managed `node` are in scope), pastes stdout on exit 0, and on failure shows the **first line of stderr** in a notification plus the kept audio path. That's why `lv-dictate.mjs` uses a `die()` helper that writes one self-contained line and exits 1 — multi-line errors or stack traces get truncated to something useless in the notification.

## Recording flow

Push-to-talk: key down starts `ffmpeg -f avfoundation -i :default` writing mono 16 kHz WAV to `~/.cache/lv-dictate/<timestamp>.wav`, key up stops it with `SIGINT` — graceful stop so the WAV header is finalized; `SIGKILL` would corrupt it. Takes under `MIN_SECONDS` are discarded; audio is deleted only after a successful paste, so a failed take is always recoverable from `~/.cache/lv-dictate/`.

There are **three** paths into `stopRecording`, which is why it opens with a `if not task then return end` guard and why it's defined above `startRecording`:

1. `hs.hotkey`'s release callback — fires on the letter's key-up.
2. A `flagsChanged` eventtap, live only during a take — covers releasing ⌃⌥ before the letter, which never produces a hotkey key-up.
3. A `MAX_SECONDS` timer — backstop against a hot mic if both of the above are missed.

Whichever fires first wins; the other two are torn down inside `stopRecording`. Don't remove (2) — it looks redundant but it's the common case for anyone who rolls their fingers off the chord.

## Testing changes

```bash
GEMINI_API_KEY=... node lv-dictate.mjs ~/.cache/lv-dictate/<file>.wav clean
```

Any leftover recording in `~/.cache/lv-dictate/` works as a fixture. After editing the Lua half, reload via the Hammerspoon menu bar → "Reload Config" (edits are not hot-reloaded).

For anything involving the Lua half, the **Hammerspoon console** (menu bar → Console) is the primary evidence: every ffmpeg and node start/exit is logged there with pid, exit code, byte counts, and — for stops — which of the three stop paths fired. Notifications only carry the first line of an error and are suppressed entirely by Focus modes, so the console is the record that always survives. Ask for it before theorizing about a runtime failure.

## Behaviour notes

- Model defaults to `gemini-3.6-flash`, overridable with `GEMINI_MODEL`. Audio is sent inline as base64, so this is only viable for short takes.
- Both prompts end with "Output only … nothing else" and run at `temperature: 0.2` — the output is pasted verbatim into whatever app has focus, so any preamble or commentary from the model becomes a bug. Keep that constraint when editing `PROMPTS`.
- Both prompts explicitly preserve English technical terms, code identifiers, and product names verbatim — the primary use case is dictating into a terminal/editor.
