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
  EMBEDDED_COMPANION_B64: array[0..499] of string = (
    'PCFET0NUWVBFIGh0bWw+CjwhLS0gUExBWU9OVFYtQ09NUEFOSU9OLVBST1RPOjYgLS0+CjxodG1sIGxhbmc9ImVuIj4KPGhlYWQ+CjxtZXRhIGNoYXJzZXQ9',
    'IlVURi04Ij4KPG1ldGEgbmFtZT0idmlld3BvcnQiIGNvbnRlbnQ9IndpZHRoPWRldmljZS13aWR0aCxpbml0aWFsLXNjYWxlPTEsbWF4aW11bS1zY2FsZT0x',
    'LHVzZXItc2NhbGFibGU9bm8sdmlld3BvcnQtZml0PWNvdmVyIj4KPG1ldGEgbmFtZT0idGhlbWUtY29sb3IiIGNvbnRlbnQ9IiMwYjBkMTQiPgo8bWV0YSBu',
    'YW1lPSJtb2JpbGUtd2ViLWFwcC1jYXBhYmxlIiBjb250ZW50PSJ5ZXMiPgo8bWV0YSBuYW1lPSJhcHBsZS1tb2JpbGUtd2ViLWFwcC1jYXBhYmxlIiBjb250',
    'ZW50PSJ5ZXMiPgo8bWV0YSBuYW1lPSJhcHBsZS1tb2JpbGUtd2ViLWFwcC1zdGF0dXMtYmFyLXN0eWxlIiBjb250ZW50PSJibGFjay10cmFuc2x1Y2VudCI+',
    'CjxtZXRhIG5hbWU9ImFwcGxlLW1vYmlsZS13ZWItYXBwLXRpdGxlIiBjb250ZW50PSJQbGF5T25UViI+CjxsaW5rIHJlbD0iaWNvbiIgdHlwZT0iaW1hZ2Uv',
    'cG5nIiBzaXplcz0iMjU2eDI1NiIgaHJlZj0iL2ljb24ucG5nIj4KPGxpbmsgcmVsPSJpY29uIiB0eXBlPSJpbWFnZS9zdmcreG1sIiBocmVmPSIvaWNvbi5z',
    'dmciPgo8bGluayByZWw9InNob3J0Y3V0IGljb24iIGhyZWY9Ii9mYXZpY29uLmljbyI+CjxsaW5rIHJlbD0iYXBwbGUtdG91Y2gtaWNvbiIgc2l6ZXM9IjI1',
    'NngyNTYiIGhyZWY9Ii9hcHBsZS10b3VjaC1pY29uLnBuZyI+CjxsaW5rIHJlbD0ibWFuaWZlc3QiIGhyZWY9Ii9tYW5pZmVzdC5qc29uIj4KPHRpdGxlPlBs',
    'YXlPblRWIENvbXBhbmlvbjwvdGl0bGU+CjxzdHlsZT4KOnJvb3R7CiAgLS1iZzojMGIwZDE0Oy0tYmcyOiMxNDE4MjQ7LS1iZzM6IzFkMjIzMzstLWJvcmRl',
    'cjpyZ2JhKDI1NSwyNTUsMjU1LC4xKTsKICAtLXR4dDojZjRmNGY4Oy0tbXV0ZWQ6Izk0YTNiODstLWFjYzojMzhiZGY4Oy0tYWNjMjojMDI4NGM3OwogIC0t',
    'b2s6IzIyYzU1ZTstLXdhcm46I2Y1OWUwYjstLWVycjojZWY0NDQ0Oy0tcjoxNHB4Owp9Cip7Ym94LXNpemluZzpib3JkZXItYm94Oy13ZWJraXQtdGFwLWhp',
    'Z2hsaWdodC1jb2xvcjp0cmFuc3BhcmVudDt9Cmh0bWwsYm9keXttYXJnaW46MDtwYWRkaW5nOjA7YmFja2dyb3VuZDp2YXIoLS1iZyk7Y29sb3I6dmFyKC0t',
    'dHh0KTtmb250LWZhbWlseTotYXBwbGUtc3lzdGVtLEJsaW5rTWFjU3lzdGVtRm9udCwiU2Vnb2UgVUkiLFJvYm90byxzYW5zLXNlcmlmO21pbi1oZWlnaHQ6',
    'MTAwJTtvdmVyc2Nyb2xsLWJlaGF2aW9yOm5vbmU7fQpidXR0b24saW5wdXQsdGV4dGFyZWEsc2VsZWN0e2ZvbnQ6aW5oZXJpdDtjb2xvcjppbmhlcml0O30K',
    'YnV0dG9ue2N1cnNvcjpwb2ludGVyO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtiYWNrZ3JvdW5kOnZhcigtLWJnMyk7Ym9yZGVyLXJhZGl1czox',
    'MnB4O3BhZGRpbmc6MTJweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt0cmFuc2l0aW9uOnRyYW5zZm9ybSAuMDhzLGJhY2tncm91bmQgLjE1cyxib3JkZXItY29s',
    'b3IgLjE1czt9CmJ1dHRvbjphY3RpdmV7dHJhbnNmb3JtOnNjYWxlKC45Nyk7fQpidXR0b24ucHJpbWFyeXtiYWNrZ3JvdW5kOnZhcigtLWFjYyk7Y29sb3I6',
    'IzA2MTMxZjtib3JkZXItY29sb3I6dHJhbnNwYXJlbnQ7fQpidXR0b24uZGFuZ2Vye2JhY2tncm91bmQ6cmdiYSgyMzksNjgsNjgsLjE2KTtjb2xvcjojZmNh',
    'NWE1O2JvcmRlci1jb2xvcjpyZ2JhKDIzOSw2OCw2OCwuMzgpO30KYnV0dG9uLm9re2JhY2tncm91bmQ6cmdiYSgzNCwxOTcsOTQsLjE4KTtjb2xvcjojODZl',
    'ZmFjO2JvcmRlci1jb2xvcjpyZ2JhKDM0LDE5Nyw5NCwuNCk7fQpidXR0b24uZ2hvc3R7YmFja2dyb3VuZDp0cmFuc3BhcmVudDtib3JkZXItY29sb3I6dmFy',
    'KC0tYm9yZGVyKTtjb2xvcjp2YXIoLS1tdXRlZCk7fQpidXR0b24uc217cGFkZGluZzo4cHggMTBweDtmb250LXNpemU6MTNweDtib3JkZXItcmFkaXVzOjEw',
    'cHg7fQpidXR0b246ZGlzYWJsZWR7b3BhY2l0eTouNDU7Y3Vyc29yOm5vdC1hbGxvd2VkO30KaW5wdXQsdGV4dGFyZWEsc2VsZWN0e3dpZHRoOjEwMCU7YmFj',
    'a2dyb3VuZDojMGYxMjFjO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGluZzoxMnB4IDE0cHg7b3V0bGlu',
    'ZTpub25lO2ZvbnQtc2l6ZToxNXB4O30KaW5wdXQ6Zm9jdXMsdGV4dGFyZWE6Zm9jdXMsc2VsZWN0OmZvY3Vze2JvcmRlci1jb2xvcjp2YXIoLS1hY2MpO30K',
    'LmhpZGRlbntkaXNwbGF5Om5vbmUhaW1wb3J0YW50O30KLndyYXB7bWF4LXdpZHRoOjY4MHB4O21hcmdpbjowIGF1dG87cGFkZGluZzoxNHB4IDE0cHggOTJw',
    'eDt9CmhlYWRlcntkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDoxMHB4O3BhZGRpbmc6',
    'MTJweCAxNnB4O2JhY2tncm91bmQ6cmdiYSgyMCwyNCwzNiwuOTIpO2JvcmRlci1ib3R0b206MXB4IHNvbGlkIHZhcigtLWJvcmRlcik7cG9zaXRpb246c3Rp',
    'Y2t5O3RvcDowO3otaW5kZXg6MjA7YmFja2Ryb3AtZmlsdGVyOmJsdXIoMTBweCk7fQouYnJhbmR7ZGlzcGxheTpmbGV4O2FsaWduLWl0ZW1zOmNlbnRlcjtn',
    'YXA6MTBweDt9Ci5kb3R7d2lkdGg6MTBweDtoZWlnaHQ6MTBweDtib3JkZXItcmFkaXVzOjUwJTtiYWNrZ3JvdW5kOnZhcigtLW9rKTtib3gtc2hhZG93OjAg',
    'MCAxMHB4IHZhcigtLW9rKTt9Ci5kb3Qub2Zme2JhY2tncm91bmQ6dmFyKC0tZXJyKTtib3gtc2hhZG93Om5vbmU7fQouYnJhbmQgaDF7bWFyZ2luOjA7Zm9u',
    'dC1zaXplOjE2cHg7bGV0dGVyLXNwYWNpbmc6LjJweDt9Ci5icmFuZCBzbWFsbHtkaXNwbGF5OmJsb2NrO2ZvbnQtc2l6ZToxMXB4O2NvbG9yOnZhcigtLW11',
    'dGVkKTt9Ci5jYXJke2JhY2tncm91bmQ6dmFyKC0tYmcyKTtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWJvcmRlcik7Ym9yZGVyLXJhZGl1czp2YXIoLS1yKTtw',
    'YWRkaW5nOjE2cHg7bWFyZ2luLWJvdHRvbToxNHB4O30KLmNhcmQgaDJ7bWFyZ2luOjAgMCAxMHB4O2ZvbnQtc2l6ZToxNXB4O2NvbG9yOnZhcigtLWFjYyk7',
    'bGV0dGVyLXNwYWNpbmc6LjNweDt0ZXh0LXRyYW5zZm9ybTp1cHBlcmNhc2U7fQoucm93e2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2FsaWduLWl0ZW1zOmNlbnRl',
    'cjt9Ci5yb3cud3JhcC1ye2ZsZXgtd3JhcDp3cmFwO30KLmdyb3d7ZmxleDoxO30KLm11dGVke2NvbG9yOnZhcigtLW11dGVkKTtmb250LXNpemU6MTNweDt9',
    'Ci5hdXRoLWJveHttYXgtd2lkdGg6MzgwcHg7bWFyZ2luOjEwdmggYXV0byAwO3RleHQtYWxpZ246Y2VudGVyO30KLnBhc3Mtcm93e2Rpc3BsYXk6ZmxleDtn',
    'YXA6OHB4O2FsaWduLWl0ZW1zOmNlbnRlcjttYXJnaW46MTRweCAwO30KLnBhc3MtaW5wdXR7Zm9udC1zaXplOjE4cHg7bGV0dGVyLXNwYWNpbmc6MXB4O3Bh',
    'ZGRpbmc6MTNweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci5uYXZ7cG9zaXRpb246Zml4ZWQ7bGVmdDowO3JpZ2h0OjA7Ym90dG9tOjA7YmFja2dyb3VuZDpy',
    'Z2JhKDE1LDE4LDI4LC45Nik7Ym9yZGVyLXRvcDoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtkaXNwbGF5OmZsZXg7ei1pbmRleDozMDtwYWRkaW5nLWJvdHRv',
    'bTplbnYoc2FmZS1hcmVhLWluc2V0LWJvdHRvbSk7fQoubmF2IGJ1dHRvbntmbGV4OjE7Ym9yZGVyOm5vbmU7Ym9yZGVyLXJhZGl1czowO2JhY2tncm91bmQ6',
    'dHJhbnNwYXJlbnQ7Y29sb3I6dmFyKC0tbXV0ZWQpO3BhZGRpbmc6MTJweCA2cHg7Zm9udC1zaXplOjEycHg7ZGlzcGxheTpmbGV4O2ZsZXgtZGlyZWN0aW9u',
    'OmNvbHVtbjthbGlnbi1pdGVtczpjZW50ZXI7Z2FwOjRweDt9Ci5uYXYgYnV0dG9uLmFjdGl2ZXtjb2xvcjp2YXIoLS1hY2MpO2JhY2tncm91bmQ6cmdiYSg1',
    'NiwxODksMjQ4LC4xKTt9Ci5uYXYgc3Bhbi5pY297Zm9udC1zaXplOjE5cHg7bGluZS1oZWlnaHQ6MTt9Ci50b3VjaHBhZHtoZWlnaHQ6MjAwcHg7YmFja2dy',
    'b3VuZDpsaW5lYXItZ3JhZGllbnQoMTQ1ZGVnLCMxMTE2MjYsIzE3MWQzMSk7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDU2LDE4OSwyNDgsLjI4KTtib3JkZXIt',
    'cmFkaXVzOjE2cHg7cG9zaXRpb246cmVsYXRpdmU7dG91Y2gtYWN0aW9uOm5vbmU7dXNlci1zZWxlY3Q6bm9uZTtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6',
    'Y2VudGVyO2p1c3RpZnktY29udGVudDpjZW50ZXI7Y29sb3I6cmdiYSgxNDgsMTYzLDE4NCwuNTUpO2ZvbnQtc2l6ZToxM3B4O2ZvbnQtd2VpZ2h0OjYwMDtt',
    'YXJnaW4tYm90dG9tOjEwcHg7fQouZHBhZHtkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDttYXgtd2lk',
    'dGg6MjcwcHg7bWFyZ2luOjAgYXV0byAxMnB4O30KLmRwYWQgYnV0dG9ue2hlaWdodDo1NnB4O2ZvbnQtc2l6ZToyMHB4O2Rpc3BsYXk6ZmxleDthbGlnbi1p',
    'dGVtczpjZW50ZXI7anVzdGlmeS1jb250ZW50OmNlbnRlcjt9Ci5kcGFkIC5va2J0bntiYWNrZ3JvdW5kOnZhcigtLWFjYyk7Y29sb3I6IzA2MTMxZjtmb250',
    'LXNpemU6MTZweDtmb250LXdlaWdodDo4MDA7fQouZ3JpZDJ7ZGlzcGxheTpncmlkO2dyaWQtdGVtcGxhdGUtY29sdW1uczoxZnIgMWZyO2dhcDo4cHg7fQou',
    'Z3JpZDN7ZGlzcGxheTpncmlkO2dyaWQtdGVtcGxhdGUtY29sdW1uczpyZXBlYXQoMywxZnIpO2dhcDo4cHg7fQouZ3JpZDR7ZGlzcGxheTpncmlkO2dyaWQt',
    'dGVtcGxhdGUtY29sdW1uczpyZXBlYXQoNCwxZnIpO2dhcDo4cHg7fQouY2hpcGJhcntkaXNwbGF5OmZsZXg7Z2FwOjhweDtvdmVyZmxvdy14OmF1dG87cGFk',
    'ZGluZy1ib3R0b206NnB4O21hcmdpbi1ib3R0b206MTBweDt9Ci5jaGlwe3doaXRlLXNwYWNlOm5vd3JhcDtwYWRkaW5nOjhweCAxNHB4O2JvcmRlci1yYWRp',
    'dXM6OTk5cHg7Zm9udC1zaXplOjEzcHg7YmFja2dyb3VuZDp2YXIoLS1iZzMpO30KLmNoaXAuYWN0aXZle2JhY2tncm91bmQ6dmFyKC0tYWNjKTtjb2xvcjoj',
    'MDYxMzFmO2JvcmRlci1jb2xvcjp0cmFuc3BhcmVudDt9Ci50aWxlLWl0ZW17ZGlzcGxheTpmbGV4O2FsaWduLWl0ZW1zOmNlbnRlcjtnYXA6MTBweDtwYWRk',
    'aW5nOjExcHg7Ym9yZGVyLXJhZGl1czoxMnB4O2JhY2tncm91bmQ6IzBmMTMyMDtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWJvcmRlcik7bWFyZ2luLWJvdHRv',
    'bTo4cHg7fQoudGlsZS1zd2F0Y2h7d2lkdGg6MTBweDtoZWlnaHQ6NDJweDtib3JkZXItcmFkaXVzOjZweDtmbGV4LXNocmluazowO30KLnRpbGUtbWV0YXtm',
    'bGV4OjE7bWluLXdpZHRoOjA7fQoudGlsZS10aXRsZXtmb250LXdlaWdodDo3MDA7Zm9udC1zaXplOjE0cHg7d2hpdGUtc3BhY2U6bm93cmFwO292ZXJmbG93',
    'OmhpZGRlbjt0ZXh0LW92ZXJmbG93OmVsbGlwc2lzO30KLnRpbGUtc3Vie2ZvbnQtc2l6ZToxMnB4O2NvbG9yOnZhcigtLW11dGVkKTt3aGl0ZS1zcGFjZTpu',
    'b3dyYXA7b3ZlcmZsb3c6aGlkZGVuO3RleHQtb3ZlcmZsb3c6ZWxsaXBzaXM7fQouYmFkZ2V7ZGlzcGxheTppbmxpbmUtYmxvY2s7cGFkZGluZzoycHggN3B4',
    'O2JvcmRlci1yYWRpdXM6NnB4O2ZvbnQtc2l6ZToxMHB4O2ZvbnQtd2VpZ2h0OjcwMDt0ZXh0LXRyYW5zZm9ybTp1cHBlcmNhc2U7YmFja2dyb3VuZDpyZ2Jh',
    'KDU2LDE4OSwyNDgsLjE2KTtjb2xvcjp2YXIoLS1hY2MpO21hcmdpbi1sZWZ0OjZweDt9Ci5zd2F0Y2hlc3tkaXNwbGF5OmZsZXg7Z2FwOjhweDtmbGV4LXdy',
    'YXA6d3JhcDttYXJnaW46OHB4IDA7fQouc3d7d2lkdGg6MzBweDtoZWlnaHQ6MzBweDtib3JkZXItcmFkaXVzOjUwJTtib3JkZXI6MnB4IHNvbGlkIHRyYW5z',
    'cGFyZW50O3BhZGRpbmc6MDt9Ci5zdy5zZWx7Ym9yZGVyLWNvbG9yOiNmZmY7dHJhbnNmb3JtOnNjYWxlKDEuMTIpO30KLmZpZWxke21hcmdpbi1ib3R0b206',
    'MTBweDt9Ci5maWVsZCBsYWJlbHtkaXNwbGF5OmJsb2NrO2ZvbnQtc2l6ZToxMnB4O2NvbG9yOnZhcigtLW11dGVkKTttYXJnaW4tYm90dG9tOjRweDtmb250',
    'LXdlaWdodDo2MDA7fQoudG9hc3R7cG9zaXRpb246Zml4ZWQ7dG9wOjY4cHg7bGVmdDo1MCU7dHJhbnNmb3JtOnRyYW5zbGF0ZVgoLTUwJSk7YmFja2dyb3Vu',
    'ZDojMWUyOTNiO2NvbG9yOiNmZmY7Ym9yZGVyOjFweCBzb2xpZCB2YXIoLS1hY2MpO3BhZGRpbmc6MTBweCAxOHB4O2JvcmRlci1yYWRpdXM6OTk5cHg7Zm9u',
    'dC1zaXplOjEzcHg7Zm9udC13ZWlnaHQ6NjAwO3otaW5kZXg6NTA7Ym94LXNoYWRvdzowIDhweCAyNHB4IHJnYmEoMCwwLDAsLjQ1KTtvcGFjaXR5OjA7cG9p',
    'bnRlci1ldmVudHM6bm9uZTt0cmFuc2l0aW9uOm9wYWNpdHkgLjJzO30KLnRvYXN0LnNob3d7b3BhY2l0eToxO30KLnZvbC1yYW5nZXthY2NlbnQtY29sb3I6',
    'dmFyKC0tYWNjKTtwYWRkaW5nOjA7aGVpZ2h0OjM2cHg7fQouY29uZmlybS1iYXJ7YmFja2dyb3VuZDpyZ2JhKDIzOSw2OCw2OCwuMTIpO2JvcmRlcjoxcHgg',
    'c29saWQgcmdiYSgyMzksNjgsNjgsLjQpO2JvcmRlci1yYWRpdXM6MTJweDtwYWRkaW5nOjEwcHggMTJweDttYXJnaW4tdG9wOjEwcHg7ZGlzcGxheTpmbGV4',
    'O2FsaWduLWl0ZW1zOmNlbnRlcjtqdXN0aWZ5LWNvbnRlbnQ6c3BhY2UtYmV0d2VlbjtnYXA6OHB4O2ZvbnQtc2l6ZToxM3B4O30KPC9zdHlsZT4KPC9oZWFk',
    'Pgo8Ym9keT4KPGhlYWRlciBpZD0idG9wQmFyIiBjbGFzcz0iaGlkZGVuIj4KICA8ZGl2IGNsYXNzPSJicmFuZCI+CiAgICA8ZGl2IGlkPSJzdGF0dXNEb3Qi',
    'IGNsYXNzPSJkb3QiPjwvZGl2PgogICAgPGRpdj4KICAgICAgPGgxPlBsYXlPblRWIENvbXBhbmlvbjwvaDE+CiAgICAgIDxzbWFsbCBpZD0ic3RhdHVzU3Vi',
    'Ij5MQU4gQ29ubmVjdGVkPC9zbWFsbD4KICAgIDwvZGl2PgogIDwvZGl2PgogIDxidXR0b24gaWQ9ImJ0bkxvZ291dCIgY2xhc3M9Imdob3N0IHNtIj5Mb2dv',
    'dXQ8L2J1dHRvbj4KPC9oZWFkZXI+Cgo8ZGl2IGlkPSJ0b2FzdCIgY2xhc3M9InRvYXN0Ij48L2Rpdj4KCjxzZWN0aW9uIGlkPSJsb2dpblZpZXciIGNsYXNz',
    'PSJ3cmFwIj4KICA8ZGl2IGNsYXNzPSJjYXJkIGF1dGgtYm94Ij4KICAgIDxoMSBzdHlsZT0ibWFyZ2luOjAgMCA2cHg7Zm9udC1zaXplOjIycHg7Ij5QbGF5',
    'T25UViBDb21wYW5pb248L2gxPgogICAgPHAgY2xhc3M9Im11dGVkIiBpZD0ibGJsUGFzc0hlbHAiPkVudGVyIHRoZSBDb21wYW5pb24gcGFzc3dvcmQgc2hv',
    'd24gb24geW91ciBUViBzY3JlZW4uPC9wPgogICAgPGRpdiBjbGFzcz0icGFzcy1yb3ciPgogICAgICA8aW5wdXQgaWQ9InBhc3NJbnB1dCIgY2xhc3M9InBh',
    'c3MtaW5wdXQgZ3JvdyIgdHlwZT0icGFzc3dvcmQiIGF1dG9jb21wbGV0ZT0iY3VycmVudC1wYXNzd29yZCIgcGxhY2Vob2xkZXI9IlBhc3N3b3JkIj4KICAg',
    'ICAgPGJ1dHRvbiBpZD0iYnRuU2hvd1Bhc3MiIHR5cGU9ImJ1dHRvbiIgY2xhc3M9Imdob3N0IHNtIj5TaG93PC9idXR0b24+CiAgICA8L2Rpdj4KICAgIDxi',
    'dXR0b24gaWQ9ImJ0bkxvZ2luIiBjbGFzcz0icHJpbWFyeSIgc3R5bGU9IndpZHRoOjEwMCU7Ij5Db25uZWN0PC9idXR0b24+CiAgICA8cCBpZD0ibG9naW5F',
    'cnIiIGNsYXNzPSJtdXRlZCIgc3R5bGU9ImNvbG9yOiNmY2E1YTU7bWFyZ2luLXRvcDoxMHB4OyI+PC9wPgogIDwvZGl2Pgo8L3NlY3Rpb24+Cgo8bWFpbiBp',
    'ZD0iYXBwVmlldyIgY2xhc3M9IndyYXAgaGlkZGVuIj4KICA8IS0tIFRBQiAxOiBLRVlCT0FSRCAmIFBBU1RFIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJLYiI+',
    'CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoS2JUaXRsZSI+S2V5Ym9hcmQgJmFtcDsgUGFzdGU8L2gyPgogICAgICA8cCBjbGFzcz0i',
    'bXV0ZWQiIGlkPSJsYmxLYkhlbHAiIHN0eWxlPSJtYXJnaW4tdG9wOjA7Ij5UeXBlIG9yIHBhc3RlIHBhc3N3b3JkcywgZW1haWxzLCBvciBsb25nIFVSTHMg',
    'ZnJvbSB5b3VyIHBob25lIGRpcmVjdGx5IGludG8gdGhlIGFjdGl2ZSBUViBhcHAuPC9wPgogICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgPHRl',
    'eHRhcmVhIGlkPSJrYlRleHQiIHJvd3M9IjMiIGF1dG9jb21wbGV0ZT0ib2ZmIiBhdXRvY29ycmVjdD0ib2ZmIiBhdXRvY2FwaXRhbGl6ZT0ib2ZmIiBzcGVs',
    'bGNoZWNrPSJmYWxzZSIgcGxhY2Vob2xkZXI9IlR5cGUgb3IgcGFzdGUgdGV4dCBoZXJlLi4uIj48L3RleHRhcmVhPgogICAgICAgIDxpbnB1dCBpZD0ia2JQ',
    'YXNzIiB0eXBlPSJwYXNzd29yZCIgY2xhc3M9ImhpZGRlbiIgYXV0b2NvbXBsZXRlPSJvZmYiIHBsYWNlaG9sZGVyPSJQYXN0ZSBwYXNzd29yZCBoZXJlLi4u',
    'Ij4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9InJvdyIgc3R5bGU9Im1hcmdpbi1ib3R0b206MTBweDsiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0',
    'blNlbmRUZXh0IiBjbGFzcz0icHJpbWFyeSBncm93Ij5TZW5kIHRvIFRWPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2VuZEVudGVyIiBjbGFz',
    'cz0ib2sgZ3JvdyI+U2VuZCArIEVudGVyPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJyb3cgd3JhcC1yIj4KICAgICAgICA8YnV0',
    'dG9uIGlkPSJidG5Ub2dnbGVNYXNrIiBjbGFzcz0ic20gZ2hvc3QiPlBhc3N3b3JkIE1vZGU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5DbGVh',
    'clRleHQiIGNsYXNzPSJzbSBnaG9zdCI+Q2xlYXI8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAg',
    'ICA8aDIgaWQ9ImhRdWlja0tleXMiPlF1aWNrIEtleXM8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJncmlkNCI+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20i',
    'IGRhdGEta2V5PSJlbnRlciI+RW50ZXI8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9ImJhY2tzcGFjZSI+QmFja3NwPC9i',
    'dXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEta2V5PSJlc2MiPkVzYzwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBk',
    'YXRhLWtleT0ic3BhY2UiPlNwYWNlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgoKICA8IS0tIFRBQiAyOiBSRU1PVEUg',
    'JiBUT1VDSFBBRCAtLT4KICA8c2VjdGlvbiBpZD0idGFiUmVtb3RlIiBjbGFzcz0iaGlkZGVuIj4KICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIg',
    'aWQ9ImhUb3VjaHBhZCI+VG91Y2hwYWQ8L2gyPgogICAgICA8ZGl2IGlkPSJ0b3VjaHBhZCIgY2xhc3M9InRvdWNocGFkIj5EcmFnIHRvIG1vdmUgY3Vyc29y',
    'IMK3IFRhcCB0byBjbGljazwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJncmlkNCI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuTENsaWNrIiBjbGFzcz0ic20i',
    'PkxlZnQgQ2xpY2s8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5SQ2xpY2siIGNsYXNzPSJzbSI+UmlnaHQgQ2xpY2s8L2J1dHRvbj4KICAgICAg',
    'ICA8YnV0dG9uIGlkPSJidG5TY3JvbGxVcCIgY2xhc3M9InNtIj5TY3JvbGwg4payPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2Nyb2xsRG4i',
    'IGNsYXNzPSJzbSI+U2Nyb2xsIOKWvDwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIg',
    'aWQ9ImhEcGFkIj5UViBSZW1vdGU8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJkcGFkIj4KICAgICAgICA8ZGl2PjwvZGl2PgogICAgICAgIDxidXR0b24gZGF0',
    'YS1uYXY9InVwIj7ilrI8L2J1dHRvbj4KICAgICAgICA8ZGl2PjwvZGl2PgogICAgICAgIDxidXR0b24gZGF0YS1uYXY9ImxlZnQiPuKXhDwvYnV0dG9uPgog',
    'ICAgICAgIDxidXR0b24gY2xhc3M9Im9rYnRuIiBkYXRhLW5hdj0iY29uZmlybSI+T0s8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGRhdGEtbmF2PSJyaWdo',
    'dCI+4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJiYWNrIj5CYWNrPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBk',
    'YXRhLW5hdj0iZG93biI+4pa8PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJxdWlja1BhbmVsIj5NZW51PC9idXR0b24+',
    'CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJncmlkMyI+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJwcmV2VGFiIj7il4Qg',
    'VGFiPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJuZXh0VGFiIj5UYWIg4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRv',
    'biBpZD0iYnRuQ2xvc2VBcHAiIGNsYXNzPSJzbSBkYW5nZXIiIGRhdGEtbmF2PSJraWxsRXh0ZXJuYWxBcHAiPkNsb3NlIEFwcDwvYnV0dG9uPgogICAgICA8',
    'L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDMiIHN0eWxlPSJtYXJnaW4tdG9wOjhweDsiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk5hdlNldHRpbmdz',
    'IiBjbGFzcz0ic20iIGRhdGEtbmF2PSJzZXR0aW5ncyI+4pqZIFNldHRpbmdzPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuTmF2UG93ZXIiIGNs',
    'YXNzPSJzbSIgZGF0YS1uYXY9InBvd2VyTWVudSI+4o+7IFBvd2VyIE1lbnU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5OYXZDdHgiIGNsYXNz',
    'PSJzbSIgZGF0YS1uYXY9ImNvbnRleHRNZW51Ij7ii64gVGlsZSBNZW51PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJsaXZlVHZCYXIi',
    'IGNsYXNzPSJoaWRkZW4iIHN0eWxlPSJtYXJnaW4tdG9wOjEwcHg7cGFkZGluZy10b3A6MTBweDtib3JkZXItdG9wOjFweCBzb2xpZCB2YXIoLS1ib3JkZXIp',
    'OyI+CiAgICAgICAgPGRpdiBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJmb250LXNpemU6MTFweDtmb250LXdlaWdodDo3MDA7bGV0dGVyLXNwYWNpbmc6LjA2ZW07',
    'dGV4dC10cmFuc2Zvcm06dXBwZXJjYXNlO21hcmdpbi1ib3R0b206NnB4O2NvbG9yOnZhcigtLWFjYyk7Ij5MaXZlIFRWPC9kaXY+CiAgICAgICAgPGRpdiBj',
    'bGFzcz0iZ3JpZDQiIHN0eWxlPSJtYXJnaW4tYm90dG9tOjZweDsiPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gcHJpbWFyeSIgZGF0YS1uYXY9Imlw',
    'dHZMaXN0Ij5MaXN0PC9idXR0b24+CiAgICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZHdWlkZSI+R3VpZGU8L2J1dHRvbj4KICAg',
    'ICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW5hdj0iY29udGV4dE1lbnUiPkluZm88L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gY2xhc3M9InNt',
    'IiBkYXRhLW5hdj0iaXB0dkZpbHRlciI+RmlsdGVyPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZ3JpZDIiPgogICAgICAg',
    'ICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJpcHR2UHJvdmlkZXIiPlN3aXRjaCBQcm92aWRlcjwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBj',
    'bGFzcz0ic20iIGRhdGEtbmF2PSJwcmV2VGFiIj7il4QgRmlsdGVyPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+Cgog',
    'ICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFZvbHVtZSI+QXVkaW8gVm9sdW1lPC9oMj4KICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5NdXRlIiBjbGFzcz0ic20iPk11dGU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5Wb2xEbiIgY2xhc3M9InNt',
    'Ij7iiJI8L2J1dHRvbj4KICAgICAgICA8aW5wdXQgaWQ9InZvbFNsaWRlciIgY2xhc3M9InZvbC1yYW5nZSBncm93IiB0eXBlPSJyYW5nZSIgbWluPSIwIiBt',
    'YXg9IjEwMCIgdmFsdWU9IjUwIj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5Wb2xVcCIgY2xhc3M9InNtIj4rPC9idXR0b24+CiAgICAgICAgPHNwYW4gaWQ9',
    'InZvbExibCIgc3R5bGU9Im1pbi13aWR0aDo0MHB4O3RleHQtYWxpZ246cmlnaHQ7Zm9udC13ZWlnaHQ6NzAwO2ZvbnQtc2l6ZToxM3B4OyI+NTAlPC9zcGFu',
    'PgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIgaWQ9ImhQb3dlciI+U3lzdGVtIFBvd2VyPC9oMj4K',
    'ICAgICAgPGRpdiBjbGFzcz0iZ3JpZDMiPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLXBvd2VyPSJzdXNwZW5kIj5TbGVlcDwvYnV0dG9uPgog',
    'ICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLXBvd2VyPSJyZWJvb3QiPlJlYm9vdDwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIGRh',
    'bmdlciIgZGF0YS1wb3dlcj0ic2h1dGRvd24iPlBvd2VyIE9mZjwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0icG93ZXJDb25maXJtIiBj',
    'bGFzcz0iY29uZmlybS1iYXIgaGlkZGVuIj4KICAgICAgICA8c3BhbiBpZD0icG93ZXJDb25maXJtVHh0Ij5Db25maXJtIGFjdGlvbj88L3NwYW4+CiAgICAg',
    'ICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blBvd2VyWWVzIiBjbGFzcz0ic20gZGFuZ2VyIj5Db25maXJtPC9idXR0b24+',
    'CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5Qb3dlck5vIiBjbGFzcz0ic20gZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8',
    'L2Rpdj4KICAgIDwvZGl2PgogIDwvc2VjdGlvbj4KCiAgPCEtLSBUQUIgMzogUVVJQ0sgRURJVE9SIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJFZGl0b3IiIGNs',
    'YXNzPSJoaWRkZW4iPgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxkaXYgY2xhc3M9InJvdyIgc3R5bGU9Imp1c3RpZnktY29udGVudDpzcGFjZS1i',
    'ZXR3ZWVuO21hcmdpbi1ib3R0b206OHB4OyI+CiAgICAgICAgPGgyIGlkPSJoQ2F0cyIgc3R5bGU9Im1hcmdpbjowOyI+Q2F0ZWdvcmllczwvaDI+CiAgICAg',
    'ICAgPGJ1dHRvbiBpZD0iYnRuQWRkQ2F0IiBjbGFzcz0ic20gcHJpbWFyeSI+KyBDYXRlZ29yeTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBp',
    'ZD0iY2F0QmFyIiBjbGFzcz0iY2hpcGJhciI+PC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9InJvdyB3cmFwLXIiIHN0eWxlPSJtYXJnaW4tYm90dG9tOjZweDsi',
    'PgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdExlZnQiIGNsYXNzPSJzbSI+4peEIE1vdmU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5DYXRS',
    'aWdodCIgY2xhc3M9InNtIj5Nb3ZlIOKWujwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdFJlbmFtZSIgY2xhc3M9InNtIj5SZW5hbWU8L2J1',
    'dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5DYXREZWwiIGNsYXNzPSJzbSBkYW5nZXIiPkRlbGV0ZTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAg',
    'PGRpdiBpZD0iY2F0Rm9ybSIgY2xhc3M9ImhpZGRlbiIgc3R5bGU9Im1hcmdpbi10b3A6MTBweDsiPgogICAgICAgIDxkaXYgY2xhc3M9InJvdyI+CiAgICAg',
    'ICAgICA8aW5wdXQgaWQ9ImNhdE5hbWVJbnB1dCIgcGxhY2Vob2xkZXI9IkNhdGVnb3J5IG5hbWUiPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0U2F2',
    'ZSIgY2xhc3M9InNtIHByaW1hcnkiPlNhdmU8L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdENhbmNlbCIgY2xhc3M9InNtIGdob3N0Ij5D',
    'YW5jZWw8L2J1dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGRpdiBj',
    'bGFzcz0icm93IiBzdHlsZT0ianVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47bWFyZ2luLWJvdHRvbToxMHB4OyI+CiAgICAgICAgPGgyIGlkPSJoVGls',
    'ZXMiIHN0eWxlPSJtYXJnaW46MDsiPlRpbGVzPC9oMj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5BZGRUaWxlIiBjbGFzcz0ic20gcHJpbWFyeSI+KyBQV0Eg',
    'VGlsZTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0idGlsZUZvcm0iIGNsYXNzPSJoaWRkZW4iIHN0eWxlPSJib3JkZXI6MXB4IHNvbGlk',
    'IHZhcigtLWFjYyk7Ym9yZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6MTJweDttYXJnaW4tYm90dG9tOjEycHg7YmFja2dyb3VuZDojMGUxMjIwOyI+CiAgICAg',
    'ICAgPGRpdiBjbGFzcz0iZmllbGQiPjxsYWJlbCBpZD0ibGJsVGl0bGUiPlRpdGxlPC9sYWJlbD48aW5wdXQgaWQ9ImZUaXRsZSIgbWF4bGVuZ3RoPSI4MCIg',
    'cGxhY2Vob2xkZXI9ImUuZy4gWW91VHViZSI+PC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZmllbGQiPjxsYWJlbCBpZD0ibGJsU3ViIj5TdWJ0aXRsZTwv',
    'bGFiZWw+PGlucHV0IGlkPSJmU3ViIiBtYXhsZW5ndGg9IjEwMCIgcGxhY2Vob2xkZXI9ImUuZy4gVmlkZW8gJiBMaXZlIj48L2Rpdj4KICAgICAgICA8ZGl2',
    'IGNsYXNzPSJmaWVsZCIgaWQ9InVybEZpZWxkIj48bGFiZWwgaWQ9ImxibFVybCI+V2ViIC8gUFdBIFVSTCAoaHR0cDovLyBvciBodHRwczovLyk8L2xhYmVs',
    'PjxpbnB1dCBpZD0iZlVybCIgbWF4bGVuZ3RoPSI1MTIiIHBsYWNlaG9sZGVyPSJodHRwczovLy4uLiI+PC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZ3Jp',
    'ZDIiPgogICAgICAgICAgPGRpdiBjbGFzcz0iZmllbGQiPgogICAgICAgICAgICA8bGFiZWwgaWQ9ImxibFNpemUiPlRpbGUgU2l6ZTwvbGFiZWw+CiAgICAg',
    'ICAgICAgIDxzZWxlY3QgaWQ9ImZTaXplIj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxeDEiPjF4MTwvb3B0aW9uPgogICAgICAgICAgICAgIDxv',
    'cHRpb24gdmFsdWU9IjJ4MSI+MngxIFdpZGU8L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxeDIiPjF4MiBUYWxsPC9vcHRpb24+CiAg',
    'ICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMngyIj4yeDIgSGVybzwvb3B0aW9uPgogICAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDwvZGl2Pgog',
    'ICAgICAgICAgPGRpdiBjbGFzcz0iZmllbGQiIGlkPSJpc29GaWVsZCI+CiAgICAgICAgICAgIDxsYWJlbCBpZD0ibGJsSXNvIj5Jc29sYXRlZCBQcm9maWxl',
    'PC9sYWJlbD4KICAgICAgICAgICAgPHNlbGVjdCBpZD0iZklzbyI+CiAgICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMSI+WWVzIChEZWRpY2F0ZWQpPC9v',
    'cHRpb24+CiAgICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMCI+Tm8gKFNoYXJlZCk8L29wdGlvbj4KICAgICAgICAgICAgPC9zZWxlY3Q+CiAgICAgICAg',
    'ICA8L2Rpdj4KICAgICAgICA8L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgICA8bGFiZWwgaWQ9ImxibEFjY2VudCI+QWNjZW50',
    'IENvbG9yPC9sYWJlbD4KICAgICAgICAgIDxkaXYgaWQ9ImFjY2VudFN3YXRjaGVzIiBjbGFzcz0ic3dhdGNoZXMiPjwvZGl2PgogICAgICAgIDwvZGl2Pgog',
    'ICAgICAgIDxkaXYgY2xhc3M9InJvdyI+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5UaWxlU2F2ZSIgY2xhc3M9InByaW1hcnkgZ3JvdyI+U2F2ZSBUaWxl',
    'PC9idXR0b24+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5UaWxlQ2FuY2VsIiBjbGFzcz0iZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2',
    'PgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0idGlsZUxpc3QiPjwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxo',
    'MiBpZD0iaFdhbGxwYXBlciI+V2FsbHBhcGVyIGZyb20gUGhvbmU8L2gyPgogICAgICA8cCBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJtYXJnaW4tdG9wOjA7IiBp',
    'ZD0ibGJsV2FsbEhlbHAiPlBpY2sgYSBwaG90byBmcm9tIHlvdXIgcGhvbmUgZ2FsbGVyeSB0byBzZXQgaXQgaW1tZWRpYXRlbHkgYXMgdGhlIFBsYXlPblRW',
    'IGJhY2tncm91bmQuPC9wPgogICAgICA8aW5wdXQgaWQ9IndhbGxGaWxlIiB0eXBlPSJmaWxlIiBhY2NlcHQ9ImltYWdlL3BuZyxpbWFnZS9qcGVnLGltYWdl',
    'L3dlYnAsaW1hZ2UvYm1wIiBjbGFzcz0iaGlkZGVuIj4KICAgICAgPGlucHV0IGlkPSJjb3ZlckZpbGUiIHR5cGU9ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5n',
    'LGltYWdlL2pwZWcsaW1hZ2Uvd2VicCxpbWFnZS9ibXAiIGNsYXNzPSJoaWRkZW4iPgogICAgICA8YnV0dG9uIGlkPSJidG5QaWNrV2FsbCIgY2xhc3M9InBy',
    'aW1hcnkiIHN0eWxlPSJ3aWR0aDoxMDAlOyI+Q2hvb3NlIFdhbGxwYXBlciBQaG90bzwvYnV0dG9uPgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgo8L21haW4+',
    'Cgo8bmF2IGlkPSJib3R0b21OYXYiIGNsYXNzPSJuYXYgaGlkZGVuIj4KICA8YnV0dG9uIGRhdGEtdGFiPSJrYiIgY2xhc3M9ImFjdGl2ZSI+PHNwYW4gY2xh',
    'c3M9ImljbyI+4oyoPC9zcGFuPjxzcGFuIGlkPSJuYXZLYiI+S2V5Ym9hcmQ8L3NwYW4+PC9idXR0b24+CiAgPGJ1dHRvbiBkYXRhLXRhYj0icmVtb3RlIj48',
    'c3BhbiBjbGFzcz0iaWNvIj7wn46uPC9zcGFuPjxzcGFuIGlkPSJuYXZSZW1vdGUiPlJlbW90ZTwvc3Bhbj48L2J1dHRvbj4KICA8YnV0dG9uIGRhdGEtdGFi',
    'PSJlZGl0b3IiPjxzcGFuIGNsYXNzPSJpY28iPuKcjjwvc3Bhbj48c3BhbiBpZD0ibmF2RWRpdG9yIj5FZGl0b3I8L3NwYW4+PC9idXR0b24+CjwvbmF2PgoK',
    'PHNjcmlwdD4KKGZ1bmN0aW9uKCl7CiAgJ3VzZSBzdHJpY3QnOwogIHZhciBJMThOID0gewogICAgZW46IHsKICAgICAgcGFzc0hlbHA6J0VudGVyIHRoZSBD',
    'b21wYW5pb24gcGFzc3dvcmQgc2hvd24gb24geW91ciBUViBzY3JlZW4uJyxwYXNzUGg6J1Bhc3N3b3JkJyxzaG93OidTaG93JyxoaWRlOidIaWRlJyxjb25u',
    'ZWN0OidDb25uZWN0Jyxsb2dvdXQ6J0xvZ291dCcsCiAgICAgIGtiOidLZXlib2FyZCcscmVtb3RlOidSZW1vdGUnLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxl',
    'OidLZXlib2FyZCAmIFBhc3RlJywKICAgICAga2JIZWxwOidUeXBlIG9yIHBhc3RlIHBhc3N3b3JkcywgZW1haWxzLCBvciBsb25nIFVSTHMgZnJvbSB5b3Vy',
    'IHBob25lIGRpcmVjdGx5IGludG8gdGhlIGFjdGl2ZSBUViBhcHAuJywKICAgICAgc2VuZDonU2VuZCB0byBUVicsc2VuZEVudGVyOidTZW5kICsgRW50ZXIn',
    'LHBhc3NNb2RlOidQYXNzd29yZCBNb2RlJyxwbGFpbk1vZGU6J1RleHQgTW9kZScsY2xlYXI6J0NsZWFyJywKICAgICAgdG91Y2hIaW50OidEcmFnIHRvIG1v',
    'dmUgY3Vyc29yIMK3IFRhcCB0byBjbGljaycsc2VudDonU2VudCB0byBUVicsc2F2ZWQ6J1NhdmVkJyx1cGxvYWRlZDonSW1hZ2UgdXBsb2FkZWQgdG8gVFYn',
    'LAogICAgICB3cm9uZ1Bhc3M6J0ludmFsaWQgcGFzc3dvcmQuIENoZWNrIHRoZSBwYXNzd29yZCBvbiB5b3VyIFRWLicsdG9vTWFueTonVG9vIG1hbnkgYXR0',
    'ZW1wdHMuIFdhaXQgNjAgc2Vjb25kcy4nLAogICAgICBjb25maXJtUG93ZXI6J0V4ZWN1dGUgc3lzdGVtIHBvd2VyIGFjdGlvbj8nLGNvbmZpcm1EZWw6J0Rl',
    'bGV0ZSBpdGVtPycsCiAgICAgIHBpY2tXYWxsOidDaG9vc2UgV2FsbHBhcGVyIFBob3RvJyxhZGRQd2E6JysgUFdBIFRpbGUnLGFkZENhdDonKyBDYXRlZ29y',
    'eScsCiAgICAgIGNsb3NlQXBwOidDbG9zZSBBcHAnLG5hdlNldHRpbmdzOifimpkgU2V0dGluZ3MnLG5hdlBvd2VyOifij7sgUG93ZXIgTWVudScsbmF2Q3R4',
    'Oifii64gVGlsZSBNZW51JwogICAgfSwKICAgIGl0OiB7CiAgICAgIHBhc3NIZWxwOidJbnNlcmlzY2kgbGEgcGFzc3dvcmQgQ29tcGFuaW9uIG1vc3RyYXRh',
    'IHN1bGxvIHNjaGVybW8gZGVsbGEgVFYuJyxwYXNzUGg6J1Bhc3N3b3JkJyxzaG93OidNb3N0cmEnLGhpZGU6J05hc2NvbmRpJyxjb25uZWN0OidDb25uZXR0',
    'aScsbG9nb3V0OidFc2NpJywKICAgICAga2I6J1Rhc3RpZXJhJyxyZW1vdGU6J1RlbGVjb21hbmRvJyxlZGl0b3I6J0VkaXRvcicsa2JUaXRsZTonVGFzdGll',
    'cmEgJiBJbmNvbGxhJywKICAgICAga2JIZWxwOidTY3JpdmkgbyBpbmNvbGxhIHBhc3N3b3JkLCBlbWFpbCBvIFVSTCBsdW5naGkgZGFsIHRlbGVmb25vIGRp',
    'cmV0dGFtZW50ZSBuZWxsYSBQV0EgbyBhcHAgYXR0aXZhIHN1bGxhIFRWLicsCiAgICAgIHNlbmQ6J0ludmlhIGFsIFRWJyxzZW5kRW50ZXI6J0ludmlhICsg',
    'SW52aW8nLHBhc3NNb2RlOidNb2RhbGl0w6AgUGFzc3dvcmQnLHBsYWluTW9kZTonTW9kYWxpdMOgIFRlc3RvJyxjbGVhcjonUHVsaXNjaScsCiAgICAgIHRv',
    'dWNoSGludDonVHJhc2NpbmEgcGVyIG11b3ZlcmUgaWwgY3Vyc29yZSDCtyBUb2NjYSBwZXIgY2xpY2NhcmUnLHNlbnQ6J0ludmlhdG8gYWwgVFYnLHNhdmVk',
    'OidTYWx2YXRvJyx1cGxvYWRlZDonSW1tYWdpbmUgY2FyaWNhdGEgc3VsIFRWJywKICAgICAgd3JvbmdQYXNzOidQYXNzd29yZCBub24gdmFsaWRhLiBDb250',
    'cm9sbGEgbGEgcGFzc3dvcmQgc3VsbG8gc2NoZXJtbyBUVi4nLHRvb01hbnk6J1Ryb3BwaSB0ZW50YXRpdmkuIEF0dGVuZGkgNjAgc2Vjb25kaS4nLAogICAg',
    'ICBjb25maXJtUG93ZXI6J0NvbmZlcm1pIGF6aW9uZSBkaSBhbGltZW50YXppb25lPycsY29uZmlybURlbDonRWxpbWluYXJlIGVsZW1lbnRvPycsCiAgICAg',
    'IHBpY2tXYWxsOidTY2VnbGkgU2ZvbmRvIGRhbGxhIEdhbGxlcmlhJyxhZGRQd2E6JysgVGlsZSBQV0EnLGFkZENhdDonKyBDYXRlZ29yaWEnLAogICAgICBj',
    'bG9zZUFwcDonQ2hpdWRpIEFwcCcsbmF2U2V0dGluZ3M6J+KamSBJbXBvc3RhemlvbmknLG5hdlBvd2VyOifij7sgTWVudSBQb3dlcicsbmF2Q3R4Oifii64g',
    'TWVudSBUaWxlJwogICAgfSwKICAgIGZyOiB7CiAgICAgIHBhc3NIZWxwOidFbnRyZXogbGUgbW90IGRlIHBhc3NlIENvbXBhZ25vbiBhZmZpY2jDqSBzdXIg',
    'bGEgVFYuJyxwYXNzUGg6J01vdCBkZSBwYXNzZScsc2hvdzonQWZmaWNoZXInLGhpZGU6J01hc3F1ZXInLGNvbm5lY3Q6J0Nvbm5leGlvbicsbG9nb3V0OidE',
    'w6ljb25uZXhpb24nLAogICAgICBrYjonQ2xhdmllcicscmVtb3RlOidUw6lsw6ljb21tYW5kZScsZWRpdG9yOifDiWRpdGV1cicsa2JUaXRsZTonQ2xhdmll',
    'ciAmIENvbGxlcicsCiAgICAgIGtiSGVscDonU2Fpc2lzc2V6IG91IGNvbGxleiBtb3RzIGRlIHBhc3NlLCBlLW1haWxzIG91IFVSTCBsb25ndWVzIGRpcmVj',
    'dGVtZW50IHZlcnMgbGEgVFYuJywKICAgICAgc2VuZDonRW52b3llcicsc2VuZEVudGVyOidFbnZveWVyICsgRW50csOpZScscGFzc01vZGU6J01vZGUgTW90',
    'IGRlIHBhc3NlJyxwbGFpbk1vZGU6J01vZGUgVGV4dGUnLGNsZWFyOidFZmZhY2VyJywKICAgICAgdG91Y2hIaW50OidHbGlzc2VyIHBvdXIgZMOpcGxhY2Vy',
    'IMK3IFRvdWNoZXIgcG91ciBjbGlxdWVyJyxzZW50OidFbnZvecOpIMOgIGxhIFRWJyxzYXZlZDonRW5yZWdpc3Ryw6knLHVwbG9hZGVkOidJbWFnZSBlbnZv',
    'ecOpZScsCiAgICAgIHdyb25nUGFzczonTW90IGRlIHBhc3NlIGludmFsaWRlLicsdG9vTWFueTonVHJvcCBkZSB0ZW50YXRpdmVzLiBQYXRpZW50ZXogNjBz',
    'LicsCiAgICAgIGNvbmZpcm1Qb3dlcjonQ29uZmlybWVyIGFjdGlvbiBhbGltZW50YXRpb24gPycsY29uZmlybURlbDonU3VwcHJpbWVyID8nLAogICAgICBw',
    'aWNrV2FsbDonQ2hvaXNpciB1biBmb25kJyxhZGRQd2E6JysgVHVpbGUgUFdBJyxhZGRDYXQ6JysgQ2F0w6lnb3JpZScsCiAgICAgIGNsb3NlQXBwOidGZXJt',
    'ZXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIFBhcmFtw6h0cmVzJyxuYXZQb3dlcjon4o+7IE1lbnUgQWxpbS4nLG5hdkN0eDon4ouuIE1lbnUgVHVpbGUnCiAg',
    'ICB9LAogICAgZGU6IHsKICAgICAgcGFzc0hlbHA6J0dlYmVuIFNpZSBkYXMgYXVmIGRlbSBUVi1CaWxkc2NoaXJtIGFuZ2V6ZWlndGUgQ29tcGFuaW9uLVBh',
    'c3N3b3J0IGVpbi4nLHBhc3NQaDonUGFzc3dvcnQnLHNob3c6J1plaWdlbicsaGlkZTonVmVyYmVyZ2VuJyxjb25uZWN0OidWZXJiaW5kZW4nLGxvZ291dDon',
    'QWJtZWxkZW4nLAogICAgICBrYjonVGFzdGF0dXInLHJlbW90ZTonRmVybmJlZGllbnVuZycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J1Rhc3RhdHVyICYg',
    'RWluZsO8Z2VuJywKICAgICAga2JIZWxwOidQYXNzd8O2cnRlciwgRS1NYWlscyBvZGVyIGxhbmdlIFVSTHMgdm9tIFNtYXJ0cGhvbmUgZGlyZWt0IGFuIGRp',
    'ZSBha3RpdmUgVFYtQXBwIHNlbmRlbi4nLAogICAgICBzZW5kOidBbiBUViBzZW5kZW4nLHNlbmRFbnRlcjonU2VuZGVuICsgRW50ZXInLHBhc3NNb2RlOidQ',
    'YXNzd29ydG1vZHVzJyxwbGFpbk1vZGU6J1RleHRtb2R1cycsY2xlYXI6J0xlZXJlbicsCiAgICAgIHRvdWNoSGludDonWmllaGVuIGbDvHIgTWF1c3plaWdl',
    'ciDCtyBUaXBwZW4gZsO8ciBLbGljaycsc2VudDonQW4gVFYgZ2VzZW5kZXQnLHNhdmVkOidHZXNwZWljaGVydCcsdXBsb2FkZWQ6J0JpbGQgaG9jaGdlbGFk',
    'ZW4nLAogICAgICB3cm9uZ1Bhc3M6J1VuZ8O8bHRpZ2VzIFBhc3N3b3J0LicsdG9vTWFueTonWnUgdmllbGUgVmVyc3VjaGUuIDYwcyB3YXJ0ZW4uJywKICAg',
    'ICAgY29uZmlybVBvd2VyOidFbmVyZ2llYWt0aW9uIGJlc3TDpHRpZ2VuPycsY29uZmlybURlbDonTMO2c2NoZW4/JywKICAgICAgcGlja1dhbGw6J0hpbnRl',
    'cmdydW5kIHfDpGhsZW4nLGFkZFB3YTonKyBQV0EtS2FjaGVsJyxhZGRDYXQ6JysgS2F0ZWdvcmllJywKICAgICAgY2xvc2VBcHA6J0FwcCBzY2hsaWXDn2Vu',
    'JyxuYXZTZXR0aW5nczon4pqZIEVpbnN0ZWxsdW5nZW4nLG5hdlBvd2VyOifij7sgUG93ZXItTWVuw7wnLG5hdkN0eDon4ouuIEthY2hlbC1NZW7DvCcKICAg',
    'IH0sCiAgICBlczogewogICAgICBwYXNzSGVscDonSW50cm9kdWNlIGxhIGNvbnRyYXNlw7FhIENvbXBhbmlvbiBtb3N0cmFkYSBlbiBsYSBUVi4nLHBhc3NQ',
    'aDonQ29udHJhc2XDsWEnLHNob3c6J1ZlcicsaGlkZTonT2N1bHRhcicsY29ubmVjdDonQ29uZWN0YXInLGxvZ291dDonU2FsaXInLAogICAgICBrYjonVGVj',
    'bGFkbycscmVtb3RlOidNYW5kbycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J1RlY2xhZG8geSBQZWdhcicsCiAgICAgIGtiSGVscDonRXNjcmliZSBvIHBl',
    'Z2EgY29udHJhc2XDsWFzLCBjb3JyZW9zIG8gVVJMcyBsYXJnYXMgZGlyZWN0YW1lbnRlIGVuIGxhIGFwcCBhY3RpdmEgZGUgbGEgVFYuJywKICAgICAgc2Vu',
    'ZDonRW52aWFyIGEgVFYnLHNlbmRFbnRlcjonRW52aWFyICsgRW50ZXInLHBhc3NNb2RlOidNb2RvIENvbnRyYXNlw7FhJyxwbGFpbk1vZGU6J01vZG8gVGV4',
    'dG8nLGNsZWFyOidCb3JyYXInLAogICAgICB0b3VjaEhpbnQ6J0FycmFzdHJhIHBhcmEgbW92ZXIgwrcgVG9jYSBwYXJhIGNsaWMnLHNlbnQ6J0VudmlhZG8g',
    'YSBsYSBUVicsc2F2ZWQ6J0d1YXJkYWRvJyx1cGxvYWRlZDonSW1hZ2VuIHN1YmlkYScsCiAgICAgIHdyb25nUGFzczonQ29udHJhc2XDsWEgaW5jb3JyZWN0',
    'YS4nLHRvb01hbnk6J0RlbWFzaWFkb3MgaW50ZW50b3MuIEVzcGVyYSA2MHMuJywKICAgICAgY29uZmlybVBvd2VyOifCv0NvbmZpcm1hciBhY2Npw7NuIGRl',
    'IGVuZXJnw61hPycsY29uZmlybURlbDonwr9FbGltaW5hcj8nLAogICAgICBwaWNrV2FsbDonRWxlZ2lyIGZvbmRvJyxhZGRQd2E6JysgVGlsZSBQV0EnLGFk',
    'ZENhdDonKyBDYXRlZ29yw61hJywKICAgICAgY2xvc2VBcHA6J0NlcnJhciBBcHAnLG5hdlNldHRpbmdzOifimpkgQWp1c3RlcycsbmF2UG93ZXI6J+KPuyBN',
    'ZW7DuiBFbmVyZ8OtYScsbmF2Q3R4Oifii64gTWVuw7ogVGlsZScKICAgIH0sCiAgICBwdDogewogICAgICBwYXNzSGVscDonSW50cm9kdXphIGEgcGFsYXZy',
    'YS1wYXNzZSBDb21wYW5pb24gZXhpYmlkYSBuYSBUVi4nLHBhc3NQaDonUGFsYXZyYS1wYXNzZScsc2hvdzonTW9zdHJhcicsaGlkZTonT2N1bHRhcicsY29u',
    'bmVjdDonTGlnYXInLGxvZ291dDonU2FpcicsCiAgICAgIGtiOidUZWNsYWRvJyxyZW1vdGU6J0NvbWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidU',
    'ZWNsYWRvIGUgQ29sYXInLAogICAgICBrYkhlbHA6J0VzY3JldmEgb3UgY29sZSBwYWxhdnJhcy1wYXNzZSwgZW1haWxzIG91IFVSTHMgbG9uZ29zIGRpcmV0',
    'YW1lbnRlIG5hIGFwcCBhdGl2YSBkYSBUVi4nLAogICAgICBzZW5kOidFbnZpYXIgw6AgVFYnLHNlbmRFbnRlcjonRW52aWFyICsgRW50ZXInLHBhc3NNb2Rl',
    'OidNb2RvIFBhbGF2cmEtcGFzc2UnLHBsYWluTW9kZTonTW9kbyBUZXh0bycsY2xlYXI6J0xpbXBhcicsCiAgICAgIHRvdWNoSGludDonQXJyYXN0ZSBwYXJh',
    'IG1vdmVyIMK3IFRvcXVlIHBhcmEgY2xpY2FyJyxzZW50OidFbnZpYWRvIMOgIFRWJyxzYXZlZDonR3VhcmRhZG8nLHVwbG9hZGVkOidJbWFnZW0gY2FycmVn',
    'YWRhJywKICAgICAgd3JvbmdQYXNzOidQYWxhdnJhLXBhc3NlIGludsOhbGlkYS4nLHRvb01hbnk6J0RlbWFzaWFkYXMgdGVudGF0aXZhcy4gQWd1YXJkZSA2',
    'MHMuJywKICAgICAgY29uZmlybVBvd2VyOidDb25maXJtYXIgYcOnw6NvIGRlIGVuZXJnaWE/Jyxjb25maXJtRGVsOidFbGltaW5hcj8nLAogICAgICBwaWNr',
    'V2FsbDonRXNjb2xoZXIgZnVuZG8nLGFkZFB3YTonKyBCbG9jbyBQV0EnLGFkZENhdDonKyBDYXRlZ29yaWEnLAogICAgICBjbG9zZUFwcDonRmVjaGFyIEFw',
    'cCcsbmF2U2V0dGluZ3M6J+KamSBEZWZpbmnDp8O1ZXMnLG5hdlBvd2VyOifij7sgTWVudSBFbmVyZ2lhJyxuYXZDdHg6J+KLriBNZW51IEJsb2NvJwogICAg',
    'fQogIH07CiAgdmFyIGxhbmdDb2RlID0gKG5hdmlnYXRvci5sYW5ndWFnZSB8fCAnZW4nKS5zbGljZSgwLDIpLnRvTG93ZXJDYXNlKCk7CiAgdmFyIFQgPSBJ',
    'MThOW2xhbmdDb2RlXSB8fCBJMThOLmVuOwogIHZhciBBQ0NFTlRTID0gWycjMzhiZGY4JywnIzYwYTVmYScsJyNhNzhiZmEnLCcjZjQ3MmI2JywnI2ZiNzE4',
    'NScsJyNmNTllMGInLCcjMjJjNTVlJywnIzE0YjhhNicsJyNlNTA5MTQnLCcjOTRhM2I4J107CgogIHZhciBzdGF0ZSA9IHsgdGFiczogW10sIGFjdGl2ZVRh',
    'YkluZGV4OiAwLCB2b2x1bWU6IDUwLCBtdXRlZDogZmFsc2UsIGFjdGl2ZUFwcDogJycgfTsKICB2YXIgc2VsVGFiID0gMDsKICB2YXIgcGFzc01vZGUgPSBm',
    'YWxzZTsKICB2YXIgbG9naW5QYXNzVmlzaWJsZSA9IGZhbHNlOwogIHZhciBwZW5kaW5nUG93ZXIgPSAnJzsKICB2YXIgZWRpdGluZ1RpbGVJZCA9ICcnOwog',
    'IHZhciBlZGl0aW5nVGlsZUtpbmQgPSAncHdhJzsKICB2YXIgY2hvc2VuQWNjZW50ID0gJyMzOGJkZjgnOwogIHZhciBjYXRGb3JtTW9kZSA9ICcnOwogIHZh',
    'ciBjb3ZlclVwbG9hZFRhcmdldCA9IG51bGw7CiAgdmFyIHRvYXN0VGltZXIgPSBudWxsOwogIHZhciBzdGF0ZVBvbGxUaW1lciA9IG51bGw7CiAgdmFyIGxv',
    'Z2luSW5GbGlnaHQgPSBmYWxzZTsKCiAgZnVuY3Rpb24gJChpZCl7IHJldHVybiBkb2N1bWVudC5nZXRFbGVtZW50QnlJZChpZCk7IH0KICBmdW5jdGlvbiBz',
    'aG93VG9hc3QobXNnKXsKICAgIHZhciBlbCA9ICQoJ3RvYXN0Jyk7CiAgICBlbC50ZXh0Q29udGVudCA9IG1zZzsKICAgIGVsLmNsYXNzTGlzdC5hZGQoJ3No',
    'b3cnKTsKICAgIGNsZWFyVGltZW91dCh0b2FzdFRpbWVyKTsKICAgIHRvYXN0VGltZXIgPSBzZXRUaW1lb3V0KGZ1bmN0aW9uKCl7IGVsLmNsYXNzTGlzdC5y',
    'ZW1vdmUoJ3Nob3cnKTsgfSwgMjAwMCk7CiAgfQogIGZ1bmN0aW9uIGFwcGx5TG9jYWxlKCl7CiAgICAkKCdsYmxQYXNzSGVscCcpLnRleHRDb250ZW50ID0g',
    'VC5wYXNzSGVscDsKICAgICQoJ3Bhc3NJbnB1dCcpLnBsYWNlaG9sZGVyID0gVC5wYXNzUGg7CiAgICAkKCdidG5TaG93UGFzcycpLnRleHRDb250ZW50ID0g',
    'bG9naW5QYXNzVmlzaWJsZSA/IFQuaGlkZSA6IFQuc2hvdzsKICAgICQoJ2J0bkxvZ2luJykudGV4dENvbnRlbnQgPSBULmNvbm5lY3Q7CiAgICAkKCdidG5M',
    'b2dvdXQnKS50ZXh0Q29udGVudCA9IFQubG9nb3V0OwogICAgJCgnbmF2S2InKS50ZXh0Q29udGVudCA9IFQua2I7CiAgICAkKCduYXZSZW1vdGUnKS50ZXh0',
    'Q29udGVudCA9IFQucmVtb3RlOwogICAgJCgnbmF2RWRpdG9yJykudGV4dENvbnRlbnQgPSBULmVkaXRvcjsKICAgICQoJ2hLYlRpdGxlJykudGV4dENvbnRl',
    'bnQgPSBULmtiVGl0bGU7CiAgICAkKCdsYmxLYkhlbHAnKS50ZXh0Q29udGVudCA9IFQua2JIZWxwOwogICAgJCgnYnRuU2VuZFRleHQnKS50ZXh0Q29udGVu',
    'dCA9IFQuc2VuZDsKICAgICQoJ2J0blNlbmRFbnRlcicpLnRleHRDb250ZW50ID0gVC5zZW5kRW50ZXI7CiAgICAkKCdidG5Ub2dnbGVNYXNrJykudGV4dENv',
    'bnRlbnQgPSBULnBhc3NNb2RlOwogICAgJCgnYnRuQ2xlYXJUZXh0JykudGV4dENvbnRlbnQgPSBULmNsZWFyOwogICAgJCgndG91Y2hwYWQnKS50ZXh0Q29u',
    'dGVudCA9IFQudG91Y2hIaW50OwogICAgJCgnYnRuUGlja1dhbGwnKS50ZXh0Q29udGVudCA9IFQucGlja1dhbGw7CiAgICAkKCdidG5BZGRUaWxlJykudGV4',
    'dENvbnRlbnQgPSBULmFkZFB3YTsKICAgICQoJ2J0bkFkZENhdCcpLnRleHRDb250ZW50ID0gVC5hZGRDYXQ7CiAgICAkKCdidG5DbG9zZUFwcCcpLnRleHRD',
    'b250ZW50ID0gVC5jbG9zZUFwcDsKICAgICQoJ2J0bk5hdlNldHRpbmdzJykudGV4dENvbnRlbnQgPSBULm5hdlNldHRpbmdzOwogICAgJCgnYnRuTmF2UG93',
    'ZXInKS50ZXh0Q29udGVudCA9IFQubmF2UG93ZXI7CiAgICAkKCdidG5OYXZDdHgnKS50ZXh0Q29udGVudCA9IFQubmF2Q3R4OwogIH0KCiAgZnVuY3Rpb24g',
    'YXBpKHBhdGgsIGJvZHkpewogICAgdmFyIG9wdHMgPSB7CiAgICAgIG1ldGhvZDogYm9keSA9PT0gdW5kZWZpbmVkID8gJ0dFVCcgOiAnUE9TVCcsCiAgICAg',
    'IGNyZWRlbnRpYWxzOiAnc2FtZS1vcmlnaW4nLAogICAgICBoZWFkZXJzOiB7fQogICAgfTsKICAgIGlmIChib2R5ICE9PSB1bmRlZmluZWQpIHsKICAgICAg',
    'b3B0cy5oZWFkZXJzWydDb250ZW50LVR5cGUnXSA9ICdhcHBsaWNhdGlvbi9qc29uJzsKICAgICAgb3B0cy5ib2R5ID0gSlNPTi5zdHJpbmdpZnkoYm9keSk7',
    'CiAgICB9CiAgICByZXR1cm4gZmV0Y2gocGF0aCwgb3B0cykudGhlbihmdW5jdGlvbihyZXMpewogICAgICByZXR1cm4gcmVzLmpzb24oKS5jYXRjaChmdW5j',
    'dGlvbigpeyByZXR1cm4ge307IH0pLnRoZW4oZnVuY3Rpb24oZGF0YSl7CiAgICAgICAgZGF0YS5fc3RhdHVzID0gcmVzLnN0YXR1czsKICAgICAgICBpZiAo',
    'cmVzLnN0YXR1cyA9PT0gNDAxICYmIHBhdGggIT09ICcvYXBpL2F1dGgnKSB7CiAgICAgICAgICBzaG93TG9naW4oVC53cm9uZ1Bhc3MpOwogICAgICAgICAg',
    'dGhyb3cgbmV3IEVycm9yKCdBVVRIJyk7CiAgICAgICAgfQogICAgICAgIHJldHVybiBkYXRhOwogICAgICB9KTsKICAgIH0pOwogIH0KCiAgZnVuY3Rpb24g',
    'c2hvd0xvZ2luKGVyck1zZyl7CiAgICBjbGVhckludGVydmFsKHN0YXRlUG9sbFRpbWVyKTsKICAgICQoJ3RvcEJhcicpLmNsYXNzTGlzdC5hZGQoJ2hpZGRl',
    'bicpOwogICAgJCgnYXBwVmlldycpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgJCgnYm90dG9tTmF2JykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7',
    'CiAgICAkKCdsb2dpblZpZXcnKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ3Bhc3NJbnB1dCcpLnZhbHVlID0gJyc7CiAgICAkKCdsb2dp',
    'bkVycicpLnRleHRDb250ZW50ID0gKHR5cGVvZiBlcnJNc2cgPT09ICdzdHJpbmcnKSA/IGVyck1zZyA6ICcnOwogICAgc2V0VGltZW91dChmdW5jdGlvbigp',
    'eyAkKCdwYXNzSW5wdXQnKS5mb2N1cygpOyB9LCA2MCk7CiAgfQoKICBmdW5jdGlvbiBzaG93QXBwKCl7CiAgICAkKCdsb2dpblZpZXcnKS5jbGFzc0xpc3Qu',
    'YWRkKCdoaWRkZW4nKTsKICAgICQoJ3RvcEJhcicpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgnYXBwVmlldycpLmNsYXNzTGlzdC5yZW1v',
    'dmUoJ2hpZGRlbicpOwogICAgJCgnYm90dG9tTmF2JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICByZWZyZXNoU3RhdGUoKTsKICAgIGNsZWFy',
    'SW50ZXJ2YWwoc3RhdGVQb2xsVGltZXIpOwogICAgc3RhdGVQb2xsVGltZXIgPSBzZXRJbnRlcnZhbChyZWZyZXNoU3RhdGUsIDQwMDApOwogIH0KCiAgZnVu',
    'Y3Rpb24gcmVmcmVzaFN0YXRlKCl7CiAgICByZXR1cm4gYXBpKCcvYXBpL3N0YXRlJywge30pLnRoZW4oZnVuY3Rpb24oZGF0YSl7CiAgICAgIGlmICghZGF0',
    'YSB8fCAhZGF0YS5vaykgcmV0dXJuOwogICAgICBzdGF0ZSA9IGRhdGE7CiAgICAgICQoJ3N0YXR1c0RvdCcpLmNsYXNzTGlzdC5yZW1vdmUoJ29mZicpOwog',
    'ICAgICAkKCdzdGF0dXNTdWInKS50ZXh0Q29udGVudCA9IGRhdGEuYWN0aXZlQXBwID8gKCdBY3RpdmU6ICcgKyBkYXRhLmFjdGl2ZUFwcCkgOiAoJ1BsYXlP',
    'blRWIHYnICsgKGRhdGEudmVyc2lvbiB8fCAnJykpOwogICAgICBpZiAoJCgnbGl2ZVR2QmFyJykpICQoJ2xpdmVUdkJhcicpLmNsYXNzTGlzdC50b2dnbGUo',
    'J2hpZGRlbicsICFkYXRhLmxpdmVUdkFjdGl2ZSk7CiAgICAgIGlmICh0eXBlb2YgZGF0YS52b2x1bWUgPT09ICdudW1iZXInKSB7CiAgICAgICAgJCgndm9s',
    'U2xpZGVyJykudmFsdWUgPSBTdHJpbmcoZGF0YS52b2x1bWUpOwogICAgICAgICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gZGF0YS52b2x1bWUgKyAnJSc7',
    'CiAgICAgIH0KICAgICAgJCgnYnRuTXV0ZScpLnRleHRDb250ZW50ID0gZGF0YS5tdXRlZCA/ICdVbm11dGUnIDogJ011dGUnOwogICAgICBpZiAoc2VsVGFi',
    'ID49IChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGgpIHNlbFRhYiA9IDA7CiAgICAgIHJlbmRlckVkaXRvcigpOwogICAgfSkuY2F0Y2goZnVuY3Rpb24oKXsK',
    'ICAgICAgJCgnc3RhdHVzRG90JykuY2xhc3NMaXN0LmFkZCgnb2ZmJyk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIGRvTG9naW4oKXsKICAgIGlmIChsb2dp',
    'bkluRmxpZ2h0KSByZXR1cm47CiAgICB2YXIgcHdkID0gKCQoJ3Bhc3NJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICAkKCdsb2dpbkVycicpLnRl',
    'eHRDb250ZW50ID0gJyc7CiAgICBpZiAoIXB3ZCkgeyAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7IHJldHVybjsgfQogICAgbG9n',
    'aW5JbkZsaWdodCA9IHRydWU7CiAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gdHJ1ZTsKICAgIGFwaSgnL2FwaS9hdXRoJywgeyBwYXNzd29yZDogcHdk',
    'IH0pLnRoZW4oZnVuY3Rpb24ocmVzKXsKICAgICAgbG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gZmFsc2U7',
    'CiAgICAgIGlmIChyZXMgJiYgcmVzLm9rKSB7CiAgICAgICAgc2hvd0FwcCgpOwogICAgICB9IGVsc2UgaWYgKHJlcyAmJiByZXMuX3N0YXR1cyA9PT0gNDI5',
    'KSB7CiAgICAgICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9IFQudG9vTWFueTsKICAgICAgfSBlbHNlIHsKICAgICAgICAkKCdsb2dpbkVycicpLnRl',
    'eHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7CiAgICAgICAgJCgncGFzc0lucHV0JykuZm9jdXMoKTsKICAgICAgICAkKCdwYXNzSW5wdXQnKS5zZWxlY3QoKTsK',
    'ICAgICAgfQogICAgfSkuY2F0Y2goZnVuY3Rpb24oKXsKICAgICAgbG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVk',
    'ID0gZmFsc2U7CiAgICAgICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSBULndyb25nUGFzczsKICAgIH0pOwogIH0KCiAgLy8gVGFiIHN3aXRjaGVyCiAg',
    'dmFyIG5hdkJ0bnMgPSBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCcjYm90dG9tTmF2IGJ1dHRvbicpOwogIG5hdkJ0bnMuZm9yRWFjaChmdW5jdGlvbihi',
    'dG4pewogICAgYnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgdmFyIHRhcmdldCA9IGJ0bi5nZXRBdHRyaWJ1dGUoJ2Rh',
    'dGEtdGFiJyk7CiAgICAgIG5hdkJ0bnMuZm9yRWFjaChmdW5jdGlvbihiKXsgYi5jbGFzc0xpc3QudG9nZ2xlKCdhY3RpdmUnLCBiID09PSBidG4pOyB9KTsK',
    'ICAgICAgJCgndGFiS2InKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCB0YXJnZXQgIT09ICdrYicpOwogICAgICAkKCd0YWJSZW1vdGUnKS5jbGFzc0xp',
    'c3QudG9nZ2xlKCdoaWRkZW4nLCB0YXJnZXQgIT09ICdyZW1vdGUnKTsKICAgICAgJCgndGFiRWRpdG9yJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywg',
    'dGFyZ2V0ICE9PSAnZWRpdG9yJyk7CiAgICAgIGlmICh0YXJnZXQgPT09ICdlZGl0b3InKSByZWZyZXNoU3RhdGUoKTsKICAgIH0pOwogIH0pOwoKICAvLyBB',
    'dXRoIGV2ZW50cwogICQoJ2J0bkxvZ2luJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBkb0xvZ2luKTsKICAkKCdidG5TaG93UGFzcycpLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGxvZ2luUGFzc1Zpc2libGUgPSAhbG9naW5QYXNzVmlzaWJsZTsKICAgICQoJ3Bhc3NJbnB1dCcp',
    'LnR5cGUgPSBsb2dpblBhc3NWaXNpYmxlID8gJ3RleHQnIDogJ3Bhc3N3b3JkJzsKICAgICQoJ2J0blNob3dQYXNzJykudGV4dENvbnRlbnQgPSBsb2dpblBh',
    'c3NWaXNpYmxlID8gVC5oaWRlIDogVC5zaG93OwogIH0pOwogICQoJ3Bhc3NJbnB1dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2tleWRvd24nLCBmdW5jdGlvbihl',
    'KXsgaWYgKGUua2V5ID09PSAnRW50ZXInKSBkb0xvZ2luKCk7IH0pOwogICQoJ2J0bkxvZ291dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsKICAgIGFwaSgnL2FwaS9sb2dvdXQnLCB7fSkuZmluYWxseShmdW5jdGlvbigpeyBzaG93TG9naW4oJycpOyB9KTsKICB9KTsKCiAgLy8gS2V5Ym9h',
    'cmQgJiBQYXN0ZQogIGZ1bmN0aW9uIHNlbmRUeXBlZFRleHQoc2VuZEVudGVyKXsKICAgIHZhciBlbCA9IHBhc3NNb2RlID8gJCgna2JQYXNzJykgOiAkKCdr',
    'YlRleHQnKTsKICAgIHZhciB0eHQgPSBlbC52YWx1ZTsKICAgIGlmICghdHh0ICYmICFzZW5kRW50ZXIpIHJldHVybjsKICAgIGFwaSgnL2FwaS90eXBlJywg',
    'eyB0ZXh0OiB0eHQsIHNlbmRFbnRlcjogISFzZW5kRW50ZXIsIG1hc2tlZDogISFwYXNzTW9kZSB9KS50aGVuKGZ1bmN0aW9uKHIpewogICAgICBpZiAociAm',
    'JiByLm9rKSB7CiAgICAgICAgZWwudmFsdWUgPSAnJzsKICAgICAgICBzaG93VG9hc3QoVC5zZW50KTsKICAgICAgfQogICAgfSk7CiAgfQogICQoJ2J0blNl',
    'bmRUZXh0JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzZW5kVHlwZWRUZXh0KGZhbHNlKTsgfSk7CiAgJCgnYnRuU2VuZEVudGVy',
    'JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzZW5kVHlwZWRUZXh0KHRydWUpOyB9KTsKICAkKCdidG5DbGVhclRleHQnKS5hZGRF',
    'dmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7ICQoJ2tiVGV4dCcpLnZhbHVlID0gJyc7ICQoJ2tiUGFzcycpLnZhbHVlID0gJyc7IH0pOwogICQo',
    'J2J0blRvZ2dsZU1hc2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBwYXNzTW9kZSA9ICFwYXNzTW9kZTsKICAgICQoJ2ti',
    'VGV4dCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsIHBhc3NNb2RlKTsKICAgICQoJ2tiUGFzcycpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsICFw',
    'YXNzTW9kZSk7CiAgICAkKCdidG5Ub2dnbGVNYXNrJykudGV4dENvbnRlbnQgPSBwYXNzTW9kZSA/IFQucGxhaW5Nb2RlIDogVC5wYXNzTW9kZTsKICAgIChw',
    'YXNzTW9kZSA/ICQoJ2tiUGFzcycpIDogJCgna2JUZXh0JykpLmZvY3VzKCk7CiAgfSk7CiAgZG9jdW1lbnQucXVlcnlTZWxlY3RvckFsbCgnW2RhdGEta2V5',
    'XScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIGFwaSgnL2FwaS90',
    'eXBlJywgeyBzcGVjaWFsS2V5OiBidG4uZ2V0QXR0cmlidXRlKCdkYXRhLWtleScpIH0pOwogICAgfSk7CiAgfSk7CgogIC8vIFJlbW90ZSAmIFRvdWNocGFk',
    'CiAgZG9jdW1lbnQucXVlcnlTZWxlY3RvckFsbCgnW2RhdGEtbmF2XScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIGFwaSgnL2FwaS9uYXYnLCB7IGFjdGlvbjogYnRuLmdldEF0dHJpYnV0ZSgnZGF0YS1uYXYnKSB9KS50aGVu',
    'KGZ1bmN0aW9uKCl7CiAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDMwMCk7CiAgICAgIH0pOwogICAgfSk7CiAgfSk7CgogIHZhciBwYWQgPSAk',
    'KCd0b3VjaHBhZCcpOwogIHZhciB0QWN0aXZlID0gZmFsc2UsIHRMYXN0WCA9IDAsIHRMYXN0WSA9IDAsIHRTdGFydFggPSAwLCB0U3RhcnRZID0gMCwgdFN0',
    'YXJ0VGltZSA9IDAsIHRNYXhUb3VjaGVzID0gMDsKICB2YXIgYWNjWCA9IDAsIGFjY1kgPSAwLCBtb3ZlVGltZXIgPSBudWxsOwogIGZ1bmN0aW9uIGZsdXNo',
    'TW91c2VNb3ZlKCl7CiAgICBtb3ZlVGltZXIgPSBudWxsOwogICAgdmFyIGR4ID0gTWF0aC5yb3VuZChhY2NYKSwgZHkgPSBNYXRoLnJvdW5kKGFjY1kpOwog',
    'ICAgYWNjWCAtPSBkeDsgYWNjWSAtPSBkeTsKICAgIGlmIChkeCAhPT0gMCB8fCBkeSAhPT0gMCkgewogICAgICBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlv',
    'bjogJ21vdmUnLCBkeDogZHgsIGR5OiBkeSB9KTsKICAgIH0KICB9CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3RvdWNoc3RhcnQnLCBmdW5jdGlvbihlKXsK',
    'ICAgIGUucHJldmVudERlZmF1bHQoKTsKICAgIHRBY3RpdmUgPSB0cnVlOwogICAgdE1heFRvdWNoZXMgPSBNYXRoLm1heCh0TWF4VG91Y2hlcywgZS50b3Vj',
    'aGVzLmxlbmd0aCk7CiAgICB2YXIgcCA9IGUudG91Y2hlc1swXTsKICAgIHRMYXN0WCA9IHRTdGFydFggPSBwLmNsaWVudFg7CiAgICB0TGFzdFkgPSB0U3Rh',
    'cnRZID0gcC5jbGllbnRZOwogICAgdFN0YXJ0VGltZSA9IERhdGUubm93KCk7CiAgfSwgeyBwYXNzaXZlOiBmYWxzZSB9KTsKICBwYWQuYWRkRXZlbnRMaXN0',
    'ZW5lcigndG91Y2htb3ZlJywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0KCk7CiAgICBpZiAoIXRBY3RpdmUgfHwgZS50b3VjaGVzLmxlbmd0',
    'aCA9PT0gMCkgcmV0dXJuOwogICAgdmFyIHAgPSBlLnRvdWNoZXNbMF07CiAgICBhY2NYICs9IChwLmNsaWVudFggLSB0TGFzdFgpICogMS43NTsKICAgIGFj',
    'Y1kgKz0gKHAuY2xpZW50WSAtIHRMYXN0WSkgKiAxLjc1OwogICAgdExhc3RYID0gcC5jbGllbnRYOyB0TGFzdFkgPSBwLmNsaWVudFk7CiAgICBpZiAoIW1v',
    'dmVUaW1lcikgbW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0sIHsgcGFzc2l2ZTogZmFsc2UgfSk7CiAgcGFkLmFkZEV2',
    'ZW50TGlzdGVuZXIoJ3RvdWNoZW5kJywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0KCk7CiAgICBpZiAoZS50b3VjaGVzLmxlbmd0aCA+IDAp',
    'IHJldHVybjsKICAgIHRBY3RpdmUgPSBmYWxzZTsKICAgIHZhciBkdCA9IERhdGUubm93KCkgLSB0U3RhcnRUaW1lOwogICAgdmFyIGRpc3QgPSBNYXRoLmh5',
    'cG90KHRMYXN0WCAtIHRTdGFydFgsIHRMYXN0WSAtIHRTdGFydFkpOwogICAgaWYgKGR0IDwgMjQwICYmIGRpc3QgPCAxMCkgewogICAgICBhcGkoJy9hcGkv',
    'bW91c2UnLCB7IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9uOiB0TWF4VG91Y2hlcyA+PSAyID8gJ3JpZ2h0JyA6ICdsZWZ0JyB9KTsKICAgIH0KICAgIHRNYXhU',
    'b3VjaGVzID0gMDsKICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIC8vIERlc2t0b3AgcG9pbnRlciBmYWxsYmFjayBmb3IgdG91Y2hwYWQKICB2YXIgbURv',
    'd24gPSBmYWxzZTsKICBwYWQuYWRkRXZlbnRMaXN0ZW5lcignbW91c2Vkb3duJywgZnVuY3Rpb24oZSl7IG1Eb3duID0gdHJ1ZTsgdExhc3RYID0gdFN0YXJ0',
    'WCA9IGUuY2xpZW50WDsgdExhc3RZID0gdFN0YXJ0WSA9IGUuY2xpZW50WTsgdFN0YXJ0VGltZSA9IERhdGUubm93KCk7IH0pOwogIHdpbmRvdy5hZGRFdmVu',
    'dExpc3RlbmVyKCdtb3VzZW1vdmUnLCBmdW5jdGlvbihlKXsKICAgIGlmICghbURvd24pIHJldHVybjsKICAgIGFjY1ggKz0gKGUuY2xpZW50WCAtIHRMYXN0',
    'WCkgKiAxLjU7CiAgICBhY2NZICs9IChlLmNsaWVudFkgLSB0TGFzdFkpICogMS41OwogICAgdExhc3RYID0gZS5jbGllbnRYOyB0TGFzdFkgPSBlLmNsaWVu',
    'dFk7CiAgICBpZiAoIW1vdmVUaW1lcikgbW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0pOwogIHdpbmRvdy5hZGRFdmVu',
    'dExpc3RlbmVyKCdtb3VzZXVwJywgZnVuY3Rpb24oKXsKICAgIGlmICghbURvd24pIHJldHVybjsKICAgIG1Eb3duID0gZmFsc2U7CiAgICBpZiAoRGF0ZS5u',
    'b3coKSAtIHRTdGFydFRpbWUgPCAyMjAgJiYgTWF0aC5oeXBvdCh0TGFzdFggLSB0U3RhcnRYLCB0TGFzdFkgLSB0U3RhcnRZKSA8IDgpIHsKICAgICAgYXBp',
    'KCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGljaycsIGJ1dHRvbjogJ2xlZnQnIH0pOwogICAgfQogIH0pOwogICQoJ2J0bkxDbGljaycpLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGljaycsIGJ1dHRvbjogJ2xlZnQnIH0pOyB9KTsK',
    'ICAkKCdidG5SQ2xpY2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnY2xpY2sn',
    'LCBidXR0b246ICdyaWdodCcgfSk7IH0pOwogICQoJ2J0blNjcm9sbFVwJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9h',
    'cGkvbW91c2UnLCB7IGFjdGlvbjogJ3doZWVsJywgZGVsdGE6IDMgfSk7IH0pOwogICQoJ2J0blNjcm9sbERuJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2sn',
    'LCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ3doZWVsJywgZGVsdGE6IC0zIH0pOyB9KTsKCiAgLy8gVm9sdW1lCiAgdmFyIHZv',
    'bERlYm91bmNlID0gbnVsbDsKICAkKCd2b2xTbGlkZXInKS5hZGRFdmVudExpc3RlbmVyKCdpbnB1dCcsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IHBhcnNl',
    'SW50KHRoaXMudmFsdWUsIDEwKSB8fCAwOwogICAgJCgndm9sTGJsJykudGV4dENvbnRlbnQgPSB2ICsgJyUnOwogICAgY2xlYXJUaW1lb3V0KHZvbERlYm91',
    'bmNlKTsKICAgIHZvbERlYm91bmNlID0gc2V0VGltZW91dChmdW5jdGlvbigpeyBhcGkoJy9hcGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOyB9LCA5MCk7',
    'CiAgfSk7CiAgJCgnYnRuVm9sRG4nKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IE1hdGgubWF4KDAsIChwYXJz',
    'ZUludCgkKCd2b2xTbGlkZXInKS52YWx1ZSwgMTApIHx8IDApIC0gNSk7CiAgICAkKCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0cmluZyh2KTsgJCgndm9sTGJs',
    'JykudGV4dENvbnRlbnQgPSB2ICsgJyUnOwogICAgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2VudDogdiB9KTsKICB9KTsKICAkKCdidG5Wb2xVcCcpLmFk',
    'ZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHZhciB2ID0gTWF0aC5taW4oMTAwLCAocGFyc2VJbnQoJCgndm9sU2xpZGVyJykudmFs',
    'dWUsIDEwKSB8fCAwKSArIDUpOwogICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcodik7ICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gdiArICcl',
    'JzsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHBlcmNlbnQ6IHYgfSk7CiAgfSk7CiAgJCgnYnRuTXV0ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywg',
    'ZnVuY3Rpb24oKXsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHRvZ2dsZU11dGU6IHRydWUgfSkudGhlbihmdW5jdGlvbigpeyBzZXRUaW1lb3V0KHJlZnJl',
    'c2hTdGF0ZSwgMjUwKTsgfSk7CiAgfSk7CgogIC8vIFBvd2VyICgyLXN0ZXAgY29uZmlybWF0aW9uKQogIGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJ1tk',
    'YXRhLXBvd2VyXScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIHBl',
    'bmRpbmdQb3dlciA9IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtcG93ZXInKTsKICAgICAgJCgncG93ZXJDb25maXJtVHh0JykudGV4dENvbnRlbnQgPSBULmNv',
    'bmZpcm1Qb3dlciArICcgKCcgKyBidG4udGV4dENvbnRlbnQgKyAnKSc7CiAgICAgICQoJ3Bvd2VyQ29uZmlybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuUG93ZXJObycpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgcGVuZGluZ1Bvd2VyID0g',
    'Jyc7ICQoJ3Bvd2VyQ29uZmlybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9KTsKICAkKCdidG5Qb3dlclllcycpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsKICAgIGlmICghcGVuZGluZ1Bvd2VyKSByZXR1cm47CiAgICB2YXIgYWN0ID0gcGVuZGluZ1Bvd2VyOwogICAgcGVuZGluZ1Bv',
    'd2VyID0gJyc7CiAgICAkKCdwb3dlckNvbmZpcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgIGFwaSgnL2FwaS9wb3dlcicsIHsgYWN0aW9uOiBh',
    'Y3QgfSkudGhlbihmdW5jdGlvbigpeyBzaG93VG9hc3QoVC5zZW50KTsgfSk7CiAgfSk7CgogIC8vIFF1aWNrIEVkaXRvcgogIGZ1bmN0aW9uIGJ1aWxkU3dh',
    'dGNoZXMoKXsKICAgIHZhciBib3ggPSAkKCdhY2NlbnRTd2F0Y2hlcycpOwogICAgYm94LnRleHRDb250ZW50ID0gJyc7CiAgICBBQ0NFTlRTLmZvckVhY2go',
    'ZnVuY3Rpb24oaGV4KXsKICAgICAgdmFyIGIgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgYi50eXBlID0gJ2J1dHRvbic7CiAg',
    'ICAgIGIuY2xhc3NOYW1lID0gJ3N3JyArIChoZXgudG9Mb3dlckNhc2UoKSA9PT0gY2hvc2VuQWNjZW50LnRvTG93ZXJDYXNlKCkgPyAnIHNlbCcgOiAnJyk7',
    'CiAgICAgIGIuc3R5bGUuYmFja2dyb3VuZCA9IGhleDsKICAgICAgYi5zZXRBdHRyaWJ1dGUoJ2FyaWEtbGFiZWwnLCBoZXgpOwogICAgICBiLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgY2hvc2VuQWNjZW50ID0gaGV4OyBidWlsZFN3YXRjaGVzKCk7IH0pOwogICAgICBib3guYXBwZW5kQ2hp',
    'bGQoYik7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIHJlbmRlckVkaXRvcigpewogICAgdmFyIHRhYnMgPSBzdGF0ZS50YWJzIHx8IFtdOwogICAgdmFyIGJh',
    'ciA9ICQoJ2NhdEJhcicpOwogICAgYmFyLnRleHRDb250ZW50ID0gJyc7CiAgICB0YWJzLmZvckVhY2goZnVuY3Rpb24odGFiLCBpZHgpewogICAgICB2YXIg',
    'YiA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBiLmNsYXNzTmFtZSA9ICdjaGlwJyArIChpZHggPT09IHNlbFRhYiA/ICcgYWN0',
    'aXZlJyA6ICcnKTsKICAgICAgYi50ZXh0Q29udGVudCA9IHRhYi5sYWJlbCB8fCAoJ1RhYiAnICsgKGlkeCArIDEpKTsKICAgICAgYi5hZGRFdmVudExpc3Rl',
    'bmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHNlbFRhYiA9IGlkeDsgcmVuZGVyRWRpdG9yKCk7IH0pOwogICAgICBiYXIuYXBwZW5kQ2hpbGQoYik7CiAgICB9',
    'KTsKICAgICQoJ2J0bkNhdERlbCcpLmRpc2FibGVkID0gdGFicy5sZW5ndGggPD0gMTsKICAgICQoJ2J0bkNhdExlZnQnKS5kaXNhYmxlZCA9IHNlbFRhYiA8',
    'PSAwOwogICAgJCgnYnRuQ2F0UmlnaHQnKS5kaXNhYmxlZCA9IHNlbFRhYiA+PSB0YWJzLmxlbmd0aCAtIDE7CgogICAgdmFyIGxpc3QgPSAkKCd0aWxlTGlz',
    'dCcpOwogICAgbGlzdC50ZXh0Q29udGVudCA9ICcnOwogICAgdmFyIGN1clRhYiA9IHRhYnNbc2VsVGFiXTsKICAgIGlmICghY3VyVGFiKSByZXR1cm47CiAg',
    'ICB2YXIgaXRlbXMgPSBjdXJUYWIuaXRlbXMgfHwgW107CiAgICBpZiAoaXRlbXMubGVuZ3RoID09PSAwKSB7CiAgICAgIHZhciBlbXB0eSA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ3AnKTsKICAgICAgZW1wdHkuY2xhc3NOYW1lID0gJ211dGVkJzsKICAgICAgZW1wdHkudGV4dENvbnRlbnQgPSAnTm8gdGlsZXMg',
    'aW4gdGhpcyBjYXRlZ29yeSB5ZXQuJzsKICAgICAgbGlzdC5hcHBlbmRDaGlsZChlbXB0eSk7CiAgICAgIHJldHVybjsKICAgIH0KICAgIGl0ZW1zLmZvckVh',
    'Y2goZnVuY3Rpb24oaXQsIGlkeCl7CiAgICAgIHZhciByb3cgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgcm93LmNsYXNzTmFtZSA9',
    'ICd0aWxlLWl0ZW0nOwoKICAgICAgdmFyIHN3ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN3LmNsYXNzTmFtZSA9ICd0aWxlLXN3',
    'YXRjaCc7CiAgICAgIHN3LnN0eWxlLmJhY2tncm91bmQgPSBpdC5hY2NlbnRDb2xvciB8fCAnIzM4YmRmOCc7CiAgICAgIHJvdy5hcHBlbmRDaGlsZChzdyk7',
    'CgogICAgICB2YXIgbWV0YSA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBtZXRhLmNsYXNzTmFtZSA9ICd0aWxlLW1ldGEnOwogICAg',
    'ICB2YXIgdGl0bGVFbCA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICB0aXRsZUVsLmNsYXNzTmFtZSA9ICd0aWxlLXRpdGxlJzsKICAg',
    'ICAgdGl0bGVFbC50ZXh0Q29udGVudCA9IGl0LnRpdGxlIHx8ICdBcHAnOwogICAgICB2YXIgYmRnID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnc3Bhbicp',
    'OwogICAgICBiZGcuY2xhc3NOYW1lID0gJ2JhZGdlJzsKICAgICAgYmRnLnRleHRDb250ZW50ID0gKGl0LmtpbmQgfHwgJ2FwcCcpICsgJyDCtyAnICsgKGl0',
    'LnRpbGVTaXplIHx8ICcxeDEnKTsKICAgICAgdGl0bGVFbC5hcHBlbmRDaGlsZChiZGcpOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHRpdGxlRWwpOwoKICAg',
    'ICAgdmFyIHN1YkVsID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN1YkVsLmNsYXNzTmFtZSA9ICd0aWxlLXN1Yic7CiAgICAgIHN1',
    'YkVsLnRleHRDb250ZW50ID0gaXQucHdhVXJsIHx8IGl0LnN1YnRpdGxlIHx8ICcnOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHN1YkVsKTsKICAgICAgcm93',
    'LmFwcGVuZENoaWxkKG1ldGEpOwoKICAgICAgdmFyIGFjdGlvbnMgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgYWN0aW9ucy5jbGFz',
    'c05hbWUgPSAncm93JzsKICAgICAgYWN0aW9ucy5zdHlsZS5nYXAgPSAnNHB4JzsKCiAgICAgIHZhciB1cEJ0biA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQo',
    'J2J1dHRvbicpOwogICAgICB1cEJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICB1cEJ0bi50ZXh0Q29udGVudCA9ICfilrInOwogICAgICB1cEJ0bi5kaXNh',
    'YmxlZCA9IGlkeCA9PT0gMDsKICAgICAgdXBCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAgIGFwaSgnL2FwaS9lZGl0',
    'b3IvdGlsZS1tb3ZlJywgeyB0YWJJbmRleDogc2VsVGFiLCBmcm9tSW5kZXg6IGlkeCwgdG9JbmRleDogaWR4IC0gMSB9KS50aGVuKGZ1bmN0aW9uKCl7IHNl',
    'dFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyMjApOyB9KTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5kQ2hpbGQodXBCdG4pOwoKICAgICAgdmFyIGRu',
    'QnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGRuQnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAgICAgIGRuQnRuLnRleHRDb250',
    'ZW50ID0gJ+KWvCc7CiAgICAgIGRuQnRuLmRpc2FibGVkID0gaWR4ID09PSBpdGVtcy5sZW5ndGggLSAxOwogICAgICBkbkJ0bi5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgYXBpKCcvYXBpL2VkaXRvci90aWxlLW1vdmUnLCB7IHRhYkluZGV4OiBzZWxUYWIsIGZyb21JbmRleDog',
    'aWR4LCB0b0luZGV4OiBpZHggKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDIyMCk7IH0pOwogICAgICB9KTsKICAg',
    'ICAgYWN0aW9ucy5hcHBlbmRDaGlsZChkbkJ0bik7CgogICAgICB2YXIgY292QnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAg',
    'IGNvdkJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICBjb3ZCdG4udGV4dENvbnRlbnQgPSAn8J+WvCc7CiAgICAgIGNvdkJ0bi5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgY292ZXJVcGxvYWRUYXJnZXQgPSB7IHRhYkluZGV4OiBzZWxUYWIsIGl0ZW1JZDogaXQuaWQgfTsKICAg',
    'ICAgICAkKCdjb3ZlckZpbGUnKS52YWx1ZSA9ICcnOwogICAgICAgICQoJ2NvdmVyRmlsZScpLmNsaWNrKCk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFw',
    'cGVuZENoaWxkKGNvdkJ0bik7CgogICAgICB2YXIgZWRCdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgZWRCdG4uY2xhc3NO',
    'YW1lID0gJ3NtJzsKICAgICAgZWRCdG4udGV4dENvbnRlbnQgPSAn4pyOJzsKICAgICAgZWRCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlv',
    'bigpeyBvcGVuVGlsZUZvcm0oaXQpOyB9KTsKICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZChlZEJ0bik7CgogICAgICB2YXIgZGVsQnRuID0gZG9jdW1lbnQu',
    'Y3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGRlbEJ0bi5jbGFzc05hbWUgPSAnc20gZGFuZ2VyJzsKICAgICAgZGVsQnRuLnRleHRDb250ZW50ID0g',
    'J+KclSc7CiAgICAgIGRlbEJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgaWYgKGRlbEJ0bi5nZXRBdHRyaWJ1dGUo',
    'J2RhdGEtYXJtJykgIT09ICcxJykgewogICAgICAgICAgZGVsQnRuLnNldEF0dHJpYnV0ZSgnZGF0YS1hcm0nLCAnMScpOwogICAgICAgICAgZGVsQnRuLnRl',
    'eHRDb250ZW50ID0gJz8nOwogICAgICAgICAgc2V0VGltZW91dChmdW5jdGlvbigpeyBkZWxCdG4ucmVtb3ZlQXR0cmlidXRlKCdkYXRhLWFybScpOyBkZWxC',
    'dG4udGV4dENvbnRlbnQgPSAn4pyVJzsgfSwgMzAwMCk7CiAgICAgICAgICByZXR1cm47CiAgICAgICAgfQogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGls',
    'ZS1kZWxldGUnLCB7IHRhYkluZGV4OiBzZWxUYWIsIGl0ZW1JZDogaXQuaWQgfSkudGhlbihmdW5jdGlvbigpewogICAgICAgICAgc2hvd1RvYXN0KFQuc2F2',
    'ZWQpOwogICAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0MCk7CiAgICAgICAgfSk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENo',
    'aWxkKGRlbEJ0bik7CgogICAgICByb3cuYXBwZW5kQ2hpbGQoYWN0aW9ucyk7CiAgICAgIGxpc3QuYXBwZW5kQ2hpbGQocm93KTsKICAgIH0pOwogIH0KCiAg',
    'ZnVuY3Rpb24gb3BlblRpbGVGb3JtKGl0ZW0pewogICAgZWRpdGluZ1RpbGVJZCA9IGl0ZW0gPyBpdGVtLmlkIDogJyc7CiAgICBlZGl0aW5nVGlsZUtpbmQg',
    'PSBpdGVtID8gKGl0ZW0ua2luZCB8fCAncHdhJykgOiAncHdhJzsKICAgICQoJ2ZUaXRsZScpLnZhbHVlID0gaXRlbSA/IChpdGVtLnRpdGxlIHx8ICcnKSA6',
    'ICcnOwogICAgJCgnZlN1YicpLnZhbHVlID0gaXRlbSA/IChpdGVtLnN1YnRpdGxlIHx8ICcnKSA6ICcnOwogICAgJCgnZlVybCcpLnZhbHVlID0gaXRlbSA/',
    'IChpdGVtLnB3YVVybCB8fCAnJykgOiAnaHR0cHM6Ly8nOwogICAgJCgnZlNpemUnKS52YWx1ZSA9IGl0ZW0gPyAoaXRlbS50aWxlU2l6ZSB8fCAnMXgxJykg',
    'OiAnMXgxJzsKICAgICQoJ2ZJc28nKS52YWx1ZSA9IChpdGVtICYmIGl0ZW0ucHdhSXNvbGF0ZWRQcm9maWxlID09PSBmYWxzZSkgPyAnMCcgOiAnMSc7CiAg',
    'ICBjaG9zZW5BY2NlbnQgPSAoaXRlbSAmJiBpdGVtLmFjY2VudENvbG9yKSA/IGl0ZW0uYWNjZW50Q29sb3IgOiAnIzM4YmRmOCc7CiAgICB2YXIgaXNQd2Eg',
    'PSBlZGl0aW5nVGlsZUtpbmQgPT09ICdwd2EnOwogICAgJCgndXJsRmllbGQnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhaXNQd2EpOwogICAgJCgn',
    'aXNvRmllbGQnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhaXNQd2EpOwogICAgYnVpbGRTd2F0Y2hlcygpOwogICAgJCgndGlsZUZvcm0nKS5jbGFz',
    'c0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2ZUaXRsZScpLmZvY3VzKCk7CiAgfQoKICAkKCdidG5BZGRUaWxlJykuYWRkRXZlbnRMaXN0ZW5lcign',
    'Y2xpY2snLCBmdW5jdGlvbigpeyBvcGVuVGlsZUZvcm0obnVsbCk7IH0pOwogICQoJ2J0blRpbGVDYW5jZWwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7ICQoJ3RpbGVGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7IH0pOwogICQoJ2J0blRpbGVTYXZlJykuYWRkRXZlbnRMaXN0ZW5l',
    'cignY2xpY2snLCBmdW5jdGlvbigpewogICAgdmFyIHRpdGxlID0gKCQoJ2ZUaXRsZScpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICBpZiAoIXRpdGxlKSBy',
    'ZXR1cm47CiAgICB2YXIgcGF5bG9hZCA9IHsKICAgICAgdGFiSW5kZXg6IHNlbFRhYiwKICAgICAgaXRlbUlkOiBlZGl0aW5nVGlsZUlkLAogICAgICB0aXRs',
    'ZTogdGl0bGUsCiAgICAgIHN1YnRpdGxlOiAoJCgnZlN1YicpLnZhbHVlIHx8ICcnKS50cmltKCksCiAgICAgIHRpbGVTaXplOiAkKCdmU2l6ZScpLnZhbHVl',
    'LAogICAgICBhY2NlbnRDb2xvcjogY2hvc2VuQWNjZW50LAogICAgICBwd2FVcmw6IGVkaXRpbmdUaWxlS2luZCA9PT0gJ3B3YScgPyAoJCgnZlVybCcpLnZh',
    'bHVlIHx8ICcnKS50cmltKCkgOiAnJywKICAgICAgcHdhSXNvbGF0ZWRQcm9maWxlOiAkKCdmSXNvJykudmFsdWUgPT09ICcxJwogICAgfTsKICAgIGFwaSgn',
    'L2FwaS9lZGl0b3IvdGlsZScsIHBheWxvYWQpLnRoZW4oZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICAkKCd0aWxlRm9ybScp',
    'LmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgICAgIHNob3dUb2FzdChULnNhdmVkKTsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYw',
    'KTsKICAgICAgfSBlbHNlIGlmIChyICYmIHIuZXJyb3IpIHsKICAgICAgICBzaG93VG9hc3Qoci5lcnJvcik7CiAgICAgIH0KICAgIH0pOwogIH0pOwoKICAv',
    'LyBDYXRlZ29yeSBlZGl0b3IgYWN0aW9ucwogICQoJ2J0bkFkZENhdCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGNhdEZv',
    'cm1Nb2RlID0gJ2FkZCc7CiAgICAkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSA9ICcnOwogICAgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgJCgnY2F0TmFtZUlucHV0JykuZm9jdXMoKTsKICB9KTsKICAkKCdidG5DYXRSZW5hbWUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1',
    'bmN0aW9uKCl7CiAgICB2YXIgY3VyID0gKHN0YXRlLnRhYnMgfHwgW10pW3NlbFRhYl07CiAgICBpZiAoIWN1cikgcmV0dXJuOwogICAgY2F0Rm9ybU1vZGUg',
    'PSAncmVuYW1lJzsKICAgICQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlID0gY3VyLmxhYmVsIHx8ICcnOwogICAgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5yZW1v',
    'dmUoJ2hpZGRlbicpOwogICAgJCgnY2F0TmFtZUlucHV0JykuZm9jdXMoKTsKICB9KTsKICAkKCdidG5DYXRDYW5jZWwnKS5hZGRFdmVudExpc3RlbmVyKCdj',
    'bGljaycsIGZ1bmN0aW9uKCl7ICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgnYnRuQ2F0U2F2ZScpLmFkZEV2ZW50TGlz',
    'dGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHZhciBuYW1lID0gKCQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICBpZiAo',
    'IW5hbWUpIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiJywgeyBtb2RlOiBjYXRGb3JtTW9kZSwgdGFiSW5kZXg6IHNlbFRhYiwgbGFiZWw6IG5h',
    'bWUgfSkudGhlbihmdW5jdGlvbihyKXsKICAgICAgaWYgKHIgJiYgci5vaykgewogICAgICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4n',
    'KTsKICAgICAgICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgICAgaWYgKGNhdEZvcm1Nb2RlID09PSAnYWRkJykgc2VsVGFiID0gKHN0YXRlLnRhYnMgfHwg',
    'W10pLmxlbmd0aDsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgICAgfQogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0TGVmdCcp',
    'LmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGlmIChzZWxUYWIgPD0gMCkgcmV0dXJuOwogICAgYXBpKCcvYXBpL2VkaXRvci90',
    'YWItbW92ZScsIHsgZnJvbUluZGV4OiBzZWxUYWIsIHRvSW5kZXg6IHNlbFRhYiAtIDEgfSkudGhlbihmdW5jdGlvbigpewogICAgICBzZWxUYWIgLT0gMTsg',
    'c2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0MCk7CiAgICB9KTsKICB9KTsKICAkKCdidG5DYXRSaWdodCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywg',
    'ZnVuY3Rpb24oKXsKICAgIGlmIChzZWxUYWIgPj0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0aCAtIDEpIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3Iv',
    'dGFiLW1vdmUnLCB7IGZyb21JbmRleDogc2VsVGFiLCB0b0luZGV4OiBzZWxUYWIgKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgc2VsVGFiICs9IDE7',
    'IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNDApOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0RGVsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpewogICAgaWYgKChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGggPD0gMSkgcmV0dXJuOwogICAgaWYgKCQoJ2J0bkNhdERlbCcpLmdldEF0dHJp',
    'YnV0ZSgnZGF0YS1hcm0nKSAhPT0gJzEnKSB7CiAgICAgICQoJ2J0bkNhdERlbCcpLnNldEF0dHJpYnV0ZSgnZGF0YS1hcm0nLCAnMScpOwogICAgICAkKCdi',
    'dG5DYXREZWwnKS50ZXh0Q29udGVudCA9IFQuY29uZmlybURlbDsKICAgICAgc2V0VGltZW91dChmdW5jdGlvbigpeyAkKCdidG5DYXREZWwnKS5yZW1vdmVB',
    'dHRyaWJ1dGUoJ2RhdGEtYXJtJyk7ICQoJ2J0bkNhdERlbCcpLnRleHRDb250ZW50ID0gJ0RlbGV0ZSc7IH0sIDMwMDApOwogICAgICByZXR1cm47CiAgICB9',
    'CiAgICAkKCdidG5DYXREZWwnKS5yZW1vdmVBdHRyaWJ1dGUoJ2RhdGEtYXJtJyk7CiAgICAkKCdidG5DYXREZWwnKS50ZXh0Q29udGVudCA9ICdEZWxldGUn',
    'OwogICAgYXBpKCcvYXBpL2VkaXRvci90YWItZGVsZXRlJywgeyB0YWJJbmRleDogc2VsVGFiIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgaWYgKHNlbFRh',
    'YiA+IDApIHNlbFRhYiAtPSAxOwogICAgICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNjApOwogICAgfSk7',
    'CiAgfSk7CgogIC8vIEltYWdlIHVwbG9hZCBoZWxwZXIgKHJlc2l6ZXMgbGFyZ2UgY2FtZXJhIHBob3RvcyBjbGllbnQtc2lkZSBpbnRvIGNyaXNwIEpQRUcv',
    'UE5HIDwgMk1CKQogIGZ1bmN0aW9uIHVwbG9hZEltYWdlRmlsZShmaWxlLCB0YXJnZXQsIGV4dHJhKXsKICAgIGlmICghZmlsZSkgcmV0dXJuOwogICAgdmFy',
    'IHJlYWRlciA9IG5ldyBGaWxlUmVhZGVyKCk7CiAgICByZWFkZXIub25sb2FkID0gZnVuY3Rpb24oKXsKICAgICAgdmFyIGltZyA9IG5ldyBJbWFnZSgpOwog',
    'ICAgICBpbWcub25sb2FkID0gZnVuY3Rpb24oKXsKICAgICAgICB2YXIgbWF4RGltID0gdGFyZ2V0ID09PSAnd2FsbHBhcGVyJyA/IDE5MjAgOiAxMDI0Owog',
    'ICAgICAgIHZhciB3ID0gaW1nLm5hdHVyYWxXaWR0aCB8fCBpbWcud2lkdGgsIGggPSBpbWcubmF0dXJhbEhlaWdodCB8fCBpbWcuaGVpZ2h0OwogICAgICAg',
    'IGlmICh3ID4gbWF4RGltIHx8IGggPiBtYXhEaW0pIHsKICAgICAgICAgIHZhciByYXRpbyA9IE1hdGgubWluKG1heERpbSAvIHcsIG1heERpbSAvIGgpOwog',
    'ICAgICAgICAgdyA9IE1hdGgubWF4KDEsIE1hdGgucm91bmQodyAqIHJhdGlvKSk7CiAgICAgICAgICBoID0gTWF0aC5tYXgoMSwgTWF0aC5yb3VuZChoICog',
    'cmF0aW8pKTsKICAgICAgICB9CiAgICAgICAgdmFyIGNhbnZhcyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2NhbnZhcycpOwogICAgICAgIGNhbnZhcy53',
    'aWR0aCA9IHc7IGNhbnZhcy5oZWlnaHQgPSBoOwogICAgICAgIHZhciBjdHggPSBjYW52YXMuZ2V0Q29udGV4dCgnMmQnKTsKICAgICAgICBjdHguZHJhd0lt',
    'YWdlKGltZywgMCwgMCwgdywgaCk7CiAgICAgICAgdmFyIGlzUG5nID0gZmlsZS50eXBlID09PSAnaW1hZ2UvcG5nJyAmJiB0YXJnZXQgPT09ICdjb3Zlcic7',
    'CiAgICAgICAgdmFyIGRhdGFVcmwgPSBpc1BuZyA/IGNhbnZhcy50b0RhdGFVUkwoJ2ltYWdlL3BuZycpIDogY2FudmFzLnRvRGF0YVVSTCgnaW1hZ2UvanBl',
    'ZycsIDAuODgpOwogICAgICAgIHZhciBjb21tYSA9IGRhdGFVcmwuaW5kZXhPZignLCcpOwogICAgICAgIHZhciBiNjQgPSBjb21tYSA+PSAwID8gZGF0YVVy',
    'bC5zbGljZShjb21tYSArIDEpIDogZGF0YVVybDsKICAgICAgICB2YXIgcGF5bG9hZCA9IE9iamVjdC5hc3NpZ24oeyB0YXJnZXQ6IHRhcmdldCwgZGF0YUJh',
    'c2U2NDogYjY0IH0sIGV4dHJhIHx8IHt9KTsKICAgICAgICBhcGkoJy9hcGkvdXBsb2FkJywgcGF5bG9hZCkudGhlbihmdW5jdGlvbihyKXsKICAgICAgICAg',
    'IGlmIChyICYmIHIub2spIHsKICAgICAgICAgICAgc2hvd1RvYXN0KFQudXBsb2FkZWQpOwogICAgICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwg',
    'MzUwKTsKICAgICAgICAgIH0gZWxzZSBpZiAociAmJiByLmVycm9yKSB7CiAgICAgICAgICAgIHNob3dUb2FzdChyLmVycm9yKTsKICAgICAgICAgIH0KICAg',
    'ICAgICB9KS5jYXRjaChmdW5jdGlvbigpe30pOwogICAgICB9OwogICAgICBpbWcuc3JjID0gcmVhZGVyLnJlc3VsdDsKICAgIH07CiAgICByZWFkZXIucmVh',
    'ZEFzRGF0YVVSTChmaWxlKTsKICB9CgogICQoJ2J0blBpY2tXYWxsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyAkKCd3YWxsRmls',
    'ZScpLnZhbHVlID0gJyc7ICQoJ3dhbGxGaWxlJykuY2xpY2soKTsgfSk7CiAgJCgnd2FsbEZpbGUnKS5hZGRFdmVudExpc3RlbmVyKCdjaGFuZ2UnLCBmdW5j',
    'dGlvbigpewogICAgaWYgKHRoaXMuZmlsZXMgJiYgdGhpcy5maWxlc1swXSkgdXBsb2FkSW1hZ2VGaWxlKHRoaXMuZmlsZXNbMF0sICd3YWxscGFwZXInLCB7',
    'fSk7CiAgfSk7CiAgJCgnY292ZXJGaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2hhbmdlJywgZnVuY3Rpb24oKXsKICAgIGlmICh0aGlzLmZpbGVzICYmIHRo',
    'aXMuZmlsZXNbMF0gJiYgY292ZXJVcGxvYWRUYXJnZXQpIHsKICAgICAgdXBsb2FkSW1hZ2VGaWxlKHRoaXMuZmlsZXNbMF0sICdjb3ZlcicsIGNvdmVyVXBs',
    'b2FkVGFyZ2V0KTsKICAgIH0KICB9KTsKCiAgLy8gQm9vdAogIGFwcGx5TG9jYWxlKCk7CiAgYXBpKCcvYXBpL2luZm8nKS50aGVuKGZ1bmN0aW9uKGluZm8p',
    'ewogICAgaWYgKGluZm8gJiYgaW5mby5hdXRoZW50aWNhdGVkKSB7CiAgICAgIHNob3dBcHAoKTsKICAgIH0gZWxzZSB7CiAgICAgIHNob3dMb2dpbignJyk7',
    'CiAgICB9CiAgfSkuY2F0Y2goZnVuY3Rpb24oKXsgc2hvd0xvZ2luKCcnKTsgfSk7Cn0pKCk7Cjwvc2NyaXB0Pgo8L2JvZHk+CjwvaHRtbD4K'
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
          if Pos('PLAYONTV-COMPANION-PROTO:6', Result) = 0 then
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

  function ServeBinaryAsset(const AFilePath, AMimeType: string): Boolean;
  var
    MS: TMemoryStream;
  begin
    Result := False;
    if (AFilePath = '') or (not FileExists(AFilePath)) then Exit;
    MS := TMemoryStream.Create;
    try
      MS.LoadFromFile(AFilePath);
      if MS.Size <= 0 then
      begin
        MS.Free;
        Exit;
      end;
      MS.Position := 0;
      AResponse.SetCustomHeader('Cache-Control', 'public, max-age=86400');
      AResponse.Code := 200;
      AResponse.ContentType := AMimeType;
      AResponse.ContentLength := MS.Size;
      AResponse.ContentStream := MS;
      AResponse.FreeContentStream := True;
      Result := True;
    except
      MS.Free;
      Result := False;
    end;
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

  // Strictly validate Host & Origin headers (blocks DNS rebinding and cross-site LAN attacks)
  if not IsHostAndOriginAllowed(ARequest, Path) then
  begin
    SendJson(403, '{"ok":false,"error":"Origin not allowed"}');
    Exit;
  end;

  // Serve PlayOnTV app icons & PWA Web App Manifest for browser bookmarks and smartphone Home Screen shortcuts
  if Method = 'GET' then
  begin
    if (Path = '/icon.png') or (Path = '/apple-touch-icon.png') or (Path = '/apple-touch-icon-precomposed.png') then
    begin
      if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.png'), 'image/png') then
      begin
        AResponse.Code := 404;
        AResponse.Content := '';
      end;
      Exit;
    end;
    if Path = '/icon.svg' then
    begin
      if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.svg'), 'image/svg+xml') then
      begin
        AResponse.Code := 404;
        AResponse.Content := '';
      end;
      Exit;
    end;
    if Path = '/favicon.ico' then
    begin
      if not ServeBinaryAsset(FindBundledResourcePath('PlayOnTV.ico'), 'image/x-icon') then
        if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.png'), 'image/png') then
        begin
          AResponse.Code := 204;
          AResponse.Content := '';
        end;
      Exit;
    end;
    if Path = '/manifest.json' then
    begin
      AResponse.SetCustomHeader('Cache-Control', 'public, max-age=86400');
      AResponse.Code := 200;
      AResponse.ContentType := 'application/manifest+json; charset=utf-8';
      AResponse.Content :=
        '{"name":"PlayOnTV Companion","short_name":"PlayOnTV","start_url":"/","display":"standalone",' +
        '"background_color":"#0b0d14","theme_color":"#0b0d14","icons":[' +
        '{"src":"/icon.png","sizes":"256x256","type":"image/png","purpose":"any maskable"},' +
        '{"src":"/icon.svg","sizes":"any","type":"image/svg+xml"}]}';
      Exit;
    end;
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
