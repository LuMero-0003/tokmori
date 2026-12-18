; Tokenmori (토큰모리) per-user installer, built by tool\release_windows.ps1:
;   ISCC /DAppVersion=0.1.3 installer\tokenmori.iss
; Optional defines: SourceDir (the Release folder), OutputDir, and for test
; installs AppGuid / AppName / StartupValue, so a test never shares the real
; Apps & features entry, shortcuts or Windows startup entry.
;
; Files: Setup and the uninstaller only ever create or delete the app's own
; names (PayloadFiles, PayloadData, the uninstaller's files and the
; self-update siblings <dir>.update-*). A folder holding anything else is
; refused at install, and at uninstall other files and the folder stay.

#ifndef AppVersion
  #error Pass the version: ISCC /DAppVersion=x.y.z
#endif
; Fixed for the life of the app: Windows finds the installed copy by it, and
; the app updates its DisplayVersion (app/windows/runner/uninstall_entry.cpp).
#ifndef AppGuid
  #define AppGuid "BDF8380C-2011-4B26-A0FA-0E6231EDC200"
#endif
#ifndef AppName
  #define AppName "토큰모리"
#endif
#ifndef StartupValue
  #define StartupValue "io.github.lumero.tokmori"
#endif
#ifndef SourceDir
  #define SourceDir "..\app\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#define AppExe "tokmori.exe"
; Every top-level name a release folder has held, and what data\ holds.
; Same lists as payloadFileNames / payloadDataNames in
; app/lib/desktop/updater.dart (a test keeps them equal); never remove one.
#define PayloadFiles "tokmori.exe|version.txt|flutter_windows.dll|cnativeapi.dll|local_notifier_plugin.dll"
#define PayloadData "app.so|icudtl.dat|flutter_assets"
; The runner's main window class and quit message (app/windows/runner).
#define MainWindowClass "TOKMORI_MAIN_WINDOW"
#define QuitMessageName "io.github.lumero.tokmori.quit"
; Held while Setup or the uninstaller runs; the app starts no self-update
; swap meanwhile (updater.dart, setupMutexName).
#define SetupMutexName "Local\io.github.lumero.tokmori.setup"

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
; The app is closed by PrepareToInstall through its own quit path, which
; saves what is pending first; Setup fails rather than install while it
; still runs. The Restart Manager is not used: it could end the app before
; its settings are written.
CloseApplications=no
RestartApplications=no

[Languages]
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
korean.CloseFailed=실행 중인 토큰모리를 닫지 못했어요. 트레이 메뉴에서 종료한 뒤 다시 시도해 주세요.
english.CloseFailed=Tokenmori is still running. Quit it from the tray menu and try again.
korean.CloseRetry=실행 중인 토큰모리가 닫히지 않았어요.%n%n트레이 아이콘(또는 위젯)의 메뉴에서 "종료"를 누른 뒤 [다시 시도]를 눌러 주세요.
english.CloseRetry=Tokenmori is still running.%n%nChoose "Quit" in its tray (or widget) menu, then click Retry.
korean.UpdateRunning=토큰모리가 자동 업데이트를 설치하는 중이에요. 잠시 뒤 다시 시도해 주세요.
english.UpdateRunning=Tokenmori is installing an update. Try again in a minute.
korean.NotOwnFolder=선택한 폴더(%1)에 토큰모리가 아닌 파일이 있어요(%2). 비어 있는 전용 폴더를 골라 주세요.
english.NotOwnFolder=The folder %1 holds files that are not Tokenmori's (%2). Choose an empty folder of its own.
korean.SharedFolder=%1 에는 설치할 수 없어요. 비어 있는 전용 폴더를 골라 주세요.
english.SharedFolder=Tokenmori cannot be installed to %1. Choose an empty folder of its own.
korean.DeleteSettings=토큰모리 설정도 지울까요?%n%n(아니요를 누르면 설정이 남아서 다시 설치할 때 그대로 쓰여요.)
english.DeleteSettings=Also delete Tokenmori's settings?%n%n(Choose No to keep them for a later install.)

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Files of an older version the new one may no longer have (exact names
; only; the folder holds nothing else, see PrepareToInstall).
Type: files; Name: "{app}\flutter_windows.dll"
Type: files; Name: "{app}\cnativeapi.dll"
Type: files; Name: "{app}\local_notifier_plugin.dll"
Type: files; Name: "{app}\version.txt"
Type: files; Name: "{app}\data\app.so"
Type: files; Name: "{app}\data\icudtl.dat"
Type: filesandordirs; Name: "{app}\data\flutter_assets"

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
; Only when empty: foreign files keep the folder (see RemoveOwnFiles).
Type: dirifempty; Name: "{app}"

