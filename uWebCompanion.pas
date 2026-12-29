unit uWebCompanion;
{
  LAN Companion Web server for TeleBento (Zero external dependencies - FPC fcl-web fphttpserver).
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
    '<title>TeleBento Companion</title>' +
    '<style>body{background:#0b0d14;color:#f4f4f8;font-family:sans-serif;padding:24px;text-align:center;}</style>' +
    '</head><body><h2>TeleBento Companion</h2>' +
    '<p>Companion HTML asset (assets/companion/index.html) was not found.</p></body></html>';

  // Built-in UTF-8 Base64 copy of assets/companion/index.html used automatically if external file is missing.
  EMBEDDED_COMPANION_B64: array[0..797] of string = (
    'PCFET0NUWVBFIGh0bWw+CjwhLS0gVEVMRUJFTlRPLUNPTVBBTklPTi1QUk9UTzo2IC0tPgo8aHRt',
    'bCBsYW5nPSJlbiI+CjxoZWFkPgo8bWV0YSBjaGFyc2V0PSJVVEYtOCI+CjxtZXRhIG5hbWU9InZp',
    'ZXdwb3J0IiBjb250ZW50PSJ3aWR0aD1kZXZpY2Utd2lkdGgsaW5pdGlhbC1zY2FsZT0xLG1heGlt',
    'dW0tc2NhbGU9MSx1c2VyLXNjYWxhYmxlPW5vLHZpZXdwb3J0LWZpdD1jb3ZlciI+CjxtZXRhIG5h',
    'bWU9InRoZW1lLWNvbG9yIiBjb250ZW50PSIjMGIwZDE0Ij4KPG1ldGEgbmFtZT0ibW9iaWxlLXdl',
    'Yi1hcHAtY2FwYWJsZSIgY29udGVudD0ieWVzIj4KPG1ldGEgbmFtZT0iYXBwbGUtbW9iaWxlLXdl',
    'Yi1hcHAtY2FwYWJsZSIgY29udGVudD0ieWVzIj4KPG1ldGEgbmFtZT0iYXBwbGUtbW9iaWxlLXdl',
    'Yi1hcHAtc3RhdHVzLWJhci1zdHlsZSIgY29udGVudD0iYmxhY2stdHJhbnNsdWNlbnQiPgo8bWV0',
    'YSBuYW1lPSJhcHBsZS1tb2JpbGUtd2ViLWFwcC10aXRsZSIgY29udGVudD0iVGVsZUJlbnRvIj4K',
    'PGxpbmsgcmVsPSJpY29uIiB0eXBlPSJpbWFnZS9wbmciIHNpemVzPSIyNTZ4MjU2IiBocmVmPSIv',
    'aWNvbi5wbmciPgo8bGluayByZWw9Imljb24iIHR5cGU9ImltYWdlL3N2Zyt4bWwiIGhyZWY9Ii9p',
    'Y29uLnN2ZyI+CjxsaW5rIHJlbD0ic2hvcnRjdXQgaWNvbiIgaHJlZj0iL2Zhdmljb24uaWNvIj4K',
    'PGxpbmsgcmVsPSJhcHBsZS10b3VjaC1pY29uIiBzaXplcz0iMjU2eDI1NiIgaHJlZj0iL2FwcGxl',
    'LXRvdWNoLWljb24ucG5nIj4KPGxpbmsgcmVsPSJtYW5pZmVzdCIgaHJlZj0iL21hbmlmZXN0Lmpz',
    'b24iPgo8dGl0bGU+VGVsZUJlbnRvIENvbXBhbmlvbjwvdGl0bGU+CjxzdHlsZT4KOnJvb3R7CiAg',
    'LS1iZzojMGIwZDE0Oy0tYmcyOiMxNDE4MjQ7LS1iZzM6IzFkMjIzMzstLWJvcmRlcjpyZ2JhKDI1',
    'NSwyNTUsMjU1LC4xKTsKICAtLXR4dDojZjRmNGY4Oy0tbXV0ZWQ6Izk0YTNiODstLWFjYzojMzhi',
    'ZGY4Oy0tYWNjMjojMDI4NGM3OwogIC0tb2s6IzIyYzU1ZTstLXdhcm46I2Y1OWUwYjstLWVycjoj',
    'ZWY0NDQ0Oy0tcjoxNHB4Owp9Cip7Ym94LXNpemluZzpib3JkZXItYm94Oy13ZWJraXQtdGFwLWhp',
    'Z2hsaWdodC1jb2xvcjp0cmFuc3BhcmVudDt9Cmh0bWwsYm9keXttYXJnaW46MDtwYWRkaW5nOjA7',
    'YmFja2dyb3VuZDp2YXIoLS1iZyk7Y29sb3I6dmFyKC0tdHh0KTtmb250LWZhbWlseTotYXBwbGUt',
    'c3lzdGVtLEJsaW5rTWFjU3lzdGVtRm9udCwiU2Vnb2UgVUkiLFJvYm90byxzYW5zLXNlcmlmO21p',
    'bi1oZWlnaHQ6MTAwJTtvdmVyc2Nyb2xsLWJlaGF2aW9yOm5vbmU7fQpidXR0b24saW5wdXQsdGV4',
    'dGFyZWEsc2VsZWN0e2ZvbnQ6aW5oZXJpdDtjb2xvcjppbmhlcml0O30KYnV0dG9ue2N1cnNvcjpw',
    'b2ludGVyO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtiYWNrZ3JvdW5kOnZhcigtLWJn',
    'Myk7Ym9yZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6MTJweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt0',
    'cmFuc2l0aW9uOnRyYW5zZm9ybSAuMDhzLGJhY2tncm91bmQgLjE1cyxib3JkZXItY29sb3IgLjE1',
    'czt9CmJ1dHRvbjphY3RpdmV7dHJhbnNmb3JtOnNjYWxlKC45Nyk7fQpidXR0b24ucHJpbWFyeXti',
    'YWNrZ3JvdW5kOnZhcigtLWFjYyk7Y29sb3I6IzA2MTMxZjtib3JkZXItY29sb3I6dHJhbnNwYXJl',
    'bnQ7fQpidXR0b24uZGFuZ2Vye2JhY2tncm91bmQ6cmdiYSgyMzksNjgsNjgsLjE2KTtjb2xvcjoj',
    'ZmNhNWE1O2JvcmRlci1jb2xvcjpyZ2JhKDIzOSw2OCw2OCwuMzgpO30KYnV0dG9uLm9re2JhY2tn',
    'cm91bmQ6cmdiYSgzNCwxOTcsOTQsLjE4KTtjb2xvcjojODZlZmFjO2JvcmRlci1jb2xvcjpyZ2Jh',
    'KDM0LDE5Nyw5NCwuNCk7fQpidXR0b24uZ2hvc3R7YmFja2dyb3VuZDp0cmFuc3BhcmVudDtib3Jk',
    'ZXItY29sb3I6dmFyKC0tYm9yZGVyKTtjb2xvcjp2YXIoLS1tdXRlZCk7fQpidXR0b24uc217cGFk',
    'ZGluZzo4cHggMTBweDtmb250LXNpemU6MTNweDtib3JkZXItcmFkaXVzOjEwcHg7fQpidXR0b246',
    'ZGlzYWJsZWR7b3BhY2l0eTouNDU7Y3Vyc29yOm5vdC1hbGxvd2VkO30KaW5wdXQsdGV4dGFyZWEs',
    'c2VsZWN0e3dpZHRoOjEwMCU7YmFja2dyb3VuZDojMGYxMjFjO2JvcmRlcjoxcHggc29saWQgdmFy',
    'KC0tYm9yZGVyKTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGluZzoxMnB4IDE0cHg7b3V0bGluZTpu',
    'b25lO2ZvbnQtc2l6ZToxNXB4O30KaW5wdXQ6Zm9jdXMsdGV4dGFyZWE6Zm9jdXMsc2VsZWN0OmZv',
    'Y3Vze2JvcmRlci1jb2xvcjp2YXIoLS1hY2MpO30KLmhpZGRlbntkaXNwbGF5Om5vbmUhaW1wb3J0',
    'YW50O30KLndyYXB7bWF4LXdpZHRoOjY4MHB4O21hcmdpbjowIGF1dG87cGFkZGluZzoxNHB4IDE0',
    'cHggOTJweDt9CmhlYWRlcntkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnkt',
    'Y29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDoxMHB4O3BhZGRpbmc6MTJweCAxNnB4O2JhY2tncm91',
    'bmQ6cmdiYSgyMCwyNCwzNiwuOTIpO2JvcmRlci1ib3R0b206MXB4IHNvbGlkIHZhcigtLWJvcmRl',
    'cik7cG9zaXRpb246c3RpY2t5O3RvcDowO3otaW5kZXg6MjA7YmFja2Ryb3AtZmlsdGVyOmJsdXIo',
    'MTBweCk7fQouYnJhbmR7ZGlzcGxheTpmbGV4O2FsaWduLWl0ZW1zOmNlbnRlcjtnYXA6MTBweDt9',
    'Ci5kb3R7d2lkdGg6MTBweDtoZWlnaHQ6MTBweDtib3JkZXItcmFkaXVzOjUwJTtiYWNrZ3JvdW5k',
    'OnZhcigtLW9rKTtib3gtc2hhZG93OjAgMCAxMHB4IHZhcigtLW9rKTt9Ci5kb3Qub2Zme2JhY2tn',
    'cm91bmQ6dmFyKC0tZXJyKTtib3gtc2hhZG93Om5vbmU7fQouYnJhbmQgaDF7bWFyZ2luOjA7Zm9u',
    'dC1zaXplOjE2cHg7bGV0dGVyLXNwYWNpbmc6LjJweDt9Ci5icmFuZCBzbWFsbHtkaXNwbGF5OmJs',
    'b2NrO2ZvbnQtc2l6ZToxMXB4O2NvbG9yOnZhcigtLW11dGVkKTt9Ci5jYXJke2JhY2tncm91bmQ6',
    'dmFyKC0tYmcyKTtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWJvcmRlcik7Ym9yZGVyLXJhZGl1czp2',
    'YXIoLS1yKTtwYWRkaW5nOjE2cHg7bWFyZ2luLWJvdHRvbToxNHB4O30KLmNhcmQgaDJ7bWFyZ2lu',
    'OjAgMCAxMHB4O2ZvbnQtc2l6ZToxNXB4O2NvbG9yOnZhcigtLWFjYyk7bGV0dGVyLXNwYWNpbmc6',
    'LjNweDt0ZXh0LXRyYW5zZm9ybTp1cHBlcmNhc2U7fQoucm93e2Rpc3BsYXk6ZmxleDtnYXA6OHB4',
    'O2FsaWduLWl0ZW1zOmNlbnRlcjt9Ci5yb3cud3JhcC1ye2ZsZXgtd3JhcDp3cmFwO30KLmdyb3d7',
    'ZmxleDoxO30KLm11dGVke2NvbG9yOnZhcigtLW11dGVkKTtmb250LXNpemU6MTNweDt9Ci5hdXRo',
    'LWJveHttYXgtd2lkdGg6MzgwcHg7bWFyZ2luOjEwdmggYXV0byAwO3RleHQtYWxpZ246Y2VudGVy',
    'O30KLnBhc3Mtcm93e2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2FsaWduLWl0ZW1zOmNlbnRlcjttYXJn',
    'aW46MTRweCAwO30KLnBhc3MtaW5wdXR7Zm9udC1zaXplOjE4cHg7bGV0dGVyLXNwYWNpbmc6MXB4',
    'O3BhZGRpbmc6MTNweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci5uYXZ7cG9zaXRpb246Zml4ZWQ7',
    'bGVmdDowO3JpZ2h0OjA7Ym90dG9tOjA7YmFja2dyb3VuZDpyZ2JhKDE1LDE4LDI4LC45Nik7Ym9y',
    'ZGVyLXRvcDoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtkaXNwbGF5OmZsZXg7ei1pbmRleDozMDtw',
    'YWRkaW5nLWJvdHRvbTplbnYoc2FmZS1hcmVhLWluc2V0LWJvdHRvbSk7fQoubmF2IGJ1dHRvbntm',
    'bGV4OjE7Ym9yZGVyOm5vbmU7Ym9yZGVyLXJhZGl1czowO2JhY2tncm91bmQ6dHJhbnNwYXJlbnQ7',
    'Y29sb3I6dmFyKC0tbXV0ZWQpO3BhZGRpbmc6MTJweCA2cHg7Zm9udC1zaXplOjEycHg7ZGlzcGxh',
    'eTpmbGV4O2ZsZXgtZGlyZWN0aW9uOmNvbHVtbjthbGlnbi1pdGVtczpjZW50ZXI7Z2FwOjRweDt9',
    'Ci5uYXYgYnV0dG9uLmFjdGl2ZXtjb2xvcjp2YXIoLS1hY2MpO2JhY2tncm91bmQ6cmdiYSg1Niwx',
    'ODksMjQ4LC4xKTt9Ci5uYXYgc3Bhbi5pY297Zm9udC1zaXplOjE5cHg7bGluZS1oZWlnaHQ6MTt9',
    'Ci50b3VjaHBhZHtoZWlnaHQ6MjAwcHg7YmFja2dyb3VuZDpsaW5lYXItZ3JhZGllbnQoMTQ1ZGVn',
    'LCMxMTE2MjYsIzE3MWQzMSk7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDU2LDE4OSwyNDgsLjI4KTti',
    'b3JkZXItcmFkaXVzOjE2cHg7cG9zaXRpb246cmVsYXRpdmU7dG91Y2gtYWN0aW9uOm5vbmU7dXNl',
    'ci1zZWxlY3Q6bm9uZTtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29u',
    'dGVudDpjZW50ZXI7Y29sb3I6cmdiYSgxNDgsMTYzLDE4NCwuNTUpO2ZvbnQtc2l6ZToxM3B4O2Zv',
    'bnQtd2VpZ2h0OjYwMDttYXJnaW4tYm90dG9tOjEwcHg7fQouZHBhZHtkaXNwbGF5OmdyaWQ7Z3Jp',
    'ZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDttYXgtd2lkdGg6MjcwcHg7',
    'bWFyZ2luOjAgYXV0byAxMnB4O30KLmRwYWQgYnV0dG9ue2hlaWdodDo1NnB4O2ZvbnQtc2l6ZToy',
    'MHB4O2Rpc3BsYXk6ZmxleDthbGlnbi1pdGVtczpjZW50ZXI7anVzdGlmeS1jb250ZW50OmNlbnRl',
    'cjt9Ci5kcGFkIGJ1dHRvbi5zbXtmb250LXNpemU6MTNweDtwYWRkaW5nOjZweDtiYWNrZ3JvdW5k',
    'OnJnYmEoMjU1LDI1NSwyNTUsLjA0NSk7Ym9yZGVyLWNvbG9yOnJnYmEoMjU1LDI1NSwyNTUsLjEy',
    'KTtjb2xvcjojY2JkNWUxO30KLmRwYWQgLm9rYnRue2JhY2tncm91bmQ6dmFyKC0tYWNjKTtjb2xv',
    'cjojMDYxMzFmO2ZvbnQtc2l6ZToxNnB4O2ZvbnQtd2VpZ2h0OjgwMDt9Ci5ncmlkMntkaXNwbGF5',
    'OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOjFmciAxZnI7Z2FwOjhweDt9Ci5ncmlkM3tkaXNw',
    'bGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDt9Ci5n',
    'cmlkNHtkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCg0LDFmcik7Z2Fw',
    'OjhweDt9Ci5jaGlwYmFye2Rpc3BsYXk6ZmxleDtnYXA6OHB4O292ZXJmbG93LXg6YXV0bztwYWRk',
    'aW5nLWJvdHRvbTo2cHg7bWFyZ2luLWJvdHRvbToxMHB4O30KLmNoaXB7d2hpdGUtc3BhY2U6bm93',
    'cmFwO3BhZGRpbmc6OHB4IDE0cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDti',
    'YWNrZ3JvdW5kOnZhcigtLWJnMyk7fQouY2hpcC5hY3RpdmV7YmFja2dyb3VuZDp2YXIoLS1hY2Mp',
    'O2NvbG9yOiMwNjEzMWY7Ym9yZGVyLWNvbG9yOnRyYW5zcGFyZW50O30KLnRpbGUtaXRlbXtkaXNw',
    'bGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2dhcDoxMHB4O3BhZGRpbmc6MTFweDtib3JkZXIt',
    'cmFkaXVzOjEycHg7YmFja2dyb3VuZDojMGYxMzIwO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9y',
    'ZGVyKTttYXJnaW4tYm90dG9tOjhweDt9Ci50aWxlLXN3YXRjaHt3aWR0aDoxMHB4O2hlaWdodDo0',
    'MnB4O2JvcmRlci1yYWRpdXM6NnB4O2ZsZXgtc2hyaW5rOjA7fQoudGlsZS1tZXRhe2ZsZXg6MTtt',
    'aW4td2lkdGg6MDt9Ci50aWxlLXRpdGxle2ZvbnQtd2VpZ2h0OjcwMDtmb250LXNpemU6MTRweDt3',
    'aGl0ZS1zcGFjZTpub3dyYXA7b3ZlcmZsb3c6aGlkZGVuO3RleHQtb3ZlcmZsb3c6ZWxsaXBzaXM7',
    'fQoudGlsZS1zdWJ7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0tbXV0ZWQpO3doaXRlLXNwYWNl',
    'Om5vd3JhcDtvdmVyZmxvdzpoaWRkZW47dGV4dC1vdmVyZmxvdzplbGxpcHNpczt9Ci5iYWRnZXtk',
    'aXNwbGF5OmlubGluZS1ibG9jaztwYWRkaW5nOjJweCA3cHg7Ym9yZGVyLXJhZGl1czo2cHg7Zm9u',
    'dC1zaXplOjEwcHg7Zm9udC13ZWlnaHQ6NzAwO3RleHQtdHJhbnNmb3JtOnVwcGVyY2FzZTtiYWNr',
    'Z3JvdW5kOnJnYmEoNTYsMTg5LDI0OCwuMTYpO2NvbG9yOnZhcigtLWFjYyk7bWFyZ2luLWxlZnQ6',
    'NnB4O30KLnN3YXRjaGVze2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2ZsZXgtd3JhcDp3cmFwO21hcmdp',
    'bjo4cHggMDt9Ci5zd3t3aWR0aDozMHB4O2hlaWdodDozMHB4O2JvcmRlci1yYWRpdXM6NTAlO2Jv',
    'cmRlcjoycHggc29saWQgdHJhbnNwYXJlbnQ7cGFkZGluZzowO30KLnN3LnNlbHtib3JkZXItY29s',
    'b3I6I2ZmZjt0cmFuc2Zvcm06c2NhbGUoMS4xMik7fQouZmllbGR7bWFyZ2luLWJvdHRvbToxMHB4',
    'O30KLmZpZWxkIGxhYmVse2Rpc3BsYXk6YmxvY2s7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0t',
    'bXV0ZWQpO21hcmdpbi1ib3R0b206NHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci50b2FzdHtwb3NpdGlv',
    'bjpmaXhlZDt0b3A6NjhweDtsZWZ0OjUwJTt0cmFuc2Zvcm06dHJhbnNsYXRlWCgtNTAlKTtiYWNr',
    'Z3JvdW5kOiMxZTI5M2I7Y29sb3I6I2ZmZjtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWFjYyk7cGFk',
    'ZGluZzoxMHB4IDE4cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDtmb250LXdl',
    'aWdodDo2MDA7ei1pbmRleDo1MDtib3gtc2hhZG93OjAgOHB4IDI0cHggcmdiYSgwLDAsMCwuNDUp',
    'O29wYWNpdHk6MDtwb2ludGVyLWV2ZW50czpub25lO3RyYW5zaXRpb246b3BhY2l0eSAuMnM7fQou',
    'dG9hc3Quc2hvd3tvcGFjaXR5OjE7fQoudm9sLXJhbmdle2FjY2VudC1jb2xvcjp2YXIoLS1hY2Mp',
    'O3BhZGRpbmc6MDtoZWlnaHQ6MzZweDt9Ci5jb25maXJtLWJhcntiYWNrZ3JvdW5kOnJnYmEoMjM5',
    'LDY4LDY4LC4xMik7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDIzOSw2OCw2OCwuNCk7Ym9yZGVyLXJh',
    'ZGl1czoxMnB4O3BhZGRpbmc6MTBweCAxMnB4O21hcmdpbi10b3A6MTBweDtkaXNwbGF5OmZsZXg7',
    'YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDo4cHg7',
    'Zm9udC1zaXplOjEzcHg7fQo8L3N0eWxlPgo8L2hlYWQ+Cjxib2R5Pgo8aGVhZGVyIGlkPSJ0b3BC',
    'YXIiIGNsYXNzPSJoaWRkZW4iPgogIDxkaXYgY2xhc3M9ImJyYW5kIj4KICAgIDxkaXYgaWQ9InN0',
    'YXR1c0RvdCIgY2xhc3M9ImRvdCI+PC9kaXY+CiAgICA8ZGl2PgogICAgICA8aDE+VGVsZUJlbnRv',
    'IENvbXBhbmlvbjwvaDE+CiAgICAgIDxzbWFsbCBpZD0ic3RhdHVzU3ViIj5MQU4gQ29ubmVjdGVk',
    'PC9zbWFsbD4KICAgIDwvZGl2PgogIDwvZGl2PgogIDxidXR0b24gaWQ9ImJ0bkxvZ291dCIgY2xh',
    'c3M9Imdob3N0IHNtIj5Mb2dvdXQ8L2J1dHRvbj4KPC9oZWFkZXI+Cgo8ZGl2IGlkPSJ0b2FzdCIg',
    'Y2xhc3M9InRvYXN0Ij48L2Rpdj4KCjxzZWN0aW9uIGlkPSJsb2dpblZpZXciIGNsYXNzPSJ3cmFw',
    'Ij4KICA8ZGl2IGNsYXNzPSJjYXJkIGF1dGgtYm94Ij4KICAgIDxoMSBzdHlsZT0ibWFyZ2luOjAg',
    'MCA2cHg7Zm9udC1zaXplOjIycHg7Ij5UZWxlQmVudG8gQ29tcGFuaW9uPC9oMT4KICAgIDxwIGNs',
    'YXNzPSJtdXRlZCIgaWQ9ImxibFBhc3NIZWxwIj5FbnRlciB0aGUgQ29tcGFuaW9uIHBhc3N3b3Jk',
    'IHNob3duIG9uIHlvdXIgVFYgc2NyZWVuLjwvcD4KICAgIDxkaXYgY2xhc3M9InBhc3Mtcm93Ij4K',
    'ICAgICAgPGlucHV0IGlkPSJwYXNzSW5wdXQiIGNsYXNzPSJwYXNzLWlucHV0IGdyb3ciIHR5cGU9',
    'InBhc3N3b3JkIiBhdXRvY29tcGxldGU9ImN1cnJlbnQtcGFzc3dvcmQiIHBsYWNlaG9sZGVyPSJQ',
    'YXNzd29yZCI+CiAgICAgIDxidXR0b24gaWQ9ImJ0blNob3dQYXNzIiB0eXBlPSJidXR0b24iIGNs',
    'YXNzPSJnaG9zdCBzbSI+U2hvdzwvYnV0dG9uPgogICAgPC9kaXY+CiAgICA8YnV0dG9uIGlkPSJi',
    'dG5Mb2dpbiIgY2xhc3M9InByaW1hcnkiIHN0eWxlPSJ3aWR0aDoxMDAlOyI+Q29ubmVjdDwvYnV0',
    'dG9uPgogICAgPHAgaWQ9ImxvZ2luRXJyIiBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJjb2xvcjojZmNh',
    'NWE1O21hcmdpbi10b3A6MTBweDsiPjwvcD4KICA8L2Rpdj4KPC9zZWN0aW9uPgoKPG1haW4gaWQ9',
    'ImFwcFZpZXciIGNsYXNzPSJ3cmFwIGhpZGRlbiI+CiAgPCEtLSBUQUIgMTogS0VZQk9BUkQgJiBQ',
    'QVNURSAtLT4KICA8c2VjdGlvbiBpZD0idGFiS2IiPgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAg',
    'ICAgIDxoMiBpZD0iaEtiVGl0bGUiPktleWJvYXJkICZhbXA7IFBhc3RlPC9oMj4KICAgICAgPHAg',
    'Y2xhc3M9Im11dGVkIiBpZD0ibGJsS2JIZWxwIiBzdHlsZT0ibWFyZ2luLXRvcDowOyI+VHlwZSBv',
    'ciBwYXN0ZSBwYXNzd29yZHMsIGVtYWlscywgb3IgbG9uZyBVUkxzIGZyb20geW91ciBwaG9uZSBk',
    'aXJlY3RseSBpbnRvIHRoZSBhY3RpdmUgVFYgYXBwLjwvcD4KICAgICAgPGRpdiBjbGFzcz0iZmll',
    'bGQiPgogICAgICAgIDx0ZXh0YXJlYSBpZD0ia2JUZXh0IiByb3dzPSIzIiBhdXRvY29tcGxldGU9',
    'Im9mZiIgYXV0b2NvcnJlY3Q9Im9mZiIgYXV0b2NhcGl0YWxpemU9Im9mZiIgc3BlbGxjaGVjaz0i',
    'ZmFsc2UiIHBsYWNlaG9sZGVyPSJUeXBlIG9yIHBhc3RlIHRleHQgaGVyZS4uLiI+PC90ZXh0YXJl',
    'YT4KICAgICAgICA8aW5wdXQgaWQ9ImtiUGFzcyIgdHlwZT0icGFzc3dvcmQiIGNsYXNzPSJoaWRk',
    'ZW4iIGF1dG9jb21wbGV0ZT0ib2ZmIiBwbGFjZWhvbGRlcj0iUGFzdGUgcGFzc3dvcmQgaGVyZS4u',
    'LiI+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJyb3ciIHN0eWxlPSJtYXJnaW4tYm90',
    'dG9tOjEwcHg7Ij4KICAgICAgICA8YnV0dG9uIGlkPSJidG5TZW5kVGV4dCIgY2xhc3M9InByaW1h',
    'cnkgZ3JvdyI+U2VuZCB0byBUVjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNlbmRF',
    'bnRlciIgY2xhc3M9Im9rIGdyb3ciPlNlbmQgKyBFbnRlcjwvYnV0dG9uPgogICAgICA8L2Rpdj4K',
    'ICAgICAgPGRpdiBjbGFzcz0icm93IHdyYXAtciI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuVG9n',
    'Z2xlTWFzayIgY2xhc3M9InNtIGdob3N0Ij5QYXNzd29yZCBNb2RlPC9idXR0b24+CiAgICAgICAg',
    'PGJ1dHRvbiBpZD0iYnRuQ2xlYXJUZXh0IiBjbGFzcz0ic20gZ2hvc3QiPkNsZWFyPC9idXR0b24+',
    'CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgy',
    'IGlkPSJoUXVpY2tLZXlzIj5RdWljayBLZXlzPC9oMj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQi',
    'PgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLWtleT0iZW50ZXIiPkVudGVyPC9idXR0',
    'b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEta2V5PSJiYWNrc3BhY2UiPkJhY2tz',
    'cDwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLWtleT0iZXNjIj5Fc2M8',
    'L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9InNwYWNlIj5TcGFj',
    'ZTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgogIDwvc2VjdGlvbj4KCiAgPCEtLSBU',
    'QUIgMjogUkVNT1RFICYgVE9VQ0hQQUQgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYlJlbW90ZSIgY2xh',
    'c3M9ImhpZGRlbiI+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoVG91Y2hw',
    'YWQiPlRvdWNocGFkPC9oMj4KICAgICAgPGRpdiBpZD0idG91Y2hwYWQiIGNsYXNzPSJ0b3VjaHBh',
    'ZCI+RHJhZyB0byBtb3ZlIGN1cnNvciDCtyBUYXAgdG8gY2xpY2s8L2Rpdj4KICAgICAgPGRpdiBj',
    'bGFzcz0iZ3JpZDQiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkxDbGljayIgY2xhc3M9InNtIj5M',
    'ZWZ0IENsaWNrPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuUkNsaWNrIiBjbGFzcz0i',
    'c20iPlJpZ2h0IENsaWNrPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2Nyb2xsVXAi',
    'IGNsYXNzPSJzbSI+U2Nyb2xsIOKWsjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNj',
    'cm9sbERuIiBjbGFzcz0ic20iPlNjcm9sbCDilrw8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8',
    'L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoRHBhZCI+VFYgUmVt',
    'b3RlPC9oMj4KICAgICAgPGRpdiBjbGFzcz0iZHBhZCI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRu',
    'RHBhZEluZm8iIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImNvbnRleHRNZW51Ij5JbmZvPC9idXR0b24+',
    'CiAgICAgICAgPGJ1dHRvbiBkYXRhLW5hdj0idXAiPuKWsjwvYnV0dG9uPgogICAgICAgIDxidXR0',
    'b24gaWQ9ImJ0bkRwYWRHdWlkZSIgY2xhc3M9InNtIiBkYXRhLW5hdj0iaXB0dkd1aWRlIj5HdWlk',
    'ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gZGF0YS1uYXY9ImxlZnQiPuKXhDwvYnV0dG9uPgog',
    'ICAgICAgIDxidXR0b24gY2xhc3M9Im9rYnRuIiBkYXRhLW5hdj0iY29uZmlybSI+T0s8L2J1dHRv',
    'bj4KICAgICAgICA8YnV0dG9uIGRhdGEtbmF2PSJyaWdodCI+4pa6PC9idXR0b24+CiAgICAgICAg',
    'PGJ1dHRvbiBpZD0iYnRuRHBhZEJhY2siIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImJhY2siPkJhY2s8',
    'L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGRhdGEtbmF2PSJkb3duIj7ilrw8L2J1dHRvbj4KICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5EcGFkTWVudSIgY2xhc3M9InNtIiBkYXRhLW5hdj0icXVpY2tQ',
    'YW5lbCI+TWVudTwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDMi',
    'PgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW5hdj0icHJldlRhYiI+4peEIFRhYjwv',
    'YnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW5hdj0ibmV4dFRhYiI+VGFi',
    'IOKWujwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNsb3NlQXBwIiBjbGFzcz0ic20g',
    'ZGFuZ2VyIiBkYXRhLW5hdj0ia2lsbEV4dGVybmFsQXBwIj5DbG9zZSBBcHA8L2J1dHRvbj4KICAg',
    'ICAgPC9kaXY+CiAgICAgIDxkaXYgY2xhc3M9ImdyaWQyIiBzdHlsZT0ibWFyZ2luLXRvcDo4cHg7',
    'Ij4KICAgICAgICA8YnV0dG9uIGlkPSJidG5OYXZTZXR0aW5ncyIgY2xhc3M9InNtIiBkYXRhLW5h',
    'dj0ic2V0dGluZ3MiPuKamSBTZXR0aW5nczwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0',
    'bk5hdlBvd2VyIiBjbGFzcz0ic20iIGRhdGEtbmF2PSJwb3dlck1lbnUiPuKPuyBQb3dlciBNZW51',
    'PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJsaXZlVHZCYXIiIGNsYXNzPSJo',
    'aWRkZW4iIHN0eWxlPSJtYXJnaW4tdG9wOjEwcHg7cGFkZGluZy10b3A6MTBweDtib3JkZXItdG9w',
    'OjFweCBzb2xpZCB2YXIoLS1ib3JkZXIpOyI+CiAgICAgICAgPGRpdiBjbGFzcz0ibXV0ZWQiIHN0',
    'eWxlPSJmb250LXNpemU6MTFweDtmb250LXdlaWdodDo3MDA7bGV0dGVyLXNwYWNpbmc6LjA2ZW07',
    'dGV4dC10cmFuc2Zvcm06dXBwZXJjYXNlO21hcmdpbi1ib3R0b206NnB4O2NvbG9yOnZhcigtLWFj',
    'Yyk7Ij5MaXZlIFRWPC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAgICAg',
    'PGJ1dHRvbiBjbGFzcz0ic20gcHJpbWFyeSIgZGF0YS1uYXY9ImlwdHZMaXN0Ij5MaXN0PC9idXR0',
    'b24+CiAgICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZGaWx0ZXIiPkZp',
    'bHRlcjwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJpcHR2',
    'RmF2Ij7imIUgRmF2PC9idXR0b24+CiAgICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1u',
    'YXY9ImlwdHZQcm92aWRlciI+UHJvdmlkZXI8L2J1dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAg',
    'PC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJo',
    'Vm9sdW1lIj5BdWRpbyBWb2x1bWU8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJyb3ciPgogICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0bk11dGUiIGNsYXNzPSJzbSI+TXV0ZTwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gaWQ9ImJ0blZvbERuIiBjbGFzcz0ic20iPuKIkjwvYnV0dG9uPgogICAgICAgIDxpbnB1',
    'dCBpZD0idm9sU2xpZGVyIiBjbGFzcz0idm9sLXJhbmdlIGdyb3ciIHR5cGU9InJhbmdlIiBtaW49',
    'IjAiIG1heD0iMTAwIiB2YWx1ZT0iNTAiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbFVwIiBj',
    'bGFzcz0ic20iPis8L2J1dHRvbj4KICAgICAgICA8c3BhbiBpZD0idm9sTGJsIiBzdHlsZT0ibWlu',
    'LXdpZHRoOjQwcHg7dGV4dC1hbGlnbjpyaWdodDtmb250LXdlaWdodDo3MDA7Zm9udC1zaXplOjEz',
    'cHg7Ij41MCU8L3NwYW4+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0i',
    'Y2FyZCI+CiAgICAgIDxoMiBpZD0iaFBvd2VyIj5TeXN0ZW0gUG93ZXI8L2gyPgogICAgICA8ZGl2',
    'IGNsYXNzPSJncmlkMyI+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InN1',
    'c3BlbmQiPlNsZWVwPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93',
    'ZXI9InJlYm9vdCI+UmVib290PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gZGFu',
    'Z2VyIiBkYXRhLXBvd2VyPSJzaHV0ZG93biI+UG93ZXIgT2ZmPC9idXR0b24+CiAgICAgIDwvZGl2',
    'PgogICAgICA8ZGl2IGlkPSJwb3dlckNvbmZpcm0iIGNsYXNzPSJjb25maXJtLWJhciBoaWRkZW4i',
    'PgogICAgICAgIDxzcGFuIGlkPSJwb3dlckNvbmZpcm1UeHQiPkNvbmZpcm0gYWN0aW9uPzwvc3Bh',
    'bj4KICAgICAgICA8ZGl2IGNsYXNzPSJyb3ciPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuUG93',
    'ZXJZZXMiIGNsYXNzPSJzbSBkYW5nZXIiPkNvbmZpcm08L2J1dHRvbj4KICAgICAgICAgIDxidXR0',
    'b24gaWQ9ImJ0blBvd2VyTm8iIGNsYXNzPSJzbSBnaG9zdCI+Q2FuY2VsPC9idXR0b24+CiAgICAg',
    'ICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgoKICA8IS0tIFRB',
    'QiAzOiBRVUlDSyBFRElUT1IgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYkVkaXRvciIgY2xhc3M9Imhp',
    'ZGRlbiI+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHls',
    'ZT0ianVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47bWFyZ2luLWJvdHRvbTo4cHg7Ij4KICAg',
    'ICAgICA8aDIgaWQ9ImhDYXRzIiBzdHlsZT0ibWFyZ2luOjA7Ij5DYXRlZ29yaWVzPC9oMj4KICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5BZGRDYXQiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIENhdGVnb3J5',
    'PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJjYXRCYXIiIGNsYXNzPSJjaGlw',
    'YmFyIj48L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93IHdyYXAtciIgc3R5bGU9Im1hcmdpbi1i',
    'b3R0b206NnB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0TGVmdCIgY2xhc3M9InNtIj7i',
    'l4QgTW92ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdFJpZ2h0IiBjbGFzcz0i',
    'c20iPk1vdmUg4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0UmVuYW1lIiBj',
    'bGFzcz0ic20iPlJlbmFtZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdERlbCIg',
    'Y2xhc3M9InNtIGRhbmdlciI+RGVsZXRlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2',
    'IGlkPSJjYXRGb3JtIiBjbGFzcz0iaGlkZGVuIiBzdHlsZT0ibWFyZ2luLXRvcDoxMHB4OyI+CiAg',
    'ICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICAgIDxpbnB1dCBpZD0iY2F0TmFtZUlucHV0',
    'IiBwbGFjZWhvbGRlcj0iQ2F0ZWdvcnkgbmFtZSI+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5D',
    'YXRTYXZlIiBjbGFzcz0ic20gcHJpbWFyeSI+U2F2ZTwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRv',
    'biBpZD0iYnRuQ2F0Q2FuY2VsIiBjbGFzcz0ic20gZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAg',
    'ICAgIDwvZGl2PgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQi',
    'PgogICAgICA8ZGl2IGNsYXNzPSJyb3ciIHN0eWxlPSJqdXN0aWZ5LWNvbnRlbnQ6c3BhY2UtYmV0',
    'd2VlbjttYXJnaW4tYm90dG9tOjEwcHg7Ij4KICAgICAgICA8aDIgaWQ9ImhUaWxlcyIgc3R5bGU9',
    'Im1hcmdpbjowOyI+VGlsZXM8L2gyPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkFkZFRpbGUiIGNs',
    'YXNzPSJzbSBwcmltYXJ5Ij4rIFBXQSBUaWxlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8',
    'ZGl2IGlkPSJ0aWxlRm9ybSIgY2xhc3M9ImhpZGRlbiIgc3R5bGU9ImJvcmRlcjoxcHggc29saWQg',
    'dmFyKC0tYWNjKTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGluZzoxMnB4O21hcmdpbi1ib3R0b206',
    'MTJweDtiYWNrZ3JvdW5kOiMwZTEyMjA7Ij4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+PGxh',
    'YmVsIGlkPSJsYmxUaXRsZSI+VGl0bGU8L2xhYmVsPjxpbnB1dCBpZD0iZlRpdGxlIiBtYXhsZW5n',
    'dGg9IjgwIiBwbGFjZWhvbGRlcj0iZS5nLiBZb3VUdWJlIj48L2Rpdj4KICAgICAgICA8ZGl2IGNs',
    'YXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxTdWIiPlN1YnRpdGxlPC9sYWJlbD48aW5wdXQgaWQ9',
    'ImZTdWIiIG1heGxlbmd0aD0iMTAwIiBwbGFjZWhvbGRlcj0iZS5nLiBWaWRlbyAmIExpdmUiPjwv',
    'ZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIiBpZD0idXJsRmllbGQiPjxsYWJlbCBpZD0i',
    'bGJsVXJsIj5XZWIgLyBQV0EgVVJMIChodHRwOi8vIG9yIGh0dHBzOi8vKTwvbGFiZWw+PGlucHV0',
    'IGlkPSJmVXJsIiBtYXhsZW5ndGg9IjUxMiIgcGxhY2Vob2xkZXI9Imh0dHBzOi8vLi4uIj48L2Rp',
    'dj4KICAgICAgICA8ZGl2IGNsYXNzPSJncmlkMiI+CiAgICAgICAgICA8ZGl2IGNsYXNzPSJmaWVs',
    'ZCI+CiAgICAgICAgICAgIDxsYWJlbCBpZD0ibGJsU2l6ZSI+VGlsZSBTaXplPC9sYWJlbD4KICAg',
    'ICAgICAgICAgPHNlbGVjdCBpZD0iZlNpemUiPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9',
    'IjF4MSI+MXgxPC9vcHRpb24+CiAgICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMngxIj4yeDEg',
    'V2lkZTwvb3B0aW9uPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MiI+MXgyIFRhbGw8',
    'L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIyeDIiPjJ4MiBIZXJvPC9vcHRp',
    'b24+CiAgICAgICAgICAgIDwvc2VsZWN0PgogICAgICAgICAgPC9kaXY+CiAgICAgICAgICA8ZGl2',
    'IGNsYXNzPSJmaWVsZCIgaWQ9Imlzb0ZpZWxkIj4KICAgICAgICAgICAgPGxhYmVsIGlkPSJsYmxJ',
    'c28iPklzb2xhdGVkIFByb2ZpbGU8L2xhYmVsPgogICAgICAgICAgICA8c2VsZWN0IGlkPSJmSXNv',
    'Ij4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxIj5ZZXMgKERlZGljYXRlZCk8L29wdGlv',
    'bj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIwIj5ObyAoU2hhcmVkKTwvb3B0aW9uPgog',
    'ICAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDwvZGl2PgogICAgICAgIDwvZGl2PgogICAg',
    'ICAgIDxkaXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICAgIDxsYWJlbCBpZD0ibGJsQWNjZW50Ij5B',
    'Y2NlbnQgQ29sb3I8L2xhYmVsPgogICAgICAgICAgPGRpdiBpZD0iYWNjZW50U3dhdGNoZXMiIGNs',
    'YXNzPSJzd2F0Y2hlcyI+PC9kaXY+CiAgICAgICAgPC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0i',
    'cm93Ij4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blRpbGVTYXZlIiBjbGFzcz0icHJpbWFyeSBn',
    'cm93Ij5TYXZlIFRpbGU8L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blRpbGVDYW5j',
    'ZWwiIGNsYXNzPSJnaG9zdCI+Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwv',
    'ZGl2PgogICAgICA8ZGl2IGlkPSJ0aWxlTGlzdCI+PC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2',
    'IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoV2FsbHBhcGVyIj5XYWxscGFwZXIgZnJvbSBQ',
    'aG9uZTwvaDI+CiAgICAgIDxwIGNsYXNzPSJtdXRlZCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiIGlk',
    'PSJsYmxXYWxsSGVscCI+UGljayBhIHBob3RvIGZyb20geW91ciBwaG9uZSBnYWxsZXJ5IHRvIHNl',
    'dCBpdCBpbW1lZGlhdGVseSBhcyB0aGUgVGVsZUJlbnRvIGJhY2tncm91bmQuPC9wPgogICAgICA8',
    'aW5wdXQgaWQ9IndhbGxGaWxlIiB0eXBlPSJmaWxlIiBhY2NlcHQ9ImltYWdlL3BuZyxpbWFnZS9q',
    'cGVnLGltYWdlL3dlYnAsaW1hZ2UvYm1wIiBjbGFzcz0iaGlkZGVuIj4KICAgICAgPGlucHV0IGlk',
    'PSJjb3ZlckZpbGUiIHR5cGU9ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5nLGltYWdlL2pwZWcsaW1h',
    'Z2Uvd2VicCxpbWFnZS9ibXAiIGNsYXNzPSJoaWRkZW4iPgogICAgICA8YnV0dG9uIGlkPSJidG5Q',
    'aWNrV2FsbCIgY2xhc3M9InByaW1hcnkiIHN0eWxlPSJ3aWR0aDoxMDAlOyI+Q2hvb3NlIFdhbGxw',
    'YXBlciBQaG90bzwvYnV0dG9uPgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgo8L21haW4+Cgo8bmF2',
    'IGlkPSJib3R0b21OYXYiIGNsYXNzPSJuYXYgaGlkZGVuIj4KICA8YnV0dG9uIGRhdGEtdGFiPSJr',
    'YiIgY2xhc3M9ImFjdGl2ZSI+PHNwYW4gY2xhc3M9ImljbyI+4oyoPC9zcGFuPjxzcGFuIGlkPSJu',
    'YXZLYiI+S2V5Ym9hcmQ8L3NwYW4+PC9idXR0b24+CiAgPGJ1dHRvbiBkYXRhLXRhYj0icmVtb3Rl',
    'Ij48c3BhbiBjbGFzcz0iaWNvIj7wn46uPC9zcGFuPjxzcGFuIGlkPSJuYXZSZW1vdGUiPlJlbW90',
    'ZTwvc3Bhbj48L2J1dHRvbj4KICA8YnV0dG9uIGRhdGEtdGFiPSJlZGl0b3IiPjxzcGFuIGNsYXNz',
    'PSJpY28iPuKcjjwvc3Bhbj48c3BhbiBpZD0ibmF2RWRpdG9yIj5FZGl0b3I8L3NwYW4+PC9idXR0',
    'b24+CjwvbmF2PgoKPHNjcmlwdD4KKGZ1bmN0aW9uKCl7CiAgJ3VzZSBzdHJpY3QnOwogIHZhciBJ',
    'MThOID0gewogICAgZW46IHsKICAgICAgcGFzc0hlbHA6J0VudGVyIHRoZSBDb21wYW5pb24gcGFz',
    'c3dvcmQgc2hvd24gb24geW91ciBUViBzY3JlZW4uJyxwYXNzUGg6J1Bhc3N3b3JkJyxzaG93OidT',
    'aG93JyxoaWRlOidIaWRlJyxjb25uZWN0OidDb25uZWN0Jyxsb2dvdXQ6J0xvZ291dCcsCiAgICAg',
    'IGtiOidLZXlib2FyZCcscmVtb3RlOidSZW1vdGUnLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidL',
    'ZXlib2FyZCAmIFBhc3RlJywKICAgICAga2JIZWxwOidUeXBlIG9yIHBhc3RlIHBhc3N3b3Jkcywg',
    'ZW1haWxzLCBvciBsb25nIFVSTHMgZnJvbSB5b3VyIHBob25lIGRpcmVjdGx5IGludG8gdGhlIGFj',
    'dGl2ZSBUViBhcHAuJywKICAgICAgc2VuZDonU2VuZCB0byBUVicsc2VuZEVudGVyOidTZW5kICsg',
    'RW50ZXInLHBhc3NNb2RlOidQYXNzd29yZCBNb2RlJyxwbGFpbk1vZGU6J1RleHQgTW9kZScsY2xl',
    'YXI6J0NsZWFyJywKICAgICAgdG91Y2hIaW50OidEcmFnIHRvIG1vdmUgY3Vyc29yIMK3IFRhcCB0',
    'byBjbGljaycsc2VudDonU2VudCB0byBUVicsc2F2ZWQ6J1NhdmVkJyx1cGxvYWRlZDonSW1hZ2Ug',
    'dXBsb2FkZWQgdG8gVFYnLAogICAgICB3cm9uZ1Bhc3M6J0ludmFsaWQgcGFzc3dvcmQuIENoZWNr',
    'IHRoZSBwYXNzd29yZCBvbiB5b3VyIFRWLicsdG9vTWFueTonVG9vIG1hbnkgYXR0ZW1wdHMuIFdh',
    'aXQgNjAgc2Vjb25kcy4nLAogICAgICBjb25maXJtUG93ZXI6J0V4ZWN1dGUgc3lzdGVtIHBvd2Vy',
    'IGFjdGlvbj8nLGNvbmZpcm1EZWw6J0RlbGV0ZSBpdGVtPycsCiAgICAgIHBpY2tXYWxsOidDaG9v',
    'c2UgV2FsbHBhcGVyIFBob3RvJyxhZGRQd2E6JysgUFdBIFRpbGUnLGFkZENhdDonKyBDYXRlZ29y',
    'eScsCiAgICAgIGNsb3NlQXBwOidDbG9zZSBBcHAnLG5hdlNldHRpbmdzOifimpkgU2V0dGluZ3Mn',
    'LG5hdlBvd2VyOifij7sgUG93ZXIgTWVudScsCiAgICAgIGRwYWRJbmZvOidJbmZvJyxkcGFkR3Vp',
    'ZGU6J0d1aWRlJyxkcGFkQmFjazonQmFjaycsZHBhZE1lbnU6J01lbnUnCiAgICB9LAogICAgaXQ6',
    'IHsKICAgICAgcGFzc0hlbHA6J0luc2VyaXNjaSBsYSBwYXNzd29yZCBDb21wYW5pb24gbW9zdHJh',
    'dGEgc3VsbG8gc2NoZXJtbyBkZWxsYSBUVi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J01vc3Ry',
    'YScsaGlkZTonTmFzY29uZGknLGNvbm5lY3Q6J0Nvbm5ldHRpJyxsb2dvdXQ6J0VzY2knLAogICAg',
    'ICBrYjonVGFzdGllcmEnLHJlbW90ZTonVGVsZWNvbWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRp',
    'dGxlOidUYXN0aWVyYSAmIEluY29sbGEnLAogICAgICBrYkhlbHA6J1Njcml2aSBvIGluY29sbGEg',
    'cGFzc3dvcmQsIGVtYWlsIG8gVVJMIGx1bmdoaSBkYWwgdGVsZWZvbm8gZGlyZXR0YW1lbnRlIG5l',
    'bGxhIFBXQSBvIGFwcCBhdHRpdmEgc3VsbGEgVFYuJywKICAgICAgc2VuZDonSW52aWEgYWwgVFYn',
    'LHNlbmRFbnRlcjonSW52aWEgKyBJbnZpbycscGFzc01vZGU6J01vZGFsaXTDoCBQYXNzd29yZCcs',
    'cGxhaW5Nb2RlOidNb2RhbGl0w6AgVGVzdG8nLGNsZWFyOidQdWxpc2NpJywKICAgICAgdG91Y2hI',
    'aW50OidUcmFzY2luYSBwZXIgbXVvdmVyZSBpbCBjdXJzb3JlIMK3IFRvY2NhIHBlciBjbGljY2Fy',
    'ZScsc2VudDonSW52aWF0byBhbCBUVicsc2F2ZWQ6J1NhbHZhdG8nLHVwbG9hZGVkOidJbW1hZ2lu',
    'ZSBjYXJpY2F0YSBzdWwgVFYnLAogICAgICB3cm9uZ1Bhc3M6J1Bhc3N3b3JkIG5vbiB2YWxpZGEu',
    'IENvbnRyb2xsYSBsYSBwYXNzd29yZCBzdWxsbyBzY2hlcm1vIFRWLicsdG9vTWFueTonVHJvcHBp',
    'IHRlbnRhdGl2aS4gQXR0ZW5kaSA2MCBzZWNvbmRpLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonQ29u',
    'ZmVybWkgYXppb25lIGRpIGFsaW1lbnRhemlvbmU/Jyxjb25maXJtRGVsOidFbGltaW5hcmUgZWxl',
    'bWVudG8/JywKICAgICAgcGlja1dhbGw6J1NjZWdsaSBTZm9uZG8gZGFsbGEgR2FsbGVyaWEnLGFk',
    'ZFB3YTonKyBUaWxlIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidD',
    'aGl1ZGkgQXBwJyxuYXZTZXR0aW5nczon4pqZIEltcG9zdGF6aW9uaScsbmF2UG93ZXI6J+KPuyBN',
    'ZW51IFBvd2VyJywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGEnLGRwYWRC',
    'YWNrOidCYWNrJyxkcGFkTWVudTonTWVudScKICAgIH0sCiAgICBmcjogewogICAgICBwYXNzSGVs',
    'cDonRW50cmV6IGxlIG1vdCBkZSBwYXNzZSBDb21wYWdub24gYWZmaWNow6kgc3VyIGxhIFRWLics',
    'cGFzc1BoOidNb3QgZGUgcGFzc2UnLHNob3c6J0FmZmljaGVyJyxoaWRlOidNYXNxdWVyJyxjb25u',
    'ZWN0OidDb25uZXhpb24nLGxvZ291dDonRMOpY29ubmV4aW9uJywKICAgICAga2I6J0NsYXZpZXIn',
    'LHJlbW90ZTonVMOpbMOpY29tbWFuZGUnLGVkaXRvcjonw4lkaXRldXInLGtiVGl0bGU6J0NsYXZp',
    'ZXIgJiBDb2xsZXInLAogICAgICBrYkhlbHA6J1NhaXNpc3NleiBvdSBjb2xsZXogbW90cyBkZSBw',
    'YXNzZSwgZS1tYWlscyBvdSBVUkwgbG9uZ3VlcyBkaXJlY3RlbWVudCB2ZXJzIGxhIFRWLicsCiAg',
    'ICAgIHNlbmQ6J0Vudm95ZXInLHNlbmRFbnRlcjonRW52b3llciArIEVudHLDqWUnLHBhc3NNb2Rl',
    'OidNb2RlIE1vdCBkZSBwYXNzZScscGxhaW5Nb2RlOidNb2RlIFRleHRlJyxjbGVhcjonRWZmYWNl',
    'cicsCiAgICAgIHRvdWNoSGludDonR2xpc3NlciBwb3VyIGTDqXBsYWNlciDCtyBUb3VjaGVyIHBv',
    'dXIgY2xpcXVlcicsc2VudDonRW52b3nDqSDDoCBsYSBUVicsc2F2ZWQ6J0VucmVnaXN0csOpJyx1',
    'cGxvYWRlZDonSW1hZ2UgZW52b3nDqWUnLAogICAgICB3cm9uZ1Bhc3M6J01vdCBkZSBwYXNzZSBp',
    'bnZhbGlkZS4nLHRvb01hbnk6J1Ryb3AgZGUgdGVudGF0aXZlcy4gUGF0aWVudGV6IDYwcy4nLAog',
    'ICAgICBjb25maXJtUG93ZXI6J0NvbmZpcm1lciBhY3Rpb24gYWxpbWVudGF0aW9uID8nLGNvbmZp',
    'cm1EZWw6J1N1cHByaW1lciA/JywKICAgICAgcGlja1dhbGw6J0Nob2lzaXIgdW4gZm9uZCcsYWRk',
    'UHdhOicrIFR1aWxlIFBXQScsYWRkQ2F0OicrIENhdMOpZ29yaWUnLAogICAgICBjbG9zZUFwcDon',
    'RmVybWVyIEFwcCcsbmF2U2V0dGluZ3M6J+KamSBQYXJhbcOodHJlcycsbmF2UG93ZXI6J+KPuyBN',
    'ZW51IEFsaW0uJywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGUnLGRwYWRC',
    'YWNrOidSZXRvdXInLGRwYWRNZW51OidNZW51JwogICAgfSwKICAgIGRlOiB7CiAgICAgIHBhc3NI',
    'ZWxwOidHZWJlbiBTaWUgZGFzIGF1ZiBkZW0gVFYtQmlsZHNjaGlybSBhbmdlemVpZ3RlIENvbXBh',
    'bmlvbi1QYXNzd29ydCBlaW4uJyxwYXNzUGg6J1Bhc3N3b3J0JyxzaG93OidaZWlnZW4nLGhpZGU6',
    'J1ZlcmJlcmdlbicsY29ubmVjdDonVmVyYmluZGVuJyxsb2dvdXQ6J0FibWVsZGVuJywKICAgICAg',
    'a2I6J1Rhc3RhdHVyJyxyZW1vdGU6J0Zlcm5iZWRpZW51bmcnLGVkaXRvcjonRWRpdG9yJyxrYlRp',
    'dGxlOidUYXN0YXR1ciAmIEVpbmbDvGdlbicsCiAgICAgIGtiSGVscDonUGFzc3fDtnJ0ZXIsIEUt',
    'TWFpbHMgb2RlciBsYW5nZSBVUkxzIHZvbSBTbWFydHBob25lIGRpcmVrdCBhbiBkaWUgYWt0aXZl',
    'IFRWLUFwcCBzZW5kZW4uJywKICAgICAgc2VuZDonQW4gVFYgc2VuZGVuJyxzZW5kRW50ZXI6J1Nl',
    'bmRlbiArIEVudGVyJyxwYXNzTW9kZTonUGFzc3dvcnRtb2R1cycscGxhaW5Nb2RlOidUZXh0bW9k',
    'dXMnLGNsZWFyOidMZWVyZW4nLAogICAgICB0b3VjaEhpbnQ6J1ppZWhlbiBmw7xyIE1hdXN6ZWln',
    'ZXIgwrcgVGlwcGVuIGbDvHIgS2xpY2snLHNlbnQ6J0FuIFRWIGdlc2VuZGV0JyxzYXZlZDonR2Vz',
    'cGVpY2hlcnQnLHVwbG9hZGVkOidCaWxkIGhvY2hnZWxhZGVuJywKICAgICAgd3JvbmdQYXNzOidV',
    'bmfDvGx0aWdlcyBQYXNzd29ydC4nLHRvb01hbnk6J1p1IHZpZWxlIFZlcnN1Y2hlLiA2MHMgd2Fy',
    'dGVuLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonRW5lcmdpZWFrdGlvbiBiZXN0w6R0aWdlbj8nLGNv',
    'bmZpcm1EZWw6J0zDtnNjaGVuPycsCiAgICAgIHBpY2tXYWxsOidIaW50ZXJncnVuZCB3w6RobGVu',
    'JyxhZGRQd2E6JysgUFdBLUthY2hlbCcsYWRkQ2F0OicrIEthdGVnb3JpZScsCiAgICAgIGNsb3Nl',
    'QXBwOidBcHAgc2NobGllw59lbicsbmF2U2V0dGluZ3M6J+KamSBFaW5zdGVsbHVuZ2VuJyxuYXZQ',
    'b3dlcjon4o+7IFBvd2VyLU1lbsO8JywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTon',
    'R3VpZGUnLGRwYWRCYWNrOidadXLDvGNrJyxkcGFkTWVudTonTWVuw7wnCiAgICB9LAogICAgZXM6',
    'IHsKICAgICAgcGFzc0hlbHA6J0ludHJvZHVjZSBsYSBjb250cmFzZcOxYSBDb21wYW5pb24gbW9z',
    'dHJhZGEgZW4gbGEgVFYuJyxwYXNzUGg6J0NvbnRyYXNlw7FhJyxzaG93OidWZXInLGhpZGU6J09j',
    'dWx0YXInLGNvbm5lY3Q6J0NvbmVjdGFyJyxsb2dvdXQ6J1NhbGlyJywKICAgICAga2I6J1RlY2xh',
    'ZG8nLHJlbW90ZTonTWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUZWNsYWRvIHkgUGVn',
    'YXInLAogICAgICBrYkhlbHA6J0VzY3JpYmUgbyBwZWdhIGNvbnRyYXNlw7FhcywgY29ycmVvcyBv',
    'IFVSTHMgbGFyZ2FzIGRpcmVjdGFtZW50ZSBlbiBsYSBhcHAgYWN0aXZhIGRlIGxhIFRWLicsCiAg',
    'ICAgIHNlbmQ6J0VudmlhciBhIFRWJyxzZW5kRW50ZXI6J0VudmlhciArIEVudGVyJyxwYXNzTW9k',
    'ZTonTW9kbyBDb250cmFzZcOxYScscGxhaW5Nb2RlOidNb2RvIFRleHRvJyxjbGVhcjonQm9ycmFy',
    'JywKICAgICAgdG91Y2hIaW50OidBcnJhc3RyYSBwYXJhIG1vdmVyIMK3IFRvY2EgcGFyYSBjbGlj',
    'JyxzZW50OidFbnZpYWRvIGEgbGEgVFYnLHNhdmVkOidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdl',
    'biBzdWJpZGEnLAogICAgICB3cm9uZ1Bhc3M6J0NvbnRyYXNlw7FhIGluY29ycmVjdGEuJyx0b29N',
    'YW55OidEZW1hc2lhZG9zIGludGVudG9zLiBFc3BlcmEgNjBzLicsCiAgICAgIGNvbmZpcm1Qb3dl',
    'cjonwr9Db25maXJtYXIgYWNjacOzbiBkZSBlbmVyZ8OtYT8nLGNvbmZpcm1EZWw6J8K/RWxpbWlu',
    'YXI/JywKICAgICAgcGlja1dhbGw6J0VsZWdpciBmb25kbycsYWRkUHdhOicrIFRpbGUgUFdBJyxh',
    'ZGRDYXQ6JysgQ2F0ZWdvcsOtYScsCiAgICAgIGNsb3NlQXBwOidDZXJyYXIgQXBwJyxuYXZTZXR0',
    'aW5nczon4pqZIEFqdXN0ZXMnLG5hdlBvd2VyOifij7sgTWVuw7ogRW5lcmfDrWEnLAogICAgICBk',
    'cGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdcOtYScsZHBhZEJhY2s6J0F0csOhcycsZHBhZE1l',
    'bnU6J01lbsO6JwogICAgfSwKICAgIHB0OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1emEgYSBw',
    'YWxhdnJhLXBhc3NlIENvbXBhbmlvbiBleGliaWRhIG5hIFRWLicscGFzc1BoOidQYWxhdnJhLXBh',
    'c3NlJyxzaG93OidNb3N0cmFyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidMaWdhcicsbG9nb3V0',
    'OidTYWlyJywKICAgICAga2I6J1RlY2xhZG8nLHJlbW90ZTonQ29tYW5kbycsZWRpdG9yOidFZGl0',
    'b3InLGtiVGl0bGU6J1RlY2xhZG8gZSBDb2xhcicsCiAgICAgIGtiSGVscDonRXNjcmV2YSBvdSBj',
    'b2xlIHBhbGF2cmFzLXBhc3NlLCBlbWFpbHMgb3UgVVJMcyBsb25nb3MgZGlyZXRhbWVudGUgbmEg',
    'YXBwIGF0aXZhIGRhIFRWLicsCiAgICAgIHNlbmQ6J0VudmlhciDDoCBUVicsc2VuZEVudGVyOidF',
    'bnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gUGFsYXZyYS1wYXNzZScscGxhaW5Nb2RlOidN',
    'b2RvIFRleHRvJyxjbGVhcjonTGltcGFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RlIHBhcmEg',
    'bW92ZXIgwrcgVG9xdWUgcGFyYSBjbGljYXInLHNlbnQ6J0VudmlhZG8gw6AgVFYnLHNhdmVkOidH',
    'dWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbSBjYXJyZWdhZGEnLAogICAgICB3cm9uZ1Bhc3M6J1Bh',
    'bGF2cmEtcGFzc2UgaW52w6FsaWRhLicsdG9vTWFueTonRGVtYXNpYWRhcyB0ZW50YXRpdmFzLiBB',
    'Z3VhcmRlIDYwcy4nLAogICAgICBjb25maXJtUG93ZXI6J0NvbmZpcm1hciBhw6fDo28gZGUgZW5l',
    'cmdpYT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFc2NvbGhlciBm',
    'dW5kbycsYWRkUHdhOicrIEJsb2NvIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNs',
    'b3NlQXBwOidGZWNoYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIERlZmluacOnw7VlcycsbmF2UG93',
    'ZXI6J+KPuyBNZW51IEVuZXJnaWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidH',
    'dWlhJyxkcGFkQmFjazonVm9sdGFyJyxkcGFkTWVudTonTWVudScKICAgIH0KICB9OwogIHZhciBs',
    'YW5nQ29kZSA9IChuYXZpZ2F0b3IubGFuZ3VhZ2UgfHwgJ2VuJykuc2xpY2UoMCwyKS50b0xvd2Vy',
    'Q2FzZSgpOwogIHZhciBUID0gSTE4TltsYW5nQ29kZV0gfHwgSTE4Ti5lbjsKICB2YXIgQUNDRU5U',
    'UyA9IFsnIzM4YmRmOCcsJyM2MGE1ZmEnLCcjYTc4YmZhJywnI2Y0NzJiNicsJyNmYjcxODUnLCcj',
    'ZjU5ZTBiJywnIzIyYzU1ZScsJyMxNGI4YTYnLCcjZTUwOTE0JywnIzk0YTNiOCddOwoKICB2YXIg',
    'c3RhdGUgPSB7IHRhYnM6IFtdLCBhY3RpdmVUYWJJbmRleDogMCwgdm9sdW1lOiA1MCwgbXV0ZWQ6',
    'IGZhbHNlLCBhY3RpdmVBcHA6ICcnIH07CiAgdmFyIHNlbFRhYiA9IDA7CiAgdmFyIHBhc3NNb2Rl',
    'ID0gZmFsc2U7CiAgdmFyIGxvZ2luUGFzc1Zpc2libGUgPSBmYWxzZTsKICB2YXIgcGVuZGluZ1Bv',
    'd2VyID0gJyc7CiAgdmFyIGVkaXRpbmdUaWxlSWQgPSAnJzsKICB2YXIgZWRpdGluZ1RpbGVLaW5k',
    'ID0gJ3B3YSc7CiAgdmFyIGNob3NlbkFjY2VudCA9ICcjMzhiZGY4JzsKICB2YXIgY2F0Rm9ybU1v',
    'ZGUgPSAnJzsKICB2YXIgY292ZXJVcGxvYWRUYXJnZXQgPSBudWxsOwogIHZhciB0b2FzdFRpbWVy',
    'ID0gbnVsbDsKICB2YXIgc3RhdGVQb2xsVGltZXIgPSBudWxsOwogIHZhciBsb2dpbkluRmxpZ2h0',
    'ID0gZmFsc2U7CgogIGZ1bmN0aW9uICQoaWQpeyByZXR1cm4gZG9jdW1lbnQuZ2V0RWxlbWVudEJ5',
    'SWQoaWQpOyB9CiAgZnVuY3Rpb24gc2hvd1RvYXN0KG1zZyl7CiAgICB2YXIgZWwgPSAkKCd0b2Fz',
    'dCcpOwogICAgZWwudGV4dENvbnRlbnQgPSBtc2c7CiAgICBlbC5jbGFzc0xpc3QuYWRkKCdzaG93',
    'Jyk7CiAgICBjbGVhclRpbWVvdXQodG9hc3RUaW1lcik7CiAgICB0b2FzdFRpbWVyID0gc2V0VGlt',
    'ZW91dChmdW5jdGlvbigpeyBlbC5jbGFzc0xpc3QucmVtb3ZlKCdzaG93Jyk7IH0sIDIwMDApOwog',
    'IH0KICBmdW5jdGlvbiBhcHBseUxvY2FsZSgpewogICAgJCgnbGJsUGFzc0hlbHAnKS50ZXh0Q29u',
    'dGVudCA9IFQucGFzc0hlbHA7CiAgICAkKCdwYXNzSW5wdXQnKS5wbGFjZWhvbGRlciA9IFQucGFz',
    'c1BoOwogICAgJCgnYnRuU2hvd1Bhc3MnKS50ZXh0Q29udGVudCA9IGxvZ2luUGFzc1Zpc2libGUg',
    'PyBULmhpZGUgOiBULnNob3c7CiAgICAkKCdidG5Mb2dpbicpLnRleHRDb250ZW50ID0gVC5jb25u',
    'ZWN0OwogICAgJCgnYnRuTG9nb3V0JykudGV4dENvbnRlbnQgPSBULmxvZ291dDsKICAgICQoJ25h',
    'dktiJykudGV4dENvbnRlbnQgPSBULmtiOwogICAgJCgnbmF2UmVtb3RlJykudGV4dENvbnRlbnQg',
    'PSBULnJlbW90ZTsKICAgICQoJ25hdkVkaXRvcicpLnRleHRDb250ZW50ID0gVC5lZGl0b3I7CiAg',
    'ICAkKCdoS2JUaXRsZScpLnRleHRDb250ZW50ID0gVC5rYlRpdGxlOwogICAgJCgnbGJsS2JIZWxw',
    'JykudGV4dENvbnRlbnQgPSBULmtiSGVscDsKICAgICQoJ2J0blNlbmRUZXh0JykudGV4dENvbnRl',
    'bnQgPSBULnNlbmQ7CiAgICAkKCdidG5TZW5kRW50ZXInKS50ZXh0Q29udGVudCA9IFQuc2VuZEVu',
    'dGVyOwogICAgJCgnYnRuVG9nZ2xlTWFzaycpLnRleHRDb250ZW50ID0gVC5wYXNzTW9kZTsKICAg',
    'ICQoJ2J0bkNsZWFyVGV4dCcpLnRleHRDb250ZW50ID0gVC5jbGVhcjsKICAgICQoJ3RvdWNocGFk',
    'JykudGV4dENvbnRlbnQgPSBULnRvdWNoSGludDsKICAgICQoJ2J0blBpY2tXYWxsJykudGV4dENv',
    'bnRlbnQgPSBULnBpY2tXYWxsOwogICAgJCgnYnRuQWRkVGlsZScpLnRleHRDb250ZW50ID0gVC5h',
    'ZGRQd2E7CiAgICAkKCdidG5BZGRDYXQnKS50ZXh0Q29udGVudCA9IFQuYWRkQ2F0OwogICAgJCgn',
    'YnRuQ2xvc2VBcHAnKS50ZXh0Q29udGVudCA9IFQuY2xvc2VBcHA7CiAgICAkKCdidG5OYXZTZXR0',
    'aW5ncycpLnRleHRDb250ZW50ID0gVC5uYXZTZXR0aW5nczsKICAgICQoJ2J0bk5hdlBvd2VyJyku',
    'dGV4dENvbnRlbnQgPSBULm5hdlBvd2VyOwogICAgJCgnYnRuRHBhZEluZm8nKS50ZXh0Q29udGVu',
    'dCA9IFQuZHBhZEluZm87CiAgICAkKCdidG5EcGFkR3VpZGUnKS50ZXh0Q29udGVudCA9IFQuZHBh',
    'ZEd1aWRlOwogICAgJCgnYnRuRHBhZEJhY2snKS50ZXh0Q29udGVudCA9IFQuZHBhZEJhY2s7CiAg',
    'ICAkKCdidG5EcGFkTWVudScpLnRleHRDb250ZW50ID0gVC5kcGFkTWVudTsKICB9CgogIGZ1bmN0',
    'aW9uIGFwaShwYXRoLCBib2R5KXsKICAgIHZhciBvcHRzID0gewogICAgICBtZXRob2Q6IGJvZHkg',
    'PT09IHVuZGVmaW5lZCA/ICdHRVQnIDogJ1BPU1QnLAogICAgICBjcmVkZW50aWFsczogJ3NhbWUt',
    'b3JpZ2luJywKICAgICAgaGVhZGVyczoge30KICAgIH07CiAgICBpZiAoYm9keSAhPT0gdW5kZWZp',
    'bmVkKSB7CiAgICAgIG9wdHMuaGVhZGVyc1snQ29udGVudC1UeXBlJ10gPSAnYXBwbGljYXRpb24v',
    'anNvbic7CiAgICAgIG9wdHMuYm9keSA9IEpTT04uc3RyaW5naWZ5KGJvZHkpOwogICAgfQogICAg',
    'cmV0dXJuIGZldGNoKHBhdGgsIG9wdHMpLnRoZW4oZnVuY3Rpb24ocmVzKXsKICAgICAgcmV0dXJu',
    'IHJlcy5qc29uKCkuY2F0Y2goZnVuY3Rpb24oKXsgcmV0dXJuIHt9OyB9KS50aGVuKGZ1bmN0aW9u',
    'KGRhdGEpewogICAgICAgIGRhdGEuX3N0YXR1cyA9IHJlcy5zdGF0dXM7CiAgICAgICAgaWYgKHJl',
    'cy5zdGF0dXMgPT09IDQwMSAmJiBwYXRoICE9PSAnL2FwaS9hdXRoJykgewogICAgICAgICAgc2hv',
    'd0xvZ2luKFQud3JvbmdQYXNzKTsKICAgICAgICAgIHRocm93IG5ldyBFcnJvcignQVVUSCcpOwog',
    'ICAgICAgIH0KICAgICAgICByZXR1cm4gZGF0YTsKICAgICAgfSk7CiAgICB9KTsKICB9CgogIGZ1',
    'bmN0aW9uIHNob3dMb2dpbihlcnJNc2cpewogICAgY2xlYXJJbnRlcnZhbChzdGF0ZVBvbGxUaW1l',
    'cik7CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICQoJ2FwcFZp',
    'ZXcnKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlz',
    'dC5hZGQoJ2hpZGRlbicpOwogICAgJCgnbG9naW5WaWV3JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlk',
    'ZGVuJyk7CiAgICAkKCdwYXNzSW5wdXQnKS52YWx1ZSA9ICcnOwogICAgJCgnbG9naW5FcnInKS50',
    'ZXh0Q29udGVudCA9ICh0eXBlb2YgZXJyTXNnID09PSAnc3RyaW5nJykgPyBlcnJNc2cgOiAnJzsK',
    'ICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgncGFzc0lucHV0JykuZm9jdXMoKTsgfSwgNjAp',
    'OwogIH0KCiAgZnVuY3Rpb24gc2hvd0FwcCgpewogICAgJCgnbG9naW5WaWV3JykuY2xhc3NMaXN0',
    'LmFkZCgnaGlkZGVuJyk7CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4n',
    'KTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2Jv',
    'dHRvbU5hdicpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgcmVmcmVzaFN0YXRlKCk7',
    'CiAgICBjbGVhckludGVydmFsKHN0YXRlUG9sbFRpbWVyKTsKICAgIHN0YXRlUG9sbFRpbWVyID0g',
    'c2V0SW50ZXJ2YWwocmVmcmVzaFN0YXRlLCA0MDAwKTsKICB9CgogIGZ1bmN0aW9uIHJlZnJlc2hT',
    'dGF0ZSgpewogICAgcmV0dXJuIGFwaSgnL2FwaS9zdGF0ZScsIHt9KS50aGVuKGZ1bmN0aW9uKGRh',
    'dGEpewogICAgICBpZiAoIWRhdGEgfHwgIWRhdGEub2spIHJldHVybjsKICAgICAgc3RhdGUgPSBk',
    'YXRhOwogICAgICAkKCdzdGF0dXNEb3QnKS5jbGFzc0xpc3QucmVtb3ZlKCdvZmYnKTsKICAgICAg',
    'JCgnc3RhdHVzU3ViJykudGV4dENvbnRlbnQgPSBkYXRhLmFjdGl2ZUFwcCA/ICgnQWN0aXZlOiAn',
    'ICsgZGF0YS5hY3RpdmVBcHApIDogKCdUZWxlQmVudG8gdicgKyAoZGF0YS52ZXJzaW9uIHx8ICcn',
    'KSk7CiAgICAgIGlmICgkKCdsaXZlVHZCYXInKSkgJCgnbGl2ZVR2QmFyJykuY2xhc3NMaXN0LnRv',
    'Z2dsZSgnaGlkZGVuJywgIWRhdGEubGl2ZVR2QWN0aXZlKTsKICAgICAgaWYgKHR5cGVvZiBkYXRh',
    'LnZvbHVtZSA9PT0gJ251bWJlcicpIHsKICAgICAgICAkKCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0',
    'cmluZyhkYXRhLnZvbHVtZSk7CiAgICAgICAgJCgndm9sTGJsJykudGV4dENvbnRlbnQgPSBkYXRh',
    'LnZvbHVtZSArICclJzsKICAgICAgfQogICAgICAkKCdidG5NdXRlJykudGV4dENvbnRlbnQgPSBk',
    'YXRhLm11dGVkID8gJ1VubXV0ZScgOiAnTXV0ZSc7CiAgICAgIGlmIChzZWxUYWIgPj0gKHN0YXRl',
    'LnRhYnMgfHwgW10pLmxlbmd0aCkgc2VsVGFiID0gMDsKICAgICAgcmVuZGVyRWRpdG9yKCk7CiAg',
    'ICB9KS5jYXRjaChmdW5jdGlvbigpewogICAgICAkKCdzdGF0dXNEb3QnKS5jbGFzc0xpc3QuYWRk',
    'KCdvZmYnKTsKICAgIH0pOwogIH0KCiAgZnVuY3Rpb24gZG9Mb2dpbigpewogICAgaWYgKGxvZ2lu',
    'SW5GbGlnaHQpIHJldHVybjsKICAgIHZhciBwd2QgPSAoJCgncGFzc0lucHV0JykudmFsdWUgfHwg',
    'JycpLnRyaW0oKTsKICAgICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSAnJzsKICAgIGlmICgh',
    'cHdkKSB7ICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSBULndyb25nUGFzczsgcmV0dXJuOyB9',
    'CiAgICBsb2dpbkluRmxpZ2h0ID0gdHJ1ZTsKICAgICQoJ2J0bkxvZ2luJykuZGlzYWJsZWQgPSB0',
    'cnVlOwogICAgYXBpKCcvYXBpL2F1dGgnLCB7IHBhc3N3b3JkOiBwd2QgfSkudGhlbihmdW5jdGlv',
    'bihyZXMpewogICAgICBsb2dpbkluRmxpZ2h0ID0gZmFsc2U7CiAgICAgICQoJ2J0bkxvZ2luJyku',
    'ZGlzYWJsZWQgPSBmYWxzZTsKICAgICAgaWYgKHJlcyAmJiByZXMub2spIHsKICAgICAgICBzaG93',
    'QXBwKCk7CiAgICAgIH0gZWxzZSBpZiAocmVzICYmIHJlcy5fc3RhdHVzID09PSA0MjkpIHsKICAg',
    'ICAgICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0gVC50b29NYW55OwogICAgICB9IGVsc2Ug',
    'ewogICAgICAgICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQgPSBULndyb25nUGFzczsKICAgICAg',
    'ICAkKCdwYXNzSW5wdXQnKS5mb2N1cygpOwogICAgICAgICQoJ3Bhc3NJbnB1dCcpLnNlbGVjdCgp',
    'OwogICAgICB9CiAgICB9KS5jYXRjaChmdW5jdGlvbigpewogICAgICBsb2dpbkluRmxpZ2h0ID0g',
    'ZmFsc2U7CiAgICAgICQoJ2J0bkxvZ2luJykuZGlzYWJsZWQgPSBmYWxzZTsKICAgICAgJCgnbG9n',
    'aW5FcnInKS50ZXh0Q29udGVudCA9IFQud3JvbmdQYXNzOwogICAgfSk7CiAgfQoKICAvLyBUYWIg',
    'c3dpdGNoZXIKICB2YXIgbmF2QnRucyA9IGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJyNib3R0',
    'b21OYXYgYnV0dG9uJyk7CiAgbmF2QnRucy5mb3JFYWNoKGZ1bmN0aW9uKGJ0bil7CiAgICBidG4u',
    'YWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICB2YXIgdGFyZ2V0ID0g',
    'YnRuLmdldEF0dHJpYnV0ZSgnZGF0YS10YWInKTsKICAgICAgbmF2QnRucy5mb3JFYWNoKGZ1bmN0',
    'aW9uKGIpeyBiLmNsYXNzTGlzdC50b2dnbGUoJ2FjdGl2ZScsIGIgPT09IGJ0bik7IH0pOwogICAg',
    'ICAkKCd0YWJLYicpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsIHRhcmdldCAhPT0gJ2tiJyk7',
    'CiAgICAgICQoJ3RhYlJlbW90ZScpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsIHRhcmdldCAh',
    'PT0gJ3JlbW90ZScpOwogICAgICAkKCd0YWJFZGl0b3InKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRk',
    'ZW4nLCB0YXJnZXQgIT09ICdlZGl0b3InKTsKICAgICAgaWYgKHRhcmdldCA9PT0gJ2VkaXRvcicp',
    'IHJlZnJlc2hTdGF0ZSgpOwogICAgfSk7CiAgfSk7CgogIC8vIEF1dGggZXZlbnRzCiAgJCgnYnRu',
    'TG9naW4nKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGRvTG9naW4pOwogICQoJ2J0blNob3dQ',
    'YXNzJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgbG9naW5QYXNz',
    'VmlzaWJsZSA9ICFsb2dpblBhc3NWaXNpYmxlOwogICAgJCgncGFzc0lucHV0JykudHlwZSA9IGxv',
    'Z2luUGFzc1Zpc2libGUgPyAndGV4dCcgOiAncGFzc3dvcmQnOwogICAgJCgnYnRuU2hvd1Bhc3Mn',
    'KS50ZXh0Q29udGVudCA9IGxvZ2luUGFzc1Zpc2libGUgPyBULmhpZGUgOiBULnNob3c7CiAgfSk7',
    'CiAgJCgncGFzc0lucHV0JykuYWRkRXZlbnRMaXN0ZW5lcigna2V5ZG93bicsIGZ1bmN0aW9uKGUp',
    'eyBpZiAoZS5rZXkgPT09ICdFbnRlcicpIGRvTG9naW4oKTsgfSk7CiAgJCgnYnRuTG9nb3V0Jyku',
    'YWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgYXBpKCcvYXBpL2xvZ291',
    'dCcsIHt9KS5maW5hbGx5KGZ1bmN0aW9uKCl7IHNob3dMb2dpbignJyk7IH0pOwogIH0pOwoKICAv',
    'LyBLZXlib2FyZCAmIFBhc3RlCiAgZnVuY3Rpb24gc2VuZFR5cGVkVGV4dChzZW5kRW50ZXIpewog',
    'ICAgdmFyIGVsID0gcGFzc01vZGUgPyAkKCdrYlBhc3MnKSA6ICQoJ2tiVGV4dCcpOwogICAgdmFy',
    'IHR4dCA9IGVsLnZhbHVlOwogICAgaWYgKCF0eHQgJiYgIXNlbmRFbnRlcikgcmV0dXJuOwogICAg',
    'YXBpKCcvYXBpL3R5cGUnLCB7IHRleHQ6IHR4dCwgc2VuZEVudGVyOiAhIXNlbmRFbnRlciwgbWFz',
    'a2VkOiAhIXBhc3NNb2RlIH0pLnRoZW4oZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2sp',
    'IHsKICAgICAgICBlbC52YWx1ZSA9ICcnOwogICAgICAgIHNob3dUb2FzdChULnNlbnQpOwogICAg',
    'ICB9CiAgICB9KTsKICB9CiAgJCgnYnRuU2VuZFRleHQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7IHNlbmRUeXBlZFRleHQoZmFsc2UpOyB9KTsKICAkKCdidG5TZW5kRW50',
    'ZXInKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHNlbmRUeXBlZFRleHQo',
    'dHJ1ZSk7IH0pOwogICQoJ2J0bkNsZWFyVGV4dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywg',
    'ZnVuY3Rpb24oKXsgJCgna2JUZXh0JykudmFsdWUgPSAnJzsgJCgna2JQYXNzJykudmFsdWUgPSAn',
    'JzsgfSk7CiAgJCgnYnRuVG9nZ2xlTWFzaycpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVu',
    'Y3Rpb24oKXsKICAgIHBhc3NNb2RlID0gIXBhc3NNb2RlOwogICAgJCgna2JUZXh0JykuY2xhc3NM',
    'aXN0LnRvZ2dsZSgnaGlkZGVuJywgcGFzc01vZGUpOwogICAgJCgna2JQYXNzJykuY2xhc3NMaXN0',
    'LnRvZ2dsZSgnaGlkZGVuJywgIXBhc3NNb2RlKTsKICAgICQoJ2J0blRvZ2dsZU1hc2snKS50ZXh0',
    'Q29udGVudCA9IHBhc3NNb2RlID8gVC5wbGFpbk1vZGUgOiBULnBhc3NNb2RlOwogICAgKHBhc3NN',
    'b2RlID8gJCgna2JQYXNzJykgOiAkKCdrYlRleHQnKSkuZm9jdXMoKTsKICB9KTsKICBkb2N1bWVu',
    'dC5xdWVyeVNlbGVjdG9yQWxsKCdbZGF0YS1rZXldJykuZm9yRWFjaChmdW5jdGlvbihidG4pewog',
    'ICAgYnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgYXBpKCcv',
    'YXBpL3R5cGUnLCB7IHNwZWNpYWxLZXk6IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEta2V5JykgfSk7',
    'CiAgICB9KTsKICB9KTsKCiAgLy8gUmVtb3RlICYgVG91Y2hwYWQKICBkb2N1bWVudC5xdWVyeVNl',
    'bGVjdG9yQWxsKCdbZGF0YS1uYXZdJykuZm9yRWFjaChmdW5jdGlvbihidG4pewogICAgYnRuLmFk',
    'ZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgYXBpKCcvYXBpL25hdics',
    'IHsgYWN0aW9uOiBidG4uZ2V0QXR0cmlidXRlKCdkYXRhLW5hdicpIH0pLnRoZW4oZnVuY3Rpb24o',
    'KXsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMzAwKTsKICAgICAgfSk7CiAgICB9',
    'KTsKICB9KTsKCiAgdmFyIHBhZCA9ICQoJ3RvdWNocGFkJyk7CiAgdmFyIHRBY3RpdmUgPSBmYWxz',
    'ZSwgdExhc3RYID0gMCwgdExhc3RZID0gMCwgdFN0YXJ0WCA9IDAsIHRTdGFydFkgPSAwLCB0U3Rh',
    'cnRUaW1lID0gMCwgdE1heFRvdWNoZXMgPSAwOwogIHZhciBhY2NYID0gMCwgYWNjWSA9IDAsIG1v',
    'dmVUaW1lciA9IG51bGw7CiAgZnVuY3Rpb24gZmx1c2hNb3VzZU1vdmUoKXsKICAgIG1vdmVUaW1l',
    'ciA9IG51bGw7CiAgICB2YXIgZHggPSBNYXRoLnJvdW5kKGFjY1gpLCBkeSA9IE1hdGgucm91bmQo',
    'YWNjWSk7CiAgICBhY2NYIC09IGR4OyBhY2NZIC09IGR5OwogICAgaWYgKGR4ICE9PSAwIHx8IGR5',
    'ICE9PSAwKSB7CiAgICAgIGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnbW92ZScsIGR4OiBk',
    'eCwgZHk6IGR5IH0pOwogICAgfQogIH0KICBwYWQuYWRkRXZlbnRMaXN0ZW5lcigndG91Y2hzdGFy',
    'dCcsIGZ1bmN0aW9uKGUpewogICAgZS5wcmV2ZW50RGVmYXVsdCgpOwogICAgdEFjdGl2ZSA9IHRy',
    'dWU7CiAgICB0TWF4VG91Y2hlcyA9IE1hdGgubWF4KHRNYXhUb3VjaGVzLCBlLnRvdWNoZXMubGVu',
    'Z3RoKTsKICAgIHZhciBwID0gZS50b3VjaGVzWzBdOwogICAgdExhc3RYID0gdFN0YXJ0WCA9IHAu',
    'Y2xpZW50WDsKICAgIHRMYXN0WSA9IHRTdGFydFkgPSBwLmNsaWVudFk7CiAgICB0U3RhcnRUaW1l',
    'ID0gRGF0ZS5ub3coKTsKICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIHBhZC5hZGRFdmVudExp',
    'c3RlbmVyKCd0b3VjaG1vdmUnLCBmdW5jdGlvbihlKXsKICAgIGUucHJldmVudERlZmF1bHQoKTsK',
    'ICAgIGlmICghdEFjdGl2ZSB8fCBlLnRvdWNoZXMubGVuZ3RoID09PSAwKSByZXR1cm47CiAgICB2',
    'YXIgcCA9IGUudG91Y2hlc1swXTsKICAgIGFjY1ggKz0gKHAuY2xpZW50WCAtIHRMYXN0WCkgKiAx',
    'Ljc1OwogICAgYWNjWSArPSAocC5jbGllbnRZIC0gdExhc3RZKSAqIDEuNzU7CiAgICB0TGFzdFgg',
    'PSBwLmNsaWVudFg7IHRMYXN0WSA9IHAuY2xpZW50WTsKICAgIGlmICghbW92ZVRpbWVyKSBtb3Zl',
    'VGltZXIgPSBzZXRUaW1lb3V0KGZsdXNoTW91c2VNb3ZlLCAzMik7CiAgfSwgeyBwYXNzaXZlOiBm',
    'YWxzZSB9KTsKICBwYWQuYWRkRXZlbnRMaXN0ZW5lcigndG91Y2hlbmQnLCBmdW5jdGlvbihlKXsK',
    'ICAgIGUucHJldmVudERlZmF1bHQoKTsKICAgIGlmIChlLnRvdWNoZXMubGVuZ3RoID4gMCkgcmV0',
    'dXJuOwogICAgdEFjdGl2ZSA9IGZhbHNlOwogICAgdmFyIGR0ID0gRGF0ZS5ub3coKSAtIHRTdGFy',
    'dFRpbWU7CiAgICB2YXIgZGlzdCA9IE1hdGguaHlwb3QodExhc3RYIC0gdFN0YXJ0WCwgdExhc3RZ',
    'IC0gdFN0YXJ0WSk7CiAgICBpZiAoZHQgPCAyNDAgJiYgZGlzdCA8IDEwKSB7CiAgICAgIGFwaSgn',
    'L2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnY2xpY2snLCBidXR0b246IHRNYXhUb3VjaGVzID49IDIg',
    'PyAncmlnaHQnIDogJ2xlZnQnIH0pOwogICAgfQogICAgdE1heFRvdWNoZXMgPSAwOwogIH0sIHsg',
    'cGFzc2l2ZTogZmFsc2UgfSk7CiAgLy8gRGVza3RvcCBwb2ludGVyIGZhbGxiYWNrIGZvciB0b3Vj',
    'aHBhZAogIHZhciBtRG93biA9IGZhbHNlOwogIHBhZC5hZGRFdmVudExpc3RlbmVyKCdtb3VzZWRv',
    'd24nLCBmdW5jdGlvbihlKXsgbURvd24gPSB0cnVlOyB0TGFzdFggPSB0U3RhcnRYID0gZS5jbGll',
    'bnRYOyB0TGFzdFkgPSB0U3RhcnRZID0gZS5jbGllbnRZOyB0U3RhcnRUaW1lID0gRGF0ZS5ub3co',
    'KTsgfSk7CiAgd2luZG93LmFkZEV2ZW50TGlzdGVuZXIoJ21vdXNlbW92ZScsIGZ1bmN0aW9uKGUp',
    'ewogICAgaWYgKCFtRG93bikgcmV0dXJuOwogICAgYWNjWCArPSAoZS5jbGllbnRYIC0gdExhc3RY',
    'KSAqIDEuNTsKICAgIGFjY1kgKz0gKGUuY2xpZW50WSAtIHRMYXN0WSkgKiAxLjU7CiAgICB0TGFz',
    'dFggPSBlLmNsaWVudFg7IHRMYXN0WSA9IGUuY2xpZW50WTsKICAgIGlmICghbW92ZVRpbWVyKSBt',
    'b3ZlVGltZXIgPSBzZXRUaW1lb3V0KGZsdXNoTW91c2VNb3ZlLCAzMik7CiAgfSk7CiAgd2luZG93',
    'LmFkZEV2ZW50TGlzdGVuZXIoJ21vdXNldXAnLCBmdW5jdGlvbigpewogICAgaWYgKCFtRG93bikg',
    'cmV0dXJuOwogICAgbURvd24gPSBmYWxzZTsKICAgIGlmIChEYXRlLm5vdygpIC0gdFN0YXJ0VGlt',
    'ZSA8IDIyMCAmJiBNYXRoLmh5cG90KHRMYXN0WCAtIHRTdGFydFgsIHRMYXN0WSAtIHRTdGFydFkp',
    'IDwgOCkgewogICAgICBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9u',
    'OiAnbGVmdCcgfSk7CiAgICB9CiAgfSk7CiAgJCgnYnRuTENsaWNrJykuYWRkRXZlbnRMaXN0ZW5l',
    'cignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ2NsaWNr',
    'JywgYnV0dG9uOiAnbGVmdCcgfSk7IH0pOwogICQoJ2J0blJDbGljaycpLmFkZEV2ZW50TGlzdGVu',
    'ZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGlj',
    'aycsIGJ1dHRvbjogJ3JpZ2h0JyB9KTsgfSk7CiAgJCgnYnRuU2Nyb2xsVXAnKS5hZGRFdmVudExp',
    'c3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAn',
    'd2hlZWwnLCBkZWx0YTogMyB9KTsgfSk7CiAgJCgnYnRuU2Nyb2xsRG4nKS5hZGRFdmVudExpc3Rl',
    'bmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9uOiAnd2hl',
    'ZWwnLCBkZWx0YTogLTMgfSk7IH0pOwoKICAvLyBWb2x1bWUKICB2YXIgdm9sRGVib3VuY2UgPSBu',
    'dWxsOwogICQoJ3ZvbFNsaWRlcicpLmFkZEV2ZW50TGlzdGVuZXIoJ2lucHV0JywgZnVuY3Rpb24o',
    'KXsKICAgIHZhciB2ID0gcGFyc2VJbnQodGhpcy52YWx1ZSwgMTApIHx8IDA7CiAgICAkKCd2b2xM',
    'YmwnKS50ZXh0Q29udGVudCA9IHYgKyAnJSc7CiAgICBjbGVhclRpbWVvdXQodm9sRGVib3VuY2Up',
    'OwogICAgdm9sRGVib3VuY2UgPSBzZXRUaW1lb3V0KGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS92b2x1',
    'bWUnLCB7IHBlcmNlbnQ6IHYgfSk7IH0sIDkwKTsKICB9KTsKICAkKCdidG5Wb2xEbicpLmFkZEV2',
    'ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHZhciB2ID0gTWF0aC5tYXgoMCwg',
    'KHBhcnNlSW50KCQoJ3ZvbFNsaWRlcicpLnZhbHVlLCAxMCkgfHwgMCkgLSA1KTsKICAgICQoJ3Zv',
    'bFNsaWRlcicpLnZhbHVlID0gU3RyaW5nKHYpOyAkKCd2b2xMYmwnKS50ZXh0Q29udGVudCA9IHYg',
    'KyAnJSc7CiAgICBhcGkoJy9hcGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOwogIH0pOwogICQo',
    'J2J0blZvbFVwJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgdmFy',
    'IHYgPSBNYXRoLm1pbigxMDAsIChwYXJzZUludCgkKCd2b2xTbGlkZXInKS52YWx1ZSwgMTApIHx8',
    'IDApICsgNSk7CiAgICAkKCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0cmluZyh2KTsgJCgndm9sTGJs',
    'JykudGV4dENvbnRlbnQgPSB2ICsgJyUnOwogICAgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2Vu',
    'dDogdiB9KTsKICB9KTsKICAkKCdidG5NdXRlJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpewogICAgYXBpKCcvYXBpL3ZvbHVtZScsIHsgdG9nZ2xlTXV0ZTogdHJ1ZSB9KS50',
    'aGVuKGZ1bmN0aW9uKCl7IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNTApOyB9KTsKICB9KTsK',
    'CiAgLy8gUG93ZXIgKDItc3RlcCBjb25maXJtYXRpb24pCiAgZG9jdW1lbnQucXVlcnlTZWxlY3Rv',
    'ckFsbCgnW2RhdGEtcG93ZXJdJykuZm9yRWFjaChmdW5jdGlvbihidG4pewogICAgYnRuLmFkZEV2',
    'ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgcGVuZGluZ1Bvd2VyID0gYnRu',
    'LmdldEF0dHJpYnV0ZSgnZGF0YS1wb3dlcicpOwogICAgICAkKCdwb3dlckNvbmZpcm1UeHQnKS50',
    'ZXh0Q29udGVudCA9IFQuY29uZmlybVBvd2VyICsgJyAoJyArIGJ0bi50ZXh0Q29udGVudCArICcp',
    'JzsKICAgICAgJCgncG93ZXJDb25maXJtJykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAg',
    'ICB9KTsKICB9KTsKICAkKCdidG5Qb3dlck5vJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpeyBwZW5kaW5nUG93ZXIgPSAnJzsgJCgncG93ZXJDb25maXJtJykuY2xhc3NMaXN0',
    'LmFkZCgnaGlkZGVuJyk7IH0pOwogICQoJ2J0blBvd2VyWWVzJykuYWRkRXZlbnRMaXN0ZW5lcign',
    'Y2xpY2snLCBmdW5jdGlvbigpewogICAgaWYgKCFwZW5kaW5nUG93ZXIpIHJldHVybjsKICAgIHZh',
    'ciBhY3QgPSBwZW5kaW5nUG93ZXI7CiAgICBwZW5kaW5nUG93ZXIgPSAnJzsKICAgICQoJ3Bvd2Vy',
    'Q29uZmlybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgYXBpKCcvYXBpL3Bvd2VyJywg',
    'eyBhY3Rpb246IGFjdCB9KS50aGVuKGZ1bmN0aW9uKCl7IHNob3dUb2FzdChULnNlbnQpOyB9KTsK',
    'ICB9KTsKCiAgLy8gUXVpY2sgRWRpdG9yCiAgZnVuY3Rpb24gYnVpbGRTd2F0Y2hlcygpewogICAg',
    'dmFyIGJveCA9ICQoJ2FjY2VudFN3YXRjaGVzJyk7CiAgICBib3gudGV4dENvbnRlbnQgPSAnJzsK',
    'ICAgIEFDQ0VOVFMuZm9yRWFjaChmdW5jdGlvbihoZXgpewogICAgICB2YXIgYiA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBiLnR5cGUgPSAnYnV0dG9uJzsKICAgICAg',
    'Yi5jbGFzc05hbWUgPSAnc3cnICsgKGhleC50b0xvd2VyQ2FzZSgpID09PSBjaG9zZW5BY2NlbnQu',
    'dG9Mb3dlckNhc2UoKSA/ICcgc2VsJyA6ICcnKTsKICAgICAgYi5zdHlsZS5iYWNrZ3JvdW5kID0g',
    'aGV4OwogICAgICBiLnNldEF0dHJpYnV0ZSgnYXJpYS1sYWJlbCcsIGhleCk7CiAgICAgIGIuYWRk',
    'RXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBjaG9zZW5BY2NlbnQgPSBoZXg7IGJ1',
    'aWxkU3dhdGNoZXMoKTsgfSk7CiAgICAgIGJveC5hcHBlbmRDaGlsZChiKTsKICAgIH0pOwogIH0K',
    'CiAgZnVuY3Rpb24gcmVuZGVyRWRpdG9yKCl7CiAgICB2YXIgdGFicyA9IHN0YXRlLnRhYnMgfHwg',
    'W107CiAgICB2YXIgYmFyID0gJCgnY2F0QmFyJyk7CiAgICBiYXIudGV4dENvbnRlbnQgPSAnJzsK',
    'ICAgIHRhYnMuZm9yRWFjaChmdW5jdGlvbih0YWIsIGlkeCl7CiAgICAgIHZhciBiID0gZG9jdW1l',
    'bnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGIuY2xhc3NOYW1lID0gJ2NoaXAnICsg',
    'KGlkeCA9PT0gc2VsVGFiID8gJyBhY3RpdmUnIDogJycpOwogICAgICBiLnRleHRDb250ZW50ID0g',
    'dGFiLmxhYmVsIHx8ICgnVGFiICcgKyAoaWR4ICsgMSkpOwogICAgICBiLmFkZEV2ZW50TGlzdGVu',
    'ZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgc2VsVGFiID0gaWR4OyByZW5kZXJFZGl0b3IoKTsgfSk7',
    'CiAgICAgIGJhci5hcHBlbmRDaGlsZChiKTsKICAgIH0pOwogICAgJCgnYnRuQ2F0RGVsJykuZGlz',
    'YWJsZWQgPSB0YWJzLmxlbmd0aCA8PSAxOwogICAgJCgnYnRuQ2F0TGVmdCcpLmRpc2FibGVkID0g',
    'c2VsVGFiIDw9IDA7CiAgICAkKCdidG5DYXRSaWdodCcpLmRpc2FibGVkID0gc2VsVGFiID49IHRh',
    'YnMubGVuZ3RoIC0gMTsKCiAgICB2YXIgbGlzdCA9ICQoJ3RpbGVMaXN0Jyk7CiAgICBsaXN0LnRl',
    'eHRDb250ZW50ID0gJyc7CiAgICB2YXIgY3VyVGFiID0gdGFic1tzZWxUYWJdOwogICAgaWYgKCFj',
    'dXJUYWIpIHJldHVybjsKICAgIHZhciBpdGVtcyA9IGN1clRhYi5pdGVtcyB8fCBbXTsKICAgIGlm',
    'IChpdGVtcy5sZW5ndGggPT09IDApIHsKICAgICAgdmFyIGVtcHR5ID0gZG9jdW1lbnQuY3JlYXRl',
    'RWxlbWVudCgncCcpOwogICAgICBlbXB0eS5jbGFzc05hbWUgPSAnbXV0ZWQnOwogICAgICBlbXB0',
    'eS50ZXh0Q29udGVudCA9ICdObyB0aWxlcyBpbiB0aGlzIGNhdGVnb3J5IHlldC4nOwogICAgICBs',
    'aXN0LmFwcGVuZENoaWxkKGVtcHR5KTsKICAgICAgcmV0dXJuOwogICAgfQogICAgaXRlbXMuZm9y',
    'RWFjaChmdW5jdGlvbihpdCwgaWR4KXsKICAgICAgdmFyIHJvdyA9IGRvY3VtZW50LmNyZWF0ZUVs',
    'ZW1lbnQoJ2RpdicpOwogICAgICByb3cuY2xhc3NOYW1lID0gJ3RpbGUtaXRlbSc7CgogICAgICB2',
    'YXIgc3cgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgc3cuY2xhc3NOYW1l',
    'ID0gJ3RpbGUtc3dhdGNoJzsKICAgICAgc3cuc3R5bGUuYmFja2dyb3VuZCA9IGl0LmFjY2VudENv',
    'bG9yIHx8ICcjMzhiZGY4JzsKICAgICAgcm93LmFwcGVuZENoaWxkKHN3KTsKCiAgICAgIHZhciBt',
    'ZXRhID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIG1ldGEuY2xhc3NOYW1l',
    'ID0gJ3RpbGUtbWV0YSc7CiAgICAgIHZhciB0aXRsZUVsID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVu',
    'dCgnZGl2Jyk7CiAgICAgIHRpdGxlRWwuY2xhc3NOYW1lID0gJ3RpbGUtdGl0bGUnOwogICAgICB0',
    'aXRsZUVsLnRleHRDb250ZW50ID0gaXQudGl0bGUgfHwgJ0FwcCc7CiAgICAgIHZhciBiZGcgPSBk',
    'b2N1bWVudC5jcmVhdGVFbGVtZW50KCdzcGFuJyk7CiAgICAgIGJkZy5jbGFzc05hbWUgPSAnYmFk',
    'Z2UnOwogICAgICBiZGcudGV4dENvbnRlbnQgPSAoaXQua2luZCB8fCAnYXBwJykgKyAnIMK3ICcg',
    'KyAoaXQudGlsZVNpemUgfHwgJzF4MScpOwogICAgICB0aXRsZUVsLmFwcGVuZENoaWxkKGJkZyk7',
    'CiAgICAgIG1ldGEuYXBwZW5kQ2hpbGQodGl0bGVFbCk7CgogICAgICB2YXIgc3ViRWwgPSBkb2N1',
    'bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgc3ViRWwuY2xhc3NOYW1lID0gJ3RpbGUt',
    'c3ViJzsKICAgICAgc3ViRWwudGV4dENvbnRlbnQgPSBpdC5wd2FVcmwgfHwgaXQuc3VidGl0bGUg',
    'fHwgJyc7CiAgICAgIG1ldGEuYXBwZW5kQ2hpbGQoc3ViRWwpOwogICAgICByb3cuYXBwZW5kQ2hp',
    'bGQobWV0YSk7CgogICAgICB2YXIgYWN0aW9ucyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2Rp',
    'dicpOwogICAgICBhY3Rpb25zLmNsYXNzTmFtZSA9ICdyb3cnOwogICAgICBhY3Rpb25zLnN0eWxl',
    'LmdhcCA9ICc0cHgnOwoKICAgICAgdmFyIHVwQnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgn',
    'YnV0dG9uJyk7CiAgICAgIHVwQnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAgICAgIHVwQnRuLnRleHRD',
    'b250ZW50ID0gJ+KWsic7CiAgICAgIHVwQnRuLmRpc2FibGVkID0gaWR4ID09PSAwOwogICAgICB1',
    'cEJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgYXBpKCcv',
    'YXBpL2VkaXRvci90aWxlLW1vdmUnLCB7IHRhYkluZGV4OiBzZWxUYWIsIGZyb21JbmRleDogaWR4',
    'LCB0b0luZGV4OiBpZHggLSAxIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGltZW91dChyZWZyZXNo',
    'U3RhdGUsIDIyMCk7IH0pOwogICAgICB9KTsKICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZCh1cEJ0',
    'bik7CgogICAgICB2YXIgZG5CdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsK',
    'ICAgICAgZG5CdG4uY2xhc3NOYW1lID0gJ3NtJzsKICAgICAgZG5CdG4udGV4dENvbnRlbnQgPSAn',
    '4pa8JzsKICAgICAgZG5CdG4uZGlzYWJsZWQgPSBpZHggPT09IGl0ZW1zLmxlbmd0aCAtIDE7CiAg',
    'ICAgIGRuQnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgICBh',
    'cGkoJy9hcGkvZWRpdG9yL3RpbGUtbW92ZScsIHsgdGFiSW5kZXg6IHNlbFRhYiwgZnJvbUluZGV4',
    'OiBpZHgsIHRvSW5kZXg6IGlkeCArIDEgfSkudGhlbihmdW5jdGlvbigpeyBzZXRUaW1lb3V0KHJl',
    'ZnJlc2hTdGF0ZSwgMjIwKTsgfSk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxk',
    'KGRuQnRuKTsKCiAgICAgIHZhciBjb3ZCdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0',
    'b24nKTsKICAgICAgY292QnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAgICAgIGNvdkJ0bi50ZXh0Q29u',
    'dGVudCA9ICfwn5a8JzsKICAgICAgY292QnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVu',
    'Y3Rpb24oKXsKICAgICAgICBjb3ZlclVwbG9hZFRhcmdldCA9IHsgdGFiSW5kZXg6IHNlbFRhYiwg',
    'aXRlbUlkOiBpdC5pZCB9OwogICAgICAgICQoJ2NvdmVyRmlsZScpLnZhbHVlID0gJyc7CiAgICAg',
    'ICAgJCgnY292ZXJGaWxlJykuY2xpY2soKTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5k',
    'Q2hpbGQoY292QnRuKTsKCiAgICAgIHZhciBlZEJ0biA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQo',
    'J2J1dHRvbicpOwogICAgICBlZEJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICBlZEJ0bi50ZXh0',
    'Q29udGVudCA9ICfinI4nOwogICAgICBlZEJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1',
    'bmN0aW9uKCl7IG9wZW5UaWxlRm9ybShpdCk7IH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxk',
    'KGVkQnRuKTsKCiAgICAgIHZhciBkZWxCdG4gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0',
    'b24nKTsKICAgICAgZGVsQnRuLmNsYXNzTmFtZSA9ICdzbSBkYW5nZXInOwogICAgICBkZWxCdG4u',
    'dGV4dENvbnRlbnQgPSAn4pyVJzsKICAgICAgZGVsQnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNr',
    'JywgZnVuY3Rpb24oKXsKICAgICAgICBpZiAoZGVsQnRuLmdldEF0dHJpYnV0ZSgnZGF0YS1hcm0n',
    'KSAhPT0gJzEnKSB7CiAgICAgICAgICBkZWxCdG4uc2V0QXR0cmlidXRlKCdkYXRhLWFybScsICcx',
    'Jyk7CiAgICAgICAgICBkZWxCdG4udGV4dENvbnRlbnQgPSAnPyc7CiAgICAgICAgICBzZXRUaW1l',
    'b3V0KGZ1bmN0aW9uKCl7IGRlbEJ0bi5yZW1vdmVBdHRyaWJ1dGUoJ2RhdGEtYXJtJyk7IGRlbEJ0',
    'bi50ZXh0Q29udGVudCA9ICfinJUnOyB9LCAzMDAwKTsKICAgICAgICAgIHJldHVybjsKICAgICAg',
    'ICB9CiAgICAgICAgYXBpKCcvYXBpL2VkaXRvci90aWxlLWRlbGV0ZScsIHsgdGFiSW5kZXg6IHNl',
    'bFRhYiwgaXRlbUlkOiBpdC5pZCB9KS50aGVuKGZ1bmN0aW9uKCl7CiAgICAgICAgICBzaG93VG9h',
    'c3QoVC5zYXZlZCk7CiAgICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjQwKTsKICAg',
    'ICAgICB9KTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5kQ2hpbGQoZGVsQnRuKTsKCiAg',
    'ICAgIHJvdy5hcHBlbmRDaGlsZChhY3Rpb25zKTsKICAgICAgbGlzdC5hcHBlbmRDaGlsZChyb3cp',
    'OwogICAgfSk7CiAgfQoKICBmdW5jdGlvbiBvcGVuVGlsZUZvcm0oaXRlbSl7CiAgICBlZGl0aW5n',
    'VGlsZUlkID0gaXRlbSA/IGl0ZW0uaWQgOiAnJzsKICAgIGVkaXRpbmdUaWxlS2luZCA9IGl0ZW0g',
    'PyAoaXRlbS5raW5kIHx8ICdwd2EnKSA6ICdwd2EnOwogICAgJCgnZlRpdGxlJykudmFsdWUgPSBp',
    'dGVtID8gKGl0ZW0udGl0bGUgfHwgJycpIDogJyc7CiAgICAkKCdmU3ViJykudmFsdWUgPSBpdGVt',
    'ID8gKGl0ZW0uc3VidGl0bGUgfHwgJycpIDogJyc7CiAgICAkKCdmVXJsJykudmFsdWUgPSBpdGVt',
    'ID8gKGl0ZW0ucHdhVXJsIHx8ICcnKSA6ICdodHRwczovLyc7CiAgICAkKCdmU2l6ZScpLnZhbHVl',
    'ID0gaXRlbSA/IChpdGVtLnRpbGVTaXplIHx8ICcxeDEnKSA6ICcxeDEnOwogICAgJCgnZklzbycp',
    'LnZhbHVlID0gKGl0ZW0gJiYgaXRlbS5wd2FJc29sYXRlZFByb2ZpbGUgPT09IGZhbHNlKSA/ICcw',
    'JyA6ICcxJzsKICAgIGNob3NlbkFjY2VudCA9IChpdGVtICYmIGl0ZW0uYWNjZW50Q29sb3IpID8g',
    'aXRlbS5hY2NlbnRDb2xvciA6ICcjMzhiZGY4JzsKICAgIHZhciBpc1B3YSA9IGVkaXRpbmdUaWxl',
    'S2luZCA9PT0gJ3B3YSc7CiAgICAkKCd1cmxGaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRl',
    'bicsICFpc1B3YSk7CiAgICAkKCdpc29GaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbics',
    'ICFpc1B3YSk7CiAgICBidWlsZFN3YXRjaGVzKCk7CiAgICAkKCd0aWxlRm9ybScpLmNsYXNzTGlz',
    'dC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgnZlRpdGxlJykuZm9jdXMoKTsKICB9CgogICQoJ2J0',
    'bkFkZFRpbGUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IG9wZW5UaWxl',
    'Rm9ybShudWxsKTsgfSk7CiAgJCgnYnRuVGlsZUNhbmNlbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsgJCgndGlsZUZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsg',
    'fSk7CiAgJCgnYnRuVGlsZVNhdmUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9u',
    'KCl7CiAgICB2YXIgdGl0bGUgPSAoJCgnZlRpdGxlJykudmFsdWUgfHwgJycpLnRyaW0oKTsKICAg',
    'IGlmICghdGl0bGUpIHJldHVybjsKICAgIHZhciBwYXlsb2FkID0gewogICAgICB0YWJJbmRleDog',
    'c2VsVGFiLAogICAgICBpdGVtSWQ6IGVkaXRpbmdUaWxlSWQsCiAgICAgIHRpdGxlOiB0aXRsZSwK',
    'ICAgICAgc3VidGl0bGU6ICgkKCdmU3ViJykudmFsdWUgfHwgJycpLnRyaW0oKSwKICAgICAgdGls',
    'ZVNpemU6ICQoJ2ZTaXplJykudmFsdWUsCiAgICAgIGFjY2VudENvbG9yOiBjaG9zZW5BY2NlbnQs',
    'CiAgICAgIHB3YVVybDogZWRpdGluZ1RpbGVLaW5kID09PSAncHdhJyA/ICgkKCdmVXJsJykudmFs',
    'dWUgfHwgJycpLnRyaW0oKSA6ICcnLAogICAgICBwd2FJc29sYXRlZFByb2ZpbGU6ICQoJ2ZJc28n',
    'KS52YWx1ZSA9PT0gJzEnCiAgICB9OwogICAgYXBpKCcvYXBpL2VkaXRvci90aWxlJywgcGF5bG9h',
    'ZCkudGhlbihmdW5jdGlvbihyKXsKICAgICAgaWYgKHIgJiYgci5vaykgewogICAgICAgICQoJ3Rp',
    'bGVGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAgICAgc2hvd1RvYXN0KFQuc2F2',
    'ZWQpOwogICAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNjApOwogICAgICB9IGVsc2Ug',
    'aWYgKHIgJiYgci5lcnJvcikgewogICAgICAgIHNob3dUb2FzdChyLmVycm9yKTsKICAgICAgfQog',
    'ICAgfSk7CiAgfSk7CgogIC8vIENhdGVnb3J5IGVkaXRvciBhY3Rpb25zCiAgJCgnYnRuQWRkQ2F0',
    'JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgY2F0Rm9ybU1vZGUg',
    'PSAnYWRkJzsKICAgICQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlID0gJyc7CiAgICAkKCdjYXRGb3Jt',
    'JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdjYXROYW1lSW5wdXQnKS5mb2N1',
    'cygpOwogIH0pOwogICQoJ2J0bkNhdFJlbmFtZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywg',
    'ZnVuY3Rpb24oKXsKICAgIHZhciBjdXIgPSAoc3RhdGUudGFicyB8fCBbXSlbc2VsVGFiXTsKICAg',
    'IGlmICghY3VyKSByZXR1cm47CiAgICBjYXRGb3JtTW9kZSA9ICdyZW5hbWUnOwogICAgJCgnY2F0',
    'TmFtZUlucHV0JykudmFsdWUgPSBjdXIubGFiZWwgfHwgJyc7CiAgICAkKCdjYXRGb3JtJykuY2xh',
    'c3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdjYXROYW1lSW5wdXQnKS5mb2N1cygpOwog',
    'IH0pOwogICQoJ2J0bkNhdENhbmNlbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9KTsKICAkKCdidG5D',
    'YXRTYXZlJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgdmFyIG5h',
    'bWUgPSAoJCgnY2F0TmFtZUlucHV0JykudmFsdWUgfHwgJycpLnRyaW0oKTsKICAgIGlmICghbmFt',
    'ZSkgcmV0dXJuOwogICAgYXBpKCcvYXBpL2VkaXRvci90YWInLCB7IG1vZGU6IGNhdEZvcm1Nb2Rl',
    'LCB0YWJJbmRleDogc2VsVGFiLCBsYWJlbDogbmFtZSB9KS50aGVuKGZ1bmN0aW9uKHIpewogICAg',
    'ICBpZiAociAmJiByLm9rKSB7CiAgICAgICAgJCgnY2F0Rm9ybScpLmNsYXNzTGlzdC5hZGQoJ2hp',
    'ZGRlbicpOwogICAgICAgIHNob3dUb2FzdChULnNhdmVkKTsKICAgICAgICBpZiAoY2F0Rm9ybU1v',
    'ZGUgPT09ICdhZGQnKSBzZWxUYWIgPSAoc3RhdGUudGFicyB8fCBbXSkubGVuZ3RoOwogICAgICAg',
    'IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNjApOwogICAgICB9CiAgICB9KTsKICB9KTsKICAk',
    'KCdidG5DYXRMZWZ0JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAg',
    'aWYgKHNlbFRhYiA8PSAwKSByZXR1cm47CiAgICBhcGkoJy9hcGkvZWRpdG9yL3RhYi1tb3ZlJywg',
    'eyBmcm9tSW5kZXg6IHNlbFRhYiwgdG9JbmRleDogc2VsVGFiIC0gMSB9KS50aGVuKGZ1bmN0aW9u',
    'KCl7CiAgICAgIHNlbFRhYiAtPSAxOyBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjQwKTsKICAg',
    'IH0pOwogIH0pOwogICQoJ2J0bkNhdFJpZ2h0JykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpewogICAgaWYgKHNlbFRhYiA+PSAoc3RhdGUudGFicyB8fCBbXSkubGVuZ3RoIC0g',
    'MSkgcmV0dXJuOwogICAgYXBpKCcvYXBpL2VkaXRvci90YWItbW92ZScsIHsgZnJvbUluZGV4OiBz',
    'ZWxUYWIsIHRvSW5kZXg6IHNlbFRhYiArIDEgfSkudGhlbihmdW5jdGlvbigpewogICAgICBzZWxU',
    'YWIgKz0gMTsgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0MCk7CiAgICB9KTsKICB9KTsKICAk',
    'KCdidG5DYXREZWwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBp',
    'ZiAoKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0aCA8PSAxKSByZXR1cm47CiAgICBpZiAoJCgnYnRu',
    'Q2F0RGVsJykuZ2V0QXR0cmlidXRlKCdkYXRhLWFybScpICE9PSAnMScpIHsKICAgICAgJCgnYnRu',
    'Q2F0RGVsJykuc2V0QXR0cmlidXRlKCdkYXRhLWFybScsICcxJyk7CiAgICAgICQoJ2J0bkNhdERl',
    'bCcpLnRleHRDb250ZW50ID0gVC5jb25maXJtRGVsOwogICAgICBzZXRUaW1lb3V0KGZ1bmN0aW9u',
    'KCl7ICQoJ2J0bkNhdERlbCcpLnJlbW92ZUF0dHJpYnV0ZSgnZGF0YS1hcm0nKTsgJCgnYnRuQ2F0',
    'RGVsJykudGV4dENvbnRlbnQgPSAnRGVsZXRlJzsgfSwgMzAwMCk7CiAgICAgIHJldHVybjsKICAg',
    'IH0KICAgICQoJ2J0bkNhdERlbCcpLnJlbW92ZUF0dHJpYnV0ZSgnZGF0YS1hcm0nKTsKICAgICQo',
    'J2J0bkNhdERlbCcpLnRleHRDb250ZW50ID0gJ0RlbGV0ZSc7CiAgICBhcGkoJy9hcGkvZWRpdG9y',
    'L3RhYi1kZWxldGUnLCB7IHRhYkluZGV4OiBzZWxUYWIgfSkudGhlbihmdW5jdGlvbigpewogICAg',
    'ICBpZiAoc2VsVGFiID4gMCkgc2VsVGFiIC09IDE7CiAgICAgIHNob3dUb2FzdChULnNhdmVkKTsK',
    'ICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI2MCk7CiAgICB9KTsKICB9KTsKCiAgLy8g',
    'SW1hZ2UgdXBsb2FkIGhlbHBlciAocmVzaXplcyBsYXJnZSBjYW1lcmEgcGhvdG9zIGNsaWVudC1z',
    'aWRlIGludG8gY3Jpc3AgSlBFRy9QTkcgPCAyTUIpCiAgZnVuY3Rpb24gdXBsb2FkSW1hZ2VGaWxl',
    'KGZpbGUsIHRhcmdldCwgZXh0cmEpewogICAgaWYgKCFmaWxlKSByZXR1cm47CiAgICB2YXIgcmVh',
    'ZGVyID0gbmV3IEZpbGVSZWFkZXIoKTsKICAgIHJlYWRlci5vbmxvYWQgPSBmdW5jdGlvbigpewog',
    'ICAgICB2YXIgaW1nID0gbmV3IEltYWdlKCk7CiAgICAgIGltZy5vbmxvYWQgPSBmdW5jdGlvbigp',
    'ewogICAgICAgIHZhciBtYXhEaW0gPSB0YXJnZXQgPT09ICd3YWxscGFwZXInID8gMTkyMCA6IDEw',
    'MjQ7CiAgICAgICAgdmFyIHcgPSBpbWcubmF0dXJhbFdpZHRoIHx8IGltZy53aWR0aCwgaCA9IGlt',
    'Zy5uYXR1cmFsSGVpZ2h0IHx8IGltZy5oZWlnaHQ7CiAgICAgICAgaWYgKHcgPiBtYXhEaW0gfHwg',
    'aCA+IG1heERpbSkgewogICAgICAgICAgdmFyIHJhdGlvID0gTWF0aC5taW4obWF4RGltIC8gdywg',
    'bWF4RGltIC8gaCk7CiAgICAgICAgICB3ID0gTWF0aC5tYXgoMSwgTWF0aC5yb3VuZCh3ICogcmF0',
    'aW8pKTsKICAgICAgICAgIGggPSBNYXRoLm1heCgxLCBNYXRoLnJvdW5kKGggKiByYXRpbykpOwog',
    'ICAgICAgIH0KICAgICAgICB2YXIgY2FudmFzID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnY2Fu',
    'dmFzJyk7CiAgICAgICAgY2FudmFzLndpZHRoID0gdzsgY2FudmFzLmhlaWdodCA9IGg7CiAgICAg',
    'ICAgdmFyIGN0eCA9IGNhbnZhcy5nZXRDb250ZXh0KCcyZCcpOwogICAgICAgIGN0eC5kcmF3SW1h',
    'Z2UoaW1nLCAwLCAwLCB3LCBoKTsKICAgICAgICB2YXIgaXNQbmcgPSBmaWxlLnR5cGUgPT09ICdp',
    'bWFnZS9wbmcnICYmIHRhcmdldCA9PT0gJ2NvdmVyJzsKICAgICAgICB2YXIgZGF0YVVybCA9IGlz',
    'UG5nID8gY2FudmFzLnRvRGF0YVVSTCgnaW1hZ2UvcG5nJykgOiBjYW52YXMudG9EYXRhVVJMKCdp',
    'bWFnZS9qcGVnJywgMC44OCk7CiAgICAgICAgdmFyIGNvbW1hID0gZGF0YVVybC5pbmRleE9mKCcs',
    'Jyk7CiAgICAgICAgdmFyIGI2NCA9IGNvbW1hID49IDAgPyBkYXRhVXJsLnNsaWNlKGNvbW1hICsg',
    'MSkgOiBkYXRhVXJsOwogICAgICAgIHZhciBwYXlsb2FkID0gT2JqZWN0LmFzc2lnbih7IHRhcmdl',
    'dDogdGFyZ2V0LCBkYXRhQmFzZTY0OiBiNjQgfSwgZXh0cmEgfHwge30pOwogICAgICAgIGFwaSgn',
    'L2FwaS91cGxvYWQnLCBwYXlsb2FkKS50aGVuKGZ1bmN0aW9uKHIpewogICAgICAgICAgaWYgKHIg',
    'JiYgci5vaykgewogICAgICAgICAgICBzaG93VG9hc3QoVC51cGxvYWRlZCk7CiAgICAgICAgICAg',
    'IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAzNTApOwogICAgICAgICAgfSBlbHNlIGlmIChyICYm',
    'IHIuZXJyb3IpIHsKICAgICAgICAgICAgc2hvd1RvYXN0KHIuZXJyb3IpOwogICAgICAgICAgfQog',
    'ICAgICAgIH0pLmNhdGNoKGZ1bmN0aW9uKCl7fSk7CiAgICAgIH07CiAgICAgIGltZy5zcmMgPSBy',
    'ZWFkZXIucmVzdWx0OwogICAgfTsKICAgIHJlYWRlci5yZWFkQXNEYXRhVVJMKGZpbGUpOwogIH0K',
    'CiAgJCgnYnRuUGlja1dhbGwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7',
    'ICQoJ3dhbGxGaWxlJykudmFsdWUgPSAnJzsgJCgnd2FsbEZpbGUnKS5jbGljaygpOyB9KTsKICAk',
    'KCd3YWxsRmlsZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NoYW5nZScsIGZ1bmN0aW9uKCl7CiAgICBp',
    'ZiAodGhpcy5maWxlcyAmJiB0aGlzLmZpbGVzWzBdKSB1cGxvYWRJbWFnZUZpbGUodGhpcy5maWxl',
    'c1swXSwgJ3dhbGxwYXBlcicsIHt9KTsKICB9KTsKICAkKCdjb3ZlckZpbGUnKS5hZGRFdmVudExp',
    'c3RlbmVyKCdjaGFuZ2UnLCBmdW5jdGlvbigpewogICAgaWYgKHRoaXMuZmlsZXMgJiYgdGhpcy5m',
    'aWxlc1swXSAmJiBjb3ZlclVwbG9hZFRhcmdldCkgewogICAgICB1cGxvYWRJbWFnZUZpbGUodGhp',
    'cy5maWxlc1swXSwgJ2NvdmVyJywgY292ZXJVcGxvYWRUYXJnZXQpOwogICAgfQogIH0pOwoKICAv',
    'LyBCb290CiAgYXBwbHlMb2NhbGUoKTsKICBhcGkoJy9hcGkvaW5mbycpLnRoZW4oZnVuY3Rpb24o',
    'aW5mbyl7CiAgICBpZiAoaW5mbyAmJiBpbmZvLmF1dGhlbnRpY2F0ZWQpIHsKICAgICAgc2hvd0Fw',
    'cCgpOwogICAgfSBlbHNlIHsKICAgICAgc2hvd0xvZ2luKCcnKTsKICAgIH0KICB9KS5jYXRjaChm',
    'dW5jdGlvbigpeyBzaG93TG9naW4oJycpOyB9KTsKfSkoKTsKPC9zY3JpcHQ+CjwvYm9keT4KPC9o',
    'dG1sPgo='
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
  Result := ComputeSha256Hex('TeleBento-Companion-v3:' + APass);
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
  Cand := ReadRequestCookie(ARequest, 'telebento_auth');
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
          if Pos('TELEBENTO-COMPANION-PROTO:6', Result) = 0 then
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
        'telebento_auth=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict')
    else
      AResponse.SetCustomHeader('Set-Cookie',
        'telebento_auth=' + AToken + '; Path=/; Max-Age=315360000; HttpOnly; SameSite=Strict');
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

  // Serve TeleBento app icons & PWA Web App Manifest for browser bookmarks and smartphone Home Screen shortcuts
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
      if not ServeBinaryAsset(FindBundledResourcePath('TeleBento.ico'), 'image/x-icon') then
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
        '{"name":"TeleBento Companion","short_name":"TeleBento","start_url":"/","display":"standalone",' +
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
  Caption := 'TeleBento Companion';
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
      ShowExternalOverlayModal(Dlg, wlaCenter, Dlg.Width, Dlg.Height)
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
