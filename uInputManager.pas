unit uInputManager;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, ExtCtrls, LCLType, Process, FileUtil,
  {$IFDEF WINDOWS}
  Windows, Math,
  {$ENDIF}
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  uTypes;

type
  TNavAction = (
    naNone,
    naUp, naDown, naLeft, naRight,
    naConfirm, naBack,
    naPrevTab, naNextTab,
    naOptions, naReorder, naResizeTile, naDelete, naNewCategory, naSettings, naPowerMenu,
    naPowerOpt0, naPowerOpt1, naPowerOpt2, naPowerOpt3, naPowerOpt4,
    naKillExternalApp, naReturnToLauncher, naVirtualKeyboard
  );

  TOnNavActionEvent = procedure(Sender: TObject; aAction: TNavAction) of object;
  TOnDeviceChangedEvent = procedure(Sender: TObject; NewMode: TInputDeviceMode) of object;
  TOnFocusGuardEvent = procedure(Sender: TObject; IsSuspended: Boolean) of object;

  TInputManager = class
  private
    FOwnerForm: TForm;
    FPollTimer: TTimer;
    FActiveMode: TInputDeviceMode;
    FExternalAppRunning: Boolean;
    FExternalAppIsPWA: Boolean;
    FModalPaused: Boolean;
    FInPollTick: Boolean;
    FIsLauncherFocused: Boolean;
    FInputsSuspended: Boolean;
    FGamepadConnected: Boolean;
    FLastGamepadButtons: DWord;
    FSyncInitialButtons: Boolean;
    FLastNavTick: QWord;
    FKillComboTick: QWord;
    FStartTapTick: QWord;
    FStartTapArmed: Boolean;
    {$IFDEF WINDOWS}
    FLastWinMMScanTick: QWord;
    FActiveWinMMJoyId: Integer;
    {$ENDIF}
    FCECExe: string;
    FCECProc: TProcess;
    FCECBuffer: string;
    FLastCECTick: QWord;
    FLastCECKey: string;
    FOnNavAction: TOnNavActionEvent;
    FOnDeviceChanged: TOnDeviceChangedEvent;
    FOnFocusGuardChanged: TOnFocusGuardEvent;
    {$IFDEF UNIX}
    FJoyFD: cint;
    FLinuxJoyBtns: DWord;
    FPrevLinuxJoyBtns: DWord;
    function OpenFirstLinuxJoystick: cint;
    {$ENDIF}
    procedure SetActiveMode(AMode: TInputDeviceMode);
    procedure UpdateSuspensionState;
    function CheckOSForegroundWindow: Boolean;
    procedure StartCECIfAvailable;
    procedure StopCEC;
    procedure PollCECLines;
    function GetHasCECRemote: Boolean;
    procedure PollHardwareTick(Sender: TObject);
    procedure PollGamepad;
  public
    constructor Create(AOwnerForm: TForm);
    destructor Destroy; override;
    procedure SetExternalAppRunning(ARunning: Boolean; AIsPWA: Boolean = False);
    procedure PausePolling(APause: Boolean);
    procedure HandleFormKeyDown(var Key: Word; Shift: TShiftState);
    property ActiveMode: TInputDeviceMode read FActiveMode;
    property InputsSuspended: Boolean read FInputsSuspended;
    property ExternalAppRunning: Boolean read FExternalAppRunning;
    property GamepadConnected: Boolean read FGamepadConnected;
    property HasCECRemote: Boolean read GetHasCECRemote;
    property OnNavAction: TOnNavActionEvent read FOnNavAction write FOnNavAction;
    property OnDeviceChanged: TOnDeviceChangedEvent read FOnDeviceChanged write FOnDeviceChanged;
    property OnFocusGuardChanged: TOnFocusGuardEvent read FOnFocusGuardChanged write FOnFocusGuardChanged;
  end;

implementation

{$IFDEF WINDOWS}
{$PUSH}
{$PACKRECORDS C}
type
  TXInputGamepad = record
    wButtons: Word;
    bLeftTrigger: Byte;
    bRightTrigger: Byte;
    sThumbLX: SmallInt;
    sThumbLY: SmallInt;
    sThumbRX: SmallInt;
    sThumbRY: SmallInt;
  end;

  TXInputState = record
    dwPacketNumber: DWORD;
    Gamepad: TXInputGamepad;
  end;

  TWinJoyInfoEx = record
    dwSize: DWORD;
    dwFlags: DWORD;
    dwXpos: DWORD;
    dwYpos: DWORD;
    dwZpos: DWORD;
    dwRpos: DWORD;
    dwUpos: DWORD;
    dwVpos: DWORD;
    dwButtons: DWORD;
    dwButtonNumber: DWORD;
    dwPOV: DWORD;
    dwReserved1: DWORD;
    dwReserved2: DWORD;
  end;
{$POP}

  TXInputGetStateFunc = function(dwUserIndex: DWORD; pState: Pointer): DWORD; stdcall;
  TWinJoyGetNumDevsFunc = function: UINT; stdcall;
  TWinJoyGetPosExFunc = function(uJoyID: UINT; pji: Pointer): DWORD; stdcall;

