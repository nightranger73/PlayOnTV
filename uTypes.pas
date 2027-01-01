unit uTypes;
{
  Core domain model, asset path resolution, and JSON configuration persistence.
  Ownership rules:
  - TLauncherConfig owns all TLauncherTab instances in Tabs[].
  - TLauncherTab owns all TLauncherItem instances in Items[].
  - TLauncherItem owns its recursive Children[] plus cached icon/cover TBitmaps.
}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Process, fpjson, jsonparser, Graphics, uI18n;

{$I version.inc}

type
  TInputDeviceMode = (idmKeyboard, idmGamepad, idmRemote);

  TLauncherItemKind = (likNative, likPWA, likSubmenu, likLiveTV);

  TInputPolicy = (ipSuspendInput, ipPWA);

  TFolderCategoryDef = record
    IconKey: string;
    LabelKey: string;
    LabelText: string;
    ColorHex: string;
  end;

  TCategoryIconPreset = record
    Id: string;
    LabelKey: string;
    DefaultLabel: string;
    ColorHex: string;
  end;

const
  CATEGORY_ICON_COUNT = 18;
  CATEGORY_ICON_PRESETS: array[0..CATEGORY_ICON_COUNT - 1] of TCategoryIconPreset = (
    (Id: 'streaming'; LabelKey: 'categoryIcons.streaming'; DefaultLabel: 'Streaming';         ColorHex: '#38bdf8'),
    (Id: 'games';     LabelKey: 'categoryIcons.games';     DefaultLabel: 'Games';             ColorHex: '#60a5fa'),
    (Id: 'apps';      LabelKey: 'categoryIcons.apps';      DefaultLabel: 'Apps';              ColorHex: '#a78bfa'),
    (Id: 'social';    LabelKey: 'categoryIcons.social';    DefaultLabel: 'Social';            ColorHex: '#22d3ee'),
    (Id: 'movies';    LabelKey: 'categoryIcons.movies';    DefaultLabel: 'Movies';            ColorHex: '#fb7185'),
    (Id: 'series';    LabelKey: 'categoryIcons.series';    DefaultLabel: 'TV Series';         ColorHex: '#c084fc'),
    (Id: 'music';     LabelKey: 'categoryIcons.music';     DefaultLabel: 'Music';             ColorHex: '#34d399'),
    (Id: 'retro';     LabelKey: 'categoryIcons.retro';     DefaultLabel: 'Retro & Emulators'; ColorHex: '#fbbf24'),
    (Id: 'sports';    LabelKey: 'categoryIcons.sports';    DefaultLabel: 'Sports';            ColorHex: '#fb923c'),
    (Id: 'kids';      LabelKey: 'categoryIcons.kids';      DefaultLabel: 'Kids & Family';     ColorHex: '#f472b6'),
    (Id: 'favorites'; LabelKey: 'categoryIcons.favorites'; DefaultLabel: 'Favorites';         ColorHex: '#facc15'),
    (Id: 'cloud';     LabelKey: 'categoryIcons.cloud';     DefaultLabel: 'Cloud';             ColorHex: '#38bdf8'),
    (Id: 'photos';    LabelKey: 'categoryIcons.photos';    DefaultLabel: 'Photos';            ColorHex: '#f59e0b'),
    (Id: 'news';      LabelKey: 'categoryIcons.news';      DefaultLabel: 'News & Weather';    ColorHex: '#2dd4bf'),
    (Id: 'smarthome'; LabelKey: 'categoryIcons.smarthome'; DefaultLabel: 'Smart Home';        ColorHex: '#4ade80'),
    (Id: 'web';       LabelKey: 'categoryIcons.web';       DefaultLabel: 'Web & Browser';     ColorHex: '#60a5fa'),
    (Id: 'tools';     LabelKey: 'categoryIcons.tools';     DefaultLabel: 'Utilities';         ColorHex: '#94a3b8'),
    (Id: 'folder';    LabelKey: 'categoryIcons.folder';    DefaultLabel: 'Custom';            ColorHex: '#a1a1aa')
  );

  FolderCategoryDefs: array[0..11] of TFolderCategoryDef = (
    (IconKey: 'builtin:folder';        LabelKey: 'folderCategories.folder'; LabelText: 'General';        ColorHex: '#38bdf8'),
    (IconKey: 'builtin:folder-movies'; LabelKey: 'folderCategories.movies'; LabelText: 'Movies & Cinema'; ColorHex: '#e11d48'),
    (IconKey: 'builtin:folder-series'; LabelKey: 'folderCategories.series'; LabelText: 'TV Series';      ColorHex: '#7c3aed'),
    (IconKey: 'builtin:folder-games';  LabelKey: 'folderCategories.games';  LabelText: 'Games';          ColorHex: '#2563eb'),
    (IconKey: 'builtin:folder-retro';  LabelKey: 'folderCategories.retro';  LabelText: 'Emulators';      ColorHex: '#d97706'),
    (IconKey: 'builtin:folder-music';  LabelKey: 'folderCategories.music';  LabelText: 'Music';          ColorHex: '#16a34a'),
    (IconKey: 'builtin:folder-sports'; LabelKey: 'folderCategories.sports'; LabelText: 'Sports';         ColorHex: '#ea580c'),
    (IconKey: 'builtin:folder-kids';   LabelKey: 'folderCategories.kids';   LabelText: 'Kids';           ColorHex: '#ec4899'),
    (IconKey: 'builtin:folder-social'; LabelKey: 'folderCategories.social'; LabelText: 'Social & Chat';  ColorHex: '#0ea5e9'),
    (IconKey: 'builtin:folder-news';   LabelKey: 'folderCategories.news';   LabelText: 'News & Weather'; ColorHex: '#14b8a6'),
    (IconKey: 'builtin:folder-photos'; LabelKey: 'folderCategories.photos'; LabelText: 'Photos';         ColorHex: '#f59e0b'),
    (IconKey: 'builtin:folder-tools';  LabelKey: 'folderCategories.tools';  LabelText: 'Utilities';      ColorHex: '#64748b')
  );

function GetFolderCategoryLabel(Index: Integer): string;

type
  TLauncherItem = class
  public
    ID: string;
    Title: string;
    Subtitle: string;
    Kind: TLauncherItemKind;
    Command: string;
    Args: string;
    PwaURL: string;
    PwaBrowser: string;
    PwaIsolatedProfile: Boolean;
    PwaUserAgent: string;
    PwaControlProfile: string; // 'auto', 'generic', 'netflix', 'youtube', 'prime', 'disney', 'twitch', 'plex'
    TileSize: string;
    CoverPath: string;
    IconPath: string;
    AccentColorHex: string;
    InputPolicy: TInputPolicy;
    IsFavorite: Boolean;
    LastLaunchedUnix: Int64;
    PicBrightness: Integer;  // -50..+50 (default 0, per-PWA display picture profile)
    PicContrast: Integer;    // -50..+50 (default 0)
    PicColorTemp: Integer;   // 3500..9500 K (default 6500 = neutral)
    CachedBitmap: TBitmap;
    CachedIconPath: string;
    CachedIconSize: Integer;
    IconLoadTried: Boolean;
    CachedCoverBitmap: TBitmap;
    CachedCoverPath: string;
    CachedCoverW: Integer;
    CachedCoverH: Integer;
    CoverLoadTried: Boolean;
    Children: array of TLauncherItem;
    constructor Create;
    destructor Destroy; override;
    procedure InvalidateCachedIcon;
    procedure InvalidateCachedCover;
    procedure AddChild(Child: TLauncherItem);
    procedure RemoveChild(Index: Integer);
    procedure MoveChild(FromIdx, ToIdx: Integer);
  end;

  TLauncherTab = class
  public
    ID: string;
    LabelText: string;
    IconId: string;
    Items: array of TLauncherItem;
    destructor Destroy; override;
    procedure AddItem(Item: TLauncherItem);
    procedure RemoveItem(Index: Integer);
    function ExtractItem(Index: Integer): TLauncherItem;
    procedure MoveItem(FromIdx, ToIdx: Integer);
    function DisplayLabel: string;
    function ResolvedIconId: string;
  end;

  TLauncherSettings = record
    Language: string;
    WallpaperPath: string;
    BackdropDimPercent: Integer;
    AccentColorHex: string;
    ClockFormat24h: Boolean;
    DefaultPwaBrowser: string;
    HomeButtonAction: string;   // 'close' (default) or 'return' (bring TeleBento to front keeping app open)
    AutoSuspendOnFocusLoss: Boolean;
    StartOnBoot: Boolean;
    TileScale: string;
    TileRoundedCorners: Boolean;
    ShowFavoritesRecentTab: Boolean;
    LayoutMode: string;
    SideRailCompact: Boolean;
    TargetMonitorIndex: Integer;
    ShowHeaderStatus: Boolean;
    PreventScreenSleep: Boolean;
    IdleDimMinutes: Integer;
    IdleDimPercent: Integer;
    SuspendOnDisplayOff: Boolean;
    SuspendDisplayOutput: string;
    SuspendDisplayDelaySec: Integer;
    UiSoundsEnabled: Boolean;
    AutoCheckUpdates: Boolean;
    SkippedUpdateVersion: string;
    WebCompanionEnabled: Boolean;
    WebCompanionPort: Integer;
    WebCompanionPassword: string;
    IptvCountry: string;
    IptvProvider: string;       // 'freetv', 'iptvorg', 'both', 'custom'
    IptvIncludeFast: Boolean;   // include Pluto TV, Samsung TV Plus, Rakuten TV
    IptvCustomPlaylist: string; // local .m3u/.m3u8 path or remote http(s):// URL
    IptvCustomEpgUrl: string;   // optional local .xml/.gz or remote XMLTV URL
    IptvLastChannelId: string;
    IptvFavoriteIds: array of string;
    IptvBrightness: Integer;    // -50..+50 (default 0)
    IptvContrast: Integer;      // -50..+50 (default 0)
    IptvColorTemp: Integer;     // 3500..9500 K (default 6500 = neutral)
  end;

  TLauncherConfig = class
  private
    function LoadSingleFile(const AFileName: string): Boolean;
  public
    Settings: TLauncherSettings;
    Tabs: array of TLauncherTab;
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure EnsureDefaults;
    procedure InvalidateAllCachedCovers;
    function IsIptvFavorite(const AChanId: string): Boolean;
    function ToggleIptvFavorite(const AChanId: string): Boolean;
    function AddTab(const ALabel: string): TLauncherTab;
    procedure RemoveTab(Index: Integer);
    procedure MoveTab(FromIdx, ToIdx: Integer);
    function LoadFromFile(const FileName: string): Boolean;
    function SaveToFile(const FileName: string): Boolean;
  end;

function NormalizeTileSize(const S: string): string;
function CycleTileSize(const Current: string; Delta: Integer = 1): string;
procedure GetTileSpan(const ATileSize: string; out ColSpan, RowSpan: Integer);
function NormalizeLayoutMode(const S: string): string;
function CycleLayoutMode(const Current: string; Delta: Integer = 1): string;
function GetLayoutModeDisplayLabel(const AMode: string): string;
function IsValidCategoryIconId(const S: string): Boolean;
function InferCategoryIconFromLabel(const ALabel: string): string;
function GetCategoryIconIndex(const AIconId: string): Integer;
function GetCategoryIconLabel(const AIconId: string): string;
function CycleCategoryIconId(const Current: string; Delta: Integer = 1): string;
function HexToColorDef(const HexStr: string; DefaultColor: TColor): TColor;
function GetKillBrowserSignalFile: string;
function GetVirtualKeyboardSignalFile: string;
function GetQuickPanelSignalFile: string;
function GetActivateSignalFile: string;
function GetUserDataDir: string;
function FindBundledResourcePath(const RelPath: string): string;
function ResolveAssetPath(const RelOrAbsPath: string): string;
function CopyFileToUserAssets(const SrcFile, SubFolder: string): string;
function EnsureUserDataInitialized: string;
function GetDiagnosticLogFile: string;
procedure LogDiag(const ALevel, AMessage: string);
function CleanupOldTempCache(AMaxAgeDays: Integer = 30): Integer;
procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
function SanitizePwaUserAgent(const Raw: string): string;
function ResolvePwaUserAgent(const Spec: string): string;
function GetPwaUserAgentProfileTag(const Spec: string): string;
function GetPwaUserAgentDisplayLabel(const Spec: string): string;
function ApplySmartTvUrlTransform(const aUrl, aUaSpec: string): string;
function IsDirectMediaUrl(const aUrl: string): Boolean;
function DeriveTitleFromUrl(const aUrl: string): string;
function NormalizePwaControlProfile(const Raw: string): string;
function DetectPwaControlProfileFromUrl(const aUrl: string): string;
function ResolveEffectivePwaControlProfile(const aProfileSpec, aUrl: string): string;
function GetPwaControlProfileDisplayLabel(const aProfileSpec: string): string;
function GetPwaControlProfileShortName(const aEffectiveProfile: string): string;

