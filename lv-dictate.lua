-- lv-dictate: dictate Latvian speech, get text pasted into the focused app.
--   ⌃⌥D — translate to English
--   ⌃⌥L — keep Latvian, cleaned up (punctuation, no fillers)
-- Hold the hotkey while you speak; release it to transcribe and paste.
-- Every process start and stop, and every failure, is logged to the Hammerspoon console
-- (menu bar → Console); failures also raise a notification.
local M = {}

local FFMPEG = "/opt/homebrew/bin/ffmpeg"
local REPO = debug.getinfo(1, "S").source:match("^@(.*)/") -- this file's directory
local SCRIPT = REPO .. "/lv-dictate.mjs"
local CACHE_DIR = os.getenv("HOME") .. "/.cache"
local AUDIO_DIR = CACHE_DIR .. "/lv-dictate"
local MIC_DEVICE = ":default" -- system default mic; list devices with: ffmpeg -f avfoundation -list_devices true -i ""
local MIN_SECONDS = 0.5 -- shorter holds are treated as an accidental tap and discarded
local MAX_SECONDS = 120 -- backstop: a take can never outlive this, even if the release is missed
local MIN_BYTES = 2000 -- a wav below this is header + nothing: ffmpeg never got audio

local MIC_HINT = "If this keeps happening, check System Settings › Privacy & Security › Microphone "
  .. "and make sure Hammerspoon is allowed."

local rec = { task = nil, take = nil, file = nil, started = nil, mode = nil, menu = nil, mods = nil, deadline = nil }

local function log(msg)
  print(os.date("%H:%M:%S") .. " lv-dictate: " .. msg) -- Hammerspoon console
end

-- Every failure goes to the console in full; the notification only has room for the first line,
-- and is dropped entirely if Hammerspoon's notifications are off or Focus is on — so the console
-- is the record that always survives.
local function fail(title, detail)
  detail = (detail or ""):gsub("%s+$", "")
  if detail == "" then detail = "no further detail" end
  log(title .. " — " .. detail)
  local first = detail:match("^(.-)\n") or detail
  hs.notify.new({ title = "lv-dictate: " .. title, informativeText = first:sub(1, 200) }):send()
end

-- hs.fs.mkdir is not recursive and returns nil on failure, so ~/.cache missing (or unwritable)
-- used to leave ffmpeg with nowhere to write and no explanation.
local function ensureAudioDir()
  local a = hs.fs.attributes(AUDIO_DIR)
  if a and a.mode == "directory" then return true end
  hs.fs.mkdir(CACHE_DIR)
  hs.fs.mkdir(AUDIO_DIR)
  a = hs.fs.attributes(AUDIO_DIR)
  if a and a.mode == "directory" then return true end
  fail("cannot create audio dir", AUDIO_DIR .. " could not be created — check ownership/permissions on " .. CACHE_DIR)
  return false
end

local function setIndicator(sym)
  if sym then
    if not rec.menu then rec.menu = hs.menubar.new() end
    rec.menu:setTitle(sym)
  elseif rec.menu then
    rec.menu:delete()
    rec.menu = nil
  end
end