const
  WIN_JOY_RETURNALL = $000000FF;
  WIN_JOYERR_NOERROR = 0;
  WIN_GA_ROOT = 2;

function WinGetAncestor(hWnd: Windows.HWND; gaFlags: UINT): Windows.HWND; stdcall; external 'user32.dll' name 'GetAncestor';

var
  GWinGamepadInitDone: Boolean = False;
  GXInputLib: Windows.HMODULE = 0;
  GXInputGetState: TXInputGetStateFunc = nil;
  GWinMMLib: Windows.HMODULE = 0;
  GWinJoyGetNumDevs: TWinJoyGetNumDevsFunc = nil;
  GWinJoyGetPosEx: TWinJoyGetPosExFunc = nil;
  GWinMMDisabled: Boolean = False;

procedure EnsureWinGamepadAPIs;
begin
  if GWinGamepadInitDone then Exit;
  GWinGamepadInitDone := True;
  try
    SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  except
  end;

  // Prefer XInput (native on Windows 8/10/11, zero WinMM/DirectInput driver hooks)
  GXInputLib := LoadLibrary('xinput1_4.dll');
  if GXInputLib = 0 then GXInputLib := LoadLibrary('xinput1_3.dll');
  if GXInputLib = 0 then GXInputLib := LoadLibrary('xinput9_1_0.dll');
  if GXInputLib <> 0 then
    Pointer(GXInputGetState) := GetProcAddress(GXInputLib, 'XInputGetState');

  // Optional WinMM fallback for legacy DirectInput-only gamepads
  GWinMMLib := LoadLibrary('winmm.dll');
  if GWinMMLib <> 0 then
  begin
    Pointer(GWinJoyGetNumDevs) := GetProcAddress(GWinMMLib, 'joyGetNumDevs');
    Pointer(GWinJoyGetPosEx) := GetProcAddress(GWinMMLib, 'joyGetPosEx');
  end;
end;
{$ENDIF}

{$IFDEF UNIX}
type
  TJS_Event = packed record
    time: cuint32;
    value: cint16;
    evtype: cuint8;
    number: cuint8;
  end;
const
  JS_EVENT_BUTTON = $01;
  JS_EVENT_AXIS   = $02;
  JS_EVENT_INIT   = $80;

function TInputManager.OpenFirstLinuxJoystick: cint;
var
  I: Integer;
  DevPath: string;
begin
  Result := -1;
  for I := 0 to 3 do
  begin
    DevPath := '/dev/input/js' + IntToStr(I);
    if FileExists(DevPath) then
    begin
      Result := FpOpen(DevPath, O_RDONLY or O_NONBLOCK);
      if Result >= 0 then
      begin
        FLinuxJoyBtns := 0;
        FLastNavTick := GetTickCount64;
        Exit;
      end;
    end;
  end;
end;
{$ENDIF}

constructor TInputManager.Create(AOwnerForm: TForm);
var
  ExeDir: string;
begin
  inherited Create;
  FOwnerForm := AOwnerForm;
  FActiveMode := idmKeyboard;
  FExternalAppRunning := False;
  FExternalAppIsPWA := False;
  FModalPaused := False;
  FInPollTick := False;
  FIsLauncherFocused := True;
  FInputsSuspended := False;
  FGamepadConnected := False;
  FLastGamepadButtons := 0;
  FSyncInitialButtons := True;
  FLastNavTick := 0;
  FKillComboTick := 0;
  FStartTapTick := 0;
  FStartTapArmed := False;
  {$IFDEF WINDOWS}
  FLastWinMMScanTick := 0;
  FActiveWinMMJoyId := -1;
  EnsureWinGamepadAPIs;
  {$ENDIF}
  FCECProc := nil;
  FCECBuffer := '';
  FLastCECTick := 0;
  FLastCECKey := '';

  ExeDir := ExtractFilePath(ParamStr(0));
  {$IFDEF WINDOWS}
  if FileExists(ExeDir + 'cec-client.exe') then
    FCECExe := ExeDir + 'cec-client.exe'
  else
    FCECExe := FindDefaultExecutablePath('cec-client.exe');
  {$ELSE}
  FCECExe := FindDefaultExecutablePath('cec-client');
  {$ENDIF}

  {$IFDEF UNIX}
  FLinuxJoyBtns := 0;
  FJoyFD := OpenFirstLinuxJoystick;
  FGamepadConnected := (FJoyFD >= 0);
  {$ENDIF}

  StartCECIfAvailable;

  FPollTimer := TTimer.Create(nil);
  FPollTimer.Interval := 16;
  FPollTimer.OnTimer := @PollHardwareTick;
  FPollTimer.Enabled := True;
end;