implementation

{$IFDEF UNIX}
uses
  BaseUnix;
{$ENDIF}

const
  DIAG_LOG_MAX_BYTES = 262144; // 256 KB rotation threshold

var
  GLogCS: TRTLCriticalSection;
  GLogCSInitialized: Boolean = False;

function GetDiagnosticLogFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'telebento.log';
end;

// Thread-safe rotating diagnostic logger writing to <UserDataDir>/telebento.log (rotates at 256 KB).
procedure LogDiag(const ALevel, AMessage: string);
var
  LogPath, RotatedPath, LineStr: string;
  SR: TSearchRec;
  FS: TFileStream;
  Mode: Word;
begin
  if not GLogCSInitialized then Exit;
  EnterCriticalSection(GLogCS);
  try
    try
      LogPath := GetDiagnosticLogFile;
      ForceDirectories(ExtractFileDir(LogPath));

      // Rotate telebento.log -> telebento.log.1 once size reaches ~256 KB
      if FindFirst(LogPath, faAnyFile, SR) = 0 then
      begin
        try
          if SR.Size >= DIAG_LOG_MAX_BYTES then
          begin
            RotatedPath := LogPath + '.1';
            if FileExists(RotatedPath) then
              SysUtils.DeleteFile(RotatedPath);
            SysUtils.RenameFile(LogPath, RotatedPath);
          end;
        finally
          FindClose(SR);
        end;
      end;

      LineStr := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' [' + UpperCase(Trim(ALevel)) + '] ' +
        AMessage + LineEnding;

      if FileExists(LogPath) then
        Mode := fmOpenReadWrite or fmShareDenyNone
      else
        Mode := fmCreate or fmShareDenyNone;

      FS := TFileStream.Create(LogPath, Mode);
      try
        FS.Seek(0, soFromEnd);
        if Length(LineStr) > 0 then
          FS.WriteBuffer(LineStr[1], Length(LineStr));
      finally
        FS.Free;
      end;
    except
      // Never propagate logging I/O errors to caller
    end;
  finally
    LeaveCriticalSection(GLogCS);
  end;
end;

// Removes stale TeleBento temporary cache files (SVG->PNG conversions, HTTP temps, cover previews)
// older than AMaxAgeDays (default 30 days) to prevent disk buildup on mini-PCs and Raspberry Pi.
function CleanupOldTempCache(AMaxAgeDays: Integer = 30): Integer;
var
  TempRoot, PreviewDir: string;
  CutoffDT: TDateTime;

  procedure PurgeMatching(const DirPath, Mask: string);
  var
    SR: TSearchRec;
    FullPath: string;
    FileDT: TDateTime;
  begin
    if (DirPath = '') or (not DirectoryExists(DirPath)) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(DirPath) + Mask, faAnyFile, SR) = 0 then
    begin
      try
        repeat
          if (SR.Attr and faDirectory) <> 0 then Continue;
          try
            FileDT := FileDateToDateTime(SR.Time);
          except
            Continue;
          end;
          if FileDT < CutoffDT then
          begin
            FullPath := IncludeTrailingPathDelimiter(DirPath) + SR.Name;
            if SysUtils.DeleteFile(FullPath) then
              Inc(Result);
          end;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;

begin
  Result := 0;
  if AMaxAgeDays < 1 then AMaxAgeDays := 30;
  CutoffDT := Now - AMaxAgeDays;
  try
    TempRoot := IncludeTrailingPathDelimiter(GetTempDir(False));
    PurgeMatching(TempRoot, 'tvl_icon_*');
    PurgeMatching(TempRoot, 'tvl_cover_*');
    PurgeMatching(TempRoot, 'tvl_http_*');
    PreviewDir := TempRoot + 'telebento_cover_previews';
    PurgeMatching(PreviewDir, 'prev_*');
    if Result > 0 then
      LogDiag('INFO', 'Temp cache cleanup removed ' + IntToStr(Result) +
        ' stale files older than ' + IntToStr(AMaxAgeDays) + ' days');
  except
    on E: Exception do
      LogDiag('WARN', 'Temp cache cleanup error: ' + E.Message);
  end;
end;

function GetFolderCategoryLabel(Index: Integer): string;
begin
  if (Index < 0) or (Index > High(FolderCategoryDefs)) then Exit('');
  Result := I18n.T(FolderCategoryDefs[Index].LabelKey);
end;

function NormalizeTileSize(const S: string): string;
var
  Clean: string;
begin
  Clean := LowerCase(Trim(S));
  if (Clean = '2x1') or (Clean = '1x2') or (Clean = '2x2') then
    Result := Clean
  else
    Result := '1x1';
end;

function CycleTileSize(const Current: string; Delta: Integer = 1): string;
const
  Sizes: array[0..3] of string = ('1x1', '2x1', '1x2', '2x2');
var
  Idx, I: Integer;
  Norm: string;
begin
  Norm := NormalizeTileSize(Current);
  Idx := 0;
  for I := 0 to 3 do
    if Sizes[I] = Norm then
    begin
      Idx := I;
      Break;
    end;
  Idx := ((Idx + Delta) mod 4 + 4) mod 4;
  Result := Sizes[Idx];
end;

procedure GetTileSpan(const ATileSize: string; out ColSpan, RowSpan: Integer);
var
  Norm: string;
begin
  Norm := NormalizeTileSize(ATileSize);
  if Norm = '2x1' then
  begin
    ColSpan := 2;
    RowSpan := 1;
  end
  else if Norm = '1x2' then
  begin
    ColSpan := 1;
    RowSpan := 2;
  end
  else if Norm = '2x2' then
  begin
    ColSpan := 2;
    RowSpan := 2;
  end
  else
  begin
    ColSpan := 1;
    RowSpan := 1;
  end;
end;

function NormalizeLayoutMode(const S: string): string;
var
  Clean: string;
begin
  Clean := LowerCase(Trim(S));
  if (Clean = 'android-tv') or (Clean = 'side-rail') then
    Result := Clean
  else
    Result := 'bento';
end;

function CycleLayoutMode(const Current: string; Delta: Integer = 1): string;
const
  Modes: array[0..2] of string = ('bento', 'android-tv', 'side-rail');
var
  Idx, I: Integer;
  Norm: string;
begin
  Norm := NormalizeLayoutMode(Current);
  Idx := 0;
  for I := 0 to 2 do
    if Modes[I] = Norm then
    begin
      Idx := I;
      Break;
    end;
  Idx := ((Idx + Delta) mod 3 + 3) mod 3;
  Result := Modes[Idx];
end;

function GetLayoutModeDisplayLabel(const AMode: string): string;
var
  Norm, Key, Translated: string;
begin
  Norm := NormalizeLayoutMode(AMode);
  if Norm = 'android-tv' then Key := 'layout.androidTv'
  else if Norm = 'side-rail' then Key := 'layout.sideRail'
  else Key := 'layout.bento';
  Translated := I18n.T(Key);
  if (Translated = '') or (Translated = Key) then
  begin
    if Norm = 'android-tv' then Result := 'Android TV'
    else if Norm = 'side-rail' then Result := 'Side Rail'
    else Result := 'Bento Grid';
  end
  else
    Result := Translated;
end;

function IsValidCategoryIconId(const S: string): Boolean;
var
  Clean: string;
  I: Integer;
begin
  Result := False;
  Clean := LowerCase(Trim(S));
  if Clean = '' then Exit;
  for I := 0 to CATEGORY_ICON_COUNT - 1 do
    if CATEGORY_ICON_PRESETS[I].Id = Clean then
      Exit(True);
end;

function InferCategoryIconFromLabel(const ALabel: string): string;
var
  S: string;
begin
  S := LowerCase(Trim(ALabel));
  if S = '' then Exit('folder');
  if (Pos('movie', S) > 0) or (Pos('film', S) > 0) or (Pos('cinema', S) > 0) or (Pos('kino', S) > 0) or (Pos('cine', S) > 0) then Exit('movies');
  if (Pos('series', S) > 0) or (Pos('serie', S) > 0) or (Pos('anime', S) > 0) or (Pos('show', S) > 0) then Exit('series');
  if (Pos('retro', S) > 0) or (Pos('emulat', S) > 0) or (Pos('arcade', S) > 0) or (Pos('mame', S) > 0) then Exit('retro');
  if (Pos('music', S) > 0) or (Pos('musica', S) > 0) or (Pos('musik', S) > 0) or (Pos('audio', S) > 0) or (Pos('radio', S) > 0) or (Pos('spotify', S) > 0) then Exit('music');
  if (Pos('sport', S) > 0) or (Pos('calcio', S) > 0) or (Pos('football', S) > 0) or (Pos('racing', S) > 0) then Exit('sports');
  if (Pos('kid', S) > 0) or (Pos('bambini', S) > 0) or (Pos('famigl', S) > 0) or (Pos('family', S) > 0) or (Pos('kinder', S) > 0) or (Pos('enfant', S) > 0) then Exit('kids');
  if (Pos('fav', S) > 0) or (Pos('preferit', S) > 0) or (Pos('star', S) > 0) or (Pos('top', S) > 0) then Exit('favorites');
  if (Pos('cloud', S) > 0) or (Pos('geforce', S) > 0) or (Pos('xcloud', S) > 0) or (Pos('nas', S) > 0) then Exit('cloud');
  if (Pos('photo', S) > 0) or (Pos('foto', S) > 0) or (Pos('galler', S) > 0) or (Pos('bilder', S) > 0) then Exit('photos');
  if (Pos('news', S) > 0) or (Pos('notizi', S) > 0) or (Pos('meteo', S) > 0) or (Pos('weather', S) > 0) then Exit('news');
  if (Pos('domot', S) > 0) or (Pos('smart', S) > 0) or (Pos('iot', S) > 0) or (Pos('casa', S) > 0) or (Pos('hass', S) > 0) then Exit('smarthome');
  if (Pos('web', S) > 0) or (Pos('browser', S) > 0) or (Pos('internet', S) > 0) or (Pos('pwa', S) > 0) then Exit('web');
  if (Pos('tool', S) > 0) or (Pos('util', S) > 0) or (Pos('sistem', S) > 0) or (Pos('system', S) > 0) then Exit('tools');
  if (Pos('social', S) > 0) or (Pos('chat', S) > 0) or (Pos('discord', S) > 0) or (Pos('sozial', S) > 0) then Exit('social');
  if (Pos('game', S) > 0) or (Pos('gioch', S) > 0) or (Pos('jeux', S) > 0) or (Pos('spiel', S) > 0) or (Pos('juego', S) > 0) or (Pos('jogo', S) > 0) or (Pos('steam', S) > 0) then Exit('games');
  if (Pos('stream', S) > 0) or (Pos('tv', S) > 0) or (Pos('video', S) > 0) or (Pos('live', S) > 0) or (Pos('media', S) > 0) then Exit('streaming');
  if (Pos('app', S) > 0) or (Pos('soft', S) > 0) or (Pos('program', S) > 0) then Exit('apps');
  Result := 'folder';
end;

function GetCategoryIconIndex(const AIconId: string): Integer;
var
  Clean: string;
  I: Integer;
