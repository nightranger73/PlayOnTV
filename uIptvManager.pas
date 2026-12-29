{ ============================================================================
  uIptvManager.pas
  Native multi-provider IPTV playlist + XMLTV EPG manager for TeleBento.
  - Providers:
      * 'freetv'  : Free-TV/IPTV curated playlists (auto-fallback to iptv-org)
      * 'iptvorg' : iptv-org country/global playlists (auto-fallback to Free-TV)
      * 'both'    : Free-TV + iptv-org merged & deduplicated
      * 'custom'  : User-imported local .m3u/.m3u8 file or remote http(s) URL
  - Optional FAST channels integration (enabled by default):
      * Pluto TV        (i.mjh.nz M3U8 + XMLTV EPG)
      * Samsung TV Plus (i.mjh.nz M3U8 + XMLTV EPG)
      * Rakuten TV      (extracted from iptv-org + optional dedicated feed)
  - Local disk cache under <UserDataDir>/iptv_cache/ for instant startup.
  - Background fetch thread (curl + gzip/zstream) so playback & UI never block.
  - Fast single-pass streaming XMLTV parser with multi-source EPG merging.
  ============================================================================ }
unit uIptvManager;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, Process, SyncObjs, Math, zstream, FileUtil,
  FPImage, FPReadPNG, FPReadJPEG, FPReadBMP, FPReadGIF,
  uTypes, uI18n;

type
  TIptvCountryPreset = record
    Code: string;          // 'italy', 'germany', ...
    Iso2: string;          // 'it', 'de', ..., 'all'
    DisplayName: string;   // 'Italy', 'Germany', ...
    NativeLabel: string;   // 'Italia', 'Deutschland', ...
    FreeTvM3uUrl: string;
    IptvOrgM3uUrl: string;
    EpgUrl: string;
    PlutoM3uUrl: string;
    PlutoEpgUrl: string;
    SamsungM3uUrl: string;
    SamsungEpgUrl: string;
    RakutenM3uUrl: string;
  end;

  TIptvChannel = record
    Number: Integer;
    Id: string;          // Stable key (tvg-id, channel-id, or normalized name)
    Name: string;
    TvgId: string;
    NormKey: string;
    GroupTitle: string;
    PlatformTag: string; // 'tv', 'pluto', 'samsung', 'rakuten'
    LogoUrl: string;
    StreamUrl: string;
    UserAgent: string;
    Referer: string;
  end;
  TIptvChannelArray = array of TIptvChannel;

  TIptvProgramme = record
    StartUtc: Int64;
    StopUtc: Int64;
    Title: string;
    Desc: string;
    Category: string;
  end;
  TIptvProgrammeArray = array of TIptvProgramme;

  TIptvManager = class;

  TIptvLogoReq = record
    Url: string;
    W: Integer;
    H: Integer;
  end;

  TIptvLogoCache = class;

  TIptvLogoWorker = class(TThread)
  private
    FOwner: TIptvLogoCache;
    FCancelReq: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TIptvLogoCache);
    procedure RequestCancel;
  end;

  TIptvLogoCache = class
  private
    FLock: TCriticalSection;
    FQueue: array of TIptvLogoReq;
    FFailedUrls: TStringList;
    FReadyKeys: TStringList;
    FHasUpdates: Boolean;
    FWorker: TIptvLogoWorker;
    FLogoDir: string;
    function PopNextRequest(out AReq: TIptvLogoReq): Boolean;
    procedure MarkFailed(const AUrl: string);
    procedure MarkReady(const AKey: string);
  public
    constructor Create;
    destructor Destroy; override;
    function TryGetLogoBgra(const AUrl: string; AW, AH: Integer; out ABgraPath: string): Boolean;
    function ConsumeUpdates: Boolean;
  end;

  TIptvFetchThread = class(TThread)
  private
    FCountryCode: string;
    FProviderCode: string;
    FIncludeFast: Boolean;
    FCustomPlaylist: string;
    FCustomEpgUrl: string;
    FForceRefresh: Boolean;
    FCancelReq: Boolean;
    FM3uReady: Boolean;
    FEpgReady: Boolean;
    FUsedFallback: Boolean;
    FFallbackNotice: string;
    FErrorMsg: string;
    FChannels: TIptvChannelArray;
    FEpgByChannel: array of TIptvProgrammeArray;
  protected
    procedure Execute; override;
  public
    constructor Create(const ACountryCode, AProviderCode: string; AIncludeFast: Boolean;
      const ACustomPlaylist, ACustomEpgUrl: string; AForceRefresh: Boolean);
    procedure RequestCancel;
    property CountryCode: string read FCountryCode;
    property ProviderCode: string read FProviderCode;
    property M3uReady: Boolean read FM3uReady;
    property EpgReady: Boolean read FEpgReady;
    property UsedFallback: Boolean read FUsedFallback;
    property FallbackNotice: string read FFallbackNotice;
    property ErrorMsg: string read FErrorMsg;
    property Channels: TIptvChannelArray read FChannels;
    function ExtractEpgForChannel(AIdx: Integer): TIptvProgrammeArray;
  end;

  TIptvManager = class
  private
    FCountryCode: string;
    FProviderCode: string;
    FIncludeFast: Boolean;
    FCustomPlaylist: string;
    FCustomEpgUrl: string;
    FChannels: TIptvChannelArray;
    FEpg: array of TIptvProgrammeArray;
    FThread: TIptvFetchThread;
    FLoadingM3u: Boolean;
    FLoadingEpg: Boolean;
    FLastError: string;
    FLastNotice: string;
    FDataRevision: Integer;
    procedure CancelActiveFetch;
  public
    constructor Create;
    destructor Destroy; override;
    procedure LoadSource(const ACountryCode, AProviderCode: string; AIncludeFast: Boolean;
      const ACustomPlaylist, ACustomEpgUrl: string; AForceRefresh: Boolean = False);
    procedure LoadCountry(const ACountryCode: string; AForceRefresh: Boolean = False);
    function PollFetchCompletion: Boolean; // returns True when new M3U/EPG data arrived
    function ChannelCount: Integer;
    function GetChannel(AIdx: Integer): TIptvChannel;
    function FindChannelIndexById(const AChannelId: string): Integer;
    function FindChannelIndexByNumber(ANumber: Integer): Integer;
    procedure GetNowAndNext(AIdx: Integer; ANowUtc: Int64;
      out ANowProg: TIptvProgramme; out AHasNow: Boolean;
      out ANextProg: TIptvProgramme; out AHasNext: Boolean);
    function GetProgrammesInWindow(AIdx: Integer; AWinStartUtc, AWinEndUtc: Int64): TIptvProgrammeArray;
    property CountryCode: string read FCountryCode;
    property ProviderCode: string read FProviderCode;
    property IncludeFast: Boolean read FIncludeFast;
    property CustomPlaylist: string read FCustomPlaylist;
    property CustomEpgUrl: string read FCustomEpgUrl;
    property LoadingM3u: Boolean read FLoadingM3u;
    property LoadingEpg: Boolean read FLoadingEpg;
    property LastError: string read FLastError;
    property LastNotice: string read FLastNotice;
    property DataRevision: Integer read FDataRevision;
  end;

const
  IPTV_COUNTRY_COUNT = 16;
  IPTV_COUNTRIES: array[0..IPTV_COUNTRY_COUNT - 1] of TIptvCountryPreset = (
    (Code: 'italy';       Iso2: 'it';  DisplayName: 'Italy';          NativeLabel: 'Italia';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_italy.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/it.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_IT1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/it.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/it.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/it.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/it.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'germany';     Iso2: 'de';  DisplayName: 'Germany';        NativeLabel: 'Deutschland';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_germany.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/de.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/de.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/de.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/de.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/de.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'france';      Iso2: 'fr';  DisplayName: 'France';         NativeLabel: 'France';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_france.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/fr.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_FR1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/fr.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/fr.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/fr.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/fr.xml.gz';
     RakutenM3uUrl: 'https://www.apsattv.com/rakuten_fr.m3u'),
    (Code: 'spain';       Iso2: 'es';  DisplayName: 'Spain';          NativeLabel: 'España';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_spain.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/es.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_ES1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/es.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/es.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/es.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/es.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'uk';          Iso2: 'gb';  DisplayName: 'United Kingdom'; NativeLabel: 'United Kingdom';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_uk.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/gb.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/gb.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/gb.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/gb.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/gb.xml.gz';
     RakutenM3uUrl: 'https://www.apsattv.com/rakuten_uk.m3u'),
    (Code: 'usa';         Iso2: 'us';  DisplayName: 'United States';  NativeLabel: 'United States';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_usa.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/us.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/us.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/us.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/us.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/us.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'switzerland'; Iso2: 'ch';  DisplayName: 'Switzerland';    NativeLabel: 'Schweiz / Suisse';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_switzerland.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/ch.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_CH1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/ch.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/ch.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/ch.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/ch.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'austria';     Iso2: 'at';  DisplayName: 'Austria';        NativeLabel: 'Österreich';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_austria.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/at.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_AT1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/at.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/at.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/at.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/at.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'portugal';    Iso2: 'pt';  DisplayName: 'Portugal';       NativeLabel: 'Portugal';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_portugal.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/pt.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_PT1.xml.gz';
     PlutoM3uUrl:   '';
     PlutoEpgUrl:   '';
     SamsungM3uUrl: '';
     SamsungEpgUrl: '';
     RakutenM3uUrl: ''),
    (Code: 'netherlands'; Iso2: 'nl';  DisplayName: 'Netherlands';    NativeLabel: 'Nederland';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_netherlands.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/nl.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_NL1.xml.gz';
     PlutoM3uUrl:   '';
     PlutoEpgUrl:   '';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/nl.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/nl.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'belgium';     Iso2: 'be';  DisplayName: 'Belgium';        NativeLabel: 'België / Belgique';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_belgium.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/be.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_BE1.xml.gz';
     PlutoM3uUrl:   '';
     PlutoEpgUrl:   '';
     SamsungM3uUrl: '';
     SamsungEpgUrl: '';
     RakutenM3uUrl: ''),
    (Code: 'poland';      Iso2: 'pl';  DisplayName: 'Poland';         NativeLabel: 'Polska';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_poland.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/pl.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_PL1.xml.gz';
     PlutoM3uUrl:   '';
     PlutoEpgUrl:   '';
     SamsungM3uUrl: '';
     SamsungEpgUrl: '';
     RakutenM3uUrl: ''),
    (Code: 'brazil';      Iso2: 'br';  DisplayName: 'Brazil';         NativeLabel: 'Brasil';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_brazil.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/br.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_BR1.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/br.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/br.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/br.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/br.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'canada';      Iso2: 'ca';  DisplayName: 'Canada';         NativeLabel: 'Canada';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_canada.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/ca.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_CA2.xml.gz';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/ca.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/ca.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/ca.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/ca.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'australia';   Iso2: 'au';  DisplayName: 'Australia';      NativeLabel: 'Australia';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_australia.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/countries/au.m3u';
     EpgUrl:        'https://epgshare01.online/epgshare01/epg_ripper_AU1.xml.gz';
     PlutoM3uUrl:   '';
     PlutoEpgUrl:   '';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/au.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/au.xml.gz';
     RakutenM3uUrl: ''),
    (Code: 'all';         Iso2: 'all'; DisplayName: 'All Countries (Global)'; NativeLabel: 'Global';
     FreeTvM3uUrl:  'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8';
     IptvOrgM3uUrl: 'https://iptv-org.github.io/iptv/index.m3u';
     EpgUrl:        '';
     PlutoM3uUrl:   'https://i.mjh.nz/PlutoTV/all.m3u8';
     PlutoEpgUrl:   'https://i.mjh.nz/PlutoTV/all.xml.gz';
     SamsungM3uUrl: 'https://i.mjh.nz/SamsungTVPlus/all.m3u8';
     SamsungEpgUrl: 'https://i.mjh.nz/SamsungTVPlus/all.xml.gz';
     RakutenM3uUrl: '')
  );

  IPTV_PROVIDER_COUNT = 4;
  IPTV_PROVIDERS: array[0..IPTV_PROVIDER_COUNT - 1] of string = (
    'freetv', 'iptvorg', 'both', 'custom'
  );

