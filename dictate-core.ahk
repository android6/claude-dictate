#Requires AutoHotkey v2.0 64-bit
#SingleInstance Force
DetectHiddenWindows true

; ------------------------------------------------------------------
; claude-dictate: global voice dictation via Claude Code's /voice.
;
; It opens Claude Code (settings from dictate-settings.json next to this script)
; in a classic console window and waits for the hotkey. Keys are written straight
; into that console, so the focus never leaves the window you are dictating into.
;
; Not meant to be run by hand: dictate-start.ahk starts it with one argument,
;   dictate-core.ahk default        Claude Code with its default config (~/.claude)
;   dictate-core.ahk <configDir>    Claude Code with CLAUDE_CONFIG_DIR=<configDir>
;
;   Ctrl+Space   1st press: start recording
;                (the words go into the field while you speak)
;                2nd press: stop, the final text stays in the field
;   Escape       only until the text is in: abort, take the words out again
;
; Exiting the script (tray icon -> Exit) closes the Claude Code window.
; ------------------------------------------------------------------

; All settings live in dictate.ini next to this script (see the comments there).
; The values below are only the defaults used when a key is missing.
global StateIni    := A_ScriptDir "\dictate.ini"
OnError ShowErrorOnce
global ClaudeExe         := Cfg("claudeExe", "")            ; "" = look up claude.exe in PATH
global HotkeyToggle      := Cfg("hotkey", "^Space")         ; start / stop and paste
global HotkeyCancel      := Cfg("cancelKey", "Escape")      ; abort, only until the text is in
global WindowMode        := Cfg("windowMode", "minimized")   ; hidden | minimized | visible
global Microphone        := Cfg("microphone", "")           ; its name in the Windows sound settings; "" = the Windows default
global ClaudeDebugFile   := Cfg("claudeDebugFile", "")      ; "" = Claude Code writes no debug log
global IndicatorXPercent := Cfg("indicatorXPercent", 90)
global IndicatorYPercent := Cfg("indicatorYPercent", 90)
global IndicatorOpacity  := Cfg("indicatorOpacity", 170)
global IndicatorBorder   := Cfg("indicatorBorder", 0x909090)
global RecLimitSec       := Cfg("recLimitSec", 600)
global RecWarnSec        := Cfg("recWarnSec", 10)
global RecForceStopAt    := Cfg("recForceStopAt", -15)
global NoWordsErrorSec   := Cfg("noWordsErrorSec", 7)
global NoSoundErrorSec   := Cfg("noSoundErrorSec", 3)
global DeadLevel         := Cfg("deadLevel", 0.0005)
global LiveTyping        := Cfg("liveTyping", 1)            ; 1 = type the words into the field while recording
global Corrections       := Cfg("corrections", "whole")     ; whole = all at once | words = word by word
global InputConsole      := Cfg("inputConsole", 0)          ; 1 = always show the live text window while recording

Cfg(key, default) {
    return IniRead(StateIni, "settings", key, default)
}

if (A_Args.Length < 1) {
    MsgBox "This is the core. Run dictate-start.ahk instead.", "claude-dictate", "Iconi"
    ExitApp
}
global ConfigDir   := (A_Args[1] = "default") ? "" : A_Args[1]
global Settings    := A_ScriptDir "\dictate-settings.json"
global OutFile     := A_ScriptDir "\dictate-out.txt"
global LogFile     := A_ScriptDir "\dictate.log"      ; shared with the hook
global DictHwnd    := 0        ; window handle of the Claude Code console
global Recording   := false
global Busy        := false    ; a stopped recording is being collected and pasted
global Cancelled   := false    ; Escape was pressed: a text that still comes is thrown away
global RecStartTick := 0       ; A_TickCount when the current recording started
global MicSeen     := false    ; the microphone was observed in use during this recording
global LiveText    := ""       ; the words Claude Code last showed in its input during this recording
global SoundLevels := ""       ; the microphone levels read until the first words, for the log
global AudioAlive  := false    ; the microphone gave any signal (above DeadLevel) since it came on
global SpaceRepeated := false  ; the Space that starts the recording was sent a second time
global MicOnTick   := 0        ; A_TickCount when the microphone was first seen in use
global ClaudePid   := 0        ; process id of claude.exe inside that console
global ClaudeStartPath := ""   ; path of that binary when the window was started
global ClaudeUpdated := false  ; Claude Code replaced its binary while running; Reload pending
global TargetHwnd  := 0
global LiveTyped   := ""       ; what live typing has put into the field during this recording
global OurField       := 0        ; the field of this recording: its text before, in and after our part (see PutWords)
global CorrectionWay := ""     ; how the words of this recording go in, for the log
global PendingText := ""       ; the final text of a recording that ended in another window
global LiveObstacle := ""      ; why the words cannot go into the field, for the log
global LiveInField := false    ; the words can go into the field right now (see TypeLive)
global Indicator   := 0        ; Gui of the status indicator
global IndText     := 0        ; its text control
global IndState    := {text: "○ ready", color: "A0A0A0"}   ; current state, survives rebuilds
global FailureBanner := 0      ; Gui of the banner in the middle (NOT RECORDED, NO LOGIN), 0 = not shown
global BannerTitle   := 0      ; its red title, the part that blinks
global BannerBlinks  := 0      ; colour changes left until it stops blinking
global LiveCaption   := 0      ; Gui of the live text window next to the indicator, 0 = not recording
global LiveCaptionText := 0    ; its text control
global MicrophonePending := false      ; the choice of the microphone has to be told to Windows yet

if (ClaudeExe = "")
    ClaudeExe := FindClaudeExe()
if !FileExist(ClaudeExe) {
    MsgBox "claude.exe not found" (ClaudeExe != "" ? ": " ClaudeExe : " in PATH") ".`nSet claudeExe in dictate.ini.", "claude-dictate", "Iconx"
    ExitApp
}

; claude.exe from PATH, then the usual native-installer location.
FindClaudeExe() {
    Loop Parse EnvGet("PATH"), ";" {
        dir := Trim(A_LoopField, ' "')
        if (dir != "" && FileExist(dir "\claude.exe"))
            return dir "\claude.exe"
    }
    path := EnvGet("USERPROFILE") "\.local\bin\claude.exe"
    if FileExist(path)
        return path
    return ""
}
if (ConfigDir != "" && !DirExist(ConfigDir)) {
    MsgBox "Config directory not found: " ConfigDir, "claude-dictate", "Iconx"
    ExitApp
}
if (Corrections != "whole" && Corrections != "words") {
    MsgBox 'corrections must be "whole" or "words", got: ' Corrections, "claude-dictate", "Iconx"
    ExitApp
}
if (WindowMode != "hidden" && WindowMode != "minimized" && WindowMode != "visible") {
    MsgBox 'WindowMode must be "hidden", "minimized" or "visible", got: ' WindowMode, "claude-dictate", "Iconx"
    ExitApp
}

TrimLog()
A_IconTip := "claude-dictate (" (ConfigDir != "" ? ConfigDir : "default config") ")"
CreateTrayMenu()      ; before StartClaudeWindow, so the menu is there while Claude Code starts
OnExit CloseClaudeWindow   ; registered first, so any later failure still closes Claude Code

; The indicator shows "starting" during the slow part (starting Claude Code);
; the hotkeys are registered only after it.
IndState.text := "… starting"
IndState.color := "E0B050"
CreateIndicator()
WatchDisplayChanges()
WatchMicrophones()
KeepIndicatorOnTop()

if !StartClaudeWindow() {
    MsgBox "Could not start the Claude Code window.", "claude-dictate", "Iconx"
    ExitApp
}

IndicatorIdle()