[Code]
const
  SYNCHRONIZE = $00100000;
  PROCESS_QUERY_LIMITED_INFORMATION = $1000;
  GENERIC_WRITE = $40000000;
  OPEN_EXISTING = 3;
  ERROR_SHARING_VIOLATION = 32;
  WAIT_TIMEOUT = $102;
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  ApprovedKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

var
  SetupMutex: THandle;

function CreateMutexW(Attributes: Longint; InitialOwner: BOOL;
  Name: String): THandle;
  external 'CreateMutexW@kernel32.dll stdcall';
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
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';
function CreateFileW(Name: String; Access, Share: DWORD; Security: Longint;
  Disposition, Flags: DWORD; Template: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';

{ ---- paths and names ---- }

function NormPath(Path: String): String;
begin
  Result := Lowercase(RemoveBackslashUnlessRoot(ExpandFileName(Trim(Path))));
end;

function SamePath(A, B: String): Boolean;
begin
  Result := NormPath(A) = NormPath(B);
end;

function InList(Name, List: String): Boolean;
begin
  Result := Pos('|' + Lowercase(Name) + '|', '|' + List + '|') > 0;
end;

{ unins000.exe, unins000.dat, unins001.msg ...: the uninstaller's files. }
function IsUninstallerFile(Name: String): Boolean;
var
  Base, Ext: String;
  I: Integer;
begin
  Name := Lowercase(Name);
  Ext := ExtractFileExt(Name);
  Result := False;
  if (Ext <> '.exe') and (Ext <> '.dat') and (Ext <> '.msg') then
    Exit;
  Base := Copy(Name, 1, Length(Name) - Length(Ext));
  if Copy(Base, 1, 5) <> 'unins' then
    Exit;
  for I := 6 to Length(Base) do
    if (Base[I] < '0') or (Base[I] > '9') then
      Exit;
  Result := True;
end;

{ The first entry of Dir that is not the app's own, or '' (also when Dir
  does not exist). }
function ForeignEntry(Dir: String): String;
var
  F, D: TFindRec;
begin
  Result := '';
  if FindFirst(AddBackslash(Dir) + '*', F) then
  try
    repeat
      if (F.Name = '.') or (F.Name = '..') then
        Continue;
      if (F.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
      begin
        if Lowercase(F.Name) <> 'data' then
        begin
          Result := F.Name;
          Exit;
        end;
        if FindFirst(AddBackslash(Dir) + 'data\*', D) then
        try
          repeat
            if (D.Name = '.') or (D.Name = '..') then
              Continue;
            if not InList(D.Name, '{#PayloadData}') or
               ((Lowercase(D.Name) = 'flutter_assets') <>
                ((D.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0)) then
            begin
              Result := 'data\' + D.Name;
              Exit;
            end;
          until not FindNext(D);
        finally
          FindClose(D);
        end;
      end
      else if not InList(F.Name, '{#PayloadFiles}') and
              not IsUninstallerFile(F.Name) then
      begin
        Result := F.Name;
        Exit;
      end;
    until not FindNext(F);
  finally
    FindClose(F);
  end;
end;

{ A drive root, the profile or one of its shell folders. }
function IsSharedFolder(Dir: String): Boolean;
var
  Profile: String;
begin
  Profile := GetEnv('USERPROFILE');
  Result := SamePath(Dir, ExtractFileDrive(ExpandFileName(Dir)) + '\') or
    SamePath(Dir, Profile) or
    SamePath(Dir, AddBackslash(Profile) + 'Downloads') or
    SamePath(Dir, ExpandConstant('{userdesktop}')) or
    SamePath(Dir, ExpandConstant('{userdocs}'));
end;

{ Deletes the app's own files in Dir (an install folder or a self-update
  sibling), then Dir itself if that left it empty. Anything else stays.
  With KeepUninstaller, unins* files stay (the running uninstaller removes
  its own). }
procedure RemoveOwnFiles(Dir: String; KeepUninstaller: Boolean);
var
  F: TFindRec;
  Data: String;
begin
  if not DirExists(Dir) then
    Exit;
  if FindFirst(AddBackslash(Dir) + '*', F) then
  try
    repeat
      if ((F.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0) and
         (InList(F.Name, '{#PayloadFiles}') or
          (not KeepUninstaller and IsUninstallerFile(F.Name))) then
        DeleteFile(AddBackslash(Dir) + F.Name);
    until not FindNext(F);
  finally
    FindClose(F);
  end;
  Data := AddBackslash(Dir) + 'data';
  { Only a Flutter data folder of the app. }
  if FileExists(Data + '\icudtl.dat') and DirExists(Data + '\flutter_assets') then
  begin
    DeleteFile(Data + '\app.so');
    DeleteFile(Data + '\icudtl.dat');
    DelTree(Data + '\flutter_assets', True, True, True);
    RemoveDir(Data);
  end;
  RemoveDir(Dir);
end;

{ ---- the running app and a running self-update ---- }

function ImagePath(Process: THandle): String;
var
  Size: DWORD;
begin
  Size := 1024;
  SetLength(Result, Size);
  if QueryFullProcessImageNameW(Process, 0, Result, Size) then
    SetLength(Result, Size)
  else
    Result := '';
end;

{ Whether a process runs Exe: Windows refuses to open a running exe for
  writing (the same test as the self-update script). }
function ExeInUse(Exe: String): Boolean;
var
  H: THandle;
begin
  Result := False;
  if not FileExists(Exe) then
    Exit;
  H := CreateFileW(Exe, GENERIC_WRITE, 0, 0, OPEN_EXISTING, 0, 0);
  if (H = 0) or (H = THandle(-1)) then
    Result := DLLGetLastError() = ERROR_SHARING_VIOLATION
  else
    CloseHandle(H);
end;

{ Posts the quit message to every main window whose process runs exactly
  Exe; returns how many there were. }
function AskToQuit(Exe: String): Integer;
var
  Wnd: HWND;
  Pid: DWORD;
  Process: THandle;
  Msg: Longint;
begin
  Result := 0;
  Msg := RegisterWindowMessage('{#QuitMessageName}');
  Wnd := FindWindowExW(0, 0, '{#MainWindowClass}', 0);
  while Wnd <> 0 do
  begin
    Pid := 0;
    GetWindowThreadProcessId(Wnd, Pid);
    Process := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, Pid);
    if Process <> 0 then
    begin
      if SamePath(ImagePath(Process), Exe) then
      begin
        Log('Asking Tokenmori to quit (pid ' + IntToStr(Pid) + ')');
        PostMessage(Wnd, Msg, 0, 0);
        Result := Result + 1;
      end;
      CloseHandle(Process);
    end;
    Wnd := FindWindowExW(0, Wnd, '{#MainWindowClass}', 0);
  end;
end;

{ Closes the Tokenmori running from Dir (only that copy) through its own
  quit path and waits until its exe is free. Never ends it by force: a
  version without the quit message (0.1.3 and older) is left to the user
  (Retry/Cancel), or with Silent the step fails. Returns '' or the error. }
function CloseRunningApp(Dir: String; Silent: Boolean): String;
var
  Exe: String;
  Waited: Integer;
begin
  Result := '';
  Exe := AddBackslash(Dir) + '{#AppExe}';
  while ExeInUse(Exe) do
  begin
    Waited := 0;
    { The window may not exist yet right after a start: ask again. }
    while ExeInUse(Exe) and (Waited < 15000) do
    begin
      if Waited mod 2000 = 0 then
        AskToQuit(Exe);
      Sleep(250);
      Waited := Waited + 250;
    end;
    if not ExeInUse(Exe) then
      Break;
    Log('Tokenmori still runs from ' + Exe);
    if Silent or (SuppressibleMsgBox(CustomMessage('CloseRetry'), mbError,
                    MB_RETRYCANCEL, IDCANCEL) <> IDRETRY) then
    begin
      Result := CustomMessage('CloseFailed');
      Exit;
    end;
  end;
end;

{ Waits (90 s at most) for a self-update swap script of Dir: its
  <dir>.update-lock names a live cmd.exe. Returns False if it still runs. }
function WaitForSwap(Dir: String): Boolean;
var
  Text: AnsiString;
  Pid: Integer;
  Process: THandle;
begin
  Result := True;
  if not LoadStringFromFile(Dir + '.update-lock', Text) then
    Exit;
  Pid := StrToIntDef(Trim(String(Text)), 0);
  if Pid <= 0 then
    Exit;
  Process := OpenProcess(SYNCHRONIZE or PROCESS_QUERY_LIMITED_INFORMATION,
    False, Pid);
  if Process = 0 then
    Exit;
  try
    { A reused process id names some other program: not a swap. }
    if Lowercase(ExtractFileName(ImagePath(Process))) <> 'cmd.exe' then
      Exit;
    Log('A self-update is running (pid ' + IntToStr(Pid) + '); waiting');
    Result := WaitForSingleObject(Process, 90000) <> WAIT_TIMEOUT;
  finally
    CloseHandle(Process);
  end;
end;

{ Swap first (it may start the new version), then the app, then the swap
  again (the app may have started one while quitting). }
function MakeFolderFree(Dir: String; Silent: Boolean): String;
begin
  Result := '';
  if not WaitForSwap(Dir) then
    Result := CustomMessage('UpdateRunning')
  else
    Result := CloseRunningApp(Dir, Silent);
  if (Result = '') and not WaitForSwap(Dir) then
    Result := CustomMessage('UpdateRunning');
end;

{ ---- Setup ---- }

function InitializeSetup(): Boolean;
begin
  SetupMutex := CreateMutexW(0, False, '{#SetupMutexName}');
  Result := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Dir, Foreign: String;
begin
  Dir := ExpandConstant('{app}');
  if IsSharedFolder(Dir) then
  begin
    Result := FmtMessage(CustomMessage('SharedFolder'), [Dir]);
    Exit;
  end;
  Foreign := ForeignEntry(Dir);
  if Foreign <> '' then
  begin
    Result := FmtMessage(CustomMessage('NotOwnFolder'), [Dir, Foreign]);
    Exit;
  end;
  Result := MakeFolderFree(Dir, WizardSilent);
end;

{ ---- Uninstall ---- }

function InitializeUninstall(): Boolean;
begin
  SetupMutex := CreateMutexW(0, False, '{#SetupMutexName}');
  Result := True;
end;

{ The app writes its Windows startup entry itself; it goes with this copy:
  only when the command's exe is exactly this install's. }
procedure RemoveStartupEntry(Dir: String);
var
  Command, Exe: String;
  Quote: Integer;
begin
  if not RegQueryStringValue(HKCU, RunKey, '{#StartupValue}', Command) then
    Exit;
  Command := Trim(Command);
  if Copy(Command, 1, 1) = '"' then
  begin
    Exe := Copy(Command, 2, Length(Command));
    Quote := Pos('"', Exe);
    if Quote = 0 then
      Exit;
    Exe := Copy(Exe, 1, Quote - 1);
  end
  else if Pos(' ', Command) > 0 then
    Exe := Copy(Command, 1, Pos(' ', Command) - 1)
  else
    Exe := Command;
  if not SamePath(Exe, AddBackslash(Dir) + '{#AppExe}') then
    Exit;
  RegDeleteValue(HKCU, RunKey, '{#StartupValue}');
  RegDeleteValue(HKCU, ApprovedKey, '{#StartupValue}');
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Dir, Settings, Error: String;
begin
  Dir := ExpandConstant('{app}');
  case CurUninstallStep of
    usAppMutexCheck:
      { After the user confirmed; an error here stops the uninstall
        before anything is removed. }
      begin
        Error := MakeFolderFree(Dir, UninstallSilent);
        if Error <> '' then
        begin
          Log(Error);
          if UninstallSilent then
            Abort
          else
            RaiseException(Error);
        end;
      end;
    usUninstall:
      begin
        RemoveStartupEntry(Dir);
        { Files a self-update brought that Setup never recorded. }
        RemoveOwnFiles(Dir, True);
        RemoveOwnFiles(Dir + '.update-old', False);
        RemoveOwnFiles(Dir + '.update-new', False);
        DeleteFile(Dir + '.update-ok');
        DeleteFile(Dir + '.update-lock');
        DeleteFile(Dir + '.update-failed');
      end;
    usPostUninstall:
      begin
        { Asked only in an interactive uninstall; kept by default. }
        Settings := ExpandConstant('{userappdata}\io.github.lumero\Tokenmori');
        if (not UninstallSilent) and DirExists(Settings) and
           (MsgBox(CustomMessage('DeleteSettings'), mbConfirmation,
                   MB_YESNO or MB_DEFBUTTON2) = IDYES) then
          DelTree(Settings, True, True, True);
      end;
  end;
end;
