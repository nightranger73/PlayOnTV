{ ============================================================================
  uIptvPlayer.pas
  Native fullscreen Live TV / IPTV player for TeleBento powered by mpv JSON IPC
  and hardware-composited semi-transparent ASS vector overlays:
    - Launches fullscreen directly onto the last watched channel.
    - Right-side collapsible translucent Channel List + EPG + Country switcher.
    - Bottom translucent Programme Info banner (on-demand, on zap, and automatic
      whenever the live channel transitions to the next EPG event).
    - Fullscreen translucent Multi-Channel EPG TV Guide grid.
    - Unified input: keyboard, mouse, gamepad, IR remote, and HDMI-CEC.
  Works identically on Linux Wayland, Linux X11, and Windows.
  ============================================================================ }
unit uIptvPlayer;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF UNIX}
  BaseUnix, Unix, Sockets,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  Classes, SysUtils, Math, DateUtils, Forms, Controls, ExtCtrls, LCLType, Process, FileUtil,
  fpjson, jsonparser,
  uTypes, uI18n, uInputManager, uSystemPower, uAudioControl, uUiAudio, uIptvManager, uWebCompanion;

function RunIptvLiveTvPlayer(
  AOwner: TForm;
  AConfig: TLauncherConfig;
  const AConfigFile: string;
  AInputMgr: TInputManager;
  out AErrorMsg: string;
  const ACountryOverride: string = '';
  const AProviderOverride: string = '';
  const ACustomPlaylistOverride: string = ''
): Boolean;

implementation

