#Requires AutoHotkey v2.0
#SingleInstance Force
#UseHook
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

GoRelative(offset) {
    current := DllCall(currentDesktop, "Int")
    target := current + offset
    if (current >= 0 && target >= 0 && target < DllCall(desktopCount, "Int"))
        DllCall(goToDesktop, "Int", target, "Int")
}

; games swallow the Win key in their own low-level hook, and the most recently installed hook runs first
RetakeHook(*) {
    ; a reinstall mid-chord would lose the Win key the game kept from the system key state
    if GetKeyState("LWin") || GetKeyState("RWin")
        return SetTimer(RetakeHook, -1000)
    InstallKeybdHook(true, true)
}
; EVENT_SYSTEM_FOREGROUND, WINEVENT_OUTOFCONTEXT
DllCall("SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0, "Ptr", CallbackCreate((*) => SetTimer(RetakeHook, -1000), , 7), "UInt", 0, "UInt", 0, "UInt", 0, "Ptr")
; its own closure, since a one-shot SetTimer on RetakeHook would replace this repeating timer
SetTimer () => RetakeHook(), 30000

#^Left::GoRelative(-1)
#^Right::GoRelative(1)
