program TeleBento;
{
  TeleBento — Native 10-foot TV launcher for Windows and Linux (Lazarus / Free Pascal).
  Handles lightweight CLI signal flags (--kill-browser, --virtual-keyboard, --quick-panel) before
  initializing the LCL fullscreen UI so external hotkeys can control an active instance.
}

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Math,
  {$ENDIF}
  SysUtils,
  Interfaces,
  Forms,
  uI18n,
  uTypes,
  uInputManager,
  uAppDiscovery,
  uSystemPower,
  uDisplayColor,
  uScreenInhibit,
  uBackupManager,
  uUiAudio,
  uAudioControl,
  uDialogCommon,
  uFilePickerDialog,
  uCoverBrowserDialog,
  uUpdateDialog,
  uWebCompanion,
  uSettingsDialog,
  uConfigDialog,
  uMainHelpers,
  uQuickPanel,
  uIptvManager,
  uIptvPlayer,
  uMainForm;

{$R *.res}

procedure WriteSignalFileSafe(const SigPath, Payload: string);
var
  SigF: TextFile;
  Dir: string;
begin
  if SigPath = '' then Exit;
  try
    Dir := ExtractFileDir(SigPath);
    if Dir <> '' then ForceDirectories(Dir);
    AssignFile(SigF, SigPath);
    Rewrite(SigF);
    try
      WriteLn(SigF, Payload);
    finally
      CloseFile(SigF);
    end;
  except
    // Non-fatal: ignore I/O failures when signaling a background instance
  end;
end;

var
  I: Integer;
begin
  {$IFDEF WINDOWS}
  // Mask FPU/SSE exceptions so Win32 multimedia/HID/Shell DLLs cannot raise SIGFPE in FPC
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  {$ENDIF}
  for I := 1 to ParamCount do
  begin
    if (LowerCase(ParamStr(I)) = '--kill-browser') or
       (LowerCase(ParamStr(I)) = '--close-app') or
       (ParamStr(I) = '-k') then
    begin
      WriteSignalFileSafe(GetKillBrowserSignalFile, 'kill');
      YieldLauncherWindowToBackground(0);
      Exit;
    end;
    if (LowerCase(ParamStr(I)) = '--virtual-keyboard') or
       (LowerCase(ParamStr(I)) = '--keyboard') or
       (ParamStr(I) = '--osk') then
    begin
      WriteSignalFileSafe(GetVirtualKeyboardSignalFile, 'vk');
      YieldLauncherWindowToBackground(0);
      Exit;
    end;
    if (LowerCase(ParamStr(I)) = '--quick-panel') or
       (LowerCase(ParamStr(I)) = '--quick-menu') or
       (ParamStr(I) = '-q') then
    begin
      WriteSignalFileSafe(GetQuickPanelSignalFile, 'qp');
      YieldLauncherWindowToBackground(0);
      Exit;
    end;
  end;

  // Single-instance guard: if another TeleBento instance is already running,
  // signal it to restore/focus itself and exit without touching shared state.
  if not AcquireSingleInstanceLock then
  begin
    WriteSignalFileSafe(GetActivateSignalFile, 'activate');
    Exit;
  end;

  try
    RequireDerivedFormResource := True;
    Application.Title := 'TeleBento';
    Application.Scaled := True;
    Application.MainFormOnTaskBar := True;
    Application.Initialize;
    Application.CreateForm(TMainForm, MainForm);
    Application.Run;
  finally
    ReleaseSingleInstanceLock;
  end;
end.