begin
  Clean := LowerCase(Trim(AIconId));
  for I := 0 to CATEGORY_ICON_COUNT - 1 do
    if CATEGORY_ICON_PRESETS[I].Id = Clean then
      Exit(I);
  Result := CATEGORY_ICON_COUNT - 1; // 'folder'
end;

function GetCategoryIconLabel(const AIconId: string): string;
var
  Idx: Integer;
  Key, Translated: string;
begin
  Idx := GetCategoryIconIndex(AIconId);
  Key := CATEGORY_ICON_PRESETS[Idx].LabelKey;
  Translated := I18n.T(Key);
  if (Translated = '') or (Translated = Key) then
    Result := CATEGORY_ICON_PRESETS[Idx].DefaultLabel
  else
    Result := Translated;
end;

function CycleCategoryIconId(const Current: string; Delta: Integer = 1): string;
var
  Idx: Integer;
begin
  Idx := GetCategoryIconIndex(Current);
  Idx := ((Idx + Delta) mod CATEGORY_ICON_COUNT + CATEGORY_ICON_COUNT) mod CATEGORY_ICON_COUNT;
  Result := CATEGORY_ICON_PRESETS[Idx].Id;
end;

function GetKillBrowserSignalFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_kill_browser.sig';
end;

function GetVirtualKeyboardSignalFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_vk.sig';
end;

function GetQuickPanelSignalFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_quickpanel.sig';
end;

function GetActivateSignalFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'telebento_activate.sig';
end;

{$IFDEF WINDOWS}
const
  WIN_CSIDL_APPDATA_CREATE = $801A; // CSIDL_APPDATA ($001A) or CSIDL_FLAG_CREATE ($8000)
  WIN_MOVEFILE_REPLACE_EXISTING = $00000001;
  WIN_MOVEFILE_WRITE_THROUGH = $00000008;

function WinSHGetFolderPathW(hwndOwner: THandle; nFolder: LongInt; hToken: THandle;
  dwFlags: LongWord; pszPath: PWideChar): LongInt; stdcall; external 'shell32.dll' name 'SHGetFolderPathW';
function WinMoveFileExW(lpExistingFileName, lpNewFileName: PWideChar;
  dwFlags: LongWord): LongBool; stdcall; external 'kernel32.dll' name 'MoveFileExW';
{$ENDIF}

function GetUserDataDir: string;
var
  BaseDir: string;
{$IFDEF WINDOWS}
  WBuf: array[0..519] of WideChar;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  BaseDir := '';
  FillChar(WBuf, SizeOf(WBuf), 0);
  if WinSHGetFolderPathW(0, WIN_CSIDL_APPDATA_CREATE, 0, 0, @WBuf[0]) = 0 then
    BaseDir := Trim(UTF8Encode(WideString(PWideChar(@WBuf[0]))));
  if BaseDir = '' then
    BaseDir := Trim(SysUtils.GetEnvironmentVariable('APPDATA'));
  if BaseDir <> '' then
    Result := IncludeTrailingPathDelimiter(BaseDir) + 'TeleBento' + PathDelim
  else
    Result := IncludeTrailingPathDelimiter(GetAppConfigDir(False));
  {$ELSE}
  BaseDir := Trim(SysUtils.GetEnvironmentVariable('XDG_CONFIG_HOME'));
  if BaseDir = '' then
    BaseDir := IncludeTrailingPathDelimiter(GetUserDir) + '.config';
  Result := IncludeTrailingPathDelimiter(BaseDir) + 'TeleBento' + PathDelim;
  {$ENDIF}
end;

function NormalizeRelPath(const RelPath: string): string;
begin
  Result := Trim(RelPath);
  {$IFDEF WINDOWS}
  Result := StringReplace(Result, '/', PathDelim, [rfReplaceAll]);
  {$ELSE}
  Result := StringReplace(Result, '\', PathDelim, [rfReplaceAll]);
  {$ENDIF}
  while (Length(Result) > 0) and (Result[1] = PathDelim) do
    Delete(Result, 1, 1);
end;

function FindBundledResourcePath(const RelPath: string): string;
var
  Clean, ExeDir, ShareDir, CurDir, Cand: string;
begin
  Result := '';
  Clean := NormalizeRelPath(RelPath);
  if Clean = '' then Exit;

  ExeDir := ExtractFilePath(ParamStr(0));
  // 1. Installed app directory (Windows Inno Setup {app} or portable layout)
  Cand := ExeDir + Clean;
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);

  // 2. Development layout (binary compiled into bin/ or bin/<target>/, resources in repo root)
  Cand := ExpandFileName(ExeDir + '..' + PathDelim + Clean);
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);
  Cand := ExpandFileName(ExeDir + '..' + PathDelim + '..' + PathDelim + Clean);
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);

  // 3. Current working directory fallback
  CurDir := IncludeTrailingPathDelimiter(GetCurrentDir);
  Cand := CurDir + Clean;
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);

  // 4. Linux AppImage layout (usr/bin/../share/telebento/)
  ShareDir := ExpandFileName(ExeDir + '..' + PathDelim + 'share' + PathDelim + 'telebento' + PathDelim);
  Cand := IncludeTrailingPathDelimiter(ShareDir) + Clean;
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);

  // 5. Linux system package layout (.deb, .rpm, Arch PKGBUILD)
  {$IFNDEF WINDOWS}
  Cand := '/usr/share/telebento/' + Clean;
  if FileExists(Cand) or DirectoryExists(Cand) then Exit(Cand);
  {$ENDIF}
end;

function ResolveAssetPath(const RelOrAbsPath: string): string;
var
  Clean, UserCandidate: string;
begin
  Result := '';
  Clean := Trim(RelOrAbsPath);
  if Clean = '' then Exit;

  {$IFDEF WINDOWS}
  Clean := StringReplace(Clean, '/', PathDelim, [rfReplaceAll]);
  {$ELSE}
  if (Length(Clean) >= 2) and (Clean[1] = '~') and (Clean[2] = '/') then
    Clean := IncludeTrailingPathDelimiter(GetUserDir) + Copy(Clean, 3, Length(Clean));
  {$ENDIF}

  if FileExists(Clean) then Exit(Clean);

  // Prefer per-user data directory first (%APPDATA%\TeleBento or ~/.config/TeleBento)
  UserCandidate := GetUserDataDir + NormalizeRelPath(Clean);
  if FileExists(UserCandidate) then Exit(UserCandidate);

  // Fallback to bundled read-only application assets
  Result := FindBundledResourcePath(Clean);
end;

function CopySingleFileSimple(const SrcFile, DstFile: string): Boolean;
var
  Src, Dst: TFileStream;
  DstDir: string;
begin
  Result := False;
  if not FileExists(SrcFile) then Exit;
  try
    DstDir := ExcludeTrailingPathDelimiter(ExtractFileDir(DstFile));
    if DstDir <> '' then ForceDirectories(DstDir);
    Src := TFileStream.Create(SrcFile, fmOpenRead or fmShareDenyNone);
    try
      Dst := TFileStream.Create(DstFile, fmCreate);
      try
        if Src.Size > 0 then
          Dst.CopyFrom(Src, Src.Size);
        Result := True;
      finally
        Dst.Free;
      end;
    finally
      Src.Free;
    end;
  except
    Result := False;
  end;
end;

procedure CopyDirMissingFiles(const SrcDir, DstDir: string);
var
  SR: TSearchRec;
  SrcPath, DstPath: string;