destructor TInputManager.Destroy;
begin
  FPollTimer.Free;
  StopCEC;
  {$IFDEF UNIX}
  if FJoyFD >= 0 then FpClose(FJoyFD);
  {$ENDIF}
  inherited Destroy;
end;

procedure TInputManager.StartCECIfAvailable;
begin
  if (FCECExe = '') or Assigned(FCECProc) or FModalPaused then Exit;
  if FInputsSuspended and (not (FExternalAppRunning and FExternalAppIsPWA)) then Exit;
  FCECProc := TProcess.Create(nil);
  try
    FCECProc.Executable := FCECExe;
    FCECProc.Parameters.Add('-t');
    FCECProc.Parameters.Add('p');
    FCECProc.Parameters.Add('-d');
    FCECProc.Parameters.Add('1');
    FCECProc.Options := [poUsePipes, poNoConsole];
    FCECProc.Execute;
  except
    FreeAndNil(FCECProc);
  end;
end;

procedure TInputManager.StopCEC;
begin
  if Assigned(FCECProc) then
  begin
    try
      if FCECProc.Running then
        FCECProc.Terminate(0);
    except
    end;
    FreeAndNil(FCECProc);
  end;
  FCECBuffer := '';
end;

function TInputManager.GetHasCECRemote: Boolean;
begin
  Result := FCECExe <> '';
end;

procedure TInputManager.PollCECLines;
var
  Avail: DWord;
  Buf: array[0..511] of Char;
  BytesRead, P: Integer;
  Line, LowLine: string;
  NowTick: QWord;
  lAction: TNavAction;
