unit uWebCompanion;
{
  LAN Companion Web server for PlayOnTV (Zero external dependencies - FPC fcl-web fphttpserver).
  Provides:
  - Opt-in LAN HTTP server on a dedicated background TThread (OFF by default).
  - Persistent password authentication -> permanent derived auth key + long-lived HttpOnly cookie (never expires).
  - Per-IP brute-force rate limiting (5 failures / 60s -> HTTP 429) and constant-time comparisons.
  - Thread-safe command queue drained on the LCL main thread (type text, remote nav, touchpad mouse,
    master volume/mute, power actions, Quick Editor for categories/PWA tiles, and magic-byte validated
    wallpaper/cover image uploads).
  - Pure-Pascal ISO/IEC 18004 QR Code encoder (Versions 1..4, EC Level L) & 10-foot QR/Password overlay.
}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, ExtCtrls, LCLType, SyncObjs,
  fphttpserver, HTTPDefs, fpjson, jsonparser,
  uTypes, uI18n, uInputManager, uDialogCommon, uSystemPower, uUiAudio, uAudioControl;

type
  TQRBoolGrid = array of array of Boolean;

  TQRMatrix = record
    Size: Integer;
    Modules: TQRBoolGrid;
  end;

  TCompanionCmdKind = (
    ccNone,
    ccTypeText,
    ccSpecialKey,
    ccNav,
    ccMouseMove,
    ccMouseClick,
    ccMouseWheel,
    ccVolume,
    ccMuteToggle,
    ccPower,
    ccEditorTileSave,
    ccEditorTileDelete,
    ccEditorTileMove,
    ccEditorTabSave,
    ccEditorTabDelete,
    ccEditorTabMove,
    ccUploadImage
  );

  TCompanionCmd = record
    Kind: TCompanionCmdKind;
    TextVal: string;
    StrVal1: string;
    StrVal2: string;
    StrVal3: string;
    StrVal4: string;
    StrVal5: string;
    IntVal1: Integer;
    IntVal2: Integer;
    IntVal3: Integer;
    BoolVal: Boolean;
    BoolVal2: Boolean;
  end;

  TCompanionFailBucket = record
    ClientIP: string;
    FailCount: Integer;
    WindowStartTick: QWord;
  end;

  TWebCompanionServer = class;

  TCompanionHttpThread = class(TThread)
  private
    FOwner: TWebCompanionServer;
    FPort: Integer;
    FStateLock: TCriticalSection;
    FReadyEvent: TEvent;
    FBoundOk: Boolean;
    FStartFailed: Boolean;
    FStartError: string;
    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    procedure HandleAcceptIdle(Sender: TObject);
    procedure SignalReady(ASuccess: Boolean; const AErr: string = '');
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TWebCompanionServer; APort: Integer);
    destructor Destroy; override;
    procedure RequestShutdown;
    function WaitReady(ATimeoutMs: Cardinal; out ABoundOk, AFailed: Boolean; out AErr: string): Boolean;
  end;

  TWebCompanionServer = class
  private
    FLock: TCriticalSection;
    FThread: TCompanionHttpThread;
    FRunning: Boolean;
    FPort: Integer;
    FLanIP: string;
    FLocalIPs: array of string;
    FLastLanRefreshTick: QWord;
    FPassword: string;
    FSessionHashes: array of string;
    FLastError: string;
    FStateCoreJson: string;
    FCachedVol: Integer;
    FCachedMuted: Boolean;
    FLastAudioQueryTick: QWord;
    FLastClientTick: QWord;
    FEmbeddedHtmlCache: string;
    FQueue: array of TCompanionCmd;
    FFailBuckets: array of TCompanionFailBucket;
    function GetIsRunning: Boolean;
    function GetPassword: string;
    function GetLanIP: string;
    function GenerateRandomPassword: string;
    function GenerateRandomHex(ByteCount: Integer): string;
    function ConstantTimeEquals(const A, B: string): Boolean;
    function GetSessionsFilePath: string;
    procedure LoadPersistedSessionsLocked;
    procedure SavePersistedSessionsLocked;
    function IssueSessionToken: string;
    procedure RevokeSessionToken(const AToken: string);
    procedure TouchClientActivity;
    function ReadRequestHeader(ARequest: TFPHTTPConnectionRequest; const AName: string): string;
    function ReadRequestCookie(ARequest: TFPHTTPConnectionRequest; const ACookieName: string): string;
    function ExtractBearerToken(ARequest: TFPHTTPConnectionRequest): string;
    function IsHostAndOriginAllowed(ARequest: TFPHTTPConnectionRequest; const APath: string): Boolean;
    function IsRateLimited(const ClientIP: string): Boolean;
    procedure RecordAuthFailure(const ClientIP: string);
    procedure ClearAuthFailures(const ClientIP: string);
    function ValidateAuth(ARequest: TFPHTTPConnectionRequest;
      const BodyAuth: string; out PresentedToken: string): Boolean;
    procedure EnqueueCommand(const Cmd: TCompanionCmd);
    function GetEmbeddedCompanionHtml: string;
    function LoadCompanionHtml: string;
    function BuildStateResponseJson: string;
    function SaveUploadedImage(const TargetKind, RawB64: string; out RelPath, ErrMsg: string): Boolean;
    procedure DispatchHttpRequest(ARequest: TFPHTTPConnectionRequest;
      AResponse: TFPHTTPConnectionResponse);
  public
    constructor Create;
    destructor Destroy; override;
    function StartServer(APort: Integer; const APassword: string = ''): Boolean;
    procedure StopServer;
    function RestartServer(APort: Integer; const APassword: string = ''): Boolean;
    procedure SetPassword(const APassword: string);
    procedure RefreshLanIP;
    procedure UpdateStateSnapshot(const AJson: string);
    procedure UpdateCachedAudio(AVolPct: Integer; AMuted: Boolean; AInvalidate: Boolean = False);
    function HasRecentClient(AWindowMs: QWord = 12000): Boolean;
    function DequeueCommand(out Cmd: TCompanionCmd): Boolean;
    function ServerURL: string;
    property IsRunning: Boolean read GetIsRunning;
    property Port: Integer read FPort;
    property LanIP: string read GetLanIP;
    property Password: string read GetPassword;
    property LastError: string read FLastError;
  end;

function WebCompanion: TWebCompanionServer;
function DetectLocalLanIP: string;
function BuildQRCodeMatrix(const AText: string; out Matrix: TQRMatrix): Boolean;
procedure DrawQRCodeOnCanvas(ACanvas: TCanvas; const TargetRect: TRect; const Matrix: TQRMatrix);
function ShowCompanionQRDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean = False): Boolean;

implementation

uses
  {$IFDEF UNIX}
  BaseUnix, Process, FileUtil,
  {$ENDIF}
  Math, StrUtils, Base64, Sockets, ssockets;

