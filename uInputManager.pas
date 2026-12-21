unit uInputManager;
{
  Unified 10-foot input manager and built-in mouse/keyboard emulator (zero AntiMicroX).
  - Polls gamepads at ~60 Hz (XInput + WinMM fallback on Windows; /dev/input/js* on Linux).
  - Monitors optional HDMI-CEC remote events via cec-client stdout stream.
  - While an external PWA / mouse-emulated app is focused, translates gamepad sticks/buttons
    and TV remote keys (Win32 WH_KEYBOARD_LL, Linux X11 XGrabKey/XTest, Wayland evdev/uinput)
    into synthetic mouse movement, wheel scrolling, clicks, and system shortcuts.
  - Enforces a Focus Guard so native games never receive duplicate launcher events.
}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, ExtCtrls, LCLType, Process, FileUtil,
  {$IFDEF WINDOWS}
  Windows, Math,
  {$ENDIF}
  {$IFDEF UNIX}
  BaseUnix, ctypes, dynlibs,
  {$ENDIF}
  uTypes;

type
  TNavAction = (
    naNone,
    naUp, naDown, naLeft, naRight,
    naConfirm, naBack,
    naPrevTab, naNextTab,
    naOptions, naReorder, naResizeTile, naDelete, naNewCategory, naSettings, naToggleDesignMode, naContextMenu, naPowerMenu,
    naPowerOpt0, naPowerOpt1, naPowerOpt2, naPowerOpt3, naPowerOpt4, naPowerOpt5,
    naKillExternalApp, naReturnToLauncher, naVirtualKeyboard, naQuickPanel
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
    FBackTapTick: QWord;
    FBackTapArmed: Boolean;
    FXHoldStartTick: QWord;
    FXHoldFired: Boolean;
    // Built-in Gamepad -> Mouse & Keyboard emulation state (zero AntiMicroX dependency)
    FMouseFracX: Double;
    FMouseFracY: Double;
    FLastScrollTick: QWord;
    FLastVolTick: QWord;
    FEmuMouseLeftDown: Boolean;
    FEmuMouseRightDown: Boolean;
    FEmuKeysDown: DWord;
    FEmuWaitReleaseMask: DWord;
    // Built-in TV Remote (HDMI-CEC + IR/USB) -> Mouse & Scroll emulation state
    FRemoteMouseEnabled: Boolean;
    FRemoteMoveDirX: LongInt;
    FRemoteMoveDirY: LongInt;
    FRemoteMoveStreak: Integer;
    FLastRemoteMoveTick: QWord;
    FLastAlphaKeyTick: QWord;
    FPendingRemoteAction: TNavAction;
    {$IFDEF WINDOWS}
    FLastWinMMScanTick: QWord;
    FActiveWinMMJoyId: Integer;
    FWinHookSwallowedVK: array[0..255] of Boolean;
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
    FLinuxAxes: array[0..15] of SmallInt;
    FLinuxAxisSeen: array[0..15] of Boolean;
    FUInputFD: cint;
    FUInputTried: Boolean;
    FX11Lib: TLibHandle;
    FXTestLib: TLibHandle;
    FXDisplay: Pointer;
    FXTestReady: Boolean;
    FXTestTried: Boolean;
    FXRootWin: culong;
    FXRemoteGrabActive: Boolean;
    FXGrabbedCount: Integer;
    FXGrabbedCodes: array[0..31] of Byte;
    FXGrabbedKinds: array[0..31] of Byte;
    FIrEvFDs: array[0..3] of cint;
    FIrEvCount: Integer;
    {$ENDIF}
    {$IFDEF WINDOWS}
    procedure StartWinRemoteHook;
    procedure StopWinRemoteHook;
    function HandleWinRemoteHookKey(VK: DWORD; IsDown: Boolean): Boolean;
    {$ENDIF}
    {$IFDEF UNIX}
    function OpenFirstLinuxJoystick: cint;
    procedure EnsureLinuxVirtualInput;
    procedure CloseLinuxVirtualInput;
    procedure EmitUInputEvent(EvType, Code: cuint16; Val: cint32);
    function IsX11KeycodeGrabbed(KC: Byte): Boolean;
    procedure GrabX11Keycode(KC: Byte);
    procedure UngrabX11Keycode(KC: Byte);
    procedure StartLinuxRemoteGrab;
    procedure StopLinuxRemoteGrab;
    procedure PollLinuxRemoteEvents;
    procedure OpenLinuxIRDevices;
    procedure CloseLinuxIRDevices;
    procedure PollLinuxIRDevices;
    {$ENDIF}
    procedure InjectMouseMove(DX, DY: LongInt);
    procedure InjectMouseButton(IsRight, IsDown: Boolean);
    procedure InjectMouseWheel(DeltaSteps: LongInt);
    procedure InjectVirtualKey(KeySlot: Integer; IsDown: Boolean);
    procedure ReleaseAllEmulatedInputs;
    procedure ResetRemoteMouseState;
    procedure HandleRemoteMouseStep(DirX, DirY: LongInt; IsSlowRepeat: Boolean; NowTick: QWord);
    procedure HandleRemoteClick(IsRight: Boolean);
    procedure HandleRemoteScroll(DeltaSteps: LongInt);
    procedure HandleRemoteEscape;
    procedure HandleRemoteVolume(IsUp: Boolean);
    procedure ProcessGamepadEmulation(
      LX, LY, RX, RY: SmallInt;
      LTDown, RTDown, DUp, DDown, DLeft, DRight: Boolean;
      BtnA, BtnB, BtnX, BtnY, BtnLB, BtnRB: Boolean;
      NowTick: QWord
    );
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

  TWinEmuMouseInput = record
    dx, dy: LongInt;
    mouseData, dwFlags, time: DWORD;
    dwExtraInfo: PtrUInt;
  end;

  TWinEmuKeybdInput = record
    wVk, wScan: WORD;
    dwFlags, time: DWORD;
    dwExtraInfo: PtrUInt;
  end;

  TWinEmuInput = record
    dwType: DWORD;
    case Integer of
      0: (mi: TWinEmuMouseInput);
      1: (ki: TWinEmuKeybdInput);
  end;

  PWinKbdLLHookStruct = ^TWinKbdLLHookStruct;
  TWinKbdLLHookStruct = record
    vkCode: DWORD;
    scanCode: DWORD;
    flags: DWORD;
    time: DWORD;
    dwExtraInfo: PtrUInt;
  end;
{$POP}

  TXInputGetStateFunc = function(dwUserIndex: DWORD; pState: Pointer): DWORD; stdcall;
  TWinJoyGetNumDevsFunc = function: UINT; stdcall;
  TWinJoyGetPosExFunc = function(uJoyID: UINT; pji: Pointer): DWORD; stdcall;
  TWinHookProc = function(nCode: LongInt; wParam: WPARAM; lParam: LPARAM): LRESULT; stdcall;

const
  WIN_JOY_RETURNALL = $000000FF;
  WIN_JOYERR_NOERROR = 0;
  WIN_GA_ROOT = 2;
  WIN_INPUT_MOUSE = 0;
  WIN_INPUT_KEYBOARD = 1;
  WIN_MOUSEEVENTF_MOVE = $0001;
  WIN_MOUSEEVENTF_LEFTDOWN = $0002;
  WIN_MOUSEEVENTF_LEFTUP = $0004;
  WIN_MOUSEEVENTF_RIGHTDOWN = $0008;
  WIN_MOUSEEVENTF_RIGHTUP = $0010;
  WIN_MOUSEEVENTF_WHEEL = $0800;
  WIN_KEYEVENTF_EXTENDEDKEY = $0001;
  WIN_KEYEVENTF_KEYUP = $0002;
  WIN_VK_BROWSER_HOME = $AC;
  WIN_VK_VOLUME_DOWN = $AE;
  WIN_VK_VOLUME_UP = $AF;
  WIN_VK_MEDIA_STOP = $B2;
  WIN_WH_KEYBOARD_LL = 13;
  WIN_LLKHF_INJECTED = $00000010;
  WIN_WM_KEYDOWN = $0100;
  WIN_WM_KEYUP = $0101;
  WIN_WM_SYSKEYDOWN = $0104;
  WIN_WM_SYSKEYUP = $0105;

function WinGetAncestor(hWnd: Windows.HWND; gaFlags: UINT): Windows.HWND; stdcall; external 'user32.dll' name 'GetAncestor';
function WinSendEmuInput(cInputs: UINT; pInputs: Pointer; cbSize: Integer): UINT; stdcall; external 'user32.dll' name 'SendInput';
function WinSetWindowsHookEx(idHook: LongInt; lpfn: TWinHookProc; hMod: Windows.HMODULE; dwThreadId: DWORD): Windows.HHOOK; stdcall; external 'user32.dll' name 'SetWindowsHookExW';
function WinUnhookWindowsHookEx(hhk: Windows.HHOOK): Windows.BOOL; stdcall; external 'user32.dll' name 'UnhookWindowsHookEx';
function WinCallNextHookEx(hhk: Windows.HHOOK; nCode: LongInt; wParam: WPARAM; lParam: LPARAM): LRESULT; stdcall; external 'user32.dll' name 'CallNextHookEx';

var
  GWinGamepadInitDone: Boolean = False;
  GXInputLib: Windows.HMODULE = 0;
  GXInputGetState: TXInputGetStateFunc = nil;
  GWinMMLib: Windows.HMODULE = 0;
  GWinJoyGetNumDevs: TWinJoyGetNumDevsFunc = nil;
  GWinJoyGetPosEx: TWinJoyGetPosExFunc = nil;
  GWinMMDisabled: Boolean = False;
  GWinRemoteHook: Windows.HHOOK = 0;
  GWinRemoteInputMgr: TInputManager = nil;

function WinRemoteKeyboardHookProc(nCode: LongInt; wParam: WPARAM; lParam: LPARAM): LRESULT; stdcall;
var
  PK: PWinKbdLLHookStruct;
  IsDown, IsUp: Boolean;
begin
  if (nCode >= 0) and (GWinRemoteInputMgr <> nil) and (lParam <> 0) then
  begin
    PK := PWinKbdLLHookStruct(lParam);
    if (PK^.flags and WIN_LLKHF_INJECTED) = 0 then
    begin
      IsDown := (wParam = WIN_WM_KEYDOWN) or (wParam = WIN_WM_SYSKEYDOWN);
      IsUp := (wParam = WIN_WM_KEYUP) or (wParam = WIN_WM_SYSKEYUP);
      if IsDown or IsUp then
      begin
        if GWinRemoteInputMgr.HandleWinRemoteHookKey(PK^.vkCode, IsDown) then
          Exit(1);
      end;
    end;
  end;
  Result := WinCallNextHookEx(GWinRemoteHook, nCode, wParam, lParam);
end;

procedure EnsureWinGamepadAPIs;
begin
  if GWinGamepadInitDone then Exit;
  GWinGamepadInitDone := True;
  try
    SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  except
  end;

  // Prefer XInput (native on Windows 8/10/11, zero WinMM/DirectInput driver hooks).
  // Try ordinal #100 (XInputGetStateEx) first so the Xbox Guide button ($0400) is also exposed.
  GXInputLib := LoadLibrary('xinput1_4.dll');
  if GXInputLib = 0 then GXInputLib := LoadLibrary('xinput1_3.dll');
  if GXInputLib = 0 then GXInputLib := LoadLibrary('xinput9_1_0.dll');
  if GXInputLib <> 0 then
  begin
    Pointer(GXInputGetState) := GetProcAddress(GXInputLib, PAnsiChar(100));
    if not Assigned(GXInputGetState) then
      Pointer(GXInputGetState) := GetProcAddress(GXInputLib, 'XInputGetState');
  end;

  // Optional WinMM fallback for legacy DirectInput-only gamepads
  GWinMMLib := LoadLibrary('winmm.dll');
  if GWinMMLib <> 0 then
  begin
    Pointer(GWinJoyGetNumDevs) := GetProcAddress(GWinMMLib, 'joyGetNumDevs');
    Pointer(GWinJoyGetPosEx) := GetProcAddress(GWinMMLib, 'joyGetPosEx');
  end;
end;

function ClampNegSmallInt(V: SmallInt): SmallInt;
var
  N: LongInt;
begin
  N := -LongInt(V);
  if N > 32767 then N := 32767
  else if N < -32767 then N := -32767;
  Result := SmallInt(N);
end;

procedure TInputManager.StartWinRemoteHook;
begin
  if GWinRemoteHook <> 0 then Exit;
  FillChar(FWinHookSwallowedVK, SizeOf(FWinHookSwallowedVK), 0);
  GWinRemoteInputMgr := Self;
  GWinRemoteHook := WinSetWindowsHookEx(WIN_WH_KEYBOARD_LL, @WinRemoteKeyboardHookProc, GetModuleHandle(nil), 0);
  if GWinRemoteHook = 0 then
    GWinRemoteInputMgr := nil;
end;

procedure TInputManager.StopWinRemoteHook;
begin
  if GWinRemoteHook <> 0 then
  begin
    WinUnhookWindowsHookEx(GWinRemoteHook);
    GWinRemoteHook := 0;
  end;
  if GWinRemoteInputMgr = Self then
    GWinRemoteInputMgr := nil;
  FillChar(FWinHookSwallowedVK, SizeOf(FWinHookSwallowedVK), 0);
end;

function TInputManager.HandleWinRemoteHookKey(VK: DWORD; IsDown: Boolean): Boolean;
var
  NowTick: QWord;
  Swallow: Boolean;
begin
  Result := False;
  if not IsDown then
  begin
    if (VK <= 255) and FWinHookSwallowedVK[VK] then
    begin
      FWinHookSwallowedVK[VK] := False;
      Exit(True);
    end;
    Exit(False);
  end;

  if (not (FExternalAppRunning and FExternalAppIsPWA)) or FModalPaused or FIsLauncherFocused then
    Exit(False);

  // Never intercept Ctrl / Alt / Shift shortcuts (Alt+F4, Alt+Tab, Ctrl+W, etc.)
  if (GetAsyncKeyState(VK_CONTROL) < 0) or
     (GetAsyncKeyState(VK_MENU) < 0) or
     (GetAsyncKeyState(VK_SHIFT) < 0) then
    Exit(False);

  NowTick := GetTickCount64;

  // F8 toggles IR/keyboard remote-to-mouse emulation ON/OFF while in PWA mode
  if VK = VK_F8 then
  begin
    FRemoteMouseEnabled := not FRemoteMouseEnabled;
    ResetRemoteMouseState;
    FWinHookSwallowedVK[VK] := True;
    Exit(True);
  end;

  // F9 opens the collapsible right-side Quick Menu over active PWAs
  if VK = VK_F9 then
  begin
    FPendingRemoteAction := naQuickPanel;
    FWinHookSwallowedVK[VK] := True;
    Exit(True);
  end;

  // Track physical keyboard typing so Enter right after typing submits naturally
  if ((VK >= Ord('0')) and (VK <= Ord('9'))) or
     ((VK >= Ord('A')) and (VK <= Ord('Z'))) or
     (VK = VK_SPACE) or (VK = VK_BACK) then
  begin
    FLastAlphaKeyTick := NowTick;
    Exit(False);
  end;

  if not FRemoteMouseEnabled then
    Exit(False);

  Swallow := True;
  case VK of
    VK_UP:    HandleRemoteMouseStep(0, -1, False, NowTick);
    VK_DOWN:  HandleRemoteMouseStep(0, 1, False, NowTick);
    VK_LEFT:  HandleRemoteMouseStep(-1, 0, False, NowTick);
    VK_RIGHT: HandleRemoteMouseStep(1, 0, False, NowTick);
    VK_PRIOR: HandleRemoteScroll(3);   // CH+ / Page Up -> Scroll Up
    VK_NEXT:  HandleRemoteScroll(-3);  // CH- / Page Down -> Scroll Down
    VK_SELECT: HandleRemoteClick(False);
    VK_RETURN:
      begin
        if (FLastAlphaKeyTick > 0) and (NowTick - FLastAlphaKeyTick < 2500) and (FLastRemoteMoveTick < FLastAlphaKeyTick) then
          Swallow := False
        else
          HandleRemoteClick(False);
      end;
    VK_F2, VK_APPS: HandleRemoteClick(True);
    VK_F3, VK_F4:   FPendingRemoteAction := naVirtualKeyboard;
    VK_F1, WIN_VK_BROWSER_HOME, WIN_VK_MEDIA_STOP:
      FPendingRemoteAction := naKillExternalApp;
  else
    Swallow := False;
  end;

  if Swallow then
  begin
    if VK <= 255 then
      FWinHookSwallowedVK[VK] := True;
    Result := True;
  end;
end;
{$ENDIF}

{$IFDEF UNIX}
{$PUSH}
{$PACKRECORDS C}
type
  TJS_Event = packed record
    time: cuint32;
    value: cint16;
    evtype: cuint8;
    number: cuint8;
  end;

  TLinuxInputEvent = record
    tv_sec: clong;
    tv_usec: clong;
    evtype: cuint16;
    code: cuint16;
    value: cint32;
  end;

  TUInputUserDev = record
    name: array[0..79] of AnsiChar;
    id_bustype: cuint16;
    id_vendor: cuint16;
    id_product: cuint16;
    id_version: cuint16;
    ff_effects_max: cuint32;
    absmax: array[0..63] of cint32;
    absmin: array[0..63] of cint32;
    absfuzz: array[0..63] of cint32;
    absflat: array[0..63] of cint32;
  end;

  TXKeyEvent = record
    evtype: cint;
    serial: culong;
    send_event: cint;
    display: Pointer;
    window: culong;
    root: culong;
    subwindow: culong;
    time: culong;
    x, y, x_root, y_root: cint;
    state: cuint;
    keycode: cuint;
    same_screen: cint;
  end;

  TXEventBuf = record
    case Integer of
      0: (evtype: cint);
      1: (xkey: TXKeyEvent);
      2: (pad: array[0..23] of PtrInt);
  end;
{$POP}

  TXOpenDisplayFunc = function(display_name: PAnsiChar): Pointer; cdecl;
  TXCloseDisplayFunc = function(display: Pointer): cint; cdecl;
  TXFlushFunc = function(display: Pointer): cint; cdecl;
  TXSyncFunc = function(display: Pointer; discard: cint): cint; cdecl;
  TXDefaultRootWindowFunc = function(display: Pointer): culong; cdecl;
  TXKeysymToKeycodeFunc = function(display: Pointer; keysym: culong): Byte; cdecl;
  TXGrabKeyFunc = function(display: Pointer; keycode: cint; modifiers: cuint; grab_window: culong; owner_events: cint; pointer_mode, keyboard_mode: cint): cint; cdecl;
  TXUngrabKeyFunc = function(display: Pointer; keycode: cint; modifiers: cuint; grab_window: culong): cint; cdecl;
  TXPendingFunc = function(display: Pointer): cint; cdecl;
  TXNextEventFunc = function(display: Pointer; event_return: Pointer): cint; cdecl;
  TXErrorHandlerProc = function(display: Pointer; error_event: Pointer): cint; cdecl;
  TXSetErrorHandlerFunc = function(handler: TXErrorHandlerProc): TXErrorHandlerProc; cdecl;
  TXTestFakeRelativeMotionFunc = function(display: Pointer; x, y: cint; delay: culong): cint; cdecl;
  TXTestFakeButtonFunc = function(display: Pointer; button: cuint; is_press: cint; delay: culong): cint; cdecl;
  TXTestFakeKeyFunc = function(display: Pointer; keycode: cuint; is_press: cint; delay: culong): cint; cdecl;

const
  JS_EVENT_BUTTON = $01;
  JS_EVENT_AXIS   = $02;
  JS_EVENT_INIT   = $80;

  // Linux kernel uinput & evdev ioctl / event constants (x86_64 & aarch64)
  UI_DEV_CREATE    = $00005501;
  UI_DEV_DESTROY   = $00005502;
  UI_SET_EVBIT     = $40045564;
  UI_SET_KEYBIT    = $40045565;
  UI_SET_RELBIT    = $40045566;
  EVIOCGRAB        = $40044590;
  EVIOCGNAME_128   = $80804506;
  EVIOCGBIT_KEY_64 = $80404521;
  EV_SYN         = $00;
  EV_KEY         = $01;
  EV_REL         = $02;
  SYN_REPORT     = $00;
  REL_X          = $00;
  REL_Y          = $01;
  REL_WHEEL      = $08;
  BTN_LEFT       = $110;
  BTN_RIGHT      = $111;
  KEY_ESC        = 1;
  KEY_ENTER      = 28;
  KEY_F1         = 59;
  KEY_F2         = 60;
  KEY_F3         = 61;
  KEY_F4         = 62;
  KEY_F8         = 66;
  KEY_F9         = 67;
  KEY_OPTION     = 357;
  KEY_AUDIO      = 392;
  KEY_UP         = 103;
  KEY_PAGEUP     = 104;
  KEY_LEFT       = 105;
  KEY_RIGHT      = 106;
  KEY_DOWN       = 108;
  KEY_PAGEDOWN   = 109;
  KEY_VOLUMEDOWN = 114;
  KEY_VOLUMEUP   = 115;
  KEY_COMPOSE    = 127;
  KEY_STOP       = 128;
  KEY_MENU       = 139;
  KEY_BACK       = 158;
  KEY_HOMEPAGE   = 172;
  KEY_EXIT       = 174;
  KEY_OK         = 352;
  KEY_SELECT     = 353;
  KEY_INFO       = 358;
  KEY_RED        = 398;
  KEY_GREEN      = 399;
  KEY_YELLOW     = 400;
  KEY_BLUE       = 401;
  KEY_CHANNELUP  = 402;
  KEY_CHANNELDOWN = 403;
  BUS_USB        = $03;

  // X11 KeySyms & grab masks
  X11_KeyPress            = 2;
  X11_GrabModeAsync       = 1;
  X11_LockMask            = $02;
  X11_Mod2Mask            = $10;
  XK_Return               = $FF0D;
  XK_Escape               = $FF1B;
  XK_Left                 = $FF51;
  XK_Up                   = $FF52;
  XK_Right                = $FF53;
  XK_Down                 = $FF54;
  XK_Page_Up              = $FF55;
  XK_Page_Down            = $FF56;
  XK_Select               = $FF60;
  XK_Menu                 = $FF67;
  XK_F1                   = $FFBE;
  XK_F2                   = $FFBF;
  XK_F3                   = $FFC0;
  XK_F4                   = $FFC1;
  XK_F8                   = $FFC5;
  XK_F9                   = $FFC6;
  XF86XK_AudioLowerVolume = $1008FF11;
  XF86XK_AudioRaiseVolume = $1008FF13;
  XF86XK_AudioStop        = $1008FF15;
  XF86XK_HomePage         = $1008FF18;
  XF86XK_Red              = $1008FFA3;
  XF86XK_Green            = $1008FFA4;
  XF86XK_Yellow           = $1008FFA5;
  XF86XK_Blue             = $1008FFA6;

var
  GXOpenDisplay: TXOpenDisplayFunc = nil;
  GXCloseDisplay: TXCloseDisplayFunc = nil;
  GXFlush: TXFlushFunc = nil;
  GXSync: TXSyncFunc = nil;
  GXDefaultRootWindow: TXDefaultRootWindowFunc = nil;
  GXKeysymToKeycode: TXKeysymToKeycodeFunc = nil;
  GXGrabKey: TXGrabKeyFunc = nil;
  GXUngrabKey: TXUngrabKeyFunc = nil;
  GXPending: TXPendingFunc = nil;
  GXNextEvent: TXNextEventFunc = nil;
  GXSetErrorHandler: TXSetErrorHandlerFunc = nil;
  GXTestFakeRelativeMotion: TXTestFakeRelativeMotionFunc = nil;
  GXTestFakeButton: TXTestFakeButtonFunc = nil;
  GXTestFakeKey: TXTestFakeKeyFunc = nil;

function PlayOnTVX11IgnoreError(display: Pointer; error_event: Pointer): cint; cdecl;
begin
  if (display = nil) or (error_event = nil) then ;
  Result := 0;
end;

function IsLinuxWaylandEnv: Boolean;
begin
  Result := (Trim(SysUtils.GetEnvironmentVariable('WAYLAND_DISPLAY')) <> '') or
            (LowerCase(Trim(SysUtils.GetEnvironmentVariable('XDG_SESSION_TYPE'))) = 'wayland');
end;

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
        FPrevLinuxJoyBtns := 0;
        FillChar(FLinuxAxes, SizeOf(FLinuxAxes), 0);
        FillChar(FLinuxAxisSeen, SizeOf(FLinuxAxisSeen), 0);
        FLastNavTick := GetTickCount64;
        Exit;
      end;
    end;
  end;
end;

procedure TInputManager.EmitUInputEvent(EvType, Code: cuint16; Val: cint32);
var
  Ev: TLinuxInputEvent;
begin
  if FUInputFD < 0 then Exit;
  FillChar(Ev, SizeOf(Ev), 0);
  Ev.evtype := EvType;
  Ev.code := Code;
  Ev.value := Val;
  FpWrite(FUInputFD, Ev, SizeOf(Ev));
end;

procedure TInputManager.EnsureLinuxVirtualInput;
const
  KEY_CODES: array[0..11] of cuint16 = (
    BTN_LEFT, BTN_RIGHT,
    KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT,
    KEY_ENTER, KEY_ESC, KEY_PAGEUP, KEY_PAGEDOWN,
    KEY_VOLUMEDOWN, KEY_VOLUMEUP
  );
var
  PreferWayland: Boolean;

  procedure TryInitXTest;
  begin
    if FXTestTried then Exit;
    FXTestTried := True;
    if Trim(SysUtils.GetEnvironmentVariable('DISPLAY')) = '' then Exit;
    FX11Lib := LoadLibrary('libX11.so.6');
    if FX11Lib = NilHandle then FX11Lib := LoadLibrary('libX11.so');
    FXTestLib := LoadLibrary('libXtst.so.6');
    if FXTestLib = NilHandle then FXTestLib := LoadLibrary('libXtst.so');
    if (FX11Lib = NilHandle) or (FXTestLib = NilHandle) then Exit;

    Pointer(GXOpenDisplay) := GetProcedureAddress(FX11Lib, 'XOpenDisplay');
    Pointer(GXCloseDisplay) := GetProcedureAddress(FX11Lib, 'XCloseDisplay');
    Pointer(GXFlush) := GetProcedureAddress(FX11Lib, 'XFlush');
    Pointer(GXSync) := GetProcedureAddress(FX11Lib, 'XSync');
    Pointer(GXDefaultRootWindow) := GetProcedureAddress(FX11Lib, 'XDefaultRootWindow');
    Pointer(GXKeysymToKeycode) := GetProcedureAddress(FX11Lib, 'XKeysymToKeycode');
    Pointer(GXGrabKey) := GetProcedureAddress(FX11Lib, 'XGrabKey');
    Pointer(GXUngrabKey) := GetProcedureAddress(FX11Lib, 'XUngrabKey');
    Pointer(GXPending) := GetProcedureAddress(FX11Lib, 'XPending');
    Pointer(GXNextEvent) := GetProcedureAddress(FX11Lib, 'XNextEvent');
    Pointer(GXSetErrorHandler) := GetProcedureAddress(FX11Lib, 'XSetErrorHandler');
    Pointer(GXTestFakeRelativeMotion) := GetProcedureAddress(FXTestLib, 'XTestFakeRelativeMotionEvent');
    Pointer(GXTestFakeButton) := GetProcedureAddress(FXTestLib, 'XTestFakeButtonEvent');
    Pointer(GXTestFakeKey) := GetProcedureAddress(FXTestLib, 'XTestFakeKeyEvent');

    if Assigned(GXOpenDisplay) and Assigned(GXCloseDisplay) and Assigned(GXFlush) and
       Assigned(GXKeysymToKeycode) and Assigned(GXTestFakeRelativeMotion) and
       Assigned(GXTestFakeButton) and Assigned(GXTestFakeKey) then
    begin
      FXDisplay := GXOpenDisplay(nil);
      FXTestReady := (FXDisplay <> nil);
    end;
  end;

  procedure TryInitUInput;
  var
    FD: cint;
    UDev: TUInputUserDev;
    DevName: AnsiString;
    I: Integer;
  begin
    if FUInputTried then Exit;
    FUInputTried := True;
    FD := FpOpen('/dev/uinput', O_WRONLY or O_NONBLOCK);
    if FD < 0 then
      FD := FpOpen('/dev/input/uinput', O_WRONLY or O_NONBLOCK);
    if FD < 0 then Exit;

    if (FpIOCtl(FD, TIOCtlRequest(UI_SET_EVBIT), Pointer(PtrUInt(EV_KEY))) < 0) or
       (FpIOCtl(FD, TIOCtlRequest(UI_SET_EVBIT), Pointer(PtrUInt(EV_REL))) < 0) or
       (FpIOCtl(FD, TIOCtlRequest(UI_SET_RELBIT), Pointer(PtrUInt(REL_X))) < 0) or
       (FpIOCtl(FD, TIOCtlRequest(UI_SET_RELBIT), Pointer(PtrUInt(REL_Y))) < 0) or
       (FpIOCtl(FD, TIOCtlRequest(UI_SET_RELBIT), Pointer(PtrUInt(REL_WHEEL))) < 0) then
    begin
      FpClose(FD);
      Exit;
    end;

    for I := Low(KEY_CODES) to High(KEY_CODES) do
      FpIOCtl(FD, TIOCtlRequest(UI_SET_KEYBIT), Pointer(PtrUInt(KEY_CODES[I])));

    FillChar(UDev, SizeOf(UDev), 0);
    DevName := 'PlayOnTV Virtual Gamepad Mouse';
    for I := 1 to Length(DevName) do
      if I < SizeOf(UDev.name) then
        UDev.name[I - 1] := DevName[I];
    UDev.id_bustype := BUS_USB;
    UDev.id_vendor := $1209;
    UDev.id_product := $5054;
    UDev.id_version := 1;

    if (FpWrite(FD, UDev, SizeOf(UDev)) < SizeOf(UDev)) or
       (FpIOCtl(FD, TIOCtlRequest(UI_DEV_CREATE), nil) < 0) then
    begin
      FpClose(FD);
      Exit;
    end;

    FUInputFD := FD;
  end;

begin
  if FXTestReady or (FUInputFD >= 0) then Exit;
  PreferWayland := IsLinuxWaylandEnv;
  if PreferWayland then
  begin
    TryInitUInput;
    if FUInputFD < 0 then TryInitXTest;
  end
  else
  begin
    TryInitXTest;
    if not FXTestReady then TryInitUInput;
  end;
end;

function TInputManager.IsX11KeycodeGrabbed(KC: Byte): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (not FXRemoteGrabActive) or (KC = 0) then Exit;
  for I := 0 to FXGrabbedCount - 1 do
    if FXGrabbedCodes[I] = KC then
      Exit(True);
end;

procedure TInputManager.GrabX11Keycode(KC: Byte);
begin
  if (FXDisplay = nil) or (FXRootWin = 0) or (KC = 0) or (not Assigned(GXGrabKey)) then Exit;
  GXGrabKey(FXDisplay, cint(KC), 0, FXRootWin, 0, X11_GrabModeAsync, X11_GrabModeAsync);
  GXGrabKey(FXDisplay, cint(KC), X11_Mod2Mask, FXRootWin, 0, X11_GrabModeAsync, X11_GrabModeAsync);
  GXGrabKey(FXDisplay, cint(KC), X11_LockMask, FXRootWin, 0, X11_GrabModeAsync, X11_GrabModeAsync);
  GXGrabKey(FXDisplay, cint(KC), X11_Mod2Mask or X11_LockMask, FXRootWin, 0, X11_GrabModeAsync, X11_GrabModeAsync);
end;

procedure TInputManager.UngrabX11Keycode(KC: Byte);
begin
  if (FXDisplay = nil) or (FXRootWin = 0) or (KC = 0) or (not Assigned(GXUngrabKey)) then Exit;
  GXUngrabKey(FXDisplay, cint(KC), 0, FXRootWin);
  GXUngrabKey(FXDisplay, cint(KC), X11_Mod2Mask, FXRootWin);
  GXUngrabKey(FXDisplay, cint(KC), X11_LockMask, FXRootWin);
  GXUngrabKey(FXDisplay, cint(KC), X11_Mod2Mask or X11_LockMask, FXRootWin);
end;

procedure TInputManager.OpenLinuxIRDevices;
var
  I, FD: Integer;
  DevPath, LowName: string;
  NameBuf: array[0..127] of AnsiChar;
  KeyBits: array[0..63] of Byte;
  IsRemoteDev: Boolean;

  function HasKeyBit(Code: Integer): Boolean;
  begin
    Result := (Code >= 0) and (Code < 512) and ((KeyBits[Code shr 3] and (1 shl (Code and 7))) <> 0);
  end;
begin
  if FIrEvCount > 0 then Exit;
  for I := 0 to 31 do
  begin
    if FIrEvCount >= 4 then Break;
    DevPath := '/dev/input/event' + IntToStr(I);
    if not FileExists(DevPath) then Continue;
    FD := FpOpen(DevPath, O_RDONLY or O_NONBLOCK);
    if FD < 0 then Continue;

    FillChar(NameBuf, SizeOf(NameBuf), 0);
    FillChar(KeyBits, SizeOf(KeyBits), 0);
    FpIOCtl(FD, TIOCtlRequest(EVIOCGNAME_128), @NameBuf[0]);
    FpIOCtl(FD, TIOCtlRequest(EVIOCGBIT_KEY_64), @KeyBits[0]);
    LowName := LowerCase(Trim(StrPas(PAnsiChar(@NameBuf[0]))));

    // Skip our own virtual uinput device
    if Pos('playontv', LowName) > 0 then
    begin
      FpClose(FD);
      Continue;
    end;

    IsRemoteDev :=
      HasKeyBit(KEY_CHANNELUP) or HasKeyBit(KEY_CHANNELDOWN) or
      HasKeyBit(KEY_OK) or HasKeyBit(KEY_RED) or
      ((HasKeyBit(KEY_UP) or HasKeyBit(KEY_PAGEUP)) and
       ((Pos('remote', LowName) > 0) or (Pos('lirc', LowName) > 0) or
        (Pos('flirc', LowName) > 0) or (Pos('cec', LowName) > 0) or
        (Pos('airmouse', LowName) > 0) or (Pos('consumer', LowName) > 0) or
        (Pos('mce', LowName) > 0) or (Pos('rc-', LowName) > 0) or
        (Pos('ir ', LowName) > 0) or (Pos(' ir', LowName) > 0)));

    if IsRemoteDev then
    begin
      FpIOCtl(FD, TIOCtlRequest(EVIOCGRAB), Pointer(PtrUInt(1)));
      FIrEvFDs[FIrEvCount] := FD;
      Inc(FIrEvCount);
    end
    else
      FpClose(FD);
  end;
end;

procedure TInputManager.CloseLinuxIRDevices;
var
  I: Integer;
begin
  for I := 0 to FIrEvCount - 1 do
  begin
    if FIrEvFDs[I] >= 0 then
    begin
      FpIOCtl(FIrEvFDs[I], TIOCtlRequest(EVIOCGRAB), nil);
      FpClose(FIrEvFDs[I]);
      FIrEvFDs[I] := -1;
    end;
  end;
  FIrEvCount := 0;
end;

procedure TInputManager.StartLinuxRemoteGrab;
var
  PrevErrHandler: TXErrorHandlerProc;

  procedure AddGrabKey(Sym: culong; Kind: Byte);
  var
    KC: Byte;
    J: Integer;
  begin
    if (FXGrabbedCount >= 32) or (FXDisplay = nil) then Exit;
    KC := GXKeysymToKeycode(FXDisplay, Sym);
    if KC = 0 then Exit;
    for J := 0 to FXGrabbedCount - 1 do
      if FXGrabbedCodes[J] = KC then Exit;
    FXGrabbedCodes[FXGrabbedCount] := KC;
    FXGrabbedKinds[FXGrabbedCount] := Kind;
    Inc(FXGrabbedCount);
    GrabX11Keycode(KC);
  end;
begin
  StopLinuxRemoteGrab;
  EnsureLinuxVirtualInput;

  if FXTestReady and Assigned(GXDefaultRootWindow) and Assigned(GXGrabKey) and
     Assigned(GXUngrabKey) and Assigned(GXPending) and Assigned(GXNextEvent) then
  begin
    FXRootWin := GXDefaultRootWindow(FXDisplay);
    if FXRootWin <> 0 then
    begin
      PrevErrHandler := nil;
      if Assigned(GXSetErrorHandler) then
        PrevErrHandler := GXSetErrorHandler(@PlayOnTVX11IgnoreError);
      try
        FXGrabbedCount := 0;
        AddGrabKey(XK_F8, 11); // Always allow toggling Remote Mouse ON/OFF
        AddGrabKey(XK_F9, 12); // Always allow opening the Quick Panel over active PWAs
        if FRemoteMouseEnabled then
        begin
          AddGrabKey(XK_Up, 1);
          AddGrabKey(XK_Down, 2);
          AddGrabKey(XK_Left, 3);
          AddGrabKey(XK_Right, 4);
          AddGrabKey(XK_Page_Up, 5);
          AddGrabKey(XK_Page_Down, 6);
          AddGrabKey(XK_Select, 7);
          AddGrabKey(XK_Return, 7);
          AddGrabKey(XK_F2, 8);
          AddGrabKey(XK_Menu, 8);
          AddGrabKey(XF86XK_Red, 8);
          AddGrabKey(XK_F3, 9);
          AddGrabKey(XK_F4, 9);
          AddGrabKey(XF86XK_Yellow, 9);
          AddGrabKey(XF86XK_Green, 9);
          AddGrabKey(XK_F1, 10);
          AddGrabKey(XF86XK_HomePage, 10);
          AddGrabKey(XF86XK_AudioStop, 10);
          AddGrabKey(XF86XK_Blue, 10);
        end;
        FXRemoteGrabActive := True;
        if Assigned(GXSync) then
          GXSync(FXDisplay, 0)
        else
          GXFlush(FXDisplay);
      finally
        if Assigned(GXSetErrorHandler) then
          GXSetErrorHandler(PrevErrHandler);
      end;
    end;
  end
  else
  begin
    // Wayland (or non-X11 Linux): grab detected IR / TV Remote evdev devices directly
    if FRemoteMouseEnabled then
      OpenLinuxIRDevices;
  end;
end;

procedure TInputManager.StopLinuxRemoteGrab;
var
  I: Integer;
  Ev: TXEventBuf;
begin
  if FXRemoteGrabActive and (FXDisplay <> nil) then
  begin
    for I := 0 to FXGrabbedCount - 1 do
      UngrabX11Keycode(FXGrabbedCodes[I]);
    FXGrabbedCount := 0;
    FXRemoteGrabActive := False;
    Ev := Default(TXEventBuf);
    if Assigned(GXPending) and Assigned(GXNextEvent) then
      while GXPending(FXDisplay) > 0 do
        GXNextEvent(FXDisplay, @Ev);
    if Assigned(GXFlush) then
      GXFlush(FXDisplay);
  end;
  CloseLinuxIRDevices;
end;

procedure TInputManager.PollLinuxIRDevices;
var
  I: Integer;
  Ev: TLinuxInputEvent;
  NowTick: QWord;
begin
  if FIrEvCount = 0 then Exit;
  NowTick := GetTickCount64;
  Ev := Default(TLinuxInputEvent);
  for I := 0 to FIrEvCount - 1 do
  begin
    if FIrEvFDs[I] < 0 then Continue;
    while FpRead(FIrEvFDs[I], Ev, SizeOf(Ev)) = SizeOf(Ev) do
    begin
      if (Ev.evtype = EV_KEY) and ((Ev.value = 1) or (Ev.value = 2)) then
      begin
        if Ev.code = KEY_F8 then
        begin
          if Ev.value = 1 then
          begin
            FRemoteMouseEnabled := not FRemoteMouseEnabled;
            ResetRemoteMouseState;
          end;
          Continue;
        end;
        if (Ev.code = KEY_F9) or (Ev.code = KEY_OPTION) or (Ev.code = KEY_AUDIO) then
        begin
          if Ev.value = 1 then FPendingRemoteAction := naQuickPanel;
          Continue;
        end;
        if not FRemoteMouseEnabled then Continue;

        if FIsLauncherFocused then
        begin
          if (Ev.value = 1) and ((Ev.code = KEY_EXIT) or (Ev.code = KEY_STOP) or (Ev.code = KEY_HOMEPAGE) or (Ev.code = KEY_BLUE) or (Ev.code = KEY_F1)) then
            FPendingRemoteAction := naKillExternalApp;
          Continue;
        end;

        case Ev.code of
          KEY_UP:          HandleRemoteMouseStep(0, -1, False, NowTick);
          KEY_DOWN:        HandleRemoteMouseStep(0, 1, False, NowTick);
          KEY_LEFT:        HandleRemoteMouseStep(-1, 0, False, NowTick);
          KEY_RIGHT:       HandleRemoteMouseStep(1, 0, False, NowTick);
          KEY_CHANNELUP, KEY_PAGEUP:     HandleRemoteScroll(3);
          KEY_CHANNELDOWN, KEY_PAGEDOWN: HandleRemoteScroll(-3);
          KEY_OK, KEY_SELECT, KEY_ENTER:
            if Ev.value = 1 then HandleRemoteClick(False);
          KEY_RED, KEY_F2, KEY_COMPOSE:
            if Ev.value = 1 then HandleRemoteClick(True);
          KEY_BACK, KEY_ESC:
            if Ev.value = 1 then HandleRemoteEscape;
          KEY_VOLUMEUP:    HandleRemoteVolume(True);
          KEY_VOLUMEDOWN:  HandleRemoteVolume(False);
          KEY_YELLOW, KEY_GREEN, KEY_INFO, KEY_MENU, KEY_F3, KEY_F4:
            if Ev.value = 1 then FPendingRemoteAction := naVirtualKeyboard;
          KEY_EXIT, KEY_STOP, KEY_HOMEPAGE, KEY_BLUE, KEY_F1:
            if Ev.value = 1 then FPendingRemoteAction := naKillExternalApp;
        end;
      end;
    end;
  end;
end;

procedure TInputManager.PollLinuxRemoteEvents;
var
  Ev: TXEventBuf;
  I: Integer;
  Kind: Byte;
  NowTick: QWord;
begin
  if FXRemoteGrabActive and (FXDisplay <> nil) and Assigned(GXPending) and Assigned(GXNextEvent) then
  begin
    NowTick := GetTickCount64;
    Ev := Default(TXEventBuf);
    while GXPending(FXDisplay) > 0 do
    begin
      GXNextEvent(FXDisplay, @Ev);
      if Ev.evtype = X11_KeyPress then
      begin
        Kind := 0;
        for I := 0 to FXGrabbedCount - 1 do
          if FXGrabbedCodes[I] = Byte(Ev.xkey.keycode) then
          begin
            Kind := FXGrabbedKinds[I];
            Break;
          end;
        if FIsLauncherFocused then
        begin
          if Kind = 10 then
            FPendingRemoteAction := naKillExternalApp;
          Continue;
        end;
        case Kind of
          1: HandleRemoteMouseStep(0, -1, False, NowTick);
          2: HandleRemoteMouseStep(0, 1, False, NowTick);
          3: HandleRemoteMouseStep(-1, 0, False, NowTick);
          4: HandleRemoteMouseStep(1, 0, False, NowTick);
          5: HandleRemoteScroll(3);
          6: HandleRemoteScroll(-3);
          7: HandleRemoteClick(False);
          8: HandleRemoteClick(True);
          9: FPendingRemoteAction := naVirtualKeyboard;
          10: FPendingRemoteAction := naKillExternalApp;
          11:
            begin
              FRemoteMouseEnabled := not FRemoteMouseEnabled;
              ResetRemoteMouseState;
              StartLinuxRemoteGrab;
              Break;
            end;
          12: FPendingRemoteAction := naQuickPanel;
        end;
      end;
    end;
  end
  else
    PollLinuxIRDevices;
end;

procedure TInputManager.CloseLinuxVirtualInput;
begin
  StopLinuxRemoteGrab;
  if FUInputFD >= 0 then
  begin
    FpIOCtl(FUInputFD, TIOCtlRequest(UI_DEV_DESTROY), nil);
    FpClose(FUInputFD);
    FUInputFD := -1;
  end;
  if (FXDisplay <> nil) and Assigned(GXCloseDisplay) then
  begin
    GXCloseDisplay(FXDisplay);
    FXDisplay := nil;
  end;
  FXTestReady := False;
  FXRootWin := 0;
  if FXTestLib <> NilHandle then
  begin
    UnloadLibrary(FXTestLib);
    FXTestLib := NilHandle;
  end;
  if FX11Lib <> NilHandle then
  begin
    UnloadLibrary(FX11Lib);
    FX11Lib := NilHandle;
  end;
end;
{$ENDIF}

procedure TInputManager.InjectMouseMove(DX, DY: LongInt);
{$IFDEF WINDOWS}
var
  Inp: TWinEmuInput;
begin
  if (DX = 0) and (DY = 0) then Exit;
  FillChar(Inp, SizeOf(Inp), 0);
  Inp.dwType := WIN_INPUT_MOUSE;
  Inp.mi.dx := DX;
  Inp.mi.dy := DY;
  Inp.mi.dwFlags := WIN_MOUSEEVENTF_MOVE;
  WinSendEmuInput(1, @Inp, SizeOf(TWinEmuInput));
end;
{$ELSE}
begin
  if (DX = 0) and (DY = 0) then Exit;
  EnsureLinuxVirtualInput;
  if FXTestReady then
  begin
    GXTestFakeRelativeMotion(FXDisplay, cint(DX), cint(DY), 0);
    GXFlush(FXDisplay);
  end
  else if FUInputFD >= 0 then
  begin
    if DX <> 0 then EmitUInputEvent(EV_REL, REL_X, cint32(DX));
    if DY <> 0 then EmitUInputEvent(EV_REL, REL_Y, cint32(DY));
    EmitUInputEvent(EV_SYN, SYN_REPORT, 0);
  end;
end;
{$ENDIF}

procedure TInputManager.InjectMouseButton(IsRight, IsDown: Boolean);
{$IFDEF WINDOWS}
var
  Inp: TWinEmuInput;
begin
  FillChar(Inp, SizeOf(Inp), 0);
  Inp.dwType := WIN_INPUT_MOUSE;
  if IsRight then
  begin
    if IsDown then Inp.mi.dwFlags := WIN_MOUSEEVENTF_RIGHTDOWN
    else Inp.mi.dwFlags := WIN_MOUSEEVENTF_RIGHTUP;
  end
  else
  begin
    if IsDown then Inp.mi.dwFlags := WIN_MOUSEEVENTF_LEFTDOWN
    else Inp.mi.dwFlags := WIN_MOUSEEVENTF_LEFTUP;
  end;
  WinSendEmuInput(1, @Inp, SizeOf(TWinEmuInput));
end;
{$ELSE}
var
  BtnX: cuint;
  BtnCode: cuint16;
begin
  EnsureLinuxVirtualInput;
  if FXTestReady then
  begin
    if IsRight then BtnX := 3 else BtnX := 1;
    GXTestFakeButton(FXDisplay, BtnX, Ord(IsDown), 0);
    GXFlush(FXDisplay);
  end
  else if FUInputFD >= 0 then
  begin
    if IsRight then BtnCode := BTN_RIGHT else BtnCode := BTN_LEFT;
    EmitUInputEvent(EV_KEY, BtnCode, Ord(IsDown));
    EmitUInputEvent(EV_SYN, SYN_REPORT, 0);
  end;
end;
{$ENDIF}

procedure TInputManager.InjectMouseWheel(DeltaSteps: LongInt);
{$IFDEF WINDOWS}
var
  Inp: TWinEmuInput;
begin
  if DeltaSteps = 0 then Exit;
  FillChar(Inp, SizeOf(Inp), 0);
  Inp.dwType := WIN_INPUT_MOUSE;
  Inp.mi.mouseData := DWORD(LongInt(DeltaSteps * 120));
  Inp.mi.dwFlags := WIN_MOUSEEVENTF_WHEEL;
  WinSendEmuInput(1, @Inp, SizeOf(TWinEmuInput));
end;
{$ELSE}
var
  BtnX: cuint;
  StepIdx: LongInt;
begin
  if DeltaSteps = 0 then Exit;
  EnsureLinuxVirtualInput;
  if FXTestReady then
  begin
    if DeltaSteps > 0 then BtnX := 4 else BtnX := 5;
    for StepIdx := 1 to Abs(DeltaSteps) do
    begin
      GXTestFakeButton(FXDisplay, BtnX, 1, 0);
      GXTestFakeButton(FXDisplay, BtnX, 0, 0);
    end;
    GXFlush(FXDisplay);
  end
  else if FUInputFD >= 0 then
  begin
    EmitUInputEvent(EV_REL, REL_WHEEL, cint32(DeltaSteps));
    EmitUInputEvent(EV_SYN, SYN_REPORT, 0);
  end;
end;
{$ENDIF}

procedure TInputManager.InjectVirtualKey(KeySlot: Integer; IsDown: Boolean);
{$IFDEF WINDOWS}
var
  Inp: TWinEmuInput;
  VK: WORD;
  ExtFlag: DWORD;
begin
  VK := 0;
  ExtFlag := 0;
  case KeySlot of
    0: begin VK := VK_UP; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    1: begin VK := VK_DOWN; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    2: begin VK := VK_LEFT; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    3: begin VK := VK_RIGHT; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    4: VK := VK_RETURN;
    5: VK := VK_ESCAPE;
    6: begin VK := VK_PRIOR; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    7: begin VK := VK_NEXT; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    8: begin VK := WIN_VK_VOLUME_DOWN; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
    9: begin VK := WIN_VK_VOLUME_UP; ExtFlag := WIN_KEYEVENTF_EXTENDEDKEY; end;
  end;
  if VK = 0 then Exit;
  FillChar(Inp, SizeOf(Inp), 0);
  Inp.dwType := WIN_INPUT_KEYBOARD;
  Inp.ki.wVk := VK;
  Inp.ki.dwFlags := ExtFlag;
  if not IsDown then
    Inp.ki.dwFlags := Inp.ki.dwFlags or WIN_KEYEVENTF_KEYUP;
  WinSendEmuInput(1, @Inp, SizeOf(TWinEmuInput));
end;
{$ELSE}
var
  Sym: culong;
  KC: Byte;
  UCode: cuint16;
  WasGrabbed: Boolean;
begin
  EnsureLinuxVirtualInput;
  if FXTestReady then
  begin
    Sym := 0;
    case KeySlot of
      0: Sym := XK_Up;
      1: Sym := XK_Down;
      2: Sym := XK_Left;
      3: Sym := XK_Right;
      4: Sym := XK_Return;
      5: Sym := XK_Escape;
      6: Sym := XK_Page_Up;
      7: Sym := XK_Page_Down;
      8: Sym := XF86XK_AudioLowerVolume;
      9: Sym := XF86XK_AudioRaiseVolume;
    end;
    if Sym = 0 then Exit;
    KC := GXKeysymToKeycode(FXDisplay, Sym);
    if KC <> 0 then
    begin
      WasGrabbed := IsX11KeycodeGrabbed(KC);
      if WasGrabbed then
        UngrabX11Keycode(KC);
      GXTestFakeKey(FXDisplay, cuint(KC), Ord(IsDown), 0);
      if WasGrabbed and Assigned(GXSync) then
      begin
        GXSync(FXDisplay, 0);
        GrabX11Keycode(KC);
      end;
      GXFlush(FXDisplay);
    end;
  end
  else if FUInputFD >= 0 then
  begin
    UCode := 0;
    case KeySlot of
      0: UCode := KEY_UP;
      1: UCode := KEY_DOWN;
      2: UCode := KEY_LEFT;
      3: UCode := KEY_RIGHT;
      4: UCode := KEY_ENTER;
      5: UCode := KEY_ESC;
      6: UCode := KEY_PAGEUP;
      7: UCode := KEY_PAGEDOWN;
      8: UCode := KEY_VOLUMEDOWN;
      9: UCode := KEY_VOLUMEUP;
    end;
    if UCode = 0 then Exit;
    EmitUInputEvent(EV_KEY, UCode, Ord(IsDown));
    EmitUInputEvent(EV_SYN, SYN_REPORT, 0);
  end;
end;
{$ENDIF}

procedure TInputManager.ReleaseAllEmulatedInputs;
var
  Slot: Integer;
begin
  if FEmuMouseLeftDown then
  begin
    InjectMouseButton(False, False);
    FEmuMouseLeftDown := False;
  end;
  if FEmuMouseRightDown then
  begin
    InjectMouseButton(True, False);
    FEmuMouseRightDown := False;
  end;
  if FEmuKeysDown <> 0 then
  begin
    for Slot := 0 to 7 do
      if (FEmuKeysDown and (DWord(1) shl Slot)) <> 0 then
        InjectVirtualKey(Slot, False);
    FEmuKeysDown := 0;
  end;
  FMouseFracX := 0.0;
  FMouseFracY := 0.0;
end;

procedure TInputManager.ResetRemoteMouseState;
begin
  FRemoteMoveDirX := 0;
  FRemoteMoveDirY := 0;
  FRemoteMoveStreak := 0;
  FLastRemoteMoveTick := 0;
end;

procedure TInputManager.HandleRemoteMouseStep(DirX, DirY: LongInt; IsSlowRepeat: Boolean; NowTick: QWord);
var
  DeltaTick: QWord;
  StepPx: LongInt;
begin
  if (DirX = 0) and (DirY = 0) then Exit;
  DeltaTick := NowTick - FLastRemoteMoveTick;
  // Cap ultra-fast USB/IR repeat rates (~30Hz max) so cursor speed stays predictable
  if (not IsSlowRepeat) and (DirX = FRemoteMoveDirX) and (DirY = FRemoteMoveDirY) and (DeltaTick < 32) then
    Exit;

  if (DirX = FRemoteMoveDirX) and (DirY = FRemoteMoveDirY) and (DeltaTick <= 360) then
  begin
    if FRemoteMoveStreak < 20 then
      Inc(FRemoteMoveStreak);
  end
  else
  begin
    FRemoteMoveDirX := DirX;
    FRemoteMoveDirY := DirY;
    FRemoteMoveStreak := 0;
  end;

  FLastRemoteMoveTick := NowTick;
  // 16px exact precision on single taps; gentle hold acceleration for fast 1080p/4K traversal
  if IsSlowRepeat then
  begin
    if FRemoteMoveStreak <= 1 then StepPx := 16
    else if FRemoteMoveStreak <= 3 then StepPx := 28
    else StepPx := 44;
  end
  else
  begin
    if FRemoteMoveStreak <= 2 then StepPx := 16
    else if FRemoteMoveStreak <= 6 then StepPx := 24
    else StepPx := 36;
  end;

  InjectMouseMove(DirX * StepPx, DirY * StepPx);
end;

procedure TInputManager.HandleRemoteClick(IsRight: Boolean);
begin
  InjectMouseButton(IsRight, True);
  InjectMouseButton(IsRight, False);
end;

procedure TInputManager.HandleRemoteScroll(DeltaSteps: LongInt);
begin
  InjectMouseWheel(DeltaSteps);
end;

procedure TInputManager.HandleRemoteEscape;
begin
  InjectVirtualKey(5, True);
  InjectVirtualKey(5, False);
end;

procedure TInputManager.HandleRemoteVolume(IsUp: Boolean);
var
  Slot: Integer;
begin
  if IsUp then Slot := 9 else Slot := 8;
  InjectVirtualKey(Slot, True);
  InjectVirtualKey(Slot, False);
end;

procedure TInputManager.ProcessGamepadEmulation(
  LX, LY, RX, RY: SmallInt;
  LTDown, RTDown, DUp, DDown, DLeft, DRight: Boolean;
  BtnA, BtnB, BtnX, BtnY, BtnLB, BtnRB: Boolean;
  NowTick: QWord
);
const
  MOUSE_DEADZONE = 4500.0;
  SCROLL_DEADZONE = 6500.0;
  AXIS_MAX = 32767.0;
var
  FX, FY, Mag, NormMag, SpeedPx: Double;
  DX, DY: LongInt;
  ScrollNorm: Double;
  ScrollInterval: QWord;
  TargetKeys: DWord;
  Slot: Integer;
  WasDown, NowDown: Boolean;
begin
  // 1. Left Stick -> Smooth Mouse Cursor Movement (60Hz radial deadzone + quadratic curve)
  FX := Double(LX);
  FY := Double(LY);
  Mag := Sqrt(FX * FX + FY * FY);
  if Mag > MOUSE_DEADZONE then
  begin
    NormMag := (Mag - MOUSE_DEADZONE) / (AXIS_MAX - MOUSE_DEADZONE);
    if NormMag > 1.0 then NormMag := 1.0;
    // Gentle fine precision near center, snappy ~25 px/tick at full deflection
    SpeedPx := (NormMag * NormMag * 21.5) + (NormMag * 3.5);
    FMouseFracX := FMouseFracX + (FX / Mag) * SpeedPx;
    FMouseFracY := FMouseFracY + (FY / Mag) * SpeedPx;
    DX := Trunc(FMouseFracX);
    DY := Trunc(FMouseFracY);
    if (DX <> 0) or (DY <> 0) then
    begin
      FMouseFracX := FMouseFracX - DX;
      FMouseFracY := FMouseFracY - DY;
      InjectMouseMove(DX, DY);
    end;
  end
  else
  begin
    FMouseFracX := 0.0;
    FMouseFracY := 0.0;
  end;

  // 2. Right Stick Up/Down -> Smooth Mouse Wheel Scroll
  if Abs(Double(RY)) > SCROLL_DEADZONE then
  begin
    ScrollNorm := (Abs(Double(RY)) - SCROLL_DEADZONE) / (AXIS_MAX - SCROLL_DEADZONE);
    if ScrollNorm > 1.0 then ScrollNorm := 1.0;
    ScrollInterval := Round(165.0 - ScrollNorm * 120.0);
    if ScrollInterval < 45 then ScrollInterval := 45;
    if NowTick - FLastScrollTick >= ScrollInterval then
    begin
      FLastScrollTick := NowTick;
      if RY < 0 then
        InjectMouseWheel(1)
      else
        InjectMouseWheel(-1);
    end;
  end;
  if RX = 0 then ;

  // 3. A -> Left Mouse Button, Y -> Right Mouse Button (true hold/drag support)
  if BtnA <> FEmuMouseLeftDown then
  begin
    FEmuMouseLeftDown := BtnA;
    InjectMouseButton(False, BtnA);
  end;
  if BtnY <> FEmuMouseRightDown then
  begin
    FEmuMouseRightDown := BtnY;
    InjectMouseButton(True, BtnY);
  end;

  // 4. D-Pad -> Arrow Keys, X -> Enter, B -> Escape, LB/RB -> Page Up / Page Down
  TargetKeys := 0;
  if DUp then TargetKeys := TargetKeys or (DWord(1) shl 0);
  if DDown then TargetKeys := TargetKeys or (DWord(1) shl 1);
  if DLeft then TargetKeys := TargetKeys or (DWord(1) shl 2);
  if DRight then TargetKeys := TargetKeys or (DWord(1) shl 3);
  if BtnX then TargetKeys := TargetKeys or (DWord(1) shl 4);
  if BtnB then TargetKeys := TargetKeys or (DWord(1) shl 5);
  if BtnLB then TargetKeys := TargetKeys or (DWord(1) shl 6);
  if BtnRB then TargetKeys := TargetKeys or (DWord(1) shl 7);

  if TargetKeys <> FEmuKeysDown then
  begin
    for Slot := 0 to 7 do
    begin
      WasDown := (FEmuKeysDown and (DWord(1) shl Slot)) <> 0;
      NowDown := (TargetKeys and (DWord(1) shl Slot)) <> 0;
      if WasDown <> NowDown then
        InjectVirtualKey(Slot, NowDown);
    end;
    FEmuKeysDown := TargetKeys;
  end;

  // 5. LT / RT -> System Volume Down / Up (paced every 140ms while held)
  if (LTDown or RTDown) and (NowTick - FLastVolTick >= 140) then
  begin
    FLastVolTick := NowTick;
    if LTDown then
    begin
      InjectVirtualKey(8, True);
      InjectVirtualKey(8, False);
    end
    else if RTDown then
    begin
      InjectVirtualKey(9, True);
      InjectVirtualKey(9, False);
    end;
  end;
end;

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
  FBackTapTick := 0;
  FBackTapArmed := False;
  FXHoldStartTick := 0;
  FXHoldFired := False;
  FMouseFracX := 0.0;
  FMouseFracY := 0.0;
  FLastScrollTick := 0;
  FLastVolTick := 0;
  FEmuMouseLeftDown := False;
  FEmuMouseRightDown := False;
  FEmuKeysDown := 0;
  FEmuWaitReleaseMask := 0;
  FRemoteMouseEnabled := True;
  FRemoteMoveDirX := 0;
  FRemoteMoveDirY := 0;
  FRemoteMoveStreak := 0;
  FLastRemoteMoveTick := 0;
  FLastAlphaKeyTick := 0;
  FPendingRemoteAction := naNone;
  {$IFDEF WINDOWS}
  FLastWinMMScanTick := 0;
  FActiveWinMMJoyId := -1;
  FillChar(FWinHookSwallowedVK, SizeOf(FWinHookSwallowedVK), 0);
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
  FPrevLinuxJoyBtns := 0;
  FillChar(FLinuxAxes, SizeOf(FLinuxAxes), 0);
  FillChar(FLinuxAxisSeen, SizeOf(FLinuxAxisSeen), 0);
  FUInputFD := -1;
  FUInputTried := False;
  FX11Lib := NilHandle;
  FXTestLib := NilHandle;
  FXDisplay := nil;
  FXTestReady := False;
  FXTestTried := False;
  FXRootWin := 0;
  FXRemoteGrabActive := False;
  FXGrabbedCount := 0;
  FillChar(FXGrabbedCodes, SizeOf(FXGrabbedCodes), 0);
  FillChar(FXGrabbedKinds, SizeOf(FXGrabbedKinds), 0);
  FIrEvCount := 0;
  FIrEvFDs[0] := -1; FIrEvFDs[1] := -1; FIrEvFDs[2] := -1; FIrEvFDs[3] := -1;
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
  // Disable and release the polling timer first so no tick can race during resource teardown
  if Assigned(FPollTimer) then
    FPollTimer.Enabled := False;
  FreeAndNil(FPollTimer);
  {$IFDEF WINDOWS}
  StopWinRemoteHook;
  {$ENDIF}
  ReleaseAllEmulatedInputs;
  StopCEC;
  {$IFDEF UNIX}
  CloseLinuxVirtualInput;
  if FJoyFD >= 0 then
  begin
    FpClose(FJoyFD);
    FJoyFD := -1;
  end;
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
    FillChar(Buf, SizeOf(Buf), 0);
    Avail := FCECProc.Output.NumBytesAvailable;
    while Avail > 0 do
    begin
      if Avail > SizeOf(Buf) then Avail := SizeOf(Buf);
      BytesRead := FCECProc.Output.Read(Buf[0], Avail);
      if BytesRead <= 0 then Break;
      SetString(Line, PChar(@Buf[0]), BytesRead);
      FCECBuffer := FCECBuffer + Line;
      // Guard against unbounded buffer growth if cec-client emits non-newline chatter
      if Length(FCECBuffer) > 16384 then
        Delete(FCECBuffer, 1, Length(FCECBuffer) - 4096);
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
      if FExternalAppRunning and FExternalAppIsPWA then
      begin
        // Do not inject synthetic mouse/click events onto PlayOnTV while the launch overlay is still foreground
        if FIsLauncherFocused then
        begin
          if ((LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 160)) and
             ((Pos('exit', LowLine) > 0) or (Pos('stop', LowLine) > 0) or
              (Pos('home', LowLine) > 0) or (Pos('root menu', LowLine) > 0) or
              (Pos('blue', LowLine) > 0) or (Pos('f1', LowLine) > 0)) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            SetActiveMode(idmRemote);
            ReleaseAllEmulatedInputs;
            if Assigned(FOnNavAction) then
              FOnNavAction(Self, naKillExternalApp);
          end;
        end
        else
        // In PWA / Built-in Mouse mode, allow responsive 60ms repeats for arrows & CH+/CH- scroll,
        // while keeping 160ms debounce on clicks, Virtual Keyboard, and Close buttons.
        if (Pos('channel up', LowLine) > 0) or (Pos('page up', LowLine) > 0) then
        begin
          if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 75) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            SetActiveMode(idmRemote);
            HandleRemoteScroll(3);
          end;
        end
        else if (Pos('channel down', LowLine) > 0) or (Pos('page down', LowLine) > 0) then
        begin
          if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 75) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            SetActiveMode(idmRemote);
            HandleRemoteScroll(-3);
          end;
        end
        else if Pos('volume up', LowLine) > 0 then
        begin
          if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 90) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            HandleRemoteVolume(True);
          end;
        end
        else if Pos('volume down', LowLine) > 0 then
        begin
          if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 90) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            HandleRemoteVolume(False);
          end;
        end
        else if (Pos('up', LowLine) > 0) or (Pos('down', LowLine) > 0) or
                (Pos('left', LowLine) > 0) or (Pos('right', LowLine) > 0) then
        begin
          if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 55) then
          begin
            FLastCECKey := LowLine;
            FLastCECTick := NowTick;
            SetActiveMode(idmRemote);
            if Pos('up', LowLine) > 0 then HandleRemoteMouseStep(0, -1, True, NowTick)
            else if Pos('down', LowLine) > 0 then HandleRemoteMouseStep(0, 1, True, NowTick)
            else if Pos('left', LowLine) > 0 then HandleRemoteMouseStep(-1, 0, True, NowTick)
            else if Pos('right', LowLine) > 0 then HandleRemoteMouseStep(1, 0, True, NowTick);
          end;
        end
        else if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 160) then
        begin
          FLastCECKey := LowLine;
          FLastCECTick := NowTick;
          lAction := naNone;
          if (Pos('select', LowLine) > 0) or (Pos('enter', LowLine) > 0) then
          begin
            SetActiveMode(idmRemote);
            HandleRemoteClick(False);
          end
          else if (Pos('red', LowLine) > 0) or (Pos('f2', LowLine) > 0) then
          begin
            SetActiveMode(idmRemote);
            HandleRemoteClick(True);
          end
          else if (Pos('return', LowLine) > 0) or (Pos('clear', LowLine) > 0) or (Pos('back', LowLine) > 0) then
          begin
            SetActiveMode(idmRemote);
            HandleRemoteEscape;
          end
          else if (Pos('exit', LowLine) > 0) or (Pos('stop', LowLine) > 0) or
                  (Pos('home', LowLine) > 0) or (Pos('root menu', LowLine) > 0) or
                  (Pos('blue', LowLine) > 0) or (Pos('f1', LowLine) > 0) then
            lAction := naKillExternalApp
          else if (Pos('sound select', LowLine) > 0) or (Pos('top menu', LowLine) > 0) or
                  (Pos('contents menu', LowLine) > 0) or (Pos('f9', LowLine) > 0) then
            lAction := naQuickPanel
          else if (Pos('yellow', LowLine) > 0) or (Pos('green', LowLine) > 0) or
                  (Pos('info', LowLine) > 0) or (Pos('setup', LowLine) > 0) or
                  (Pos('text', LowLine) > 0) or (Pos('subtitle', LowLine) > 0) or
                  (Pos('f3', LowLine) > 0) or (Pos('f4', LowLine) > 0) then
            lAction := naVirtualKeyboard;

          if lAction <> naNone then
          begin
            SetActiveMode(idmRemote);
            ReleaseAllEmulatedInputs;
            if Assigned(FOnNavAction) then
              FOnNavAction(Self, lAction);
          end;
        end;
      end
      else if (LowLine <> FLastCECKey) or (NowTick - FLastCECTick > 160) then
      begin
        FLastCECKey := LowLine;
        FLastCECTick := NowTick;
        lAction := naNone;
        // Check compound names (channel up/down) before plain up/down!
        if (Pos('channel up', LowLine) > 0) or (Pos('page up', LowLine) > 0) then lAction := naNextTab
        else if (Pos('channel down', LowLine) > 0) or (Pos('page down', LowLine) > 0) then lAction := naPrevTab
        else if Pos('up', LowLine) > 0 then lAction := naUp
        else if Pos('down', LowLine) > 0 then lAction := naDown
        else if Pos('left', LowLine) > 0 then lAction := naLeft
        else if Pos('right', LowLine) > 0 then lAction := naRight
        else if (Pos('select', LowLine) > 0) or (Pos('enter', LowLine) > 0) then lAction := naConfirm
        else if (Pos('exit', LowLine) > 0) or (Pos('return', LowLine) > 0) or (Pos('clear', LowLine) > 0) then lAction := naBack
        else if (Pos('f2', LowLine) > 0) or (Pos('red', LowLine) > 0) then lAction := naOptions
        else if (Pos('f3', LowLine) > 0) or (Pos('green', LowLine) > 0) then lAction := naNewCategory
        else if (Pos('f4', LowLine) > 0) or (Pos('yellow', LowLine) > 0) then lAction := naSettings
        else if (Pos('info', LowLine) > 0) or (Pos('display', LowLine) > 0) or (Pos('contents menu', LowLine) > 0) then lAction := naContextMenu
        else if (Pos('sound select', LowLine) > 0) or (Pos('top menu', LowLine) > 0) or (Pos('setup', LowLine) > 0) or (Pos('f9', LowLine) > 0) then lAction := naQuickPanel
        else if (Pos('f1', LowLine) > 0) or (Pos('blue', LowLine) > 0) or (Pos('standby', LowLine) > 0) or (Pos('power', LowLine) > 0) then lAction := naPowerMenu;

        if lAction <> naNone then
        begin
          SetActiveMode(idmRemote);
          if Assigned(FOnNavAction) then
            FOnNavAction(Self, lAction);
          if FModalPaused then Break;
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
  if (not ARunning) or (not AIsPWA) then
  begin
    ReleaseAllEmulatedInputs;
    {$IFDEF WINDOWS}
    StopWinRemoteHook;
    {$ELSE}
    StopLinuxRemoteGrab;
    {$ENDIF}
  end;
  FExternalAppRunning := ARunning;
  FExternalAppIsPWA := ARunning and AIsPWA;
  FKillComboTick := 0;
  FStartTapTick := 0;
  FStartTapArmed := False;
  FBackTapTick := 0;
  FBackTapArmed := False;
  FXHoldStartTick := 0;
  FXHoldFired := False;
  FPendingRemoteAction := naNone;
  ResetRemoteMouseState;
  FSyncInitialButtons := True;
  if FExternalAppRunning and FExternalAppIsPWA then
  begin
    FEmuWaitReleaseMask := $FFFFFFFF;
    FRemoteMouseEnabled := True;
    FLastAlphaKeyTick := 0;
    if not FModalPaused then
    begin
      {$IFDEF WINDOWS}
      StartWinRemoteHook;
      {$ELSE}
      StartLinuxRemoteGrab;
      {$ENDIF}
    end;
  end
  else if not ARunning then
  begin
    FEmuWaitReleaseMask := 0;
    FLastNavTick := GetTickCount64;
    FIsLauncherFocused := CheckOSForegroundWindow;
  end
  else
    FEmuWaitReleaseMask := 0;
  UpdateSuspensionState;
