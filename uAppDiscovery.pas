{ ============================================================================
  uAppDiscovery.pas
  Cross-platform installed application & browser discovery, Windows/Linux icon
  extraction, cover art rasterization (rounded corners + bottom scrim), and
  online cover search/download.
  Ownership note: LoadAppIconToBitmap and LoadCoverToBitmap return newly
  allocated Graphics.TBitmap instances owned by the caller.
  ============================================================================ }
unit uAppDiscovery;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, ActiveX, ComObj, ShlObj, ShellAPI, Registry,
  {$ENDIF}
  Classes, SysUtils, Types, IniFiles, Graphics, LCLType, Process, FileUtil,
  IntfGraphics, GraphType, FPImage,
  fpjson, jsonparser,
  uTypes;

type
  TDiscoveredApp = record
    Name: string;
    Command: string;
    Args: string;
    IconPath: string;
    SourceFile: string;
    Category: string;
  end;
  TDiscoveredAppArray = array of TDiscoveredApp;

  TDiscoveredBrowser = record
    Name: string;
    Executable: string;
    IsDefault: Boolean;
  end;
  TDiscoveredBrowserArray = array of TDiscoveredBrowser;

  TCoverSearchCandidate = record
    Title: string;
    Source: string;
    AspectLabel: string;
    RecommendedSize: string;
    ImageUrl: string;
    ThumbUrl: string;
    LocalPath: string;
  end;
  TCoverSearchCandidateArray = array of TCoverSearchCandidate;

  TUpdateCheckInfo = record
    Success: Boolean;
    UpdateAvailable: Boolean;
    CurrentVersion: string;
    LatestVersion: string;
    ReleaseName: string;
    ReleaseNotes: string;
    ReleasePageUrl: string;
    WindowsInstallerUrl: string;
    WindowsInstallerName: string;
    ErrorMessage: string;
  end;

  TUpdateCheckThread = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FCancelFlag: Boolean;
    FDone: Boolean;
    FInfo: TUpdateCheckInfo;
  protected
    procedure Execute; override;
  public
    constructor CreateCheck;
    destructor Destroy; override;
    procedure RequestCancel;
    procedure ReadResult(out ADone: Boolean; out AInfo: TUpdateCheckInfo);
  end;

  TUpdateDownloadThread = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FCancelFlag: Boolean;
    FDone: Boolean;
    FSuccess: Boolean;
    FUrl: string;
    FFileName: string;
    FSavedPath: string;
    FErrorMsg: string;
  protected
    procedure Execute; override;
  public
    constructor CreateDownload(const AUrl, AFileName: string);
    destructor Destroy; override;
    procedure RequestCancel;
    procedure ReadStatus(out ADone, ASuccess, AWasCancelled: Boolean;
      out ASavedPath, AErrMsg: string);
  end;

function DiscoverInstalledApps: TDiscoveredAppArray;
function DiscoverInstalledBrowsers: TDiscoveredBrowserArray;
function ResolveLinuxIconPath(const IconNameOrPath: string): string;
function FetchPWAIconForUrl(const SiteURL, CacheDir: string): string;
function LoadAppIconToBitmap(const IconPath: string; TargetSize: Integer): Graphics.TBitmap;
function LoadCoverToBitmap(const CoverPath: string; TargetW, TargetH: Integer;
  CornerRadius: Integer = 22; AddBottomScrim: Boolean = True): Graphics.TBitmap;
function DiscoverGalleryCovers(const FilterQuery: string): TCoverSearchCandidateArray;
function SearchOnlineCovers(const Query, SourceFilter: string;
  ACancelFlag: PBoolean = nil): TCoverSearchCandidateArray;
function DownloadCoverPreviewToTemp(const ImageUrl: string;
  ACancelFlag: PBoolean = nil): string;
function DownloadCoverImageToAssets(const ImageUrl, ItemHint: string;
  ACancelFlag: PBoolean = nil): string;
function NormalizeVersionStr(const S: string): string;
function CompareSemVer(const VerA, VerB: string): Integer;
function CheckGitHubLatestRelease(out Info: TUpdateCheckInfo;
  ACancelFlag: PBoolean = nil): Boolean;
function DownloadWindowsUpdateInstaller(const AUrl, AFileName: string;
  out SavedExePath, ErrMsg: string; ACancelFlag: PBoolean = nil): Boolean;
function LaunchWindowsUpdateInstaller(const AInstallerPath: string;
  out ErrMsg: string): Boolean;

implementation

{$IFDEF WINDOWS}
type
  TWinSHFileInfoW = record
    hIcon: HICON;
    iIcon: LongInt;
    dwAttributes: DWORD;
    szDisplayName: array[0..MAX_PATH - 1] of WideChar;
    szTypeName: array[0..79] of WideChar;
  end;

function WinExtractIconExW(lpszFile: PWideChar; nIconIndex: Integer;
  phiconLarge, phiconSmall: Pointer; nIcons: UINT): UINT; stdcall; external 'shell32.dll' name 'ExtractIconExW';
function WinSHGetFileInfoW(pszPath: PWideChar; dwFileAttributes: DWORD;
  var psfi: TWinSHFileInfoW; cbFileInfo, uFlags: UINT): PtrUInt; stdcall; external 'shell32.dll' name 'SHGetFileInfoW';
function WinLoadImageW(hInst: PtrUInt; lpszName: PWideChar; uType: UINT;
  cxDesired, cyDesired: Integer; fuLoad: UINT): HICON; stdcall; external 'user32.dll' name 'LoadImageW';
function WinDrawIconEx(hdc: HDC; xLeft, yTop: Integer; hIcon: HICON;
  cxWidth, cyWidth: Integer; istepIfAniCur: UINT; hbrFlickerFreeDraw: HBRUSH;
  diFlags: UINT): BOOL; stdcall; external 'user32.dll' name 'DrawIconEx';
function WinDestroyIcon(hIcon: PtrUInt): BOOL; stdcall; external 'user32.dll' name 'DestroyIcon';
function WinExpandEnvironmentStringsW(lpSrc, lpDst: PWideChar; nSize: DWORD): DWORD; stdcall; external 'kernel32.dll' name 'ExpandEnvironmentStringsW';

function ExpandWinEnvVars(const RawPath: string): string;
var
  WSrc: WideString;
  WBuf: array[0..1023] of WideChar;
  Needed: DWORD;
begin
  Result := Trim(RawPath);
  if Pos('%', Result) = 0 then Exit;
  WSrc := WideString(Result);
  FillChar(WBuf, SizeOf(WBuf), 0);
  Needed := WinExpandEnvironmentStringsW(PWideChar(WSrc), @WBuf[0], Length(WBuf));
  if (Needed > 0) and (Needed <= Length(WBuf)) then
    Result := UTF8Encode(WideString(PWideChar(@WBuf[0])));
end;
{$ENDIF}

function SimplePathHash(const S: string): string;
var
  I: Integer;
  H: Cardinal;
begin
  H := 5381;
  for I := 1 to Length(S) do
    H := ((H shl 5) + H) + Ord(S[I]);
  Result := IntToHex(H, 8);
end;

function ExtractFirstTokenPath(const RawCmd: string): string;
var
  S: string;
  P: Integer;
begin
  S := Trim(RawCmd);
  if S = '' then Exit('');
  if S[1] = '"' then
  begin
    Delete(S, 1, 1);
    P := Pos('"', S);
    if P > 0 then Result := Copy(S, 1, P - 1)
    else Result := S;
  end
  else
  begin
    P := Pos(' ', S);
    if P > 0 then Result := Copy(S, 1, P - 1)
    else Result := S;
  end;
end;

function DiscoverInstalledBrowsers: TDiscoveredBrowserArray;
var
  Count: Integer;

  procedure AddBrowser(const AName, AExe: string; ADef: Boolean);
  var
    K: Integer;
  begin
    if Trim(AExe) = '' then Exit;
    for K := 0 to Count - 1 do
      if LowerCase(Result[K].Executable) = LowerCase(AExe) then Exit;
    SetLength(Result, Count + 1);
    Result[Count].Name := AName;
    Result[Count].Executable := AExe;
    Result[Count].IsDefault := ADef;
    Inc(Count);
  end;

{$IFDEF WINDOWS}
var
  DefaultClientKey, DefaultProgId: string;

  function ReadWinDefaultRegString(RootHKey: HKEY; const KeyPath, ValueName: string): string;
  var
    R: TRegistry;
  begin
    Result := '';
    R := TRegistry.Create(KEY_READ);
    try
      R.RootKey := RootHKey;
      if R.OpenKeyReadOnly(KeyPath) then
      begin
        Result := Trim(R.ReadString(ValueName));
        R.CloseKey;
      end;
    finally
      R.Free;
    end;
  end;

  function MatchesDefaultBrowser(const ClientKey, ExePath: string): Boolean;
  var
    LowExe, LowProg: string;
  begin
    if (DefaultClientKey <> '') and (LowerCase(ClientKey) = LowerCase(DefaultClientKey)) then
      Exit(True);
    LowProg := LowerCase(DefaultProgId);
    LowExe := LowerCase(ExtractFileName(ExePath));
    Result :=
      ((Pos('msedge', LowProg) > 0) and (LowExe = 'msedge.exe')) or
      ((Pos('chrome', LowProg) > 0) and (LowExe = 'chrome.exe')) or
      ((Pos('firefox', LowProg) > 0) and (LowExe = 'firefox.exe')) or
      ((Pos('brave', LowProg) > 0) and (LowExe = 'brave.exe')) or
      ((Pos('vivaldi', LowProg) > 0) and (LowExe = 'vivaldi.exe')) or
      ((Pos('opera', LowProg) > 0) and (LowExe = 'opera.exe'));
  end;

  procedure ScanRegStartMenuInternet(RootHKey: HKEY; AccessFlags: LongWord);
  var
    Reg: TRegistry;
    SubKeys: TStringList;
    I: Integer;
    BName, CapName, RawCmd, ExePath: string;
    BaseKey: string;
  begin
    Reg := TRegistry.Create(AccessFlags);
    SubKeys := TStringList.Create;
    try
      Reg.RootKey := RootHKey;
      if Reg.OpenKeyReadOnly('SOFTWARE\Clients\StartMenuInternet') then
      begin
        Reg.GetKeyNames(SubKeys);
        Reg.CloseKey;
        for I := 0 to SubKeys.Count - 1 do
        begin
          if LowerCase(SubKeys[I]) = 'iexplore.exe' then Continue;

          BaseKey := 'SOFTWARE\Clients\StartMenuInternet\' + SubKeys[I];
          BName := SubKeys[I];
          ExePath := '';

          if Reg.OpenKeyReadOnly(BaseKey) then
          begin
            if Trim(Reg.ReadString('')) <> '' then
              BName := Trim(Reg.ReadString(''));
            Reg.CloseKey;
          end;

          if (BName = SubKeys[I]) and Reg.OpenKeyReadOnly(BaseKey + '\Capabilities') then
          begin
            CapName := Trim(Reg.ReadString('ApplicationName'));
            if CapName <> '' then BName := CapName;
            Reg.CloseKey;
          end;

          if Reg.OpenKeyReadOnly(BaseKey + '\shell\open\command') then
          begin
            RawCmd := Reg.ReadString('');
            ExePath := ExpandWinEnvVars(ExtractFirstTokenPath(RawCmd));
            Reg.CloseKey;
          end;

          if (ExePath <> '') and (LowerCase(ExtractFileName(ExePath)) <> 'iexplore.exe') and FileExists(ExePath) then
            AddBrowser(BName, ExePath, MatchesDefaultBrowser(SubKeys[I], ExePath));
        end;
      end;
    finally
      SubKeys.Free;
      Reg.Free;
    end;
  end;

var
  K: Integer;
  HasDefault: Boolean;
begin
  Count := 0;
  SetLength(Result, 0);

  DefaultProgId := ReadWinDefaultRegString(
    HKEY_CURRENT_USER,
    'SOFTWARE\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice',
    'ProgId'
  );
  DefaultClientKey := ReadWinDefaultRegString(HKEY_CURRENT_USER, 'SOFTWARE\Clients\StartMenuInternet', '');
  if DefaultClientKey = '' then
    DefaultClientKey := ReadWinDefaultRegString(HKEY_LOCAL_MACHINE, 'SOFTWARE\Clients\StartMenuInternet', '');

  ScanRegStartMenuInternet(HKEY_CURRENT_USER, KEY_READ);
  ScanRegStartMenuInternet(HKEY_LOCAL_MACHINE, KEY_READ or $0100);
  ScanRegStartMenuInternet(HKEY_LOCAL_MACHINE, KEY_READ or $0200);

  HasDefault := False;
  for K := 0 to High(Result) do
    if Result[K].IsDefault then HasDefault := True;
  if (not HasDefault) and (Length(Result) > 0) then
    Result[0].IsDefault := True;
