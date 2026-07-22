# whiteoak-speek-to-eng (lv-dictate)

Dictate in Latvian anywhere on macOS; the result is pasted at the cursor. One Gemini API call does transcription + translation (or transcription + cleanup).

Two hotkeys:

| Hotkey | Mode | Result pasted |
|--------|------|---------------|
| `⌃⌥D` | `translate` | Natural **English** translation |
| `⌃⌥L` | `clean` | Cleaned-up **Latvian** transcript (punctuation, diacritics, no fillers — not translated) |

## How it works

Hammerspoon (`~/.hammerspoon/lv-dictate.lua`) drives it:

1. First press — ffmpeg records the system-default mic to `~/.cache/lv-dictate/*.wav`; menu bar shows 🎙️EN or 🎙️LV.
2. Second press (either hotkey) — recording stops, `lv-dictate.mjs` sends the audio to Gemini with the mode's prompt, and the text is pasted into the focused app (previous clipboard restored after ~1.5 s).

On failure a notification shows the error and the kept audio file path — a take is never lost. Recordings under 0.5 s are discarded.

## Setup (one-time)

1. API key: create one at <https://aistudio.google.com/apikey> and add to `~/.zshenv`:

   ```sh
   export GEMINI_API_KEY="..."
   ```

2. `brew install --cask hammerspoon ffmpeg`, and make `~/.hammerspoon/init.lua` contain `require("lv-dictate")` with `lv-dictate.lua` alongside it (`SCRIPT` in it points at this repo's `lv-dictate.mjs`).
3. Open Hammerspoon.app, grant **Accessibility** (System Settings → Privacy & Security) — needed for the ⌘V paste. The first recording will prompt for **Microphone** access.
4. Optionally enable "Launch Hammerspoon at login" in its preferences.

## CLI usage / testing

```sh
GEMINI_API_KEY=... node lv-dictate.mjs recording.wav            # → English
GEMINI_API_KEY=... node lv-dictate.mjs recording.wav clean      # → cleaned Latvian
```

Prints to stdout. `GEMINI_MODEL` overrides the default (`gemini-3.6-flash`).

## Troubleshooting

- Wrong mic: list devices with `ffmpeg -f avfoundation -list_devices true -i ""` and change `MIC_DEVICE` in `~/.hammerspoon/lv-dictate.lua`.
- Paste does nothing: check Hammerspoon has Accessibility permission; some secure-input fields (password boxes) block synthetic keystrokes.
- Reload config after edits: Hammerspoon menu → "Reload Config".