begin
  if (SrcDir = '') or (not DirectoryExists(SrcDir)) then Exit;
  ForceDirectories(ExcludeTrailingPathDelimiter(DstDir));
  if FindFirst(IncludeTrailingPathDelimiter(SrcDir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      SrcPath := IncludeTrailingPathDelimiter(SrcDir) + SR.Name;
      DstPath := IncludeTrailingPathDelimiter(DstDir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        CopyDirMissingFiles(SrcPath, DstPath)
      else if not FileExists(DstPath) then
        CopySingleFileSimple(SrcPath, DstPath);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function CopyFileToUserAssets(const SrcFile, SubFolder: string): string;
var
  UserDir, CleanSrc, Ext, BaseName, SafeName, TargetDir, TargetPath, RelPrefix: string;
  I: Integer;
begin
  Result := Trim(SrcFile);
  CleanSrc := Result;
  if (CleanSrc = '') or (not FileExists(CleanSrc)) then Exit;

  UserDir := GetUserDataDir;
  if Pos(LowerCase(UserDir), LowerCase(CleanSrc)) = 1 then
  begin
    Result := Copy(CleanSrc, Length(UserDir) + 1, Length(CleanSrc));
    Result := StringReplace(Result, '\', '/', [rfReplaceAll]);
    Exit;
  end;

  Ext := LowerCase(ExtractFileExt(CleanSrc));
  BaseName := ChangeFileExt(ExtractFileName(CleanSrc), '');
  SafeName := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      SafeName := SafeName + BaseName[I]
    else if BaseName[I] = ' ' then
      SafeName := SafeName + '_';
  if SafeName = '' then SafeName := 'asset_' + IntToStr(GetTickCount64);

  if Trim(SubFolder) <> '' then
  begin
    TargetDir := UserDir + 'assets' + PathDelim + Trim(SubFolder) + PathDelim;
    RelPrefix := 'assets/' + Trim(SubFolder) + '/';
  end
  else
  begin
    TargetDir := UserDir + 'assets' + PathDelim;
    RelPrefix := 'assets/';
  end;

  ForceDirectories(ExcludeTrailingPathDelimiter(TargetDir));
  TargetPath := TargetDir + SafeName + Ext;
  if FileExists(TargetPath) and (LowerCase(TargetPath) <> LowerCase(CleanSrc)) then
    TargetPath := TargetDir + SafeName + '_' + IntToStr(GetTickCount64 mod 100000) + Ext;

  if CopySingleFileSimple(CleanSrc, TargetPath) then
    Result := RelPrefix + ExtractFileName(TargetPath);
end;

procedure DeleteDirRecursive(const DirPath: string);
var
  SR: TSearchRec;
  CleanDir, EntryPath: string;
begin
  CleanDir := ExcludeTrailingPathDelimiter(DirPath);
  if (CleanDir = '') or (not DirectoryExists(CleanDir)) then Exit;
  if FindFirst(CleanDir + PathDelim + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      EntryPath := CleanDir + PathDelim + SR.Name;
      if ((SR.Attr and faDirectory) <> 0) and ((SR.Attr and faSymLink) = 0) then
        DeleteDirRecursive(EntryPath)
      else
        SysUtils.DeleteFile(EntryPath);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  RemoveDir(CleanDir);
end;

function ReplaceFileAtomicSimple(const SrcFile, DstFile: string): Boolean;
var
  TmpDst: string;
{$IFDEF WINDOWS}
  WSrc, WDst: WideString;
{$ENDIF}
begin
  Result := False;
  if not FileExists(SrcFile) then Exit;
  if not FileExists(DstFile) then
  begin
    if SysUtils.RenameFile(SrcFile, DstFile) then Exit(True);
    if CopySingleFileSimple(SrcFile, DstFile) then
    begin
      SysUtils.DeleteFile(SrcFile);
      Exit(True);
    end;
    Exit(False);
  end;

  TmpDst := DstFile + '.migtmp';
  if FileExists(TmpDst) then SysUtils.DeleteFile(TmpDst);
  if not CopySingleFileSimple(SrcFile, TmpDst) then Exit(False);

  {$IFDEF WINDOWS}
  WSrc := UTF8Decode(TmpDst);
  WDst := UTF8Decode(DstFile);
  if WinMoveFileExW(PWideChar(WSrc), PWideChar(WDst), WIN_MOVEFILE_REPLACE_EXISTING) then
  begin
    SysUtils.DeleteFile(SrcFile);
    Exit(True);
  end;
  SysUtils.DeleteFile(DstFile);
  if SysUtils.RenameFile(TmpDst, DstFile) then
  begin
    SysUtils.DeleteFile(SrcFile);
    Exit(True);
  end;
  {$ELSE}
  if SysUtils.RenameFile(TmpDst, DstFile) then
  begin
    SysUtils.DeleteFile(SrcFile);
    Exit(True);
  end;
  {$ENDIF}
  SysUtils.DeleteFile(TmpDst);
end;

procedure RewriteLegacyPathsInJsonFile(const JsonFile, LegacyDir, NewDir: string);
var
  FS: TFileStream;
  Raw, Updated, OldFwd, NewFwd, OldJsonEsc, NewJsonEsc: string;
begin
  if not FileExists(JsonFile) then Exit;
  try
    FS := TFileStream.Create(JsonFile, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Raw, FS.Size);
      if FS.Size > 0 then
        FS.ReadBuffer(Raw[1], FS.Size);
    finally
      FS.Free;
    end;
    if Raw = '' then Exit;

    Updated := Raw;
    OldFwd := StringReplace(LegacyDir, '\', '/', [rfReplaceAll]);
    NewFwd := StringReplace(NewDir, '\', '/', [rfReplaceAll]);
    Updated := StringReplace(Updated, OldFwd, NewFwd, [rfReplaceAll]);
    {$IFDEF WINDOWS}
    OldJsonEsc := StringReplace(LegacyDir, '\', '\\', [rfReplaceAll]);
    NewJsonEsc := StringReplace(NewDir, '\', '\\', [rfReplaceAll]);
    Updated := StringReplace(Updated, OldJsonEsc, NewJsonEsc, [rfReplaceAll]);
    {$ELSE}
    OldJsonEsc := '';
    NewJsonEsc := '';
    {$ENDIF}

    if Updated <> Raw then
    begin
      FS := TFileStream.Create(JsonFile, fmCreate);
      try
        FS.WriteBuffer(Updated[1], Length(Updated));
      finally
        FS.Free;
      end;
    end;
  except
    // Non-fatal: keep migrated JSON intact if path rewrite fails
  end;
end;

procedure MigrateLegacyPlayOnTVConfig(const UserDir: string);
var
  ParentDir, LegacyDir, LegacyNoSlash: string;
  AllOk, HasLegacyCfg: Boolean;

  function ShouldSkipLegacyRelPath(const RelPath: string): Boolean;
  var
    LowRel: string;
  begin
    LowRel := LowerCase(StringReplace(RelPath, '\', '/', [rfReplaceAll]));
    Result := (LowRel = 'playontv.lock') or
              (LowRel = 'telebento.lock') or
              (LowRel = 'playontv.log') or
              (LowRel = 'playontv.log.1') or
              (LowRel = 'assets/companion/index.html');
  end;

  procedure MoveOrCopyTreeOverwrite(const SrcDir, DstDir, RelPrefix: string);
  var
    SR: TSearchRec;
    SrcEntry, DstEntry, RelEntry: string;
  begin
    ForceDirectories(ExcludeTrailingPathDelimiter(DstDir));
    if FindFirst(IncludeTrailingPathDelimiter(SrcDir) + '*', faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        SrcEntry := IncludeTrailingPathDelimiter(SrcDir) + SR.Name;
        DstEntry := IncludeTrailingPathDelimiter(DstDir) + SR.Name;
        if RelPrefix = '' then RelEntry := SR.Name
        else RelEntry := RelPrefix + '/' + SR.Name;

        if ShouldSkipLegacyRelPath(RelEntry) then
          Continue;

        if (SR.Attr and faSymLink) <> 0 then
        begin
          // Move symlinks directly (handles Chromium SingletonLock/SingletonSocket dangling symlinks)
          if FileExists(DstEntry) then SysUtils.DeleteFile(DstEntry);
          SysUtils.RenameFile(SrcEntry, DstEntry);
          Continue;
        end;

        if (SR.Attr and faDirectory) <> 0 then
        begin
          // Fast O(1) directory move when target subdir doesn't exist yet (ideal for large pwa_profiles/)
          if (LowerCase(RelEntry) <> 'assets') and
             (LowerCase(RelEntry) <> 'assets/companion') and
             (not DirectoryExists(DstEntry)) then
          begin
            if SysUtils.RenameFile(SrcEntry, DstEntry) then
              Continue;
          end;
          MoveOrCopyTreeOverwrite(SrcEntry, DstEntry, RelEntry);
        end
        else
        begin
          if not ReplaceFileAtomicSimple(SrcEntry, DstEntry) then
            AllOk := False;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

begin
  ParentDir := ExtractFileDir(ExcludeTrailingPathDelimiter(UserDir));
  if ParentDir = '' then Exit;

  LegacyDir := IncludeTrailingPathDelimiter(ParentDir) + 'PlayOnTV' + PathDelim;
  {$IFNDEF WINDOWS}
  if not DirectoryExists(ExcludeTrailingPathDelimiter(LegacyDir)) then
    LegacyDir := IncludeTrailingPathDelimiter(ParentDir) + 'playontv' + PathDelim;
  {$ENDIF}
  LegacyNoSlash := ExcludeTrailingPathDelimiter(LegacyDir);
  if (not DirectoryExists(LegacyNoSlash)) or (LowerCase(LegacyNoSlash) = LowerCase(ExcludeTrailingPathDelimiter(UserDir))) then
    Exit;

  HasLegacyCfg := FileExists(LegacyDir + 'launcher_config.json') or
                  FileExists(LegacyDir + 'launcher_config.json.bak');
  if not HasLegacyCfg then Exit;

  AllOk := True;
  MoveOrCopyTreeOverwrite(LegacyDir, UserDir, '');

  // Update any absolute paths inside the migrated config that pointed into the old PlayOnTV folder
  RewriteLegacyPathsInJsonFile(UserDir + 'launcher_config.json', LegacyDir, UserDir);
  RewriteLegacyPathsInJsonFile(UserDir + 'launcher_config.json.bak', LegacyDir, UserDir);

  // Only remove the legacy folder after confirming the migrated config exists and is readable
  if AllOk and (FileExists(UserDir + 'launcher_config.json') or FileExists(UserDir + 'launcher_config.json.bak')) then
  begin
    DeleteDirRecursive(LegacyDir);
    LogDiag('INFO', 'Migrated legacy PlayOnTV config from ' + LegacyNoSlash + ' to ' +
      ExcludeTrailingPathDelimiter(UserDir) + ' and removed old directory.');
  end
  else
    LogDiag('WARN', 'Partial migration from ' + LegacyNoSlash + '; kept legacy folder for safety.');
end;

function EnsureUserDataInitialized: string;
var
  UserDir, BundledAssets, TemplateCfg: string;
begin
  UserDir := GetUserDataDir;
  ForceDirectories(ExcludeTrailingPathDelimiter(UserDir));

  // Automatically migrate legacy PlayOnTV config, artwork, and PWA profiles on first TeleBento run
  // (overwriting any default TeleBento template config) and remove the old PlayOnTV folder once verified.
  MigrateLegacyPlayOnTVConfig(UserDir);

  ForceDirectories(UserDir + 'assets');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'pwa_icons');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'custom_icons');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'covers');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'cover_gallery');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'wallpapers');
  ForceDirectories(UserDir + 'assets' + PathDelim + 'companion');

  // Seed missing bundled assets (wallpapers, icons) into user data folder
  BundledAssets := FindBundledResourcePath('assets');
  if (BundledAssets <> '') and DirectoryExists(BundledAssets) then
    CopyDirMissingFiles(BundledAssets, UserDir + 'assets');

  Result := UserDir + 'launcher_config.json';
  // On first launch (when neither primary config nor .bak backup exists), copy template
  // launcher_config.json from install/project directory into %APPDATA%/TeleBento (or ~/.config/TeleBento)
  if (not FileExists(Result)) and (not FileExists(Result + '.bak')) then
  begin
    TemplateCfg := FindBundledResourcePath('launcher_config.json');
    if (TemplateCfg <> '') and FileExists(TemplateCfg) then
      CopySingleFileSimple(TemplateCfg, Result);
  end;
end;

function HexToColorDef(const HexStr: string; DefaultColor: TColor): TColor;
var
  S: string;
  R, G, B: Byte;
begin
  Result := DefaultColor;
  S := Trim(HexStr);
  if (Length(S) = 7) and (S[1] = '#') then
  begin
    try
      R := StrToInt('$' + Copy(S, 2, 2));
      G := StrToInt('$' + Copy(S, 4, 2));
      B := StrToInt('$' + Copy(S, 6, 2));
      Result := RGBToColor(R, G, B);
    except
      Result := DefaultColor;
    end;
  end;
end;

function KindToStr(AKind: TLauncherItemKind): string;
begin
  case AKind of
    likPWA: Result := 'pwa';
    likSubmenu: Result := 'submenu';
    likLiveTV: Result := 'livetv';
    else Result := 'native';
  end;
end;

function PolicyToStr(APolicy: TInputPolicy): string;
begin
  case APolicy of
    ipPWA: Result := 'pwa';
    else Result := 'suspend';
  end;
end;

function ParseKind(const S: string): TLauncherItemKind;
begin
  if LowerCase(S) = 'pwa' then Result := likPWA
  else if LowerCase(S) = 'submenu' then Result := likSubmenu
  else if LowerCase(S) = 'livetv' then Result := likLiveTV
  else Result := likNative;
end;

function ParsePolicy(const S: string): TInputPolicy;
var
  LowS: string;
begin
  LowS := LowerCase(Trim(S));
  if (LowS = 'pwa') or (LowS = 'antimicrox') then Result := ipPWA
  else Result := ipSuspendInput;
end;

function ItemToJSON(Item: TLauncherItem): TJSONObject;
var
  ChildArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  if not Assigned(Item) then Exit;
  Result.Add('id', Item.ID);
  Result.Add('title', Item.Title);
  Result.Add('subtitle', Item.Subtitle);
  Result.Add('kind', KindToStr(Item.Kind));
  Result.Add('command', Item.Command);
  Result.Add('args', Item.Args);
  Result.Add('pwaUrl', Item.PwaURL);
  Result.Add('pwaBrowser', Item.PwaBrowser);
  Result.Add('pwaIsolatedProfile', Item.PwaIsolatedProfile);
  if Trim(Item.PwaUserAgent) <> '' then
    Result.Add('pwaUserAgent', SanitizePwaUserAgent(Item.PwaUserAgent));
  if (Trim(Item.PwaControlProfile) <> '') and (LowerCase(Trim(Item.PwaControlProfile)) <> 'auto') then
    Result.Add('pwaControlProfile', NormalizePwaControlProfile(Item.PwaControlProfile));
  Result.Add('tileSize', Item.TileSize);
  Result.Add('coverPath', Item.CoverPath);
  Result.Add('iconPath', Item.IconPath);
  Result.Add('accentColor', Item.AccentColorHex);
  Result.Add('inputPolicy', PolicyToStr(Item.InputPolicy));
  Result.Add('isFavorite', Item.IsFavorite);
  Result.Add('lastLaunchedUnix', Item.LastLaunchedUnix);
  if (Item.PicBrightness <> 0) or (Item.PicContrast <> 0) or (Abs(Item.PicColorTemp - 6500) >= 50) then
  begin
    Result.Add('picBrightness', Item.PicBrightness);
    Result.Add('picContrast', Item.PicContrast);
    Result.Add('picColorTemp', Item.PicColorTemp);
  end;

  ChildArr := TJSONArray.Create;
  for I := 0 to High(Item.Children) do
    if Assigned(Item.Children[I]) then
      ChildArr.Add(ItemToJSON(Item.Children[I]));
  Result.Add('children', ChildArr);
end;

function ItemFromJSON(Obj: TJSONObject): TLauncherItem;
var
  ChildNode: TJSONData;
  Arr: TJSONArray;
  I, ValidCnt: Integer;
begin
  Result := TLauncherItem.Create;
  if not Assigned(Obj) then Exit;
  Result.ID := Obj.Get('id', '');
  Result.Title := Obj.Get('title', 'App');
  Result.Subtitle := Obj.Get('subtitle', '');
  Result.Kind := ParseKind(Obj.Get('kind', 'native'));
  Result.Command := Obj.Get('command', '');
  Result.Args := Obj.Get('args', '');
  Result.PwaURL := Obj.Get('pwaUrl', '');
  Result.PwaBrowser := Obj.Get('pwaBrowser', 'chromium');
  Result.PwaIsolatedProfile := Obj.Get('pwaIsolatedProfile', True);
  Result.PwaUserAgent := SanitizePwaUserAgent(Obj.Get('pwaUserAgent', ''));
  Result.PwaControlProfile := NormalizePwaControlProfile(Obj.Get('pwaControlProfile', 'auto'));
  Result.TileSize := NormalizeTileSize(Obj.Get('tileSize', '1x1'));
  Result.CoverPath := Obj.Get('coverPath', '');
  Result.IconPath := Obj.Get('iconPath', '');
  Result.AccentColorHex := Obj.Get('accentColor', '#38bdf8');
  Result.InputPolicy := ParsePolicy(Obj.Get('inputPolicy', 'suspend'));
  Result.IsFavorite := Obj.Get('isFavorite', False);
  Result.LastLaunchedUnix := Obj.Get('lastLaunchedUnix', Int64(0));
  Result.PicBrightness := Obj.Get('picBrightness', 0);
  if Result.PicBrightness < -50 then Result.PicBrightness := -50
  else if Result.PicBrightness > 50 then Result.PicBrightness := 50;
  Result.PicContrast := Obj.Get('picContrast', 0);
  if Result.PicContrast < -50 then Result.PicContrast := -50
  else if Result.PicContrast > 50 then Result.PicContrast := 50;
  Result.PicColorTemp := Obj.Get('picColorTemp', 6500);
  if Result.PicColorTemp < 3500 then Result.PicColorTemp := 3500
  else if Result.PicColorTemp > 9500 then Result.PicColorTemp := 9500;

  // Use safe type checks instead of "as" casts so hand-edited/corrupt JSON never raises EInvalidCast
  ChildNode := Obj.Find('children');
  if ChildNode is TJSONArray then
  begin
    Arr := TJSONArray(ChildNode);
    SetLength(Result.Children, Arr.Count);
    ValidCnt := 0;
    for I := 0 to Arr.Count - 1 do
    begin
      if Arr.Items[I] is TJSONObject then
      begin
        Result.Children[ValidCnt] := ItemFromJSON(TJSONObject(Arr.Items[I]));
        Inc(ValidCnt);
      end;
    end;
    SetLength(Result.Children, ValidCnt);
  end;
end;

constructor TLauncherItem.Create;
begin
  inherited Create;
  AccentColorHex := '#38bdf8';
  TileSize := '1x1';
  CoverPath := '';
  PwaBrowser := 'chromium';
  PwaIsolatedProfile := True;
  PwaUserAgent := '';
  PwaControlProfile := 'auto';
  InputPolicy := ipSuspendInput;
  IsFavorite := False;
  LastLaunchedUnix := 0;
  PicBrightness := 0;
  PicContrast := 0;
  PicColorTemp := 6500;
  CachedBitmap := nil;
  CachedIconPath := '';
  CachedIconSize := 0;
  IconLoadTried := False;
  CachedCoverBitmap := nil;
  CachedCoverPath := '';
  CachedCoverW := 0;
  CachedCoverH := 0;
  CoverLoadTried := False;
end;

destructor TLauncherItem.Destroy;
var
  I: Integer;
begin
  FreeAndNil(CachedBitmap);
  FreeAndNil(CachedCoverBitmap);
  for I := 0 to High(Children) do
    Children[I].Free;
  inherited Destroy;
end;

procedure TLauncherItem.InvalidateCachedIcon;
begin
  FreeAndNil(CachedBitmap);
  CachedIconPath := '';
  CachedIconSize := 0;
  IconLoadTried := False;
  InvalidateCachedCover;
end;

procedure TLauncherItem.InvalidateCachedCover;
begin
  FreeAndNil(CachedCoverBitmap);
  CachedCoverPath := '';
  CachedCoverW := 0;
  CachedCoverH := 0;
  CoverLoadTried := False;
end;

procedure TLauncherItem.AddChild(Child: TLauncherItem);
begin
  SetLength(Children, Length(Children) + 1);
  Children[High(Children)] := Child;
end;

procedure TLauncherItem.RemoveChild(Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index > High(Children)) then Exit;
  Children[Index].Free;
  for I := Index to High(Children) - 1 do
    Children[I] := Children[I + 1];
  SetLength(Children, Length(Children) - 1);
end;

procedure TLauncherItem.MoveChild(FromIdx, ToIdx: Integer);
var
  Tmp: TLauncherItem;
  I: Integer;
begin
  if (FromIdx < 0) or (FromIdx > High(Children)) or
     (ToIdx < 0) or (ToIdx > High(Children)) or (FromIdx = ToIdx) then Exit;
  Tmp := Children[FromIdx];
  if FromIdx < ToIdx then
    for I := FromIdx to ToIdx - 1 do
      Children[I] := Children[I + 1]
  else
    for I := FromIdx downto ToIdx + 1 do
      Children[I] := Children[I - 1];
  Children[ToIdx] := Tmp;
end;

destructor TLauncherTab.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    Items[I].Free;
  inherited Destroy;
end;

procedure TLauncherTab.AddItem(Item: TLauncherItem);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

procedure TLauncherTab.RemoveItem(Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index > High(Items)) then Exit;
  Items[Index].Free;
  for I := Index to High(Items) - 1 do
    Items[I] := Items[I + 1];
  SetLength(Items, Length(Items) - 1);
end;

function TLauncherTab.ExtractItem(Index: Integer): TLauncherItem;
var
  I: Integer;
begin
  Result := nil;
  if (Index < 0) or (Index > High(Items)) then Exit;
  Result := Items[Index];
  for I := Index to High(Items) - 1 do
    Items[I] := Items[I + 1];
  SetLength(Items, Length(Items) - 1);
end;

procedure TLauncherTab.MoveItem(FromIdx, ToIdx: Integer);
var
  Tmp: TLauncherItem;
  I: Integer;
begin
  if (FromIdx < 0) or (FromIdx > High(Items)) or
     (ToIdx < 0) or (ToIdx > High(Items)) or (FromIdx = ToIdx) then Exit;
  Tmp := Items[FromIdx];
  if FromIdx < ToIdx then
    for I := FromIdx to ToIdx - 1 do
      Items[I] := Items[I + 1]
  else
    for I := FromIdx downto ToIdx + 1 do
      Items[I] := Items[I - 1];
  Items[ToIdx] := Tmp;
end;

function TLauncherTab.DisplayLabel: string;
var
  CleanID, CleanLbl: string;
begin
  CleanID := LowerCase(Trim(ID));
  CleanLbl := LowerCase(Trim(LabelText));

  // Translate the 4 standard categories dynamically based on the active UI language
  // unless the user renamed the category to a custom label.
  if (CleanID = 'tab-streaming') and
     ((CleanLbl = '') or (CleanLbl = 'streaming')) then
    Exit(I18n.T('tabs.streaming'));

  if ((CleanID = 'tab-games') or (CleanID = 'tab-giochi')) and
     ((CleanLbl = '') or (CleanLbl = 'games') or (CleanLbl = 'giochi') or
      (CleanLbl = 'jeux') or (CleanLbl = 'spiele') or (CleanLbl = 'juegos') or
      (CleanLbl = 'jogos')) then
    Exit(I18n.T('tabs.games'));

  if ((CleanID = 'tab-apps') or (CleanID = 'tab-app')) and
     ((CleanLbl = '') or (CleanLbl = 'apps') or (CleanLbl = 'app') or
      (CleanLbl = 'applications') or (CleanLbl = 'aplicações') or
      (CleanLbl = 'aplicacoes')) then
    Exit(I18n.T('tabs.apps'));

  if (CleanID = 'tab-social') and
     ((CleanLbl = '') or (CleanLbl = 'social') or (CleanLbl = 'soziales')) then
    Exit(I18n.T('tabs.social'));

  // Also dynamically localize default categories created by older EnsureDefaults (tab_*)
  if Copy(CleanID, 1, 4) = 'tab_' then
  begin
    if CleanLbl = 'streaming' then Exit(I18n.T('tabs.streaming'));
    if (CleanLbl = 'games') or (CleanLbl = 'giochi') or (CleanLbl = 'jeux') or
       (CleanLbl = 'spiele') or (CleanLbl = 'juegos') or (CleanLbl = 'jogos') then
      Exit(I18n.T('tabs.games'));
    if (CleanLbl = 'apps') or (CleanLbl = 'app') or (CleanLbl = 'applications') or
       (CleanLbl = 'aplicações') or (CleanLbl = 'aplicacoes') then
      Exit(I18n.T('tabs.apps'));
    if (CleanLbl = 'social') or (CleanLbl = 'soziales') then
      Exit(I18n.T('tabs.social'));
  end;

  Result := LabelText;
end;

function TLauncherTab.ResolvedIconId: string;
var
  CleanID: string;
begin
  if IsValidCategoryIconId(IconId) then
    Exit(LowerCase(Trim(IconId)));
  CleanID := LowerCase(Trim(ID));
  if CleanID = 'tab-streaming' then Exit('streaming');
  if (CleanID = 'tab-games') or (CleanID = 'tab-giochi') then Exit('games');
  if (CleanID = 'tab-apps') or (CleanID = 'tab-app') then Exit('apps');
  if CleanID = 'tab-social' then Exit('social');
  Result := InferCategoryIconFromLabel(LabelText);
end;

constructor TLauncherConfig.Create;
begin
  inherited Create;
  Settings.Language := 'auto';
  Settings.BackdropDimPercent := 48;
  Settings.AccentColorHex := '#38bdf8';
  Settings.ClockFormat24h := True;
  Settings.DefaultPwaBrowser := 'chromium';
  Settings.HomeButtonAction := 'close';
  Settings.AutoSuspendOnFocusLoss := True;
  Settings.StartOnBoot := False;
  Settings.TileScale := 'medium';
  Settings.TileRoundedCorners := True;
  Settings.ShowFavoritesRecentTab := True;
  Settings.LayoutMode := 'bento';
  Settings.SideRailCompact := False;
  Settings.TargetMonitorIndex := -1;
  Settings.ShowHeaderStatus := True;
  Settings.PreventScreenSleep := True;
  Settings.IdleDimMinutes := 5;
  Settings.IdleDimPercent := 80;
  Settings.SuspendOnDisplayOff := False;
  Settings.SuspendDisplayOutput := '';
  Settings.SuspendDisplayDelaySec := 10;
  Settings.UiSoundsEnabled := True;
  Settings.AutoCheckUpdates := True;
  Settings.SkippedUpdateVersion := '';
  Settings.WebCompanionEnabled := False;
  Settings.WebCompanionPort := 8765;
  Settings.WebCompanionPassword := '';
  Settings.IptvCountry := 'auto';
  Settings.IptvProvider := 'freetv';
  Settings.IptvIncludeFast := True;
  Settings.IptvCustomPlaylist := '';
  Settings.IptvCustomEpgUrl := '';
  Settings.IptvLastChannelId := '';
  SetLength(Settings.IptvFavoriteIds, 0);
  Settings.IptvBrightness := 0;
  Settings.IptvContrast := 0;
  Settings.IptvColorTemp := 6500;
end;

function TLauncherConfig.IsIptvFavorite(const AChanId: string): Boolean;
var
  Clean: string;
  I: Integer;
begin
  Result := False;
  Clean := LowerCase(Trim(AChanId));
  if Clean = '' then Exit;
  for I := 0 to High(Settings.IptvFavoriteIds) do
    if LowerCase(Trim(Settings.IptvFavoriteIds[I])) = Clean then
      Exit(True);
end;

function TLauncherConfig.ToggleIptvFavorite(const AChanId: string): Boolean;
var
  Clean: string;
  I, J, N: Integer;
begin
  Result := False;
  Clean := LowerCase(Trim(AChanId));
  if Clean = '' then Exit;
  for I := 0 to High(Settings.IptvFavoriteIds) do
    if LowerCase(Trim(Settings.IptvFavoriteIds[I])) = Clean then
    begin
      for J := I to High(Settings.IptvFavoriteIds) - 1 do
        Settings.IptvFavoriteIds[J] := Settings.IptvFavoriteIds[J + 1];
      SetLength(Settings.IptvFavoriteIds, Length(Settings.IptvFavoriteIds) - 1);
      Exit(False); // removed
    end;
  N := Length(Settings.IptvFavoriteIds);
  SetLength(Settings.IptvFavoriteIds, N + 1);
  Settings.IptvFavoriteIds[N] := Clean;
  Result := True; // added
end;

destructor TLauncherConfig.Destroy;
begin
  Clear;
  inherited Destroy;
end;

procedure TLauncherConfig.Clear;
var
  I: Integer;
begin
  for I := 0 to High(Tabs) do
    Tabs[I].Free;
  SetLength(Tabs, 0);
end;

function TLauncherConfig.AddTab(const ALabel: string): TLauncherTab;
begin
  Result := TLauncherTab.Create;
  Result.ID := 'tab_' + IntToStr(GetTickCount64) + '_' + IntToStr(Length(Tabs));
  Result.LabelText := ALabel;
  Result.IconId := InferCategoryIconFromLabel(ALabel);
  SetLength(Tabs, Length(Tabs) + 1);
  Tabs[High(Tabs)] := Result;
end;

procedure TLauncherConfig.RemoveTab(Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index > High(Tabs)) or (Length(Tabs) <= 1) then Exit;
  Tabs[Index].Free;
  for I := Index to High(Tabs) - 1 do
    Tabs[I] := Tabs[I + 1];
  SetLength(Tabs, Length(Tabs) - 1);
end;

procedure TLauncherConfig.MoveTab(FromIdx, ToIdx: Integer);
var
  Tmp: TLauncherTab;
  I: Integer;
begin
  if (FromIdx < 0) or (FromIdx > High(Tabs)) or
     (ToIdx < 0) or (ToIdx > High(Tabs)) or (FromIdx = ToIdx) then Exit;
  Tmp := Tabs[FromIdx];
  if FromIdx < ToIdx then
    for I := FromIdx to ToIdx - 1 do
      Tabs[I] := Tabs[I + 1]
  else
    for I := FromIdx downto ToIdx + 1 do
      Tabs[I] := Tabs[I - 1];
  Tabs[ToIdx] := Tmp;
end;

procedure TLauncherConfig.EnsureDefaults;
var
  T: TLauncherTab;
begin
  if Settings.Language = '' then
    Settings.Language := 'auto';

  if (Settings.TileScale <> 'small') and (Settings.TileScale <> 'large') then
    Settings.TileScale := 'medium';

  Settings.LayoutMode := NormalizeLayoutMode(Settings.LayoutMode);

  if (Settings.IdleDimMinutes <> 0) and
     (Settings.IdleDimMinutes <> 1) and
     (Settings.IdleDimMinutes <> 2) and
     (Settings.IdleDimMinutes <> 3) and
     (Settings.IdleDimMinutes <> 5) and
     (Settings.IdleDimMinutes <> 10) and
     (Settings.IdleDimMinutes <> 15) then
    Settings.IdleDimMinutes := 5;

  if (Settings.IdleDimPercent < 40) or (Settings.IdleDimPercent > 95) then
    Settings.IdleDimPercent := 80;

  if (Settings.SuspendDisplayDelaySec <> 5) and
     (Settings.SuspendDisplayDelaySec <> 10) and
     (Settings.SuspendDisplayDelaySec <> 15) and
     (Settings.SuspendDisplayDelaySec <> 30) then
    Settings.SuspendDisplayDelaySec := 10;

  if (Settings.WebCompanionPort < 1024) or (Settings.WebCompanionPort > 65535) then
    Settings.WebCompanionPort := 8765;

  if Settings.WallpaperPath = '' then
    Settings.WallpaperPath := 'assets/gamepad-dark.jpg';

  if Length(Tabs) > 0 then Exit;

  T := AddTab('Streaming'); T.ID := 'tab-streaming'; T.IconId := 'streaming';
  T := AddTab('Games');     T.ID := 'tab-games';     T.IconId := 'games';
  T := AddTab('Apps');      T.ID := 'tab-apps';      T.IconId := 'apps';
  T := AddTab('Social');    T.ID := 'tab-social';    T.IconId := 'social';
end;

procedure TLauncherConfig.InvalidateAllCachedCovers;
  procedure InvalidateRecursive(Item: TLauncherItem);
  var
    K: Integer;
  begin
    if not Assigned(Item) then Exit;
    Item.InvalidateCachedCover;
    for K := 0 to High(Item.Children) do
      InvalidateRecursive(Item.Children[K]);
  end;
var
  I, J: Integer;
begin
  for I := 0 to High(Tabs) do
    if Assigned(Tabs[I]) then
      for J := 0 to High(Tabs[I].Items) do
        InvalidateRecursive(Tabs[I].Items[J]);
end;

function TLauncherConfig.LoadSingleFile(const AFileName: string): Boolean;
var
  SL: TStringList;
  RawText: string;
  Parsed, SetNode, TabsNode, ItemsNode: TJSONData;
  Root, SetObj, TabObj: TJSONObject;
  TabArr, ItemArr: TJSONArray;
  I, J, ValidTabs, ValidItems: Integer;
begin
  Result := False;
  if not FileExists(AFileName) then Exit;

  Clear;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(AFileName);
      RawText := SL.Text;
      // Strip UTF-8 BOM if present (common when config is edited on Windows)
      if (Length(RawText) >= 3) and (RawText[1] = #$EF) and (RawText[2] = #$BB) and (RawText[3] = #$BF) then
        Delete(RawText, 1, 3);
      Parsed := GetJSON(RawText);
      if not (Parsed is TJSONObject) then
      begin
        Parsed.Free;
        Exit;
      end;
      Root := TJSONObject(Parsed);
      try
        SetNode := Root.Find('settings');
        if SetNode is TJSONObject then
        begin
          SetObj := TJSONObject(SetNode);
          Settings.Language := SetObj.Get('language', 'auto');
          Settings.WallpaperPath := SetObj.Get('wallpaperPath', '');
          Settings.BackdropDimPercent := SetObj.Get('backdropDimPercent', 48);
          Settings.AccentColorHex := SetObj.Get('accentColor', '#38bdf8');
          Settings.ClockFormat24h := SetObj.Get('clockFormat24h', True);
          Settings.DefaultPwaBrowser := SetObj.Get('defaultPwaBrowser', 'chromium');
          Settings.HomeButtonAction := LowerCase(Trim(SetObj.Get('homeButtonAction', 'close')));
          if (Settings.HomeButtonAction <> 'close') and (Settings.HomeButtonAction <> 'return') then
            Settings.HomeButtonAction := 'close';
          Settings.AutoSuspendOnFocusLoss := SetObj.Get('autoSuspendInputOnFocusLoss', True);
          Settings.StartOnBoot := SetObj.Get('startOnBoot', False);
          Settings.TileScale := LowerCase(Trim(SetObj.Get('tileScale', 'medium')));
          if (Settings.TileScale <> 'small') and (Settings.TileScale <> 'large') then
            Settings.TileScale := 'medium';
          Settings.TileRoundedCorners := SetObj.Get('tileRoundedCorners', True);
          Settings.ShowFavoritesRecentTab := SetObj.Get('showFavoritesRecentTab', True);
          Settings.LayoutMode := NormalizeLayoutMode(SetObj.Get('layoutMode', 'bento'));
          Settings.SideRailCompact := SetObj.Get('sideRailCompact', False);
          Settings.TargetMonitorIndex := SetObj.Get('targetMonitorIndex', -1);
          Settings.ShowHeaderStatus := SetObj.Get('showHeaderStatus', True);
          Settings.PreventScreenSleep := SetObj.Get('preventScreenSleep', True);
          Settings.IdleDimMinutes := SetObj.Get('idleDimMinutes', 5);
          if (Settings.IdleDimMinutes <> 0) and
             (Settings.IdleDimMinutes <> 1) and
             (Settings.IdleDimMinutes <> 2) and
             (Settings.IdleDimMinutes <> 3) and
             (Settings.IdleDimMinutes <> 5) and
             (Settings.IdleDimMinutes <> 10) and
             (Settings.IdleDimMinutes <> 15) then
            Settings.IdleDimMinutes := 5;
          Settings.IdleDimPercent := SetObj.Get('idleDimPercent', 80);
          if (Settings.IdleDimPercent < 40) or (Settings.IdleDimPercent > 95) then
            Settings.IdleDimPercent := 80;
          Settings.SuspendOnDisplayOff := SetObj.Get('suspendOnDisplayOff', False);
          Settings.SuspendDisplayOutput := Trim(SetObj.Get('suspendDisplayOutput', ''));
          Settings.SuspendDisplayDelaySec := SetObj.Get('suspendDisplayDelaySec', 10);
          if (Settings.SuspendDisplayDelaySec <> 5) and
             (Settings.SuspendDisplayDelaySec <> 10) and
             (Settings.SuspendDisplayDelaySec <> 15) and
             (Settings.SuspendDisplayDelaySec <> 30) then
            Settings.SuspendDisplayDelaySec := 10;
          Settings.UiSoundsEnabled := SetObj.Get('uiSoundsEnabled', True);
          Settings.AutoCheckUpdates := SetObj.Get('autoCheckUpdates', True);
          Settings.SkippedUpdateVersion := Trim(SetObj.Get('skippedUpdateVersion', ''));
          Settings.WebCompanionEnabled := SetObj.Get('webCompanionEnabled', False);
          Settings.WebCompanionPort := SetObj.Get('webCompanionPort', 8765);
          if (Settings.WebCompanionPort < 1024) or (Settings.WebCompanionPort > 65535) then
            Settings.WebCompanionPort := 8765;
          Settings.WebCompanionPassword := Trim(SetObj.Get('webCompanionPassword', ''));
          Settings.IptvCountry := LowerCase(Trim(SetObj.Get('iptvCountry', 'auto')));
          if Settings.IptvCountry = '' then Settings.IptvCountry := 'auto';
          Settings.IptvProvider := LowerCase(Trim(SetObj.Get('iptvProvider', 'freetv')));
          if (Settings.IptvProvider <> 'freetv') and (Settings.IptvProvider <> 'iptvorg') and
             (Settings.IptvProvider <> 'both') and (Settings.IptvProvider <> 'custom') then
            Settings.IptvProvider := 'freetv';
          Settings.IptvIncludeFast := SetObj.Get('iptvIncludeFast', True);
          Settings.IptvCustomPlaylist := Trim(SetObj.Get('iptvCustomPlaylist', ''));
          Settings.IptvCustomEpgUrl := Trim(SetObj.Get('iptvCustomEpgUrl', ''));
          Settings.IptvLastChannelId := Trim(SetObj.Get('iptvLastChannelId', ''));
          SetLength(Settings.IptvFavoriteIds, 0);
          ItemsNode := SetObj.Find('iptvFavoriteIds');
          if ItemsNode is TJSONArray then
          begin
            ItemArr := TJSONArray(ItemsNode);
            SetLength(Settings.IptvFavoriteIds, ItemArr.Count);
            ValidItems := 0;
            for J := 0 to ItemArr.Count - 1 do
            begin
              if Trim(ItemArr.Items[J].AsString) <> '' then
              begin
                Settings.IptvFavoriteIds[ValidItems] := LowerCase(Trim(ItemArr.Items[J].AsString));
                Inc(ValidItems);
              end;
            end;
            SetLength(Settings.IptvFavoriteIds, ValidItems);
          end;
          Settings.IptvBrightness := SetObj.Get('iptvBrightness', 0);
          if Settings.IptvBrightness < -50 then Settings.IptvBrightness := -50
          else if Settings.IptvBrightness > 50 then Settings.IptvBrightness := 50;
          Settings.IptvContrast := SetObj.Get('iptvContrast', 0);
          if Settings.IptvContrast < -50 then Settings.IptvContrast := -50
          else if Settings.IptvContrast > 50 then Settings.IptvContrast := 50;
          Settings.IptvColorTemp := SetObj.Get('iptvColorTemp', 6500);
          if Settings.IptvColorTemp < 3500 then Settings.IptvColorTemp := 3500
          else if Settings.IptvColorTemp > 9500 then Settings.IptvColorTemp := 9500;
        end;

        TabsNode := Root.Find('tabs');
        if TabsNode is TJSONArray then
        begin
          TabArr := TJSONArray(TabsNode);
          SetLength(Tabs, TabArr.Count);
          ValidTabs := 0;
          for I := 0 to TabArr.Count - 1 do
          begin
            if not (TabArr.Items[I] is TJSONObject) then Continue;
            TabObj := TJSONObject(TabArr.Items[I]);
            Tabs[ValidTabs] := TLauncherTab.Create;
            Tabs[ValidTabs].ID := TabObj.Get('id', 'tab');
            Tabs[ValidTabs].LabelText := TabObj.Get('label', I18n.T('main.defaultCategoryName'));
            Tabs[ValidTabs].IconId := Trim(TabObj.Get('iconId', ''));
            if not IsValidCategoryIconId(Tabs[ValidTabs].IconId) then
              Tabs[ValidTabs].IconId := Tabs[ValidTabs].ResolvedIconId;
            ItemsNode := TabObj.Find('items');
            if ItemsNode is TJSONArray then
            begin
              ItemArr := TJSONArray(ItemsNode);
              SetLength(Tabs[ValidTabs].Items, ItemArr.Count);
              ValidItems := 0;
              for J := 0 to ItemArr.Count - 1 do
              begin
                if ItemArr.Items[J] is TJSONObject then
                begin
                  Tabs[ValidTabs].Items[ValidItems] := ItemFromJSON(TJSONObject(ItemArr.Items[J]));
                  Inc(ValidItems);
                end;
              end;
              SetLength(Tabs[ValidTabs].Items, ValidItems);
            end;
            Inc(ValidTabs);
          end;
          SetLength(Tabs, ValidTabs);
        end;
        Result := Length(Tabs) > 0;
      finally
        Root.Free;
      end;
    except
      on E: Exception do
      begin
        LogDiag('ERROR', 'Failed to load config "' + AFileName + '": ' + E.Message);
        Clear;
        Result := False;
      end;
    end;
  finally
    SL.Free;
  end;
end;

// Loads configuration from FileName, automatically recovering from FileName.bak
// if the primary file is missing or corrupted (e.g. after a sudden power loss).
function TLauncherConfig.LoadFromFile(const FileName: string): Boolean;
var
  BakFile: string;
begin
  Result := LoadSingleFile(FileName);
  if Result then Exit;

  BakFile := FileName + '.bak';
  if FileExists(BakFile) and LoadSingleFile(BakFile) then
  begin
    LogDiag('WARN', 'Recovered configuration from backup: ' + BakFile);
    // Restore the primary file from the valid backup
    SaveToFile(FileName);
    Result := True;
  end;
end;

// Atomically persists configuration: writes to .tmp first, keeps the previous
// valid file in .bak, and replaces FileName via MoveFileExW (Windows) or rename (Unix).
function TLauncherConfig.SaveToFile(const FileName: string): Boolean;
var
  SL: TStringList;
  Root, SetObj, TabObj: TJSONObject;
  TabsArr, ItemsArr: TJSONArray;
  TargetDir, TmpFile, BakFile: string;
  I, J: Integer;
  Replaced: Boolean;
begin
  Result := False;
  TmpFile := FileName + '.tmp';
  BakFile := FileName + '.bak';
  Root := TJSONObject.Create;
  SL := TStringList.Create;
  try
    try
      Root.Add('appName', 'TeleBento');
      Root.Add('version', APP_VERSION);

      SetObj := TJSONObject.Create;
      SetObj.Add('language', Settings.Language);
      SetObj.Add('wallpaperPath', Settings.WallpaperPath);
      SetObj.Add('backdropDimPercent', Settings.BackdropDimPercent);
      SetObj.Add('accentColor', Settings.AccentColorHex);
      SetObj.Add('clockFormat24h', Settings.ClockFormat24h);
      SetObj.Add('defaultPwaBrowser', Settings.DefaultPwaBrowser);
      SetObj.Add('homeButtonAction', Settings.HomeButtonAction);
      SetObj.Add('autoSuspendInputOnFocusLoss', Settings.AutoSuspendOnFocusLoss);
      SetObj.Add('startOnBoot', Settings.StartOnBoot);
      SetObj.Add('tileScale', Settings.TileScale);
      SetObj.Add('tileRoundedCorners', Settings.TileRoundedCorners);
      SetObj.Add('showFavoritesRecentTab', Settings.ShowFavoritesRecentTab);
      SetObj.Add('layoutMode', NormalizeLayoutMode(Settings.LayoutMode));
      SetObj.Add('sideRailCompact', Settings.SideRailCompact);
      SetObj.Add('targetMonitorIndex', Settings.TargetMonitorIndex);
      SetObj.Add('showHeaderStatus', Settings.ShowHeaderStatus);
      SetObj.Add('preventScreenSleep', Settings.PreventScreenSleep);
      SetObj.Add('idleDimMinutes', Settings.IdleDimMinutes);
      SetObj.Add('idleDimPercent', Settings.IdleDimPercent);
      SetObj.Add('suspendOnDisplayOff', Settings.SuspendOnDisplayOff);
      SetObj.Add('suspendDisplayOutput', Trim(Settings.SuspendDisplayOutput));
      SetObj.Add('suspendDisplayDelaySec', Settings.SuspendDisplayDelaySec);
      SetObj.Add('uiSoundsEnabled', Settings.UiSoundsEnabled);
      SetObj.Add('autoCheckUpdates', Settings.AutoCheckUpdates);
      SetObj.Add('skippedUpdateVersion', Settings.SkippedUpdateVersion);
      SetObj.Add('webCompanionEnabled', Settings.WebCompanionEnabled);
      SetObj.Add('webCompanionPort', Settings.WebCompanionPort);
      SetObj.Add('webCompanionPassword', Trim(Settings.WebCompanionPassword));
      SetObj.Add('iptvCountry', Settings.IptvCountry);
      SetObj.Add('iptvProvider', Settings.IptvProvider);
      SetObj.Add('iptvIncludeFast', Settings.IptvIncludeFast);
      SetObj.Add('iptvCustomPlaylist', Trim(Settings.IptvCustomPlaylist));
      SetObj.Add('iptvCustomEpgUrl', Trim(Settings.IptvCustomEpgUrl));
      SetObj.Add('iptvLastChannelId', Settings.IptvLastChannelId);
      ItemsArr := TJSONArray.Create;
      for I := 0 to High(Settings.IptvFavoriteIds) do
        if Trim(Settings.IptvFavoriteIds[I]) <> '' then
          ItemsArr.Add(LowerCase(Trim(Settings.IptvFavoriteIds[I])));
      SetObj.Add('iptvFavoriteIds', ItemsArr);
      SetObj.Add('iptvBrightness', Settings.IptvBrightness);
      SetObj.Add('iptvContrast', Settings.IptvContrast);
      SetObj.Add('iptvColorTemp', Settings.IptvColorTemp);
      Root.Add('settings', SetObj);

      TabsArr := TJSONArray.Create;
      for I := 0 to High(Tabs) do
      begin
        if not Assigned(Tabs[I]) then Continue;
        TabObj := TJSONObject.Create;
        TabObj.Add('id', Tabs[I].ID);
        TabObj.Add('label', Tabs[I].LabelText);
        TabObj.Add('iconId', Tabs[I].ResolvedIconId);
        ItemsArr := TJSONArray.Create;
        for J := 0 to High(Tabs[I].Items) do
          if Assigned(Tabs[I].Items[J]) then
            ItemsArr.Add(ItemToJSON(Tabs[I].Items[J]));
        TabObj.Add('items', ItemsArr);
        TabsArr.Add(TabObj);
      end;
      Root.Add('tabs', TabsArr);

      TargetDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FileName));
      if TargetDir <> '' then ForceDirectories(TargetDir);

      SL.Text := Root.FormatJSON();
      if Length(Trim(SL.Text)) < 2 then Exit;

      // 1. Write complete JSON payload to temporary sibling file
      SL.SaveToFile(TmpFile);

      // 2. Preserve existing primary config as .bak before replacing it
      if FileExists(FileName) then
        CopySingleFileSimple(FileName, BakFile);

      // 3. Atomically move .tmp over FileName
      {$IFDEF WINDOWS}
      Replaced := WinMoveFileExW(
        PWideChar(WideString(TmpFile)),
        PWideChar(WideString(FileName)),
        WIN_MOVEFILE_REPLACE_EXISTING or WIN_MOVEFILE_WRITE_THROUGH
      );
      if not Replaced then
      begin
        if FileExists(FileName) then DeleteFile(FileName);
        Replaced := RenameFile(TmpFile, FileName);
      end;
      {$ELSE}
      Replaced := RenameFile(TmpFile, FileName);
      if Replaced then
      begin
        fpChmod(FileName, &600);
        if FileExists(BakFile) then
          fpChmod(BakFile, &600);
      end;
      {$ENDIF}
      Result := Replaced;
    except
      on E: Exception do
      begin
        LogDiag('ERROR', 'Failed to save config "' + FileName + '": ' + E.Message);
        // Prevent unhandled I/O exceptions if user config directory is read-only or disk is full
        if FileExists(TmpFile) then DeleteFile(TmpFile);
        Result := False;
      end;
    end;
  finally
    SL.Free;
    Root.Free;
  end;
end;

{$IFDEF WINDOWS}
procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
begin
  // Not applicable on Windows
  if Proc = nil then Exit;
end;
{$ELSE}
// When running inside a TeleBento AppImage, restores LD_LIBRARY_PATH and Qt5
// plugin variables back to their pre-AppRun host values for child processes so
// host Qt6/GTK/Electron apps and system browsers never load TeleBento's Qt5 libs.
procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
const
  RESTORE_KEYS: array[0..3] of string = (
    'LD_LIBRARY_PATH',
    'QT_PLUGIN_PATH',
    'QT_QPA_PLATFORM_PLUGIN_PATH',
    'QT_QPA_PLATFORM'
  );
var
  InAppImage, AppDirVal, Entry, Key, Val, OrigVal, CleanLd: string;
  I, K, EqPos: Integer;
  IsManaged: Boolean;

  function StripAppDirFromColonList(const RawList, PrefixDir: string): string;
  var
    Parts: TStringList;
    Idx: Integer;
    Item: string;
  begin
    Result := '';
    if RawList = '' then Exit;
    Parts := TStringList.Create;
    try
      Parts.StrictDelimiter := True;
      Parts.Delimiter := ':';
      Parts.DelimitedText := RawList;
      for Idx := 0 to Parts.Count - 1 do
      begin
        Item := Trim(Parts[Idx]);
        if Item = '' then Continue;
        if (PrefixDir <> '') and (Pos(PrefixDir, Item) = 1) then Continue;
        if Result <> '' then Result := Result + ':';
        Result := Result + Item;
      end;
    finally
      Parts.Free;
    end;
  end;

begin
  if Proc = nil then Exit;
  InAppImage := Trim(SysUtils.GetEnvironmentVariable('TELEBENTO_IN_APPIMAGE'));
  AppDirVal := ExcludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable('APPDIR')));
  if (InAppImage <> '1') and (AppDirVal = '') and (Trim(SysUtils.GetEnvironmentVariable('APPIMAGE')) = '') then
    Exit;

  Proc.Environment.Clear;
  for I := 1 to GetEnvironmentVariableCount do
  begin
    Entry := GetEnvironmentString(I);
    EqPos := Pos('=', Entry);
    if EqPos <= 1 then Continue;
    Key := Copy(Entry, 1, EqPos - 1);
    Val := Copy(Entry, EqPos + 1, Length(Entry));

    // Never leak internal AppImage/TeleBento helper variables to launched child apps
    if (Key = 'TELEBENTO_IN_APPIMAGE') or (Pos('TELEBENTO_ORIG_', Key) = 1) or
       (Key = 'APPIMAGE') or (Key = 'APPDIR') or (Key = 'ARGV0') then
      Continue;

    IsManaged := False;
    for K := 0 to High(RESTORE_KEYS) do
      if Key = RESTORE_KEYS[K] then
      begin
        IsManaged := True;
        Break;
      end;
    if IsManaged then Continue;

    Proc.Environment.Add(Key + '=' + Val);
  end;

  for K := 0 to High(RESTORE_KEYS) do
  begin
    Key := RESTORE_KEYS[K];
    if InAppImage = '1' then
    begin
      OrigVal := SysUtils.GetEnvironmentVariable('TELEBENTO_ORIG_' + Key);
      if (OrigVal <> '') and (OrigVal <> '__UNSET__') then
        Proc.Environment.Add(Key + '=' + OrigVal);
    end
    else
    begin
      // Fallback when running under a generic AppRun without TELEBENTO_ORIG_* snapshots
      Val := SysUtils.GetEnvironmentVariable(Key);
      if Key = 'LD_LIBRARY_PATH' then
      begin
        CleanLd := StripAppDirFromColonList(Val, AppDirVal);
        if CleanLd <> '' then
          Proc.Environment.Add(Key + '=' + CleanLd);
      end
      else if (Val <> '') and ((AppDirVal = '') or (Pos(AppDirVal, Val) <> 1)) then
        Proc.Environment.Add(Key + '=' + Val);
    end;
  end;
end;
{$ENDIF}

const
  PWA_UA_SMARTTV =
    'Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.5735.202 Safari/537.36';
  PWA_UA_CHROMEOS =
    'Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';
  PWA_UA_ANDROIDTV =
    'Mozilla/5.0 (Linux; Android 13; Chromecast HD) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.6998.88 Safari/537.36';

function SanitizePwaUserAgent(const Raw: string): string;
var
  I: Integer;
  Ch: Char;
begin
  Result := '';
  for I := 1 to Length(Raw) do
  begin
    Ch := Raw[I];
    if (Ord(Ch) >= 32) and (Ord(Ch) <= 126) then
      Result := Result + Ch;
    if Length(Result) >= 256 then Break;
  end;
  Result := Trim(Result);
  if LowerCase(Result) = 'default' then
    Result := '';
end;

function ResolvePwaUserAgent(const Spec: string): string;
var
  Clean, LowSpec: string;
begin
  Clean := SanitizePwaUserAgent(Spec);
  LowSpec := LowerCase(Clean);
  if (LowSpec = '') or (LowSpec = 'default') or (LowSpec = '__custom__') then
    Result := ''
  else if LowSpec = 'smarttv' then
    Result := PWA_UA_SMARTTV
  else if LowSpec = 'chromeos' then
    Result := PWA_UA_CHROMEOS
  else if LowSpec = 'androidtv' then
    Result := PWA_UA_ANDROIDTV
  else
    Result := Clean;
end;

function GetPwaUserAgentProfileTag(const Spec: string): string;
var
  Clean, LowSpec: string;
  HashVal: Cardinal;
  I: Integer;
begin
  Clean := SanitizePwaUserAgent(Spec);
  LowSpec := LowerCase(Clean);
  if (LowSpec = '') or (LowSpec = 'default') or (LowSpec = '__custom__') then
    Exit('');
  if (LowSpec = 'smarttv') or (LowSpec = 'chromeos') or (LowSpec = 'androidtv') then
    Exit('ua_' + LowSpec);
  HashVal := 2166136261;
  for I := 1 to Length(Clean) do
  begin
    HashVal := HashVal xor Ord(Clean[I]);
    HashVal := Cardinal(HashVal * 16777619);
  end;
  Result := 'ua_custom_' + LowerCase(IntToHex(HashVal, 8));
end;

function GetPwaUserAgentDisplayLabel(const Spec: string): string;
var
  Clean, LowSpec: string;
begin
  Clean := SanitizePwaUserAgent(Spec);
  LowSpec := LowerCase(Clean);
  if (LowSpec = '') or (LowSpec = 'default') then
    Result := I18n.T('editor.pwaUaDefault')
  else if LowSpec = 'smarttv' then
    Result := I18n.T('editor.pwaUaSmartTv')
  else if LowSpec = 'chromeos' then
    Result := I18n.T('editor.pwaUaChromeOs')
  else if LowSpec = 'androidtv' then
    Result := I18n.T('editor.pwaUaAndroidTv')
  else if LowSpec = '__custom__' then
    Result := I18n.T('editor.pwaUaCustomPrompt')
  else
  begin
    if Length(Clean) > 54 then
      Result := I18n.T('editor.pwaUaCustomPrefix') + ': ' + Copy(Clean, 1, 51) + '...'
    else
      Result := I18n.T('editor.pwaUaCustomPrefix') + ': ' + Clean;
  end;
end;

function ApplySmartTvUrlTransform(const aUrl, aUaSpec: string): string;
var
  LowU: string;
begin
  Result := Trim(aUrl);
  if LowerCase(Trim(aUaSpec)) <> 'smarttv' then Exit;
  LowU := LowerCase(Result);
  while (Length(LowU) > 0) and (LowU[Length(LowU)] = '/') do
    Delete(LowU, Length(LowU), 1);
  if (LowU = 'https://www.youtube.com') or
     (LowU = 'https://youtube.com') or
     (LowU = 'http://www.youtube.com') or
     (LowU = 'http://youtube.com') or
     (LowU = 'https://m.youtube.com') then
    Result := 'https://www.youtube.com/tv';
end;

function IsDirectMediaUrl(const aUrl: string): Boolean;
const
  MEDIA_EXTS: array[0..13] of string = (
    '.m3u8', '.mpd', '.mp4', '.mkv', '.webm', '.ts', '.m4v',
    '.mov', '.avi', '.flv', '.mp3', '.flac', '.aac', '.ogg'
  );
var
  LowU, CleanPath: string;
  P, I: Integer;
begin
  Result := False;
  LowU := LowerCase(Trim(aUrl));
  if LowU = '' then Exit;
  if (Pos('rtsp://', LowU) = 1) or (Pos('rtmp://', LowU) = 1) or (Pos('rtmps://', LowU) = 1) then
    Exit(True);
  CleanPath := LowU;
  P := Pos('#', CleanPath);
  if P > 0 then CleanPath := Copy(CleanPath, 1, P - 1);
  P := Pos('?', CleanPath);
  if P > 0 then CleanPath := Copy(CleanPath, 1, P - 1);
  for I := 0 to High(MEDIA_EXTS) do
  begin
    if (Length(CleanPath) > Length(MEDIA_EXTS[I])) and
       (Copy(CleanPath, Length(CleanPath) - Length(MEDIA_EXTS[I]) + 1, Length(MEDIA_EXTS[I])) = MEDIA_EXTS[I]) then
      Exit(True);
  end;
end;

function DeriveTitleFromUrl(const aUrl: string): string;
var
  S, Host: string;
  P: Integer;
begin
  Result := 'Web Link';
  S := Trim(aUrl);
  P := Pos('://', S);
  if P > 0 then Delete(S, 1, P + 2);
  P := Pos('/', S);
  if P > 0 then S := Copy(S, 1, P - 1);
  P := Pos('?', S);
  if P > 0 then S := Copy(S, 1, P - 1);
  P := Pos(':', S);
  if P > 0 then S := Copy(S, 1, P - 1);
  Host := LowerCase(Trim(S));
  if Pos('www.', Host) = 1 then Delete(Host, 1, 4);
  if Pos('m.', Host) = 1 then Delete(Host, 1, 2);
  if Host = '' then Exit;
  if (Host = 'youtube.com') or (Host = 'youtu.be') then Exit('YouTube');
  if Host = 'netflix.com' then Exit('Netflix');
  if Host = 'twitch.tv' then Exit('Twitch');
  if Host = 'primevideo.com' then Exit('Prime Video');
  if Host = 'disneyplus.com' then Exit('Disney+');
  if Host = 'raiplay.it' then Exit('RaiPlay');
  if Host = 'open.spotify.com' then Exit('Spotify');
  if Host = 'app.plex.tv' then Exit('Plex');
  Result := Host;
  if (Length(Result) > 0) and (Result[1] in ['a'..'z']) then
    Result[1] := UpCase(Result[1]);
end;

function NormalizePwaControlProfile(const Raw: string): string;
var
  S: string;
begin
  S := LowerCase(Trim(Raw));
  if (S = 'generic') or (S = 'netflix') or (S = 'youtube') or (S = 'prime') or
     (S = 'disney') or (S = 'twitch') or (S = 'plex') then
    Result := S
  else
    Result := 'auto';
end;

function DetectPwaControlProfileFromUrl(const aUrl: string): string;
var
  LowU, Host: string;
  P: Integer;
begin
  Result := 'generic';
  LowU := LowerCase(Trim(aUrl));
  if LowU = '' then Exit;
  Host := LowU;
  P := Pos('://', Host);
  if P > 0 then Delete(Host, 1, P + 2);
  P := Pos('/', Host);
  if P > 0 then Host := Copy(Host, 1, P - 1);
  P := Pos('?', Host);
  if P > 0 then Host := Copy(Host, 1, P - 1);
  P := Pos(':', Host);
  if P > 0 then Host := Copy(Host, 1, P - 1);

  if Pos('netflix.com', Host) > 0 then Exit('netflix');
  if (Pos('youtube.com', Host) > 0) or (Host = 'youtu.be') then Exit('youtube');
  if (Pos('primevideo.com', Host) > 0) or ((Pos('amazon.', Host) > 0) and (Pos('/video', LowU) > 0)) then Exit('prime');
  if Pos('disneyplus.com', Host) > 0 then Exit('disney');
  if Pos('twitch.tv', Host) > 0 then Exit('twitch');
  if (Pos('plex.tv', Host) > 0) or (Pos('jellyfin', LowU) > 0) then Exit('plex');
end;

function ResolveEffectivePwaControlProfile(const aProfileSpec, aUrl: string): string;
var
  Norm: string;
begin
  Norm := NormalizePwaControlProfile(aProfileSpec);
  if Norm = 'auto' then
    Result := DetectPwaControlProfileFromUrl(aUrl)
  else
    Result := Norm;
end;

function GetPwaControlProfileDisplayLabel(const aProfileSpec: string): string;
var
  Norm: string;
begin
  Norm := NormalizePwaControlProfile(aProfileSpec);
  if Norm = 'generic' then Result := I18n.T('editor.pwaCtrlGeneric')
  else if Norm = 'netflix' then Result := 'Netflix'
  else if Norm = 'youtube' then Result := 'YouTube'
  else if Norm = 'prime' then Result := 'Prime Video'
  else if Norm = 'disney' then Result := 'Disney+'
  else if Norm = 'twitch' then Result := 'Twitch'
  else if Norm = 'plex' then Result := 'Plex / Jellyfin'
  else Result := I18n.T('editor.pwaCtrlAuto');
end;

function GetPwaControlProfileShortName(const aEffectiveProfile: string): string;
var
  S: string;
begin
  S := LowerCase(Trim(aEffectiveProfile));
  if S = 'netflix' then Result := 'Netflix'
  else if S = 'youtube' then Result := 'YouTube'
  else if S = 'prime' then Result := 'Prime Video'
  else if S = 'disney' then Result := 'Disney+'
  else if S = 'twitch' then Result := 'Twitch'
  else if S = 'plex' then Result := 'Plex'
  else Result := 'Player';
end;

initialization
  InitCriticalSection(GLogCS);
  GLogCSInitialized := True;

finalization
  GLogCSInitialized := False;
  DoneCriticalSection(GLogCS);

end.