; Hotkeys come from dictate.ini (AutoHotkey notation: ^ Ctrl, + Shift, ! Alt, # Win).
; The cancel key is switched on only for a dictation, see CatchCancelKey.
try {
    ; Not a hook hotkey ("$"): the hook hides the Space from other programs, they
    ; see bare Ctrl presses, and a translator that opens on a double Ctrl does so.
    Hotkey HotkeyToggle, (*) => ToggleDictation()
    Hotkey "$" HotkeyCancel, (*) => OnCancelKey(), "Off"
} catch as e {
    MsgBox "Bad hotkey in dictate.ini: " e.Message, "claude-dictate", "Iconx"
    ExitApp
}

if (missing := WhatIsMissing())
    ShowMissing(missing)

; ---- tray menu ----------------------------------------------------

; Right-click the tray icon or the indicator: profiles, window mode, autostart.
; Profiles come from [profiles] dir in dictate.ini (subfolders that have a
; .credentials.json); picking one restarts the core through the launcher.
; Made anew whenever it is opened: microphones come and go, and the Windows default changes.
CreateTrayMenu() {
    A_TrayMenu.Delete()
    ; What is seldom changed opens to the side; its line tells what is chosen now.
    profiles := Menu()
    for name, dir in ProfileList()
        AddChoice(profiles, name, name = ProfileName(), ((d, *) => SwitchProfile(d)).Bind(dir))
    A_TrayMenu.Add(FitMenu("Profile: " ProfileName()), profiles)
    windows := Menu()
    for mode in ["visible", "minimized", "hidden"]
        AddChoice(windows, mode, mode = WindowMode, ((m, *) => ChooseWindowMode(m)).Bind(mode))
    A_TrayMenu.Add("Claude window: " WindowMode, windows)
    A_TrayMenu.Add(FitMenu("Mic: " (WorkingMicrophone() || "default → " DefaultMicrophone())), MicrophoneMenu())
    A_TrayMenu.Add()
    A_TrayMenu.Add("Live typing", (*) => ToggleLiveTyping())   ; words go into the field while you speak
    A_TrayMenu.Add("Corrections: all at once", (*) => ChooseCorrections("whole"))
    A_TrayMenu.Add("Corrections: word by word", (*) => ChooseCorrections("words"))
    A_TrayMenu.Add("Input console", (*) => ToggleInputConsole())   ; the live text window, for debugging
    A_TrayMenu.Add()
    A_TrayMenu.Add("Autostart", (*) => ToggleAutostart())   ; shortcut in the Startup folder
    A_TrayMenu.Add("Reload", (*) => Restart())   ; re-read this file, restart Claude Code
    A_TrayMenu.Add("Exit", (*) => ExitApp())
    MarkAutostart()
    MarkLiveTyping()
    MarkCorrections()
    MarkInputConsole()
}

AddChoice(toMenu, text, isChosen, onClick) {
    text := StrReplace(text, "&", "&&")
    toMenu.Add(text, onClick)
    if isChosen
        toMenu.Check(text)
}

; Last folder name of the config dir, or "default".
ProfileName() {
    if (ConfigDir = "")
        return "default"
    SplitPath ConfigDir, &name
    return name
}

; name -> config dir: "default" plus every subfolder of [profiles] dir (the
; user's home folder unless set) that holds a .credentials.json, e.g. .claude-work.
; Always includes the running one, so the menu can show it.
ProfileList() {
    list := Map()
    list["default"] := ""
    dir := IniRead(StateIni, "profiles", "dir", "")
    if (dir = "")
        dir := EnvGet("USERPROFILE")
    if DirExist(dir) {
        Loop Files dir "\*", "D"
            if (FileExist(A_LoopFileFullPath "\.credentials.json") && A_LoopFileFullPath != EnvGet("USERPROFILE") "\.claude")
                list[A_LoopFileName] := A_LoopFileFullPath
    }
    list[ProfileName()] := ConfigDir
    return list
}

; The launcher starts a new core with that config dir; #SingleInstance Force
; makes it replace this one (and OnExit closes this one's Claude Code).
SwitchProfile(dir) {
    if (dir = ConfigDir)
        return
    Run '"' A_AhkPath '" "' A_ScriptDir '\dictate-start.ahk" "' (dir != "" ? dir : "default") '"'
}

; Same as SwitchProfile with the current profile. AutoHotkey's own Reload
; would drop the command-line argument, and the core refuses to run without it.
Restart() {
    Run '"' A_AhkPath '" "' A_ScriptDir '\dictate-start.ahk" "' (ConfigDir != "" ? ConfigDir : "default") '"'
}

; Autostart = a shortcut to dictate-start.ahk in the user's Startup folder.
AutostartLnk() {
    return A_Startup "\dictate-start.ahk.lnk"
}

MarkAutostart() {
    if FileExist(AutostartLnk())
        A_TrayMenu.Check("Autostart")
    else
        A_TrayMenu.Uncheck("Autostart")
}

ToggleAutostart() {
    lnk := AutostartLnk()
    if FileExist(lnk) {
        FileDelete lnk
        LogEvent("autostart removed: " lnk)
    } else {
        ; Shortcut to the .ahk file itself (runs via the .ahk file association),
        ; same as a shortcut made by hand with "Send to > Desktop".
        FileCreateShortcut A_ScriptDir "\dictate-start.ahk", lnk, A_ScriptDir, , "claude-dictate: voice dictation via Claude Code"
        LogEvent("autostart installed: " lnk)
    }
    MarkAutostart()
}

MarkLiveTyping() {
    if LiveTyping
        A_TrayMenu.Check("Live typing")
    else
        A_TrayMenu.Uncheck("Live typing")
}

; Applies at once: switched off while recording, the words wait for the final text.
ToggleLiveTyping() {
    global LiveTyping := LiveTyping ? 0 : 1
    IniWrite LiveTyping, StateIni, "settings", "liveTyping"
    LogEvent("live typing " (LiveTyping ? "on" : "off"))
    MarkLiveTyping()
}

MarkCorrections() {
    for way, item in Map("whole", "Corrections: all at once", "words", "Corrections: word by word") {
        if (way = Corrections)
            A_TrayMenu.Check(item)
        else
            A_TrayMenu.Uncheck(item)
    }
}

; Applies from the next recording on: a recording keeps its way from its first word.
ChooseCorrections(way) {
    global Corrections := way
    IniWrite way, StateIni, "settings", "corrections"
    LogEvent("corrections set to " way)
    MarkCorrections()
}

MarkInputConsole() {
    if InputConsole
        A_TrayMenu.Check("Input console")
    else
        A_TrayMenu.Uncheck("Input console")
}

ToggleInputConsole() {
    global InputConsole := InputConsole ? 0 : 1
    IniWrite InputConsole, StateIni, "settings", "inputConsole"
    MarkInputConsole()
}

; Menu choice: apply and remember in dictate.ini for the next starts.
ChooseWindowMode(mode) {
    ApplyWindowMode(mode)
    IniWrite mode, StateIni, "settings", "windowMode"
    LogEvent("window mode set to " mode)
}

; Puts the Claude Code console into the given state and remembers it.
ApplyWindowMode(mode) {
    global WindowMode
    WindowMode := mode
    if ClaudeWindowAlive() {
        switch mode {
            case "visible":
                WinShow "ahk_id " DictHwnd
                WinRestore "ahk_id " DictHwnd
            case "minimized":
                WinShow "ahk_id " DictHwnd
                WinMinimize "ahk_id " DictHwnd
            case "hidden":
                WinHide "ahk_id " DictHwnd
        }
    }
}

; ---- status indicator ---------------------------------------------

CreateIndicator() {
    global Indicator, IndText
    ; -Caption: no frame; +ToolWindow: no taskbar button; WS_EX_NOACTIVATE (0x08000000): a click
    ; leaves the cursor in your field, as in gisper's overlay, and the words go on there.
    Indicator := Gui("+AlwaysOnTop -Caption +ToolWindow +Owner +E0x08000000", "claude-dictate indicator")
    Indicator.BackColor := "1E1E1E"
    Indicator.MarginX := 10
    Indicator.MarginY := 5
    Indicator.SetFont("s10 bold", "Segoe UI")
    IndText := Indicator.AddText("w88 Center c" IndState.color, IndState.text)
    ; Lay it out hidden first to learn its real (DPI-scaled) size, then place it.
    Indicator.Show("Hide")
    WinGetPos , , &w, &h, Indicator
    ; The place it was dragged to, in pixels of the whole desktop, while it is
    ; on one of the connected screens. Otherwise (never dragged, or that screen
    ; is disconnected) the default from the settings: percent of the primary
    ; work area. As in gisper's overlay, a saved place that is off every screen
    ; is replaced by that default one in dictate.ini.
    x := IniRead(StateIni, "indicator", "x", "")
    y := IniRead(StateIni, "indicator", "y", "")
    saved := (x != "" && y != "")
    if (!saved || !IndicatorVisibleAt(x, y, w, h)) {
        MonitorGetWorkArea(MonitorGetPrimary(), &left, &top, &right, &bottom)
        x := Round(Max(left, Min(left + (right - left) * IndicatorXPercent / 100, right - w)))
        y := Round(Max(top,  Min(top + (bottom - top) * IndicatorYPercent / 100, bottom - h)))
        if saved {
            IniWrite x, StateIni, "indicator", "x"
            IniWrite y, StateIni, "indicator", "y"
        }
    }
    Indicator.Show("NoActivate x" Round(x) " y" Round(y))
    StyleWindow(Indicator)
    OnMessage 0x0201, OnIndicatorMouseDown   ; WM_LBUTTONDOWN: dragging
    Indicator.OnEvent("ContextMenu", (*) => (CreateTrayMenu(), A_TrayMenu.Show()))   ; right-click: same menu as the tray icon
}

; The common look of the indicator, the live text and the failure banner:
; see-through, rounded corners, thin border.
StyleWindow(window, opacity := IndicatorOpacity) {
    WinSetTransparent opacity, window
    ; Rounded corners: DWMWA_WINDOW_CORNER_PREFERENCE (33) = DWMWCP_ROUND (2).
    ; Windows 11 only; on older systems the call fails silently and corners stay square.
    try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", window.Hwnd, "uint", 33, "uint*", 2, "uint", 4)
    ; Thin border along that contour: DWMWA_BORDER_COLOR (34), COLORREF 0x00BBGGRR.
    try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", window.Hwnd, "uint", 34, "uint*", IndicatorBorder, "uint", 4)
}

; Left button on the indicator: it follows the mouse until the button is let go of. Not
; dragged by Windows as if by a title bar: that makes the window active.
; Then the place is remembered, in pixels of the whole desktop.
; Not relative to the primary screen: a screen left of it has negative
; coordinates, and clamping those to the primary screen stuck the indicator
; to its left edge.
OnIndicatorMouseDown(wParam, lParam, msg, hwnd) {
    if (hwnd != Indicator.Hwnd)
        return
    CoordMode "Mouse", "Screen"
    MouseGetPos &startX, &startY
    WinGetPos &x, &y, , , Indicator
    dx := 0, dy := 0
    while GetKeyState("LButton", "P") {
        MouseGetPos &mouseX, &mouseY
        if (mouseX - startX != dx || mouseY - startY != dy) {
            dx := mouseX - startX, dy := mouseY - startY
            ; SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE (0x15)
            DllCall("SetWindowPos", "ptr", hwnd, "ptr", 0, "int", x + dx, "int", y + dy, "int", 0, "int", 0, "uint", 0x15)
        }
        Sleep 10
    }
    if (dx || dy) {
        IniWrite x + dx, StateIni, "indicator", "x"
        IniWrite y + dy, StateIni, "indicator", "y"
    }
}
; Whether the indicator at x, y shows at least 20 px of itself both ways on
; one of the connected screens: enough to see it and grab it. The check is the
; one in gisper's overlay, made per screen rather than on the box around all
; screens: that box also covers corners with no screen in them (the laptop is
; lower than the Dell).
IndicatorVisibleAt(x, y, w, h) {
    Loop MonitorGetCount() {
        MonitorGet(A_Index, &left, &top, &right, &bottom)
        seenWidth := Min(x + w, right) - Max(x, left)
        seenHeight := Min(y + h, bottom) - Max(y, top)
        if (seenWidth >= Min(20, w) && seenHeight >= Min(20, h))
            return true
    }
    return false
}

; Monitors, resolution, DPI or work area changed (laptop <-> external screen,
; taskbar moved): rebuild the indicator in the right place and size.
; These messages arrive in bursts, so the rebuild is debounced.
WatchDisplayChanges() {
    OnMessage 0x007E, OnDisplayChange   ; WM_DISPLAYCHANGE
    OnMessage 0x001A, OnDisplayChange   ; WM_SETTINGCHANGE
    OnMessage 0x02E0, OnDisplayChange   ; WM_DPICHANGED
}

OnDisplayChange(*) {
    SetTimer RebuildIndicator, -500
}

; +AlwaysOnTop is set once, and Windows sometimes drops the indicator below
; other windows (a window going full screen, Explorer restarting, a monitor
; going away), even leaving its topmost flag set, so the indicator is not told.
; So every time any window comes to the foreground, the indicator is put back
; on top: an event, not a timer. The idea is from gisper's overlay.
KeepIndicatorOnTop() {
    static callback := CallbackCreate(OnForegroundChange, "F", 7)
    ; EVENT_SYSTEM_FOREGROUND (3); WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS (0 | 2)
    static hook := DllCall("SetWinEventHook", "uint", 3, "uint", 3, "ptr", 0, "ptr", callback, "uint", 0, "uint", 0, "uint", 2, "ptr")
    ; On exit AutoHotkey frees the global variables while events still arrive,
    ; and the callback would fail on a missing Indicator. A function with a
    ; body, not "=>": that would return the 1 of UnhookWinEvent, and a non-zero
    ; result of an OnExit callback cancels the exit.
    OnExit StopWatching
    StopWatching(*) {
        DllCall("UnhookWinEvent", "ptr", hook)
    }
}

OnForegroundChange(hook, event, hwnd, idObject, idChild, thread, time) {
    ; HWND_TOPMOST (-1); SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE (0x13): only the z-order, the focus stays.
    ; try: during a rebuild the indicator window is briefly gone.
    for window in [Indicator, LiveCaption, FailureBanner]
        if window
            try DllCall("SetWindowPos", "ptr", window.Hwnd, "ptr", -1, "int", 0, "int", 0, "int", 0, "int", 0, "uint", 0x13)
}

RebuildIndicator() {
    global Indicator
    try Indicator.Destroy()
    CreateIndicator()
}

; Shows a state; with resetMs > 0 it falls back to idle after that delay.
SetIndicator(text, color, resetMs := 0) {
    IndState.text := text
    IndState.color := color
    IndText.Opt("c" color)
    IndText.Text := text
    if (resetMs > 0)
        SetTimer IndicatorIdle, -resetMs
    else
        SetTimer IndicatorIdle, 0
}

; Idle. Yellow "↻ updated" after Claude Code updated itself: purely a hint,
; dictation keeps working, but the old version runs until a Reload (tray / indicator menu).
; Without a login or trust in the folder Claude Code cannot record: then it is never "ready".
; Yellow "○ default mic" while the chosen microphone is not connected: it records from the
; Windows default then, which may be far from you.
IndicatorIdle() {
    if (missing := WhatIsMissing())
        SetIndicator(missing, "E05050")
    else if (Microphone != "" && WorkingMicrophone() = "")
        SetIndicator("○ default mic", "E0B050")
    else if ClaudeUpdated
        SetIndicator("↻ updated", "E0B050")
    else
        SetIndicator("○ ready", "A0A0A0")
}

; A dictation failed: nobody is listening, or the text is lost. The small
; indicator in the corner is easy to miss while looking at the text, so a
; banner comes up in the middle of the screen with the active window, in the
; look of the live text window. Its red title blinks for 3 seconds, then the
; banner stays, and the indicator stays red with it, until the next Ctrl+Space
; or a click on the banner.
ShowFailure(label) {
    SetIndicator(label, "E05050")
    ShowBanner("NOT RECORDED", label, "Dictate again, or click to close.")
}

; Claude Code cannot record yet: shown at the start and at every Ctrl+Space until it can.
; The login and the trust themselves are left to you and Claude Code.
ShowMissing(missing) {
    static whatToDo := Map(
        "No login", "Type /login in the Claude Code window.",
        "No trust", 'Choose "Yes" in the Claude Code window.')
    IndicatorIdle()
    ShowBanner(StrUpper(missing), whatToDo[missing], "Then press Ctrl+Space in any text field to dictate.")
}

; The banner itself: a red title, a text and a line in small letters: what to do next.
; It never takes the focus (WS_EX_NOACTIVATE), not even when clicked.
ShowBanner(title, text, next) {
    global FailureBanner, BannerTitle, BannerBlinks
    HideFailure()
    banner := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x08000000", "claude-dictate failure")
    banner.BackColor := "1E1E1E"
    banner.MarginX := 20
    banner.MarginY := 12
    banner.SetFont("s20 bold", "Segoe UI")
    BannerTitle := banner.AddText("w300 Center cFF4040", title)
    banner.SetFont("s12 norm")
    banner.AddText("w300 y+2 Center cE0E0E0", text)
    banner.SetFont("s9")
    banner.AddText("w300 y+8 Center cA0A0A0", next)
    banner.Show("Hide")
    ; Denser than the indicator: the banner lies over the text you work with, and
    ; on a white page the usual opacity turns black into grey and red into pink.
    StyleWindow(banner, Max(IndicatorOpacity, 225))
    WinGetPos , , &w, &h, banner
    WorkAreaAround(WinExist("A"), &left, &top, &right, &bottom)
    banner.Show("NoActivate x" (left + right - w) // 2 " y" (top + bottom - h) // 2)
    OnMessage 0x0201, OnBannerMouseDown   ; WM_LBUTTONDOWN
    FailureBanner := banner
    BannerBlinks := 10
    SetTimer BlinkBanner, 300
}

; Bright and dim red in turn; the even number of changes ends on the bright one.
BlinkBanner() {
    global BannerBlinks
    if !FailureBanner || BannerBlinks <= 0 {
        SetTimer BlinkBanner, 0
        return
    }
    BannerBlinks--
    BannerTitle.Opt("c" (Mod(BannerBlinks, 2) ? "602020" : "FF4040"))
    BannerTitle.Redraw()
}

HideFailure() {
    global FailureBanner
    if !FailureBanner
        return
    SetTimer BlinkBanner, 0
    banner := FailureBanner
    FailureBanner := 0
    banner.Destroy()
}

OnBannerMouseDown(wParam, lParam, msg, hwnd) {
    if !FailureBanner || hwnd != FailureBanner.Hwnd
        return
    HideFailure()
    IndicatorIdle()
}

; Work area of the screen a window is on; of the primary screen if hwnd is 0.
WorkAreaAround(hwnd, &left, &top, &right, &bottom) {
    monitor := DllCall("MonitorFromWindow", "ptr", hwnd, "uint", 1, "ptr")   ; MONITOR_DEFAULTTOPRIMARY
    info := Buffer(40, 0)                                                    ; MONITORINFO, rcWork at 20
    NumPut("uint", 40, info)
    DllCall("GetMonitorInfoW", "ptr", monitor, "ptr", info)
    left := NumGet(info, 20, "int"), top := NumGet(info, 24, "int")
    right := NumGet(info, 28, "int"), bottom := NumGet(info, 32, "int")
}

; The live text: what Claude Code shows in its input right now, in a window next
; to the indicator while recording, so you see with your own eyes that the words
; are coming. It behaves like a small console of three lines: the text starts on
; the top one, is always written on the last one, and moves up by a whole line
; when all three are full, so the words already written stay in place.
; It is there only while the words do not go into the field itself (you are in
; another window, or the field cannot be typed into), or always with "Input
; console" in the menu. Until the first ones Claude Code draws only the sound level
; there (▁ to █), and it jumps when the microphone hears you.
; A window of its own, so the indicator keeps its size and its saved place.
; Clicks go through it (WS_EX_TRANSPARENT).
ShowLiveText(text) {
    global LiveCaption, LiveCaptionText
    ; A hotkey in the middle would end the recording, and the window created or
    ; shown after that would stay on screen.
    wasCritical := A_IsCritical
    Critical
    if Recording {
        if !LiveCaption {
            LiveCaption := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x08000020", "claude-dictate live text")
            LiveCaption.BackColor := "1E1E1E"
            LiveCaption.SetFont("s10", "Segoe UI")
            LiveCaption.MarginX := 10
            LiveCaption.MarginY := 6
            ; SS_LEFTNOWORDWRAP (0xC): the lines are made by WrapText;
            ; SS_NOPREFIX (0x80): "&" is shown as it is.
            LiveCaptionText := LiveCaption.AddText("w320 r3 0x8C cE0E0E0")
            LiveCaption.Show("Hide")
            StyleWindow(LiveCaption)
        }
        lines := WrapText(text, LiveCaptionText)
        text := ""
        Loop Min(3, lines.Length)
            text := lines[lines.Length - A_Index + 1] (A_Index > 1 ? "`n" : "") text
        if (LiveCaptionText.Text != text)
            LiveCaptionText.Text := text
        PlaceLiveCaption()
    }
    Critical wasCritical
}

; Splits the text into lines as wide as the control, at spaces, always from the
; beginning: new words at the end do not move the earlier line breaks.
WrapText(text, control) {
    lines := []
    WinGetPos , , &width, , control
    hdc := DllCall("GetDC", "ptr", control.Hwnd, "ptr")
    oldFont := DllCall("SelectObject", "ptr", hdc, "ptr", SendMessage(0x31, 0, 0, control), "ptr")   ; WM_GETFONT
    size := Buffer(8)
    pos := 1
    while (pos <= StrLen(text)) {
        rest := Min(StrLen(text) - pos + 1, 200)   ; more than any line holds
        DllCall("gdi32\GetTextExtentExPointW", "ptr", hdc, "ptr", StrPtr(text) + (pos - 1) * 2, "int", rest, "int", width, "int*", &fits := 0, "ptr", 0, "ptr", size)
        if (fits < rest) {
            ; Break after the last space; a word longer than a line is cut.
            space := InStr(SubStr(text, pos, fits + 1), " ", , -1)
            fits := space ? space : Max(fits, 1)
        }
        lines.Push(RTrim(SubStr(text, pos, fits)))
        pos += fits
    }
    DllCall("SelectObject", "ptr", hdc, "ptr", oldFont)
    DllCall("ReleaseDC", "ptr", control.Hwnd, "ptr", hdc)
    return lines
}

; Under the indicator, or above it when there is no room below; on the right
; half of the screen it grows to the left. Checked at every reading, so the
; live text follows the indicator when it is dragged.
PlaceLiveCaption() {
    try {   ; during a rebuild the indicator window is briefly gone
        WinGetPos &x, &y, &w, &h, Indicator
        WinGetPos , , &captionW, &captionH, LiveCaption
        WorkAreaAround(Indicator.Hwnd, &left, &top, &right, &bottom)
        captionX := (x + w / 2 > (left + right) / 2) ? x + w - captionW : x
        captionY := (y + h + 4 + captionH <= bottom) ? y + h + 4 : y - 4 - captionH
        LiveCaption.Show("NoActivate x" captionX " y" captionY)
    }
}

HideLiveText() {
    global LiveCaption
    if !LiveCaption
        return
    caption := LiveCaption
    LiveCaption := 0
    caption.Destroy()
}

; Recording countdown: "● REC 09:53" from RecLimitSec down to zero, updated every
; second; the last RecWarnSec seconds are shown in the warning colour. Minutes
; have two digits, so the centred text does not shift when 10:00 turns into 09:59.
; At RecForceStopAt the recording is finished exactly as if Ctrl+Space had been
; pressed again.
StartRecClock() {
    global RecStartTick, MicSeen, LiveText, SoundLevels, AudioAlive, SpaceRepeated
    RecStartTick := A_TickCount
    SpaceRepeated := false
    MicSeen := false
    LiveText := ""
    SoundLevels := ""
    AudioAlive := false
    RecTick()
    SetTimer RecTick, 1000
    SetTimer WatchMicStart, 100
    SetTimer WatchSpeech, 200
}

StopRecClock() {
    SetTimer RecTick, 0
    SetTimer WatchMicStart, 0
    SetTimer WatchSpeech, 0
    HideLiveText()
}

; Reads five times a second what Claude Code shows in its input and puts it on
; the live text window, during the whole recording.
; Until the first words show up, two failures cancel the recording:
;   no signal at all from the microphone NoSoundErrorSec after it came on:
;     the audio reaching Claude Code is dead (a live microphone in a quiet room
;     still shows a little noise, above DeadLevel);
;   not one letter on screen NoWordsErrorSec after the start, whether you were
;     talking or silent.
; With the first letter on screen both checks are over for this recording.
; The levels read until then go to the log.
; Each check judges only what was actually read: a level that could not be
; measured (-1) or an input box that could not be read decides nothing.
WatchSpeech() {
    global SoundLevels, AudioAlive
    if !Recording {
        SetTimer WatchSpeech, 0
        return
    }
    if (LiveText != "") {
        WatchLiveWords()
        return
    }
    peak := ClaudeMicPeak()
    now := A_TickCount
    SoundLevels .= " " Round(peak, 3)
    if (MicSeen && peak >= DeadLevel)
        AudioAlive := true
    ; The words are read after the level, right before the decision; a hotkey
    ; can end the recording meanwhile.
    inputRead := WatchLiveWords()
    if (LiveText != "" || !Recording || !inputRead)
        return
    if (MicSeen && peak >= 0 && !AudioAlive && now - MicOnTick >= NoSoundErrorSec * 1000)
        CancelFailedRecording("No sound", "no signal from the mic " NoSoundErrorSec " s after it came on, levels" SoundLevels)
    else if (now - RecStartTick >= NoWordsErrorSec * 1000)
        CancelFailedRecording("No words", "no words on screen " NoWordsErrorSec " s after the start, levels" SoundLevels)
}

; The recording is lost anyway: it is cancelled at once (Escape in Claude Code
; submits nothing) and the banner comes up, so you stop speaking into it.
CancelFailedRecording(label, reason) {
    global Recording
    Recording := false
    StopRecClock()
    CatchCancelKey(false)
    SendToClaude("{Escape}")
    ShowFailure(label)
    LogEvent(reason ", recording cancelled")
    LogMicDiagnostics()
}

; Until the microphone comes on, it is checked every 100 ms rather than only
; by the once-a-second countdown, so the log shows how long the start took.
WatchMicStart() {
    if !Recording || MicSeen {
        SetTimer WatchMicStart, 0
        return
    }
    if MicInUse() {
        if Recording
            MarkMicOn()
    } else if (!SpaceRepeated && A_TickCount - RecStartTick >= 2000 && ClaudeMissedSpace())
        RepeatSpace()
}

; Now and then the Space that starts a recording gets lost: Claude Code sits
; there with an empty input and has nothing about it in its debug log. Of 1281
; starts the slowest took 1.4 s, so after 2 s without the microphone the Space is
; sent once more. A Space during a recording would stop it, so not if Claude Code
; shows REC, and not while it has keys it has not read yet: then the first
; Space is not lost, only waiting. False also if its window cannot be read.
ClaudeMissedSpace() {
    if (ClaudeUnreadKeys() != 0)
        return false
    lines := ReadClaudeConsole(10)
    Loop lines.Length {     ; the status lines under the input box
        line := lines[lines.Length - A_Index + 1]
        if InStr(line, "● REC")
            return false
        if (SubStr(line, 1, 1) = "─")
            return true
    }
    return false
}

; The recording starts over with the second Space, and so does its clock: the
; countdown and the wait for the first words.
RepeatSpace() {
    global SpaceRepeated, RecStartTick
    SpaceRepeated := true
    ; In case the first Space was typed into the input as text: with anything in
    ; the input the next one would be typed, too. The pause keeps the two apart.
    WriteCtrlU()
    Sleep 100
    if !Recording || MicInUse()
        return
    SendToClaude("{Space}")
    LogEvent("no mic " (A_TickCount - RecStartTick) " ms after the Space and no REC, Space sent again")
    RecStartTick := A_TickCount
}

; Number of key events Claude Code has not read from its console yet, -1 if unknown.
ClaudeUnreadKeys() {
    wasCritical := A_IsCritical
    Critical        ; as in ReadClaudeConsole
    count := -1
    if (ClaudePid && DllCall("AttachConsole", "uint", ClaudePid)) {
        input := DllCall("CreateFileW", "str", "CONIN$", "uint", 0xC0000000, "uint", 3, "ptr", 0, "uint", 3, "uint", 0, "ptr", 0, "ptr")
        if (input != -1) {
            if !DllCall("GetNumberOfConsoleInputEvents", "ptr", input, "uint*", &count)
                count := -1
            DllCall("CloseHandle", "ptr", input)
        }
        DllCall("FreeConsole")
    }
    Critical wasCritical
    return count
}

; The first sight of the microphone in use during a recording, logged with
; the time since the Space that started it.
MarkMicOn() {
    global MicSeen, MicOnTick
    if MicSeen
        return
    MicSeen := true
    MicOnTick := A_TickCount
    ShowCountdown(RecLimitSec - (MicOnTick - RecStartTick) // 1000)
    session := ClaudeMicSession()
    if MicrophonePending
        SetTimer AssignMicrophone, -2000
    LogEvent("mic came on, REC shown " (MicOnTick - RecStartTick) " ms after the Space" (session ? ": " session.mic : ""))
}

; Claude Code shows the words in its input box while you speak (dimmed until
; they are final). They show that its recognition answers, and they are the
; text to paste if the final transcript never comes. The first sight is logged
; with the time since the Space, as the microphone start is.
; After the words Claude Code draws the sound level as one block character
; (▁ to █, U+2581..U+2588), alone while nothing is recognised yet; it is not text.
; True if the input box was found on screen, so "no words" is a real reading.
WatchLiveWords() {
    global LiveText
    shown := ClaudeInputText(, &boxFound)
    text := RTrim(RegExReplace(shown, "[\x{2581}-\x{2588}]+$"))
    if (boxFound && Recording) {
        TypeLive(text)
        if (InputConsole || !LiveInField)
            ShowLiveText(shown)
        else
            HideLiveText()
    }
    if (text = "")
        return boxFound
    if (LiveText = "")
        LogEvent("first words on screen " (A_TickCount - RecStartTick) " ms after the Space: " SubStr(text, 1, 60) ", levels" SoundLevels)
    LiveText := text
    return true
}

; Is Claude Code recording right now? Asked from the Windows audio system (Core
; Audio): every program that records gets an audio session on the microphone,
; and the session is active (state 1) while it is recording. True if any active
; microphone has an active session of the Claude Code process.
; Not the registry record behind the tray microphone icon (ConsentStore\microphone):
; since the Windows updates of October 2026 it is no longer written for
; ordinary (non-Store) programs.
MicInUse() {
    return ClaudeMicSession() != 0
}

; The active session of Claude Code on a microphone, 0 if it is not recording.
ClaudeMicSession() {
    if !ClaudePid
        return 0
    for session in AudioCaptureSessions()
        if (session.pid = ClaudePid && session.state = 1)
            return session
    return 0
}

; Loudness on the microphone Claude Code is recording from, 0..1; -1 when it
; is not recording or the level could not be measured.
ClaudeMicPeak() {
    session := ClaudeMicSession()
    return session ? session.peak : -1
}

; Audio sessions on all active microphones, of every program: {pid, state, peak, mic},
; state 0 inactive, 1 active (recording), 2 expired; peak is the loudness the
; microphone hears right now, 0..1, the same for every session on it
; (IAudioMeterInformation of the microphone; it measures only while something
; records), -1 if it could not be measured; mic is the microphone's name as in
; the Windows sound settings.
AudioCaptureSessions() {
    list := []
    ; Every interface pointer goes into a ComValue(13, 0) wrapper, which releases
    ; it when the wrapper is freed, also when a call fails halfway. A microphone
    ; that fails (unplugged during the loop) is skipped and the others are still
    ; listed, so one bad device does not read as "Claude Code stopped recording".
    try {
        ; IMMDeviceEnumerator::EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)
        deviceEnumerator := ComObject("{BCDE0395-E52F-467C-8E3D-C4579291692E}", "{A95664D2-9614-4F35-A746-DE8DB63617E6}")
        devices := ComValue(13, 0)
        ComCall(3, deviceEnumerator, "int", 1, "uint", 1, "ptr*", devices)
        ComCall(3, devices, "uint*", &deviceCount := 0)
        managerIid := Buffer(16)
        DllCall("ole32\CLSIDFromString", "str", "{77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F}", "ptr", managerIid)   ; IAudioSessionManager2
        meterIid := Buffer(16)
        DllCall("ole32\CLSIDFromString", "str", "{C02216F6-8C67-4B5B-9D00-D008E73E0064}", "ptr", meterIid)     ; IAudioMeterInformation
        Loop deviceCount {
            deviceIndex := A_Index - 1
            try {
                device := ComValue(13, 0)
                ComCall(4, devices, "uint", deviceIndex, "ptr*", device)                     ; Item
                peak := -1.0   ; stays -1 if the level cannot be measured
                try {
                    meter := ComValue(13, 0)
                    ComCall(3, device, "ptr", meterIid, "uint", 23, "ptr", 0, "ptr*", meter)   ; Activate
                    ComCall(3, meter, "float*", &level := 0.0)                              ; GetPeakValue
                    peak := level
                }
                micName := DeviceName(device)
                manager := ComValue(13, 0)
                ComCall(3, device, "ptr", managerIid, "uint", 23, "ptr", 0, "ptr*", manager)   ; Activate
                sessions := ComValue(13, 0)
                ComCall(5, manager, "ptr*", sessions)                                       ; GetSessionEnumerator
                ComCall(3, sessions, "int*", &sessionCount := 0)
                Loop sessionCount {
                    control := ComValue(13, 0)
                    ComCall(4, sessions, "int", A_Index - 1, "ptr*", control)               ; GetSession
                    ComCall(3, control, "int*", &state := 0)                                ; GetState
                    control2 := ComObjQuery(control, "{bfb7ff88-7239-4fc9-8fa2-07c950be9c6d}")   ; IAudioSessionControl2
                    ComCall(14, control2, "uint*", &sessionPid := 0)                        ; GetProcessId
                    list.Push({pid: sessionPid, state: state, peak: peak, mic: micName})
                }
            }
        }
    }
    return list
}

; The name of a microphone as in the Windows sound settings, "?" if it cannot be read.
DeviceName(device) {
    name := "?"
    try {
        nameKey := Buffer(20)                                       ; PKEY_Device_FriendlyName
        DllCall("ole32\CLSIDFromString", "str", "{A45C254E-DF1C-4EFD-8020-67D146A850E0}", "ptr", nameKey)
        NumPut("uint", 14, nameKey, 16)
        store := ComValue(13, 0)
        ComCall(4, device, "uint", 0, "ptr*", store)                ; OpenPropertyStore(STGM_READ)
        value := Buffer(24, 0)                                      ; PROPVARIANT
        ComCall(5, store, "ptr", nameKey, "ptr", value)             ; GetValue
        if (NumGet(value, 0, "ushort") = 31)                        ; VT_LPWSTR
            name := StrGet(NumGet(value, 8, "ptr"), "UTF-16")
        DllCall("ole32\PropVariantClear", "ptr", value)
    }
    return name
}

; ---- choosing the microphone --------------------------------------

; Claude Code has no setting for it and records from the default microphone. Windows can
; give one program a default of its own: the same as Settings > System > Sound > Volume
; mixer > Input device. So the other programs keep theirs. Windows remembers it for
; claude.exe, all its windows, also after a restart. While the chosen microphone is not
; connected, Windows gives the usual default by itself.

; The connected microphones: {name, id}.
ConnectedMicrophones() {
    list := []
    try {
        ; IMMDeviceEnumerator::EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)
        deviceEnumerator := ComObject("{BCDE0395-E52F-467C-8E3D-C4579291692E}", "{A95664D2-9614-4F35-A746-DE8DB63617E6}")
        devices := ComValue(13, 0)
        ComCall(3, deviceEnumerator, "int", 1, "uint", 1, "ptr*", devices)
        ComCall(3, devices, "uint*", &count := 0)
        Loop count {
            device := ComValue(13, 0)
            ComCall(4, devices, "uint", A_Index - 1, "ptr*", device)        ; Item
            ComCall(5, device, "ptr*", &idText := 0)                        ; GetId
            id := StrGet(idText, "UTF-16")
            DllCall("ole32\CoTaskMemFree", "ptr", idText)
            list.Push({name: DeviceName(device), id: id})
        }
    }
    return list
}

; The microphones under their full Windows names. The first item follows the Windows
; default, whichever it is; it tells which one that is now. Checked is the one that really
; records: while the chosen one is not connected, that is the default, and the chosen is grey.
MicrophoneMenu() {
    microphones := Menu(), working := WorkingMicrophone()
    AddChoice(microphones, "default → " DefaultMicrophone(), working = "", (*) => ChooseMicrophone(""))
    for mic in ConnectedMicrophones()       ; in the order Windows gives them: by their ids, always the same
        AddChoice(microphones, mic.name, mic.name = working, ((name, *) => ChooseMicrophone(name)).Bind(mic.name))
    if (Microphone != working) {
        AddChoice(microphones, Microphone, false, (*) => 0)
        microphones.Disable(StrReplace(Microphone, "&", "&&"))
    }
    return microphones
}

; The chosen microphone if it is connected, "" for the Windows default.
WorkingMicrophone() {
    for mic in ConnectedMicrophones()
        if (mic.name = Microphone)
            return Microphone
    return ""
}
; A menu is as wide as its longest item, and the name of a microphone can be very long: from
; MenuWidth pixels (at 100% scaling) on it ends in "…". The side menu has the whole name.
FitMenu(text) {
    static MenuWidth := 200, font := 0
    if !font {
        metrics := Buffer(504, 0), NumPut("uint", 504, metrics)                 ; NONCLIENTMETRICSW, lfMenuFont at 224
        DllCall("SystemParametersInfoW", "uint", 0x29, "uint", 504, "ptr", metrics, "uint", 0)
        font := DllCall("CreateFontIndirectW", "ptr", metrics.Ptr + 224, "ptr")
    }
    hdc := DllCall("GetDC", "ptr", 0, "ptr"), oldFont := DllCall("SelectObject", "ptr", hdc, "ptr", font, "ptr")
    Fitting(part) {         ; how many of its letters fit
        DllCall("gdi32\GetTextExtentExPointW", "ptr", hdc, "wstr", part, "int", StrLen(part), "int", MenuWidth * A_ScreenDPI // 96, "int*", &count := 0, "ptr", 0, "ptr", Buffer(8))
        return count
    }
    if (Fitting(text) < StrLen(text)) {
        text := SubStr(text, 1, Fitting(text))
        while (Fitting(text "…") <= StrLen(text))
            text := SubStr(text, 1, -1)
        text := RTrim(text, " (") "…"
    }
    DllCall("SelectObject", "ptr", hdc, "ptr", oldFont), DllCall("ReleaseDC", "ptr", 0, "ptr", hdc)
    return StrReplace(text, "&", "&&")
}
DefaultMicrophone() {
    try {
        device := ComValue(13, 0)
        deviceEnumerator := ComObject("{BCDE0395-E52F-467C-8E3D-C4579291692E}", "{A95664D2-9614-4F35-A746-DE8DB63617E6}")
        ComCall(4, deviceEnumerator, "int", 1, "int", 0, "ptr*", device)    ; GetDefaultAudioEndpoint(eCapture, eConsole)
        return DeviceName(device)
    }
    return "none"
}

ChooseMicrophone(name) {
    global Microphone := name
    IniWrite name, StateIni, "settings", "microphone"
    AssignMicrophone()
    if MicrophonePending
        OpenMicrophoneOnce()
    if !Recording && !Busy && !FailureBanner
        IndicatorIdle()
}

; Only for a choice made before the first recording since the start of Claude Code: Windows
; does not take it yet (see AssignMicrophone). So Claude Code starts an empty recording, and
; it is cancelled as soon as Windows has taken the choice. If that does not work out, the
; choice waits for the first real recording. Busy: Ctrl+Space is ignored meanwhile.
OpenMicrophoneOnce() {
    global Busy
    if (Recording || Busy || !ClaudeWindowAlive() || WhatIsMissing() != "")
        return
    Busy := true
    try {
        SetIndicator("… mic", "E0B050")
        EmptyClaudeInput()
        start := A_TickCount
        SendToClaude("{Space}")
        while (!MicInUse() && A_TickCount - start < 3000)
            Sleep 50
        while (MicrophonePending && MicInUse() && A_TickCount - start < 5000) {
            Sleep 50
            AssignMicrophone()
        }
        SendToClaude("{Escape}")
        while (MicInUse() && A_TickCount - start < 7000)
            Sleep 50
        LogEvent("empty recording for the choice of the microphone, " (A_TickCount - start) " ms" (MicrophonePending ? ", Windows did not take it yet" : ""))
    } finally
        Busy := false
}
; A microphone was connected or disconnected. The messages come in bursts.
WatchMicrophones() {
    OnMessage 0x0219, (*) => SetTimer(MicrophonesChanged, -2000)    ; WM_DEVICECHANGE
    OnMessage 0x0404, OnTrayIcon        ; AHK_NOTIFYICON: the mouse on the tray icon
}

OnTrayIcon(wParam, lParam, *) {
    if (lParam = 0x0205)                ; WM_RBUTTONUP: AutoHotkey opens the menu right after this
        CreateTrayMenu()
}

MicrophonesChanged() {
    if (Microphone = "")
        return
    AssignMicrophone()
    if !Recording && !Busy && !FailureBanner
        IndicatorIdle()         ; "○ default mic" or no longer
}

; Tells Windows the chosen microphone for Claude Code. It is remembered here by its name:
; Windows can give the same one a new id, after a driver update or in another USB port.
; Windows refuses (E_INVALIDARG) for a program that has not used any sound since its start.
; An earlier choice works all the same; for a new one see OpenMicrophoneOnce.
AssignMicrophone() {
    global MicrophonePending := false
    if !ClaudePid
        return
    wanted := ""
    for mic in ConnectedMicrophones()
        if (mic.name = Microphone)
            wanted := "\\?\SWD#MMDEVAPI#" mic.id "#{2eef81be-33fa-4800-9670-1cd474972c3f}"      ; DEVINTERFACE_AUDIO_CAPTURE
    if (Microphone != "" && wanted = "") {
        LogEvent("microphone not connected, Windows gives its default: " Microphone)
        return
    }
    try {
        policy := AudioPolicy()
        if (AssignedMicrophone(policy) = wanted)
            return
        ; HSTRING, the string type of WinRT; 0 = no choice.
        if (wanted != "")
            DllCall("combase\WindowsCreateString", "wstr", wanted, "uint", StrLen(wanted), "ptr*", &text := 0, "hresult")
        else
            text := 0
        for role in [0, 1]          ; eConsole, eMultimedia
            ComCall(25, policy, "uint", ClaudePid, "int", 1, "int", role, "ptr", text)      ; SetPersistedDefaultAudioEndpoint(eCapture)
        DllCall("combase\WindowsDeleteString", "ptr", text)
        if (AssignedMicrophone(policy) != wanted)
            throw Error("it was not taken over")
        LogEvent("microphone for Claude Code: " (Microphone != "" ? Microphone : "the Windows default"))
    } catch as e {
        if (e is OSError && e.Number & 0xFFFFFFFF = 0x80070057) {
            MicrophonePending := true
            return
        }
        LogEvent("the microphone could not be chosen: " e.Message)
        MsgBox "Windows did not accept the microphone. Choose it for Claude Code by hand:`nSettings > System > Sound > Volume mixer.", "claude-dictate", "Icon!"
    }
}
AssignedMicrophone(policy) {
    ComCall(26, policy, "uint", ClaudePid, "int", 1, "int", 0, "ptr*", &text := 0)          ; GetPersistedDefaultAudioEndpoint
    id := text ? StrGet(DllCall("combase\WindowsGetStringRawBuffer", "ptr", text, "ptr", 0, "ptr"), "UTF-16") : ""
    DllCall("combase\WindowsDeleteString", "ptr", text)
    return id
}

; IAudioPolicyConfigFactory, the part of Windows behind the Volume mixer page. Microsoft does
; not describe it; ids and order of its functions are as in EarTrumpet, the second id is of
; Windows 10.
AudioPolicy() {
    className := "Windows.Media.Internal.AudioPolicyConfig"
    DllCall("combase\WindowsCreateString", "wstr", className, "uint", StrLen(className), "ptr*", &text := 0, "hresult")
    policy := ComValue(13, 0), iid := Buffer(16)
    for id in ["{AB3D4648-E242-459F-B02F-541C70306324}", "{2A59116D-6C4F-45E0-A74F-707E3FEF9258}"] {
        DllCall("ole32\CLSIDFromString", "str", id, "ptr", iid)
        if (DllCall("combase\RoGetActivationFactory", "ptr", text, "ptr", iid, "ptr*", policy, "int") = 0)
            break
    }
    DllCall("combase\WindowsDeleteString", "ptr", text)
    if !policy.Ptr
        throw Error("this Windows has no such setting")
    return policy
}

; Full path of the executable behind the running Claude Code process, as the
; kernel sees it now; used by the update check below. Claude Code's auto-update
; renames the running binary (claude.exe -> claude.exe.old.<n>) and puts the
; new one in its place; the process keeps running under the new name.
; WMI / Get-Process still report the original path,
; QueryFullProcessImageName reports the current one. "" if the process is gone.
ClaudeImagePath() {
    if !ClaudePid
        return ""
    h := DllCall("OpenProcess", "uint", 0x1000, "int", 0, "uint", ClaudePid, "ptr")   ; PROCESS_QUERY_LIMITED_INFORMATION
    if !h
        return ""
    buf := Buffer(1024 * 2)
    size := 1024
    ok := DllCall("QueryFullProcessImageNameW", "ptr", h, "uint", 0, "ptr", buf, "uint*", &size)
    DllCall("CloseHandle", "ptr", h)
    return ok ? StrGet(buf, size, "UTF-16") : ""
}

; Claude Code updates itself in the background and says nothing about it: the
; old version keeps running under a new file name. Once the running path stops
; matching the one seen at start, the idle indicator turns yellow until a Reload.
; Checked once a minute; stops itself after the first hit.
CheckClaudeUpdate() {
    global ClaudeUpdated
    path := ClaudeImagePath()
    if (path = "" || ClaudeStartPath = "" || path = ClaudeStartPath)
        return
    ClaudeUpdated := true
    SetTimer CheckClaudeUpdate, 0
    LogEvent("Claude Code updated itself: running binary is now " path ", Reload to start the new version")
    if !Recording && !FailureBanner   ; a failure stays on screen; closing it shows the hint
        IndicatorIdle()
}

RecTick() {
    global MicSeen
    ; A hotkey can interrupt this timer anywhere (in MicInUse above all) and
    ; finish or cancel the recording; then the rest of this tick is stale.
    if !Recording
        return
    ; Claude Code submitted on its own: the hook has already written the file,
    ; so just paste it. Versions before 2.1.332 did so after 15 s of silence and
    ; at their 2-minute cap; newer ones stop after 60 s without new words or at
    ; 10 minutes and keep the text unsent, which is the microphone-off branch below.
    if FileExist(OutFile) {
        StopRecClock()
        ClaudeSubmittedItself()
        return
    }
    elapsed := (A_TickCount - RecStartTick) // 1000
    ; Read before the check: a hotkey can end the recording while it runs.
    micOn := MicInUse()
    if !Recording
        return
    if micOn {
        MarkMicOn()
    } else if MicSeen {
        ; The microphone went off without a file: either Claude Code is still
        ; transcribing (file follows shortly) or it gave up ("No speech detected").
        StopRecClock()
        ClaudeStoppedItself()
        return
    } else if (elapsed >= (SpaceRepeated ? 2 : 5)) {
        StopRecClock()
        CatchCancelKey(false)
        global Recording := false
        ; Before the Escape: what Claude Code shows and who holds the microphone,
        ; to tell "the Space did not start a recording" from "the recording was
        ; not seen".
        LogMicDiagnostics()
        ; Cancel a start that is merely slow, so the microphone does not come on
        ; later with nobody waiting for the text.
        SendToClaude("{Escape}")
        LogEvent("mic never came on within " elapsed " s" (SpaceRepeated ? " after the second Space" : "") ", Escape sent")
        ShowFailure("No mic")
        return
    }
    left := RecLimitSec - elapsed
    if (left <= RecForceStopAt) {
        StopRecClock()
        LogEvent("countdown reached " left " s, forcing stop")
        FinishDictation()
        return
    }
    ShowCountdown(left)
}

; "● REC" with the time left only once the microphone is on: what is said before that is
; lost. Until then "… mic". Green while recording, red for the last RecWarnSec seconds and
; past zero.
ShowCountdown(left) {
    if !MicSeen {
        SetIndicator("… mic", "E0B050")
        return
    }
    a := Abs(left)
    SetIndicator("● REC " (left < 0 ? "-" : "") Format("{:02}", a // 60) ":" Format("{:02}", Mod(a, 60)), (left <= RecWarnSec) ? "FF4040" : "60C060")
}

; ---- Claude Code window -------------------------------------------

; Starts Claude Code in a classic console (conhost) and remembers its window.
; Environment variables set here are inherited by the child process.
; conhost takes written keys whether the window is visible, minimized or hidden.
StartClaudeWindow() {
    global DictHwnd, ClaudePid, ClaudeStartPath, ClaudeUpdated
    ; CLAUDE_CONFIG_DIR is set only for the Run below and put back right after:
    ; the launcher that switches profiles is started from this process and
    ; would otherwise hand the old profile down to a "default" core. For "default" it is
    ; removed: this script may have been started by a program that runs with a profile.
    inheritedConfigDir := EnvGet("CLAUDE_CONFIG_DIR")
    if (ConfigDir != "")
        EnvSet "CLAUDE_CONFIG_DIR", ConfigDir
    else
        EnvSet "CLAUDE_CONFIG_DIR"
    ; /voice needs a claude.ai login; make sure no API key overrides it,
    ; and that Claude Code is not switched to Bedrock, Vertex or Foundry,
    ; where /voice is not available.
    EnvSet "ANTHROPIC_API_KEY", ""
    EnvSet "ANTHROPIC_AUTH_TOKEN", ""
    EnvSet "CLAUDE_CODE_OAUTH_TOKEN", ""
    EnvSet "CLAUDE_CODE_USE_BEDROCK"
    EnvSet "CLAUDE_CODE_USE_VERTEX"
    EnvSet "CLAUDE_CODE_USE_FOUNDRY"

    ; The debug log shows what happens inside Claude Code when a recording
    ; brings no text; a relative path is next to this script.
    debugArg := (ClaudeDebugFile != "") ? ' --debug-file "' ClaudeDebugFile '"' : ""
    Run 'conhost.exe "' ClaudeExe '" --settings "' Settings '"' debugArg, A_ScriptDir, WindowMode = "hidden" ? "Hide" : "", &conhostPid
    if (inheritedConfigDir != "")
        EnvSet "CLAUDE_CONFIG_DIR", inheritedConfigDir
    else
        EnvSet "CLAUDE_CONFIG_DIR"
    ; The window is found through the processes, not as "a console window that
    ; was not there before": other programs open short-lived hidden consoles all
    ; the time, and one of them could be taken instead. conhost runs claude.exe
    ; as its child, and a console window reports the pid of the hosted program
    ; (claude.exe), not of conhost, so the window is the console window of that
    ; child. That pid is also what MicInUse and the update check work from.
    SplitPath ClaudeExe, &exeName
    DictHwnd := 0
    ClaudePid := 0
    Loop 150 {
        if !ClaudePid
            ClaudePid := ChildPid(conhostPid, exeName)
        if ClaudePid
            DictHwnd := WinExist("ahk_class ConsoleWindowClass ahk_pid " ClaudePid)
        if DictHwnd
            break
        Sleep 100
    }
    if !DictHwnd {
        ; Close what was started, or every failed start leaves a hidden
        ; Claude Code behind (OnExit only knows the window, and there is none).
        if ClaudePid
            ProcessClose ClaudePid
        ProcessClose conhostPid
        LogEvent("Claude Code window not found within 15 s (conhost pid " conhostPid ", " exeName " pid " ClaudePid ")")
        ClaudePid := 0
        return false
    }

    throttlingOff := DisablePowerThrottling(ClaudePid) && DisablePowerThrottling(conhostPid)
    Sleep 5000   ; let Claude Code draw its prompt
    if !ClaudeWindowAlive() {
        LogEvent("Claude Code closed right after its start")
        return false
    }
    if ClaudeNeedsYou() {
        LogEvent("Claude Code asks about the login or about trust, its window is shown")
        ApplyWindowMode("visible")
    } else {
        ApplyWindowMode(WindowMode)
        EmptyClaudeInput()   ; erase what got typed into the console while it had the focus
    }
    ClaudeStartPath := ClaudeImagePath()
    ClaudeUpdated := false
    ; Only if it was ever chosen in the menu: else a choice made in the Windows settings stays.
    global MicrophonePending := IniRead(StateIni, "settings", "microphone", "never") != "never"
    SetTimer CheckClaudeUpdate, 60000
    LogEvent("Claude Code started, console hwnd " DictHwnd ", pid " ClaudePid " (" ClaudeStartPath "), config " (ConfigDir != "" ? ConfigDir : "default") ", window " WindowMode ", power throttling " (throttlingOff ? "off" : "NOT turned off"))
    return true
}

; Whether Claude Code cannot record yet and waits for you: it is not logged in, or it asks
; something first (the login, trust in the folder) and has no input box, which stands
; between two lines of "─". The window is shown then, also if it is to be hidden.
ClaudeNeedsYou() {
    borders := 0
    for line in ReadClaudeConsole(300, true)
        borders += SubStr(line, 1, 1) = "─"
    return borders < 2 || WhatIsMissing() != ""
}

; What Claude Code still needs from you before it can record, in its own words on the screen:
; "Not logged in · run /login" under its input box, or the answer "Yes, I trust this folder"
; (or "repository") of its question. "" if nothing.
WhatIsMissing() {
    for line in ReadClaudeConsole(300, true) {
        if InStr(line, "Not logged in")
            return "No login"
        if InStr(line, "Yes, I trust")
            return "No trust"
    }
    return ""
}

; Windows slows down background processes to save power (power throttling,
; the "efficiency mode" of Task Manager). Claude Code and its console are
; always in the background, so after a long pause they could be slow to start
; a recording. This opts one process out: ControlMask names the kinds of
; throttling decided here (execution speed 1, timer resolution 4), StateMask 0
; turns them off. True if Windows accepted it.
DisablePowerThrottling(pid) {
    h := DllCall("OpenProcess", "uint", 0x0200, "int", 0, "uint", pid, "ptr")   ; PROCESS_SET_INFORMATION
    if !h
        return false
    state := Buffer(12, 0)              ; PROCESS_POWER_THROTTLING_STATE
    NumPut("uint", 1, state, 0)         ; Version
    NumPut("uint", 1 | 4, state, 4)     ; ControlMask
    NumPut("uint", 0, state, 8)         ; StateMask
    ok := DllCall("SetProcessInformation", "ptr", h, "int", 4, "ptr", state, "uint", 12)   ; ProcessPowerThrottling
    DllCall("CloseHandle", "ptr", h)
    return ok != 0
}

; Pid of the child process of parentPid with the given exe name, 0 if none (yet).
ChildPid(parentPid, name) {
    query := "SELECT ProcessId FROM Win32_Process WHERE ParentProcessId=" parentPid " AND Name='" name "'"
    for process in ComObjGet("winmgmts:").ExecQuery(query)
        return process.ProcessId
    return 0
}

ClaudeWindowAlive() {
    return DictHwnd && WinExist("ahk_id " DictHwnd " ahk_pid " ClaudePid)
}

CloseClaudeWindow(*) {
    try WinClose "ahk_id " DictHwnd         ; try: it can be gone already
}

; A key for Claude Code, written straight into its console; the focus stays. Not with
; ControlSend: it lets go of the Ctrl you are holding for Ctrl+Space and presses it
; again, and a translator that opens on a double Ctrl does so.
SendToClaude(key) {
    static keys := Map("{Space}", [0x20, 0x39, 0x20], "{Enter}", [0x0D, 0x1C, 0x0D], "{Escape}", [0x1B, 0x01, 0x1B])
    if !ClaudeWindowAlive()
        return false
    if WriteConsoleKey(keys[key]*)
        return true
    LogEvent("could not write " key " into the Claude Code console")
    return false
}

; ---- event log ----------------------------------------------------

; An error in a timer or an event callback comes back every time that runs, and
; AutoHotkey opens a new window for each. So the same error (same line, same
; text) gets one window and one line in the log per run of the script; its
; repeats are skipped (1 = no window, the failed thread just ends).
; While the script is exiting its variables are already freed, "shown" too:
; nothing is shown then.
ShowErrorOnce(e, mode) {
    static shown := Map()
    if !IsSet(shown)
        return 1
    key := e.Line ": " e.Message " " e.Extra
    if shown.Has(key)
        return 1
    shown[key] := true
    LogEvent("script error, line " key)
    return 0
}

; At the start only the last megabyte of the log stays, from the beginning of a line.
TrimLog() {
    static Size := 1024 * 1024
    if (!FileExist(LogFile) || FileGetSize(LogFile) <= Size)
        return
    try {
        log := FileOpen(LogFile, "r", "UTF-8")
        log.Seek(-Size, 2)
        log.ReadLine()          ; the rest of a line, perhaps from the middle of a letter
        last := log.Read()
        log.Close()
        log := FileOpen(LogFile, "w", "UTF-8-RAW")
        log.Write(last)
        log.Close()
    }
}

; Same file the hook writes to; script lines are tagged [ahk].
LogEvent(msg) {
    try FileAppend FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss") "." A_MSec " [ahk] " msg "`n", LogFile, "UTF-8"
}

; ---- dictation ----------------------------------------------------

ToggleDictation() {
    global Recording, TargetHwnd
    if Busy
        return      ; the previous recording is still being collected and pasted
    if !Recording {
        ; In the dictation console itself there is nothing to dictate into: its input is
        ; what the words come from. A recording started elsewhere can be stopped there.
        if (DictHwnd && WinExist("A") = DictHwnd) {
            LogEvent("not started: the Claude Code window of the dictation is active")
            return
        }
        HideFailure()
        pressTick := A_TickCount
        ; Time since the last keyboard or mouse event, normally the hotkey
        ; itself: shows whether Windows delivered the hotkey late.
        sinceKey := A_TimeIdle
        try TargetHwnd := WinGetID("A")
        catch
            TargetHwnd := 0
        try FileDelete OutFile
        if !ClaudeWindowAlive() && !StartClaudeWindow() {
            LogEvent("start failed: no Claude Code window")
            ShowFailure("No Claude")
            return
        }
        if (missing := WhatIsMissing()) {
            LogEvent("not started: " missing " in Claude Code")
            ApplyWindowMode("visible")
            ShowMissing(missing)
            return
        }
        EmptyClaudeInput()
        global LiveTyped := "", LiveInField := false, LiveObstacle := "", PendingText := "", CorrectionWay := "", OurField := 0, Cancelled := false
        SendToClaude("{Space}")
        spaceMs := A_TickCount - pressTick
        Recording := true
        StartRecClock()
        CatchCancelKey(true)
        LogEvent("recording started, target window " TargetHwnd " (" TargetTitle() "); hotkey seen " sinceKey " ms after the last key event, Space sent after " spaceMs " ms")
    } else {
        LogEvent("stop requested by hotkey")
        FinishDictation()
    }
}

TargetTitle() {
    try return WinGetTitle("ahk_id " TargetHwnd)
    return ""
}

; Before the Space that starts a recording (and once after Claude Code starts).
; Anything left in Claude Code's input would turn the Space into a typed space
; instead of the start of a recording. Normally the input is empty: the hook
; stops a prompt with "continue": false, and then Claude Code leaves the input
; empty. Text is left there only when the hook failed to run (Claude Code puts
; a blocked prompt back into its input, seen on 2.1.310) or keys were typed
; into the visible console.
; So the window is read first, and only text found there is erased, with a
; line in the log; then it waits until the window shows the input empty: an
; erase sent right before the Space can reach Claude Code together with it,
; and the Space is typed again. Several attempts, as the text may still come
; back meanwhile. If the window cannot be read, the input counts as empty:
; then the erase could not be written either.
; Ctrl+U erases one screen line of the input, so the erase is one Ctrl+U per
; line the text takes, plus two in case it grew meanwhile; the extra ones hit
; an empty input and do nothing.
EmptyClaudeInput() {
    text := ClaudeInputText(&lineCount)
    if (text = "")
        return
    startTick := A_TickCount
    LogEvent("Claude Code input not empty (" lineCount " lines), sending Ctrl+U: " SubStr(text, 1, 100))
    Loop 3 {
        WriteCtrlU(lineCount + 2)
        Loop 10 {
            Sleep 50
            if (ClaudeInputText(&lineCount) = "") {
                LogEvent("Claude Code input empty after " (A_TickCount - startTick) " ms")
                return
            }
        }
    }
    LogEvent("could not empty Claude Code's input, starting anyway")
}

; ---- live typing --------------------------------------------------

; While recording, the words go into the field with the cursor, and the field always
; shows what Claude Code shows. One way for every program, at every reading:
;   1. read the field;
;   2. what differs from the text left there last is the user's own change: it is
;      taken over and stays where it is;
;   3. put the new words into our part of the text;
;   4. write it. The editor of a web page keeps its text itself, so it gets the whole text
;      in one command, one picture (WriteWhole). Any other field, and an editor that
;      does not take it or has more than plain text, gets the changed words as its own
;      input (WriteTyped): so its Ctrl+Z goes on working, and the rest is not touched.
;      The keyboard is not used for either.
; If our words are in the field with the cursor, it is our field; if they are not
; (another chat, a message sent), the words are only collected. Before the first
; word any field with the cursor is ours. The focus of the windows is never moved.
; All of it goes through UI Automation, the Windows interface of screen readers.
TypeLive(text) {
    global LiveInField, LiveObstacle
    ; A hotkey in the middle would leave a correction half done.
    wasCritical := A_IsCritical
    Critical
    obstacle := ""
    if !LiveTyping
        obstacle := "live typing is off"
    else if (text != "")
        PutWords(text, &obstacle)
    else
        ReadField(&obstacle)
    ; The live text window comes up only for a reason that lasts, not for the moment
    ; while you type or hold Ctrl, or for a single reading.
    isShort := obstacle = "you are typing" || obstacle = "a modifier key is held" || obstacle != LiveObstacle
    LiveInField := obstacle = "" || isShort
    if (obstacle != LiveObstacle)
        LogEvent(obstacle != "" ? "words wait after " StrLen(LiveTyped) " chars: " obstacle : "words go into the field again")
    LiveObstacle := obstacle
    Critical wasCritical
}

; Makes our words in the field the given text. False and why not, if it cannot be
; done now; the next reading tries again.
PutWords(text, &obstacle) {
    global OurField
    try
        done := ReadAndWrite(text, &obstacle)
    catch as e
        done := false, obstacle := "the field has changed meanwhile: " e.Message
    if (!done && OurField && OurField.part = "")
        OurField := 0          ; nothing is in the field yet: it is chosen anew
    return done
}

ReadAndWrite(text, &obstacle) {
    global OurField, LiveTyped, TargetHwnd
    if !(now := ReadField(&obstacle))
        return false
    if !OurField {
        ; What a browser tells can be a moment old; a command makes it tell the present
        ; state, here "the focus to where it is".
        ; What you typed last stays a Ctrl+Z step of its own: in an editor the focus goes to
        ; the page before that. A plain field can close without the focus (renaming in
        ; place), so there only the cursor moves.
        if now.isBrowser {
            if (now.lines.Length && (page := PageOf(now.element)))
                FocusInPage(page)
            FocusInPage(now.element)
            Sleep 30
            if !(now := ReadField(&obstacle))
                return false
        }
        CursorPlace(now, &from, &to)
        if (now.isBrowser && !now.lines.Length && from = to)
            MoveCursorAndBack(now, now.text, from)
        ; part: our words with the user's changes in them; spoken: the same as it was
        ; when the field had all of LiveTyped (a correction can stop halfway).
        ; replaced: what was selected there, the first word takes its place; Escape puts it back.
        OurField := {before: SubStr(now.text, 1, from), replaced: SubStr(now.text, from + 1, to - from), part: "", after: SubStr(now.text, to + 1), spoken: "", old: now.text, written: now.text, odd: "", exact: now.exact, typed: Corrections = "words", retold: false}
        TargetHwnd := WinExist("A")
    } else if !TakeUserChange(now, &obstacle)
        return false
    else if (now.field && (selection := FieldSelection(now.field)) && RangeText(selection) != "") {
        obstacle := "text is selected"          ; you are about to copy or replace it, and a typed letter would do so
        return false
    }
    part := WithUserChange(LiveTyped, OurField.spoken, text)
    stopped := OurField.spoken !== OurField.part
    if (part !== OurField.part || LiveTyped = "") {
        if UserIsTyping()
            obstacle := "you are typing"
        else if (now.exact && !OurField.typed && !IsPresent(now))
            obstacle := "the field has just changed"
        else {
            TargetHwnd := WinExist("A")
            if (!OurField.typed && now.exact)
                WriteWhole(now, part)
            if (OurField.typed || !now.exact)
                WriteTyped(now, part, &obstacle)
        }
        if (obstacle != "")
            return false
        LogWay(OurField.typed ? "typed: chosen in the menu, or the field did not take the whole text" : now.exact ? "whole text at once" : "typed: " now.why)
    }
    if stopped          ; a correction had been stopped halfway
        PutCursor(now, OurField.written, StrLen(OurField.before part))
    OurField.spoken := OurField.part, LiveTyped := text
    return true
}

; Compares the field with the text left there last. False if it is not the field of
; our words, or if it does not show them yet.
TakeUserChange(now, &obstacle) {
    text := now.text
    if (text == OurField.written)
        return true
    if (OurField.retold || now.exact != OurField.exact) {     ; the same text, told in another way
        if (pos := PartPlace(text)) {
            OurField.before := SubStr(text, 1, pos - 1), OurField.after := SubStr(text, pos + StrLen(OurField.part))
            OurField.written := text, OurField.exact := now.exact, OurField.retold := false
            return true
        }
    }
    change := Difference(OurField.written, text)
    start := StrLen(OurField.before), end := start + StrLen(OurField.part)        ; our part
    lost := Max(0, Min(change.start + change.len, end) - Max(change.start, start))
    ; " x" added before " y" can be told as "x " added after the space: then it is
    ; taken as added right after our words.
    while (!change.len && change.start > end && SubStr(change.text, -1) == SubStr(OurField.written, change.start, 1))
        change.text := SubStr(change.text, -1) SubStr(change.text, 1, -1), change.start--
    if (text == OurField.old && now.isBrowser) {        ; perhaps told late: a command makes the browser tell the present state
        FocusInPage(now.element)
        Sleep 30
    }
    if (lost * 2 > end - start) {
        obstacle := "the words typed before are not in the field"
        return false
    }
    if (change.len && text !== OurField.odd) {      ; something is gone: believed when it is read twice
        OurField.odd := text, obstacle := "the field has changed"
        return false
    }
    if (change.start + change.len <= start && start > 0)            ; before our part
        OurField.before := SubStr(text, 1, StrLen(text) - StrLen(OurField.written) + start)
    else if (change.start > end || change.start = end && change.len)     ; after it
        OurField.after := SubStr(text, end + 1)
    else {
        OurField.before := SubStr(OurField.before, 1, Min(start, change.start))
        OurField.after := SubStr(OurField.written, Max(end, change.start + change.len) + 1)
        OurField.part := SubStr(text, StrLen(OurField.before) + 1, StrLen(text) - StrLen(OurField.before) - StrLen(OurField.after))
        OurField.spoken := OurField.part
    }
    OurField.written := text, OurField.retold := false
    return true
}

; Where our part is in a text that tells the line breaks in another way: between the
; same letters as before. 0 if it is not there.
PartPlace(text) {
    pos := InStr(text, OurField.part, true, -1)
    while (pos && Letters(SubStr(text, 1, pos - 1)) !== Letters(OurField.before))
        pos := InStr(SubStr(text, 1, pos + StrLen(OurField.part) - 2), OurField.part, true, -1)
    return pos && Letters(SubStr(text, pos + StrLen(OurField.part))) == Letters(OurField.after) ? pos : 0
}

Letters(text) {
    return StrReplace(text, "`n")
}

; The new words with the user's own change in them: part is the old words as they
; are in the field now. The change stays between the same words.
WithUserChange(old, part, new) {
    own := Difference(old, part)
    if (!own.len && own.text = "")
        return new
    changes := TextChanges(old, new)
    from := MovedPlace(changes, own.start), to := Max(from, MovedPlace(changes, own.start + own.len))
    rest := SubStr(new, to + 1)
    if (SubStr(rest, 1, 1) = " " && RegExMatch(SubStr(new, 1, from) own.text, "\s$"))
        rest := SubStr(rest, 2)
    return SubStr(new, 1, from) own.text rest
}

; Where the place after that many letters of the old text is in the new one. What
; is added right at the place comes after it.
MovedPlace(changes, place) {
    moved := place
    for change in changes {
        start := change.pos - 1
        if (start >= place)
            break
        moved += StrLen(change.text) - Min(change.len, place - start)
    }
    return moved
}

; What turns text a into b: after "start" letters, "len" letters are replaced with "text".
Difference(a, b) {
    start := SameLength(a, b, Min(StrLen(a), StrLen(b)), false)
    end := SameLength(a, b, Min(StrLen(a), StrLen(b)) - start, true)
    return {start: start, len: StrLen(a) - start - end, text: SubStr(b, start + 1, StrLen(b) - start - end)}
}

; How many letters, at most "most", are the same at the beginning (or at the end).
SameLength(a, b, most, atEnd) {
    low := 0
    while (low < most) {
        middle := (low + most + 1) // 2
        same := atEnd ? SubStr(a, -middle) == SubStr(b, -middle) : SubStr(a, 1, middle) == SubStr(b, 1, middle)
        if same
            low := middle
        else
            most := middle - 1
    }
    return low
}

; ---- writing

; The whole text in one command (ValuePattern.SetValue): one picture, nothing is
; selected, no keys. The command alone puts the cursor of an editor at the
; beginning, and it scrolls there. A browser editor asks where the cursor is only while
; it has the focus, else it keeps cursor and scrolling by itself. So the focus goes to
; the page and comes back at once: the three commands are done within one picture.
; An editor that does not take the text puts its own back: then the words are typed.
WriteWhole(now, part) {
    text := OurField.before part OurField.after
    cursor := now.isCodeMirror ? 0 : CursorAfterWriting(now, part)
    page := now.lines.Length ? PageOf(now.element) : 0
    value := ComValue(13, 0)
    ComCall(16, now.element, "int", 10002, "ptr*", value)       ; GetCurrentPattern(ValuePattern)
    ; CodeMirror takes the last line break of a text for the end of the line before it.
    written := text (now.isCodeMirror && SubStr(text, -1) = "`n" ? "`n" : "")
    bstr := DllCall("oleaut32\SysAllocString", "str", written, "ptr")
    if page
        FocusInPage(page)
    try ComCall(3, value, "ptr", bstr)                          ; SetValue
    catch
        OurField.typed := true
    finally {
        if page
            FocusInPage(now.element)
        DllCall("oleaut32\SysFreeString", "ptr", bstr)
    }
    if (OurField.part = "" && !OurField.typed && !IsTaken(text))
        OurField.typed := true
    if OurField.typed
        return
    OurField.old := now.text, OurField.written := text, OurField.part := part
    if !now.isCodeMirror
        PutCursor(now, text, cursor)
}

; Whether the text read is the present one. What a browser tells can be a moment old,
; and writing the whole text would take back what you pasted meanwhile; a command
; makes it tell the present state, here "the focus to where it is".
IsPresent(now) {
    FocusInPage(now.element)
    Sleep 30
    again := ReadField(&obstacle)
    return again && again.text == now.text
}

; Asked once, at the first words. Some editors show the text for a moment and then put
; their own back, so not at once.
IsTaken(text) {
    Sleep 100
    start := A_TickCount
    while (A_TickCount - start < 400) {
        if ((now := ReadField(&obstacle)) && now.text == text)
            return true
        Sleep 20
    }
    return false
}

; Only the changed words, as the field's own input, from the last to the first, so the
; places of the others stay right. Nothing is selected: a selection has a dark background. The
; cursor is put after the wrong letters, they are erased and typed anew.
WriteTyped(now, part, &obstacle) {
    ; So many letters at the end are typed anew in one go. Measured in browser fields:
    ; 400 letters take 0.14 s and are one picture, with 800 there were sometimes two.
    static TailLetters := 400
    if ModifierHeld() {
        obstacle := "a modifier key is held"
        return
    }
    if !now.field {
        obstacle := "the field does not let the cursor be moved"
        return
    }
    CursorPlace(now, &from, &cursor)
    stopped := OurField.spoken !== OurField.part        ; a correction stopped halfway and left the cursor there
    after := stopped ? StrLen(OurField.before part) : CursorAfterWriting(now, part)
    ; A change near the end: all from there on is erased and typed anew in one go. It is one
    ; picture, and the cursor stays where it is. Not with a change of yours in the words.
    same := SamePrefix(OurField.part, part), erased := SubStr(OurField.part, same + 1)
    if (cursor = StrLen(OurField.before OurField.part) && OurField.part == LiveTyped && StrLen(erased) <= TailLetters) {
        ReplaceBeforeCursor(erased, SubStr(part, same + 1))
        OurField.part := part, OurField.old := now.text, OurField.written := OurField.before part OurField.after, OurField.retold := true
        return
    }
    changes := ChangesToType(OurField.part, part)
    Loop changes.Length {
        change := changes[changes.Length - A_Index + 1]
        if (change.len = 0 && change.pos = 1 && OurField.part != "")   ; a new first word: together with the letter after it,
            change.len := 1, change.text .= SubStr(OurField.part, 1, 1)       ; an empty place at the start of a line is not certain
        upTo := change.pos + change.len - 1
        if (OurField.part != "" && cursor != StrLen(OurField.before) + upTo) {
            whole := ComValue(13, 0)
            ComCall(7, now.field, "ptr*", whole)                ; DocumentRange
            range := FitRange(now.field, whole, OurField.before, SubStr(OurField.part, 1, upTo))
            if (!range || !SelectInField(now.field, EndOf(now.field, range)))
                obstacle := "the cursor cannot be put to the words"
        }
        if (obstacle != "")
            return
        ReplaceBeforeCursor(SubStr(OurField.part, change.pos, change.len), change.text)
        OurField.part := SubStr(OurField.part, 1, change.pos - 1) change.text SubStr(OurField.part, change.pos + change.len)
        OurField.old := now.text, OurField.written := OurField.before OurField.part OurField.after, OurField.retold := true
        if (changes.Length = 1 && !change.len && cursor = StrLen(OurField.written) - StrLen(OurField.after) - StrLen(change.text))
            return      ; words at the end: the cursor is right after them
        cursor := -1
        if !IsShown(now) {
            obstacle := "the field did not follow a correction"
            return
        }
    }
    PutCursor(now, OurField.written, after)
}

; Waits until the program tells the text just typed.
IsShown(now) {
    start := A_TickCount
    while (A_TickCount - start < 500) {
        text := FieldText(now.field)
        if (Letters(text) == Letters(OurField.written) && TakeUserChange({text: text, exact: false, isBrowser: false}, &obstacle))
            return true
        Sleep 0
    }
    return false
}

; Where the cursor belongs after our part has changed: it stays between the same
; letters, and at the end of our part it goes along with the words.
CursorAfterWriting(now, part) {
    CursorPlace(now, &from, &cursor)
    start := StrLen(OurField.before), end := start + StrLen(OurField.part)
    if (cursor < start || cursor = start && OurField.part != "")
        return cursor
    return cursor > end ? cursor + StrLen(part) - StrLen(OurField.part) : start + StrLen(part)
}

; Puts the cursor after that many letters of the text, if it is not there.
PutCursor(now, text, cursor) {
    if !now.field
        return
    line := InStr(SubStr(text, 1, cursor), "`n", , -1)          ; the letters of its line before it
    start := A_TickCount
    while (A_TickCount - start < 500) {
        try {
            if (Letters(FieldText(now.field)) == Letters(text)) {       ; the program tells what was written
                selection := FieldSelection(now.field)
                before := selection ? TextBefore(now.field, selection) : "", wanted := SubStr(text, 1, cursor)
                ; A browser does not tell all the empty lines, so there they do not count.
                if (selection && RangeText(selection) = "" && (before == wanted || now.isBrowser && Letters(before) == Letters(wanted)))
                    return
                whole := ComValue(13, 0)
                ComCall(7, now.field, "ptr*", whole)            ; DocumentRange
                place := ComValue(13, 0)
                ComCall(3, whole, "ptr*", place)                ; Clone
                ComCall(14, place, "int", 0, "int", 0, "int", cursor, "ptr*", &moved := 0)     ; MoveEndpointByUnit: its start
                ComCall(15, place, "int", 1, "ptr", place, "int", 0)
                if (now.isBrowser || TextBefore(now.field, place) !== wanted) {        ; the letters are counted in another way
                    range := FitRange(now.field, whole, SubStr(text, 1, line), SubStr(text, line + 1, cursor - line))
                    place := range ? EndOf(now.field, range) : 0
                }
                if (place && SelectInField(now.field, place))
                    return
            }
        }
        Sleep 10
    }
}

; Puts the cursor one sign before the place in the text and then there: a field ends its
; Ctrl+Z step when the cursor moves. Not at the start of a line: a browser does not tell
; an empty line for certain, and the cursor could come back to the next one.
MoveCursorAndBack(now, text, place) {
    if (place = 0 || SubStr(text, place, 1) = "`n")
        return
    sign := RegExMatch(SubStr(text, 1, place), "s)\X\z")
    PutCursor(now, text, sign - 1)
    PutCursor(now, text, place)
}

; LegacyIAccessible.Select(SELFLAG_TAKEFOCUS): the focus moves inside the page only, the
; window does not come to the front. try: the element can be gone, the next reading tells.
FocusInPage(element) {
    try {
        pattern := ComValue(13, 0)
        ComCall(16, element, "int", 10018, "ptr*", pattern)     ; GetCurrentPattern(LegacyIAccessiblePattern)
        ComCall(3, pattern, "int", 1)
    }
}

; The page an element is on, 0 in a program without pages.
PageOf(element) {
    walker := ComValue(13, 0)
    ComCall(14, Automation(), "ptr*", walker)                   ; ControlViewWalker
    Loop {
        parent := ComValue(13, 0)
        ComCall(3, walker, "ptr", element, "ptr*", parent)      ; GetParentElement
        if !parent.Ptr
            return 0
        element := parent
        ComCall(21, element, "int*", &type := 0)                ; CurrentControlType
    } until (type = 50030)                                      ; Document
    return element
}

; Erases the letters before the cursor and puts the text there as the field's own
; input, so its Ctrl+Z goes on working. Nothing goes through the keyboard: the
; window gets the messages it would get from Windows. One after the other, each
; answered before the next: Chromium looks for further messages while it erases a
; letter, and would put the new letters in before the rest is erased.
ReplaceBeforeCursor(erased, text) {
    if (WinExist("A") != TargetHwnd)
        throw Error("another window is active")
    window := FocusedWindow()
    Loop StrLen(erased) {
        if (Ord(SubStr(erased, A_Index, 1)) >> 10 = 0x37)       ; the second half of an emoji: erased together with the first
            continue
        TellWindow(window, 0x100, 8, 0x000E0001)                ; WM_KEYDOWN, Backspace
        TellWindow(window, 0x102, 8, 0x000E0001)                ; WM_CHAR: an Edit erases at this one
        TellWindow(window, 0x101, 8, 0xC00E0001)                ; WM_KEYUP
    }
    Loop StrLen(text)
        TellWindow(window, 0x102, NumGet(StrPtr(text), (A_Index - 1) * 2, "ushort"), 1)
}

; With Ctrl held a browser drops spaces, digits and Latin letters and erases whole
; words, so the next message waits until you have let go of it.
TellWindow(window, message, letter, details) {
    WaitModifiersReleased()
    if !DllCall("SendMessageTimeoutW", "ptr", window, "uint", message, "ptr", letter, "ptr", details, "uint", 2, "uint", 5000, "ptr*", &answer := 0)
        throw Error(A_LastError = 5 ? "the program runs as administrator" : "the window does not answer")
}

; The window with the cursor: the control in Windows programs, the main window in
; browsers and Qt.
FocusedWindow() {
    info := Buffer(72, 0), NumPut("uint", 72, info)
    DllCall("GetGUIThreadInfo", "uint", DllCall("GetWindowThreadProcessId", "ptr", WinExist("A"), "ptr", 0, "uint"), "ptr", info)
    return NumGet(info, 16, "ptr") || WinExist("A")         ; a classic console does not tell it
}

; Whether you hold a modifier key, as you do for Ctrl+Space. Nothing is typed then:
; see TellWindow. Windows is asked, not GetKeyState(key, "P"): that one knows only the
; keys pressed since the keyboard hook came on, and it comes on while you hold Ctrl.
ModifierHeld() {
    for key in [0x11, 0x10, 0x12, 0x5B, 0x5C]           ; Ctrl, Shift, Alt, left and right Win
        if (DllCall("GetAsyncKeyState", "int", key, "short") < 0)
            return true
    return false
}

WaitModifiersReleased() {
    if !ModifierHeld()
        return
    while ModifierHeld()
        Sleep 10
    Sleep 50        ; the window learns of the release only when it takes it from its queue
}

; Whether you are typing. No text is written then: a letter the field has not told yet
; would be lost. Told by the keyboard hook that catches Escape (see CatchCancelKey); keys sent by programs do
; not count, and Escape itself does not, either: after it the words go at once.
; Not by raw input: with that Windows does not call the hook of a program while one of the
; program's own windows is active. On 2026-12-24 no Escape was caught after a click on the indicator.
UserIsTyping() {
    return !Cancelled && A_TimeIdleKeyboard < 400
}
; The same as TextChanges, but your own line breaks and emoji among the words are never
; erased and typed again: a browser drops a typed line break, and one Backspace takes a
; whole flag. Dictation has none of them, so they are the same in both texts, and only
; what is between them is compared.
ChangesToType(old, new) {
    static Yours := "[\n\x{200D}\x{FE0F}\x{10000}-\x{10FFFF}]+"
    changes := [], from := 1, newFrom := 1
    Loop {
        at := RegExMatch(old, Yours, &gap, from), newAt := RegExMatch(new, Yours, &newGap, newFrom)
        same := at && newAt && gap[] == newGap[]
        for change in TextChanges(SubStr(old, from, same ? at - from : unset), SubStr(new, newFrom, same ? newAt - newFrom : unset)) {
            change.pos += from - 1
            changes.Push(change)
        }
        if !same
            return changes
        from := at + gap.Len, newFrom := newAt + newGap.Len
    }
}

; What to change in the old text to get the new one: a list of {pos, len, text}.
; The texts are compared word by word; after a difference, the nearest place
; where three words in a row (or all up to the end) are the same again counts as
; its end. Within the changed words only the changed letters remain.
TextChanges(old, new) {
    a := StrSplit(old, " "), b := StrSplit(new, " ")
    changes := [], i := 1, j := 1, pos := 1
    while (i <= a.Length || j <= b.Length) {
        if (i <= a.Length && j <= b.Length && a[i] == b[j]) {
            pos += StrLen(a[i]) + 1
            i++, j++
            continue
        }
        skipA := a.Length - i + 1, skipB := b.Length - j + 1       ; no such place: all the rest
        Loop Min(skipA + skipB, 40) {
            total := A_Index
            Loop total + 1 {
                x := A_Index - 1, y := total - x
                if (x <= a.Length - i && y <= b.Length - j && SameWords(a, i + x, b, j + y)) {
                    skipA := x, skipB := y
                    break 2
                }
            }
        }
        ; Several words in a row: one by one, so that little is erased at a time, and a new
        ; word after a corrected one is a change of its own (see MovedPlace).
        if (skipA && skipB)
            skipA := 1, skipB := 1
        oldPart := JoinWords(a, i, skipA), newPart := JoinWords(b, j, skipB)
        ; Whole words are added or removed together with a space next to them.
        if (skipA = 0 || skipB = 0) {
            if (i + skipA <= a.Length)
                oldPart .= skipA ? " " : "", newPart .= skipB ? " " : ""
            else if (pos > 1) {
                pos--
                oldPart := (skipA ? " " : "") oldPart, newPart := (skipB ? " " : "") newPart
            }
        }
        start := SamePrefix(oldPart, newPart), end := 0
        while (end < Min(StrLen(oldPart), StrLen(newPart)) - start && SubStr(oldPart, -end - 1, 1) == SubStr(newPart, -end - 1, 1))
            end++
        changes.Push({pos: pos + start, len: StrLen(oldPart) - start - end, text: SubStr(newPart, start + 1, StrLen(newPart) - start - end)})
        i += skipA, j += skipB, pos := 1
        Loop i - 1
            pos += StrLen(a[A_Index]) + 1
    }
    return changes
}

SameWords(a, i, b, j) {
    Loop 3 {
        if (i > a.Length || j > b.Length)
            return i > a.Length && j > b.Length
        if !(a[i] == b[j])
            return false
        i++, j++
    }
    return true
}

JoinWords(words, first, count) {
    text := ""
    Loop count
        text .= (A_Index > 1 ? " " : "") words[first + A_Index - 1]
    return text
}

SamePrefix(a, b) {
    n := Min(StrLen(a), StrLen(b))
    Loop n
        if (SubStr(a, A_Index, 1) !== SubStr(b, A_Index, 1)) {
            n := A_Index - 1
            break
        }
    return n && (Ord(SubStr(a, n, 1)) >> 10) = 0x36 ? n - 1 : n      ; not between the two halves of an emoji
}

; ---- the final text, Escape

; Puts the final text in; false if the field with our words does not have the
; cursor. Then it stays in Claude Code, and it goes in as soon as you are back
; there. In a program whose field cannot be read it goes to where the cursor is, in
; the window of the start.
InsertFinal(text) {
    global PendingText
    WaitModifiersReleased()
    wasCritical := A_IsCritical
    Critical
    start := A_TickCount, done := false        ; the program can tell the last words a moment later
    Loop {
        away := LiveTyped = "" && WinExist("A") != TargetHwnd
        if (away || Cancelled || (done := PutWords(text, &obstacle)))
            break
        Sleep 20
    } until (A_TickCount - start > 1000 && obstacle != "you are typing" || LiveTyped = "" && !ReadField(&unread))
    Critical wasCritical
    Sleep -1                                   ; an Escape pressed meanwhile gets through now
    if done
        return true
    if (away || Cancelled)
        return false
    LogEvent("the final text cannot go into the field: " obstacle)
    if (LiveTyped = "")
        return PasteText(text)
    PendingText := text
    InstallKeybdHook true       ; it tells whether you are typing, also after the recording
    SetTimer FinishPending, 200
    return false
}

; Checked until the field with our words has the cursor again; a new recording
; forgets it.
FinishPending() {
    global PendingText
    if (PendingText != "" && !Recording && !Busy) {
        if !PutWords(PendingText, &obstacle)
            return
        LogEvent("the final text is in now, field check: " FieldCheck(PendingText))
        PendingText := ""
    }
    SetTimer FinishPending, 0
    InstallKeybdHook false      ; while recording it stays on for Escape
}

; For the log: whether the field now holds the text that was put in, line breaks not
; counted. N is the length of the final text, the same as in the line of the hook
; "captured N chars".
FieldCheck(text) {
    if !OurField
        return "the field cannot be read"
    start := A_TickCount        ; the program shows what it was sent a moment later
    while (!(same := (now := ReadField(&obstacle)) && Letters(now.text) == Letters(OurField.written)) && A_TickCount - start < 1000)
        Sleep 20
    own := StrLen(OurField.part) - StrLen(text)
    return (same ? "exact, " : "DIFFERENT, ") StrLen(text) " chars" (own || OurField.part !== text ? " and your own changes" : "")
}

; Escape: our words are taken out, the user's own letters stay, and what was selected
; before the first word comes back.
EraseTyped() {
    global LiveTyped
    if !OurField
        return
    replaced := OurField.replaced
    ; First the cursor moves: so taking the words out is a step apart from the last words
    ; coming in, and one Ctrl+Z brings all back, with the cursor at the end.
    start := A_TickCount
    while (!((now := ReadField(&obstacle)) && now.text == OurField.written) && A_TickCount - start < 300)
        Sleep 10        ; the program tells the last words a moment later
    if (now && now.text == OurField.written)
        MoveCursorAndBack(now, OurField.written, StrLen(OurField.before OurField.part))
    start := A_TickCount
    while (!PutWords(replaced, &obstacle) && A_TickCount - start < 1000)
        Sleep 20
    LiveTyped := ""
}

; How the words of this recording go in, and why.
LogWay(way) {
    global CorrectionWay
    if (way != CorrectionWay)
        LogEvent("words go in " way)
    CorrectionWay := way
}

; ---- reading

; The field with the cursor, 0 and why not if it cannot be read and written:
;   text    its text; exact: it is told letter for letter and is all the field has, so
;           it can be written back; why: why not
;   element, field (its IUIAutomationTextPattern, 0 if none), lines (what is in it)
ReadField(&obstacle) {
    obstacle := ""
    now := {text: "", exact: true, why: "", field: 0, lines: [], isBrowser: false, isCodeMirror: false}
    try {
        now.element := FocusedElement()
        ComCall(21, now.element, "int*", &type := 0)            ; CurrentControlType
        value := ComValue(13, 0), field := ComValue(13, 0)
        ComCall(16, now.element, "int", 10002, "ptr*", value)   ; GetCurrentPattern(ValuePattern)
        ComCall(16, now.element, "int", 10014, "ptr*", field)   ; GetCurrentPattern(TextPattern)
        readOnly := 0
        if value.Ptr
            ComCall(5, value, "int*", &readOnly)                ; CurrentIsReadOnly
        ; An Edit, or a Document that takes a text (a field of several lines in Windows
        ; programs); the page of a browser is a Document, too, but a read-only one.
        if !(type = 50004 && (value.Ptr || field.Ptr) || type = 50030 && value.Ptr) || readOnly {
            obstacle := "no field that can be read and written"
            return 0
        }
        now.field := field.Ptr ? field : 0
        now.element := WithContents(now.element)                ; only of a field: a whole page would take long
        now.isBrowser := CachedText(now.element, 30024) = "Chrome"      ; FrameworkId, also of Electron programs
        if now.isBrowser                                        ; in other programs these are scroll bars
            now.lines := CachedChildren(now.element)
        now.isCodeMirror := InStr(CachedText(now.element, 30012), "cm-content") > 0
        if now.isCodeMirror
            now.text := EditorText(now)
        else if now.lines.Length
            now.text := PlainLines(now)
        else
            now.why := "a plain field, its Ctrl+Z would be lost"
        if InStr(now.text, Chr(0xFFFC))                         ; an emoji of Telegram, a picture
            now.why := "a picture in the text"
        if (OurField ? OurField.typed : Corrections = "words")      ; typing needs the text only as the program tells it
            now.why := "chosen in the menu, or the field did not take the whole text"
        now.exact := now.why = ""
        if (!now.exact && now.field) {
            now.text := FieldText(now.field)
            if (value.Ptr && !now.lines.Length) {               ; an empty field tells its hint as its text
                ComCall(4, value, "ptr*", &bstr := 0)           ; CurrentValue
                if (TakeString(bstr) = "")
                    now.text := ""
            }
        }
        return now
    } catch as e
        obstacle := "the field cannot be read: " e.Message
    return 0
}

; The text of an editor other than CodeMirror: one paragraph with nothing but text in
; it. Bold, a link, code, a list or a quotation is an element of its own inside, and it
; would be lost; several paragraphs would become one with line breaks.
PlainLines(now) {
    ComCall(53, now.lines[1], "int*", &type := 0)
    isParagraph := type = 50026                                 ; Group
    parts := isParagraph ? CachedChildren(now.lines[1]) : now.lines
    if !isParagraph
        now.why := "a plain field, its Ctrl+Z would be lost"
    else if (now.lines.Length > 1)
        now.why := "several paragraphs"
    text := ""
    for part in parts {
        ComCall(53, part, "int*", &type)
        if (type != 50020 || CachedChildren(part).Length)
            now.why := "more than plain text in the field"
        text .= CachedText(part, 30005)
    }
    if !IsUniform(now.field)
        now.why := "more than plain text in the field"
    return text = "`n" ? "" : text                              ; an empty paragraph has a line break in it
}

; Whether all the text looks the same: font, size, weight, italic, underline, strikethrough.
IsUniform(field) {
    whole := ComValue(13, 0)
    ComCall(7, field, "ptr*", whole)                            ; DocumentRange
    for attribute in [40005, 40006, 40007, 40014, 40030, 40026] {
        value := Buffer(24, 0)
        ComCall(9, whole, "int", attribute, "ptr", value)       ; GetAttributeValue
        type := NumGet(value, 0, "ushort")
        DllCall("oleaut32\VariantClear", "ptr", value)
        if (type = 13)          ; "mixed"
            return false
    }
    return true
}

; The text of the CodeMirror editor (OpenChamber): each line is an element of its own,
; with pieces of text and chips in it. Its value is not enough: Chromium drops one
; of several empty lines, and a file chip reads as its label.
EditorText(now) {
    text := ""
    if !(now.lines.Length && AllLinesDrawn(now.element, now.lines)) {
        now.why := "a long text, only a part of it is drawn"
        return ""
    }
    for line in now.lines {
        text .= A_Index > 1 ? "`n" : ""
        for piece in LinePieces(line)
            text .= piece.text
    }
    if InStr(text, Chr(1))
        now.why := "a chip that does not tell the text behind it"
    return text
}

; The pieces of a line: what is shown and the text behind it.
LinePieces(line) {
    pieces := []
    for part in CachedChildren(line) {
        shown := StrReplace(CachedText(part, 30005), "`n")      ; an empty line has a line break in it
        ComCall(53, part, "int*", &type := 0)
        if (type = 50020)                                       ; Text
            pieces.Push({shown: shown, text: shown})
        else {
            for label in CachedChildren(part)
                shown .= CachedText(label, 30005)
            pieces.Push({shown: shown, text: ChipText(shown, StrSplit(CachedText(part, 30013) "`n", "`n")[1])})
        }
    }
    return pieces
}

; The text behind a chip of OpenChamber, from its label and the tooltip, which has the
; full name: @src/plan.md, $skill, #snippet, [name.md](C:/path/name.md). An attached file
; and a link to an issue or to a chat have the same in both. A picture is told by its
; name: [image-1.png]. For the others the text is not known: Chr(1).
ChipText(label, tip) {
    if (tip == label)
        return RegExMatch(label, "i)^[^\[\]]+\.(png|jpe?g|gif|webp|bmp|svg|avif|heic|heif|tiff?)$") ? "[" label "]" : Chr(1)
    if (RegExMatch(tip, "^@\S+$") && InStr(tip, label) || tip == "$" label || tip == "#" label)
        return tip
    if (RegExMatch(tip, "^(/|[A-Za-z]:/)") && SubStr(tip, -StrLen(label) - 1) == "/" label)
        return "[" label "](" (InStr(tip, " ") ? "<" tip ">" : tip) ")"
    return Chr(1)
}

; CodeMirror draws only the lines near the visible ones and leaves an empty space for
; the others, of which nothing is told: the text just seems to be shorter. With
; all lines drawn they follow each other, and the field ends as far below the last
; one as it begins above the first. A field that is no higher than the area it
; scrolls in is visible as a whole, and then all of it is drawn (a short text in a
; tall field).
AllLinesDrawn(element, lines) {
    CachedPlace(element, &fieldTop, &fieldBottom)
    CachedPlace(lines[1], &firstTop, &bottom)
    for line in lines {
        CachedPlace(line, &top, &nextBottom)
        if (top - bottom > 3)       ; the places are rounded
            return false
        bottom := nextBottom
    }
    ; Less than a line above the first one: with the cursor in the middle of a long text as
    ; much can be missing above as below.
    if (firstTop - fieldTop < 15 && Abs((firstTop - fieldTop) - (fieldBottom - bottom)) <= 3)
        return true
    area := ComValue(13, 0), rect := Buffer(16)
    ComCall(3, RawWalker(), "ptr", element, "ptr*", area)       ; GetParentElement
    ComCall(43, area, "ptr", rect)                              ; CurrentBoundingRectangle
    return fieldBottom - fieldTop <= NumGet(rect, 12, "int") - NumGet(rect, 4, "int")
}

; How many letters of the text stand before the selection and up to its end (the
; same number for a mere cursor). In CodeMirror the line is told by the element the
; place is in: empty lines look alike in the texts.
CursorPlace(now, &from, &to) {
    from := to := StrLen(now.text)
    if !(now.field && (selection := FieldSelection(now.field)))
        return
    from := LettersBefore(now, selection, 0), to := LettersBefore(now, selection, 1)
}

LettersBefore(now, range, whichEnd) {
    place := ComValue(13, 0)
    ComCall(3, range, "ptr*", place)                            ; Clone
    ComCall(15, place, "int", 1 - whichEnd, "ptr", range, "int", whichEnd)      ; MoveEndpointByRange: both ends there
    if !(now.isCodeMirror && now.exact)
        return Min(StrLen(now.text), StrLen(TextBefore(now.field, place)))
    element := ComValue(13, 0)
    ComCall(11, place, "ptr*", element)                         ; GetEnclosingElement
    count := 0
    for line in now.lines {
        if IsInside(element, line) {
            start := ComValue(13, 0)
            ComCall(4, now.field, "ptr", line, "ptr*", start)   ; RangeFromChild
            ComCall(15, start, "int", 1, "ptr", place, "int", 0)
            shown := StrLen(StrReplace(RangeText(start), "`n"))
            for piece in LinePieces(line) {
                if (shown < StrLen(piece.shown))
                    return count + (piece.shown == piece.text ? shown : 0)
                count += StrLen(piece.text), shown -= StrLen(piece.shown)
            }
            return count
        }
        for piece in LinePieces(line)
            count += StrLen(piece.text)
        count++
    }
    return StrLen(now.text)
}

; Whether the element is the line or a part of it.
IsInside(element, line) {
    Loop 5 {
        ComCall(3, Automation(), "ptr", element, "ptr", line, "int*", &same := 0)   ; CompareElements
        if same
            return true
        parent := ComValue(13, 0)
        ComCall(3, RawWalker(), "ptr", element, "ptr*", parent)     ; GetParentElement
        if !parent.Ptr
            return false
        element := parent
    }
    return false
}

; The element with the cursor.
FocusedElement() {
    element := ComValue(13, 0)
    ComCall(8, Automation(), "ptr*", element)                   ; GetFocusedElement
    return element
}

; The element together with everything in it, read in one go (names, types, classes, places).
WithContents(element) {
    full := ComValue(13, 0)
    ComCall(9, element, "ptr", ContentsRequest(), "ptr*", full) ; BuildUpdatedCache
    return full
}

; UI Automation. By default its commands to a field also move the focus there, and with
; it the window comes to the front; that is switched off.
Automation() {
    static automation := 0
    if !automation {
        automation := ComObject("{E22AD333-B25F-460C-83D0-0581107395C9}", "{34723AFF-0C9D-49D0-9896-7AB52DF8CD8A}")    ; CUIAutomation8, IUIAutomation2
        ComCall(59, automation, "int", 0)                       ; AutoSetFocus
    }
    return automation
}

ContentsRequest() {
    request := ComValue(13, 0)
    ComCall(20, Automation(), "ptr*", request)                  ; CreateCacheRequest
    for property in [30001, 30003, 30005, 30012, 30013, 30024]  ; BoundingRectangle, ControlType, Name, ClassName, HelpText, FrameworkId
        ComCall(3, request, "int", property)                    ; AddProperty
    ComCall(7, request, "int", 7)                               ; TreeScope: the element and all in it
    everything := ComValue(13, 0)
    ComCall(17, Automation(), "ptr*", everything)               ; RawViewCondition
    ComCall(9, request, "ptr", everything)                      ; TreeFilter
    return request
}

CachedChildren(element) {
    list := [], children := ComValue(13, 0)
    ComCall(19, element, "ptr*", children)                      ; GetCachedChildren
    if !children.Ptr
        return list
    ComCall(3, children, "int*", &count := 0)
    Loop count {
        child := ComValue(13, 0)
        ComCall(4, children, "int", A_Index - 1, "ptr*", child)
        list.Push(child)
    }
    return list
}

; A property of the element read in one go: Name 30005, ClassName 30012, HelpText
; 30013 (the tooltip), FrameworkId 30024.
CachedText(element, property) {
    value := Buffer(24, 0)
    ComCall(12, element, "int", property, "ptr", value)         ; GetCachedPropertyValue
    text := NumGet(value, 0, "ushort") = 8 && NumGet(value, 8, "ptr") ? StrGet(NumGet(value, 8, "ptr"), "UTF-16") : ""
    DllCall("oleaut32\VariantClear", "ptr", value)
    return text
}

CachedPlace(element, &top, &bottom) {
    rect := Buffer(16)
    ComCall(75, element, "ptr", rect)                           ; CachedBoundingRectangle
    top := NumGet(rect, 4, "int"), bottom := NumGet(rect, 12, "int")
}

RawWalker() {
    walker := ComValue(13, 0)
    ComCall(16, Automation(), "ptr*", walker)                   ; RawViewWalker
    return walker
}

; The text of a BSTR a program returned; frees it.
TakeString(bstr) {
    text := bstr ? StrGet(bstr, "UTF-16") : ""
    DllCall("oleaut32\SysFreeString", "ptr", bstr)
    return text
}

FieldText(field) {
    whole := ComValue(13, 0)
    ComCall(7, field, "ptr*", whole)                            ; DocumentRange
    return RangeText(whole)
}

; Moves the ends of the range so that it holds the given text, standing after the
; text "before". Programs count letters in their own way, and Chromium counts an
; empty line in one answer and not in another. So the place is told by the
; letters: after each move the texts before and in the range are read again and
; the ends corrected, until they fit. Only at the start of a line the number of
; line breaks before it does not count; if the range begins with one there, its
; start goes one further.
FitRange(field, range, before, text) {
    atLineStart := SubStr(before, -1) = "`n"
    Loop 60 {
        off := StrLen(PlaceText(TextBefore(field, range), atLineStart)) - StrLen(PlaceText(before, atLineStart))
        if (!off && atLineStart && SubStr(RangeText(range), 1, 1) = "`n")
            off := -1
        if !off
            break
        off := Min(off, 1)      ; too far: back letter by letter, so as not to jump over the place again
        ComCall(14, range, "int", 0, "int", 0, "int", -off, "ptr*", &moved := 0)    ; MoveEndpointByUnit(start, character)
    }
    Loop 60 {
        now := RangeText(range), off := StrLen(now) - StrLen(text)
        if !off
            break
        if (off > 0)            ; back by signs: an emoji of several letters is one step
            RegExReplace(SubStr(now, StrLen(text) + 1), "s)\X", , &off)
        if (A_Index > 1)
            off := Min(off, 1)
        ComCall(14, range, "int", 1, "int", 0, "int", -off, "ptr*", &moved := 0)    ; and the end
    }
    return RangeText(range) == text && PlaceText(TextBefore(field, range), atLineStart) == PlaceText(before, atLineStart) ? range : 0
}

PlaceText(before, atLineStart) {
    return atLineStart ? RTrim(before, "`n") : before
}

RangeText(range) {
    ComCall(12, range, "int", -1, "ptr*", &bstr := 0)           ; GetText
    text := bstr ? StrGet(bstr, "UTF-16") : ""
    DllCall("oleaut32\SysFreeString", "ptr", bstr)
    return StrReplace(text, "`r")
}

; The selection of the field, 0 if it has none.
FieldSelection(field) {
    ranges := ComValue(13, 0)
    ComCall(5, field, "ptr*", ranges)                           ; GetSelection
    ComCall(3, ranges, "int*", &count := 0)
    if !count
        return 0
    range := ComValue(13, 0)
    ComCall(4, ranges, "int", 0, "ptr*", range)                 ; GetElement
    return range
}

; The text of the field from its beginning to the start of the range. Places in
; the field are told by this text, not by comparing the ranges: for Chromium the
; cursor after a typed letter and the end of that letter are different places.
TextBefore(field, range) {
    before := ComValue(13, 0)
    ComCall(7, field, "ptr*", before)                           ; DocumentRange
    ComCall(15, before, "int", 1, "ptr", range, "int", 0)       ; MoveEndpointByRange: its end to the start of the range
    return RangeText(before)
}

; Selects the range and waits until the program has done so: it answers a
; moment later, and keys sent before that would go to the old place.
SelectInField(field, range) {
    try {
        text := RangeText(range), before := TextBefore(field, range)
        atLineStart := SubStr(before, -1) = "`n"        ; see FitRange
        ComCall(16, range)                                      ; Select
        start := A_TickCount
        while (A_TickCount - start < 500) {
            if ((now := FieldSelection(field)) && LTrim(RangeText(now), "`n") == text && PlaceText(TextBefore(field, now), atLineStart) == PlaceText(before, atLineStart))
                return true
            Sleep 0         ; the next question to the program takes a moment itself; Sleep 1 is 15 ms
        }
    }
    return false
}

; The place right after the range. If an empty line follows, Chromium takes the
; beginning of that line for the same place, and the cursor went there. So the
; place is taken from the piece of text the last letter is in, if that ends there.
EndOf(field, range) {
    end := ComValue(13, 0)
    ComCall(3, range, "ptr*", end)                              ; Clone
    ComCall(15, end, "int", 0, "ptr", range, "int", 1)          ; MoveEndpointByRange: its start to the end
    letter := ComValue(13, 0)
    ComCall(3, end, "ptr*", letter)
    ComCall(14, letter, "int", 0, "int", 0, "int", -1, "ptr*", &moved := 0)     ; MoveEndpointByUnit: one letter back
    ComCall(15, letter, "int", 1, "ptr", letter, "int", 0)
    try {
        element := ComValue(13, 0), piece := ComValue(13, 0)
        ComCall(11, letter, "ptr*", element)                    ; GetEnclosingElement
        ComCall(4, field, "ptr", element, "ptr*", piece)        ; RangeFromChild
        ComCall(15, piece, "int", 0, "ptr", piece, "int", 1)
        if (TextBefore(field, piece) == TextBefore(field, end))
            return piece
    }
    return end
}

; Second press (or the countdown reaching RecForceStopAt): stop, wait for the hook, paste.
; Every way a recording ends sets Busy until the text is pasted: a Ctrl+Space
; pressed meanwhile is ignored instead of starting a
; new recording on top (it would take over TargetHwnd and delete the hook file).
; The countdown and the self-stop paths run from the RecTick timer, which a
; hotkey can interrupt, so the per-hotkey thread limit does not cover them.
; Escape is caught until Busy ends, too: see OnCancelKey.
FinishDictation() {
    global Recording, Busy
    Recording := false
    Busy := true
    try {
        StopRecClock()
        SetIndicator("… process", "E0B050")
        if !ClaudeWindowAlive() {
            LogEvent("stop failed: Claude Code window is gone")
            DeliverText("", "No Claude")
            return
        }
        ; The words on screen right before the stop: the last ones said.
        WatchLiveWords()
        ; Only stop the recording if it is still running. If Claude Code already
        ; stopped by itself, a Space on an empty prompt would start a new recording.
        ; Stopped before the microphone came on: the start is still under way
        ; and would record with nobody waiting for the text, so it is cancelled.
        if MicInUse()
            SendToClaude("{Space}")
        else if !MicSeen {
            SendToClaude("{Escape}")
            LogEvent("stopped before the mic came on, Escape sent")
            SetIndicator("✕ ESC", "E0A040", 1500)
            return
        } else
            LogEvent("mic already off, Space not sent")
        DeliverText(WaitForTextOrEnter(6000, 6000), "No text")
    } finally {
        CatchCancelKey(false)
        Busy := false
    }
}

; The microphone went off on its own and no file has arrived yet.
ClaudeStoppedItself() {
    global Recording, Busy
    Recording := false
    Busy := true
    try {
        LogEvent("mic went off by itself")
        SetIndicator("… process", "E0B050")
        DeliverText(WaitForTextOrEnter(2500, 3000), "No speech")
    } finally {
        CatchCancelKey(false)
        Busy := false
    }
}

; Claude Code ended the recording and submitted without our second Space.
ClaudeSubmittedItself() {
    global Recording, Busy
    Recording := false
    Busy := true
    try {
        LogEvent("Claude Code submitted by itself")
        SetIndicator("… process", "E0B050")
        DeliverText(WaitForText(2000), "No text")
    } finally {
        CatchCancelKey(false)
        Busy := false
    }
}

; Claude Code auto-submits transcripts of 3+ words on the second Space. Shorter
; ones stay in the input, and so does the text of a recording that stopped by
; itself (since 2.1.332), so if nothing arrives we press Enter once and wait
; again (on an empty input Enter does nothing).
WaitForTextOrEnter(firstMs, secondMs) {
    text := WaitForText(firstMs)
    if (text = "") {
        LogEvent("no text after " firstMs // 1000 " s, sending Enter")
        SendToClaude("{Enter}")
        text := WaitForText(secondMs)
    }
    return text
}

; Pastes the text if there is any, otherwise shows the failure banner.
; Every way a recording ends comes here, except a cancel. If the final
; transcript never came, the words shown while recording are what recognition
; heard; without them the speech is lost. After an Escape meanwhile nothing is
; pasted; the text was waited for all the same, or it would turn up in the next recording.
DeliverText(text, errorLabel) {
    if Cancelled {
        LogEvent("thrown away: " StrLen(text) " chars, cancelled by Escape")
        return
    }
    if (text = "" && LiveText != "") {
        LogEvent("no final text, pasting the " StrLen(LiveText) " chars shown while recording")
        text := LiveText
    }
    if (text = "") {
        LogEvent("nothing to paste: " errorLabel)
        ; What Claude Code shows now (its voice status or error) and who holds
        ; the microphone: to tell silence from a recognition that did not answer.
        LogMicDiagnostics()
        ShowFailure(errorLabel)
        return
    }
    typedLive := StrLen(LiveTyped)
    inserted := InsertFinal(text)
    if Cancelled
        return
    if !inserted {
        LogEvent("not inserted: the " StrLen(text) " chars are in the Claude Code window")
        SetIndicator("in Claude", "E0B050", 4000)
        return
    }
    try title := WinGetTitle("A")
    catch
        title := "?"
    LogEvent("inserted " StrLen(text) " chars, typed live: " typedLive ", field check: " FieldCheck(text) ", now in " title)
    if !Cancelled
        SetIndicator("✓ pasted", "60C060", 1500)
}

; Ctrl+U: erases to the start of the line. Not Backspaces: the console takes about 150
; keys a second, so a long dictation would take seconds to erase.
WriteCtrlU(count := 1) {
    return WriteConsoleKey(0x55, 0x16, 0x15, 0x08, count)       ; U, LEFT_CTRL_PRESSED
}

; A key as a key-down and key-up record in the input buffer of the Claude Code
; console: its virtual code, scan code, character and state of the modifiers. The
; script has no console of its own, so it attaches to that one for the call and
; detaches again. count presses go in one write.
WriteConsoleKey(key, scanCode, character, modifiers := 0, count := 1) {
    ; A hotkey meanwhile could attach, too, and one of the two would fail.
    wasCritical := A_IsCritical
    Critical
    ok := false, written := 0
    if (ClaudePid && DllCall("AttachConsole", "uint", ClaudePid)) {
        input := DllCall("CreateFileW", "str", "CONIN$", "uint", 0xC0000000, "uint", 3, "ptr", 0, "uint", 3, "uint", 0, "ptr", 0, "ptr")
        if (input != -1) {      ; INVALID_HANDLE_VALUE
            ; Per press two INPUT_RECORDs of 20 bytes: EventType KEY_EVENT, then KEY_EVENT_RECORD.
            records := Buffer(40 * count, 0)
            Loop count * 2 {
                offset := (A_Index - 1) * 20
                NumPut("ushort", 1, records, offset)                    ; EventType = KEY_EVENT
                NumPut("int", Mod(A_Index, 2), records, offset + 4)     ; bKeyDown: down, up, down, up, ...
                NumPut("ushort", 1, records, offset + 8)                ; wRepeatCount
                NumPut("ushort", key, records, offset + 10)             ; wVirtualKeyCode
                NumPut("ushort", scanCode, records, offset + 12)        ; wVirtualScanCode
                NumPut("ushort", character, records, offset + 14)       ; UnicodeChar
                NumPut("uint", modifiers, records, offset + 16)         ; dwControlKeyState
            }
            ok := DllCall("WriteConsoleInputW", "ptr", input, "ptr", records, "uint", count * 2, "uint*", &written)
            DllCall("CloseHandle", "ptr", input)
        }
        DllCall("FreeConsole")
    }
    Critical wasCritical
    return ok && written = count * 2
}

; The last lineCount non-empty lines of the Claude Code console, from the
; bottom of its visible window up into the lines scrolled above it, attached
; the same way as WriteCtrlU. Empty if it cannot be read.
; The window shows about 30 lines; a long dictation makes the input box taller
; and the window scrolls, but the whole box stays in the console buffer.
; onlyInputBox: stop at the upper border of the input box. Above it are the
; earlier dictations, and reading them five times a second is wasted work.
ReadClaudeConsole(lineCount, onlyInputBox := false) {
    ; A hotkey meanwhile would call WriteCtrlU, whose AttachConsole fails
    ; while this script is still attached. Critical only for the read itself:
    ; left on, it holds back the Ctrl+Space presses made while the rest of the
    ; thread waits for the text, and they all run at once after it, instead of
    ; being ignored as presses during Busy are.
    wasCritical := A_IsCritical
    Critical
    lines := []
    borders := 0
    if !ClaudePid || !DllCall("AttachConsole", "uint", ClaudePid) {
        Critical wasCritical
        return lines
    }
    output := DllCall("CreateFileW", "str", "CONOUT$", "uint", 0xC0000000, "uint", 3, "ptr", 0, "uint", 3, "uint", 0, "ptr", 0, "ptr")
    if (output != -1) {   ; INVALID_HANDLE_VALUE
        ; CONSOLE_SCREEN_BUFFER_INFO: buffer width at 0, visible window
        ; (Left, Top, Right, Bottom) at 10.
        info := Buffer(22, 0)
        if DllCall("GetConsoleScreenBufferInfo", "ptr", output, "ptr", info) {
            width := NumGet(info, 0, "short")
            bottom := NumGet(info, 16, "short")
            row := Buffer(width * 2)
            y := bottom
            while (y >= 0 && lines.Length < lineCount) {
                read := 0
                ; The COORD {X 0, Y y} goes by value as one 32-bit number.
                DllCall("ReadConsoleOutputCharacterW", "ptr", output, "ptr", row, "uint", width, "uint", y << 16, "uint*", &read)
                text := RTrim(StrGet(row, read, "UTF-16"))
                if (text != "")
                    lines.InsertAt(1, text)
                if (SubStr(text, 1, 1) = "─" && ++borders = 2 && onlyInputBox)
                    break
                y--
            }
        }
        DllCall("CloseHandle", "ptr", output)
    }
    DllCall("FreeConsole")
    Critical wasCritical
    return lines
}

; Text in Claude Code's input box: the lines between its lower and upper
; border (lines of "─"), without the ">" prompt. A long text wraps over many
; lines, so the box is found from its lower border up, not by the ">" line,
; which can be far above the bottom. The prompt is drawn as ">" or "❯".
; An empty input shows a grey hint like Try "how do I log an error?", which
; counts as empty. "" if the input is empty or the window cannot be read.
; lineCount gets the number of screen lines the text takes; boxFound whether
; the input box was found at all, which tells an empty input from an unread one.
ClaudeInputText(&lineCount := 0, &boxFound := false) {
    ; In a test 600 words took 48 lines of the console's 120 columns, so 300
    ; lines hold a 10-minute dictation with room to spare.
    lines := ReadClaudeConsole(300, true)
    text := ""
    lineCount := 0
    insideBox := false
    Loop lines.Length {
        line := lines[lines.Length - A_Index + 1]
        if (SubStr(line, 1, 1) = "─") {
            if insideBox
                break           ; upper border
            insideBox := true   ; lower border; the status lines under it are skipped
            continue
        }
        if !insideBox
            continue
        isPromptLine := (SubStr(line, 1, 1) = ">" || SubStr(line, 1, 1) = "❯")
        if isPromptLine
            line := SubStr(line, 2)
        text := Trim(line, " `t" Chr(0xA0)) " " text   ; the prompt is followed by a no-break space
        lineCount++
        if isPromptLine
            break
    }
    boxFound := insideBox
    text := Trim(text)
    if (text = "" || RegExMatch(text, '^Try "[^"]*"$')) {
        lineCount := 0
        return ""
    }
    return text
}

; The microphone did not come on, or a recording gave no text: log every audio session on the microphones
; (whose it is and its state, 1 = recording) and the bottom of the Claude Code
; window, where its input line and voice status are.
LogMicDiagnostics() {
    sessions := ""
    for session in AudioCaptureSessions() {
        name := "?"
        try name := ProcessGetName(session.pid)
        sessions .= ", " name " pid " session.pid " state " session.state " peak " Round(session.peak, 3) " on " session.mic
    }
    LogEvent("microphone sessions (Claude Code pid " ClaudePid "): " (sessions != "" ? SubStr(sessions, 3) : "none"))
    lines := ReadClaudeConsole(10)
    if (lines.Length = 0)
        LogEvent("Claude Code window could not be read")
    for line in lines
        LogEvent("console: " line)
}

; Escape is caught above the chat you dictate into, by the keyboard hook ("$"), and
; swallowed: the chat would stop the model at it. Done as in gisper: the hook comes on
; with every recording and goes as soon as the text is in, and while it is there every
; bare Escape is ours. No condition (HotIf) in it: for that the hook asks the script at
; every press, and without an answer the Escape goes to the chat and leaves no trace.
; It works whatever window is active, see UserIsTyping for the one exception there was.
; Not without the hook either (RegisterHotKey): only one program can have a key that way.
; Ctrl+Shift+Escape and the like go through as usual.
CatchCancelKey(on) {
    Hotkey "$" HotkeyCancel, on ? "On" : "Off"
}

; While recording, Escape ends it. After the stop, while the text is still being
; collected and pasted, the words are taken out at once, and the text is thrown away
; when it comes (see DeliverText).
OnCancelKey() {
    global Cancelled, PendingText
    LogEvent("Escape caught while " (Recording ? "recording" : Busy ? "the text is collected" : "nothing is going on"))
    if Recording
        CancelDictation()
    else if Busy {
        Cancelled := true
        PendingText := ""
        SetIndicator("✕ ESC", "E0A040", 1500)
        EraseTyped()
    }
}

; Escape inside Claude Code aborts the recording: nothing is submitted,
; the hook does not run. Verified by hand on 2.1.257.
; Busy as in FinishDictation: taking the words out can last a second.
CancelDictation() {
    global Recording, Busy, Cancelled
    Recording := false
    Busy := true
    Cancelled := true
    try {
        StopRecClock()
        SendToClaude("{Escape}")
        SetIndicator("✕ ESC", "E0A040", 1500)       ; at once: taking the words out can last a second
        EraseTyped()
        LogEvent("cancelled by Escape")
    } finally {
        CatchCancelKey(false)
        Busy := false
    }
}

WaitForText(timeoutMs) {
    start := A_TickCount
    while (A_TickCount - start < timeoutMs) {
        if FileExist(OutFile) {
            Sleep 50
            text := FileRead(OutFile, "UTF-8")
            try FileDelete OutFile
            return Trim(text, " `t`r`n")
        }
        Sleep 100
    }
    return ""
}

; Puts the text in where the cursor is, in a program that does not tell its field: a
; terminal first of all. The letters go to the window with the cursor, in Windows
; Terminal that is the open tab. Each is let go of, too: a console takes two equal ones
; for one held down, and PowerShell makes three of them. A line break would run the
; command, so it becomes a space. False if the text did not go in. The clipboard is never
; touched: you may have something of your own there.
PasteText(text) {
    try {
        if !TakesLetters()
            throw Error("the cursor is not in a text")
        window := FocusedWindow()
        Loop Parse RegExReplace(text, "[\x00-\x1F\x7F]+", " ") {
            TellWindow(window, 0x102, Ord(A_LoopField), 1)              ; WM_CHAR
            if (Ord(A_LoopField) >> 10 != 0x36)                         ; not between the two halves of an emoji
                TellWindow(window, 0x101, 0xE7, 0xC0010001)             ; WM_KEYUP, VK_PACKET
        }
        return true
    } catch as e {
        LogEvent("the text did not go in: " e.Message)
        return false
    }
}

; Whether letters are taken as text where the cursor is: in a field that is not
; read-only, in a terminal (a Text, or a Document without a value) and in a window that
; tells nothing of what is in it. A page, a button or a list of files would take them
; for shortcuts.
TakesLetters() {
    try {
        element := FocusedElement(), value := ComValue(13, 0), readOnly := 0
        ComCall(21, element, "int*", &type := 0)                ; CurrentControlType
        ComCall(16, element, "int", 10002, "ptr*", value)       ; GetCurrentPattern(ValuePattern)
        if value.Ptr
            ComCall(5, value, "int*", &readOnly)                ; CurrentIsReadOnly
        isField := type = 50004 || type = 50030                 ; Edit, Document
        return isField && !readOnly || type = 50032 || type = 50033 || type = 50020     ; Window, Pane, Text
    }
    return true
}