function GetIptvCacheDir: string;
function ResolveIptvCountryCode(const RawCode: string): string;
function GetIptvCountryIndex(const ACode: string): Integer;
function GetIptvCountryLabel(const ACode: string): string;
function CycleIptvCountryCode(const Current: string; Delta: Integer = 1; IncludeAuto: Boolean = False): string;
function NormalizeIptvProviderCode(const Raw: string): string;
function GetIptvProviderLabel(const ACode: string; AShortBadge: Boolean = False): string;
function CycleIptvProviderCode(const Current: string; Delta: Integer = 1;
  IncludeDefault: Boolean = False; AllowCustom: Boolean = True): string;
function GetIptvPlatformLabel(const ATag: string; AShort: Boolean = False): string;
function NormalizeIptvMatchKey(const S: string): string;
function ParseM3uPlaylistFileEx(const AFilePath: string; out AHeaderEpgUrl: string): TIptvChannelArray;
function ParseM3uPlaylistFile(const AFilePath: string): TIptvChannelArray;
procedure ParseXmltvFileForChannels(const AXmlFilePath: string; const AChannels: TIptvChannelArray;
  var AEpgOut: array of TIptvProgrammeArray; AMergeOnlyEmpty: Boolean = False; ACancelFlag: PBoolean = nil);
function UtcNowUnix: Int64;
function FormatLocalTimeHHMM(AUtcSec: Int64): string;

implementation

uses
  StrUtils;

const
  CACHE_TTL_HOURS = 6.0;
  LOGO_CACHE_TTL_HOURS = 168.0; // 7 days for channel logos

function GetIptvCacheDir: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'iptv_cache' + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(Result));
end;

function GetIptvLogoCacheDir: string;
begin
  Result := GetIptvCacheDir + 'logos' + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(Result));
end;

function SimpleHash8(const S: string): string;
var
  H: DWord;
  I: Integer;
begin
  H := 2166136261;
  for I := 1 to Length(S) do
    H := (H xor Byte(S[I])) * 16777619;
  Result := LowerCase(IntToHex(H, 8));
end;

function IsRemoteUrl(const S: string): Boolean;
var
  Low: string;
begin
  Low := LowerCase(Trim(S));
  Result := (Pos('http://', Low) = 1) or (Pos('https://', Low) = 1);
end;

function UtcNowUnix: Int64;
begin
  Result := DateTimeToUnix(LocalTimeToUniversal(Now), False);
end;

function FormatLocalTimeHHMM(AUtcSec: Int64): string;
var
  LocalDT: TDateTime;
begin
  if AUtcSec <= 0 then Exit('--:--');
  LocalDT := UniversalTimeToLocal(UnixToDateTime(AUtcSec, False));
  Result := FormatDateTime('hh:nn', LocalDT);
end;

function ResolveIptvCountryCode(const RawCode: string): string;
var
  Clean, Lang: string;
  I: Integer;
begin
  Clean := LowerCase(Trim(RawCode));
  if (Clean <> '') and (Clean <> 'auto') then
  begin
    for I := 0 to IPTV_COUNTRY_COUNT - 1 do
      if IPTV_COUNTRIES[I].Code = Clean then
        Exit(Clean);
  end;
  Lang := LowerCase(Trim(I18n.ActiveLanguage));
  if Lang = 'it' then Exit('italy');
  if Lang = 'de' then Exit('germany');
  if Lang = 'fr' then Exit('france');
  if Lang = 'es' then Exit('spain');
  if Lang = 'pt-pt' then Exit('portugal');
  Result := 'italy';
end;

function GetIptvCountryIndex(const ACode: string): Integer;
var
  Res: string;
  I: Integer;
begin
  Res := ResolveIptvCountryCode(ACode);
  for I := 0 to IPTV_COUNTRY_COUNT - 1 do
    if IPTV_COUNTRIES[I].Code = Res then
      Exit(I);
  Result := 0;
end;

function GetIptvCountryLabel(const ACode: string): string;
var
  Clean: string;
  Idx: Integer;
begin
  Clean := LowerCase(Trim(ACode));
  if (Clean = '') or (Clean = 'auto') then
  begin
    Idx := GetIptvCountryIndex('auto');
    Result := I18n.Fmt('iptv.countryAuto', ['country', IPTV_COUNTRIES[Idx].DisplayName]);
    if (Result = '') or (Pos('iptv.countryAuto', Result) > 0) then
      Result := 'Auto (' + IPTV_COUNTRIES[Idx].DisplayName + ')';
    Exit;
  end;
  Idx := GetIptvCountryIndex(Clean);
  Result := IPTV_COUNTRIES[Idx].DisplayName;
end;

function CycleIptvCountryCode(const Current: string; Delta: Integer = 1; IncludeAuto: Boolean = False): string;
var
  Clean: string;
  Idx, Total, I: Integer;
begin
  Clean := LowerCase(Trim(Current));
  if IncludeAuto then
  begin
    Total := IPTV_COUNTRY_COUNT + 1;
    Idx := 0;
    if (Clean <> '') and (Clean <> 'auto') then
      for I := 0 to IPTV_COUNTRY_COUNT - 1 do
        if IPTV_COUNTRIES[I].Code = Clean then
        begin
          Idx := I + 1;
          Break;
        end;
    Idx := ((Idx + Delta) mod Total + Total) mod Total;
    if Idx = 0 then Result := 'auto'
    else Result := IPTV_COUNTRIES[Idx - 1].Code;
  end
  else
  begin
    Idx := GetIptvCountryIndex(Clean);
    Idx := ((Idx + Delta) mod IPTV_COUNTRY_COUNT + IPTV_COUNTRY_COUNT) mod IPTV_COUNTRY_COUNT;
    Result := IPTV_COUNTRIES[Idx].Code;
  end;
end;

function NormalizeIptvProviderCode(const Raw: string): string;
var
  Clean: string;
begin
  Clean := LowerCase(Trim(Raw));
  if (Clean = 'freetv') or (Clean = 'iptvorg') or (Clean = 'both') or (Clean = 'custom') then
    Result := Clean
  else
    Result := 'freetv';
end;

function GetIptvProviderLabel(const ACode: string; AShortBadge: Boolean = False): string;
var
  Clean: string;
begin
  Clean := LowerCase(Trim(ACode));
  if Clean = '' then
  begin
    Result := I18n.T('editor.fieldLiveTvDefault');
    if (Result = '') or (Pos('editor.', Result) > 0) then Result := 'Default (from Settings)';
    Exit;
  end;
  if Clean = 'iptvorg' then
  begin
    if AShortBadge then Exit('IPTV-ORG');
    Result := I18n.T('iptv.providerIptvOrg');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'iptv-org';
  end
  else if Clean = 'both' then
  begin
    if AShortBadge then Exit('FREE-TV + ORG');
    Result := I18n.T('iptv.providerBoth');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Free-TV + iptv-org';
  end
  else if Clean = 'custom' then
  begin
    if AShortBadge then Exit('CUSTOM M3U');
    Result := I18n.T('iptv.providerCustom');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Custom Playlist (M3U)';
  end
  else
  begin
    if AShortBadge then Exit('FREE-TV');
    Result := I18n.T('iptv.providerFreeTv');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Free-TV';
  end;
end;

function CycleIptvProviderCode(const Current: string; Delta: Integer = 1;
  IncludeDefault: Boolean = False; AllowCustom: Boolean = True): string;
var
  Opts: array of string;
  Clean: string;
  I, Idx, Total: Integer;
begin
  SetLength(Opts, 0);
  if IncludeDefault then
  begin
    SetLength(Opts, Length(Opts) + 1);
    Opts[High(Opts)] := '';
  end;
  for I := 0 to IPTV_PROVIDER_COUNT - 1 do
  begin
    if (IPTV_PROVIDERS[I] = 'custom') and (not AllowCustom) then Continue;
    SetLength(Opts, Length(Opts) + 1);
    Opts[High(Opts)] := IPTV_PROVIDERS[I];
  end;
  Total := Length(Opts);
  if Total = 0 then Exit('freetv');

  Clean := LowerCase(Trim(Current));
  Idx := 0;
  for I := 0 to Total - 1 do
    if Opts[I] = Clean then
    begin
      Idx := I;
      Break;
    end;
  Idx := ((Idx + Delta) mod Total + Total) mod Total;
  Result := Opts[Idx];
end;

function GetIptvPlatformLabel(const ATag: string; AShort: Boolean = False): string;
var
  Clean: string;
begin
  Clean := LowerCase(Trim(ATag));
  if Clean = 'fav' then
  begin
    if AShort then
    begin
      Result := I18n.T('iptv.filterFavShort');
      if (Result = '') or (Pos('iptv.', Result) > 0) then Result := '★ Fav';
      Exit;
    end;
    Result := I18n.T('iptv.filterFavorites');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := '★ Favorites';
  end
  else if Clean = 'tv' then
  begin
    Result := I18n.T('iptv.filterTv');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'TV';
  end
  else if Clean = 'pluto' then
  begin
    if AShort then Exit('Pluto');
    Result := I18n.T('iptv.filterPluto');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Pluto TV';
  end
  else if Clean = 'samsung' then
  begin
    if AShort then Exit('Samsung');
    Result := I18n.T('iptv.filterSamsung');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Samsung TV+';
  end
  else if Clean = 'rakuten' then
  begin
    if AShort then Exit('Rakuten');
    Result := I18n.T('iptv.filterRakuten');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'Rakuten TV';
  end
  else
  begin
    Result := I18n.T('iptv.filterAll');
    if (Result = '') or (Pos('iptv.', Result) > 0) then Result := 'All';
  end;
end;

function DetectChannelPlatformTag(const AName, AGroup, ATvgId, AUrl: string): string;
var
  Combined: string;
begin
  Combined := LowerCase(AName + ' ' + AGroup + ' ' + ATvgId + ' ' + AUrl);
  if (Pos('pluto', Combined) > 0) then Exit('pluto');
  if (Pos('rakuten', Combined) > 0) then Exit('rakuten');
  if (Pos('samsung', Combined) > 0) or (Pos('tvplus', Combined) > 0) then Exit('samsung');
  Result := 'tv';
end;

function GetIptvOrgStreamPrefix(const AIso2: string): string;
var
  Low: string;
begin
  Low := LowerCase(Trim(AIso2));
  if Low = 'all' then Exit('');
  if Low = 'gb' then Exit('uk');
  Result := Low;
end;

function NormalizeIptvMatchKey(const S: string): string;
var
  Low, Clean: string;
  I, P1, P2: Integer;
  Ch: Char;
begin
  Low := LowerCase(Trim(S));
  while True do
  begin
    P1 := Pos('[', Low);
    P2 := Pos(']', Low);
    if (P1 > 0) and (P2 > P1) then Delete(Low, P1, P2 - P1 + 1)
    else Break;
  end;
  while True do
  begin
    P1 := Pos('(', Low);
    P2 := Pos(')', Low);
    if (P1 > 0) and (P2 > P1) then Delete(Low, P1, P2 - P1 + 1)
    else Break;
  end;
  P1 := Pos('.', Low);
  if (P1 > 2) and (Length(Low) - P1 <= 4) then
    Low := Copy(Low, 1, P1 - 1);

  Low := StringReplace(Low, ' full hd', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' uhd', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' fhd', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' hd', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' sd', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' 4k', '', [rfReplaceAll]);
  Low := StringReplace(Low, ' italia', '', [rfReplaceAll]);

  Clean := '';
  for I := 1 to Length(Low) do
  begin
    Ch := Low[I];
    if Ch in ['a'..'z', '0'..'9', '+'] then
      Clean := Clean + Ch;
  end;
  if (Length(Clean) > 4) and (Copy(Clean, Length(Clean) - 1, 2) = 'hd') then
    Delete(Clean, Length(Clean) - 1, 2);
  Result := Clean;
end;

function ExtractM3uAttr(const Line, AttrName: string): string;
var
  Needle, LowLine: string;
  P, PEnd: Integer;
begin
  Result := '';
  Needle := LowerCase(AttrName) + '="';
  LowLine := LowerCase(Line);
  P := Pos(Needle, LowLine);
  if P <= 0 then Exit;
  P := P + Length(Needle);
  PEnd := PosEx('"', Line, P);
  if PEnd > P then
    Result := Copy(Line, P, PEnd - P);
end;

function ExtractPipeParam(const Extra, KeyName: string): string;
var
  LowExtra, Needle: string;
  P, AmpPos: Integer;
begin
  Result := '';
  LowExtra := LowerCase(Extra);
  Needle := LowerCase(KeyName) + '=';
  P := Pos(Needle, LowExtra);
  if P <= 0 then Exit;
  P := P + Length(Needle);
  AmpPos := PosEx('&', Extra, P);
  if AmpPos > P then
    Result := Trim(Copy(Extra, P, AmpPos - P))
  else
    Result := Trim(Copy(Extra, P, Length(Extra)));