const
  COMPANION_MAX_FAILS = 5;
  COMPANION_RATE_WINDOW_MS = QWord(60) * 1000;
  COMPANION_MAX_JSON_BYTES = 65536;
  COMPANION_MAX_UPLOAD_B64_BYTES = 9000000;
  COMPANION_MAX_UPLOAD_RAW_BYTES = 6 * 1024 * 1024;
  COMPANION_MAX_QUEUE = 128;
  COMPANION_MAX_SESSIONS = 64;
  COMPANION_MAX_CONCURRENT_CONNS = 24;
  COMPANION_MAX_HEADER_LINE = 8192;
  COMPANION_MAX_HEADER_COUNT = 64;
  COMPANION_MAX_HEADER_BYTES = 32768;

  // ISO/IEC 18004 Table C.1 format strings for EC Level L (01), Masks 0..7 (XORed with $5412)
  QR_FORMAT_L: array[0..7] of Word = (
    $77C4, $72F3, $7DAA, $789D, $662F, $6318, $6C41, $6976
  );

  FALLBACK_COMPANION_HTML =
    '<!DOCTYPE html><html><head><meta charset="UTF-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>PlayOnTV Companion</title>' +
    '<style>body{background:#0b0d14;color:#f4f4f8;font-family:sans-serif;padding:24px;text-align:center;}</style>' +
    '</head><body><h2>PlayOnTV Companion</h2>' +
    '<p>Companion HTML asset (assets/companion/index.html) was not found.</p></body></html>';

  // Built-in UTF-8 Base64 copy of assets/companion/index.html used automatically if external file is missing.
  EMBEDDED_COMPANION_B64: array[0..483] of string = (
    'PCFET0NUWVBFIGh0bWw+CjwhLS0gUExBWU9OVFYtQ09NUEFOSU9OLVBST1RPOjUgLS0+CjxodG1sIGxhbmc9ImVuIj4KPGhlYWQ+CjxtZXRhIGNoYXJzZXQ9',
    'IlVURi04Ij4KPG1ldGEgbmFtZT0idmlld3BvcnQiIGNvbnRlbnQ9IndpZHRoPWRldmljZS13aWR0aCxpbml0aWFsLXNjYWxlPTEsbWF4aW11bS1zY2FsZT0x',
    'LHVzZXItc2NhbGFibGU9bm8sdmlld3BvcnQtZml0PWNvdmVyIj4KPG1ldGEgbmFtZT0idGhlbWUtY29sb3IiIGNvbnRlbnQ9IiMwYjBkMTQiPgo8dGl0bGU+',
    'UGxheU9uVFYgQ29tcGFuaW9uPC90aXRsZT4KPHN0eWxlPgo6cm9vdHsKICAtLWJnOiMwYjBkMTQ7LS1iZzI6IzE0MTgyNDstLWJnMzojMWQyMjMzOy0tYm9y',
    'ZGVyOnJnYmEoMjU1LDI1NSwyNTUsLjEpOwogIC0tdHh0OiNmNGY0Zjg7LS1tdXRlZDojOTRhM2I4Oy0tYWNjOiMzOGJkZjg7LS1hY2MyOiMwMjg0Yzc7CiAg',
    'LS1vazojMjJjNTVlOy0td2FybjojZjU5ZTBiOy0tZXJyOiNlZjQ0NDQ7LS1yOjE0cHg7Cn0KKntib3gtc2l6aW5nOmJvcmRlci1ib3g7LXdlYmtpdC10YXAt',
    'aGlnaGxpZ2h0LWNvbG9yOnRyYW5zcGFyZW50O30KaHRtbCxib2R5e21hcmdpbjowO3BhZGRpbmc6MDtiYWNrZ3JvdW5kOnZhcigtLWJnKTtjb2xvcjp2YXIo',
    'LS10eHQpO2ZvbnQtZmFtaWx5Oi1hcHBsZS1zeXN0ZW0sQmxpbmtNYWNTeXN0ZW1Gb250LCJTZWdvZSBVSSIsUm9ib3RvLHNhbnMtc2VyaWY7bWluLWhlaWdo',
    'dDoxMDAlO292ZXJzY3JvbGwtYmVoYXZpb3I6bm9uZTt9CmJ1dHRvbixpbnB1dCx0ZXh0YXJlYSxzZWxlY3R7Zm9udDppbmhlcml0O2NvbG9yOmluaGVyaXQ7',
    'fQpidXR0b257Y3Vyc29yOnBvaW50ZXI7Ym9yZGVyOjFweCBzb2xpZCB2YXIoLS1ib3JkZXIpO2JhY2tncm91bmQ6dmFyKC0tYmczKTtib3JkZXItcmFkaXVz',
    'OjEycHg7cGFkZGluZzoxMnB4IDE0cHg7Zm9udC13ZWlnaHQ6NjAwO3RyYW5zaXRpb246dHJhbnNmb3JtIC4wOHMsYmFja2dyb3VuZCAuMTVzLGJvcmRlci1j',
    'b2xvciAuMTVzO30KYnV0dG9uOmFjdGl2ZXt0cmFuc2Zvcm06c2NhbGUoLjk3KTt9CmJ1dHRvbi5wcmltYXJ5e2JhY2tncm91bmQ6dmFyKC0tYWNjKTtjb2xv',
    'cjojMDYxMzFmO2JvcmRlci1jb2xvcjp0cmFuc3BhcmVudDt9CmJ1dHRvbi5kYW5nZXJ7YmFja2dyb3VuZDpyZ2JhKDIzOSw2OCw2OCwuMTYpO2NvbG9yOiNm',
    'Y2E1YTU7Ym9yZGVyLWNvbG9yOnJnYmEoMjM5LDY4LDY4LC4zOCk7fQpidXR0b24ub2t7YmFja2dyb3VuZDpyZ2JhKDM0LDE5Nyw5NCwuMTgpO2NvbG9yOiM4',
    'NmVmYWM7Ym9yZGVyLWNvbG9yOnJnYmEoMzQsMTk3LDk0LC40KTt9CmJ1dHRvbi5naG9zdHtiYWNrZ3JvdW5kOnRyYW5zcGFyZW50O2JvcmRlci1jb2xvcjp2',
    'YXIoLS1ib3JkZXIpO2NvbG9yOnZhcigtLW11dGVkKTt9CmJ1dHRvbi5zbXtwYWRkaW5nOjhweCAxMHB4O2ZvbnQtc2l6ZToxM3B4O2JvcmRlci1yYWRpdXM6',
    'MTBweDt9CmJ1dHRvbjpkaXNhYmxlZHtvcGFjaXR5Oi40NTtjdXJzb3I6bm90LWFsbG93ZWQ7fQppbnB1dCx0ZXh0YXJlYSxzZWxlY3R7d2lkdGg6MTAwJTti',
    'YWNrZ3JvdW5kOiMwZjEyMWM7Ym9yZGVyOjFweCBzb2xpZCB2YXIoLS1ib3JkZXIpO2JvcmRlci1yYWRpdXM6MTJweDtwYWRkaW5nOjEycHggMTRweDtvdXRs',
    'aW5lOm5vbmU7Zm9udC1zaXplOjE1cHg7fQppbnB1dDpmb2N1cyx0ZXh0YXJlYTpmb2N1cyxzZWxlY3Q6Zm9jdXN7Ym9yZGVyLWNvbG9yOnZhcigtLWFjYyk7',
    'fQouaGlkZGVue2Rpc3BsYXk6bm9uZSFpbXBvcnRhbnQ7fQoud3JhcHttYXgtd2lkdGg6NjgwcHg7bWFyZ2luOjAgYXV0bztwYWRkaW5nOjE0cHggMTRweCA5',
    'MnB4O30KaGVhZGVye2Rpc3BsYXk6ZmxleDthbGlnbi1pdGVtczpjZW50ZXI7anVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47Z2FwOjEwcHg7cGFkZGlu',
    'ZzoxMnB4IDE2cHg7YmFja2dyb3VuZDpyZ2JhKDIwLDI0LDM2LC45Mik7Ym9yZGVyLWJvdHRvbToxcHggc29saWQgdmFyKC0tYm9yZGVyKTtwb3NpdGlvbjpz',
    'dGlja3k7dG9wOjA7ei1pbmRleDoyMDtiYWNrZHJvcC1maWx0ZXI6Ymx1cigxMHB4KTt9Ci5icmFuZHtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVy',
    'O2dhcDoxMHB4O30KLmRvdHt3aWR0aDoxMHB4O2hlaWdodDoxMHB4O2JvcmRlci1yYWRpdXM6NTAlO2JhY2tncm91bmQ6dmFyKC0tb2spO2JveC1zaGFkb3c6',
    'MCAwIDEwcHggdmFyKC0tb2spO30KLmRvdC5vZmZ7YmFja2dyb3VuZDp2YXIoLS1lcnIpO2JveC1zaGFkb3c6bm9uZTt9Ci5icmFuZCBoMXttYXJnaW46MDtm',
    'b250LXNpemU6MTZweDtsZXR0ZXItc3BhY2luZzouMnB4O30KLmJyYW5kIHNtYWxse2Rpc3BsYXk6YmxvY2s7Zm9udC1zaXplOjExcHg7Y29sb3I6dmFyKC0t',
    'bXV0ZWQpO30KLmNhcmR7YmFja2dyb3VuZDp2YXIoLS1iZzIpO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtib3JkZXItcmFkaXVzOnZhcigtLXIp',
    'O3BhZGRpbmc6MTZweDttYXJnaW4tYm90dG9tOjE0cHg7fQouY2FyZCBoMnttYXJnaW46MCAwIDEwcHg7Zm9udC1zaXplOjE1cHg7Y29sb3I6dmFyKC0tYWNj',
    'KTtsZXR0ZXItc3BhY2luZzouM3B4O3RleHQtdHJhbnNmb3JtOnVwcGVyY2FzZTt9Ci5yb3d7ZGlzcGxheTpmbGV4O2dhcDo4cHg7YWxpZ24taXRlbXM6Y2Vu',
    'dGVyO30KLnJvdy53cmFwLXJ7ZmxleC13cmFwOndyYXA7fQouZ3Jvd3tmbGV4OjE7fQoubXV0ZWR7Y29sb3I6dmFyKC0tbXV0ZWQpO2ZvbnQtc2l6ZToxM3B4',
    'O30KLmF1dGgtYm94e21heC13aWR0aDozODBweDttYXJnaW46MTB2aCBhdXRvIDA7dGV4dC1hbGlnbjpjZW50ZXI7fQoucGFzcy1yb3d7ZGlzcGxheTpmbGV4',
    'O2dhcDo4cHg7YWxpZ24taXRlbXM6Y2VudGVyO21hcmdpbjoxNHB4IDA7fQoucGFzcy1pbnB1dHtmb250LXNpemU6MThweDtsZXR0ZXItc3BhY2luZzoxcHg7',
    'cGFkZGluZzoxM3B4IDE0cHg7Zm9udC13ZWlnaHQ6NjAwO30KLm5hdntwb3NpdGlvbjpmaXhlZDtsZWZ0OjA7cmlnaHQ6MDtib3R0b206MDtiYWNrZ3JvdW5k',
    'OnJnYmEoMTUsMTgsMjgsLjk2KTtib3JkZXItdG9wOjFweCBzb2xpZCB2YXIoLS1ib3JkZXIpO2Rpc3BsYXk6ZmxleDt6LWluZGV4OjMwO3BhZGRpbmctYm90',
    'dG9tOmVudihzYWZlLWFyZWEtaW5zZXQtYm90dG9tKTt9Ci5uYXYgYnV0dG9ue2ZsZXg6MTtib3JkZXI6bm9uZTtib3JkZXItcmFkaXVzOjA7YmFja2dyb3Vu',
    'ZDp0cmFuc3BhcmVudDtjb2xvcjp2YXIoLS1tdXRlZCk7cGFkZGluZzoxMnB4IDZweDtmb250LXNpemU6MTJweDtkaXNwbGF5OmZsZXg7ZmxleC1kaXJlY3Rp',
    'b246Y29sdW1uO2FsaWduLWl0ZW1zOmNlbnRlcjtnYXA6NHB4O30KLm5hdiBidXR0b24uYWN0aXZle2NvbG9yOnZhcigtLWFjYyk7YmFja2dyb3VuZDpyZ2Jh',
    'KDU2LDE4OSwyNDgsLjEpO30KLm5hdiBzcGFuLmljb3tmb250LXNpemU6MTlweDtsaW5lLWhlaWdodDoxO30KLnRvdWNocGFke2hlaWdodDoyMDBweDtiYWNr',
    'Z3JvdW5kOmxpbmVhci1ncmFkaWVudCgxNDVkZWcsIzExMTYyNiwjMTcxZDMxKTtib3JkZXI6MXB4IHNvbGlkIHJnYmEoNTYsMTg5LDI0OCwuMjgpO2JvcmRl',
    'ci1yYWRpdXM6MTZweDtwb3NpdGlvbjpyZWxhdGl2ZTt0b3VjaC1hY3Rpb246bm9uZTt1c2VyLXNlbGVjdDpub25lO2Rpc3BsYXk6ZmxleDthbGlnbi1pdGVt',
    'czpjZW50ZXI7anVzdGlmeS1jb250ZW50OmNlbnRlcjtjb2xvcjpyZ2JhKDE0OCwxNjMsMTg0LC41NSk7Zm9udC1zaXplOjEzcHg7Zm9udC13ZWlnaHQ6NjAw',
    'O21hcmdpbi1ib3R0b206MTBweDt9Ci5kcGFke2Rpc3BsYXk6Z3JpZDtncmlkLXRlbXBsYXRlLWNvbHVtbnM6cmVwZWF0KDMsMWZyKTtnYXA6OHB4O21heC13',
    'aWR0aDoyNzBweDttYXJnaW46MCBhdXRvIDEycHg7fQouZHBhZCBidXR0b257aGVpZ2h0OjU2cHg7Zm9udC1zaXplOjIwcHg7ZGlzcGxheTpmbGV4O2FsaWdu',
    'LWl0ZW1zOmNlbnRlcjtqdXN0aWZ5LWNvbnRlbnQ6Y2VudGVyO30KLmRwYWQgLm9rYnRue2JhY2tncm91bmQ6dmFyKC0tYWNjKTtjb2xvcjojMDYxMzFmO2Zv',
    'bnQtc2l6ZToxNnB4O2ZvbnQtd2VpZ2h0OjgwMDt9Ci5ncmlkMntkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOjFmciAxZnI7Z2FwOjhweDt9',
    'Ci5ncmlkM3tkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDt9Ci5ncmlkNHtkaXNwbGF5OmdyaWQ7Z3Jp',
    'ZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCg0LDFmcik7Z2FwOjhweDt9Ci5jaGlwYmFye2Rpc3BsYXk6ZmxleDtnYXA6OHB4O292ZXJmbG93LXg6YXV0bztw',
    'YWRkaW5nLWJvdHRvbTo2cHg7bWFyZ2luLWJvdHRvbToxMHB4O30KLmNoaXB7d2hpdGUtc3BhY2U6bm93cmFwO3BhZGRpbmc6OHB4IDE0cHg7Ym9yZGVyLXJh',
    'ZGl1czo5OTlweDtmb250LXNpemU6MTNweDtiYWNrZ3JvdW5kOnZhcigtLWJnMyk7fQouY2hpcC5hY3RpdmV7YmFja2dyb3VuZDp2YXIoLS1hY2MpO2NvbG9y',
    'OiMwNjEzMWY7Ym9yZGVyLWNvbG9yOnRyYW5zcGFyZW50O30KLnRpbGUtaXRlbXtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2dhcDoxMHB4O3Bh',
    'ZGRpbmc6MTFweDtib3JkZXItcmFkaXVzOjEycHg7YmFja2dyb3VuZDojMGYxMzIwO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTttYXJnaW4tYm90',
    'dG9tOjhweDt9Ci50aWxlLXN3YXRjaHt3aWR0aDoxMHB4O2hlaWdodDo0MnB4O2JvcmRlci1yYWRpdXM6NnB4O2ZsZXgtc2hyaW5rOjA7fQoudGlsZS1tZXRh',
    'e2ZsZXg6MTttaW4td2lkdGg6MDt9Ci50aWxlLXRpdGxle2ZvbnQtd2VpZ2h0OjcwMDtmb250LXNpemU6MTRweDt3aGl0ZS1zcGFjZTpub3dyYXA7b3ZlcmZs',
    'b3c6aGlkZGVuO3RleHQtb3ZlcmZsb3c6ZWxsaXBzaXM7fQoudGlsZS1zdWJ7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0tbXV0ZWQpO3doaXRlLXNwYWNl',
    'Om5vd3JhcDtvdmVyZmxvdzpoaWRkZW47dGV4dC1vdmVyZmxvdzplbGxpcHNpczt9Ci5iYWRnZXtkaXNwbGF5OmlubGluZS1ibG9jaztwYWRkaW5nOjJweCA3',
    'cHg7Ym9yZGVyLXJhZGl1czo2cHg7Zm9udC1zaXplOjEwcHg7Zm9udC13ZWlnaHQ6NzAwO3RleHQtdHJhbnNmb3JtOnVwcGVyY2FzZTtiYWNrZ3JvdW5kOnJn',
    'YmEoNTYsMTg5LDI0OCwuMTYpO2NvbG9yOnZhcigtLWFjYyk7bWFyZ2luLWxlZnQ6NnB4O30KLnN3YXRjaGVze2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2ZsZXgt',
    'd3JhcDp3cmFwO21hcmdpbjo4cHggMDt9Ci5zd3t3aWR0aDozMHB4O2hlaWdodDozMHB4O2JvcmRlci1yYWRpdXM6NTAlO2JvcmRlcjoycHggc29saWQgdHJh',
    'bnNwYXJlbnQ7cGFkZGluZzowO30KLnN3LnNlbHtib3JkZXItY29sb3I6I2ZmZjt0cmFuc2Zvcm06c2NhbGUoMS4xMik7fQouZmllbGR7bWFyZ2luLWJvdHRv',
    'bToxMHB4O30KLmZpZWxkIGxhYmVse2Rpc3BsYXk6YmxvY2s7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0tbXV0ZWQpO21hcmdpbi1ib3R0b206NHB4O2Zv',
    'bnQtd2VpZ2h0OjYwMDt9Ci50b2FzdHtwb3NpdGlvbjpmaXhlZDt0b3A6NjhweDtsZWZ0OjUwJTt0cmFuc2Zvcm06dHJhbnNsYXRlWCgtNTAlKTtiYWNrZ3Jv',
    'dW5kOiMxZTI5M2I7Y29sb3I6I2ZmZjtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWFjYyk7cGFkZGluZzoxMHB4IDE4cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtm',
    'b250LXNpemU6MTNweDtmb250LXdlaWdodDo2MDA7ei1pbmRleDo1MDtib3gtc2hhZG93OjAgOHB4IDI0cHggcmdiYSgwLDAsMCwuNDUpO29wYWNpdHk6MDtw',
    'b2ludGVyLWV2ZW50czpub25lO3RyYW5zaXRpb246b3BhY2l0eSAuMnM7fQoudG9hc3Quc2hvd3tvcGFjaXR5OjE7fQoudm9sLXJhbmdle2FjY2VudC1jb2xv',
    'cjp2YXIoLS1hY2MpO3BhZGRpbmc6MDtoZWlnaHQ6MzZweDt9Ci5jb25maXJtLWJhcntiYWNrZ3JvdW5kOnJnYmEoMjM5LDY4LDY4LC4xMik7Ym9yZGVyOjFw',
    'eCBzb2xpZCByZ2JhKDIzOSw2OCw2OCwuNCk7Ym9yZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6MTBweCAxMnB4O21hcmdpbi10b3A6MTBweDtkaXNwbGF5OmZs',
    'ZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDo4cHg7Zm9udC1zaXplOjEzcHg7fQo8L3N0eWxlPgo8L2hl',
    'YWQ+Cjxib2R5Pgo8aGVhZGVyIGlkPSJ0b3BCYXIiIGNsYXNzPSJoaWRkZW4iPgogIDxkaXYgY2xhc3M9ImJyYW5kIj4KICAgIDxkaXYgaWQ9InN0YXR1c0Rv',
    'dCIgY2xhc3M9ImRvdCI+PC9kaXY+CiAgICA8ZGl2PgogICAgICA8aDE+UGxheU9uVFYgQ29tcGFuaW9uPC9oMT4KICAgICAgPHNtYWxsIGlkPSJzdGF0dXNT',
    'dWIiPkxBTiBDb25uZWN0ZWQ8L3NtYWxsPgogICAgPC9kaXY+CiAgPC9kaXY+CiAgPGJ1dHRvbiBpZD0iYnRuTG9nb3V0IiBjbGFzcz0iZ2hvc3Qgc20iPkxv',
    'Z291dDwvYnV0dG9uPgo8L2hlYWRlcj4KCjxkaXYgaWQ9InRvYXN0IiBjbGFzcz0idG9hc3QiPjwvZGl2PgoKPHNlY3Rpb24gaWQ9ImxvZ2luVmlldyIgY2xh',
    'c3M9IndyYXAiPgogIDxkaXYgY2xhc3M9ImNhcmQgYXV0aC1ib3giPgogICAgPGgxIHN0eWxlPSJtYXJnaW46MCAwIDZweDtmb250LXNpemU6MjJweDsiPlBs',
    'YXlPblRWIENvbXBhbmlvbjwvaDE+CiAgICA8cCBjbGFzcz0ibXV0ZWQiIGlkPSJsYmxQYXNzSGVscCI+RW50ZXIgdGhlIENvbXBhbmlvbiBwYXNzd29yZCBz',
    'aG93biBvbiB5b3VyIFRWIHNjcmVlbi48L3A+CiAgICA8ZGl2IGNsYXNzPSJwYXNzLXJvdyI+CiAgICAgIDxpbnB1dCBpZD0icGFzc0lucHV0IiBjbGFzcz0i',
    'cGFzcy1pbnB1dCBncm93IiB0eXBlPSJwYXNzd29yZCIgYXV0b2NvbXBsZXRlPSJjdXJyZW50LXBhc3N3b3JkIiBwbGFjZWhvbGRlcj0iUGFzc3dvcmQiPgog',
    'ICAgICA8YnV0dG9uIGlkPSJidG5TaG93UGFzcyIgdHlwZT0iYnV0dG9uIiBjbGFzcz0iZ2hvc3Qgc20iPlNob3c8L2J1dHRvbj4KICAgIDwvZGl2PgogICAg',
    'PGJ1dHRvbiBpZD0iYnRuTG9naW4iIGNsYXNzPSJwcmltYXJ5IiBzdHlsZT0id2lkdGg6MTAwJTsiPkNvbm5lY3Q8L2J1dHRvbj4KICAgIDxwIGlkPSJsb2dp',
    'bkVyciIgY2xhc3M9Im11dGVkIiBzdHlsZT0iY29sb3I6I2ZjYTVhNTttYXJnaW4tdG9wOjEwcHg7Ij48L3A+CiAgPC9kaXY+Cjwvc2VjdGlvbj4KCjxtYWlu',
    'IGlkPSJhcHBWaWV3IiBjbGFzcz0id3JhcCBoaWRkZW4iPgogIDwhLS0gVEFCIDE6IEtFWUJPQVJEICYgUEFTVEUgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYkti',
    'Ij4KICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIgaWQ9ImhLYlRpdGxlIj5LZXlib2FyZCAmYW1wOyBQYXN0ZTwvaDI+CiAgICAgIDxwIGNsYXNz',
    'PSJtdXRlZCIgaWQ9ImxibEtiSGVscCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiPlR5cGUgb3IgcGFzdGUgcGFzc3dvcmRzLCBlbWFpbHMsIG9yIGxvbmcgVVJM',
    'cyBmcm9tIHlvdXIgcGhvbmUgZGlyZWN0bHkgaW50byB0aGUgYWN0aXZlIFRWIGFwcC48L3A+CiAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICA8',
    'dGV4dGFyZWEgaWQ9ImtiVGV4dCIgcm93cz0iMyIgYXV0b2NvbXBsZXRlPSJvZmYiIGF1dG9jb3JyZWN0PSJvZmYiIGF1dG9jYXBpdGFsaXplPSJvZmYiIHNw',
    'ZWxsY2hlY2s9ImZhbHNlIiBwbGFjZWhvbGRlcj0iVHlwZSBvciBwYXN0ZSB0ZXh0IGhlcmUuLi4iPjwvdGV4dGFyZWE+CiAgICAgICAgPGlucHV0IGlkPSJr',
    'YlBhc3MiIHR5cGU9InBhc3N3b3JkIiBjbGFzcz0iaGlkZGVuIiBhdXRvY29tcGxldGU9Im9mZiIgcGxhY2Vob2xkZXI9IlBhc3RlIHBhc3N3b3JkIGhlcmUu',
    'Li4iPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHlsZT0ibWFyZ2luLWJvdHRvbToxMHB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0i',
    'YnRuU2VuZFRleHQiIGNsYXNzPSJwcmltYXJ5IGdyb3ciPlNlbmQgdG8gVFY8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5TZW5kRW50ZXIiIGNs',
    'YXNzPSJvayBncm93Ij5TZW5kICsgRW50ZXI8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9InJvdyB3cmFwLXIiPgogICAgICAgIDxi',
    'dXR0b24gaWQ9ImJ0blRvZ2dsZU1hc2siIGNsYXNzPSJzbSBnaG9zdCI+UGFzc3dvcmQgTW9kZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNs',
    'ZWFyVGV4dCIgY2xhc3M9InNtIGdob3N0Ij5DbGVhcjwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAg',
    'ICAgIDxoMiBpZD0iaFF1aWNrS2V5cyI+UXVpY2sgS2V5czwvaDI+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQ0Ij4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJz',
    'bSIgZGF0YS1rZXk9ImVudGVyIj5FbnRlcjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLWtleT0iYmFja3NwYWNlIj5CYWNrc3A8',
    'L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9ImVzYyI+RXNjPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20i',
    'IGRhdGEta2V5PSJzcGFjZSI+U3BhY2U8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KICA8L3NlY3Rpb24+CgogIDwhLS0gVEFCIDI6IFJFTU9U',
    'RSAmIFRPVUNIUEFEIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJSZW1vdGUiIGNsYXNzPSJoaWRkZW4iPgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxo',
    'MiBpZD0iaFRvdWNocGFkIj5Ub3VjaHBhZDwvaDI+CiAgICAgIDxkaXYgaWQ9InRvdWNocGFkIiBjbGFzcz0idG91Y2hwYWQiPkRyYWcgdG8gbW92ZSBjdXJz',
    'b3IgwrcgVGFwIHRvIGNsaWNrPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQ0Ij4KICAgICAgICA8YnV0dG9uIGlkPSJidG5MQ2xpY2siIGNsYXNzPSJz',
    'bSI+TGVmdCBDbGljazwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blJDbGljayIgY2xhc3M9InNtIj5SaWdodCBDbGljazwvYnV0dG9uPgogICAg',
    'ICAgIDxidXR0b24gaWQ9ImJ0blNjcm9sbFVwIiBjbGFzcz0ic20iPlNjcm9sbCDilrI8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5TY3JvbGxE',
    'biIgY2xhc3M9InNtIj5TY3JvbGwg4pa8PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxo',
    'MiBpZD0iaERwYWQiPlRWIFJlbW90ZTwvaDI+CiAgICAgIDxkaXYgY2xhc3M9ImRwYWQiPgogICAgICAgIDxkaXY+PC9kaXY+CiAgICAgICAgPGJ1dHRvbiBk',
    'YXRhLW5hdj0idXAiPuKWsjwvYnV0dG9uPgogICAgICAgIDxkaXY+PC9kaXY+CiAgICAgICAgPGJ1dHRvbiBkYXRhLW5hdj0ibGVmdCI+4peEPC9idXR0b24+',
    'CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ib2tidG4iIGRhdGEtbmF2PSJjb25maXJtIj5PSzwvYnV0dG9uPgogICAgICAgIDxidXR0b24gZGF0YS1uYXY9InJp',
    'Z2h0Ij7ilro8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImJhY2siPkJhY2s8L2J1dHRvbj4KICAgICAgICA8YnV0dG9u',
    'IGRhdGEtbmF2PSJkb3duIj7ilrw8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9InF1aWNrUGFuZWwiPk1lbnU8L2J1dHRv',
    'bj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQzIj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9InByZXZUYWIiPuKX',
    'hCBUYWI8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9Im5leHRUYWIiPlRhYiDilro8L2J1dHRvbj4KICAgICAgICA8YnV0',
    'dG9uIGlkPSJidG5DbG9zZUFwcCIgY2xhc3M9InNtIGRhbmdlciIgZGF0YS1uYXY9ImtpbGxFeHRlcm5hbEFwcCI+Q2xvc2UgQXBwPC9idXR0b24+CiAgICAg',
    'IDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJncmlkMyIgc3R5bGU9Im1hcmdpbi10b3A6OHB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuTmF2U2V0dGlu',
    'Z3MiIGNsYXNzPSJzbSIgZGF0YS1uYXY9InNldHRpbmdzIj7impkgU2V0dGluZ3M8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5OYXZQb3dlciIg',
    'Y2xhc3M9InNtIiBkYXRhLW5hdj0icG93ZXJNZW51Ij7ij7sgUG93ZXIgTWVudTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk5hdkN0eCIgY2xh',
    'c3M9InNtIiBkYXRhLW5hdj0iY29udGV4dE1lbnUiPuKLriBUaWxlIE1lbnU8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNs',
    'YXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoVm9sdW1lIj5BdWRpbyBWb2x1bWU8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJyb3ciPgogICAgICAgIDxidXR0',
    'b24gaWQ9ImJ0bk11dGUiIGNsYXNzPSJzbSI+TXV0ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbERuIiBjbGFzcz0ic20iPuKIkjwvYnV0',
    'dG9uPgogICAgICAgIDxpbnB1dCBpZD0idm9sU2xpZGVyIiBjbGFzcz0idm9sLXJhbmdlIGdyb3ciIHR5cGU9InJhbmdlIiBtaW49IjAiIG1heD0iMTAwIiB2',
    'YWx1ZT0iNTAiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbFVwIiBjbGFzcz0ic20iPis8L2J1dHRvbj4KICAgICAgICA8c3BhbiBpZD0idm9sTGJsIiBz',
    'dHlsZT0ibWluLXdpZHRoOjQwcHg7dGV4dC1hbGlnbjpyaWdodDtmb250LXdlaWdodDo3MDA7Zm9udC1zaXplOjEzcHg7Ij41MCU8L3NwYW4+CiAgICAgIDwv',
    'ZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFBvd2VyIj5TeXN0ZW0gUG93ZXI8L2gyPgogICAgICA8ZGl2',
    'IGNsYXNzPSJncmlkMyI+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InN1c3BlbmQiPlNsZWVwPC9idXR0b24+CiAgICAgICAgPGJ1',
    'dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InJlYm9vdCI+UmVib290PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gZGFuZ2VyIiBkYXRh',
    'LXBvd2VyPSJzaHV0ZG93biI+UG93ZXIgT2ZmPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJwb3dlckNvbmZpcm0iIGNsYXNzPSJjb25m',
    'aXJtLWJhciBoaWRkZW4iPgogICAgICAgIDxzcGFuIGlkPSJwb3dlckNvbmZpcm1UeHQiPkNvbmZpcm0gYWN0aW9uPzwvc3Bhbj4KICAgICAgICA8ZGl2IGNs',
    'YXNzPSJyb3ciPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuUG93ZXJZZXMiIGNsYXNzPSJzbSBkYW5nZXIiPkNvbmZpcm08L2J1dHRvbj4KICAgICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0blBvd2VyTm8iIGNsYXNzPSJzbSBnaG9zdCI+Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAg',
    'PC9kaXY+CiAgPC9zZWN0aW9uPgoKICA8IS0tIFRBQiAzOiBRVUlDSyBFRElUT1IgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYkVkaXRvciIgY2xhc3M9ImhpZGRl',
    'biI+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHlsZT0ianVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47bWFy',
    'Z2luLWJvdHRvbTo4cHg7Ij4KICAgICAgICA8aDIgaWQ9ImhDYXRzIiBzdHlsZT0ibWFyZ2luOjA7Ij5DYXRlZ29yaWVzPC9oMj4KICAgICAgICA8YnV0dG9u',
    'IGlkPSJidG5BZGRDYXQiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIENhdGVnb3J5PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJjYXRCYXIi',
    'IGNsYXNzPSJjaGlwYmFyIj48L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93IHdyYXAtciIgc3R5bGU9Im1hcmdpbi1ib3R0b206NnB4OyI+CiAgICAgICAg',
    'PGJ1dHRvbiBpZD0iYnRuQ2F0TGVmdCIgY2xhc3M9InNtIj7il4QgTW92ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdFJpZ2h0IiBjbGFz',
    'cz0ic20iPk1vdmUg4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0UmVuYW1lIiBjbGFzcz0ic20iPlJlbmFtZTwvYnV0dG9uPgogICAg',
    'ICAgIDxidXR0b24gaWQ9ImJ0bkNhdERlbCIgY2xhc3M9InNtIGRhbmdlciI+RGVsZXRlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJj',
    'YXRGb3JtIiBjbGFzcz0iaGlkZGVuIiBzdHlsZT0ibWFyZ2luLXRvcDoxMHB4OyI+CiAgICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICAgIDxpbnB1',
    'dCBpZD0iY2F0TmFtZUlucHV0IiBwbGFjZWhvbGRlcj0iQ2F0ZWdvcnkgbmFtZSI+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5DYXRTYXZlIiBjbGFzcz0i',
    'c20gcHJpbWFyeSI+U2F2ZTwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0Q2FuY2VsIiBjbGFzcz0ic20gZ2hvc3QiPkNhbmNlbDwvYnV0',
    'dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8ZGl2IGNsYXNzPSJyb3ci',
    'IHN0eWxlPSJqdXN0aWZ5LWNvbnRlbnQ6c3BhY2UtYmV0d2VlbjttYXJnaW4tYm90dG9tOjEwcHg7Ij4KICAgICAgICA8aDIgaWQ9ImhUaWxlcyIgc3R5bGU9',
    'Im1hcmdpbjowOyI+VGlsZXM8L2gyPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkFkZFRpbGUiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIFBXQSBUaWxlPC9idXR0',
    'b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJ0aWxlRm9ybSIgY2xhc3M9ImhpZGRlbiIgc3R5bGU9ImJvcmRlcjoxcHggc29saWQgdmFyKC0tYWNj',
    'KTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGluZzoxMnB4O21hcmdpbi1ib3R0b206MTJweDtiYWNrZ3JvdW5kOiMwZTEyMjA7Ij4KICAgICAgICA8ZGl2IGNs',
    'YXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxUaXRsZSI+VGl0bGU8L2xhYmVsPjxpbnB1dCBpZD0iZlRpdGxlIiBtYXhsZW5ndGg9IjgwIiBwbGFjZWhvbGRl',
    'cj0iZS5nLiBZb3VUdWJlIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxTdWIiPlN1YnRpdGxlPC9sYWJlbD48aW5w',
    'dXQgaWQ9ImZTdWIiIG1heGxlbmd0aD0iMTAwIiBwbGFjZWhvbGRlcj0iZS5nLiBWaWRlbyAmIExpdmUiPjwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZp',
    'ZWxkIiBpZD0idXJsRmllbGQiPjxsYWJlbCBpZD0ibGJsVXJsIj5XZWIgLyBQV0EgVVJMIChodHRwOi8vIG9yIGh0dHBzOi8vKTwvbGFiZWw+PGlucHV0IGlk',
    'PSJmVXJsIiBtYXhsZW5ndGg9IjUxMiIgcGxhY2Vob2xkZXI9Imh0dHBzOi8vLi4uIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJncmlkMiI+CiAgICAg',
    'ICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgICAgIDxsYWJlbCBpZD0ibGJsU2l6ZSI+VGlsZSBTaXplPC9sYWJlbD4KICAgICAgICAgICAgPHNl',
    'bGVjdCBpZD0iZlNpemUiPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MSI+MXgxPC9vcHRpb24+CiAgICAgICAgICAgICAgPG9wdGlvbiB2YWx1',
    'ZT0iMngxIj4yeDEgV2lkZTwvb3B0aW9uPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MiI+MXgyIFRhbGw8L29wdGlvbj4KICAgICAgICAgICAg',
    'ICA8b3B0aW9uIHZhbHVlPSIyeDIiPjJ4MiBIZXJvPC9vcHRpb24+CiAgICAgICAgICAgIDwvc2VsZWN0PgogICAgICAgICAgPC9kaXY+CiAgICAgICAgICA8',
    'ZGl2IGNsYXNzPSJmaWVsZCIgaWQ9Imlzb0ZpZWxkIj4KICAgICAgICAgICAgPGxhYmVsIGlkPSJsYmxJc28iPklzb2xhdGVkIFByb2ZpbGU8L2xhYmVsPgog',
    'ICAgICAgICAgICA8c2VsZWN0IGlkPSJmSXNvIj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxIj5ZZXMgKERlZGljYXRlZCk8L29wdGlvbj4KICAg',
    'ICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIwIj5ObyAoU2hhcmVkKTwvb3B0aW9uPgogICAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDwvZGl2Pgog',
    'ICAgICAgIDwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICAgIDxsYWJlbCBpZD0ibGJsQWNjZW50Ij5BY2NlbnQgQ29sb3I8L2xh',
    'YmVsPgogICAgICAgICAgPGRpdiBpZD0iYWNjZW50U3dhdGNoZXMiIGNsYXNzPSJzd2F0Y2hlcyI+PC9kaXY+CiAgICAgICAgPC9kaXY+CiAgICAgICAgPGRp',
    'diBjbGFzcz0icm93Ij4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blRpbGVTYXZlIiBjbGFzcz0icHJpbWFyeSBncm93Ij5TYXZlIFRpbGU8L2J1dHRvbj4K',
    'ICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blRpbGVDYW5jZWwiIGNsYXNzPSJnaG9zdCI+Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwv',
    'ZGl2PgogICAgICA8ZGl2IGlkPSJ0aWxlTGlzdCI+PC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoV2Fs',
    'bHBhcGVyIj5XYWxscGFwZXIgZnJvbSBQaG9uZTwvaDI+CiAgICAgIDxwIGNsYXNzPSJtdXRlZCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiIGlkPSJsYmxXYWxs',
    'SGVscCI+UGljayBhIHBob3RvIGZyb20geW91ciBwaG9uZSBnYWxsZXJ5IHRvIHNldCBpdCBpbW1lZGlhdGVseSBhcyB0aGUgUGxheU9uVFYgYmFja2dyb3Vu',
    'ZC48L3A+CiAgICAgIDxpbnB1dCBpZD0id2FsbEZpbGUiIHR5cGU9ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5nLGltYWdlL2pwZWcsaW1hZ2Uvd2VicCxpbWFn',
    'ZS9ibXAiIGNsYXNzPSJoaWRkZW4iPgogICAgICA8aW5wdXQgaWQ9ImNvdmVyRmlsZSIgdHlwZT0iZmlsZSIgYWNjZXB0PSJpbWFnZS9wbmcsaW1hZ2UvanBl',
    'ZyxpbWFnZS93ZWJwLGltYWdlL2JtcCIgY2xhc3M9ImhpZGRlbiI+CiAgICAgIDxidXR0b24gaWQ9ImJ0blBpY2tXYWxsIiBjbGFzcz0icHJpbWFyeSIgc3R5',
    'bGU9IndpZHRoOjEwMCU7Ij5DaG9vc2UgV2FsbHBhcGVyIFBob3RvPC9idXR0b24+CiAgICA8L2Rpdj4KICA8L3NlY3Rpb24+CjwvbWFpbj4KCjxuYXYgaWQ9',
    'ImJvdHRvbU5hdiIgY2xhc3M9Im5hdiBoaWRkZW4iPgogIDxidXR0b24gZGF0YS10YWI9ImtiIiBjbGFzcz0iYWN0aXZlIj48c3BhbiBjbGFzcz0iaWNvIj7i',
    'jKg8L3NwYW4+PHNwYW4gaWQ9Im5hdktiIj5LZXlib2FyZDwvc3Bhbj48L2J1dHRvbj4KICA8YnV0dG9uIGRhdGEtdGFiPSJyZW1vdGUiPjxzcGFuIGNsYXNz',
    'PSJpY28iPvCfjq48L3NwYW4+PHNwYW4gaWQ9Im5hdlJlbW90ZSI+UmVtb3RlPC9zcGFuPjwvYnV0dG9uPgogIDxidXR0b24gZGF0YS10YWI9ImVkaXRvciI+',
    'PHNwYW4gY2xhc3M9ImljbyI+4pyOPC9zcGFuPjxzcGFuIGlkPSJuYXZFZGl0b3IiPkVkaXRvcjwvc3Bhbj48L2J1dHRvbj4KPC9uYXY+Cgo8c2NyaXB0Pgoo',
    'ZnVuY3Rpb24oKXsKICAndXNlIHN0cmljdCc7CiAgdmFyIEkxOE4gPSB7CiAgICBlbjogewogICAgICBwYXNzSGVscDonRW50ZXIgdGhlIENvbXBhbmlvbiBw',
    'YXNzd29yZCBzaG93biBvbiB5b3VyIFRWIHNjcmVlbi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J1Nob3cnLGhpZGU6J0hpZGUnLGNvbm5lY3Q6J0Nvbm5l',
    'Y3QnLGxvZ291dDonTG9nb3V0JywKICAgICAga2I6J0tleWJvYXJkJyxyZW1vdGU6J1JlbW90ZScsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J0tleWJvYXJk',
    'ICYgUGFzdGUnLAogICAgICBrYkhlbHA6J1R5cGUgb3IgcGFzdGUgcGFzc3dvcmRzLCBlbWFpbHMsIG9yIGxvbmcgVVJMcyBmcm9tIHlvdXIgcGhvbmUgZGly',
    'ZWN0bHkgaW50byB0aGUgYWN0aXZlIFRWIGFwcC4nLAogICAgICBzZW5kOidTZW5kIHRvIFRWJyxzZW5kRW50ZXI6J1NlbmQgKyBFbnRlcicscGFzc01vZGU6',
    'J1Bhc3N3b3JkIE1vZGUnLHBsYWluTW9kZTonVGV4dCBNb2RlJyxjbGVhcjonQ2xlYXInLAogICAgICB0b3VjaEhpbnQ6J0RyYWcgdG8gbW92ZSBjdXJzb3Ig',
    'wrcgVGFwIHRvIGNsaWNrJyxzZW50OidTZW50IHRvIFRWJyxzYXZlZDonU2F2ZWQnLHVwbG9hZGVkOidJbWFnZSB1cGxvYWRlZCB0byBUVicsCiAgICAgIHdy',
    'b25nUGFzczonSW52YWxpZCBwYXNzd29yZC4gQ2hlY2sgdGhlIHBhc3N3b3JkIG9uIHlvdXIgVFYuJyx0b29NYW55OidUb28gbWFueSBhdHRlbXB0cy4gV2Fp',
    'dCA2MCBzZWNvbmRzLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonRXhlY3V0ZSBzeXN0ZW0gcG93ZXIgYWN0aW9uPycsY29uZmlybURlbDonRGVsZXRlIGl0ZW0/',
    'JywKICAgICAgcGlja1dhbGw6J0Nob29zZSBXYWxscGFwZXIgUGhvdG8nLGFkZFB3YTonKyBQV0EgVGlsZScsYWRkQ2F0OicrIENhdGVnb3J5JywKICAgICAg',
    'Y2xvc2VBcHA6J0Nsb3NlIEFwcCcsbmF2U2V0dGluZ3M6J+KamSBTZXR0aW5ncycsbmF2UG93ZXI6J+KPuyBQb3dlciBNZW51JyxuYXZDdHg6J+KLriBUaWxl',
    'IE1lbnUnCiAgICB9LAogICAgaXQ6IHsKICAgICAgcGFzc0hlbHA6J0luc2VyaXNjaSBsYSBwYXNzd29yZCBDb21wYW5pb24gbW9zdHJhdGEgc3VsbG8gc2No',
    'ZXJtbyBkZWxsYSBUVi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J01vc3RyYScsaGlkZTonTmFzY29uZGknLGNvbm5lY3Q6J0Nvbm5ldHRpJyxsb2dvdXQ6',
    'J0VzY2knLAogICAgICBrYjonVGFzdGllcmEnLHJlbW90ZTonVGVsZWNvbWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUYXN0aWVyYSAmIEluY29s',
    'bGEnLAogICAgICBrYkhlbHA6J1Njcml2aSBvIGluY29sbGEgcGFzc3dvcmQsIGVtYWlsIG8gVVJMIGx1bmdoaSBkYWwgdGVsZWZvbm8gZGlyZXR0YW1lbnRl',
    'IG5lbGxhIFBXQSBvIGFwcCBhdHRpdmEgc3VsbGEgVFYuJywKICAgICAgc2VuZDonSW52aWEgYWwgVFYnLHNlbmRFbnRlcjonSW52aWEgKyBJbnZpbycscGFz',
    'c01vZGU6J01vZGFsaXTDoCBQYXNzd29yZCcscGxhaW5Nb2RlOidNb2RhbGl0w6AgVGVzdG8nLGNsZWFyOidQdWxpc2NpJywKICAgICAgdG91Y2hIaW50OidU',
    'cmFzY2luYSBwZXIgbXVvdmVyZSBpbCBjdXJzb3JlIMK3IFRvY2NhIHBlciBjbGljY2FyZScsc2VudDonSW52aWF0byBhbCBUVicsc2F2ZWQ6J1NhbHZhdG8n',
    'LHVwbG9hZGVkOidJbW1hZ2luZSBjYXJpY2F0YSBzdWwgVFYnLAogICAgICB3cm9uZ1Bhc3M6J1Bhc3N3b3JkIG5vbiB2YWxpZGEuIENvbnRyb2xsYSBsYSBw',
    'YXNzd29yZCBzdWxsbyBzY2hlcm1vIFRWLicsdG9vTWFueTonVHJvcHBpIHRlbnRhdGl2aS4gQXR0ZW5kaSA2MCBzZWNvbmRpLicsCiAgICAgIGNvbmZpcm1Q',
    'b3dlcjonQ29uZmVybWkgYXppb25lIGRpIGFsaW1lbnRhemlvbmU/Jyxjb25maXJtRGVsOidFbGltaW5hcmUgZWxlbWVudG8/JywKICAgICAgcGlja1dhbGw6',
    'J1NjZWdsaSBTZm9uZG8gZGFsbGEgR2FsbGVyaWEnLGFkZFB3YTonKyBUaWxlIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidD',
    'aGl1ZGkgQXBwJyxuYXZTZXR0aW5nczon4pqZIEltcG9zdGF6aW9uaScsbmF2UG93ZXI6J+KPuyBNZW51IFBvd2VyJyxuYXZDdHg6J+KLriBNZW51IFRpbGUn',
    'CiAgICB9LAogICAgZnI6IHsKICAgICAgcGFzc0hlbHA6J0VudHJleiBsZSBtb3QgZGUgcGFzc2UgQ29tcGFnbm9uIGFmZmljaMOpIHN1ciBsYSBUVi4nLHBh',
    'c3NQaDonTW90IGRlIHBhc3NlJyxzaG93OidBZmZpY2hlcicsaGlkZTonTWFzcXVlcicsY29ubmVjdDonQ29ubmV4aW9uJyxsb2dvdXQ6J0TDqWNvbm5leGlv',
    'bicsCiAgICAgIGtiOidDbGF2aWVyJyxyZW1vdGU6J1TDqWzDqWNvbW1hbmRlJyxlZGl0b3I6J8OJZGl0ZXVyJyxrYlRpdGxlOidDbGF2aWVyICYgQ29sbGVy',
    'JywKICAgICAga2JIZWxwOidTYWlzaXNzZXogb3UgY29sbGV6IG1vdHMgZGUgcGFzc2UsIGUtbWFpbHMgb3UgVVJMIGxvbmd1ZXMgZGlyZWN0ZW1lbnQgdmVy',
    'cyBsYSBUVi4nLAogICAgICBzZW5kOidFbnZveWVyJyxzZW5kRW50ZXI6J0Vudm95ZXIgKyBFbnRyw6llJyxwYXNzTW9kZTonTW9kZSBNb3QgZGUgcGFzc2Un',
    'LHBsYWluTW9kZTonTW9kZSBUZXh0ZScsY2xlYXI6J0VmZmFjZXInLAogICAgICB0b3VjaEhpbnQ6J0dsaXNzZXIgcG91ciBkw6lwbGFjZXIgwrcgVG91Y2hl',
    'ciBwb3VyIGNsaXF1ZXInLHNlbnQ6J0Vudm95w6kgw6AgbGEgVFYnLHNhdmVkOidFbnJlZ2lzdHLDqScsdXBsb2FkZWQ6J0ltYWdlIGVudm95w6llJywKICAg',
    'ICAgd3JvbmdQYXNzOidNb3QgZGUgcGFzc2UgaW52YWxpZGUuJyx0b29NYW55OidUcm9wIGRlIHRlbnRhdGl2ZXMuIFBhdGllbnRleiA2MHMuJywKICAgICAg',
    'Y29uZmlybVBvd2VyOidDb25maXJtZXIgYWN0aW9uIGFsaW1lbnRhdGlvbiA/Jyxjb25maXJtRGVsOidTdXBwcmltZXIgPycsCiAgICAgIHBpY2tXYWxsOidD',
    'aG9pc2lyIHVuIGZvbmQnLGFkZFB3YTonKyBUdWlsZSBQV0EnLGFkZENhdDonKyBDYXTDqWdvcmllJywKICAgICAgY2xvc2VBcHA6J0Zlcm1lciBBcHAnLG5h',
    'dlNldHRpbmdzOifimpkgUGFyYW3DqHRyZXMnLG5hdlBvd2VyOifij7sgTWVudSBBbGltLicsbmF2Q3R4Oifii64gTWVudSBUdWlsZScKICAgIH0sCiAgICBk',
    'ZTogewogICAgICBwYXNzSGVscDonR2ViZW4gU2llIGRhcyBhdWYgZGVtIFRWLUJpbGRzY2hpcm0gYW5nZXplaWd0ZSBDb21wYW5pb24tUGFzc3dvcnQgZWlu',
    'LicscGFzc1BoOidQYXNzd29ydCcsc2hvdzonWmVpZ2VuJyxoaWRlOidWZXJiZXJnZW4nLGNvbm5lY3Q6J1ZlcmJpbmRlbicsbG9nb3V0OidBYm1lbGRlbics',
    'CiAgICAgIGtiOidUYXN0YXR1cicscmVtb3RlOidGZXJuYmVkaWVudW5nJyxlZGl0b3I6J0VkaXRvcicsa2JUaXRsZTonVGFzdGF0dXIgJiBFaW5mw7xnZW4n',
    'LAogICAgICBrYkhlbHA6J1Bhc3N3w7ZydGVyLCBFLU1haWxzIG9kZXIgbGFuZ2UgVVJMcyB2b20gU21hcnRwaG9uZSBkaXJla3QgYW4gZGllIGFrdGl2ZSBU',
    'Vi1BcHAgc2VuZGVuLicsCiAgICAgIHNlbmQ6J0FuIFRWIHNlbmRlbicsc2VuZEVudGVyOidTZW5kZW4gKyBFbnRlcicscGFzc01vZGU6J1Bhc3N3b3J0bW9k',
    'dXMnLHBsYWluTW9kZTonVGV4dG1vZHVzJyxjbGVhcjonTGVlcmVuJywKICAgICAgdG91Y2hIaW50OidaaWVoZW4gZsO8ciBNYXVzemVpZ2VyIMK3IFRpcHBl',
    'biBmw7xyIEtsaWNrJyxzZW50OidBbiBUViBnZXNlbmRldCcsc2F2ZWQ6J0dlc3BlaWNoZXJ0Jyx1cGxvYWRlZDonQmlsZCBob2NoZ2VsYWRlbicsCiAgICAg',
    'IHdyb25nUGFzczonVW5nw7xsdGlnZXMgUGFzc3dvcnQuJyx0b29NYW55OidadSB2aWVsZSBWZXJzdWNoZS4gNjBzIHdhcnRlbi4nLAogICAgICBjb25maXJt',
    'UG93ZXI6J0VuZXJnaWVha3Rpb24gYmVzdMOkdGlnZW4/Jyxjb25maXJtRGVsOidMw7ZzY2hlbj8nLAogICAgICBwaWNrV2FsbDonSGludGVyZ3J1bmQgd8Ok',
    'aGxlbicsYWRkUHdhOicrIFBXQS1LYWNoZWwnLGFkZENhdDonKyBLYXRlZ29yaWUnLAogICAgICBjbG9zZUFwcDonQXBwIHNjaGxpZcOfZW4nLG5hdlNldHRp',
    'bmdzOifimpkgRWluc3RlbGx1bmdlbicsbmF2UG93ZXI6J+KPuyBQb3dlci1NZW7DvCcsbmF2Q3R4Oifii64gS2FjaGVsLU1lbsO8JwogICAgfSwKICAgIGVz',
    'OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1Y2UgbGEgY29udHJhc2XDsWEgQ29tcGFuaW9uIG1vc3RyYWRhIGVuIGxhIFRWLicscGFzc1BoOidDb250cmFz',
    'ZcOxYScsc2hvdzonVmVyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidDb25lY3RhcicsbG9nb3V0OidTYWxpcicsCiAgICAgIGtiOidUZWNsYWRvJyxyZW1v',
    'dGU6J01hbmRvJyxlZGl0b3I6J0VkaXRvcicsa2JUaXRsZTonVGVjbGFkbyB5IFBlZ2FyJywKICAgICAga2JIZWxwOidFc2NyaWJlIG8gcGVnYSBjb250cmFz',
    'ZcOxYXMsIGNvcnJlb3MgbyBVUkxzIGxhcmdhcyBkaXJlY3RhbWVudGUgZW4gbGEgYXBwIGFjdGl2YSBkZSBsYSBUVi4nLAogICAgICBzZW5kOidFbnZpYXIg',
    'YSBUVicsc2VuZEVudGVyOidFbnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gQ29udHJhc2XDsWEnLHBsYWluTW9kZTonTW9kbyBUZXh0bycsY2xlYXI6',
    'J0JvcnJhcicsCiAgICAgIHRvdWNoSGludDonQXJyYXN0cmEgcGFyYSBtb3ZlciDCtyBUb2NhIHBhcmEgY2xpYycsc2VudDonRW52aWFkbyBhIGxhIFRWJyxz',
    'YXZlZDonR3VhcmRhZG8nLHVwbG9hZGVkOidJbWFnZW4gc3ViaWRhJywKICAgICAgd3JvbmdQYXNzOidDb250cmFzZcOxYSBpbmNvcnJlY3RhLicsdG9vTWFu',
    'eTonRGVtYXNpYWRvcyBpbnRlbnRvcy4gRXNwZXJhIDYwcy4nLAogICAgICBjb25maXJtUG93ZXI6J8K/Q29uZmlybWFyIGFjY2nDs24gZGUgZW5lcmfDrWE/',
    'Jyxjb25maXJtRGVsOifCv0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFbGVnaXIgZm9uZG8nLGFkZFB3YTonKyBUaWxlIFBXQScsYWRkQ2F0OicrIENh',
    'dGVnb3LDrWEnLAogICAgICBjbG9zZUFwcDonQ2VycmFyIEFwcCcsbmF2U2V0dGluZ3M6J+KamSBBanVzdGVzJyxuYXZQb3dlcjon4o+7IE1lbsO6IEVuZXJn',
    'w61hJyxuYXZDdHg6J+KLriBNZW7DuiBUaWxlJwogICAgfSwKICAgIHB0OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1emEgYSBwYWxhdnJhLXBhc3NlIENv',
    'bXBhbmlvbiBleGliaWRhIG5hIFRWLicscGFzc1BoOidQYWxhdnJhLXBhc3NlJyxzaG93OidNb3N0cmFyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidMaWdh',
    'cicsbG9nb3V0OidTYWlyJywKICAgICAga2I6J1RlY2xhZG8nLHJlbW90ZTonQ29tYW5kbycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J1RlY2xhZG8gZSBD',
    'b2xhcicsCiAgICAgIGtiSGVscDonRXNjcmV2YSBvdSBjb2xlIHBhbGF2cmFzLXBhc3NlLCBlbWFpbHMgb3UgVVJMcyBsb25nb3MgZGlyZXRhbWVudGUgbmEg',
    'YXBwIGF0aXZhIGRhIFRWLicsCiAgICAgIHNlbmQ6J0VudmlhciDDoCBUVicsc2VuZEVudGVyOidFbnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gUGFs',
    'YXZyYS1wYXNzZScscGxhaW5Nb2RlOidNb2RvIFRleHRvJyxjbGVhcjonTGltcGFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RlIHBhcmEgbW92ZXIgwrcg',
    'VG9xdWUgcGFyYSBjbGljYXInLHNlbnQ6J0VudmlhZG8gw6AgVFYnLHNhdmVkOidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbSBjYXJyZWdhZGEnLAogICAg',
    'ICB3cm9uZ1Bhc3M6J1BhbGF2cmEtcGFzc2UgaW52w6FsaWRhLicsdG9vTWFueTonRGVtYXNpYWRhcyB0ZW50YXRpdmFzLiBBZ3VhcmRlIDYwcy4nLAogICAg',
    'ICBjb25maXJtUG93ZXI6J0NvbmZpcm1hciBhw6fDo28gZGUgZW5lcmdpYT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFc2Nv',
    'bGhlciBmdW5kbycsYWRkUHdhOicrIEJsb2NvIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidGZWNoYXIgQXBwJyxuYXZTZXR0',
    'aW5nczon4pqZIERlZmluacOnw7VlcycsbmF2UG93ZXI6J+KPuyBNZW51IEVuZXJnaWEnLG5hdkN0eDon4ouuIE1lbnUgQmxvY28nCiAgICB9CiAgfTsKICB2',
    'YXIgbGFuZ0NvZGUgPSAobmF2aWdhdG9yLmxhbmd1YWdlIHx8ICdlbicpLnNsaWNlKDAsMikudG9Mb3dlckNhc2UoKTsKICB2YXIgVCA9IEkxOE5bbGFuZ0Nv',
    'ZGVdIHx8IEkxOE4uZW47CiAgdmFyIEFDQ0VOVFMgPSBbJyMzOGJkZjgnLCcjNjBhNWZhJywnI2E3OGJmYScsJyNmNDcyYjYnLCcjZmI3MTg1JywnI2Y1OWUw',
    'YicsJyMyMmM1NWUnLCcjMTRiOGE2JywnI2U1MDkxNCcsJyM5NGEzYjgnXTsKCiAgdmFyIHN0YXRlID0geyB0YWJzOiBbXSwgYWN0aXZlVGFiSW5kZXg6IDAs',
    'IHZvbHVtZTogNTAsIG11dGVkOiBmYWxzZSwgYWN0aXZlQXBwOiAnJyB9OwogIHZhciBzZWxUYWIgPSAwOwogIHZhciBwYXNzTW9kZSA9IGZhbHNlOwogIHZh',
    'ciBsb2dpblBhc3NWaXNpYmxlID0gZmFsc2U7CiAgdmFyIHBlbmRpbmdQb3dlciA9ICcnOwogIHZhciBlZGl0aW5nVGlsZUlkID0gJyc7CiAgdmFyIGVkaXRp',
    'bmdUaWxlS2luZCA9ICdwd2EnOwogIHZhciBjaG9zZW5BY2NlbnQgPSAnIzM4YmRmOCc7CiAgdmFyIGNhdEZvcm1Nb2RlID0gJyc7CiAgdmFyIGNvdmVyVXBs',
    'b2FkVGFyZ2V0ID0gbnVsbDsKICB2YXIgdG9hc3RUaW1lciA9IG51bGw7CiAgdmFyIHN0YXRlUG9sbFRpbWVyID0gbnVsbDsKICB2YXIgbG9naW5JbkZsaWdo',
    'dCA9IGZhbHNlOwoKICBmdW5jdGlvbiAkKGlkKXsgcmV0dXJuIGRvY3VtZW50LmdldEVsZW1lbnRCeUlkKGlkKTsgfQogIGZ1bmN0aW9uIHNob3dUb2FzdCht',
    'c2cpewogICAgdmFyIGVsID0gJCgndG9hc3QnKTsKICAgIGVsLnRleHRDb250ZW50ID0gbXNnOwogICAgZWwuY2xhc3NMaXN0LmFkZCgnc2hvdycpOwogICAg',
    'Y2xlYXJUaW1lb3V0KHRvYXN0VGltZXIpOwogICAgdG9hc3RUaW1lciA9IHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgZWwuY2xhc3NMaXN0LnJlbW92ZSgnc2hv',
    'dycpOyB9LCAyMDAwKTsKICB9CiAgZnVuY3Rpb24gYXBwbHlMb2NhbGUoKXsKICAgICQoJ2xibFBhc3NIZWxwJykudGV4dENvbnRlbnQgPSBULnBhc3NIZWxw',
    'OwogICAgJCgncGFzc0lucHV0JykucGxhY2Vob2xkZXIgPSBULnBhc3NQaDsKICAgICQoJ2J0blNob3dQYXNzJykudGV4dENvbnRlbnQgPSBsb2dpblBhc3NW',
    'aXNpYmxlID8gVC5oaWRlIDogVC5zaG93OwogICAgJCgnYnRuTG9naW4nKS50ZXh0Q29udGVudCA9IFQuY29ubmVjdDsKICAgICQoJ2J0bkxvZ291dCcpLnRl',
    'eHRDb250ZW50ID0gVC5sb2dvdXQ7CiAgICAkKCduYXZLYicpLnRleHRDb250ZW50ID0gVC5rYjsKICAgICQoJ25hdlJlbW90ZScpLnRleHRDb250ZW50ID0g',
    'VC5yZW1vdGU7CiAgICAkKCduYXZFZGl0b3InKS50ZXh0Q29udGVudCA9IFQuZWRpdG9yOwogICAgJCgnaEtiVGl0bGUnKS50ZXh0Q29udGVudCA9IFQua2JU',
    'aXRsZTsKICAgICQoJ2xibEtiSGVscCcpLnRleHRDb250ZW50ID0gVC5rYkhlbHA7CiAgICAkKCdidG5TZW5kVGV4dCcpLnRleHRDb250ZW50ID0gVC5zZW5k',
    'OwogICAgJCgnYnRuU2VuZEVudGVyJykudGV4dENvbnRlbnQgPSBULnNlbmRFbnRlcjsKICAgICQoJ2J0blRvZ2dsZU1hc2snKS50ZXh0Q29udGVudCA9IFQu',
    'cGFzc01vZGU7CiAgICAkKCdidG5DbGVhclRleHQnKS50ZXh0Q29udGVudCA9IFQuY2xlYXI7CiAgICAkKCd0b3VjaHBhZCcpLnRleHRDb250ZW50ID0gVC50',
    'b3VjaEhpbnQ7CiAgICAkKCdidG5QaWNrV2FsbCcpLnRleHRDb250ZW50ID0gVC5waWNrV2FsbDsKICAgICQoJ2J0bkFkZFRpbGUnKS50ZXh0Q29udGVudCA9',
    'IFQuYWRkUHdhOwogICAgJCgnYnRuQWRkQ2F0JykudGV4dENvbnRlbnQgPSBULmFkZENhdDsKICAgICQoJ2J0bkNsb3NlQXBwJykudGV4dENvbnRlbnQgPSBU',
    'LmNsb3NlQXBwOwogICAgJCgnYnRuTmF2U2V0dGluZ3MnKS50ZXh0Q29udGVudCA9IFQubmF2U2V0dGluZ3M7CiAgICAkKCdidG5OYXZQb3dlcicpLnRleHRD',
    'b250ZW50ID0gVC5uYXZQb3dlcjsKICAgICQoJ2J0bk5hdkN0eCcpLnRleHRDb250ZW50ID0gVC5uYXZDdHg7CiAgfQoKICBmdW5jdGlvbiBhcGkocGF0aCwg',
    'Ym9keSl7CiAgICB2YXIgb3B0cyA9IHsKICAgICAgbWV0aG9kOiBib2R5ID09PSB1bmRlZmluZWQgPyAnR0VUJyA6ICdQT1NUJywKICAgICAgY3JlZGVudGlh',
    'bHM6ICdzYW1lLW9yaWdpbicsCiAgICAgIGhlYWRlcnM6IHt9CiAgICB9OwogICAgaWYgKGJvZHkgIT09IHVuZGVmaW5lZCkgewogICAgICBvcHRzLmhlYWRl',
    'cnNbJ0NvbnRlbnQtVHlwZSddID0gJ2FwcGxpY2F0aW9uL2pzb24nOwogICAgICBvcHRzLmJvZHkgPSBKU09OLnN0cmluZ2lmeShib2R5KTsKICAgIH0KICAg',
    'IHJldHVybiBmZXRjaChwYXRoLCBvcHRzKS50aGVuKGZ1bmN0aW9uKHJlcyl7CiAgICAgIHJldHVybiByZXMuanNvbigpLmNhdGNoKGZ1bmN0aW9uKCl7IHJl',
    'dHVybiB7fTsgfSkudGhlbihmdW5jdGlvbihkYXRhKXsKICAgICAgICBkYXRhLl9zdGF0dXMgPSByZXMuc3RhdHVzOwogICAgICAgIGlmIChyZXMuc3RhdHVz',
    'ID09PSA0MDEgJiYgcGF0aCAhPT0gJy9hcGkvYXV0aCcpIHsKICAgICAgICAgIHNob3dMb2dpbihULndyb25nUGFzcyk7CiAgICAgICAgICB0aHJvdyBuZXcg',
    'RXJyb3IoJ0FVVEgnKTsKICAgICAgICB9CiAgICAgICAgcmV0dXJuIGRhdGE7CiAgICAgIH0pOwogICAgfSk7CiAgfQoKICBmdW5jdGlvbiBzaG93TG9naW4o',
    'ZXJyTXNnKXsKICAgIGNsZWFySW50ZXJ2YWwoc3RhdGVQb2xsVGltZXIpOwogICAgJCgndG9wQmFyJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAk',
    'KCdhcHBWaWV3JykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAkKCdib3R0b21OYXYnKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICQoJ2xv',
    'Z2luVmlldycpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgncGFzc0lucHV0JykudmFsdWUgPSAnJzsKICAgICQoJ2xvZ2luRXJyJykudGV4',
    'dENvbnRlbnQgPSAodHlwZW9mIGVyck1zZyA9PT0gJ3N0cmluZycpID8gZXJyTXNnIDogJyc7CiAgICBzZXRUaW1lb3V0KGZ1bmN0aW9uKCl7ICQoJ3Bhc3NJ',
    'bnB1dCcpLmZvY3VzKCk7IH0sIDYwKTsKICB9CgogIGZ1bmN0aW9uIHNob3dBcHAoKXsKICAgICQoJ2xvZ2luVmlldycpLmNsYXNzTGlzdC5hZGQoJ2hpZGRl',
    'bicpOwogICAgJCgndG9wQmFyJykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdhcHBWaWV3JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVu',
    'Jyk7CiAgICAkKCdib3R0b21OYXYnKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgIHJlZnJlc2hTdGF0ZSgpOwogICAgY2xlYXJJbnRlcnZhbChz',
    'dGF0ZVBvbGxUaW1lcik7CiAgICBzdGF0ZVBvbGxUaW1lciA9IHNldEludGVydmFsKHJlZnJlc2hTdGF0ZSwgNDAwMCk7CiAgfQoKICBmdW5jdGlvbiByZWZy',
    'ZXNoU3RhdGUoKXsKICAgIHJldHVybiBhcGkoJy9hcGkvc3RhdGUnLCB7fSkudGhlbihmdW5jdGlvbihkYXRhKXsKICAgICAgaWYgKCFkYXRhIHx8ICFkYXRh',
    'Lm9rKSByZXR1cm47CiAgICAgIHN0YXRlID0gZGF0YTsKICAgICAgJCgnc3RhdHVzRG90JykuY2xhc3NMaXN0LnJlbW92ZSgnb2ZmJyk7CiAgICAgICQoJ3N0',
    'YXR1c1N1YicpLnRleHRDb250ZW50ID0gZGF0YS5hY3RpdmVBcHAgPyAoJ0FjdGl2ZTogJyArIGRhdGEuYWN0aXZlQXBwKSA6ICgnUGxheU9uVFYgdicgKyAo',
    'ZGF0YS52ZXJzaW9uIHx8ICcnKSk7CiAgICAgIGlmICh0eXBlb2YgZGF0YS52b2x1bWUgPT09ICdudW1iZXInKSB7CiAgICAgICAgJCgndm9sU2xpZGVyJyku',
    'dmFsdWUgPSBTdHJpbmcoZGF0YS52b2x1bWUpOwogICAgICAgICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gZGF0YS52b2x1bWUgKyAnJSc7CiAgICAgIH0K',
    'ICAgICAgJCgnYnRuTXV0ZScpLnRleHRDb250ZW50ID0gZGF0YS5tdXRlZCA/ICdVbm11dGUnIDogJ011dGUnOwogICAgICBpZiAoc2VsVGFiID49IChzdGF0',
    'ZS50YWJzIHx8IFtdKS5sZW5ndGgpIHNlbFRhYiA9IDA7CiAgICAgIHJlbmRlckVkaXRvcigpOwogICAgfSkuY2F0Y2goZnVuY3Rpb24oKXsKICAgICAgJCgn',
    'c3RhdHVzRG90JykuY2xhc3NMaXN0LmFkZCgnb2ZmJyk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIGRvTG9naW4oKXsKICAgIGlmIChsb2dpbkluRmxpZ2h0',
    'KSByZXR1cm47CiAgICB2YXIgcHdkID0gKCQoJ3Bhc3NJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50',
    'ID0gJyc7CiAgICBpZiAoIXB3ZCkgeyAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7IHJldHVybjsgfQogICAgbG9naW5JbkZsaWdo',
    'dCA9IHRydWU7CiAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gdHJ1ZTsKICAgIGFwaSgnL2FwaS9hdXRoJywgeyBwYXNzd29yZDogcHdkIH0pLnRoZW4o',
    'ZnVuY3Rpb24ocmVzKXsKICAgICAgbG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gZmFsc2U7CiAgICAgIGlm',
    'IChyZXMgJiYgcmVzLm9rKSB7CiAgICAgICAgc2hvd0FwcCgpOwogICAgICB9IGVsc2UgaWYgKHJlcyAmJiByZXMuX3N0YXR1cyA9PT0gNDI5KSB7CiAgICAg',
    'ICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9IFQudG9vTWFueTsKICAgICAgfSBlbHNlIHsKICAgICAgICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50',
    'ID0gVC53cm9uZ1Bhc3M7CiAgICAgICAgJCgncGFzc0lucHV0JykuZm9jdXMoKTsKICAgICAgICAkKCdwYXNzSW5wdXQnKS5zZWxlY3QoKTsKICAgICAgfQog',
    'ICAgfSkuY2F0Y2goZnVuY3Rpb24oKXsKICAgICAgbG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gZmFsc2U7',
    'CiAgICAgICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSBULndyb25nUGFzczsKICAgIH0pOwogIH0KCiAgLy8gVGFiIHN3aXRjaGVyCiAgdmFyIG5hdkJ0',
    'bnMgPSBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCcjYm90dG9tTmF2IGJ1dHRvbicpOwogIG5hdkJ0bnMuZm9yRWFjaChmdW5jdGlvbihidG4pewogICAg',
    'YnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgdmFyIHRhcmdldCA9IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtdGFiJyk7',
    'CiAgICAgIG5hdkJ0bnMuZm9yRWFjaChmdW5jdGlvbihiKXsgYi5jbGFzc0xpc3QudG9nZ2xlKCdhY3RpdmUnLCBiID09PSBidG4pOyB9KTsKICAgICAgJCgn',
    'dGFiS2InKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCB0YXJnZXQgIT09ICdrYicpOwogICAgICAkKCd0YWJSZW1vdGUnKS5jbGFzc0xpc3QudG9nZ2xl',
    'KCdoaWRkZW4nLCB0YXJnZXQgIT09ICdyZW1vdGUnKTsKICAgICAgJCgndGFiRWRpdG9yJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgdGFyZ2V0ICE9',
    'PSAnZWRpdG9yJyk7CiAgICAgIGlmICh0YXJnZXQgPT09ICdlZGl0b3InKSByZWZyZXNoU3RhdGUoKTsKICAgIH0pOwogIH0pOwoKICAvLyBBdXRoIGV2ZW50',
    'cwogICQoJ2J0bkxvZ2luJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBkb0xvZ2luKTsKICAkKCdidG5TaG93UGFzcycpLmFkZEV2ZW50TGlzdGVuZXIo',
    'J2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGxvZ2luUGFzc1Zpc2libGUgPSAhbG9naW5QYXNzVmlzaWJsZTsKICAgICQoJ3Bhc3NJbnB1dCcpLnR5cGUgPSBs',
    'b2dpblBhc3NWaXNpYmxlID8gJ3RleHQnIDogJ3Bhc3N3b3JkJzsKICAgICQoJ2J0blNob3dQYXNzJykudGV4dENvbnRlbnQgPSBsb2dpblBhc3NWaXNpYmxl',
    'ID8gVC5oaWRlIDogVC5zaG93OwogIH0pOwogICQoJ3Bhc3NJbnB1dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2tleWRvd24nLCBmdW5jdGlvbihlKXsgaWYgKGUu',
    'a2V5ID09PSAnRW50ZXInKSBkb0xvZ2luKCk7IH0pOwogICQoJ2J0bkxvZ291dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAg',
    'IGFwaSgnL2FwaS9sb2dvdXQnLCB7fSkuZmluYWxseShmdW5jdGlvbigpeyBzaG93TG9naW4oJycpOyB9KTsKICB9KTsKCiAgLy8gS2V5Ym9hcmQgJiBQYXN0',
    'ZQogIGZ1bmN0aW9uIHNlbmRUeXBlZFRleHQoc2VuZEVudGVyKXsKICAgIHZhciBlbCA9IHBhc3NNb2RlID8gJCgna2JQYXNzJykgOiAkKCdrYlRleHQnKTsK',
    'ICAgIHZhciB0eHQgPSBlbC52YWx1ZTsKICAgIGlmICghdHh0ICYmICFzZW5kRW50ZXIpIHJldHVybjsKICAgIGFwaSgnL2FwaS90eXBlJywgeyB0ZXh0OiB0',
    'eHQsIHNlbmRFbnRlcjogISFzZW5kRW50ZXIsIG1hc2tlZDogISFwYXNzTW9kZSB9KS50aGVuKGZ1bmN0aW9uKHIpewogICAgICBpZiAociAmJiByLm9rKSB7',
    'CiAgICAgICAgZWwudmFsdWUgPSAnJzsKICAgICAgICBzaG93VG9hc3QoVC5zZW50KTsKICAgICAgfQogICAgfSk7CiAgfQogICQoJ2J0blNlbmRUZXh0Jyku',
    'YWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzZW5kVHlwZWRUZXh0KGZhbHNlKTsgfSk7CiAgJCgnYnRuU2VuZEVudGVyJykuYWRkRXZl',
    'bnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzZW5kVHlwZWRUZXh0KHRydWUpOyB9KTsKICAkKCdidG5DbGVhclRleHQnKS5hZGRFdmVudExpc3Rl',
    'bmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7ICQoJ2tiVGV4dCcpLnZhbHVlID0gJyc7ICQoJ2tiUGFzcycpLnZhbHVlID0gJyc7IH0pOwogICQoJ2J0blRvZ2ds',
    'ZU1hc2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBwYXNzTW9kZSA9ICFwYXNzTW9kZTsKICAgICQoJ2tiVGV4dCcpLmNs',
    'YXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsIHBhc3NNb2RlKTsKICAgICQoJ2tiUGFzcycpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsICFwYXNzTW9kZSk7',
    'CiAgICAkKCdidG5Ub2dnbGVNYXNrJykudGV4dENvbnRlbnQgPSBwYXNzTW9kZSA/IFQucGxhaW5Nb2RlIDogVC5wYXNzTW9kZTsKICAgIChwYXNzTW9kZSA/',
    'ICQoJ2tiUGFzcycpIDogJCgna2JUZXh0JykpLmZvY3VzKCk7CiAgfSk7CiAgZG9jdW1lbnQucXVlcnlTZWxlY3RvckFsbCgnW2RhdGEta2V5XScpLmZvckVh',
    'Y2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIGFwaSgnL2FwaS90eXBlJywgeyBz',
    'cGVjaWFsS2V5OiBidG4uZ2V0QXR0cmlidXRlKCdkYXRhLWtleScpIH0pOwogICAgfSk7CiAgfSk7CgogIC8vIFJlbW90ZSAmIFRvdWNocGFkCiAgZG9jdW1l',
    'bnQucXVlcnlTZWxlY3RvckFsbCgnW2RhdGEtbmF2XScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICAgIGFwaSgnL2FwaS9uYXYnLCB7IGFjdGlvbjogYnRuLmdldEF0dHJpYnV0ZSgnZGF0YS1uYXYnKSB9KS50aGVuKGZ1bmN0aW9u',
    'KCl7CiAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDMwMCk7CiAgICAgIH0pOwogICAgfSk7CiAgfSk7CgogIHZhciBwYWQgPSAkKCd0b3VjaHBh',
    'ZCcpOwogIHZhciB0QWN0aXZlID0gZmFsc2UsIHRMYXN0WCA9IDAsIHRMYXN0WSA9IDAsIHRTdGFydFggPSAwLCB0U3RhcnRZID0gMCwgdFN0YXJ0VGltZSA9',
    'IDAsIHRNYXhUb3VjaGVzID0gMDsKICB2YXIgYWNjWCA9IDAsIGFjY1kgPSAwLCBtb3ZlVGltZXIgPSBudWxsOwogIGZ1bmN0aW9uIGZsdXNoTW91c2VNb3Zl',
    'KCl7CiAgICBtb3ZlVGltZXIgPSBudWxsOwogICAgdmFyIGR4ID0gTWF0aC5yb3VuZChhY2NYKSwgZHkgPSBNYXRoLnJvdW5kKGFjY1kpOwogICAgYWNjWCAt',
    'PSBkeDsgYWNjWSAtPSBkeTsKICAgIGlmIChkeCAhPT0gMCB8fCBkeSAhPT0gMCkgewogICAgICBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ21vdmUn',
    'LCBkeDogZHgsIGR5OiBkeSB9KTsKICAgIH0KICB9CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3RvdWNoc3RhcnQnLCBmdW5jdGlvbihlKXsKICAgIGUucHJl',
    'dmVudERlZmF1bHQoKTsKICAgIHRBY3RpdmUgPSB0cnVlOwogICAgdE1heFRvdWNoZXMgPSBNYXRoLm1heCh0TWF4VG91Y2hlcywgZS50b3VjaGVzLmxlbmd0',
    'aCk7CiAgICB2YXIgcCA9IGUudG91Y2hlc1swXTsKICAgIHRMYXN0WCA9IHRTdGFydFggPSBwLmNsaWVudFg7CiAgICB0TGFzdFkgPSB0U3RhcnRZID0gcC5j',
    'bGllbnRZOwogICAgdFN0YXJ0VGltZSA9IERhdGUubm93KCk7CiAgfSwgeyBwYXNzaXZlOiBmYWxzZSB9KTsKICBwYWQuYWRkRXZlbnRMaXN0ZW5lcigndG91',
    'Y2htb3ZlJywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0KCk7CiAgICBpZiAoIXRBY3RpdmUgfHwgZS50b3VjaGVzLmxlbmd0aCA9PT0gMCkg',
    'cmV0dXJuOwogICAgdmFyIHAgPSBlLnRvdWNoZXNbMF07CiAgICBhY2NYICs9IChwLmNsaWVudFggLSB0TGFzdFgpICogMS43NTsKICAgIGFjY1kgKz0gKHAu',
    'Y2xpZW50WSAtIHRMYXN0WSkgKiAxLjc1OwogICAgdExhc3RYID0gcC5jbGllbnRYOyB0TGFzdFkgPSBwLmNsaWVudFk7CiAgICBpZiAoIW1vdmVUaW1lcikg',
    'bW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0sIHsgcGFzc2l2ZTogZmFsc2UgfSk7CiAgcGFkLmFkZEV2ZW50TGlzdGVu',
    'ZXIoJ3RvdWNoZW5kJywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0KCk7CiAgICBpZiAoZS50b3VjaGVzLmxlbmd0aCA+IDApIHJldHVybjsK',
    'ICAgIHRBY3RpdmUgPSBmYWxzZTsKICAgIHZhciBkdCA9IERhdGUubm93KCkgLSB0U3RhcnRUaW1lOwogICAgdmFyIGRpc3QgPSBNYXRoLmh5cG90KHRMYXN0',
    'WCAtIHRTdGFydFgsIHRMYXN0WSAtIHRTdGFydFkpOwogICAgaWYgKGR0IDwgMjQwICYmIGRpc3QgPCAxMCkgewogICAgICBhcGkoJy9hcGkvbW91c2UnLCB7',
    'IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9uOiB0TWF4VG91Y2hlcyA+PSAyID8gJ3JpZ2h0JyA6ICdsZWZ0JyB9KTsKICAgIH0KICAgIHRNYXhUb3VjaGVzID0g',
    'MDsKICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIC8vIERlc2t0b3AgcG9pbnRlciBmYWxsYmFjayBmb3IgdG91Y2hwYWQKICB2YXIgbURvd24gPSBmYWxz',
    'ZTsKICBwYWQuYWRkRXZlbnRMaXN0ZW5lcignbW91c2Vkb3duJywgZnVuY3Rpb24oZSl7IG1Eb3duID0gdHJ1ZTsgdExhc3RYID0gdFN0YXJ0WCA9IGUuY2xp',
    'ZW50WDsgdExhc3RZID0gdFN0YXJ0WSA9IGUuY2xpZW50WTsgdFN0YXJ0VGltZSA9IERhdGUubm93KCk7IH0pOwogIHdpbmRvdy5hZGRFdmVudExpc3RlbmVy',
    'KCdtb3VzZW1vdmUnLCBmdW5jdGlvbihlKXsKICAgIGlmICghbURvd24pIHJldHVybjsKICAgIGFjY1ggKz0gKGUuY2xpZW50WCAtIHRMYXN0WCkgKiAxLjU7',
    'CiAgICBhY2NZICs9IChlLmNsaWVudFkgLSB0TGFzdFkpICogMS41OwogICAgdExhc3RYID0gZS5jbGllbnRYOyB0TGFzdFkgPSBlLmNsaWVudFk7CiAgICBp',
    'ZiAoIW1vdmVUaW1lcikgbW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0pOwogIHdpbmRvdy5hZGRFdmVudExpc3RlbmVy',
    'KCdtb3VzZXVwJywgZnVuY3Rpb24oKXsKICAgIGlmICghbURvd24pIHJldHVybjsKICAgIG1Eb3duID0gZmFsc2U7CiAgICBpZiAoRGF0ZS5ub3coKSAtIHRT',
    'dGFydFRpbWUgPCAyMjAgJiYgTWF0aC5oeXBvdCh0TGFzdFggLSB0U3RhcnRYLCB0TGFzdFkgLSB0U3RhcnRZKSA8IDgpIHsKICAgICAgYXBpKCcvYXBpL21v',
    'dXNlJywgeyBhY3Rpb246ICdjbGljaycsIGJ1dHRvbjogJ2xlZnQnIH0pOwogICAgfQogIH0pOwogICQoJ2J0bkxDbGljaycpLmFkZEV2ZW50TGlzdGVuZXIo',
    'J2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGljaycsIGJ1dHRvbjogJ2xlZnQnIH0pOyB9KTsKICAkKCdidG5S',
    'Q2xpY2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnY2xpY2snLCBidXR0b246',
    'ICdyaWdodCcgfSk7IH0pOwogICQoJ2J0blNjcm9sbFVwJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2Un',
    'LCB7IGFjdGlvbjogJ3doZWVsJywgZGVsdGE6IDMgfSk7IH0pOwogICQoJ2J0blNjcm9sbERuJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlv',
    'bigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ3doZWVsJywgZGVsdGE6IC0zIH0pOyB9KTsKCiAgLy8gVm9sdW1lCiAgdmFyIHZvbERlYm91bmNl',
    'ID0gbnVsbDsKICAkKCd2b2xTbGlkZXInKS5hZGRFdmVudExpc3RlbmVyKCdpbnB1dCcsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IHBhcnNlSW50KHRoaXMu',
    'dmFsdWUsIDEwKSB8fCAwOwogICAgJCgndm9sTGJsJykudGV4dENvbnRlbnQgPSB2ICsgJyUnOwogICAgY2xlYXJUaW1lb3V0KHZvbERlYm91bmNlKTsKICAg',
    'IHZvbERlYm91bmNlID0gc2V0VGltZW91dChmdW5jdGlvbigpeyBhcGkoJy9hcGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOyB9LCA5MCk7CiAgfSk7CiAg',
    'JCgnYnRuVm9sRG4nKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IE1hdGgubWF4KDAsIChwYXJzZUludCgkKCd2',
    'b2xTbGlkZXInKS52YWx1ZSwgMTApIHx8IDApIC0gNSk7CiAgICAkKCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0cmluZyh2KTsgJCgndm9sTGJsJykudGV4dENv',
    'bnRlbnQgPSB2ICsgJyUnOwogICAgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2VudDogdiB9KTsKICB9KTsKICAkKCdidG5Wb2xVcCcpLmFkZEV2ZW50TGlz',
    'dGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHZhciB2ID0gTWF0aC5taW4oMTAwLCAocGFyc2VJbnQoJCgndm9sU2xpZGVyJykudmFsdWUsIDEwKSB8',
    'fCAwKSArIDUpOwogICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcodik7ICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gdiArICclJzsKICAgIGFw',
    'aSgnL2FwaS92b2x1bWUnLCB7IHBlcmNlbnQ6IHYgfSk7CiAgfSk7CiAgJCgnYnRuTXV0ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24o',
    'KXsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHRvZ2dsZU11dGU6IHRydWUgfSkudGhlbihmdW5jdGlvbigpeyBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwg',
    'MjUwKTsgfSk7CiAgfSk7CgogIC8vIFBvd2VyICgyLXN0ZXAgY29uZmlybWF0aW9uKQogIGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJ1tkYXRhLXBvd2Vy',
    'XScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIHBlbmRpbmdQb3dl',
    'ciA9IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtcG93ZXInKTsKICAgICAgJCgncG93ZXJDb25maXJtVHh0JykudGV4dENvbnRlbnQgPSBULmNvbmZpcm1Qb3dl',
    'ciArICcgKCcgKyBidG4udGV4dENvbnRlbnQgKyAnKSc7CiAgICAgICQoJ3Bvd2VyQ29uZmlybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAg',
    'fSk7CiAgfSk7CiAgJCgnYnRuUG93ZXJObycpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgcGVuZGluZ1Bvd2VyID0gJyc7ICQoJ3Bv',
    'd2VyQ29uZmlybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9KTsKICAkKCdidG5Qb3dlclllcycpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVu',
    'Y3Rpb24oKXsKICAgIGlmICghcGVuZGluZ1Bvd2VyKSByZXR1cm47CiAgICB2YXIgYWN0ID0gcGVuZGluZ1Bvd2VyOwogICAgcGVuZGluZ1Bvd2VyID0gJyc7',
    'CiAgICAkKCdwb3dlckNvbmZpcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgIGFwaSgnL2FwaS9wb3dlcicsIHsgYWN0aW9uOiBhY3QgfSkudGhl',
    'bihmdW5jdGlvbigpeyBzaG93VG9hc3QoVC5zZW50KTsgfSk7CiAgfSk7CgogIC8vIFF1aWNrIEVkaXRvcgogIGZ1bmN0aW9uIGJ1aWxkU3dhdGNoZXMoKXsK',
    'ICAgIHZhciBib3ggPSAkKCdhY2NlbnRTd2F0Y2hlcycpOwogICAgYm94LnRleHRDb250ZW50ID0gJyc7CiAgICBBQ0NFTlRTLmZvckVhY2goZnVuY3Rpb24o',
    'aGV4KXsKICAgICAgdmFyIGIgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgYi50eXBlID0gJ2J1dHRvbic7CiAgICAgIGIuY2xh',
    'c3NOYW1lID0gJ3N3JyArIChoZXgudG9Mb3dlckNhc2UoKSA9PT0gY2hvc2VuQWNjZW50LnRvTG93ZXJDYXNlKCkgPyAnIHNlbCcgOiAnJyk7CiAgICAgIGIu',
    'c3R5bGUuYmFja2dyb3VuZCA9IGhleDsKICAgICAgYi5zZXRBdHRyaWJ1dGUoJ2FyaWEtbGFiZWwnLCBoZXgpOwogICAgICBiLmFkZEV2ZW50TGlzdGVuZXIo',
    'J2NsaWNrJywgZnVuY3Rpb24oKXsgY2hvc2VuQWNjZW50ID0gaGV4OyBidWlsZFN3YXRjaGVzKCk7IH0pOwogICAgICBib3guYXBwZW5kQ2hpbGQoYik7CiAg',
    'ICB9KTsKICB9CgogIGZ1bmN0aW9uIHJlbmRlckVkaXRvcigpewogICAgdmFyIHRhYnMgPSBzdGF0ZS50YWJzIHx8IFtdOwogICAgdmFyIGJhciA9ICQoJ2Nh',
    'dEJhcicpOwogICAgYmFyLnRleHRDb250ZW50ID0gJyc7CiAgICB0YWJzLmZvckVhY2goZnVuY3Rpb24odGFiLCBpZHgpewogICAgICB2YXIgYiA9IGRvY3Vt',
    'ZW50LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBiLmNsYXNzTmFtZSA9ICdjaGlwJyArIChpZHggPT09IHNlbFRhYiA/ICcgYWN0aXZlJyA6ICcn',
    'KTsKICAgICAgYi50ZXh0Q29udGVudCA9IHRhYi5sYWJlbCB8fCAoJ1RhYiAnICsgKGlkeCArIDEpKTsKICAgICAgYi5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7IHNlbFRhYiA9IGlkeDsgcmVuZGVyRWRpdG9yKCk7IH0pOwogICAgICBiYXIuYXBwZW5kQ2hpbGQoYik7CiAgICB9KTsKICAgICQo',
    'J2J0bkNhdERlbCcpLmRpc2FibGVkID0gdGFicy5sZW5ndGggPD0gMTsKICAgICQoJ2J0bkNhdExlZnQnKS5kaXNhYmxlZCA9IHNlbFRhYiA8PSAwOwogICAg',
    'JCgnYnRuQ2F0UmlnaHQnKS5kaXNhYmxlZCA9IHNlbFRhYiA+PSB0YWJzLmxlbmd0aCAtIDE7CgogICAgdmFyIGxpc3QgPSAkKCd0aWxlTGlzdCcpOwogICAg',
    'bGlzdC50ZXh0Q29udGVudCA9ICcnOwogICAgdmFyIGN1clRhYiA9IHRhYnNbc2VsVGFiXTsKICAgIGlmICghY3VyVGFiKSByZXR1cm47CiAgICB2YXIgaXRl',
    'bXMgPSBjdXJUYWIuaXRlbXMgfHwgW107CiAgICBpZiAoaXRlbXMubGVuZ3RoID09PSAwKSB7CiAgICAgIHZhciBlbXB0eSA9IGRvY3VtZW50LmNyZWF0ZUVs',
    'ZW1lbnQoJ3AnKTsKICAgICAgZW1wdHkuY2xhc3NOYW1lID0gJ211dGVkJzsKICAgICAgZW1wdHkudGV4dENvbnRlbnQgPSAnTm8gdGlsZXMgaW4gdGhpcyBj',
    'YXRlZ29yeSB5ZXQuJzsKICAgICAgbGlzdC5hcHBlbmRDaGlsZChlbXB0eSk7CiAgICAgIHJldHVybjsKICAgIH0KICAgIGl0ZW1zLmZvckVhY2goZnVuY3Rp',
    'b24oaXQsIGlkeCl7CiAgICAgIHZhciByb3cgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgcm93LmNsYXNzTmFtZSA9ICd0aWxlLWl0',
    'ZW0nOwoKICAgICAgdmFyIHN3ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN3LmNsYXNzTmFtZSA9ICd0aWxlLXN3YXRjaCc7CiAg',
    'ICAgIHN3LnN0eWxlLmJhY2tncm91bmQgPSBpdC5hY2NlbnRDb2xvciB8fCAnIzM4YmRmOCc7CiAgICAgIHJvdy5hcHBlbmRDaGlsZChzdyk7CgogICAgICB2',
    'YXIgbWV0YSA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBtZXRhLmNsYXNzTmFtZSA9ICd0aWxlLW1ldGEnOwogICAgICB2YXIgdGl0',
    'bGVFbCA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICB0aXRsZUVsLmNsYXNzTmFtZSA9ICd0aWxlLXRpdGxlJzsKICAgICAgdGl0bGVF',
    'bC50ZXh0Q29udGVudCA9IGl0LnRpdGxlIHx8ICdBcHAnOwogICAgICB2YXIgYmRnID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnc3BhbicpOwogICAgICBi',
    'ZGcuY2xhc3NOYW1lID0gJ2JhZGdlJzsKICAgICAgYmRnLnRleHRDb250ZW50ID0gKGl0LmtpbmQgfHwgJ2FwcCcpICsgJyDCtyAnICsgKGl0LnRpbGVTaXpl',
    'IHx8ICcxeDEnKTsKICAgICAgdGl0bGVFbC5hcHBlbmRDaGlsZChiZGcpOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHRpdGxlRWwpOwoKICAgICAgdmFyIHN1',
    'YkVsID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN1YkVsLmNsYXNzTmFtZSA9ICd0aWxlLXN1Yic7CiAgICAgIHN1YkVsLnRleHRD',
    'b250ZW50ID0gaXQucHdhVXJsIHx8IGl0LnN1YnRpdGxlIHx8ICcnOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHN1YkVsKTsKICAgICAgcm93LmFwcGVuZENo',
    'aWxkKG1ldGEpOwoKICAgICAgdmFyIGFjdGlvbnMgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgYWN0aW9ucy5jbGFzc05hbWUgPSAn',
    'cm93JzsKICAgICAgYWN0aW9ucy5zdHlsZS5nYXAgPSAnNHB4JzsKCiAgICAgIHZhciB1cEJ0biA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicp',
    'OwogICAgICB1cEJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICB1cEJ0bi50ZXh0Q29udGVudCA9ICfilrInOwogICAgICB1cEJ0bi5kaXNhYmxlZCA9IGlk',
    'eCA9PT0gMDsKICAgICAgdXBCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1t',
    'b3ZlJywgeyB0YWJJbmRleDogc2VsVGFiLCBmcm9tSW5kZXg6IGlkeCwgdG9JbmRleDogaWR4IC0gMSB9KS50aGVuKGZ1bmN0aW9uKCl7IHNldFRpbWVvdXQo',
    'cmVmcmVzaFN0YXRlLCAyMjApOyB9KTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5kQ2hpbGQodXBCdG4pOwoKICAgICAgdmFyIGRuQnRuID0gZG9j',
    'dW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGRuQnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAgICAgIGRuQnRuLnRleHRDb250ZW50ID0gJ+KW',
    'vCc7CiAgICAgIGRuQnRuLmRpc2FibGVkID0gaWR4ID09PSBpdGVtcy5sZW5ndGggLSAxOwogICAgICBkbkJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICAgICAgYXBpKCcvYXBpL2VkaXRvci90aWxlLW1vdmUnLCB7IHRhYkluZGV4OiBzZWxUYWIsIGZyb21JbmRleDogaWR4LCB0b0lu',
    'ZGV4OiBpZHggKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDIyMCk7IH0pOwogICAgICB9KTsKICAgICAgYWN0aW9u',
    'cy5hcHBlbmRDaGlsZChkbkJ0bik7CgogICAgICB2YXIgY292QnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGNvdkJ0bi5j',
    'bGFzc05hbWUgPSAnc20nOwogICAgICBjb3ZCdG4udGV4dENvbnRlbnQgPSAn8J+WvCc7CiAgICAgIGNvdkJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICAgICAgY292ZXJVcGxvYWRUYXJnZXQgPSB7IHRhYkluZGV4OiBzZWxUYWIsIGl0ZW1JZDogaXQuaWQgfTsKICAgICAgICAkKCdj',
    'b3ZlckZpbGUnKS52YWx1ZSA9ICcnOwogICAgICAgICQoJ2NvdmVyRmlsZScpLmNsaWNrKCk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxk',
    'KGNvdkJ0bik7CgogICAgICB2YXIgZWRCdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgZWRCdG4uY2xhc3NOYW1lID0gJ3Nt',
    'JzsKICAgICAgZWRCdG4udGV4dENvbnRlbnQgPSAn4pyOJzsKICAgICAgZWRCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBvcGVu',
    'VGlsZUZvcm0oaXQpOyB9KTsKICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZChlZEJ0bik7CgogICAgICB2YXIgZGVsQnRuID0gZG9jdW1lbnQuY3JlYXRlRWxl',
    'bWVudCgnYnV0dG9uJyk7CiAgICAgIGRlbEJ0bi5jbGFzc05hbWUgPSAnc20gZGFuZ2VyJzsKICAgICAgZGVsQnRuLnRleHRDb250ZW50ID0gJ+KclSc7CiAg',
    'ICAgIGRlbEJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgaWYgKGRlbEJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtYXJt',
    'JykgIT09ICcxJykgewogICAgICAgICAgZGVsQnRuLnNldEF0dHJpYnV0ZSgnZGF0YS1hcm0nLCAnMScpOwogICAgICAgICAgZGVsQnRuLnRleHRDb250ZW50',
    'ID0gJz8nOwogICAgICAgICAgc2V0VGltZW91dChmdW5jdGlvbigpeyBkZWxCdG4ucmVtb3ZlQXR0cmlidXRlKCdkYXRhLWFybScpOyBkZWxCdG4udGV4dENv',
    'bnRlbnQgPSAn4pyVJzsgfSwgMzAwMCk7CiAgICAgICAgICByZXR1cm47CiAgICAgICAgfQogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1kZWxldGUn',
    'LCB7IHRhYkluZGV4OiBzZWxUYWIsIGl0ZW1JZDogaXQuaWQgfSkudGhlbihmdW5jdGlvbigpewogICAgICAgICAgc2hvd1RvYXN0KFQuc2F2ZWQpOwogICAg',
    'ICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0MCk7CiAgICAgICAgfSk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxkKGRlbEJ0',
    'bik7CgogICAgICByb3cuYXBwZW5kQ2hpbGQoYWN0aW9ucyk7CiAgICAgIGxpc3QuYXBwZW5kQ2hpbGQocm93KTsKICAgIH0pOwogIH0KCiAgZnVuY3Rpb24g',
    'b3BlblRpbGVGb3JtKGl0ZW0pewogICAgZWRpdGluZ1RpbGVJZCA9IGl0ZW0gPyBpdGVtLmlkIDogJyc7CiAgICBlZGl0aW5nVGlsZUtpbmQgPSBpdGVtID8g',
    'KGl0ZW0ua2luZCB8fCAncHdhJykgOiAncHdhJzsKICAgICQoJ2ZUaXRsZScpLnZhbHVlID0gaXRlbSA/IChpdGVtLnRpdGxlIHx8ICcnKSA6ICcnOwogICAg',
    'JCgnZlN1YicpLnZhbHVlID0gaXRlbSA/IChpdGVtLnN1YnRpdGxlIHx8ICcnKSA6ICcnOwogICAgJCgnZlVybCcpLnZhbHVlID0gaXRlbSA/IChpdGVtLnB3',
    'YVVybCB8fCAnJykgOiAnaHR0cHM6Ly8nOwogICAgJCgnZlNpemUnKS52YWx1ZSA9IGl0ZW0gPyAoaXRlbS50aWxlU2l6ZSB8fCAnMXgxJykgOiAnMXgxJzsK',
    'ICAgICQoJ2ZJc28nKS52YWx1ZSA9IChpdGVtICYmIGl0ZW0ucHdhSXNvbGF0ZWRQcm9maWxlID09PSBmYWxzZSkgPyAnMCcgOiAnMSc7CiAgICBjaG9zZW5B',
    'Y2NlbnQgPSAoaXRlbSAmJiBpdGVtLmFjY2VudENvbG9yKSA/IGl0ZW0uYWNjZW50Q29sb3IgOiAnIzM4YmRmOCc7CiAgICB2YXIgaXNQd2EgPSBlZGl0aW5n',
    'VGlsZUtpbmQgPT09ICdwd2EnOwogICAgJCgndXJsRmllbGQnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhaXNQd2EpOwogICAgJCgnaXNvRmllbGQn',
    'KS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhaXNQd2EpOwogICAgYnVpbGRTd2F0Y2hlcygpOwogICAgJCgndGlsZUZvcm0nKS5jbGFzc0xpc3QucmVt',
    'b3ZlKCdoaWRkZW4nKTsKICAgICQoJ2ZUaXRsZScpLmZvY3VzKCk7CiAgfQoKICAkKCdidG5BZGRUaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpeyBvcGVuVGlsZUZvcm0obnVsbCk7IH0pOwogICQoJ2J0blRpbGVDYW5jZWwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9u',
    'KCl7ICQoJ3RpbGVGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7IH0pOwogICQoJ2J0blRpbGVTYXZlJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2sn',
    'LCBmdW5jdGlvbigpewogICAgdmFyIHRpdGxlID0gKCQoJ2ZUaXRsZScpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICBpZiAoIXRpdGxlKSByZXR1cm47CiAg',
    'ICB2YXIgcGF5bG9hZCA9IHsKICAgICAgdGFiSW5kZXg6IHNlbFRhYiwKICAgICAgaXRlbUlkOiBlZGl0aW5nVGlsZUlkLAogICAgICB0aXRsZTogdGl0bGUs',
    'CiAgICAgIHN1YnRpdGxlOiAoJCgnZlN1YicpLnZhbHVlIHx8ICcnKS50cmltKCksCiAgICAgIHRpbGVTaXplOiAkKCdmU2l6ZScpLnZhbHVlLAogICAgICBh',
    'Y2NlbnRDb2xvcjogY2hvc2VuQWNjZW50LAogICAgICBwd2FVcmw6IGVkaXRpbmdUaWxlS2luZCA9PT0gJ3B3YScgPyAoJCgnZlVybCcpLnZhbHVlIHx8ICcn',
    'KS50cmltKCkgOiAnJywKICAgICAgcHdhSXNvbGF0ZWRQcm9maWxlOiAkKCdmSXNvJykudmFsdWUgPT09ICcxJwogICAgfTsKICAgIGFwaSgnL2FwaS9lZGl0',
    'b3IvdGlsZScsIHBheWxvYWQpLnRoZW4oZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICAkKCd0aWxlRm9ybScpLmNsYXNzTGlz',
    'dC5hZGQoJ2hpZGRlbicpOwogICAgICAgIHNob3dUb2FzdChULnNhdmVkKTsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgICAg',
    'fSBlbHNlIGlmIChyICYmIHIuZXJyb3IpIHsKICAgICAgICBzaG93VG9hc3Qoci5lcnJvcik7CiAgICAgIH0KICAgIH0pOwogIH0pOwoKICAvLyBDYXRlZ29y',
    'eSBlZGl0b3IgYWN0aW9ucwogICQoJ2J0bkFkZENhdCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGNhdEZvcm1Nb2RlID0g',
    'J2FkZCc7CiAgICAkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSA9ICcnOwogICAgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAg',
    'JCgnY2F0TmFtZUlucHV0JykuZm9jdXMoKTsKICB9KTsKICAkKCdidG5DYXRSZW5hbWUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7',
    'CiAgICB2YXIgY3VyID0gKHN0YXRlLnRhYnMgfHwgW10pW3NlbFRhYl07CiAgICBpZiAoIWN1cikgcmV0dXJuOwogICAgY2F0Rm9ybU1vZGUgPSAncmVuYW1l',
    'JzsKICAgICQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlID0gY3VyLmxhYmVsIHx8ICcnOwogICAgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgJCgnY2F0TmFtZUlucHV0JykuZm9jdXMoKTsKICB9KTsKICAkKCdidG5DYXRDYW5jZWwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1',
    'bmN0aW9uKCl7ICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgnYnRuQ2F0U2F2ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsKICAgIHZhciBuYW1lID0gKCQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICBpZiAoIW5hbWUpIHJl',
    'dHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiJywgeyBtb2RlOiBjYXRGb3JtTW9kZSwgdGFiSW5kZXg6IHNlbFRhYiwgbGFiZWw6IG5hbWUgfSkudGhl',
    'bihmdW5jdGlvbihyKXsKICAgICAgaWYgKHIgJiYgci5vaykgewogICAgICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICAg',
    'ICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgICAgaWYgKGNhdEZvcm1Nb2RlID09PSAnYWRkJykgc2VsVGFiID0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0',
    'aDsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgICAgfQogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0TGVmdCcpLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGlmIChzZWxUYWIgPD0gMCkgcmV0dXJuOwogICAgYXBpKCcvYXBpL2VkaXRvci90YWItbW92ZScs',
    'IHsgZnJvbUluZGV4OiBzZWxUYWIsIHRvSW5kZXg6IHNlbFRhYiAtIDEgfSkudGhlbihmdW5jdGlvbigpewogICAgICBzZWxUYWIgLT0gMTsgc2V0VGltZW91',
    'dChyZWZyZXNoU3RhdGUsIDI0MCk7CiAgICB9KTsKICB9KTsKICAkKCdidG5DYXRSaWdodCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24o',
    'KXsKICAgIGlmIChzZWxUYWIgPj0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0aCAtIDEpIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiLW1vdmUn',
    'LCB7IGZyb21JbmRleDogc2VsVGFiLCB0b0luZGV4OiBzZWxUYWIgKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgc2VsVGFiICs9IDE7IHNldFRpbWVv',
    'dXQocmVmcmVzaFN0YXRlLCAyNDApOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0RGVsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigp',
    'ewogICAgaWYgKChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGggPD0gMSkgcmV0dXJuOwogICAgaWYgKCQoJ2J0bkNhdERlbCcpLmdldEF0dHJpYnV0ZSgnZGF0',
    'YS1hcm0nKSAhPT0gJzEnKSB7CiAgICAgICQoJ2J0bkNhdERlbCcpLnNldEF0dHJpYnV0ZSgnZGF0YS1hcm0nLCAnMScpOwogICAgICAkKCdidG5DYXREZWwn',
    'KS50ZXh0Q29udGVudCA9IFQuY29uZmlybURlbDsKICAgICAgc2V0VGltZW91dChmdW5jdGlvbigpeyAkKCdidG5DYXREZWwnKS5yZW1vdmVBdHRyaWJ1dGUo',
    'J2RhdGEtYXJtJyk7ICQoJ2J0bkNhdERlbCcpLnRleHRDb250ZW50ID0gJ0RlbGV0ZSc7IH0sIDMwMDApOwogICAgICByZXR1cm47CiAgICB9CiAgICAkKCdi',
    'dG5DYXREZWwnKS5yZW1vdmVBdHRyaWJ1dGUoJ2RhdGEtYXJtJyk7CiAgICAkKCdidG5DYXREZWwnKS50ZXh0Q29udGVudCA9ICdEZWxldGUnOwogICAgYXBp',
    'KCcvYXBpL2VkaXRvci90YWItZGVsZXRlJywgeyB0YWJJbmRleDogc2VsVGFiIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgaWYgKHNlbFRhYiA+IDApIHNl',
    'bFRhYiAtPSAxOwogICAgICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNjApOwogICAgfSk7CiAgfSk7Cgog',
    'IC8vIEltYWdlIHVwbG9hZCBoZWxwZXIgKHJlc2l6ZXMgbGFyZ2UgY2FtZXJhIHBob3RvcyBjbGllbnQtc2lkZSBpbnRvIGNyaXNwIEpQRUcvUE5HIDwgMk1C',
    'KQogIGZ1bmN0aW9uIHVwbG9hZEltYWdlRmlsZShmaWxlLCB0YXJnZXQsIGV4dHJhKXsKICAgIGlmICghZmlsZSkgcmV0dXJuOwogICAgdmFyIHJlYWRlciA9',
    'IG5ldyBGaWxlUmVhZGVyKCk7CiAgICByZWFkZXIub25sb2FkID0gZnVuY3Rpb24oKXsKICAgICAgdmFyIGltZyA9IG5ldyBJbWFnZSgpOwogICAgICBpbWcu',
    'b25sb2FkID0gZnVuY3Rpb24oKXsKICAgICAgICB2YXIgbWF4RGltID0gdGFyZ2V0ID09PSAnd2FsbHBhcGVyJyA/IDE5MjAgOiAxMDI0OwogICAgICAgIHZh',
    'ciB3ID0gaW1nLm5hdHVyYWxXaWR0aCB8fCBpbWcud2lkdGgsIGggPSBpbWcubmF0dXJhbEhlaWdodCB8fCBpbWcuaGVpZ2h0OwogICAgICAgIGlmICh3ID4g',
    'bWF4RGltIHx8IGggPiBtYXhEaW0pIHsKICAgICAgICAgIHZhciByYXRpbyA9IE1hdGgubWluKG1heERpbSAvIHcsIG1heERpbSAvIGgpOwogICAgICAgICAg',
    'dyA9IE1hdGgubWF4KDEsIE1hdGgucm91bmQodyAqIHJhdGlvKSk7CiAgICAgICAgICBoID0gTWF0aC5tYXgoMSwgTWF0aC5yb3VuZChoICogcmF0aW8pKTsK',
    'ICAgICAgICB9CiAgICAgICAgdmFyIGNhbnZhcyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2NhbnZhcycpOwogICAgICAgIGNhbnZhcy53aWR0aCA9IHc7',
    'IGNhbnZhcy5oZWlnaHQgPSBoOwogICAgICAgIHZhciBjdHggPSBjYW52YXMuZ2V0Q29udGV4dCgnMmQnKTsKICAgICAgICBjdHguZHJhd0ltYWdlKGltZywg',
    'MCwgMCwgdywgaCk7CiAgICAgICAgdmFyIGlzUG5nID0gZmlsZS50eXBlID09PSAnaW1hZ2UvcG5nJyAmJiB0YXJnZXQgPT09ICdjb3Zlcic7CiAgICAgICAg',
    'dmFyIGRhdGFVcmwgPSBpc1BuZyA/IGNhbnZhcy50b0RhdGFVUkwoJ2ltYWdlL3BuZycpIDogY2FudmFzLnRvRGF0YVVSTCgnaW1hZ2UvanBlZycsIDAuODgp',
    'OwogICAgICAgIHZhciBjb21tYSA9IGRhdGFVcmwuaW5kZXhPZignLCcpOwogICAgICAgIHZhciBiNjQgPSBjb21tYSA+PSAwID8gZGF0YVVybC5zbGljZShj',
    'b21tYSArIDEpIDogZGF0YVVybDsKICAgICAgICB2YXIgcGF5bG9hZCA9IE9iamVjdC5hc3NpZ24oeyB0YXJnZXQ6IHRhcmdldCwgZGF0YUJhc2U2NDogYjY0',
    'IH0sIGV4dHJhIHx8IHt9KTsKICAgICAgICBhcGkoJy9hcGkvdXBsb2FkJywgcGF5bG9hZCkudGhlbihmdW5jdGlvbihyKXsKICAgICAgICAgIGlmIChyICYm',
    'IHIub2spIHsKICAgICAgICAgICAgc2hvd1RvYXN0KFQudXBsb2FkZWQpOwogICAgICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMzUwKTsKICAg',
    'ICAgICAgIH0gZWxzZSBpZiAociAmJiByLmVycm9yKSB7CiAgICAgICAgICAgIHNob3dUb2FzdChyLmVycm9yKTsKICAgICAgICAgIH0KICAgICAgICB9KS5j',
    'YXRjaChmdW5jdGlvbigpe30pOwogICAgICB9OwogICAgICBpbWcuc3JjID0gcmVhZGVyLnJlc3VsdDsKICAgIH07CiAgICByZWFkZXIucmVhZEFzRGF0YVVS',
    'TChmaWxlKTsKICB9CgogICQoJ2J0blBpY2tXYWxsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyAkKCd3YWxsRmlsZScpLnZhbHVl',
    'ID0gJyc7ICQoJ3dhbGxGaWxlJykuY2xpY2soKTsgfSk7CiAgJCgnd2FsbEZpbGUnKS5hZGRFdmVudExpc3RlbmVyKCdjaGFuZ2UnLCBmdW5jdGlvbigpewog',
    'ICAgaWYgKHRoaXMuZmlsZXMgJiYgdGhpcy5maWxlc1swXSkgdXBsb2FkSW1hZ2VGaWxlKHRoaXMuZmlsZXNbMF0sICd3YWxscGFwZXInLCB7fSk7CiAgfSk7',
    'CiAgJCgnY292ZXJGaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2hhbmdlJywgZnVuY3Rpb24oKXsKICAgIGlmICh0aGlzLmZpbGVzICYmIHRoaXMuZmlsZXNb',
    'MF0gJiYgY292ZXJVcGxvYWRUYXJnZXQpIHsKICAgICAgdXBsb2FkSW1hZ2VGaWxlKHRoaXMuZmlsZXNbMF0sICdjb3ZlcicsIGNvdmVyVXBsb2FkVGFyZ2V0',
    'KTsKICAgIH0KICB9KTsKCiAgLy8gQm9vdAogIGFwcGx5TG9jYWxlKCk7CiAgYXBpKCcvYXBpL2luZm8nKS50aGVuKGZ1bmN0aW9uKGluZm8pewogICAgaWYg',
    'KGluZm8gJiYgaW5mby5hdXRoZW50aWNhdGVkKSB7CiAgICAgIHNob3dBcHAoKTsKICAgIH0gZWxzZSB7CiAgICAgIHNob3dMb2dpbignJyk7CiAgICB9CiAg',
    'fSkuY2F0Y2goZnVuY3Rpb24oKXsgc2hvd0xvZ2luKCcnKTsgfSk7Cn0pKCk7Cjwvc2NyaXB0Pgo8L2JvZHk+CjwvaHRtbD4K'
  );

