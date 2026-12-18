Unicode true
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!include "x64.nsh"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\kiki"
!define RUN_KEY "Software\Microsoft\Windows\CurrentVersion\Run"
!define MUI_ICON "..\..\resources\icons\kiki.ico"
!define MUI_UNICON "${MUI_ICON}"
Name "kiki"
OutFile "${OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\kiki"
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "kiki"
VIAddVersionKey /LANG=2052 "FileDescription" "kiki 安装程序"
VIAddVersionKey /LANG=2052 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=2052 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=2052 "LegalCopyright" "Copyright (c) 2026 Real-Bruce"

!define MUI_WELCOMEPAGE_TEXT "将为当前用户安装 kiki ${VERSION}，并在开始菜单中创建快捷方式。$\r$\n$\r$\n安装目录为 $INSTDIR。$\r$\n$\r$\n点击「下一步」开始安装。"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\kiki.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

!macro CheckAppClosed
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\kiki.WindowsV1") p.r0'
    ${If} $0 != 0
        System::Call 'kernel32::CloseHandle(p r0)'
        MessageBox MB_ICONEXCLAMATION|MB_OK "请先从系统托盘退出 kiki，然后重试。" /SD IDOK
        Abort
    ${EndIf}
!macroend

Function .onInit
    ${IfNot} ${IsNativeAMD64}
        MessageBox MB_ICONSTOP|MB_OK "此安装包适用于 Windows 11 x64。" /SD IDOK
        Abort
    ${EndIf}
    !insertmacro CheckAppClosed
FunctionEnd

Function un.onInit
    !insertmacro CheckAppClosed
FunctionEnd

Section
    ClearErrors
    SetRegView 64
    SetOutPath "$INSTDIR"
    File "${PAYLOAD}\kiki.exe"
    File "${PAYLOAD}\README.txt"
    File "${PAYLOAD}\LICENSE.txt"
    WriteUninstaller "$INSTDIR\Uninstall.exe"
    CreateShortcut "$SMPROGRAMS\kiki.lnk" "$INSTDIR\kiki.exe"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "kiki"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\kiki.exe"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegStr HKCU "${UNINSTALL_KEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
    IfErrors 0 +2
        Abort "无法完成安装，请检查文件和注册表写入权限。"
SectionEnd

Section "Uninstall"
    SetRegView 64
    SetOutPath "$TEMP"
    ReadRegStr $0 HKCU "${RUN_KEY}" "kiki"
    ${If} $0 == '"$INSTDIR\kiki.exe"'
        DeleteRegValue HKCU "${RUN_KEY}" "kiki"
    ${EndIf}
    Delete "$SMPROGRAMS\kiki.lnk"
    Delete "$INSTDIR\kiki.exe"
    Delete "$INSTDIR\README.txt"
    Delete "$INSTDIR\LICENSE.txt"
    Delete "$INSTDIR\Uninstall.exe"
    RMDir "$INSTDIR"
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
SectionEnd
