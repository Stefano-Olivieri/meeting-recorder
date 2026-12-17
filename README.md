# Meeting Recorder

**English** · [Italiano](README.it.md)

A Mac app that records Microsoft Teams calls and transcribes them, showing who said what. Everything runs on your Mac: no subscription, and no audio or text is sent to any service.

The app's interface is in Italian. Menu and button names below are given in English, with the Italian label in brackets.

![Window showing a sample transcript](docs/finestra.png)

> **Status: version 0.2.0. Your microphone is recorded for the whole call, even while you are muted in Teams.** The app used the Teams local API to know when you are muted, but Microsoft [retired it on 30 June 2026](https://mc.merill.net/message/MC1266901), and macOS does not expose the Teams mute state any other way. Respecting mute will come in a later version.
>
> Call detection, the popup and recording the other participants work in a real call. Transcription, speaker separation and echo removal have only been tested with synthetic audio.

## What it does

- **Reminds you to record.** When a Teams call starts, a popup appears with *Record* (*Registra*) and *Ignore* (*Ignora*). Nothing starts without your click, and recording stops on its own when the call ends.
- **Records you and the others on separate tracks**, with no extra audio drivers and no bot joining the call.
- **Records while muted, for now.** The microphone is recorded for the whole call, even while you are muted in Teams (see *Status*).
- **Works with speakers too.** The other participants' voices picked up by your microphone are removed before transcription.
- **Transcribes Italian and English**, detecting the language of each call.
- **Tells voices apart**: *Me* (*Io*), *Person 1* (*Persona 1*), *Person 2*… You can rename them and, if the automatic count is wrong, set how many people are speaking.
- **Keeps an archive** with search, playback from any point and a Markdown file for each call.

## Requirements

- Mac with Apple silicon and macOS 14.4 or later (tested on an M2 with macOS 27.2)
- Microsoft Teams (new version)
- To build: Command Line Tools with Swift 6.2 or later. Full Xcode is not needed.

## Installation

```bash
xcode-select --install   # only if you don't have the Command Line Tools yet
./scripts/build-app.sh
cp -R "dist/Meeting Recorder.app" /Applications/
open "/Applications/Meeting Recorder.app"
```

The first transcription downloads the models from Hugging Face (about 630 MB) and prepares them for your Mac: this can take a few minutes. After that no internet connection is needed.

### First launch

1. **Grant the permissions.** On the first recording macOS asks for access to the microphone and to system audio.
2. **Optional:** from the menu bar icon, turn on *Open at login* (*Apri all'avvio del Mac*). The popup only appears while the app is running.

If you rebuild the app, macOS may ask for the permissions again, because it is not signed with an Apple certificate.

## Where the files are

Each call is a folder in `~/MeetingRecorder`:

| File | Contents |
|---|---|
| `trascrizione.md` | Transcript with names and times |
| `audio.m4a` | Full audio, about 25 MB per hour |
| `altri.m4a`, `parole.json` | Used to re-split the voices (another 25 MB per hour) |
| `call.json` | Data used by the app |

The models are in `~/Library/Application Support/MeetingRecorder`.

## How it works

| Step | Technology |
|---|---|
| Teams audio | Core Audio process tap |
| Call start and end | Teams' use of audio devices |
| Mute | Not detected yet: the Teams local API was retired and macOS does not expose mute |
| Echo | Frequency-domain adaptive Kalman filter, using the Teams track as reference |
| Transcription | Whisper large-v3 turbo with [WhisperKit](https://github.com/argmaxinc/WhisperKit) |
| Speech and voices | [FluidAudio](https://github.com/FluidInference/FluidAudio) |

Command-line tests, with `MeetingRecorder` in `.build/release`:

```bash
MeetingRecorder --test-echo near.wav far.wav   # measures echo removal (mono WAV, 16 kHz)
MeetingRecorder --transcribe folder            # transcribes io.caf and altri.caf
MeetingRecorder --voices folder 3              # re-splits the voices among 3 people
MeetingRecorder --monitor 30                   # shows for 30 s what it detects from Teams
```

## Known limitations

- The microphone is recorded even while you are muted in Teams: what you say while muted ends up in the transcript.
- Microsoft Teams only. Zoom, Meet and Slack are not detected.
- With short recordings or similar voices the automatic count can merge two people: set the number in *People* (*Persone*).
- One language per call.

## Ideas for the future

- List of action items
- Call summary

## Privacy and consent

The app does not notify the other participants. Tell them before you record, and check the laws of your country and your company's rules.

Independent project, not affiliated with Microsoft.

## Versions

The installed version number is in the *Help* (*Aiuto*) menu and in the menu bar icon's menu. What changed in each version is in the [CHANGELOG](CHANGELOG.en.md).

## License

[MIT](LICENSE)