uses
  {$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
  qt6,
  {$ENDIF}
  StrUtils;

type
  TIptvOverlayMode = (iomNone, iomChannelList, iomFullGuide, iomQuickPanel);

  TLiveQpKind = (
    lqkCloseTv,
    lqkVolume,
    lqkMute,
    lqkPicBrightness,
    lqkPicContrast,
    lqkPicColorTemp,
    lqkPicReset,
    lqkAudioDev,
    lqkRefreshAudio
  );

  TLiveQpRow = record
    Kind: TLiveQpKind;
    DevIdx: Integer;
  end;

  TIptvSession = class
  private
    FOwner: TForm;
    FConfig: TLauncherConfig;
    FConfigFile: string;
    FInputMgr: TInputManager;
    FManager: TIptvManager;
    FLogoCache: TIptvLogoCache;
    FActiveLogoSig: array[0..31] of string;
    FMpvProc: TProcess;
    FMpvExe: string;
    FMpvSafeMode: Boolean;
    FMpvLaunchAttempt: Integer;
    FSockPath: string;
    FInputConfPath: string;
    FColorTempShaderPath: string;
    FColorTempSeq: Integer;
    {$IFDEF UNIX}
    FSockFD: cint;
    {$ENDIF}
    {$IFDEF WINDOWS}
    FPipeH: THandle;
    FWriteEvent: THandle;
    FReadEvent: THandle;
    {$ENDIF}
    FIpcConnected: Boolean;
    FIpcReadBuf: string;
    FReqId: Integer;
    FRunning: Boolean;
    FQuitRequested: Boolean;
    FLauncherParked: Boolean;
    FQuickPanelActive: Boolean;
    FMpvHwnd: PtrUInt;
    FLastTaskbarCheckTick: QWord;
    FTickTimer: TTimer;

    // Playback & channel state
    FCurrentChanIdx: Integer;
    FListCursorIdx: Integer;
    FListScrollTop: Integer;
    FOverlayMode: TIptvOverlayMode;
    FInfoBannerVisible: Boolean;
    FInfoBannerUntilTick: QWord;
    FStreamStatus: string; // 'loading', 'live', 'error'
    FStreamErrText: string;
    FStreamRetryCount: Integer;
    FStreamRetryAtTick: QWord;
    FLastChanSavePending: Boolean;
    FLastChanSaveAtTick: QWord;
    FLastEventCheckSec: Int64;
    FLastAnnouncedChanIdx: Integer;
    FLastAnnouncedProgStart: Int64;
    FPendingInitialTune: Boolean;

    // Platform filter state ('' = All, 'tv', 'pluto', 'samsung', 'rakuten')
    FFilterPlatform: string;
    FAvailFilters: array of string;
    FAvailFilterCounts: array of Integer;
    FFilteredIndices: array of Integer;

    // Fullscreen EPG Guide state
    FGuideRowIdx: Integer;
    FGuideScrollTop: Integer;
    FGuideWinStartUtc: Int64;
    FGuideSelProgIdx: Integer;

    // Numeric zap & status pill state
    FDigitBuf: string;
    FDigitExpireTick: QWord;
    FStatusPillText: string;
    FStatusPillExpireTick: QWord;
    FVolumePct: Integer;
    FMuted: Boolean;

    // Mouse tracking (mapped to 1920x1080 virtual ASS coordinates)
    FMouseX: Integer;
    FMouseY: Integer;
    FOsdW: Integer;
    FOsdH: Integer;

    // Quick Panel (native ASS right-side overlay — works cleanly on Wayland Niri/Plasma, X11, and Windows)
    FQpRows: array of TLiveQpRow;
    FQpFocusIdx: Integer;
    FQpScrollTop: Integer;
    FQpAudioStatus: TAudioStatus;
    FQpAudioDevs: TAudioOutputArray;
    FQpSysInfo: TQuickSystemInfo;
    FQpPicDirty: Boolean;
    FQpLastSysTick: QWord;

    // Dirty flags so ASS overlays are only pushed when needed
    FContextMenuOpen: Boolean;
    FContextMenuIdx: Integer;
    FDirtyInfo: Boolean;
    FDirtyList: Boolean;
    FDirtyGuide: Boolean;
    FDirtyPill: Boolean;
    FDirtyCtx: Boolean;
    FDirtyQuick: Boolean;
    FLastClockMin: Integer;
    FLastGuideTimeMin: Integer;
    FActiveCustomPlaylist: string;
    FActiveCustomEpg: string;
    FActiveIncludeFast: Boolean;

    function FindMpvExecutable: string;
    procedure WriteMpvInputConf;
    function StartMpvProcess(ASafeFallback: Boolean = False): Boolean;
    function TryConnectIpc: Boolean;
    procedure CloseIpc;
    procedure SendIpcRaw(const AJsonLine: string);
    procedure SendMpvCommand(const AJsonArgs: string);
    procedure SendMpvSetStringProp(const APropName, AValue: string);
    function IsAllowedStreamUrl(const AUrl: string): Boolean;
    procedure PushAssOverlay(AId: Integer; const AAssText: string);
    procedure ClearAssOverlay(AId: Integer);
    procedure MapVirtualRectToOsd(VX, VY, VW, VH: Integer; out PX, PY, PW, PH: Integer);
    function SetLogoOverlay(ASlotId, VX, VY, VW, VH: Integer; const ALogoUrl: string): Boolean;
    procedure RemoveLogoSlot(ASlotId: Integer);
    procedure ClearLogoSlots(AFromSlot, AToSlot: Integer);
    function WriteColorTempShader(AKelvin: Integer): string;
    procedure SendGlslShaderList(const AShaderPath: string);
    procedure ApplyPictureSettings(ABrightness, AContrast, AColorTemp: Integer; ASendIpc: Boolean);
    procedure FlushPendingPictureSave;
    procedure QpRefreshState(ARefreshAudio: Boolean);
    procedure QpRebuildRows;
    procedure QpAdjustVolume(ADelta: Integer);
    procedure QpSetVolume(APct: Integer);
    procedure QpToggleMute;
    procedure QpSetBrightness(AVal: Integer);
    procedure QpSetContrast(AVal: Integer);
    procedure QpSetColorTemp(AKelvin: Integer);
    procedure QpResetPicture;
    procedure QpSelectAudioDev(ADevIdx: Integer);
    procedure QpActivateFocused;
    procedure PumpIpcMessages;
    procedure HandleIpcJsonLine(const ALine: string);
    procedure HandleMpvKeyMessage(const AKeyName: string);
    procedure HandleMouseClick(ARightButton: Boolean);
    procedure HandleMouseWheel(ADelta: Integer);

    // Core IPTV actions
    procedure PlaySfx(AKind: TUISoundKind);
    procedure TuneChannel(AIdx: Integer; AShowInfo: Boolean = True; AIsRetry: Boolean = False);
    procedure FlushPendingLastChannelSave;
    procedure ZapChannel(ADelta: Integer);
    procedure PageMoveOverlay(ADir: Integer);
    procedure ForceRefreshListAndEpg;
    procedure SwitchCountry(ADelta: Integer);
    procedure SwitchProvider(ADelta: Integer);
    procedure RebuildFilteredChannels;
    procedure SelectInitialFilterForChannel(AChanIdx: Integer);
    function RealIdxFromFiltered(APos: Integer): Integer;
    function FindFilteredPos(ARealIdx: Integer): Integer;
    procedure SetPlatformFilter(const ACode: string; AShowPill: Boolean = True);
    procedure CyclePlatformFilter(ADelta: Integer; AAutoOpenList: Boolean = False);
    procedure ToggleFavoriteForChannel(ARealIdx: Integer);
    procedure ToggleSelectedFavorite;
    function GetContextTargetRealIdx: Integer;
    procedure OpenContextMenu;
    procedure CloseContextMenu;
    procedure ExecuteContextMenuAction(ADelta: Integer);
    procedure ParkLauncherBehindMpv;
    procedure EnforceMpvAboveTaskbar(AForceForeground: Boolean);
    procedure OpenLiveTvQuickPanel;
    procedure OpenChannelList;
    procedure OpenFullGuide;
    procedure CloseOverlays;
    procedure ToggleInfoBanner;
    procedure ShowInfoBannerTimed(ADurationMs: QWord);
    procedure ShowStatusPill(const AText: string; ADurationMs: QWord = 2400);
    procedure PushDigit(const ADigit: Char);
    procedure CommitNumericZap;
    procedure AdjustMpvVolume(ADelta: Integer);
    procedure ToggleMpvMute;
    procedure CheckLiveEventTransition;
    procedure AlignGuideSelection;

    // ASS vector rendering helpers (1920x1080 virtual canvas)
    function AccentAssBGR: string;
    function TileRadius(ABase: Integer): Integer;
    function AssEsc(const S: string): string;
    function TruncStr(const S: string; AMaxChars: Integer): string;
    function AssBox(X0, Y0, X1, Y1, Rad: Integer; const FillBGR, AlphaHex: string;
      const BorderBGR: string = ''; BorderW: Integer = 0; const BorderAlphaHex: string = '20'): string;
    function AssTri(CX, CY, HalfW, HalfH: Integer; PointRight: Boolean; const FillBGR: string;
      const AlphaHex: string = '00'): string;
    function AssStar(CX, CY, OuterR: Integer; Filled: Boolean; const ColorBGR: string;
      const AlphaHex: string = '00'): string;
    function AssDot(CX, CY, Rad: Integer; const FillBGR: string; const AlphaHex: string = '00'): string;
    function AssText(X, Y, Align, FontSz: Integer; Bold: Boolean; const ColorBGR, TextStr: string;
      const AlphaHex: string = '00'): string;
    procedure RenderInfoBannerOverlay;
    procedure RenderChannelListOverlay;
    procedure RenderFullGuideOverlay;
    procedure RenderContextMenuOverlay;
    procedure RenderQuickPanelOverlay;
    procedure RenderStatusPillOverlay;
    procedure FlushDirtyOverlays;

    procedure HandleNavAction(Sender: TObject; aAction: TNavAction);
    procedure OnTickTimer(Sender: TObject);
  public
    constructor Create(AOwner: TForm; AConfig: TLauncherConfig; const AConfigFile: string;
      AInputMgr: TInputManager);
    destructor Destroy; override;
    function RunModal(out AErrorMsg: string; const ACountryOverride: string = '';
      const AProviderOverride: string = ''; const ACustomPlaylistOverride: string = ''): Boolean;
  end;

const
  ASS_CANVAS_W = 1920;
  ASS_CANVAS_H = 1080;
  DEFAULT_MPV_USER_AGENT = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/128.0 Safari/537.36';
  OVL_ID_INFO  = 1;
  OVL_ID_LIST  = 2;
  OVL_ID_GUIDE = 3;
  OVL_ID_PILL  = 4;
  OVL_ID_CTX   = 5;
  OVL_ID_QUICK = 6;
  LOGO_SLOT_INFO     = 10;
  LOGO_SLOT_DETAIL   = 11;
  LOGO_SLOT_ROW_BASE = 12; // 12..20 for 9 visible rows
  CTX_ITEM_COUNT = 6;
  QP_VIS_ROWS    = 9;
  LIST_VIS_ROWS  = 9;
  GUIDE_VIS_ROWS = 8;
  GUIDE_WINDOW_SEC = 3 * 3600; // 3-hour EPG grid window

function HexColorToAssBGR(const AHex: string; const ADefaultBGR: string = 'F8BD38'): string;
var
  S: string;
begin
  S := Trim(AHex);
  if (Length(S) = 7) and (S[1] = '#') then
    Result := UpperCase(Copy(S, 6, 2) + Copy(S, 4, 2) + Copy(S, 2, 2))
  else
    Result := ADefaultBGR;
end;

{ TIptvSession }

constructor TIptvSession.Create(AOwner: TForm; AConfig: TLauncherConfig; const AConfigFile: string;
  AInputMgr: TInputManager);
begin
  inherited Create;
  FOwner := AOwner;
  FConfig := AConfig;
  FConfigFile := AConfigFile;
  FInputMgr := AInputMgr;
  FManager := TIptvManager.Create;
  FLogoCache := TIptvLogoCache.Create;
  FMpvProc := nil;
  FMpvSafeMode := False;
  FMpvLaunchAttempt := 0;
  {$IFDEF UNIX}
  FSockFD := -1;
  {$ENDIF}
  {$IFDEF WINDOWS}
  FPipeH := INVALID_HANDLE_VALUE;
  FWriteEvent := 0;
  FReadEvent := 0;
  {$ENDIF}
  FIpcConnected := False;
  FIpcReadBuf := '';
  FReqId := 1;
  FColorTempShaderPath := '';
  FColorTempSeq := 0;
  FRunning := False;
  FQuitRequested := False;
  FLauncherParked := False;
  FQuickPanelActive := False;
  FMpvHwnd := 0;
  FLastTaskbarCheckTick := 0;

  FCurrentChanIdx := -1;
  FFilterPlatform := '';
  FListCursorIdx := 0;
  FListScrollTop := 0;
  FOverlayMode := iomNone;
  FInfoBannerVisible := False;
  FInfoBannerUntilTick := 0;
  FStreamStatus := 'loading';
  FStreamErrText := '';
  FStreamRetryCount := 0;
  FStreamRetryAtTick := 0;
  FLastChanSavePending := False;
  FLastChanSaveAtTick := 0;
  FLastEventCheckSec := 0;
  FLastAnnouncedChanIdx := -1;
  FLastAnnouncedProgStart := 0;
  FPendingInitialTune := True;

  FGuideRowIdx := 0;
  FGuideScrollTop := 0;
  FGuideWinStartUtc := 0;
  FGuideSelProgIdx := 0;

  FDigitBuf := '';
  FDigitExpireTick := 0;
  FStatusPillText := '';
  FStatusPillExpireTick := 0;
  FVolumePct := 100;
  FMuted := False;

  FMouseX := 0;
  FMouseY := 0;
  FOsdW := 1920;
  FOsdH := 1080;

  FContextMenuOpen := False;
  FContextMenuIdx := 0;
  FQpFocusIdx := 0;
  FQpScrollTop := 0;
  FQpPicDirty := False;
  FQpLastSysTick := 0;
  FDirtyInfo := False;
  FDirtyList := False;
  FDirtyGuide := False;
  FDirtyPill := False;
  FDirtyCtx := False;
  FDirtyQuick := False;
  FLastClockMin := -1;
  FLastGuideTimeMin := -1;
end;

destructor TIptvSession.Destroy;
var
  WaitMs: Integer;
begin
  if Assigned(FTickTimer) then
  begin
    FTickTimer.Enabled := False;
    FreeAndNil(FTickTimer);
  end;
  if FIpcConnected then
    SendIpcRaw('{"command":["quit"]}');
  CloseIpc;
  if Assigned(FMpvProc) then
  begin
    if FMpvProc.Running then
    begin
      FMpvProc.Terminate(0);
      WaitMs := 0;
      while (WaitMs < 800) and FMpvProc.Running do
      begin
        Sleep(40);
        Inc(WaitMs, 40);
      end;
      {$IFDEF UNIX}
      if FMpvProc.Running and (FMpvProc.ProcessID > 0) then
      begin
        fpKill(FMpvProc.ProcessID, SIGKILL);
        WaitMs := 0;
        while (WaitMs < 300) and FMpvProc.Running do
        begin
          Sleep(30);
          Inc(WaitMs, 30);
        end;
      end;
      {$ENDIF}
    end;
    FreeAndNil(FMpvProc);
  end;
  if (FSockPath <> '') and FileExists(FSockPath) then
    SysUtils.DeleteFile(FSockPath);
  if (FInputConfPath <> '') and FileExists(FInputConfPath) then
    SysUtils.DeleteFile(FInputConfPath);
  if (FColorTempShaderPath <> '') and FileExists(FColorTempShaderPath) then
    SysUtils.DeleteFile(FColorTempShaderPath);
  FreeAndNil(FLogoCache);
  FreeAndNil(FManager);
  inherited Destroy;
end;

procedure TIptvSession.PlaySfx(AKind: TUISoundKind);
begin
  if Assigned(FConfig) and FConfig.Settings.UiSoundsEnabled then
    PlayUiSound(AKind, True);
end;

function TIptvSession.FindMpvExecutable: string;
var
  AppDir, LocalApp, UserProf, Candidate: string;
begin
  AppDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  {$IFDEF WINDOWS}
  // 1. Prefer mpv bundled inside TeleBento's installation folder (zero manual setup on Windows)
  Candidate := AppDir + 'mpv\mpv.exe';
  if FileExists(Candidate) then Exit(Candidate);
  Candidate := AppDir + 'mpv.exe';
  if FileExists(Candidate) then Exit(Candidate);

  // 2. Fallback to system PATH and common Windows package manager locations
  Result := FindDefaultExecutablePath('mpv.exe');
  if Result <> '' then Exit;

  if FileExists('C:\Program Files\mpv\mpv.exe') then Exit('C:\Program Files\mpv\mpv.exe');
  if FileExists('C:\ProgramData\chocolatey\bin\mpv.exe') then Exit('C:\ProgramData\chocolatey\bin\mpv.exe');
  LocalApp := Trim(SysUtils.GetEnvironmentVariable('LOCALAPPDATA'));
  if (LocalApp <> '') and FileExists(IncludeTrailingPathDelimiter(LocalApp) + 'Programs\mpv\mpv.exe') then
    Exit(IncludeTrailingPathDelimiter(LocalApp) + 'Programs\mpv\mpv.exe');
  UserProf := Trim(SysUtils.GetEnvironmentVariable('USERPROFILE'));
  if (UserProf <> '') and FileExists(IncludeTrailingPathDelimiter(UserProf) + 'scoop\shims\mpv.exe') then
    Exit(IncludeTrailingPathDelimiter(UserProf) + 'scoop\shims\mpv.exe');
  {$ELSE}
  Candidate := AppDir + 'mpv';
  if FileExists(Candidate) then Exit(Candidate);
  Result := FindDefaultExecutablePath('mpv');
  if (Result = '') and FileExists('/usr/bin/mpv') then Result := '/usr/bin/mpv';
  if (Result = '') and FileExists('/usr/local/bin/mpv') then Result := '/usr/local/bin/mpv';
  {$ENDIF}
end;

procedure TIptvSession.WriteMpvInputConf;
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.Add('UP script-message telebento-key up');
    SL.Add('DOWN script-message telebento-key down');
    SL.Add('LEFT script-message telebento-key left');
    SL.Add('RIGHT script-message telebento-key right');
    SL.Add('ENTER script-message telebento-key confirm');
    SL.Add('KP_ENTER script-message telebento-key confirm');
    SL.Add('SPACE script-message telebento-key info');
    SL.Add('ESC script-message telebento-key back');
    SL.Add('BS script-message telebento-key back');
    SL.Add('BACK script-message telebento-key back');
    SL.Add('XF86_BACK script-message telebento-key back');
    SL.Add('STOP script-message telebento-key back');
    SL.Add('PGUP script-message telebento-key ch_up');
    SL.Add('PGDWN script-message telebento-key ch_down');
    SL.Add('CHANNEL_UP script-message telebento-key ch_up');
    SL.Add('CHANNEL_DOWN script-message telebento-key ch_down');
    SL.Add('i script-message telebento-key info');
    SL.Add('I script-message telebento-key info');
    SL.Add('TAB script-message telebento-key info');
    SL.Add('INFO script-message telebento-key info');
    SL.Add('F1 script-message telebento-key info');
    SL.Add('PLAY script-message telebento-key info');
    SL.Add('PAUSE script-message telebento-key info');
    SL.Add('PLAYPAUSE script-message telebento-key info');
    SL.Add('g script-message telebento-key guide');
    SL.Add('G script-message telebento-key guide');
    SL.Add('F2 script-message telebento-key guide');
    SL.Add('F5 script-message telebento-key guide');
    SL.Add('GUIDE script-message telebento-key guide');
    SL.Add('EPG script-message telebento-key guide');
    SL.Add('l script-message telebento-key list');
    SL.Add('L script-message telebento-key list');
    SL.Add('MENU script-message telebento-key list');
    SL.Add('XF86_HOME_PAGE script-message telebento-key list');
    SL.Add('c script-message telebento-key country_next');
    SL.Add('C script-message telebento-key country_next');
    SL.Add('p script-message telebento-key provider_next');
    SL.Add('P script-message telebento-key provider_next');
    SL.Add('F3 script-message telebento-key provider_next');
    SL.Add('F4 script-message telebento-key provider_prev');
    SL.Add('f script-message telebento-key filter_next');
    SL.Add('F script-message telebento-key filter_next');
    SL.Add('F6 script-message telebento-key filter_next');
    SL.Add('F7 script-message telebento-key filter_prev');
    SL.Add('s script-message telebento-key fav_toggle');
    SL.Add('S script-message telebento-key fav_toggle');
    SL.Add('* script-message telebento-key fav_toggle');
    SL.Add('KP_MULTIPLY script-message telebento-key fav_toggle');
    SL.Add('F8 script-message telebento-key fav_toggle');
    SL.Add('FAVORITES script-message telebento-key fav_toggle');
    SL.Add('o script-message telebento-key quick_panel');
    SL.Add('O script-message telebento-key quick_panel');
    SL.Add('F9 script-message telebento-key quick_panel');
    SL.Add('q script-message telebento-key country_prev');
    SL.Add('Q script-message telebento-key country_prev');
    SL.Add('e script-message telebento-key country_next');
    SL.Add('E script-message telebento-key country_next');
    SL.Add('r script-message telebento-key refresh');
    SL.Add('R script-message telebento-key refresh');
    SL.Add('m script-message telebento-key mute');
    SL.Add('M script-message telebento-key mute');
    SL.Add('+ script-message telebento-key vol_up');
    SL.Add('= script-message telebento-key vol_up');
    SL.Add('VOLUME_UP script-message telebento-key vol_up');
    SL.Add('- script-message telebento-key vol_down');
    SL.Add('VOLUME_DOWN script-message telebento-key vol_down');
    SL.Add('0 script-message telebento-key digit_0');
    SL.Add('1 script-message telebento-key digit_1');
    SL.Add('2 script-message telebento-key digit_2');
    SL.Add('3 script-message telebento-key digit_3');
    SL.Add('4 script-message telebento-key digit_4');
    SL.Add('5 script-message telebento-key digit_5');
    SL.Add('6 script-message telebento-key digit_6');
    SL.Add('7 script-message telebento-key digit_7');
    SL.Add('8 script-message telebento-key digit_8');
    SL.Add('9 script-message telebento-key digit_9');
    SL.Add('KP0 script-message telebento-key digit_0');
    SL.Add('KP1 script-message telebento-key digit_1');
    SL.Add('KP2 script-message telebento-key digit_2');
    SL.Add('KP3 script-message telebento-key digit_3');
    SL.Add('KP4 script-message telebento-key digit_4');
    SL.Add('KP5 script-message telebento-key digit_5');
    SL.Add('KP6 script-message telebento-key digit_6');
    SL.Add('KP7 script-message telebento-key digit_7');
    SL.Add('KP8 script-message telebento-key digit_8');
    SL.Add('KP9 script-message telebento-key digit_9');
    SL.Add('MBTN_LEFT script-message telebento-key mouse_click');
    SL.Add('MBTN_RIGHT script-message telebento-key mouse_rclick');
    SL.Add('WHEEL_UP script-message telebento-key wheel_up');
    SL.Add('WHEEL_DOWN script-message telebento-key wheel_down');
    SL.Add('CLOSE_WIN quit');
    SL.SaveToFile(FInputConfPath);
  finally
    SL.Free;
  end;
end;

function IsLauncherQtWayland: Boolean;
{$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
var
  PlatW: WideString;
  PlatS: string;
begin
  PlatW := '';
  QGuiApplication_platformName(@PlatW);
  PlatS := LowerCase(Trim(UTF8Encode(PlatW)));
  if PlatS <> '' then
    Exit(Pos('wayland', PlatS) > 0);
  Result := IsWaylandSession and (LowerCase(Trim(SysUtils.GetEnvironmentVariable('QT_QPA_PLATFORM'))) <> 'xcb');
end;
{$ELSE}
begin
  Result := IsWaylandSession and (LowerCase(Trim(SysUtils.GetEnvironmentVariable('QT_QPA_PLATFORM'))) <> 'xcb');
end;
{$ENDIF}

function GetMonitorOutputName(AMonIdx: Integer): string;
{$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
var
  Scr: QScreenH;
  WName: WideString;
  Raw: string;
  I: Integer;
  Ok: Boolean;
begin
  Result := '';
  if AMonIdx < 0 then Exit;
  Scr := QGuiApplication_screenFromNumber(AMonIdx);
  if Scr = nil then Exit;
  WName := '';
  QScreen_name(Scr, @WName);
  Raw := Trim(UTF8Encode(WName));
  if Raw = '' then Exit;
  Ok := True;
  for I := 1 to Length(Raw) do
    if not (Raw[I] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.']) then
    begin
      Ok := False;
      Break;
    end;
  if Ok then
    Result := Raw;
end;
{$ELSE}
begin
  if AMonIdx < 0 then ;
  Result := '';
end;
{$ENDIF}

function GetIptvRuntimeDir: string;
{$IFDEF UNIX}
var
  XdgRun, Dir: string;
begin
  XdgRun := Trim(SysUtils.GetEnvironmentVariable('XDG_RUNTIME_DIR'));
  if (XdgRun <> '') and DirectoryExists(XdgRun) then
  begin
    Dir := IncludeTrailingPathDelimiter(XdgRun) + 'telebento';
    if ForceDirectories(Dir) and DirectoryExists(Dir) then
    begin
      fpChmod(Dir, $1C0); // 0700 private user runtime dir on tmpfs
      Exit(IncludeTrailingPathDelimiter(Dir));
    end;
  end;
  Result := IncludeTrailingPathDelimiter(GetTempDir(False));
end;
{$ELSE}
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False));
end;
{$ENDIF}

function TIptvSession.StartMpvProcess(ASafeFallback: Boolean = False): Boolean;
var
  PidTag, OutName, RunDir: string;
  MonIdx: Integer;
begin
  Result := False;
  FMpvExe := FindMpvExecutable;
  if FMpvExe = '' then Exit;
  FMpvSafeMode := ASafeFallback;

  if Assigned(FMpvProc) then
    FreeAndNil(FMpvProc);
  if (FSockPath <> '') and FileExists(FSockPath) then
    SysUtils.DeleteFile(FSockPath);

  PidTag := IntToStr(GetProcessID) + '_' + IntToStr(GetTickCount64 mod 100000) + '_' + IntToStr(FMpvLaunchAttempt);
  RunDir := GetIptvRuntimeDir;
  {$IFDEF WINDOWS}
  FSockPath := '\\.\pipe\telebento_mpv_' + PidTag;
  {$ELSE}
  // Respect sockaddr_un.sun_path 108-byte limit even with unusually long XDG_RUNTIME_DIR
  if Length(RunDir) + Length('telebento_mpv_' + PidTag + '.sock') < 100 then
    FSockPath := RunDir + 'telebento_mpv_' + PidTag + '.sock'
  else
    FSockPath := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_mpv_' + PidTag + '.sock';
  if FileExists(FSockPath) then SysUtils.DeleteFile(FSockPath);
  {$ENDIF}
  if FInputConfPath = '' then
  begin
    FInputConfPath := RunDir + 'telebento_mpv_input_' + PidTag + '.conf';
    WriteMpvInputConf;
  end;

  FMpvProc := TProcess.Create(nil);
  FMpvProc.Executable := FMpvExe;
  FMpvProc.Parameters.Add('--no-config');
  FMpvProc.Parameters.Add('--fs');
  {$IFDEF WINDOWS}
  FMpvProc.Parameters.Add('--ontop');
  {$ELSE}
  // On X11 WMs (XFCE/Xfwm4, Cinnamon/Muffin, MATE/Marco, KDE X11) keep mpv above desktop panels
  if not IsWaylandSession then
    FMpvProc.Parameters.Add('--ontop')
  else if not ASafeFallback then
  begin
    // Avoid mpv gpu-next + Vulkan Wayland WSI duplicate wp_color_management_surface_v1
    // protocol error (VK_ERROR_SURFACE_LOST_KHR) on modern Wayland compositors/Mesa.
    FMpvProc.Parameters.Add('--vo=gpu');
    FMpvProc.Parameters.Add('--gpu-api=opengl');
  end;
  {$ENDIF}
  FMpvProc.Parameters.Add('--idle=yes');
  FMpvProc.Parameters.Add('--force-window=immediate');
  FMpvProc.Parameters.Add('--keep-open=yes');
  FMpvProc.Parameters.Add('--no-osc');
  FMpvProc.Parameters.Add('--no-osd-bar');
  FMpvProc.Parameters.Add('--osd-level=0');
  if ASafeFallback then
    FMpvProc.Parameters.Add('--hwdec=no')
  else
    FMpvProc.Parameters.Add('--hwdec=auto-safe');
  FMpvProc.Parameters.Add('--cache=yes');
  FMpvProc.Parameters.Add('--demuxer-max-bytes=32MiB');
  FMpvProc.Parameters.Add('--network-timeout=15');
  FMpvProc.Parameters.Add('--stream-lavf-o=reconnect=1,reconnect_streamed=1,reconnect_delay_max=5');
  FMpvProc.Parameters.Add('--deinterlace=auto');
  FMpvProc.Parameters.Add('--title=TeleBento Live TV');
  FMpvProc.Parameters.Add('--input-default-bindings=no');
  FMpvProc.Parameters.Add('--input-vo-keyboard=yes');
  FMpvProc.Parameters.Add('--input-conf=' + FInputConfPath);
  FMpvProc.Parameters.Add('--input-ipc-server=' + FSockPath);
  FMpvProc.Parameters.Add('--user-agent=' + DEFAULT_MPV_USER_AGENT);
  // Explicitly drive Wayland idle-inhibit-unstable-v1 / X11 screensaver inhibition from mpv
  if (not Assigned(FConfig)) or FConfig.Settings.PreventScreenSleep then
    FMpvProc.Parameters.Add('--stop-screensaver=yes')
  else
    FMpvProc.Parameters.Add('--stop-screensaver=no');

  if Assigned(FConfig) then
  begin
    MonIdx := FConfig.Settings.TargetMonitorIndex;
    if (MonIdx >= 0) and (MonIdx < Screen.MonitorCount) then
    begin
      OutName := GetMonitorOutputName(MonIdx);
      if OutName <> '' then
        FMpvProc.Parameters.Add('--fs-screen-name=' + OutName)
      else
        FMpvProc.Parameters.Add('--fs-screen=' + IntToStr(MonIdx));
    end;
    if FConfig.Settings.IptvBrightness <> 0 then
      FMpvProc.Parameters.Add('--brightness=' + IntToStr(FConfig.Settings.IptvBrightness));
    if FConfig.Settings.IptvContrast <> 0 then
      FMpvProc.Parameters.Add('--contrast=' + IntToStr(FConfig.Settings.IptvContrast));
    if (not ASafeFallback) and (Abs(FConfig.Settings.IptvColorTemp - 6500) >= 50) then
    begin
      FColorTempShaderPath := WriteColorTempShader(FConfig.Settings.IptvColorTemp);
      if FColorTempShaderPath <> '' then
        FMpvProc.Parameters.Add('--glsl-shader=' + FColorTempShaderPath);
    end;
  end;

  SanitizeAppImageChildEnvironment(FMpvProc);
  FMpvProc.Options := [poNoConsole];
  try
    FMpvProc.Execute;
    Result := FMpvProc.Running;
  except
    FreeAndNil(FMpvProc);
    Result := False;
  end;
end;

function TIptvSession.TryConnectIpc: Boolean;
{$IFDEF UNIX}
var
  Addr: TUnixSockAddr;
  Flags: cint;
begin
  Result := FIpcConnected;
  if FIpcConnected then Exit;
  if not FileExists(FSockPath) then Exit;

  FSockFD := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if FSockFD < 0 then Exit;

  FillChar(Addr, SizeOf(Addr), 0);
  Addr.family := AF_UNIX;
  StrPLCopy(Addr.path, FSockPath, SizeOf(Addr.path) - 1);

  if fpConnect(FSockFD, @Addr, SizeOf(Addr)) <> 0 then
  begin
    fpClose(FSockFD);
    FSockFD := -1;
    Exit;
  end;

  Flags := fpFcntl(FSockFD, F_GetFl, 0);
  if Flags >= 0 then
    fpFcntl(FSockFD, F_SetFl, Flags or O_NONBLOCK);

  FIpcConnected := True;
  Result := True;
end;
{$ELSE}
var
  H: THandle;
begin
  Result := FIpcConnected;
  if FIpcConnected then Exit;
  H := CreateFileW(PWideChar(WideString(FSockPath)), GENERIC_READ or GENERIC_WRITE,
    0, nil, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, 0);
  if H = INVALID_HANDLE_VALUE then Exit;
  FPipeH := H;
  FWriteEvent := CreateEvent(nil, True, False, nil);
  FReadEvent := CreateEvent(nil, True, False, nil);
  FIpcConnected := True;
  Result := True;
end;
{$ENDIF}

procedure TIptvSession.CloseIpc;
begin
  {$IFDEF UNIX}
  if FSockFD >= 0 then
  begin
    fpClose(FSockFD);
    FSockFD := -1;
  end;
  {$ENDIF}
  {$IFDEF WINDOWS}
  if FPipeH <> INVALID_HANDLE_VALUE then
  begin
    CancelIo(FPipeH);
    CloseHandle(FPipeH);
    FPipeH := INVALID_HANDLE_VALUE;
  end;
  if FWriteEvent <> 0 then
  begin
    CloseHandle(FWriteEvent);
    FWriteEvent := 0;
  end;
  if FReadEvent <> 0 then
  begin
    CloseHandle(FReadEvent);
    FReadEvent := 0;
  end;
  {$ENDIF}
  FIpcConnected := False;
end;

procedure TIptvSession.SendIpcRaw(const AJsonLine: string);
var
  Payload: RawByteString;
{$IFDEF UNIX}
  Sent, Total: ssize_t;
  Err, PollRes, RemainMs: LongInt;
  Pfd: TPollFD;
  DeadlineTick, NowTick: QWord;
{$ENDIF}
{$IFDEF WINDOWS}
  Written: DWORD;
  Ov: TOverlapped;
  WaitRes: DWORD;
{$ENDIF}
begin
  if not FIpcConnected then Exit;
  Payload := AJsonLine + #10;
  {$IFDEF UNIX}
  Total := 0;
  DeadlineTick := GetTickCount64 + 500;
  while Total < Length(Payload) do
  begin
    Sent := fpSend(FSockFD, @Payload[Total + 1], Length(Payload) - Total, MSG_NOSIGNAL);
    if Sent > 0 then
    begin
      Inc(Total, Sent);
      Continue;
    end;
    if Sent = 0 then
    begin
      CloseIpc;
      Break;
    end;
    Err := socketerror;
    if Err = ESysEINTR then
      Continue;
    if (Err = ESysEAGAIN) or (Err = ESysEWOULDBLOCK) then
    begin
      NowTick := GetTickCount64;
      if NowTick >= DeadlineTick then
      begin
        // Never leave a half-written JSON line without #10 on the IPC stream
        if Total > 0 then
          CloseIpc;
        Break;
      end;
      RemainMs := Integer(DeadlineTick - NowTick);
      if RemainMs > 100 then RemainMs := 100;
      Pfd.fd := FSockFD;
      Pfd.events := POLLOUT;
      Pfd.revents := 0;
      PollRes := fpPoll(@Pfd, 1, RemainMs);
      if (PollRes < 0) and (fpgeterrno <> ESysEINTR) then
      begin
        CloseIpc;
        Break;
      end;
      if (PollRes > 0) and ((Pfd.revents and (POLLERR or POLLHUP or POLLNVAL)) <> 0) then
      begin
        CloseIpc;
        Break;
      end;
      Continue;
    end;
    // Fatal socket error (EPIPE, ECONNRESET, etc.)
    CloseIpc;
    Break;
  end;
  {$ENDIF}
  {$IFDEF WINDOWS}
  if FWriteEvent = 0 then Exit;
  FillChar(Ov, SizeOf(Ov), 0);
  Ov.hEvent := FWriteEvent;
  ResetEvent(FWriteEvent);
  Written := 0;
  if not WriteFile(FPipeH, Payload[1], Length(Payload), Written, @Ov) then
  begin
    if GetLastError = ERROR_IO_PENDING then
    begin
      WaitRes := WaitForSingleObject(FWriteEvent, 120);
      if WaitRes = WAIT_OBJECT_0 then
        GetOverlappedResult(FPipeH, Ov, Written, False)
      else
        CancelIo(FPipeH);
    end;
  end;
  {$ENDIF}
end;

procedure TIptvSession.SendMpvCommand(const AJsonArgs: string);
begin
  Inc(FReqId);
  SendIpcRaw('{"command":[' + AJsonArgs + '],"request_id":' + IntToStr(FReqId) + '}');
end;

procedure TIptvSession.SendMpvSetStringProp(const APropName, AValue: string);
var
  Obj: TJSONObject;
  CmdArr: TJSONArray;
begin
  if not FIpcConnected then Exit;
  Obj := TJSONObject.Create;
  try
    CmdArr := TJSONArray.Create;
    CmdArr.Add('set_property');
    CmdArr.Add(APropName);
    CmdArr.Add(AValue);
    Obj.Add('command', CmdArr);
    Inc(FReqId);
    Obj.Add('request_id', FReqId);
    SendIpcRaw(Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

function TIptvSession.IsAllowedStreamUrl(const AUrl: string): Boolean;
var
  LowUrl: string;
begin
  LowUrl := LowerCase(Trim(AUrl));
  if LowUrl = '' then Exit(False);
  Result :=
    (Pos('http://', LowUrl) = 1) or
    (Pos('https://', LowUrl) = 1) or
    (Pos('rtsp://', LowUrl) = 1) or
    (Pos('rtsps://', LowUrl) = 1) or
    (Pos('rtmp://', LowUrl) = 1) or
    (Pos('rtmps://', LowUrl) = 1) or
    (Pos('rtp://', LowUrl) = 1) or
    (Pos('udp://', LowUrl) = 1) or
    (Pos('mms://', LowUrl) = 1) or
    (Pos('mmsh://', LowUrl) = 1);
end;

procedure TIptvSession.PushAssOverlay(AId: Integer; const AAssText: string);
var
  Obj: TJSONObject;
  CmdArr: TJSONArray;
  CleanAss: string;
begin
  if not FIpcConnected then Exit;
  // Strip Windows CR (#13) from TStringList.Text: libass splits on LF (#10) and renders
  // trailing #13 after vector tags as stray .notdef boxes while shifting vector baselines!
  CleanAss := StringReplace(AAssText, #13, '', [rfReplaceAll]);
  Obj := TJSONObject.Create;
  try
    CmdArr := TJSONArray.Create;
    CmdArr.Add('osd-overlay');
    CmdArr.Add(AId);
    CmdArr.Add('ass-events');
    CmdArr.Add(CleanAss);
    CmdArr.Add(ASS_CANVAS_W);
    CmdArr.Add(ASS_CANVAS_H);
    Obj.Add('command', CmdArr);
    Inc(FReqId);
    Obj.Add('request_id', FReqId);
    SendIpcRaw(Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure TIptvSession.ClearAssOverlay(AId: Integer);
begin
  if not FIpcConnected then Exit;
  SendMpvCommand('"osd-overlay",' + IntToStr(AId) + ',"none","",0,0');
  if AId = OVL_ID_INFO then
    RemoveLogoSlot(LOGO_SLOT_INFO)
  else if AId = OVL_ID_LIST then
    ClearLogoSlots(LOGO_SLOT_DETAIL, LOGO_SLOT_ROW_BASE + LIST_VIS_ROWS - 1);
end;

procedure TIptvSession.MapVirtualRectToOsd(VX, VY, VW, VH: Integer; out PX, PY, PW, PH: Integer);
var
  ScaleX, ScaleY: Double;
  W, H: Integer;
begin
  W := FOsdW;
  H := FOsdH;
  if W <= 0 then W := ASS_CANVAS_W;
  if H <= 0 then H := ASS_CANVAS_H;
  // Match mpv/libass osd-overlay (PlayResX=1920, PlayResY=1080, margins=0) mapping exactly:
  // libass maps X across [0..W] and Y across [0..H] without letterbox offsets.
  // TIptvLogoCache preserves the logo's own aspect ratio inside PW x PH with transparency.
  ScaleX := W / Double(ASS_CANVAS_W);
  ScaleY := H / Double(ASS_CANVAS_H);
  PX := Round(VX * ScaleX);
  PY := Round(VY * ScaleY);
  PW := Math.Max(16, Round(VW * ScaleX));
  PH := Math.Max(12, Round(VH * ScaleY));
end;

procedure TIptvSession.RemoveLogoSlot(ASlotId: Integer);
begin
  if (ASlotId < 0) or (ASlotId > High(FActiveLogoSig)) then Exit;
  if FActiveLogoSig[ASlotId] = '' then Exit;
  FActiveLogoSig[ASlotId] := '';
  if FIpcConnected then
    SendMpvCommand('"overlay-remove",' + IntToStr(ASlotId));
end;

procedure TIptvSession.ClearLogoSlots(AFromSlot, AToSlot: Integer);
var
  S: Integer;
begin
  for S := AFromSlot to AToSlot do
    RemoveLogoSlot(S);
end;

function TIptvSession.SetLogoOverlay(ASlotId, VX, VY, VW, VH: Integer; const ALogoUrl: string): Boolean;
var
  PX, PY, PW, PH: Integer;
  BgraPath, Sig: string;
  Obj: TJSONObject;
  CmdArr: TJSONArray;
begin
  Result := False;
  if (ASlotId < 0) or (ASlotId > High(FActiveLogoSig)) then Exit;
  if (not FIpcConnected) or (not Assigned(FLogoCache)) or (Trim(ALogoUrl) = '') then
  begin
    RemoveLogoSlot(ASlotId);
    Exit;
  end;

  MapVirtualRectToOsd(VX, VY, VW, VH, PX, PY, PW, PH);
  if not FLogoCache.TryGetLogoBgra(ALogoUrl, PW, PH, BgraPath) then
  begin
    RemoveLogoSlot(ASlotId);
    Exit;
  end;

  Sig := BgraPath + '@' + IntToStr(PX) + ',' + IntToStr(PY) + ',' + IntToStr(PW) + 'x' + IntToStr(PH);
  if FActiveLogoSig[ASlotId] = Sig then
    Exit(True);

  Obj := TJSONObject.Create;
  try
    CmdArr := TJSONArray.Create;
    CmdArr.Add('overlay-add');
    CmdArr.Add(ASlotId);
    CmdArr.Add(PX);
    CmdArr.Add(PY);
    CmdArr.Add(BgraPath);
    CmdArr.Add(0);
    CmdArr.Add('bgra');
    CmdArr.Add(PW);
    CmdArr.Add(PH);
    CmdArr.Add(PW * 4);
    Obj.Add('command', CmdArr);
    Inc(FReqId);
    Obj.Add('request_id', FReqId);
    SendIpcRaw(Obj.AsJSON);
    FActiveLogoSig[ASlotId] := Sig;
    Result := True;
  finally
    Obj.Free;
  end;
end;

function TIptvSession.WriteColorTempShader(AKelvin: Integer): string;

  procedure KelvinToRgb01(AK: Integer; out R, G, B: Double);
  var
    T: Double;
  begin
    T := AK / 100.0;
    if T <= 66.0 then
    begin
      R := 255.0;
      G := 99.4708025861 * Ln(Math.Max(1.0, T)) - 161.1195681661;
      if T <= 19.0 then
        B := 0.0
      else
        B := 138.5177312231 * Ln(Math.Max(1.0, T - 10.0)) - 305.0447927307;
    end
    else
    begin
      R := 329.698727446 * Power(Math.Max(1.0, T - 60.0), -0.1332047592);
      G := 288.1221695283 * Power(Math.Max(1.0, T - 60.0), -0.0755148492);
      B := 255.0;
    end;
    R := EnsureRange(R, 0.0, 255.0) / 255.0;
    G := EnsureRange(G, 0.0, 255.0) / 255.0;
    B := EnsureRange(B, 0.0, 255.0) / 255.0;
  end;

var
  R65, G65, B65, R, G, B, RR, GG, BB, MaxC: Double;
  FS: TFormatSettings;
  SL: TStringList;
  OutPath: string;
begin
  Result := '';
  if AKelvin < 3500 then AKelvin := 3500
  else if AKelvin > 9500 then AKelvin := 9500;
  if Abs(AKelvin - 6500) < 50 then Exit;

  KelvinToRgb01(6500, R65, G65, B65);
  KelvinToRgb01(AKelvin, R, G, B);
  RR := 1.0 + ((R / Math.Max(0.01, R65)) - 1.0) * 0.70;
  GG := 1.0 + ((G / Math.Max(0.01, G65)) - 1.0) * 0.70;
  BB := 1.0 + ((B / Math.Max(0.01, B65)) - 1.0) * 0.70;
  MaxC := Math.Max(RR, Math.Max(GG, BB));
  if MaxC > 0.001 then
  begin
    RR := RR / MaxC;
    GG := GG / MaxC;
    BB := BB / MaxC;
  end;

  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';

  Inc(FColorTempSeq);
  OutPath := GetIptvRuntimeDir +
    'telebento_ctemp_' + IntToStr(GetProcessID) + '_' + IntToStr(FColorTempSeq) + '.glsl';
  SL := TStringList.Create;
  try
    SL.Add('//!HOOK MAIN');
    SL.Add('//!BIND HOOKED');
    SL.Add('//!DESC TeleBento Color Temperature (' + IntToStr(AKelvin) + 'K)');
    SL.Add('vec4 hook() {');
    SL.Add('    vec4 color = HOOKED_tex(HOOKED_pos);');
    SL.Add('    color.rgb *= vec3(' +
      FormatFloat('0.0000', RR, FS) + ', ' +
      FormatFloat('0.0000', GG, FS) + ', ' +
      FormatFloat('0.0000', BB, FS) + ');');
    SL.Add('    return color;');
    SL.Add('}');
    try
      SL.SaveToFile(OutPath);
      Result := OutPath;
    except
      Result := '';
    end;
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.SendGlslShaderList(const AShaderPath: string);
var
  Obj: TJSONObject;
  CmdArr, ShaderArr: TJSONArray;
begin
  if not FIpcConnected then Exit;
  Obj := TJSONObject.Create;
  try
    CmdArr := TJSONArray.Create;
    CmdArr.Add('set_property');
    CmdArr.Add('glsl-shaders');
    ShaderArr := TJSONArray.Create;
    if AShaderPath <> '' then
      ShaderArr.Add(AShaderPath);
    CmdArr.Add(ShaderArr);
    Obj.Add('command', CmdArr);
    Inc(FReqId);
    Obj.Add('request_id', FReqId);
    SendIpcRaw(Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure TIptvSession.ApplyPictureSettings(ABrightness, AContrast, AColorTemp: Integer; ASendIpc: Boolean);
var
  OldPath, NewPath: string;
begin
  if ABrightness < -50 then ABrightness := -50
  else if ABrightness > 50 then ABrightness := 50;
  if AContrast < -50 then AContrast := -50
  else if AContrast > 50 then AContrast := 50;
  if AColorTemp < 3500 then AColorTemp := 3500
  else if AColorTemp > 9500 then AColorTemp := 9500;

  if ASendIpc and FIpcConnected then
  begin
    SendMpvCommand('"set_property","brightness",' + IntToStr(ABrightness));
    SendMpvCommand('"set_property","contrast",' + IntToStr(AContrast));
  end;

  OldPath := FColorTempShaderPath;
  if Abs(AColorTemp - 6500) < 50 then
  begin
    NewPath := '';
    if ASendIpc and FIpcConnected then
      SendGlslShaderList('');
    FColorTempShaderPath := '';
  end
  else
  begin
    NewPath := WriteColorTempShader(AColorTemp);
    if (NewPath <> '') and ASendIpc and FIpcConnected then
      SendGlslShaderList(NewPath);
    FColorTempShaderPath := NewPath;
  end;

  if (OldPath <> '') and (OldPath <> FColorTempShaderPath) and FileExists(OldPath) then
    SysUtils.DeleteFile(OldPath);
end;

procedure TIptvSession.FlushPendingPictureSave;
begin
  if FQpPicDirty and Assigned(FConfig) and (FConfigFile <> '') then
  begin
    FQpPicDirty := False;
    FConfig.SaveToFile(FConfigFile);
  end;
end;

procedure TIptvSession.QpRefreshState(ARefreshAudio: Boolean);
var
  ActiveTitle: string;
  Ch: TIptvChannel;
begin
  if ARefreshAudio then
    QueryAudioState(FQpAudioStatus, FQpAudioDevs);
  ActiveTitle := I18n.T('iptv.title');
  if (FCurrentChanIdx >= 0) and (FCurrentChanIdx < FManager.ChannelCount) then
  begin
    Ch := FManager.GetChannel(FCurrentChanIdx);
    if Ch.Name <> '' then
      ActiveTitle := I18n.T('iptv.title') + ' · ' + Ch.Name;
  end;
  FQpSysInfo := QueryQuickSystemInfo(
    (not Assigned(FConfig)) or FConfig.Settings.ClockFormat24h,
    Assigned(FInputMgr) and FInputMgr.GamepadConnected,
    ActiveTitle
  );
  FQpLastSysTick := GetTickCount64;
end;

procedure TIptvSession.QpRebuildRows;
var
  I, Cnt: Integer;

  procedure AddRow(AKind: TLiveQpKind; ADevIdx: Integer = -1);
  begin
    SetLength(FQpRows, Cnt + 1);
    FQpRows[Cnt].Kind := AKind;
    FQpRows[Cnt].DevIdx := ADevIdx;
    Inc(Cnt);
  end;

begin
  Cnt := 0;
  SetLength(FQpRows, 0);
  AddRow(lqkCloseTv);
  AddRow(lqkVolume);
  AddRow(lqkMute);
  AddRow(lqkPicBrightness);
  AddRow(lqkPicContrast);
  AddRow(lqkPicColorTemp);
  AddRow(lqkPicReset);
  for I := 0 to High(FQpAudioDevs) do
    AddRow(lqkAudioDev, I);
  AddRow(lqkRefreshAudio);
  if FQpFocusIdx < 0 then FQpFocusIdx := 0;
  if (Cnt > 0) and (FQpFocusIdx >= Cnt) then FQpFocusIdx := Cnt - 1;
  if FQpFocusIdx < FQpScrollTop then FQpScrollTop := FQpFocusIdx
  else if FQpFocusIdx >= FQpScrollTop + QP_VIS_ROWS then
    FQpScrollTop := FQpFocusIdx - QP_VIS_ROWS + 1;
  if FQpScrollTop < 0 then FQpScrollTop := 0;
end;

procedure TIptvSession.QpAdjustVolume(ADelta: Integer);
begin
  QpSetVolume(FQpAudioStatus.VolumePercent + ADelta);
end;

procedure TIptvSession.QpSetVolume(APct: Integer);
begin
  if APct < 0 then APct := 0
  else if APct > 100 then APct := 100;
  if SetMasterVolumePercent(APct, FQpAudioStatus.Backend) then
  begin
    FQpAudioStatus.VolumePercent := APct;
    if (APct > 0) and FQpAudioStatus.Muted then
    begin
      if ToggleMasterMute(FQpAudioStatus.Backend) then
        FQpAudioStatus.Muted := False;
    end;
    if not FQpAudioStatus.Muted then PlaySfx(uskNav);
  end
  else
    ShowStatusPill(I18n.T('quickPanel.audioUnavailable'), 2200);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpToggleMute;
begin
  if ToggleMasterMute(FQpAudioStatus.Backend) then
  begin
    FQpAudioStatus.Muted := not FQpAudioStatus.Muted;
    if not FQpAudioStatus.Muted then PlaySfx(uskSelect);
    if FQpAudioStatus.Muted then
      ShowStatusPill(I18n.T('quickPanel.mutedStatus'), 2000)
    else
      ShowStatusPill(I18n.T('quickPanel.unmutedStatus'), 2000);
  end
  else
    ShowStatusPill(I18n.T('quickPanel.audioUnavailable'), 2200);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpSetBrightness(AVal: Integer);
begin
  if not Assigned(FConfig) then Exit;
  if AVal < -50 then AVal := -50 else if AVal > 50 then AVal := 50;
  if FConfig.Settings.IptvBrightness = AVal then Exit;
  FConfig.Settings.IptvBrightness := AVal;
  FQpPicDirty := True;
  ApplyPictureSettings(AVal, FConfig.Settings.IptvContrast, FConfig.Settings.IptvColorTemp, True);
  PlaySfx(uskNav);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpSetContrast(AVal: Integer);
begin
  if not Assigned(FConfig) then Exit;
  if AVal < -50 then AVal := -50 else if AVal > 50 then AVal := 50;
  if FConfig.Settings.IptvContrast = AVal then Exit;
  FConfig.Settings.IptvContrast := AVal;
  FQpPicDirty := True;
  ApplyPictureSettings(FConfig.Settings.IptvBrightness, AVal, FConfig.Settings.IptvColorTemp, True);
  PlaySfx(uskNav);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpSetColorTemp(AKelvin: Integer);
begin
  if not Assigned(FConfig) then Exit;
  AKelvin := Round(AKelvin / 250.0) * 250;
  if AKelvin < 3500 then AKelvin := 3500 else if AKelvin > 9500 then AKelvin := 9500;
  if FConfig.Settings.IptvColorTemp = AKelvin then Exit;
  FConfig.Settings.IptvColorTemp := AKelvin;
  FQpPicDirty := True;
  ApplyPictureSettings(FConfig.Settings.IptvBrightness, FConfig.Settings.IptvContrast, AKelvin, True);
  PlaySfx(uskNav);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpResetPicture;
begin
  if not Assigned(FConfig) then Exit;
  FConfig.Settings.IptvBrightness := 0;
  FConfig.Settings.IptvContrast := 0;
  FConfig.Settings.IptvColorTemp := 6500;
  FQpPicDirty := True;
  ApplyPictureSettings(0, 0, 6500, True);
  PlaySfx(uskSelect);
  ShowStatusPill(I18n.T('quickPanel.pictureResetDone'), 2200);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpSelectAudioDev(ADevIdx: Integer);
var
  Dev: TAudioOutputDevice;
  I: Integer;
begin
  if (ADevIdx < 0) or (ADevIdx > High(FQpAudioDevs)) then Exit;
  Dev := FQpAudioDevs[ADevIdx];
  if SetDefaultAudioOutput(Dev.Id, Dev.Backend) then
  begin
    for I := 0 to High(FQpAudioDevs) do
      FQpAudioDevs[I].IsDefault := (I = ADevIdx);
    // Re-open mpv's audio output on the new default sink (essential on PipeWire/WirePlumber
    // where wpctl set-default does not move already-open streams immediately).
    if FIpcConnected then
      SendMpvCommand('"ao-reload"');
    QueryAudioState(FQpAudioStatus, FQpAudioDevs);
    QpRebuildRows;
    if not FQpAudioStatus.Muted then PlaySfx(uskSelect);
    ShowStatusPill(I18n.Fmt('quickPanel.outputSwitched', ['name', TruncStr(Dev.Name, 24)]), 2400);
  end
  else
    ShowStatusPill(I18n.T('quickPanel.outputSwitchFailed'), 2200);
  FDirtyQuick := True;
end;

procedure TIptvSession.QpActivateFocused;
var
  Row: TLiveQpRow;
begin
  if (FQpFocusIdx < 0) or (FQpFocusIdx > High(FQpRows)) then Exit;
  Row := FQpRows[FQpFocusIdx];
  case Row.Kind of
    lqkCloseTv:
      begin
        FlushPendingPictureSave;
        PlaySfx(uskBack);
        FQuitRequested := True;
      end;
    lqkVolume, lqkMute:
      QpToggleMute;
    lqkPicBrightness:
      begin
        QpSetBrightness(0);
        ShowStatusPill(I18n.T('quickPanel.brightnessLabel') + ': 0', 1800);
      end;
    lqkPicContrast:
      begin
        QpSetContrast(0);
        ShowStatusPill(I18n.T('quickPanel.contrastLabel') + ': 0', 1800);
      end;
    lqkPicColorTemp:
      begin
        QpSetColorTemp(6500);
        ShowStatusPill(I18n.T('quickPanel.colorTempLabel') + ': 6500K', 1800);
      end;
    lqkPicReset:
      QpResetPicture;
    lqkAudioDev:
      QpSelectAudioDev(Row.DevIdx);
    lqkRefreshAudio:
      begin
        QpRefreshState(True);
        QpRebuildRows;
        PlaySfx(uskSelect);
        ShowStatusPill(I18n.T('quickPanel.audioRefreshed'), 2200);
        FDirtyQuick := True;
      end;
  end;
end;

procedure TIptvSession.PumpIpcMessages;
var
  Buf: array[0..8191] of Byte;
  N, NLPos: Integer;
  Line: string;
{$IFDEF UNIX}
  R: ssize_t;
  Err: LongInt;
{$ENDIF}
{$IFDEF WINDOWS}
  Avail, Got, WaitRes, LastErr: DWORD;
  Ov: TOverlapped;
{$ENDIF}
begin
  if not FIpcConnected then Exit;

  {$IFDEF UNIX}
  while FIpcConnected do
  begin
    R := fpRecv(FSockFD, @Buf[0], SizeOf(Buf), 0);
    if R > 0 then
    begin
      SetString(Line, PAnsiChar(@Buf[0]), R);
      FIpcReadBuf := FIpcReadBuf + Line;
      if R < SizeOf(Buf) then Break;
    end
    else if R = 0 then
    begin
      // Peer (mpv) closed the UNIX IPC socket
      CloseIpc;
      Break;
    end
    else
    begin
      Err := socketerror;
      if Err = ESysEINTR then Continue;
      if (Err <> ESysEAGAIN) and (Err <> ESysEWOULDBLOCK) then
        CloseIpc;
      Break;
    end;
  end;
  {$ENDIF}

  {$IFDEF WINDOWS}
  while FIpcConnected and (FReadEvent <> 0) do
  begin
    Avail := 0;
    if not PeekNamedPipe(FPipeH, nil, 0, nil, @Avail, nil) then
    begin
      LastErr := GetLastError;
      if (LastErr = ERROR_BROKEN_PIPE) or (LastErr = ERROR_PIPE_NOT_CONNECTED) then
        CloseIpc;
      Break;
    end;
    if Avail = 0 then Break;
    N := Avail;
    if N > SizeOf(Buf) then N := SizeOf(Buf);
    FillChar(Ov, SizeOf(Ov), 0);
    Ov.hEvent := FReadEvent;
    ResetEvent(FReadEvent);
    Got := 0;
    if not ReadFile(FPipeH, Buf[0], N, Got, @Ov) then
    begin
      if GetLastError = ERROR_IO_PENDING then
      begin
        WaitRes := WaitForSingleObject(FReadEvent, 50);
        if WaitRes = WAIT_OBJECT_0 then
          GetOverlappedResult(FPipeH, Ov, Got, False)
        else
        begin
          CancelIo(FPipeH);
          Break;
        end;
      end
      else
        Break;
    end;
    if Got = 0 then Break;
    SetString(Line, PAnsiChar(@Buf[0]), Got);
    FIpcReadBuf := FIpcReadBuf + Line;
  end;
  {$ENDIF}

  while True do
  begin
    NLPos := Pos(#10, FIpcReadBuf);
    if NLPos <= 0 then Break;
    Line := Trim(Copy(FIpcReadBuf, 1, NLPos - 1));
    Delete(FIpcReadBuf, 1, NLPos);
    if Line <> '' then
      HandleIpcJsonLine(Line);
  end;
end;

procedure TIptvSession.HandleIpcJsonLine(const ALine: string);
var
  Parsed, ArgsNode, DataNode: TJSONData;
  Obj, SubObj: TJSONObject;
  Arr: TJSONArray;
  EvName, PropName, ReasonStr: string;
begin
  Parsed := nil;
  try
    try
      Parsed := GetJSON(ALine);
    except
      Exit;
    end;
    if not (Parsed is TJSONObject) then Exit;
    Obj := TJSONObject(Parsed);
    EvName := Obj.Get('event', '');

    if EvName = 'client-message' then
    begin
      ArgsNode := Obj.Find('args');
      if (ArgsNode is TJSONArray) and (TJSONArray(ArgsNode).Count >= 2) then
      begin
        Arr := TJSONArray(ArgsNode);
        if Arr.Strings[0] = 'telebento-key' then
          HandleMpvKeyMessage(Arr.Strings[1]);
      end;
    end
    else if (EvName = 'file-loaded') or (EvName = 'playback-restart') then
    begin
      FStreamRetryCount := 0;
      FStreamRetryAtTick := 0;
      if FStreamStatus <> 'live' then
      begin
        FStreamStatus := 'live';
        FStreamErrText := '';
        FDirtyInfo := True;
      end;
    end
    else if EvName = 'end-file' then
    begin
      ReasonStr := Obj.Get('reason', '');
      if ReasonStr = 'error' then
      begin
        FStreamErrText := Obj.Get('file_error', 'stream unavailable');
        if (FStreamRetryCount < 1) and (FCurrentChanIdx >= 0) then
        begin
          Inc(FStreamRetryCount);
          FStreamStatus := 'loading';
          FStreamRetryAtTick := GetTickCount64 + 1500;
          ShowStatusPill(I18n.T('iptv.retrying'), 1800);
          FDirtyInfo := True;
        end
        else
        begin
          FStreamRetryAtTick := 0;
          FStreamStatus := 'error';
          ShowInfoBannerTimed(9000);
          FDirtyInfo := True;
        end;
      end;
    end
    else if EvName = 'property-change' then
    begin
      PropName := Obj.Get('name', '');
      DataNode := Obj.Find('data');
      if (PropName = 'mouse-pos') and (DataNode is TJSONObject) then
      begin
        SubObj := TJSONObject(DataNode);
        FMouseX := SubObj.Get('x', FMouseX);
        FMouseY := SubObj.Get('y', FMouseY);
      end
      else if (PropName = 'osd-dimensions') and (DataNode is TJSONObject) then
      begin
        SubObj := TJSONObject(DataNode);
        if (SubObj.Get('w', 0) > 0) and (SubObj.Get('h', 0) > 0) and
           ((SubObj.Get('w', 0) <> FOsdW) or (SubObj.Get('h', 0) <> FOsdH)) then
        begin
          FOsdW := SubObj.Get('w', 1920);
          FOsdH := SubObj.Get('h', 1080);
          ClearLogoSlots(LOGO_SLOT_INFO, LOGO_SLOT_ROW_BASE + LIST_VIS_ROWS - 1);
          if FInfoBannerVisible then FDirtyInfo := True;
          if FOverlayMode = iomChannelList then FDirtyList := True;
        end;
      end;
    end
    else if EvName = 'shutdown' then
      FQuitRequested := True;
  finally
    Parsed.Free;
  end;
end;

procedure TIptvSession.HandleMpvKeyMessage(const AKeyName: string);
begin
  if AKeyName = 'up' then HandleNavAction(Self, naUp)
  else if AKeyName = 'down' then HandleNavAction(Self, naDown)
  else if AKeyName = 'left' then HandleNavAction(Self, naLeft)
  else if AKeyName = 'right' then HandleNavAction(Self, naRight)
  else if AKeyName = 'confirm' then HandleNavAction(Self, naConfirm)
  else if AKeyName = 'back' then HandleNavAction(Self, naBack)
  else if AKeyName = 'ch_up' then
  begin
    if FOverlayMode <> iomNone then PageMoveOverlay(-1) else ZapChannel(-1);
  end
  else if AKeyName = 'ch_down' then
  begin
    if FOverlayMode <> iomNone then PageMoveOverlay(1) else ZapChannel(1);
  end
  else if AKeyName = 'info' then
  begin
    if FOverlayMode = iomQuickPanel then
      CloseOverlays
    else if FOverlayMode <> iomNone then
    begin
      if FContextMenuOpen then CloseContextMenu else OpenContextMenu;
    end
    else
      ToggleInfoBanner;
  end
  else if AKeyName = 'guide' then
  begin
    if FOverlayMode = iomFullGuide then CloseOverlays else OpenFullGuide;
  end
  else if AKeyName = 'list' then
  begin
    if FOverlayMode = iomChannelList then CloseOverlays else OpenChannelList;
  end
  else if AKeyName = 'country_prev' then SwitchCountry(-1)
  else if AKeyName = 'country_next' then SwitchCountry(1)
  else if AKeyName = 'provider_prev' then SwitchProvider(-1)
  else if AKeyName = 'provider_next' then SwitchProvider(1)
  else if AKeyName = 'filter_prev' then CyclePlatformFilter(-1, FOverlayMode = iomNone)
  else if AKeyName = 'filter_next' then CyclePlatformFilter(1, FOverlayMode = iomNone)
  else if AKeyName = 'fav_toggle' then ToggleSelectedFavorite
  else if AKeyName = 'quick_panel' then OpenLiveTvQuickPanel
  else if AKeyName = 'refresh' then
  begin
    if FOverlayMode = iomQuickPanel then
    begin
      QpRefreshState(True);
      QpRebuildRows;
      PlaySfx(uskSelect);
      ShowStatusPill(I18n.T('quickPanel.audioRefreshed'), 2200);
      FDirtyQuick := True;
    end
    else
      ForceRefreshListAndEpg;
  end
  else if AKeyName = 'mute' then
  begin
    if FOverlayMode = iomQuickPanel then QpToggleMute else ToggleMpvMute;
  end
  else if AKeyName = 'vol_up' then
  begin
    if FOverlayMode = iomQuickPanel then QpAdjustVolume(5) else AdjustMpvVolume(5);
  end
  else if AKeyName = 'vol_down' then
  begin
    if FOverlayMode = iomQuickPanel then QpAdjustVolume(-5) else AdjustMpvVolume(-5);
  end
  else if (Length(AKeyName) = 7) and (Copy(AKeyName, 1, 6) = 'digit_') then
    PushDigit(AKeyName[7])
  else if AKeyName = 'mouse_click' then HandleMouseClick(False)
  else if AKeyName = 'mouse_rclick' then HandleMouseClick(True)
  else if AKeyName = 'wheel_up' then HandleMouseWheel(1)
  else if AKeyName = 'wheel_down' then HandleMouseWheel(-1);
end;

procedure TIptvSession.HandleMouseClick(ARightButton: Boolean);
var
  VX, VY, Slot, TargetIdx, RealIdx, FCnt, ChipW, ChipIdx: Integer;
  CtxX0, CtxX1, CtxY0, CtxRowY: Integer;
begin
  if FOsdW <= 0 then FOsdW := 1920;
  if FOsdH <= 0 then FOsdH := 1080;
  VX := Round((FMouseX / FOsdW) * ASS_CANVAS_W);
  VY := Round((FMouseY / FOsdH) * ASS_CANVAS_H);

  // If Context Menu is open, route clicks to it first
  if FContextMenuOpen then
  begin
    if ARightButton then
    begin
      CloseContextMenu;
      Exit;
    end;
    if FOverlayMode = iomChannelList then CtxX0 := 540 else CtxX0 := 640;
    CtxX1 := CtxX0 + 640;
    CtxY0 := 246;
    if (VX < CtxX0) or (VX > CtxX1) or (VY < CtxY0) or (VY > CtxY0 + 574) then
    begin
      CloseContextMenu;
      Exit;
    end;
    CtxRowY := CtxY0 + 114;
    if (VY >= CtxRowY) and (VY < CtxRowY + CTX_ITEM_COUNT * 68) then
    begin
      Slot := (VY - CtxRowY) div 68;
      if (Slot >= 0) and (Slot < CTX_ITEM_COUNT) then
      begin
        FContextMenuIdx := Slot;
        if (Slot in [1, 2, 3]) and (VX < CtxX0 + 420) and (VX >= CtxX0 + 260) then
          ExecuteContextMenuAction(-1)
        else
          ExecuteContextMenuAction(1);
      end;
    end;
    Exit;
  end;

  if FOverlayMode = iomQuickPanel then
  begin
    if ARightButton or (VX < 1260) then
    begin
      CloseOverlays;
      Exit;
    end;
    // Close [X] button top-right (X=1840..1880, Y=36..76)
    if (VX >= 1840) and (VX <= 1880) and (VY >= 36) and (VY <= 76) then
    begin
      CloseOverlays;
      Exit;
    end;
    // Scrollable rows (Y=128..812, 9 rows * 76px)
    if (VY >= 128) and (VY < 128 + QP_VIS_ROWS * 76) then
    begin
      Slot := (VY - 128) div 76;
      TargetIdx := FQpScrollTop + Slot;
      if (TargetIdx >= 0) and (TargetIdx <= High(FQpRows)) then
      begin
        FQpFocusIdx := TargetIdx;
        FDirtyQuick := True;
        case FQpRows[TargetIdx].Kind of
          lqkVolume:
            begin
              if (VX >= 1300) and (VX <= 1354) then QpAdjustVolume(-5)
              else if (VX >= 1810) and (VX <= 1864) then QpAdjustVolume(5)
              else if (VX > 1354) and (VX < 1810) then
                QpSetVolume(Round(((VX - 1364) * 100.0) / 436.0))
              else
                QpToggleMute;
            end;
          lqkPicBrightness:
            begin
              if (VX >= 1300) and (VX <= 1354) then QpSetBrightness(FConfig.Settings.IptvBrightness - 5)
              else if (VX >= 1810) and (VX <= 1864) then QpSetBrightness(FConfig.Settings.IptvBrightness + 5)
              else if (VX > 1354) and (VX < 1810) then
                QpSetBrightness(Round((((VX - 1364) / 436.0) * 100.0) - 50.0));
            end;
          lqkPicContrast:
            begin
              if (VX >= 1300) and (VX <= 1354) then QpSetContrast(FConfig.Settings.IptvContrast - 5)
              else if (VX >= 1810) and (VX <= 1864) then QpSetContrast(FConfig.Settings.IptvContrast + 5)
              else if (VX > 1354) and (VX < 1810) then
                QpSetContrast(Round((((VX - 1364) / 436.0) * 100.0) - 50.0));
            end;
          lqkPicColorTemp:
            begin
              if (VX >= 1300) and (VX <= 1354) then QpSetColorTemp(FConfig.Settings.IptvColorTemp - 250)
              else if (VX >= 1810) and (VX <= 1864) then QpSetColorTemp(FConfig.Settings.IptvColorTemp + 250)
              else if (VX > 1354) and (VX < 1810) then
                QpSetColorTemp(3500 + Round(((VX - 1364) / 436.0) * 6000.0));
            end;
        else
          QpActivateFocused;
        end;
      end;
    end;
    Exit;
  end;

  if ARightButton then
  begin
    // Right-click selects channel row under cursor if in Channel List, then opens Context Menu
    if (FOverlayMode = iomChannelList) and (VX >= 1236) and (VY >= 176) and (VY <= 792) then
    begin
      Slot := (VY - 176) div 68;
      TargetIdx := FListScrollTop + Slot;
      if RealIdxFromFiltered(TargetIdx) >= 0 then
      begin
        FListCursorIdx := TargetIdx;
        FDirtyList := True;
      end;
    end;
    OpenContextMenu;
    Exit;
  end;

  if FOverlayMode = iomChannelList then
  begin
    // Click outside right panel closes it
    if VX < 1236 then
    begin
      CloseOverlays;
      Exit;
    end;
    // Click on top header provider badge (Y = 24..76) cycles provider
    if (VY >= 24) and (VY <= 76) then
    begin
      SwitchProvider(1);
      Exit;
    end;
    // Country switcher bar (Y = 80..124)
    if (VY >= 80) and (VY <= 124) then
    begin
      if FManager.ProviderCode = 'custom' then
        SwitchProvider(1)
      else if VX < 1568 then
        SwitchCountry(-1)
      else
        SwitchCountry(1);
      Exit;
    end;
    // Platform filter chips bar (Y = 128..168)
    if (VY >= 128) and (VY <= 168) then
    begin
      FCnt := Length(FAvailFilters);
      if (FCnt > 0) and (VX >= 1262) and (VX <= 1874) then
      begin
        ChipW := (1874 - 1262) div FCnt;
        if ChipW > 0 then
        begin
          ChipIdx := (VX - 1262) div ChipW;
          if ChipIdx < 0 then ChipIdx := 0;
          if ChipIdx >= FCnt then ChipIdx := FCnt - 1;
          SetPlatformFilter(FAvailFilters[ChipIdx], False);
        end;
      end;
      Exit;
    end;
    // Channel rows (Y = 176..788, 9 rows * 68px)
    if (VY >= 176) and (VY <= 792) then
    begin
      Slot := (VY - 176) div 68;
      TargetIdx := FListScrollTop + Slot;
      RealIdx := RealIdxFromFiltered(TargetIdx);
      if RealIdx >= 0 then
      begin
        FListCursorIdx := TargetIdx;
        // Clicking the star badge on the right side of the row toggles Favorite without closing the list
        if VX >= 1824 then
        begin
          ToggleFavoriteForChannel(RealIdx);
          Exit;
        end;
        TuneChannel(RealIdx, True);
        CloseOverlays;
      end;
      Exit;
    end;
    Exit;
  end;

  if FOverlayMode = iomFullGuide then
  begin
    // Click on title/provider header left (X = 24..740, Y = 28..92) switches provider
    if (VY >= 28) and (VY <= 92) and (VX >= 24) and (VX <= 740) then
    begin
      SwitchProvider(1);
      Exit;
    end;
    // Click on platform filter pill (X = 760..1180, Y = 28..92)
    if (VY >= 28) and (VY <= 92) and (VX >= 760) and (VX <= 1180) then
    begin
      if VX < 970 then CyclePlatformFilter(-1, False) else CyclePlatformFilter(1, False);
      Exit;
    end;
    // Header time shift click (X = 1200..1650, Y = 28..92)
    if (VY >= 28) and (VY <= 92) and (VX >= 1200) and (VX <= 1650) then
    begin
      if VX < 1425 then
        FGuideWinStartUtc := FGuideWinStartUtc - 1800
      else
        FGuideWinStartUtc := FGuideWinStartUtc + 1800;
      AlignGuideSelection;
      FDirtyGuide := True;
      Exit;
    end;
    // Grid rows (Y = 144..848, 8 rows * 88px)
    if (VY >= 144) and (VY <= 848) then
    begin
      Slot := (VY - 144) div 88;
      TargetIdx := FGuideScrollTop + Slot;
      RealIdx := RealIdxFromFiltered(TargetIdx);
      if RealIdx >= 0 then
      begin
        if TargetIdx = FGuideRowIdx then
        begin
          TuneChannel(RealIdx, True);
          CloseOverlays;
        end
        else
        begin
          FGuideRowIdx := TargetIdx;
          AlignGuideSelection;
          FDirtyGuide := True;
        end;
      end;
      Exit;
    end;
    Exit;
  end;

  // No overlay open: click right edge opens channel list, click bottom toggles info banner
  if VX >= 1420 then
    OpenChannelList
  else if VY >= 800 then
    ToggleInfoBanner
  else
    OpenChannelList;
end;

procedure TIptvSession.HandleMouseWheel(ADelta: Integer);
begin
  if FOverlayMode = iomQuickPanel then
  begin
    if ADelta > 0 then HandleNavAction(Self, naUp) else HandleNavAction(Self, naDown);
  end
  else if FOverlayMode = iomChannelList then
  begin
    if ADelta > 0 then HandleNavAction(Self, naUp) else HandleNavAction(Self, naDown);
  end
  else if FOverlayMode = iomFullGuide then
  begin
    if ADelta > 0 then HandleNavAction(Self, naUp) else HandleNavAction(Self, naDown);
  end
  else
  begin
    if ADelta > 0 then ZapChannel(-1) else ZapChannel(1);
  end;
end;

procedure TIptvSession.TuneChannel(AIdx: Integer; AShowInfo: Boolean = True; AIsRetry: Boolean = False);
var
  Ch: TIptvChannel;
  NowProg, NextProg: TIptvProgramme;
  HasNow, HasNext: Boolean;
  Obj: TJSONObject;
  CmdArr: TJSONArray;
  EffUA: string;
begin
  if (AIdx < 0) or (AIdx >= FManager.ChannelCount) then Exit;
  FCurrentChanIdx := AIdx;
  FListCursorIdx := FindFilteredPos(AIdx);
  FGuideRowIdx := FindFilteredPos(AIdx);
  Ch := FManager.GetChannel(AIdx);

  if not AIsRetry then
  begin
    FStreamRetryCount := 0;
    FStreamRetryAtTick := 0;
  end;

  // Debounced persistence of last watched channel (avoids disk thrash during fast zapping)
  if Assigned(FConfig) and (FConfig.Settings.IptvLastChannelId <> Ch.Id) then
  begin
    FConfig.Settings.IptvLastChannelId := Ch.Id;
    FLastChanSavePending := True;
    FLastChanSaveAtTick := GetTickCount64 + 2500;
  end;

  if not IsAllowedStreamUrl(Ch.StreamUrl) then
  begin
    FStreamStatus := 'error';
    FStreamErrText := 'Unsupported stream URL scheme';
    if AShowInfo then ShowInfoBannerTimed(6500);
    FDirtyInfo := True;
    Exit;
  end;

  FStreamStatus := 'loading';
  FStreamErrText := '';

  // Always reset/apply per-channel User-Agent & Referrer via set_property so:
  // 1) custom UA/referrer never leaks to subsequent channels
  // 2) loadfile stays 3-arg compatible across both mpv <0.38 and mpv >=0.38 (where 4th arg is index)
  EffUA := Trim(Ch.UserAgent);
  if EffUA = '' then EffUA := DEFAULT_MPV_USER_AGENT;
  SendMpvSetStringProp('user-agent', EffUA);
  SendMpvSetStringProp('referrer', Trim(Ch.Referer));

  Obj := TJSONObject.Create;
  try
    CmdArr := TJSONArray.Create;
    CmdArr.Add('loadfile');
    CmdArr.Add(Ch.StreamUrl);
    CmdArr.Add('replace');
    Obj.Add('command', CmdArr);
    Inc(FReqId);
    Obj.Add('request_id', FReqId);
    SendIpcRaw(Obj.AsJSON);
  finally
    Obj.Free;
  end;

  FManager.GetNowAndNext(FCurrentChanIdx, UtcNowUnix, NowProg, HasNow, NextProg, HasNext);
  FLastAnnouncedChanIdx := FCurrentChanIdx;
  if HasNow then FLastAnnouncedProgStart := NowProg.StartUtc
  else FLastAnnouncedProgStart := 0;

  if AShowInfo then
    ShowInfoBannerTimed(6500);
  FDirtyInfo := True;
  if FOverlayMode = iomChannelList then FDirtyList := True;
  if FOverlayMode = iomFullGuide then FDirtyGuide := True;
end;

procedure TIptvSession.FlushPendingLastChannelSave;
begin
  if FLastChanSavePending and Assigned(FConfig) and (FConfigFile <> '') then
  begin
    FLastChanSavePending := False;
    FLastChanSaveAtTick := 0;
    FConfig.SaveToFile(FConfigFile);
  end;
end;

procedure TIptvSession.PageMoveOverlay(ADir: Integer);
var
  Cnt, Step: Integer;
begin
  Cnt := Length(FFilteredIndices);
  if Cnt <= 0 then Exit;
  if FOverlayMode = iomChannelList then
  begin
    Step := LIST_VIS_ROWS;
    if ADir < 0 then
    begin
      FListCursorIdx := Max(0, FListCursorIdx - Step);
      FListScrollTop := Max(0, FListScrollTop - Step);
      if FListCursorIdx < FListScrollTop then FListScrollTop := FListCursorIdx;
    end
    else
    begin
      FListCursorIdx := Min(Cnt - 1, FListCursorIdx + Step);
      if FListCursorIdx >= FListScrollTop + LIST_VIS_ROWS then
        FListScrollTop := Max(0, Min(Cnt - LIST_VIS_ROWS, FListCursorIdx - LIST_VIS_ROWS + 1));
    end;
    PlaySfx(uskNav);
    FDirtyList := True;
  end
  else if FOverlayMode = iomFullGuide then
  begin
    Step := GUIDE_VIS_ROWS;
    if ADir < 0 then
    begin
      FGuideRowIdx := Max(0, FGuideRowIdx - Step);
      FGuideScrollTop := Max(0, FGuideScrollTop - Step);
      if FGuideRowIdx < FGuideScrollTop then FGuideScrollTop := FGuideRowIdx;
    end
    else
    begin
      FGuideRowIdx := Min(Cnt - 1, FGuideRowIdx + Step);
      if FGuideRowIdx >= FGuideScrollTop + GUIDE_VIS_ROWS then
        FGuideScrollTop := Max(0, Min(Cnt - GUIDE_VIS_ROWS, FGuideRowIdx - GUIDE_VIS_ROWS + 1));
    end;
    AlignGuideSelection;
    PlaySfx(uskNav);
    FDirtyGuide := True;
  end;
end;

procedure TIptvSession.ForceRefreshListAndEpg;
begin
  PlaySfx(uskSelect);
  ShowStatusPill(I18n.T('iptv.refreshing'), 3200);
  FManager.LoadSource(FManager.CountryCode, FManager.ProviderCode, FActiveIncludeFast,
    FActiveCustomPlaylist, FActiveCustomEpg, True);
  if FOverlayMode = iomChannelList then FDirtyList := True;
  if FOverlayMode = iomFullGuide then FDirtyGuide := True;
end;

procedure TIptvSession.ZapChannel(ADelta: Integer);
var
  Cnt, CurPos, NextPos, NextIdx: Integer;
begin
  Cnt := Length(FFilteredIndices);
  if Cnt > 0 then
  begin
    CurPos := FindFilteredPos(FCurrentChanIdx);
    if RealIdxFromFiltered(CurPos) <> FCurrentChanIdx then
    begin
      if ADelta >= 0 then NextPos := 0 else NextPos := Cnt - 1;
    end
    else
      NextPos := ((CurPos + ADelta) mod Cnt + Cnt) mod Cnt;
    NextIdx := RealIdxFromFiltered(NextPos);
    if NextIdx >= 0 then
    begin
      PlaySfx(uskNav);
      TuneChannel(NextIdx, True);
      Exit;
    end;
  end;

  Cnt := FManager.ChannelCount;
  if Cnt <= 0 then Exit;
  if FCurrentChanIdx < 0 then NextIdx := 0
  else NextIdx := ((FCurrentChanIdx + ADelta) mod Cnt + Cnt) mod Cnt;
  PlaySfx(uskNav);
  TuneChannel(NextIdx, True);
end;

procedure TIptvSession.SwitchCountry(ADelta: Integer);
var
  NewCode: string;
begin
  if FManager.ProviderCode = 'custom' then
  begin
    SwitchProvider(ADelta);
    Exit;
  end;
  NewCode := CycleIptvCountryCode(FManager.CountryCode, ADelta, False);
  if NewCode = FManager.CountryCode then Exit;
  PlaySfx(uskTab);
  if Assigned(FConfig) then
  begin
    FConfig.Settings.IptvCountry := NewCode;
    FConfig.SaveToFile(FConfigFile);
  end;
  ShowStatusPill(I18n.Fmt('iptv.loadingCountry', ['country', GetIptvCountryLabel(NewCode)]), 3500);
  FCurrentChanIdx := -1;
  FFilterPlatform := '';
  FListCursorIdx := 0;
  FListScrollTop := 0;
  FGuideRowIdx := 0;
  FGuideScrollTop := 0;
  FPendingInitialTune := True;
  FManager.LoadSource(NewCode, FManager.ProviderCode, FActiveIncludeFast,
    FActiveCustomPlaylist, FActiveCustomEpg, False);
  RebuildFilteredChannels;
  if FManager.ChannelCount > 0 then
  begin
    FPendingInitialTune := False;
    TuneChannel(0, FOverlayMode = iomNone);
  end;
  FDirtyInfo := True;
  FDirtyList := True;
  FDirtyGuide := True;
end;

procedure TIptvSession.SwitchProvider(ADelta: Integer);
var
  NewProv: string;
  AllowCustom: Boolean;
begin
  AllowCustom := Trim(FActiveCustomPlaylist) <> '';
  NewProv := CycleIptvProviderCode(FManager.ProviderCode, ADelta, False, AllowCustom);
  if NewProv = FManager.ProviderCode then Exit;
  PlaySfx(uskTab);
  if Assigned(FConfig) then
  begin
    FConfig.Settings.IptvProvider := NewProv;
    FConfig.SaveToFile(FConfigFile);
  end;
  ShowStatusPill(I18n.Fmt('iptv.switchingProvider', ['provider', GetIptvProviderLabel(NewProv)]), 3500);
  FCurrentChanIdx := -1;
  FFilterPlatform := '';
  FListCursorIdx := 0;
  FListScrollTop := 0;
  FGuideRowIdx := 0;
  FGuideScrollTop := 0;
  FPendingInitialTune := True;
  FManager.LoadSource(FManager.CountryCode, NewProv, FActiveIncludeFast,
    FActiveCustomPlaylist, FActiveCustomEpg, False);
  RebuildFilteredChannels;
  if FManager.ChannelCount > 0 then
  begin
    FPendingInitialTune := False;
    TuneChannel(0, FOverlayMode = iomNone);
  end;
  FDirtyInfo := True;
  FDirtyList := True;
  FDirtyGuide := True;
end;

procedure TIptvSession.RebuildFilteredChannels;
const
  ORDER_TAGS: array[0..3] of string = ('tv', 'pluto', 'samsung', 'rakuten');
var
  Counts: array[0..3] of Integer;
  FavCount, I, J, Total, N, FIdx: Integer;
  Ch: TIptvChannel;
  Tag: string;
  FilterStillValid: Boolean;
begin
  Total := FManager.ChannelCount;
  FavCount := 0;
  for J := 0 to 3 do Counts[J] := 0;
  for I := 0 to Total - 1 do
  begin
    Ch := FManager.GetChannel(I);
    if Assigned(FConfig) and FConfig.IsIptvFavorite(Ch.Id) then
      Inc(FavCount);
    Tag := LowerCase(Trim(Ch.PlatformTag));
    if Tag = 'pluto' then Inc(Counts[1])
    else if Tag = 'samsung' then Inc(Counts[2])
    else if Tag = 'rakuten' then Inc(Counts[3])
    else Inc(Counts[0]);
  end;

  // Build available non-empty chips:
  // If user has favorites in this list, put ★ Favorites FIRST, followed by All, TV, Pluto, Samsung, Rakuten!
  SetLength(FAvailFilters, 0);
  SetLength(FAvailFilterCounts, 0);
  if FavCount > 0 then
  begin
    SetLength(FAvailFilters, 1);
    SetLength(FAvailFilterCounts, 1);
    FAvailFilters[0] := 'fav';
    FAvailFilterCounts[0] := FavCount;
  end;
  FIdx := Length(FAvailFilters);
  SetLength(FAvailFilters, FIdx + 1);
  SetLength(FAvailFilterCounts, FIdx + 1);
  FAvailFilters[FIdx] := '';
  FAvailFilterCounts[FIdx] := Total;

  N := 0;
  for J := 0 to 3 do if Counts[J] > 0 then Inc(N);
  if N > 1 then
  begin
    for J := 0 to 3 do
    begin
      if Counts[J] > 0 then
      begin
        FIdx := Length(FAvailFilters);
        SetLength(FAvailFilters, FIdx + 1);
        SetLength(FAvailFilterCounts, FIdx + 1);
        FAvailFilters[FIdx] := ORDER_TAGS[J];
        FAvailFilterCounts[FIdx] := Counts[J];
      end;
    end;
  end;

  FilterStillValid := False;
  for J := 0 to High(FAvailFilters) do
    if FAvailFilters[J] = FFilterPlatform then
    begin
      FilterStillValid := True;
      Break;
    end;
  if not FilterStillValid then
    FFilterPlatform := '';

  SetLength(FFilteredIndices, Total);
  N := 0;
  for I := 0 to Total - 1 do
  begin
    if FFilterPlatform = '' then
    begin
      FFilteredIndices[N] := I;
      Inc(N);
    end
    else if FFilterPlatform = 'fav' then
    begin
      Ch := FManager.GetChannel(I);
      if Assigned(FConfig) and FConfig.IsIptvFavorite(Ch.Id) then
      begin
        FFilteredIndices[N] := I;
        Inc(N);
      end;
    end
    else
    begin
      Ch := FManager.GetChannel(I);
      Tag := LowerCase(Trim(Ch.PlatformTag));
      if Tag = '' then Tag := 'tv';
      if Tag = FFilterPlatform then
      begin
        FFilteredIndices[N] := I;
        Inc(N);
      end;
    end;
  end;
  SetLength(FFilteredIndices, N);

  if FListCursorIdx >= N then FListCursorIdx := Max(0, N - 1);
  if FListScrollTop > FListCursorIdx then FListScrollTop := FListCursorIdx;
  if FGuideRowIdx >= N then FGuideRowIdx := Max(0, N - 1);
  if FGuideScrollTop > FGuideRowIdx then FGuideScrollTop := FGuideRowIdx;
end;

procedure TIptvSession.SelectInitialFilterForChannel(AChanIdx: Integer);
var
  Ch: TIptvChannel;
begin
  if (AChanIdx >= 0) and (AChanIdx < FManager.ChannelCount) and Assigned(FConfig) then
  begin
    Ch := FManager.GetChannel(AChanIdx);
    if FConfig.IsIptvFavorite(Ch.Id) then
      FFilterPlatform := 'fav'
    else
      FFilterPlatform := '';
  end
  else
    FFilterPlatform := '';
  RebuildFilteredChannels;
end;

function TIptvSession.RealIdxFromFiltered(APos: Integer): Integer;
begin
  if (APos >= 0) and (APos <= High(FFilteredIndices)) then
    Result := FFilteredIndices[APos]
  else
    Result := -1;
end;

function TIptvSession.FindFilteredPos(ARealIdx: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FFilteredIndices) do
    if FFilteredIndices[I] = ARealIdx then
      Exit(I);
  Result := 0;
end;

procedure TIptvSession.SetPlatformFilter(const ACode: string; AShowPill: Boolean = True);
var
  NewCode: string;
begin
  NewCode := LowerCase(Trim(ACode));
  if NewCode = FFilterPlatform then Exit;
  FFilterPlatform := NewCode;
  RebuildFilteredChannels;
  FListCursorIdx := FindFilteredPos(FCurrentChanIdx);
  FListScrollTop := Max(0, FListCursorIdx - 2);
  FGuideRowIdx := FindFilteredPos(FCurrentChanIdx);
  FGuideScrollTop := Max(0, FGuideRowIdx - 2);
  PlaySfx(uskTab);
  if AShowPill then
    ShowStatusPill(I18n.Fmt('iptv.filterSwitched', [
      'filter', GetIptvPlatformLabel(FFilterPlatform),
      'count', IntToStr(Length(FFilteredIndices))
    ]), 2400);
  if FOverlayMode = iomChannelList then FDirtyList := True;
  if FOverlayMode = iomFullGuide then
  begin
    AlignGuideSelection;
    FDirtyGuide := True;
  end;
end;

procedure TIptvSession.CyclePlatformFilter(ADelta: Integer; AAutoOpenList: Boolean = False);
var
  I, CurIdx, NextIdx, FCnt: Integer;
begin
  RebuildFilteredChannels;
  FCnt := Length(FAvailFilters);
  if FCnt <= 1 then
  begin
    if AAutoOpenList and (FOverlayMode = iomNone) then OpenChannelList;
    Exit;
  end;
  CurIdx := 0;
  for I := 0 to FCnt - 1 do
    if FAvailFilters[I] = FFilterPlatform then
    begin
      CurIdx := I;
      Break;
    end;
  NextIdx := ((CurIdx + ADelta) mod FCnt + FCnt) mod FCnt;
  if AAutoOpenList and (FOverlayMode = iomNone) then
    OpenChannelList;
  SetPlatformFilter(FAvailFilters[NextIdx], True);
end;

procedure TIptvSession.ToggleFavoriteForChannel(ARealIdx: Integer);
var
  Ch: TIptvChannel;
  Added: Boolean;
begin
  if (not Assigned(FConfig)) or (ARealIdx < 0) or (ARealIdx >= FManager.ChannelCount) then Exit;
  Ch := FManager.GetChannel(ARealIdx);
  Added := FConfig.ToggleIptvFavorite(Ch.Id);
  FConfig.SaveToFile(FConfigFile);
  RebuildFilteredChannels;
  PlaySfx(uskSelect);
  if Added then
    ShowStatusPill('★ ' + I18n.Fmt('iptv.favAdded', ['name', TruncStr(Ch.Name, 22)]), 2400)
  else
    ShowStatusPill(I18n.Fmt('iptv.favRemoved', ['name', TruncStr(Ch.Name, 22)]), 2400);
  FDirtyInfo := True;
  if FOverlayMode = iomChannelList then FDirtyList := True;
  if FOverlayMode = iomFullGuide then
  begin
    AlignGuideSelection;
    FDirtyGuide := True;
  end;
end;

procedure TIptvSession.ToggleSelectedFavorite;
var
  TargetReal: Integer;
begin
  if FOverlayMode = iomChannelList then
    TargetReal := RealIdxFromFiltered(FListCursorIdx)
  else if FOverlayMode = iomFullGuide then
    TargetReal := RealIdxFromFiltered(FGuideRowIdx)
  else
    TargetReal := FCurrentChanIdx;
  if TargetReal >= 0 then
    ToggleFavoriteForChannel(TargetReal);
end;

function TIptvSession.GetContextTargetRealIdx: Integer;
begin
  Result := -1;
  if FOverlayMode = iomChannelList then
    Result := RealIdxFromFiltered(FListCursorIdx)
  else if FOverlayMode = iomFullGuide then
    Result := RealIdxFromFiltered(FGuideRowIdx)
  else
    Result := FCurrentChanIdx;
end;

procedure TIptvSession.OpenContextMenu;
begin
  FContextMenuOpen := True;
  FContextMenuIdx := 0;
  PlaySfx(uskSelect);
  FDirtyCtx := True;
end;

procedure TIptvSession.CloseContextMenu;
begin
  if not FContextMenuOpen then Exit;
  FContextMenuOpen := False;
  ClearAssOverlay(OVL_ID_CTX);
  PlaySfx(uskBack);
end;

procedure TIptvSession.ExecuteContextMenuAction(ADelta: Integer);
begin
  if ADelta = 0 then ADelta := 1;
  case FContextMenuIdx of
    0:
      begin
        ToggleSelectedFavorite;
        CloseContextMenu;
      end;
    1:
      begin
        CyclePlatformFilter(ADelta, False);
        FDirtyCtx := True;
      end;
    2:
      begin
        SwitchProvider(ADelta);
        FDirtyCtx := True;
      end;
    3:
      begin
        SwitchCountry(ADelta);
        FDirtyCtx := True;
      end;
    4:
      begin
        CloseContextMenu;
        ForceRefreshListAndEpg;
      end;
    5:
      begin
        CloseContextMenu;
        OpenLiveTvQuickPanel;
      end;
  end;
end;

procedure TIptvSession.ParkLauncherBehindMpv;
begin
  if FLauncherParked or (not Assigned(FOwner)) then Exit;
  FLauncherParked := True;
  {$IFDEF WINDOWS}
  if FOwner.HandleAllocated then
    MinimizeLauncherWindowNoActivate(PtrUInt(FOwner.Handle));
  FOwner.Hide;
  {$ELSE}
  // On native Wayland, avoid FOwner.Hide so Qt6 does not destroy MainForm's wl_surface
  // (which triggers GNOME "TeleBento is ready" notifications and loses monitor placement/focus
  // on return). On X11/XWayland, Hide keeps panels and MainForm cleanly behind mpv.
  if IsLauncherQtWayland then
    FOwner.SendToBack
  else
    FOwner.Hide;
  {$ENDIF}
end;

procedure TIptvSession.EnforceMpvAboveTaskbar(AForceForeground: Boolean);
{$IFDEF WINDOWS}
var
  Hw: Windows.HWND;
begin
  if (FMpvProc = nil) or (not FMpvProc.Running) then Exit;
  if (FMpvHwnd = 0) or (not IsWindow(Windows.HWND(FMpvHwnd))) then
    FMpvHwnd := FindProcessWindowHandle(FMpvProc.ProcessID);
  if FMpvHwnd = 0 then Exit;
  Hw := Windows.HWND(FMpvHwnd);
  MarkWindowFullscreenAboveTaskbar(FMpvHwnd, True);
  if AForceForeground then
  begin
    SetWindowPos(Hw, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_SHOWWINDOW);
    BringExternalWindowToForeground(FMpvHwnd);
    MarkWindowFullscreenAboveTaskbar(FMpvHwnd, True);
  end;
end;
{$ELSE}
begin
  if (not IsWaylandSession) and AForceForeground and Assigned(FMpvProc) and
     FMpvProc.Running and (FMpvProc.ProcessID > 0) then
    FocusLaunchedProcessWindow(FMpvProc.ProcessID, 400);
end;
{$ENDIF}

procedure TIptvSession.OpenLiveTvQuickPanel;
begin
  if not Assigned(FConfig) then Exit;
  if FOverlayMode = iomQuickPanel then
  begin
    CloseOverlays;
    Exit;
  end;
  if FContextMenuOpen then
  begin
    FContextMenuOpen := False;
    ClearAssOverlay(OVL_ID_CTX);
  end;
  FInfoBannerVisible := False;
  ClearAssOverlay(OVL_ID_INFO);
  ClearAssOverlay(OVL_ID_LIST);
  ClearAssOverlay(OVL_ID_GUIDE);

  QpRefreshState(True);
  QpRebuildRows;
  FOverlayMode := iomQuickPanel;
  PlaySfx(uskSelect);
  FDirtyQuick := True;
  if FStatusPillText <> '' then FDirtyPill := True;
end;

procedure TIptvSession.OpenChannelList;
begin
  FlushPendingPictureSave;
  RebuildFilteredChannels;
  FOverlayMode := iomChannelList;
  FInfoBannerVisible := False;
  ClearAssOverlay(OVL_ID_INFO);
  ClearAssOverlay(OVL_ID_GUIDE);
  ClearAssOverlay(OVL_ID_QUICK);
  FListCursorIdx := FindFilteredPos(FCurrentChanIdx);
  if FListCursorIdx < FListScrollTop then FListScrollTop := FListCursorIdx
  else if FListCursorIdx >= FListScrollTop + LIST_VIS_ROWS then
    FListScrollTop := FListCursorIdx - LIST_VIS_ROWS + 1;
  if FListScrollTop < 0 then FListScrollTop := 0;
  PlaySfx(uskSelect);
  FDirtyList := True;
  if FStatusPillText <> '' then FDirtyPill := True;
end;

procedure TIptvSession.OpenFullGuide;
var
  NowUtc: Int64;
begin
  FlushPendingPictureSave;
  RebuildFilteredChannels;
  FOverlayMode := iomFullGuide;
  FInfoBannerVisible := False;
  ClearAssOverlay(OVL_ID_INFO);
  ClearAssOverlay(OVL_ID_LIST);
  ClearAssOverlay(OVL_ID_QUICK);
  FGuideRowIdx := FindFilteredPos(FCurrentChanIdx);
  if FGuideRowIdx < FGuideScrollTop then FGuideScrollTop := FGuideRowIdx
  else if FGuideRowIdx >= FGuideScrollTop + GUIDE_VIS_ROWS then
    FGuideScrollTop := FGuideRowIdx - GUIDE_VIS_ROWS + 1;
  if FGuideScrollTop < 0 then FGuideScrollTop := 0;

  // Floor timeline window to the current half-hour boundary
  NowUtc := UtcNowUnix;
  FGuideWinStartUtc := (NowUtc div 1800) * 1800;
  AlignGuideSelection;
  PlaySfx(uskSelect);
  FDirtyGuide := True;
  if FStatusPillText <> '' then FDirtyPill := True;
end;

procedure TIptvSession.CloseOverlays;
begin
  if FContextMenuOpen then
  begin
    FContextMenuOpen := False;
    ClearAssOverlay(OVL_ID_CTX);
  end;
  if FOverlayMode = iomQuickPanel then
  begin
    FlushPendingPictureSave;
    ClearAssOverlay(OVL_ID_QUICK);
  end
  else if FOverlayMode = iomChannelList then ClearAssOverlay(OVL_ID_LIST)
  else if FOverlayMode = iomFullGuide then ClearAssOverlay(OVL_ID_GUIDE);
  FOverlayMode := iomNone;
  PlaySfx(uskBack);
  if FStatusPillText <> '' then FDirtyPill := True;
end;

procedure TIptvSession.ToggleInfoBanner;
begin
  if FOverlayMode <> iomNone then
  begin
    CloseOverlays;
    ShowInfoBannerTimed(7000);
    Exit;
  end;
  if FInfoBannerVisible then
  begin
    FInfoBannerVisible := False;
    ClearAssOverlay(OVL_ID_INFO);
    PlaySfx(uskBack);
  end
  else
  begin
    PlaySfx(uskSelect);
    ShowInfoBannerTimed(8500);
  end;
end;

procedure TIptvSession.ShowInfoBannerTimed(ADurationMs: QWord);
begin
  if FOverlayMode <> iomNone then Exit;
  FInfoBannerVisible := True;
  FInfoBannerUntilTick := GetTickCount64 + ADurationMs;
  FDirtyInfo := True;
end;

procedure TIptvSession.ShowStatusPill(const AText: string; ADurationMs: QWord = 2400);
begin
  FStatusPillText := AText;
  FStatusPillExpireTick := GetTickCount64 + ADurationMs;
  FDirtyPill := True;
end;

procedure TIptvSession.PushDigit(const ADigit: Char);
begin
  if Length(FDigitBuf) >= 3 then FDigitBuf := '';
  FDigitBuf := FDigitBuf + ADigit;
  FDigitExpireTick := GetTickCount64 + 1300;
  ShowStatusPill('CH  ' + FDigitBuf + '_', 1500);
end;

procedure TIptvSession.CommitNumericZap;
var
  Num, Idx: Integer;
begin
  if FDigitBuf = '' then Exit;
  Num := StrToIntDef(FDigitBuf, -1);
  FDigitBuf := '';
  FDigitExpireTick := 0;
  Idx := FManager.FindChannelIndexByNumber(Num);
  if Idx >= 0 then
    TuneChannel(Idx, True)
  else
    ShowStatusPill(I18n.Fmt('iptv.channelNotFound', ['num', IntToStr(Num)]), 2000);
end;

procedure TIptvSession.AdjustMpvVolume(ADelta: Integer);
begin
  FVolumePct := FVolumePct + ADelta;
  if FVolumePct < 0 then FVolumePct := 0;
  if FVolumePct > 100 then FVolumePct := 100;
  FMuted := False;
  SendMpvCommand('"set_property","mute",false');
  SendMpvCommand('"set_property","volume",' + IntToStr(FVolumePct));
  ShowStatusPill(I18n.T('iptv.volumeLabel') + ' ' + IntToStr(FVolumePct) + '%', 1800);
end;

procedure TIptvSession.ToggleMpvMute;
begin
  FMuted := not FMuted;
  if FMuted then
  begin
    SendMpvCommand('"set_property","mute",true');
    ShowStatusPill(I18n.T('quickPanel.mutedBadge'), 2200);
  end
  else
  begin
    SendMpvCommand('"set_property","mute",false');
    ShowStatusPill(I18n.T('iptv.volumeLabel') + ' ' + IntToStr(FVolumePct) + '%', 1800);
  end;
end;

procedure TIptvSession.CheckLiveEventTransition;
var
  NowUtc: Int64;
  NowProg, NextProg: TIptvProgramme;
  HasNow, HasNext: Boolean;
begin
  if (FCurrentChanIdx < 0) or (FCurrentChanIdx >= FManager.ChannelCount) then Exit;
  NowUtc := UtcNowUnix;
  if NowUtc = FLastEventCheckSec then Exit;
  FLastEventCheckSec := NowUtc;

  FManager.GetNowAndNext(FCurrentChanIdx, NowUtc, NowProg, HasNow, NextProg, HasNext);
  if HasNow and (FLastAnnouncedChanIdx = FCurrentChanIdx) and
     (FLastAnnouncedProgStart > 0) and (NowProg.StartUtc <> FLastAnnouncedProgStart) then
  begin
    // Live channel transitioned to the next scheduled programme -> auto-show translucent info banner!
    FLastAnnouncedProgStart := NowProg.StartUtc;
    if FOverlayMode = iomNone then
      ShowInfoBannerTimed(7500);
    FDirtyInfo := True;
    if FOverlayMode = iomChannelList then FDirtyList := True;
    if FContextMenuOpen then FDirtyCtx := True;
    if FOverlayMode = iomFullGuide then FDirtyGuide := True;
  end
  else if HasNow and (FLastAnnouncedProgStart = 0) then
  begin
    FLastAnnouncedChanIdx := FCurrentChanIdx;
    FLastAnnouncedProgStart := NowProg.StartUtc;
    if FInfoBannerVisible then FDirtyInfo := True;
  end;
end;

procedure TIptvSession.AlignGuideSelection;
var
  Progs: TIptvProgrammeArray;
  NowUtc: Int64;
  I, RealIdx: Integer;
begin
  FGuideSelProgIdx := 0;
  RealIdx := RealIdxFromFiltered(FGuideRowIdx);
  if RealIdx < 0 then Exit;
  Progs := FManager.GetProgrammesInWindow(RealIdx, FGuideWinStartUtc, FGuideWinStartUtc + GUIDE_WINDOW_SEC);
  if Length(Progs) = 0 then Exit;
  NowUtc := UtcNowUnix;
  for I := 0 to High(Progs) do
    if (Progs[I].StartUtc <= NowUtc) and (Progs[I].StopUtc > NowUtc) then
    begin
      FGuideSelProgIdx := I;
      Exit;
    end;
end;

procedure TIptvSession.HandleNavAction(Sender: TObject; aAction: TNavAction);
var
  Cnt, RealIdx: Integer;
  Progs: TIptvProgrammeArray;
begin
  if FQuitRequested or FQuickPanelActive then Exit;
  Cnt := Length(FFilteredIndices);

  if FContextMenuOpen then
  begin
    case aAction of
      naUp:
        begin
          FContextMenuIdx := (FContextMenuIdx - 1 + CTX_ITEM_COUNT) mod CTX_ITEM_COUNT;
          PlaySfx(uskNav);
          FDirtyCtx := True;
        end;
      naDown:
        begin
          FContextMenuIdx := (FContextMenuIdx + 1) mod CTX_ITEM_COUNT;
          PlaySfx(uskNav);
          FDirtyCtx := True;
        end;
      naLeft:
        if FContextMenuIdx in [1, 2, 3] then
          ExecuteContextMenuAction(-1);
      naRight:
        if FContextMenuIdx in [1, 2, 3] then
          ExecuteContextMenuAction(1);
      naConfirm:
        ExecuteContextMenuAction(1);
      naBack, naContextMenu:
        CloseContextMenu;
      naQuickPanel, naResizeTile:
        begin
          CloseContextMenu;
          OpenLiveTvQuickPanel;
        end;
      naKillExternalApp, naReturnToLauncher, naPowerMenu, naCecTvStandby:
        begin
          CloseContextMenu;
          FQuitRequested := True;
        end;
    end;
    Exit;
  end;

  if FOverlayMode = iomQuickPanel then
  begin
    Cnt := Length(FQpRows);
    case aAction of
      naUp:
        if Cnt > 0 then
        begin
          FQpFocusIdx := (FQpFocusIdx - 1 + Cnt) mod Cnt;
          if FQpFocusIdx < FQpScrollTop then FQpScrollTop := FQpFocusIdx
          else if FQpFocusIdx >= FQpScrollTop + QP_VIS_ROWS then
            FQpScrollTop := FQpFocusIdx - QP_VIS_ROWS + 1;
          if FQpScrollTop < 0 then FQpScrollTop := 0;
          PlaySfx(uskNav);
          FDirtyQuick := True;
        end;
      naDown:
        if Cnt > 0 then
        begin
          FQpFocusIdx := (FQpFocusIdx + 1) mod Cnt;
          if FQpFocusIdx < FQpScrollTop then FQpScrollTop := FQpFocusIdx
          else if FQpFocusIdx >= FQpScrollTop + QP_VIS_ROWS then
            FQpScrollTop := FQpFocusIdx - QP_VIS_ROWS + 1;
          if FQpScrollTop < 0 then FQpScrollTop := 0;
          PlaySfx(uskNav);
          FDirtyQuick := True;
        end;
      naLeft:
        if (FQpFocusIdx >= 0) and (FQpFocusIdx < Cnt) and Assigned(FConfig) then
        begin
          case FQpRows[FQpFocusIdx].Kind of
            lqkVolume:        QpAdjustVolume(-5);
            lqkPicBrightness: QpSetBrightness(FConfig.Settings.IptvBrightness - 5);
            lqkPicContrast:   QpSetContrast(FConfig.Settings.IptvContrast - 5);
            lqkPicColorTemp:  QpSetColorTemp(FConfig.Settings.IptvColorTemp - 250);
          end;
        end;
      naRight:
        if (FQpFocusIdx >= 0) and (FQpFocusIdx < Cnt) and Assigned(FConfig) then
        begin
          case FQpRows[FQpFocusIdx].Kind of
            lqkVolume:        QpAdjustVolume(5);
            lqkPicBrightness: QpSetBrightness(FConfig.Settings.IptvBrightness + 5);
            lqkPicContrast:   QpSetContrast(FConfig.Settings.IptvContrast + 5);
            lqkPicColorTemp:  QpSetColorTemp(FConfig.Settings.IptvColorTemp + 250);
          end;
        end;
      naPrevTab:
        QpAdjustVolume(-5);
      naNextTab:
        QpAdjustVolume(5);
      naConfirm:
        QpActivateFocused;
      naOptions:
        begin
          QpRefreshState(True);
          QpRebuildRows;
          PlaySfx(uskSelect);
          ShowStatusPill(I18n.T('quickPanel.audioRefreshed'), 2200);
          FDirtyQuick := True;
        end;
      naBack, naQuickPanel, naResizeTile, naContextMenu:
        CloseOverlays;
      naKillExternalApp, naReturnToLauncher, naPowerMenu, naCecTvStandby:
        begin
          FlushPendingPictureSave;
          FQuitRequested := True;
        end;
    end;
    Exit;
  end;

  // Global shortcuts regardless of active overlay
  case aAction of
    naKillExternalApp, naReturnToLauncher, naPowerMenu, naCecTvStandby:
      begin
        FQuitRequested := True;
        Exit;
      end;
    naIptvFilter:
      begin
        CyclePlatformFilter(1, FOverlayMode = iomNone);
        Exit;
      end;
    naIptvFav:
      begin
        ToggleSelectedFavorite;
        Exit;
      end;
    naPrevTab:
      begin
        if FOverlayMode <> iomNone then
          PageMoveOverlay(-1)
        else
          ZapChannel(-1);
        Exit;
      end;
    naNextTab:
      begin
        if FOverlayMode <> iomNone then
          PageMoveOverlay(1)
        else
          ZapChannel(1);
        Exit;
      end;
    naOptions:
      begin
        // Y / CEC Red: inside Channel List or Guide cycles platform filter; in fullscreen toggles Info banner
        if FOverlayMode <> iomNone then
          CyclePlatformFilter(1, False)
        else
          ToggleInfoBanner;
        Exit;
      end;
    naContextMenu:
      begin
        // Hold X (Gamepad) / Info: open Live TV Context Menu (Favorite, Filter, Provider, Country, Quick Menu)
        OpenContextMenu;
        Exit;
      end;
    naLiveTv:
      begin
        if FOverlayMode = iomChannelList then CloseOverlays else OpenChannelList;
        Exit;
      end;
    naNewCategory:
      begin
        // Short tap X no longer switches provider accidentally; guide user to Hold X
        ShowStatusPill(I18n.T('iptv.holdXHint'), 2400);
        Exit;
      end;
    naReorder:
      begin
        SwitchProvider(1);
        Exit;
      end;
    naSettings:
      begin
        if FOverlayMode = iomFullGuide then CloseOverlays else OpenFullGuide;
        Exit;
      end;
    naQuickPanel, naResizeTile:
      begin
        OpenLiveTvQuickPanel;
        Exit;
      end;
  end;

  if FOverlayMode = iomChannelList then
  begin
    case aAction of
      naUp:
        if Cnt > 0 then
        begin
          FListCursorIdx := (FListCursorIdx - 1 + Cnt) mod Cnt;
          if FListCursorIdx < FListScrollTop then FListScrollTop := FListCursorIdx
          else if FListCursorIdx >= FListScrollTop + LIST_VIS_ROWS then
            FListScrollTop := FListCursorIdx - LIST_VIS_ROWS + 1;
          if FListScrollTop < 0 then FListScrollTop := 0;
          PlaySfx(uskNav);
          FDirtyList := True;
        end;
      naDown:
        if Cnt > 0 then
        begin
          FListCursorIdx := (FListCursorIdx + 1) mod Cnt;
          if FListCursorIdx < FListScrollTop then FListScrollTop := FListCursorIdx
          else if FListCursorIdx >= FListScrollTop + LIST_VIS_ROWS then
            FListScrollTop := FListCursorIdx - LIST_VIS_ROWS + 1;
          if FListScrollTop < 0 then FListScrollTop := 0;
          PlaySfx(uskNav);
          FDirtyList := True;
        end;
      naLeft, naRight:
        ; // Intentionally ignored inside Channel List to prevent accidental country/channel switches while scrolling
      naConfirm:
        begin
          RealIdx := RealIdxFromFiltered(FListCursorIdx);
          if RealIdx >= 0 then
          begin
            PlaySfx(uskSelect);
            TuneChannel(RealIdx, True);
            CloseOverlays;
          end;
        end;
      naBack:
        CloseOverlays;
    end;
    Exit;
  end;

  if FOverlayMode = iomFullGuide then
  begin
    case aAction of
      naUp:
        if Cnt > 0 then
        begin
          FGuideRowIdx := (FGuideRowIdx - 1 + Cnt) mod Cnt;
          if FGuideRowIdx < FGuideScrollTop then FGuideScrollTop := FGuideRowIdx
          else if FGuideRowIdx >= FGuideScrollTop + GUIDE_VIS_ROWS then
            FGuideScrollTop := FGuideRowIdx - GUIDE_VIS_ROWS + 1;
          if FGuideScrollTop < 0 then FGuideScrollTop := 0;
          AlignGuideSelection;
          PlaySfx(uskNav);
          FDirtyGuide := True;
        end;
      naDown:
        if Cnt > 0 then
        begin
          FGuideRowIdx := (FGuideRowIdx + 1) mod Cnt;
          if FGuideRowIdx < FGuideScrollTop then FGuideScrollTop := FGuideRowIdx
          else if FGuideRowIdx >= FGuideScrollTop + GUIDE_VIS_ROWS then
            FGuideScrollTop := FGuideRowIdx - GUIDE_VIS_ROWS + 1;
          if FGuideScrollTop < 0 then FGuideScrollTop := 0;
          AlignGuideSelection;
          PlaySfx(uskNav);
          FDirtyGuide := True;
        end;
      naLeft:
        begin
          RealIdx := RealIdxFromFiltered(FGuideRowIdx);
          if RealIdx >= 0 then
            Progs := FManager.GetProgrammesInWindow(RealIdx, FGuideWinStartUtc, FGuideWinStartUtc + GUIDE_WINDOW_SEC)
          else
            SetLength(Progs, 0);
          if FGuideSelProgIdx > 0 then
            Dec(FGuideSelProgIdx)
          else
          begin
            FGuideWinStartUtc := FGuideWinStartUtc - 1800;
            FGuideSelProgIdx := 0;
          end;
          PlaySfx(uskNav);
          FDirtyGuide := True;
        end;
      naRight:
        begin
          RealIdx := RealIdxFromFiltered(FGuideRowIdx);
          if RealIdx >= 0 then
            Progs := FManager.GetProgrammesInWindow(RealIdx, FGuideWinStartUtc, FGuideWinStartUtc + GUIDE_WINDOW_SEC)
          else
            SetLength(Progs, 0);
          if FGuideSelProgIdx < High(Progs) then
            Inc(FGuideSelProgIdx)
          else
          begin
            FGuideWinStartUtc := FGuideWinStartUtc + 1800;
            if RealIdx >= 0 then
              Progs := FManager.GetProgrammesInWindow(RealIdx, FGuideWinStartUtc, FGuideWinStartUtc + GUIDE_WINDOW_SEC)
            else
              SetLength(Progs, 0);
            if Length(Progs) > 0 then FGuideSelProgIdx := High(Progs) else FGuideSelProgIdx := 0;
          end;
          PlaySfx(uskNav);
          FDirtyGuide := True;
        end;
      naConfirm:
        begin
          RealIdx := RealIdxFromFiltered(FGuideRowIdx);
          if RealIdx >= 0 then
          begin
            PlaySfx(uskSelect);
            TuneChannel(RealIdx, True);
            CloseOverlays;
          end;
        end;
      naBack:
        CloseOverlays;
    end;
    Exit;
  end;

  // No panel open (fullscreen video mode)
  case aAction of
    naUp:    ZapChannel(-1);
    naDown:  ZapChannel(1);
    naRight: OpenChannelList;
    naConfirm:
      if (FStreamStatus = 'error') and FInfoBannerVisible and (FCurrentChanIdx >= 0) then
      begin
        PlaySfx(uskSelect);
        TuneChannel(FCurrentChanIdx, True, False);
      end
      else
        OpenChannelList;
    naLeft:  ToggleInfoBanner;
    naBack:
      if FInfoBannerVisible then
      begin
        FInfoBannerVisible := False;
        ClearAssOverlay(OVL_ID_INFO);
        PlaySfx(uskBack);
      end
      else
        FQuitRequested := True;
  end;
end;

{ --- ASS Vector Rendering Primitives (1920x1080) --- }

function TIptvSession.AccentAssBGR: string;
begin
  if Assigned(FConfig) then
    Result := HexColorToAssBGR(FConfig.Settings.AccentColorHex, 'F8BD38')
  else
    Result := 'F8BD38';
end;

function TIptvSession.TileRadius(ABase: Integer): Integer;
begin
  if Assigned(FConfig) and (not FConfig.Settings.TileRoundedCorners) then
    Exit(0);
  Result := ABase;
end;

function TIptvSession.AssEsc(const S: string): string;
begin
  Result := S;
  // Replace geometric/symbol glyphs missing in many system fonts (prevents missing-glyph boxes in libass)
  Result := StringReplace(Result, '◀', '<', [rfReplaceAll]);
  Result := StringReplace(Result, '▶', '>', [rfReplaceAll]);
  Result := StringReplace(Result, '◄', '<', [rfReplaceAll]);
  Result := StringReplace(Result, '►', '>', [rfReplaceAll]);
  Result := StringReplace(Result, '★', '*', [rfReplaceAll]);
  Result := StringReplace(Result, '☆', '', [rfReplaceAll]);
  Result := StringReplace(Result, '●', '*', [rfReplaceAll]);
  Result := StringReplace(Result, '–', '-', [rfReplaceAll]);
  Result := StringReplace(Result, '—', '-', [rfReplaceAll]);
  Result := StringReplace(Result, '…', '...', [rfReplaceAll]);
  Result := StringReplace(Result, '\', '\\', [rfReplaceAll]);
  Result := StringReplace(Result, '{', '\{', [rfReplaceAll]);
  Result := StringReplace(Result, '}', '\}', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
end;

function TIptvSession.TruncStr(const S: string; AMaxChars: Integer): string;
var
  Clean: string;
begin
  Clean := Trim(S);
  if (AMaxChars < 4) or (Length(Clean) <= AMaxChars) then Exit(Clean);
  // UTF-8 safe truncation: avoid cutting inside a multi-byte continuation byte ($80..$BF)
  Result := Copy(Clean, 1, AMaxChars - 1);
  while (Length(Result) > 1) and ((Ord(Result[Length(Result)]) and $C0) = $80) do
    Delete(Result, Length(Result), 1);
  if (Length(Result) > 1) and (Ord(Result[Length(Result)]) >= $C0) then
    Delete(Result, Length(Result), 1);
  Result := TrimRight(Result) + '…';
end;

function TIptvSession.AssBox(X0, Y0, X1, Y1, Rad: Integer; const FillBGR, AlphaHex: string;
  const BorderBGR: string = ''; BorderW: Integer = 0; const BorderAlphaHex: string = '20'): string;
var
  R: Integer;
  Path: string;
begin
  if (X1 <= X0) or (Y1 <= Y0) then Exit('');
  R := Rad;
  if R > (X1 - X0) div 2 then R := (X1 - X0) div 2;
  if R > (Y1 - Y0) div 2 then R := (Y1 - Y0) div 2;
  if R <= 0 then
    Path := Format('m %d %d l %d %d %d %d %d %d', [X0, Y0, X1, Y0, X1, Y1, X0, Y1])
  else
    Path := Format(
      'm %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d',
      [X0 + R, Y0,
       X1 - R, Y0,
       X1, Y0, X1, Y0, X1, Y0 + R,
       X1, Y1 - R,
       X1, Y1, X1, Y1, X1 - R, Y1,
       X0 + R, Y1,
       X0, Y1, X0, Y1, X0, Y1 - R,
       X0, Y0 + R,
       X0, Y0, X0, Y0, X0 + R, Y0]
    );

  Result := '{\an7\pos(0,0)\bord0\shad0\1c&H' + FillBGR + '&\1a&H' + AlphaHex + '&\p1}' + Path;
  if (BorderBGR <> '') and (BorderW > 0) then
    Result := Result + #10 +
      '{\an7\pos(0,0)\bord' + IntToStr(BorderW) + '\shad0\1a&HFF&\3c&H' + BorderBGR + '&\3a&H' + BorderAlphaHex + '&\p1}' + Path;
end;

function TIptvSession.AssTri(CX, CY, HalfW, HalfH: Integer; PointRight: Boolean; const FillBGR: string;
  const AlphaHex: string = '00'): string;
var
  Path: string;
begin
  if PointRight then
    Path := Format('m %d %d l %d %d %d %d', [CX - HalfW, CY - HalfH, CX + HalfW, CY, CX - HalfW, CY + HalfH])
  else
    Path := Format('m %d %d l %d %d %d %d', [CX + HalfW, CY - HalfH, CX - HalfW, CY, CX + HalfW, CY + HalfH]);
  Result := '{\an7\pos(0,0)\bord0\shad0\1c&H' + FillBGR + '&\1a&H' + AlphaHex + '&\p1}' + Path;
end;

function TIptvSession.AssStar(CX, CY, OuterR: Integer; Filled: Boolean; const ColorBGR: string;
  const AlphaHex: string = '00'): string;
var
  I: Integer;
  Ang, R, InnerR: Double;
  PX, PY: Integer;
  Path: string;
begin
  InnerR := OuterR * 0.42;
  Path := '';
  for I := 0 to 9 do
  begin
    Ang := (-90.0 + I * 36.0) * Pi / 180.0;
    if (I mod 2) = 0 then R := OuterR else R := InnerR;
    PX := CX + Round(Cos(Ang) * R);
    PY := CY + Round(Sin(Ang) * R);
    if I = 0 then
      Path := Format('m %d %d l', [PX, PY])
    else
      Path := Path + Format(' %d %d', [PX, PY]);
  end;
  if Filled then
    Result := '{\an7\pos(0,0)\bord0\shad0\1c&H' + ColorBGR + '&\1a&H' + AlphaHex + '&\p1}' + Path
  else
    Result := '{\an7\pos(0,0)\bord1\shad0\1a&HFF&\3c&H' + ColorBGR + '&\3a&H' + AlphaHex + '&\p1}' + Path;
end;

function TIptvSession.AssDot(CX, CY, Rad: Integer; const FillBGR: string; const AlphaHex: string = '00'): string;
begin
  Result := AssBox(CX - Rad, CY - Rad, CX + Rad, CY + Rad, Rad, FillBGR, AlphaHex);
end;

{$IFNDEF WINDOWS}
var
  GResolvedLinuxAssFont: string = '';

function ResolveLinuxAssFontName: string;
const
  PREFERRED_FONTS: array[0..4] of string = (
    'Noto Sans', 'Liberation Sans', 'DejaVu Sans', 'Ubuntu', 'Cantarell'
  );
var
  FcExe, Matched, FirstLine: string;
  I, NL: Integer;

  function QueryFcMatch(const Pattern: string): string;
  var
    Proc: TProcess;
    Buf: array[0..511] of Byte;
    N: LongInt;
    OutS: RawByteString;
  begin
    Result := '';
    if FcExe = '' then Exit;
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := FcExe;
        Proc.Parameters.Add('-f');
        Proc.Parameters.Add('%{family}\n');
        Proc.Parameters.Add(Pattern);
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poUsePipes, poNoConsole, poWaitOnExit];
        Proc.Execute;
        OutS := '';
        while (Proc.Output <> nil) do
        begin
          N := Proc.Output.Read(Buf[0], SizeOf(Buf));
          if N <= 0 then Break;
          OutS := OutS + Copy(PAnsiChar(@Buf[0]), 1, N);
          if Length(OutS) >= 256 then Break;
        end;
        Result := Trim(string(OutS));
      except
        Result := '';
      end;
    finally
      Proc.Free;
    end;
  end;
begin
  if GResolvedLinuxAssFont <> '' then
    Exit(GResolvedLinuxAssFont);
  GResolvedLinuxAssFont := 'Sans';
  FcExe := FindDefaultExecutablePath('fc-match');
  if FcExe = '' then
    Exit(GResolvedLinuxAssFont);

  for I := Low(PREFERRED_FONTS) to High(PREFERRED_FONTS) do
  begin
    Matched := QueryFcMatch(PREFERRED_FONTS[I]);
    NL := Pos(#10, Matched);
    if NL > 0 then FirstLine := Trim(Copy(Matched, 1, NL - 1)) else FirstLine := Trim(Matched);
    if SameText(FirstLine, PREFERRED_FONTS[I]) then
    begin
      GResolvedLinuxAssFont := PREFERRED_FONTS[I];
      Exit(GResolvedLinuxAssFont);
    end;
  end;

  Matched := QueryFcMatch('sans-serif');
  NL := Pos(#10, Matched);
  if NL > 0 then FirstLine := Trim(Copy(Matched, 1, NL - 1)) else FirstLine := Trim(Matched);
  if (FirstLine <> '') and (Pos('{', FirstLine) = 0) and (Pos('}', FirstLine) = 0) and (Pos('\', FirstLine) = 0) then
    GResolvedLinuxAssFont := FirstLine;
  Result := GResolvedLinuxAssFont;
end;
{$ENDIF}

function TIptvSession.AssText(X, Y, Align, FontSz: Integer; Bold: Boolean; const ColorBGR, TextStr: string;
  const AlphaHex: string = '00'): string;
var
  FontName, BTag: string;
begin
  {$IFDEF WINDOWS}
  FontName := 'Segoe UI';
  {$ELSE}
  FontName := ResolveLinuxAssFontName;
  {$ENDIF}
  if Bold then BTag := '\b1' else BTag := '\b0';
  Result := Format('{\fn%s\an%d\pos(%d,%d)\fs%d%s\bord1\shad1\1c&H%s&\1a&H%s&\3c&H000000&\4c&H000000&\3a&H60&\4a&H80&}%s',
    [FontName, Align, X, Y, FontSz, BTag, ColorBGR, AlphaHex, AssEsc(TextStr)]);
end;

procedure TIptvSession.RenderInfoBannerOverlay;
var
  SL: TStringList;
  Ch: TIptvChannel;
  NowProg, NextProg: TIptvProgramme;
  HasNow, HasNext: Boolean;
  NowUtc, Elapsed, TotalDur: Int64;
  Pct: Double;
  Acc, StatusTxt, StatusCol, TimeRange, ClockStr, CountryLbl, NextLine, HintLine: string;
  Rad, BarX0, BarX1, BarFillX: Integer;
begin
  if (not FInfoBannerVisible) or (FOverlayMode <> iomNone) then
  begin
    ClearAssOverlay(OVL_ID_INFO);
    Exit;
  end;

  Acc := AccentAssBGR;
  Rad := TileRadius(18);
  NowUtc := UtcNowUnix;
  ClockStr := FormatDateTime('hh:nn', Now);
  if FManager.ProviderCode = 'custom' then
    CountryLbl := GetIptvProviderLabel('custom', True)
  else
    CountryLbl := GetIptvProviderLabel(FManager.ProviderCode, True) + ' · ' + UpperCase(GetIptvCountryLabel(FManager.CountryCode));

  SL := TStringList.Create;
  try
    // Translucent dark obsidian card at bottom (82% opaque -> live video visible underneath)
    SL.Add(AssBox(56, 826, 1864, 1048, Rad, '180E0A', '2C', Acc, 2, '45'));
    // Subtle top accent bar
    SL.Add(AssBox(56 + Rad, 826, 1864 - Rad, 830, 0, Acc, '20'));

    if (FCurrentChanIdx >= 0) and (FCurrentChanIdx < FManager.ChannelCount) then
    begin
      Ch := FManager.GetChannel(FCurrentChanIdx);
      FManager.GetNowAndNext(FCurrentChanIdx, NowUtc, NowProg, HasNow, NextProg, HasNext);

      // Channel number pill
      SL.Add(AssBox(84, 848, 166, 900, TileRadius(10), Acc, '10'));
      SL.Add(AssText(125, 874, 5, 32, True, '080A10', Format('%.2d', [Ch.Number])));

      // Async channel logo (mpv overlay-add) + Channel name
      if SetLogoOverlay(LOGO_SLOT_INFO, 180, 848, 76, 48, Ch.LogoUrl) then
        SL.Add(AssText(270, 850, 7, 40, True, 'FFFFFF', TruncStr(Ch.Name, 29)))
      else
        SL.Add(AssText(186, 850, 7, 40, True, 'FFFFFF', TruncStr(Ch.Name, 32)));

      // Provider + Country pill
      SL.Add(AssBox(1330, 852, 1656, 894, TileRadius(8), '2A2018', '20', '7A7171', 1, '40'));
      SL.Add(AssText(1493, 873, 5, 19, True, 'E2E8F0', TruncStr(CountryLbl, 26)));

      // Live / Loading / Error status pill
      if FStreamStatus = 'live' then
      begin
        StatusTxt := 'LIVE';
        StatusCol := '80DE4A'; // green BGR
      end
      else if FStreamStatus = 'error' then
      begin
        StatusTxt := I18n.T('iptv.streamError');
        StatusCol := '8571FB'; // rose BGR
      end
      else
      begin
        StatusTxt := I18n.T('iptv.loading');
        StatusCol := '24BFFA'; // amber BGR
      end;
      SL.Add(AssDot(1682, 873, 6, StatusCol));
      SL.Add(AssText(1696, 873, 4, 22, True, StatusCol, StatusTxt));

      // Clock top-right
      SL.Add(AssText(1838, 873, 6, 32, True, 'FFFFFF', ClockStr));

      // Current programme row (NOW + progress bar)
      if HasNow then
      begin
        SL.Add(AssBox(84, 916, 152, 948, TileRadius(6), Acc, '25'));
        SL.Add(AssText(118, 932, 5, 19, True, '080A10', I18n.T('iptv.nowBadge')));

        TimeRange := FormatLocalTimeHHMM(NowProg.StartUtc) + ' – ' + FormatLocalTimeHHMM(NowProg.StopUtc);
        SL.Add(AssText(166, 915, 7, 25, True, Acc, TimeRange));
        SL.Add(AssText(330, 912, 7, 30, True, 'FFFFFF', TruncStr(NowProg.Title, 52)));

        // Live progress bar on the right
        BarX0 := 1420;
        BarX1 := 1838;
        TotalDur := NowProg.StopUtc - NowProg.StartUtc;
        Elapsed := NowUtc - NowProg.StartUtc;
        if TotalDur > 0 then Pct := EnsureRange(Elapsed / TotalDur, 0.0, 1.0) else Pct := 0.0;
        BarFillX := BarX0 + Round((BarX1 - BarX0) * Pct);
        SL.Add(AssBox(BarX0, 926, BarX1, 938, TileRadius(5), '382C22', '25'));
        if BarFillX > BarX0 + 4 then
          SL.Add(AssBox(BarX0, 926, BarFillX, 938, TileRadius(5), Acc, '08'));

        // Description line
        if NowProg.Desc <> '' then
          SL.Add(AssText(84, 956, 7, 22, False, 'E0D6CB', TruncStr(NowProg.Desc, 118)));
      end
      else
      begin
        if FStreamStatus = 'error' then
          SL.Add(AssText(84, 918, 7, 26, True, '8571FB', I18n.T('iptv.streamErrorHint')))
        else
          SL.Add(AssText(84, 918, 7, 26, False, 'B8B0A4', I18n.T('iptv.noEpgAvailable')));
      end;

      // Divider line
      SL.Add(AssBox(84, 992, 1838, 994, 0, '52473E', '40'));

      // Next programme (left) + shortcut hints (right)
      if HasNext then
        NextLine := I18n.T('iptv.nextBadge') + '  ' + FormatLocalTimeHHMM(NextProg.StartUtc) + ' · ' + TruncStr(NextProg.Title, 44)
      else
        NextLine := Ch.GroupTitle;
      SL.Add(AssText(84, 1004, 7, 22, True, 'B8D4E8', NextLine));

      HintLine := I18n.T('iptv.infoHints');
      SL.Add(AssText(1838, 1004, 9, 20, False, 'A8A29E', HintLine));
    end
    else
    begin
      RemoveLogoSlot(LOGO_SLOT_INFO);
      if FManager.LoadingM3u then
        SL.Add(AssText(960, 935, 5, 34, True, 'FFFFFF', I18n.Fmt('iptv.loadingCountry', ['country', GetIptvCountryLabel(FManager.CountryCode)])))
      else if FManager.LastError <> '' then
        SL.Add(AssText(960, 935, 5, 30, True, '8571FB', FManager.LastError))
      else
        SL.Add(AssText(960, 935, 5, 32, True, 'FFFFFF', I18n.T('iptv.noChannels')));
    end;

    PushAssOverlay(OVL_ID_INFO, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.RenderChannelListOverlay;
var
  SL: TStringList;
  I, Slot, Cnt, RealIdx, RowY, BarX0, BarX1, BarFillX, SbH, SbY: Integer;
  FCnt, ChipIdx, ChipW, CX0, CX1: Integer;
  Ch: TIptvChannel;
  NowProg, NextProg: TIptvProgramme;
  HasNow, HasNext: Boolean;
  NowUtc, TotalDur, Elapsed: Int64;
  Pct: Double;
  Acc, CountryLbl, Prefix, SubLine, DescLine, ChipLbl: string;
  Rad, RowRad: Integer;
begin
  if FOverlayMode <> iomChannelList then
  begin
    ClearAssOverlay(OVL_ID_LIST);
    Exit;
  end;

  Acc := AccentAssBGR;
  Rad := TileRadius(18);
  RowRad := TileRadius(10);
  NowUtc := UtcNowUnix;
  Cnt := Length(FFilteredIndices);
  if FManager.ProviderCode = 'custom' then
  begin
    if FActiveCustomPlaylist <> '' then
      CountryLbl := ExtractFileName(FActiveCustomPlaylist)
    else
      CountryLbl := GetIptvProviderLabel('custom');
    if CountryLbl = '' then CountryLbl := GetIptvProviderLabel('custom');
  end
  else
    CountryLbl := GetIptvCountryLabel(FManager.CountryCode);

  SL := TStringList.Create;
  try
    // Right-side translucent drawer panel (X=1236..1900, Y=20..1060, ~83% opaque)
    SL.Add(AssBox(1236, 20, 1900, 1060, Rad, '160D09', '2B', Acc, 2, '45'));

    // Header: Live TV title + clickable provider badge [P] + channel counter + clock
    SL.Add(AssText(1264, 34, 7, 32, True, 'FFFFFF', I18n.T('iptv.title')));
    SL.Add(AssBox(1394, 36, 1630, 70, TileRadius(8), '261C15', '18', Acc, 1, '45'));
    SL.Add(AssText(1512, 53, 5, 17, True, Acc, TruncStr(GetIptvProviderLabel(FManager.ProviderCode, True) + ' [P]', 20)));
    if Cnt > 0 then
      SL.Add(AssText(1874, 42, 9, 21, True, Acc, IntToStr(FListCursorIdx + 1) + ' / ' + IntToStr(Cnt) + '   ' + FormatDateTime('hh:nn', Now)))
    else
      SL.Add(AssText(1874, 42, 9, 21, True, Acc, FormatDateTime('hh:nn', Now)));

    // Country / Source switcher pill inside channel list (Click or Context Menu)
    SL.Add(AssBox(1262, 80, 1874, 122, TileRadius(10), '261C15', '18', Acc, 1, '45'));
    SL.Add(AssTri(1290, 101, 7, 8, False, Acc));
    SL.Add(AssText(1568, 101, 5, 22, True, 'FFFFFF', TruncStr(CountryLbl, 28) + '  (' + IntToStr(FManager.ChannelCount) + ')'));
    SL.Add(AssTri(1846, 101, 7, 8, True, Acc));

    // Platform filter chips bar (Y = 130..166): All | TV | Pluto | Samsung | Rakuten
    FCnt := Length(FAvailFilters);
    if FCnt > 1 then
    begin
      ChipW := (1874 - 1262 - (FCnt - 1) * 6) div FCnt;
      for ChipIdx := 0 to FCnt - 1 do
      begin
        CX0 := 1262 + ChipIdx * (ChipW + 6);
        if ChipIdx = FCnt - 1 then CX1 := 1874 else CX1 := CX0 + ChipW;
        ChipLbl := GetIptvPlatformLabel(FAvailFilters[ChipIdx], True) + ' (' + IntToStr(FAvailFilterCounts[ChipIdx]) + ')';
        if FAvailFilters[ChipIdx] = FFilterPlatform then
        begin
          SL.Add(AssBox(CX0, 130, CX1, 166, TileRadius(8), '36271C', '0E', Acc, 2, '05'));
          SL.Add(AssText((CX0 + CX1) div 2, 148, 5, 17, True, 'FFFFFF', TruncStr(ChipLbl, 14)));
        end
        else
        begin
          SL.Add(AssBox(CX0, 130, CX1, 166, TileRadius(8), '211812', '24', '4E443C', 1, '45'));
          SL.Add(AssText((CX0 + CX1) div 2, 148, 5, 16, False, 'D4C8BC', TruncStr(ChipLbl, 14)));
        end;
      end;
    end
    else
    begin
      SL.Add(AssBox(1262, 130, 1874, 166, TileRadius(8), '211812', '28', '423A32', 1, '50'));
      SL.Add(AssText(1568, 148, 5, 17, True, 'B8B0A4',
        GetIptvPlatformLabel('', False) + ' (' + IntToStr(Cnt) + ')'));
    end;

    if Cnt = 0 then
    begin
      ClearLogoSlots(LOGO_SLOT_DETAIL, LOGO_SLOT_ROW_BASE + LIST_VIS_ROWS - 1);
      if FManager.LoadingM3u then
        SL.Add(AssText(1568, 460, 5, 28, True, 'FFFFFF', I18n.T('iptv.loading')))
      else if FManager.LastError <> '' then
        SL.Add(AssText(1568, 460, 5, 24, True, '8571FB', TruncStr(FManager.LastError, 44)))
      else
        SL.Add(AssText(1568, 460, 5, 26, False, 'B8B0A4', I18n.T('iptv.noChannels')));
    end
    else
    begin
      if FListCursorIdx < 0 then FListCursorIdx := 0;
      if FListCursorIdx >= Cnt then FListCursorIdx := Cnt - 1;
      if FListCursorIdx < FListScrollTop then FListScrollTop := FListCursorIdx
      else if FListCursorIdx >= FListScrollTop + LIST_VIS_ROWS then
        FListScrollTop := FListCursorIdx - LIST_VIS_ROWS + 1;
      if FListScrollTop < 0 then FListScrollTop := 0;

      for Slot := 0 to LIST_VIS_ROWS - 1 do
      begin
        I := FListScrollTop + Slot;
        if I >= Cnt then
        begin
          RemoveLogoSlot(LOGO_SLOT_ROW_BASE + Slot);
          Continue;
        end;
        RealIdx := RealIdxFromFiltered(I);
        if RealIdx < 0 then
        begin
          RemoveLogoSlot(LOGO_SLOT_ROW_BASE + Slot);
          Continue;
        end;
        Ch := FManager.GetChannel(RealIdx);
        FManager.GetNowAndNext(RealIdx, NowUtc, NowProg, HasNow, NextProg, HasNext);
        RowY := 176 + Slot * 68;

        if I = FListCursorIdx then
          SL.Add(AssBox(1260, RowY, 1866, RowY + 62, RowRad, '36271C', '16', Acc, 2, '10'))
        else if RealIdx = FCurrentChanIdx then
          SL.Add(AssBox(1260, RowY, 1866, RowY + 62, RowRad, '221B14', '2E', '524A42', 1, '40'))
        else
          SL.Add(AssBox(1260, RowY, 1866, RowY + 62, RowRad, '1B1410', '44'));

        // Channel number
        if RealIdx = FCurrentChanIdx then
          SL.Add(AssTri(1286, RowY + 21, 7, 8, True, '80DE4A'))
        else
          SL.Add(AssText(1274, RowY + 10, 7, 20, True, '989088', Format('%.2d', [Ch.Number])));

        // Async channel logo + Channel name (+ golden vector Favorite star indicator on right edge of row)
        if SetLogoOverlay(LOGO_SLOT_ROW_BASE + Slot, 1312, RowY + 13, 44, 34, Ch.LogoUrl) then
          CX0 := 1366
        else
          CX0 := 1316;
        SL.Add(AssText(CX0, RowY + 6, 7, 24, True, 'FFFFFF', TruncStr(Ch.Name, 25)));
        if Assigned(FConfig) and FConfig.IsIptvFavorite(Ch.Id) then
          SL.Add(AssStar(1846, RowY + 20, 11, True, '24BFFA'))
        else if I = FListCursorIdx then
          SL.Add(AssStar(1846, RowY + 20, 10, False, '908880'));

        // Current EPG programme line + mini progress bar
        if HasNow then
        begin
          SubLine := FormatLocalTimeHHMM(NowProg.StartUtc) + '  ' + TruncStr(NowProg.Title, 31);
          SL.Add(AssText(CX0, RowY + 35, 7, 18, False, 'D4C8BC', SubLine));

          BarX0 := 1770;
          BarX1 := 1852;
          TotalDur := NowProg.StopUtc - NowProg.StartUtc;
          Elapsed := NowUtc - NowProg.StartUtc;
          if TotalDur > 0 then Pct := EnsureRange(Elapsed / TotalDur, 0.0, 1.0) else Pct := 0.0;
          BarFillX := BarX0 + Round((BarX1 - BarX0) * Pct);
          SL.Add(AssBox(BarX0, RowY + 42, BarX1, RowY + 49, 2, '382C22', '25'));
          if BarFillX > BarX0 + 2 then
            SL.Add(AssBox(BarX0, RowY + 42, BarFillX, RowY + 49, 2, Acc, '10'));
        end
        else
        begin
          if Ch.GroupTitle <> '' then SubLine := Ch.GroupTitle else SubLine := I18n.T('iptv.liveBroadcast');
          SL.Add(AssText(CX0, RowY + 35, 7, 17, False, '8E867E', TruncStr(SubLine, 33)));
        end;
      end;

      // Vertical scrollbar indicator when > LIST_VIS_ROWS channels
      if Cnt > LIST_VIS_ROWS then
      begin
        SL.Add(AssBox(1876, 178, 1882, 786, 3, '2E2620', '40'));
        SbH := Max(36, Round((LIST_VIS_ROWS / Cnt) * 608));
        SbY := 178 + Round((FListScrollTop / Max(1, Cnt - LIST_VIS_ROWS)) * (608 - SbH));
        SL.Add(AssBox(1876, SbY, 1882, SbY + SbH, 3, Acc, '20'));
      end;

      // Focused channel EPG detail card at bottom of right drawer (Y=798..1014)
      RealIdx := RealIdxFromFiltered(FListCursorIdx);
      Ch := FManager.GetChannel(RealIdx);
      FManager.GetNowAndNext(RealIdx, NowUtc, NowProg, HasNow, NextProg, HasNext);
      SL.Add(AssBox(1260, 798, 1876, 1014, TileRadius(12), '201610', '18', '5A4E44', 1, '35'));
      SetLogoOverlay(LOGO_SLOT_DETAIL, 1786, 808, 76, 46, Ch.LogoUrl);

      if HasNow then
      begin
        Prefix := FormatLocalTimeHHMM(NowProg.StartUtc) + ' – ' + FormatLocalTimeHHMM(NowProg.StopUtc);
        SL.Add(AssText(1278, 814, 7, 20, True, Acc, Prefix));
        SL.Add(AssText(1278, 842, 7, 24, True, 'FFFFFF', TruncStr(NowProg.Title, 38)));
        DescLine := Trim(NowProg.Desc);
        if DescLine <> '' then
        begin
          if Length(DescLine) <= 58 then
            SL.Add(AssText(1278, 876, 7, 18, False, 'D4C8BC', DescLine))
          else
          begin
            SbH := 58;
            while (SbH > 20) and (DescLine[SbH] <> ' ') do Dec(SbH);
            if DescLine[SbH] <> ' ' then SbH := 58;
            SL.Add(AssText(1278, 876, 7, 18, False, 'D4C8BC', TrimRight(Copy(DescLine, 1, SbH))));
            SL.Add(AssText(1278, 902, 7, 18, False, 'D4C8BC', TruncStr(TrimLeft(Copy(DescLine, SbH + 1, 80)), 58)));
          end;
        end;
        if HasNext then
          SL.Add(AssText(1278, 974, 7, 19, True, 'B8D4E8',
            I18n.T('iptv.nextBadge') + ' ' + FormatLocalTimeHHMM(NextProg.StartUtc) + ' · ' + TruncStr(NextProg.Title, 34)));
      end
      else
      begin
        SL.Add(AssText(1278, 822, 7, 24, True, 'FFFFFF', TruncStr(Ch.Name, 36)));
        if Ch.GroupTitle <> '' then
          SL.Add(AssText(1278, 856, 7, 19, True, Acc, TruncStr(Ch.GroupTitle, 44)));
        if FManager.LoadingEpg then
          SL.Add(AssText(1278, 894, 7, 20, False, Acc, I18n.T('iptv.loadingEpg')))
        else
          SL.Add(AssText(1278, 894, 7, 20, False, '9E968E', I18n.T('iptv.noEpgAvailable')));
      end;
    end;

    // Footer shortcut hints
    SL.Add(AssText(1568, 1036, 5, 17, False, 'B0A8A0', I18n.T('iptv.listHints')));

    PushAssOverlay(OVL_ID_LIST, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.RenderFullGuideOverlay;
const
  GRID_LEFT_COL_X0 = 44;
  GRID_LEFT_COL_X1 = 362;
  GRID_TIME_X0 = 374;
  GRID_TIME_X1 = 1874;
  GRID_TIME_W = GRID_TIME_X1 - GRID_TIME_X0; // 1500 px = 3 hours (500 px/hour, 250 px/30min)
var
  SL: TStringList;
  I, J, Slot, Cnt, RealIdx, RowY, BX0, BX1, NowLineX, MaxCh: Integer;
  Ch: TIptvChannel;
  Progs: TIptvProgrammeArray;
  SelProg: TIptvProgramme;
  HasSelProg: Boolean;
  NowUtc, WinEndUtc, ClampedStart, ClampedStop: Int64;
  Acc, CountryLbl, FilterLbl, WinRangeStr, SlotTime, DescStr: string;
  Rad, CellRad: Integer;
begin
  if FOverlayMode <> iomFullGuide then
  begin
    ClearAssOverlay(OVL_ID_GUIDE);
    Exit;
  end;

  Acc := AccentAssBGR;
  Rad := TileRadius(18);
  CellRad := TileRadius(8);
  NowUtc := UtcNowUnix;
  WinEndUtc := FGuideWinStartUtc + GUIDE_WINDOW_SEC;
  Cnt := Length(FFilteredIndices);
  if FManager.ProviderCode = 'custom' then
    CountryLbl := GetIptvProviderLabel('custom', True)
  else
    CountryLbl := GetIptvCountryLabel(FManager.CountryCode) + ' · ' + GetIptvProviderLabel(FManager.ProviderCode, True);
  FilterLbl := GetIptvPlatformLabel(FFilterPlatform, False) + ' (' + IntToStr(Cnt) + ')';
  WinRangeStr := FormatLocalTimeHHMM(FGuideWinStartUtc) + '  –  ' + FormatLocalTimeHHMM(WinEndUtc);

  SL := TStringList.Create;
  try
    // Fullscreen translucent backdrop (~91% opaque -> live TV still audible & subtly visible behind)
    SL.Add(AssBox(24, 20, 1896, 1060, Rad, '140B08', '17', Acc, 2, '45'));

    // Top Header: Title · Country · Provider | Platform Filter Pill [F] | Time Window | Clock
    SL.Add(AssText(48, 36, 7, 32, True, 'FFFFFF', TruncStr(I18n.T('iptv.guideTitle') + '  ·  ' + CountryLbl, 36)));

    SL.Add(AssBox(760, 36, 1180, 82, TileRadius(10), '241A14', '20', Acc, 1, '45'));
    SL.Add(AssTri(786, 59, 6, 7, False, Acc));
    SL.Add(AssText(970, 59, 5, 22, True, 'FFFFFF', TruncStr(FilterLbl + ' [F]', 24)));
    SL.Add(AssTri(1154, 59, 6, 7, True, Acc));

    SL.Add(AssBox(1220, 36, 1620, 82, TileRadius(10), '241A14', '20', Acc, 1, '45'));
    SL.Add(AssTri(1246, 59, 7, 8, False, Acc));
    SL.Add(AssText(1420, 59, 5, 24, True, 'FFFFFF', WinRangeStr));
    SL.Add(AssTri(1594, 59, 7, 8, True, Acc));
    SL.Add(AssText(1870, 59, 6, 32, True, 'FFFFFF', FormatDateTime('hh:nn', Now)));

    // Timeline header row (6 half-hour slots = 3 hours)
    SL.Add(AssBox(GRID_LEFT_COL_X0, 96, GRID_LEFT_COL_X1, 134, CellRad, '201812', '20'));
    SL.Add(AssText(62, 115, 4, 20, True, 'B8B0A4', UpperCase(I18n.T('iptv.channelsHeader')) + ' (' + IntToStr(Cnt) + ')'));

    for J := 0 to 5 do
    begin
      BX0 := GRID_TIME_X0 + J * 250;
      BX1 := BX0 + 246;
      SlotTime := FormatLocalTimeHHMM(FGuideWinStartUtc + Int64(J) * 1800);
      SL.Add(AssBox(BX0, 96, BX1, 134, CellRad, '201812', '20'));
      SL.Add(AssText(BX0 + 12, 115, 4, 21, True, Acc, SlotTime));
    end;

    HasSelProg := False;
    FillChar(SelProg, SizeOf(SelProg), 0);

    if Cnt = 0 then
    begin
      SL.Add(AssText(960, 480, 5, 32, True, 'B8B0A4', I18n.T('iptv.noChannels')));
    end
    else
    begin
      if FGuideRowIdx < 0 then FGuideRowIdx := 0;
      if FGuideRowIdx >= Cnt then FGuideRowIdx := Cnt - 1;
      if FGuideRowIdx < FGuideScrollTop then FGuideScrollTop := FGuideRowIdx
      else if FGuideRowIdx >= FGuideScrollTop + GUIDE_VIS_ROWS then
        FGuideScrollTop := FGuideRowIdx - GUIDE_VIS_ROWS + 1;
      if FGuideScrollTop < 0 then FGuideScrollTop := 0;

      for Slot := 0 to GUIDE_VIS_ROWS - 1 do
      begin
        I := FGuideScrollTop + Slot;
        if I >= Cnt then Break;
        RealIdx := RealIdxFromFiltered(I);
        if RealIdx < 0 then Continue;
        Ch := FManager.GetChannel(RealIdx);
        RowY := 144 + Slot * 88;

        // Channel column cell
        if I = FGuideRowIdx then
          SL.Add(AssBox(GRID_LEFT_COL_X0, RowY, GRID_LEFT_COL_X1, RowY + 80, CellRad, '34261B', '14', Acc, 2, '10'))
        else
          SL.Add(AssBox(GRID_LEFT_COL_X0, RowY, GRID_LEFT_COL_X1, RowY + 80, CellRad, '1D1610', '28', '3E3630', 1, '50'));

        if RealIdx = FCurrentChanIdx then
          SL.Add(AssTri(GRID_LEFT_COL_X0 + 24, RowY + 40, 7, 8, True, '80DE4A'))
        else
          SL.Add(AssText(GRID_LEFT_COL_X0 + 14, RowY + 40, 4, 20, True, '989088', Format('%.2d', [Ch.Number])));

        SL.Add(AssText(GRID_LEFT_COL_X0 + 54, RowY + 26, 4, 24, True, 'FFFFFF', TruncStr(Ch.Name, 19)));
        if Ch.GroupTitle <> '' then
          SL.Add(AssText(GRID_LEFT_COL_X0 + 54, RowY + 56, 4, 16, False, '9E968E', TruncStr(Ch.GroupTitle, 22)));

        // Programme timeline cells
        Progs := FManager.GetProgrammesInWindow(RealIdx, FGuideWinStartUtc, WinEndUtc);
        if Length(Progs) = 0 then
        begin
          if I = FGuideRowIdx then
            SL.Add(AssBox(GRID_TIME_X0, RowY, GRID_TIME_X1, RowY + 80, CellRad, '2A2018', '18', Acc, 2, '20'))
          else
            SL.Add(AssBox(GRID_TIME_X0, RowY, GRID_TIME_X1, RowY + 80, CellRad, '1A130E', '38', '38302A', 1, '55'));
          SL.Add(AssText(GRID_TIME_X0 + 18, RowY + 40, 4, 21, False, '8E867E', I18n.T('iptv.noEpgAvailable')));
        end
        else
        begin
          if (I = FGuideRowIdx) and (FGuideSelProgIdx > High(Progs)) then
            FGuideSelProgIdx := High(Progs);

          for J := 0 to High(Progs) do
          begin
            ClampedStart := Max(Progs[J].StartUtc, FGuideWinStartUtc);
            ClampedStop := Min(Progs[J].StopUtc, WinEndUtc);
            BX0 := GRID_TIME_X0 + Round(((ClampedStart - FGuideWinStartUtc) / GUIDE_WINDOW_SEC) * GRID_TIME_W);
            BX1 := GRID_TIME_X0 + Round(((ClampedStop - FGuideWinStartUtc) / GUIDE_WINDOW_SEC) * GRID_TIME_W) - 4;
            if BX1 <= BX0 + 8 then Continue;

            if (I = FGuideRowIdx) and (J = FGuideSelProgIdx) then
            begin
              HasSelProg := True;
              SelProg := Progs[J];
              SL.Add(AssBox(BX0, RowY, BX1, RowY + 80, CellRad, '402E20', '10', Acc, 2, '05'));
            end
            else if (Progs[J].StartUtc <= NowUtc) and (Progs[J].StopUtc > NowUtc) then
              SL.Add(AssBox(BX0, RowY, BX1, RowY + 80, CellRad, '241C16', '22', '5E5248', 1, '35'))
            else
              SL.Add(AssBox(BX0, RowY, BX1, RowY + 80, CellRad, '1B1510', '34', '3A322C', 1, '50'));

            MaxCh := (BX1 - BX0 - 20) div 12;
            if MaxCh >= 4 then
            begin
              SL.Add(AssText(BX0 + 12, RowY + 14, 7, 22, True, 'FFFFFF', TruncStr(Progs[J].Title, MaxCh)));
              if (BX1 - BX0) >= 120 then
                SL.Add(AssText(BX0 + 12, RowY + 46, 7, 17, False, 'C8BEB4',
                  FormatLocalTimeHHMM(Progs[J].StartUtc) + ' – ' + FormatLocalTimeHHMM(Progs[J].StopUtc)));
            end;
          end;
        end;
      end;

      // Live vertical NOW indicator line across the EPG grid
      if (NowUtc >= FGuideWinStartUtc) and (NowUtc <= WinEndUtc) then
      begin
        NowLineX := GRID_TIME_X0 + Round(((NowUtc - FGuideWinStartUtc) / GUIDE_WINDOW_SEC) * GRID_TIME_W);
        SL.Add(AssBox(NowLineX - 1, 96, NowLineX + 2, 846, 0, '5E3FF4', '10')); // crisp rose/red live marker
      end;

      // Bottom Selected Programme Detail Box (Y=860..1016)
      RealIdx := RealIdxFromFiltered(FGuideRowIdx);
      Ch := FManager.GetChannel(RealIdx);
      SL.Add(AssBox(44, 860, 1874, 1016, TileRadius(12), '201610', '18', '5A4E44', 1, '35'));
      if HasSelProg then
      begin
        SL.Add(AssText(68, 874, 7, 22, True, Acc,
          Format('%.2d', [Ch.Number]) + '  ' + Ch.Name + '   ·   ' +
          FormatLocalTimeHHMM(SelProg.StartUtc) + ' – ' + FormatLocalTimeHHMM(SelProg.StopUtc)));
        SL.Add(AssText(68, 904, 7, 30, True, 'FFFFFF', TruncStr(SelProg.Title, 90)));
        DescStr := Trim(SelProg.Desc);
        if DescStr <> '' then
        begin
          if Length(DescStr) <= 132 then
            SL.Add(AssText(68, 944, 7, 21, False, 'D8CEC4', DescStr))
          else
          begin
            MaxCh := 132;
            while (MaxCh > 40) and (DescStr[MaxCh] <> ' ') do Dec(MaxCh);
            if DescStr[MaxCh] <> ' ' then MaxCh := 132;
            SL.Add(AssText(68, 944, 7, 21, False, 'D8CEC4', TrimRight(Copy(DescStr, 1, MaxCh))));
            SL.Add(AssText(68, 972, 7, 21, False, 'D8CEC4', TruncStr(TrimLeft(Copy(DescStr, MaxCh + 1, 150)), 132)));
          end;
        end;
      end
      else
      begin
        SL.Add(AssText(68, 886, 7, 28, True, 'FFFFFF', Format('%.2d', [Ch.Number]) + '  ' + Ch.Name));
        SL.Add(AssText(68, 932, 7, 22, False, 'A8A098', I18n.T('iptv.guideNoEpgSelectHint')));
      end;
    end;

    // Footer hints
    SL.Add(AssText(960, 1038, 5, 20, False, 'B4ACA4', I18n.T('iptv.guideHints')));

    PushAssOverlay(OVL_ID_GUIDE, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.RenderContextMenuOverlay;
var
  SL: TStringList;
  Acc, TitleTxt, RowLbl, RowVal, FilterDisp, CountryDisp: string;
  X0, X1, Y0, Y1, RowY, I, TargetReal: Integer;
  Ch: TIptvChannel;
  IsFav, IsSel: Boolean;
begin
  if not FContextMenuOpen then
  begin
    ClearAssOverlay(OVL_ID_CTX);
    Exit;
  end;

  Acc := AccentAssBGR;
  // Position left of Channel List when Channel List is open so changes remain visible live
  if FOverlayMode = iomChannelList then X0 := 540 else X0 := 640;
  X1 := X0 + 640;
  Y0 := 246;
  Y1 := Y0 + 574;

  TargetReal := GetContextTargetRealIdx;
  IsFav := False;
  TitleTxt := I18n.T('iptv.ctxTitle');
  if (TargetReal >= 0) and (TargetReal < FManager.ChannelCount) then
  begin
    Ch := FManager.GetChannel(TargetReal);
    if Ch.Name <> '' then
      TitleTxt := TruncStr(Ch.Name, 30);
    if Assigned(FConfig) then
      IsFav := FConfig.IsIptvFavorite(Ch.Id);
  end;

  if FFilterPlatform = '' then
    FilterDisp := GetIptvPlatformLabel('', False)
  else
    FilterDisp := GetIptvPlatformLabel(FFilterPlatform, False);

  if FManager.ProviderCode = 'custom' then
    CountryDisp := GetIptvProviderLabel('custom', True)
  else
    CountryDisp := GetIptvCountryLabel(FManager.CountryCode);

  SL := TStringList.Create;
  try
    // Glass modal card
    SL.Add(AssBox(X0, Y0, X1, Y1, TileRadius(20), '16100C', '14', Acc, 2, '20'));
    // Header bar
    SL.Add(AssBox(X0 + 18, Y0 + 16, X1 - 18, Y0 + 98, TileRadius(12), '241A14', '26', '50443C', 1, '55'));
    SL.Add(AssText(X0 + 36, Y0 + 28, 7, 26, True, 'FFFFFF', TitleTxt));
    SL.Add(AssText(X0 + 36, Y0 + 62, 7, 19, False, Acc, I18n.T('iptv.ctxSubtitle')));

    for I := 0 to CTX_ITEM_COUNT - 1 do
    begin
      RowY := Y0 + 114 + I * 68;
      IsSel := (I = FContextMenuIdx);
      if IsSel then
        SL.Add(AssBox(X0 + 22, RowY, X1 - 22, RowY + 58, TileRadius(12), '34261C', '1A', Acc, 2, '10'))
      else
        SL.Add(AssBox(X0 + 22, RowY, X1 - 22, RowY + 58, TileRadius(12), '201812', '34', '463C34', 1, '70'));

      RowLbl := '';
      RowVal := '';
      case I of
        0:
          begin
            if IsFav then
              RowLbl := I18n.T('iptv.ctxFavRemove')
            else
              RowLbl := I18n.T('iptv.ctxFavAdd');
          end;
        1:
          begin
            RowLbl := I18n.T('iptv.ctxFilter');
            RowVal := '<  ' + TruncStr(FilterDisp, 16) + '  >';
          end;
        2:
          begin
            RowLbl := I18n.T('iptv.ctxProvider');
            RowVal := '<  ' + TruncStr(GetIptvProviderLabel(FManager.ProviderCode, True), 16) + '  >';
          end;
        3:
          begin
            RowLbl := I18n.T('iptv.ctxCountry');
            RowVal := '<  ' + TruncStr(CountryDisp, 16) + '  >';
          end;
        4:
          RowLbl := I18n.T('iptv.ctxRefresh');
        5:
          RowLbl := I18n.T('iptv.ctxQuickPanel');
      end;

      if I = 0 then
      begin
        if IsFav then
        begin
          SL.Add(AssStar(X0 + 50, RowY + 29, 11, True, '24C4FA'));
          SL.Add(AssText(X0 + 74, RowY + 29, 4, 23, True, '24C4FA', RowLbl));
        end
        else
        begin
          SL.Add(AssStar(X0 + 50, RowY + 29, 10, False, 'C8C2BA'));
          if IsSel then
            SL.Add(AssText(X0 + 74, RowY + 29, 4, 23, True, 'FFFFFF', RowLbl))
          else
            SL.Add(AssText(X0 + 74, RowY + 29, 4, 23, False, 'E0DDD8', RowLbl));
        end;
      end
      else
      begin
        if IsSel then
          SL.Add(AssText(X0 + 42, RowY + 29, 4, 22, True, 'FFFFFF', RowLbl))
        else
          SL.Add(AssText(X0 + 42, RowY + 29, 4, 22, False, 'D8D4CE', RowLbl));
        if RowVal <> '' then
        begin
          if IsSel then
            SL.Add(AssText(X1 - 40, RowY + 29, 6, 22, True, Acc, RowVal))
          else
            SL.Add(AssText(X1 - 40, RowY + 29, 6, 21, False, 'B4ACA4', RowVal));
        end;
      end;
    end;

    // Footer hint
    SL.Add(AssText((X0 + X1) div 2, Y1 - 24, 5, 18, False, 'A8A098', I18n.T('iptv.ctxHints')));
    PushAssOverlay(OVL_ID_CTX, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.RenderQuickPanelOverlay;
var
  SL: TStringList;
  Acc, SubTxt, Lbl, ValTxt, ValCol, TagTxt, TagCol, NetTxt, PadTxt, CpuTxt, RamTxt, GpuTxt: string;
  Rad, RowRad, Slot, I, RowY, Cnt, TrackX0, TrackX1, TrackY0, TrackY1, MidX, FillW, KnobX, SbH, SbY: Integer;
  IsFoc, IsDef: Boolean;
  Row: TLiveQpRow;
  ValInt, Kelvin: Integer;
begin
  if FOverlayMode <> iomQuickPanel then
  begin
    ClearAssOverlay(OVL_ID_QUICK);
    Exit;
  end;

  Acc := AccentAssBGR;
  Rad := TileRadius(18);
  RowRad := TileRadius(10);
  Cnt := Length(FQpRows);

  SL := TStringList.Create;
  try
    // Right-side translucent glass drawer (X=1260..1900, Y=20..1060)
    SL.Add(AssBox(1260, 20, 1900, 1060, Rad, '160D09', '26', Acc, 2, '40'));

    // Header
    SL.Add(AssText(1288, 34, 7, 30, True, 'FFFFFF', I18n.T('quickPanel.title')));
    SL.Add(AssText(1826, 40, 9, 24, True, 'FFFFFF', FQpSysInfo.ClockText));
    // Close [X] button
    SL.Add(AssBox(1840, 36, 1880, 74, TileRadius(8), '261C15', '20', '5E544C', 1, '45'));
    SL.Add(AssText(1860, 55, 5, 20, True, 'E0DCD8', 'X'));

    if WebCompanion.IsRunning and (WebCompanion.LanIP <> '') then
      SubTxt := 'Web: http://' + WebCompanion.LanIP + ':' + IntToStr(WebCompanion.Port) + '  ·  ' + WebCompanion.Password
    else
      SubTxt := FQpSysInfo.ActiveAppTitle;
    SL.Add(AssText(1288, 76, 7, 17, False, Acc, TruncStr(SubTxt, 48)));
    SL.Add(AssBox(1284, 110, 1880, 112, 0, '4A3E36', '30'));

    // Scrollable control rows (Y=128..812, 9 rows * 76px)
    if FQpFocusIdx < FQpScrollTop then FQpScrollTop := FQpFocusIdx
    else if FQpFocusIdx >= FQpScrollTop + QP_VIS_ROWS then
      FQpScrollTop := FQpFocusIdx - QP_VIS_ROWS + 1;
    if FQpScrollTop < 0 then FQpScrollTop := 0;

    TrackX0 := 1364;
    TrackX1 := 1800;

    for Slot := 0 to QP_VIS_ROWS - 1 do
    begin
      I := FQpScrollTop + Slot;
      if I >= Cnt then Break;
      Row := FQpRows[I];
      RowY := 128 + Slot * 76;
      IsFoc := (I = FQpFocusIdx);

      case Row.Kind of
        lqkCloseTv:
          begin
            if IsFoc then
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '1C1CB9', '14', 'CACAFE', 2, '10'))
            else
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '1C1848', '24', '1B1B99', 1, '35'));
            SL.Add(AssText(1306, RowY + 33, 4, 22, True, 'FFFFFF',
              TruncStr(I18n.Fmt('quickPanel.closeAppBtn', ['title', FQpSysInfo.ActiveAppTitle]), 40)));
          end;

        lqkVolume, lqkPicBrightness, lqkPicContrast, lqkPicColorTemp:
          begin
            if IsFoc then
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '36271C', '16', Acc, 2, '10'))
            else
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '201812', '30', '463C34', 1, '55'));

            if Row.Kind = lqkVolume then
            begin
              Lbl := I18n.T('quickPanel.volumeLabel');
              if FQpAudioStatus.Muted then
              begin
                ValTxt := I18n.T('quickPanel.mutedBadge');
                ValCol := '7171F8';
              end
              else
              begin
                ValTxt := IntToStr(FQpAudioStatus.VolumePercent) + '%';
                ValCol := Acc;
              end;
            end
            else if Row.Kind = lqkPicBrightness then
            begin
              Lbl := I18n.T('quickPanel.brightnessLabel');
              ValInt := 0;
              if Assigned(FConfig) then ValInt := FConfig.Settings.IptvBrightness;
              if ValInt > 0 then ValTxt := '+' + IntToStr(ValInt) else ValTxt := IntToStr(ValInt);
              if ValInt = 0 then ValCol := 'B8B0A4' else ValCol := Acc;
            end
            else if Row.Kind = lqkPicContrast then
            begin
              Lbl := I18n.T('quickPanel.contrastLabel');
              ValInt := 0;
              if Assigned(FConfig) then ValInt := FConfig.Settings.IptvContrast;
              if ValInt > 0 then ValTxt := '+' + IntToStr(ValInt) else ValTxt := IntToStr(ValInt);
              if ValInt = 0 then ValCol := 'B8B0A4' else ValCol := Acc;
            end
            else
            begin
              Lbl := I18n.T('quickPanel.colorTempLabel');
              Kelvin := 6500;
              if Assigned(FConfig) then Kelvin := FConfig.Settings.IptvColorTemp;
              if Kelvin <= 5750 then
              begin
                ValTxt := I18n.T('quickPanel.tempWarm') + ' · ' + IntToStr(Kelvin) + 'K';
                ValCol := '24BFFA';
              end
              else if Kelvin >= 7250 then
              begin
                ValTxt := I18n.T('quickPanel.tempCool') + ' · ' + IntToStr(Kelvin) + 'K';
                ValCol := 'FAA560';
              end
              else
              begin
                ValTxt := I18n.T('quickPanel.tempNeutral') + ' · ' + IntToStr(Kelvin) + 'K';
                ValCol := Acc;
              end;
            end;

            SL.Add(AssText(1306, RowY + 8, 7, 19, True, 'FFFFFF', Lbl));
            SL.Add(AssText(1852, RowY + 8, 9, 19, True, ValCol, ValTxt));

            // [-] and [+] buttons
            SL.Add(AssBox(1306, RowY + 34, 1348, RowY + 58, 6, '362E28', '18', '645A52', 1, '40'));
            SL.Add(AssText(1327, RowY + 46, 5, 20, True, 'FFFFFF', '-'));
            SL.Add(AssBox(1814, RowY + 34, 1856, RowY + 58, 6, '362E28', '18', '645A52', 1, '40'));
            SL.Add(AssText(1835, RowY + 46, 5, 20, True, 'FFFFFF', '+'));

            TrackY0 := RowY + 42;
            TrackY1 := RowY + 51;
            if Row.Kind = lqkVolume then
            begin
              SL.Add(AssBox(TrackX0, TrackY0, TrackX1, TrackY1, 4, '3E342C', '20'));
              FillW := Round((TrackX1 - TrackX0) * (FQpAudioStatus.VolumePercent / 100.0));
              if FillW > 4 then
              begin
                if FQpAudioStatus.Muted then
                  SL.Add(AssBox(TrackX0, TrackY0, TrackX0 + FillW, TrackY1, 4, 'B8A394', '15'))
                else
                  SL.Add(AssBox(TrackX0, TrackY0, TrackX0 + FillW, TrackY1, 4, Acc, '08'));
              end;
            end
            else if Row.Kind = lqkPicColorTemp then
            begin
              // Warm -> Neutral -> Cool 3-band bar
              FillW := (TrackX1 - TrackX0) div 3;
              SL.Add(AssBox(TrackX0, TrackY0, TrackX0 + FillW + 4, TrackY1, 4, '2276B4', '10'));
              SL.Add(AssBox(TrackX0 + FillW, TrackY0, TrackX1 - FillW, TrackY1, 0, 'A08E82', '10'));
              SL.Add(AssBox(TrackX1 - FillW - 4, TrackY0, TrackX1, TrackY1, 4, 'D28030', '10'));
              MidX := (TrackX0 + TrackX1) div 2;
              SL.Add(AssBox(MidX - 1, TrackY0 - 3, MidX + 1, TrackY1 + 3, 0, 'F0E8E2', '10'));
              KnobX := TrackX0 + Round((TrackX1 - TrackX0) * ((Kelvin - 3500) / 6000.0));
              SL.Add(AssDot(KnobX, (TrackY0 + TrackY1) div 2, 8, 'FFFFFF'));
            end
            else
            begin
              // Centered zero slider (-50 .. +50)
              SL.Add(AssBox(TrackX0, TrackY0, TrackX1, TrackY1, 4, '3E342C', '20'));
              MidX := (TrackX0 + TrackX1) div 2;
              FillW := Round(((TrackX1 - TrackX0) / 2.0) * (ValInt / 50.0));
              if FillW > 0 then
                SL.Add(AssBox(MidX, TrackY0, Math.Min(TrackX1, MidX + FillW), TrackY1, 4, Acc, '08'))
              else if FillW < 0 then
                SL.Add(AssBox(Math.Max(TrackX0, MidX + FillW), TrackY0, MidX, TrackY1, 4, Acc, '08'));
              SL.Add(AssBox(MidX - 1, TrackY0 - 3, MidX + 1, TrackY1 + 3, 0, 'E2D8D0', '10'));
              SL.Add(AssDot(MidX + FillW, (TrackY0 + TrackY1) div 2, 7, 'FFFFFF'));
            end;
          end;

        lqkMute:
          begin
            if IsFoc then
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '36271C', '16', Acc, 2, '10'))
            else if FQpAudioStatus.Muted then
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '221E44', '24', '7171F8', 1, '35'))
            else
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '201812', '30', '463C34', 1, '55'));
            if FQpAudioStatus.Muted then
            begin
              SL.Add(AssText(1306, RowY + 33, 4, 21, True, 'FFFFFF', I18n.T('quickPanel.unmuteBtn')));
              SL.Add(AssText(1852, RowY + 33, 6, 18, True, 'A5A5FC', I18n.T('quickPanel.mutedBadge')));
            end
            else
            begin
              SL.Add(AssText(1306, RowY + 33, 4, 21, True, 'FFFFFF', I18n.T('quickPanel.muteBtn')));
              SL.Add(AssText(1852, RowY + 33, 6, 18, True, '80DE4A', I18n.T('quickPanel.activeBadge')));
            end;
          end;

        lqkPicReset, lqkRefreshAudio:
          begin
            if IsFoc then
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '36271C', '16', Acc, 2, '10'))
            else
              SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '1B1510', '34', '463C34', 1, '55'));
            if Row.Kind = lqkPicReset then Lbl := I18n.T('quickPanel.resetPictureBtn')
            else Lbl := I18n.T('quickPanel.refreshOutputsBtn');
            SL.Add(AssText(1578, RowY + 33, 5, 20, True, 'D8D0C8', TruncStr(Lbl, 38)));
          end;

        lqkAudioDev:
          begin
            if (Row.DevIdx >= 0) and (Row.DevIdx <= High(FQpAudioDevs)) then
            begin
              IsDef := FQpAudioDevs[Row.DevIdx].IsDefault;
              if IsFoc then
                SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '36271C', '16', Acc, 2, '10'))
              else if IsDef then
                SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '282018', '24', Acc, 1, '40'))
              else
                SL.Add(AssBox(1284, RowY, 1872, RowY + 66, RowRad, '201812', '30', '463C34', 1, '55'));

              if FQpAudioDevs[Row.DevIdx].DeviceType = 'hdmi' then begin TagTxt := 'HDMI'; TagCol := 'F8BD38'; end
              else if FQpAudioDevs[Row.DevIdx].DeviceType = 'bluetooth' then begin TagTxt := 'BT'; TagCol := 'FAA560'; end
              else if FQpAudioDevs[Row.DevIdx].DeviceType = 'headphones' then begin TagTxt := 'HP'; TagCol := 'FC84C0'; end
              else if FQpAudioDevs[Row.DevIdx].DeviceType = 'usb' then begin TagTxt := 'USB'; TagCol := '24BFFA'; end
              else begin TagTxt := 'SPK'; TagCol := '99D334'; end;

              SL.Add(AssBox(1302, RowY + 18, 1362, RowY + 48, 6, '282018', '20', TagCol, 1, '20'));
              SL.Add(AssText(1332, RowY + 33, 5, 16, True, TagCol, TagTxt));
              SL.Add(AssText(1378, RowY + 33, 4, 20, IsDef or IsFoc, 'FFFFFF', TruncStr(FQpAudioDevs[Row.DevIdx].Name, 30)));
              if IsDef then
                SL.Add(AssDot(1848, RowY + 33, 7, Acc));
            end;
          end;
      end;
    end;

    // Vertical scrollbar if > QP_VIS_ROWS rows
    if Cnt > QP_VIS_ROWS then
    begin
      SL.Add(AssBox(1882, 130, 1888, 804, 3, '2E2620', '40'));
      SbH := Math.Max(40, Round((QP_VIS_ROWS / Cnt) * 674));
      SbY := 130 + Round((FQpScrollTop / Math.Max(1, Cnt - QP_VIS_ROWS)) * (674 - SbH));
      SL.Add(AssBox(1882, SbY, 1888, SbY + SbH, 3, Acc, '20'));
    end;

    // Pinned System Info footer card (Y=824..1010)
    SL.Add(AssBox(1284, 824, 1876, 1010, TileRadius(12), '201610', '18', '5A4E44', 1, '35'));
    SL.Add(AssText(1304, 838, 7, 16, True, 'B4ACA4', UpperCase(I18n.T('quickPanel.sectionSystem'))));
    SL.Add(AssText(1856, 838, 9, 15, False, '948C84', 'TeleBento v' + FQpSysInfo.AppVersion));

    if FQpSysInfo.NetworkConnected then
    begin
      SL.Add(AssDot(1310, 882, 5, '80DE4A'));
      if FQpSysInfo.NetworkDetail <> '' then NetTxt := FQpSysInfo.NetworkDetail
      else NetTxt := I18n.T('main.statusOnline');
    end
    else
    begin
      SL.Add(AssDot(1310, 882, 5, '7171F8'));
      NetTxt := I18n.T('main.statusOffline');
    end;
    SL.Add(AssText(1324, 882, 4, 18, True, 'E8E4E0', TruncStr(NetTxt, 20)));

    if FQpSysInfo.GamepadConnected then
    begin
      if FQpSysInfo.GamepadBatteryPct >= 0 then
        PadTxt := I18n.T('main.statusGamepad') + ' · ' + IntToStr(FQpSysInfo.GamepadBatteryPct) + '%'
      else
        PadTxt := I18n.T('main.statusGamepad');
      SL.Add(AssText(1600, 882, 4, 18, True, Acc, TruncStr(PadTxt, 20)));
    end
    else
      SL.Add(AssText(1600, 882, 4, 18, False, 'A8A098', I18n.T('quickPanel.noGamepad')));

    if FQpSysInfo.CpuLoadPercent >= 0 then
    begin
      CpuTxt := 'CPU ' + IntToStr(FQpSysInfo.CpuLoadPercent) + '%';
      if FQpSysInfo.CpuTempC >= 0 then CpuTxt := CpuTxt + ' · ' + IntToStr(FQpSysInfo.CpuTempC) + '°C';
    end
    else if FQpSysInfo.CpuTempC >= 0 then CpuTxt := 'CPU ' + IntToStr(FQpSysInfo.CpuTempC) + '°C'
    else CpuTxt := 'CPU -';
    SL.Add(AssText(1304, 924, 4, 18, False, 'D4CCC4', CpuTxt));

    if (FQpSysInfo.MemoryTotalMB > 0) and (FQpSysInfo.MemoryUsedMB >= 0) then
      RamTxt := Format('RAM %.1f / %.1f GB', [FQpSysInfo.MemoryUsedMB / 1024.0, FQpSysInfo.MemoryTotalMB / 1024.0])
    else
      RamTxt := 'RAM -';
    SL.Add(AssText(1600, 924, 4, 18, False, 'D4CCC4', RamTxt));

    if FQpSysInfo.GpuLoadPercent >= 0 then
    begin
      GpuTxt := 'GPU ' + IntToStr(FQpSysInfo.GpuLoadPercent) + '%';
      if FQpSysInfo.GpuTempC >= 0 then GpuTxt := GpuTxt + ' · ' + IntToStr(FQpSysInfo.GpuTempC) + '°C';
    end
    else if FQpSysInfo.GpuTempC >= 0 then GpuTxt := 'GPU ' + IntToStr(FQpSysInfo.GpuTempC) + '°C'
    else GpuTxt := 'GPU -';
    SL.Add(AssText(1304, 966, 4, 18, False, 'D4CCC4', GpuTxt));

    // Bottom hint bar
    SL.Add(AssText(1580, 1034, 5, 17, False, 'B4ACA4', TruncStr(I18n.T('quickPanel.footerHint'), 58)));

    PushAssOverlay(OVL_ID_QUICK, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.RenderStatusPillOverlay;
var
  SL: TStringList;
  Acc, Txt: string;
  PillW, X0, X1, Y0, Y1: Integer;
begin
  if (FStatusPillText = '') or (GetTickCount64 >= FStatusPillExpireTick) then
  begin
    ClearAssOverlay(OVL_ID_PILL);
    Exit;
  end;
  Acc := AccentAssBGR;
  Txt := TruncStr(FStatusPillText, 38);
  PillW := Min(560, Max(320, Length(Txt) * 14 + 64));
  Y0 := 34;
  Y1 := 92;
  if (FOverlayMode = iomChannelList) or (FOverlayMode = iomQuickPanel) then
  begin
    X0 := 36;
    X1 := X0 + PillW;
  end
  else if FOverlayMode = iomFullGuide then
  begin
    // Anchor cleanly on bottom-right of detail box so Guide header stays 100% unobstructed
    X1 := 1858;
    X0 := X1 - PillW;
    Y0 := 872;
    Y1 := 926;
  end
  else
  begin
    X1 := 1884;
    X0 := X1 - PillW;
  end;
  SL := TStringList.Create;
  try
    SL.Add(AssBox(X0, Y0, X1, Y1, TileRadius(12), '180E0A', '1C', Acc, 2, '20'));
    SL.Add(AssText((X0 + X1) div 2, (Y0 + Y1) div 2, 5, 24, True, 'FFFFFF', Txt));
    PushAssOverlay(OVL_ID_PILL, SL.Text);
  finally
    SL.Free;
  end;
end;

procedure TIptvSession.FlushDirtyOverlays;
begin
  if not FIpcConnected then Exit;
  if FDirtyInfo then
  begin
    FDirtyInfo := False;
    RenderInfoBannerOverlay;
  end;
  if FDirtyList then
  begin
    FDirtyList := False;
    RenderChannelListOverlay;
  end;
  if FDirtyGuide then
  begin
    FDirtyGuide := False;
    RenderFullGuideOverlay;
  end;
  if FDirtyCtx then
  begin
    FDirtyCtx := False;
    RenderContextMenuOverlay;
  end;
  if FDirtyQuick then
  begin
    FDirtyQuick := False;
    RenderQuickPanelOverlay;
  end;
  if FDirtyPill then
  begin
    FDirtyPill := False;
    RenderStatusPillOverlay;
  end;
end;

procedure TIptvSession.OnTickTimer(Sender: TObject);
var
  NowTick: QWord;
  CurMin, TuneIdx, ReIdx, CurReal: Integer;
  DataUpdated: Boolean;
  PlayingChanId, CursorChanId: string;
begin
  if not FRunning then Exit;

  if (FMpvProc = nil) or (not FMpvProc.Running) or FQuitRequested then
  begin
    // Automatic safe-mode fallback if mpv crashed immediately on startup before IPC connected
    // (e.g. GPU driver/VM incompatible with --gpu-api=opengl or --hwdec=auto-safe)
    if (not FQuitRequested) and (not FIpcConnected) and (FMpvLaunchAttempt = 0) then
    begin
      Inc(FMpvLaunchAttempt);
      LogDiag('WARN', 'mpv exited before IPC connected; retrying in safe fallback mode (--hwdec=no)');
      if StartMpvProcess(True) then
        Exit;
    end;
    FRunning := False;
    Exit;
  end;

  if not FIpcConnected then
  begin
    if TryConnectIpc then
    begin
      ParkLauncherBehindMpv;
      EnforceMpvAboveTaskbar(True);
      // Observe mouse coordinates and OSD dimensions for crisp mouse hit-testing
      SendMpvCommand('"observe_property",10,"mouse-pos"');
      SendMpvCommand('"observe_property",11,"osd-dimensions"');
      // Tune immediately if cache was already loaded synchronously
      if FPendingInitialTune and (FManager.ChannelCount > 0) then
      begin
        FPendingInitialTune := False;
        TuneIdx := -1;
        if Assigned(FConfig) then
          TuneIdx := FManager.FindChannelIndexById(FConfig.Settings.IptvLastChannelId);
        if TuneIdx < 0 then TuneIdx := 0;
        SelectInitialFilterForChannel(TuneIdx);
        TuneChannel(TuneIdx, True);
      end
      else
      begin
        ShowInfoBannerTimed(6500);
        FDirtyInfo := True;
      end;
    end;
  end;

  PumpIpcMessages;

  // Check background M3U / EPG download completion (preserve playing/selected channel IDs across re-indexing)
  PlayingChanId := '';
  if (FCurrentChanIdx >= 0) and (FCurrentChanIdx < FManager.ChannelCount) then
    PlayingChanId := FManager.GetChannel(FCurrentChanIdx).Id;
  CursorChanId := '';
  if FOverlayMode = iomChannelList then
  begin
    CurReal := RealIdxFromFiltered(FListCursorIdx);
    if (CurReal >= 0) and (CurReal < FManager.ChannelCount) then
      CursorChanId := FManager.GetChannel(CurReal).Id;
  end
  else if FOverlayMode = iomFullGuide then
  begin
    CurReal := RealIdxFromFiltered(FGuideRowIdx);
    if (CurReal >= 0) and (CurReal < FManager.ChannelCount) then
      CursorChanId := FManager.GetChannel(CurReal).Id;
  end;

  DataUpdated := FManager.PollFetchCompletion;
  if DataUpdated then
  begin
    if (not FPendingInitialTune) and (PlayingChanId <> '') then
    begin
      ReIdx := FManager.FindChannelIndexById(PlayingChanId);
      if ReIdx >= 0 then
      begin
        FCurrentChanIdx := ReIdx;
        if FLastAnnouncedChanIdx >= 0 then
          FLastAnnouncedChanIdx := ReIdx;
      end
      else if FCurrentChanIdx >= FManager.ChannelCount then
        FCurrentChanIdx := FManager.ChannelCount - 1;
    end;
    RebuildFilteredChannels;
    if (CursorChanId <> '') then
    begin
      ReIdx := FManager.FindChannelIndexById(CursorChanId);
      if ReIdx >= 0 then
      begin
        if FOverlayMode = iomChannelList then
          FListCursorIdx := FindFilteredPos(ReIdx)
        else if FOverlayMode = iomFullGuide then
          FGuideRowIdx := FindFilteredPos(ReIdx);
      end;
    end;
    if FManager.LastNotice <> '' then
      ShowStatusPill(FManager.LastNotice, 4000);
    if FPendingInitialTune and (FManager.ChannelCount > 0) then
    begin
      FPendingInitialTune := False;
      TuneIdx := -1;
      if Assigned(FConfig) then
        TuneIdx := FManager.FindChannelIndexById(FConfig.Settings.IptvLastChannelId);
      if TuneIdx < 0 then TuneIdx := 0;
      SelectInitialFilterForChannel(TuneIdx);
      TuneChannel(TuneIdx, FOverlayMode = iomNone);
    end;
    FDirtyInfo := True;
    if FOverlayMode = iomChannelList then FDirtyList := True;
    if FContextMenuOpen then FDirtyCtx := True;
    if FOverlayMode = iomFullGuide then
    begin
      AlignGuideSelection;
      FDirtyGuide := True;
    end;
  end;

  NowTick := GetTickCount64;

  {$IFDEF WINDOWS}
  // Keep Windows Taskbar hidden behind mpv whenever Explorer pops Shell_TrayWnd to foreground
  if FIpcConnected and (not FQuickPanelActive) and (NowTick - FLastTaskbarCheckTick >= 1200) then
  begin
    FLastTaskbarCheckTick := NowTick;
    if (FMpvHwnd = 0) or IsWindowsTaskbarForeground then
    begin
      SendMpvCommand('"set_property","ontop",true');
      EnforceMpvAboveTaskbar(True);
    end;
  end;
  {$ENDIF}

  // Flush debounced last-channel save after user settles on a channel
  if FLastChanSavePending and (NowTick >= FLastChanSaveAtTick) then
    FlushPendingLastChannelSave;

  // Check async channel logo downloads completed -> refresh visible overlays smoothly
  if Assigned(FLogoCache) and FLogoCache.ConsumeUpdates then
  begin
    if FInfoBannerVisible and (FOverlayMode = iomNone) then FDirtyInfo := True;
    if FOverlayMode = iomChannelList then FDirtyList := True;
  end;

  // Execute automatic single retry on transient stream failure
  if (FStreamRetryAtTick > 0) and (NowTick >= FStreamRetryAtTick) then
  begin
    FStreamRetryAtTick := 0;
    if (FCurrentChanIdx >= 0) and (FCurrentChanIdx < FManager.ChannelCount) then
      TuneChannel(FCurrentChanIdx, False, True);
  end;

  // Commit numeric channel zap after short pause
  if (FDigitBuf <> '') and (NowTick >= FDigitExpireTick) then
    CommitNumericZap;

  // Auto-hide bottom info banner after timeout
  if FInfoBannerVisible and (FInfoBannerUntilTick > 0) and (NowTick >= FInfoBannerUntilTick) then
  begin
    FInfoBannerVisible := False;
    FDirtyInfo := True;
  end;

  // Auto-hide status pill after timeout
  if (FStatusPillText <> '') and (NowTick >= FStatusPillExpireTick) then
  begin
    FStatusPillText := '';
    FDirtyPill := True;
  end;

  // Detect live EPG event transition -> auto-show translucent bottom banner on new show!
  CheckLiveEventTransition;

  // Refresh Quick Panel telemetry, clock & live system volume/mute every 2s while open
  // (keeps slider synced even when GNOME/KDE/Cinnamon intercepts hardware volume keys globally)
  if (FOverlayMode = iomQuickPanel) and (NowTick - FQpLastSysTick >= 2000) then
  begin
    TuneIdx := Length(FQpAudioDevs);
    QpRefreshState(True);
    if Length(FQpAudioDevs) <> TuneIdx then
      QpRebuildRows;
    FDirtyQuick := True;
  end;

  // Refresh clock & progress bars once per minute when an overlay is visible
  CurMin := MinuteOf(Now);
  if CurMin <> FLastClockMin then
  begin
    FLastClockMin := CurMin;
    if FInfoBannerVisible then FDirtyInfo := True;
    if FOverlayMode = iomChannelList then FDirtyList := True;
    if FOverlayMode = iomFullGuide then FDirtyGuide := True;
    if FOverlayMode = iomQuickPanel then FDirtyQuick := True;
  end;

  FlushDirtyOverlays;
end;

function TIptvSession.RunModal(out AErrorMsg: string; const ACountryOverride: string = '';
  const AProviderOverride: string = ''; const ACustomPlaylistOverride: string = ''): Boolean;
var
  PrevOnNav: TOnNavActionEvent;
  CountryCode, ProvCode, CleanOv, CleanProv: string;
begin
  Result := False;
  AErrorMsg := '';

  FMpvExe := FindMpvExecutable;
  if FMpvExe = '' then
  begin
    AErrorMsg := I18n.T('iptv.mpvMissingErr');
    Exit;
  end;

  // Resolve country, provider, FAST flag, and custom playlist (tile overrides take precedence)
  CleanOv := LowerCase(Trim(ACountryOverride));
  if (CleanOv <> '') and (CleanOv <> 'default') and (CleanOv <> 'auto') then
    CountryCode := ResolveIptvCountryCode(CleanOv)
  else if Assigned(FConfig) then
    CountryCode := ResolveIptvCountryCode(FConfig.Settings.IptvCountry)
  else
    CountryCode := 'italy';

  CleanProv := LowerCase(Trim(AProviderOverride));
  if (CleanProv = 'freetv') or (CleanProv = 'iptvorg') or (CleanProv = 'both') or (CleanProv = 'custom') then
    ProvCode := CleanProv
  else if Assigned(FConfig) then
    ProvCode := NormalizeIptvProviderCode(FConfig.Settings.IptvProvider)
  else
    ProvCode := 'freetv';

  if Assigned(FConfig) then
  begin
    FActiveIncludeFast := FConfig.Settings.IptvIncludeFast;
    FActiveCustomPlaylist := Trim(ACustomPlaylistOverride);
    if FActiveCustomPlaylist = '' then
      FActiveCustomPlaylist := Trim(FConfig.Settings.IptvCustomPlaylist);
    FActiveCustomEpg := Trim(FConfig.Settings.IptvCustomEpgUrl);
  end
  else
  begin
    FActiveIncludeFast := True;
    FActiveCustomPlaylist := Trim(ACustomPlaylistOverride);
    FActiveCustomEpg := '';
  end;

  FManager.LoadSource(CountryCode, ProvCode, FActiveIncludeFast,
    FActiveCustomPlaylist, FActiveCustomEpg, False);
  RebuildFilteredChannels;

  if not StartMpvProcess then
  begin
    AErrorMsg := I18n.T('iptv.mpvStartErr');
    Exit;
  end;

  PrevOnNav := nil;
  if Assigned(FInputMgr) then
  begin
    PrevOnNav := FInputMgr.OnNavAction;
    FInputMgr.OnNavAction := @HandleNavAction;
    FInputMgr.SetInternalPlayerActive(True);
    FInputMgr.PausePolling(False);
  end;

  FRunning := True;
  FTickTimer := TTimer.Create(nil);
  FTickTimer.Interval := 40;
  FTickTimer.OnTimer := @OnTickTimer;
  FTickTimer.Enabled := True;

  try
    while FRunning and (not Application.Terminated) do
    begin
      Application.ProcessMessages;
      Sleep(15);
    end;
    Result := True;
  finally
    FlushPendingLastChannelSave;
    FlushPendingPictureSave;
    if Assigned(FTickTimer) then
    begin
      FTickTimer.Enabled := False;
      FreeAndNil(FTickTimer);
    end;
    if FIpcConnected then
    begin
      SendMpvCommand('"quit"');
      Sleep(60);
      CloseIpc;
    end;
    if Assigned(FInputMgr) then
    begin
      FInputMgr.SetInternalPlayerActive(False);
      FInputMgr.OnNavAction := PrevOnNav;
    end;
  end;
end;

function RunIptvLiveTvPlayer(
  AOwner: TForm;
  AConfig: TLauncherConfig;
  const AConfigFile: string;
  AInputMgr: TInputManager;
  out AErrorMsg: string;
  const ACountryOverride: string = '';
  const AProviderOverride: string = '';
  const ACustomPlaylistOverride: string = ''
): Boolean;
var
  Sess: TIptvSession;
begin
  Sess := TIptvSession.Create(AOwner, AConfig, AConfigFile, AInputMgr);
  try
    Result := Sess.RunModal(AErrorMsg, ACountryOverride, AProviderOverride, ACustomPlaylistOverride);
  finally
    Sess.Free;
  end;
end;

end.
