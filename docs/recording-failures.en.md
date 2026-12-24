# Recording failures

How `dictate-core.ahk` notices that a dictation is not going on, and what it does. For those who
read or change the code; users need only [README.en.md](../README.en.md).

## Three failures at the start of a recording

| What broke | Microphone in Claude Code | What the script does |
|---|---|---|
| The recording did not start: the key press got lost or Claude Code hangs | not open | sends Space again after 2 seconds; if that does not help, `No mic` |
| It is recording, but there is no sound at all, not even the noise of a quiet room (the level stays below `deadLevel`) | open | cancels the recording after 3 seconds, `No sound` |
| It is recording, but not one letter has appeared: recognition is not answering or you were silent | open | cancels the recording after 7 seconds, `No words` |

With the first letter on screen these checks are over.

## The repeated Space

Claude Code does not see Ctrl+Space: the script catches it and sends a Space to the Claude Code
window. There a Space both starts and ends a recording, so the script sends it a second time only
when all of this is true:

- 2 seconds have passed since the first Space;
- Claude Code has not opened the microphone;
- its window does not show `REC`;
- it has no unread key presses: otherwise the first Space is not lost, only waiting.

It is repeated once per recording. The clock and the wait for the first words then start over.
If the script cannot read the Claude Code window, it does not repeat the Space.

## Where it is in the code

| What | Function | Setting in `dictate.ini` |
|---|---|---|
| Microphone open | `MicInUse` | |
| Repeated Space | `WatchMicStart`, `ClaudeMissedSpace`, `RepeatSpace` | |
| `No mic` | `RecTick` | |
| `No sound` | `WatchSpeech` | `noSoundErrorSec`, `deadLevel` |
| `No words` | `WatchSpeech` | `noWordsErrorSec` |

Every failure and every repeated Space is written to `dictate.log`.