end;

function ParseM3uPlaylistFileEx(const AFilePath: string; out AHeaderEpgUrl: string): TIptvChannelArray;
var
  SL: TStringList;
  I, CommaPos, PipePos, Cnt: Integer;
  Line, LowLine, CurName, CurTvgId, CurChanId, CurGroup, CurLogo, CurUA, CurRef: string;
  StreamU, LowU, Extra, OptLine, HdrEpg: string;
  InItem: Boolean;
begin
  SetLength(Result, 0);
  AHeaderEpgUrl := '';
  if not FileExists(AFilePath) then Exit;

  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(AFilePath);
    except
      Exit;
    end;

    InItem := False;
    CurName := '';
    CurTvgId := '';
    CurChanId := '';
    CurGroup := '';
    CurLogo := '';
    CurUA := '';
    CurRef := '';
    Cnt := 0;

    for I := 0 to SL.Count - 1 do
    begin
      Line := Trim(SL[I]);
      if Line = '' then Continue;
      if (I = 0) and (Length(Line) >= 3) and (Line[1] = #$EF) and (Line[2] = #$BB) and (Line[3] = #$BF) then
        Delete(Line, 1, 3);

      LowLine := LowerCase(Line);
      if Pos('#extm3u', LowLine) = 1 then
      begin
        HdrEpg := Trim(ExtractM3uAttr(Line, 'url-tvg'));
        if HdrEpg = '' then HdrEpg := Trim(ExtractM3uAttr(Line, 'x-tvg-url'));
        if HdrEpg <> '' then
        begin
          // If comma-separated multiple URLs, pick the first valid one
          CommaPos := Pos(',', HdrEpg);
          if CommaPos > 0 then HdrEpg := Trim(Copy(HdrEpg, 1, CommaPos - 1));
          AHeaderEpgUrl := HdrEpg;
        end;
        Continue;
      end;

      if Pos('#extinf', LowLine) = 1 then
      begin
        CurTvgId := Trim(ExtractM3uAttr(Line, 'tvg-id'));
        CurChanId := Trim(ExtractM3uAttr(Line, 'channel-id'));
        if (CurTvgId = '') and (CurChanId <> '') then
          CurTvgId := CurChanId;
        CurLogo := Trim(ExtractM3uAttr(Line, 'tvg-logo'));
        CurGroup := Trim(ExtractM3uAttr(Line, 'group-title'));
        CurUA := Trim(ExtractM3uAttr(Line, 'http-user-agent'));
        CurRef := Trim(ExtractM3uAttr(Line, 'http-referrer'));
        if CurRef = '' then CurRef := Trim(ExtractM3uAttr(Line, 'http-referer'));
        CommaPos := RPos(',', Line);
        if CommaPos > 0 then
          CurName := Trim(Copy(Line, CommaPos + 1, Length(Line)))
        else
          CurName := Trim(ExtractM3uAttr(Line, 'tvg-name'));
        if CurName = '' then CurName := 'Channel ' + IntToStr(Cnt + 1);
        InItem := True;
      end
      else if Pos('#extvlcopt:', LowLine) = 1 then
      begin
        OptLine := Copy(Line, 12, Length(Line));
        if Pos('http-user-agent=', LowerCase(OptLine)) = 1 then
          CurUA := Trim(Copy(OptLine, 17, Length(OptLine)))
        else if Pos('http-referrer=', LowerCase(OptLine)) = 1 then
          CurRef := Trim(Copy(OptLine, 15, Length(OptLine)))
        else if Pos('http-referer=', LowerCase(OptLine)) = 1 then
          CurRef := Trim(Copy(OptLine, 14, Length(OptLine)));
      end
      else if Pos('#kodiprop:inputstream.adaptive.stream_headers=', LowLine) = 1 then
      begin
        Extra := Copy(Line, 47, Length(Line));
        if CurUA = '' then CurUA := ExtractPipeParam(Extra, 'user-agent');
        if CurRef = '' then CurRef := ExtractPipeParam(Extra, 'referer');
        if CurRef = '' then CurRef := ExtractPipeParam(Extra, 'referrer');
      end
      else if Line[1] = '#' then
      begin
        Continue;
      end
      else if InItem then
      begin
        StreamU := Line;
        PipePos := Pos('|', StreamU);
        if PipePos > 0 then
        begin
          Extra := Copy(StreamU, PipePos + 1, Length(StreamU));
          StreamU := Trim(Copy(StreamU, 1, PipePos - 1));
          if CurUA = '' then CurUA := ExtractPipeParam(Extra, 'user-agent');
          if CurRef = '' then CurRef := ExtractPipeParam(Extra, 'referer');
          if CurRef = '' then CurRef := ExtractPipeParam(Extra, 'referrer');
        end;

        LowU := LowerCase(StreamU);
        if (Pos('http://', LowU) = 1) or
           (Pos('https://', LowU) = 1) or
           (Pos('rtmp://', LowU) = 1) or
           (Pos('rtsp://', LowU) = 1) or
           (Pos('udp://', LowU) = 1) or
           (Pos('rtp://', LowU) = 1) or
           (Pos('file://', LowU) = 1) or
           FileExists(StreamU) then
        begin
          Inc(Cnt);
          SetLength(Result, Cnt);
          Result[Cnt - 1].Number := Cnt;
          Result[Cnt - 1].Name := CurName;
          Result[Cnt - 1].TvgId := CurTvgId;
          if CurTvgId <> '' then
            Result[Cnt - 1].Id := LowerCase(CurTvgId)
          else
            Result[Cnt - 1].Id := NormalizeIptvMatchKey(CurName);
          if Result[Cnt - 1].Id = '' then
            Result[Cnt - 1].Id := 'ch_' + IntToStr(Cnt);
          Result[Cnt - 1].NormKey := NormalizeIptvMatchKey(CurName);
          Result[Cnt - 1].GroupTitle := CurGroup;
          Result[Cnt - 1].PlatformTag := DetectChannelPlatformTag(CurName, CurGroup, CurTvgId, StreamU);
          Result[Cnt - 1].LogoUrl := CurLogo;
          Result[Cnt - 1].StreamUrl := StreamU;
          Result[Cnt - 1].UserAgent := CurUA;
          Result[Cnt - 1].Referer := CurRef;
        end;
        InItem := False;
      end;
    end;
  finally
    SL.Free;
  end;
end;

function ParseM3uPlaylistFile(const AFilePath: string): TIptvChannelArray;
var
  DummyEpg: string;
begin
  Result := ParseM3uPlaylistFileEx(AFilePath, DummyEpg);
end;

function IsChannelFastBrand(const Ch: TIptvChannel; const BrandToken: string): Boolean;
var
  Tok: string;
begin
  Tok := LowerCase(BrandToken);
  Result :=
    (Pos(Tok, LowerCase(Ch.Name)) > 0) or
    (Pos(Tok, LowerCase(Ch.GroupTitle)) > 0) or
    (Pos(Tok, LowerCase(Ch.TvgId)) > 0) or
    (Pos(Tok, LowerCase(Ch.StreamUrl)) > 0);
end;

procedure AppendChannelsMerged(var ADest: TIptvChannelArray; const AExtra: TIptvChannelArray;
  const AGroupPrefix: string; ADedupByName: Boolean; const AForcePlatformTag: string = '');
var
  SeenUrls, SeenNames: TStringList;
  I, N: Integer;
  UrlKey, NameKey, Grp: string;
begin
  if Length(AExtra) = 0 then Exit;
  SeenUrls := TStringList.Create;
  SeenNames := TStringList.Create;
  try
    SeenUrls.Sorted := True;
    SeenUrls.Duplicates := dupIgnore;
    SeenUrls.CaseSensitive := False;
    SeenNames.Sorted := True;
    SeenNames.Duplicates := dupIgnore;
    SeenNames.CaseSensitive := False;

    for I := 0 to High(ADest) do
    begin
      SeenUrls.Add(LowerCase(Trim(ADest[I].StreamUrl)));
      if ADest[I].NormKey <> '' then
        SeenNames.Add(ADest[I].NormKey);
    end;

    N := Length(ADest);
    for I := 0 to High(AExtra) do
    begin
      UrlKey := LowerCase(Trim(AExtra[I].StreamUrl));
      if (UrlKey = '') or (SeenUrls.IndexOf(UrlKey) >= 0) then Continue;
      NameKey := AExtra[I].NormKey;
      if ADedupByName and (NameKey <> '') and (SeenNames.IndexOf(NameKey) >= 0) then Continue;

      SeenUrls.Add(UrlKey);
      if NameKey <> '' then SeenNames.Add(NameKey);

      Inc(N);
      SetLength(ADest, N);
      ADest[N - 1] := AExtra[I];
      ADest[N - 1].Number := N;
      if AForcePlatformTag <> '' then
        ADest[N - 1].PlatformTag := AForcePlatformTag;

      if AGroupPrefix <> '' then
      begin
        Grp := Trim(ADest[N - 1].GroupTitle);
        if Grp = '' then
          ADest[N - 1].GroupTitle := AGroupPrefix
        else if Pos(LowerCase(AGroupPrefix), LowerCase(Grp)) <= 0 then
          ADest[N - 1].GroupTitle := AGroupPrefix + ' · ' + Grp;
      end;
    end;
  finally
    SeenUrls.Free;
    SeenNames.Free;
  end;
end;

function FilterFastChannelsFromList(const ASrc: TIptvChannelArray; AIncludePluto, AIncludeSamsung, AIncludeRakuten: Boolean): TIptvChannelArray;
var
  I, N: Integer;
  IsPluto, IsSamsung, IsRakuten: Boolean;
  Ch: TIptvChannel;
begin
  SetLength(Result, 0);
  N := 0;
  for I := 0 to High(ASrc) do
  begin
    Ch := ASrc[I];
    IsRakuten := AIncludeRakuten and IsChannelFastBrand(Ch, 'rakuten');
    IsPluto := AIncludePluto and IsChannelFastBrand(Ch, 'pluto');
    IsSamsung := AIncludeSamsung and (IsChannelFastBrand(Ch, 'samsung') or IsChannelFastBrand(Ch, 'tvplus'));
    if IsRakuten or IsPluto or IsSamsung then
    begin
      if IsRakuten and (Pos('rakuten', LowerCase(Ch.GroupTitle)) <= 0) then
        Ch.GroupTitle := 'Rakuten TV'
      else if IsPluto and (Pos('pluto', LowerCase(Ch.GroupTitle)) <= 0) then
        Ch.GroupTitle := 'Pluto TV'
      else if IsSamsung and (Pos('samsung', LowerCase(Ch.GroupTitle)) <= 0) then
        Ch.GroupTitle := 'Samsung TV Plus';
      Inc(N);
      SetLength(Result, N);
      Result[N - 1] := Ch;
    end;
  end;
end;

function DecodeXmlEntities(const S: string): string;
begin
  Result := S;
  if Pos('&', Result) <= 0 then Exit;
  Result := StringReplace(Result, '&amp;', '&', [rfReplaceAll]);
  Result := StringReplace(Result, '&lt;', '<', [rfReplaceAll]);
  Result := StringReplace(Result, '&gt;', '>', [rfReplaceAll]);
  Result := StringReplace(Result, '&quot;', '"', [rfReplaceAll]);
  Result := StringReplace(Result, '&apos;', '''', [rfReplaceAll]);
  Result := StringReplace(Result, '&#39;', '''', [rfReplaceAll]);
  Result := StringReplace(Result, '&#x27;', '''', [rfReplaceAll]);
end;

function ParseXmltvTimestampUtc(const S: string): Int64;
var
  Clean: string;
  Yr, Mo, Dy, Hr, Mi, Sc, TzSign, TzH, TzM, TzOffsetSec: Integer;
  DT: TDateTime;
  P: Integer;
begin
  Result := 0;
  Clean := Trim(S);
  if Length(Clean) < 12 then Exit;
  Yr := StrToIntDef(Copy(Clean, 1, 4), 0);
  Mo := StrToIntDef(Copy(Clean, 5, 2), 0);
  Dy := StrToIntDef(Copy(Clean, 7, 2), 0);
  Hr := StrToIntDef(Copy(Clean, 9, 2), 0);
  Mi := StrToIntDef(Copy(Clean, 11, 2), 0);
  if Length(Clean) >= 14 then
    Sc := StrToIntDef(Copy(Clean, 13, 2), 0)
  else
    Sc := 0;
  if (Yr < 2000) or (Mo < 1) or (Mo > 12) or (Dy < 1) or (Dy > 31) then Exit;
  if not TryEncodeDateTime(Yr, Mo, Dy, Hr, Mi, Sc, 0, DT) then Exit;

  TzOffsetSec := 0;
  P := Pos('+', Clean);
  TzSign := 1;
  if P <= 0 then
  begin
    P := PosEx('-', Clean, 12);
    TzSign := -1;
  end;
  if (P > 0) and (Length(Clean) >= P + 4) then
  begin
    TzH := StrToIntDef(Copy(Clean, P + 1, 2), 0);
    TzM := StrToIntDef(Copy(Clean, P + 3, 2), 0);
    TzOffsetSec := TzSign * (TzH * 3600 + TzM * 60);
  end;
  Result := DateTimeToUnix(DT, False) - TzOffsetSec;
end;

function ExtractXmlAttr(const TagText, AttrName: string): string;
var
  Needle: string;
  P, PEnd: Integer;
  Q: Char;
begin
  Result := '';
  Needle := AttrName + '="';
  P := Pos(Needle, TagText);
  Q := '"';
  if P <= 0 then
  begin
    Needle := AttrName + '=''' ;
    P := Pos(Needle, TagText);
    Q := '''';
  end;
  if P <= 0 then Exit;
  P := P + Length(Needle);
  PEnd := PosEx(Q, TagText, P);
  if PEnd > P then
    Result := DecodeXmlEntities(Copy(TagText, P, PEnd - P));
end;

function ExtractXmlInnerTag(const Block, TagName: string): string;
var
  PStart, POpenEnd, PClose: Integer;
begin
  Result := '';
  PStart := Pos('<' + TagName, Block);
  if PStart <= 0 then Exit;
  POpenEnd := PosEx('>', Block, PStart);
  if POpenEnd <= 0 then Exit;
  if (POpenEnd > 1) and (Block[POpenEnd - 1] = '/') then Exit;
  PClose := PosEx('</' + TagName + '>', Block, POpenEnd + 1);
  if PClose <= POpenEnd then Exit;
  Result := Trim(DecodeXmlEntities(Copy(Block, POpenEnd + 1, PClose - POpenEnd - 1)));
end;

procedure ParseXmltvFileForChannels(const AXmlFilePath: string; const AChannels: TIptvChannelArray;
  var AEpgOut: array of TIptvProgrammeArray; AMergeOnlyEmpty: Boolean = False; ACancelFlag: PBoolean = nil);
var
  FS: TFileStream;
  RawXml: RawByteString;
  XmlIdHash: TStringList;
  LockedExisting: array of Boolean;
  I, CurPos, TagEnd, BlockEnd, ChanIdx, MapIdx, N: Integer;
  NowUtc, WinMinUtc, WinMaxUtc, PStart, PStop: Int64;
  Block, XmlId, XmlIdLow, DispName, ChAttr, TitleStr, DescStr, CatStr: string;

  procedure RegisterXmlId(const AXmlIdLow: string; AChanIdx: Integer);
  begin
    if (AXmlIdLow = '') or (AChanIdx < 0) or (AChanIdx > High(AEpgOut)) then Exit;
    if LockedExisting[AChanIdx] then Exit;
    if XmlIdHash.IndexOf(AXmlIdLow) >= 0 then Exit;
    XmlIdHash.AddObject(AXmlIdLow, TObject(PtrInt(AChanIdx + 1)));
  end;

  function MatchChannelByNameOrId(const AXmlId, ADispName: string): Integer;
  var
    LowId, NormId, NormName: string;
    Idx: Integer;
  begin
    Result := -1;
    LowId := LowerCase(Trim(AXmlId));
    NormId := NormalizeIptvMatchKey(AXmlId);
    NormName := NormalizeIptvMatchKey(ADispName);

    for Idx := 0 to High(AChannels) do
    begin
      if LockedExisting[Idx] then Continue;
      if (AChannels[Idx].TvgId <> '') and (LowerCase(AChannels[Idx].TvgId) = LowId) then
        Exit(Idx);
    end;

    if NormId <> '' then
      for Idx := 0 to High(AChannels) do
      begin
        if LockedExisting[Idx] then Continue;
        if (AChannels[Idx].TvgId <> '') and (NormalizeIptvMatchKey(AChannels[Idx].TvgId) = NormId) then
          Exit(Idx);
      end;

    for Idx := 0 to High(AChannels) do
    begin
      if LockedExisting[Idx] then Continue;
      if (AChannels[Idx].NormKey <> '') and
         (((NormName <> '') and (AChannels[Idx].NormKey = NormName)) or
          ((NormId <> '') and (AChannels[Idx].NormKey = NormId))) then
        Exit(Idx);
    end;
  end;

  procedure SortProgrammes(var Arr: TIptvProgrammeArray);
  var
    A, B: Integer;
    T: TIptvProgramme;
  begin
    for A := 1 to High(Arr) do
    begin
      T := Arr[A];
      B := A - 1;
      while (B >= 0) and (Arr[B].StartUtc > T.StartUtc) do
      begin
        Arr[B + 1] := Arr[B];
        Dec(B);
      end;
      Arr[B + 1] := T;
    end;
  end;

begin
  SetLength(LockedExisting, Length(AEpgOut));
  for I := 0 to High(AEpgOut) do
  begin
    if AMergeOnlyEmpty then
      LockedExisting[I] := Length(AEpgOut[I]) > 0
    else
    begin
      SetLength(AEpgOut[I], 0);
      LockedExisting[I] := False;
    end;
  end;

  if (not FileExists(AXmlFilePath)) or (Length(AChannels) = 0) then Exit;

  NowUtc := UtcNowUnix;
  WinMinUtc := NowUtc - 2 * 3600;
  WinMaxUtc := NowUtc + 26 * 3600;

  FS := nil;
  XmlIdHash := TStringList.Create;
  try
    XmlIdHash.Sorted := True;
    XmlIdHash.Duplicates := dupIgnore;
    XmlIdHash.CaseSensitive := False;

    for I := 0 to High(AChannels) do
    begin
      if LockedExisting[I] then Continue;
      if AChannels[I].TvgId <> '' then
        RegisterXmlId(LowerCase(AChannels[I].TvgId), I);
      if (AChannels[I].Id <> '') and (LowerCase(AChannels[I].Id) <> LowerCase(AChannels[I].TvgId)) then
        RegisterXmlId(LowerCase(AChannels[I].Id), I);
    end;

    try
      FS := TFileStream.Create(AXmlFilePath, fmOpenRead or fmShareDenyNone);
      if (FS.Size <= 0) or (FS.Size > 95 * 1024 * 1024) then Exit;
      SetLength(RawXml, FS.Size);
      FS.ReadBuffer(RawXml[1], FS.Size);
    except
      Exit;
    end;
    FreeAndNil(FS);

    CurPos := 1;
    while True do
    begin
      if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
      CurPos := PosEx('<channel ', RawXml, CurPos);
      if CurPos <= 0 then Break;
      TagEnd := PosEx('>', RawXml, CurPos);
      if TagEnd <= 0 then Break;
      BlockEnd := PosEx('</channel>', RawXml, TagEnd);
      if BlockEnd <= 0 then Break;

      Block := Copy(RawXml, CurPos, BlockEnd - CurPos + 10);
      XmlId := ExtractXmlAttr(Copy(RawXml, CurPos, TagEnd - CurPos + 1), 'id');
      XmlIdLow := LowerCase(Trim(XmlId));
      if (XmlIdLow <> '') and (XmlIdHash.IndexOf(XmlIdLow) < 0) then
      begin
        DispName := ExtractXmlInnerTag(Block, 'display-name');
        ChanIdx := MatchChannelByNameOrId(XmlId, DispName);
        if ChanIdx >= 0 then
          RegisterXmlId(XmlIdLow, ChanIdx);
      end;
      CurPos := BlockEnd + 10;
    end;

    CurPos := 1;
    while True do
    begin
      if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
      CurPos := PosEx('<programme ', RawXml, CurPos);
      if CurPos <= 0 then Break;
      TagEnd := PosEx('>', RawXml, CurPos);
      if TagEnd <= 0 then Break;
      BlockEnd := PosEx('</programme>', RawXml, TagEnd);
      if BlockEnd <= 0 then Break;

      ChAttr := LowerCase(Trim(ExtractXmlAttr(Copy(RawXml, CurPos, TagEnd - CurPos + 1), 'channel')));
      MapIdx := XmlIdHash.IndexOf(ChAttr);
      if MapIdx >= 0 then
      begin
        ChanIdx := Integer(PtrInt(XmlIdHash.Objects[MapIdx])) - 1;
        if (ChanIdx >= 0) and (ChanIdx <= High(AEpgOut)) and (not LockedExisting[ChanIdx]) then
        begin
          PStart := ParseXmltvTimestampUtc(ExtractXmlAttr(Copy(RawXml, CurPos, TagEnd - CurPos + 1), 'start'));
          PStop := ParseXmltvTimestampUtc(ExtractXmlAttr(Copy(RawXml, CurPos, TagEnd - CurPos + 1), 'stop'));
          if (PStart > 0) and (PStop > PStart) and (PStop >= WinMinUtc) and (PStart <= WinMaxUtc) then
          begin
            Block := Copy(RawXml, TagEnd + 1, BlockEnd - TagEnd - 1);
            TitleStr := ExtractXmlInnerTag(Block, 'title');
            if TitleStr <> '' then
            begin
              DescStr := ExtractXmlInnerTag(Block, 'desc');
              DescStr := StringReplace(DescStr, #13, ' ', [rfReplaceAll]);
              DescStr := StringReplace(DescStr, #10, ' ', [rfReplaceAll]);
              CatStr := ExtractXmlInnerTag(Block, 'category');
              N := Length(AEpgOut[ChanIdx]);
              SetLength(AEpgOut[ChanIdx], N + 1);
              AEpgOut[ChanIdx][N].StartUtc := PStart;
              AEpgOut[ChanIdx][N].StopUtc := PStop;
              AEpgOut[ChanIdx][N].Title := TitleStr;
              AEpgOut[ChanIdx][N].Desc := Trim(DescStr);
              AEpgOut[ChanIdx][N].Category := CatStr;
            end;
          end;
        end;
      end;
      CurPos := BlockEnd + 12;
    end;

    for I := 0 to High(AEpgOut) do
    begin
      if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
      if (not LockedExisting[I]) and (Length(AEpgOut[I]) > 1) then
        SortProgrammes(AEpgOut[I]);
    end;
  finally
    FreeAndNil(FS);
    XmlIdHash.Free;
  end;
end;

{$IFNDEF WINDOWS}
var
  GDownloaderChecked: Boolean = False;
  GCurlExePath: string = '';
  GWgetExePath: string = '';
  GMissingDownloaderLogged: Boolean = False;
  GLogoConvertersChecked: Boolean = False;
  GRsvgConvertExe: string = '';
  GDwebpExe: string = '';
  GFfmpegExe: string = '';

procedure EnsureDownloadToolsChecked;
begin
  if GDownloaderChecked then Exit;
  GDownloaderChecked := True;
  GCurlExePath := FindDefaultExecutablePath('curl');
  GWgetExePath := FindDefaultExecutablePath('wget');
end;

procedure EnsureLogoConvertersChecked;
begin
  if GLogoConvertersChecked then Exit;
  GLogoConvertersChecked := True;
  GRsvgConvertExe := FindDefaultExecutablePath('rsvg-convert');
  GDwebpExe := FindDefaultExecutablePath('dwebp');
  GFfmpegExe := FindDefaultExecutablePath('ffmpeg');
end;

function RunLogoConverterCmd(const AExe: string; const AArgs: array of string; const AExpectedOut: string): Boolean;
var
  Proc: TProcess;
  I: Integer;
  StartTick: QWord;
begin
  Result := False;
  if AExe = '' then Exit;
  if FileExists(AExpectedOut) then SysUtils.DeleteFile(AExpectedOut);
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := AExe;
      for I := Low(AArgs) to High(AArgs) do
        Proc.Parameters.Add(AArgs[I]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poNoConsole];
      Proc.Execute;
      StartTick := GetTickCount64;
      while Proc.Running do
      begin
        if GetTickCount64 - StartTick >= 4000 then
        begin
          try Proc.Terminate(0); except end;
          Sleep(25);
          if FileExists(AExpectedOut) then SysUtils.DeleteFile(AExpectedOut);
          Exit(False);
        end;
        Sleep(20);
      end;
      Result := (Proc.ExitStatus = 0) and FileExists(AExpectedOut);
      if (not Result) and FileExists(AExpectedOut) then
        SysUtils.DeleteFile(AExpectedOut);
    except
      if FileExists(AExpectedOut) then SysUtils.DeleteFile(AExpectedOut);
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;
{$ENDIF}

function DownloadUrlToFile(const AUrl, ADestFile: string; ATimeoutSec: Integer = 25;
  ACancelFlag: PBoolean = nil): Boolean;
var
  Proc: TProcess;
  TmpFile: string;
  StartTick: QWord;
  {$IFNDEF WINDOWS}
  UseWget: Boolean;
  {$ENDIF}
begin
  Result := False;
  if (Trim(AUrl) = '') or (Trim(ADestFile) = '') then Exit;
  if not IsRemoteUrl(AUrl) then Exit;
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;

  {$IFNDEF WINDOWS}
  EnsureDownloadToolsChecked;
  UseWget := False;
  if GCurlExePath = '' then
  begin
    if GWgetExePath <> '' then
      UseWget := True
    else
    begin
      if not GMissingDownloaderLogged then
      begin
        GMissingDownloaderLogged := True;
        LogDiag('ERROR', 'IPTV download failed: neither curl nor wget was found in PATH');
      end;
      Exit(False);
    end;
  end;
  {$ENDIF}

  TmpFile := ADestFile + '.tmp';
  if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);

  Proc := TProcess.Create(nil);
  try
    try
      {$IFDEF WINDOWS}
      Proc.Executable := 'curl.exe';
      Proc.Parameters.Add('-fsSL');
      Proc.Parameters.Add('--connect-timeout'); Proc.Parameters.Add('8');
      Proc.Parameters.Add('--max-time'); Proc.Parameters.Add(IntToStr(ATimeoutSec));
      Proc.Parameters.Add('-A'); Proc.Parameters.Add('TeleBento/' + APP_VERSION);
      Proc.Parameters.Add('-o'); Proc.Parameters.Add(TmpFile);
      Proc.Parameters.Add('--');
      Proc.Parameters.Add(AUrl);
      {$ELSE}
      if not UseWget then
      begin
        Proc.Executable := GCurlExePath;
        Proc.Parameters.Add('-fsSL');
        Proc.Parameters.Add('--connect-timeout'); Proc.Parameters.Add('8');
        Proc.Parameters.Add('--max-time'); Proc.Parameters.Add(IntToStr(ATimeoutSec));
        Proc.Parameters.Add('-A'); Proc.Parameters.Add('TeleBento/' + APP_VERSION);
        Proc.Parameters.Add('-o'); Proc.Parameters.Add(TmpFile);
        Proc.Parameters.Add('--');
        Proc.Parameters.Add(AUrl);
      end
      else
      begin
        Proc.Executable := GWgetExePath;
        Proc.Parameters.Add('-q');
        Proc.Parameters.Add('--connect-timeout=8');
        Proc.Parameters.Add('--read-timeout=' + IntToStr(ATimeoutSec));
        Proc.Parameters.Add('--tries=1');
        Proc.Parameters.Add('--user-agent=TeleBento/' + APP_VERSION);
        Proc.Parameters.Add('-O'); Proc.Parameters.Add(TmpFile);
        Proc.Parameters.Add('--');
        Proc.Parameters.Add(AUrl);
      end;
      {$ENDIF}
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poNoConsole];
      Proc.Execute;
      StartTick := GetTickCount64;
      while Proc.Running do
      begin
        if ((ACancelFlag <> nil) and ACancelFlag^) or
           (GetTickCount64 - StartTick >= QWord(ATimeoutSec + 3) * 1000) then
        begin
          try Proc.Terminate(0); except end;
          Sleep(30);
          if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);
          Exit(False);
        end;
        Sleep(35);
      end;
      if (Proc.ExitStatus = 0) and FileExists(TmpFile) then
      begin
        if FileExists(ADestFile) then SysUtils.DeleteFile(ADestFile);
        Result := RenameFile(TmpFile, ADestFile);
      end
      else if FileExists(TmpFile) then
        SysUtils.DeleteFile(TmpFile);
    except
      if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;

function IsGzipFile(const AFilePath: string): Boolean;
var
  FS: TFileStream;
  Magic: array[0..1] of Byte;
begin
  Result := False;
  if not FileExists(AFilePath) then Exit;
  FS := nil;
  try
    try
      FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
      if FS.Size >= 2 then
      begin
        FS.ReadBuffer(Magic[0], 2);
        Result := (Magic[0] = $1F) and (Magic[1] = $8B);
      end;
    except
      Result := False;
    end;
  finally
    FreeAndNil(FS);
  end;
end;

function DecompressGzipToFile(const AGzFile, ADestFile: string; ACancelFlag: PBoolean = nil): Boolean;
var
  GZ: TGZFileStream;
  OutF: TFileStream;
  Buf: array[0..32767] of Byte;
  N: LongInt;
  TmpFile: string;
begin
  Result := False;
  if not FileExists(AGzFile) then Exit;
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;
  TmpFile := ADestFile + '.tmp';
  if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);
  GZ := nil;
  OutF := nil;
  try
    try
      GZ := TGZFileStream.Create(AGzFile, gzopenread);
      OutF := TFileStream.Create(TmpFile, fmCreate);
      repeat
        if (ACancelFlag <> nil) and ACancelFlag^ then
        begin
          FreeAndNil(OutF);
          FreeAndNil(GZ);
          if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);
          Exit(False);
        end;
        N := GZ.Read(Buf[0], SizeOf(Buf));
        if N > 0 then
          OutF.WriteBuffer(Buf[0], N);
      until N <= 0;
      FreeAndNil(OutF);
      FreeAndNil(GZ);
      if FileExists(ADestFile) then SysUtils.DeleteFile(ADestFile);
      Result := RenameFile(TmpFile, ADestFile);
    except
      FreeAndNil(OutF);
      FreeAndNil(GZ);
      if FileExists(TmpFile) then SysUtils.DeleteFile(TmpFile);
      Result := False;
    end;
  finally
    FreeAndNil(OutF);
    FreeAndNil(GZ);
  end;
end;

function IsCacheFresh(const AFilePath: string; AMaxAgeHours: Double): Boolean;
var
  AgeDt: TDateTime;
  FAge: LongInt;
begin
  Result := False;
  if not FileExists(AFilePath) then Exit;
  FAge := FileAge(AFilePath);
  if FAge = -1 then Exit;
  AgeDt := FileDateToDateTime(FAge);
  Result := ((Now - AgeDt) * 24.0) < AMaxAgeHours;
end;

function FetchEpgXmlToCache(const ASourceUrlOrFile, ADestXmlFile: string;
  AForceRefresh: Boolean; ATimeoutSec: Integer = 35; ACancelFlag: PBoolean = nil): Boolean;
var
  RawTmp: string;
begin
  Result := False;
  if Trim(ASourceUrlOrFile) = '' then Exit;
  if (ACancelFlag <> nil) and ACancelFlag^ then Exit;

  if not IsRemoteUrl(ASourceUrlOrFile) then
  begin
    if not FileExists(ASourceUrlOrFile) then Exit;
    if IsGzipFile(ASourceUrlOrFile) then
      Result := DecompressGzipToFile(ASourceUrlOrFile, ADestXmlFile, ACancelFlag)
    else
      Result := True; // caller can read ASourceUrlOrFile directly
    Exit;
  end;

  if (not AForceRefresh) and IsCacheFresh(ADestXmlFile, CACHE_TTL_HOURS) then
    Exit(True);

  RawTmp := ADestXmlFile + '.dl';
  if FileExists(RawTmp) then SysUtils.DeleteFile(RawTmp);
  if DownloadUrlToFile(ASourceUrlOrFile, RawTmp, ATimeoutSec, ACancelFlag) then
  begin
    if IsGzipFile(RawTmp) then
      Result := DecompressGzipToFile(RawTmp, ADestXmlFile, ACancelFlag)
    else
    begin
      if FileExists(ADestXmlFile) then SysUtils.DeleteFile(ADestXmlFile);
      Result := RenameFile(RawTmp, ADestXmlFile);
    end;
    if FileExists(RawTmp) then SysUtils.DeleteFile(RawTmp);
  end;
  if not Result then
    Result := FileExists(ADestXmlFile);
end;

// Helper that resolves Free-TV cache file (checks legacy m3u_<country>.m3u8 too)
function ResolveFreeTvCachePath(const ACacheDir, ACountryCode: string): string;
var
  NewP, LegP: string;
begin
  NewP := ACacheDir + 'm3u_freetv_' + ACountryCode + '.m3u8';
  LegP := ACacheDir + 'm3u_' + ACountryCode + '.m3u8';
  if FileExists(NewP) or (not FileExists(LegP)) then
    Result := NewP
  else
    Result := LegP;
end;

procedure AssembleChannelsFromCache(
  const ACacheDir, ACountryCode, AProviderCode: string;
  AIncludeFast: Boolean;
  const ACustomPlaylist: string;
  out AChannels: TIptvChannelArray;
  out ACustomHeaderEpg: string);
var
  Idx: Integer;
  FreeTvFile, IptvOrgFile, PlutoFile, SamsungFile, RakutenFile, CustomFile: string;
  ExtraList, FastSub: TIptvChannelArray;
  HasPluto, HasSamsung: Boolean;
  DummyEpg: string;
begin
  SetLength(AChannels, 0);
  ACustomHeaderEpg := '';
  Idx := GetIptvCountryIndex(ACountryCode);

  if AProviderCode = 'custom' then
  begin
    if Trim(ACustomPlaylist) = '' then Exit;
    if IsRemoteUrl(ACustomPlaylist) then
      CustomFile := ACacheDir + 'm3u_custom_' + SimpleHash8(ACustomPlaylist) + '.m3u8'
    else
      CustomFile := ACustomPlaylist;
    if FileExists(CustomFile) then
      AChannels := ParseM3uPlaylistFileEx(CustomFile, ACustomHeaderEpg);
    Exit;
  end;

  FreeTvFile := ResolveFreeTvCachePath(ACacheDir, ACountryCode);
  IptvOrgFile := ACacheDir + 'm3u_iptvorg_' + ACountryCode + '.m3u8';

  if AProviderCode = 'freetv' then
  begin
    if FileExists(FreeTvFile) then
      AChannels := ParseM3uPlaylistFile(FreeTvFile)
    else if FileExists(IptvOrgFile) then
      AChannels := ParseM3uPlaylistFile(IptvOrgFile);
  end
  else if AProviderCode = 'iptvorg' then
  begin
    if FileExists(IptvOrgFile) then
      AChannels := ParseM3uPlaylistFile(IptvOrgFile)
    else if FileExists(FreeTvFile) then
      AChannels := ParseM3uPlaylistFile(FreeTvFile);
  end
  else if AProviderCode = 'both' then
  begin
    if FileExists(FreeTvFile) then
      AChannels := ParseM3uPlaylistFile(FreeTvFile);
    if FileExists(IptvOrgFile) then
    begin
      ExtraList := ParseM3uPlaylistFile(IptvOrgFile);
      AppendChannelsMerged(AChannels, ExtraList, '', False);
    end;
  end;

  // Include FAST channels (Pluto TV, Samsung TV Plus, Rakuten TV)
  // Combines both i.mjh.nz (with rich EPG) and direct iptv-org/streams/<cc>_{pluto,samsung,rakuten}.m3u!
  if AIncludeFast then
  begin
    HasPluto := False;
    HasSamsung := False;

    // 1) Pluto TV (i.mjh.nz + iptv-org streams/<cc>_pluto.m3u)
    if IPTV_COUNTRIES[Idx].PlutoM3uUrl <> '' then
    begin
      PlutoFile := ACacheDir + 'm3u_pluto_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
      if FileExists(PlutoFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(PlutoFile);
        if Length(ExtraList) > 0 then
        begin
          HasPluto := True;
          AppendChannelsMerged(AChannels, ExtraList, 'Pluto TV', False, 'pluto');
        end;
      end;
    end;
    if GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) <> '' then
    begin
      PlutoFile := ACacheDir + 'm3u_iptvorg_pluto_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8';
      if FileExists(PlutoFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(PlutoFile);
        if Length(ExtraList) > 0 then
        begin
          HasPluto := True;
          AppendChannelsMerged(AChannels, ExtraList, 'Pluto TV', True, 'pluto');
        end;
      end;
    end;

    // 2) Samsung TV Plus (i.mjh.nz + iptv-org streams/<cc>_samsung.m3u)
    if IPTV_COUNTRIES[Idx].SamsungM3uUrl <> '' then
    begin
      SamsungFile := ACacheDir + 'm3u_samsung_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
      if FileExists(SamsungFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(SamsungFile);
        if Length(ExtraList) > 0 then
        begin
          HasSamsung := True;
          AppendChannelsMerged(AChannels, ExtraList, 'Samsung TV Plus', False, 'samsung');
        end;
      end;
    end;
    if GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) <> '' then
    begin
      SamsungFile := ACacheDir + 'm3u_iptvorg_samsung_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8';
      if FileExists(SamsungFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(SamsungFile);
        if Length(ExtraList) > 0 then
        begin
          HasSamsung := True;
          AppendChannelsMerged(AChannels, ExtraList, 'Samsung TV Plus', True, 'samsung');
        end;
      end;
    end;

    // 3) Rakuten TV (iptv-org streams/<cc>_rakuten.m3u + optional regional feed + fallback extraction from countries/<cc>.m3u)
    if GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) <> '' then
    begin
      RakutenFile := ACacheDir + 'm3u_iptvorg_rakuten_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8';
      if FileExists(RakutenFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(RakutenFile);
        if Length(ExtraList) > 0 then
          AppendChannelsMerged(AChannels, ExtraList, 'Rakuten TV', True, 'rakuten');
      end;
    end;

    if (AProviderCode = 'freetv') and FileExists(IptvOrgFile) then
    begin
      ExtraList := ParseM3uPlaylistFileEx(IptvOrgFile, DummyEpg);
      FastSub := FilterFastChannelsFromList(ExtraList, not HasPluto, not HasSamsung, True);
      if Length(FastSub) > 0 then
        AppendChannelsMerged(AChannels, FastSub, '', True);
    end;

    if IPTV_COUNTRIES[Idx].RakutenM3uUrl <> '' then
    begin
      RakutenFile := ACacheDir + 'm3u_rakuten_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
      if FileExists(RakutenFile) then
      begin
        ExtraList := ParseM3uPlaylistFile(RakutenFile);
        if Length(ExtraList) > 0 then
          AppendChannelsMerged(AChannels, ExtraList, 'Rakuten TV', True, 'rakuten');
      end;
    end;
  end;
end;

{ TIptvFetchThread }

constructor TIptvFetchThread.Create(const ACountryCode, AProviderCode: string; AIncludeFast: Boolean;
  const ACustomPlaylist, ACustomEpgUrl: string; AForceRefresh: Boolean);
begin
  inherited Create(False);
  FreeOnTerminate := False;
  FCountryCode := ACountryCode;
  FProviderCode := NormalizeIptvProviderCode(AProviderCode);
  FIncludeFast := AIncludeFast;
  FCustomPlaylist := Trim(ACustomPlaylist);
  FCustomEpgUrl := Trim(ACustomEpgUrl);
  FForceRefresh := AForceRefresh;
  FCancelReq := False;
  FM3uReady := False;
  FEpgReady := False;
  FUsedFallback := False;
  FFallbackNotice := '';
  FErrorMsg := '';
end;

procedure TIptvFetchThread.RequestCancel;
begin
  FCancelReq := True;
  Terminate;
end;

function TIptvFetchThread.ExtractEpgForChannel(AIdx: Integer): TIptvProgrammeArray;
begin
  if (AIdx >= 0) and (AIdx <= High(FEpgByChannel)) then
    Result := FEpgByChannel[AIdx]
  else
    SetLength(Result, 0);
end;

procedure TIptvFetchThread.Execute;
var
  Idx: Integer;
  CacheDir, FreeTvCache, IptvOrgCache, PlutoCache, SamsungCache, RakutenCache, CustomCache: string;
  CountryEpgCache, PlutoEpgCache, SamsungEpgCache, CustomEpgCache, HeaderEpgCache: string;
  CustomHeaderEpg, EffectiveXmlPath: string;
  PrimaryOk, FallbackOk: Boolean;

  function EnsureUrlCached(const AUrl, ACacheFile: string; ATimeoutSec: Integer): Boolean;
  begin
    if Trim(AUrl) = '' then Exit(False);
    if (not FForceRefresh) and IsCacheFresh(ACacheFile, CACHE_TTL_HOURS) then
      Exit(True);
    if Terminated or FCancelReq then Exit(False);
    Result := DownloadUrlToFile(AUrl, ACacheFile, ATimeoutSec, @FCancelReq);
    if not Result then
      Result := FileExists(ACacheFile);
  end;

begin
  try
    Idx := GetIptvCountryIndex(FCountryCode);
    CacheDir := GetIptvCacheDir;
    FreeTvCache := ResolveFreeTvCachePath(CacheDir, FCountryCode);
    IptvOrgCache := CacheDir + 'm3u_iptvorg_' + FCountryCode + '.m3u8';
    PlutoCache := CacheDir + 'm3u_pluto_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
    SamsungCache := CacheDir + 'm3u_samsung_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
    RakutenCache := CacheDir + 'm3u_rakuten_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
    CountryEpgCache := CacheDir + 'epg_' + FCountryCode + '.xml';
    PlutoEpgCache := CacheDir + 'epg_pluto_' + IPTV_COUNTRIES[Idx].Iso2 + '.xml';
    SamsungEpgCache := CacheDir + 'epg_samsung_' + IPTV_COUNTRIES[Idx].Iso2 + '.xml';

    // 1. Fetch playlists according to active provider
    if FProviderCode = 'custom' then
    begin
      if FCustomPlaylist = '' then
      begin
        FErrorMsg := I18n.T('iptv.customNotConfigured');
        Exit;
      end;
      if IsRemoteUrl(FCustomPlaylist) then
      begin
        CustomCache := CacheDir + 'm3u_custom_' + SimpleHash8(FCustomPlaylist) + '.m3u8';
        if not EnsureUrlCached(FCustomPlaylist, CustomCache, 25) then
        begin
          FErrorMsg := 'Could not download custom M3U playlist';
          Exit;
        end;
      end
      else if not FileExists(FCustomPlaylist) then
      begin
        FErrorMsg := 'Custom M3U file not found: ' + ExtractFileName(FCustomPlaylist);
        Exit;
      end;
    end
    else if FProviderCode = 'freetv' then
    begin
      PrimaryOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].FreeTvM3uUrl, FreeTvCache, 20);
      if (not PrimaryOk) and (not Terminated) then
      begin
        // Automatic resilience fallback to iptv-org!
        FallbackOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].IptvOrgM3uUrl, IptvOrgCache, 25);
        if FallbackOk then
        begin
          FUsedFallback := True;
          FFallbackNotice := I18n.Fmt('iptv.fallbackUsed', ['provider', 'iptv-org']);
        end
        else
        begin
          FErrorMsg := 'Could not download Free-TV or iptv-org playlist (' + FCountryCode + ')';
          Exit;
        end;
      end;
      // If FAST is enabled, also fetch iptv-org quietly to extract Rakuten TV channels
      if FIncludeFast and (not Terminated) then
        EnsureUrlCached(IPTV_COUNTRIES[Idx].IptvOrgM3uUrl, IptvOrgCache, 25);
    end
    else if FProviderCode = 'iptvorg' then
    begin
      PrimaryOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].IptvOrgM3uUrl, IptvOrgCache, 25);
      if (not PrimaryOk) and (not Terminated) then
      begin
        // Automatic resilience fallback to Free-TV!
        FallbackOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].FreeTvM3uUrl, FreeTvCache, 20);
        if FallbackOk then
        begin
          FUsedFallback := True;
          FFallbackNotice := I18n.Fmt('iptv.fallbackUsed', ['provider', 'Free-TV']);
        end
        else
        begin
          FErrorMsg := 'Could not download iptv-org or Free-TV playlist (' + FCountryCode + ')';
          Exit;
        end;
      end;
    end
    else // 'both'
    begin
      PrimaryOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].FreeTvM3uUrl, FreeTvCache, 20);
      if not Terminated then
        FallbackOk := EnsureUrlCached(IPTV_COUNTRIES[Idx].IptvOrgM3uUrl, IptvOrgCache, 25)
      else
        FallbackOk := False;
      if (not PrimaryOk) and (not FallbackOk) then
      begin
        FErrorMsg := 'Could not download playlists (' + FCountryCode + ')';
        Exit;
      end;
    end;

    // 2. Fetch FAST playlists (i.mjh.nz + direct iptv-org/streams/<cc>_{pluto,samsung,rakuten}.m3u)
    if (FProviderCode <> 'custom') and FIncludeFast and (not Terminated) then
    begin
      if IPTV_COUNTRIES[Idx].PlutoM3uUrl <> '' then
        EnsureUrlCached(IPTV_COUNTRIES[Idx].PlutoM3uUrl, PlutoCache, 18);
      if (not Terminated) and (IPTV_COUNTRIES[Idx].SamsungM3uUrl <> '') then
        EnsureUrlCached(IPTV_COUNTRIES[Idx].SamsungM3uUrl, SamsungCache, 18);
      if (not Terminated) and (IPTV_COUNTRIES[Idx].RakutenM3uUrl <> '') then
        EnsureUrlCached(IPTV_COUNTRIES[Idx].RakutenM3uUrl, RakutenCache, 15);
      if (not Terminated) and (GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) <> '') then
      begin
        // Fetch iptv-org dedicated regional FAST streams (<cc>_pluto.m3u, <cc>_samsung.m3u, <cc>_rakuten.m3u)
        EnsureUrlCached(
          'https://raw.githubusercontent.com/iptv-org/iptv/master/streams/' +
            GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '_pluto.m3u',
          CacheDir + 'm3u_iptvorg_pluto_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8',
          15
        );
        if not Terminated then
          EnsureUrlCached(
            'https://raw.githubusercontent.com/iptv-org/iptv/master/streams/' +
              GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '_samsung.m3u',
            CacheDir + 'm3u_iptvorg_samsung_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8',
            15
          );
        if not Terminated then
          EnsureUrlCached(
            'https://raw.githubusercontent.com/iptv-org/iptv/master/streams/' +
              GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '_rakuten.m3u',
            CacheDir + 'm3u_iptvorg_rakuten_' + GetIptvOrgStreamPrefix(IPTV_COUNTRIES[Idx].Iso2) + '.m3u8',
            15
          );
      end;
    end;

    if Terminated then Exit;
    AssembleChannelsFromCache(CacheDir, FCountryCode, FProviderCode, FIncludeFast, FCustomPlaylist,
      FChannels, CustomHeaderEpg);
    FM3uReady := Length(FChannels) > 0;
    if not FM3uReady then
    begin
      FErrorMsg := 'Playlist is empty (' + FProviderCode + ' / ' + FCountryCode + ')';
      Exit;
    end;

    if Terminated then Exit;
    SetLength(FEpgByChannel, Length(FChannels));

    // 3. Fetch & merge XMLTV EPG sources (custom / header / national / Pluto / Samsung)
    if FProviderCode = 'custom' then
    begin
      if FCustomEpgUrl <> '' then
      begin
        CustomEpgCache := CacheDir + 'epg_custom_' + SimpleHash8(FCustomEpgUrl) + '.xml';
        if FetchEpgXmlToCache(FCustomEpgUrl, CustomEpgCache, FForceRefresh, 40, @FCancelReq) and (not Terminated) then
        begin
          if (not IsRemoteUrl(FCustomEpgUrl)) and (not IsGzipFile(FCustomEpgUrl)) then
            EffectiveXmlPath := FCustomEpgUrl
          else
            EffectiveXmlPath := CustomEpgCache;
          ParseXmltvFileForChannels(EffectiveXmlPath, FChannels, FEpgByChannel, False, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      if (CustomHeaderEpg <> '') and (not Terminated) then
      begin
        HeaderEpgCache := CacheDir + 'epg_hdr_' + SimpleHash8(CustomHeaderEpg) + '.xml';
        if FetchEpgXmlToCache(CustomHeaderEpg, HeaderEpgCache, FForceRefresh, 40, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(HeaderEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      // Enrich remaining unmatched national & FAST channels in custom list
      if (IPTV_COUNTRIES[Idx].EpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].EpgUrl, CountryEpgCache, FForceRefresh, 40, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(CountryEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      if FIncludeFast and (IPTV_COUNTRIES[Idx].PlutoEpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].PlutoEpgUrl, PlutoEpgCache, FForceRefresh, 35, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(PlutoEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      if FIncludeFast and (IPTV_COUNTRIES[Idx].SamsungEpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].SamsungEpgUrl, SamsungEpgCache, FForceRefresh, 35, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(SamsungEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
    end
    else
    begin
      if (IPTV_COUNTRIES[Idx].EpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].EpgUrl, CountryEpgCache, FForceRefresh, 40, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(CountryEpgCache, FChannels, FEpgByChannel, False, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      if FIncludeFast and (IPTV_COUNTRIES[Idx].PlutoEpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].PlutoEpgUrl, PlutoEpgCache, FForceRefresh, 35, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(PlutoEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
      if FIncludeFast and (IPTV_COUNTRIES[Idx].SamsungEpgUrl <> '') and (not Terminated) then
      begin
        if FetchEpgXmlToCache(IPTV_COUNTRIES[Idx].SamsungEpgUrl, SamsungEpgCache, FForceRefresh, 35, @FCancelReq) and (not Terminated) then
        begin
          ParseXmltvFileForChannels(SamsungEpgCache, FChannels, FEpgByChannel, FEpgReady, @FCancelReq);
          FEpgReady := True;
        end;
      end;
    end;
  except
    on E: Exception do
      FErrorMsg := E.Message;
  end;
end;

{ TIptvManager }

constructor TIptvManager.Create;
begin
  inherited Create;
  FCountryCode := 'italy';
  FProviderCode := 'freetv';
  FIncludeFast := True;
  FCustomPlaylist := '';
  FCustomEpgUrl := '';
  FLoadingM3u := False;
  FLoadingEpg := False;
  FLastError := '';
  FLastNotice := '';
  FDataRevision := 0;
  FThread := nil;
end;

destructor TIptvManager.Destroy;
begin
  CancelActiveFetch;
  inherited Destroy;
end;

procedure TIptvManager.CancelActiveFetch;
begin
  if Assigned(FThread) then
  begin
    FThread.RequestCancel;
    FThread.WaitFor;
    FreeAndNil(FThread);
  end;
  FLoadingM3u := False;
  FLoadingEpg := False;
end;

procedure TIptvManager.LoadSource(const ACountryCode, AProviderCode: string; AIncludeFast: Boolean;
  const ACustomPlaylist, ACustomEpgUrl: string; AForceRefresh: Boolean = False);
var
  Idx: Integer;
  CacheDir, FreeTvCache, IptvOrgCache, PlutoCache, SamsungCache, CustomCache: string;
  CountryEpgCache, PlutoEpgCache, SamsungEpgCache, CustomEpgCache, HeaderEpgCache: string;
  CustomHeaderEpg: string;
  NeedBgFetch, HasEpg: Boolean;
begin
  CancelActiveFetch;
  FCountryCode := ResolveIptvCountryCode(ACountryCode);
  FProviderCode := NormalizeIptvProviderCode(AProviderCode);
  FIncludeFast := AIncludeFast;
  FCustomPlaylist := Trim(ACustomPlaylist);
  FCustomEpgUrl := Trim(ACustomEpgUrl);
  Idx := GetIptvCountryIndex(FCountryCode);

  CacheDir := GetIptvCacheDir;
  FreeTvCache := ResolveFreeTvCachePath(CacheDir, FCountryCode);
  IptvOrgCache := CacheDir + 'm3u_iptvorg_' + FCountryCode + '.m3u8';
  PlutoCache := CacheDir + 'm3u_pluto_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
  SamsungCache := CacheDir + 'm3u_samsung_' + IPTV_COUNTRIES[Idx].Iso2 + '.m3u8';
  CountryEpgCache := CacheDir + 'epg_' + FCountryCode + '.xml';
  PlutoEpgCache := CacheDir + 'epg_pluto_' + IPTV_COUNTRIES[Idx].Iso2 + '.xml';
  SamsungEpgCache := CacheDir + 'epg_samsung_' + IPTV_COUNTRIES[Idx].Iso2 + '.xml';

  FLastError := '';
  FLastNotice := '';
  SetLength(FChannels, 0);
  SetLength(FEpg, 0);
  CustomHeaderEpg := '';

  // Instant synchronous load of lightweight M3U cache ONLY so UI opens in <5 ms with zero freeze!
  // Heavy XMLTV EPG parsing always runs asynchronously in TIptvFetchThread (prevents Windows "Not Responding").
  if not AForceRefresh then
  begin
    AssembleChannelsFromCache(CacheDir, FCountryCode, FProviderCode, FIncludeFast, FCustomPlaylist,
      FChannels, CustomHeaderEpg);
    if Length(FChannels) > 0 then
    begin
      SetLength(FEpg, Length(FChannels));
      Inc(FDataRevision);
    end;
  end;

  if FProviderCode = 'custom' then
  begin
    if FCustomPlaylist = '' then
    begin
      FLastError := I18n.T('iptv.customNotConfigured');
      Exit;
    end;
    if (not IsRemoteUrl(FCustomPlaylist)) and (not FileExists(FCustomPlaylist)) then
    begin
      FLastError := 'Custom M3U file not found: ' + ExtractFileName(FCustomPlaylist);
      Exit;
    end;
  end;

  // Always run background thread to parse cached XMLTV EPG and/or refresh stale playlists/EPG
  NeedBgFetch := True;
  if NeedBgFetch then
  begin
    FLoadingM3u := Length(FChannels) = 0;
    FLoadingEpg := True;
    FThread := TIptvFetchThread.Create(
      FCountryCode,
      FProviderCode,
      FIncludeFast,
      FCustomPlaylist,
      FCustomEpgUrl,
      AForceRefresh
    );
  end;
end;

procedure TIptvManager.LoadCountry(const ACountryCode: string; AForceRefresh: Boolean = False);
begin
  LoadSource(ACountryCode, FProviderCode, FIncludeFast, FCustomPlaylist, FCustomEpgUrl, AForceRefresh);
end;

function TIptvManager.PollFetchCompletion: Boolean;
var
  I: Integer;
begin
  Result := False;
  if not Assigned(FThread) then Exit;
  if not FThread.Finished then Exit;

  try
    if FThread.M3uReady and (FThread.CountryCode = FCountryCode) and (FThread.ProviderCode = FProviderCode) then
    begin
      FChannels := FThread.Channels;
      SetLength(FEpg, Length(FChannels));
      for I := 0 to High(FChannels) do
        FEpg[I] := FThread.ExtractEpgForChannel(I);
      FLastError := '';
      if FThread.UsedFallback then
        FLastNotice := FThread.FallbackNotice
      else
        FLastNotice := '';
      Inc(FDataRevision);
      Result := True;
    end
    else if (Length(FChannels) = 0) and (FThread.ErrorMsg <> '') then
    begin
      FLastError := FThread.ErrorMsg;
      Inc(FDataRevision);
      Result := True;
    end;
  finally
    FreeAndNil(FThread);
    FLoadingM3u := False;
    FLoadingEpg := False;
  end;
end;

function TIptvManager.ChannelCount: Integer;
begin
  Result := Length(FChannels);
end;

function TIptvManager.GetChannel(AIdx: Integer): TIptvChannel;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (AIdx >= 0) and (AIdx <= High(FChannels)) then
    Result := FChannels[AIdx];
end;

function TIptvManager.FindChannelIndexById(const AChannelId: string): Integer;
var
  Clean: string;
  I: Integer;
begin
  Result := -1;
  Clean := LowerCase(Trim(AChannelId));
  if Clean = '' then Exit;
  for I := 0 to High(FChannels) do
    if LowerCase(FChannels[I].Id) = Clean then
      Exit(I);
end;

function TIptvManager.FindChannelIndexByNumber(ANumber: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FChannels) do
    if FChannels[I].Number = ANumber then
      Exit(I);
end;

procedure TIptvManager.GetNowAndNext(AIdx: Integer; ANowUtc: Int64;
  out ANowProg: TIptvProgramme; out AHasNow: Boolean;
  out ANextProg: TIptvProgramme; out AHasNext: Boolean);
var
  I: Integer;
begin
  FillChar(ANowProg, SizeOf(ANowProg), 0);
  FillChar(ANextProg, SizeOf(ANextProg), 0);
  AHasNow := False;
  AHasNext := False;
  if (AIdx < 0) or (AIdx > High(FEpg)) then Exit;

  for I := 0 to High(FEpg[AIdx]) do
  begin
    if (FEpg[AIdx][I].StartUtc <= ANowUtc) and (FEpg[AIdx][I].StopUtc > ANowUtc) then
    begin
      ANowProg := FEpg[AIdx][I];
      AHasNow := True;
      if I + 1 <= High(FEpg[AIdx]) then
      begin
        ANextProg := FEpg[AIdx][I + 1];
        AHasNext := True;
      end;
      Exit;
    end
    else if (not AHasNow) and (FEpg[AIdx][I].StartUtc > ANowUtc) then
    begin
      ANextProg := FEpg[AIdx][I];
      AHasNext := True;
      Exit;
    end;
  end;
end;

function TIptvManager.GetProgrammesInWindow(AIdx: Integer; AWinStartUtc, AWinEndUtc: Int64): TIptvProgrammeArray;
var
  I, N: Integer;
begin
  SetLength(Result, 0);
  if (AIdx < 0) or (AIdx > High(FEpg)) then Exit;
  for I := 0 to High(FEpg[AIdx]) do
  begin
    if (FEpg[AIdx][I].StopUtc > AWinStartUtc) and (FEpg[AIdx][I].StartUtc < AWinEndUtc) then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := FEpg[AIdx][I];
    end;
  end;
end;

{ --- Async Channel Logo Downloader & Premultiplied BGRA Converter --- }

function GetFileByteSize(const APath: string): Int64;
var
  FS: TFileStream;
begin
  Result := -1;
  if not FileExists(APath) then Exit;
  FS := nil;
  try
    try
      FS := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
      Result := FS.Size;
    except
      Result := -1;
    end;
  finally
    FreeAndNil(FS);
  end;
end;

function ConvertLogoImageToBgraFile(const AImgFile, ADestBgra: string; ADestW, ADestH: Integer): Boolean;
var
  FS: TFileStream;
  Hdr: array[0..511] of Byte;
  GotHdr: LongInt;
  Reader: TFPCustomImageReader;
  Img: TFPMemoryImage;
  SrcW, SrcH, FitW, FitH, OffX, OffY, DX, DY: Integer;
  Scale, SX, SY, FX, FY, W00, W10, W01, W11: Double;
  X0, Y0, X1, Y1: Integer;
  C00, C10, C01, C11: TFPColor;
  R, G, B, A: Double;
  RB, GB, BB, AB: Byte;
  Buf: array of Byte;
  OutIdx: Integer;
  OutF: TFileStream;
  TmpPath, LoadFile: string;
  {$IFNDEF WINDOWS}
  ConvPng, SniffText: string;
  IsWebP, IsSvg, ConvOk: Boolean;
  RsvgW, RsvgH: Integer;
  {$ENDIF}
begin
  Result := False;
  if (not FileExists(AImgFile)) or (ADestW < 8) or (ADestH < 8) or (ADestW > 512) or (ADestH > 512) then Exit;

  // Sniff magic bytes to pick exact FCL image reader (PNG / JPEG / GIF / BMP) or optional SVG/WebP converter
  FillChar(Hdr, SizeOf(Hdr), 0);
  GotHdr := 0;
  FS := nil;
  try
    try
      FS := TFileStream.Create(AImgFile, fmOpenRead or fmShareDenyNone);
      if (FS.Size < 16) or (FS.Size > 8 * 1024 * 1024) then Exit;
      GotHdr := FS.Read(Hdr[0], SizeOf(Hdr));
    except
      Exit;
    end;
  finally
    FreeAndNil(FS);
  end;
  if GotHdr < 12 then Exit;

  LoadFile := AImgFile;
  {$IFNDEF WINDOWS}
  ConvPng := '';
  {$ENDIF}
  Reader := nil;
  if (Hdr[0] = $89) and (Hdr[1] = $50) and (Hdr[2] = $4E) and (Hdr[3] = $47) then
    Reader := TFPReaderPNG.Create
  else if (Hdr[0] = $FF) and (Hdr[1] = $D8) and (Hdr[2] = $FF) then
    Reader := TFPReaderJPEG.Create
  else if (Hdr[0] = Ord('G')) and (Hdr[1] = Ord('I')) and (Hdr[2] = Ord('F')) then
    Reader := TFPReaderGIF.Create
  else if (Hdr[0] = Ord('B')) and (Hdr[1] = Ord('M')) then
    Reader := TFPReaderBMP.Create
  else
  begin
    {$IFNDEF WINDOWS}
    IsWebP := (Hdr[0] = Ord('R')) and (Hdr[1] = Ord('I')) and (Hdr[2] = Ord('F')) and (Hdr[3] = Ord('F')) and
              (Hdr[8] = Ord('W')) and (Hdr[9] = Ord('E')) and (Hdr[10] = Ord('B')) and (Hdr[11] = Ord('P'));
    IsSvg := False;
    if not IsWebP then
    begin
      SetString(SniffText, PAnsiChar(@Hdr[0]), GotHdr);
      SniffText := LowerCase(SniffText);
      IsSvg := (Pos('<svg', SniffText) > 0) and (Pos('<html', SniffText) = 0);
    end;

    if IsWebP or IsSvg then
    begin
      EnsureLogoConvertersChecked;
      ConvPng := AImgFile + '.conv.png';
      ConvOk := False;
      if IsWebP then
      begin
        if GDwebpExe <> '' then
          ConvOk := RunLogoConverterCmd(GDwebpExe, ['-quiet', AImgFile, '-o', ConvPng], ConvPng);
        if (not ConvOk) and (GFfmpegExe <> '') then
          ConvOk := RunLogoConverterCmd(GFfmpegExe, ['-nostdin', '-loglevel', 'error', '-y', '-i', AImgFile, '-frames:v', '1', ConvPng], ConvPng);
      end
      else if IsSvg then
      begin
        if GRsvgConvertExe <> '' then
        begin
          RsvgW := Math.Min(512, ADestW * 2);
          RsvgH := Math.Min(512, ADestH * 2);
          ConvOk := RunLogoConverterCmd(GRsvgConvertExe,
            ['-w', IntToStr(RsvgW), '-h', IntToStr(RsvgH), '--keep-aspect-ratio', '-f', 'png', '-o', ConvPng, AImgFile],
            ConvPng);
        end;
      end;
      if ConvOk then
      begin
        LoadFile := ConvPng;
        Reader := TFPReaderPNG.Create;
      end
      else
        Exit;
    end
    else
      Exit;
    {$ELSE}
    Exit; // Skip SVG/WebP/HTML cleanly without stalling
    {$ENDIF}
  end;

  Img := TFPMemoryImage.Create(0, 0);
  try
    try
      Img.LoadFromFile(LoadFile, Reader);
    except
      Exit;
    end;
    SrcW := Img.Width;
    SrcH := Img.Height;
    if (SrcW <= 0) or (SrcH <= 0) or (SrcW > 4096) or (SrcH > 4096) then Exit;

    // Aspect-preserving contain inside (ADestW, ADestH)
    Scale := Math.Min(ADestW / SrcW, ADestH / SrcH);
    FitW := Math.Max(1, Math.Min(ADestW, Round(SrcW * Scale)));
    FitH := Math.Max(1, Math.Min(ADestH, Round(SrcH * Scale)));
    OffX := (ADestW - FitW) div 2;
    OffY := (ADestH - FitH) div 2;

    SetLength(Buf, ADestW * ADestH * 4);
    FillChar(Buf[0], Length(Buf), 0);

    for DY := 0 to FitH - 1 do
    begin
      SY := ((DY + 0.5) * SrcH / FitH) - 0.5;
      if SY < 0 then SY := 0;
      if SY > SrcH - 1 then SY := SrcH - 1;
      Y0 := Trunc(SY);
      Y1 := Math.Min(SrcH - 1, Y0 + 1);
      FY := SY - Y0;

      for DX := 0 to FitW - 1 do
      begin
        SX := ((DX + 0.5) * SrcW / FitW) - 0.5;
        if SX < 0 then SX := 0;
        if SX > SrcW - 1 then SX := SrcW - 1;
        X0 := Trunc(SX);
        X1 := Math.Min(SrcW - 1, X0 + 1);
        FX := SX - X0;

        C00 := Img.Colors[X0, Y0];
        C10 := Img.Colors[X1, Y0];
        C01 := Img.Colors[X0, Y1];
        C11 := Img.Colors[X1, Y1];

        W00 := (1.0 - FX) * (1.0 - FY);
        W10 := FX * (1.0 - FY);
        W01 := (1.0 - FX) * FY;
        W11 := FX * FY;

        A := (C00.alpha * W00 + C10.alpha * W10 + C01.alpha * W01 + C11.alpha * W11) / 257.0;
        R := (C00.red   * W00 + C10.red   * W10 + C01.red   * W01 + C11.red   * W11) / 257.0;
        G := (C00.green * W00 + C10.green * W10 + C01.green * W01 + C11.green * W11) / 257.0;
        B := (C00.blue  * W00 + C10.blue  * W10 + C01.blue  * W01 + C11.blue  * W11) / 257.0;

        AB := Byte(EnsureRange(Round(A), 0, 255));
        // Premultiplied BGRA required by mpv overlay-add
        BB := Byte(EnsureRange(Round((B * AB) / 255.0), 0, 255));
        GB := Byte(EnsureRange(Round((G * AB) / 255.0), 0, 255));
        RB := Byte(EnsureRange(Round((R * AB) / 255.0), 0, 255));

        OutIdx := ((OffY + DY) * ADestW + (OffX + DX)) * 4;
        Buf[OutIdx]     := BB;
        Buf[OutIdx + 1] := GB;
        Buf[OutIdx + 2] := RB;
        Buf[OutIdx + 3] := AB;
      end;
    end;

    TmpPath := ADestBgra + '.tmp';
    if FileExists(TmpPath) then SysUtils.DeleteFile(TmpPath);
    OutF := nil;
    try
      try
        OutF := TFileStream.Create(TmpPath, fmCreate);
        OutF.WriteBuffer(Buf[0], Length(Buf));
        FreeAndNil(OutF);
        if FileExists(ADestBgra) then SysUtils.DeleteFile(ADestBgra);
        Result := RenameFile(TmpPath, ADestBgra);
      except
        FreeAndNil(OutF);
        if FileExists(TmpPath) then SysUtils.DeleteFile(TmpPath);
        Result := False;
      end;
    finally
      FreeAndNil(OutF);
    end;
  finally
    Img.Free;
    Reader.Free;
    {$IFNDEF WINDOWS}
    if (ConvPng <> '') and FileExists(ConvPng) then
      SysUtils.DeleteFile(ConvPng);
    {$ENDIF}
  end;
end;

{ TIptvLogoWorker }

constructor TIptvLogoWorker.Create(AOwner: TIptvLogoCache);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FOwner := AOwner;
  FCancelReq := False;
  Start;
end;

procedure TIptvLogoWorker.RequestCancel;
begin
  FCancelReq := True;
  Terminate;
end;

procedure TIptvLogoWorker.Execute;
var
  Req: TIptvLogoReq;
  Hash, RawImgPath, BgraPath, Key: string;
  HaveImg, Ok: Boolean;
begin
  while (not Terminated) and (not FCancelReq) do
  begin
    if not FOwner.PopNextRequest(Req) then
    begin
      Sleep(50);
      Continue;
    end;
    if Terminated or FCancelReq then Break;

    Hash := SimpleHash8(Req.Url);
    RawImgPath := FOwner.FLogoDir + 'logo_' + Hash + '.img';
    BgraPath := FOwner.FLogoDir + 'logo_' + Hash + '_' + IntToStr(Req.W) + 'x' + IntToStr(Req.H) + '.bgra';
    Key := Hash + '_' + IntToStr(Req.W) + 'x' + IntToStr(Req.H);

    // Already ready on disk?
    if IsCacheFresh(BgraPath, LOGO_CACHE_TTL_HOURS) and
       (GetFileByteSize(BgraPath) = Int64(Req.W) * Req.H * 4) then
    begin
      FOwner.MarkReady(Key);
      Continue;
    end;

    HaveImg := IsCacheFresh(RawImgPath, LOGO_CACHE_TTL_HOURS) and (GetFileByteSize(RawImgPath) >= 16);
    if not HaveImg then
      HaveImg := DownloadUrlToFile(Req.Url, RawImgPath, 8, @FCancelReq);
    if Terminated or FCancelReq then Break;

    Ok := False;
    if HaveImg then
      Ok := ConvertLogoImageToBgraFile(RawImgPath, BgraPath, Req.W, Req.H);

    if Ok then
      FOwner.MarkReady(Key)
    else
      FOwner.MarkFailed(Req.Url);
  end;
end;

{ TIptvLogoCache }

constructor TIptvLogoCache.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FFailedUrls := TStringList.Create;
  FFailedUrls.Sorted := True;
  FFailedUrls.Duplicates := dupIgnore;
  FReadyKeys := TStringList.Create;
  FReadyKeys.Sorted := True;
  FReadyKeys.Duplicates := dupIgnore;
  FHasUpdates := False;
  FLogoDir := GetIptvLogoCacheDir;
  FWorker := TIptvLogoWorker.Create(Self);
end;

destructor TIptvLogoCache.Destroy;
begin
  if Assigned(FWorker) then
  begin
    FWorker.RequestCancel;
    FWorker.WaitFor;
    FreeAndNil(FWorker);
  end;
  FreeAndNil(FReadyKeys);
  FreeAndNil(FFailedUrls);
  FreeAndNil(FLock);
  inherited Destroy;
end;

function TIptvLogoCache.PopNextRequest(out AReq: TIptvLogoReq): Boolean;
var
  I, LastIdx: Integer;
begin
  Result := False;
  FLock.Enter;
  try
    if Length(FQueue) = 0 then Exit;
    // LIFO so the most recently scrolled/visible channels are fetched first!
    LastIdx := High(FQueue);
    AReq := FQueue[LastIdx];
    SetLength(FQueue, LastIdx);
    // Avoid unused warning
    I := LastIdx;
    if I < 0 then ;
    Result := True;
  finally
    FLock.Leave;
  end;
end;

procedure TIptvLogoCache.MarkFailed(const AUrl: string);
begin
  FLock.Enter;
  try
    FFailedUrls.Add(AUrl);
  finally
    FLock.Leave;
  end;
end;

procedure TIptvLogoCache.MarkReady(const AKey: string);
begin
  FLock.Enter;
  try
    FReadyKeys.Add(AKey);
    FHasUpdates := True;
  finally
    FLock.Leave;
  end;
end;

function TIptvLogoCache.TryGetLogoBgra(const AUrl: string; AW, AH: Integer; out ABgraPath: string): Boolean;
var
  CleanUrl, Hash, Key: string;
  I, N: Integer;
begin
  Result := False;
  ABgraPath := '';
  CleanUrl := Trim(AUrl);
  if (CleanUrl = '') or (not IsRemoteUrl(CleanUrl)) then Exit;
  if (AW < 8) or (AH < 8) or (AW > 512) or (AH > 512) then Exit;

  Hash := SimpleHash8(CleanUrl);
  Key := Hash + '_' + IntToStr(AW) + 'x' + IntToStr(AH);
  ABgraPath := FLogoDir + 'logo_' + Key + '.bgra';

  FLock.Enter;
  try
    if FReadyKeys.IndexOf(Key) >= 0 then
    begin
      if FileExists(ABgraPath) then Exit(True);
    end;
    if FFailedUrls.IndexOf(CleanUrl) >= 0 then Exit(False);
  finally
    FLock.Leave;
  end;

  // Fast disk-cache hit across restarts (7-day TTL)
  if IsCacheFresh(ABgraPath, LOGO_CACHE_TTL_HOURS) and
     (GetFileByteSize(ABgraPath) = Int64(AW) * AH * 4) then
  begin
    FLock.Enter;
    try
      FReadyKeys.Add(Key);
    finally
      FLock.Leave;
    end;
    Exit(True);
  end;

  // Enqueue async fetch (deduplicated, capped at 24 pending items)
  FLock.Enter;
  try
    for I := 0 to High(FQueue) do
      if (FQueue[I].Url = CleanUrl) and (FQueue[I].W = AW) and (FQueue[I].H = AH) then
        Exit(False);
    N := Length(FQueue);
    if N >= 24 then
    begin
      for I := 0 to N - 2 do
        FQueue[I] := FQueue[I + 1];
      N := 23;
    end;
    SetLength(FQueue, N + 1);
    FQueue[N].Url := CleanUrl;
    FQueue[N].W := AW;
    FQueue[N].H := AH;
  finally
    FLock.Leave;
  end;
end;

function TIptvLogoCache.ConsumeUpdates: Boolean;
begin
  FLock.Enter;
  try
    Result := FHasUpdates;
    FHasUpdates := False;
  finally
    FLock.Leave;
  end;
end;

end.