end;
{$ELSE}
  function CleanDesktopExecForBrowser(const RawExec: string): string;
  var
    I, Len: Integer;
    Ch, QuoteCh: Char;
    Tok, FirstTok: string;
    Tokens: TStringList;
    InEnvPrefix: Boolean;

    procedure FlushTok;
    var
      LowTok: string;
    begin
      if Tok = '' then Exit;
      LowTok := LowerCase(Tok);
      if InEnvPrefix then
      begin
        if (LowTok = 'env') or (Pos('=', Tok) > 0) then
        begin
          Tok := '';
          Exit;
        end;
        InEnvPrefix := False;
      end;
      if (LowTok = '%u') or (LowTok = '%f') or (LowTok = '%i') or
         (LowTok = '%c') or (LowTok = '%k') or (LowTok = '%d') or
         (LowTok = '%n') or (LowTok = '%v') or (LowTok = '%m') or
         (LowTok = '@@u') or (LowTok = '@@') or
         (LowTok = '--file-forwarding') or (LowTok = '--new-window') or
         (LowTok = '--private-window') or (LowTok = '--incognito') or
         (LowTok = '--no-remote') then
      begin
        Tok := '';
        Exit;
      end;
      Tokens.Add(Tok);
      Tok := '';
    end;

  var
    J: Integer;
    ExeOk: Boolean;
  begin
    Result := '';
    Tokens := TStringList.Create;
    try
      Tok := '';
      QuoteCh := #0;
      InEnvPrefix := False;
      Len := Length(RawExec);
      for I := 1 to Len do
      begin
        Ch := RawExec[I];
        if QuoteCh <> #0 then
        begin
          if Ch = QuoteCh then QuoteCh := #0
          else Tok := Tok + Ch;
        end
        else if (Ch = '"') or (Ch = '''') then
          QuoteCh := Ch
        else if (Ch = ' ') or (Ch = #9) then
        begin
          if (Tokens.Count = 0) and (LowerCase(Tok) = 'env') then
            InEnvPrefix := True;
          FlushTok;
        end
        else
          Tok := Tok + Ch;
      end;
      if (Tokens.Count = 0) and (LowerCase(Tok) = 'env') then
        InEnvPrefix := True;
      FlushTok;

      if Tokens.Count = 0 then Exit;
      FirstTok := Tokens[0];
      // Skip CLI browsers, shell wrappers, and desktop URL dispatchers
      if (LowerCase(ExtractFileName(FirstTok)) = 'sh') or
         (LowerCase(ExtractFileName(FirstTok)) = 'bash') or
         (LowerCase(ExtractFileName(FirstTok)) = 'dash') or
         (LowerCase(ExtractFileName(FirstTok)) = 'lynx') or
         (LowerCase(ExtractFileName(FirstTok)) = 'links') or
         (LowerCase(ExtractFileName(FirstTok)) = 'elinks') or
         (LowerCase(ExtractFileName(FirstTok)) = 'w3m') or
         (LowerCase(ExtractFileName(FirstTok)) = 'xdg-open') or
         (LowerCase(ExtractFileName(FirstTok)) = 'kfmclient') or
         (LowerCase(ExtractFileName(FirstTok)) = 'exo-open') or
         (LowerCase(ExtractFileName(FirstTok)) = 'gnome-open') or
         (LowerCase(ExtractFileName(FirstTok)) = 'yelp') or
         (LowerCase(ExtractFileName(FirstTok)) = 'torbrowser-launcher') then
        Exit;
      if Pos('/', FirstTok) > 0 then
        ExeOk := FileExists(FirstTok)
      else
        ExeOk := FindDefaultExecutablePath(FirstTok) <> '';
      if not ExeOk then Exit;

      for J := 0 to Tokens.Count - 1 do
      begin
        if J > 0 then Result := Result + ' ';
        if Pos(' ', Tokens[J]) > 0 then
          Result := Result + '"' + Tokens[J] + '"'
        else
          Result := Result + Tokens[J];
      end;
    finally
      Tokens.Free;
    end;
  end;

  function ReadDesktopBool(Ini: TIniFile; const Key: string): Boolean;
  var
    V: string;
  begin
    V := LowerCase(Trim(Ini.ReadString('Desktop Entry', Key, '')));
    Result := (V = 'true') or (V = '1');
  end;

  procedure ScanLinuxBrowsersDir(const DirPath, DefDesktop: string);
  var
    SR: TSearchRec;
    Ini: TIniFile;
    FullPath, BName, RawExec, CleanCmd, CatVal: string;
  begin
    if (DirPath = '') or (not DirectoryExists(DirPath)) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(DirPath) + '*.desktop', faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Attr and faDirectory) <> 0 then Continue;
        FullPath := IncludeTrailingPathDelimiter(DirPath) + SR.Name;
        try
          Ini := TIniFile.Create(FullPath);
          try
            if ReadDesktopBool(Ini, 'NoDisplay') or ReadDesktopBool(Ini, 'Hidden') then Continue;
            if Ini.ReadString('Desktop Entry', 'Type', '') <> 'Application' then Continue;
            CatVal := LowerCase(Ini.ReadString('Desktop Entry', 'Categories', ''));
            if Pos('webbrowser', CatVal) = 0 then Continue;

            BName := Trim(Ini.ReadString('Desktop Entry', 'Name', ''));
            RawExec := Trim(Ini.ReadString('Desktop Entry', 'Exec', ''));
            if BName = '' then BName := ChangeFileExt(SR.Name, '');
            CleanCmd := CleanDesktopExecForBrowser(RawExec);
            if CleanCmd <> '' then
              AddBrowser(BName, CleanCmd, (DefDesktop <> '') and (LowerCase(SR.Name) = DefDesktop));
          finally
            Ini.Free;
          end;
        except
          // Ignore malformed or unreadable .desktop files
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

  function BrowserPriorityRank(const B: TDiscoveredBrowser): Integer;
  var
    LowCmd: string;
    IsPwaEngine: Boolean;
  begin
    LowCmd := LowerCase(B.Executable);
    IsPwaEngine :=
      (Pos('chrom', LowCmd) > 0) or (Pos('brave', LowCmd) > 0) or
      (Pos('edge', LowCmd) > 0) or (Pos('vivaldi', LowCmd) > 0) or
      (Pos('opera', LowCmd) > 0) or (Pos('thorium', LowCmd) > 0) or
      (Pos('firefox', LowCmd) > 0) or (Pos('librewolf', LowCmd) > 0) or
      (Pos('floorp', LowCmd) > 0) or (Pos('waterfox', LowCmd) > 0) or
      (Pos('zen', LowCmd) > 0);
    if B.IsDefault and IsPwaEngine then Result := 0
    else if IsPwaEngine then Result := 1
    else if B.IsDefault then Result := 2
    else Result := 3;
  end;

  procedure ProbePathBrowser(const ALabel, AExeName: string);
  var
    FoundPath: string;
    J: Integer;
    LowFound, LowBase: string;
  begin
    FoundPath := FindDefaultExecutablePath(AExeName);
    if FoundPath = '' then Exit;
    LowFound := LowerCase(FoundPath);
    LowBase := LowerCase(ExtractFileName(FoundPath));
    for J := 0 to Count - 1 do
    begin
      if (LowerCase(Result[J].Executable) = LowFound) or
         (LowerCase(ExtractFileName(Result[J].Executable)) = LowBase) then
        Exit;
    end;
    AddBrowser(ALabel, FoundPath, False);
  end;

var
  K, M: Integer;
  DefOut, HomeDir: string;
  HasDefault: Boolean;
  Proc: TProcess;
  SL: TStringList;
  Tmp: TDiscoveredBrowser;
begin
  Count := 0;
  SetLength(Result, 0);

  DefOut := '';
  Proc := TProcess.Create(nil);
  SL := TStringList.Create;
  try
    try
      Proc.Executable := 'xdg-settings';
      Proc.Parameters.Add('get');
      Proc.Parameters.Add('default-web-browser');
      Proc.Options := [poWaitOnExit, poUsePipes, poNoConsole];
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Execute;
      SL.LoadFromStream(Proc.Output);
      DefOut := LowerCase(Trim(SL.Text));
    except
      DefOut := '';
    end;
  finally
    SL.Free;
    Proc.Free;
  end;

  HomeDir := SysUtils.GetEnvironmentVariable('HOME');
  ScanLinuxBrowsersDir('/usr/share/applications', DefOut);
  ScanLinuxBrowsersDir('/usr/local/share/applications', DefOut);
  if HomeDir <> '' then
  begin
    ScanLinuxBrowsersDir(IncludeTrailingPathDelimiter(HomeDir) + '.local/share/applications', DefOut);
    ScanLinuxBrowsersDir(IncludeTrailingPathDelimiter(HomeDir) + '.local/share/flatpak/exports/share/applications', DefOut);
  end;
  ScanLinuxBrowsersDir('/var/lib/flatpak/exports/share/applications', DefOut);
  ScanLinuxBrowsersDir('/var/lib/snapd/desktop/applications', DefOut);

  // Also probe standard native PATH browsers in case .desktop entries were missing or minimal
  ProbePathBrowser('Chromium', 'chromium');
  ProbePathBrowser('Chromium', 'chromium-browser');
  ProbePathBrowser('Google Chrome', 'google-chrome-stable');
  ProbePathBrowser('Google Chrome', 'google-chrome');
  ProbePathBrowser('Brave', 'brave-browser');
  ProbePathBrowser('Microsoft Edge', 'microsoft-edge');
  ProbePathBrowser('Vivaldi', 'vivaldi');
  ProbePathBrowser('Firefox', 'firefox');
  ProbePathBrowser('Firefox ESR', 'firefox-esr');

  // Stable-sort so default Chromium/Gecko browsers always come first (never Konqueror/Epiphany)
  for K := 0 to High(Result) - 1 do
    for M := K + 1 to High(Result) do
      if BrowserPriorityRank(Result[M]) < BrowserPriorityRank(Result[K]) then
      begin
        Tmp := Result[K];
        Result[K] := Result[M];
        Result[M] := Tmp;
      end;

  HasDefault := False;
  for K := 0 to High(Result) do
    if Result[K].IsDefault then HasDefault := True;
  if (not HasDefault) and (Length(Result) > 0) then
    Result[0].IsDefault := True;
end;
{$ENDIF}

function ExtractAttrValue(const TagStr, AttrName: string): string;
var
  LowerTag, SearchKey: string;
  P, QStart, QEnd: Integer;
  QuoteCh: Char;
begin
  Result := '';
  LowerTag := LowerCase(TagStr);
  SearchKey := LowerCase(AttrName) + '=';
  P := Pos(SearchKey, LowerTag);
  if P = 0 then Exit;
  QStart := P + Length(SearchKey);
  while (QStart <= Length(TagStr)) and (TagStr[QStart] = ' ') do Inc(QStart);
  if QStart > Length(TagStr) then Exit;
  QuoteCh := TagStr[QStart];
  if (QuoteCh = '"') or (QuoteCh = '''') then
  begin
    Inc(QStart);
    QEnd := QStart;
    while (QEnd <= Length(TagStr)) and (TagStr[QEnd] <> QuoteCh) do Inc(QEnd);
    Result := Copy(TagStr, QStart, QEnd - QStart);
  end;
end;

function ResolveRelativeURL(const BaseURL, RelURL: string): string;
var
  P, SlashPos: Integer;
  SchemeHost: string;
begin
  Result := Trim(RelURL);
  if Result = '' then Exit;
  if (Pos('http://', LowerCase(Result)) = 1) or (Pos('https://', LowerCase(Result)) = 1) then
    Exit;
  if Pos('//', Result) = 1 then
  begin
    if Pos('https://', LowerCase(BaseURL)) = 1 then Result := 'https:' + Result
    else Result := 'http:' + Result;
    Exit;
  end;
  P := Pos('://', BaseURL);
  if P = 0 then Exit;
  SlashPos := Pos('/', Copy(BaseURL, P + 3, Length(BaseURL)));
  if SlashPos > 0 then
    SchemeHost := Copy(BaseURL, 1, P + 2 + SlashPos - 1)
  else
    SchemeHost := BaseURL;
  if Result[1] = '/' then
    Result := SchemeHost + Result
  else
    Result := SchemeHost + '/' + Result;
end;

function FindHttpDownloader(out IsCurl: Boolean): string;
{$IFDEF WINDOWS}
var
  SysRoot, Candidate: string;
begin
  IsCurl := True;
  SysRoot := SysUtils.GetEnvironmentVariable('SystemRoot');
  if SysRoot <> '' then
  begin
    Candidate := IncludeTrailingPathDelimiter(SysRoot) + 'System32\curl.exe';
    if FileExists(Candidate) then Exit(Candidate);
  end;
  Result := FindDefaultExecutablePath('curl.exe');
end;
{$ELSE}
begin
  IsCurl := True;
  Result := FindDefaultExecutablePath('curl');
  if Result <> '' then Exit;
  IsCurl := False;
  Result := FindDefaultExecutablePath('wget');
end;
{$ENDIF}

function DownloadUrlToFile(const aURL, aDestFile: string; aMaxTimeSec: Integer;
  ACancelFlag: PBoolean = nil): Boolean;
var
  ExePath: string;
  IsCurl, WasCancelled: Boolean;
  Proc: TProcess;
begin
  Result := False;
  if (Trim(aURL) = '') or (Trim(aDestFile) = '') then Exit;
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  ExePath := FindHttpDownloader(IsCurl);
  if ExePath = '' then
  begin
    LogDiag('WARN', 'No HTTP downloader (curl/wget) found for URL: ' + aURL);
    Exit;
  end;

  if FileExists(aDestFile) then
    SysUtils.DeleteFile(aDestFile);

  WasCancelled := False;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := ExePath;
      if IsCurl then
      begin
        Proc.Parameters.Add('-fsSL');
        Proc.Parameters.Add('--connect-timeout');
        Proc.Parameters.Add('4');
        Proc.Parameters.Add('--max-time');
        Proc.Parameters.Add(IntToStr(aMaxTimeSec));
        Proc.Parameters.Add('-A');
        Proc.Parameters.Add('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0.0.0');
        Proc.Parameters.Add('-o');
        Proc.Parameters.Add(aDestFile);
        Proc.Parameters.Add(aURL);
      end
      else
      begin
        Proc.Parameters.Add('-q');
        Proc.Parameters.Add('--tries=1');
        Proc.Parameters.Add('-T');
        Proc.Parameters.Add(IntToStr(aMaxTimeSec));
        Proc.Parameters.Add('-U');
        Proc.Parameters.Add('Mozilla/5.0 (X11; Linux x86_64) Chrome/126.0.0.0');
        Proc.Parameters.Add('-O');
        Proc.Parameters.Add(aDestFile);
        Proc.Parameters.Add(aURL);
      end;
      if ACancelFlag <> nil then
        Proc.Options := [poNoConsole]
      else
        Proc.Options := [poWaitOnExit, poNoConsole];
      SanitizeAppImageChildEnvironment(Proc);
      Proc.ShowWindow := swoHIDE;
      Proc.Execute;

      if ACancelFlag <> nil then
      begin
        while Proc.Running do
        begin
          if ACancelFlag^ then
          begin
            WasCancelled := True;
            try
              Proc.Terminate(0);
            except
            end;
            Break;
          end;
          Sleep(25);
        end;
      end;

      Result := (not WasCancelled) and (Proc.ExitStatus = 0) and
        FileExists(aDestFile) and (FileUtil.FileSize(aDestFile) > 0);
    except
      on E: Exception do
      begin
        LogDiag('WARN', 'DownloadUrlToFile failed (' + aURL + '): ' + E.Message);
        Result := False;
      end;
    end;
  finally
    Proc.Free;
  end;

  if (not Result) and FileExists(aDestFile) then
    SysUtils.DeleteFile(aDestFile);
end;

function DownloadUrlToString(const aURL: string; aMaxTimeSec: Integer;
  ACancelFlag: PBoolean = nil): string;
var
  TmpFile: string;
  FS: TFileStream;
  ReadLen: Int64;
begin
  Result := '';
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  TmpFile := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'tvl_http_' + SimplePathHash(aURL) + '_' + IntToStr(GetTickCount64 and $FFFF) + '.tmp';
  try
    if DownloadUrlToFile(aURL, TmpFile, aMaxTimeSec, ACancelFlag) then
    begin
      FS := TFileStream.Create(TmpFile, fmOpenRead or fmShareDenyNone);
      try
        ReadLen := FS.Size;
        if ReadLen > 393280 then ReadLen := 393280;
        if ReadLen > 0 then
        begin
          SetLength(Result, ReadLen);
          FS.ReadBuffer(Result[1], ReadLen);
        end;
      finally
        FS.Free;
      end;
    end;
  except
    on E: Exception do
    begin
      LogDiag('WARN', 'DownloadUrlToString error (' + aURL + '): ' + E.Message);
      Result := '';
    end;
  end;
  if FileExists(TmpFile) then
    SysUtils.DeleteFile(TmpFile);
end;

function DetectImageExtFromMagicBytes(const FilePath: string): string;
var
  FS: TFileStream;
  Hdr: array[0..15] of Byte;
  N: Integer;
  HeadStr: string;
begin
  Result := '';
  if not FileExists(FilePath) then Exit;
  FillChar(Hdr, SizeOf(Hdr), 0);
  try
    FS := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
    try
      N := FS.Read(Hdr[0], SizeOf(Hdr));
    finally
      FS.Free;
    end;
  except
    Exit;
  end;
  if N < 4 then Exit;
  if (N >= 8) and (Hdr[0] = $89) and (Hdr[1] = $50) and (Hdr[2] = $4E) and (Hdr[3] = $47) and
     (Hdr[4] = $0D) and (Hdr[5] = $0A) and (Hdr[6] = $1A) and (Hdr[7] = $0A) then
    Exit('.png');
  if (Hdr[0] = $FF) and (Hdr[1] = $D8) and (Hdr[2] = $FF) then
    Exit('.jpg');
  if (Hdr[0] = $47) and (Hdr[1] = $49) and (Hdr[2] = $46) and (Hdr[3] = $38) then
    Exit('.gif');
  if (Hdr[0] = $42) and (Hdr[1] = $4D) then
    Exit('.bmp');
  if (Hdr[0] = $00) and (Hdr[1] = $00) and (Hdr[2] = $01) and (Hdr[3] = $00) then
    Exit('.ico');
  if (N >= 12) and (Hdr[0] = $52) and (Hdr[1] = $49) and (Hdr[2] = $46) and (Hdr[3] = $46) and
     (Hdr[8] = $57) and (Hdr[9] = $45) and (Hdr[10] = $42) and (Hdr[11] = $50) then
    Exit('.webp');
  SetString(HeadStr, PAnsiChar(@Hdr[0]), N);
  HeadStr := LowerCase(Trim(HeadStr));
  if (Pos('<svg', HeadStr) > 0) or (Pos('<?xml', HeadStr) = 1) then
    Exit('.svg');
end;

function FetchPWAIconForUrl(const SiteURL, CacheDir: string): string;
var
  CleanURL, HTML, LowerHTML, Tag, RelVal, HrefVal, CandidateIcon, FallbackIcon, DomainPart: string;
  P1, P2, SearchPos, PHost: Integer;
  Ext, TmpFile, OutFile: string;

  function TrySaveIconUrl(const IconURL: string): string;
  begin
    Result := '';
    if Trim(IconURL) = '' then Exit;
    TmpFile := IncludeTrailingPathDelimiter(CacheDir) + 'pwa_' + SimplePathHash(CleanURL) + '.dl';
    if DownloadUrlToFile(IconURL, TmpFile, 8) and (FileUtil.FileSize(TmpFile) > 64) then
    begin
      Ext := DetectImageExtFromMagicBytes(TmpFile);
      if (Ext = '.png') or (Ext = '.ico') or (Ext = '.svg') or
         (Ext = '.jpg') or (Ext = '.gif') or (Ext = '.bmp') then
      begin
        OutFile := IncludeTrailingPathDelimiter(CacheDir) + 'pwa_' + SimplePathHash(CleanURL) + Ext;
        if FileExists(OutFile) then SysUtils.DeleteFile(OutFile);
        if RenameFile(TmpFile, OutFile) then
          Result := OutFile;
      end;
    end;
    if FileExists(TmpFile) then
      SysUtils.DeleteFile(TmpFile);
  end;

begin
  Result := '';
  CleanURL := Trim(SiteURL);
  if CleanURL = '' then Exit;
  if (Pos('http://', LowerCase(CleanURL)) <> 1) and (Pos('https://', LowerCase(CleanURL)) <> 1) then
    CleanURL := 'https://' + CleanURL;

  ForceDirectories(CacheDir);
  CandidateIcon := '';
  FallbackIcon := '';

  PHost := Pos('://', CleanURL);
  if PHost > 0 then
  begin
    DomainPart := Copy(CleanURL, PHost + 3, Length(CleanURL));
    if Pos('/', DomainPart) > 0 then
      DomainPart := Copy(DomainPart, 1, Pos('/', DomainPart) - 1);
    if DomainPart <> '' then
      FallbackIcon := 'https://www.google.com/s2/favicons?domain=' + DomainPart + '&sz=128';
  end;

  HTML := DownloadUrlToString(CleanURL, 6);
  if HTML <> '' then
  begin
    LowerHTML := LowerCase(HTML);
    SearchPos := 1;
    while SearchPos <= Length(LowerHTML) do
    begin
      P1 := Pos('<link', Copy(LowerHTML, SearchPos, Length(LowerHTML) - SearchPos + 1));
      if P1 = 0 then Break;
      P1 := SearchPos + P1 - 1;
      P2 := Pos('>', Copy(LowerHTML, P1, Length(LowerHTML) - P1 + 1));
      if P2 = 0 then Break;

      Tag := Copy(HTML, P1, P2);
      RelVal := LowerCase(ExtractAttrValue(Tag, 'rel'));
      HrefVal := ExtractAttrValue(Tag, 'href');
      if (HrefVal <> '') and ((Pos('apple-touch-icon', RelVal) > 0) or (Pos('icon', RelVal) > 0)) then
      begin
        CandidateIcon := ResolveRelativeURL(CleanURL, HrefVal);
        if Pos('apple-touch-icon', RelVal) > 0 then Break;
      end;
      SearchPos := P1 + P2;
    end;
  end;

  if CandidateIcon <> '' then
    Result := TrySaveIconUrl(CandidateIcon);

  if (Result = '') and (FallbackIcon <> '') then
    Result := TrySaveIconUrl(FallbackIcon);
end;

{$IFDEF UNIX}
function StripDesktopExecPlaceholders(const RawExec: string; out Cmd, Args: string): Boolean;
var
  Parts: TStringList;
  I: Integer;
  Tok, LowTok, OutTok: string;
begin
  Cmd := '';
  Args := '';
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := False;
    Parts.DelimitedText := Trim(RawExec);
    for I := 0 to Parts.Count - 1 do
    begin
      Tok := Parts[I];
      LowTok := LowerCase(Tok);
      if (Length(Tok) = 2) and (Tok[1] = '%') then Continue;
      if (LowTok = '@@') or (LowTok = '@@u') or (LowTok = '--file-forwarding') then Continue;
      if Cmd = '' then
        Cmd := Tok
      else
      begin
        if (Pos(' ', Tok) > 0) and (Pos('"', Tok) = 0) then
          OutTok := '"' + Tok + '"'
        else
          OutTok := Tok;
        if Args = '' then Args := OutTok
        else Args := Args + ' ' + OutTok;
      end;
    end;
    Result := Cmd <> '';
  finally
    Parts.Free;
  end;
end;
{$ENDIF}

function ResolveLinuxIconPath(const IconNameOrPath: string): string;
const
  ThemeDirs: array[0..10] of string = (
    '/usr/share/icons/hicolor/scalable/apps/',
    '/usr/share/icons/hicolor/512x512/apps/',
    '/usr/share/icons/hicolor/256x256/apps/',
    '/usr/share/icons/hicolor/128x128/apps/',
    '/usr/share/icons/hicolor/64x64/apps/',
    '/usr/share/icons/hicolor/48x48/apps/',
    '/var/lib/flatpak/exports/share/icons/hicolor/scalable/apps/',
    '/var/lib/flatpak/exports/share/icons/hicolor/256x256/apps/',
    '/var/lib/flatpak/exports/share/icons/hicolor/128x128/apps/',
    '/usr/share/pixmaps/',
    '/usr/share/icons/'
  );
  Exts: array[0..3] of string = ('.svg', '.png', '.xpm', '.ico');
var
  I, J: Integer;
  Candidate, HomeDir: string;
begin
  Result := '';
  if IconNameOrPath = '' then Exit;

  if FileExists(IconNameOrPath) then
  begin
    Result := IconNameOrPath;
    Exit;
  end;

  HomeDir := SysUtils.GetEnvironmentVariable('HOME');
  if HomeDir <> '' then
  begin
    for J := 0 to High(Exts) do
    begin
      Candidate := IncludeTrailingPathDelimiter(HomeDir) +
        '.local/share/icons/hicolor/256x256/apps/' + IconNameOrPath + Exts[J];
      if FileExists(Candidate) then Exit(Candidate);
      Candidate := IncludeTrailingPathDelimiter(HomeDir) +
        '.local/share/flatpak/exports/share/icons/hicolor/scalable/apps/' + IconNameOrPath + Exts[J];
      if FileExists(Candidate) then Exit(Candidate);
    end;
  end;

  for I := 0 to High(ThemeDirs) do
    for J := 0 to High(Exts) do
    begin
      Candidate := ThemeDirs[I] + IconNameOrPath + Exts[J];
      if FileExists(Candidate) then Exit(Candidate);
    end;
end;

procedure ParseIconPathAndIndex(const RawPath: string; out CleanPath: string; out IconIdx: Integer);
var
  P: Integer;
  IdxStr: string;
begin
  CleanPath := Trim(RawPath);
  IconIdx := 0;
  P := LastDelimiter(',', CleanPath);
  if (P > 2) and (P < Length(CleanPath)) then
  begin
    IdxStr := Trim(Copy(CleanPath, P + 1, Length(CleanPath) - P));
    if TryStrToInt(IdxStr, IconIdx) then
      CleanPath := Trim(Copy(CleanPath, 1, P - 1));
  end;
  if (Length(CleanPath) >= 2) and (CleanPath[1] = '"') and (CleanPath[Length(CleanPath)] = '"') then
    CleanPath := Copy(CleanPath, 2, Length(CleanPath) - 2);
end;

function IsSupportedPictureExt(const Ext: string): Boolean;
begin
  Result :=
    (Ext = '.png') or (Ext = '.jpg') or (Ext = '.jpeg') or
    (Ext = '.bmp') or (Ext = '.ico') or (Ext = '.gif') or
    (Ext = '.xpm') or (Ext = '.pbm') or (Ext = '.pgm') or
    (Ext = '.ppm') or (Ext = '.tif') or (Ext = '.tiff') or
    (Ext = '.icns');
end;

function VerifyPictureMagicBytes(const FilePath, Ext: string): Boolean;
var
  FS: TFileStream;
  Hdr: array[0..7] of Byte;
  ReadCnt: Integer;
begin
  Result := True;
  if not FileExists(FilePath) then Exit(False);
  try
    FS := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
    try
      FillChar(Hdr, SizeOf(Hdr), 0);
      ReadCnt := FS.Read(Hdr[0], SizeOf(Hdr));
      if ReadCnt < 4 then Exit(False);
      if Ext = '.ico' then
        Result := (Hdr[0] = 0) and (Hdr[1] = 0) and (Hdr[2] = 1) and (Hdr[3] = 0)
      else if Ext = '.png' then
        Result := (Hdr[0] = $89) and (Hdr[1] = $50) and (Hdr[2] = $4E) and (Hdr[3] = $47)
      else if (Ext = '.jpg') or (Ext = '.jpeg') then
        Result := (Hdr[0] = $FF) and (Hdr[1] = $D8)
      else if Ext = '.bmp' then
        Result := (Hdr[0] = Ord('B')) and (Hdr[1] = Ord('M'))
      else if Ext = '.gif' then
        Result := (Hdr[0] = Ord('G')) and (Hdr[1] = Ord('I')) and (Hdr[2] = Ord('F')) and (Hdr[3] = Ord('8'));
    finally
      FS.Free;
    end;
  except
    Result := False;
  end;
end;

// Loads an icon from a raster image, SVG, ICO, or Windows binary resource into a
// square bitmap of TargetSize x TargetSize. Caller owns the returned TBitmap.
function LoadAppIconToBitmap(const IconPath: string; TargetSize: Integer): Graphics.TBitmap;
var
  CleanPath, Ext, TempPng, RsvgBin: string;
  IconIdx: Integer;
  Pic: TPicture;
  Proc: TProcess;
{$IFDEF WINDOWS}
  hLarge, hSmall, hUse: HICON;
  SFI: TWinSHFileInfoW;

  function RenderWinIconHandle(aHandle: HICON): Graphics.TBitmap;
  begin
    Result := nil;
    if (aHandle = 0) or (TargetSize <= 0) then Exit;
    Result := Graphics.TBitmap.Create;
    try
      Result.SetSize(TargetSize, TargetSize);
      Result.Canvas.Brush.Color := $181820;
      Result.Canvas.FillRect(0, 0, TargetSize, TargetSize);
      WinDrawIconEx(Result.Canvas.Handle, 0, 0, aHandle, TargetSize, TargetSize, 0, 0, 3);
    except
      FreeAndNil(Result);
    end;
  end;
{$ENDIF}
begin
  Result := nil;
  if (TargetSize <= 0) or (IconPath = '') or (Pos('builtin:', IconPath) = 1) then Exit;

  ParseIconPathAndIndex(IconPath, CleanPath, IconIdx);
  if (CleanPath <> '') and (not FileExists(CleanPath)) then
    CleanPath := ResolveAssetPath(CleanPath);
  if (CleanPath = '') or (not FileExists(CleanPath)) then Exit;

  Ext := LowerCase(ExtractFileExt(CleanPath));

  {$IFDEF WINDOWS}
  if (Ext = '.exe') or (Ext = '.dll') or (Ext = '.cpl') or (Ext = '.icl') or
     (Ext = '.ocx') or (Ext = '.scr') or (Ext = '.mun') then
  begin
    hLarge := 0;
    hSmall := 0;
    if WinExtractIconExW(PWideChar(WideString(CleanPath)), IconIdx, @hLarge, @hSmall, 1) > 0 then
    begin
      try
        if hLarge <> 0 then hUse := hLarge else hUse := hSmall;
        if hUse <> 0 then
          Result := RenderWinIconHandle(hUse);
      finally
        // Always destroy extracted GDI icon handles even if rendering fails
        if hLarge <> 0 then WinDestroyIcon(PtrUInt(hLarge));
        if hSmall <> 0 then WinDestroyIcon(PtrUInt(hSmall));
      end;
    end;
    if Result = nil then
    begin
      FillChar(SFI, SizeOf(SFI), 0);
      if (WinSHGetFileInfoW(PWideChar(WideString(CleanPath)), 0, SFI, SizeOf(SFI), $00000100) <> 0) and
         (SFI.hIcon <> 0) then
      begin
        try
          Result := RenderWinIconHandle(SFI.hIcon);
        finally
          WinDestroyIcon(PtrUInt(SFI.hIcon));
        end;
      end;
    end;
    Exit;
  end;

  if Ext = '.ico' then
  begin
    hUse := WinLoadImageW(0, PWideChar(WideString(CleanPath)), 1, TargetSize, TargetSize, $0010);
    if hUse <> 0 then
    begin
      try
        Result := RenderWinIconHandle(hUse);
      finally
        WinDestroyIcon(PtrUInt(hUse));
      end;
    end
    else
    begin
      FillChar(SFI, SizeOf(SFI), 0);
      if (WinSHGetFileInfoW(PWideChar(WideString(CleanPath)), 0, SFI, SizeOf(SFI), $00000100) <> 0) and
         (SFI.hIcon <> 0) then
      begin
        try
          Result := RenderWinIconHandle(SFI.hIcon);
        finally
          WinDestroyIcon(PtrUInt(SFI.hIcon));
        end;
      end;
    end;
    Exit;
  end;

  if (Ext <> '.svg') and (not IsSupportedPictureExt(Ext)) then
  begin
    FillChar(SFI, SizeOf(SFI), 0);
    if (WinSHGetFileInfoW(PWideChar(WideString(CleanPath)), 0, SFI, SizeOf(SFI), $00000100) <> 0) and
       (SFI.hIcon <> 0) then
    begin
      try
        Result := RenderWinIconHandle(SFI.hIcon);
      finally
        WinDestroyIcon(PtrUInt(SFI.hIcon));
      end;
    end;
    Exit;
  end;
  {$ENDIF}

  if (Ext <> '.svg') and ((not IsSupportedPictureExt(Ext)) or (not VerifyPictureMagicBytes(CleanPath, Ext))) then
    Exit;

  Pic := TPicture.Create;
  try
    try
      if Ext = '.svg' then
      begin
        TempPng := GetTempDir(False) + 'tvl_icon_' + SimplePathHash(CleanPath) + '_' + IntToStr(TargetSize) + '.png';
        if not FileExists(TempPng) then
        begin
          RsvgBin := FindDefaultExecutablePath('rsvg-convert');
          if RsvgBin <> '' then
          begin
            Proc := TProcess.Create(nil);
            try
              Proc.Executable := RsvgBin;
              Proc.Parameters.Add('-w'); Proc.Parameters.Add(IntToStr(TargetSize));
              Proc.Parameters.Add('-h'); Proc.Parameters.Add(IntToStr(TargetSize));
              Proc.Parameters.Add('-o'); Proc.Parameters.Add(TempPng);
              Proc.Parameters.Add(CleanPath);
              SanitizeAppImageChildEnvironment(Proc);
              Proc.Options := [poWaitOnExit, poNoConsole];
              Proc.Execute;
            finally
              Proc.Free;
            end;
          end;
        end;
        if FileExists(TempPng) and VerifyPictureMagicBytes(TempPng, '.png') then
          Pic.LoadFromFile(TempPng);
      end
      else
      begin
        Pic.LoadFromFile(CleanPath);
      end;

      if (Pic.Width > 0) and (Pic.Height > 0) then
      begin
        Result := Graphics.TBitmap.Create;
        Result.SetSize(TargetSize, TargetSize);
        Result.Canvas.Brush.Color := $181820;
        Result.Canvas.FillRect(0, 0, TargetSize, TargetSize);
        Result.Canvas.StretchDraw(Types.Rect(0, 0, TargetSize, TargetSize), Pic.Graphic);
      end;
    except
      FreeAndNil(Result);
    end;
  finally
    Pic.Free;
  end;
end;

function LoadCoverToBitmap(const CoverPath: string; TargetW, TargetH: Integer;
  CornerRadius: Integer = 22; AddBottomScrim: Boolean = True): Graphics.TBitmap;
var
  CleanPath, Ext, TempPng, RsvgBin: string;
  Pic: TPicture;
  Proc: TProcess;
  TmpBmp: Graphics.TBitmap;
  SrcIntf, DstIntf: TLazIntfImage;
  Desc: TRawImageDescription;
  SrcW, SrcH, DrawW, DrawH, OffX, OffY: Integer;
  X, Y, DX, DY, Rad, ScrimStartY, ScrimH, Keep: Integer;
  Inside: Boolean;
  FPCol, TransCol: TFPColor;
begin
  Result := nil;
  if (Trim(CoverPath) = '') or (TargetW <= 4) or (TargetH <= 4) then Exit;

  CleanPath := Trim(CoverPath);
  if not FileExists(CleanPath) then
    CleanPath := ResolveAssetPath(CleanPath);
  if (CleanPath = '') or (not FileExists(CleanPath)) then Exit;

  Ext := LowerCase(ExtractFileExt(CleanPath));
  if (Ext <> '.svg') and ((not IsSupportedPictureExt(Ext)) or (not VerifyPictureMagicBytes(CleanPath, Ext))) then
    Exit;

  Pic := TPicture.Create;
  try
    try
      if Ext = '.svg' then
      begin
        TempPng := GetTempDir(False) + 'tvl_cover_' + SimplePathHash(CleanPath) + '_' +
          IntToStr(TargetW) + 'x' + IntToStr(TargetH) + '.png';
        if not FileExists(TempPng) then
        begin
          RsvgBin := FindDefaultExecutablePath('rsvg-convert');
          if RsvgBin <> '' then
          begin
            Proc := TProcess.Create(nil);
            try
              Proc.Executable := RsvgBin;
              Proc.Parameters.Add('-w'); Proc.Parameters.Add(IntToStr(TargetW));
              Proc.Parameters.Add('-h'); Proc.Parameters.Add(IntToStr(TargetH));
              Proc.Parameters.Add('-o'); Proc.Parameters.Add(TempPng);
              Proc.Parameters.Add(CleanPath);
              SanitizeAppImageChildEnvironment(Proc);
              Proc.Options := [poWaitOnExit, poNoConsole];
              Proc.Execute;
            finally
              Proc.Free;
            end;
          end;
        end;
        if FileExists(TempPng) and VerifyPictureMagicBytes(TempPng, '.png') then
          Pic.LoadFromFile(TempPng);
      end
      else
        Pic.LoadFromFile(CleanPath);

      SrcW := Pic.Width;
      SrcH := Pic.Height;
      if (SrcW <= 0) or (SrcH <= 0) then Exit;

      // Aspect-fill center-crop draw into TmpBmp
      if (Int64(SrcW) * TargetH) >= (Int64(TargetW) * SrcH) then
      begin
        DrawH := TargetH;
        DrawW := (Int64(SrcW) * TargetH) div SrcH;
      end
      else
      begin
        DrawW := TargetW;
        DrawH := (Int64(SrcH) * TargetW) div SrcW;
      end;
      if DrawW < TargetW then DrawW := TargetW;
      if DrawH < TargetH then DrawH := TargetH;
      OffX := (TargetW - DrawW) div 2;
      OffY := (TargetH - DrawH) div 2;

      TmpBmp := Graphics.TBitmap.Create;
      try
        TmpBmp.PixelFormat := pf32bit;
        TmpBmp.SetSize(TargetW, TargetH);
        TmpBmp.Canvas.Brush.Color := $121216;
        TmpBmp.Canvas.FillRect(0, 0, TargetW, TargetH);
        TmpBmp.Canvas.StretchDraw(Types.Rect(OffX, OffY, OffX + DrawW, OffY + DrawH), Pic.Graphic);

        SrcIntf := nil;
        DstIntf := nil;
        try
          SrcIntf := TmpBmp.CreateIntfImage;
          DstIntf := TLazIntfImage.Create(0, 0);
          Desc.Init_BPP32_B8G8R8A8_BIO_TTB(TargetW, TargetH);
          DstIntf.DataDescription := Desc;
          DstIntf.CreateData;

          TransCol.Red := 0;
          TransCol.Green := 0;
          TransCol.Blue := 0;
          TransCol.Alpha := 0;

          Rad := CornerRadius;
          if Rad > TargetW div 2 then Rad := TargetW div 2;
          if Rad > TargetH div 2 then Rad := TargetH div 2;
          ScrimStartY := (TargetH * 46) div 100;
          ScrimH := TargetH - ScrimStartY;
          if ScrimH < 1 then ScrimH := 1;

          for Y := 0 to TargetH - 1 do
            for X := 0 to TargetW - 1 do
            begin
              Inside := True;
              if Rad > 0 then
              begin
                if (X < Rad) and (Y < Rad) then
                begin DX := Rad - X; DY := Rad - Y; Inside := DX * DX + DY * DY <= Rad * Rad; end
                else if (X >= TargetW - Rad) and (Y < Rad) then
                begin DX := X - (TargetW - 1 - Rad); DY := Rad - Y; Inside := DX * DX + DY * DY <= Rad * Rad; end
                else if (X < Rad) and (Y >= TargetH - Rad) then
                begin DX := Rad - X; DY := Y - (TargetH - 1 - Rad); Inside := DX * DX + DY * DY <= Rad * Rad; end
                else if (X >= TargetW - Rad) and (Y >= TargetH - Rad) then
                begin DX := X - (TargetW - 1 - Rad); DY := Y - (TargetH - 1 - Rad); Inside := DX * DX + DY * DY <= Rad * Rad; end;
              end;

              if Inside then
              begin
                FPCol := SrcIntf.Colors[X, Y];
                FPCol.Alpha := $FFFF;
                if AddBottomScrim and (Y > ScrimStartY) then
                begin
                  Keep := 256 - ((210 * (Y - ScrimStartY)) div ScrimH);
                  if Keep < 40 then Keep := 40;
                  FPCol.Red := (FPCol.Red * Keep) shr 8;
                  FPCol.Green := (FPCol.Green * Keep) shr 8;
                  FPCol.Blue := (FPCol.Blue * Keep) shr 8;
                end;
                DstIntf.Colors[X, Y] := FPCol;
              end
              else
                DstIntf.Colors[X, Y] := TransCol;
            end;

          Result := Graphics.TBitmap.Create;
          Result.LoadFromIntfImage(DstIntf);
        finally
          DstIntf.Free;
          SrcIntf.Free;
        end;
      finally
        TmpBmp.Free;
      end;
    except
      FreeAndNil(Result);
    end;
  finally
    Pic.Free;
  end;
end;

function UrlEncodeQuery(const S: string): string;
var
  I: Integer;
  B: Byte;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    B := Ord(S[I]);
    if (S[I] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '~']) then
      Result := Result + S[I]
    else if S[I] = ' ' then
      Result := Result + '+'
    else
      Result := Result + '%' + IntToHex(B, 2);
  end;
