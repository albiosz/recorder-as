# Transkribieren

Pick an audio or video file, choose the language, done: you get a text file
with the transcript. Everything runs **locally on your Mac** using
[whisper.cpp](https://github.com/ggml-org/whisper.cpp). Nothing is uploaded.

The result has the same name as the recording, with a `.txt` extension, and is
saved right next to it.

By default every section of the transcript starts with a timestamp, so you can
see when something was said:

```
[00:00:01] First sentences ...
[00:00:23] Next section ...
```

> All dialogs and messages are in English. Recordings can be transcribed in English,
> German or Polish; by default the language is detected automatically.

## Quick setup

About 15 minutes, mostly waiting for downloads. You need a Mac with **macOS 15 or
newer** (tested on Apple Silicon).

1. **Install [Homebrew](https://brew.sh)**, if you don't have it yet. Open the
   Terminal app, paste the command shown on brew.sh and follow its instructions
   (it also installs Apple's command line tools, which the recorder needs).
2. **Get this folder.** On GitHub choose **Code → Download ZIP**, unzip it and put
   the folder somewhere it can stay, for example your home folder. (The repository
   is private: ask the owner for access, or to send you the ZIP.)
3. **Install the tools:** double-click **`__Installieren.command`**. A red message
   saying the model is missing is expected at this point.
4. **Get a model:** double-click **`__Modelle.command`**, pick
   `ggml-large-v3-turbo.bin` (about 1.6 GB, a good balance of speed and accuracy),
   click **Download**, then **Set as default**.
5. **Make recording easy to start:** double-click **`__App-erstellen.command`**.
   Now Cmd+Space → `Record` → Enter starts a recording.
6. **Test it once:** start a recording, play a video and say something, click
   **● REC** in the menu bar → **Stop recording**, then **Transcribe**. Allow the
   permissions macOS asks for (system audio, microphone, controlling Terminal).

**If macOS refuses to open a file** ("Apple could not verify ..."): click
**Done**, open System Settings → Privacy & Security, scroll down and click
**Open Anyway**. This happens once per file for downloaded copies. Only do this
for a copy you got from someone you trust.

Recordings are saved in `~/Aufnahmen`. Always tell people before you record them.

The sections below explain each part in more detail.

## Requirements

- A Mac running macOS 15 or newer for recording (tested on Apple Silicon)
- [Homebrew](https://brew.sh)
- About 3.2 GB of free disk space for the model

## Installation

### 1. Get the repository

```bash
git clone git@github.com:albiosz/transkribieren.git
cd transkribieren
```

Or use **Code → Download ZIP** on GitHub and unzip it.

### 2. Install the tools

Double-click **`__Installieren.command`** (or run `./__Installieren.command` in Terminal).

It installs `ffmpeg` and `whisper-cpp` via Homebrew and creates the folder
`~/whisper`. It does **not** download the model.

If macOS refuses to open the file, see the note under **Quick setup**.
If the file does not start at all, run `chmod +x *.command` in the folder.

### 3. Put the model in place (**nothing works without it**)

The model must be located exactly here, with exactly this name:

```
~/whisper/ggml-large-v3.bin
```

Two ways to get it:

**a) Copy it from another Mac** (fast, e.g. via AirDrop or a USB stick):
take `~/whisper/ggml-large-v3.bin` from that Mac and put it into `~/whisper` here.

**b) Download it** (about 3 GB):

```bash
mkdir -p ~/whisper
curl -L -o ~/whisper/ggml-large-v3.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin
```

### 4. Optional but recommended: voice activity detection (VAD)

A tiny file (about 1 MB) that lets Whisper skip silence and noise. This
prevents invented text and endless repetitions during pauses.

```bash
curl -fL -o ~/whisper/ggml-silero-v5.1.2.bin \
  https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
```

If the file exists, it is used automatically. The terminal then shows
"(VAD is active)".

### Checklist

```
~/whisper/
├── ggml-large-v3.bin          ← required
└── ggml-silero-v5.1.2.bin     ← optional
```

Run `__Installieren.command` once more at the end: it checks whether the model is
in the right place and reports it in red if not.

## Usage

1. Double-click **`__Transkribieren.command`**
2. Choose a recording (the file dialog opens in `~/Aufnahmen`, or in the script's folder if that does not exist)
3. In **one settings window**, choose the language (**Automatic** is preselected; or English, German, Polish) and the model (the default is preselected, and every model in `~/whisper` is available). Timestamps are on by default; untick the box for plain text. Then click **Start**
4. Watch the progress in the Terminal window: a progress bar with percentage, elapsed time and an estimate of the remaining time. Wait until "Done!" appears. The Terminal window closes itself afterwards.

If something goes wrong, the Terminal window stays open and shows the error.

`__Transkribieren.command` is self-contained. You can copy it on its own to any
location, as long as the tools and the model are installed.

## Recording meetings (Zoom, Teams, Slack, ...)

Double-click **`__Aufnehmen.command`** (or start it from Spotlight, see below). The
recording **starts immediately**, there is no start dialog. Hold your meeting, then
click the red **● REC** item in the menu bar and choose **Stop recording**
(or press Ctrl+C in the Terminal). No window stays on your screen while you
record, and you can minimize the Terminal window. Your microphone **and** the sound of your Mac are recorded into one
file, `~/Aufnahmen/Meeting_<date>_<time>.m4a`. Afterwards a dialog lets you
transcribe it right away (**Transcribe**), just keep it (**Keep**) or move
it to the Trash (**Delete**).

- No extra audio driver (BlackHole, Loopback) is needed. The Mac's audio is
  and the microphone are captured directly with Core Audio.
- **It keeps recording when the screen turns off or the Mac is locked.** (Closing the
  lid still puts the Mac to sleep, see below.)
- **First run:** a small helper program is compiled (about half a minute). This
  needs the Xcode Command Line Tools (`xcode-select --install`; they are already
  there if you use Homebrew).
- **Permissions:** macOS asks to allow **Terminal** to record **system audio**
  (needed for the Mac's sound) and to use the **Microphone**. Allow both. If you
  denied it earlier: System Settings → Privacy & Security → Screen & System Audio
  Recording (section "System Audio Recording Only") and Microphone. Without the
  system-audio permission the Mac's sound is silent; the final check warns you about it.
- While recording, the Terminal shows the elapsed time and a level meter for the
  Mac's sound and your microphone. If a source stays empty, you will also get a
  warning at the end.
- Requires macOS 14.2 or newer.
- **Level meters** for the Mac's sound and your microphone update five times per
  second and are scaled like your ear (logarithmic), so even quiet speech is visible.
- **You can see that it really records:** the Terminal line and the menu bar menu
  show how much audio is already written to the file and its size, and the menu bar shows
  "(paused)" if recording stops. There is deliberately no sound or notification. When you finish, the dialog shows
  the length of the file next to how long the recording ran, and warns if minutes
  are missing.
- **Closing the lid / sleep:** while the Mac sleeps nothing is recorded. When it wakes
  up, the recording resumes automatically in the same file (the stream is
  restarted within a few seconds). During the gap the menu bar shows "(paused)".
  The Mac is kept from going to sleep by itself while recording; closing the lid
  still puts it to sleep.
- The **built-in microphone of the Mac is always used**, not a connected Bluetooth
  headset (headset microphones often deliver silence or switch the audio mode).
  You can still wear headphones to listen.
- **Always tell the other participants that you are recording.** Recording a
  conversation without consent is not allowed in many countries.
- **Nothing is thrown away on errors.** While recording, the raw tracks are kept in a
  `Raw_data_<date>_<time>_...` folder next to the recordings. It disappears once the
  final file is saved. If something fails or the recorder crashes, the folder stays
  and the message tells you where it is.
- Use `AUFNAHMEN_ORDNER` to save somewhere other than `~/Aufnahmen`.

### Starting the recording quickly (Spotlight or keyboard shortcut)

Spotlight and Siri are not allowed to open `.command` files in Terminal
(macOS says "Siri is not allowed to open documents in Terminal"). Run
**`__App-erstellen.command`** once. It creates two small starter apps,
`~/Applications/Aufnehmen.app` and `~/Applications/Record.app`, that open
`__Aufnehmen.command` in Terminal.

- Press **Cmd+Space**, type `Aufnehmen` or `Record`, press Enter.
- The first time, macOS asks whether the app may control Terminal. Allow it.
- **Keyboard shortcut:** open the Shortcuts app, create a shortcut with the action
  "Open App" → Aufnehmen, and add a keyboard shortcut in its details.
- If you move the project folder, run `__App-erstellen.command` again (the apps
  point to the script in the folder they were created from).

## Updating or switching models

Double-click **`__Modelle.command`**. It asks Hugging Face for the current list of
whisper.cpp models (newest first), shows size, a short description (speed vs. accuracy, derived from the model name) and date, and marks what you
already have and what is the current default. Pick a model and it will:

1. download it to `~/whisper` (after asking, the files can be up to 3 GB; an interrupted download resumes on the next run),
2. optionally set it as the new default for `__Transkribieren.command`.

The default is stored in the text file `~/whisper/default-model` (just the file
name). Without that file, `ggml-large-v3.bin` is used. To update the program
itself (needed for some new models), run `brew upgrade whisper-cpp`.

## Configuration

Different model paths can be set via environment variables:

| Variable | Default |
|---|---|
| `WHISPER_MODEL` | model from `~/whisper/default-model`, else `~/whisper/ggml-large-v3.bin` |
| `WHISPER_VAD_MODEL` | `~/whisper/ggml-silero-v5.1.2.bin` |

## Troubleshooting

| Message | Fix |
|---|---|
| `ffmpeg fehlt` (ffmpeg missing) | `brew install ffmpeg` |
| `whisper.cpp fehlt` (whisper.cpp missing) | `brew install whisper-cpp` |
| `Modell nicht gefunden` (model not found) | Step 3 above: put the model at `~/whisper/ggml-large-v3.bin` |
| Terminal window does not close | On first run macOS asks whether Terminal may be controlled: allow it |

## Development

Run the regression tests before committing a change:

```bash
tests/run.sh
```

They make no sound, open no windows and do not touch your recordings or models.
`tests/run.sh --live` additionally records real audio (plays test tones, uses the
microphone). Rules for new features and fixes are in `AGENTS.md`.

## Manual test checklist

The automated tests cannot click, listen, lock the screen or plug in headphones.
Go through this list to check that everything still works, at least the part you
changed.

**What the automated tests already cover** (no need to check by hand): the logic of
all scripts with simulated dialogs, tools and downloads (mixing, warnings, raw files
after a crash, dialog buttons, transcript format), building the starter apps, and
writing audio in the recorder. With `--live` also: real recording of Mac sound and
microphone, surviving a killed recorder, restarting a stalled capture, and the
fallback capture method.

### Quick check (about 5 minutes, after any change to recording)

1. Quit Terminal (Cmd+Q). Start **Aufnehmen** with Cmd+Space.
   → Exactly **one** Terminal window; recording starts at once; the red reminder to
   tell participants is shown.
2. Look at the menu bar and the Terminal line.
   → **● REC** with a running time; both level bars (Mac, Mic) move when a
   video plays and when you speak; "File" time and size grow.
3. Minimize the Terminal. Play a video, speak, then choose **Stop recording** in
   the menu bar.
   → A dialog appears in front with **Delete / Keep / Transcribe** and the
   length of the file. No warning.
4. Listen to the file in `~/Aufnahmen`.
   → Your voice and the video are both there, at normal pitch, without gaps. No
   `Raw_data_...` folder is left.
5. At no point did the Mac make a sound or show a notification of its own.

### With Bluetooth headphones (past bugs only showed here)

6. Connect the headphones **before** starting and repeat steps 1–4.
   → No crash; the video is not higher-pitched or choppy; your voice comes from the
   Mac's built-in microphone (loud enough when you speak at the Mac).
7. Start a recording **without** headphones, connect them after 20 s, disconnect
   them 20 s later, keeping a video playing.
   → Recording continues; the video is audible in all three parts (a gap of a few
   seconds at each switch is fine).
8. Record during a real or test call in Zoom, Teams or Slack with the headphones.
   → Both sides of the call are in the file.

### Screen, lock and sleep

9. Record with a video playing, lock the Mac (Ctrl+Cmd+Q) for 2 minutes, unlock.
   Do the same letting the screen turn off by itself.
   → The whole time is in the file, with sound.
10. Close the lid for 1 minute during a recording, open it.
    → Recording resumes by itself; only the sleep time is missing.
11. Make one long recording (30 minutes or more).
    → The length in the dialog matches how long it ran.

### Buttons and warnings

12. After a recording click **Keep** → file stays, Terminal window closes.
13. After another one click **Delete** → the file is in the Trash.
14. After another one click **Transcribe** → the settings window opens for
    that file.
15. Record without playing anything on the Mac → the dialog still appears and warns
    that the Mac sound was silent; the Terminal window stays open.
16. Stop one recording with Ctrl+C instead of the menu bar → saved as usual.

### Transcription

17. Double-click `__Transkribieren.command`.
    → The file dialog opens in `~/Aufnahmen`. One settings window: **Automatic**
    preselected, default model preselected, all downloaded models listed,
    timestamps ticked.
18. Transcribe a short real recording, with a narrow Terminal window.
    → One progress line that updates in place, with percentage and remaining time;
    the text is correct and has timestamps; "Done!" appears, **Show in Finder**
    works, the window closes.
    Also transcribe one **Polish** recording with **Automatic**, and a mixed-language
    one if you have it → the Polish text is correct. (Automatic detection decides
    from the beginning of the recording; for mixed meetings choose the main language.)

### Models, installation and starter apps

19. Run `__Modelle.command`, download a small model and set it as default.
    → The list loads, the download finishes, `__Transkribieren.command` preselects
    it. Set your old default back afterwards.
20. Run `__App-erstellen.command`.
    → Cmd+Space finds **Aufnehmen** and **Record**; your keyboard shortcut still
    starts the recording; with Terminal already open you get one new window.
21. On a second or freshly set up Mac: `__Installieren.command`, copy the model,
    record and transcribe once.
    → The permission prompts (system audio, microphone, controlling Terminal)
    appear, and everything works after allowing them.
