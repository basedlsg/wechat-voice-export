# wxvoice

Save WeChat voice messages as audio files on a Mac.

WeChat for Mac has no "save" button for voice messages. `wxvoice` records only WeChat's own sound while you play each message, then cuts the recording into one file per message.

It does not read WeChat's database, needs no decryption key, and does not restart or modify WeChat.

## How it works

1. `wxvoice record` listens to one app's audio (WeChat by default) through macOS ScreenCaptureKit. Other apps' sound is not recorded.
2. You click each voice message in WeChat, one at a time. Each one plays at normal speed.
3. An app that is not playing is captured as exact digital silence, so the gap between two messages is unambiguous. `wxvoice` cuts at those gaps.
4. You press Ctrl-C. Each message becomes a WAV and an M4A file, numbered in the order you played them.

Because it records playback, a 60-second message takes 60 seconds.

## Requirements

- macOS 13 or later
- Xcode command line tools (`xcode-select --install`), for `swift build`
- WeChat for Mac, signed in, with the voice messages visible in a chat
- The "Screen & System Audio Recording" permission for the app you run it from (Terminal, iTerm, or the editor whose built-in terminal you use)

No other software is needed. `ffmpeg` is not used.

## Build

Clone this repository, then from its folder:

```bash
swift build -c release
```

The program is then at `.build/release/wxvoice`. The first build takes about a minute.

## Try it without WeChat

```bash
.build/release/wxvoice selftest
```

This builds a synthetic recording (three tones, a short blip, silences), splits it, and checks the result. It needs no permission and plays no sound.

## Use it

Check that everything is in place:

```bash
.build/release/wxvoice doctor
```

If the permission is missing, `doctor` says so and asks macOS to show its permission prompt, which also adds your terminal app to the list. Turn it on in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and reopen the terminal app. The permission does not take effect until you do.

Record into a new, empty folder:

```bash
.build/release/wxvoice record ~/Desktop/wechat-voice
```

Then, in WeChat:

1. Open the chat and click the first voice message.
2. Wait until the terminal prints `clip 1 done: 44.0 s`.
3. Click the next one. Repeat.
4. Press Ctrl-C in the terminal.

Play one message at a time, and let each one finish. Clicking another message early can cut the current one short.

`wxvoice` refuses a folder that already holds an export, so two sessions never mix and an earlier recording is never overwritten. If a session records only silence, nothing is kept and the folder can be used again.

If `record` says WeChat "is not available to record" while it is open, make sure its main window is open (not just the menu bar icon) and try again.

## What you get

```
wechat-voice/
  01_44s.m4a        AAC, mono
  02_34s.m4a
  ...
  wav/01_44s.wav    32-bit float WAV, mono
  wav/02_34s.wav
  index.csv         one row per clip
  session.wav       the whole recording; delete it if you do not need it
```

- **Names.** The number is the order you played the messages in. The `44s` part is the length of the sound rounded to whole seconds, which is what WeChat shows next to the message, so you can match files to messages.
- **No send times.** WeChat's chat window shows a time only for groups of messages, not for each one, so the files carry no send time.
- **Padding.** Each file has 0.05 s of silence before and after the sound. The `seconds` column in `index.csv` includes it (a 44.04 s message is listed as 44.14).
- **Mono.** The two captured channels are averaged into one. WeChat plays voice messages identically on both channels, so nothing is lost. For another app with real stereo sound (see `--app`), the average is what you get.
- **WAV.** 32-bit float, at the captured sample rate (48 kHz). Float is used because WeChat's playback can peak slightly above full scale (we measured up to +0.2 dB); a 16-bit file would clip those samples.
- **M4A.** AAC with a 128 kbps target. An M4A cannot hold samples above full scale, so after encoding, each M4A is decoded and checked; if it would clip, it is encoded again slightly lower. `index.csv` records the change in `m4a_gain_db` (0 means untouched). M4A files are about 0.06 s longer than the WAV because of how AAC is framed.

To cut an existing `session.wav` again with different settings, give a different new folder:

```bash
.build/release/wxvoice split ~/Desktop/wechat-voice/session.wav ~/Desktop/wechat-voice-2 --gap 2
```

## Options

| Option | Default | Meaning |
|---|---|---|
| `--app <bundle-id>` | `com.tencent.xinWeChat` | Which app to record. |
| `--gap <seconds>` | `1.0` | Silence that separates two messages. |
| `--min-clip <seconds>` | `0.5` | Sounds shorter than this are ignored. |
| `--no-m4a` | off | Write only WAV files. |

`record` takes exactly one folder. `split` takes the recording and one folder.

Exit codes: 0 when at least one clip was written, 1 when no clip was found or something failed, 2 for a mistake in the command line.

## Letting an AI agent do the clicking

`wxvoice` does not click for you. An agent that can control the screen can. [docs/agent-playbook.md](docs/agent-playbook.md) lists the steps and the WeChat quirks that cost time when this was first done.

## What has been tested

On one Mac: macOS 26.2, Apple Silicon, WeChat 4.2.0.

- **The method.** 20 voice messages from one chat, 3 to 60 seconds long, were recorded with an earlier build of the same recorder code. Every exported length was within 0.52 s of the length WeChat shows, and no clip had a dropout.
- **The splitter in this repository** reproduces those 20 clips from the saved session recordings, and `selftest` passes.
- **A live run with this build.** `record` was run against WeChat while two of those messages were played (4 s and 11 s). It printed `clip 1 done: 3.7 s` and `clip 2 done: 11.0 s` as each one ended, and wrote two clips of 3.76 s and 11.08 s, the same lengths as in the 20-message run.
- **Stopping.** The recorder was stopped with Ctrl-C, a terminate signal, and a closed terminal; each time it finalized the recording and exited cleanly. A silent 6-minute session also closed cleanly.
- **Output volume.** The recorded level did not change with the Mac's output volume (same peaks at 52% and 100%). A muted output was not tested.

Not tested yet:

- A long `record` session with this build (the live run above was two messages).
- The capture stopping on its own mid-session (WeChat quitting, a full disk). The code saves what was recorded so far, but this path has not been triggered in a test.
- Other macOS versions, Intel Macs, other WeChat versions.
- Voice messages in group chats, and audio from apps other than WeChat.

## Limits

- Real time only: total time is the sum of the message lengths plus your clicking.
- The messages play out loud through your current output while they are recorded.
- A message with more than 1 second of exact digital silence inside it would be split in two. None of the 20 tested messages had any. If you get more clips than messages, run `split` again with a larger `--gap`.
- Any other sound WeChat makes during recording is recorded too. Sounds under 0.5 s are ignored; longer ones become extra clips you can delete.
- M4A files are written only for 44.1 and 48 kHz recordings (`record` always uses 48 kHz). For other rates, `split` writes WAV only and says so.

## Other routes that were tried first

- **Recording the Mac's whole output** through a loopback device: any other app playing sound ends up in the recording.
- **`ffmpeg -f avfoundation`** from a loopback device: on the test Mac it dropped about 6% of the samples (a 10 s tone was recorded as 9.39 s).
- **Reading WeChat's local database**: the voice data is there, but the database is encrypted and getting the key means re-signing and restarting WeChat. Not needed for this.

## Privacy

Everything stays on your Mac. `wxvoice` makes no network connection. Use it for messages you are entitled to keep.

Not affiliated with Tencent or WeChat.