var
  GWebCompanion: TWebCompanionServer = nil;

{$IFDEF WINDOWS}
const
  WIN_BCRYPT_USE_SYSTEM_PREFERRED_RNG = $00000002;

function WinBCryptGenRandom(hAlgorithm: Pointer; pbBuffer: PByte; cbBuffer: LongWord;
  dwFlags: LongWord): LongInt; stdcall; external 'bcrypt.dll' name 'BCryptGenRandom';
{$ENDIF}

procedure FillSecureRandomBytes(Buf: PByte; Count: Integer);
var
  I: Integer;
  Ok: Boolean;
  Seed: QWord;
{$IFNDEF WINDOWS}
  FS: TFileStream;
{$ENDIF}
begin
  if (Buf = nil) or (Count <= 0) then Exit;
  Ok := False;
  {$IFDEF WINDOWS}
  try
    Ok := WinBCryptGenRandom(nil, Buf, LongWord(Count), WIN_BCRYPT_USE_SYSTEM_PREFERRED_RNG) = 0;
  except
    Ok := False;
  end;
  {$ELSE}
  try
    if FileExists('/dev/urandom') then
    begin
      FS := TFileStream.Create('/dev/urandom', fmOpenRead or fmShareDenyNone);
      try
        Ok := FS.Read(Buf^, Count) = Count;
      finally
        FS.Free;
      end;
    end;
  except
    Ok := False;
  end;
  {$ENDIF}
  if not Ok then
  begin
    Randomize;
    Seed := GetTickCount64 xor QWord(PtrUInt(Buf));
    for I := 0 to Count - 1 do
    begin
      Seed := (Seed * QWord(6364136223846793005)) + QWord(1442695040888963407);
      PByteArray(Buf)^[I] := Byte((Seed shr 33) xor QWord(Random(256)));
    end;
  end;