end;

procedure TInputManager.PausePolling(APause: Boolean);
begin
  FModalPaused := APause;
  FPollTimer.Enabled := not APause;
  FXHoldStartTick := 0;
  FXHoldFired := False;
  if APause then
  begin
    ReleaseAllEmulatedInputs;
    {$IFDEF WINDOWS}
    StopWinRemoteHook;
    {$ELSE}
    StopLinuxRemoteGrab;
    {$ENDIF}
    StopCEC;
  end
  else
  begin
    FSyncInitialButtons := True;
    FLastNavTick := GetTickCount64;
    FPendingRemoteAction := naNone;
    ResetRemoteMouseState;
    FIsLauncherFocused := CheckOSForegroundWindow;
    UpdateSuspensionState;
    StartCECIfAvailable;
    if FExternalAppRunning and FExternalAppIsPWA then
    begin
      FEmuWaitReleaseMask := $FFFFFFFF;
      {$IFDEF WINDOWS}
      StartWinRemoteHook;
      {$ELSE}
      StartLinuxRemoteGrab;
      {$ENDIF}
    end
    else
      FEmuWaitReleaseMask := 0;
  end;
end;

function TInputManager.CheckOSForegroundWindow: Boolean;
var
  RootForm: TCustomForm;
  IsEmbeddedModal: Boolean;
{$IFDEF WINDOWS}
  FgWnd: Windows.HWND;
{$ENDIF}
begin
  Result := False;
  if (not Assigned(FOwnerForm)) or (csDestroying in FOwnerForm.ComponentState) then Exit;
  if not FOwnerForm.Visible then Exit;

  RootForm := GetParentForm(FOwnerForm, True);
  if not Assigned(RootForm) then
    RootForm := FOwnerForm;
  IsEmbeddedModal := (RootForm <> FOwnerForm);