end;

function FormatGalleryCoverTitle(const FileName: string): string;
var
  Base: string;
  I: Integer;
  CapNext: Boolean;
begin
  Base := ChangeFileExt(ExtractFileName(FileName), '');
  if Pos('brand_', LowerCase(Base)) = 1 then
    Delete(Base, 1, 6)
  else if Pos('studio_', LowerCase(Base)) = 1 then
    Delete(Base, 1, 7);
  Base := StringReplace(Base, '_', ' ', [rfReplaceAll]);
  Base := StringReplace(Base, '-', ' ', [rfReplaceAll]);
  Result := '';
  CapNext := True;
  for I := 1 to Length(Base) do
  begin
    if Base[I] = ' ' then
    begin
      Result := Result + ' ';
      CapNext := True;
    end
    else if CapNext then
    begin
      Result := Result + UpCase(Base[I]);
      CapNext := False;
    end
    else
      Result := Result + Base[I];
  end;
  Result := Trim(Result);
end;

function DiscoverGalleryCovers(const FilterQuery: string): TCoverSearchCandidateArray;
var
  LowFilter, UserGallery, BundledGallery, UserCovers: string;
  Cnt: Integer;

  procedure ScanDir(const DirPath, RelPrefix, SrcLabel: string);
  var
    SR: TSearchRec;
    Ext, TitleStr, FullPath, RelPath: string;
    K: Integer;
    Dup: Boolean;
  begin
    if (DirPath = '') or (not DirectoryExists(DirPath)) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(DirPath) + '*', faAnyFile, SR) = 0 then
    begin
      try
        repeat
          if (SR.Attr and faDirectory) <> 0 then Continue;
          Ext := LowerCase(ExtractFileExt(SR.Name));
          if (Ext <> '.jpg') and (Ext <> '.jpeg') and (Ext <> '.png') then Continue;
          TitleStr := FormatGalleryCoverTitle(SR.Name);
          if TitleStr = '' then Continue;
          if (LowFilter <> '') and (Pos(LowFilter, LowerCase(TitleStr)) = 0) and
             (Pos(LowFilter, LowerCase(SR.Name)) = 0) then
            Continue;

          FullPath := IncludeTrailingPathDelimiter(DirPath) + SR.Name;
          RelPath := RelPrefix + SR.Name;
          Dup := False;
          for K := 0 to Cnt - 1 do
            if LowerCase(ExtractFileName(Result[K].LocalPath)) = LowerCase(SR.Name) then
            begin
              Dup := True;
              Break;
            end;
          if Dup then Continue;

          SetLength(Result, Cnt + 1);
          Result[Cnt].Title := TitleStr;
          Result[Cnt].Source := SrcLabel;
          Result[Cnt].AspectLabel := 'Artistic';
          Result[Cnt].RecommendedSize := '2x1';
          Result[Cnt].ImageUrl := '';
          Result[Cnt].ThumbUrl := '';
          if RelPrefix <> '' then
            Result[Cnt].LocalPath := RelPath
          else
            Result[Cnt].LocalPath := FullPath;
          Inc(Cnt);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;

