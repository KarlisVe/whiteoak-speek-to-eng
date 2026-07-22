# whiteoak-speek-to-eng (lv-dictate)

Dictate in Latvian anywhere on macOS; the result is pasted at the cursor. One Gemini API call does transcription + translation (or transcription + cleanup).

Two hotkeys:

| Hold | Mode | Result pasted |
|------|------|---------------|
| `⌃⌥D` | `translate` | Natural **English** translation |
| `⌃⌥L` | `clean` | Cleaned-up **Latvian** transcript (punctuation, diacritics, no fillers — not translated) |

## How it works

Hammerspoon drives it, running this repo's `lv-dictate.lua`:

1. Key down — ffmpeg records the system-default mic to `~/.cache/lv-dictate/*.wav`; menu bar shows 🎙️EN or 🎙️LV.
2. Key up — recording stops, `lv-dictate.mjs` sends the audio to Gemini with the mode's prompt, and the text is pasted into the focused app (previous clipboard restored after ~1.5 s).

Release either the letter or the modifiers to stop — whichever comes first. A take can't run longer than 120 s even if the key-up is missed entirely.

On failure a notification shows the error and the kept audio file path — a take is never lost. Holds under 0.5 s are discarded as accidental taps. ffmpeg needs roughly a third of a second to open the mic, so start speaking a beat after you press.

## Setup (one-time)

1. API key: create one at <https://aistudio.google.com/apikey> and add to `~/.zshenv`:

   ```sh
   export GEMINI_API_KEY="..."
   ```

2. `brew install --cask hammerspoon` and `brew install ffmpeg`.
3. Point Hammerspoon at this checkout — `~/.hammerspoon/init.lua`:

   ```lua
   package.path = os.getenv("HOME") .. "/Documents/git/whiteoak-macos-dictate/?.lua;" .. package.path
   require("lv-dictate")
   ```

   That path is the only one you need to edit if you clone the repo elsewhere; `lv-dictate.lua` finds `lv-dictate.mjs` next to itself.
4. Open Hammerspoon.app, grant **Accessibility** (System Settings → Privacy & Security) — needed for the ⌘V paste. The first recording will prompt for **Microphone** access.
5. Optionally enable "Launch Hammerspoon at login" in its preferences.

## CLI usage / testing

```sh
GEMINI_API_KEY=... node lv-dictate.mjs recording.wav            # → English
GEMINI_API_KEY=... node lv-dictate.mjs recording.wav clean      # → cleaned Latvian
```

Prints to stdout. `GEMINI_MODEL` overrides the default (`gemini-3.6-flash`).

## Troubleshooting

- Wrong mic: list devices with `ffmpeg -f avfoundation -list_devices true -i ""` and change `MIC_DEVICE` in `lv-dictate.lua`.
- Paste does nothing: check Hammerspoon has Accessibility permission; some secure-input fields (password boxes) block synthetic keystrokes.
- Reload config after edits: Hammerspoon menu → "Reload Config".
- Nothing happened at all: open Hammerspoon menu → "Console". Every take logs a `start`, a `stop` (with the reason), an `ffmpeg exited`, and a `node exited` line, so whichever step is missing is the one that broke.