begin
  if not Assigned(FCECProc) then Exit;
  if not FCECProc.Running then
  begin
    FreeAndNil(FCECProc);
    Exit;
  end;

  try
    Avail := FCECProc.Output.NumBytesAvailable;
    while Avail > 0 do
    begin
      if Avail > SizeOf(Buf) then Avail := SizeOf(Buf);
      BytesRead := FCECProc.Output.Read(Buf[0], Avail);
      if BytesRead <= 0 then Break;
      SetString(Line, PChar(@Buf[0]), BytesRead);
      FCECBuffer := FCECBuffer + Line;
      Avail := FCECProc.Output.NumBytesAvailable;
    end;
  except
    Exit;
  end;

  P := Pos(#10, FCECBuffer);
  while P > 0 do
  begin
    Line := Trim(Copy(FCECBuffer, 1, P - 1));
    Delete(FCECBuffer, 1, P);
    LowLine := LowerCase(Line);
    if Pos('key pressed:', LowLine) > 0 then
    begin
      NowTick := GetTickCount64;
      if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 160) then
      begin
        FLastCECKey := LowLine;
        FLastCECTick := NowTick;
        lAction := naNone;
        if FExternalAppRunning and FExternalAppIsPWA then
        begin
          // While PWA is active: Exit/Stop/Home/Blue close the browser; Yellow/Green/Info/Setup/Text open Virtual Keyboard
          if (Pos('exit', LowLine) > 0) or (Pos('stop', LowLine) > 0) or
             (Pos('home', LowLine) > 0) or (Pos('root menu', LowLine) > 0) or
             (Pos('blue', LowLine) > 0) or (Pos('f1', LowLine) > 0) then
            lAction := naKillExternalApp
          else if (Pos('yellow', LowLine) > 0) or (Pos('green', LowLine) > 0) or
                  (Pos('info', LowLine) > 0) or (Pos('setup', LowLine) > 0) or
                  (Pos('text', LowLine) > 0) or (Pos('subtitle', LowLine) > 0) or
                  (Pos('f3', LowLine) > 0) or (Pos('f4', LowLine) > 0) then
            lAction := naVirtualKeyboard;
        end
        else
        begin
          if Pos('up', LowLine) > 0 then lAction := naUp
          else if Pos('down', LowLine) > 0 then lAction := naDown
          else if Pos('left', LowLine) > 0 then lAction := naLeft
          else if Pos('right', LowLine) > 0 then lAction := naRight
          else if (Pos('select', LowLine) > 0) or (Pos('enter', LowLine) > 0) then lAction := naConfirm
          else if (Pos('exit', LowLine) > 0) or (Pos('return', LowLine) > 0) or (Pos('clear', LowLine) > 0) then lAction := naBack
          else if Pos('channel up', LowLine) > 0 then lAction := naNextTab
          else if Pos('channel down', LowLine) > 0 then lAction := naPrevTab
          else if (Pos('f2', LowLine) > 0) or (Pos('red', LowLine) > 0) then lAction := naOptions
          else if (Pos('f3', LowLine) > 0) or (Pos('green', LowLine) > 0) then lAction := naNewCategory
          else if (Pos('f4', LowLine) > 0) or (Pos('yellow', LowLine) > 0) then lAction := naSettings
          else if (Pos('f1', LowLine) > 0) or (Pos('blue', LowLine) > 0) or (Pos('standby', LowLine) > 0) or (Pos('power', LowLine) > 0) then lAction := naPowerMenu;
        end;

        if lAction <> naNone then
        begin
          SetActiveMode(idmRemote);
          if Assigned(FOnNavAction) then
            FOnNavAction(Self, lAction);
        end;
      end;
    end;
    P := Pos(#10, FCECBuffer);
  end;
end;

procedure TInputManager.SetActiveMode(AMode: TInputDeviceMode);
begin
  if FActiveMode <> AMode then
  begin
    FActiveMode := AMode;
    if Assigned(FOnDeviceChanged) then
      FOnDeviceChanged(Self, FActiveMode);
  end;
end;

procedure TInputManager.SetExternalAppRunning(ARunning: Boolean; AIsPWA: Boolean = False);
begin
  FExternalAppRunning := ARunning;
  FExternalAppIsPWA := ARunning and AIsPWA;
  FKillComboTick := 0;
  FStartTapTick := 0;
  FStartTapArmed := False;
  if not ARunning then
  begin
    FSyncInitialButtons := True;
    FLastNavTick := GetTickCount64;
    FIsLauncherFocused := CheckOSForegroundWindow;
  end;
  UpdateSuspensionState;
end;

procedure TInputManager.PausePolling(APause: Boolean);
begin
  FModalPaused := APause;
  FPollTimer.Enabled := not APause;
  if APause then
    StopCEC
  else
  begin
    FSyncInitialButtons := True;
    FLastNavTick := GetTickCount64;
    FIsLauncherFocused := True;
    UpdateSuspensionState;
    StartCECIfAvailable;
  end;
end;

function TInputManager.CheckOSForegroundWindow: Boolean;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
begin
  Result := False;
  if (not Assigned(FOwnerForm)) or (csDestroying in FOwnerForm.ComponentState) then Exit;
  if (not FOwnerForm.HandleAllocated) or (not FOwnerForm.Visible) then Exit;
  FgWnd := GetForegroundWindow;
  if FgWnd = 0 then Exit;
  if (FgWnd = FOwnerForm.Handle) or (WinGetAncestor(FgWnd, WIN_GA_ROOT) = FOwnerForm.Handle) then
    Exit(True);
  // Borderless (bsNone) modal dialogs with only a TPaintBox often report Active=False or keep
  // the Win32 foreground handle on the parent form; allow input whenever our own UI thread
  // owns the foreground window while this modal form is active.
  if (fsModal in FOwnerForm.FormState) and (GetWindowThreadProcessId(FgWnd, nil) = GetCurrentThreadId) then
    Exit(True);
end;
{$ELSE}
begin
  Result := Assigned(FOwnerForm) and (not (csDestroying in FOwnerForm.ComponentState)) and
    FOwnerForm.Visible and (FOwnerForm.Active or (Screen.ActiveForm = FOwnerForm) or (fsModal in FOwnerForm.FormState));
end;
{$ENDIF}

procedure TInputManager.UpdateSuspensionState;
var
  NewSuspended: Boolean;
begin
  NewSuspended := FExternalAppRunning or (not FIsLauncherFocused);
  if NewSuspended <> FInputsSuspended then
  begin
    FInputsSuspended := NewSuspended;
    if FInputsSuspended then
    begin
      if not (FExternalAppRunning and FExternalAppIsPWA) then
        StopCEC
      else
        StartCECIfAvailable;
    end
    else
      StartCECIfAvailable;
    if Assigned(FOnFocusGuardChanged) then
      FOnFocusGuardChanged(Self, FInputsSuspended);
  end;
end;

procedure TInputManager.PollHardwareTick(Sender: TObject);
begin
  if FModalPaused or FInPollTick then Exit;
  FInPollTick := True;
  try
    try
      FIsLauncherFocused := CheckOSForegroundWindow;
      UpdateSuspensionState;

      // Always poll gamepad passively so Hold Back+Start (1s) can rescue focus/input
      // from any game or minimized state without stealing buttons from the game.
      PollGamepad;
      if (not FInputsSuspended) or (FExternalAppRunning and FExternalAppIsPWA) then
        PollCECLines;
    except
      // Never allow hardware polling exceptions to crash the UI loop
    end;
  finally
    FInPollTick := False;
  end;
end;

procedure TInputManager.PollGamepad;
var
  NowTick: QWord;
  lAction: TNavAction;
{$IFDEF WINDOWS}
  XState: TXInputState;
  JoyInfo: TWinJoyInfoEx;
  UIdx, MaxDevs: UINT;
  GotJoy, KillComboHeld: Boolean;
  NormButtons: DWord;
  DirUp, DirDown, DirLeft, DirRight, HasActivity: Boolean;
  JId: Integer;
{$ENDIF}
{$IFDEF UNIX}
  Ev: TJS_Event;
  BytesRead: ssize_t;
  Err: cint;
  KillComboHeld: Boolean;
{$ENDIF}
begin
  NowTick := GetTickCount64;
  lAction := naNone;

  {$IFDEF WINDOWS}
  GotJoy := False;
  NormButtons := 0;
  DirUp := False;
  DirDown := False;
  DirLeft := False;
  DirRight := False;
  HasActivity := False;

  // 1. Try XInput first (modern Xbox / XInput controllers, fast and crash-free)
  if Assigned(GXInputGetState) then
  begin
    for UIdx := 0 to 3 do
    begin
      FillChar(XState, SizeOf(XState), 0);
      try
        if GXInputGetState(UIdx, @XState) = 0 then
        begin
          GotJoy := True;
          if (XState.Gamepad.wButtons and $1000) <> 0 then NormButtons := NormButtons or 1;   // A
          if (XState.Gamepad.wButtons and $2000) <> 0 then NormButtons := NormButtons or 2;   // B
          if (XState.Gamepad.wButtons and $4000) <> 0 then NormButtons := NormButtons or 4;   // X
          if (XState.Gamepad.wButtons and $8000) <> 0 then NormButtons := NormButtons or 8;   // Y
          if (XState.Gamepad.wButtons and $0100) <> 0 then NormButtons := NormButtons or 16;  // LB
          if (XState.Gamepad.wButtons and $0200) <> 0 then NormButtons := NormButtons or 32;  // RB
          if (XState.Gamepad.wButtons and $0020) <> 0 then NormButtons := NormButtons or 64;  // Back
          if (XState.Gamepad.wButtons and $0010) <> 0 then NormButtons := NormButtons or 128; // Start
          if (XState.Gamepad.wButtons and $0040) <> 0 then NormButtons := NormButtons or 256; // L3
          if (XState.Gamepad.wButtons and $0080) <> 0 then NormButtons := NormButtons or 512; // R3

          DirUp := ((XState.Gamepad.wButtons and $0001) <> 0) or (XState.Gamepad.sThumbLY > 16000);
          DirDown := ((XState.Gamepad.wButtons and $0002) <> 0) or (XState.Gamepad.sThumbLY < -16000);
          DirLeft := ((XState.Gamepad.wButtons and $0004) <> 0) or (XState.Gamepad.sThumbLX < -16000);
          DirRight := ((XState.Gamepad.wButtons and $0008) <> 0) or (XState.Gamepad.sThumbLX > 16000);
          HasActivity := (XState.Gamepad.wButtons <> 0) or DirUp or DirDown or DirLeft or DirRight;
          Break;
        end;
      except
        GXInputGetState := nil;
        Break;
      end;
    end;
  end;

  // 2. Fallback to WinMM joyGetPosEx for legacy DirectInput-only gamepads (throttled & guarded)
  if (not GotJoy) and (not GWinMMDisabled) and Assigned(GWinJoyGetPosEx) then
  begin
    if (FActiveWinMMJoyId >= 0) or (NowTick - FLastWinMMScanTick >= 1000) then
    begin
      try
        MaxDevs := 4;
        if Assigned(GWinJoyGetNumDevs) then
        begin
          MaxDevs := GWinJoyGetNumDevs();
          if MaxDevs > 4 then MaxDevs := 4;
        end;

        if FActiveWinMMJoyId >= 0 then
        begin
          FillChar(JoyInfo, SizeOf(JoyInfo), 0);
          JoyInfo.dwSize := SizeOf(JoyInfo);
          JoyInfo.dwFlags := WIN_JOY_RETURNALL;
          if GWinJoyGetPosEx(UINT(FActiveWinMMJoyId), @JoyInfo) = WIN_JOYERR_NOERROR then
            GotJoy := True
          else
          begin
            FActiveWinMMJoyId := -1;
            FLastWinMMScanTick := NowTick;
          end;
        end
        else
        begin
          FLastWinMMScanTick := NowTick;
          for JId := 0 to Integer(MaxDevs) - 1 do
          begin
            FillChar(JoyInfo, SizeOf(JoyInfo), 0);
            JoyInfo.dwSize := SizeOf(JoyInfo);
            JoyInfo.dwFlags := WIN_JOY_RETURNALL;
            if GWinJoyGetPosEx(UINT(JId), @JoyInfo) = WIN_JOYERR_NOERROR then
            begin
              FActiveWinMMJoyId := JId;
              GotJoy := True;
              Break;
            end;
          end;
        end;
      except
        // Disable WinMM polling if a third-party HID driver faults inside winmm.dll
        GWinMMDisabled := True;
        FActiveWinMMJoyId := -1;
        GotJoy := False;
      end;

      if GotJoy then
      begin
        NormButtons := JoyInfo.dwButtons;
        DirUp := (JoyInfo.dwYpos < 18000) or (JoyInfo.dwPOV = 0);
        DirDown := (JoyInfo.dwYpos > 47000) or (JoyInfo.dwPOV = 18000);
        DirLeft := (JoyInfo.dwXpos < 18000) or (JoyInfo.dwPOV = 27000);
        DirRight := (JoyInfo.dwXpos > 47000) or (JoyInfo.dwPOV = 9000);
        HasActivity := (JoyInfo.dwButtons <> 0) or (JoyInfo.dwPOV <> 65535) or
          (Abs(Int64(JoyInfo.dwXpos) - 32767) > 14000) or
          (Abs(Int64(JoyInfo.dwYpos) - 32767) > 14000);
      end;
    end;
  end;

  FGamepadConnected := GotJoy;
  if GotJoy then
  begin
    if FSyncInitialButtons then
    begin
      FLastGamepadButtons := NormButtons;
      FSyncInitialButtons := False;
      Exit;
    end;

    if FExternalAppRunning and FExternalAppIsPWA then
    begin
      // Back+Start (64+128) held for 350ms or Guide (1024) close the PWA browser
      KillComboHeld :=
        (((NormButtons and (64 or 128)) = (64 or 128)) or ((NormButtons and 1024) <> 0));
      if (NormButtons and 64) <> 0 then
        FStartTapArmed := False;

      if KillComboHeld then
      begin
        FStartTapArmed := False;
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 350 then
        begin
          FKillComboTick := 0;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naKillExternalApp);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;

      // L3 (256) or quick tap on Start alone (128) opens the Virtual Keyboard for the browser
      if ((NormButtons and 256) <> 0) and ((FLastGamepadButtons and 256) = 0) then
      begin
        FStartTapArmed := False;
        FLastGamepadButtons := NormButtons;
        if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
        Exit;
      end;

      if ((NormButtons and 128) <> 0) and ((FLastGamepadButtons and 128) = 0) and ((NormButtons and 64) = 0) then
      begin
        FStartTapTick := NowTick;
        FStartTapArmed := True;
      end
      else if ((NormButtons and 128) = 0) and ((FLastGamepadButtons and 128) <> 0) then
      begin
        if FStartTapArmed and (NowTick - FStartTapTick < 600) then
        begin
          FStartTapArmed := False;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
          Exit;
        end;
        FStartTapArmed := False;
      end;

      FLastGamepadButtons := NormButtons;
      Exit;
    end;

    if FInputsSuspended then
    begin
      // Passive emergency rescue combo while a native game/app is running or PlayOnTV is unfocused:
      // Hold Back+Start (64+128) for 1 second to return PlayOnTV to fullscreen and reclaim gamepad control.
      if (NormButtons and (64 or 128)) = (64 or 128) then
      begin
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 1000 then
        begin
          FKillComboTick := 0;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naReturnToLauncher);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;

      FLastGamepadButtons := NormButtons;
      Exit;
    end;

    if HasActivity then
      SetActiveMode(idmGamepad);

    if NowTick - FLastNavTick > 175 then
    begin
      if DirUp then lAction := naUp
      else if DirDown then lAction := naDown
      else if DirLeft then lAction := naLeft
      else if DirRight then lAction := naRight;

      if lAction <> naNone then
      begin
        FLastNavTick := NowTick;
        if Assigned(FOnNavAction) then FOnNavAction(Self, lAction);
        if FModalPaused then
        begin
          FLastGamepadButtons := NormButtons;
          Exit;
        end;
      end;
    end;

    if ((NormButtons and 1) <> 0) and ((FLastGamepadButtons and 1) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naConfirm);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 2) <> 0) and ((FLastGamepadButtons and 2) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naBack);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 4) <> 0) and ((FLastGamepadButtons and 4) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naNewCategory);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 8) <> 0) and ((FLastGamepadButtons and 8) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naOptions);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 16) <> 0) and ((FLastGamepadButtons and 16) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naPrevTab);
    if ((NormButtons and 32) <> 0) and ((FLastGamepadButtons and 32) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naNextTab);
    if ((NormButtons and 64) <> 0) and ((FLastGamepadButtons and 64) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naSettings);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 128) <> 0) and ((FLastGamepadButtons and 128) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naPowerMenu);
    if FModalPaused then begin FLastGamepadButtons := NormButtons; Exit; end;
    if ((NormButtons and 256) <> 0) and ((FLastGamepadButtons and 256) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naReorder);
    if ((NormButtons and 512) <> 0) and ((FLastGamepadButtons and 512) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naResizeTile);

    FLastGamepadButtons := NormButtons;
  end;
  {$ENDIF}

  {$IFDEF UNIX}
  if FJoyFD < 0 then
    FJoyFD := OpenFirstLinuxJoystick;
  FGamepadConnected := (FJoyFD >= 0);
  if FJoyFD >= 0 then
  begin
    if FSyncInitialButtons then
    begin
      while FpRead(FJoyFD, Ev, SizeOf(Ev)) = SizeOf(Ev) do
      begin
        if ((Ev.evtype and JS_EVENT_BUTTON) <> 0) and (Ev.number < 32) then
        begin
          if Ev.value <> 0 then
            FLinuxJoyBtns := FLinuxJoyBtns or (DWord(1) shl Ev.number)
          else
            FLinuxJoyBtns := FLinuxJoyBtns and (not (DWord(1) shl Ev.number));
        end;
      end;
      FPrevLinuxJoyBtns := FLinuxJoyBtns;
      FSyncInitialButtons := False;
      Exit;
    end;

    BytesRead := FpRead(FJoyFD, Ev, SizeOf(Ev));
    while BytesRead = SizeOf(Ev) do
    begin
      if (Ev.evtype and JS_EVENT_BUTTON) <> 0 then
      begin
        if Ev.number < 32 then
        begin
          if Ev.value <> 0 then
            FLinuxJoyBtns := FLinuxJoyBtns or (DWord(1) shl Ev.number)
          else
            FLinuxJoyBtns := FLinuxJoyBtns and (not (DWord(1) shl Ev.number));
        end;

        if (not FInputsSuspended) and (not FExternalAppRunning) and ((Ev.evtype and JS_EVENT_INIT) = 0) then
        begin
          SetActiveMode(idmGamepad);
          if Ev.value = 1 then
          begin
            lAction := naNone;
            case Ev.number of
              0: lAction := naConfirm;
              1: lAction := naBack;
              2: lAction := naNewCategory;
              3: lAction := naOptions;
              4: lAction := naPrevTab;
              5: lAction := naNextTab;
              6: lAction := naSettings;
              7: lAction := naPowerMenu;
              9: lAction := naReorder;
              10: lAction := naResizeTile;
            end;
            if (lAction <> naNone) and Assigned(FOnNavAction) then
              FOnNavAction(Self, lAction);
          end;
        end;
      end
      else if (not FInputsSuspended) and (not FExternalAppRunning) and ((Ev.evtype and JS_EVENT_AXIS) <> 0) and ((Ev.evtype and JS_EVENT_INIT) = 0) then
      begin
        SetActiveMode(idmGamepad);
        if NowTick - FLastNavTick > 175 then
        begin
          lAction := naNone;
          if (Ev.number in [0, 6]) and (Ev.value < -16000) then lAction := naLeft
          else if (Ev.number in [0, 6]) and (Ev.value > 16000) then lAction := naRight
          else if (Ev.number in [1, 7]) and (Ev.value < -16000) then lAction := naUp
          else if (Ev.number in [1, 7]) and (Ev.value > 16000) then lAction := naDown;

          if (lAction <> naNone) and Assigned(FOnNavAction) then
          begin
            FLastNavTick := NowTick;
            FOnNavAction(Self, lAction);
          end;
        end;
      end;
      BytesRead := FpRead(FJoyFD, Ev, SizeOf(Ev));
    end;

    if BytesRead < 0 then
    begin
      Err := fpgeterrno;
      if (Err <> ESysEAGAIN) and (Err <> 11) then
      begin
        FpClose(FJoyFD);
        FJoyFD := -1;
        FGamepadConnected := False;
        FLinuxJoyBtns := 0;
        FPrevLinuxJoyBtns := 0;
      end;
    end;

    if FExternalAppRunning and FExternalAppIsPWA then
    begin
      // Back+Start (6+7) held for 350ms or Guide (8) close the PWA browser
      KillComboHeld :=
        (((FLinuxJoyBtns and ((1 shl 6) or (1 shl 7))) = ((1 shl 6) or (1 shl 7))) or
         ((FLinuxJoyBtns and (1 shl 8)) <> 0));
      if (FLinuxJoyBtns and (1 shl 6)) <> 0 then
        FStartTapArmed := False;

      if KillComboHeld then
      begin
        FStartTapArmed := False;
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 350 then
        begin
          FKillComboTick := 0;
          FLinuxJoyBtns := 0;
          FPrevLinuxJoyBtns := 0;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naKillExternalApp);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;

      // L3 (bit 9) or quick tap on Start without Back (bit 7) opens the Virtual Keyboard for the browser
      if ((FLinuxJoyBtns and (1 shl 9)) <> 0) and ((FPrevLinuxJoyBtns and (1 shl 9)) = 0) then
      begin
        FStartTapArmed := False;
        FPrevLinuxJoyBtns := FLinuxJoyBtns;
        if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
        Exit;
      end;

      if ((FLinuxJoyBtns and (1 shl 7)) <> 0) and ((FPrevLinuxJoyBtns and (1 shl 7)) = 0) and ((FLinuxJoyBtns and (1 shl 6)) = 0) then
      begin
        FStartTapTick := NowTick;
        FStartTapArmed := True;
      end
      else if ((FLinuxJoyBtns and (1 shl 7)) = 0) and ((FPrevLinuxJoyBtns and (1 shl 7)) <> 0) then
      begin
        if FStartTapArmed and (NowTick - FStartTapTick < 600) then
        begin
          FStartTapArmed := False;
          FPrevLinuxJoyBtns := FLinuxJoyBtns;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
          Exit;
        end;
        FStartTapArmed := False;
      end;
    end
    else if FInputsSuspended then
    begin
      // Passive emergency rescue combo on Linux: Hold Back+Start (6+7) for 1 second
      if (FLinuxJoyBtns and ((1 shl 6) or (1 shl 7))) = ((1 shl 6) or (1 shl 7)) then
      begin
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 1000 then
        begin
          FKillComboTick := 0;
          FLinuxJoyBtns := 0;
          FPrevLinuxJoyBtns := 0;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naReturnToLauncher);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;
    end;
    FPrevLinuxJoyBtns := FLinuxJoyBtns;
  end;
  {$ENDIF}