{$IFDEF WINDOWS}
  if not RootForm.HandleAllocated then Exit;
  FgWnd := GetForegroundWindow;
  if FgWnd = 0 then Exit;
  if (FOwnerForm.HandleAllocated and ((FgWnd = FOwnerForm.Handle) or (WinGetAncestor(FgWnd, WIN_GA_ROOT) = FOwnerForm.Handle))) or
     (FgWnd = RootForm.Handle) or (WinGetAncestor(FgWnd, WIN_GA_ROOT) = RootForm.Handle) then
    Exit(True);
  // Borderless (bsNone) modal dialogs (both top-level and embedded inside MainForm) often keep
  // the Win32 foreground handle on the parent form; allow input whenever our own UI thread
  // owns the foreground window while this modal form is active.
  if ((fsModal in FOwnerForm.FormState) or IsEmbeddedModal) and
     (GetWindowThreadProcessId(FgWnd, nil) = GetCurrentThreadId) then
    Exit(True);
{$ELSE}
  Result := FOwnerForm.Active or RootForm.Active or
    (Screen.ActiveForm = FOwnerForm) or (Screen.ActiveForm = RootForm) or
    (fsModal in FOwnerForm.FormState) or
    (IsEmbeddedModal and Application.Active);
{$ENDIF}
end;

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
var
  PendingAct: TNavAction;
