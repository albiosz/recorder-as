# Transkribieren

Audio- oder Videodatei auswählen, Sprache wählen, fertig: Du bekommst eine
Textdatei mit dem Transkript. Alles läuft **lokal auf deinem Mac** mit
[whisper.cpp](https://github.com/ggml-org/whisper.cpp). Nichts wird hochgeladen.

Das Ergebnis heißt wie die Aufnahme, nur mit `.txt`, und liegt direkt daneben.

## Voraussetzungen

- Mac mit macOS (getestet auf Apple Silicon)
- [Homebrew](https://brew.sh)
- ca. 3,2 GB freier Speicher für das Modell

## Installation

### 1. Repository laden

```bash
git clone git@github.com:albiosz/transkribieren.git
cd transkribieren
```

Oder auf GitHub **Code → Download ZIP** und entpacken.

### 2. Programme installieren

Doppelklick auf **`Installieren.command`** (oder im Terminal `./Installieren.command`).

Das installiert per Homebrew `ffmpeg` und `whisper-cpp` und legt den Ordner
`~/whisper` an. Das Modell lädt das Skript **nicht** herunter.

Beim ersten Start sagt macOS eventuell, die Datei sei von einem nicht
verifizierten Entwickler. Dann: Rechtsklick auf die Datei → **Öffnen** → **Öffnen**.
Falls die Datei nicht startet: `chmod +x *.command`.

### 3. Modell einsetzen (**ohne das geht nichts**)

Das Modell muss genau hier liegen, mit genau diesem Namen:

```
~/whisper/ggml-large-v3.bin
```

Zwei Wege:

**a) Von einem anderen Mac kopieren** (schnell, z. B. per AirDrop oder USB-Stick):
die Datei `~/whisper/ggml-large-v3.bin` dort holen und hier in `~/whisper` legen.

**b) Herunterladen** (ca. 3 GB):

```bash
mkdir -p ~/whisper
curl -L -o ~/whisper/ggml-large-v3.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin
```

### 4. Optional, empfohlen: Sprach-Erkennung (VAD)

Eine winzige Datei (ca. 1 MB), mit der Whisper Stille und Rauschen überspringt.
Das verhindert erfundenen Text und Endlos-Wiederholungen bei Pausen.

```bash
curl -fL -o ~/whisper/ggml-silero-v5.1.2.bin \
  https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
```

Wenn die Datei da ist, wird sie automatisch benutzt. Im Terminal steht dann
„(VAD ist aktiv)“.

### Checkliste

```
~/whisper/
├── ggml-large-v3.bin          ← Pflicht
└── ggml-silero-v5.1.2.bin     ← optional
```

`Installieren.command` am Ende noch einmal starten: Es prüft, ob das Modell
am richtigen Ort liegt, und meldet es sonst in Rot.

## Benutzung

1. Doppelklick auf **`Transkribieren.command`**
2. Aufnahme auswählen (das Fenster startet im Ordner der Datei)
3. Sprache wählen: Deutsch (Standard), Englisch oder Automatisch
4. Warten, bis „Fertig!“ erscheint. Das Terminal-Fenster schließt sich danach selbst.

Bei einem Fehler bleibt das Terminal-Fenster offen, dort steht die Meldung.

Die Datei `Transkribieren.command` ist eigenständig. Du kannst sie auch allein
kopieren und irgendwo ablegen, solange Programme und Modell installiert sind.

## Anpassen

Andere Modell-Pfade lassen sich über Umgebungsvariablen setzen:

| Variable | Standard |
|---|---|
| `WHISPER_MODEL` | `~/whisper/ggml-large-v3.bin` |
| `WHISPER_VAD_MODEL` | `~/whisper/ggml-silero-v5.1.2.bin` |

## Fehlersuche

| Meldung | Lösung |
|---|---|
| `ffmpeg fehlt` | `brew install ffmpeg` |
| `whisper.cpp fehlt` | `brew install whisper-cpp` |
| `Modell nicht gefunden` | Schritt 3 oben: Modell nach `~/whisper/ggml-large-v3.bin` |
| Terminal-Fenster schließt sich nicht | macOS fragt beim ersten Mal, ob Terminal gesteuert werden darf: erlauben |
