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
  EMBEDDED_COMPANION_B64: array[0..504] of string = (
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
    'dGVtczpjZW50ZXI7anVzdGlmeS1jb250ZW50OmNlbnRlcjt9Ci5kcGFkIGJ1dHRvbi5zbXtmb250LXNpemU6MTNweDtwYWRkaW5nOjZweDtiYWNrZ3JvdW5k',
    'OnJnYmEoMjU1LDI1NSwyNTUsLjA0NSk7Ym9yZGVyLWNvbG9yOnJnYmEoMjU1LDI1NSwyNTUsLjEyKTtjb2xvcjojY2JkNWUxO30KLmRwYWQgLm9rYnRue2Jh',
    'Y2tncm91bmQ6dmFyKC0tYWNjKTtjb2xvcjojMDYxMzFmO2ZvbnQtc2l6ZToxNnB4O2ZvbnQtd2VpZ2h0OjgwMDt9Ci5ncmlkMntkaXNwbGF5OmdyaWQ7Z3Jp',
    'ZC10ZW1wbGF0ZS1jb2x1bW5zOjFmciAxZnI7Z2FwOjhweDt9Ci5ncmlkM3tkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFm',
    'cik7Z2FwOjhweDt9Ci5ncmlkNHtkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCg0LDFmcik7Z2FwOjhweDt9Ci5jaGlwYmFye2Rp',
    'c3BsYXk6ZmxleDtnYXA6OHB4O292ZXJmbG93LXg6YXV0bztwYWRkaW5nLWJvdHRvbTo2cHg7bWFyZ2luLWJvdHRvbToxMHB4O30KLmNoaXB7d2hpdGUtc3Bh',
    'Y2U6bm93cmFwO3BhZGRpbmc6OHB4IDE0cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDtiYWNrZ3JvdW5kOnZhcigtLWJnMyk7fQouY2hp',
    'cC5hY3RpdmV7YmFja2dyb3VuZDp2YXIoLS1hY2MpO2NvbG9yOiMwNjEzMWY7Ym9yZGVyLWNvbG9yOnRyYW5zcGFyZW50O30KLnRpbGUtaXRlbXtkaXNwbGF5',
    'OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2dhcDoxMHB4O3BhZGRpbmc6MTFweDtib3JkZXItcmFkaXVzOjEycHg7YmFja2dyb3VuZDojMGYxMzIwO2JvcmRl',
    'cjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTttYXJnaW4tYm90dG9tOjhweDt9Ci50aWxlLXN3YXRjaHt3aWR0aDoxMHB4O2hlaWdodDo0MnB4O2JvcmRlci1y',
    'YWRpdXM6NnB4O2ZsZXgtc2hyaW5rOjA7fQoudGlsZS1tZXRhe2ZsZXg6MTttaW4td2lkdGg6MDt9Ci50aWxlLXRpdGxle2ZvbnQtd2VpZ2h0OjcwMDtmb250',
    'LXNpemU6MTRweDt3aGl0ZS1zcGFjZTpub3dyYXA7b3ZlcmZsb3c6aGlkZGVuO3RleHQtb3ZlcmZsb3c6ZWxsaXBzaXM7fQoudGlsZS1zdWJ7Zm9udC1zaXpl',
    'OjEycHg7Y29sb3I6dmFyKC0tbXV0ZWQpO3doaXRlLXNwYWNlOm5vd3JhcDtvdmVyZmxvdzpoaWRkZW47dGV4dC1vdmVyZmxvdzplbGxpcHNpczt9Ci5iYWRn',
    'ZXtkaXNwbGF5OmlubGluZS1ibG9jaztwYWRkaW5nOjJweCA3cHg7Ym9yZGVyLXJhZGl1czo2cHg7Zm9udC1zaXplOjEwcHg7Zm9udC13ZWlnaHQ6NzAwO3Rl',
    'eHQtdHJhbnNmb3JtOnVwcGVyY2FzZTtiYWNrZ3JvdW5kOnJnYmEoNTYsMTg5LDI0OCwuMTYpO2NvbG9yOnZhcigtLWFjYyk7bWFyZ2luLWxlZnQ6NnB4O30K',
    'LnN3YXRjaGVze2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2ZsZXgtd3JhcDp3cmFwO21hcmdpbjo4cHggMDt9Ci5zd3t3aWR0aDozMHB4O2hlaWdodDozMHB4O2Jv',
    'cmRlci1yYWRpdXM6NTAlO2JvcmRlcjoycHggc29saWQgdHJhbnNwYXJlbnQ7cGFkZGluZzowO30KLnN3LnNlbHtib3JkZXItY29sb3I6I2ZmZjt0cmFuc2Zv',
    'cm06c2NhbGUoMS4xMik7fQouZmllbGR7bWFyZ2luLWJvdHRvbToxMHB4O30KLmZpZWxkIGxhYmVse2Rpc3BsYXk6YmxvY2s7Zm9udC1zaXplOjEycHg7Y29s',
    'b3I6dmFyKC0tbXV0ZWQpO21hcmdpbi1ib3R0b206NHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci50b2FzdHtwb3NpdGlvbjpmaXhlZDt0b3A6NjhweDtsZWZ0OjUw',
    'JTt0cmFuc2Zvcm06dHJhbnNsYXRlWCgtNTAlKTtiYWNrZ3JvdW5kOiMxZTI5M2I7Y29sb3I6I2ZmZjtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWFjYyk7cGFk',
    'ZGluZzoxMHB4IDE4cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDtmb250LXdlaWdodDo2MDA7ei1pbmRleDo1MDtib3gtc2hhZG93OjAg',
    'OHB4IDI0cHggcmdiYSgwLDAsMCwuNDUpO29wYWNpdHk6MDtwb2ludGVyLWV2ZW50czpub25lO3RyYW5zaXRpb246b3BhY2l0eSAuMnM7fQoudG9hc3Quc2hv',
    'd3tvcGFjaXR5OjE7fQoudm9sLXJhbmdle2FjY2VudC1jb2xvcjp2YXIoLS1hY2MpO3BhZGRpbmc6MDtoZWlnaHQ6MzZweDt9Ci5jb25maXJtLWJhcntiYWNr',
    'Z3JvdW5kOnJnYmEoMjM5LDY4LDY4LC4xMik7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDIzOSw2OCw2OCwuNCk7Ym9yZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6',
    'MTBweCAxMnB4O21hcmdpbi10b3A6MTBweDtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO2dh',
    'cDo4cHg7Zm9udC1zaXplOjEzcHg7fQo8L3N0eWxlPgo8L2hlYWQ+Cjxib2R5Pgo8aGVhZGVyIGlkPSJ0b3BCYXIiIGNsYXNzPSJoaWRkZW4iPgogIDxkaXYg',
    'Y2xhc3M9ImJyYW5kIj4KICAgIDxkaXYgaWQ9InN0YXR1c0RvdCIgY2xhc3M9ImRvdCI+PC9kaXY+CiAgICA8ZGl2PgogICAgICA8aDE+UGxheU9uVFYgQ29t',
    'cGFuaW9uPC9oMT4KICAgICAgPHNtYWxsIGlkPSJzdGF0dXNTdWIiPkxBTiBDb25uZWN0ZWQ8L3NtYWxsPgogICAgPC9kaXY+CiAgPC9kaXY+CiAgPGJ1dHRv',
    'biBpZD0iYnRuTG9nb3V0IiBjbGFzcz0iZ2hvc3Qgc20iPkxvZ291dDwvYnV0dG9uPgo8L2hlYWRlcj4KCjxkaXYgaWQ9InRvYXN0IiBjbGFzcz0idG9hc3Qi',
    'PjwvZGl2PgoKPHNlY3Rpb24gaWQ9ImxvZ2luVmlldyIgY2xhc3M9IndyYXAiPgogIDxkaXYgY2xhc3M9ImNhcmQgYXV0aC1ib3giPgogICAgPGgxIHN0eWxl',
    'PSJtYXJnaW46MCAwIDZweDtmb250LXNpemU6MjJweDsiPlBsYXlPblRWIENvbXBhbmlvbjwvaDE+CiAgICA8cCBjbGFzcz0ibXV0ZWQiIGlkPSJsYmxQYXNz',
    'SGVscCI+RW50ZXIgdGhlIENvbXBhbmlvbiBwYXNzd29yZCBzaG93biBvbiB5b3VyIFRWIHNjcmVlbi48L3A+CiAgICA8ZGl2IGNsYXNzPSJwYXNzLXJvdyI+',
    'CiAgICAgIDxpbnB1dCBpZD0icGFzc0lucHV0IiBjbGFzcz0icGFzcy1pbnB1dCBncm93IiB0eXBlPSJwYXNzd29yZCIgYXV0b2NvbXBsZXRlPSJjdXJyZW50',
    'LXBhc3N3b3JkIiBwbGFjZWhvbGRlcj0iUGFzc3dvcmQiPgogICAgICA8YnV0dG9uIGlkPSJidG5TaG93UGFzcyIgdHlwZT0iYnV0dG9uIiBjbGFzcz0iZ2hv',
    'c3Qgc20iPlNob3c8L2J1dHRvbj4KICAgIDwvZGl2PgogICAgPGJ1dHRvbiBpZD0iYnRuTG9naW4iIGNsYXNzPSJwcmltYXJ5IiBzdHlsZT0id2lkdGg6MTAw',
    'JTsiPkNvbm5lY3Q8L2J1dHRvbj4KICAgIDxwIGlkPSJsb2dpbkVyciIgY2xhc3M9Im11dGVkIiBzdHlsZT0iY29sb3I6I2ZjYTVhNTttYXJnaW4tdG9wOjEw',
    'cHg7Ij48L3A+CiAgPC9kaXY+Cjwvc2VjdGlvbj4KCjxtYWluIGlkPSJhcHBWaWV3IiBjbGFzcz0id3JhcCBoaWRkZW4iPgogIDwhLS0gVEFCIDE6IEtFWUJP',
    'QVJEICYgUEFTVEUgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYktiIj4KICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIgaWQ9ImhLYlRpdGxlIj5LZXli',
    'b2FyZCAmYW1wOyBQYXN0ZTwvaDI+CiAgICAgIDxwIGNsYXNzPSJtdXRlZCIgaWQ9ImxibEtiSGVscCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiPlR5cGUgb3Ig',
    'cGFzdGUgcGFzc3dvcmRzLCBlbWFpbHMsIG9yIGxvbmcgVVJMcyBmcm9tIHlvdXIgcGhvbmUgZGlyZWN0bHkgaW50byB0aGUgYWN0aXZlIFRWIGFwcC48L3A+',
    'CiAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICA8dGV4dGFyZWEgaWQ9ImtiVGV4dCIgcm93cz0iMyIgYXV0b2NvbXBsZXRlPSJvZmYiIGF1dG9j',
    'b3JyZWN0PSJvZmYiIGF1dG9jYXBpdGFsaXplPSJvZmYiIHNwZWxsY2hlY2s9ImZhbHNlIiBwbGFjZWhvbGRlcj0iVHlwZSBvciBwYXN0ZSB0ZXh0IGhlcmUu',
    'Li4iPjwvdGV4dGFyZWE+CiAgICAgICAgPGlucHV0IGlkPSJrYlBhc3MiIHR5cGU9InBhc3N3b3JkIiBjbGFzcz0iaGlkZGVuIiBhdXRvY29tcGxldGU9Im9m',
    'ZiIgcGxhY2Vob2xkZXI9IlBhc3RlIHBhc3N3b3JkIGhlcmUuLi4iPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHlsZT0ibWFyZ2lu',
    'LWJvdHRvbToxMHB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2VuZFRleHQiIGNsYXNzPSJwcmltYXJ5IGdyb3ciPlNlbmQgdG8gVFY8L2J1dHRvbj4K',
    'ICAgICAgICA8YnV0dG9uIGlkPSJidG5TZW5kRW50ZXIiIGNsYXNzPSJvayBncm93Ij5TZW5kICsgRW50ZXI8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICAg',
    'IDxkaXYgY2xhc3M9InJvdyB3cmFwLXIiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blRvZ2dsZU1hc2siIGNsYXNzPSJzbSBnaG9zdCI+UGFzc3dvcmQgTW9k',
    'ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNsZWFyVGV4dCIgY2xhc3M9InNtIGdob3N0Ij5DbGVhcjwvYnV0dG9uPgogICAgICA8L2Rpdj4K',
    'ICAgIDwvZGl2PgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFF1aWNrS2V5cyI+UXVpY2sgS2V5czwvaDI+CiAgICAgIDxkaXYgY2xh',
    'c3M9ImdyaWQ0Ij4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9ImVudGVyIj5FbnRlcjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xh',
    'c3M9InNtIiBkYXRhLWtleT0iYmFja3NwYWNlIj5CYWNrc3A8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9ImVzYyI+RXNj',
    'PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEta2V5PSJzcGFjZSI+U3BhY2U8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rp',
    'dj4KICA8L3NlY3Rpb24+CgogIDwhLS0gVEFCIDI6IFJFTU9URSAmIFRPVUNIUEFEIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJSZW1vdGUiIGNsYXNzPSJoaWRk',
    'ZW4iPgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFRvdWNocGFkIj5Ub3VjaHBhZDwvaDI+CiAgICAgIDxkaXYgaWQ9InRvdWNocGFk',
    'IiBjbGFzcz0idG91Y2hwYWQiPkRyYWcgdG8gbW92ZSBjdXJzb3IgwrcgVGFwIHRvIGNsaWNrPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQ0Ij4KICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5MQ2xpY2siIGNsYXNzPSJzbSI+TGVmdCBDbGljazwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blJDbGljayIg',
    'Y2xhc3M9InNtIj5SaWdodCBDbGljazwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNjcm9sbFVwIiBjbGFzcz0ic20iPlNjcm9sbCDilrI8L2J1',
    'dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5TY3JvbGxEbiIgY2xhc3M9InNtIj5TY3JvbGwg4pa8PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgPC9k',
    'aXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaERwYWQiPlRWIFJlbW90ZTwvaDI+CiAgICAgIDxkaXYgY2xhc3M9ImRwYWQiPgog',
    'ICAgICAgIDxidXR0b24gaWQ9ImJ0bkRwYWRJbmZvIiBjbGFzcz0ic20iIGRhdGEtbmF2PSJjb250ZXh0TWVudSI+SW5mbzwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gZGF0YS1uYXY9InVwIj7ilrI8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5EcGFkR3VpZGUiIGNsYXNzPSJzbSIgZGF0YS1uYXY9Imlw',
    'dHZHdWlkZSI+R3VpZGU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGRhdGEtbmF2PSJsZWZ0Ij7il4Q8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNz',
    'PSJva2J0biIgZGF0YS1uYXY9ImNvbmZpcm0iPk9LPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBkYXRhLW5hdj0icmlnaHQiPuKWujwvYnV0dG9uPgogICAg',
    'ICAgIDxidXR0b24gaWQ9ImJ0bkRwYWRCYWNrIiBjbGFzcz0ic20iIGRhdGEtbmF2PSJiYWNrIj5CYWNrPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBkYXRh',
    'LW5hdj0iZG93biI+4pa8PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuRHBhZE1lbnUiIGNsYXNzPSJzbSIgZGF0YS1uYXY9InF1aWNrUGFuZWwi',
    'Pk1lbnU8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQzIj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9',
    'InByZXZUYWIiPuKXhCBUYWI8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9Im5leHRUYWIiPlRhYiDilro8L2J1dHRvbj4K',
    'ICAgICAgICA8YnV0dG9uIGlkPSJidG5DbG9zZUFwcCIgY2xhc3M9InNtIGRhbmdlciIgZGF0YS1uYXY9ImtpbGxFeHRlcm5hbEFwcCI+Q2xvc2UgQXBwPC9i',
    'dXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJncmlkMiIgc3R5bGU9Im1hcmdpbi10b3A6OHB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0i',
    'YnRuTmF2U2V0dGluZ3MiIGNsYXNzPSJzbSIgZGF0YS1uYXY9InNldHRpbmdzIj7impkgU2V0dGluZ3M8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJi',
    'dG5OYXZQb3dlciIgY2xhc3M9InNtIiBkYXRhLW5hdj0icG93ZXJNZW51Ij7ij7sgUG93ZXIgTWVudTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRp',
    'diBpZD0ibGl2ZVR2QmFyIiBjbGFzcz0iaGlkZGVuIiBzdHlsZT0ibWFyZ2luLXRvcDoxMHB4O3BhZGRpbmctdG9wOjEwcHg7Ym9yZGVyLXRvcDoxcHggc29s',
    'aWQgdmFyKC0tYm9yZGVyKTsiPgogICAgICAgIDxkaXYgY2xhc3M9Im11dGVkIiBzdHlsZT0iZm9udC1zaXplOjExcHg7Zm9udC13ZWlnaHQ6NzAwO2xldHRl',
    'ci1zcGFjaW5nOi4wNmVtO3RleHQtdHJhbnNmb3JtOnVwcGVyY2FzZTttYXJnaW4tYm90dG9tOjZweDtjb2xvcjp2YXIoLS1hY2MpOyI+TGl2ZSBUVjwvZGl2',
    'PgogICAgICAgIDxkaXYgY2xhc3M9ImdyaWQ0Ij4KICAgICAgICAgIDxidXR0b24gY2xhc3M9InNtIHByaW1hcnkiIGRhdGEtbmF2PSJpcHR2TGlzdCI+TGlz',
    'dDwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJpcHR2RmlsdGVyIj5GaWx0ZXI8L2J1dHRvbj4KICAgICAgICAgIDxi',
    'dXR0b24gY2xhc3M9InNtIiBkYXRhLW5hdj0iaXB0dkZhdiI+4piFIEZhdjwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2',
    'PSJpcHR2UHJvdmlkZXIiPlByb3ZpZGVyPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0i',
    'Y2FyZCI+CiAgICAgIDxoMiBpZD0iaFZvbHVtZSI+QXVkaW8gVm9sdW1lPC9oMj4KICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICA8YnV0dG9uIGlk',
    'PSJidG5NdXRlIiBjbGFzcz0ic20iPk11dGU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5Wb2xEbiIgY2xhc3M9InNtIj7iiJI8L2J1dHRvbj4K',
    'ICAgICAgICA8aW5wdXQgaWQ9InZvbFNsaWRlciIgY2xhc3M9InZvbC1yYW5nZSBncm93IiB0eXBlPSJyYW5nZSIgbWluPSIwIiBtYXg9IjEwMCIgdmFsdWU9',
    'IjUwIj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5Wb2xVcCIgY2xhc3M9InNtIj4rPC9idXR0b24+CiAgICAgICAgPHNwYW4gaWQ9InZvbExibCIgc3R5bGU9',
    'Im1pbi13aWR0aDo0MHB4O3RleHQtYWxpZ246cmlnaHQ7Zm9udC13ZWlnaHQ6NzAwO2ZvbnQtc2l6ZToxM3B4OyI+NTAlPC9zcGFuPgogICAgICA8L2Rpdj4K',
    'ICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8aDIgaWQ9ImhQb3dlciI+U3lzdGVtIFBvd2VyPC9oMj4KICAgICAgPGRpdiBjbGFz',
    'cz0iZ3JpZDMiPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLXBvd2VyPSJzdXNwZW5kIj5TbGVlcDwvYnV0dG9uPgogICAgICAgIDxidXR0b24g',
    'Y2xhc3M9InNtIiBkYXRhLXBvd2VyPSJyZWJvb3QiPlJlYm9vdDwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIGRhbmdlciIgZGF0YS1wb3dl',
    'cj0ic2h1dGRvd24iPlBvd2VyIE9mZjwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0icG93ZXJDb25maXJtIiBjbGFzcz0iY29uZmlybS1i',
    'YXIgaGlkZGVuIj4KICAgICAgICA8c3BhbiBpZD0icG93ZXJDb25maXJtVHh0Ij5Db25maXJtIGFjdGlvbj88L3NwYW4+CiAgICAgICAgPGRpdiBjbGFzcz0i',
    'cm93Ij4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blBvd2VyWWVzIiBjbGFzcz0ic20gZGFuZ2VyIj5Db25maXJtPC9idXR0b24+CiAgICAgICAgICA8YnV0',
    'dG9uIGlkPSJidG5Qb3dlck5vIiBjbGFzcz0ic20gZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8L2Rpdj4KICAgIDwvZGl2',
    'PgogIDwvc2VjdGlvbj4KCiAgPCEtLSBUQUIgMzogUVVJQ0sgRURJVE9SIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJFZGl0b3IiIGNsYXNzPSJoaWRkZW4iPgog',
    'ICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxkaXYgY2xhc3M9InJvdyIgc3R5bGU9Imp1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO21hcmdpbi1i',
    'b3R0b206OHB4OyI+CiAgICAgICAgPGgyIGlkPSJoQ2F0cyIgc3R5bGU9Im1hcmdpbjowOyI+Q2F0ZWdvcmllczwvaDI+CiAgICAgICAgPGJ1dHRvbiBpZD0i',
    'YnRuQWRkQ2F0IiBjbGFzcz0ic20gcHJpbWFyeSI+KyBDYXRlZ29yeTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0iY2F0QmFyIiBjbGFz',
    'cz0iY2hpcGJhciI+PC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9InJvdyB3cmFwLXIiIHN0eWxlPSJtYXJnaW4tYm90dG9tOjZweDsiPgogICAgICAgIDxidXR0',
    'b24gaWQ9ImJ0bkNhdExlZnQiIGNsYXNzPSJzbSI+4peEIE1vdmU8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5DYXRSaWdodCIgY2xhc3M9InNt',
    'Ij5Nb3ZlIOKWujwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdFJlbmFtZSIgY2xhc3M9InNtIj5SZW5hbWU8L2J1dHRvbj4KICAgICAgICA8',
    'YnV0dG9uIGlkPSJidG5DYXREZWwiIGNsYXNzPSJzbSBkYW5nZXIiPkRlbGV0ZTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0iY2F0Rm9y',
    'bSIgY2xhc3M9ImhpZGRlbiIgc3R5bGU9Im1hcmdpbi10b3A6MTBweDsiPgogICAgICAgIDxkaXYgY2xhc3M9InJvdyI+CiAgICAgICAgICA8aW5wdXQgaWQ9',
    'ImNhdE5hbWVJbnB1dCIgcGxhY2Vob2xkZXI9IkNhdGVnb3J5IG5hbWUiPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0U2F2ZSIgY2xhc3M9InNtIHBy',
    'aW1hcnkiPlNhdmU8L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdENhbmNlbCIgY2xhc3M9InNtIGdob3N0Ij5DYW5jZWw8L2J1dHRvbj4K',
    'ICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHls',
    'ZT0ianVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47bWFyZ2luLWJvdHRvbToxMHB4OyI+CiAgICAgICAgPGgyIGlkPSJoVGlsZXMiIHN0eWxlPSJtYXJn',
    'aW46MDsiPlRpbGVzPC9oMj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5BZGRUaWxlIiBjbGFzcz0ic20gcHJpbWFyeSI+KyBQV0EgVGlsZTwvYnV0dG9uPgog',
    'ICAgICA8L2Rpdj4KICAgICAgPGRpdiBpZD0idGlsZUZvcm0iIGNsYXNzPSJoaWRkZW4iIHN0eWxlPSJib3JkZXI6MXB4IHNvbGlkIHZhcigtLWFjYyk7Ym9y',
    'ZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6MTJweDttYXJnaW4tYm90dG9tOjEycHg7YmFja2dyb3VuZDojMGUxMjIwOyI+CiAgICAgICAgPGRpdiBjbGFzcz0i',
    'ZmllbGQiPjxsYWJlbCBpZD0ibGJsVGl0bGUiPlRpdGxlPC9sYWJlbD48aW5wdXQgaWQ9ImZUaXRsZSIgbWF4bGVuZ3RoPSI4MCIgcGxhY2Vob2xkZXI9ImUu',
    'Zy4gWW91VHViZSI+PC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZmllbGQiPjxsYWJlbCBpZD0ibGJsU3ViIj5TdWJ0aXRsZTwvbGFiZWw+PGlucHV0IGlk',
    'PSJmU3ViIiBtYXhsZW5ndGg9IjEwMCIgcGxhY2Vob2xkZXI9ImUuZy4gVmlkZW8gJiBMaXZlIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCIg',
    'aWQ9InVybEZpZWxkIj48bGFiZWwgaWQ9ImxibFVybCI+V2ViIC8gUFdBIFVSTCAoaHR0cDovLyBvciBodHRwczovLyk8L2xhYmVsPjxpbnB1dCBpZD0iZlVy',
    'bCIgbWF4bGVuZ3RoPSI1MTIiIHBsYWNlaG9sZGVyPSJodHRwczovLy4uLiI+PC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZ3JpZDIiPgogICAgICAgICAg',
    'PGRpdiBjbGFzcz0iZmllbGQiPgogICAgICAgICAgICA8bGFiZWwgaWQ9ImxibFNpemUiPlRpbGUgU2l6ZTwvbGFiZWw+CiAgICAgICAgICAgIDxzZWxlY3Qg',
    'aWQ9ImZTaXplIj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxeDEiPjF4MTwvb3B0aW9uPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IjJ4',
    'MSI+MngxIFdpZGU8L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxeDIiPjF4MiBUYWxsPC9vcHRpb24+CiAgICAgICAgICAgICAgPG9w',
    'dGlvbiB2YWx1ZT0iMngyIj4yeDIgSGVybzwvb3B0aW9uPgogICAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDwvZGl2PgogICAgICAgICAgPGRpdiBj',
    'bGFzcz0iZmllbGQiIGlkPSJpc29GaWVsZCI+CiAgICAgICAgICAgIDxsYWJlbCBpZD0ibGJsSXNvIj5Jc29sYXRlZCBQcm9maWxlPC9sYWJlbD4KICAgICAg',
    'ICAgICAgPHNlbGVjdCBpZD0iZklzbyI+CiAgICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMSI+WWVzIChEZWRpY2F0ZWQpPC9vcHRpb24+CiAgICAgICAg',
    'ICAgICAgPG9wdGlvbiB2YWx1ZT0iMCI+Tm8gKFNoYXJlZCk8L29wdGlvbj4KICAgICAgICAgICAgPC9zZWxlY3Q+CiAgICAgICAgICA8L2Rpdj4KICAgICAg',
    'ICA8L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgICA8bGFiZWwgaWQ9ImxibEFjY2VudCI+QWNjZW50IENvbG9yPC9sYWJlbD4K',
    'ICAgICAgICAgIDxkaXYgaWQ9ImFjY2VudFN3YXRjaGVzIiBjbGFzcz0ic3dhdGNoZXMiPjwvZGl2PgogICAgICAgIDwvZGl2PgogICAgICAgIDxkaXYgY2xh',
    'c3M9InJvdyI+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5UaWxlU2F2ZSIgY2xhc3M9InByaW1hcnkgZ3JvdyI+U2F2ZSBUaWxlPC9idXR0b24+CiAgICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5UaWxlQ2FuY2VsIiBjbGFzcz0iZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8L2Rpdj4K',
    'ICAgICAgPGRpdiBpZD0idGlsZUxpc3QiPjwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFdhbGxwYXBl',
    'ciI+V2FsbHBhcGVyIGZyb20gUGhvbmU8L2gyPgogICAgICA8cCBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJtYXJnaW4tdG9wOjA7IiBpZD0ibGJsV2FsbEhlbHAi',
    'PlBpY2sgYSBwaG90byBmcm9tIHlvdXIgcGhvbmUgZ2FsbGVyeSB0byBzZXQgaXQgaW1tZWRpYXRlbHkgYXMgdGhlIFBsYXlPblRWIGJhY2tncm91bmQuPC9w',
    'PgogICAgICA8aW5wdXQgaWQ9IndhbGxGaWxlIiB0eXBlPSJmaWxlIiBhY2NlcHQ9ImltYWdlL3BuZyxpbWFnZS9qcGVnLGltYWdlL3dlYnAsaW1hZ2UvYm1w',
    'IiBjbGFzcz0iaGlkZGVuIj4KICAgICAgPGlucHV0IGlkPSJjb3ZlckZpbGUiIHR5cGU9ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5nLGltYWdlL2pwZWcsaW1h',
    'Z2Uvd2VicCxpbWFnZS9ibXAiIGNsYXNzPSJoaWRkZW4iPgogICAgICA8YnV0dG9uIGlkPSJidG5QaWNrV2FsbCIgY2xhc3M9InByaW1hcnkiIHN0eWxlPSJ3',
    'aWR0aDoxMDAlOyI+Q2hvb3NlIFdhbGxwYXBlciBQaG90bzwvYnV0dG9uPgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgo8L21haW4+Cgo8bmF2IGlkPSJib3R0',
    'b21OYXYiIGNsYXNzPSJuYXYgaGlkZGVuIj4KICA8YnV0dG9uIGRhdGEtdGFiPSJrYiIgY2xhc3M9ImFjdGl2ZSI+PHNwYW4gY2xhc3M9ImljbyI+4oyoPC9z',
    'cGFuPjxzcGFuIGlkPSJuYXZLYiI+S2V5Ym9hcmQ8L3NwYW4+PC9idXR0b24+CiAgPGJ1dHRvbiBkYXRhLXRhYj0icmVtb3RlIj48c3BhbiBjbGFzcz0iaWNv',
    'Ij7wn46uPC9zcGFuPjxzcGFuIGlkPSJuYXZSZW1vdGUiPlJlbW90ZTwvc3Bhbj48L2J1dHRvbj4KICA8YnV0dG9uIGRhdGEtdGFiPSJlZGl0b3IiPjxzcGFu',
    'IGNsYXNzPSJpY28iPuKcjjwvc3Bhbj48c3BhbiBpZD0ibmF2RWRpdG9yIj5FZGl0b3I8L3NwYW4+PC9idXR0b24+CjwvbmF2PgoKPHNjcmlwdD4KKGZ1bmN0',
    'aW9uKCl7CiAgJ3VzZSBzdHJpY3QnOwogIHZhciBJMThOID0gewogICAgZW46IHsKICAgICAgcGFzc0hlbHA6J0VudGVyIHRoZSBDb21wYW5pb24gcGFzc3dv',
    'cmQgc2hvd24gb24geW91ciBUViBzY3JlZW4uJyxwYXNzUGg6J1Bhc3N3b3JkJyxzaG93OidTaG93JyxoaWRlOidIaWRlJyxjb25uZWN0OidDb25uZWN0Jyxs',
    'b2dvdXQ6J0xvZ291dCcsCiAgICAgIGtiOidLZXlib2FyZCcscmVtb3RlOidSZW1vdGUnLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidLZXlib2FyZCAmIFBh',
    'c3RlJywKICAgICAga2JIZWxwOidUeXBlIG9yIHBhc3RlIHBhc3N3b3JkcywgZW1haWxzLCBvciBsb25nIFVSTHMgZnJvbSB5b3VyIHBob25lIGRpcmVjdGx5',
    'IGludG8gdGhlIGFjdGl2ZSBUViBhcHAuJywKICAgICAgc2VuZDonU2VuZCB0byBUVicsc2VuZEVudGVyOidTZW5kICsgRW50ZXInLHBhc3NNb2RlOidQYXNz',
    'd29yZCBNb2RlJyxwbGFpbk1vZGU6J1RleHQgTW9kZScsY2xlYXI6J0NsZWFyJywKICAgICAgdG91Y2hIaW50OidEcmFnIHRvIG1vdmUgY3Vyc29yIMK3IFRh',
    'cCB0byBjbGljaycsc2VudDonU2VudCB0byBUVicsc2F2ZWQ6J1NhdmVkJyx1cGxvYWRlZDonSW1hZ2UgdXBsb2FkZWQgdG8gVFYnLAogICAgICB3cm9uZ1Bh',
    'c3M6J0ludmFsaWQgcGFzc3dvcmQuIENoZWNrIHRoZSBwYXNzd29yZCBvbiB5b3VyIFRWLicsdG9vTWFueTonVG9vIG1hbnkgYXR0ZW1wdHMuIFdhaXQgNjAg',
    'c2Vjb25kcy4nLAogICAgICBjb25maXJtUG93ZXI6J0V4ZWN1dGUgc3lzdGVtIHBvd2VyIGFjdGlvbj8nLGNvbmZpcm1EZWw6J0RlbGV0ZSBpdGVtPycsCiAg',
    'ICAgIHBpY2tXYWxsOidDaG9vc2UgV2FsbHBhcGVyIFBob3RvJyxhZGRQd2E6JysgUFdBIFRpbGUnLGFkZENhdDonKyBDYXRlZ29yeScsCiAgICAgIGNsb3Nl',
    'QXBwOidDbG9zZSBBcHAnLG5hdlNldHRpbmdzOifimpkgU2V0dGluZ3MnLG5hdlBvd2VyOifij7sgUG93ZXIgTWVudScsCiAgICAgIGRwYWRJbmZvOidJbmZv',
    'JyxkcGFkR3VpZGU6J0d1aWRlJyxkcGFkQmFjazonQmFjaycsZHBhZE1lbnU6J01lbnUnCiAgICB9LAogICAgaXQ6IHsKICAgICAgcGFzc0hlbHA6J0luc2Vy',
    'aXNjaSBsYSBwYXNzd29yZCBDb21wYW5pb24gbW9zdHJhdGEgc3VsbG8gc2NoZXJtbyBkZWxsYSBUVi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J01vc3Ry',
    'YScsaGlkZTonTmFzY29uZGknLGNvbm5lY3Q6J0Nvbm5ldHRpJyxsb2dvdXQ6J0VzY2knLAogICAgICBrYjonVGFzdGllcmEnLHJlbW90ZTonVGVsZWNvbWFu',
    'ZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUYXN0aWVyYSAmIEluY29sbGEnLAogICAgICBrYkhlbHA6J1Njcml2aSBvIGluY29sbGEgcGFzc3dvcmQs',
    'IGVtYWlsIG8gVVJMIGx1bmdoaSBkYWwgdGVsZWZvbm8gZGlyZXR0YW1lbnRlIG5lbGxhIFBXQSBvIGFwcCBhdHRpdmEgc3VsbGEgVFYuJywKICAgICAgc2Vu',
    'ZDonSW52aWEgYWwgVFYnLHNlbmRFbnRlcjonSW52aWEgKyBJbnZpbycscGFzc01vZGU6J01vZGFsaXTDoCBQYXNzd29yZCcscGxhaW5Nb2RlOidNb2RhbGl0',
    'w6AgVGVzdG8nLGNsZWFyOidQdWxpc2NpJywKICAgICAgdG91Y2hIaW50OidUcmFzY2luYSBwZXIgbXVvdmVyZSBpbCBjdXJzb3JlIMK3IFRvY2NhIHBlciBj',
    'bGljY2FyZScsc2VudDonSW52aWF0byBhbCBUVicsc2F2ZWQ6J1NhbHZhdG8nLHVwbG9hZGVkOidJbW1hZ2luZSBjYXJpY2F0YSBzdWwgVFYnLAogICAgICB3',
    'cm9uZ1Bhc3M6J1Bhc3N3b3JkIG5vbiB2YWxpZGEuIENvbnRyb2xsYSBsYSBwYXNzd29yZCBzdWxsbyBzY2hlcm1vIFRWLicsdG9vTWFueTonVHJvcHBpIHRl',
    'bnRhdGl2aS4gQXR0ZW5kaSA2MCBzZWNvbmRpLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonQ29uZmVybWkgYXppb25lIGRpIGFsaW1lbnRhemlvbmU/Jyxjb25m',
    'aXJtRGVsOidFbGltaW5hcmUgZWxlbWVudG8/JywKICAgICAgcGlja1dhbGw6J1NjZWdsaSBTZm9uZG8gZGFsbGEgR2FsbGVyaWEnLGFkZFB3YTonKyBUaWxl',
    'IFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidDaGl1ZGkgQXBwJyxuYXZTZXR0aW5nczon4pqZIEltcG9zdGF6aW9uaScsbmF2',
    'UG93ZXI6J+KPuyBNZW51IFBvd2VyJywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGEnLGRwYWRCYWNrOidCYWNrJyxkcGFkTWVudTon',
    'TWVudScKICAgIH0sCiAgICBmcjogewogICAgICBwYXNzSGVscDonRW50cmV6IGxlIG1vdCBkZSBwYXNzZSBDb21wYWdub24gYWZmaWNow6kgc3VyIGxhIFRW',
    'LicscGFzc1BoOidNb3QgZGUgcGFzc2UnLHNob3c6J0FmZmljaGVyJyxoaWRlOidNYXNxdWVyJyxjb25uZWN0OidDb25uZXhpb24nLGxvZ291dDonRMOpY29u',
    'bmV4aW9uJywKICAgICAga2I6J0NsYXZpZXInLHJlbW90ZTonVMOpbMOpY29tbWFuZGUnLGVkaXRvcjonw4lkaXRldXInLGtiVGl0bGU6J0NsYXZpZXIgJiBD',
    'b2xsZXInLAogICAgICBrYkhlbHA6J1NhaXNpc3NleiBvdSBjb2xsZXogbW90cyBkZSBwYXNzZSwgZS1tYWlscyBvdSBVUkwgbG9uZ3VlcyBkaXJlY3RlbWVu',
    'dCB2ZXJzIGxhIFRWLicsCiAgICAgIHNlbmQ6J0Vudm95ZXInLHNlbmRFbnRlcjonRW52b3llciArIEVudHLDqWUnLHBhc3NNb2RlOidNb2RlIE1vdCBkZSBw',
    'YXNzZScscGxhaW5Nb2RlOidNb2RlIFRleHRlJyxjbGVhcjonRWZmYWNlcicsCiAgICAgIHRvdWNoSGludDonR2xpc3NlciBwb3VyIGTDqXBsYWNlciDCtyBU',
    'b3VjaGVyIHBvdXIgY2xpcXVlcicsc2VudDonRW52b3nDqSDDoCBsYSBUVicsc2F2ZWQ6J0VucmVnaXN0csOpJyx1cGxvYWRlZDonSW1hZ2UgZW52b3nDqWUn',
    'LAogICAgICB3cm9uZ1Bhc3M6J01vdCBkZSBwYXNzZSBpbnZhbGlkZS4nLHRvb01hbnk6J1Ryb3AgZGUgdGVudGF0aXZlcy4gUGF0aWVudGV6IDYwcy4nLAog',
    'ICAgICBjb25maXJtUG93ZXI6J0NvbmZpcm1lciBhY3Rpb24gYWxpbWVudGF0aW9uID8nLGNvbmZpcm1EZWw6J1N1cHByaW1lciA/JywKICAgICAgcGlja1dh',
    'bGw6J0Nob2lzaXIgdW4gZm9uZCcsYWRkUHdhOicrIFR1aWxlIFBXQScsYWRkQ2F0OicrIENhdMOpZ29yaWUnLAogICAgICBjbG9zZUFwcDonRmVybWVyIEFw',
    'cCcsbmF2U2V0dGluZ3M6J+KamSBQYXJhbcOodHJlcycsbmF2UG93ZXI6J+KPuyBNZW51IEFsaW0uJywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlk',
    'ZTonR3VpZGUnLGRwYWRCYWNrOidSZXRvdXInLGRwYWRNZW51OidNZW51JwogICAgfSwKICAgIGRlOiB7CiAgICAgIHBhc3NIZWxwOidHZWJlbiBTaWUgZGFz',
    'IGF1ZiBkZW0gVFYtQmlsZHNjaGlybSBhbmdlemVpZ3RlIENvbXBhbmlvbi1QYXNzd29ydCBlaW4uJyxwYXNzUGg6J1Bhc3N3b3J0JyxzaG93OidaZWlnZW4n',
    'LGhpZGU6J1ZlcmJlcmdlbicsY29ubmVjdDonVmVyYmluZGVuJyxsb2dvdXQ6J0FibWVsZGVuJywKICAgICAga2I6J1Rhc3RhdHVyJyxyZW1vdGU6J0Zlcm5i',
    'ZWRpZW51bmcnLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUYXN0YXR1ciAmIEVpbmbDvGdlbicsCiAgICAgIGtiSGVscDonUGFzc3fDtnJ0ZXIsIEUtTWFp',
    'bHMgb2RlciBsYW5nZSBVUkxzIHZvbSBTbWFydHBob25lIGRpcmVrdCBhbiBkaWUgYWt0aXZlIFRWLUFwcCBzZW5kZW4uJywKICAgICAgc2VuZDonQW4gVFYg',
    'c2VuZGVuJyxzZW5kRW50ZXI6J1NlbmRlbiArIEVudGVyJyxwYXNzTW9kZTonUGFzc3dvcnRtb2R1cycscGxhaW5Nb2RlOidUZXh0bW9kdXMnLGNsZWFyOidM',
    'ZWVyZW4nLAogICAgICB0b3VjaEhpbnQ6J1ppZWhlbiBmw7xyIE1hdXN6ZWlnZXIgwrcgVGlwcGVuIGbDvHIgS2xpY2snLHNlbnQ6J0FuIFRWIGdlc2VuZGV0',
    'JyxzYXZlZDonR2VzcGVpY2hlcnQnLHVwbG9hZGVkOidCaWxkIGhvY2hnZWxhZGVuJywKICAgICAgd3JvbmdQYXNzOidVbmfDvGx0aWdlcyBQYXNzd29ydC4n',
    'LHRvb01hbnk6J1p1IHZpZWxlIFZlcnN1Y2hlLiA2MHMgd2FydGVuLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonRW5lcmdpZWFrdGlvbiBiZXN0w6R0aWdlbj8n',
    'LGNvbmZpcm1EZWw6J0zDtnNjaGVuPycsCiAgICAgIHBpY2tXYWxsOidIaW50ZXJncnVuZCB3w6RobGVuJyxhZGRQd2E6JysgUFdBLUthY2hlbCcsYWRkQ2F0',
    'OicrIEthdGVnb3JpZScsCiAgICAgIGNsb3NlQXBwOidBcHAgc2NobGllw59lbicsbmF2U2V0dGluZ3M6J+KamSBFaW5zdGVsbHVuZ2VuJyxuYXZQb3dlcjon',
    '4o+7IFBvd2VyLU1lbsO8JywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGUnLGRwYWRCYWNrOidadXLDvGNrJyxkcGFkTWVudTonTWVu',
    'w7wnCiAgICB9LAogICAgZXM6IHsKICAgICAgcGFzc0hlbHA6J0ludHJvZHVjZSBsYSBjb250cmFzZcOxYSBDb21wYW5pb24gbW9zdHJhZGEgZW4gbGEgVFYu',
    'JyxwYXNzUGg6J0NvbnRyYXNlw7FhJyxzaG93OidWZXInLGhpZGU6J09jdWx0YXInLGNvbm5lY3Q6J0NvbmVjdGFyJyxsb2dvdXQ6J1NhbGlyJywKICAgICAg',
    'a2I6J1RlY2xhZG8nLHJlbW90ZTonTWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUZWNsYWRvIHkgUGVnYXInLAogICAgICBrYkhlbHA6J0VzY3Jp',
    'YmUgbyBwZWdhIGNvbnRyYXNlw7FhcywgY29ycmVvcyBvIFVSTHMgbGFyZ2FzIGRpcmVjdGFtZW50ZSBlbiBsYSBhcHAgYWN0aXZhIGRlIGxhIFRWLicsCiAg',
    'ICAgIHNlbmQ6J0VudmlhciBhIFRWJyxzZW5kRW50ZXI6J0VudmlhciArIEVudGVyJyxwYXNzTW9kZTonTW9kbyBDb250cmFzZcOxYScscGxhaW5Nb2RlOidN',
    'b2RvIFRleHRvJyxjbGVhcjonQm9ycmFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RyYSBwYXJhIG1vdmVyIMK3IFRvY2EgcGFyYSBjbGljJyxzZW50OidF',
    'bnZpYWRvIGEgbGEgVFYnLHNhdmVkOidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbiBzdWJpZGEnLAogICAgICB3cm9uZ1Bhc3M6J0NvbnRyYXNlw7FhIGlu',
    'Y29ycmVjdGEuJyx0b29NYW55OidEZW1hc2lhZG9zIGludGVudG9zLiBFc3BlcmEgNjBzLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonwr9Db25maXJtYXIgYWNj',
    'acOzbiBkZSBlbmVyZ8OtYT8nLGNvbmZpcm1EZWw6J8K/RWxpbWluYXI/JywKICAgICAgcGlja1dhbGw6J0VsZWdpciBmb25kbycsYWRkUHdhOicrIFRpbGUg',
    'UFdBJyxhZGRDYXQ6JysgQ2F0ZWdvcsOtYScsCiAgICAgIGNsb3NlQXBwOidDZXJyYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIEFqdXN0ZXMnLG5hdlBvd2Vy',
    'Oifij7sgTWVuw7ogRW5lcmfDrWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdcOtYScsZHBhZEJhY2s6J0F0csOhcycsZHBhZE1lbnU6',
    'J01lbsO6JwogICAgfSwKICAgIHB0OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1emEgYSBwYWxhdnJhLXBhc3NlIENvbXBhbmlvbiBleGliaWRhIG5hIFRW',
    'LicscGFzc1BoOidQYWxhdnJhLXBhc3NlJyxzaG93OidNb3N0cmFyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidMaWdhcicsbG9nb3V0OidTYWlyJywKICAg',
    'ICAga2I6J1RlY2xhZG8nLHJlbW90ZTonQ29tYW5kbycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J1RlY2xhZG8gZSBDb2xhcicsCiAgICAgIGtiSGVscDon',
    'RXNjcmV2YSBvdSBjb2xlIHBhbGF2cmFzLXBhc3NlLCBlbWFpbHMgb3UgVVJMcyBsb25nb3MgZGlyZXRhbWVudGUgbmEgYXBwIGF0aXZhIGRhIFRWLicsCiAg',
    'ICAgIHNlbmQ6J0VudmlhciDDoCBUVicsc2VuZEVudGVyOidFbnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gUGFsYXZyYS1wYXNzZScscGxhaW5Nb2Rl',
    'OidNb2RvIFRleHRvJyxjbGVhcjonTGltcGFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RlIHBhcmEgbW92ZXIgwrcgVG9xdWUgcGFyYSBjbGljYXInLHNl',
    'bnQ6J0VudmlhZG8gw6AgVFYnLHNhdmVkOidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbSBjYXJyZWdhZGEnLAogICAgICB3cm9uZ1Bhc3M6J1BhbGF2cmEt',
    'cGFzc2UgaW52w6FsaWRhLicsdG9vTWFueTonRGVtYXNpYWRhcyB0ZW50YXRpdmFzLiBBZ3VhcmRlIDYwcy4nLAogICAgICBjb25maXJtUG93ZXI6J0NvbmZp',
    'cm1hciBhw6fDo28gZGUgZW5lcmdpYT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFc2NvbGhlciBmdW5kbycsYWRkUHdhOicr',
    'IEJsb2NvIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidGZWNoYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIERlZmluacOnw7Vl',
    'cycsbmF2UG93ZXI6J+KPuyBNZW51IEVuZXJnaWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdWlhJyxkcGFkQmFjazonVm9sdGFyJyxk',
    'cGFkTWVudTonTWVudScKICAgIH0KICB9OwogIHZhciBsYW5nQ29kZSA9IChuYXZpZ2F0b3IubGFuZ3VhZ2UgfHwgJ2VuJykuc2xpY2UoMCwyKS50b0xvd2Vy',
    'Q2FzZSgpOwogIHZhciBUID0gSTE4TltsYW5nQ29kZV0gfHwgSTE4Ti5lbjsKICB2YXIgQUNDRU5UUyA9IFsnIzM4YmRmOCcsJyM2MGE1ZmEnLCcjYTc4YmZh',
    'JywnI2Y0NzJiNicsJyNmYjcxODUnLCcjZjU5ZTBiJywnIzIyYzU1ZScsJyMxNGI4YTYnLCcjZTUwOTE0JywnIzk0YTNiOCddOwoKICB2YXIgc3RhdGUgPSB7',
    'IHRhYnM6IFtdLCBhY3RpdmVUYWJJbmRleDogMCwgdm9sdW1lOiA1MCwgbXV0ZWQ6IGZhbHNlLCBhY3RpdmVBcHA6ICcnIH07CiAgdmFyIHNlbFRhYiA9IDA7',
    'CiAgdmFyIHBhc3NNb2RlID0gZmFsc2U7CiAgdmFyIGxvZ2luUGFzc1Zpc2libGUgPSBmYWxzZTsKICB2YXIgcGVuZGluZ1Bvd2VyID0gJyc7CiAgdmFyIGVk',
    'aXRpbmdUaWxlSWQgPSAnJzsKICB2YXIgZWRpdGluZ1RpbGVLaW5kID0gJ3B3YSc7CiAgdmFyIGNob3NlbkFjY2VudCA9ICcjMzhiZGY4JzsKICB2YXIgY2F0',
    'Rm9ybU1vZGUgPSAnJzsKICB2YXIgY292ZXJVcGxvYWRUYXJnZXQgPSBudWxsOwogIHZhciB0b2FzdFRpbWVyID0gbnVsbDsKICB2YXIgc3RhdGVQb2xsVGlt',
    'ZXIgPSBudWxsOwogIHZhciBsb2dpbkluRmxpZ2h0ID0gZmFsc2U7CgogIGZ1bmN0aW9uICQoaWQpeyByZXR1cm4gZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQo',
    'aWQpOyB9CiAgZnVuY3Rpb24gc2hvd1RvYXN0KG1zZyl7CiAgICB2YXIgZWwgPSAkKCd0b2FzdCcpOwogICAgZWwudGV4dENvbnRlbnQgPSBtc2c7CiAgICBl',
    'bC5jbGFzc0xpc3QuYWRkKCdzaG93Jyk7CiAgICBjbGVhclRpbWVvdXQodG9hc3RUaW1lcik7CiAgICB0b2FzdFRpbWVyID0gc2V0VGltZW91dChmdW5jdGlv',
    'bigpeyBlbC5jbGFzc0xpc3QucmVtb3ZlKCdzaG93Jyk7IH0sIDIwMDApOwogIH0KICBmdW5jdGlvbiBhcHBseUxvY2FsZSgpewogICAgJCgnbGJsUGFzc0hl',
    'bHAnKS50ZXh0Q29udGVudCA9IFQucGFzc0hlbHA7CiAgICAkKCdwYXNzSW5wdXQnKS5wbGFjZWhvbGRlciA9IFQucGFzc1BoOwogICAgJCgnYnRuU2hvd1Bh',
    'c3MnKS50ZXh0Q29udGVudCA9IGxvZ2luUGFzc1Zpc2libGUgPyBULmhpZGUgOiBULnNob3c7CiAgICAkKCdidG5Mb2dpbicpLnRleHRDb250ZW50ID0gVC5j',
    'b25uZWN0OwogICAgJCgnYnRuTG9nb3V0JykudGV4dENvbnRlbnQgPSBULmxvZ291dDsKICAgICQoJ25hdktiJykudGV4dENvbnRlbnQgPSBULmtiOwogICAg',
    'JCgnbmF2UmVtb3RlJykudGV4dENvbnRlbnQgPSBULnJlbW90ZTsKICAgICQoJ25hdkVkaXRvcicpLnRleHRDb250ZW50ID0gVC5lZGl0b3I7CiAgICAkKCdo',
    'S2JUaXRsZScpLnRleHRDb250ZW50ID0gVC5rYlRpdGxlOwogICAgJCgnbGJsS2JIZWxwJykudGV4dENvbnRlbnQgPSBULmtiSGVscDsKICAgICQoJ2J0blNl',
    'bmRUZXh0JykudGV4dENvbnRlbnQgPSBULnNlbmQ7CiAgICAkKCdidG5TZW5kRW50ZXInKS50ZXh0Q29udGVudCA9IFQuc2VuZEVudGVyOwogICAgJCgnYnRu',
    'VG9nZ2xlTWFzaycpLnRleHRDb250ZW50ID0gVC5wYXNzTW9kZTsKICAgICQoJ2J0bkNsZWFyVGV4dCcpLnRleHRDb250ZW50ID0gVC5jbGVhcjsKICAgICQo',
    'J3RvdWNocGFkJykudGV4dENvbnRlbnQgPSBULnRvdWNoSGludDsKICAgICQoJ2J0blBpY2tXYWxsJykudGV4dENvbnRlbnQgPSBULnBpY2tXYWxsOwogICAg',
    'JCgnYnRuQWRkVGlsZScpLnRleHRDb250ZW50ID0gVC5hZGRQd2E7CiAgICAkKCdidG5BZGRDYXQnKS50ZXh0Q29udGVudCA9IFQuYWRkQ2F0OwogICAgJCgn',
    'YnRuQ2xvc2VBcHAnKS50ZXh0Q29udGVudCA9IFQuY2xvc2VBcHA7CiAgICAkKCdidG5OYXZTZXR0aW5ncycpLnRleHRDb250ZW50ID0gVC5uYXZTZXR0aW5n',
    'czsKICAgICQoJ2J0bk5hdlBvd2VyJykudGV4dENvbnRlbnQgPSBULm5hdlBvd2VyOwogICAgJCgnYnRuRHBhZEluZm8nKS50ZXh0Q29udGVudCA9IFQuZHBh',
    'ZEluZm87CiAgICAkKCdidG5EcGFkR3VpZGUnKS50ZXh0Q29udGVudCA9IFQuZHBhZEd1aWRlOwogICAgJCgnYnRuRHBhZEJhY2snKS50ZXh0Q29udGVudCA9',
    'IFQuZHBhZEJhY2s7CiAgICAkKCdidG5EcGFkTWVudScpLnRleHRDb250ZW50ID0gVC5kcGFkTWVudTsKICB9CgogIGZ1bmN0aW9uIGFwaShwYXRoLCBib2R5',
    'KXsKICAgIHZhciBvcHRzID0gewogICAgICBtZXRob2Q6IGJvZHkgPT09IHVuZGVmaW5lZCA/ICdHRVQnIDogJ1BPU1QnLAogICAgICBjcmVkZW50aWFsczog',
    'J3NhbWUtb3JpZ2luJywKICAgICAgaGVhZGVyczoge30KICAgIH07CiAgICBpZiAoYm9keSAhPT0gdW5kZWZpbmVkKSB7CiAgICAgIG9wdHMuaGVhZGVyc1sn',
    'Q29udGVudC1UeXBlJ10gPSAnYXBwbGljYXRpb24vanNvbic7CiAgICAgIG9wdHMuYm9keSA9IEpTT04uc3RyaW5naWZ5KGJvZHkpOwogICAgfQogICAgcmV0',
    'dXJuIGZldGNoKHBhdGgsIG9wdHMpLnRoZW4oZnVuY3Rpb24ocmVzKXsKICAgICAgcmV0dXJuIHJlcy5qc29uKCkuY2F0Y2goZnVuY3Rpb24oKXsgcmV0dXJu',
    'IHt9OyB9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICAgIGRhdGEuX3N0YXR1cyA9IHJlcy5zdGF0dXM7CiAgICAgICAgaWYgKHJlcy5zdGF0dXMgPT09',
    'IDQwMSAmJiBwYXRoICE9PSAnL2FwaS9hdXRoJykgewogICAgICAgICAgc2hvd0xvZ2luKFQud3JvbmdQYXNzKTsKICAgICAgICAgIHRocm93IG5ldyBFcnJv',
    'cignQVVUSCcpOwogICAgICAgIH0KICAgICAgICByZXR1cm4gZGF0YTsKICAgICAgfSk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIHNob3dMb2dpbihlcnJN',
    'c2cpewogICAgY2xlYXJJbnRlcnZhbChzdGF0ZVBvbGxUaW1lcik7CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICQoJ2Fw',
    'cFZpZXcnKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgJCgnbG9naW5W',
    'aWV3JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdwYXNzSW5wdXQnKS52YWx1ZSA9ICcnOwogICAgJCgnbG9naW5FcnInKS50ZXh0Q29u',
    'dGVudCA9ICh0eXBlb2YgZXJyTXNnID09PSAnc3RyaW5nJykgPyBlcnJNc2cgOiAnJzsKICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgncGFzc0lucHV0',
    'JykuZm9jdXMoKTsgfSwgNjApOwogIH0KCiAgZnVuY3Rpb24gc2hvd0FwcCgpewogICAgJCgnbG9naW5WaWV3JykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7',
    'CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsK',
    'ICAgICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgcmVmcmVzaFN0YXRlKCk7CiAgICBjbGVhckludGVydmFsKHN0YXRl',
    'UG9sbFRpbWVyKTsKICAgIHN0YXRlUG9sbFRpbWVyID0gc2V0SW50ZXJ2YWwocmVmcmVzaFN0YXRlLCA0MDAwKTsKICB9CgogIGZ1bmN0aW9uIHJlZnJlc2hT',
    'dGF0ZSgpewogICAgcmV0dXJuIGFwaSgnL2FwaS9zdGF0ZScsIHt9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICBpZiAoIWRhdGEgfHwgIWRhdGEub2sp',
    'IHJldHVybjsKICAgICAgc3RhdGUgPSBkYXRhOwogICAgICAkKCdzdGF0dXNEb3QnKS5jbGFzc0xpc3QucmVtb3ZlKCdvZmYnKTsKICAgICAgJCgnc3RhdHVz',
    'U3ViJykudGV4dENvbnRlbnQgPSBkYXRhLmFjdGl2ZUFwcCA/ICgnQWN0aXZlOiAnICsgZGF0YS5hY3RpdmVBcHApIDogKCdQbGF5T25UViB2JyArIChkYXRh',
    'LnZlcnNpb24gfHwgJycpKTsKICAgICAgaWYgKCQoJ2xpdmVUdkJhcicpKSAkKCdsaXZlVHZCYXInKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhZGF0',
    'YS5saXZlVHZBY3RpdmUpOwogICAgICBpZiAodHlwZW9mIGRhdGEudm9sdW1lID09PSAnbnVtYmVyJykgewogICAgICAgICQoJ3ZvbFNsaWRlcicpLnZhbHVl',
    'ID0gU3RyaW5nKGRhdGEudm9sdW1lKTsKICAgICAgICAkKCd2b2xMYmwnKS50ZXh0Q29udGVudCA9IGRhdGEudm9sdW1lICsgJyUnOwogICAgICB9CiAgICAg',
    'ICQoJ2J0bk11dGUnKS50ZXh0Q29udGVudCA9IGRhdGEubXV0ZWQgPyAnVW5tdXRlJyA6ICdNdXRlJzsKICAgICAgaWYgKHNlbFRhYiA+PSAoc3RhdGUudGFi',
    'cyB8fCBbXSkubGVuZ3RoKSBzZWxUYWIgPSAwOwogICAgICByZW5kZXJFZGl0b3IoKTsKICAgIH0pLmNhdGNoKGZ1bmN0aW9uKCl7CiAgICAgICQoJ3N0YXR1',
    'c0RvdCcpLmNsYXNzTGlzdC5hZGQoJ29mZicpOwogICAgfSk7CiAgfQoKICBmdW5jdGlvbiBkb0xvZ2luKCl7CiAgICBpZiAobG9naW5JbkZsaWdodCkgcmV0',
    'dXJuOwogICAgdmFyIHB3ZCA9ICgkKCdwYXNzSW5wdXQnKS52YWx1ZSB8fCAnJykudHJpbSgpOwogICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9ICcn',
    'OwogICAgaWYgKCFwd2QpIHsgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9IFQud3JvbmdQYXNzOyByZXR1cm47IH0KICAgIGxvZ2luSW5GbGlnaHQgPSB0',
    'cnVlOwogICAgJCgnYnRuTG9naW4nKS5kaXNhYmxlZCA9IHRydWU7CiAgICBhcGkoJy9hcGkvYXV0aCcsIHsgcGFzc3dvcmQ6IHB3ZCB9KS50aGVuKGZ1bmN0',
    'aW9uKHJlcyl7CiAgICAgIGxvZ2luSW5GbGlnaHQgPSBmYWxzZTsKICAgICAgJCgnYnRuTG9naW4nKS5kaXNhYmxlZCA9IGZhbHNlOwogICAgICBpZiAocmVz',
    'ICYmIHJlcy5vaykgewogICAgICAgIHNob3dBcHAoKTsKICAgICAgfSBlbHNlIGlmIChyZXMgJiYgcmVzLl9zdGF0dXMgPT09IDQyOSkgewogICAgICAgICQo',
    'J2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSBULnRvb01hbnk7CiAgICAgIH0gZWxzZSB7CiAgICAgICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9IFQu',
    'd3JvbmdQYXNzOwogICAgICAgICQoJ3Bhc3NJbnB1dCcpLmZvY3VzKCk7CiAgICAgICAgJCgncGFzc0lucHV0Jykuc2VsZWN0KCk7CiAgICAgIH0KICAgIH0p',
    'LmNhdGNoKGZ1bmN0aW9uKCl7CiAgICAgIGxvZ2luSW5GbGlnaHQgPSBmYWxzZTsKICAgICAgJCgnYnRuTG9naW4nKS5kaXNhYmxlZCA9IGZhbHNlOwogICAg',
    'ICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7CiAgICB9KTsKICB9CgogIC8vIFRhYiBzd2l0Y2hlcgogIHZhciBuYXZCdG5zID0g',
    'ZG9jdW1lbnQucXVlcnlTZWxlY3RvckFsbCgnI2JvdHRvbU5hdiBidXR0b24nKTsKICBuYXZCdG5zLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0bi5h',
    'ZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIHZhciB0YXJnZXQgPSBidG4uZ2V0QXR0cmlidXRlKCdkYXRhLXRhYicpOwogICAg',
    'ICBuYXZCdG5zLmZvckVhY2goZnVuY3Rpb24oYil7IGIuY2xhc3NMaXN0LnRvZ2dsZSgnYWN0aXZlJywgYiA9PT0gYnRuKTsgfSk7CiAgICAgICQoJ3RhYkti',
    'JykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgdGFyZ2V0ICE9PSAna2InKTsKICAgICAgJCgndGFiUmVtb3RlJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlk',
    'ZGVuJywgdGFyZ2V0ICE9PSAncmVtb3RlJyk7CiAgICAgICQoJ3RhYkVkaXRvcicpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsIHRhcmdldCAhPT0gJ2Vk',
    'aXRvcicpOwogICAgICBpZiAodGFyZ2V0ID09PSAnZWRpdG9yJykgcmVmcmVzaFN0YXRlKCk7CiAgICB9KTsKICB9KTsKCiAgLy8gQXV0aCBldmVudHMKICAk',
    'KCdidG5Mb2dpbicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZG9Mb2dpbik7CiAgJCgnYnRuU2hvd1Bhc3MnKS5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7CiAgICBsb2dpblBhc3NWaXNpYmxlID0gIWxvZ2luUGFzc1Zpc2libGU7CiAgICAkKCdwYXNzSW5wdXQnKS50eXBlID0gbG9naW5Q',
    'YXNzVmlzaWJsZSA/ICd0ZXh0JyA6ICdwYXNzd29yZCc7CiAgICAkKCdidG5TaG93UGFzcycpLnRleHRDb250ZW50ID0gbG9naW5QYXNzVmlzaWJsZSA/IFQu',
    'aGlkZSA6IFQuc2hvdzsKICB9KTsKICAkKCdwYXNzSW5wdXQnKS5hZGRFdmVudExpc3RlbmVyKCdrZXlkb3duJywgZnVuY3Rpb24oZSl7IGlmIChlLmtleSA9',
    'PT0gJ0VudGVyJykgZG9Mb2dpbigpOyB9KTsKICAkKCdidG5Mb2dvdXQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBhcGko',
    'Jy9hcGkvbG9nb3V0Jywge30pLmZpbmFsbHkoZnVuY3Rpb24oKXsgc2hvd0xvZ2luKCcnKTsgfSk7CiAgfSk7CgogIC8vIEtleWJvYXJkICYgUGFzdGUKICBm',
    'dW5jdGlvbiBzZW5kVHlwZWRUZXh0KHNlbmRFbnRlcil7CiAgICB2YXIgZWwgPSBwYXNzTW9kZSA/ICQoJ2tiUGFzcycpIDogJCgna2JUZXh0Jyk7CiAgICB2',
    'YXIgdHh0ID0gZWwudmFsdWU7CiAgICBpZiAoIXR4dCAmJiAhc2VuZEVudGVyKSByZXR1cm47CiAgICBhcGkoJy9hcGkvdHlwZScsIHsgdGV4dDogdHh0LCBz',
    'ZW5kRW50ZXI6ICEhc2VuZEVudGVyLCBtYXNrZWQ6ICEhcGFzc01vZGUgfSkudGhlbihmdW5jdGlvbihyKXsKICAgICAgaWYgKHIgJiYgci5vaykgewogICAg',
    'ICAgIGVsLnZhbHVlID0gJyc7CiAgICAgICAgc2hvd1RvYXN0KFQuc2VudCk7CiAgICAgIH0KICAgIH0pOwogIH0KICAkKCdidG5TZW5kVGV4dCcpLmFkZEV2',
    'ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgc2VuZFR5cGVkVGV4dChmYWxzZSk7IH0pOwogICQoJ2J0blNlbmRFbnRlcicpLmFkZEV2ZW50TGlz',
    'dGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgc2VuZFR5cGVkVGV4dCh0cnVlKTsgfSk7CiAgJCgnYnRuQ2xlYXJUZXh0JykuYWRkRXZlbnRMaXN0ZW5lcign',
    'Y2xpY2snLCBmdW5jdGlvbigpeyAkKCdrYlRleHQnKS52YWx1ZSA9ICcnOyAkKCdrYlBhc3MnKS52YWx1ZSA9ICcnOyB9KTsKICAkKCdidG5Ub2dnbGVNYXNr',
    'JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgcGFzc01vZGUgPSAhcGFzc01vZGU7CiAgICAkKCdrYlRleHQnKS5jbGFzc0xp',
    'c3QudG9nZ2xlKCdoaWRkZW4nLCBwYXNzTW9kZSk7CiAgICAkKCdrYlBhc3MnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhcGFzc01vZGUpOwogICAg',
    'JCgnYnRuVG9nZ2xlTWFzaycpLnRleHRDb250ZW50ID0gcGFzc01vZGUgPyBULnBsYWluTW9kZSA6IFQucGFzc01vZGU7CiAgICAocGFzc01vZGUgPyAkKCdr',
    'YlBhc3MnKSA6ICQoJ2tiVGV4dCcpKS5mb2N1cygpOwogIH0pOwogIGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJ1tkYXRhLWtleV0nKS5mb3JFYWNoKGZ1',
    'bmN0aW9uKGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICBhcGkoJy9hcGkvdHlwZScsIHsgc3BlY2lh',
    'bEtleTogYnRuLmdldEF0dHJpYnV0ZSgnZGF0YS1rZXknKSB9KTsKICAgIH0pOwogIH0pOwoKICAvLyBSZW1vdGUgJiBUb3VjaHBhZAogIGRvY3VtZW50LnF1',
    'ZXJ5U2VsZWN0b3JBbGwoJ1tkYXRhLW5hdl0nKS5mb3JFYWNoKGZ1bmN0aW9uKGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5j',
    'dGlvbigpewogICAgICBhcGkoJy9hcGkvbmF2JywgeyBhY3Rpb246IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtbmF2JykgfSkudGhlbihmdW5jdGlvbigpewog',
    'ICAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAzMDApOwogICAgICB9KTsKICAgIH0pOwogIH0pOwoKICB2YXIgcGFkID0gJCgndG91Y2hwYWQnKTsK',
    'ICB2YXIgdEFjdGl2ZSA9IGZhbHNlLCB0TGFzdFggPSAwLCB0TGFzdFkgPSAwLCB0U3RhcnRYID0gMCwgdFN0YXJ0WSA9IDAsIHRTdGFydFRpbWUgPSAwLCB0',
    'TWF4VG91Y2hlcyA9IDA7CiAgdmFyIGFjY1ggPSAwLCBhY2NZID0gMCwgbW92ZVRpbWVyID0gbnVsbDsKICBmdW5jdGlvbiBmbHVzaE1vdXNlTW92ZSgpewog',
    'ICAgbW92ZVRpbWVyID0gbnVsbDsKICAgIHZhciBkeCA9IE1hdGgucm91bmQoYWNjWCksIGR5ID0gTWF0aC5yb3VuZChhY2NZKTsKICAgIGFjY1ggLT0gZHg7',
    'IGFjY1kgLT0gZHk7CiAgICBpZiAoZHggIT09IDAgfHwgZHkgIT09IDApIHsKICAgICAgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdtb3ZlJywgZHg6',
    'IGR4LCBkeTogZHkgfSk7CiAgICB9CiAgfQogIHBhZC5hZGRFdmVudExpc3RlbmVyKCd0b3VjaHN0YXJ0JywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnRE',
    'ZWZhdWx0KCk7CiAgICB0QWN0aXZlID0gdHJ1ZTsKICAgIHRNYXhUb3VjaGVzID0gTWF0aC5tYXgodE1heFRvdWNoZXMsIGUudG91Y2hlcy5sZW5ndGgpOwog',
    'ICAgdmFyIHAgPSBlLnRvdWNoZXNbMF07CiAgICB0TGFzdFggPSB0U3RhcnRYID0gcC5jbGllbnRYOwogICAgdExhc3RZID0gdFN0YXJ0WSA9IHAuY2xpZW50',
    'WTsKICAgIHRTdGFydFRpbWUgPSBEYXRlLm5vdygpOwogIH0sIHsgcGFzc2l2ZTogZmFsc2UgfSk7CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3RvdWNobW92',
    'ZScsIGZ1bmN0aW9uKGUpewogICAgZS5wcmV2ZW50RGVmYXVsdCgpOwogICAgaWYgKCF0QWN0aXZlIHx8IGUudG91Y2hlcy5sZW5ndGggPT09IDApIHJldHVy',
    'bjsKICAgIHZhciBwID0gZS50b3VjaGVzWzBdOwogICAgYWNjWCArPSAocC5jbGllbnRYIC0gdExhc3RYKSAqIDEuNzU7CiAgICBhY2NZICs9IChwLmNsaWVu',
    'dFkgLSB0TGFzdFkpICogMS43NTsKICAgIHRMYXN0WCA9IHAuY2xpZW50WDsgdExhc3RZID0gcC5jbGllbnRZOwogICAgaWYgKCFtb3ZlVGltZXIpIG1vdmVU',
    'aW1lciA9IHNldFRpbWVvdXQoZmx1c2hNb3VzZU1vdmUsIDMyKTsKICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIHBhZC5hZGRFdmVudExpc3RlbmVyKCd0',
    'b3VjaGVuZCcsIGZ1bmN0aW9uKGUpewogICAgZS5wcmV2ZW50RGVmYXVsdCgpOwogICAgaWYgKGUudG91Y2hlcy5sZW5ndGggPiAwKSByZXR1cm47CiAgICB0',
    'QWN0aXZlID0gZmFsc2U7CiAgICB2YXIgZHQgPSBEYXRlLm5vdygpIC0gdFN0YXJ0VGltZTsKICAgIHZhciBkaXN0ID0gTWF0aC5oeXBvdCh0TGFzdFggLSB0',
    'U3RhcnRYLCB0TGFzdFkgLSB0U3RhcnRZKTsKICAgIGlmIChkdCA8IDI0MCAmJiBkaXN0IDwgMTApIHsKICAgICAgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rp',
    'b246ICdjbGljaycsIGJ1dHRvbjogdE1heFRvdWNoZXMgPj0gMiA/ICdyaWdodCcgOiAnbGVmdCcgfSk7CiAgICB9CiAgICB0TWF4VG91Y2hlcyA9IDA7CiAg',
    'fSwgeyBwYXNzaXZlOiBmYWxzZSB9KTsKICAvLyBEZXNrdG9wIHBvaW50ZXIgZmFsbGJhY2sgZm9yIHRvdWNocGFkCiAgdmFyIG1Eb3duID0gZmFsc2U7CiAg',
    'cGFkLmFkZEV2ZW50TGlzdGVuZXIoJ21vdXNlZG93bicsIGZ1bmN0aW9uKGUpeyBtRG93biA9IHRydWU7IHRMYXN0WCA9IHRTdGFydFggPSBlLmNsaWVudFg7',
    'IHRMYXN0WSA9IHRTdGFydFkgPSBlLmNsaWVudFk7IHRTdGFydFRpbWUgPSBEYXRlLm5vdygpOyB9KTsKICB3aW5kb3cuYWRkRXZlbnRMaXN0ZW5lcignbW91',
    'c2Vtb3ZlJywgZnVuY3Rpb24oZSl7CiAgICBpZiAoIW1Eb3duKSByZXR1cm47CiAgICBhY2NYICs9IChlLmNsaWVudFggLSB0TGFzdFgpICogMS41OwogICAg',
    'YWNjWSArPSAoZS5jbGllbnRZIC0gdExhc3RZKSAqIDEuNTsKICAgIHRMYXN0WCA9IGUuY2xpZW50WDsgdExhc3RZID0gZS5jbGllbnRZOwogICAgaWYgKCFt',
    'b3ZlVGltZXIpIG1vdmVUaW1lciA9IHNldFRpbWVvdXQoZmx1c2hNb3VzZU1vdmUsIDMyKTsKICB9KTsKICB3aW5kb3cuYWRkRXZlbnRMaXN0ZW5lcignbW91',
    'c2V1cCcsIGZ1bmN0aW9uKCl7CiAgICBpZiAoIW1Eb3duKSByZXR1cm47CiAgICBtRG93biA9IGZhbHNlOwogICAgaWYgKERhdGUubm93KCkgLSB0U3RhcnRU',
    'aW1lIDwgMjIwICYmIE1hdGguaHlwb3QodExhc3RYIC0gdFN0YXJ0WCwgdExhc3RZIC0gdFN0YXJ0WSkgPCA4KSB7CiAgICAgIGFwaSgnL2FwaS9tb3VzZScs',
    'IHsgYWN0aW9uOiAnY2xpY2snLCBidXR0b246ICdsZWZ0JyB9KTsKICAgIH0KICB9KTsKICAkKCdidG5MQ2xpY2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnY2xpY2snLCBidXR0b246ICdsZWZ0JyB9KTsgfSk7CiAgJCgnYnRuUkNsaWNr',
    'JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9uOiAncmln',
    'aHQnIH0pOyB9KTsKICAkKCdidG5TY3JvbGxVcCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21vdXNlJywgeyBh',
    'Y3Rpb246ICd3aGVlbCcsIGRlbHRhOiAzIH0pOyB9KTsKICAkKCdidG5TY3JvbGxEbicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsg',
    'YXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICd3aGVlbCcsIGRlbHRhOiAtMyB9KTsgfSk7CgogIC8vIFZvbHVtZQogIHZhciB2b2xEZWJvdW5jZSA9IG51',
    'bGw7CiAgJCgndm9sU2xpZGVyJykuYWRkRXZlbnRMaXN0ZW5lcignaW5wdXQnLCBmdW5jdGlvbigpewogICAgdmFyIHYgPSBwYXJzZUludCh0aGlzLnZhbHVl',
    'LCAxMCkgfHwgMDsKICAgICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gdiArICclJzsKICAgIGNsZWFyVGltZW91dCh2b2xEZWJvdW5jZSk7CiAgICB2b2xE',
    'ZWJvdW5jZSA9IHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2VudDogdiB9KTsgfSwgOTApOwogIH0pOwogICQoJ2J0',
    'blZvbERuJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgdmFyIHYgPSBNYXRoLm1heCgwLCAocGFyc2VJbnQoJCgndm9sU2xp',
    'ZGVyJykudmFsdWUsIDEwKSB8fCAwKSAtIDUpOwogICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcodik7ICQoJ3ZvbExibCcpLnRleHRDb250ZW50',
    'ID0gdiArICclJzsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHBlcmNlbnQ6IHYgfSk7CiAgfSk7CiAgJCgnYnRuVm9sVXAnKS5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IE1hdGgubWluKDEwMCwgKHBhcnNlSW50KCQoJ3ZvbFNsaWRlcicpLnZhbHVlLCAxMCkgfHwgMCkg',
    'KyA1KTsKICAgICQoJ3ZvbFNsaWRlcicpLnZhbHVlID0gU3RyaW5nKHYpOyAkKCd2b2xMYmwnKS50ZXh0Q29udGVudCA9IHYgKyAnJSc7CiAgICBhcGkoJy9h',
    'cGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOwogIH0pOwogICQoJ2J0bk11dGUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAg',
    'ICBhcGkoJy9hcGkvdm9sdW1lJywgeyB0b2dnbGVNdXRlOiB0cnVlIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI1MCk7',
    'IH0pOwogIH0pOwoKICAvLyBQb3dlciAoMi1zdGVwIGNvbmZpcm1hdGlvbikKICBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCdbZGF0YS1wb3dlcl0nKS5m',
    'b3JFYWNoKGZ1bmN0aW9uKGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICBwZW5kaW5nUG93ZXIgPSBi',
    'dG4uZ2V0QXR0cmlidXRlKCdkYXRhLXBvd2VyJyk7CiAgICAgICQoJ3Bvd2VyQ29uZmlybVR4dCcpLnRleHRDb250ZW50ID0gVC5jb25maXJtUG93ZXIgKyAn',
    'ICgnICsgYnRuLnRleHRDb250ZW50ICsgJyknOwogICAgICAkKCdwb3dlckNvbmZpcm0nKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgIH0pOwog',
    'IH0pOwogICQoJ2J0blBvd2VyTm8nKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHBlbmRpbmdQb3dlciA9ICcnOyAkKCdwb3dlckNv',
    'bmZpcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgnYnRuUG93ZXJZZXMnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9u',
    'KCl7CiAgICBpZiAoIXBlbmRpbmdQb3dlcikgcmV0dXJuOwogICAgdmFyIGFjdCA9IHBlbmRpbmdQb3dlcjsKICAgIHBlbmRpbmdQb3dlciA9ICcnOwogICAg',
    'JCgncG93ZXJDb25maXJtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICBhcGkoJy9hcGkvcG93ZXInLCB7IGFjdGlvbjogYWN0IH0pLnRoZW4oZnVu',
    'Y3Rpb24oKXsgc2hvd1RvYXN0KFQuc2VudCk7IH0pOwogIH0pOwoKICAvLyBRdWljayBFZGl0b3IKICBmdW5jdGlvbiBidWlsZFN3YXRjaGVzKCl7CiAgICB2',
    'YXIgYm94ID0gJCgnYWNjZW50U3dhdGNoZXMnKTsKICAgIGJveC50ZXh0Q29udGVudCA9ICcnOwogICAgQUNDRU5UUy5mb3JFYWNoKGZ1bmN0aW9uKGhleCl7',
    'CiAgICAgIHZhciBiID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGIudHlwZSA9ICdidXR0b24nOwogICAgICBiLmNsYXNzTmFt',
    'ZSA9ICdzdycgKyAoaGV4LnRvTG93ZXJDYXNlKCkgPT09IGNob3NlbkFjY2VudC50b0xvd2VyQ2FzZSgpID8gJyBzZWwnIDogJycpOwogICAgICBiLnN0eWxl',
    'LmJhY2tncm91bmQgPSBoZXg7CiAgICAgIGIuc2V0QXR0cmlidXRlKCdhcmlhLWxhYmVsJywgaGV4KTsKICAgICAgYi5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7IGNob3NlbkFjY2VudCA9IGhleDsgYnVpbGRTd2F0Y2hlcygpOyB9KTsKICAgICAgYm94LmFwcGVuZENoaWxkKGIpOwogICAgfSk7',
    'CiAgfQoKICBmdW5jdGlvbiByZW5kZXJFZGl0b3IoKXsKICAgIHZhciB0YWJzID0gc3RhdGUudGFicyB8fCBbXTsKICAgIHZhciBiYXIgPSAkKCdjYXRCYXIn',
    'KTsKICAgIGJhci50ZXh0Q29udGVudCA9ICcnOwogICAgdGFicy5mb3JFYWNoKGZ1bmN0aW9uKHRhYiwgaWR4KXsKICAgICAgdmFyIGIgPSBkb2N1bWVudC5j',
    'cmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgYi5jbGFzc05hbWUgPSAnY2hpcCcgKyAoaWR4ID09PSBzZWxUYWIgPyAnIGFjdGl2ZScgOiAnJyk7CiAg',
    'ICAgIGIudGV4dENvbnRlbnQgPSB0YWIubGFiZWwgfHwgKCdUYWIgJyArIChpZHggKyAxKSk7CiAgICAgIGIuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpeyBzZWxUYWIgPSBpZHg7IHJlbmRlckVkaXRvcigpOyB9KTsKICAgICAgYmFyLmFwcGVuZENoaWxkKGIpOwogICAgfSk7CiAgICAkKCdidG5D',
    'YXREZWwnKS5kaXNhYmxlZCA9IHRhYnMubGVuZ3RoIDw9IDE7CiAgICAkKCdidG5DYXRMZWZ0JykuZGlzYWJsZWQgPSBzZWxUYWIgPD0gMDsKICAgICQoJ2J0',
    'bkNhdFJpZ2h0JykuZGlzYWJsZWQgPSBzZWxUYWIgPj0gdGFicy5sZW5ndGggLSAxOwoKICAgIHZhciBsaXN0ID0gJCgndGlsZUxpc3QnKTsKICAgIGxpc3Qu',
    'dGV4dENvbnRlbnQgPSAnJzsKICAgIHZhciBjdXJUYWIgPSB0YWJzW3NlbFRhYl07CiAgICBpZiAoIWN1clRhYikgcmV0dXJuOwogICAgdmFyIGl0ZW1zID0g',
    'Y3VyVGFiLml0ZW1zIHx8IFtdOwogICAgaWYgKGl0ZW1zLmxlbmd0aCA9PT0gMCkgewogICAgICB2YXIgZW1wdHkgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50',
    'KCdwJyk7CiAgICAgIGVtcHR5LmNsYXNzTmFtZSA9ICdtdXRlZCc7CiAgICAgIGVtcHR5LnRleHRDb250ZW50ID0gJ05vIHRpbGVzIGluIHRoaXMgY2F0ZWdv',
    'cnkgeWV0Lic7CiAgICAgIGxpc3QuYXBwZW5kQ2hpbGQoZW1wdHkpOwogICAgICByZXR1cm47CiAgICB9CiAgICBpdGVtcy5mb3JFYWNoKGZ1bmN0aW9uKGl0',
    'LCBpZHgpewogICAgICB2YXIgcm93ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHJvdy5jbGFzc05hbWUgPSAndGlsZS1pdGVtJzsK',
    'CiAgICAgIHZhciBzdyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBzdy5jbGFzc05hbWUgPSAndGlsZS1zd2F0Y2gnOwogICAgICBz',
    'dy5zdHlsZS5iYWNrZ3JvdW5kID0gaXQuYWNjZW50Q29sb3IgfHwgJyMzOGJkZjgnOwogICAgICByb3cuYXBwZW5kQ2hpbGQoc3cpOwoKICAgICAgdmFyIG1l',
    'dGEgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgbWV0YS5jbGFzc05hbWUgPSAndGlsZS1tZXRhJzsKICAgICAgdmFyIHRpdGxlRWwg',
    'PSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgdGl0bGVFbC5jbGFzc05hbWUgPSAndGlsZS10aXRsZSc7CiAgICAgIHRpdGxlRWwudGV4',
    'dENvbnRlbnQgPSBpdC50aXRsZSB8fCAnQXBwJzsKICAgICAgdmFyIGJkZyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ3NwYW4nKTsKICAgICAgYmRnLmNs',
    'YXNzTmFtZSA9ICdiYWRnZSc7CiAgICAgIGJkZy50ZXh0Q29udGVudCA9IChpdC5raW5kIHx8ICdhcHAnKSArICcgwrcgJyArIChpdC50aWxlU2l6ZSB8fCAn',
    'MXgxJyk7CiAgICAgIHRpdGxlRWwuYXBwZW5kQ2hpbGQoYmRnKTsKICAgICAgbWV0YS5hcHBlbmRDaGlsZCh0aXRsZUVsKTsKCiAgICAgIHZhciBzdWJFbCA9',
    'IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBzdWJFbC5jbGFzc05hbWUgPSAndGlsZS1zdWInOwogICAgICBzdWJFbC50ZXh0Q29udGVu',
    'dCA9IGl0LnB3YVVybCB8fCBpdC5zdWJ0aXRsZSB8fCAnJzsKICAgICAgbWV0YS5hcHBlbmRDaGlsZChzdWJFbCk7CiAgICAgIHJvdy5hcHBlbmRDaGlsZCht',
    'ZXRhKTsKCiAgICAgIHZhciBhY3Rpb25zID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIGFjdGlvbnMuY2xhc3NOYW1lID0gJ3Jvdyc7',
    'CiAgICAgIGFjdGlvbnMuc3R5bGUuZ2FwID0gJzRweCc7CgogICAgICB2YXIgdXBCdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAg',
    'ICAgdXBCdG4uY2xhc3NOYW1lID0gJ3NtJzsKICAgICAgdXBCdG4udGV4dENvbnRlbnQgPSAn4payJzsKICAgICAgdXBCdG4uZGlzYWJsZWQgPSBpZHggPT09',
    'IDA7CiAgICAgIHVwQnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgICBhcGkoJy9hcGkvZWRpdG9yL3RpbGUtbW92ZScs',
    'IHsgdGFiSW5kZXg6IHNlbFRhYiwgZnJvbUluZGV4OiBpZHgsIHRvSW5kZXg6IGlkeCAtIDEgfSkudGhlbihmdW5jdGlvbigpeyBzZXRUaW1lb3V0KHJlZnJl',
    'c2hTdGF0ZSwgMjIwKTsgfSk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxkKHVwQnRuKTsKCiAgICAgIHZhciBkbkJ0biA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBkbkJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICBkbkJ0bi50ZXh0Q29udGVudCA9ICfilrwnOwog',
    'ICAgICBkbkJ0bi5kaXNhYmxlZCA9IGlkeCA9PT0gaXRlbXMubGVuZ3RoIC0gMTsKICAgICAgZG5CdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5j',
    'dGlvbigpewogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1tb3ZlJywgeyB0YWJJbmRleDogc2VsVGFiLCBmcm9tSW5kZXg6IGlkeCwgdG9JbmRleDog',
    'aWR4ICsgMSB9KS50aGVuKGZ1bmN0aW9uKCl7IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyMjApOyB9KTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBw',
    'ZW5kQ2hpbGQoZG5CdG4pOwoKICAgICAgdmFyIGNvdkJ0biA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBjb3ZCdG4uY2xhc3NO',
    'YW1lID0gJ3NtJzsKICAgICAgY292QnRuLnRleHRDb250ZW50ID0gJ/CflrwnOwogICAgICBjb3ZCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5j',
    'dGlvbigpewogICAgICAgIGNvdmVyVXBsb2FkVGFyZ2V0ID0geyB0YWJJbmRleDogc2VsVGFiLCBpdGVtSWQ6IGl0LmlkIH07CiAgICAgICAgJCgnY292ZXJG',
    'aWxlJykudmFsdWUgPSAnJzsKICAgICAgICAkKCdjb3ZlckZpbGUnKS5jbGljaygpOwogICAgICB9KTsKICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZChjb3ZC',
    'dG4pOwoKICAgICAgdmFyIGVkQnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGVkQnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAg',
    'ICAgIGVkQnRuLnRleHRDb250ZW50ID0gJ+Kcjic7CiAgICAgIGVkQnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgb3BlblRpbGVG',
    'b3JtKGl0KTsgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5kQ2hpbGQoZWRCdG4pOwoKICAgICAgdmFyIGRlbEJ0biA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQo',
    'J2J1dHRvbicpOwogICAgICBkZWxCdG4uY2xhc3NOYW1lID0gJ3NtIGRhbmdlcic7CiAgICAgIGRlbEJ0bi50ZXh0Q29udGVudCA9ICfinJUnOwogICAgICBk',
    'ZWxCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAgIGlmIChkZWxCdG4uZ2V0QXR0cmlidXRlKCdkYXRhLWFybScpICE9',
    'PSAnMScpIHsKICAgICAgICAgIGRlbEJ0bi5zZXRBdHRyaWJ1dGUoJ2RhdGEtYXJtJywgJzEnKTsKICAgICAgICAgIGRlbEJ0bi50ZXh0Q29udGVudCA9ICc/',
    'JzsKICAgICAgICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgZGVsQnRuLnJlbW92ZUF0dHJpYnV0ZSgnZGF0YS1hcm0nKTsgZGVsQnRuLnRleHRDb250ZW50',
    'ID0gJ+KclSc7IH0sIDMwMDApOwogICAgICAgICAgcmV0dXJuOwogICAgICAgIH0KICAgICAgICBhcGkoJy9hcGkvZWRpdG9yL3RpbGUtZGVsZXRlJywgeyB0',
    'YWJJbmRleDogc2VsVGFiLCBpdGVtSWQ6IGl0LmlkIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgICAgIHNob3dUb2FzdChULnNhdmVkKTsKICAgICAgICAg',
    'IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNDApOwogICAgICAgIH0pOwogICAgICB9KTsKICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZChkZWxCdG4pOwoK',
    'ICAgICAgcm93LmFwcGVuZENoaWxkKGFjdGlvbnMpOwogICAgICBsaXN0LmFwcGVuZENoaWxkKHJvdyk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIG9wZW5U',
    'aWxlRm9ybShpdGVtKXsKICAgIGVkaXRpbmdUaWxlSWQgPSBpdGVtID8gaXRlbS5pZCA6ICcnOwogICAgZWRpdGluZ1RpbGVLaW5kID0gaXRlbSA/IChpdGVt',
    'LmtpbmQgfHwgJ3B3YScpIDogJ3B3YSc7CiAgICAkKCdmVGl0bGUnKS52YWx1ZSA9IGl0ZW0gPyAoaXRlbS50aXRsZSB8fCAnJykgOiAnJzsKICAgICQoJ2ZT',
    'dWInKS52YWx1ZSA9IGl0ZW0gPyAoaXRlbS5zdWJ0aXRsZSB8fCAnJykgOiAnJzsKICAgICQoJ2ZVcmwnKS52YWx1ZSA9IGl0ZW0gPyAoaXRlbS5wd2FVcmwg',
    'fHwgJycpIDogJ2h0dHBzOi8vJzsKICAgICQoJ2ZTaXplJykudmFsdWUgPSBpdGVtID8gKGl0ZW0udGlsZVNpemUgfHwgJzF4MScpIDogJzF4MSc7CiAgICAk',
    'KCdmSXNvJykudmFsdWUgPSAoaXRlbSAmJiBpdGVtLnB3YUlzb2xhdGVkUHJvZmlsZSA9PT0gZmFsc2UpID8gJzAnIDogJzEnOwogICAgY2hvc2VuQWNjZW50',
    'ID0gKGl0ZW0gJiYgaXRlbS5hY2NlbnRDb2xvcikgPyBpdGVtLmFjY2VudENvbG9yIDogJyMzOGJkZjgnOwogICAgdmFyIGlzUHdhID0gZWRpdGluZ1RpbGVL',
    'aW5kID09PSAncHdhJzsKICAgICQoJ3VybEZpZWxkJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgIWlzUHdhKTsKICAgICQoJ2lzb0ZpZWxkJykuY2xh',
    'c3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgIWlzUHdhKTsKICAgIGJ1aWxkU3dhdGNoZXMoKTsKICAgICQoJ3RpbGVGb3JtJykuY2xhc3NMaXN0LnJlbW92ZSgn',
    'aGlkZGVuJyk7CiAgICAkKCdmVGl0bGUnKS5mb2N1cygpOwogIH0KCiAgJCgnYnRuQWRkVGlsZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsgb3BlblRpbGVGb3JtKG51bGwpOyB9KTsKICAkKCdidG5UaWxlQ2FuY2VsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyAk',
    'KCd0aWxlRm9ybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9KTsKICAkKCdidG5UaWxlU2F2ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVu',
    'Y3Rpb24oKXsKICAgIHZhciB0aXRsZSA9ICgkKCdmVGl0bGUnKS52YWx1ZSB8fCAnJykudHJpbSgpOwogICAgaWYgKCF0aXRsZSkgcmV0dXJuOwogICAgdmFy',
    'IHBheWxvYWQgPSB7CiAgICAgIHRhYkluZGV4OiBzZWxUYWIsCiAgICAgIGl0ZW1JZDogZWRpdGluZ1RpbGVJZCwKICAgICAgdGl0bGU6IHRpdGxlLAogICAg',
    'ICBzdWJ0aXRsZTogKCQoJ2ZTdWInKS52YWx1ZSB8fCAnJykudHJpbSgpLAogICAgICB0aWxlU2l6ZTogJCgnZlNpemUnKS52YWx1ZSwKICAgICAgYWNjZW50',
    'Q29sb3I6IGNob3NlbkFjY2VudCwKICAgICAgcHdhVXJsOiBlZGl0aW5nVGlsZUtpbmQgPT09ICdwd2EnID8gKCQoJ2ZVcmwnKS52YWx1ZSB8fCAnJykudHJp',
    'bSgpIDogJycsCiAgICAgIHB3YUlzb2xhdGVkUHJvZmlsZTogJCgnZklzbycpLnZhbHVlID09PSAnMScKICAgIH07CiAgICBhcGkoJy9hcGkvZWRpdG9yL3Rp',
    'bGUnLCBwYXlsb2FkKS50aGVuKGZ1bmN0aW9uKHIpewogICAgICBpZiAociAmJiByLm9rKSB7CiAgICAgICAgJCgndGlsZUZvcm0nKS5jbGFzc0xpc3QuYWRk',
    'KCdoaWRkZW4nKTsKICAgICAgICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI2MCk7CiAgICAgIH0gZWxz',
    'ZSBpZiAociAmJiByLmVycm9yKSB7CiAgICAgICAgc2hvd1RvYXN0KHIuZXJyb3IpOwogICAgICB9CiAgICB9KTsKICB9KTsKCiAgLy8gQ2F0ZWdvcnkgZWRp',
    'dG9yIGFjdGlvbnMKICAkKCdidG5BZGRDYXQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBjYXRGb3JtTW9kZSA9ICdhZGQn',
    'OwogICAgJCgnY2F0TmFtZUlucHV0JykudmFsdWUgPSAnJzsKICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2Nh',
    'dE5hbWVJbnB1dCcpLmZvY3VzKCk7CiAgfSk7CiAgJCgnYnRuQ2F0UmVuYW1lJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAg',
    'dmFyIGN1ciA9IChzdGF0ZS50YWJzIHx8IFtdKVtzZWxUYWJdOwogICAgaWYgKCFjdXIpIHJldHVybjsKICAgIGNhdEZvcm1Nb2RlID0gJ3JlbmFtZSc7CiAg',
    'ICAkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSA9IGN1ci5sYWJlbCB8fCAnJzsKICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsK',
    'ICAgICQoJ2NhdE5hbWVJbnB1dCcpLmZvY3VzKCk7CiAgfSk7CiAgJCgnYnRuQ2F0Q2FuY2VsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlv',
    'bigpeyAkKCdjYXRGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7IH0pOwogICQoJ2J0bkNhdFNhdmUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICB2YXIgbmFtZSA9ICgkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSB8fCAnJykudHJpbSgpOwogICAgaWYgKCFuYW1lKSByZXR1cm47',
    'CiAgICBhcGkoJy9hcGkvZWRpdG9yL3RhYicsIHsgbW9kZTogY2F0Rm9ybU1vZGUsIHRhYkluZGV4OiBzZWxUYWIsIGxhYmVsOiBuYW1lIH0pLnRoZW4oZnVu',
    'Y3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICAkKCdjYXRGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAgICAgc2hv',
    'd1RvYXN0KFQuc2F2ZWQpOwogICAgICAgIGlmIChjYXRGb3JtTW9kZSA9PT0gJ2FkZCcpIHNlbFRhYiA9IChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGg7CiAg',
    'ICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI2MCk7CiAgICAgIH0KICAgIH0pOwogIH0pOwogICQoJ2J0bkNhdExlZnQnKS5hZGRFdmVudExpc3Rl',
    'bmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBpZiAoc2VsVGFiIDw9IDApIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiLW1vdmUnLCB7IGZy',
    'b21JbmRleDogc2VsVGFiLCB0b0luZGV4OiBzZWxUYWIgLSAxIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgc2VsVGFiIC09IDE7IHNldFRpbWVvdXQocmVm',
    'cmVzaFN0YXRlLCAyNDApOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0UmlnaHQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAg',
    'ICBpZiAoc2VsVGFiID49IChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGggLSAxKSByZXR1cm47CiAgICBhcGkoJy9hcGkvZWRpdG9yL3RhYi1tb3ZlJywgeyBm',
    'cm9tSW5kZXg6IHNlbFRhYiwgdG9JbmRleDogc2VsVGFiICsgMSB9KS50aGVuKGZ1bmN0aW9uKCl7CiAgICAgIHNlbFRhYiArPSAxOyBzZXRUaW1lb3V0KHJl',
    'ZnJlc2hTdGF0ZSwgMjQwKTsKICAgIH0pOwogIH0pOwogICQoJ2J0bkNhdERlbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAg',
    'IGlmICgoc3RhdGUudGFicyB8fCBbXSkubGVuZ3RoIDw9IDEpIHJldHVybjsKICAgIGlmICgkKCdidG5DYXREZWwnKS5nZXRBdHRyaWJ1dGUoJ2RhdGEtYXJt',
    'JykgIT09ICcxJykgewogICAgICAkKCdidG5DYXREZWwnKS5zZXRBdHRyaWJ1dGUoJ2RhdGEtYXJtJywgJzEnKTsKICAgICAgJCgnYnRuQ2F0RGVsJykudGV4',
    'dENvbnRlbnQgPSBULmNvbmZpcm1EZWw7CiAgICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgnYnRuQ2F0RGVsJykucmVtb3ZlQXR0cmlidXRlKCdkYXRh',
    'LWFybScpOyAkKCdidG5DYXREZWwnKS50ZXh0Q29udGVudCA9ICdEZWxldGUnOyB9LCAzMDAwKTsKICAgICAgcmV0dXJuOwogICAgfQogICAgJCgnYnRuQ2F0',
    'RGVsJykucmVtb3ZlQXR0cmlidXRlKCdkYXRhLWFybScpOwogICAgJCgnYnRuQ2F0RGVsJykudGV4dENvbnRlbnQgPSAnRGVsZXRlJzsKICAgIGFwaSgnL2Fw',
    'aS9lZGl0b3IvdGFiLWRlbGV0ZScsIHsgdGFiSW5kZXg6IHNlbFRhYiB9KS50aGVuKGZ1bmN0aW9uKCl7CiAgICAgIGlmIChzZWxUYWIgPiAwKSBzZWxUYWIg',
    'LT0gMTsKICAgICAgc2hvd1RvYXN0KFQuc2F2ZWQpOwogICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgIH0pOwogIH0pOwoKICAvLyBJ',
    'bWFnZSB1cGxvYWQgaGVscGVyIChyZXNpemVzIGxhcmdlIGNhbWVyYSBwaG90b3MgY2xpZW50LXNpZGUgaW50byBjcmlzcCBKUEVHL1BORyA8IDJNQikKICBm',
    'dW5jdGlvbiB1cGxvYWRJbWFnZUZpbGUoZmlsZSwgdGFyZ2V0LCBleHRyYSl7CiAgICBpZiAoIWZpbGUpIHJldHVybjsKICAgIHZhciByZWFkZXIgPSBuZXcg',
    'RmlsZVJlYWRlcigpOwogICAgcmVhZGVyLm9ubG9hZCA9IGZ1bmN0aW9uKCl7CiAgICAgIHZhciBpbWcgPSBuZXcgSW1hZ2UoKTsKICAgICAgaW1nLm9ubG9h',
    'ZCA9IGZ1bmN0aW9uKCl7CiAgICAgICAgdmFyIG1heERpbSA9IHRhcmdldCA9PT0gJ3dhbGxwYXBlcicgPyAxOTIwIDogMTAyNDsKICAgICAgICB2YXIgdyA9',
    'IGltZy5uYXR1cmFsV2lkdGggfHwgaW1nLndpZHRoLCBoID0gaW1nLm5hdHVyYWxIZWlnaHQgfHwgaW1nLmhlaWdodDsKICAgICAgICBpZiAodyA+IG1heERp',
    'bSB8fCBoID4gbWF4RGltKSB7CiAgICAgICAgICB2YXIgcmF0aW8gPSBNYXRoLm1pbihtYXhEaW0gLyB3LCBtYXhEaW0gLyBoKTsKICAgICAgICAgIHcgPSBN',
    'YXRoLm1heCgxLCBNYXRoLnJvdW5kKHcgKiByYXRpbykpOwogICAgICAgICAgaCA9IE1hdGgubWF4KDEsIE1hdGgucm91bmQoaCAqIHJhdGlvKSk7CiAgICAg',
    'ICAgfQogICAgICAgIHZhciBjYW52YXMgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdjYW52YXMnKTsKICAgICAgICBjYW52YXMud2lkdGggPSB3OyBjYW52',
    'YXMuaGVpZ2h0ID0gaDsKICAgICAgICB2YXIgY3R4ID0gY2FudmFzLmdldENvbnRleHQoJzJkJyk7CiAgICAgICAgY3R4LmRyYXdJbWFnZShpbWcsIDAsIDAs',
    'IHcsIGgpOwogICAgICAgIHZhciBpc1BuZyA9IGZpbGUudHlwZSA9PT0gJ2ltYWdlL3BuZycgJiYgdGFyZ2V0ID09PSAnY292ZXInOwogICAgICAgIHZhciBk',
    'YXRhVXJsID0gaXNQbmcgPyBjYW52YXMudG9EYXRhVVJMKCdpbWFnZS9wbmcnKSA6IGNhbnZhcy50b0RhdGFVUkwoJ2ltYWdlL2pwZWcnLCAwLjg4KTsKICAg',
    'ICAgICB2YXIgY29tbWEgPSBkYXRhVXJsLmluZGV4T2YoJywnKTsKICAgICAgICB2YXIgYjY0ID0gY29tbWEgPj0gMCA/IGRhdGFVcmwuc2xpY2UoY29tbWEg',
    'KyAxKSA6IGRhdGFVcmw7CiAgICAgICAgdmFyIHBheWxvYWQgPSBPYmplY3QuYXNzaWduKHsgdGFyZ2V0OiB0YXJnZXQsIGRhdGFCYXNlNjQ6IGI2NCB9LCBl',
    'eHRyYSB8fCB7fSk7CiAgICAgICAgYXBpKCcvYXBpL3VwbG9hZCcsIHBheWxvYWQpLnRoZW4oZnVuY3Rpb24ocil7CiAgICAgICAgICBpZiAociAmJiByLm9r',
    'KSB7CiAgICAgICAgICAgIHNob3dUb2FzdChULnVwbG9hZGVkKTsKICAgICAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDM1MCk7CiAgICAgICAg',
    'ICB9IGVsc2UgaWYgKHIgJiYgci5lcnJvcikgewogICAgICAgICAgICBzaG93VG9hc3Qoci5lcnJvcik7CiAgICAgICAgICB9CiAgICAgICAgfSkuY2F0Y2go',
    'ZnVuY3Rpb24oKXt9KTsKICAgICAgfTsKICAgICAgaW1nLnNyYyA9IHJlYWRlci5yZXN1bHQ7CiAgICB9OwogICAgcmVhZGVyLnJlYWRBc0RhdGFVUkwoZmls',
    'ZSk7CiAgfQoKICAkKCdidG5QaWNrV2FsbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgJCgnd2FsbEZpbGUnKS52YWx1ZSA9ICcn',
    'OyAkKCd3YWxsRmlsZScpLmNsaWNrKCk7IH0pOwogICQoJ3dhbGxGaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2hhbmdlJywgZnVuY3Rpb24oKXsKICAgIGlm',
    'ICh0aGlzLmZpbGVzICYmIHRoaXMuZmlsZXNbMF0pIHVwbG9hZEltYWdlRmlsZSh0aGlzLmZpbGVzWzBdLCAnd2FsbHBhcGVyJywge30pOwogIH0pOwogICQo',
    'J2NvdmVyRmlsZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NoYW5nZScsIGZ1bmN0aW9uKCl7CiAgICBpZiAodGhpcy5maWxlcyAmJiB0aGlzLmZpbGVzWzBdICYm',
    'IGNvdmVyVXBsb2FkVGFyZ2V0KSB7CiAgICAgIHVwbG9hZEltYWdlRmlsZSh0aGlzLmZpbGVzWzBdLCAnY292ZXInLCBjb3ZlclVwbG9hZFRhcmdldCk7CiAg',
    'ICB9CiAgfSk7CgogIC8vIEJvb3QKICBhcHBseUxvY2FsZSgpOwogIGFwaSgnL2FwaS9pbmZvJykudGhlbihmdW5jdGlvbihpbmZvKXsKICAgIGlmIChpbmZv',
    'ICYmIGluZm8uYXV0aGVudGljYXRlZCkgewogICAgICBzaG93QXBwKCk7CiAgICB9IGVsc2UgewogICAgICBzaG93TG9naW4oJycpOwogICAgfQogIH0pLmNh',
    'dGNoKGZ1bmN0aW9uKCl7IHNob3dMb2dpbignJyk7IH0pOwp9KSgpOwo8L3NjcmlwdD4KPC9ib2R5Pgo8L2h0bWw+Cg=='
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
  if FExternalMode then
    FInput.SetInternalPlayerActive(True);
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
    begin
      PushTopLevelModal(Dlg);
      try
        Dlg.ShowModal;
      finally
        PopTopLevelModal(Dlg);
      end;
    end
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
