# Live typing

How `dictate-core.ahk` puts words into the field of another program while recording. For those who
read or change the code; users need only [README.en.md](../README.en.md).

## Why this way

| Way | Why or why not |
|---|---|
| Erase back and type again | one comma near the beginning retypes the whole text, and you see it |
| Only add words | recognition errors stay: the final text often changes words at the beginning |
| A Windows input method (TSF) | the official way for speech, but a separate C++ module loaded into every program |
| Type with keys (`SendInput`) | mixes with the keys of the user: Ctrl+Space at the end of a recording ate a space |
| Select the whole text and paste the new one | a selection draws a dark background under all the text, it looks like a flash |
| **Replace only the changed letters, without a selection** | chosen for plain fields: the rest is not touched, Ctrl+Z works |
| **Write the whole text of the field in one command** | chosen for the editors of web pages: always one picture |

## The rule

Our words are in the field with the cursor: it is our field, write. They are not: do not write, the
words are collected. Before the first word the field with the cursor is ours. This is checked at
every reading. The script does not move the focus between windows.

## One way for all programs

New words, corrections, the final text, Escape: all the same (`PutWords`).

1. Read the field (`ReadField`).
2. Compare it with what was left there last. The difference is the user's own change; it stays where
   it is (`TakeUserChange`).
3. Put the new words into our part (`WithUserChange`).
4. Write.

Only the writing differs. The keyboard is not used for either:

| Writing | When | What you see |
|---|---|---|
| the whole text in one command (`WriteWhole`) | the editor of a web page with nothing but plain text in it | one picture |
| the changed words as the field's own input (`WriteTyped`) | all other fields | one picture up to 400 letters from the end, further away word by word |

There is no list of programs. Each way is used where Ctrl+Z works with it: the editor of a web page
keeps its history itself and takes the new text as an edit, while a plain field loses its history when
all its text is replaced, so it gets only the words.

The editor of a web page also gets only the words if something would be lost otherwise:

- bold, a link, code, a list, a quotation or several paragraphs;
- a picture, or an OpenChamber chip that does not tell the text behind it: a link to a chat or an issue,
  an attached file (an attached picture does not stand in the way);
- a very long text in OpenChamber: its editor tells only the visible part;
- the editor did not take the text (Lexical). Checked once per recording, at the first words.

The reason is in `dictate.log`: `words go in …`.

| Field | Writing | Ctrl+Z brings back the text before |
|---|---|---|
| OpenChamber (CodeMirror), ProseMirror, Quill | whole | yes |
| plain field of a browser, Lexical | words | yes |
| field of a Windows program (Edit) | words | only the last correction: the field remembers one step |
| RichEdit, WPF, a bare `contenteditable` | words | yes, together with what was typed right before the dictation |
| Telegram | words | yes, at the first press; after that come the words in between. Bold stays. After writing the whole text bold is gone and Ctrl+Z does nothing |

Checked on a bench on a hidden desktop, OpenChamber also by real dictation, Telegram in Saved Messages.

## Writing the whole text

| What matters | How it is done |
|---|---|
| Cursor and scrolling stay | for the command the focus goes from the field to the page and comes back at once, all within one picture: without the focus the editor does not ask where the cursor is and keeps it itself |
| Empty lines | in CodeMirror the text is read line by line: the text of the field as a whole loses them |
| Chips of files and commands | the full name comes from the tooltip: `@src/plan.md`, `$skill`, `#snippet`, `[name.md](C:/path/name.md)`; an attached picture is told by its file name: `[image-1.png]` |
| The user is typing | the words wait for a pause of 0.4 s, else a letter not shown yet would be lost |
| The browser told an old text | before writing, a harmless command makes it tell the present one (`IsPresent`) |

## Writing the words

The window with the cursor gets Windows messages (`TellWindow`): a letter is `WM_CHAR`, erasing is a
Backspace of three messages. Each waits for the answer: while Chromium erases a letter it takes the
next ones from the queue and would put them in first. The key queue and the hooks of other programs
see none of it.

If it is at most 400 letters to the end of our words, the tail is erased and typed anew in one go, and
the cursor does not move. The number was measured in browser fields: 400 letters take 0.14 s and one
picture, with 800 there are sometimes two. Further from the end the cursor is put after the wrong
letters. The count of letters cannot be trusted: Chromium counts an empty line in one answer and not in
another. So after every move `FitRange` reads the text before the place and in it, and corrects until
the letters are the same.

While Ctrl, Shift, Alt or Win is held the next message waits: with Ctrl a browser drops spaces, digits
and Latin letters, and Backspace erases a word. These keys themselves do not count as typing.

The small window with the live text comes up only if the reason to wait lasts: not while the user is
typing, and not for a single reading.

A program without a readable field gets the whole text at the end (`PasteText`), as letters, too: a
classic console, Windows Terminal (the open tab), mintty. A line break becomes a space, else a terminal
would run the command. If the cursor is not in a text (a page, a button, a list of files) or the
program runs as administrator, nothing is typed: the text is in the Claude Code window and the indicator says
`in Claude`. The clipboard is never touched.

## Special cases

| What happened | What the script does |
|---|---|
| The message was sent in the middle of a recording | our words are not in the field: waits, puts nothing in until the next recording |
| Another chat is open | the same: waits, writes nothing there |
| The recording was ended in another window or chat | adds the end when the cursor is back in the field with our words; a new recording cancels that. If no words were in a field yet, there is nowhere to put it: the text stays in the Claude Code window |
| Text is selected in the field | waits until nothing is selected: a typed letter would replace all of it |
| Text was selected at the start | the first word takes its place, Escape puts it back |
| The user put a line break or an emoji between our words | it is never erased and typed again: a browser drops a typed line break, and one Backspace takes a whole flag |
| Escape | the cursor goes one sign back and returns, then the dictated words are taken out: two steps for the editor, so one Ctrl+Z brings all back with the last words, the cursor at the end. Checked in CodeMirror and a plain browser field; ProseMirror and Quill still join the steps by time |
| Two changes of the user in one phrase | all between them counts as theirs, too: it is not corrected, Escape leaves it |
| A field that closes without the focus (renaming in place) | in a plain field the focus does not leave; a move of the cursor makes the Ctrl+Z step there |
| The writing failed (another window, no answer from the field) | tries again at the next reading |
| It was written, but the words are not seen in the field | waits for them; never puts them in a second time, the text is in the Claude Code window |

## Check

After the final text, `field check` in `dictate.log` tells whether the field holds the text that was
put in; line breaks are not compared. The number is the length of the final text, the same as in the
line of the hook `captured N chars`.