end;

function IsPrivateLanIPv4(const AIp: string): Boolean;
var
  Dot1, Dot2, B1, B2: Integer;
  S: string;
begin
  Result := False;
  S := Trim(AIp);
  Dot1 := Pos('.', S);
  if Dot1 <= 1 then Exit;
  B1 := StrToIntDef(Copy(S, 1, Dot1 - 1), -1);
  Delete(S, 1, Dot1);
  Dot2 := Pos('.', S);
  if Dot2 <= 1 then Exit;
  B2 := StrToIntDef(Copy(S, 1, Dot2 - 1), -1);
  Result :=
    (B1 = 10) or
    ((B1 = 192) and (B2 = 168)) or
    ((B1 = 172) and (B2 >= 16) and (B2 <= 31));
end;

procedure CollectLocalIPv4List(out AList: TStringArray);
const
  // Probe private RFC1918 LAN targets before public internet so VPN tunnels don't hijack the LAN IP
  PROBE_HOSTS: array[0..4] of string = (
    '192.168.1.1', '192.168.0.1', '10.0.0.1', '172.16.0.1', '8.8.8.8'
  );
var
  Sock: LongInt;
  RemoteAddr, LocalAddr: TInetSockAddr;
  AddrLen: TSockLen;
  Cand: string;
  I: Integer;

  procedure AddUniqueIP(const AIp: string);
  var
    K: Integer;
    Clean: string;
  begin
    Clean := Trim(AIp);
    if (Clean = '') or (Clean = '0.0.0.0') or (Clean = '127.0.0.1') then Exit;
    for K := 0 to High(AList) do
      if AList[K] = Clean then Exit;
    SetLength(AList, Length(AList) + 1);
    AList[High(AList)] := Clean;
  end;

