program PlayOnTV;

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
  uConfigDialog,
  uMainForm;

{$R *.res}

var
  I: Integer;
  SigF: TextFile;
  SigPath: string;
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
      SigPath := GetKillBrowserSignalFile;
      try
        AssignFile(SigF, SigPath);
        Rewrite(SigF);
        WriteLn(SigF, 'kill');
        CloseFile(SigF);
      except
      end;
      YieldLauncherWindowToBackground(0);
      Exit;
    end;
    if (LowerCase(ParamStr(I)) = '--virtual-keyboard') or
       (LowerCase(ParamStr(I)) = '--keyboard') or
       (LowerCase(ParamStr(I)) = '--osk') then
    begin
      SigPath := GetVirtualKeyboardSignalFile;
      try
        AssignFile(SigF, SigPath);
        Rewrite(SigF);
        WriteLn(SigF, 'vk');
        CloseFile(SigF);
      except
      end;
      YieldLauncherWindowToBackground(0);
      Exit;
    end;
  end;

  RequireDerivedFormResource := True;
  Application.Title := 'PlayOnTV';
  Application.Scaled := True;
  Application.MainFormOnTaskBar := True;
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.