begin
  if FModalPaused or FInPollTick then Exit;
  FInPollTick := True;
  try
    try
      FIsLauncherFocused := CheckOSForegroundWindow;
      UpdateSuspensionState;

      // Dispatch deferred remote actions (Virtual Keyboard / Close PWA) safely outside OS hook callbacks
      if FPendingRemoteAction <> naNone then
      begin
        PendingAct := FPendingRemoteAction;
        FPendingRemoteAction := naNone;
        ReleaseAllEmulatedInputs;
        SetActiveMode(idmRemote);
        if Assigned(FOnNavAction) then
          FOnNavAction(Self, PendingAct);
        if FModalPaused then Exit;
      end;

      // Always poll gamepad so:
      // 1) In Mouse & Keyboard Emulation mode (PWAs & enabled native apps), PlayOnTV drives cursor/scroll/keys at 60Hz.
      // 2) In Suspend mode (native games), Hold Back+Start (1s) rescues focus without stealing buttons from the game.
      PollGamepad;
      if FModalPaused then Exit;

      if (not FInputsSuspended) or (FExternalAppRunning and FExternalAppIsPWA) then
        PollCECLines;
      if FModalPaused then Exit;

      {$IFDEF UNIX}
      if FExternalAppRunning and FExternalAppIsPWA then
        PollLinuxRemoteEvents;
      {$ENDIF}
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
  NormButtons, EmuBtns: DWord;
  DirUp, DirDown, DirLeft, DirRight, HasActivity: Boolean;
  EmuLX, EmuLY, EmuRX, EmuRY: SmallInt;
  EmuLT, EmuRT, DPadUp, DPadDown, DPadLeft, DPadRight: Boolean;
  JId: Integer;
{$ENDIF}
{$IFDEF UNIX}
  Ev: TJS_Event;
  BytesRead: ssize_t;
  Err: cint;
  KillComboHeld: Boolean;
  EmuBtns: DWord;
  EmuLT, EmuRT, DPadUp, DPadDown, DPadLeft, DPadRight: Boolean;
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
  EmuLX := 0;
  EmuLY := 0;
  EmuRX := 0;
  EmuRY := 0;
  EmuLT := False;
  EmuRT := False;
  DPadUp := False;
  DPadDown := False;
  DPadLeft := False;
  DPadRight := False;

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
          if (XState.Gamepad.wButtons and $1000) <> 0 then NormButtons := NormButtons or 1;    // A
          if (XState.Gamepad.wButtons and $2000) <> 0 then NormButtons := NormButtons or 2;    // B
          if (XState.Gamepad.wButtons and $4000) <> 0 then NormButtons := NormButtons or 4;    // X
          if (XState.Gamepad.wButtons and $8000) <> 0 then NormButtons := NormButtons or 8;    // Y
          if (XState.Gamepad.wButtons and $0100) <> 0 then NormButtons := NormButtons or 16;   // LB
          if (XState.Gamepad.wButtons and $0200) <> 0 then NormButtons := NormButtons or 32;   // RB
          if (XState.Gamepad.wButtons and $0020) <> 0 then NormButtons := NormButtons or 64;   // Back
          if (XState.Gamepad.wButtons and $0010) <> 0 then NormButtons := NormButtons or 128;  // Start
          if (XState.Gamepad.wButtons and $0040) <> 0 then NormButtons := NormButtons or 256;  // L3
          if (XState.Gamepad.wButtons and $0080) <> 0 then NormButtons := NormButtons or 512;  // R3
          if (XState.Gamepad.wButtons and $0400) <> 0 then NormButtons := NormButtons or 1024; // Guide (XInputGetStateEx)

          DPadUp := (XState.Gamepad.wButtons and $0001) <> 0;
          DPadDown := (XState.Gamepad.wButtons and $0002) <> 0;
          DPadLeft := (XState.Gamepad.wButtons and $0004) <> 0;
          DPadRight := (XState.Gamepad.wButtons and $0008) <> 0;

          EmuLX := XState.Gamepad.sThumbLX;
          EmuLY := ClampNegSmallInt(XState.Gamepad.sThumbLY);
          EmuRX := XState.Gamepad.sThumbRX;
          EmuRY := ClampNegSmallInt(XState.Gamepad.sThumbRY);
          EmuLT := XState.Gamepad.bLeftTrigger > 90;
          EmuRT := XState.Gamepad.bRightTrigger > 90;

          DirUp := DPadUp or (XState.Gamepad.sThumbLY > 16000);
          DirDown := DPadDown or (XState.Gamepad.sThumbLY < -16000);
          DirLeft := DPadLeft or (XState.Gamepad.sThumbLX < -16000);
          DirRight := DPadRight or (XState.Gamepad.sThumbLX > 16000);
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
        DPadUp := (JoyInfo.dwPOV = 0) or (JoyInfo.dwPOV = 4500) or (JoyInfo.dwPOV = 31500);
        DPadRight := (JoyInfo.dwPOV = 9000) or (JoyInfo.dwPOV = 4500) or (JoyInfo.dwPOV = 13500);
        DPadDown := (JoyInfo.dwPOV = 18000) or (JoyInfo.dwPOV = 13500) or (JoyInfo.dwPOV = 22500);
        DPadLeft := (JoyInfo.dwPOV = 27000) or (JoyInfo.dwPOV = 22500) or (JoyInfo.dwPOV = 31500);

        EmuLX := SmallInt(Int64(JoyInfo.dwXpos) - 32768);
        EmuLY := SmallInt(Int64(JoyInfo.dwYpos) - 32768);
        EmuRX := SmallInt(Int64(JoyInfo.dwUpos) - 32768);
        EmuRY := SmallInt(Int64(JoyInfo.dwRpos) - 32768);
        EmuLT := JoyInfo.dwZpos > 48000;
        EmuRT := JoyInfo.dwZpos < 17000;

        DirUp := (JoyInfo.dwYpos < 18000) or DPadUp;
        DirDown := (JoyInfo.dwYpos > 47000) or DPadDown;
        DirLeft := (JoyInfo.dwXpos < 18000) or DPadLeft;
        DirRight := (JoyInfo.dwXpos > 47000) or DPadRight;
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
      if FExternalAppRunning and FExternalAppIsPWA then
        FEmuWaitReleaseMask := NormButtons
      else
        FEmuWaitReleaseMask := 0;
      FSyncInitialButtons := False;
      Exit;
    end;

    if FExternalAppRunning and FExternalAppIsPWA then
    begin
      // Back+Start (64+128) held for 350ms or Guide (1024) close the app/browser
      KillComboHeld :=
        (((NormButtons and (64 or 128)) = (64 or 128)) or ((NormButtons and 1024) <> 0));
      if (NormButtons and 64) <> 0 then
        FStartTapArmed := False;
      if (NormButtons and 128) <> 0 then
        FBackTapArmed := False;

      if KillComboHeld then
      begin
        FStartTapArmed := False;
        FBackTapArmed := False;
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 350 then
        begin
          FKillComboTick := 0;
          ReleaseAllEmulatedInputs;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naKillExternalApp);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;

      // Wait for buttons that were still held when launching the PWA (e.g. A) to be released first,
      // and never inject mouse clicks/keys onto PlayOnTV's own window while the launch overlay is foreground.
      FEmuWaitReleaseMask := FEmuWaitReleaseMask and NormButtons;
      if FIsLauncherFocused then
      begin
        ReleaseAllEmulatedInputs;
        FStartTapArmed := False;
        FBackTapArmed := False;
        FLastGamepadButtons := NormButtons;
        Exit;
      end;

      // R3 (512) or quick tap on Back/Select alone (64) opens the right-side Quick Menu over PWAs
      if ((NormButtons and 512) <> 0) and ((FLastGamepadButtons and 512) = 0) then
      begin
        FStartTapArmed := False;
        FBackTapArmed := False;
        ReleaseAllEmulatedInputs;
        FLastGamepadButtons := NormButtons;
        if Assigned(FOnNavAction) then FOnNavAction(Self, naQuickPanel);
        Exit;
      end;

      if ((NormButtons and 64) <> 0) and ((FLastGamepadButtons and 64) = 0) and ((NormButtons and 128) = 0) then
      begin
        FBackTapTick := NowTick;
        FBackTapArmed := True;
      end
      else if ((NormButtons and 64) = 0) and ((FLastGamepadButtons and 64) <> 0) then
      begin
        if FBackTapArmed and (NowTick - FBackTapTick < 600) then
        begin
          FBackTapArmed := False;
          FStartTapArmed := False;
          ReleaseAllEmulatedInputs;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naQuickPanel);
          Exit;
        end;
        FBackTapArmed := False;
      end;

      // L3 (256) or quick tap on Start alone (128) opens the 10-foot Virtual Keyboard over the app
      if ((NormButtons and 256) <> 0) and ((FLastGamepadButtons and 256) = 0) then
      begin
        FStartTapArmed := False;
        FBackTapArmed := False;
        ReleaseAllEmulatedInputs;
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
          ReleaseAllEmulatedInputs;
          FLastGamepadButtons := NormButtons;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
          Exit;
        end;
        FStartTapArmed := False;
      end;

      // Built-in 60Hz Mouse & Keyboard Emulation (zero AntiMicroX dependency)
      EmuBtns := NormButtons and (not FEmuWaitReleaseMask);
      ProcessGamepadEmulation(
        EmuLX, EmuLY, EmuRX, EmuRY,
        EmuLT, EmuRT, DPadUp, DPadDown, DPadLeft, DPadRight,
        (EmuBtns and 1) <> 0,
        (EmuBtns and 2) <> 0,
        (EmuBtns and 4) <> 0,
        (EmuBtns and 8) <> 0,
        (EmuBtns and 16) <> 0,
        (EmuBtns and 32) <> 0,
        NowTick
      );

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
    // Button X (bit 4): short tap = New Category (Design Mode), long-press (>=520ms) = Tile Context Menu
    if ((NormButtons and 4) <> 0) and ((FLastGamepadButtons and 4) = 0) then
    begin
      FXHoldStartTick := NowTick;
      FXHoldFired := False;
    end
    else if ((NormButtons and 4) <> 0) and (FXHoldStartTick > 0) and (not FXHoldFired) and (NowTick - FXHoldStartTick >= 520) then
    begin
      FXHoldFired := True;
      if Assigned(FOnNavAction) then FOnNavAction(Self, naContextMenu);
    end
    else if ((NormButtons and 4) = 0) and ((FLastGamepadButtons and 4) <> 0) then
    begin
      if (FXHoldStartTick > 0) and (not FXHoldFired) then
        if Assigned(FOnNavAction) then FOnNavAction(Self, naNewCategory);
      FXHoldStartTick := 0;
      FXHoldFired := False;
    end;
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
    if ((NormButtons and 1024) <> 0) and ((FLastGamepadButtons and 1024) = 0) then
      if Assigned(FOnNavAction) then FOnNavAction(Self, naQuickPanel);

    FLastGamepadButtons := NormButtons;
  end;
  {$ENDIF}

  {$IFDEF UNIX}
  if FJoyFD < 0 then
    FJoyFD := OpenFirstLinuxJoystick;
  FGamepadConnected := (FJoyFD >= 0);
  if FJoyFD >= 0 then
  begin
    Ev := Default(TJS_Event);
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
        end
        else if ((Ev.evtype and JS_EVENT_AXIS) <> 0) and (Ev.number <= 15) then
        begin
          FLinuxAxes[Ev.number] := Ev.value;
          FLinuxAxisSeen[Ev.number] := True;
        end;
      end;
      FPrevLinuxJoyBtns := FLinuxJoyBtns;
      if FExternalAppRunning and FExternalAppIsPWA then
        FEmuWaitReleaseMask := FLinuxJoyBtns
      else
        FEmuWaitReleaseMask := 0;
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
          if Ev.number = 2 then
          begin
            // Button X: short tap = New Category (Design Mode), long-press (>=520ms) = Tile Context Menu
            if Ev.value = 1 then
            begin
              FXHoldStartTick := NowTick;
              FXHoldFired := False;
            end
            else
            begin
              if (FXHoldStartTick > 0) and (not FXHoldFired) and Assigned(FOnNavAction) then
              begin
                FOnNavAction(Self, naNewCategory);
                if FModalPaused then Break;
              end;
              FXHoldStartTick := 0;
              FXHoldFired := False;
            end;
          end
          else if Ev.value = 1 then
          begin
            lAction := naNone;
            case Ev.number of
              0: lAction := naConfirm;
              1: lAction := naBack;
              3: lAction := naOptions;
              4: lAction := naPrevTab;
              5: lAction := naNextTab;
              6: lAction := naSettings;
              7: lAction := naPowerMenu;
              8: lAction := naQuickPanel;
              9: lAction := naReorder;
              10: lAction := naResizeTile;
            end;
            if (lAction <> naNone) and Assigned(FOnNavAction) then
            begin
              FOnNavAction(Self, lAction);
              if FModalPaused then Break;
            end;
          end;
        end;
      end
      else if (Ev.evtype and JS_EVENT_AXIS) <> 0 then
      begin
        if Ev.number <= 15 then
        begin
          FLinuxAxes[Ev.number] := Ev.value;
          FLinuxAxisSeen[Ev.number] := True;
        end;

        if (not FInputsSuspended) and (not FExternalAppRunning) and ((Ev.evtype and JS_EVENT_INIT) = 0) then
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
              if FModalPaused then Break;
            end;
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
        ReleaseAllEmulatedInputs;
        FpClose(FJoyFD);
        FJoyFD := -1;
        FGamepadConnected := False;
        FLinuxJoyBtns := 0;
        FPrevLinuxJoyBtns := 0;
      end;
    end;

    if FExternalAppRunning and FExternalAppIsPWA then
    begin
      // Back+Start (6+7) held for 350ms or Guide (8) close the app/browser
      KillComboHeld :=
        (((FLinuxJoyBtns and ((1 shl 6) or (1 shl 7))) = ((1 shl 6) or (1 shl 7))) or
         ((FLinuxJoyBtns and (1 shl 8)) <> 0));
      if (FLinuxJoyBtns and (1 shl 6)) <> 0 then
        FStartTapArmed := False;
      if (FLinuxJoyBtns and (1 shl 7)) <> 0 then
        FBackTapArmed := False;

      if KillComboHeld then
      begin
        FStartTapArmed := False;
        FBackTapArmed := False;
        if FKillComboTick = 0 then
          FKillComboTick := NowTick
        else if NowTick - FKillComboTick >= 350 then
        begin
          FKillComboTick := 0;
          ReleaseAllEmulatedInputs;
          FLinuxJoyBtns := 0;
          FPrevLinuxJoyBtns := 0;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naKillExternalApp);
          Exit;
        end;
      end
      else
        FKillComboTick := 0;

      // Wait for buttons held during launch (e.g. A) to be released and never inject into PlayOnTV itself
      FEmuWaitReleaseMask := FEmuWaitReleaseMask and FLinuxJoyBtns;
      if FIsLauncherFocused then
      begin
        ReleaseAllEmulatedInputs;
        FStartTapArmed := False;
        FBackTapArmed := False;
      end
      else
      begin
        // R3 (bit 10) or quick tap on Back/Select without Start (bit 6) opens the right-side Quick Menu over PWAs
        if ((FLinuxJoyBtns and (1 shl 10)) <> 0) and ((FPrevLinuxJoyBtns and (1 shl 10)) = 0) then
        begin
          FStartTapArmed := False;
          FBackTapArmed := False;
          ReleaseAllEmulatedInputs;
          FPrevLinuxJoyBtns := FLinuxJoyBtns;
          if Assigned(FOnNavAction) then FOnNavAction(Self, naQuickPanel);
          Exit;
        end;

        if ((FLinuxJoyBtns and (1 shl 6)) <> 0) and ((FPrevLinuxJoyBtns and (1 shl 6)) = 0) and ((FLinuxJoyBtns and (1 shl 7)) = 0) then
        begin
          FBackTapTick := NowTick;
          FBackTapArmed := True;
        end
        else if ((FLinuxJoyBtns and (1 shl 6)) = 0) and ((FPrevLinuxJoyBtns and (1 shl 6)) <> 0) then
        begin
          if FBackTapArmed and (NowTick - FBackTapTick < 600) then
          begin
            FBackTapArmed := False;
            FStartTapArmed := False;
            ReleaseAllEmulatedInputs;
            FPrevLinuxJoyBtns := FLinuxJoyBtns;
            if Assigned(FOnNavAction) then FOnNavAction(Self, naQuickPanel);
            Exit;
          end;
          FBackTapArmed := False;
        end;

        // L3 (bit 9) or quick tap on Start without Back (bit 7) opens the Virtual Keyboard over the app
        if ((FLinuxJoyBtns and (1 shl 9)) <> 0) and ((FPrevLinuxJoyBtns and (1 shl 9)) = 0) then
        begin
          FStartTapArmed := False;
          FBackTapArmed := False;
          ReleaseAllEmulatedInputs;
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
            ReleaseAllEmulatedInputs;
            FPrevLinuxJoyBtns := FLinuxJoyBtns;
            if Assigned(FOnNavAction) then FOnNavAction(Self, naVirtualKeyboard);
            Exit;
          end;
          FStartTapArmed := False;
        end;

        // Built-in 60Hz Mouse & Keyboard Emulation via X11 XTest or Linux /dev/uinput
        DPadLeft := FLinuxAxes[6] < -16000;
        DPadRight := FLinuxAxes[6] > 16000;
        DPadUp := FLinuxAxes[7] < -16000;
        DPadDown := FLinuxAxes[7] > 16000;
        EmuLT := FLinuxAxisSeen[2] and (FLinuxAxes[2] > 12000);
        EmuRT := FLinuxAxisSeen[5] and (FLinuxAxes[5] > 12000);
        EmuBtns := FLinuxJoyBtns and (not FEmuWaitReleaseMask);

        ProcessGamepadEmulation(
          FLinuxAxes[0], FLinuxAxes[1], FLinuxAxes[3], FLinuxAxes[4],
          EmuLT, EmuRT, DPadUp, DPadDown, DPadLeft, DPadRight,
          (EmuBtns and (DWord(1) shl 0)) <> 0,
          (EmuBtns and (DWord(1) shl 1)) <> 0,
          (EmuBtns and (DWord(1) shl 2)) <> 0,
          (EmuBtns and (DWord(1) shl 3)) <> 0,
          (EmuBtns and (DWord(1) shl 4)) <> 0,
          (EmuBtns and (DWord(1) shl 5)) <> 0,
          NowTick
        );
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
    end
    else if (not FExternalAppRunning) and (not FModalPaused) then
    begin
      if (not FInputsSuspended) and (NowTick - FLastNavTick > 175) then
      begin
        if (FLinuxAxisSeen[7] and (FLinuxAxes[7] < -16000)) or (FLinuxAxisSeen[1] and (FLinuxAxes[1] < -16000)) then
        begin
          FLastNavTick := NowTick;
          SetActiveMode(idmGamepad);
          if Assigned(FOnNavAction) then FOnNavAction(Self, naUp);
        end
        else if (FLinuxAxisSeen[7] and (FLinuxAxes[7] > 16000)) or (FLinuxAxisSeen[1] and (FLinuxAxes[1] > 16000)) then
        begin
          FLastNavTick := NowTick;
          SetActiveMode(idmGamepad);
          if Assigned(FOnNavAction) then FOnNavAction(Self, naDown);
        end
        else if (FLinuxAxisSeen[6] and (FLinuxAxes[6] < -16000)) or (FLinuxAxisSeen[0] and (FLinuxAxes[0] < -16000)) then
        begin
          FLastNavTick := NowTick;
          SetActiveMode(idmGamepad);
          if Assigned(FOnNavAction) then FOnNavAction(Self, naLeft);
        end
        else if (FLinuxAxisSeen[6] and (FLinuxAxes[6] > 16000)) or (FLinuxAxisSeen[0] and (FLinuxAxes[0] > 16000)) then
        begin
          FLastNavTick := NowTick;
          SetActiveMode(idmGamepad);
          if Assigned(FOnNavAction) then FOnNavAction(Self, naRight);
        end;
      end;
      if not FModalPaused then
      begin
        if ((FLinuxJoyBtns and (DWord(1) shl 2)) <> 0) and (FXHoldStartTick > 0) and (not FXHoldFired) and (NowTick - FXHoldStartTick >= 520) then
        begin
          FXHoldFired := True;
          SetActiveMode(idmGamepad);
          if Assigned(FOnNavAction) then FOnNavAction(Self, naContextMenu);
        end
        else if (FLinuxJoyBtns and (DWord(1) shl 2)) = 0 then
        begin
          FXHoldStartTick := 0;
          FXHoldFired := False;
        end;
      end;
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
    Ord('D'): begin SetActiveMode(idmKeyboard); lAction := naToggleDesignMode; end;
    Ord('I'): begin SetActiveMode(idmKeyboard); lAction := naContextMenu; end;
    Ord('P'): begin SetActiveMode(idmKeyboard); lAction := naPowerMenu; end;
    Ord('O'), VK_F9: begin SetActiveMode(idmKeyboard); lAction := naQuickPanel; end;
    Ord('0'), VK_NUMPAD0: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt0; end;
    Ord('1'), VK_NUMPAD1: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt1; end;
    Ord('2'), VK_NUMPAD2: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt2; end;
    Ord('3'), VK_NUMPAD3: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt3; end;
    Ord('4'), VK_NUMPAD4: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt4; end;
    Ord('5'), VK_NUMPAD5: begin SetActiveMode(idmKeyboard); lAction := naPowerOpt5; end;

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
    VK_APPS, VK_F7:
      begin SetActiveMode(idmRemote); lAction := naContextMenu; end;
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
  if GWinRemoteHook <> 0 then
  begin
    WinUnhookWindowsHookEx(GWinRemoteHook);
    GWinRemoteHook := 0;
  end;
  GWinRemoteInputMgr := nil;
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
