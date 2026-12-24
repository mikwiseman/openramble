; One step from the download to Ramble.
;
; Tauri's installer has four pages that ask nothing Ramble needs to know:
; Welcome, the folder, the list of files, Finish. Its passive mode (`/P`) shows
; only the progress and closes by itself, so whoever opens the installer by
; hand gets that mode, and Ramble opens at the end. `/S`, `/P`, `/D=` and
; `/UPDATE` on a command line work as before.

!define MUI_CUSTOMFUNCTION_GUIINIT OneStep

; 1 when a person opened the installer, not a script.
Var OneStep
; 1 when Ramble was not here before.
Var IsFirstInstall

; The one hook that stands where the template's own variables are known.
!macro NSIS_HOOK_PREFINISHPAGE
  Function OneStep
    ${If} $PassiveMode <> 1
    ${AndIf} $UpdateMode <> 1
      StrCpy $OneStep 1
      StrCpy $PassiveMode 1
      ; Passive mode alone uninstalls the same version first. An update goes
      ; over what is there.
      StrCpy $UpdateMode 1
      ReadRegStr $0 SHCTX "${UNINSTKEY}" "UninstallString"
      ${If} $0 == ""
        StrCpy $IsFirstInstall 1
      ${EndIf}
    ${EndIf}
  FunctionEnd
!macroend

; The pages are behind us. In passive mode a running Ramble would be closed
; without a question, in the middle of a dictation or a call.
!macro NSIS_HOOK_PREINSTALL
  ${If} $OneStep = 1
    StrCpy $PassiveMode 0
    ${If} $IsFirstInstall = 1
      StrCpy $UpdateMode 0
    ${EndIf}
  ${EndIf}
!macroend

; Finish had two ticks: a shortcut on the desktop, and open Ramble. A shortcut
; that somebody threw away does not come back with an update.
;
; The first window of a new installation can take seconds, while Windows gets
; its web view ready. The progress stays until it is there, or 20 seconds, so
; the screen is never empty between the two.
!macro NSIS_HOOK_POSTINSTALL
  ${If} $OneStep = 1
    Call CreateOrUpdateDesktopShortcut
    StrCpy $PassiveMode 1
    Call RunMainBinary
    StrCpy $R3 0
    ${For} $R1 1 200
      Sleep 100
      ; Ramble has more windows of that name, and only one that is seen.
      StrCpy $R2 0
      ${Do}
        FindWindow $R2 "" "Ramble" 0 $R2
        ${IfThen} $R2 = 0 ${|} ${ExitDo} ${|}
        System::Call "user32::IsWindowVisible(p R2) i .R3"
      ${LoopUntil} $R3 <> 0
      ${If} $R3 <> 0
        System::Call "user32::SetForegroundWindow(p R2)"
        ${ExitFor}
      ${EndIf}
    ${Next}
  ${EndIf}
!macroend