begin
  Cnt := 0;
  SetLength(Result, 0);
  LowFilter := LowerCase(Trim(FilterQuery));

  UserGallery := GetUserDataDir + 'assets' + PathDelim + 'cover_gallery';
  BundledGallery := FindBundledResourcePath('assets' + PathDelim + 'cover_gallery');
  UserCovers := GetUserDataDir + 'assets' + PathDelim + 'covers';

  ScanDir(UserGallery, 'assets/cover_gallery/', 'Artistic Studio');
  if (BundledGallery <> '') and (LowerCase(BundledGallery) <> LowerCase(UserGallery)) then
    ScanDir(BundledGallery, 'assets/cover_gallery/', 'Artistic Studio');
  ScanDir(UserCovers, 'assets/covers/', 'Saved Covers');
end;

function SearchOnlineCovers(const Query, SourceFilter: string;
  ACancelFlag: PBoolean = nil): TCoverSearchCandidateArray;
var
  CleanQ, EffQ, EncQ, LowSrc, ModeWord, RecSize, AspectLbl, UrlStr, Html: string;
  PosIdx, EndIdx, Cnt: Integer;
  BlockStr, JsonStr, NameStr, MUrl, TUrl, CandUrl: string;
  Parsed: TJSONData;
  Obj: TJSONObject;

  function PosFrom(const SubStr, S: string; StartIdx: Integer): Integer;
  var
    Rel: Integer;
  begin
    if (StartIdx < 1) or (StartIdx > Length(S)) then Exit(0);
    Rel := Pos(SubStr, Copy(S, StartIdx, Length(S) - StartIdx + 1));
    if Rel > 0 then
      Result := StartIdx + Rel - 1
    else
      Result := 0;
  end;

  function IsHttpUrl(const U: string): Boolean;
  var
    L: string;
  begin
    L := LowerCase(Trim(U));
    Result := (Pos('http://', L) = 1) or (Pos('https://', L) = 1);
  end;

  function DecodeHtmlBasic(const S: string): string;
  begin
    Result := StringReplace(S, '&quot;', '"', [rfReplaceAll]);
    Result := StringReplace(Result, '&amp;', '&', [rfReplaceAll]);
    Result := StringReplace(Result, '&#39;', '''', [rfReplaceAll]);
    Result := StringReplace(Result, '&lt;', '<', [rfReplaceAll]);
    Result := StringReplace(Result, '&gt;', '>', [rfReplaceAll]);
  end;

  procedure AddCandidate(const ATitle, ASrc, AAspect, ARecSize, AUrl, AThumb: string);
  var
    K: Integer;
    CleanUrl, CleanThumb: string;
  begin
    CleanUrl := Trim(AUrl);
    CleanThumb := Trim(AThumb);
    if not IsHttpUrl(CleanUrl) then Exit;
    if not IsHttpUrl(CleanThumb) then CleanThumb := CleanUrl;
    for K := 0 to Cnt - 1 do
      if Result[K].ImageUrl = CleanUrl then Exit;
    SetLength(Result, Cnt + 1);
    if Trim(ATitle) <> '' then
      Result[Cnt].Title := Trim(ATitle)
    else
      Result[Cnt].Title := EffQ;
    Result[Cnt].Source := ASrc;
    Result[Cnt].AspectLabel := AAspect;
    Result[Cnt].RecommendedSize := ARecSize;
    Result[Cnt].ImageUrl := CleanUrl;
    Result[Cnt].ThumbUrl := CleanThumb;
    Result[Cnt].LocalPath := '';
    Inc(Cnt);
  end;

begin
  Cnt := 0;
  SetLength(Result, 0);
  LowSrc := LowerCase(Trim(SourceFilter));
  if LowSrc = '' then LowSrc := 'logo';

  if LowSrc = 'gallery' then
  begin
    Result := DiscoverGalleryCovers(Query);
    Exit;
  end;

  CleanQ := Trim(Query);
  if Length(CleanQ) < 2 then Exit;

  if LowSrc = 'banner' then
  begin
    ModeWord := 'banner';
    RecSize := '2x1';
    AspectLbl := 'Banner';
  end
  else if LowSrc = 'icon' then
  begin
    ModeWord := 'icon';
    RecSize := '1x1';
    AspectLbl := 'Icon';
  end
  else
  begin
    ModeWord := 'logo';
    RecSize := '1x1';
    AspectLbl := 'Logo';
  end;

  // Build exact "<tile_name> logo", "<tile_name> banner" or "<tile_name> icon" query
  if Pos(' ' + ModeWord + ' ', ' ' + LowerCase(CleanQ) + ' ') > 0 then
    EffQ := CleanQ
  else
    EffQ := CleanQ + ' ' + ModeWord;
  EncQ := UrlEncodeQuery(EffQ);

  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;

  // 1. Try Google Images directly first (works when Google serves non-JS HTML)
  UrlStr := 'https://www.google.com/search?tbm=isch&q=' + EncQ + '&hl=en&safe=active';
  Html := DownloadUrlToString(UrlStr, 7, ACancelFlag);
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  if (Html <> '') and (Pos('/httpservice/retry/enablejs', Html) = 0) then
  begin
    PosIdx := 1;
    while (Cnt < 12) do
    begin
      PosIdx := PosFrom('https://encrypted-tbn0.gstatic.com/images?q=tbn:', Html, PosIdx);
      if PosIdx = 0 then Break;
      EndIdx := PosIdx;
      while (EndIdx <= Length(Html)) and
            not (Html[EndIdx] in ['"', '''', ' ', '<', '>', #13, #10, '\']) do
        Inc(EndIdx);
      CandUrl := DecodeHtmlBasic(Copy(Html, PosIdx, EndIdx - PosIdx));
      if Length(CandUrl) > 52 then
        AddCandidate(EffQ, 'Google Images', AspectLbl, RecSize, CandUrl, CandUrl);
      PosIdx := EndIdx + 1;
    end;
  end;

  // 2. Automatic Web Images fallback (when Google requires JS) for "<tile_name> logo" / "<tile_name> banner"
  if (Cnt = 0) and ((ACancelFlag = nil) or (not ACancelFlag^)) then
  begin
    UrlStr := 'https://www.bing.com/images/async?q=' + EncQ + '&first=0&count=12&adlt=moderate';
    Html := DownloadUrlToString(UrlStr, 9, ACancelFlag);
    if Html <> '' then
    begin
      PosIdx := 1;
      while (Cnt < 12) do
      begin
        PosIdx := PosFrom('m="{', Html, PosIdx);
        if PosIdx = 0 then Break;
        Inc(PosIdx, 3);
        EndIdx := PosFrom('}"', Html, PosIdx);
        if EndIdx = 0 then Break;
        BlockStr := Copy(Html, PosIdx, EndIdx - PosIdx + 1);
        PosIdx := EndIdx + 2;

        JsonStr := DecodeHtmlBasic(BlockStr);
        Parsed := nil;
        try
          try
            Parsed := GetJSON(JsonStr);
            if Parsed is TJSONObject then
            begin
              Obj := TJSONObject(Parsed);
              MUrl := Trim(Obj.Get('murl', ''));
              TUrl := Trim(Obj.Get('turl', ''));
              NameStr := Trim(Obj.Get('t', ''));
              if Length(NameStr) > 56 then NameStr := Copy(NameStr, 1, 56);
              if MUrl = '' then MUrl := TUrl;
              if MUrl <> '' then
                AddCandidate(NameStr, 'Web Images', AspectLbl, RecSize, MUrl, TUrl);
            end;
          finally
            FreeAndNil(Parsed);
          end;
        except
          // Ignore malformed JSON metadata entry
        end;
      end;
    end;
  end;
end;

function DownloadCoverPreviewToTemp(const ImageUrl: string;
  ACancelFlag: PBoolean = nil): string;
const
  CACHE_EXTS: array[0..3] of string = ('.png', '.jpg', '.gif', '.bmp');
var
  CleanUrl, LowUrl, BaseName, DetExt, CacheDir, TmpFile, OutFile: string;
  K: Integer;
begin
  Result := '';
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  CleanUrl := Trim(ImageUrl);
  LowUrl := LowerCase(CleanUrl);
  if (Pos('http://', LowUrl) <> 1) and (Pos('https://', LowUrl) <> 1) then Exit;

  CacheDir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_cover_previews';
  ForceDirectories(CacheDir);
  BaseName := IncludeTrailingPathDelimiter(CacheDir) + 'prev_' + SimplePathHash(CleanUrl);

  for K := 0 to High(CACHE_EXTS) do
  begin
    OutFile := BaseName + CACHE_EXTS[K];
    if FileExists(OutFile) and (FileUtil.FileSize(OutFile) > 256) then
      Exit(OutFile);
  end;

  TmpFile := BaseName + '.dl';
  if DownloadUrlToFile(CleanUrl, TmpFile, 8, ACancelFlag) and (FileUtil.FileSize(TmpFile) > 256) then
  begin
    DetExt := DetectImageExtFromMagicBytes(TmpFile);
    if (DetExt = '.png') or (DetExt = '.jpg') or (DetExt = '.gif') or (DetExt = '.bmp') then
    begin
      OutFile := BaseName + DetExt;
      if FileExists(OutFile) then SysUtils.DeleteFile(OutFile);
      if RenameFile(TmpFile, OutFile) then
        Result := OutFile;
    end;
  end;
  if FileExists(TmpFile) then
    SysUtils.DeleteFile(TmpFile);
end;

function DownloadCoverImageToAssets(const ImageUrl, ItemHint: string;
  ACancelFlag: PBoolean = nil): string;
var
  CleanUrl, LowUrl, SafeHint, DetExt, CoversDir, BaseName, TmpFile, OutFile: string;
  I: Integer;
begin
  Result := '';
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  CleanUrl := Trim(ImageUrl);
  LowUrl := LowerCase(CleanUrl);
  if (Pos('http://', LowUrl) <> 1) and (Pos('https://', LowUrl) <> 1) then Exit;

  SafeHint := '';
  for I := 1 to Length(ItemHint) do
    if ItemHint[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      SafeHint := SafeHint + ItemHint[I]
    else if ItemHint[I] = ' ' then
      SafeHint := SafeHint + '_';
  if Length(SafeHint) > 28 then SafeHint := Copy(SafeHint, 1, 28);
  if SafeHint = '' then SafeHint := 'cover';

  CoversDir := GetUserDataDir + 'assets' + PathDelim + 'covers';
  ForceDirectories(CoversDir);
  BaseName := IncludeTrailingPathDelimiter(CoversDir) + SafeHint + '_' + SimplePathHash(CleanUrl);
  TmpFile := BaseName + '.dl';

  if DownloadUrlToFile(CleanUrl, TmpFile, 12, ACancelFlag) and (FileUtil.FileSize(TmpFile) > 256) then
  begin
    DetExt := DetectImageExtFromMagicBytes(TmpFile);
    if (DetExt = '.png') or (DetExt = '.jpg') or (DetExt = '.gif') or (DetExt = '.bmp') then
    begin
      OutFile := BaseName + DetExt;
      if FileExists(OutFile) then SysUtils.DeleteFile(OutFile);
      if RenameFile(TmpFile, OutFile) then
        Result := 'assets/covers/' + ExtractFileName(OutFile);
    end;
  end;
  if FileExists(TmpFile) then
    SysUtils.DeleteFile(TmpFile);
end;

procedure SortDiscoveredAppsAZ(var Apps: TDiscoveredAppArray);
  procedure QuickSort(L, R: Integer);
  var
    I, J: Integer;
    Pivot, Tmp: TDiscoveredApp;
  begin
    if L >= R then Exit;
    I := L;
    J := R;
    Pivot := Apps[(L + R) div 2];
    while I <= J do
    begin
      while AnsiCompareText(Apps[I].Name, Pivot.Name) < 0 do Inc(I);
      while AnsiCompareText(Apps[J].Name, Pivot.Name) > 0 do Dec(J);
      if I <= J then
      begin
        Tmp := Apps[I];
        Apps[I] := Apps[J];
        Apps[J] := Tmp;
        Inc(I);
        Dec(J);
      end;
    end;
    if L < J then QuickSort(L, J);
    if I < R then QuickSort(I, R);
  end;
begin
  if Length(Apps) > 1 then
    QuickSort(0, High(Apps));
end;

function DiscoverInstalledApps: TDiscoveredAppArray;
var
  Count: Integer;

  procedure AddApp(const AName, ACmd, AArgs, AIcon, ASrc, ACat: string);
  var
    K: Integer;
    CleanName: string;
  begin
    CleanName := Trim(AName);
    if (CleanName = '') or (Trim(ACmd) = '') then Exit;
    for K := 0 to Count - 1 do
      if (AnsiCompareText(Result[K].Name, CleanName) = 0) and
         (LowerCase(Result[K].Command) = LowerCase(ACmd)) then
        Exit;

    SetLength(Result, Count + 1);
    Result[Count].Name := CleanName;
    Result[Count].Command := ACmd;
    Result[Count].Args := AArgs;
    Result[Count].IconPath := AIcon;
    Result[Count].SourceFile := ASrc;
    Result[Count].Category := ACat;
    Inc(Count);
  end;

{$IFDEF WINDOWS}
  function HasAppName(const Apps: TDiscoveredAppArray; AppCount: Integer; const AName: string): Boolean;
  var
    K: Integer;
    CleanName: string;
  begin
    Result := False;
    CleanName := Trim(AName);
    if CleanName = '' then Exit;
    for K := 0 to AppCount - 1 do
      if AnsiCompareText(Apps[K].Name, CleanName) = 0 then
        Exit(True);
  end;
  procedure ScanWindowsStartMenuDir(const DirPath: string);
  var
    SR: TSearchRec;
    SL: IShellLinkW;
    PF: IPersistFile;
    TargetBuf, ArgsBuf, IconBuf: array[0..MAX_PATH] of WideChar;
    IconIdx: LongInt;
    FullPath, TargetStr, ArgsStr, IconStr: string;
  begin
    if (DirPath = '') or (not DirectoryExists(DirPath)) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(DirPath) + '*', faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        FullPath := IncludeTrailingPathDelimiter(DirPath) + SR.Name;
        if (SR.Attr and faDirectory) <> 0 then
          ScanWindowsStartMenuDir(FullPath)
        else if LowerCase(ExtractFileExt(SR.Name)) = '.lnk' then
        begin
          try
            SL := CreateComObject(CLSID_ShellLink) as IShellLinkW;
            PF := SL as IPersistFile;
            if Succeeded(PF.Load(PWideChar(WideString(FullPath)), STGM_READ)) then
            begin
              FillChar(TargetBuf, SizeOf(TargetBuf), 0);
              FillChar(ArgsBuf, SizeOf(ArgsBuf), 0);
              FillChar(IconBuf, SizeOf(IconBuf), 0);
              IconIdx := 0;
              SL.GetPath(@TargetBuf[0], MAX_PATH, nil, 0);
              SL.GetArguments(@ArgsBuf[0], MAX_PATH);
              SL.GetIconLocation(@IconBuf[0], MAX_PATH, @IconIdx);
              TargetStr := ExpandWinEnvVars(UTF8Encode(WideString(PWideChar(@TargetBuf[0]))));
              ArgsStr := UTF8Encode(WideString(PWideChar(@ArgsBuf[0])));
              IconStr := ExpandWinEnvVars(UTF8Encode(WideString(PWideChar(@IconBuf[0]))));
              if IconStr = '' then
              begin
                IconStr := TargetStr;
                IconIdx := 0;
              end;
              if (IconStr <> '') and (IconIdx <> 0) then
                IconStr := IconStr + ',' + IntToStr(IconIdx);

              if TargetStr <> '' then
                AddApp(
                  ChangeFileExt(SR.Name, ''),
                  TargetStr,
                  ArgsStr,
                  IconStr,
                  FullPath,
                  'Windows'
                );
            end;
          except
            // Ignore invalid or broken .lnk files
          end;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

  procedure ScanWindowsStartAppsUWP;
  var
    Ps1File, OutFile, LineStr, AppName, AppId, IconFile: string;
    SL, OutSL: TStringList;
    Proc: TProcess;
    I, P1, P2: Integer;
    RestStr: string;
  begin
    Ps1File := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'tvl_scan_startapps.ps1';
    OutFile := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'tvl_scan_startapps.txt';
    SL := TStringList.Create;
    OutSL := TStringList.Create;
    Proc := TProcess.Create(nil);
    try
      SL.Add('param([string]$OutPath)');
      SL.Add('$ErrorActionPreference = "SilentlyContinue"');
      SL.Add('$tab = [char]9');
      SL.Add('$pkgMap = @{}');
      SL.Add('foreach ($p in (Get-AppxPackage)) {');
      SL.Add('  if ($p.PackageFamilyName -and $p.InstallLocation) {');
      SL.Add('    $pkgMap[$p.PackageFamilyName] = $p.InstallLocation');
      SL.Add('  }');
      SL.Add('}');
      SL.Add('function Resolve-AppxLogo([string]$loc, [string]$rel) {');
      SL.Add('  if (-not $loc -or -not $rel) { return "" }');
      SL.Add('  $clean = $rel.Replace("/", "\").TrimStart("\")');
      SL.Add('  $full = Join-Path $loc $clean');
      SL.Add('  if (Test-Path -LiteralPath $full) { return $full }');
      SL.Add('  $dir = Split-Path -Path $full -Parent');
      SL.Add('  $base = [IO.Path]::GetFileNameWithoutExtension($full)');
      SL.Add('  $ext = [IO.Path]::GetExtension($full)');
      SL.Add('  if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return "" }');
      SL.Add('  $prefs = @(".scale-200", ".scale-150", ".scale-125", ".scale-100", ".targetsize-256_altform-unplated", ".targetsize-256", ".targetsize-96_altform-unplated", ".targetsize-96", ".targetsize-48_altform-unplated", ".targetsize-48")');
      SL.Add('  foreach ($q in $prefs) {');
      SL.Add('    $cand = Join-Path $dir ($base + $q + $ext)');
      SL.Add('    if (Test-Path -LiteralPath $cand) { return $cand }');
      SL.Add('  }');
      SL.Add('  $match = Get-ChildItem -LiteralPath $dir -Filter ($base + ".*" + $ext) -File | Where-Object { $_.Name -notlike "*contrast*" } | Sort-Object Length -Descending | Select-Object -First 1');
      SL.Add('  if ($match) { return $match.FullName }');
      SL.Add('  return ""');
      SL.Add('}');
      SL.Add('$lines = New-Object System.Collections.Generic.List[string]');
      SL.Add('foreach ($a in (Get-StartApps)) {');
      SL.Add('  $n = ($a.Name -replace "[\r\n\t]+", " ").Trim()');
      SL.Add('  $id = ($a.AppID -replace "[\r\n\t]+", "").Trim()');
      SL.Add('  if (-not $n -or -not $id) { continue }');
      SL.Add('  $icon = ""');
      SL.Add('  $bang = $id.IndexOf("!")');
      SL.Add('  if ($bang -gt 0) {');
      SL.Add('    $pfn = $id.Substring(0, $bang)');
      SL.Add('    $entryId = $id.Substring($bang + 1)');
      SL.Add('    $loc = $pkgMap[$pfn]');
      SL.Add('    if ($loc) {');
      SL.Add('      $rel = ""');
      SL.Add('      $man = Join-Path $loc "AppxManifest.xml"');
      SL.Add('      if (Test-Path -LiteralPath $man) {');
      SL.Add('        try {');
      SL.Add('          [xml]$xml = Get-Content -LiteralPath $man -Raw -Encoding UTF8');
      SL.Add('          $apps = $xml.Package.Applications.Application');
      SL.Add('          foreach ($appNode in $apps) {');
      SL.Add('            if ($appNode.Id -eq $entryId -or -not $rel) {');
      SL.Add('              $ve = $appNode.VisualElements');
      SL.Add('              if ($ve) {');
      SL.Add('                foreach ($attr in @("Square150x150Logo", "Square44x44Logo", "Square310x310Logo", "Square71x71Logo", "Logo")) {');
      SL.Add('                  if ($ve.$attr) { $rel = [string]$ve.$attr; break }');
      SL.Add('                }');
      SL.Add('              }');
      SL.Add('              if ($appNode.Id -eq $entryId -and $rel) { break }');
      SL.Add('            }');
      SL.Add('          }');
      SL.Add('          if (-not $rel -and $xml.Package.Properties -and $xml.Package.Properties.Logo) {');
      SL.Add('            $rel = [string]$xml.Package.Properties.Logo');
      SL.Add('          }');
      SL.Add('        } catch {}');
      SL.Add('      }');
      SL.Add('      if (-not $rel) {');
      SL.Add('        $mgc = Join-Path $loc "MicrosoftGame.config"');
      SL.Add('        if (Test-Path -LiteralPath $mgc) {');
      SL.Add('          try {');
      SL.Add('            [xml]$gxml = Get-Content -LiteralPath $mgc -Raw -Encoding UTF8');
      SL.Add('            $sv = $gxml.Game.ShellVisuals');
      SL.Add('            if ($sv) {');
      SL.Add('              foreach ($attr in @("Square150x150Logo", "StoreLogo", "Square44x44Logo")) {');
      SL.Add('                if ($sv.$attr) { $rel = [string]$sv.$attr; break }');
      SL.Add('              }');
      SL.Add('            }');
      SL.Add('          } catch {}');
      SL.Add('        }');
      SL.Add('      }');
      SL.Add('      if ($rel) { $icon = Resolve-AppxLogo $loc $rel }');
      SL.Add('    }');
      SL.Add('  }');
      SL.Add('  $lines.Add($n + $tab + $id + $tab + $icon)');
      SL.Add('}');
      SL.Add('$utf8 = New-Object System.Text.UTF8Encoding($false)');
      SL.Add('[IO.File]::WriteAllLines($OutPath, $lines, $utf8)');

      try
        SL.SaveToFile(Ps1File);
        if FileExists(OutFile) then SysUtils.DeleteFile(OutFile);
        Proc.Executable := 'powershell.exe';
        Proc.Parameters.Add('-NoProfile');
        Proc.Parameters.Add('-NonInteractive');
        Proc.Parameters.Add('-ExecutionPolicy');
        Proc.Parameters.Add('Bypass');
        Proc.Parameters.Add('-File');
        Proc.Parameters.Add(Ps1File);
        Proc.Parameters.Add(OutFile);
        Proc.Options := [poWaitOnExit, poNoConsole];
        Proc.Execute;

        if FileExists(OutFile) then
        begin
          OutSL.LoadFromFile(OutFile);
          for I := 0 to OutSL.Count - 1 do
          begin
            LineStr := OutSL[I];
            P1 := Pos(#9, LineStr);
            if P1 <= 1 then Continue;
            AppName := Trim(Copy(LineStr, 1, P1 - 1));
            RestStr := Copy(LineStr, P1 + 1, Length(LineStr));
            P2 := Pos(#9, RestStr);
            if P2 > 0 then
            begin
              AppId := Trim(Copy(RestStr, 1, P2 - 1));
              IconFile := Trim(Copy(RestStr, P2 + 1, Length(RestStr)));
            end
            else
            begin
              AppId := Trim(RestStr);
              IconFile := '';
            end;

            if (AppName = '') or (AppId = '') then Continue;
            // Skip entries already discovered as direct Win32 .lnk shortcuts
            if HasAppName(Result, Count, AppName) then Continue;

            if FileExists(AppId) and (LowerCase(ExtractFileExt(AppId)) = '.exe') then
            begin
              if IconFile = '' then IconFile := AppId;
              AddApp(AppName, AppId, '', IconFile, 'shell:AppsFolder\' + AppId, 'Windows');
            end
            else
              AddApp(
                AppName,
                'explorer.exe',
                'shell:AppsFolder\' + AppId,
                IconFile,
                'shell:AppsFolder\' + AppId,
                'Store / Xbox'
              );
          end;
        end;
      except
        // Ignore PowerShell discovery errors on restricted environments
      end;
    finally
      Proc.Free;
      OutSL.Free;
      SL.Free;
      if FileExists(Ps1File) then SysUtils.DeleteFile(Ps1File);
      if FileExists(OutFile) then SysUtils.DeleteFile(OutFile);
    end;
  end;
{$ELSE}
  function ReadDesktopBool(Ini: TIniFile; const Key: string): Boolean;
  var
    V: string;
  begin
    V := LowerCase(Trim(Ini.ReadString('Desktop Entry', Key, '')));
    Result := (V = 'true') or (V = '1');
  end;

  procedure ScanLinuxDesktopDir(const DirPath: string);
  var
    SR: TSearchRec;
    Ini: TIniFile;
    FullPath, AppName, RawExec, Cmd, Args, IconVal, CatVal: string;
  begin
    if not DirectoryExists(DirPath) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(DirPath) + '*.desktop', faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Attr and faDirectory) <> 0 then Continue;
        FullPath := IncludeTrailingPathDelimiter(DirPath) + SR.Name;
        try
          Ini := TIniFile.Create(FullPath);
          try
            if ReadDesktopBool(Ini, 'NoDisplay') or ReadDesktopBool(Ini, 'Hidden') then Continue;
            if Ini.ReadString('Desktop Entry', 'Type', '') <> 'Application' then Continue;
            AppName := Ini.ReadString('Desktop Entry', 'Name', '');
            RawExec := Ini.ReadString('Desktop Entry', 'Exec', '');
            IconVal := Ini.ReadString('Desktop Entry', 'Icon', '');
            CatVal := Ini.ReadString('Desktop Entry', 'Categories', 'App');
            if (AppName <> '') and StripDesktopExecPlaceholders(RawExec, Cmd, Args) then
              AddApp(AppName, Cmd, Args, ResolveLinuxIconPath(IconVal), FullPath, CatVal);
          finally
            Ini.Free;
          end;
        except
          // Ignore malformed or unreadable .desktop files
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
{$ENDIF}

begin
  Count := 0;
  SetLength(Result, 0);
  {$IFDEF WINDOWS}
  CoInitialize(nil);
  try
    ScanWindowsStartMenuDir(SysUtils.GetEnvironmentVariable('ProgramData') + '\Microsoft\Windows\Start Menu\Programs');
    ScanWindowsStartMenuDir(SysUtils.GetEnvironmentVariable('APPDATA') + '\Microsoft\Windows\Start Menu\Programs');
    ScanWindowsStartAppsUWP;
  finally
    CoUninitialize;
  end;
  {$ELSE}
  ScanLinuxDesktopDir('/usr/share/applications');
  ScanLinuxDesktopDir('/usr/local/share/applications');
  ScanLinuxDesktopDir('/var/lib/flatpak/exports/share/applications');
  ScanLinuxDesktopDir('/var/lib/snapd/desktop/applications');
  ScanLinuxDesktopDir(SysUtils.GetEnvironmentVariable('HOME') + '/.local/share/applications');
  ScanLinuxDesktopDir(SysUtils.GetEnvironmentVariable('HOME') + '/.local/share/flatpak/exports/share/applications');
  {$ENDIF}
  SortDiscoveredAppsAZ(Result);
end;

{ GitHub Latest Release Update Checker & Windows Auto-Updater }

function NormalizeVersionStr(const S: string): string;
var
  T: string;
begin
  T := Trim(S);
  while (Length(T) > 0) and ((T[1] = 'v') or (T[1] = 'V')) do
    Delete(T, 1, 1);
  Result := Trim(T);
end;

function ParseSemVerParts(const S: string; out P0, P1, P2, P3: Integer): Boolean;
var
  Clean: string;
  Parts: array[0..3] of Integer;
  I, PartIdx, NumVal: Integer;
  InDigits: Boolean;
begin
  P0 := 0; P1 := 0; P2 := 0; P3 := 0;
  Parts[0] := 0; Parts[1] := 0; Parts[2] := 0; Parts[3] := 0;
  Result := False;
  Clean := NormalizeVersionStr(S);
  if Clean = '' then Exit;

  PartIdx := 0;
  I := 1;
  while (I <= Length(Clean)) and (PartIdx <= 3) do
  begin
    NumVal := 0;
    InDigits := False;
    while (I <= Length(Clean)) and (Clean[I] in ['0'..'9']) do
    begin
      InDigits := True;
      NumVal := NumVal * 10 + (Ord(Clean[I]) - Ord('0'));
      Inc(I);
    end;
    if not InDigits then Break;
    Result := True;
    Parts[PartIdx] := NumVal;
    Inc(PartIdx);
    if (I <= Length(Clean)) and (Clean[I] = '.') then
      Inc(I)
    else
      Break;
  end;

  P0 := Parts[0];
  P1 := Parts[1];
  P2 := Parts[2];
  P3 := Parts[3];
end;

function CompareSemVer(const VerA, VerB: string): Integer;
var
  A0, A1, A2, A3, B0, B1, B2, B3: Integer;
  OkA, OkB: Boolean;
begin
  OkA := ParseSemVerParts(VerA, A0, A1, A2, A3);
  OkB := ParseSemVerParts(VerB, B0, B1, B2, B3);
  if (not OkA) or (not OkB) then
  begin
    Result := 0;
    Exit;
  end;
  if A0 <> B0 then begin if A0 > B0 then Exit(1) else Exit(-1); end;
  if A1 <> B1 then begin if A1 > B1 then Exit(1) else Exit(-1); end;
  if A2 <> B2 then begin if A2 > B2 then Exit(1) else Exit(-1); end;
  if A3 <> B3 then begin if A3 > B3 then Exit(1) else Exit(-1); end;
  Result := 0;
end;

function IsTrustedGitHubReleaseUrl(const AUrl: string): Boolean;
var
  L: string;
begin
  L := LowerCase(Trim(AUrl));
  Result :=
    (Pos('https://github.com/' + LowerCase(GITHUB_REPO) + '/releases/download/', L) = 1) or
    (Pos('https://objects.githubusercontent.com/', L) = 1) or
    (Pos('https://release-assets.githubusercontent.com/', L) = 1);
end;

function SanitizeUpdateFileName(const AName: string): string;
var
  BaseName: string;
  I: Integer;
begin
  BaseName := ExtractFileName(Trim(AName));
  Result := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'] then
      Result := Result + BaseName[I];
  if Result = '' then
    Result := 'TeleBento-Setup-win64.exe';
end;

function CheckGitHubLatestRelease(out Info: TUpdateCheckInfo;
  ACancelFlag: PBoolean = nil): Boolean;
var
  ApiUrl, RawJson, AssetName, LowerAsset, AssetUrl: string;
  Parsed, AssetsNode: TJSONData;
  Root, AssetObj: TJSONObject;
  AssetsArr: TJSONArray;
  I: Integer;
begin
  Result := False;
  Info := Default(TUpdateCheckInfo);
  Info.CurrentVersion := NormalizeVersionStr(APP_VERSION);
  Info.ReleasePageUrl := 'https://github.com/' + GITHUB_REPO + '/releases/latest';

  ApiUrl := 'https://api.github.com/repos/' + GITHUB_REPO + '/releases/latest';
  RawJson := DownloadUrlToString(ApiUrl, 10, ACancelFlag);
  if (ACancelFlag <> nil) and ACancelFlag^ then
  begin
    Info.ErrorMessage := 'Cancelled';
    Exit;
  end;
  if Trim(RawJson) = '' then
  begin
    Info.ErrorMessage := 'Unable to reach GitHub Releases API.';
    LogDiag('WARN', 'Update check failed: empty response from ' + ApiUrl);
    Exit;
  end;

  Parsed := nil;
  try
    try
      Parsed := GetJSON(RawJson);
      if not (Parsed is TJSONObject) then
      begin
        Info.ErrorMessage := 'Invalid JSON response from GitHub.';
        Exit;
      end;
      Root := TJSONObject(Parsed);
      Info.LatestVersion := NormalizeVersionStr(Root.Get('tag_name', ''));
      Info.ReleaseName := Trim(Root.Get('name', ''));
      if Info.ReleaseName = '' then
        Info.ReleaseName := 'TeleBento v' + Info.LatestVersion;
      Info.ReleaseNotes := Trim(Root.Get('body', ''));
      if Length(Info.ReleaseNotes) > 1200 then
        Info.ReleaseNotes := Copy(Info.ReleaseNotes, 1, 1200) + '...';
      if Trim(Root.Get('html_url', '')) <> '' then
        Info.ReleasePageUrl := Trim(Root.Get('html_url', ''));

      if Info.LatestVersion = '' then
      begin
        Info.ErrorMessage := 'No release tag found on GitHub.';
        Exit;
      end;

      AssetsNode := Root.Find('assets');
      if AssetsNode is TJSONArray then
      begin
        AssetsArr := TJSONArray(AssetsNode);
        for I := 0 to AssetsArr.Count - 1 do
        begin
          if not (AssetsArr.Items[I] is TJSONObject) then Continue;
          AssetObj := TJSONObject(AssetsArr.Items[I]);
          AssetName := Trim(AssetObj.Get('name', ''));
          LowerAsset := LowerCase(AssetName);
          AssetUrl := Trim(AssetObj.Get('browser_download_url', ''));
          if (LowerCase(ExtractFileExt(LowerAsset)) = '.exe') and
             IsTrustedGitHubReleaseUrl(AssetUrl) then
          begin
            if (Info.WindowsInstallerUrl = '') or
               ((Pos('setup', LowerAsset) > 0) and (Pos('win64', LowerAsset) > 0)) then
            begin
              Info.WindowsInstallerUrl := AssetUrl;
              Info.WindowsInstallerName := AssetName;
            end;
          end;
        end;
      end;

      Info.UpdateAvailable := CompareSemVer(Info.LatestVersion, Info.CurrentVersion) > 0;
      Info.Success := True;
      Result := True;
      LogDiag('INFO', 'Update check complete: current=' + Info.CurrentVersion +
        ', latest=' + Info.LatestVersion + ', available=' + BoolToStr(Info.UpdateAvailable, True));
    except
      on E: Exception do
      begin
        Info.ErrorMessage := E.Message;
        LogDiag('WARN', 'Update check JSON parse error: ' + E.Message);
        Result := False;
      end;
    end;
  finally
    Parsed.Free;
  end;
end;

function DownloadWindowsUpdateInstaller(const AUrl, AFileName: string;
  out SavedExePath, ErrMsg: string; ACancelFlag: PBoolean = nil): Boolean;
var
  SafeName, DestPath: string;
  FS: TFileStream;
  Sig: array[0..1] of AnsiChar;
begin
  Result := False;
  SavedExePath := '';
  ErrMsg := '';

  if not IsTrustedGitHubReleaseUrl(AUrl) then
  begin
    ErrMsg := 'Untrusted download URL.';
    LogDiag('ERROR', 'Blocked untrusted update URL: ' + AUrl);
    Exit;
  end;

  SafeName := SanitizeUpdateFileName(AFileName);
  if LowerCase(ExtractFileExt(SafeName)) <> '.exe' then
    SafeName := SafeName + '.exe';

  DestPath := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'TeleBento-Update-' + SafeName;
  if FileExists(DestPath) then
    SysUtils.DeleteFile(DestPath);

  if not DownloadUrlToFile(AUrl, DestPath, 240, ACancelFlag) then
  begin
    if (ACancelFlag <> nil) and ACancelFlag^ then
      ErrMsg := 'Download cancelled.'
    else
      ErrMsg := 'Failed to download installer from GitHub.';
    Exit;
  end;

  // Verify non-trivial file size and valid PE ("MZ") executable header
  if (not FileExists(DestPath)) or (FileUtil.FileSize(DestPath) < 65536) then
  begin
    ErrMsg := 'Downloaded installer appears incomplete.';
    SysUtils.DeleteFile(DestPath);
    Exit;
  end;

  Sig[0] := #0;
  Sig[1] := #0;
  try
    FS := TFileStream.Create(DestPath, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size >= 2 then
        FS.ReadBuffer(Sig[0], 2);
    finally
      FS.Free;
    end;
  except
    on E: Exception do
    begin
      ErrMsg := 'Unable to verify downloaded installer: ' + E.Message;
      SysUtils.DeleteFile(DestPath);
      Exit;
    end;
  end;

  if (Sig[0] <> 'M') or (Sig[1] <> 'Z') then
  begin
    ErrMsg := 'Downloaded file is not a valid Windows executable.';
    SysUtils.DeleteFile(DestPath);
    Exit;
  end;

  SavedExePath := DestPath;
  Result := True;
  LogDiag('INFO', 'Downloaded Windows update installer: ' + SavedExePath);
end;

function LaunchWindowsUpdateInstaller(const AInstallerPath: string;
  out ErrMsg: string): Boolean;
{$IFDEF WINDOWS}
var
  ResCode: PtrUInt;
  ParamsStr, WorkDir: string;
begin
  Result := False;
  ErrMsg := '';
  if (Trim(AInstallerPath) = '') or (not FileExists(AInstallerPath)) or
     (LowerCase(ExtractFileExt(AInstallerPath)) <> '.exe') then
  begin
    ErrMsg := 'Installer executable not found.';
    Exit;
  end;

  // Use ShellExecuteW so Windows handles UAC elevation cleanly when installed in Program Files.
  // Inno Setup TeleBento.iss relaunches TeleBento.exe automatically via skipifnotsilent [Run].
  ParamsStr := '/SILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS';
  WorkDir := ExtractFileDir(AInstallerPath);
  ResCode := PtrUInt(ShellExecuteW(
    0,
    'open',
    PWideChar(UnicodeString(AInstallerPath)),
    PWideChar(UnicodeString(ParamsStr)),
    PWideChar(UnicodeString(WorkDir)),
    SW_SHOWNORMAL
  ));
  if ResCode > 32 then
  begin
    LogDiag('INFO', 'Launched Windows update installer: ' + AInstallerPath);
    Result := True;
  end
  else
  begin
    ErrMsg := 'Windows could not launch the installer (code ' + IntToStr(ResCode) + ').';
    LogDiag('ERROR', 'LaunchWindowsUpdateInstaller failed: ' + ErrMsg);
  end;
end;
{$ELSE}
begin
  Result := False;
  ErrMsg := 'Automatic installation is supported on Windows only.';
end;
{$ENDIF}

{ TUpdateCheckThread }

constructor TUpdateCheckThread.CreateCheck;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FLock);
  FCancelFlag := False;
  FDone := False;
  FInfo := Default(TUpdateCheckInfo);
  Start;
end;

destructor TUpdateCheckThread.Destroy;
begin
  RequestCancel;
  WaitFor;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TUpdateCheckThread.RequestCancel;
begin
  FCancelFlag := True;
  Terminate;
end;

procedure TUpdateCheckThread.Execute;
var
  LocalInfo: TUpdateCheckInfo;
begin
  LocalInfo := Default(TUpdateCheckInfo);
  try
    CheckGitHubLatestRelease(LocalInfo, @FCancelFlag);
  except
    on E: Exception do
    begin
      LocalInfo.Success := False;
      LocalInfo.ErrorMessage := E.Message;
    end;
  end;
  EnterCriticalSection(FLock);
  try
    FInfo := LocalInfo;
    FDone := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TUpdateCheckThread.ReadResult(out ADone: Boolean; out AInfo: TUpdateCheckInfo);
begin
  EnterCriticalSection(FLock);
  try
    ADone := FDone;
    AInfo := FInfo;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

{ TUpdateDownloadThread }

constructor TUpdateDownloadThread.CreateDownload(const AUrl, AFileName: string);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FLock);
  FCancelFlag := False;
  FDone := False;
  FSuccess := False;
  FUrl := AUrl;
  FFileName := AFileName;
  FSavedPath := '';
  FErrorMsg := '';
  Start;
end;

destructor TUpdateDownloadThread.Destroy;
begin
  RequestCancel;
  WaitFor;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TUpdateDownloadThread.RequestCancel;
begin
  FCancelFlag := True;
  Terminate;
end;

procedure TUpdateDownloadThread.Execute;
var
  LocalOk: Boolean;
  LocalPath, LocalErr: string;
begin
  LocalOk := False;
  LocalPath := '';
  LocalErr := '';
  try
    LocalOk := DownloadWindowsUpdateInstaller(FUrl, FFileName, LocalPath, LocalErr, @FCancelFlag);
  except
    on E: Exception do
    begin
      LocalOk := False;
      LocalErr := E.Message;
    end;
  end;
  EnterCriticalSection(FLock);
  try
    FSuccess := LocalOk;
    FSavedPath := LocalPath;
    FErrorMsg := LocalErr;
    FDone := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TUpdateDownloadThread.ReadStatus(out ADone, ASuccess, AWasCancelled: Boolean;
  out ASavedPath, AErrMsg: string);
begin
  EnterCriticalSection(FLock);
  try
    ADone := FDone;
    ASuccess := FSuccess;
    AWasCancelled := FCancelFlag;
    ASavedPath := FSavedPath;
    AErrMsg := FErrorMsg;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

end.
