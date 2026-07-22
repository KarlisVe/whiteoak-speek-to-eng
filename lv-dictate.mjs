#!/usr/bin/env node
// lv-dictate — send a Latvian speech recording to Gemini, print the result.
// Usage: node lv-dictate.mjs <audio-file> [translate|clean]
//   translate (default) — Latvian speech → natural English text
//   clean               — Latvian speech → cleaned-up Latvian transcript (no translation)
// Env: GEMINI_API_KEY (required), GEMINI_MODEL (default: gemini-3.6-flash)

import { readFile } from "node:fs/promises";
import { writeSync } from "node:fs";
import { extname } from "node:path";

const MODEL = process.env.GEMINI_MODEL || "gemini-3.6-flash";
const KEY = process.env.GEMINI_API_KEY;

const MIME = {
  ".wav": "audio/wav",
  ".mp3": "audio/mp3",
  ".m4a": "audio/mp4",
  ".aac": "audio/aac",
  ".flac": "audio/flac",
  ".ogg": "audio/ogg",
};

const PROMPTS = {
  translate:
    "Transcribe this Latvian speech and translate it to natural English. " +
    "The speaker may mix in English technical terms, code identifiers, or product names — keep those verbatim. " +
    "Output only the English translation, nothing else.",
  clean:
    "Transcribe this Latvian speech. Do NOT translate — keep it in Latvian. " +
    "Clean it up: remove filler words, false starts, and repetitions; add proper punctuation, " +
    "capitalization, and correct Latvian diacritics. The speaker may mix in English technical terms, " +
    "code identifiers, or product names — keep those verbatim. " +
    "Output only the cleaned Latvian transcript, nothing else.",
};

// writeSync, not console.error: stderr is a pipe when Hammerspoon runs us, and writes to a pipe
// are async — process.exit() throws away anything still buffered, so the caller gets an empty
// stderr and no idea what went wrong. Newlines are collapsed because only line one is notified.
function die(msg) {
  writeSync(2, String(msg).replace(/\s+/g, " ").trim() + "\n");
  process.exit(1);
}

if (!KEY)
  die(
    'GEMINI_API_KEY is not set — add  export GEMINI_API_KEY="..."  to ~/.zshenv ' +
      "(create a key at https://aistudio.google.com/apikey), then reload Hammerspoon config.",
  );
const file = process.argv[2];
if (!file) die("usage: lv-dictate.mjs <audio-file> [translate|clean]");
const mode = process.argv[3] || "translate";
if (!PROMPTS[mode]) die(`unknown mode "${mode}" (use: translate | clean)`);

const audio = await readFile(file).catch((e) => die(`cannot read ${file}: ${e.message}`));
if (audio.length < 1000) die("audio file is empty or too short");
const mime = MIME[extname(file).toLowerCase()] || "audio/wav";

let res;
try {
  res = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${MODEL}:generateContent`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-goog-api-key": KEY },
      body: JSON.stringify({
        contents: [
          {
            parts: [
              { text: PROMPTS[mode] },
              { inlineData: { mimeType: mime, data: audio.toString("base64") } },
            ],
          },
        ],
        generationConfig: { temperature: 0.2 },
      }),
      signal: AbortSignal.timeout(30_000),
    },
  );
} catch (e) {
  die(e.name === "TimeoutError" ? "Gemini API timed out (30s)" : `Gemini API request failed: ${e.message}`);
}

if (!res.ok) die(`Gemini API ${res.status}: ${(await res.text()).slice(0, 300)}`);

const json = await res.json();
const text = json.candidates?.[0]?.content?.parts
  ?.map((p) => p.text ?? "")
  .join("")
  .trim();
if (!text) die(`Gemini returned no text: ${JSON.stringify(json).slice(0, 300)}`);

process.stdout.write(text);
