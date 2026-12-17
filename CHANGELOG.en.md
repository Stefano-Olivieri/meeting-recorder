# Changelog

[Italiano](CHANGELOG.md) · **English**

## 0.2.0 (14 December 2026)

**Your voice is recorded, even while you are muted in Teams.** A test showed that macOS cannot see when you mute yourself in Teams, so for now the microphone is recorded for the whole call: what you say while muted ends up in the audio and in the transcript. Respecting mute will come in a later version.

- The window and the popup show a notice that the microphone is recorded even while muted.
- While recording, the menu bar icon's menu shows the same notice.

## 0.1.1 (14 December 2026)

**Your voice is not recorded yet.** On 30 June 2026 Microsoft retired the Teams API the app used to know when you are muted. The new method will come in a later version.

- The version number and these notes are in the Help menu and in the menu bar icon's menu.
- Removed the notice asking you to turn on a Teams option that no longer exists.
- The app no longer tries to connect to the retired API.

## 0.1.0 (11 December 2026)

First version.

- Popup when a Microsoft Teams call starts, with recording stopping automatically at the end.
- Microphone and Teams audio recorded on two separate tracks.
- The microphone is closed while you are muted in Teams or on the Mac.
- Echo removal when you use speakers.
- Local transcription in Italian and English, telling voices apart.
- Archive with search, playback, renaming people and Markdown files.
