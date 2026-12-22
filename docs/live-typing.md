# Live typing

How `dictate-core.ahk` puts words into the field of another program while recording. For those who
read or change the code; users need only [README.md](../README.md).

## Why this way

| Way | Why or why not |
|---|---|
| Erase back and type again | one comma near the beginning retypes the whole text, and you see it |
| Only add words | recognition errors stay: the final text often changes words at the beginning |
| A Windows input method (TSF) | the official way for speech, but a separate C++ module loaded into every program |
| Type into a window without the focus | Chromium drops such keys |
| Select the whole text and paste the new one | a selection draws a dark background under all the text, it looks like a flash |
| **Replace only the changed letters, without a selection** | chosen: the rest of the text does not move |

## The rule

The script remembers the field: the window at the start of the recording, the number of the field in
its program and the address of the page after the first words in it (a browser tells a new address
only after something on the page has changed). The address is needed because OpenChamber has one field
for all chats and only changes the text in it, while the address names the chat
(`?session=ses_…`).

The words go into the field when the cursor is in that same field on that same page, right after
the words already there. Otherwise they are collected. This is checked at every reading; the script
does not watch keys or the mouse, and never moves the focus.

## Replacing

| What changed | What the script does |
|---|---|
| Words were added at the end | types them |
| Letters inside changed | puts the cursor after them, erases them and types the new ones; word by word, from the end to the beginning |

The cursor is put through UI Automation, the Windows interface of screen readers. Its count of letters
cannot be trusted: Chromium counts an empty line in one answer and not in another. So after every
move `FitRange` reads the text before the place and in it, and corrects until the letters are the
same. If they are not, nothing is replaced.

## Modifier keys

While Ctrl, Shift, Alt or Win is held the script sends nothing, and it always sends with `{Blind}`.
Otherwise AutoHotkey lets go of the Ctrl you are holding and presses it again for a moment. Other
programs see a double Ctrl: a translator opens and takes the focus.

## Special cases

| What happened | What the script does |
|---|---|
| The field became empty in the middle of a recording: the message was sent | ends the recording, puts nothing more in |
| Another chat is open | waits; writes nothing there |
| The recording was ended in another window or chat | adds the end when the cursor is back in its field; a new recording cancels that |
| The program did not take a replacement | tries again; never inserts the whole text a second time |

## Check

After the final text, `field check` in `dictate.log` tells whether the field holds as many
characters as the hook wrote in its line `captured N chars`, and whether it is the same text.