local function pasteText(text)
  local front = hs.application.frontmostApplication()
  log(string.format("pasting %d bytes into %s", #text, front and front:name() or "unknown app"))
  local old = hs.pasteboard.getContents()
  hs.pasteboard.setContents(text)
  hs.eventtap.keyStroke({ "cmd" }, "v")
  hs.timer.doAfter(1.5, function()
    -- restore the previous clipboard unless something else was copied meanwhile
    if old and hs.pasteboard.getContents() == text then
      hs.pasteboard.setContents(old)
    end
  end)
end

local function transcribe(file, mode)
  if not hs.fs.attributes(SCRIPT) then
    fail("script not found", SCRIPT .. "\nFix the checkout path in ~/.hammerspoon/init.lua")
    return
  end
  setIndicator("⏳")
  -- zsh -lc so GEMINI_API_KEY and node (nvm etc.) come from the login shell env. The paths go in
  -- as $0/$1/$2 rather than interpolated into the command string: Lua's %q escapes for Lua
  -- literals, not for the shell, so a checkout path containing $ or a backtick would be mangled.
  local t = hs.task.new("/bin/zsh", function(code, stdout, stderr)
    setIndicator(nil)
    stdout = (stdout or ""):gsub("%s+$", "")
    stderr = (stderr or ""):gsub("%s+$", "")
    log(string.format("node exited %s — %d bytes out, %d bytes err", tostring(code), #stdout, #stderr))
    if code == 0 and #stdout > 0 then
      if #stderr > 0 then log("node stderr (non-fatal): " .. stderr) end
      pasteText(stdout)
      os.remove(file)
      return
    end
    local detail = stderr
    if detail == "" then
      detail = code == 0 and "node exited cleanly but printed no text"
        or ("node exited " .. tostring(code) .. " without writing an error")
    end
    fail("transcription failed", detail .. "\naudio kept: " .. file)
  end, { "-lc", 'node "$0" "$1" "$2"', SCRIPT, file, mode })
  if not t or not t:start() then
    setIndicator(nil)
    fail("could not run node", "hs.task refused to launch /bin/zsh\naudio kept: " .. file)
    return
  end
  log(string.format("node started (pid %s) — mode=%s, %s", tostring(t:pid()), mode, file))
end

-- Tear down the watchdogs and indicator for the current take. Safe to call twice.
local function clearTake()
  rec.task, rec.take = nil, nil
  if rec.mods then rec.mods:stop() end
  if rec.deadline then rec.deadline:stop() end
  rec.mods, rec.deadline = nil, nil
  setIndicator(nil)
end

-- Runs when ffmpeg has actually exited — the only moment the wav header is guaranteed finalized,
-- which is why nothing here is on a timer any more. ffmpeg answers SIGINT with exit 255, so the
-- file on disk, not the exit code, is what says whether the take worked.
local function recordingFinished(take, code, stderr)
  take.finished = true -- tells escalateIfStuck below it can stand down
  if rec.task == take.task then clearTake() end -- ffmpeg died on its own; nothing else cleaned up
  setIndicator(nil)
  local held = hs.timer.secondsSinceEpoch() - take.started
  local size = (hs.fs.attributes(take.file) or {}).size
  stderr = (stderr or ""):gsub("%s+$", "")
  log(string.format(
    "ffmpeg exited %s after %.2fs held%s",
    tostring(code),
    held,
    stderr ~= "" and (" — " .. stderr) or ""
  ))

  if held < MIN_SECONDS then -- accidental tap: log it, but don't nag with a notification
    log(string.format("take discarded: held %.2fs < %ss", held, MIN_SECONDS))
    os.remove(take.file)
    return
  end
  if not size or size < MIN_BYTES then
    os.remove(take.file)
    fail(
      "recording failed",
      (stderr ~= "" and stderr .. "\n" or "")
        .. "ffmpeg exited "
        .. tostring(code)
        .. " and left "
        .. (size and size .. " bytes" or "no file")
        .. " at "
        .. take.file
        .. "\n"
        .. MIC_HINT
    )
    return
  end
  log(string.format("take ok: %d bytes, mode=%s — transcribing", size, take.mode))
  transcribe(take.file, take.mode)
end

-- avfoundation capture has been observed to ignore SIGINT outright and keep running. clearTake()
-- resets rec.task the instant SIGINT is sent, not when ffmpeg actually exits, so a stuck ffmpeg
-- doesn't block the next take — it just keeps recording in the background until this escalates,
-- colliding with whatever starts next. take.finished (set in recordingFinished) is the only
-- reliable "did it actually die" signal, since rec.task/rec.take may already belong to a new take.
local function escalateIfStuck(take, pid)
  hs.timer.doAfter(1.5, function()
    if take.finished then return end
    log(string.format("pid %d still alive 1.5s after SIGINT — sending SIGTERM", pid))
    hs.execute("kill -TERM " .. pid)
  end)
  hs.timer.doAfter(3, function()
    if take.finished then return end
    log(string.format("pid %d still alive 3s after SIGINT — sending SIGKILL", pid))
    hs.execute("kill -KILL " .. pid)
  end)
end

-- escalateIfStuck's timers live inside Hammerspoon, so they die with it: quit it, crash it, or
-- reload the config while an ffmpeg is wedged in avfoundation's device open, and that ffmpeg is
-- reparented to launchd — still holding the mic, with nothing left to kill it. Seen on 2026-07-22,
-- when two takes outlived their parent by five minutes and had to be killed by hand.
-- The pattern needs both the binary and our own output directory: matching ffmpeg alone would hit
-- an unrelated ffmpeg the user is running, and matching the directory alone would hit the node
-- process, which carries the same wav path on its command line. The bracket keeps pgrep from
-- matching the shell that carries this very pattern (AUDIO_DIR is absolute, so [/] is its first char).
local function killOrphanedRecorders()
  local out = hs.execute("pgrep -f 'ffmpeg.*[/]" .. AUDIO_DIR:sub(2) .. "/'")
  local pids = {}
  for pid in (out or ""):gmatch("%d+") do
    pids[#pids + 1] = pid
  end
  if #pids == 0 then return end
  -- SIGKILL, not SIGINT: these are wedged before the wav header exists, so there is no
  -- graceful stop left to protect, and SIGINT is what they were already ignoring.
  log("orphaned ffmpeg from a previous session — SIGKILL to pid " .. table.concat(pids, ", "))
  hs.execute("kill -KILL " .. table.concat(pids, " "))
end

-- Defined before startRecording, which arms the watchdogs that call it. `reason` is logged so the
-- console shows which of the three stop paths actually won the race.
local function stopRecording(reason)
  local task = rec.task
  if not task then return end -- key-up with no take running, or a watchdog already stopped it
  local take = rec.take
  clearTake()
  setIndicator("⏳")
  local pid = task:pid()
  if pid then
    log(string.format("stop (%s) — SIGINT to ffmpeg pid %d", reason or "unknown", pid))
    hs.execute("kill -INT " .. pid) -- SIGINT = graceful stop, finalizes the wav
    if take then escalateIfStuck(take, pid) end
  else
    log(string.format("stop (%s) — ffmpeg had no pid, terminating", reason or "unknown"))
    task:terminate()
  end
  -- everything after this happens in recordingFinished, once ffmpeg has exited for real
end

local function startRecording(mode)
  if rec.task then return end -- the other hotkey is already held
  if not hs.fs.attributes(FFMPEG) then
    fail("ffmpeg not found", FFMPEG .. " is missing — install it with: brew install ffmpeg")
    return
  end
  if not ensureAudioDir() then return end

  rec.file = AUDIO_DIR .. "/" .. os.date("%Y%m%d-%H%M%S") .. ".wav"
  rec.started = hs.timer.secondsSinceEpoch()
  rec.mode = mode
  -- snapshot: rec.* is reset the moment the take stops, well before ffmpeg's callback fires
  local take = { file = rec.file, started = rec.started, mode = mode }
  rec.task = hs.task.new(FFMPEG, function(code, _, stderr)
    recordingFinished(take, code, stderr)
  end, {
    "-hide_banner", "-loglevel", "error",
    "-f", "avfoundation", "-i", MIC_DEVICE,
    "-ac", "1", "-ar", "16000", "-y", rec.file,
  })
  take.task = rec.task
  rec.take = take
  if not rec.task or not rec.task:start() then
    rec.task, rec.take = nil, nil
    fail("could not start ffmpeg", "hs.task refused to launch " .. FFMPEG)
    return
  end
  setIndicator(mode == "clean" and "🎙️LV" or "🎙️EN")
  log(string.format("start (%s) — ffmpeg pid %s → %s", mode, tostring(rec.task:pid()), rec.file))

  -- Push-to-talk needs a second stop path: hs.hotkey's release callback fires on the
  -- letter's key-up, so letting go of ⌃⌥ a moment earlier would leave the mic running.
  rec.mods = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged }, function(e)
    local f = e:getFlags()
    if not (f.ctrl and f.alt) then stopRecording("modifiers released") end
    return false -- observe only; don't swallow the event
  end)
  rec.mods:start()
  rec.deadline = hs.timer.doAfter(MAX_SECONDS, function() -- last-resort backstop
    stopRecording("hit max length " .. MAX_SECONDS .. "s")
  end)
end

hs.hotkey.bind({ "ctrl", "alt" }, "d", function() startRecording("translate") end, function()
  stopRecording("key up")
end)
hs.hotkey.bind({ "ctrl", "alt" }, "l", function() startRecording("clean") end, function()
  stopRecording("key up")
end)

killOrphanedRecorders() -- before the first hotkey can fire and collide with a leftover
ensureAudioDir()
-- Without Accessibility the flagsChanged eventtap and the ⌘V paste both fail silently.
if not hs.accessibilityState() then
  fail(
    "accessibility permission missing",
    "Hammerspoon needs Accessibility access to paste and to see the hotkey release.\n"
      .. "System Settings › Privacy & Security › Accessibility → enable Hammerspoon, then reload the config."
  )
end
log("loaded — ⌃⌥D → English · ⌃⌥L → clean Latvian")
hs.notify.new({ title = "lv-dictate loaded", informativeText = "hold ⌃⌥D → English · hold ⌃⌥L → clean Latvian" }):send()

return M
