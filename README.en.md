# claude-dictate

English · [Русский](README.md)

Voice typing for Windows in any program, on the speech recognition of Claude Code. Press
Ctrl+Space, speak: **the words appear right in the input field while you speak**, and
corrections are made in place. Press Ctrl+Space again and the final text is there.

- Free: recognition does not count toward the subscription limits. The text is taken before it reaches
  the model; the only request to it is a short session title, once per start, on Haiku.
- What you typed yourself, attached files and formatting stay as they are.
- One small AutoHotkey script, no build, no dependencies.

## Requirements

- Windows 10/11 and [AutoHotkey v2](https://www.autohotkey.com/), 64-bit.
- [Claude Code](https://code.claude.com/) 2.1.295 or newer, signed in with a claude.ai account
  (Pro, Max, Team or Enterprise). Dictation does not work with an API key.
- A microphone that desktop apps may use (Windows privacy settings).

## Getting started

1. Copy the folder anywhere. Speech is recognized as Russian by default: for English change
   `"language": "ru"` to `"en"` in `dictate-settings.json`.
2. Double-click `dictate-start.ahk`. The first time it asks for the Claude profile. With one account just press OK.
3. A console with Claude Code opens and minimizes itself after a few seconds. If Claude Code asks about
   the login or trust in the folder, it stays open: choose Yes about the folder, and if you are
   not logged in, type `/login` and log in. After that you can dictate.
4. `○ ready` appears in a corner of the screen: you can dictate.

The menu: right-click `○ ready` or the green "H" in the tray. `Claude window: hidden` takes the console
off the taskbar, too. The script does not start with Windows by itself; `Autostart` turns that on.

## Dictating

| Key | Action |
|---|---|
| Ctrl+Space | start |
| Ctrl+Space again | finish, the final text is in the field |
| Escape while recording and until the text is in | cancel, the dictated words are taken out; the chat does not get this Escape |

- **Start speaking when `● REC` lights up.** Usually that is a fraction of a second; what is said earlier is lost.
- **You can type meanwhile.** Your letters stay where they are, the next words come after them.
- **In the Claude Code window opened by the dictation** Ctrl+Space does not start a recording.
- **You selected text in the field.** The words wait until nothing is selected.
- **You went to another window or chat.** The words wait and go in when you are back in the field.
- **You sent the message without finishing.** The recording goes on, but nothing more goes in until
  the next one. Stop it with Escape.
- **Ctrl+Z** takes the dictation back like ordinary typing.
- Claude Code ends a recording by itself after a minute without words and after 10 minutes. The
  text is inserted then, too. Before version 2.1.332: after 15 seconds and after 2 minutes.

## Where it works

| Where | How the words appear |
|---|---|
| OpenChamber, sites, Electron programs, Telegram, Windows programs | in the field while you speak |
| Programs that do not show their field to Windows (a terminal) | all at once at the end |

While the words cannot go into the field, a small window with the live text is shown next to the
indicator.

## What the indicator says

| Indicator | Meaning |
|---|---|
| `○ ready` | ready |
| `↻ updated` | ready; Claude Code has a new version, press `Reload` in the menu when convenient |
| `○ default mic` | ready, but the chosen microphone is not connected: the default one of Windows records |
| `… mic` | the microphone is coming on, do not speak yet |
| `● REC 09:53` | recording, time left |
| `… process` | waiting for the final text |
| `✓ pasted` | done |
| `✕ ESC` | cancelled |
| `in Claude` | the text did not go in. Put the cursor back into the field with the dictated words and it goes in by itself. If there were no words yet, copy it from the Claude Code window |
| `No login` | not logged in to Claude, dictation is off: type `/login` in the Claude Code window |
| `No trust` | Claude Code asks about trust in the folder: choose Yes in its window |
| `No mic` | the recording did not start, try again |
| `No sound` | no sound from the microphone: start again; if it comes back, check in the menu whether the right one is chosen |
| `No words` | not a word in 7 seconds: you were silent or recognition does not answer |
| `No speech`, `No text`, `No Claude` | an error, see `dictate.log` |

On an error a `NOT RECORDED` banner also comes up in the middle of the screen, so you do not go on
speaking for nothing; if Claude Code is not ready yet, it is `NO LOGIN` or `NO TRUST`. A click closes it.

## Settings

- **Microphone:** `Mic:` in the menu. Claude Code records from the default microphone of Windows,
  which is not always the one you speak into. The choice is for Claude Code only, all its windows; the
  other programs keep theirs. While the chosen one is not connected, the default is used.
- The menu: profile, console window, `Live typing` (off = the text comes only at the end),
  `Corrections` (how OpenChamber is corrected: all at once or word by word), `Input console` (always
  show the window with the live text), autostart.
- `dictate.ini`: hotkeys, places, limits. Every key has a comment. Press `Reload` after editing.
- The language: `language` in `dictate-settings.json`, `ru` by default
  ([list](https://code.claude.com/docs/en/voice-dictation)).

## Limitations

- Recognition quality depends on Anthropic's server. English terms in Russian speech are recognized
  poorly, there is no custom vocabulary.
- The first word sometimes shows up only at the end: Claude Code does not show it earlier.
- Windows only, at most 10 minutes per recording.

## Something similar in Claude itself

The Claude desktop app has dictation into almost any app, too:
[Quick write](https://support.claude.com/en/articles/18981055-use-quick-write-in-claude-desktop).
Give it a try as well.

## Inside

[How it works](docs/how-it-works.en.md) · [Live typing](docs/live-typing.en.md) ·
[Recording failures](docs/recording-failures.en.md)

## License

MIT. Not affiliated with or endorsed by Anthropic; Claude is a trademark of Anthropic, PBC.