{$IFDEF UNIX}
  procedure ScanLinuxPhysicalInterfaces;
  var
    IpBin, OutStr, Line, Iface, Addr, IpOnly: string;
    Proc: TProcess;
    Mem: TMemoryStream;
    Buf: array[0..2047] of Byte;
    SL, Parts: TStringList;
    N, J, SlashPos: Integer;
    StartTick: QWord;
    PublicFallback: TStringArray;
  begin
    IpBin := FindDefaultExecutablePath('ip');
    if IpBin = '' then Exit;
    SetLength(PublicFallback, 0);
    Proc := TProcess.Create(nil);
    Mem := TMemoryStream.Create;
    SL := TStringList.Create;
    Parts := TStringList.Create;
    try
      try
        Proc.Executable := IpBin;
        Proc.Parameters.Add('-o');
        Proc.Parameters.Add('-4');
        Proc.Parameters.Add('addr');
        Proc.Parameters.Add('show');
        Proc.Parameters.Add('up');
        Proc.Parameters.Add('scope');
        Proc.Parameters.Add('global');
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poUsePipes, poNoConsole];
        Proc.Execute;
        StartTick := GetTickCount64;
        while Proc.Running do
        begin
          while Proc.Output.NumBytesAvailable > 0 do
          begin
            N := Proc.Output.Read(Buf, SizeOf(Buf));
            if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
          end;
          if GetTickCount64 - StartTick > 900 then
          begin
            Proc.Terminate(1);
            Exit;
          end;
          Sleep(5);
        end;
        while Proc.Output.NumBytesAvailable > 0 do
        begin
          N := Proc.Output.Read(Buf, SizeOf(Buf));
          if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
        end;
        if (Proc.ExitStatus <> 0) or (Mem.Size <= 0) then Exit;
        SetLength(OutStr, Mem.Size);
        Mem.Position := 0;
        Mem.ReadBuffer(OutStr[1], Mem.Size);
        SL.Text := OutStr;
        Parts.Delimiter := ' ';
        Parts.StrictDelimiter := False;
        for J := 0 to SL.Count - 1 do
        begin
          Line := Trim(SL[J]);
          if Line = '' then Continue;
          Parts.DelimitedText := Line;
          if Parts.Count < 4 then Continue;
          Iface := LowerCase(Parts[1]);
          // Skip virtual, container, bridge, and VPN tunnel interfaces
          if (Iface = 'lo') or
             (Pos('docker', Iface) = 1) or (Pos('br-', Iface) = 1) or
             (Pos('virbr', Iface) = 1) or (Pos('veth', Iface) = 1) or
             (Pos('tun', Iface) = 1) or (Pos('tap', Iface) = 1) or
             (Pos('wg', Iface) = 1) or (Pos('tailscale', Iface) = 1) or
             (Pos('zt', Iface) = 1) or (Pos('cni', Iface) = 1) or
             (Pos('flannel', Iface) = 1) or (Pos('podman', Iface) = 1) or
             (Pos('utun', Iface) = 1) or (Pos('ppp', Iface) = 1) then
            Continue;
          Addr := Parts[3];
          SlashPos := Pos('/', Addr);
          if SlashPos > 1 then IpOnly := Copy(Addr, 1, SlashPos - 1) else IpOnly := Addr;
          if IsPrivateLanIPv4(IpOnly) then
            AddUniqueIP(IpOnly)
          else
          begin
            SetLength(PublicFallback, Length(PublicFallback) + 1);
            PublicFallback[High(PublicFallback)] := IpOnly;
          end;
        end;
        for J := 0 to High(PublicFallback) do
          AddUniqueIP(PublicFallback[J]);
      except
        // Fall back to UDP socket probes below
      end;
    finally
      Parts.Free;
      SL.Free;
      Mem.Free;
      Proc.Free;
    end;
  end;
{$ENDIF}

begin
  SetLength(AList, 0);
  {$IFDEF UNIX}
  ScanLinuxPhysicalInterfaces;
  {$ENDIF}
  for I := 0 to High(PROBE_HOSTS) do
  begin
    Sock := fpSocket(AF_INET, SOCK_DGRAM, 0);
    if Sock < 0 then Continue;
    try
      FillChar(RemoteAddr, SizeOf(RemoteAddr), 0);
      RemoteAddr.sin_family := AF_INET;
      RemoteAddr.sin_port := htons(53);
      RemoteAddr.sin_addr := StrToNetAddr(PROBE_HOSTS[I]);
      if fpConnect(Sock, PSockAddr(@RemoteAddr), SizeOf(RemoteAddr)) = 0 then
      begin
        FillChar(LocalAddr, SizeOf(LocalAddr), 0);
        AddrLen := SizeOf(LocalAddr);
        if fpGetSockName(Sock, PSockAddr(@LocalAddr), @AddrLen) = 0 then
        begin
          Cand := Trim(NetAddrToStr(LocalAddr.sin_addr));
          AddUniqueIP(Cand);
        end;
      end;
    finally
      CloseSocket(Sock);
    end;
  end;
end;

function DetectLocalLanIP: string;
var
  IPs: TStringArray;
  I: Integer;
begin
  Result := '127.0.0.1';
  CollectLocalIPv4List(IPs);
  for I := 0 to High(IPs) do
    if IsPrivateLanIPv4(IPs[I]) then
      Exit(IPs[I]);
  if Length(IPs) > 0 then
    Result := IPs[0];
end;

procedure WakeListeningSocket(APort: Integer);
var
  Sock: LongInt;
  Addr: TInetSockAddr;
begin
  if (APort < 1024) or (APort > 65535) then Exit;
  Sock := fpSocket(AF_INET, SOCK_STREAM, 0);
  if Sock < 0 then Exit;
  try
    FillChar(Addr, SizeOf(Addr), 0);
    Addr.sin_family := AF_INET;
    Addr.sin_port := htons(Word(APort));
    Addr.sin_addr := StrToNetAddr('127.0.0.1');
    fpConnect(Sock, PSockAddr(@Addr), SizeOf(Addr));
  finally
    CloseSocket(Sock);
  end;
end;

// ============================================================================
// Pure-Pascal ISO/IEC 18004 QR Code Generator (Versions 1..4, EC Level L, Byte Mode)
// ============================================================================

function QrGfMul(A, B: Byte): Byte;
var
  Res, AA, BB: Byte;
  I: Integer;
begin
  Res := 0;
  AA := A;
  BB := B;
  for I := 0 to 7 do
  begin
    if (BB and 1) <> 0 then
      Res := Res xor AA;
    if (AA and $80) <> 0 then
      AA := Byte((AA shl 1) xor $1D)
    else
      AA := Byte(AA shl 1);
    BB := BB shr 1;
  end;
  Result := Res;
end;

procedure QrComputeReedSolomon(const Data: array of Byte; EcCount: Integer;
  out EcBytes: array of Byte);
var
  Gen: array of Byte;
  I, J: Integer;
  Root, Factor: Byte;
begin
  SetLength(Gen, EcCount + 1);
  FillChar(Gen[0], Length(Gen), 0);
  Gen[0] := 1;
  Root := 1;
  for I := 0 to EcCount - 1 do
  begin
    for J := I + 1 downto 1 do
      Gen[J] := Gen[J] xor QrGfMul(Gen[J - 1], Root);
    Root := QrGfMul(Root, 2);
  end;

  FillChar(EcBytes[0], EcCount, 0);
  for I := 0 to High(Data) do
  begin
    Factor := Data[I] xor EcBytes[0];
    for J := 0 to EcCount - 2 do
      EcBytes[J] := EcBytes[J + 1] xor QrGfMul(Gen[J + 1], Factor);
    EcBytes[EcCount - 1] := QrGfMul(Gen[EcCount], Factor);
  end;
end;

function QrMaskBit(MaskIdx, Row, Col: Integer): Boolean;
begin
  case MaskIdx of
    0: Result := ((Row + Col) mod 2) = 0;
    1: Result := (Row mod 2) = 0;
    2: Result := (Col mod 3) = 0;
    3: Result := ((Row + Col) mod 3) = 0;
    4: Result := (((Row div 2) + (Col div 3)) mod 2) = 0;
    5: Result := (((Row * Col) mod 2) + ((Row * Col) mod 3)) = 0;
    6: Result := ((((Row * Col) mod 2) + ((Row * Col) mod 3)) mod 2) = 0;
    else Result := ((((Row + Col) mod 2) + ((Row * Col) mod 3)) mod 2) = 0;
  end;
end;

function BuildQRCodeMatrix(const AText: string; out Matrix: TQRMatrix): Boolean;
const
  // Versions 1..4 EC Level L (single block each)
  VER_SIZE: array[1..4] of Integer = (21, 25, 29, 33);
  VER_DATA_CW: array[1..4] of Integer = (19, 34, 55, 80);
  VER_EC_CW: array[1..4] of Integer = (7, 10, 15, 20);
  VER_ALIGN: array[1..4] of Integer = (0, 18, 22, 26);
var
  Ver, Sz, DataCw, EcCw, AlignPos, PayloadLen: Integer;
  Bits: array of Byte;
  BitCount, TotalDataBits, I, J, R, C, BitIdx, Col, StepDir, BestMask, BestPen, MaskIdx, Pen: Integer;
  DataBytes, EcBytes, AllBytes: array of Byte;
  BaseMod, IsFunc, CandMod: TQRBoolGrid;
  FmtBits: Word;

  procedure PushBits(Val, Count: Integer);
  var
    K: Integer;
  begin
    for K := Count - 1 downto 0 do
    begin
      if BitCount >= Length(Bits) then
        SetLength(Bits, Length(Bits) + 64);
      Bits[BitCount] := Byte((Val shr K) and 1);
      Inc(BitCount);
    end;
  end;

  procedure PlaceFinder(TopR, LeftC: Integer);
  var
    DR, DC, RR, CC: Integer;
    Dark: Boolean;
  begin
    for DR := -1 to 7 do
      for DC := -1 to 7 do
      begin
        RR := TopR + DR;
        CC := LeftC + DC;
        if (RR < 0) or (RR >= Sz) or (CC < 0) or (CC >= Sz) then Continue;
        IsFunc[RR, CC] := True;
        if (DR = -1) or (DR = 7) or (DC = -1) or (DC = 7) then
          Dark := False
        else if (DR = 0) or (DR = 6) or (DC = 0) or (DC = 6) then
          Dark := True
        else if (DR >= 2) and (DR <= 4) and (DC >= 2) and (DC <= 4) then
          Dark := True
        else
          Dark := False;
        BaseMod[RR, CC] := Dark;
      end;
  end;

  procedure PlaceAlignment(CenterR, CenterC: Integer);
  var
    DR, DC: Integer;
  begin
    for DR := -2 to 2 do
      for DC := -2 to 2 do
      begin
        IsFunc[CenterR + DR, CenterC + DC] := True;
        BaseMod[CenterR + DR, CenterC + DC] :=
          (Abs(DR) = 2) or (Abs(DC) = 2) or ((DR = 0) and (DC = 0));
      end;
  end;

  procedure WriteFormatBits(var Grid: TQRBoolGrid; Fmt: Word);
  var
    BitPos: Integer;
    V: Boolean;
  begin
    for BitPos := 0 to 14 do
    begin
      V := ((Fmt shr (14 - BitPos)) and 1) <> 0;
      // Top-left copy
      if BitPos <= 5 then
        Grid[8, BitPos] := V
      else if BitPos = 6 then
        Grid[8, 7] := V
      else if BitPos = 7 then
        Grid[8, 8] := V
      else if BitPos = 8 then
        Grid[7, 8] := V
      else
        Grid[14 - BitPos, 8] := V;

      // Split bottom-left & top-right copy
      if BitPos <= 6 then
        Grid[Sz - 1 - BitPos, 8] := V
      else
        Grid[8, Sz - 15 + BitPos] := V;
    end;
  end;

  function EvalPenalty(const Grid: TQRBoolGrid): Integer;
  var
    RR, CC, RunLen, DarkCnt, RatioDiff: Integer;
    Prev: Boolean;
  begin
    Result := 0;
    // Rule 1: horizontal runs >= 5
    for RR := 0 to Sz - 1 do
    begin
      Prev := Grid[RR, 0];
      RunLen := 1;
      for CC := 1 to Sz - 1 do
      begin
        if Grid[RR, CC] = Prev then
          Inc(RunLen)
        else
        begin
          if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
          Prev := Grid[RR, CC];
          RunLen := 1;
        end;
      end;
      if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
    end;
    // Rule 1: vertical runs >= 5
    for CC := 0 to Sz - 1 do
    begin
      Prev := Grid[0, CC];
      RunLen := 1;
      for RR := 1 to Sz - 1 do
      begin
        if Grid[RR, CC] = Prev then
          Inc(RunLen)
        else
        begin
          if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
          Prev := Grid[RR, CC];
          RunLen := 1;
        end;
      end;
      if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
    end;
    // Rule 2: 2x2 uniform blocks
    for RR := 0 to Sz - 2 do
      for CC := 0 to Sz - 2 do
        if (Grid[RR, CC] = Grid[RR, CC + 1]) and
           (Grid[RR, CC] = Grid[RR + 1, CC]) and
           (Grid[RR, CC] = Grid[RR + 1, CC + 1]) then
          Inc(Result, 3);
    // Rule 4: dark/light balance
    DarkCnt := 0;
    for RR := 0 to Sz - 1 do
      for CC := 0 to Sz - 1 do
        if Grid[RR, CC] then Inc(DarkCnt);
    RatioDiff := Abs((DarkCnt * 20 div (Sz * Sz)) - 10);
    Inc(Result, RatioDiff * 10);
  end;

