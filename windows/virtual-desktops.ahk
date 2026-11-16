#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent
; Windows silently drops a low-level hook that misses LowLevelHooksTimeout, which a busy game can cause at normal priority
ProcessSetPriority "High"

vda := DllCall("LoadLibrary", "Str", A_ScriptDir "\VirtualDesktopAccessor.dll", "Ptr")
if !vda {
    MsgBox "Cannot load " A_ScriptDir "\VirtualDesktopAccessor.dll", "virtual-desktops", "Iconx"
    ExitApp 1
}
Proc(name) => DllCall("GetProcAddress", "Ptr", vda, "AStr", name, "Ptr")
desktopCount := Proc("GetDesktopCount")
currentDesktop := Proc("GetCurrentDesktopNumber")
goToDesktop := Proc("GoToDesktopNumber")
isOnDesktop := Proc("IsWindowOnDesktopNumber")
SetWinDelay -1

GoRelative(offset) {
    current := DllCall(currentDesktop, "Int")
    target := current + offset
    if (current < 0 || target < 0 || target >= DllCall(desktopCount, "Int"))
        return
    ; the virtual desktop API leaves focus on the previous desktop, github.com/Ciantic/VirtualDesktopAccessor/issues/77
    top := TopWindowOn(target)
    DllCall(goToDesktop, "Int", target, "Int")
    try WinActivate(top || "ahk_class Progman")
}

; picked before the switch, since right after it the target's windows are still cloaked behind the shell's transition window
TopWindowOn(desktop) {
    ; windows on other desktops are cloaked, which AutoHotkey counts as hidden
    DetectHiddenWindows true
    for hwnd in WinGetList() {
        try {
            if DllCall(isOnDesktop, "Ptr", hwnd, "Int", desktop, "Int") != 1 || !(WinGetStyle(hwnd) & 0x10000000) ; WS_VISIBLE
                continue
            if WinGetTitle(hwnd) = "" || WinGetMinMax(hwnd) = -1 || (WinGetExStyle(hwnd) & 0x08000080) ; WS_EX_TOOLWINDOW, WS_EX_NOACTIVATE
                continue
            return hwnd
        }
    }
    return 0
}

; a running game swallows Win further down the hook chain, so neither Windows nor AutoHotkey hotkeys see it held
down := Map()
Held(vks*) {
    for vk in vks
        if down.Get(vk, false)
            return true
    return false
}
KeyboardProc(nCode, wParam, lParam) {
    flags := NumGet(lParam, 8, "UInt")
    if (nCode >= 0 && !(flags & 0x10)) { ; LLKHF_INJECTED
        vk := NumGet(lParam, 0, "UInt")
        if ((vk = 0x25 || vk = 0x27) && Held(0x5B, 0x5C) && Held(0xA2, 0xA3) && !Held(0xA0, 0xA1, 0xA4, 0xA5)) {
            if !(flags & 0x80) ; LLKHF_UP
                SetTimer(GoRelative.Bind(vk = 0x25 ? -1 : 1), -1)
            return 1
        }
        down[vk] := !(flags & 0x80)
    }
    return DllCall("CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")
}

; the most recently installed hook runs first, and the new one goes in before the old one leaves so no key slips by
callback := CallbackCreate(KeyboardProc, "F", 3)
hook := 0
TakeFront(*) {
    global hook
    old := hook
    hook := DllCall("SetWindowsHookEx", "Int", 13, "Ptr", callback, "Ptr", DllCall("GetModuleHandle", "Ptr", 0, "Ptr"), "UInt", 0, "Ptr")
    if old
        DllCall("UnhookWindowsHookEx", "Ptr", old)
}
TakeFront()
; EVENT_SYSTEM_FOREGROUND, WINEVENT_OUTOFCONTEXT: a game may install its hook once its window comes forward
DllCall("SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0, "Ptr", CallbackCreate((*) => SetTimer(TakeFront, -1000), , 7), "UInt", 0, "UInt", 0, "UInt", 0, "Ptr")
; its own closure, since a one-shot SetTimer on TakeFront would replace this repeating timer
SetTimer () => TakeFront(), 30000

; Win+L locks with Win down, and its key-up lands on the secure desktop where no hook sees it
DllCall("Wtsapi32\WTSRegisterSessionNotification", "Ptr", A_ScriptHwnd, "UInt", 0)
OnMessage 0x2B1, (wParam, *) => (wParam = 8 ? down.Clear() : "") ; WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK
