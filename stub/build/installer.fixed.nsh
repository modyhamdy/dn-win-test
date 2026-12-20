; Digital Nerve installer extras.
; - Installs per machine (Program Files). Stays visible in Add/Remove Programs.
; - Pharmacy data lives in C:\ProgramData\DigitalNerve\data (apart from the program). Uninstall never deletes it.
; - Uninstall asks for the pharmacy owner's password (the app checks it: Digital Nerve.exe --uninstall-auth).
; Upgrade over an older version: the old uninstaller (which we cannot change) would ask for the owner password. Park the
; password file for the duration of the install so an upgrade never prompts; it is put back in customInstall (and by the app if the install is aborted).
;
; SCR-311 (measured on real Windows, gates run 50616020911): installing a new version over an existing one
; deleted every file in the program folder that the installer had not written - a marker placed before the
; upgrade disappeared. Cause: electron-builder upgrades by running the OLD uninstaller, and that uninstaller
; renames everything under $INSTDIR into its own plugin folder and then deletes $INSTDIR
; (un.atomicRMDir + RMDir /r $INSTDIR).
; Fix: copy the program folder into a fixed folder before that uninstaller runs (customInit), then after the
; new files are written (customInstall) put back only the paths the new install did not write. Nothing is
; deleted by name and nothing this version ships is overwritten by an old copy. The saved copy is deleted
; only after a check that nothing is left to put back.
; the two variables below are used by customInit/customInstall only. The uninstaller is compiled from the same
; include with BUILD_UNINSTALLER defined and no installer macro inserted, and electron-builder builds NSIS with
; warnings as errors (warning 6001 = a declared variable that is never used), so declare them for the installer only.
!include "FileFunc.nsh"
!ifndef BUILD_UNINSTALLER
Var dnKeepDir
Var dnKeepOk
Var dnKeepNeed
Var dnKeepWhy
Var dnKeepHint
Var dnKeepFreeMB
Var dnKeepSizeKB
!endif
!macro customInit
  ReadEnvStr $1 "ProgramData"
  StrCmp $1 "" 0 +2
    StrCpy $1 "C:\ProgramData"
  IfFileExists "$1\DigitalNerve\data\uninstall-auth.json" 0 dnua_done
    Delete "$1\DigitalNerve\data\uninstall-auth.json.upg"
    Rename "$1\DigitalNerve\data\uninstall-auth.json" "$1\DigitalNerve\data\uninstall-auth.json.upg"
  dnua_done:
  ; An in-app update applied seconds before the installer runs leaves an armed update: apply.cmd/rollback.cmd and an
  ; "applied but unconfirmed" state.json. The app then restarts itself a few seconds into the install, and a silent
  ; installer that finds a live app quits with exit code 2 before it writes the registry (seen in the field: Setup over
  ; an install updated minutes earlier, exit 2, Add/Remove still on the old version, a retry a minute later works).
  ; Disarm that state and the staged file here, before the installer's own "is it running" check, and keep the app down.
  IfFileExists "$1\DigitalNerve\data\update\*.*" 0 dnup_done
    Delete "$1\DigitalNerve\data\update\apply.cmd"
    Delete "$1\DigitalNerve\data\update\rollback.cmd"
    Delete "$1\DigitalNerve\data\update\pending.json"
    Delete "$1\DigitalNerve\data\update\state.json"
    Delete "$1\DigitalNerve\data\update\applied.flag"
    Delete "$1\DigitalNerve\data\update\failed.flag"
    Delete "$1\DigitalNerve\data\update\app-*.asar"
    Delete "$PROGRAMFILES64\Digital Nerve\resources\app.asar.bak"
  dnup_done:
  ; close any running Digital Nerve (every session, with its helper processes) BEFORE the installer's own "is it running" check,
  ; so a hidden or other-session process can never block an upgrade with "cannot be closed".
  nsExec::Exec 'taskkill /F /T /IM "${APP_EXECUTABLE_FILENAME}"'
  Sleep 1500
  ; the app may have been restarted by a helper that was already running; kill again so the files are free
  nsExec::Exec 'taskkill /F /T /IM "${APP_EXECUTABLE_FILENAME}"'
  Sleep 1000
  ; SCR-311 - keep everything in the program folder that this build does not own, before the old uninstaller
  ; wipes the folder. Fixed folder, not the installer's temp folder: an upgrade that is cancelled, crashes or
  ; loses power keeps the copy until the next run puts it back.
  StrCpy $dnKeepOk "0"
  StrCpy $dnKeepNeed "0"
  StrCpy $dnKeepWhy ""
  StrCpy $dnKeepHint ""
  ReadEnvStr $dnKeepDir "ProgramData"
  StrCmp $dnKeepDir "" 0 +2
    StrCpy $dnKeepDir "C:\ProgramData"
  StrCpy $dnKeepDir "$dnKeepDir\DigitalNerve\upgrade-backup"
  IfFileExists "$INSTDIR\${APP_EXECUTABLE_FILENAME}" 0 dnkeep_saved
    StrCpy $dnKeepNeed "1"
    ; free space first, so a full disk is named instead of showing up as a copy failure
    StrCpy $dnKeepFreeMB "0"
    StrCpy $dnKeepSizeKB "0"
    ${DriveSpace} "$INSTDIR" "/D=F /S=M" $dnKeepFreeMB
    ${GetSize} "$INSTDIR" "/S=0K" $dnKeepSizeKB $R1 $R2
    IntOp $R3 $dnKeepSizeKB / 1024
    IntOp $R4 $R3 * 13
    IntOp $R4 $R4 / 10
    IntCmp $dnKeepFreeMB $R4 dnkeep_space_ok dnkeep_space_low dnkeep_space_ok
    dnkeep_space_low:
      StrCpy $dnKeepWhy "المساحة على القرص مش كافية (المطلوب حوالي $R4 ميجا، المتاح $dnKeepFreeMB ميجا)"
      StrCpy $dnKeepHint "فرّغ مساحة على قرص C وبعدها أعد المحاولة."
      Goto dnkeep_saved
    dnkeep_space_ok:
    CreateDirectory "$dnKeepDir"
    IfFileExists "$dnKeepDir\*.*" 0 dnkeep_fresh
      ; a previous upgrade did not finish: put its files back before taking a new copy
      nsExec::ExecToLog '"$SYSDIR\robocopy.exe" "$dnKeepDir" "$INSTDIR" /E /XC /XN /XO /R:1 /W:1 /NFL /NDL /NJH /NJS /NP'
      RMDir /r "$dnKeepDir"
      CreateDirectory "$dnKeepDir"
    dnkeep_fresh:
    nsExec::ExecToLog '"$SYSDIR\robocopy.exe" "$INSTDIR" "$dnKeepDir" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP'
    ; same copy in list mode: exit 0 means nothing is left to copy, so the saved copy is complete
    nsExec::ExecToLog '"$SYSDIR\robocopy.exe" "$INSTDIR" "$dnKeepDir" /E /L /R:0 /W:0 /NFL /NDL /NJH /NJS /NP'
    Pop $R0
    StrCmp $R0 "0" 0 dnkeep_copy_failed
      StrCpy $dnKeepOk "1"
      Goto dnkeep_saved
    dnkeep_copy_failed:
      StrCpy $dnKeepWhy "تعذّر نسخ ملفات من مجلد البرنامج (صلاحية أو ملف مقفول)"
      StrCpy $dnKeepHint "اقفل البرنامج وكل نوافذه، أو شغّل المثبت كمسؤول، وبعدها أعد المحاولة."
  dnkeep_saved:
  ; no saved copy and a previous install exists = the upgrade would wipe the folder. Stop instead.
  StrCmp $dnKeepNeed "1" 0 dnkeep_gate_done
  StrCmp $dnKeepOk "1" dnkeep_gate_done
    MessageBox MB_OK|MB_ICONSTOP|MB_SETFOREGROUND "لم يبدأ التحديث.$\r$\n$\r$\nقبل استبدال ملفات البرنامج كان لازم نأخذ نسخة من مجلد البرنامج، ومقدرناش. لو كملنا، التحديث هيمسح أي ملف في مجلد البرنامج مش من ملفات البرنامج نفسها.$\r$\n$\r$\nالسبب: $dnKeepWhy.$\r$\n$\r$\nأي نسخة جزئية محفوظة في:$\r$\n$dnKeepDir$\r$\n(متتمسحش)$\r$\n$\r$\n$dnKeepHint" /SD IDOK
    SetErrorLevel 1
    Quit
  dnkeep_gate_done:
!macroend
!macro customInstall
  ReadEnvStr $1 "ProgramData"
  StrCmp $1 "" 0 +2
    StrCpy $1 "C:\ProgramData"
  CreateDirectory "$1\DigitalNerve"
  IfFileExists "$1\DigitalNerve\data\uninstall-auth.json.upg" 0 +3
    Delete "$1\DigitalNerve\data\uninstall-auth.json"
    Rename "$1\DigitalNerve\data\uninstall-auth.json.upg" "$1\DigitalNerve\data\uninstall-auth.json"
  CreateDirectory "$1\DigitalNerve\data"
  CreateDirectory "$1\DigitalNerve\repair"
  nsExec::Exec 'icacls "$1\DigitalNerve" /grant "*S-1-5-32-545:(OI)(CI)M" /T /C /Q'
  ; Network mode (several PCs, one pharmacy): optional Windows Firewall rule, only with the user's consent. Silent installs never add it.
  IfSilent dnfw_done
  MessageBox MB_YESNO|MB_ICONQUESTION "هل تريد السماح لأجهزة الصيدلية الأخرى بالاتصال بهذا الجهاز عبر الشبكة المحلية (وضع الأجهزة المتعددة)؟$\r$\n$\r$\nاختر نعم فقط لو هذا هو الجهاز الرئيسي. يمكنك تركه (لا) وتفعيله لاحقاً من إعدادات ويندوز." IDNO dnfw_done
  nsExec::Exec 'netsh advfirewall firewall delete rule name="Digital Nerve LAN TCP"'
  nsExec::Exec 'netsh advfirewall firewall delete rule name="Digital Nerve LAN UDP"'
  nsExec::Exec 'netsh advfirewall firewall add rule name="Digital Nerve LAN TCP" dir=in action=allow protocol=TCP localport=8799 profile=private,domain'
  nsExec::Exec 'netsh advfirewall firewall add rule name="Digital Nerve LAN UDP" dir=in action=allow protocol=UDP localport=8798 profile=private,domain'
  dnfw_done:
  ; SCR-311 - put back what the upgrade took: every path from the saved copy that the new install did not
  ; write. /XC /XN /XO leave anything the installer just wrote untouched (same, newer or changed), so only
  ; paths that no longer exist in $INSTDIR come back.
  StrCmp $dnKeepOk "1" 0 dnkeep_restored
    nsExec::ExecToLog '"$SYSDIR\robocopy.exe" "$dnKeepDir" "$INSTDIR" /E /XC /XN /XO /R:1 /W:1 /NFL /NDL /NJH /NJS /NP'
    ; check, do not assume: list mode again - exit 0 means nothing is left to put back
    nsExec::ExecToLog '"$SYSDIR\robocopy.exe" "$dnKeepDir" "$INSTDIR" /E /XC /XN /XO /L /R:0 /W:0 /NFL /NDL /NJH /NJS /NP'
    Pop $R0
    StrCmp $R0 "0" 0 dnkeep_incomplete
      RMDir /r "$dnKeepDir"
      Goto dnkeep_restored
    dnkeep_incomplete:
      MessageBox MB_OK|MB_ICONSTOP|MB_SETFOREGROUND "لم تكتمل إعادة ملفات كانت موجودة في مجلد البرنامج قبل الترقية.$\r$\nالنسخة المحفوظة موجودة في المجلد التالي ولا تحذفها:$\r$\n$dnKeepDir$\r$\nراجع الدعم قبل إعادة تشغيل المثبت." /SD IDOK
      SetErrorLevel 1
      Quit
    dnkeep_restored:
!macroend
!macro customUnInstall
  nsExec::Exec 'netsh advfirewall firewall delete rule name="Digital Nerve LAN TCP"'
  nsExec::Exec 'netsh advfirewall firewall delete rule name="Digital Nerve LAN UDP"'
!macroend
!macro customUnInit
  ; silent runs are upgrades (the installer removes the old version silently): never ask. A manual uninstall still asks.
  IfSilent dnun_skip
  IfFileExists "$INSTDIR\${APP_EXECUTABLE_FILENAME}" 0 +4
    ExecWait '"$INSTDIR\${APP_EXECUTABLE_FILENAME}" --uninstall-auth' $0
    IntCmp $0 0 +2
    Abort
  dnun_skip:
!macroend