begin
  Result := False;
  Matrix.Size := 0;
  SetLength(Matrix.Modules, 0, 0);

  PayloadLen := Length(AText);
  if (PayloadLen <= 0) or (PayloadLen > 78) then Exit;

  if PayloadLen <= 17 then Ver := 1
  else if PayloadLen <= 32 then Ver := 2
  else if PayloadLen <= 53 then Ver := 3
  else Ver := 4;

  Sz := VER_SIZE[Ver];
  DataCw := VER_DATA_CW[Ver];
  EcCw := VER_EC_CW[Ver];
  AlignPos := VER_ALIGN[Ver];

  // 1. Encode Byte Mode bitstream
  BitCount := 0;
  SetLength(Bits, DataCw * 8 + 16);
  PushBits($4, 4); // Mode: Byte (0100)
  PushBits(PayloadLen, 8);
  for I := 1 to PayloadLen do
    PushBits(Ord(AText[I]), 8);

  TotalDataBits := DataCw * 8;
  // Terminator (up to 4 zero bits)
  I := Min(4, TotalDataBits - BitCount);
  if I > 0 then PushBits(0, I);
  // Pad to byte boundary
  while (BitCount mod 8) <> 0 do
    PushBits(0, 1);

  SetLength(DataBytes, DataCw);
  for I := 0 to (BitCount div 8) - 1 do
  begin
    DataBytes[I] := 0;
    for J := 0 to 7 do
      DataBytes[I] := Byte((DataBytes[I] shl 1) or Bits[I * 8 + J]);
  end;
  // Pad codewords alternating $EC, $11
  I := BitCount div 8;
  J := 0;
  while I < DataCw do
  begin
    if (J mod 2) = 0 then DataBytes[I] := $EC
    else DataBytes[I] := $11;
    Inc(I);
    Inc(J);
  end;

  // 2. Reed-Solomon ECC
  SetLength(EcBytes, EcCw);
  QrComputeReedSolomon(DataBytes, EcCw, EcBytes);

  SetLength(AllBytes, DataCw + EcCw);
  for I := 0 to DataCw - 1 do AllBytes[I] := DataBytes[I];
  for I := 0 to EcCw - 1 do AllBytes[DataCw + I] := EcBytes[I];

  // 3. Function patterns
  SetLength(BaseMod, Sz, Sz);
  SetLength(IsFunc, Sz, Sz);
  for R := 0 to Sz - 1 do
    for C := 0 to Sz - 1 do
    begin
      BaseMod[R, C] := False;
      IsFunc[R, C] := False;
    end;

  PlaceFinder(0, 0);
  PlaceFinder(0, Sz - 7);
  PlaceFinder(Sz - 7, 0);

  if AlignPos > 0 then
    PlaceAlignment(AlignPos, AlignPos);

  // Timing patterns
  for I := 8 to Sz - 9 do
  begin
    IsFunc[6, I] := True;
    BaseMod[6, I] := (I mod 2) = 0;
    IsFunc[I, 6] := True;
    BaseMod[I, 6] := (I mod 2) = 0;
  end;

  // Dark module
  IsFunc[4 * Ver + 9, 8] := True;
  BaseMod[4 * Ver + 9, 8] := True;

  // Reserve format info strips
  for I := 0 to 8 do
  begin
    IsFunc[8, I] := True;
    IsFunc[I, 8] := True;
  end;
  for I := Sz - 8 to Sz - 1 do
  begin
    IsFunc[8, I] := True;
    IsFunc[I, 8] := True;
  end;

  // 4. Zigzag data placement
  BitIdx := 0;
  Col := Sz - 1;
  StepDir := -1; // start going upward
  while Col > 0 do
  begin
    if Col = 6 then Dec(Col);
    if StepDir < 0 then R := Sz - 1 else R := 0;
    while (R >= 0) and (R < Sz) do
    begin
      for J := 0 to 1 do
      begin
        C := Col - J;
        if not IsFunc[R, C] then
        begin
          if BitIdx < Length(AllBytes) * 8 then
            BaseMod[R, C] := ((AllBytes[BitIdx div 8] shr (7 - (BitIdx mod 8))) and 1) <> 0
          else
            BaseMod[R, C] := False;
          Inc(BitIdx);
        end;
      end;
      Inc(R, StepDir);
    end;
    StepDir := -StepDir;
    Dec(Col, 2);
  end;

  // 5. Evaluate masks 0..7 and select lowest penalty
  SetLength(CandMod, Sz, Sz);
  SetLength(Matrix.Modules, Sz, Sz);
  Matrix.Size := Sz;
  BestMask := 0;
  BestPen := MaxInt;

  for MaskIdx := 0 to 7 do
  begin
    for R := 0 to Sz - 1 do
      for C := 0 to Sz - 1 do
      begin
        if IsFunc[R, C] then
          CandMod[R, C] := BaseMod[R, C]
        else
          CandMod[R, C] := BaseMod[R, C] xor QrMaskBit(MaskIdx, R, C);
      end;
    FmtBits := QR_FORMAT_L[MaskIdx];
    WriteFormatBits(CandMod, FmtBits);
    Pen := EvalPenalty(CandMod);
    if Pen < BestPen then
    begin
      BestPen := Pen;
      BestMask := MaskIdx;
      for R := 0 to Sz - 1 do
        for C := 0 to Sz - 1 do
          Matrix.Modules[R, C] := CandMod[R, C];
    end;
  end;

  Result := (BestMask >= 0) and (Matrix.Size = Sz);
end;

procedure DrawQRCodeOnCanvas(ACanvas: TCanvas; const TargetRect: TRect; const Matrix: TQRMatrix);
var
  AvailW, AvailH, TotalModules, CellPx, DrawSize, OffX, OffY, R, C, X1, Y1: Integer;
begin
  if (ACanvas = nil) or (Matrix.Size <= 0) then Exit;
  AvailW := TargetRect.Right - TargetRect.Left;
  AvailH := TargetRect.Bottom - TargetRect.Top;
  if (AvailW <= 20) or (AvailH <= 20) then Exit;

  // Pure white background with >= 4-module quiet zone on all sides
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := clWhite;
  ACanvas.Pen.Style := psClear;
  ACanvas.FillRect(TargetRect);

  TotalModules := Matrix.Size + 8; // 4 quiet modules on each side
  CellPx := Min(AvailW, AvailH) div TotalModules;
  if CellPx < 2 then CellPx := 2;
  DrawSize := Matrix.Size * CellPx;
  OffX := TargetRect.Left + (AvailW - DrawSize) div 2;
  OffY := TargetRect.Top + (AvailH - DrawSize) div 2;

  ACanvas.Brush.Color := clBlack;
  for R := 0 to Matrix.Size - 1 do
    for C := 0 to Matrix.Size - 1 do
      if Matrix.Modules[R, C] then
      begin
        X1 := OffX + C * CellPx;
        Y1 := OffY + R * CellPx;
        ACanvas.FillRect(Rect(X1, Y1, X1 + CellPx, Y1 + CellPx));
      end;
end;

// ============================================================================
// Bounded HTTP Request/Response/Connection & Server (prevents pre-auth OOM,
// FPC ReadRequestContent buffer overflow, header flooding & thread exhaustion)
// ============================================================================

