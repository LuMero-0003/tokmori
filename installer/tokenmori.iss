; Tokenmori (토큰모리) per-user installer, built by tool\release_windows.ps1:
;   ISCC /DAppVersion=0.1.3 installer\tokenmori.iss
; Optional defines: SourceDir (the Release folder), OutputDir, and for test
; installs AppGuid / AppName, so a test never shares the real Apps & features
; entry or shortcuts.

#ifndef AppVersion
  #error Pass the version: ISCC /DAppVersion=x.y.z
#endif
; Fixed for the life of the app: Windows finds the installed copy by it.
#ifndef AppGuid
  #define AppGuid "BDF8380C-2011-4B26-A0FA-0E6231EDC200"
#endif
#ifndef AppName
  #define AppName "토큰모리"
#endif
#ifndef SourceDir
  #define SourceDir "..\app\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#define AppExe "tokmori.exe"
; The runner's main window class and quit message (app/windows/runner).
#define MainWindowClass "TOKMORI_MAIN_WINDOW"
#define QuitMessageName "io.github.lumero.tokmori.quit"
#define InstanceMutex "Local\io.github.lumero.tokmori.instance"
#define StartupValue "io.github.lumero.tokmori"

[Setup]
AppId={{{#AppGuid}}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=LuMero
AppPublisherURL=https://github.com/LuMero-0003/tokmori
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExe}
VersionInfoVersion={#AppVersion}
VersionInfoProductName=Tokenmori
DefaultDirName={localappdata}\Programs\Tokenmori
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\app\windows\runner\resources\app_icon.ico
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#OutputDir}
OutputBaseFilename=tokenmori-{#AppVersion}-setup
ShowLanguageDialog=auto
LanguageDetectionMethod=uilanguage
; A running copy in the install folder is closed by PrepareToInstall
; through the app's own quit path; the Restart Manager stays as a backstop
; for anything else that holds a file there.
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
korean.CloseFailed=실행 중인 토큰모리를 닫지 못했어요. 트레이 메뉴에서 종료한 뒤 다시 시도해 주세요.
english.CloseFailed=Tokenmori is still running. Quit it from the tray menu and try again.
korean.DeleteSettings=토큰모리 설정도 지울까요?%n%n(아니요를 누르면 설정이 남아서 다시 설치할 때 그대로 쓰여요.)
english.DeleteSettings=Also delete Tokenmori's settings?%n%n(Choose No to keep them for a later install.)

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
; A normal start, not --autostart: the app shows its window and sets up the
; Windows startup entry itself (main.dart, _applyAutostart).
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Files a self-update brought in that this setup never installed.
Type: filesandordirs; Name: "{app}\data"
Type: files; Name: "{app}\*.dll"
Type: files; Name: "{app}\{#AppExe}"
Type: files; Name: "{app}\version.txt"
Type: dirifempty; Name: "{app}"
; Leftovers of the self-update swap (app/lib/desktop/updater.dart,
; InstallLayout), all siblings of the install folder.
Type: filesandordirs; Name: "{app}.update-old"
Type: filesandordirs; Name: "{app}.update-new"
Type: files; Name: "{app}.update-ok"
Type: files; Name: "{app}.update-lock"
Type: files; Name: "{app}.update-failed"

[Code]
const
  SYNCHRONIZE = $00100000;
  PROCESS_TERMINATE = $0001;
  PROCESS_QUERY_LIMITED_INFORMATION = $1000;
  WAIT_OBJECT_0 = 0;
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

function FindWindowExW(Parent, ChildAfter: HWND; ClassName: String;
  WindowName: Longint): HWND;
  external 'FindWindowExW@user32.dll stdcall';
function GetWindowThreadProcessId(Wnd: HWND; var ProcessId: DWORD): DWORD;
  external 'GetWindowThreadProcessId@user32.dll stdcall';
function OpenProcess(Access: DWORD; Inherit: BOOL; ProcessId: DWORD): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function QueryFullProcessImageNameW(Process: THandle; Flags: DWORD;
  Name: String; var Size: DWORD): BOOL;
  external 'QueryFullProcessImageNameW@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Millis: DWORD): DWORD;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function TerminateProcess(Process: THandle; ExitCode: UINT): BOOL;
  external 'TerminateProcess@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

function ImagePath(Process: THandle): String;
var
  Size: DWORD;
begin
  Result := '';
  Size := 1024;
  SetLength(Result, Size);
  if QueryFullProcessImageNameW(Process, 0, Result, Size) then
    SetLength(Result, Size)
  else
    Result := '';
end;

{ Closes Tokenmori instances whose exe is in Dir, and only those (another
  copy, e.g. a second install or a dev build, is left running): first by the
  app's own quit message, which saves what is pending, then, after 15
  seconds, by ending the process. False when one is still running. }
function CloseRunningApp(Dir: String): Boolean;
var
  Wnd: HWND;
  Pid: DWORD;
  Process: THandle;
  Prefix: String;
  Msg: Longint;
begin
  Result := True;
  if not CheckForMutexes('{#InstanceMutex}') then
    Exit;
  Prefix := Lowercase(AddBackslash(Dir));
  Msg := RegisterWindowMessage('{#QuitMessageName}');
  Wnd := FindWindowExW(0, 0, '{#MainWindowClass}', 0);
  while Wnd <> 0 do
  begin
    Pid := 0;
    GetWindowThreadProcessId(Wnd, Pid);
    Process := OpenProcess(SYNCHRONIZE or PROCESS_TERMINATE or
      PROCESS_QUERY_LIMITED_INFORMATION, False, Pid);
    if Process <> 0 then
    begin
      if Pos(Prefix, Lowercase(ImagePath(Process))) = 1 then
      begin
        Log('Closing Tokenmori (pid ' + IntToStr(Pid) + ')');
        PostMessage(Wnd, Msg, 0, 0);
        if WaitForSingleObject(Process, 15000) <> WAIT_OBJECT_0 then
        begin
          Log('Tokenmori did not quit in time; ending it');
          TerminateProcess(Process, 1);
          if WaitForSingleObject(Process, 5000) <> WAIT_OBJECT_0 then
            Result := False;
        end;
      end;
      CloseHandle(Process);
    end;
    Wnd := FindWindowExW(0, Wnd, '{#MainWindowClass}', 0);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not CloseRunningApp(ExpandConstant('{app}')) then
    Result := CustomMessage('CloseFailed');
end;

function InitializeUninstall(): Boolean;
begin
  Result := CloseRunningApp(ExpandConstant('{app}'));
  if not Result then
    MsgBox(CustomMessage('CloseFailed'), mbError, MB_OK);
end;

{ The app writes its Windows startup entry itself; it goes with this copy,
  but an entry of another copy (another folder) is left alone. }
procedure RemoveStartupEntry(Dir: String);
var
  Command: String;
begin
  if not RegQueryStringValue(HKCU, RunKey, '{#StartupValue}', Command) then
    Exit;
  if Pos(Lowercase(AddBackslash(Dir) + '{#AppExe}'), Lowercase(Command)) = 0 then
    Exit;
  RegDeleteValue(HKCU, RunKey, '{#StartupValue}');
  RegDeleteValue(HKCU, ApprovedKey, '{#StartupValue}');
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Settings: String;
begin
  if CurUninstallStep = usUninstall then
    RemoveStartupEntry(ExpandConstant('{app}'));
  if CurUninstallStep = usPostUninstall then
  begin
    { Asked only in an interactive uninstall; kept by default. }
    Settings := ExpandConstant('{userappdata}\io.github.lumero\Tokenmori');
    if (not UninstallSilent) and DirExists(Settings) and
       (MsgBox(CustomMessage('DeleteSettings'), mbConfirmation,
               MB_YESNO or MB_DEFBUTTON2) = IDYES) then
      DelTree(Settings, True, True, True);
  end;
end;