end;

procedure TInputManager.HandleFormKeyDown(var Key: Word; Shift: TShiftState);
var
  lAction: TNavAction;
begin
  if FExternalAppRunning or FModalPaused then Exit;
  if not FIsLauncherFocused then
  begin
    FIsLauncherFocused := True;
    UpdateSuspensionState;
  end;

  lAction := naNone;
  case Key of
    VK_UP:    begin SetActiveMode(idmKeyboard); lAction := naUp; end;
    VK_DOWN:  begin SetActiveMode(idmKeyboard); lAction := naDown; end;
    VK_LEFT:  begin SetActiveMode(idmKeyboard); lAction := naLeft; end;
    VK_RIGHT: begin SetActiveMode(idmKeyboard); lAction := naRight; end;
    VK_RETURN:begin SetActiveMode(idmKeyboard); lAction := naConfirm; end;
    VK_ESCAPE, VK_BACK: begin SetActiveMode(idmKeyboard); lAction := naBack; end;
    VK_TAB:
      begin
        SetActiveMode(idmKeyboard);
        if ssShift in Shift then lAction := naPrevTab else lAction := naNextTab;
      end;
    Ord('Q'): begin SetActiveMode(idmKeyboard); lAction := naPrevTab; end;
    Ord('E'): begin SetActiveMode(idmKeyboard); lAction := naNextTab; end;
    Ord('M'): begin SetActiveMode(idmKeyboard); lAction := naOptions; end;
    Ord('R'): begin SetActiveMode(idmKeyboard); lAction := naReorder; end;
    Ord('T'): begin SetActiveMode(idmKeyboard); lAction := naResizeTile; end;
    VK_DELETE: begin SetActiveMode(idmKeyboard); lAction := naDelete; end;
    Ord('C'): begin SetActiveMode(idmKeyboard); lAction := naNewCategory; end;
    Ord('S'): begin SetActiveMode(idmKeyboard); lAction := naSettings; end;
    Ord('P'): begin SetActiveMode(idmKeyboard); lAction := naPowerMenu; end;
    Ord('0'), VK_NUMPAD0: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt0; end;
    Ord('1'), VK_NUMPAD1: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt1; end;
    Ord('2'), VK_NUMPAD2: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt2; end;
    Ord('3'), VK_NUMPAD3: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt3; end;
    Ord('4'), VK_NUMPAD4: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt4; end;

    VK_MEDIA_PLAY_PAUSE, VK_SELECT:
      begin SetActiveMode(idmRemote); lAction := naConfirm; end;
    VK_BROWSER_BACK:
      begin SetActiveMode(idmRemote); lAction := naBack; end;
    VK_BROWSER_FORWARD:
      begin SetActiveMode(idmRemote); lAction := naNextTab; end;
    VK_PRIOR, VK_MEDIA_PREV_TRACK:
      begin SetActiveMode(idmRemote); lAction := naPrevTab; end;
    VK_NEXT, VK_MEDIA_NEXT_TRACK:
      begin SetActiveMode(idmRemote); lAction := naNextTab; end;
    VK_F1:
      begin SetActiveMode(idmRemote); lAction := naOptions; end;
    VK_F2:
      begin SetActiveMode(idmRemote); lAction := naNewCategory; end;
    VK_F3:
      begin SetActiveMode(idmRemote); lAction := naSettings; end;
    VK_F4, VK_SLEEP:
      begin SetActiveMode(idmRemote); lAction := naPowerMenu; end;
    VK_F5:
      begin SetActiveMode(idmRemote); lAction := naReorder; end;
    VK_F6:
      begin SetActiveMode(idmRemote); lAction := naResizeTile; end;
  end;

  if lAction <> naNone then
  begin
    Key := 0;
    if Assigned(FOnNavAction) then
      FOnNavAction(Self, lAction);
  end;
end;

{$IFDEF WINDOWS}
finalization
  if GXInputLib <> 0 then
  begin
    FreeLibrary(GXInputLib);
    GXInputLib := 0;
  end;
  if GWinMMLib <> 0 then
  begin
    FreeLibrary(GWinMMLib);
    GWinMMLib := 0;
  end;
{$ENDIF}

end.