type
  TCompanionHTTPRequest = class(TFPHTTPConnectionRequest)
  public
    procedure LoadRawContent(var AContent: string);
    procedure FinalizeVars;
  end;

  TCompanionHTTPResponse = class(TFPHTTPConnectionResponse)
  private
    FConnSocket: TSocketStream;
  protected
    procedure DoSendHeaders(Headers: TStrings); override;
    procedure DoSendContent; override;
  public
    constructor CreateForSocket(ARequest: TFPHTTPConnectionRequest; ASocket: TSocketStream);
  end;

  TCompanionHttpServer = class;

  TCompanionHTTPConnection = class(TFPHTTPConnection)
  private
    procedure SendQuickError(AStatus: Integer; const AJsonBody: string);
  public
    procedure HandleRequest; override;
  end;

  TCompanionHttpServer = class(TFPHttpServer)
  private
    FOwnerThread: TCompanionHttpThread;
    procedure HandleAllowConnect(Sender: TObject; ASocket: LongInt; var Allow: Boolean);
  protected
    function CreateConnection(Data: TSocketStream): TFPHTTPConnection; override;
  public
    constructor CreateForThread(AThread: TCompanionHttpThread);
    procedure DispatchBoundedRequest(var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
  end;

procedure TCompanionHTTPRequest.LoadRawContent(var AContent: string);
begin
  InitContent(AContent);
end;

procedure TCompanionHTTPRequest.FinalizeVars;
begin
  InitRequestVars;
end;

constructor TCompanionHTTPResponse.CreateForSocket(ARequest: TFPHTTPConnectionRequest;
  ASocket: TSocketStream);
begin
  inherited Create(ARequest);
  FConnSocket := ASocket;
end;

procedure TCompanionHTTPResponse.DoSendHeaders(Headers: TStrings);
var
  S: string;
  I: Integer;
begin
  if not Assigned(FConnSocket) then Exit;
  S := Format('HTTP/1.1 %3d %s'#13#10, [Code, GetStatusCode(Code)]);
  for I := 0 to Headers.Count - 1 do
    S := S + Headers[I] + #13#10;
  FConnSocket.WriteBuffer(S[1], Length(S));
end;

procedure TCompanionHTTPResponse.DoSendContent;
begin
  if not Assigned(FConnSocket) then Exit;
  if Assigned(ContentStream) then
    FConnSocket.CopyFrom(ContentStream, 0)
  else
    Contents.SaveToStream(FConnSocket);
end;

procedure TCompanionHTTPConnection.SendQuickError(AStatus: Integer; const AJsonBody: string);
var
  Raw: string;
begin
  if not Assigned(Socket) then Exit;
  Raw := Format('HTTP/1.1 %3d %s'#13#10, [AStatus, GetStatusCode(AStatus)]) +
         'Content-Type: application/json; charset=utf-8'#13#10 +
         'Content-Length: ' + IntToStr(Length(AJsonBody)) + #13#10 +
         'Connection: close'#13#10 +
         'Cache-Control: no-store'#13#10 +
         #13#10 +
         AJsonBody;
  try
    Socket.WriteBuffer(Raw[1], Length(Raw));
  except
    // Ignore client disconnect while reporting error
  end;
end;

procedure TCompanionHTTPConnection.HandleRequest;
var
  Buf, StartLine, Line, PathOnly, HdrName, HdrVal, BodyStr: string;
  HeaderCount, TotalHeaderBytes, MaxAllowed, CL, Take, Rem, Got, P, QPos: Integer;
  Req: TCompanionHTTPRequest;
  Resp: TCompanionHTTPResponse;
  ReqBase: TFPHTTPConnectionRequest;
  RespBase: TFPHTTPConnectionResponse;
  LineTooLong: Boolean;

  function ReadBoundedLine(out OutLine: string; out Exceeded: Boolean): Boolean;
  var
    Chunk: array[0..4095] of AnsiChar;
    R, CrLfPos, LfPos: Integer;
    Part: string;
  begin
    OutLine := '';
    Exceeded := False;
    Result := False;
    while True do
    begin
      CrLfPos := Pos(#13#10, Buf);
      if CrLfPos > 0 then
      begin
        if CrLfPos - 1 > COMPANION_MAX_HEADER_LINE then
        begin
          Exceeded := True;
          Exit(False);
        end;
        OutLine := Copy(Buf, 1, CrLfPos - 1);
        Delete(Buf, 1, CrLfPos + 1);
        Exit(True);
      end;
      LfPos := Pos(#10, Buf);
      if LfPos > 0 then
      begin
        if LfPos - 1 > COMPANION_MAX_HEADER_LINE then
        begin
          Exceeded := True;
          Exit(False);
        end;
        OutLine := Copy(Buf, 1, LfPos - 1);
        if (Length(OutLine) > 0) and (OutLine[Length(OutLine)] = #13) then
          SetLength(OutLine, Length(OutLine) - 1);
        Delete(Buf, 1, LfPos);
        Exit(True);
      end;
      if Length(Buf) > COMPANION_MAX_HEADER_LINE then
      begin
        Exceeded := True;
        Exit(False);
      end;
      R := Socket.Read(Chunk[0], SizeOf(Chunk));
      if R <= 0 then
      begin
        if Buf <> '' then
        begin
          OutLine := Buf;
          Buf := '';
          Exit(True);
        end;
        Exit(False);
      end;
      SetString(Part, PAnsiChar(@Chunk[0]), R);
      Buf := Buf + Part;
    end;
  end;

  function ParseStartLineIntoReq(AReq: TCompanionHTTPRequest; const ALine: string): Boolean;
  var
    S, Tok, U, Pth: string;
    Sp, Qp: Integer;
  begin
    Result := False;
    S := Trim(ALine);
    if S = '' then Exit;
    Sp := Pos(' ', S);
    if Sp <= 1 then Exit;
    AReq.Method := Copy(S, 1, Sp - 1);
    Delete(S, 1, Sp);
    S := TrimLeft(S);
    Sp := Pos(' ', S);
    if Sp > 1 then
    begin
      U := Copy(S, 1, Sp - 1);
      Delete(S, 1, Sp);
      Tok := Trim(S);
    end
    else
    begin
      U := S;
      Tok := '';
    end;
    if U = '' then Exit;
    AReq.URL := U;
    Pth := U;
    Qp := Pos('?', Pth);
    if Qp > 0 then
      Pth := Copy(Pth, 1, Qp - 1);
    if (Length(Pth) > 1) and (Pth[1] <> '/') then
      Pth := '/' + Pth
    else if Pth = '/' then
      Pth := '';
    AReq.PathInfo := Pth;
    if Tok <> '' then
    begin
      if Pos('HTTP/', Tok) <> 1 then Exit;
      Delete(Tok, 1, 5);
      AReq.ProtocolVersion := Trim(Tok);
    end;
    Result := True;
  end;

begin
  try
    SetupSocket;
    Buf := '';
    if not ReadBoundedLine(StartLine, LineTooLong) then
    begin
      if LineTooLong then
        SendQuickError(414, '{"ok":false,"error":"URI too long"}');
      Exit;
    end;
    if Trim(StartLine) = '' then Exit;

    Req := TCompanionHTTPRequest.Create;
    try
      if not ParseStartLineIntoReq(Req, StartLine) then
      begin
        SendQuickError(400, '{"ok":false,"error":"Malformed request line"}');
        Exit;
      end;

      HeaderCount := 0;
      TotalHeaderBytes := Length(StartLine);
      while True do
      begin
        if not ReadBoundedLine(Line, LineTooLong) then
        begin
          if LineTooLong then
            SendQuickError(431, '{"ok":false,"error":"Header too large"}');
          Exit;
        end;
        if Line = '' then Break;
        Inc(HeaderCount);
        Inc(TotalHeaderBytes, Length(Line) + 2);
        if (HeaderCount > COMPANION_MAX_HEADER_COUNT) or (TotalHeaderBytes > COMPANION_MAX_HEADER_BYTES) then
        begin
          SendQuickError(431, '{"ok":false,"error":"Request headers too large"}');
          Exit;
        end;
        P := Pos(':', Line);
        if P > 1 then
        begin
          HdrName := Trim(Copy(Line, 1, P - 1));
          HdrVal := Trim(Copy(Line, P + 1, Length(Line)));
          if HdrName <> '' then
          begin
            Req.SetFieldByName(HdrName, HdrVal);
            // Also keep custom headers accessible across FPC 3.2.2/3.2.4
            if SameText(HdrName, 'Origin') or
               SameText(HdrName, 'Authorization') or
               SameText(HdrName, 'Cookie') or
               SameText(HdrName, 'Host') or
               SameText(HdrName, 'Sec-Fetch-Site') or
               (Pos('x-', LowerCase(HdrName)) = 1) then
              Req.SetCustomHeader(HdrName, HdrVal);
          end;
        end;
      end;

      if Socket.RemoteAddress.sa_family = AF_INET then
        Req.RemoteAddress := NetAddrToStr(Socket.RemoteAddress.sin_addr)
      else
        Req.RemoteAddress := '';
      if Assigned(Server) and (Server is TCompanionHttpServer) then
        Req.ServerPort := TCompanionHttpServer(Server).Port;

      // Enforce strict Content-Length cap BEFORE allocating any body memory
      PathOnly := Trim(Req.URI);
      QPos := Pos('?', PathOnly);
      if QPos > 0 then
        PathOnly := Copy(PathOnly, 1, QPos - 1);
      if PathOnly = '/api/upload' then
        MaxAllowed := COMPANION_MAX_UPLOAD_B64_BYTES + 4096
      else
        MaxAllowed := COMPANION_MAX_JSON_BYTES;

      CL := Req.ContentLength;
      if (CL < 0) or (CL > MaxAllowed) then
      begin
        SendQuickError(413, '{"ok":false,"error":"Payload too large"}');
        Exit;
      end;

      BodyStr := '';
      if CL > 0 then
      begin
        SetLength(BodyStr, CL);
        // Clamp buffered copy to CL to avoid FPC ReadRequestContent heap overflow
        Take := Min(Length(Buf), CL);
        if Take > 0 then
          Move(Buf[1], BodyStr[1], Take);
        Rem := CL - Take;
        P := Take + 1;
        while Rem > 0 do
        begin
          Got := Socket.Read(BodyStr[P], Rem);
          if Got <= 0 then
          begin
            SendQuickError(400, '{"ok":false,"error":"Incomplete request body"}');
            Exit;
          end;
          Inc(P, Got);
          Dec(Rem, Got);
        end;
      end;
      Req.LoadRawContent(BodyStr);
      Req.FinalizeVars;

      Resp := TCompanionHTTPResponse.CreateForSocket(Req, Socket);
      try
        ReqBase := Req;
        RespBase := Resp;
        if Assigned(Server) and (Server is TCompanionHttpServer) then
          TCompanionHttpServer(Server).DispatchBoundedRequest(ReqBase, RespBase);
        if Assigned(Resp) and (not Resp.ContentSent) then
          Resp.SendContent;
      finally
        FreeAndNil(Resp);
      end;
    finally
      FreeAndNil(Req);
    end;
  except
    on E: Exception do
      HandleRequestError(E);
  end;
end;

constructor TCompanionHttpServer.CreateForThread(AThread: TCompanionHttpThread);
begin
  inherited Create(nil);
  FOwnerThread := AThread;
  OnAllowConnect := @HandleAllowConnect;
end;

procedure TCompanionHttpServer.HandleAllowConnect(Sender: TObject; ASocket: LongInt;
  var Allow: Boolean);
begin
  if ASocket < 0 then ;
  if Assigned(FOwnerThread) and FOwnerThread.Terminated then
  begin
    Allow := False;
    Active := False;
    Exit;
  end;
  if Assigned(FOwnerThread) then
    FOwnerThread.SignalReady(True);
  // Cap concurrent active connections to prevent thread-exhaustion DoS
  if ConnectionCount >= COMPANION_MAX_CONCURRENT_CONNS then
    Allow := False;
end;

function TCompanionHttpServer.CreateConnection(Data: TSocketStream): TFPHTTPConnection;
begin
  // Prevent speculative/stalled mobile sockets from hanging worker threads on Linux/Windows
  if Assigned(Data) then
    Data.IOTimeout := 4000;
  Result := TCompanionHTTPConnection.Create(Self, Data);
end;

procedure TCompanionHttpServer.DispatchBoundedRequest(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
begin
  if Active and ((not Assigned(FOwnerThread)) or (not FOwnerThread.Terminated)) then
    HandleRequest(ARequest, AResponse);
end;

// ============================================================================
// TCompanionHttpThread
// ============================================================================

constructor TCompanionHttpThread.Create(AOwner: TWebCompanionServer; APort: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FOwner := AOwner;
  FPort := APort;
  FStateLock := TCriticalSection.Create;
  FReadyEvent := TEvent.Create(nil, True, False, '');
  FBoundOk := False;
  FStartFailed := False;
  FStartError := '';
end;

destructor TCompanionHttpThread.Destroy;
begin
  FreeAndNil(FReadyEvent);
  FreeAndNil(FStateLock);
  inherited Destroy;
end;

procedure TCompanionHttpThread.SignalReady(ASuccess: Boolean; const AErr: string = '');
begin
  FStateLock.Enter;
  try
    if FBoundOk or FStartFailed then Exit;
    if ASuccess then
      FBoundOk := True
    else
    begin
      FStartFailed := True;
      FStartError := AErr;
    end;
  finally
    FStateLock.Leave;
  end;
  if Assigned(FReadyEvent) then
    FReadyEvent.SetEvent;
end;

function TCompanionHttpThread.WaitReady(ATimeoutMs: Cardinal; out ABoundOk, AFailed: Boolean;
  out AErr: string): Boolean;
begin
  if Assigned(FReadyEvent) then
    FReadyEvent.WaitFor(ATimeoutMs);
  FStateLock.Enter;
  try
    ABoundOk := FBoundOk;
    AFailed := FStartFailed;
    AErr := FStartError;
    Result := FBoundOk or FStartFailed;
  finally
    FStateLock.Leave;
  end;
end;

procedure TCompanionHttpThread.HandleRequest(Sender: TObject;
  var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
begin
  if Assigned(FOwner) then
  begin
    try
      FOwner.DispatchHttpRequest(ARequest, AResponse);
    except
      on E: Exception do
      begin
        LogDiag('ERROR', 'Web Companion request error: ' + E.Message);
        AResponse.Code := 500;
        AResponse.ContentType := 'application/json; charset=utf-8';
        AResponse.Content := '{"ok":false,"error":"Internal error"}';
      end;
    end;
  end;
end;

procedure TCompanionHttpThread.HandleAcceptIdle(Sender: TObject);
begin
  // Reaching OnAcceptIdle proves Bind() + Listen() succeeded
  SignalReady(True);
  if Terminated and (Sender is TCompanionHttpServer) then
    TCompanionHttpServer(Sender).Active := False;
end;

procedure TCompanionHttpThread.RequestShutdown;
begin
  // Never mutate FServer.Active across threads (avoids UAF race with FreeServerSocket).
  // Terminate + WakeListeningSocket makes the worker thread stop FServer cleanly itself.
  Terminate;
  WakeListeningSocket(FPort);
end;

procedure TCompanionHttpThread.Execute;
var
  Srv: TCompanionHttpServer;
begin
  Srv := nil;
  try
    try
      Srv := TCompanionHttpServer.CreateForThread(Self);
      Srv.Port := Word(FPort);
      // Threaded=True prevents mobile browser speculative/parallel TCP sockets from blocking the accept loop.
      // LookupHostNames=False prevents slow reverse-DNS PTR timeouts on Linux LANs.
      Srv.Threaded := True;
      Srv.LookupHostNames := False;
      Srv.AcceptIdleTimeout := 80;
      Srv.QueueSize := 32;
      Srv.OnAcceptIdle := @HandleAcceptIdle;
      Srv.OnRequest := @HandleRequest;
      if not Terminated then
        Srv.Active := True;
    except
      on E: Exception do
      begin
        if not Terminated then
        begin
          SignalReady(False, E.Message);
          LogDiag('ERROR', 'Web Companion HTTP server error on port ' + IntToStr(FPort) + ': ' + E.Message);
        end;
      end;
    end;
  finally
    FreeAndNil(Srv);
    // Ensure main thread WaitReady never stalls if thread exits unexpectedly
    if not FBoundOk then
      SignalReady(False, 'HTTP server stopped before binding');
  end;
end;

// ============================================================================
// Pure-Pascal SHA-256 (FIPS 180-4) for deterministic permanent AuthKey derivation
// ============================================================================

{$PUSH}
{$Q-}
{$R-}
function ComputeSha256Hex(const AInput: string): string;
const
  K: array[0..63] of LongWord = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2
  );
var
  MsgLen, TotalLen, BlockOff, I: Integer;
  BitLen: QWord;
  Buf: array of Byte;
  H: array[0..7] of LongWord;
  W: array[0..63] of LongWord;
  A, B, C, D, E, F, G, Hv, S0, S1, Ch, Maj, Temp1, Temp2: LongWord;

  function RotR32(X: LongWord; N: Byte): LongWord; inline;
  begin
    Result := (X shr N) or (X shl (32 - N));
  end;

begin
  MsgLen := Length(AInput);
  BitLen := QWord(MsgLen) * 8;
  TotalLen := MsgLen + 1 + 8;
  if (TotalLen mod 64) <> 0 then
    TotalLen := TotalLen + (64 - (TotalLen mod 64));

  SetLength(Buf, TotalLen);
  FillChar(Buf[0], TotalLen, 0);
  if MsgLen > 0 then
    Move(AInput[1], Buf[0], MsgLen);
  Buf[MsgLen] := $80;
  for I := 0 to 7 do
    Buf[TotalLen - 1 - I] := Byte((BitLen shr (I * 8)) and $FF);

  H[0] := $6a09e667;
  H[1] := $bb67ae85;
  H[2] := $3c6ef372;
  H[3] := $a54ff53a;
  H[4] := $510e527f;
  H[5] := $9b05688c;
  H[6] := $1f83d9ab;
  H[7] := $5be0cd19;

  BlockOff := 0;
  while BlockOff < TotalLen do
  begin
    for I := 0 to 15 do
      W[I] := (LongWord(Buf[BlockOff + I * 4]) shl 24) or
              (LongWord(Buf[BlockOff + I * 4 + 1]) shl 16) or
              (LongWord(Buf[BlockOff + I * 4 + 2]) shl 8) or
              LongWord(Buf[BlockOff + I * 4 + 3]);
    for I := 16 to 63 do
    begin
      S0 := RotR32(W[I - 15], 7) xor RotR32(W[I - 15], 18) xor (W[I - 15] shr 3);
      S1 := RotR32(W[I - 2], 17) xor RotR32(W[I - 2], 19) xor (W[I - 2] shr 10);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;

    A := H[0]; B := H[1]; C := H[2]; D := H[3];
    E := H[4]; F := H[5]; G := H[6]; Hv := H[7];

    for I := 0 to 63 do
    begin
      S1 := RotR32(E, 6) xor RotR32(E, 11) xor RotR32(E, 25);
      Ch := (E and F) xor ((not E) and G);
      Temp1 := Hv + S1 + Ch + K[I] + W[I];
      S0 := RotR32(A, 2) xor RotR32(A, 13) xor RotR32(A, 22);
      Maj := (A and B) xor (A and C) xor (B and C);
      Temp2 := S0 + Maj;

      Hv := G;
      G := F;
      F := E;
      E := D + Temp1;
      D := C;
      C := B;
      B := A;
      A := Temp1 + Temp2;
    end;

    H[0] := H[0] + A;
    H[1] := H[1] + B;
    H[2] := H[2] + C;
    H[3] := H[3] + D;
    H[4] := H[4] + E;
    H[5] := H[5] + F;
    H[6] := H[6] + G;
    H[7] := H[7] + Hv;
    Inc(BlockOff, 64);
  end;

  Result := '';
  for I := 0 to 7 do
    Result := Result + LowerCase(IntToHex(H[I], 8));
end;
{$POP}

function ComputePasswordKey(const APass: string): string;
begin
  Result := ComputeSha256Hex('PlayOnTV-Companion-v3:' + APass);
end;

// ============================================================================
// TWebCompanionServer
// ============================================================================

constructor TWebCompanionServer.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FThread := nil;
  FRunning := False;
  FPort := 8765;
  FLanIP := '127.0.0.1';
  SetLength(FLocalIPs, 0);
  FLastLanRefreshTick := 0;
  FPassword := '';
  SetLength(FSessionHashes, 0);
  FLastError := '';
  FStateCoreJson := '{"ok":true,"tabs":[],"activeTabIndex":0,"activeApp":""';
  FCachedVol := 50;
  FCachedMuted := False;
  FLastAudioQueryTick := 0;
  FLastClientTick := 0;
  FEmbeddedHtmlCache := '';
  SetLength(FQueue, 0);
  SetLength(FFailBuckets, 0);
end;

destructor TWebCompanionServer.Destroy;
begin
  StopServer;
  FLock.Free;
  inherited Destroy;
end;

function TWebCompanionServer.GetIsRunning: Boolean;
begin
  FLock.Enter;
  try
    Result := FRunning and Assigned(FThread) and (not FThread.Finished);
    if FRunning and (not Result) then
      FRunning := False;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetPassword: string;
begin
  FLock.Enter;
  try
    Result := FPassword;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetLanIP: string;
begin
  FLock.Enter;
  try
    Result := FLanIP;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetSessionsFilePath: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'companion_sessions.dat';
end;

procedure TWebCompanionServer.LoadPersistedSessionsLocked;
var
  Path, ExpectedHdr, Line: string;
  SL: TStringList;
  I: Integer;
begin
  SetLength(FSessionHashes, 0);
  if FPassword = '' then Exit;
  Path := GetSessionsFilePath;
  if not FileExists(Path) then Exit;
  ExpectedHdr := 'pw:' + ComputePasswordKey(FPassword);
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(Path);
      if (SL.Count = 0) or (not ConstantTimeEquals(Trim(SL[0]), ExpectedHdr)) then
        Exit;
      for I := 1 to SL.Count - 1 do
      begin
        Line := LowerCase(Trim(SL[I]));
        if (Length(Line) = 64) and (Length(FSessionHashes) < COMPANION_MAX_SESSIONS) then
        begin
          SetLength(FSessionHashes, Length(FSessionHashes) + 1);
          FSessionHashes[High(FSessionHashes)] := Line;
        end;
      end;
    except
      SetLength(FSessionHashes, 0);
    end;
  finally
    SL.Free;
  end;
end;

procedure TWebCompanionServer.SavePersistedSessionsLocked;
var
  Path, TmpPath: string;
  SL: TStringList;
  I: Integer;
begin
  if FPassword = '' then Exit;
  Path := GetSessionsFilePath;
  TmpPath := Path + '.tmp';
  SL := TStringList.Create;
  try
    try
      ForceDirectories(ExcludeTrailingPathDelimiter(ExtractFileDir(Path)));
      SL.Add('pw:' + ComputePasswordKey(FPassword));
      for I := 0 to High(FSessionHashes) do
        if Length(FSessionHashes[I]) = 64 then
          SL.Add(FSessionHashes[I]);
      SL.SaveToFile(TmpPath);
      {$IFDEF UNIX}
      fpChmod(TmpPath, &600);
      {$ENDIF}
      if FileExists(Path) then SysUtils.DeleteFile(Path);
      if RenameFile(TmpPath, Path) then
      begin
        {$IFDEF UNIX}
        fpChmod(Path, &600);
        {$ENDIF}
      end;
    except
      if FileExists(TmpPath) then SysUtils.DeleteFile(TmpPath);
    end;
  finally
    SL.Free;
  end;
end;

function TWebCompanionServer.IssueSessionToken: string;
var
  TokHash: string;
  I: Integer;
begin
  Result := GenerateRandomHex(32);
  TokHash := ComputeSha256Hex(Result);
  FLock.Enter;
  try
    if Length(FSessionHashes) >= COMPANION_MAX_SESSIONS then
    begin
      for I := 0 to High(FSessionHashes) - 1 do
        FSessionHashes[I] := FSessionHashes[I + 1];
      FSessionHashes[High(FSessionHashes)] := TokHash;
    end
    else
    begin
      SetLength(FSessionHashes, Length(FSessionHashes) + 1);
      FSessionHashes[High(FSessionHashes)] := TokHash;
    end;
    SavePersistedSessionsLocked;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RevokeSessionToken(const AToken: string);
var
  TokHash: string;
  I, J: Integer;
  Found: Boolean;
begin
  if Trim(AToken) = '' then Exit;
  TokHash := ComputeSha256Hex(Trim(AToken));
  FLock.Enter;
  try
    Found := False;
    for I := High(FSessionHashes) downto 0 do
    begin
      if ConstantTimeEquals(FSessionHashes[I], TokHash) then
      begin
        for J := I to High(FSessionHashes) - 1 do
          FSessionHashes[J] := FSessionHashes[J + 1];
        SetLength(FSessionHashes, Length(FSessionHashes) - 1);
        Found := True;
      end;
    end;
    if Found then
      SavePersistedSessionsLocked;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.TouchClientActivity;
begin
  FLock.Enter;
  try
    FLastClientTick := GetTickCount64;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.HasRecentClient(AWindowMs: QWord = 12000): Boolean;
var
  LastTick, NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    LastTick := FLastClientTick;
  finally
    FLock.Leave;
  end;
  Result := (LastTick <> 0) and (NowTick >= LastTick) and ((NowTick - LastTick) <= AWindowMs);
end;

procedure TWebCompanionServer.UpdateCachedAudio(AVolPct: Integer; AMuted: Boolean;
  AInvalidate: Boolean = False);
begin
  FLock.Enter;
  try
    if AInvalidate then
      FLastAudioQueryTick := 0
    else
    begin
      FCachedVol := EnsureRange(AVolPct, 0, 100);
      FCachedMuted := AMuted;
      FLastAudioQueryTick := GetTickCount64;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RefreshLanIP;
var
  IPs: TStringArray;
  BestIP: string;
  I: Integer;
begin
  CollectLocalIPv4List(IPs);
  BestIP := '127.0.0.1';
  for I := 0 to High(IPs) do
    if IsPrivateLanIPv4(IPs[I]) then
    begin
      BestIP := IPs[I];
      Break;
    end;
  if (BestIP = '127.0.0.1') and (Length(IPs) > 0) then
    BestIP := IPs[0];

  FLock.Enter;
  try
    FLanIP := BestIP;
    SetLength(FLocalIPs, Length(IPs));
    for I := 0 to High(IPs) do
      FLocalIPs[I] := IPs[I];
    FLastLanRefreshTick := GetTickCount64;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GenerateRandomPassword: string;
const
  // 32 unambiguous uppercase letters & digits (no 0/O/1/I confusion on a living-room TV)
  ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
var
  B: array[0..5] of Byte;
  I: Integer;
begin
  FillSecureRandomBytes(@B[0], 6);
  Result := '';
  for I := 0 to 5 do
    Result := Result + ALPHABET[(B[I] and 31) + 1];
end;

function TWebCompanionServer.GenerateRandomHex(ByteCount: Integer): string;
var
  Buf: array of Byte;
  I: Integer;
begin
  Result := '';
  if ByteCount <= 0 then Exit;
  SetLength(Buf, ByteCount);
  FillSecureRandomBytes(@Buf[0], ByteCount);
  for I := 0 to ByteCount - 1 do
    Result := Result + LowerCase(IntToHex(Buf[I], 2));
end;

function TWebCompanionServer.ConstantTimeEquals(const A, B: string): Boolean;
var
  MaxLen, I: Integer;
  Diff: Byte;
  CA, CB: Byte;
begin
  Diff := 0;
  if Length(A) <> Length(B) then
    Diff := 1;
  MaxLen := Max(Length(A), Length(B));
  for I := 1 to MaxLen do
  begin
    if I <= Length(A) then CA := Ord(A[I]) else CA := 0;
    if I <= Length(B) then CB := Ord(B[I]) else CB := 0;
    Diff := Diff or (CA xor CB);
  end;
  Result := (Diff = 0) and (Length(A) > 0);
end;

function TWebCompanionServer.ReadRequestHeader(ARequest: TFPHTTPConnectionRequest;
  const AName: string): string;
var
  I, SepPos: Integer;
  Line, KeyStr: string;
begin
  Result := '';
  if (ARequest = nil) or (AName = '') then Exit;
  Result := Trim(ARequest.GetCustomHeader(AName));
  if Result <> '' then Exit;
  if Assigned(ARequest.CustomHeaders) then
  begin
    for I := 0 to ARequest.CustomHeaders.Count - 1 do
    begin
      Line := ARequest.CustomHeaders[I];
      SepPos := Pos(':', Line);
      if SepPos <= 0 then
        SepPos := Pos('=', Line);
      if SepPos > 1 then
      begin
        KeyStr := Trim(Copy(Line, 1, SepPos - 1));
        if SameText(KeyStr, AName) then
          Exit(Trim(Copy(Line, SepPos + 1, Length(Line))));
      end;
    end;
  end;
end;

function TWebCompanionServer.ReadRequestCookie(ARequest: TFPHTTPConnectionRequest;
  const ACookieName: string): string;
var
  Raw, Pair, KeyStr, ValStr: string;
  SemiPos, EqPos: Integer;
begin
  Result := '';
  if (ARequest = nil) or (ACookieName = '') then Exit;
  if Assigned(ARequest.CookieFields) then
  begin
    Result := Trim(ARequest.CookieFields.Values[ACookieName]);
    if Result <> '' then Exit;
  end;
  Raw := Trim(ARequest.Cookie);
  if Raw = '' then
    Raw := ReadRequestHeader(ARequest, 'Cookie');
  while Raw <> '' do
  begin
    SemiPos := Pos(';', Raw);
    if SemiPos > 0 then
    begin
      Pair := Trim(Copy(Raw, 1, SemiPos - 1));
      Delete(Raw, 1, SemiPos);
      Raw := Trim(Raw);
    end
    else
    begin
      Pair := Trim(Raw);
      Raw := '';
    end;
    EqPos := Pos('=', Pair);
    if EqPos > 1 then
    begin
      KeyStr := Trim(Copy(Pair, 1, EqPos - 1));
      ValStr := Trim(Copy(Pair, EqPos + 1, Length(Pair)));
      if SameText(KeyStr, ACookieName) then
        Exit(ValStr);
    end;
  end;
end;

function TWebCompanionServer.ExtractBearerToken(ARequest: TFPHTTPConnectionRequest): string;
var
  AuthHdr: string;
begin
  Result := '';
  if ARequest = nil then Exit;
  AuthHdr := Trim(ARequest.Authorization);
  if AuthHdr = '' then
    AuthHdr := ReadRequestHeader(ARequest, 'Authorization');
  if (Length(AuthHdr) > 7) and SameText(Copy(AuthHdr, 1, 7), 'Bearer ') then
    Result := Trim(Copy(AuthHdr, 8, Length(AuthHdr)));
end;

function TWebCompanionServer.IsHostAndOriginAllowed(ARequest: TFPHTTPConnectionRequest;
  const APath: string): Boolean;
var
  HostHdr, OriginHdr, StripOrigin, SecFetchSite, PortSuffix, CurLanIP: string;
  SlashPos, I, CurPort: Integer;
  HostOk: Boolean;
  LocalIPsCopy: TStringArray;

  function MatchesAllowedHost(const Candidate: string): Boolean;
  var
    K: Integer;
  begin
    Result :=
      (Candidate = '127.0.0.1' + PortSuffix) or
      (Candidate = 'localhost' + PortSuffix) or
      (Candidate = LowerCase(CurLanIP) + PortSuffix);
    if Result then Exit;
    for K := 0 to High(LocalIPsCopy) do
      if Candidate = LowerCase(LocalIPsCopy[K]) + PortSuffix then
        Exit(True);
  end;

begin
  Result := False;
  if ARequest = nil then Exit;

  // Reject cross-site fetch metadata on API endpoints
  if Pos('/api/', APath) = 1 then
  begin
    SecFetchSite := LowerCase(Trim(ReadRequestHeader(ARequest, 'Sec-Fetch-Site')));
    if SecFetchSite = 'cross-site' then
      Exit(False);
  end;

  HostHdr := LowerCase(Trim(ARequest.Host));
  if HostHdr = '' then
    HostHdr := LowerCase(Trim(ReadRequestHeader(ARequest, 'Host')));
  if HostHdr = '' then
    Exit(False);

  FLock.Enter;
  try
    CurPort := FPort;
    CurLanIP := FLanIP;
    SetLength(LocalIPsCopy, Length(FLocalIPs));
    for I := 0 to High(FLocalIPs) do
      LocalIPsCopy[I] := FLocalIPs[I];
  finally
    FLock.Leave;
  end;
  PortSuffix := ':' + IntToStr(CurPort);

  HostOk := MatchesAllowedHost(HostHdr);
  // If DHCP/Wi-Fi came up after boot, refresh local IPs once before rejecting an IPv4 Host header
  if not HostOk then
  begin
    RefreshLanIP;
    FLock.Enter;
    try
      CurLanIP := FLanIP;
      SetLength(LocalIPsCopy, Length(FLocalIPs));
      for I := 0 to High(FLocalIPs) do
        LocalIPsCopy[I] := FLocalIPs[I];
    finally
      FLock.Leave;
    end;
    HostOk := MatchesAllowedHost(HostHdr);
  end;

  // Blocks DNS rebinding attacks (e.g. Host: evil.com:8765)
  if not HostOk then
    Exit(False);

  OriginHdr := ReadRequestHeader(ARequest, 'Origin');
  if OriginHdr = '' then
    Exit(True);

  StripOrigin := LowerCase(OriginHdr);
  if Pos('http://', StripOrigin) = 1 then
    Delete(StripOrigin, 1, 7)
  else if Pos('https://', StripOrigin) = 1 then
    Delete(StripOrigin, 1, 8)
  else
    Exit(False);

  SlashPos := Pos('/', StripOrigin);
  if SlashPos > 0 then
    StripOrigin := Copy(StripOrigin, 1, SlashPos - 1);

  Result := (StripOrigin = HostHdr);
end;

function TWebCompanionServer.IsRateLimited(const ClientIP: string): Boolean;
var
  I: Integer;
  NowTick: QWord;
begin
  Result := False;
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
    begin
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        if (NowTick - FFailBuckets[I].WindowStartTick) >= COMPANION_RATE_WINDOW_MS then
        begin
          FFailBuckets[I].FailCount := 0;
          FFailBuckets[I].WindowStartTick := NowTick;
          Exit(False);
        end;
        Exit(FFailBuckets[I].FailCount >= COMPANION_MAX_FAILS);
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RecordAuthFailure(const ClientIP: string);
var
  I, OldestIdx: Integer;
  NowTick, OldestTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
    begin
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        if (NowTick - FFailBuckets[I].WindowStartTick) >= COMPANION_RATE_WINDOW_MS then
        begin
          FFailBuckets[I].FailCount := 1;
          FFailBuckets[I].WindowStartTick := NowTick;
        end
        else
          Inc(FFailBuckets[I].FailCount);
        Exit;
      end;
    end;
    if Length(FFailBuckets) < 32 then
    begin
      SetLength(FFailBuckets, Length(FFailBuckets) + 1);
      FFailBuckets[High(FFailBuckets)].ClientIP := ClientIP;
      FFailBuckets[High(FFailBuckets)].FailCount := 1;
      FFailBuckets[High(FFailBuckets)].WindowStartTick := NowTick;
    end
    else
    begin
      OldestIdx := 0;
      OldestTick := FFailBuckets[0].WindowStartTick;
      for I := 1 to High(FFailBuckets) do
        if FFailBuckets[I].WindowStartTick < OldestTick then
        begin
          OldestTick := FFailBuckets[I].WindowStartTick;
          OldestIdx := I;
        end;
      FFailBuckets[OldestIdx].ClientIP := ClientIP;
      FFailBuckets[OldestIdx].FailCount := 1;
      FFailBuckets[OldestIdx].WindowStartTick := NowTick;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.ClearAuthFailures(const ClientIP: string);
var
  I: Integer;
begin
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        FFailBuckets[I].FailCount := 0;
        Exit;
      end;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.ValidateAuth(ARequest: TFPHTTPConnectionRequest;
  const BodyAuth: string; out PresentedToken: string): Boolean;
var
  Cand: string;
  Matched: Boolean;

  function CheckTokenHash(const ATok: string): Boolean;
  var
    K: Integer;
    H: string;
  begin
    Result := False;
    if Length(ATok) < 32 then Exit;
    H := ComputeSha256Hex(ATok);
    FLock.Enter;
    try
      // Scan all entries without early-exit to avoid timing side channels
      Matched := False;
      for K := 0 to High(FSessionHashes) do
        if ConstantTimeEquals(FSessionHashes[K], H) then
          Matched := True;
      Result := Matched;
    finally
      FLock.Leave;
    end;
  end;

begin
  Result := False;
  PresentedToken := '';

  // Never accept cleartext passwords here — passwords are only verified via rate-limited POST /api/auth.
  // Primary: HttpOnly SameSite=Strict cookie; fallback: Bearer / X-Companion-Auth / _auth session token.
  Cand := ReadRequestCookie(ARequest, 'playontv_auth');
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  Cand := ExtractBearerToken(ARequest);
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  Cand := ReadRequestHeader(ARequest, 'X-Companion-Auth');
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  if BodyAuth <> '' then
  begin
    PresentedToken := BodyAuth;
    if CheckTokenHash(BodyAuth) then Exit(True);
  end;
end;

procedure TWebCompanionServer.EnqueueCommand(const Cmd: TCompanionCmd);
begin
  FLock.Enter;
  try
    if Length(FQueue) >= COMPANION_MAX_QUEUE then Exit;
    SetLength(FQueue, Length(FQueue) + 1);
    FQueue[High(FQueue)] := Cmd;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.DequeueCommand(out Cmd: TCompanionCmd): Boolean;
var
  I: Integer;
begin
  Result := False;
  Cmd := Default(TCompanionCmd);
  FLock.Enter;
  try
    if Length(FQueue) = 0 then Exit;
    Cmd := FQueue[0];
    for I := 0 to High(FQueue) - 1 do
      FQueue[I] := FQueue[I + 1];
    SetLength(FQueue, Length(FQueue) - 1);
    Result := True;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.UpdateStateSnapshot(const AJson: string);
var
  Trimmed: string;
begin
  Trimmed := Trim(AJson);
  if Length(Trimmed) < 2 then Exit;
  if Trimmed[Length(Trimmed)] = '}' then
    Delete(Trimmed, Length(Trimmed), 1);
  FLock.Enter;
  try
    FStateCoreJson := Trimmed;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.BuildStateResponseJson: string;
var
  CoreJson: string;
  NeedAudio: Boolean;
  Vol: Integer;
  Muted: Boolean;
  NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    CoreJson := FStateCoreJson;
    Vol := FCachedVol;
    Muted := FCachedMuted;
    NeedAudio := (FLastAudioQueryTick = 0) or ((NowTick - FLastAudioQueryTick) >= 1500);
  finally
    FLock.Leave;
  end;

  // Refresh master volume/mute on the HTTP worker thread so the LCL main UI thread never blocks
  if NeedAudio then
  begin
    if QueryMasterVolumeFast(Vol, Muted) then
    begin
      FLock.Enter;
      try
        FCachedVol := Vol;
        FCachedMuted := Muted;
        FLastAudioQueryTick := GetTickCount64;
      finally
        FLock.Leave;
      end;
    end
    else
    begin
      FLock.Enter;
      try
        FLastAudioQueryTick := GetTickCount64;
      finally
        FLock.Leave;
      end;
    end;
  end;

  Result := CoreJson + ',"volume":' + IntToStr(Vol) +
    ',"muted":' + LowerCase(BoolToStr(Muted, True)) + '}';
end;

function TWebCompanionServer.GetEmbeddedCompanionHtml: string;
var
  I, TotalLen, PosIdx, ChunkLen: Integer;
  B64: string;
begin
  FLock.Enter;
  try
    if FEmbeddedHtmlCache <> '' then
      Exit(FEmbeddedHtmlCache);
  finally
    FLock.Leave;
  end;

  TotalLen := 0;
  for I := 0 to High(EMBEDDED_COMPANION_B64) do
    Inc(TotalLen, Length(EMBEDDED_COMPANION_B64[I]));
  SetLength(B64, TotalLen);
  PosIdx := 1;
  for I := 0 to High(EMBEDDED_COMPANION_B64) do
  begin
    ChunkLen := Length(EMBEDDED_COMPANION_B64[I]);
    if ChunkLen > 0 then
    begin
      Move(EMBEDDED_COMPANION_B64[I][1], B64[PosIdx], ChunkLen);
      Inc(PosIdx, ChunkLen);
    end;
  end;

  try
    Result := DecodeStringBase64(B64, False);
  except
    Result := FALLBACK_COMPANION_HTML;
  end;
  if Result = '' then
    Result := FALLBACK_COMPANION_HTML;

  FLock.Enter;
  try
    FEmbeddedHtmlCache := Result;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.LoadCompanionHtml: string;
var
  HtmlPath: string;
  FS: TFileStream;
begin
  Result := '';
  HtmlPath := ResolveAssetPath('assets/companion/index.html');
  if (HtmlPath <> '') and FileExists(HtmlPath) then
  begin
    try
      FS := TFileStream.Create(HtmlPath, fmOpenRead or fmShareDenyNone);
      try
        if (FS.Size > 0) and (FS.Size <= 512 * 1024) then
        begin
          SetLength(Result, LongInt(FS.Size));
          FS.ReadBuffer(Result[1], LongInt(FS.Size));
          // Ignore outdated on-disk index.html files from older builds so client/server auth stays in sync
          if Pos('PLAYONTV-COMPANION-PROTO:5', Result) = 0 then
            Result := '';
        end;
      finally
        FS.Free;
      end;
    except
      Result := '';
    end;
  end;
  if Result = '' then
    Result := GetEmbeddedCompanionHtml;
end;

function TWebCompanionServer.SaveUploadedImage(const TargetKind, RawB64: string;
  out RelPath, ErrMsg: string): Boolean;
var
  Decoded: string;
  SubDir, Ext, FullDir, SafeName, FullPath: string;
  FS: TFileStream;
begin
  Result := False;
  RelPath := '';
  ErrMsg := 'Invalid upload';

  if (Length(RawB64) < 16) or (Length(RawB64) > COMPANION_MAX_UPLOAD_B64_BYTES) then
  begin
    ErrMsg := 'Image exceeds size limit (max 6 MB)';
    Exit;
  end;

  try
    Decoded := DecodeStringBase64(RawB64, False);
  except
    ErrMsg := 'Invalid base64 payload';
    Exit;
  end;

  if (Length(Decoded) < 12) or (Length(Decoded) > COMPANION_MAX_UPLOAD_RAW_BYTES) then
  begin
    ErrMsg := 'Decoded image exceeds size limit';
    Exit;
  end;

  // Strict magic-byte signature validation (PNG, JPEG, BMP, WEBP only; blocks SVG/HTML/scripts)
  Ext := '';
  if (Ord(Decoded[1]) = $89) and (Ord(Decoded[2]) = $50) and
     (Ord(Decoded[3]) = $4E) and (Ord(Decoded[4]) = $47) and
     (Ord(Decoded[5]) = $0D) and (Ord(Decoded[6]) = $0A) and
     (Ord(Decoded[7]) = $1A) and (Ord(Decoded[8]) = $0A) then
    Ext := '.png'
  else if (Ord(Decoded[1]) = $FF) and (Ord(Decoded[2]) = $D8) and (Ord(Decoded[3]) = $FF) then
    Ext := '.jpg'
  else if (Ord(Decoded[1]) = $42) and (Ord(Decoded[2]) = $4D) then
    Ext := '.bmp'
  else if (Copy(Decoded, 1, 4) = 'RIFF') and (Copy(Decoded, 9, 4) = 'WEBP') then
    Ext := '.webp';

  if Ext = '' then
  begin
    ErrMsg := 'Unsupported image format (PNG, JPEG, WEBP, BMP only)';
    Exit;
  end;

  if LowerCase(Trim(TargetKind)) = 'wallpaper' then
    SubDir := 'wallpapers'
  else
    SubDir := 'covers';

  FullDir := GetUserDataDir + 'assets' + PathDelim + SubDir + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(FullDir));

  // Server-generated safe filename (never incorporates client-supplied paths)
  SafeName := 'companion_' + IntToStr(GetTickCount64) + '_' + GenerateRandomHex(4) + Ext;
  FullPath := FullDir + SafeName;
  try
    FS := TFileStream.Create(FullPath, fmCreate);
    try
      FS.WriteBuffer(Decoded[1], Length(Decoded));
    finally
      FS.Free;
    end;
    RelPath := 'assets/' + SubDir + '/' + SafeName;
    ErrMsg := '';
    Result := True;
  except
    on E: Exception do
    begin
      ErrMsg := 'Failed to save image';
      LogDiag('ERROR', 'Companion image save failed: ' + E.Message);
    end;
  end;
end;

procedure TWebCompanionServer.DispatchHttpRequest(ARequest: TFPHTTPConnectionRequest;
  AResponse: TFPHTTPConnectionResponse);
var
  Method, Path, ClientIP, BodyStr, PassTry, CurPass, NewTok, PresTok, RelImg, ErrMsg, Txt, NormUrl: string;
  BodyAuth: string;
  Parsed: TJSONData;
  Obj: TJSONObject;
  Cmd: TCompanionCmd;
  QPos, I: Integer;
  MaxBody: Integer;

  procedure SendJson(StatusCode: Integer; const JsonText: string);
  begin
    AResponse.Code := StatusCode;
    AResponse.ContentType := 'application/json; charset=utf-8';
    AResponse.Content := JsonText;
  end;

  procedure SetAuthCookieHeader(const AToken: string; AExpireNow: Boolean);
  begin
    if AExpireNow then
      AResponse.SetCustomHeader('Set-Cookie',
        'playontv_auth=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict')
    else
      AResponse.SetCustomHeader('Set-Cookie',
        'playontv_auth=' + AToken + '; Path=/; Max-Age=315360000; HttpOnly; SameSite=Strict');
  end;

  function ParseBodyObject(out OutObj: TJSONObject): Boolean;
  begin
    Result := False;
    OutObj := nil;
    if Trim(BodyStr) = '' then Exit;
    try
      Parsed := GetJSON(BodyStr);
      if Parsed is TJSONObject then
      begin
        OutObj := TJSONObject(Parsed);
        Result := True;
      end
      else
        Parsed.Free;
    except
      Result := False;
    end;
  end;

begin
  AResponse.SetCustomHeader('Connection', 'close');
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.SetCustomHeader('X-Content-Type-Options', 'nosniff');
  AResponse.SetCustomHeader('X-Frame-Options', 'DENY');
  AResponse.SetCustomHeader('Referrer-Policy', 'no-referrer');

  Method := UpperCase(Trim(ARequest.Method));
  Path := Trim(ARequest.URI);
  QPos := Pos('?', Path);
  if QPos > 0 then
    Path := Copy(Path, 1, QPos - 1);
  if Path = '' then Path := '/';

  ClientIP := Trim(ARequest.RemoteAddress);
  if ClientIP = '' then ClientIP := 'unknown';

  // Avoid spurious 401 logs when mobile browsers request /favicon.ico
  if (Method = 'GET') and (Path = '/favicon.ico') then
  begin
    AResponse.Code := 204;
    AResponse.Content := '';
    Exit;
  end;

  // Strictly validate Host & Origin headers (blocks DNS rebinding and cross-site LAN attacks)
  if not IsHostAndOriginAllowed(ARequest, Path) then
  begin
    SendJson(403, '{"ok":false,"error":"Origin not allowed"}');
    Exit;
  end;

  // Serve single-file responsive Companion Web App on GET / or /index.html
  if (Method = 'GET') and ((Path = '/') or (Path = '/index.html')) then
  begin
    AResponse.SetCustomHeader('Content-Security-Policy',
      'default-src ''self''; script-src ''unsafe-inline''; style-src ''unsafe-inline''; ' +
      'img-src ''self'' data: blob:; connect-src ''self''; frame-ancestors ''none''; base-uri ''none''; form-action ''none''');
    AResponse.Code := 200;
    AResponse.ContentType := 'text/html; charset=utf-8';
    AResponse.Content := LoadCompanionHtml;
    Exit;
  end;

  // Secondary payload size cap (primary check already ran before body allocation)
  if Path = '/api/upload' then
    MaxBody := COMPANION_MAX_UPLOAD_B64_BYTES + 4096
  else
    MaxBody := COMPANION_MAX_JSON_BYTES;

  BodyStr := ARequest.Content;
  if Length(BodyStr) > MaxBody then
  begin
    SendJson(413, '{"ok":false,"error":"Payload too large"}');
    Exit;
  end;

  // GET /api/info — recognizes trusted devices via HttpOnly SameSite=Strict session cookie
  // without ever exposing the session token to JavaScript
  if (Method = 'GET') and (Path = '/api/info') then
  begin
    if IsRateLimited(ClientIP) then
    begin
      SendJson(429, '{"ok":false,"error":"Too many attempts"}');
      Exit;
    end;
    if ValidateAuth(ARequest, '', PresTok) then
    begin
      TouchClientActivity;
      SendJson(200, '{"ok":true,"authenticated":true,"version":"' + APP_VERSION + '"}');
    end
    else
    begin
      if PresTok <> '' then
        SetAuthCookieHeader('', True);
      SendJson(200, '{"ok":true,"authenticated":false,"version":"' + APP_VERSION + '"}');
    end;
    Exit;
  end;

  // POST /api/auth — the ONLY endpoint that verifies the Companion password (strictly rate-limited)
  if (Method = 'POST') and (Path = '/api/auth') then
  begin
    if IsRateLimited(ClientIP) then
    begin
      SendJson(429, '{"ok":false,"error":"Too many attempts"}');
      Exit;
    end;
    if not ParseBodyObject(Obj) then
    begin
      SendJson(400, '{"ok":false,"error":"Invalid JSON"}');
      Exit;
    end;
    try
      try
        PassTry := Trim(Obj.Get('password', ''));
      except
        SendJson(400, '{"ok":false,"error":"Invalid password format"}');
        Exit;
      end;
    finally
      Obj.Free;
    end;
    FLock.Enter;
    try
      CurPass := FPassword;
    finally
      FLock.Leave;
    end;
    if (PassTry <> '') and ConstantTimeEquals(PassTry, CurPass) then
    begin
      ClearAuthFailures(ClientIP);
      NewTok := IssueSessionToken;
      SetAuthCookieHeader(NewTok, False);
      TouchClientActivity;
      SendJson(200, '{"ok":true}');
    end
    else
    begin
      RecordAuthFailure(ClientIP);
      SendJson(401, '{"ok":false,"error":"Invalid password"}');
    end;
    Exit;
  end;

  // Enforce rate limiting on all protected API endpoints as well
  if IsRateLimited(ClientIP) then
  begin
    SendJson(429, '{"ok":false,"error":"Too many attempts"}');
    Exit;
  end;

  // Parse JSON body up front for POST endpoints
  Obj := nil;
  BodyAuth := '';
  if (Method = 'POST') and (Trim(BodyStr) <> '') then
  begin
    if ParseBodyObject(Obj) then
    begin
      try
        BodyAuth := Trim(Obj.Get('_auth', ''));
      except
        BodyAuth := '';
      end;
    end;
  end;

  try
    // All remaining /api/* endpoints strictly require a valid issued session token (never cleartext password)
    if not ValidateAuth(ARequest, BodyAuth, PresTok) then
    begin
      RecordAuthFailure(ClientIP);
      SendJson(401, '{"ok":false,"error":"Unauthorized"}');
      Exit;
    end;

    TouchClientActivity;

    // POST /api/logout — revokes this device's session token server-side and clears its cookie
    if (Method = 'POST') and (Path = '/api/logout') then
    begin
      RevokeSessionToken(PresTok);
      SetAuthCookieHeader('', True);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // GET or POST /api/state — merges fresh volume/mute on this HTTP worker thread
    if ((Method = 'GET') or (Method = 'POST')) and (Path = '/api/state') then
    begin
      SendJson(200, BuildStateResponseJson);
      Exit;
    end;

    if Method <> 'POST' then
    begin
      SendJson(405, '{"ok":false,"error":"Method not allowed"}');
      Exit;
    end;

    if Obj = nil then
    begin
      SendJson(400, '{"ok":false,"error":"Invalid JSON"}');
      Exit;
    end;

    try
      Cmd := Default(TCompanionCmd);

    // POST /api/type
    if Path = '/api/type' then
    begin
      if Trim(Obj.Get('specialKey', '')) <> '' then
      begin
        Cmd.Kind := ccSpecialKey;
        Cmd.StrVal1 := LowerCase(Trim(Obj.Get('specialKey', '')));
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      Txt := Obj.Get('text', '');
      if Length(Txt) > 2048 then
        Txt := Copy(Txt, 1, 2048);
      // Strip embedded NUL bytes
      for I := Length(Txt) downto 1 do
        if Txt[I] = #0 then Delete(Txt, I, 1);
      Cmd.Kind := ccTypeText;
      Cmd.TextVal := Txt;
      Cmd.BoolVal := Obj.Get('sendEnter', False);
      Cmd.BoolVal2 := Obj.Get('masked', False);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/nav
    if Path = '/api/nav' then
    begin
      Cmd.Kind := ccNav;
      Cmd.StrVal1 := Trim(Obj.Get('action', ''));
      if Cmd.StrVal1 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Missing action"}');
        Exit;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/mouse
    if Path = '/api/mouse' then
    begin
      Txt := LowerCase(Trim(Obj.Get('action', '')));
      if Txt = 'move' then
      begin
        Cmd.Kind := ccMouseMove;
        Cmd.IntVal1 := EnsureRange(Obj.Get('dx', 0), -400, 400);
        Cmd.IntVal2 := EnsureRange(Obj.Get('dy', 0), -400, 400);
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end
      else if Txt = 'click' then
      begin
        Cmd.Kind := ccMouseClick;
        Cmd.StrVal1 := LowerCase(Trim(Obj.Get('button', 'left')));
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end
      else if Txt = 'wheel' then
      begin
        Cmd.Kind := ccMouseWheel;
        Cmd.IntVal1 := EnsureRange(Obj.Get('delta', 0), -20, 20);
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      SendJson(400, '{"ok":false,"error":"Invalid mouse action"}');
      Exit;
    end;

    // POST /api/volume
    if Path = '/api/volume' then
    begin
      if Obj.Get('toggleMute', False) then
      begin
        Cmd.Kind := ccMuteToggle;
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      Cmd.Kind := ccVolume;
      Cmd.IntVal1 := EnsureRange(Obj.Get('percent', 50), 0, 100);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/power
    if Path = '/api/power' then
    begin
      Txt := LowerCase(Trim(Obj.Get('action', '')));
      if (Txt <> 'suspend') and (Txt <> 'reboot') and (Txt <> 'shutdown') then
      begin
        SendJson(400, '{"ok":false,"error":"Invalid power action"}');
        Exit;
      end;
      Cmd.Kind := ccPower;
      Cmd.StrVal1 := Txt;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile
    if Path = '/api/editor/tile' then
    begin
      Cmd.Kind := ccEditorTileSave;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal1 := Trim(Obj.Get('itemId', ''));
      Cmd.StrVal2 := Trim(Copy(Obj.Get('title', ''), 1, 80));
      Cmd.StrVal3 := Trim(Copy(Obj.Get('subtitle', ''), 1, 120));
      Cmd.StrVal4 := NormalizeTileSize(Obj.Get('tileSize', '1x1'));
      Cmd.StrVal5 := Trim(Copy(Obj.Get('accentColor', '#38bdf8'), 1, 16));
      Cmd.TextVal := Trim(Copy(Obj.Get('pwaUrl', ''), 1, 512));
      Cmd.BoolVal := Obj.Get('pwaIsolatedProfile', True);
      if Cmd.StrVal2 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Title required"}');
        Exit;
      end;
      // Validate and sanitize URL strictly when creating a new PWA tile or supplying a URL
      if (Cmd.StrVal1 = '') or (Cmd.TextVal <> '') then
      begin
        if (Pos('http://', LowerCase(Cmd.TextVal)) <> 1) and
           (Pos('https://', LowerCase(Cmd.TextVal)) <> 1) then
        begin
          SendJson(400, '{"ok":false,"error":"URL must start with http:// or https://"}');
          Exit;
        end;
        NormUrl := NormalizePwaUrl(Cmd.TextVal);
        if NormUrl = '' then
        begin
          SendJson(400, '{"ok":false,"error":"Invalid PWA URL"}');
          Exit;
        end;
        Cmd.TextVal := NormUrl;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile-delete
    if Path = '/api/editor/tile-delete' then
    begin
      Cmd.Kind := ccEditorTileDelete;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal1 := Trim(Obj.Get('itemId', ''));
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile-move
    if Path = '/api/editor/tile-move' then
    begin
      Cmd.Kind := ccEditorTileMove;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.IntVal2 := Obj.Get('fromIndex', 0);
      Cmd.IntVal3 := Obj.Get('toIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab
    if Path = '/api/editor/tab' then
    begin
      Cmd.Kind := ccEditorTabSave;
      Cmd.StrVal1 := LowerCase(Trim(Obj.Get('mode', 'add')));
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal2 := Trim(Copy(Obj.Get('label', ''), 1, 60));
      if Cmd.StrVal2 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Label required"}');
        Exit;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab-delete
    if Path = '/api/editor/tab-delete' then
    begin
      Cmd.Kind := ccEditorTabDelete;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab-move
    if Path = '/api/editor/tab-move' then
    begin
      Cmd.Kind := ccEditorTabMove;
      Cmd.IntVal1 := Obj.Get('fromIndex', 0);
      Cmd.IntVal2 := Obj.Get('toIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/upload
    if Path = '/api/upload' then
    begin
      Txt := LowerCase(Trim(Obj.Get('target', 'cover')));
      if (Txt <> 'wallpaper') and (Txt <> 'cover') then
      begin
        SendJson(400, '{"ok":false,"error":"Invalid upload target"}');
        Exit;
      end;
      if not SaveUploadedImage(Txt, Obj.Get('dataBase64', ''), RelImg, ErrMsg) then
      begin
        SendJson(400, '{"ok":false,"error":"' + StringReplace(ErrMsg, '"', '', [rfReplaceAll]) + '"}');
        Exit;
      end;
      Cmd.Kind := ccUploadImage;
      Cmd.StrVal1 := Txt;
      Cmd.StrVal2 := RelImg;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal3 := Trim(Obj.Get('itemId', ''));
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true,"path":"' + RelImg + '"}');
      Exit;
    end;

    SendJson(404, '{"ok":false,"error":"Not found"}');
    except
      SendJson(400, '{"ok":false,"error":"Invalid request parameters"}');
    end;
  finally
    Obj.Free;
  end;
end;

function TWebCompanionServer.StartServer(APort: Integer; const APassword: string = ''): Boolean;
var
  CleanPass, StartErr: string;
  BoundOk, StartFail: Boolean;
begin
  Result := False;
  if (APort < 1024) or (APort > 65535) then
    APort := 8765;

  CleanPass := Trim(APassword);
  if CleanPass <> '' then
    SetPassword(CleanPass)
  else if GetPassword = '' then
    SetPassword('');

  if GetIsRunning and (FPort = APort) then
  begin
    if GetLanIP = '127.0.0.1' then
      RefreshLanIP;
    Exit(True);
  end;

  StopServer;

  FLastError := '';
  FLock.Enter;
  try
    FPort := APort;
  finally
    FLock.Leave;
  end;
  RefreshLanIP;

  FThread := TCompanionHttpThread.Create(Self, APort);
  FThread.Start;

  // Deterministic startup synchronization via TEvent (no fixed 120ms sleep race)
  BoundOk := False;
  StartFail := False;
  StartErr := '';
  FThread.WaitReady(1500, BoundOk, StartFail, StartErr);

  if StartFail or (not BoundOk) or FThread.Finished then
  begin
    FLastError := StartErr;
    if FLastError = '' then
      FLastError := 'Could not bind TCP port ' + IntToStr(APort);
    FThread.RequestShutdown;
    FThread.WaitFor;
    FreeAndNil(FThread);
    FLock.Enter;
    try
      FRunning := False;
    finally
      FLock.Leave;
    end;
    Exit(False);
  end;

  FLock.Enter;
  try
    FRunning := True;
  finally
    FLock.Leave;
  end;
  LogDiag('INFO', 'Web Companion listening on ' + ServerURL);
  Result := True;
end;

procedure TWebCompanionServer.StopServer;
var
  WasRunning: Boolean;
begin
  if Assigned(FThread) then
  begin
    try
      FThread.RequestShutdown;
      FThread.WaitFor;
    except
      // Ignore shutdown race
    end;
    FreeAndNil(FThread);
  end;
  FLock.Enter;
  try
    WasRunning := FRunning;
    FRunning := False;
    SetLength(FQueue, 0);
  finally
    FLock.Leave;
  end;
  if WasRunning then
    LogDiag('INFO', 'Web Companion server stopped');
end;

function TWebCompanionServer.RestartServer(APort: Integer; const APassword: string = ''): Boolean;
begin
  StopServer;
  Result := StartServer(APort, APassword);
end;

procedure TWebCompanionServer.SetPassword(const APassword: string);
var
  CleanPass: string;
  WasEmpty, Changed: Boolean;
begin
  CleanPass := Trim(APassword);
  if CleanPass = '' then
    CleanPass := GenerateRandomPassword;
  FLock.Enter;
  try
    WasEmpty := (FPassword = '');
    Changed := (FPassword <> CleanPass);
    FPassword := CleanPass;
    if WasEmpty then
      LoadPersistedSessionsLocked
    else if Changed then
    begin
      // Password changed: immediately revoke all existing paired sessions
      SetLength(FSessionHashes, 0);
      SavePersistedSessionsLocked;
    end;
    SetLength(FFailBuckets, 0);
  finally
    FLock.Leave;
  end;
  if Changed then
    LogDiag('INFO', 'Web Companion password updated');
end;

function TWebCompanionServer.ServerURL: string;
var
  CurIP: string;
  CurPort: Integer;
  NeedRefresh: Boolean;
  NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    CurIP := FLanIP;
    CurPort := FPort;
    NeedRefresh := (CurIP = '127.0.0.1') and
      ((FLastLanRefreshTick = 0) or ((NowTick - FLastLanRefreshTick) >= 3000));
  finally
    FLock.Leave;
  end;
  if NeedRefresh then
  begin
    RefreshLanIP;
    CurIP := GetLanIP;
  end;
  Result := 'http://' + CurIP + ':' + IntToStr(CurPort);
end;

function WebCompanion: TWebCompanionServer;
begin
  if GWebCompanion = nil then
    GWebCompanion := TWebCompanionServer.Create;
  Result := GWebCompanion;
end;

// ============================================================================
// 10-Foot QR Code & Password Overlay Dialog
// ============================================================================

type
  TCompanionQRDialog = class(TForm)
  private
    FAccentColor: TColor;
    FExternalMode: Boolean;
    FQRMatrix: TQRMatrix;
    FHasQR: Boolean;
    FPasswordChanged: Boolean;
    FFocusedBtn: Integer; // 0 = Change Password, 1 = Close
    FBtnChangePassRect: TRect;
    FBtnCloseRect: TRect;
    FInput: TInputManager;
    procedure RebuildQR;
    procedure EditPassword;
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure OnShowDlg(Sender: TObject);
    procedure OnKeyDownDlg(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnMouseDownDlg(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
      X, Y: Integer);
    procedure OnPaintDlg(Sender: TObject);
  public
    constructor CreateDialog(AOwner: TComponent; const AAccentHex: string; AExternalMode: Boolean);
    destructor Destroy; override;
    property PasswordChanged: Boolean read FPasswordChanged;
  end;

constructor TCompanionQRDialog.CreateDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean);
begin
  inherited CreateNew(AOwner);
  FAccentColor := HexToColorDef(AAccentHex, RGBToColor(56, 189, 248));
  FExternalMode := AExternalMode;
  FPasswordChanged := False;
  FFocusedBtn := 1; // Default focus on Close for easy single-click exit

  DoubleBuffered := True;
  Color := RGBToColor(11, 14, 22);
  KeyPreview := True;
  Caption := 'PlayOnTV Companion';
  Width := 860;
  Height := 490;
  ConfigureModalOverlayForm(Self, AOwner);
  if FExternalMode then
  begin
    PopupMode := pmAuto;
    PopupParent := nil;
    Position := poScreenCenter;
  end;

  RebuildQR;

  OnShow := @OnShowDlg;
  OnPaint := @OnPaintDlg;
  OnKeyDown := @OnKeyDownDlg;
  OnMouseDown := @OnMouseDownDlg;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
end;

destructor TCompanionQRDialog.Destroy;
begin
  FreeAndNil(FInput);
  inherited Destroy;
end;

procedure TCompanionQRDialog.OnShowDlg(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  if FExternalMode then
    ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption);
end;

procedure TCompanionQRDialog.RebuildQR;
begin
  WebCompanion.RefreshLanIP;
  FHasQR := BuildQRCodeMatrix(WebCompanion.ServerURL, FQRMatrix);
end;

procedure TCompanionQRDialog.EditPassword;
var
  NewPass, TitleStr: string;
begin
  NewPass := WebCompanion.Password;
  TitleStr := I18n.T('companion.changePassword');
  if (TitleStr = '') or (TitleStr = 'companion.changePassword') then
    TitleStr := 'Change Password';
  if Assigned(FInput) then FInput.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, TitleStr, NewPass) then
    begin
      NewPass := Trim(NewPass);
      if NewPass <> '' then
      begin
        WebCompanion.SetPassword(NewPass);
        FPasswordChanged := True;
        PlayUiSound(uskSelect);
      end;
    end;
  finally
    ActivateModalOverlayForm(Self);
    if Assigned(FInput) then FInput.PausePolling(False);
    Invalidate;
  end;
end;

procedure TCompanionQRDialog.HandleNav(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naLeft, naUp:
      begin
        FFocusedBtn := 0;
        PlayUiSound(uskNav);
        Invalidate;
      end;
    naRight, naDown:
      begin
        FFocusedBtn := 1;
        PlayUiSound(uskNav);
        Invalidate;
      end;
    naConfirm:
      begin
        if FFocusedBtn = 0 then
          EditPassword
        else
        begin
          PlayUiSound(uskBack);
          ModalResult := mrOk;
        end;
      end;
    naBack, naQuickPanel:
      begin
        PlayUiSound(uskBack);
        ModalResult := mrCancel;
      end;
  end;
end;

procedure TCompanionQRDialog.OnKeyDownDlg(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_TAB then
  begin
    FFocusedBtn := 1 - FFocusedBtn;
    PlayUiSound(uskNav);
    Invalidate;
    Key := 0;
    Exit;
  end;
  if Assigned(FInput) then
    FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TCompanionQRDialog.OnMouseDownDlg(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
begin
  if Button <> mbLeft then Exit;
  P := Point(X, Y);
  if PtInRect(FBtnChangePassRect, P) then
  begin
    FFocusedBtn := 0;
    EditPassword;
  end
  else if PtInRect(FBtnCloseRect, P) then
  begin
    FFocusedBtn := 1;
    PlayUiSound(uskBack);
    ModalResult := mrOk;
  end;
end;

procedure TCompanionQRDialog.OnPaintDlg(Sender: TObject);
var
  C: TCanvas;
  QrBox, RightRect, PassBox: TRect;
  UrlStr, PassStr, NoteStr, TitleStr, SubStr, ChangePassLbl, CloseLbl, PassLbl: string;
  BtnY, BtnW, BtnH, PassFontSz: Integer;

  procedure DrawBtn(const aRect: TRect; const aText: string; aIsFocused, aIsPrimary: Boolean);
  var
    TW, TH: Integer;
  begin
    C.Brush.Style := bsSolid;
    if aIsFocused then
      C.Brush.Color := FAccentColor
    else if aIsPrimary then
      C.Brush.Color := RGBToColor(32, 42, 62)
    else
      C.Brush.Color := RGBToColor(24, 30, 44);
    C.Pen.Style := psSolid;
    if aIsFocused then
    begin
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
    end
    else
    begin
      C.Pen.Color := RGBToColor(64, 78, 104);
      C.Pen.Width := 1;
    end;
    C.RoundRect(aRect.Left, aRect.Top, aRect.Right, aRect.Bottom, 12, 12);

    C.Font.Name := 'Sans';
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if aIsFocused then
      C.Font.Color := RGBToColor(10, 15, 24)
    else
      C.Font.Color := RGBToColor(240, 244, 250);
    C.Brush.Style := bsClear;
    TW := C.TextWidth(aText);
    TH := C.TextHeight(aText);
    C.TextOut(aRect.Left + (aRect.Right - aRect.Left - TW) div 2,
      aRect.Top + (aRect.Bottom - aRect.Top - TH) div 2, aText);
  end;

begin
  C := Canvas;
  // Dark card background + subtle accent border
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(14, 18, 28);
  C.Pen.Style := psSolid;
  C.Pen.Color := FAccentColor;
  C.Pen.Width := 2;
  C.RoundRect(2, 2, ClientWidth - 2, ClientHeight - 2, 18, 18);

  TitleStr := I18n.T('companion.qrTitle');
  if (TitleStr = '') or (TitleStr = 'companion.qrTitle') then
    TitleStr := 'LAN Companion Web';
  SubStr := I18n.T('companion.qrSubtitle');
  if (SubStr = '') or (SubStr = 'companion.qrSubtitle') then
    SubStr := 'Scan from your smartphone or open on a PC on the same Wi-Fi network';

  C.Brush.Style := bsClear;
  C.Font.Name := 'Sans';
  C.Font.Size := 20;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(32, 24, TitleStr);

  C.Font.Size := 11;
  C.Font.Style := [];
  C.Font.Color := RGBToColor(168, 182, 206);
  C.TextOut(32, 60, SubStr);

  // Left: crisp white QR Code box
  QrBox := Rect(32, 98, 360, 426);
  if FHasQR then
    DrawQRCodeOnCanvas(C, QrBox, FQRMatrix)
  else
  begin
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGBToColor(26, 32, 46);
    C.FillRect(QrBox);
  end;

  // Right: URL, Password card, permanent-trust note, action buttons
  RightRect := Rect(392, 98, ClientWidth - 32, ClientHeight - 32);

  C.Brush.Style := bsClear;
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 4, I18n.T('companion.addressLabel'));

  UrlStr := WebCompanion.ServerURL;
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(22, 28, 42);
  C.Pen.Style := psSolid;
  C.Pen.Color := RGBToColor(52, 64, 88);
  C.Pen.Width := 1;
  C.RoundRect(RightRect.Left, RightRect.Top + 28, RightRect.Right, RightRect.Top + 76, 10, 10);

  C.Brush.Style := bsClear;
  C.Font.Size := 15;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(240, 246, 255);
  C.TextOut(RightRect.Left + 14, RightRect.Top + 40, UrlStr);

  // Persistent Password card
  PassLbl := I18n.T('companion.passwordLabel');
  if (PassLbl = '') or (PassLbl = 'companion.passwordLabel') then PassLbl := 'PASSWORD';
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 96, PassLbl);

  PassBox := Rect(RightRect.Left, RightRect.Top + 120, RightRect.Right, RightRect.Top + 224);
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(20, 26, 40);
  C.Pen.Style := psSolid;
  C.Pen.Color := FAccentColor;
  C.Pen.Width := 2;
  C.RoundRect(PassBox.Left, PassBox.Top, PassBox.Right, PassBox.Bottom, 14, 14);

  PassStr := WebCompanion.Password;
  if Length(PassStr) <= 8 then PassFontSz := 30
  else if Length(PassStr) <= 14 then PassFontSz := 22
  else PassFontSz := 16;

  C.Brush.Style := bsClear;
  C.Font.Size := PassFontSz;
  C.Font.Style := [fsBold];
  C.Font.Color := FAccentColor;
  C.TextOut(
    PassBox.Left + (PassBox.Right - PassBox.Left - C.TextWidth(PassStr)) div 2,
    PassBox.Top + (PassBox.Bottom - PassBox.Top - C.TextHeight(PassStr)) div 2,
    PassStr
  );

  // Permanent-trust info line
  NoteStr := I18n.T('companion.trustedNote');
  if (NoteStr = '') or (NoteStr = 'companion.trustedNote') then
    NoteStr := 'Devices with this password stay trusted permanently';
  C.Font.Size := 11;
  C.Font.Style := [];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 240, NoteStr);

  // Action buttons
  BtnW := ((RightRect.Right - RightRect.Left) - 16) div 2;
  BtnH := 52;
  BtnY := RightRect.Bottom - BtnH;
  FBtnChangePassRect := Rect(RightRect.Left, BtnY, RightRect.Left + BtnW, BtnY + BtnH);
  FBtnCloseRect := Rect(RightRect.Left + BtnW + 16, BtnY, RightRect.Right, BtnY + BtnH);

  ChangePassLbl := I18n.T('companion.changePassword');
  if (ChangePassLbl = '') or (ChangePassLbl = 'companion.changePassword') then
    ChangePassLbl := 'Change Password';
  CloseLbl := I18n.T('update.btnClose');
  if (CloseLbl = '') or (CloseLbl = 'update.btnClose') then CloseLbl := 'Close';

  DrawBtn(FBtnChangePassRect, ChangePassLbl, FFocusedBtn = 0, True);
  DrawBtn(FBtnCloseRect, CloseLbl, FFocusedBtn = 1, False);
end;

function ShowCompanionQRDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean): Boolean;
var
  Dlg: TCompanionQRDialog;
begin
  Result := False;
  if not WebCompanion.IsRunning then Exit;
  Dlg := TCompanionQRDialog.CreateDialog(AOwner, AAccentHex, AExternalMode);
  try
    if AExternalMode then
      Dlg.ShowModal
    else
      ShowModalOverOwner(AOwner, Dlg);
    Result := Dlg.PasswordChanged;
  finally
    Dlg.Free;
  end;
end;

finalization
  FreeAndNil(GWebCompanion);

end.
