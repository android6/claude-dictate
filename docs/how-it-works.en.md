# How it works

Files, profiles and the inside of claude-dictate. For those who read or change the code; users need
only [README.en.md](../README.en.md).

More: [live typing](live-typing.en.md), [recording failures](recording-failures.en.md).

## Files

| File | Role |
|---|---|
| `dictate-start.ahk` | **run this one**: picks the profile and starts the core |
| `dictate-core.ahk` | the core: hotkey, Claude Code window, indicator, putting the text in. Does not run on its own |
| `dictate.ini` | settings; created from `dictate.example.ini`, not committed to git |
| `dictate-settings.json` | Claude Code settings for the dictation instance: language, tap mode, model, hook |
| `hook-grab.ps1` | the hook: intercepts the prompt, writes it to `dictate-out.txt`, stops Claude Code before the model |
| `dictate.log` | log: hook lines with the recognized text and `[ahk]` lines from the script; at the start the last megabyte is kept |

## How the profile is chosen

A profile is a Claude Code config directory (`CLAUDE_CONFIG_DIR`) with its own login,
recognizable by a `.credentials.json` inside. `default` is Claude Code's own `~\.claude`.

**One account, the usual case.** Press OK on the preselected `~\.claude` in the first-run
dialog. The launcher starts the core with `default`, the core starts Claude Code without
`CLAUDE_CONFIG_DIR`, Claude Code uses `~\.claude`. The menu shows `Profile: default`. Cancel in that
dialog means "do not start"; the question comes back next time.

**Several accounts.** Pick the profile folder in the first-run dialog. It becomes `last`
in `dictate.ini`, its parent folder becomes `dir`, and every sibling folder with a
`.credentials.json` shows up in the tray menu. With `dir` empty the parent is your user
folder, which covers the usual `~\.claude-work`, `~\.claude-personal` layout.

On every later start the launcher takes the first that applies:

1. Command-line argument: a config directory or `default`. This is how the core restarts
   itself when you switch profiles from the menu or press `Reload`.
2. The `last` key: the profile used last time. Written automatically.
3. `default`.

## How it works

1. `dictate-core.ahk` runs `claude --settings dictate-settings.json` in a classic console
   and writes Space, Enter and Escape straight into its input buffer (`WriteConsoleInput`), without
   taking the focus. Not with `ControlSend`: it lets go of the Ctrl you are holding and presses it
   again, a double Ctrl for a translator.
2. `dictate-settings.json` enables tap-mode dictation and installs a `UserPromptSubmit` hook.
   The file is passed only to this instance; global Claude Code settings are untouched.
   If the hook fails to run, the prompt is blocked anyway (`"onFailure": "block"`), and
   `"disableAllHooks": false` keeps a profile from switching the hook off. `UserPromptSubmit` hooks of the
   profile itself get the dictated text, too. Where an administrator allows only managed hooks, do not
   dictate: the text would go to the model.
3. `hook-grab.ps1` receives the submitted prompt, writes it to `dictate-out.txt` and answers
   `{"continue": false}`: Claude Code stops right there, the model never sees the prompt.
   Not exit code 2 (a blocked prompt): Claude Code puts a blocked prompt back into its input,
   where it would turn the next Space into a typed space. The prompt stays in that
   instance's conversation instead, and after the first one Claude Code asks the model
   (Haiku, see point 8) for a session title once per start.
   Slash commands are captured too, so a skill typed into that console does not run.
   `/login` is not captured by the hook, you can log in right there.
4. The script waits for the file and puts the final text into the field; in a program without a readable
   field the letters go to the window with the cursor.
   A Space on a non-empty input types a space instead of starting a recording, so before
   every start the script reads Claude Code's input box from the console screen
   (`ReadConsoleOutputCharacter`). Normally it is empty. Text is left there only when the
   hook failed (the prompt is then blocked and put back) or keys were typed into the visible
   console; then the script erases it with Ctrl+U, one per screen line, logs it, and waits until
   the screen shows the input empty.
5. The real microphone state is asked from the Windows audio system (Core Audio): while
   Claude Code records, its process has an active audio session on the microphone.
   Otherwise an empty recording cannot be told apart from a running one.
6. Claude Code's auto-update renames the running binary to `claude.exe.old.<n>` without
   a word. The script asks the running process for its path once a minute
   (`QueryFullProcessImageName`); when it stops matching the one seen at start, the
   indicator turns yellow.
7. `dictate-settings.json` pins the display mode (`"tui": "default"`), so the dictation
   instance looks the same in every profile and no startup offer to switch modes catches
   the keys.
8. It also sets the model to Haiku (`"model": "haiku"`): the dictation instance sends
   nothing to the model except the request for a session title, so the cheapest model
   is enough. Your other Claude Code windows keep their own model.
9. Windows slows down background processes to save power, and the dictation console is
   always in the background. The script turns this throttling off for Claude Code and its
   console (`SetProcessInformation`, `ProcessPowerThrottling`), so that a long pause does
   not slow down the start of a recording.
10. Windows sometimes drops the indicator below other windows (a window going full screen,
    Explorer restarting, a monitor going away) while its "always on top" flag stays set.
    So every time any window comes to the foreground, the script puts the indicator back
    on top (`SetWinEventHook`, `EVENT_SYSTEM_FOREGROUND`); the focus is not touched.
11. Escape is caught by a keyboard hook, above the chat, and swallowed: otherwise it would stop
    the model. The hook comes on with every recording and goes as soon as the text is in; while it
    is there, every Escape without modifiers cancels the dictation. Each one caught is logged:
    `Escape caught`. Not `RegisterHotKey`: only one program can have a key that way.
    Ctrl+Shift+Escape goes through as usual.
    It does not matter which window is active. The same hook tells whether the user is typing
    (`A_TimeIdleKeyboard`). Not raw input: with that Windows does not call the hook while a window
    of the script itself is active, and after a click on the indicator no Escape was caught.
12. Claude Code has no choice of a microphone, it takes the default one of Windows. `Mic:` in the
    menu gives one program its own, like Settings > System > Sound > Volume mixer (`AssignMicrophone`).
    Windows remembers it for `claude.exe`, also after a restart, and gives the default by itself
    while the chosen one is not connected. `dictate.ini` holds the name, not the id: the id can change
    after a driver update or in another USB port. So it is checked at the first recording after a
    start of Claude Code and when devices are connected. Not before the first recording: Windows
    refuses (`E_INVALIDARG`) for a program that has not used any sound yet; an earlier choice works
    all the same. If the microphone is chosen in the menu before the first recording, the script
    starts and cancels an empty one, half a second (`OpenMicrophoneOnce`). Microsoft does not describe the interface behind it
    (`IAudioPolicyConfigFactory`); the numbers of its functions were compared with EarTrumpet.
