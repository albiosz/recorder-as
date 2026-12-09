# AGENTS.md

Guidance for AI agents (and humans) continuing work on this project.
Read this first, then `README.md` (user-facing, English).

## What this project is

**ASRecorder**: a tiny macOS tool to record meetings and to transcribe audio/video **locally** with
[whisper.cpp](https://github.com/ggml-org/whisper.cpp). The user double-clicks a
`.command` file, picks a recording, and gets a `.txt` next to it. Nothing is
uploaded. It is a personal tool that is also shared with a few other people, so
it has to stay easy to install and easy to copy to another Mac.

There is **no build system and no package manager**. Everything is plain `bash` with small embedded AppleScript / JXA (JavaScript for Automation)
snippets for the GUI.

- Repo: `git@github.com:albiosz/recorder-as.git` (private), branch `main`
- Working copy: `~/Code/recorder-as`
- Language: **everything is English**: UI, code, comments, file names, docs and
  commit messages (older commits are German). A test checks the files.

## Files

| File | Purpose |
|---|---|
| `Transcribe.command` | The main app. Self-contained: file picker → settings window → transcription with progress bar → "Done!" dialog → closes its Terminal window. |
| `Install.command` | One-time setup on a new Mac: `brew install ffmpeg whisper-cpp`, creates `~/whisper`, checks for the model and prints a **red warning box** if it is missing. |
| `Models.command` | Lists all whisper.cpp models from Hugging Face (newest first, with size, short description, "installed"/"DEFAULT" markers), downloads the chosen one into `~/whisper`, optionally sets it as default. |
| `Record.command` | Records a meeting (microphone + the Mac's system audio, e.g. Zoom/Teams/Slack) into one `.m4a` in `~/Recordings`. Recording starts immediately (no start dialog; the Terminal shows a consent reminder) → menu bar item to stop → mix → offers to transcribe. Embeds a Swift program (see below). |
| `Create-App.command` | Creates `~/Applications/ASRecorder.app` (a tiny AppleScript applet) that opens `Record.command` in Terminal, so it can be started from Spotlight or a keyboard shortcut. Re-run after moving the project folder. |
| `README.md` | User documentation (English). Keep in sync with behavior. |
| `docs/guide/*.gif` | The picture guide in the README (steps 1-5), for non-technical users. Real windows and dialogs captured with demo data, plus captions and a pointer; installer and download output are simulated. There is no generator in the repo: when a dialog, text or file name changes, tell the user that the pictures are outdated. Never show real names, files or recordings in them. |
| `.gitignore` | Excludes audio/video, `*.txt` transcripts and `*.bin` models. **Never commit recordings, transcripts or models.** |

The script names have **no** underscore prefix (an earlier `__` prefix was removed on
request). Renaming a script means: update tests, docs and the pictures in `docs/guide/`,
and rebuild the app with `Create-App.command` (it stores the path to `Record.command`).

## Runtime layout on the user's machine

```
~/whisper/
├── ggml-large-v3.bin            model(s), downloaded or copied by the user
├── ggml-large-v3-turbo.bin
├── ggml-silero-v5.1.2.bin       optional VAD model (skips silence); used automatically if present
└── default-model                one line: file name of the default model (written by Models.command)
```

Model selection precedence in `Transcribe.command`:
`WHISPER_MODEL` env var → file name in `~/whisper/default-model` → `ggml-large-v3.bin`.
`WHISPER_VAD_MODEL` overrides the VAD path. The model itself is **never** part of
the repo (about 3 GB) and the installer deliberately does not download it: the
user copies it from another Mac. Keep it that way.

## How `Transcribe.command` works

Flow, top to bottom:

1. Setup: `PATH` gets `/opt/homebrew/bin:/usr/local/bin` (double-clicked scripts
   have a minimal PATH), `HERE` = folder of the script, `MY_TTY="$(tty)"`.
2. Helper functions: `fmt_time`, `progress_bar`, then `transcribe()` (the actual
   transcription; this used to be a separate shell script, merged so the
   app is a **single file** that can be copied alone).
3. File picker via AppleScript `choose file`, `default location` = `$HERE`
   (the script's folder is passed in as `argv`).
4. **One settings window** (language + model + timestamps checkbox), built in JXA
   with `NSAlert` and an accessory view. Data goes in as `argv`
   (`<default-file>`, then `<file name>|<label>` per model) and comes out as
   `Language<TAB>model-file<TAB>0|1`. Classic AppleScript `choose from list` cannot
   combine several controls, which is why JXA is used.
5. `transcribe "$FILE" "$LANG_CODE" "$TIMES"` runs ffmpeg (to 16 kHz mono WAV)
   and whisper, shows progress, writes `<recording>.txt`.
6. Success: `display dialog "Done!"` (with "Show in Finder"), then the Terminal
   window is closed. Failure: error dialog, **window stays open** so the user can
   read the message.

### Decisions and gotchas learned the hard way

- **Timestamps:** whisper's `-otxt` output *never* contains timestamps (`-nt` only
  affects stdout). With timestamps on, the script writes WebVTT (`-ovtt`) and
  converts it with `awk` to lines like `[00:12:34] text`, then deletes the `.vtt`.
  One marker per whisper segment (seconds to ~30 s), not per minute. With VAD
  active, times still refer to the original recording.
- **Progress bar:** whisper's `-pp` prints `progress = N%` on **stderr**. stdout is
  discarded (`2>&1 >/dev/null`), stderr goes through `tee` into a temp log and a
  `while read` loop that parses the percentage. The log is shown (last 15 lines)
  only if whisper fails. ETA = elapsed time since the first progress line,
  scaled by percentage. With VAD, whisper sometimes reports >100 %, so it is
  capped at 100.
  - The bar uses **ASCII only** (`#` and `.`). Double-click launches have no UTF-8
    locale, and block characters rendered as `??`.
  - The line is **truncated to the terminal width** (`stty size </dev/tty`) and
    redrawn with `\r\033[K`. If it is longer than the window it wraps and `\r` no
    longer overwrites it, producing stacked bars. Keep the ETA before the elapsed
    time so it survives truncation.
- **Closing the Terminal window** (success only): a background `osascript` closes
  the window whose `tty of selected tab` equals `MY_TTY`, so other Terminal windows
  are untouched. macOS asks for Automation permission on the first run.
- **bash 3.2:** macOS ships `/bin/bash` 3.2. No associative arrays, no `mapfile`,
  no `${var,,}`; `source <(...)` is unreliable, use `eval "$(...)"`. Always run
  `bash -n` after edits.
- **Shared copies:** keep `Transcribe.command` independent of other files in
  the repo. Do not reintroduce a dependency on a separate script.

## How `Models.command` works

- Model list: `https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main?expand=true`
  (JSON with `path`, real `size`, `lastCommit.date`), parsed with JXA, filtered to
  `ggml-*.bin`, sorted newest first. Download URL:
  `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/<name>`.
- `describe()` derives a short English speed-vs-accuracy description **from the file
  name** (tiny/base/small/medium/large-v1/v2/v3/v3-turbo, plus suffixes `.en`,
  `-q5_*`, `-q8_0`). Unknown names get "new model (no description
  yet)". When a new model family appears, add a `case` branch there.
- Downloads go to `<name>.part` with `curl -C -` (resumable), the size is verified
  against the API, then the file is renamed. Setting the default writes the file
  name into `~/whisper/default-model`. The script does **not** overwrite
  `Transcribe.command` (a deliberate choice, so shared copies stay clean).

## How `Record.command` works

Goal: one click to record both sides of a meeting **without BlackHole/Loopback**,
and keep recording when the screen turns off or the Mac is locked.

### Two capture engines (Swift protocol `Engine`)

1. **Core Audio (`HALEngine`, preferred, display-independent).**
   - Mac sound: a **Core Audio process tap** (`CATapDescription(stereoGlobalTapButExcludeProcesses: [])`,
     macOS 14.2+) inside a private aggregate device whose main sub-device is the
     current default output device; read through an `AudioDeviceIOProc`.
   - Microphone: an `AudioDeviceIOProc` **directly on the built-in microphone
     device** (see "Microphone choice"). **Do not go back to `AVAudioEngine`:** with
     a Bluetooth headset as default device (16 kHz) and the built-in mic selected
     (48 kHz), `installTapOnBus` threw an Objective-C exception that Swift cannot
     catch; the recorder died with SIGABRT and the recording was lost.
   - Written by `PCMTrack` with `AVAudioFile` as **ADTS AAC (`.aac`)**, 48 kHz, one
     file per source. ADTS stays readable after a crash or `kill -9`; an `.m4a`
     without its final `moov` atom does not.
   - **Sample rate of the tap:** the data arrives at the rate of the output device
     (headsets: 44.1 or 16 kHz) although `kAudioTapPropertyFormat` may say 48 kHz.
     Use the aggregate device's nominal rate. With the wrong rate a 1000 Hz tone
     was recorded as 1088 Hz with periodic holes. `checkDevices()` restarts the Mac
     sound when the default output device or its sample rate changes.
   - **Why this replaced ScreenCaptureKit as the main path:** ScreenCaptureKit
     captures through a *display*. When the display turns off, `SCStream` stops
     ("no displays or windows found") and
     `SCShareableContent` has no display ("No display found"), so
     nothing is recorded until the screen is back. The user lost recording time
     every time the screen went dark. Core Audio does not depend on any display.
   - **Keep-alive silence:** the tap only produces callbacks while the output
     device runs. Without sound playing it delivers *no data at all* (silence would
     be missing from the file and a dead tap could not be told from a quiet
     meeting). `HALEngine.startKeepAlive()` therefore plays inaudible silence
     (an `AudioDeviceIOProc` on the default output device that writes zeros).
   - **Gap filling:** `PCMTrack.write` compares the frames written with the wall
     clock (`ProcessInfo.systemUptime`, which does not count sleep) and inserts
     silence when a track was down, so the two tracks stay in sync after a partial
     restart. Tolerance 0.3 s.
2. **ScreenCaptureKit (`Recorder`, fallback).** Used only if the Core Audio engine
   cannot start (the log says "Capture method: ScreenCaptureKit (warning: stops when
   the screen turns off)"), or forced with `RECORDER_ENGINE=sck`. `SCStream` with
   `capturesAudio` + `captureMicrophone` (needs macOS 15+), tracks via `AVAssetWriter`
   (`Track`, fragmented `.m4a`, because `AVAssetWriter` refuses the `.aac` extension). Needs "Screen & System Audio Recording" permission. Known weakness: see above.

### Everything else

- The bash file embeds the **Swift source** (`read -r -d '' SWIFT_SRC <<'SWIFT'`; the
  `read -d` form is used because bash 3.2 chokes on heredocs inside `$(...)`).
  On first run it is compiled with `swiftc` into
  `~/Library/Caches/recorder-as/recorder-<hash of source>`; a changed source
  gives a new hash and triggers a recompile automatically. Requires the Xcode
  Command Line Tools (always present when Homebrew is). This keeps the app a
  single, shareable file and avoids shipping an unsigned binary (Gatekeeper).
- **Never delete a recording on failure.** Raw tracks and log live in
  `<output folder>/Raw_data_<date>_<time>_XXXX/`. The folder is removed only after a
  successful mix **and** a clean exit of the recorder (it logs "Recording finished
  cleanly"; without that line bash reports a crash and keeps the folder). All errors
  after the start go through `fail_keep`, which names the folder. Do not move raw
  data back to a temp directory: an earlier version deleted it in an `EXIT` trap.
- Two separate files (`mac.aac`, `mic.aac`) are mixed afterwards by bash with
  `ffmpeg` (`amix`, mono, AAC) into `~/Recordings/Meeting_<date>_<time>.m4a`
  (or `$RECORDINGS_DIR`). If only one source delivered audio it saves that one
  and warns in red. Stopping happens via a **menu bar item** (`NSStatusItem`, red
  "● REC hh:mm:ss", menu entry "Stop recording") created by the Swift program
  itself (accessory activation policy, no Dock icon, no window), so no dialog
  stays on screen and the Terminal window can be minimized. Ctrl+C also works: the
  bash script traps INT, waits in a loop until the recorder has exited, then mixes.
- **Never splice variable text into AppleScript source.** Pass it as arguments
  (`on run argv`). The silent-Mac warning contains double quotes, which broke the
  finished dialog: it silently never appeared. The dialogs call `activate` so they
  come to the front even if the Terminal is minimized.
- The finished-dialog has **Delete**, **Keep** and **Transcribe**
  (`display dialog` allows at most three buttons). Delete moves the recording (and
  a kept raw folder) to the **Trash** with `/usr/bin/trash`, never `rm`.
- The finished-dialog offers **Transcribe**, which calls
  `Transcribe.command "<file>"` (it accepts the file as `$1`, skipping the
  file picker; otherwise its picker starts in `$RECORDINGS_DIR` → `~/Recordings`
  → the script's folder).
- **Proof that it records:** status line, menu item and final check show what is
  really written, not the clock. `PCMTrack.writtenSeconds` counts the seconds
  written to the file; the file size is read from disk. Terminal line:
  `File hh:mm:ss / x.x MB`; menu bar menu: "Written to file". There is
  deliberately **no sound and no notification** (the user does not want to be
  disturbed in meetings; an alarm was built and removed on request). A stall is
  only shown visually: "PAUSED" in the Terminal line and "(paused)" in the menu
  bar. After mixing, bash compares the length of the final file (`ffprobe`) with
  the elapsed wall-clock time and shows the length in the done dialog; if more than
  30 s and 5 % are missing it warns in red and keeps the window open. It also runs
  `volumedetect` on both tracks and warns if one is completely silent (a missing
  system-audio permission makes the tap deliver silence instead of an error).
- **Level meter:** `bar()` is logarithmic (dB): -66 dB (empty) to -6 dB (full), 10
  cells, because the first linear version showed nothing for quiet speech. The display
  updates 5 times per second with a slow decay (peak hold); the 1 s tasks (clock,
  watchdog, log) run every 5th tick of the same 0.2 s timer. A quiet room already
  shows 2-3 cells, speech 5-8.
- **Watchdog and restarts:** the 1 s timer counts audio buffers **per track**. If a
  track gets nothing for 4 s, `engine.restart(...)` restarts only that part (Mac
  sound = tap + keep-alive; microphone = its IOProc), keeping the same files;
  retries every 3 s until it works.
  Sleep: the Mac sleeps with the lid closed, nothing can be recorded, and after wake
  the watchdog brings the engines back. The sleep time is **not** in the file (the
  uptime clock does not count it). `IOPMAssertion` (PreventUserIdleSystemSleep)
  stops idle sleep during a recording. Sleep/wake events are written to the log.
  History: a recording of 1 h 56 min once contained only 70 s because the old
  version never restarted the dead stream after lid-close.
- **Test hooks:** `RECORDER_TEST_RESTART=1` stops the tap after 8 s (tested: only the
  Mac sound restarts, the microphone keeps running, the gap is filled with silence,
  the two files end up with the same length). `RECORDER_ENGINE=sck` forces the
  fallback engine. After capture changes also test **with a Bluetooth headset
  connected** (both bugs above only showed up then): record a 1000 Hz tone and check
  its frequency, and `kill -9` the recorder to see that the files stay usable. For an
  end-to-end run without dialogs, put a fake `osascript` first in `PATH` (after
  Homebrew) and set `RECORDINGS_DIR` to a scratch folder.
- **Microphone is recorded as mono (first channel):** the built-in MacBook microphone
  has **3 channels** (48 kHz, float32). `AVAudioFormat(streamDescription:)` returns `nil`
  for it (more than two channels need a layout), which made the Core Audio engine fail
  ("Unknown microphone format (error 0)") and the ScreenCaptureKit fallback crash with
  "Missing required key AVChannelLayoutKey". `monoBuffer()` copies channel 0. The
  fallback `Track` still has no layout for more than two channels (untested).
- **Microphone choice:** always the built-in microphone, found via
  `AVCaptureDevice.DiscoverySession` and filtered by transport type `bltn`
  (0x626C746E), then translated to an `AudioDeviceID`. Do not rely on
  `.builtInMicrophone` alone: a Bluetooth headset (Sony WF-1000XM5) showed up under
  that type too, and its microphone delivered only silence. If no built-in mic
  exists (Mac mini), it falls back to the default input. A diagnostic log is written
  to `~/Library/Caches/recorder-as/last-recording.log` (also after failures), and the script keeps its
  Terminal window open with a warning if only one source delivered audio or a track
  was silent.
- **Permissions (TCC):** the permission belongs to the app that launched the
  process. For a double-click that is **Terminal**. Core Audio engine: "System
  Audio Recording" (System Settings → Privacy & Security → Screen & System Audio
  Recording → *System Audio Recording Only*) and "Microphone". Fallback engine:
  "Screen & System Audio Recording". When the process is started from another app
  (for example an agent harness), that app is checked instead. An agent cannot
  grant these; ask the user.
- **Not verified by an agent:** a real "screen off / locked" test (the user's own
  recording was running at that time, so the display was not switched off). The
  engine does not use any display API, and a stall + restart was tested by
  simulation. Switching the output device or its sample rate **during** a recording
  was not tested either. First thing to confirm with the user: record, let the screen go dark
  and/or lock the Mac, and check the final length and the warning.
- Recording people requires their consent (user is in Austria/EU). There is no
  start dialog (removed on request so the app records on launch); the Terminal
  window shows a red reminder to tell the participants. Keep that reminder.

## How `Create-App.command` works

Spotlight/Siri cannot open `.command` files in Terminal directly (error: "Siri is
not allowed to open documents in Terminal"). The script builds one applet
with `osacompile`, `ASRecorder.app`, whose AppleScript runs `tell application "Terminal" to do script "exec '<path>/Record.command'"`.
**One window only:** if Terminal is not running yet, launching it creates an empty
default window, and a plain `do script` would add a second one. The applet checks
`is running` first and, on a fresh launch, runs the command `in window 1`. Do not
put `activate` before `do script` again. After changing this, re-run the script to
rebuild the app.
The path is baked in (so the app breaks if the folder moves; re-run the script).
The applet needs a one-time Automation permission to control Terminal. The recording
permissions (Screen Recording, Microphone) stay with **Terminal**, because the
script still runs inside it. The keyboard shortcut is set up by the user in the
Shortcuts app (action "Open App"); it cannot be scripted from here.

## How `Install.command` works

Checks for Homebrew (does not auto-install it; prints the official command in red
instead), runs `brew install ffmpeg whisper-cpp`, creates `~/whisper`, opens it in
Finder, and prints a **red box** explaining that the model must be placed at
`~/whisper/ggml-large-v3.bin`, otherwise nothing works. It also mentions the
optional Silero VAD file.

## Working on this project

- Edit directly in `~/Code/recorder-as`. Old script copies in the former
  recordings folder are stale; do not treat them as the source of truth.
- After every change: `tests/run.sh` (see below), keep `README.md` in sync
  (English), commit, push. Commit messages end with the attribution line the
  harness asks for.
- Everything is **English** (see above). Names: the app is `ASRecorder.app`, the
  scripts `Record`, `Transcribe`, `Models`, `Install`, `Create-App`;
  recordings go to `~/Recordings` (`RECORDINGS_DIR`).
- Transcription languages: Automatic (preselected, first entry of `langs`), English,
  German, Polish. Adding one = entry in `langs` + a `case` branch.
- Do not add dependencies beyond `ffmpeg` and `whisper-cpp` (both via Homebrew).
- Never commit `*.bin`, recordings or transcripts.

### Regression tests (required)

**Run `tests/run.sh` before every commit. It must end with 0 failures.** About two
minutes, no sound, no windows, no real user data.

- **Every new feature and every bug fix must be covered.**
  1. If it can be tested automatically: write the test **first**, see it fail for
     the right reason, then make it pass.
  2. If it cannot (or only partly): add a step to the **"Manual test checklist"
     in `README.md`**, saying what to do and what must happen. Then tell the user
     which steps they should try.
  3. Keep the checklist current in the same commit: change steps when behavior
     changes, and remove a step once an automated test really covers it.
- Never delete or weaken a test to get green; if behavior changed on purpose,
  change the test and say so.
- After any change to the capture code (the embedded Swift) also run
  `tests/run.sh --live`: real recordings with quiet test tones through the speakers
  or headphones, using the microphone. It skips itself while a recording runs. Ask
  the user first if they may be in a meeting. Run it **with a Bluetooth headset
  connected** when possible: the headset bugs do not show at a 48 kHz output.
- `tests/run.sh -k <part of name>` runs a subset.

| File | Covers |
|---|---|
| `static_test.sh` | bash 3.2 syntax; everything English; decisions that must not regress (no `AVAudioEngine`, no sounds, built-in mic, consent reminder, real tap sample rate, `.gitignore`) |
| `transcribe_test.sh` | transcription flow with a fake `whisper-cli` and answered dialogs |
| `models_test.sh`, `install_test.sh` | model download and installer with fake `curl`/`brew` |
| `app_test.sh` | builds the starter app with the real `osacompile` (never launches them) |
| `record_test.sh` | bash flow of the recorder with a fake recorder binary: mixing, warnings, raw files, dialog buttons |
| `recorder_test.sh` + `swift/harness.swift` | compiles the embedded Swift; runs the real `PCMTrack` and `bar()` on synthetic audio |
| `live_test.sh` | real capture, `kill -9`, restart, fallback engine (`--live` only) |

How isolation works (`tests/lib.sh`): every test gets its own `HOME`; scripts are
**copied** into the sandbox and only the copy gets stubs prepended to its
`export PATH=` line (and `/usr/bin/trash` replaced). Keep that line in new scripts.
Do not add test-only switches to the scripts, and do not add test dependencies.
`recorder_test.sh` cuts declarations out of the Swift source by name; if you rename
`PCMTrack`, `copyBuffer`, `bar`, `log` or `TrackLike`, update it.

**What no test covers** is listed in the "Manual test checklist" in `README.md`.
That list is the single place for it; do not keep a second one here.

### Manual checks

Real recordings and models live on the user's machine, so test with scratch files
and **never overwrite the user's `.txt` transcripts**.

- **Syntax:** `bash -n Transcribe.command` (and the others).
- **Functions in isolation:** extract with `sed` and `eval`, for example
  `eval "$(sed -n '/^transcribe() {/,/^}/p' Transcribe.command)"`, after
  setting `MODEL`, `VAD_MODEL` and `PATH`. Use a copy of a short recording or a
  clip cut with `ffmpeg -ss <start> -t <seconds>` in a scratch directory.
- **Settings window without clicking:** a copy of the JXA code with
  `alert.buttons.objectAtIndex(0).performSelectorWithObjectAfterDelayInModes("performClick:", null, 1.0, $.NSArray.arrayWithObject($.NSRunLoopCommonModes))`
  inserted before `runModal` presses "Start" after one second.
- **Narrow Terminal / progress line:** run through a pty with a fixed width, e.g.
  `script -q /dev/null /bin/bash -c "stty cols 50; ..."`, then split the output on
  `\r` and check line lengths.
- **Locale problems:** reproduce double-click conditions with `LC_ALL=C`.
- Dialogs block until a human answers; do not launch them in a way that leaves the
  user with unexpected windows.

## Status

Done and verified in pieces (scripts were tested part by part, not always as a
full double-click run on a clean machine):

- Single-file transcription app, file dialog starting in ~/Recordings (or $RECORDINGS_DIR)
- Single settings window: language (Automatic default; English, German, Polish), model, timestamps
- `Install.command` with a prominent red model warning
- `Models.command` with live list, descriptions, download and default handling
- Optional Silero VAD, used automatically when present
- Timestamps, progress bar with ETA, auto-closing Terminal window, English README
- `Record.command`: records microphone (always the built-in one) + Mac audio, stop via menu bar item; confirmed working by the user on their Mac with Bluetooth headphones connected. Still untested: macOS versions older than 15 and Macs without a built-in microphone (fallback path)

Not verified end to end:

- A full double-click run on a second, clean Mac (install script → model copy → transcription)
- A real download through `Models.command` (listing and parsing were tested; the download path was not run)

## Ideas that came up but are not built

- Timestamps per minute instead of per whisper segment
- Speaker separation (diarization): discussed, user decided it is not needed; whisper.cpp only offers stereo `--diarize` and English-only `-tdrz`, real diarization would need pyannote or similar
- SRT/VTT export as an option
- Letting `Install.command` also offer the Silero VAD download
