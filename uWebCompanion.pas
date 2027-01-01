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
    ccOpenUrl,
    ccMediaAction,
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
    StrVal6: string;
    StrVal7: string;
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
  EMBEDDED_COMPANION_B64: array[0..997] of string = (
    'PCFET0NUWVBFIGh0bWw+CjwhLS0gVEVMRUJFTlRPLUNPTVBBTklPTi1QUk9UTzo4IC0tPgo8aHRt',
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
    'ImFwcFZpZXciIGNsYXNzPSJ3cmFwIGhpZGRlbiI+CiAgPCEtLSBUQUIgMTogU0VORC1UTy1UViAm',
    'IEtFWUJPQVJEIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJLYiI+CiAgICA8ZGl2IGNsYXNzPSJjYXJk',
    'Ij4KICAgICAgPGgyIGlkPSJoU2VuZFVybCI+U2VuZCBVUkwgdG8gVFY8L2gyPgogICAgICA8cCBj',
    'bGFzcz0ibXV0ZWQiIGlkPSJsYmxTZW5kVXJsSGVscCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiPlBh',
    'c3RlIGFueSB3ZWJzaXRlLCBZb3VUdWJlIGxpbmssIG9yIGRpcmVjdCB2aWRlbyBzdHJlYW0gKC5t',
    'M3U4IC8gLm1wNCkgdG8gb3BlbiBpdCBmdWxsc2NyZWVuIG9uIHRoZSBUVi48L3A+CiAgICAgIDxk',
    'aXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICA8aW5wdXQgaWQ9InNlbmRVcmxJbnB1dCIgdHlwZT0i',
    'dXJsIiBhdXRvY29tcGxldGU9Im9mZiIgYXV0b2NvcnJlY3Q9Im9mZiIgYXV0b2NhcGl0YWxpemU9',
    'Im9mZiIgc3BlbGxjaGVjaz0iZmFsc2UiIHBsYWNlaG9sZGVyPSJodHRwczovL3lvdXR1YmUuY29t',
    'Ly4uLiBvciAubTN1OCAvIC5tcDQiPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZmll',
    'bGQiPgogICAgICAgIDxzZWxlY3QgaWQ9InNlbmRVcmxNb2RlIj4KICAgICAgICAgIDxvcHRpb24g',
    'dmFsdWU9ImF1dG8iIGlkPSJvcHRNb2RlQXV0byI+QXV0byAoQnJvd3NlciAvIE1QViBmb3Igdmlk',
    'ZW8gc3RyZWFtcyk8L29wdGlvbj4KICAgICAgICAgIDxvcHRpb24gdmFsdWU9InNtYXJ0dHYiIGlk',
    'PSJvcHRNb2RlU21hcnRUdiI+U21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUVik8L29wdGlvbj4K',
    'ICAgICAgICAgIDxvcHRpb24gdmFsdWU9ImJyb3dzZXIiIGlkPSJvcHRNb2RlQnJvd3NlciI+QnJv',
    'd3NlciAoUFdBIEZ1bGxzY3JlZW4pPC9vcHRpb24+CiAgICAgICAgICA8b3B0aW9uIHZhbHVlPSJt',
    'cHYiIGlkPSJvcHRNb2RlTXB2Ij5NUFYgUGxheWVyIChEaXJlY3QgLyB5dC1kbHApPC9vcHRpb24+',
    'CiAgICAgICAgPC9zZWxlY3Q+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJyb3ciPgog',
    'ICAgICAgIDxidXR0b24gaWQ9ImJ0bk9wZW5VcmxUdiIgY2xhc3M9InByaW1hcnkgZ3JvdyI+T3Bl',
    'biBvbiBUVjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNhdmVVcmxUaWxlIiBjbGFz',
    'cz0ib2siPisgVGlsZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNsZWFyVXJsIiBj',
    'bGFzcz0iZ2hvc3Qgc20iIHRpdGxlPSJDbGVhciI+4pyVPC9idXR0b24+CiAgICAgIDwvZGl2Pgog',
    'ICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaEtiVGl0bGUi',
    'PktleWJvYXJkICZhbXA7IFBhc3RlPC9oMj4KICAgICAgPHAgY2xhc3M9Im11dGVkIiBpZD0ibGJs',
    'S2JIZWxwIiBzdHlsZT0ibWFyZ2luLXRvcDowOyI+VHlwZSBvciBwYXN0ZSBwYXNzd29yZHMsIGVt',
    'YWlscywgb3IgbG9uZyBVUkxzIGZyb20geW91ciBwaG9uZSBkaXJlY3RseSBpbnRvIHRoZSBhY3Rp',
    'dmUgVFYgYXBwLjwvcD4KICAgICAgPGRpdiBjbGFzcz0iZmllbGQiPgogICAgICAgIDx0ZXh0YXJl',
    'YSBpZD0ia2JUZXh0IiByb3dzPSIzIiBhdXRvY29tcGxldGU9Im9mZiIgYXV0b2NvcnJlY3Q9Im9m',
    'ZiIgYXV0b2NhcGl0YWxpemU9Im9mZiIgc3BlbGxjaGVjaz0iZmFsc2UiIHBsYWNlaG9sZGVyPSJU',
    'eXBlIG9yIHBhc3RlIHRleHQgaGVyZS4uLiI+PC90ZXh0YXJlYT4KICAgICAgICA8aW5wdXQgaWQ9',
    'ImtiUGFzcyIgdHlwZT0icGFzc3dvcmQiIGNsYXNzPSJoaWRkZW4iIGF1dG9jb21wbGV0ZT0ib2Zm',
    'IiBwbGFjZWhvbGRlcj0iUGFzdGUgcGFzc3dvcmQgaGVyZS4uLiI+CiAgICAgIDwvZGl2PgogICAg',
    'ICA8ZGl2IGNsYXNzPSJyb3ciIHN0eWxlPSJtYXJnaW4tYm90dG9tOjEwcHg7Ij4KICAgICAgICA8',
    'YnV0dG9uIGlkPSJidG5TZW5kVGV4dCIgY2xhc3M9InByaW1hcnkgZ3JvdyI+U2VuZCB0byBUVjwv',
    'YnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNlbmRFbnRlciIgY2xhc3M9Im9rIGdyb3ci',
    'PlNlbmQgKyBFbnRlcjwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93',
    'IHdyYXAtciI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuVG9nZ2xlTWFzayIgY2xhc3M9InNtIGdo',
    'b3N0Ij5QYXNzd29yZCBNb2RlPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2xlYXJU',
    'ZXh0IiBjbGFzcz0ic20gZ2hvc3QiPkNsZWFyPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgPC9k',
    'aXY+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoUXVpY2tLZXlzIj5RdWlj',
    'ayBLZXlzPC9oMj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAgIDxidXR0b24gY2xh',
    'c3M9InNtIiBkYXRhLWtleT0iZW50ZXIiPkVudGVyPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBj',
    'bGFzcz0ic20iIGRhdGEta2V5PSJiYWNrc3BhY2UiPkJhY2tzcDwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gY2xhc3M9InNtIiBkYXRhLWtleT0iZXNjIj5Fc2M8L2J1dHRvbj4KICAgICAgICA8YnV0',
    'dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9InNwYWNlIj5TcGFjZTwvYnV0dG9uPgogICAgICA8L2Rp',
    'dj4KICAgIDwvZGl2PgogIDwvc2VjdGlvbj4KCiAgPCEtLSBUQUIgMjogUkVNT1RFICYgVE9VQ0hQ',
    'QUQgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYlJlbW90ZSIgY2xhc3M9ImhpZGRlbiI+CiAgICA8ZGl2',
    'IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoVG91Y2hwYWQiPlRvdWNocGFkPC9oMj4KICAg',
    'ICAgPGRpdiBpZD0idG91Y2hwYWQiIGNsYXNzPSJ0b3VjaHBhZCI+RHJhZyB0byBtb3ZlIGN1cnNv',
    'ciDCtyBUYXAgdG8gY2xpY2s8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0bkxDbGljayIgY2xhc3M9InNtIj5MZWZ0IENsaWNrPC9idXR0b24+CiAg',
    'ICAgICAgPGJ1dHRvbiBpZD0iYnRuUkNsaWNrIiBjbGFzcz0ic20iPlJpZ2h0IENsaWNrPC9idXR0',
    'b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2Nyb2xsVXAiIGNsYXNzPSJzbSI+U2Nyb2xsIOKW',
    'sjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNjcm9sbERuIiBjbGFzcz0ic20iPlNj',
    'cm9sbCDilrw8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNz',
    'PSJjYXJkIj4KICAgICAgPGgyIGlkPSJoRHBhZCI+VFYgUmVtb3RlPC9oMj4KICAgICAgPGRpdiBj',
    'bGFzcz0iZHBhZCI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuRHBhZEluZm8iIGNsYXNzPSJzbSIg',
    'ZGF0YS1uYXY9ImNvbnRleHRNZW51Ij5JbmZvPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBkYXRh',
    'LW5hdj0idXAiPuKWsjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkRwYWRHdWlkZSIg',
    'Y2xhc3M9InNtIiBkYXRhLW5hdj0iaXB0dkd1aWRlIj5HdWlkZTwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gZGF0YS1uYXY9ImxlZnQiPuKXhDwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9',
    'Im9rYnRuIiBkYXRhLW5hdj0iY29uZmlybSI+T0s8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGRh',
    'dGEtbmF2PSJyaWdodCI+4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuRHBhZEJh',
    'Y2siIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImJhY2siPkJhY2s8L2J1dHRvbj4KICAgICAgICA8YnV0',
    'dG9uIGRhdGEtbmF2PSJkb3duIj7ilrw8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5E',
    'cGFkTWVudSIgY2xhc3M9InNtIiBkYXRhLW5hdj0icXVpY2tQYW5lbCI+TWVudTwvYnV0dG9uPgog',
    'ICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDMiPgogICAgICAgIDxidXR0b24gY2xh',
    'c3M9InNtIiBkYXRhLW5hdj0icHJldlRhYiI+4peEIFRhYjwvYnV0dG9uPgogICAgICAgIDxidXR0',
    'b24gY2xhc3M9InNtIiBkYXRhLW5hdj0ibmV4dFRhYiI+VGFiIOKWujwvYnV0dG9uPgogICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0bkNsb3NlQXBwIiBjbGFzcz0ic20gZGFuZ2VyIiBkYXRhLW5hdj0ia2ls',
    'bEV4dGVybmFsQXBwIj5DbG9zZSBBcHA8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYg',
    'Y2xhc3M9ImdyaWQyIiBzdHlsZT0ibWFyZ2luLXRvcDo4cHg7Ij4KICAgICAgICA8YnV0dG9uIGlk',
    'PSJidG5OYXZTZXR0aW5ncyIgY2xhc3M9InNtIiBkYXRhLW5hdj0ic2V0dGluZ3MiPuKamSBTZXR0',
    'aW5nczwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk5hdlBvd2VyIiBjbGFzcz0ic20i',
    'IGRhdGEtbmF2PSJwb3dlck1lbnUiPuKPuyBQb3dlciBNZW51PC9idXR0b24+CiAgICAgIDwvZGl2',
    'PgogICAgICA8ZGl2IGlkPSJsaXZlVHZCYXIiIGNsYXNzPSJoaWRkZW4iIHN0eWxlPSJtYXJnaW4t',
    'dG9wOjEwcHg7cGFkZGluZy10b3A6MTBweDtib3JkZXItdG9wOjFweCBzb2xpZCB2YXIoLS1ib3Jk',
    'ZXIpOyI+CiAgICAgICAgPGRpdiBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJmb250LXNpemU6MTFweDtm',
    'b250LXdlaWdodDo3MDA7bGV0dGVyLXNwYWNpbmc6LjA2ZW07dGV4dC10cmFuc2Zvcm06dXBwZXJj',
    'YXNlO21hcmdpbi1ib3R0b206NnB4O2NvbG9yOnZhcigtLWFjYyk7Ij5MaXZlIFRWPC9kaXY+CiAg',
    'ICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gcHJp',
    'bWFyeSIgZGF0YS1uYXY9ImlwdHZMaXN0Ij5MaXN0PC9idXR0b24+CiAgICAgICAgICA8YnV0dG9u',
    'IGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZGaWx0ZXIiPkZpbHRlcjwvYnV0dG9uPgogICAgICAg',
    'ICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJpcHR2RmF2Ij7imIUgRmF2PC9idXR0b24+',
    'CiAgICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZQcm92aWRlciI+UHJv',
    'dmlkZXI8L2J1dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYgaWQ9',
    'InB3YU1lZGlhQmFyIiBjbGFzcz0iaGlkZGVuIiBzdHlsZT0ibWFyZ2luLXRvcDoxMHB4O3BhZGRp',
    'bmctdG9wOjEwcHg7Ym9yZGVyLXRvcDoxcHggc29saWQgdmFyKC0tYm9yZGVyKTsiPgogICAgICAg',
    'IDxkaXYgaWQ9InB3YU1lZGlhVGl0bGUiIGNsYXNzPSJtdXRlZCIgc3R5bGU9ImZvbnQtc2l6ZTox',
    'MXB4O2ZvbnQtd2VpZ2h0OjcwMDtsZXR0ZXItc3BhY2luZzouMDZlbTt0ZXh0LXRyYW5zZm9ybTp1',
    'cHBlcmNhc2U7bWFyZ2luLWJvdHRvbTo2cHg7Y29sb3I6dmFyKC0tYWNjKTsiPlBsYXllciBDb250',
    'cm9sczwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImdyaWQzIiBzdHlsZT0ibWFyZ2luLWJvdHRv',
    'bTo2cHg7Ij4KICAgICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW1lZGlhPSJzZWVrQmFj',
    'ayI+4o+uIC0xMHM8L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gY2xhc3M9InNtIHByaW1hcnki',
    'IGRhdGEtbWVkaWE9InBsYXlQYXVzZSI+4o+vIFBsYXkvUGF1c2U8L2J1dHRvbj4KICAgICAgICAg',
    'IDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW1lZGlhPSJzZWVrRm9yd2FyZCI+KzEwcyDij608L2J1',
    'dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJncmlkNCI+CiAgICAgICAg',
    'ICA8YnV0dG9uIGlkPSJidG5NZWRpYVNraXAiIGNsYXNzPSJzbSBvayIgZGF0YS1tZWRpYT0ic2tp',
    'cE5leHQiPlNraXAgSW50cm88L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gY2xhc3M9InNtIiBk',
    'YXRhLW1lZGlhPSJzdWJ0aXRsZXMiPkNDPC9idXR0b24+CiAgICAgICAgICA8YnV0dG9uIGNsYXNz',
    'PSJzbSIgZGF0YS1tZWRpYT0iZnVsbHNjcmVlbiI+4pu2IEZ1bGw8L2J1dHRvbj4KICAgICAgICAg',
    'IDxidXR0b24gY2xhc3M9InNtIiBkYXRhLW1lZGlhPSJtdXRlIj7wn5SHIE11dGU8L2J1dHRvbj4K',
    'ICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJj',
    'YXJkIj4KICAgICAgPGgyIGlkPSJoVm9sdW1lIj5BdWRpbyBWb2x1bWU8L2gyPgogICAgICA8ZGl2',
    'IGNsYXNzPSJyb3ciPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk11dGUiIGNsYXNzPSJzbSI+TXV0',
    'ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbERuIiBjbGFzcz0ic20iPuKIkjwv',
    'YnV0dG9uPgogICAgICAgIDxpbnB1dCBpZD0idm9sU2xpZGVyIiBjbGFzcz0idm9sLXJhbmdlIGdy',
    'b3ciIHR5cGU9InJhbmdlIiBtaW49IjAiIG1heD0iMTAwIiB2YWx1ZT0iNTAiPgogICAgICAgIDxi',
    'dXR0b24gaWQ9ImJ0blZvbFVwIiBjbGFzcz0ic20iPis8L2J1dHRvbj4KICAgICAgICA8c3BhbiBp',
    'ZD0idm9sTGJsIiBzdHlsZT0ibWluLXdpZHRoOjQwcHg7dGV4dC1hbGlnbjpyaWdodDtmb250LXdl',
    'aWdodDo3MDA7Zm9udC1zaXplOjEzcHg7Ij41MCU8L3NwYW4+CiAgICAgIDwvZGl2PgogICAgPC9k',
    'aXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaFBvd2VyIj5TeXN0ZW0g',
    'UG93ZXI8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJncmlkMyI+CiAgICAgICAgPGJ1dHRvbiBjbGFz',
    'cz0ic20iIGRhdGEtcG93ZXI9InN1c3BlbmQiPlNsZWVwPC9idXR0b24+CiAgICAgICAgPGJ1dHRv',
    'biBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InJlYm9vdCI+UmVib290PC9idXR0b24+CiAgICAgICAg',
    'PGJ1dHRvbiBjbGFzcz0ic20gZGFuZ2VyIiBkYXRhLXBvd2VyPSJzaHV0ZG93biI+UG93ZXIgT2Zm',
    'PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJwb3dlckNvbmZpcm0iIGNsYXNz',
    'PSJjb25maXJtLWJhciBoaWRkZW4iPgogICAgICAgIDxzcGFuIGlkPSJwb3dlckNvbmZpcm1UeHQi',
    'PkNvbmZpcm0gYWN0aW9uPzwvc3Bhbj4KICAgICAgICA8ZGl2IGNsYXNzPSJyb3ciPgogICAgICAg',
    'ICAgPGJ1dHRvbiBpZD0iYnRuUG93ZXJZZXMiIGNsYXNzPSJzbSBkYW5nZXIiPkNvbmZpcm08L2J1',
    'dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blBvd2VyTm8iIGNsYXNzPSJzbSBnaG9zdCI+',
    'Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAgPC9kaXY+CiAg',
    'PC9zZWN0aW9uPgoKICA8IS0tIFRBQiAzOiBRVUlDSyBFRElUT1IgLS0+CiAgPHNlY3Rpb24gaWQ9',
    'InRhYkVkaXRvciIgY2xhc3M9ImhpZGRlbiI+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAg',
    'PGRpdiBjbGFzcz0icm93IiBzdHlsZT0ianVzdGlmeS1jb250ZW50OnNwYWNlLWJldHdlZW47bWFy',
    'Z2luLWJvdHRvbTo4cHg7Ij4KICAgICAgICA8aDIgaWQ9ImhDYXRzIiBzdHlsZT0ibWFyZ2luOjA7',
    'Ij5DYXRlZ29yaWVzPC9oMj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5BZGRDYXQiIGNsYXNzPSJz',
    'bSBwcmltYXJ5Ij4rIENhdGVnb3J5PC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlk',
    'PSJjYXRCYXIiIGNsYXNzPSJjaGlwYmFyIj48L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93IHdy',
    'YXAtciIgc3R5bGU9Im1hcmdpbi1ib3R0b206NnB4OyI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRu',
    'Q2F0TGVmdCIgY2xhc3M9InNtIj7il4QgTW92ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9',
    'ImJ0bkNhdFJpZ2h0IiBjbGFzcz0ic20iPk1vdmUg4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRv',
    'biBpZD0iYnRuQ2F0UmVuYW1lIiBjbGFzcz0ic20iPlJlbmFtZTwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gaWQ9ImJ0bkNhdERlbCIgY2xhc3M9InNtIGRhbmdlciI+RGVsZXRlPC9idXR0b24+CiAg',
    'ICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJjYXRGb3JtIiBjbGFzcz0iaGlkZGVuIiBzdHlsZT0i',
    'bWFyZ2luLXRvcDoxMHB4OyI+CiAgICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICAgIDxp',
    'bnB1dCBpZD0iY2F0TmFtZUlucHV0IiBwbGFjZWhvbGRlcj0iQ2F0ZWdvcnkgbmFtZSI+CiAgICAg',
    'ICAgICA8YnV0dG9uIGlkPSJidG5DYXRTYXZlIiBjbGFzcz0ic20gcHJpbWFyeSI+U2F2ZTwvYnV0',
    'dG9uPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0Q2FuY2VsIiBjbGFzcz0ic20gZ2hvc3Qi',
    'PkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8L2Rpdj4KICAgIDwvZGl2PgoK',
    'ICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8ZGl2IGNsYXNzPSJyb3ciIHN0eWxlPSJqdXN0',
    'aWZ5LWNvbnRlbnQ6c3BhY2UtYmV0d2VlbjttYXJnaW4tYm90dG9tOjEwcHg7Ij4KICAgICAgICA8',
    'aDIgaWQ9ImhUaWxlcyIgc3R5bGU9Im1hcmdpbjowOyI+VGlsZXM8L2gyPgogICAgICAgIDxidXR0',
    'b24gaWQ9ImJ0bkFkZFRpbGUiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIFBXQSBUaWxlPC9idXR0b24+',
    'CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJ0aWxlRm9ybSIgY2xhc3M9ImhpZGRlbiIgc3R5',
    'bGU9ImJvcmRlcjoxcHggc29saWQgdmFyKC0tYWNjKTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGlu',
    'ZzoxMnB4O21hcmdpbi1ib3R0b206MTJweDtiYWNrZ3JvdW5kOiMwZTEyMjA7Ij4KICAgICAgICA8',
    'ZGl2IGNsYXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxUaXRsZSI+VGl0bGU8L2xhYmVsPjxpbnB1',
    'dCBpZD0iZlRpdGxlIiBtYXhsZW5ndGg9IjgwIiBwbGFjZWhvbGRlcj0iZS5nLiBZb3VUdWJlIj48',
    'L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxTdWIiPlN1YnRp',
    'dGxlPC9sYWJlbD48aW5wdXQgaWQ9ImZTdWIiIG1heGxlbmd0aD0iMTAwIiBwbGFjZWhvbGRlcj0i',
    'ZS5nLiBWaWRlbyAmIExpdmUiPjwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIiBpZD0i',
    'dXJsRmllbGQiPjxsYWJlbCBpZD0ibGJsVXJsIj5XZWIgLyBQV0EgVVJMIChodHRwOi8vIG9yIGh0',
    'dHBzOi8vKTwvbGFiZWw+PGlucHV0IGlkPSJmVXJsIiBtYXhsZW5ndGg9IjUxMiIgcGxhY2Vob2xk',
    'ZXI9Imh0dHBzOi8vLi4uIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJncmlkMiI+CiAgICAg',
    'ICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgICAgIDxsYWJlbCBpZD0ibGJsU2l6ZSI+',
    'VGlsZSBTaXplPC9sYWJlbD4KICAgICAgICAgICAgPHNlbGVjdCBpZD0iZlNpemUiPgogICAgICAg',
    'ICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MSI+MXgxPC9vcHRpb24+CiAgICAgICAgICAgICAgPG9w',
    'dGlvbiB2YWx1ZT0iMngxIj4yeDEgV2lkZTwvb3B0aW9uPgogICAgICAgICAgICAgIDxvcHRpb24g',
    'dmFsdWU9IjF4MiI+MXgyIFRhbGw8L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVl',
    'PSIyeDIiPjJ4MiBIZXJvPC9vcHRpb24+CiAgICAgICAgICAgIDwvc2VsZWN0PgogICAgICAgICAg',
    'PC9kaXY+CiAgICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCIgaWQ9Imlzb0ZpZWxkIj4KICAgICAg',
    'ICAgICAgPGxhYmVsIGlkPSJsYmxJc28iPklzb2xhdGVkIFByb2ZpbGU8L2xhYmVsPgogICAgICAg',
    'ICAgICA8c2VsZWN0IGlkPSJmSXNvIj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIxIj5Z',
    'ZXMgKERlZGljYXRlZCk8L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSIwIj5O',
    'byAoU2hhcmVkKTwvb3B0aW9uPgogICAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDwvZGl2',
    'PgogICAgICAgIDwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZpZWxkIiBpZD0idWFGaWVsZCI+',
    'CiAgICAgICAgICA8bGFiZWwgaWQ9ImxibFVhIj5Vc2VyLUFnZW50PC9sYWJlbD4KICAgICAgICAg',
    'IDxzZWxlY3QgaWQ9ImZVYVByZXNldCI+CiAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IiI+RGVm',
    'YXVsdCAoQnJvd3Nlcik8L29wdGlvbj4KICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0ic21hcnR0',
    'diI+U21hcnQgVFYgKDEwLWZvb3QgLyBZb3VUdWJlIFRWKTwvb3B0aW9uPgogICAgICAgICAgICA8',
    'b3B0aW9uIHZhbHVlPSJjaHJvbWVvcyI+Q2hyb21lT1MgRGVza3RvcDwvb3B0aW9uPgogICAgICAg',
    'ICAgICA8b3B0aW9uIHZhbHVlPSJhbmRyb2lkdHYiPkFuZHJvaWQgVFY8L29wdGlvbj4KICAgICAg',
    'ICAgICAgPG9wdGlvbiB2YWx1ZT0iX19jdXN0b21fXyI+Q3VzdG9tLi4uPC9vcHRpb24+CiAgICAg',
    'ICAgICA8L3NlbGVjdD4KICAgICAgICAgIDxpbnB1dCBpZD0iZlVhQ3VzdG9tIiBjbGFzcz0iaGlk',
    'ZGVuIiBtYXhsZW5ndGg9IjI1NiIgc3R5bGU9Im1hcmdpbi10b3A6OHB4OyIgcGxhY2Vob2xkZXI9',
    'Ik1vemlsbGEvNS4wIC4uLiI+CiAgICAgICAgPC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0iZmll',
    'bGQiIGlkPSJjdHJsRmllbGQiPgogICAgICAgICAgPGxhYmVsIGlkPSJsYmxDdHJsUHJvZiI+U2l0',
    'ZSBDb250cm9sIFByb2ZpbGU8L2xhYmVsPgogICAgICAgICAgPHNlbGVjdCBpZD0iZkN0cmxQcm9m',
    'Ij4KICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iYXV0byI+QXV0byAoRGV0ZWN0IGZyb20gVVJM',
    'KTwvb3B0aW9uPgogICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSJuZXRmbGl4Ij5OZXRmbGl4PC9v',
    'cHRpb24+CiAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9InlvdXR1YmUiPllvdVR1YmU8L29wdGlv',
    'bj4KICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0icHJpbWUiPlByaW1lIFZpZGVvPC9vcHRpb24+',
    'CiAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9ImRpc25leSI+RGlzbmV5Kzwvb3B0aW9uPgogICAg',
    'ICAgICAgICA8b3B0aW9uIHZhbHVlPSJ0d2l0Y2giPlR3aXRjaDwvb3B0aW9uPgogICAgICAgICAg',
    'ICA8b3B0aW9uIHZhbHVlPSJwbGV4Ij5QbGV4IC8gSmVsbHlmaW48L29wdGlvbj4KICAgICAgICAg',
    'ICAgPG9wdGlvbiB2YWx1ZT0iZ2VuZXJpYyI+R2VuZXJpYyBWaWRlbyBQbGF5ZXI8L29wdGlvbj4K',
    'ICAgICAgICAgIDwvc2VsZWN0PgogICAgICAgIDwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZp',
    'ZWxkIj4KICAgICAgICAgIDxsYWJlbCBpZD0ibGJsQWNjZW50Ij5BY2NlbnQgQ29sb3I8L2xhYmVs',
    'PgogICAgICAgICAgPGRpdiBpZD0iYWNjZW50U3dhdGNoZXMiIGNsYXNzPSJzd2F0Y2hlcyI+PC9k',
    'aXY+CiAgICAgICAgPC9kaXY+CiAgICAgICAgPGRpdiBjbGFzcz0icm93Ij4KICAgICAgICAgIDxi',
    'dXR0b24gaWQ9ImJ0blRpbGVTYXZlIiBjbGFzcz0icHJpbWFyeSBncm93Ij5TYXZlIFRpbGU8L2J1',
    'dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blRpbGVDYW5jZWwiIGNsYXNzPSJnaG9zdCI+',
    'Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlk',
    'PSJ0aWxlTGlzdCI+PC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAg',
    'ICAgPGgyIGlkPSJoV2FsbHBhcGVyIj5XYWxscGFwZXIgZnJvbSBQaG9uZTwvaDI+CiAgICAgIDxw',
    'IGNsYXNzPSJtdXRlZCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiIGlkPSJsYmxXYWxsSGVscCI+UGlj',
    'ayBhIHBob3RvIGZyb20geW91ciBwaG9uZSBnYWxsZXJ5IHRvIHNldCBpdCBpbW1lZGlhdGVseSBh',
    'cyB0aGUgVGVsZUJlbnRvIGJhY2tncm91bmQuPC9wPgogICAgICA8aW5wdXQgaWQ9IndhbGxGaWxl',
    'IiB0eXBlPSJmaWxlIiBhY2NlcHQ9ImltYWdlL3BuZyxpbWFnZS9qcGVnLGltYWdlL3dlYnAsaW1h',
    'Z2UvYm1wIiBjbGFzcz0iaGlkZGVuIj4KICAgICAgPGlucHV0IGlkPSJjb3ZlckZpbGUiIHR5cGU9',
    'ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5nLGltYWdlL2pwZWcsaW1hZ2Uvd2VicCxpbWFnZS9ibXAi',
    'IGNsYXNzPSJoaWRkZW4iPgogICAgICA8YnV0dG9uIGlkPSJidG5QaWNrV2FsbCIgY2xhc3M9InBy',
    'aW1hcnkiIHN0eWxlPSJ3aWR0aDoxMDAlOyI+Q2hvb3NlIFdhbGxwYXBlciBQaG90bzwvYnV0dG9u',
    'PgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgo8L21haW4+Cgo8bmF2IGlkPSJib3R0b21OYXYiIGNs',
    'YXNzPSJuYXYgaGlkZGVuIj4KICA8YnV0dG9uIGRhdGEtdGFiPSJrYiIgY2xhc3M9ImFjdGl2ZSI+',
    'PHNwYW4gY2xhc3M9ImljbyI+4oyoPC9zcGFuPjxzcGFuIGlkPSJuYXZLYiI+S2V5Ym9hcmQ8L3Nw',
    'YW4+PC9idXR0b24+CiAgPGJ1dHRvbiBkYXRhLXRhYj0icmVtb3RlIj48c3BhbiBjbGFzcz0iaWNv',
    'Ij7wn46uPC9zcGFuPjxzcGFuIGlkPSJuYXZSZW1vdGUiPlJlbW90ZTwvc3Bhbj48L2J1dHRvbj4K',
    'ICA8YnV0dG9uIGRhdGEtdGFiPSJlZGl0b3IiPjxzcGFuIGNsYXNzPSJpY28iPuKcjjwvc3Bhbj48',
    'c3BhbiBpZD0ibmF2RWRpdG9yIj5FZGl0b3I8L3NwYW4+PC9idXR0b24+CjwvbmF2PgoKPHNjcmlw',
    'dD4KKGZ1bmN0aW9uKCl7CiAgJ3VzZSBzdHJpY3QnOwogIHZhciBJMThOID0gewogICAgZW46IHsK',
    'ICAgICAgcGFzc0hlbHA6J0VudGVyIHRoZSBDb21wYW5pb24gcGFzc3dvcmQgc2hvd24gb24geW91',
    'ciBUViBzY3JlZW4uJyxwYXNzUGg6J1Bhc3N3b3JkJyxzaG93OidTaG93JyxoaWRlOidIaWRlJyxj',
    'b25uZWN0OidDb25uZWN0Jyxsb2dvdXQ6J0xvZ291dCcsCiAgICAgIGtiOidLZXlib2FyZCcscmVt',
    'b3RlOidSZW1vdGUnLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidLZXlib2FyZCAmIFBhc3RlJywK',
    'ICAgICAga2JIZWxwOidUeXBlIG9yIHBhc3RlIHBhc3N3b3JkcywgZW1haWxzLCBvciBsb25nIFVS',
    'THMgZnJvbSB5b3VyIHBob25lIGRpcmVjdGx5IGludG8gdGhlIGFjdGl2ZSBUViBhcHAuJywKICAg',
    'ICAgc2VuZDonU2VuZCB0byBUVicsc2VuZEVudGVyOidTZW5kICsgRW50ZXInLHBhc3NNb2RlOidQ',
    'YXNzd29yZCBNb2RlJyxwbGFpbk1vZGU6J1RleHQgTW9kZScsY2xlYXI6J0NsZWFyJywKICAgICAg',
    'dG91Y2hIaW50OidEcmFnIHRvIG1vdmUgY3Vyc29yIMK3IFRhcCB0byBjbGljaycsc2VudDonU2Vu',
    'dCB0byBUVicsc2F2ZWQ6J1NhdmVkJyx1cGxvYWRlZDonSW1hZ2UgdXBsb2FkZWQgdG8gVFYnLAog',
    'ICAgICB3cm9uZ1Bhc3M6J0ludmFsaWQgcGFzc3dvcmQuIENoZWNrIHRoZSBwYXNzd29yZCBvbiB5',
    'b3VyIFRWLicsdG9vTWFueTonVG9vIG1hbnkgYXR0ZW1wdHMuIFdhaXQgNjAgc2Vjb25kcy4nLAog',
    'ICAgICBjb25maXJtUG93ZXI6J0V4ZWN1dGUgc3lzdGVtIHBvd2VyIGFjdGlvbj8nLGNvbmZpcm1E',
    'ZWw6J0RlbGV0ZSBpdGVtPycsCiAgICAgIHBpY2tXYWxsOidDaG9vc2UgV2FsbHBhcGVyIFBob3Rv',
    'JyxhZGRQd2E6JysgUFdBIFRpbGUnLGFkZENhdDonKyBDYXRlZ29yeScsCiAgICAgIGNsb3NlQXBw',
    'OidDbG9zZSBBcHAnLG5hdlNldHRpbmdzOifimpkgU2V0dGluZ3MnLG5hdlBvd2VyOifij7sgUG93',
    'ZXIgTWVudScsCiAgICAgIGRwYWRJbmZvOidJbmZvJyxkcGFkR3VpZGU6J0d1aWRlJyxkcGFkQmFj',
    'azonQmFjaycsZHBhZE1lbnU6J01lbnUnLAogICAgICBzZW5kVXJsVGl0bGU6J1NlbmQgVVJMIHRv',
    'IFRWJyxzZW5kVXJsSGVscDonUGFzdGUgYW55IHdlYnNpdGUsIFlvdVR1YmUgbGluaywgb3IgZGly',
    'ZWN0IHZpZGVvIHN0cmVhbSAoLm0zdTggLyAubXA0KSB0byBvcGVuIGl0IGZ1bGxzY3JlZW4gb24g',
    'dGhlIFRWLicsCiAgICAgIG9wZW5PblR2OidPcGVuIG9uIFRWJyxzYXZlQXNUaWxlOicrIFRpbGUn',
    'LHVybE9wZW5lZDonT3BlbmluZyBvbiBUVi4uLicsaW52YWxpZFVybDonRW50ZXIgYSB2YWxpZCBo',
    'dHRwKHMpOi8vIG9yIHJ0c3A6Ly8gVVJMJywKICAgICAgbW9kZUF1dG86J0F1dG8gKEJyb3dzZXIg',
    'LyBNUFYgZm9yIHZpZGVvIHN0cmVhbXMpJyxtb2RlU21hcnRUdjonU21hcnQgVFYgMTAtZm9vdCAo',
    'WW91VHViZSBUViknLG1vZGVCcm93c2VyOidCcm93c2VyIChQV0EgRnVsbHNjcmVlbiknLG1vZGVN',
    'cHY6J01QViBQbGF5ZXIgKERpcmVjdCAvIHl0LWRscCknLAogICAgICBwbGF5ZXJDb250cm9sczon',
    'UGxheWVyIENvbnRyb2xzJyxza2lwSW50cm86J1NraXAgSW50cm8nLG5leHRWaWRlbzonTmV4dCcs',
    'dGhlYXRlck1vZGU6J1RoZWF0ZXInCiAgICB9LAogICAgaXQ6IHsKICAgICAgcGFzc0hlbHA6J0lu',
    'c2VyaXNjaSBsYSBwYXNzd29yZCBDb21wYW5pb24gbW9zdHJhdGEgc3VsbG8gc2NoZXJtbyBkZWxs',
    'YSBUVi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J01vc3RyYScsaGlkZTonTmFzY29uZGknLGNv',
    'bm5lY3Q6J0Nvbm5ldHRpJyxsb2dvdXQ6J0VzY2knLAogICAgICBrYjonVGFzdGllcmEnLHJlbW90',
    'ZTonVGVsZWNvbWFuZG8nLGVkaXRvcjonRWRpdG9yJyxrYlRpdGxlOidUYXN0aWVyYSAmIEluY29s',
    'bGEnLAogICAgICBrYkhlbHA6J1Njcml2aSBvIGluY29sbGEgcGFzc3dvcmQsIGVtYWlsIG8gVVJM',
    'IGx1bmdoaSBkYWwgdGVsZWZvbm8gZGlyZXR0YW1lbnRlIG5lbGxhIFBXQSBvIGFwcCBhdHRpdmEg',
    'c3VsbGEgVFYuJywKICAgICAgc2VuZDonSW52aWEgYWwgVFYnLHNlbmRFbnRlcjonSW52aWEgKyBJ',
    'bnZpbycscGFzc01vZGU6J01vZGFsaXTDoCBQYXNzd29yZCcscGxhaW5Nb2RlOidNb2RhbGl0w6Ag',
    'VGVzdG8nLGNsZWFyOidQdWxpc2NpJywKICAgICAgdG91Y2hIaW50OidUcmFzY2luYSBwZXIgbXVv',
    'dmVyZSBpbCBjdXJzb3JlIMK3IFRvY2NhIHBlciBjbGljY2FyZScsc2VudDonSW52aWF0byBhbCBU',
    'Vicsc2F2ZWQ6J1NhbHZhdG8nLHVwbG9hZGVkOidJbW1hZ2luZSBjYXJpY2F0YSBzdWwgVFYnLAog',
    'ICAgICB3cm9uZ1Bhc3M6J1Bhc3N3b3JkIG5vbiB2YWxpZGEuIENvbnRyb2xsYSBsYSBwYXNzd29y',
    'ZCBzdWxsbyBzY2hlcm1vIFRWLicsdG9vTWFueTonVHJvcHBpIHRlbnRhdGl2aS4gQXR0ZW5kaSA2',
    'MCBzZWNvbmRpLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonQ29uZmVybWkgYXppb25lIGRpIGFsaW1l',
    'bnRhemlvbmU/Jyxjb25maXJtRGVsOidFbGltaW5hcmUgZWxlbWVudG8/JywKICAgICAgcGlja1dh',
    'bGw6J1NjZWdsaSBTZm9uZG8gZGFsbGEgR2FsbGVyaWEnLGFkZFB3YTonKyBUaWxlIFBXQScsYWRk',
    'Q2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNsb3NlQXBwOidDaGl1ZGkgQXBwJyxuYXZTZXR0aW5n',
    'czon4pqZIEltcG9zdGF6aW9uaScsbmF2UG93ZXI6J+KPuyBNZW51IFBvd2VyJywKICAgICAgZHBh',
    'ZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGEnLGRwYWRCYWNrOidCYWNrJyxkcGFkTWVudTon',
    'TWVudScsCiAgICAgIHNlbmRVcmxUaXRsZTonSW52aWEgTGluayBhbGxhIFRWJyxzZW5kVXJsSGVs',
    'cDonSW5jb2xsYSB1biBzaXRvIHdlYiwgdW4gbGluayBZb3VUdWJlIG8gdW5vIHN0cmVhbSB2aWRl',
    'byAoLm0zdTggLyAubXA0KSBwZXIgYXByaXJsbyBhIHNjaGVybW8gaW50ZXJvIHN1bGxhIFRWLics',
    'CiAgICAgIG9wZW5PblR2OidBcHJpIHN1bGxhIFRWJyxzYXZlQXNUaWxlOicrIFRpbGUnLHVybE9w',
    'ZW5lZDonQXBlcnR1cmEgc3VsbGEgVFYuLi4nLGludmFsaWRVcmw6J0luc2VyaXNjaSB1biBVUkwg',
    'dmFsaWRvIChodHRwKHMpOi8vIG8gcnRzcDovLyknLAogICAgICBtb2RlQXV0bzonQXV0byAoQnJv',
    'd3NlciAvIE1QViBwZXIgc3RyZWFtIHZpZGVvKScsbW9kZVNtYXJ0VHY6J1NtYXJ0IFRWIDEwLWZv',
    'b3QgKFlvdVR1YmUgVFYpJyxtb2RlQnJvd3NlcjonQnJvd3NlciAoUFdBIFNjaGVybW8gSW50ZXJv',
    'KScsbW9kZU1wdjonUGxheWVyIE1QViAoRGlyZXR0byAvIHl0LWRscCknLAogICAgICBwbGF5ZXJD',
    'b250cm9sczonQ29udHJvbGxpIFBsYXllcicsc2tpcEludHJvOidTYWx0YSBJbnRybycsbmV4dFZp',
    'ZGVvOidBdmFudGknLHRoZWF0ZXJNb2RlOidUZWF0cm8nCiAgICB9LAogICAgZnI6IHsKICAgICAg',
    'cGFzc0hlbHA6J0VudHJleiBsZSBtb3QgZGUgcGFzc2UgQ29tcGFnbm9uIGFmZmljaMOpIHN1ciBs',
    'YSBUVi4nLHBhc3NQaDonTW90IGRlIHBhc3NlJyxzaG93OidBZmZpY2hlcicsaGlkZTonTWFzcXVl',
    'cicsY29ubmVjdDonQ29ubmV4aW9uJyxsb2dvdXQ6J0TDqWNvbm5leGlvbicsCiAgICAgIGtiOidD',
    'bGF2aWVyJyxyZW1vdGU6J1TDqWzDqWNvbW1hbmRlJyxlZGl0b3I6J8OJZGl0ZXVyJyxrYlRpdGxl',
    'OidDbGF2aWVyICYgQ29sbGVyJywKICAgICAga2JIZWxwOidTYWlzaXNzZXogb3UgY29sbGV6IG1v',
    'dHMgZGUgcGFzc2UsIGUtbWFpbHMgb3UgVVJMIGxvbmd1ZXMgZGlyZWN0ZW1lbnQgdmVycyBsYSBU',
    'Vi4nLAogICAgICBzZW5kOidFbnZveWVyJyxzZW5kRW50ZXI6J0Vudm95ZXIgKyBFbnRyw6llJyxw',
    'YXNzTW9kZTonTW9kZSBNb3QgZGUgcGFzc2UnLHBsYWluTW9kZTonTW9kZSBUZXh0ZScsY2xlYXI6',
    'J0VmZmFjZXInLAogICAgICB0b3VjaEhpbnQ6J0dsaXNzZXIgcG91ciBkw6lwbGFjZXIgwrcgVG91',
    'Y2hlciBwb3VyIGNsaXF1ZXInLHNlbnQ6J0Vudm95w6kgw6AgbGEgVFYnLHNhdmVkOidFbnJlZ2lz',
    'dHLDqScsdXBsb2FkZWQ6J0ltYWdlIGVudm95w6llJywKICAgICAgd3JvbmdQYXNzOidNb3QgZGUg',
    'cGFzc2UgaW52YWxpZGUuJyx0b29NYW55OidUcm9wIGRlIHRlbnRhdGl2ZXMuIFBhdGllbnRleiA2',
    'MHMuJywKICAgICAgY29uZmlybVBvd2VyOidDb25maXJtZXIgYWN0aW9uIGFsaW1lbnRhdGlvbiA/',
    'Jyxjb25maXJtRGVsOidTdXBwcmltZXIgPycsCiAgICAgIHBpY2tXYWxsOidDaG9pc2lyIHVuIGZv',
    'bmQnLGFkZFB3YTonKyBUdWlsZSBQV0EnLGFkZENhdDonKyBDYXTDqWdvcmllJywKICAgICAgY2xv',
    'c2VBcHA6J0Zlcm1lciBBcHAnLG5hdlNldHRpbmdzOifimpkgUGFyYW3DqHRyZXMnLG5hdlBvd2Vy',
    'Oifij7sgTWVudSBBbGltLicsCiAgICAgIGRwYWRJbmZvOidJbmZvJyxkcGFkR3VpZGU6J0d1aWRl',
    'JyxkcGFkQmFjazonUmV0b3VyJyxkcGFkTWVudTonTWVudScsCiAgICAgIHNlbmRVcmxUaXRsZTon',
    'RW52b3llciB1biBsaWVuIMOgIGxhIFRWJyxzZW5kVXJsSGVscDonQ29sbGV6IHVuIHNpdGUgd2Vi',
    'LCB1biBsaWVuIFlvdVR1YmUgb3UgdW4gZmx1eCB2aWTDqW8gKC5tM3U4IC8gLm1wNCkgcG91ciBs',
    'XCdvdXZyaXIgZW4gcGxlaW4gw6ljcmFuIHN1ciBsYSBUVi4nLAogICAgICBvcGVuT25UdjonT3V2',
    'cmlyIHN1ciBsYSBUVicsc2F2ZUFzVGlsZTonKyBUdWlsZScsdXJsT3BlbmVkOidPdXZlcnR1cmUg',
    'c3VyIGxhIFRWLi4uJyxpbnZhbGlkVXJsOidFbnRyZXogdW5lIFVSTCB2YWxpZGUgKGh0dHAocyk6',
    'Ly8gb3UgcnRzcDovLyknLAogICAgICBtb2RlQXV0bzonQXV0byAoTmF2aWdhdGV1ciAvIE1QViBw',
    'b3VyIGZsdXggdmlkw6lvKScsbW9kZVNtYXJ0VHY6J1NtYXJ0IFRWIDEwLWZvb3QgKFlvdVR1YmUg',
    'VFYpJyxtb2RlQnJvd3NlcjonTmF2aWdhdGV1ciAoUFdBIFBsZWluIMOpY3JhbiknLG1vZGVNcHY6',
    'J0xlY3RldXIgTVBWIChEaXJlY3QgLyB5dC1kbHApJywKICAgICAgcGxheWVyQ29udHJvbHM6J0Nv',
    'bnRyw7RsZXMgTGVjdGV1cicsc2tpcEludHJvOidQYXNzZXIgSW50cm8nLG5leHRWaWRlbzonU3Vp',
    'dmFudCcsdGhlYXRlck1vZGU6J1Row6nDonRyZScKICAgIH0sCiAgICBkZTogewogICAgICBwYXNz',
    'SGVscDonR2ViZW4gU2llIGRhcyBhdWYgZGVtIFRWLUJpbGRzY2hpcm0gYW5nZXplaWd0ZSBDb21w',
    'YW5pb24tUGFzc3dvcnQgZWluLicscGFzc1BoOidQYXNzd29ydCcsc2hvdzonWmVpZ2VuJyxoaWRl',
    'OidWZXJiZXJnZW4nLGNvbm5lY3Q6J1ZlcmJpbmRlbicsbG9nb3V0OidBYm1lbGRlbicsCiAgICAg',
    'IGtiOidUYXN0YXR1cicscmVtb3RlOidGZXJuYmVkaWVudW5nJyxlZGl0b3I6J0VkaXRvcicsa2JU',
    'aXRsZTonVGFzdGF0dXIgJiBFaW5mw7xnZW4nLAogICAgICBrYkhlbHA6J1Bhc3N3w7ZydGVyLCBF',
    'LU1haWxzIG9kZXIgbGFuZ2UgVVJMcyB2b20gU21hcnRwaG9uZSBkaXJla3QgYW4gZGllIGFrdGl2',
    'ZSBUVi1BcHAgc2VuZGVuLicsCiAgICAgIHNlbmQ6J0FuIFRWIHNlbmRlbicsc2VuZEVudGVyOidT',
    'ZW5kZW4gKyBFbnRlcicscGFzc01vZGU6J1Bhc3N3b3J0bW9kdXMnLHBsYWluTW9kZTonVGV4dG1v',
    'ZHVzJyxjbGVhcjonTGVlcmVuJywKICAgICAgdG91Y2hIaW50OidaaWVoZW4gZsO8ciBNYXVzemVp',
    'Z2VyIMK3IFRpcHBlbiBmw7xyIEtsaWNrJyxzZW50OidBbiBUViBnZXNlbmRldCcsc2F2ZWQ6J0dl',
    'c3BlaWNoZXJ0Jyx1cGxvYWRlZDonQmlsZCBob2NoZ2VsYWRlbicsCiAgICAgIHdyb25nUGFzczon',
    'VW5nw7xsdGlnZXMgUGFzc3dvcnQuJyx0b29NYW55OidadSB2aWVsZSBWZXJzdWNoZS4gNjBzIHdh',
    'cnRlbi4nLAogICAgICBjb25maXJtUG93ZXI6J0VuZXJnaWVha3Rpb24gYmVzdMOkdGlnZW4/Jyxj',
    'b25maXJtRGVsOidMw7ZzY2hlbj8nLAogICAgICBwaWNrV2FsbDonSGludGVyZ3J1bmQgd8OkaGxl',
    'bicsYWRkUHdhOicrIFBXQS1LYWNoZWwnLGFkZENhdDonKyBLYXRlZ29yaWUnLAogICAgICBjbG9z',
    'ZUFwcDonQXBwIHNjaGxpZcOfZW4nLG5hdlNldHRpbmdzOifimpkgRWluc3RlbGx1bmdlbicsbmF2',
    'UG93ZXI6J+KPuyBQb3dlci1NZW7DvCcsCiAgICAgIGRwYWRJbmZvOidJbmZvJyxkcGFkR3VpZGU6',
    'J0d1aWRlJyxkcGFkQmFjazonWnVyw7xjaycsZHBhZE1lbnU6J01lbsO8JywKICAgICAgc2VuZFVy',
    'bFRpdGxlOidVUkwgYW4gVFYgc2VuZGVuJyxzZW5kVXJsSGVscDonV2Vic2l0ZSwgWW91VHViZS1M',
    'aW5rIG9kZXIgVmlkZW9zdHJlYW0gKC5tM3U4IC8gLm1wNCkgZWluZsO8Z2VuLCB1bSBpaG4gaW0g',
    'Vm9sbGJpbGQgYXVmIGRlbSBUViB6dSDDtmZmbmVuLicsCiAgICAgIG9wZW5PblR2OidBdWYgVFYg',
    'w7ZmZm5lbicsc2F2ZUFzVGlsZTonKyBLYWNoZWwnLHVybE9wZW5lZDonV2lyZCBhdWYgVFYgZ2XD',
    'tmZmbmV0Li4uJyxpbnZhbGlkVXJsOidHw7xsdGlnZSBodHRwKHMpOi8vLSBvZGVyIHJ0c3A6Ly8t',
    'VVJMIGVpbmdlYmVuJywKICAgICAgbW9kZUF1dG86J0F1dG8gKEJyb3dzZXIgLyBNUFYgZsO8ciBW',
    'aWRlb3N0cmVhbXMpJyxtb2RlU21hcnRUdjonU21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUVikn',
    'LG1vZGVCcm93c2VyOidCcm93c2VyIChQV0EgVm9sbGJpbGQpJyxtb2RlTXB2OidNUFYtUGxheWVy',
    'IChEaXJla3QgLyB5dC1kbHApJywKICAgICAgcGxheWVyQ29udHJvbHM6J1BsYXllci1TdGV1ZXJ1',
    'bmcnLHNraXBJbnRybzonSW50cm8gw7xiZXJzcHIuJyxuZXh0VmlkZW86J1dlaXRlcicsdGhlYXRl',
    'ck1vZGU6J0tpbm8nCiAgICB9LAogICAgZXM6IHsKICAgICAgcGFzc0hlbHA6J0ludHJvZHVjZSBs',
    'YSBjb250cmFzZcOxYSBDb21wYW5pb24gbW9zdHJhZGEgZW4gbGEgVFYuJyxwYXNzUGg6J0NvbnRy',
    'YXNlw7FhJyxzaG93OidWZXInLGhpZGU6J09jdWx0YXInLGNvbm5lY3Q6J0NvbmVjdGFyJyxsb2dv',
    'dXQ6J1NhbGlyJywKICAgICAga2I6J1RlY2xhZG8nLHJlbW90ZTonTWFuZG8nLGVkaXRvcjonRWRp',
    'dG9yJyxrYlRpdGxlOidUZWNsYWRvIHkgUGVnYXInLAogICAgICBrYkhlbHA6J0VzY3JpYmUgbyBw',
    'ZWdhIGNvbnRyYXNlw7FhcywgY29ycmVvcyBvIFVSTHMgbGFyZ2FzIGRpcmVjdGFtZW50ZSBlbiBs',
    'YSBhcHAgYWN0aXZhIGRlIGxhIFRWLicsCiAgICAgIHNlbmQ6J0VudmlhciBhIFRWJyxzZW5kRW50',
    'ZXI6J0VudmlhciArIEVudGVyJyxwYXNzTW9kZTonTW9kbyBDb250cmFzZcOxYScscGxhaW5Nb2Rl',
    'OidNb2RvIFRleHRvJyxjbGVhcjonQm9ycmFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RyYSBw',
    'YXJhIG1vdmVyIMK3IFRvY2EgcGFyYSBjbGljJyxzZW50OidFbnZpYWRvIGEgbGEgVFYnLHNhdmVk',
    'OidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbiBzdWJpZGEnLAogICAgICB3cm9uZ1Bhc3M6J0Nv',
    'bnRyYXNlw7FhIGluY29ycmVjdGEuJyx0b29NYW55OidEZW1hc2lhZG9zIGludGVudG9zLiBFc3Bl',
    'cmEgNjBzLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonwr9Db25maXJtYXIgYWNjacOzbiBkZSBlbmVy',
    'Z8OtYT8nLGNvbmZpcm1EZWw6J8K/RWxpbWluYXI/JywKICAgICAgcGlja1dhbGw6J0VsZWdpciBm',
    'b25kbycsYWRkUHdhOicrIFRpbGUgUFdBJyxhZGRDYXQ6JysgQ2F0ZWdvcsOtYScsCiAgICAgIGNs',
    'b3NlQXBwOidDZXJyYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIEFqdXN0ZXMnLG5hdlBvd2VyOifi',
    'j7sgTWVuw7ogRW5lcmfDrWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdcOt',
    'YScsZHBhZEJhY2s6J0F0csOhcycsZHBhZE1lbnU6J01lbsO6JywKICAgICAgc2VuZFVybFRpdGxl',
    'OidFbnZpYXIgVVJMIGEgbGEgVFYnLHNlbmRVcmxIZWxwOidQZWdhIHVuYSB3ZWIsIGVubGFjZSBk',
    'ZSBZb3VUdWJlIG8gc3RyZWFtIGRlIHbDrWRlbyAoLm0zdTggLyAubXA0KSBwYXJhIGFicmlybG8g',
    'YSBwYW50YWxsYSBjb21wbGV0YSBlbiBsYSBUVi4nLAogICAgICBvcGVuT25UdjonQWJyaXIgZW4g',
    'VFYnLHNhdmVBc1RpbGU6JysgVGlsZScsdXJsT3BlbmVkOidBYnJpZW5kbyBlbiBsYSBUVi4uLics',
    'aW52YWxpZFVybDonSW50cm9kdWNlIHVuYSBVUkwgdsOhbGlkYSAoaHR0cChzKTovLyBvIHJ0c3A6',
    'Ly8pJywKICAgICAgbW9kZUF1dG86J0F1dG8gKE5hdmVnYWRvciAvIE1QViBwYXJhIHbDrWRlbykn',
    'LG1vZGVTbWFydFR2OidTbWFydCBUViAxMC1mb290IChZb3VUdWJlIFRWKScsbW9kZUJyb3dzZXI6',
    'J05hdmVnYWRvciAoUFdBIFBhbnRhbGxhIGNvbXBsZXRhKScsbW9kZU1wdjonUmVwcm9kdWN0b3Ig',
    'TVBWIChEaXJlY3RvIC8geXQtZGxwKScsCiAgICAgIHBsYXllckNvbnRyb2xzOidDb250cm9sZXMg',
    'UGxheWVyJyxza2lwSW50cm86J1NhbHRhciBJbnRybycsbmV4dFZpZGVvOidTaWd1aWVudGUnLHRo',
    'ZWF0ZXJNb2RlOidDaW5lJwogICAgfSwKICAgIHB0OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1',
    'emEgYSBwYWxhdnJhLXBhc3NlIENvbXBhbmlvbiBleGliaWRhIG5hIFRWLicscGFzc1BoOidQYWxh',
    'dnJhLXBhc3NlJyxzaG93OidNb3N0cmFyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidMaWdhcics',
    'bG9nb3V0OidTYWlyJywKICAgICAga2I6J1RlY2xhZG8nLHJlbW90ZTonQ29tYW5kbycsZWRpdG9y',
    'OidFZGl0b3InLGtiVGl0bGU6J1RlY2xhZG8gZSBDb2xhcicsCiAgICAgIGtiSGVscDonRXNjcmV2',
    'YSBvdSBjb2xlIHBhbGF2cmFzLXBhc3NlLCBlbWFpbHMgb3UgVVJMcyBsb25nb3MgZGlyZXRhbWVu',
    'dGUgbmEgYXBwIGF0aXZhIGRhIFRWLicsCiAgICAgIHNlbmQ6J0VudmlhciDDoCBUVicsc2VuZEVu',
    'dGVyOidFbnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gUGFsYXZyYS1wYXNzZScscGxhaW5N',
    'b2RlOidNb2RvIFRleHRvJyxjbGVhcjonTGltcGFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3Rl',
    'IHBhcmEgbW92ZXIgwrcgVG9xdWUgcGFyYSBjbGljYXInLHNlbnQ6J0VudmlhZG8gw6AgVFYnLHNh',
    'dmVkOidHdWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbSBjYXJyZWdhZGEnLAogICAgICB3cm9uZ1Bh',
    'c3M6J1BhbGF2cmEtcGFzc2UgaW52w6FsaWRhLicsdG9vTWFueTonRGVtYXNpYWRhcyB0ZW50YXRp',
    'dmFzLiBBZ3VhcmRlIDYwcy4nLAogICAgICBjb25maXJtUG93ZXI6J0NvbmZpcm1hciBhw6fDo28g',
    'ZGUgZW5lcmdpYT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFc2Nv',
    'bGhlciBmdW5kbycsYWRkUHdhOicrIEJsb2NvIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAg',
    'ICAgIGNsb3NlQXBwOidGZWNoYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIERlZmluacOnw7Vlcycs',
    'bmF2UG93ZXI6J+KPuyBNZW51IEVuZXJnaWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1',
    'aWRlOidHdWlhJyxkcGFkQmFjazonVm9sdGFyJyxkcGFkTWVudTonTWVudScsCiAgICAgIHNlbmRV',
    'cmxUaXRsZTonRW52aWFyIFVSTCBwYXJhIGEgVFYnLHNlbmRVcmxIZWxwOidDb2xlIHVtIHNpdGUs',
    'IGxpbmsgZG8gWW91VHViZSBvdSBzdHJlYW0gZGUgdsOtZGVvICgubTN1OCAvIC5tcDQpIHBhcmEg',
    'YWJyaXIgZW0gZWNyw6MgaW50ZWlybyBuYSBUVi4nLAogICAgICBvcGVuT25UdjonQWJyaXIgbmEg',
    'VFYnLHNhdmVBc1RpbGU6JysgQmxvY28nLHVybE9wZW5lZDonQSBhYnJpciBuYSBUVi4uLicsaW52',
    'YWxpZFVybDonSW50cm9kdXphIHVtIFVSTCB2w6FsaWRvIChodHRwKHMpOi8vIG91IHJ0c3A6Ly8p',
    'JywKICAgICAgbW9kZUF1dG86J0F1dG8gKE5hdmVnYWRvciAvIE1QViBwYXJhIHN0cmVhbXMpJyxt',
    'b2RlU21hcnRUdjonU21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUViknLG1vZGVCcm93c2VyOidO',
    'YXZlZ2Fkb3IgKFBXQSBFY3LDoyBpbnRlaXJvKScsbW9kZU1wdjonTGVpdG9yIE1QViAoRGlyZXRv',
    'IC8geXQtZGxwKScsCiAgICAgIHBsYXllckNvbnRyb2xzOidDb250cm9sb3MgUGxheWVyJyxza2lw',
    'SW50cm86J1NhbHRhciBJbnRybycsbmV4dFZpZGVvOidTZWd1aW50ZScsdGhlYXRlck1vZGU6J1Rl',
    'YXRybycKICAgIH0KICB9OwogIHZhciBsYW5nQ29kZSA9IChuYXZpZ2F0b3IubGFuZ3VhZ2UgfHwg',
    'J2VuJykuc2xpY2UoMCwyKS50b0xvd2VyQ2FzZSgpOwogIHZhciBUID0gSTE4TltsYW5nQ29kZV0g',
    'fHwgSTE4Ti5lbjsKICB2YXIgQUNDRU5UUyA9IFsnIzM4YmRmOCcsJyM2MGE1ZmEnLCcjYTc4YmZh',
    'JywnI2Y0NzJiNicsJyNmYjcxODUnLCcjZjU5ZTBiJywnIzIyYzU1ZScsJyMxNGI4YTYnLCcjZTUw',
    'OTE0JywnIzk0YTNiOCddOwoKICB2YXIgc3RhdGUgPSB7IHRhYnM6IFtdLCBhY3RpdmVUYWJJbmRl',
    'eDogMCwgdm9sdW1lOiA1MCwgbXV0ZWQ6IGZhbHNlLCBhY3RpdmVBcHA6ICcnIH07CiAgdmFyIHNl',
    'bFRhYiA9IDA7CiAgdmFyIHBhc3NNb2RlID0gZmFsc2U7CiAgdmFyIGxvZ2luUGFzc1Zpc2libGUg',
    'PSBmYWxzZTsKICB2YXIgcGVuZGluZ1Bvd2VyID0gJyc7CiAgdmFyIGVkaXRpbmdUaWxlSWQgPSAn',
    'JzsKICB2YXIgZWRpdGluZ1RpbGVLaW5kID0gJ3B3YSc7CiAgdmFyIGNob3NlbkFjY2VudCA9ICcj',
    'MzhiZGY4JzsKICB2YXIgY2F0Rm9ybU1vZGUgPSAnJzsKICB2YXIgY292ZXJVcGxvYWRUYXJnZXQg',
    'PSBudWxsOwogIHZhciB0b2FzdFRpbWVyID0gbnVsbDsKICB2YXIgc3RhdGVQb2xsVGltZXIgPSBu',
    'dWxsOwogIHZhciBsb2dpbkluRmxpZ2h0ID0gZmFsc2U7CgogIGZ1bmN0aW9uICQoaWQpeyByZXR1',
    'cm4gZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQoaWQpOyB9CiAgZnVuY3Rpb24gc2hvd1RvYXN0KG1z',
    'Zyl7CiAgICB2YXIgZWwgPSAkKCd0b2FzdCcpOwogICAgZWwudGV4dENvbnRlbnQgPSBtc2c7CiAg',
    'ICBlbC5jbGFzc0xpc3QuYWRkKCdzaG93Jyk7CiAgICBjbGVhclRpbWVvdXQodG9hc3RUaW1lcik7',
    'CiAgICB0b2FzdFRpbWVyID0gc2V0VGltZW91dChmdW5jdGlvbigpeyBlbC5jbGFzc0xpc3QucmVt',
    'b3ZlKCdzaG93Jyk7IH0sIDIwMDApOwogIH0KICBmdW5jdGlvbiBhcHBseUxvY2FsZSgpewogICAg',
    'JCgnbGJsUGFzc0hlbHAnKS50ZXh0Q29udGVudCA9IFQucGFzc0hlbHA7CiAgICAkKCdwYXNzSW5w',
    'dXQnKS5wbGFjZWhvbGRlciA9IFQucGFzc1BoOwogICAgJCgnYnRuU2hvd1Bhc3MnKS50ZXh0Q29u',
    'dGVudCA9IGxvZ2luUGFzc1Zpc2libGUgPyBULmhpZGUgOiBULnNob3c7CiAgICAkKCdidG5Mb2dp',
    'bicpLnRleHRDb250ZW50ID0gVC5jb25uZWN0OwogICAgJCgnYnRuTG9nb3V0JykudGV4dENvbnRl',
    'bnQgPSBULmxvZ291dDsKICAgICQoJ25hdktiJykudGV4dENvbnRlbnQgPSBULmtiOwogICAgJCgn',
    'bmF2UmVtb3RlJykudGV4dENvbnRlbnQgPSBULnJlbW90ZTsKICAgICQoJ25hdkVkaXRvcicpLnRl',
    'eHRDb250ZW50ID0gVC5lZGl0b3I7CiAgICAkKCdoS2JUaXRsZScpLnRleHRDb250ZW50ID0gVC5r',
    'YlRpdGxlOwogICAgJCgnbGJsS2JIZWxwJykudGV4dENvbnRlbnQgPSBULmtiSGVscDsKICAgICQo',
    'J2J0blNlbmRUZXh0JykudGV4dENvbnRlbnQgPSBULnNlbmQ7CiAgICAkKCdidG5TZW5kRW50ZXIn',
    'KS50ZXh0Q29udGVudCA9IFQuc2VuZEVudGVyOwogICAgJCgnYnRuVG9nZ2xlTWFzaycpLnRleHRD',
    'b250ZW50ID0gVC5wYXNzTW9kZTsKICAgICQoJ2J0bkNsZWFyVGV4dCcpLnRleHRDb250ZW50ID0g',
    'VC5jbGVhcjsKICAgICQoJ3RvdWNocGFkJykudGV4dENvbnRlbnQgPSBULnRvdWNoSGludDsKICAg',
    'ICQoJ2J0blBpY2tXYWxsJykudGV4dENvbnRlbnQgPSBULnBpY2tXYWxsOwogICAgJCgnYnRuQWRk',
    'VGlsZScpLnRleHRDb250ZW50ID0gVC5hZGRQd2E7CiAgICAkKCdidG5BZGRDYXQnKS50ZXh0Q29u',
    'dGVudCA9IFQuYWRkQ2F0OwogICAgJCgnYnRuQ2xvc2VBcHAnKS50ZXh0Q29udGVudCA9IFQuY2xv',
    'c2VBcHA7CiAgICAkKCdidG5OYXZTZXR0aW5ncycpLnRleHRDb250ZW50ID0gVC5uYXZTZXR0aW5n',
    'czsKICAgICQoJ2J0bk5hdlBvd2VyJykudGV4dENvbnRlbnQgPSBULm5hdlBvd2VyOwogICAgJCgn',
    'YnRuRHBhZEluZm8nKS50ZXh0Q29udGVudCA9IFQuZHBhZEluZm87CiAgICAkKCdidG5EcGFkR3Vp',
    'ZGUnKS50ZXh0Q29udGVudCA9IFQuZHBhZEd1aWRlOwogICAgJCgnYnRuRHBhZEJhY2snKS50ZXh0',
    'Q29udGVudCA9IFQuZHBhZEJhY2s7CiAgICAkKCdidG5EcGFkTWVudScpLnRleHRDb250ZW50ID0g',
    'VC5kcGFkTWVudTsKICAgICQoJ2hTZW5kVXJsJykudGV4dENvbnRlbnQgPSBULnNlbmRVcmxUaXRs',
    'ZTsKICAgICQoJ2xibFNlbmRVcmxIZWxwJykudGV4dENvbnRlbnQgPSBULnNlbmRVcmxIZWxwOwog',
    'ICAgJCgnYnRuT3BlblVybFR2JykudGV4dENvbnRlbnQgPSBULm9wZW5PblR2OwogICAgJCgnYnRu',
    'U2F2ZVVybFRpbGUnKS50ZXh0Q29udGVudCA9IFQuc2F2ZUFzVGlsZTsKICAgICQoJ29wdE1vZGVB',
    'dXRvJykudGV4dENvbnRlbnQgPSBULm1vZGVBdXRvOwogICAgJCgnb3B0TW9kZVNtYXJ0VHYnKS50',
    'ZXh0Q29udGVudCA9IFQubW9kZVNtYXJ0VHY7CiAgICAkKCdvcHRNb2RlQnJvd3NlcicpLnRleHRD',
    'b250ZW50ID0gVC5tb2RlQnJvd3NlcjsKICAgICQoJ29wdE1vZGVNcHYnKS50ZXh0Q29udGVudCA9',
    'IFQubW9kZU1wdjsKICB9CgogIGZ1bmN0aW9uIGFwaShwYXRoLCBib2R5KXsKICAgIHZhciBvcHRz',
    'ID0gewogICAgICBtZXRob2Q6IGJvZHkgPT09IHVuZGVmaW5lZCA/ICdHRVQnIDogJ1BPU1QnLAog',
    'ICAgICBjcmVkZW50aWFsczogJ3NhbWUtb3JpZ2luJywKICAgICAgaGVhZGVyczoge30KICAgIH07',
    'CiAgICBpZiAoYm9keSAhPT0gdW5kZWZpbmVkKSB7CiAgICAgIG9wdHMuaGVhZGVyc1snQ29udGVu',
    'dC1UeXBlJ10gPSAnYXBwbGljYXRpb24vanNvbic7CiAgICAgIG9wdHMuYm9keSA9IEpTT04uc3Ry',
    'aW5naWZ5KGJvZHkpOwogICAgfQogICAgcmV0dXJuIGZldGNoKHBhdGgsIG9wdHMpLnRoZW4oZnVu',
    'Y3Rpb24ocmVzKXsKICAgICAgcmV0dXJuIHJlcy5qc29uKCkuY2F0Y2goZnVuY3Rpb24oKXsgcmV0',
    'dXJuIHt9OyB9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICAgIGRhdGEuX3N0YXR1cyA9IHJl',
    'cy5zdGF0dXM7CiAgICAgICAgaWYgKHJlcy5zdGF0dXMgPT09IDQwMSAmJiBwYXRoICE9PSAnL2Fw',
    'aS9hdXRoJykgewogICAgICAgICAgc2hvd0xvZ2luKFQud3JvbmdQYXNzKTsKICAgICAgICAgIHRo',
    'cm93IG5ldyBFcnJvcignQVVUSCcpOwogICAgICAgIH0KICAgICAgICByZXR1cm4gZGF0YTsKICAg',
    'ICAgfSk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIHNob3dMb2dpbihlcnJNc2cpewogICAgY2xl',
    'YXJJbnRlcnZhbChzdGF0ZVBvbGxUaW1lcik7CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QuYWRk',
    'KCdoaWRkZW4nKTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAg',
    'ICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgJCgnbG9naW5WaWV3',
    'JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdwYXNzSW5wdXQnKS52YWx1ZSA9',
    'ICcnOwogICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9ICh0eXBlb2YgZXJyTXNnID09PSAn',
    'c3RyaW5nJykgPyBlcnJNc2cgOiAnJzsKICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgncGFz',
    'c0lucHV0JykuZm9jdXMoKTsgfSwgNjApOwogIH0KCiAgZnVuY3Rpb24gc2hvd0FwcCgpewogICAg',
    'JCgnbG9naW5WaWV3JykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAkKCd0b3BCYXInKS5j',
    'bGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QucmVt',
    'b3ZlKCdoaWRkZW4nKTsKICAgICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgcmVmcmVzaFN0YXRlKCk7CiAgICBjbGVhckludGVydmFsKHN0YXRlUG9sbFRpbWVy',
    'KTsKICAgIHN0YXRlUG9sbFRpbWVyID0gc2V0SW50ZXJ2YWwocmVmcmVzaFN0YXRlLCA0MDAwKTsK',
    'ICB9CgogIGZ1bmN0aW9uIHJlZnJlc2hTdGF0ZSgpewogICAgcmV0dXJuIGFwaSgnL2FwaS9zdGF0',
    'ZScsIHt9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICBpZiAoIWRhdGEgfHwgIWRhdGEub2sp',
    'IHJldHVybjsKICAgICAgc3RhdGUgPSBkYXRhOwogICAgICAkKCdzdGF0dXNEb3QnKS5jbGFzc0xp',
    'c3QucmVtb3ZlKCdvZmYnKTsKICAgICAgJCgnc3RhdHVzU3ViJykudGV4dENvbnRlbnQgPSBkYXRh',
    'LmFjdGl2ZUFwcCA/ICgnQWN0aXZlOiAnICsgZGF0YS5hY3RpdmVBcHApIDogKCdUZWxlQmVudG8g',
    'dicgKyAoZGF0YS52ZXJzaW9uIHx8ICcnKSk7CiAgICAgIGlmICgkKCdsaXZlVHZCYXInKSkgJCgn',
    'bGl2ZVR2QmFyJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgIWRhdGEubGl2ZVR2QWN0aXZl',
    'KTsKICAgICAgaWYgKCQoJ3B3YU1lZGlhQmFyJykpIHsKICAgICAgICB2YXIgcHJvZiA9ICghZGF0',
    'YS5saXZlVHZBY3RpdmUgJiYgZGF0YS5hY3RpdmVQd2FQcm9maWxlKSA/IFN0cmluZyhkYXRhLmFj',
    'dGl2ZVB3YVByb2ZpbGUpIDogJyc7CiAgICAgICAgJCgncHdhTWVkaWFCYXInKS5jbGFzc0xpc3Qu',
    'dG9nZ2xlKCdoaWRkZW4nLCAhcHJvZik7CiAgICAgICAgaWYgKHByb2YpIHsKICAgICAgICAgIHZh',
    'ciBsYmwgPSBkYXRhLmFjdGl2ZVB3YVByb2ZpbGVMYWJlbCB8fCAnJzsKICAgICAgICAgICQoJ3B3',
    'YU1lZGlhVGl0bGUnKS50ZXh0Q29udGVudCA9IFQucGxheWVyQ29udHJvbHMgKyAobGJsID8gKCcg',
    'wrcgJyArIGxibCkgOiAnJyk7CiAgICAgICAgICBpZiAocHJvZiA9PT0gJ3lvdXR1YmUnIHx8IHBy',
    'b2YgPT09ICdwbGV4JykgJCgnYnRuTWVkaWFTa2lwJykudGV4dENvbnRlbnQgPSAn4o+tICcgKyBU',
    'Lm5leHRWaWRlbzsKICAgICAgICAgIGVsc2UgaWYgKHByb2YgPT09ICd0d2l0Y2gnKSAkKCdidG5N',
    'ZWRpYVNraXAnKS50ZXh0Q29udGVudCA9ICfilq0gJyArIFQudGhlYXRlck1vZGU7CiAgICAgICAg',
    'ICBlbHNlICQoJ2J0bk1lZGlhU2tpcCcpLnRleHRDb250ZW50ID0gJ+KPrSAnICsgVC5za2lwSW50',
    'cm87CiAgICAgICAgfQogICAgICB9CiAgICAgIGlmICh0eXBlb2YgZGF0YS52b2x1bWUgPT09ICdu',
    'dW1iZXInKSB7CiAgICAgICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcoZGF0YS52b2x1',
    'bWUpOwogICAgICAgICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gZGF0YS52b2x1bWUgKyAnJSc7',
    'CiAgICAgIH0KICAgICAgJCgnYnRuTXV0ZScpLnRleHRDb250ZW50ID0gZGF0YS5tdXRlZCA/ICdV',
    'bm11dGUnIDogJ011dGUnOwogICAgICBpZiAoc2VsVGFiID49IChzdGF0ZS50YWJzIHx8IFtdKS5s',
    'ZW5ndGgpIHNlbFRhYiA9IDA7CiAgICAgIHJlbmRlckVkaXRvcigpOwogICAgfSkuY2F0Y2goZnVu',
    'Y3Rpb24oKXsKICAgICAgJCgnc3RhdHVzRG90JykuY2xhc3NMaXN0LmFkZCgnb2ZmJyk7CiAgICB9',
    'KTsKICB9CgogIGZ1bmN0aW9uIGRvTG9naW4oKXsKICAgIGlmIChsb2dpbkluRmxpZ2h0KSByZXR1',
    'cm47CiAgICB2YXIgcHdkID0gKCQoJ3Bhc3NJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAg',
    'ICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0gJyc7CiAgICBpZiAoIXB3ZCkgeyAkKCdsb2dp',
    'bkVycicpLnRleHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7IHJldHVybjsgfQogICAgbG9naW5JbkZs',
    'aWdodCA9IHRydWU7CiAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gdHJ1ZTsKICAgIGFwaSgn',
    'L2FwaS9hdXRoJywgeyBwYXNzd29yZDogcHdkIH0pLnRoZW4oZnVuY3Rpb24ocmVzKXsKICAgICAg',
    'bG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAkKCdidG5Mb2dpbicpLmRpc2FibGVkID0gZmFs',
    'c2U7CiAgICAgIGlmIChyZXMgJiYgcmVzLm9rKSB7CiAgICAgICAgc2hvd0FwcCgpOwogICAgICB9',
    'IGVsc2UgaWYgKHJlcyAmJiByZXMuX3N0YXR1cyA9PT0gNDI5KSB7CiAgICAgICAgJCgnbG9naW5F',
    'cnInKS50ZXh0Q29udGVudCA9IFQudG9vTWFueTsKICAgICAgfSBlbHNlIHsKICAgICAgICAkKCds',
    'b2dpbkVycicpLnRleHRDb250ZW50ID0gVC53cm9uZ1Bhc3M7CiAgICAgICAgJCgncGFzc0lucHV0',
    'JykuZm9jdXMoKTsKICAgICAgICAkKCdwYXNzSW5wdXQnKS5zZWxlY3QoKTsKICAgICAgfQogICAg',
    'fSkuY2F0Y2goZnVuY3Rpb24oKXsKICAgICAgbG9naW5JbkZsaWdodCA9IGZhbHNlOwogICAgICAk',
    'KCdidG5Mb2dpbicpLmRpc2FibGVkID0gZmFsc2U7CiAgICAgICQoJ2xvZ2luRXJyJykudGV4dENv',
    'bnRlbnQgPSBULndyb25nUGFzczsKICAgIH0pOwogIH0KCiAgLy8gVGFiIHN3aXRjaGVyCiAgdmFy',
    'IG5hdkJ0bnMgPSBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCcjYm90dG9tTmF2IGJ1dHRvbicp',
    'OwogIGZ1bmN0aW9uIHN3aXRjaFRhYih0YXJnZXQpewogICAgbmF2QnRucy5mb3JFYWNoKGZ1bmN0',
    'aW9uKGIpeyBiLmNsYXNzTGlzdC50b2dnbGUoJ2FjdGl2ZScsIGIuZ2V0QXR0cmlidXRlKCdkYXRh',
    'LXRhYicpID09PSB0YXJnZXQpOyB9KTsKICAgICQoJ3RhYktiJykuY2xhc3NMaXN0LnRvZ2dsZSgn',
    'aGlkZGVuJywgdGFyZ2V0ICE9PSAna2InKTsKICAgICQoJ3RhYlJlbW90ZScpLmNsYXNzTGlzdC50',
    'b2dnbGUoJ2hpZGRlbicsIHRhcmdldCAhPT0gJ3JlbW90ZScpOwogICAgJCgndGFiRWRpdG9yJyku',
    'Y2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgdGFyZ2V0ICE9PSAnZWRpdG9yJyk7CiAgICBpZiAo',
    'dGFyZ2V0ID09PSAnZWRpdG9yJykgcmVmcmVzaFN0YXRlKCk7CiAgfQogIG5hdkJ0bnMuZm9yRWFj',
    'aChmdW5jdGlvbihidG4pewogICAgYnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsgc3dpdGNoVGFiKGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtdGFiJykpOyB9KTsKICB9KTsK',
    'CiAgLy8gU2VuZCBVUkwgdG8gVFYKICBmdW5jdGlvbiBub3JtYWxpemVJbnB1dFVybChyYXcpewog',
    'ICAgdmFyIHUgPSAocmF3IHx8ICcnKS50cmltKCk7CiAgICBpZiAoIXUpIHJldHVybiAnJzsKICAg',
    'IGlmICghL14oaHR0cHM/fHJ0c3B8cnRtcHM/KTpcL1wvL2kudGVzdCh1KSkgdSA9ICdodHRwczov',
    'LycgKyB1OwogICAgcmV0dXJuIHU7CiAgfQogIGZ1bmN0aW9uIGRlcml2ZVRpdGxlRnJvbVVybCh1',
    'cmwpewogICAgdHJ5IHsKICAgICAgdmFyIGggPSBuZXcgVVJMKHVybCkuaG9zdG5hbWUucmVwbGFj',
    'ZSgvXih3d3d8bSlcLi9pLCAnJyk7CiAgICAgIGlmIChoID09PSAneW91dHViZS5jb20nIHx8IGgg',
    'PT09ICd5b3V0dS5iZScpIHJldHVybiAnWW91VHViZSc7CiAgICAgIGlmIChoID09PSAnbmV0Zmxp',
    'eC5jb20nKSByZXR1cm4gJ05ldGZsaXgnOwogICAgICBpZiAoaCA9PT0gJ3R3aXRjaC50dicpIHJl',
    'dHVybiAnVHdpdGNoJzsKICAgICAgaWYgKGggPT09ICdwcmltZXZpZGVvLmNvbScpIHJldHVybiAn',
    'UHJpbWUgVmlkZW8nOwogICAgICBpZiAoaCA9PT0gJ2Rpc25leXBsdXMuY29tJykgcmV0dXJuICdE',
    'aXNuZXkrJzsKICAgICAgaWYgKGggPT09ICdyYWlwbGF5Lml0JykgcmV0dXJuICdSYWlQbGF5JzsK',
    'ICAgICAgaWYgKGggPT09ICdvcGVuLnNwb3RpZnkuY29tJykgcmV0dXJuICdTcG90aWZ5JzsKICAg',
    'ICAgaWYgKGggPT09ICdhcHAucGxleC50dicpIHJldHVybiAnUGxleCc7CiAgICAgIHJldHVybiBo',
    'ID8gKGguY2hhckF0KDApLnRvVXBwZXJDYXNlKCkgKyBoLnNsaWNlKDEpKSA6ICdXZWIgTGluayc7',
    'CiAgICB9IGNhdGNoIChlKSB7IHJldHVybiAnV2ViIExpbmsnOyB9CiAgfQogIGZ1bmN0aW9uIHNl',
    'bmRVcmxUb1R2KCl7CiAgICB2YXIgdSA9IG5vcm1hbGl6ZUlucHV0VXJsKCQoJ3NlbmRVcmxJbnB1',
    'dCcpLnZhbHVlKTsKICAgIGlmICghdSB8fCAhL14oaHR0cHM/fHJ0c3B8cnRtcHM/KTpcL1wvW15c',
    'c10rJC9pLnRlc3QodSkpIHsKICAgICAgc2hvd1RvYXN0KFQuaW52YWxpZFVybCk7CiAgICAgIHJl',
    'dHVybjsKICAgIH0KICAgIHZhciBtb2RlID0gJCgnc2VuZFVybE1vZGUnKS52YWx1ZSB8fCAnYXV0',
    'byc7CiAgICBhcGkoJy9hcGkvc2VuZC11cmwnLCB7IHVybDogdSwgbW9kZTogbW9kZSB9KS50aGVu',
    'KGZ1bmN0aW9uKHIpewogICAgICBpZiAociAmJiByLm9rKSB7CiAgICAgICAgc2hvd1RvYXN0KFQu',
    'dXJsT3BlbmVkKTsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgNTAwKTsKICAgICAg',
    'fSBlbHNlIGlmIChyICYmIHIuZXJyb3IpIHsKICAgICAgICBzaG93VG9hc3Qoci5lcnJvcik7CiAg',
    'ICAgIH0KICAgIH0pOwogIH0KICAkKCdidG5PcGVuVXJsVHYnKS5hZGRFdmVudExpc3RlbmVyKCdj',
    'bGljaycsIHNlbmRVcmxUb1R2KTsKICAkKCdzZW5kVXJsSW5wdXQnKS5hZGRFdmVudExpc3RlbmVy',
    'KCdrZXlkb3duJywgZnVuY3Rpb24oZSl7IGlmIChlLmtleSA9PT0gJ0VudGVyJykgc2VuZFVybFRv',
    'VHYoKTsgfSk7CiAgJCgnYnRuQ2xlYXJVcmwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1',
    'bmN0aW9uKCl7ICQoJ3NlbmRVcmxJbnB1dCcpLnZhbHVlID0gJyc7ICQoJ3NlbmRVcmxJbnB1dCcp',
    'LmZvY3VzKCk7IH0pOwogICQoJ2J0blNhdmVVcmxUaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2xp',
    'Y2snLCBmdW5jdGlvbigpewogICAgdmFyIHUgPSBub3JtYWxpemVJbnB1dFVybCgkKCdzZW5kVXJs',
    'SW5wdXQnKS52YWx1ZSk7CiAgICBpZiAoIXUgfHwgIS9eaHR0cHM/OlwvXC9bXlxzXSskL2kudGVz',
    'dCh1KSkgewogICAgICBzaG93VG9hc3QoVC5pbnZhbGlkVXJsKTsKICAgICAgcmV0dXJuOwogICAg',
    'fQogICAgdmFyIG1vZGUgPSAkKCdzZW5kVXJsTW9kZScpLnZhbHVlIHx8ICdhdXRvJzsKICAgIHN3',
    'aXRjaFRhYignZWRpdG9yJyk7CiAgICBvcGVuVGlsZUZvcm0oewogICAgICBpZDogJycsCiAgICAg',
    'IGtpbmQ6ICdwd2EnLAogICAgICB0aXRsZTogZGVyaXZlVGl0bGVGcm9tVXJsKHUpLAogICAgICBz',
    'dWJ0aXRsZTogdSwKICAgICAgcHdhVXJsOiB1LAogICAgICB0aWxlU2l6ZTogJzF4MScsCiAgICAg',
    'IHB3YUlzb2xhdGVkUHJvZmlsZTogdHJ1ZSwKICAgICAgcHdhVXNlckFnZW50OiBtb2RlID09PSAn',
    'c21hcnR0dicgPyAnc21hcnR0dicgOiAnJywKICAgICAgYWNjZW50Q29sb3I6ICcjMzhiZGY4Jwog',
    'ICAgfSk7CiAgfSk7CgogIC8vIEF1dGggZXZlbnRzCiAgJCgnYnRuTG9naW4nKS5hZGRFdmVudExp',
    'c3RlbmVyKCdjbGljaycsIGRvTG9naW4pOwogICQoJ2J0blNob3dQYXNzJykuYWRkRXZlbnRMaXN0',
    'ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgbG9naW5QYXNzVmlzaWJsZSA9ICFsb2dpblBh',
    'c3NWaXNpYmxlOwogICAgJCgncGFzc0lucHV0JykudHlwZSA9IGxvZ2luUGFzc1Zpc2libGUgPyAn',
    'dGV4dCcgOiAncGFzc3dvcmQnOwogICAgJCgnYnRuU2hvd1Bhc3MnKS50ZXh0Q29udGVudCA9IGxv',
    'Z2luUGFzc1Zpc2libGUgPyBULmhpZGUgOiBULnNob3c7CiAgfSk7CiAgJCgncGFzc0lucHV0Jyku',
    'YWRkRXZlbnRMaXN0ZW5lcigna2V5ZG93bicsIGZ1bmN0aW9uKGUpeyBpZiAoZS5rZXkgPT09ICdF',
    'bnRlcicpIGRvTG9naW4oKTsgfSk7CiAgJCgnYnRuTG9nb3V0JykuYWRkRXZlbnRMaXN0ZW5lcign',
    'Y2xpY2snLCBmdW5jdGlvbigpewogICAgYXBpKCcvYXBpL2xvZ291dCcsIHt9KS5maW5hbGx5KGZ1',
    'bmN0aW9uKCl7IHNob3dMb2dpbignJyk7IH0pOwogIH0pOwoKICAvLyBLZXlib2FyZCAmIFBhc3Rl',
    'CiAgZnVuY3Rpb24gc2VuZFR5cGVkVGV4dChzZW5kRW50ZXIpewogICAgdmFyIGVsID0gcGFzc01v',
    'ZGUgPyAkKCdrYlBhc3MnKSA6ICQoJ2tiVGV4dCcpOwogICAgdmFyIHR4dCA9IGVsLnZhbHVlOwog',
    'ICAgaWYgKCF0eHQgJiYgIXNlbmRFbnRlcikgcmV0dXJuOwogICAgYXBpKCcvYXBpL3R5cGUnLCB7',
    'IHRleHQ6IHR4dCwgc2VuZEVudGVyOiAhIXNlbmRFbnRlciwgbWFza2VkOiAhIXBhc3NNb2RlIH0p',
    'LnRoZW4oZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICBlbC52YWx1',
    'ZSA9ICcnOwogICAgICAgIHNob3dUb2FzdChULnNlbnQpOwogICAgICB9CiAgICB9KTsKICB9CiAg',
    'JCgnYnRuU2VuZFRleHQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHNl',
    'bmRUeXBlZFRleHQoZmFsc2UpOyB9KTsKICAkKCdidG5TZW5kRW50ZXInKS5hZGRFdmVudExpc3Rl',
    'bmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHNlbmRUeXBlZFRleHQodHJ1ZSk7IH0pOwogICQoJ2J0',
    'bkNsZWFyVGV4dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgJCgna2JU',
    'ZXh0JykudmFsdWUgPSAnJzsgJCgna2JQYXNzJykudmFsdWUgPSAnJzsgfSk7CiAgJCgnYnRuVG9n',
    'Z2xlTWFzaycpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHBhc3NN',
    'b2RlID0gIXBhc3NNb2RlOwogICAgJCgna2JUZXh0JykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVu',
    'JywgcGFzc01vZGUpOwogICAgJCgna2JQYXNzJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywg',
    'IXBhc3NNb2RlKTsKICAgICQoJ2J0blRvZ2dsZU1hc2snKS50ZXh0Q29udGVudCA9IHBhc3NNb2Rl',
    'ID8gVC5wbGFpbk1vZGUgOiBULnBhc3NNb2RlOwogICAgKHBhc3NNb2RlID8gJCgna2JQYXNzJykg',
    'OiAkKCdrYlRleHQnKSkuZm9jdXMoKTsKICB9KTsKICBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxs',
    'KCdbZGF0YS1rZXldJykuZm9yRWFjaChmdW5jdGlvbihidG4pewogICAgYnRuLmFkZEV2ZW50TGlz',
    'dGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgICAgYXBpKCcvYXBpL3R5cGUnLCB7IHNwZWNp',
    'YWxLZXk6IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEta2V5JykgfSk7CiAgICB9KTsKICB9KTsKCiAg',
    'Ly8gUmVtb3RlICYgVG91Y2hwYWQKICBkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCdbZGF0YS1u',
    'YXZdJykuZm9yRWFjaChmdW5jdGlvbihidG4pewogICAgYnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsKICAgICAgYXBpKCcvYXBpL25hdicsIHsgYWN0aW9uOiBidG4uZ2V0',
    'QXR0cmlidXRlKCdkYXRhLW5hdicpIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgICBzZXRUaW1l',
    'b3V0KHJlZnJlc2hTdGF0ZSwgMzAwKTsKICAgICAgfSk7CiAgICB9KTsKICB9KTsKICBkb2N1bWVu',
    'dC5xdWVyeVNlbGVjdG9yQWxsKCdbZGF0YS1tZWRpYV0nKS5mb3JFYWNoKGZ1bmN0aW9uKGJ0bil7',
    'CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICBhcGko',
    'Jy9hcGkvbWVkaWEnLCB7IGFjdGlvbjogYnRuLmdldEF0dHJpYnV0ZSgnZGF0YS1tZWRpYScpIH0p',
    'OwogICAgfSk7CiAgfSk7CgogIHZhciBwYWQgPSAkKCd0b3VjaHBhZCcpOwogIHZhciB0QWN0aXZl',
    'ID0gZmFsc2UsIHRMYXN0WCA9IDAsIHRMYXN0WSA9IDAsIHRTdGFydFggPSAwLCB0U3RhcnRZID0g',
    'MCwgdFN0YXJ0VGltZSA9IDAsIHRNYXhUb3VjaGVzID0gMDsKICB2YXIgYWNjWCA9IDAsIGFjY1kg',
    'PSAwLCBtb3ZlVGltZXIgPSBudWxsOwogIGZ1bmN0aW9uIGZsdXNoTW91c2VNb3ZlKCl7CiAgICBt',
    'b3ZlVGltZXIgPSBudWxsOwogICAgdmFyIGR4ID0gTWF0aC5yb3VuZChhY2NYKSwgZHkgPSBNYXRo',
    'LnJvdW5kKGFjY1kpOwogICAgYWNjWCAtPSBkeDsgYWNjWSAtPSBkeTsKICAgIGlmIChkeCAhPT0g',
    'MCB8fCBkeSAhPT0gMCkgewogICAgICBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ21vdmUn',
    'LCBkeDogZHgsIGR5OiBkeSB9KTsKICAgIH0KICB9CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3Rv',
    'dWNoc3RhcnQnLCBmdW5jdGlvbihlKXsKICAgIGUucHJldmVudERlZmF1bHQoKTsKICAgIHRBY3Rp',
    'dmUgPSB0cnVlOwogICAgdE1heFRvdWNoZXMgPSBNYXRoLm1heCh0TWF4VG91Y2hlcywgZS50b3Vj',
    'aGVzLmxlbmd0aCk7CiAgICB2YXIgcCA9IGUudG91Y2hlc1swXTsKICAgIHRMYXN0WCA9IHRTdGFy',
    'dFggPSBwLmNsaWVudFg7CiAgICB0TGFzdFkgPSB0U3RhcnRZID0gcC5jbGllbnRZOwogICAgdFN0',
    'YXJ0VGltZSA9IERhdGUubm93KCk7CiAgfSwgeyBwYXNzaXZlOiBmYWxzZSB9KTsKICBwYWQuYWRk',
    'RXZlbnRMaXN0ZW5lcigndG91Y2htb3ZlJywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZh',
    'dWx0KCk7CiAgICBpZiAoIXRBY3RpdmUgfHwgZS50b3VjaGVzLmxlbmd0aCA9PT0gMCkgcmV0dXJu',
    'OwogICAgdmFyIHAgPSBlLnRvdWNoZXNbMF07CiAgICBhY2NYICs9IChwLmNsaWVudFggLSB0TGFz',
    'dFgpICogMS43NTsKICAgIGFjY1kgKz0gKHAuY2xpZW50WSAtIHRMYXN0WSkgKiAxLjc1OwogICAg',
    'dExhc3RYID0gcC5jbGllbnRYOyB0TGFzdFkgPSBwLmNsaWVudFk7CiAgICBpZiAoIW1vdmVUaW1l',
    'cikgbW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0sIHsgcGFz',
    'c2l2ZTogZmFsc2UgfSk7CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3RvdWNoZW5kJywgZnVuY3Rp',
    'b24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0KCk7CiAgICBpZiAoZS50b3VjaGVzLmxlbmd0aCA+',
    'IDApIHJldHVybjsKICAgIHRBY3RpdmUgPSBmYWxzZTsKICAgIHZhciBkdCA9IERhdGUubm93KCkg',
    'LSB0U3RhcnRUaW1lOwogICAgdmFyIGRpc3QgPSBNYXRoLmh5cG90KHRMYXN0WCAtIHRTdGFydFgs',
    'IHRMYXN0WSAtIHRTdGFydFkpOwogICAgaWYgKGR0IDwgMjQwICYmIGRpc3QgPCAxMCkgewogICAg',
    'ICBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9uOiB0TWF4VG91Y2hl',
    'cyA+PSAyID8gJ3JpZ2h0JyA6ICdsZWZ0JyB9KTsKICAgIH0KICAgIHRNYXhUb3VjaGVzID0gMDsK',
    'ICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIC8vIERlc2t0b3AgcG9pbnRlciBmYWxsYmFjayBm',
    'b3IgdG91Y2hwYWQKICB2YXIgbURvd24gPSBmYWxzZTsKICBwYWQuYWRkRXZlbnRMaXN0ZW5lcign',
    'bW91c2Vkb3duJywgZnVuY3Rpb24oZSl7IG1Eb3duID0gdHJ1ZTsgdExhc3RYID0gdFN0YXJ0WCA9',
    'IGUuY2xpZW50WDsgdExhc3RZID0gdFN0YXJ0WSA9IGUuY2xpZW50WTsgdFN0YXJ0VGltZSA9IERh',
    'dGUubm93KCk7IH0pOwogIHdpbmRvdy5hZGRFdmVudExpc3RlbmVyKCdtb3VzZW1vdmUnLCBmdW5j',
    'dGlvbihlKXsKICAgIGlmICghbURvd24pIHJldHVybjsKICAgIGFjY1ggKz0gKGUuY2xpZW50WCAt',
    'IHRMYXN0WCkgKiAxLjU7CiAgICBhY2NZICs9IChlLmNsaWVudFkgLSB0TGFzdFkpICogMS41Owog',
    'ICAgdExhc3RYID0gZS5jbGllbnRYOyB0TGFzdFkgPSBlLmNsaWVudFk7CiAgICBpZiAoIW1vdmVU',
    'aW1lcikgbW92ZVRpbWVyID0gc2V0VGltZW91dChmbHVzaE1vdXNlTW92ZSwgMzIpOwogIH0pOwog',
    'IHdpbmRvdy5hZGRFdmVudExpc3RlbmVyKCdtb3VzZXVwJywgZnVuY3Rpb24oKXsKICAgIGlmICgh',
    'bURvd24pIHJldHVybjsKICAgIG1Eb3duID0gZmFsc2U7CiAgICBpZiAoRGF0ZS5ub3coKSAtIHRT',
    'dGFydFRpbWUgPCAyMjAgJiYgTWF0aC5oeXBvdCh0TGFzdFggLSB0U3RhcnRYLCB0TGFzdFkgLSB0',
    'U3RhcnRZKSA8IDgpIHsKICAgICAgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGljaycs',
    'IGJ1dHRvbjogJ2xlZnQnIH0pOwogICAgfQogIH0pOwogICQoJ2J0bkxDbGljaycpLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246',
    'ICdjbGljaycsIGJ1dHRvbjogJ2xlZnQnIH0pOyB9KTsKICAkKCdidG5SQ2xpY2snKS5hZGRFdmVu',
    'dExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0aW9u',
    'OiAnY2xpY2snLCBidXR0b246ICdyaWdodCcgfSk7IH0pOwogICQoJ2J0blNjcm9sbFVwJykuYWRk',
    'RXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFj',
    'dGlvbjogJ3doZWVsJywgZGVsdGE6IDMgfSk7IH0pOwogICQoJ2J0blNjcm9sbERuJykuYWRkRXZl',
    'bnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91c2UnLCB7IGFjdGlv',
    'bjogJ3doZWVsJywgZGVsdGE6IC0zIH0pOyB9KTsKCiAgLy8gVm9sdW1lCiAgdmFyIHZvbERlYm91',
    'bmNlID0gbnVsbDsKICAkKCd2b2xTbGlkZXInKS5hZGRFdmVudExpc3RlbmVyKCdpbnB1dCcsIGZ1',
    'bmN0aW9uKCl7CiAgICB2YXIgdiA9IHBhcnNlSW50KHRoaXMudmFsdWUsIDEwKSB8fCAwOwogICAg',
    'JCgndm9sTGJsJykudGV4dENvbnRlbnQgPSB2ICsgJyUnOwogICAgY2xlYXJUaW1lb3V0KHZvbERl',
    'Ym91bmNlKTsKICAgIHZvbERlYm91bmNlID0gc2V0VGltZW91dChmdW5jdGlvbigpeyBhcGkoJy9h',
    'cGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOyB9LCA5MCk7CiAgfSk7CiAgJCgnYnRuVm9sRG4n',
    'KS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IE1hdGgu',
    'bWF4KDAsIChwYXJzZUludCgkKCd2b2xTbGlkZXInKS52YWx1ZSwgMTApIHx8IDApIC0gNSk7CiAg',
    'ICAkKCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0cmluZyh2KTsgJCgndm9sTGJsJykudGV4dENvbnRl',
    'bnQgPSB2ICsgJyUnOwogICAgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2VudDogdiB9KTsKICB9',
    'KTsKICAkKCdidG5Wb2xVcCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsK',
    'ICAgIHZhciB2ID0gTWF0aC5taW4oMTAwLCAocGFyc2VJbnQoJCgndm9sU2xpZGVyJykudmFsdWUs',
    'IDEwKSB8fCAwKSArIDUpOwogICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcodik7ICQo',
    'J3ZvbExibCcpLnRleHRDb250ZW50ID0gdiArICclJzsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7',
    'IHBlcmNlbnQ6IHYgfSk7CiAgfSk7CiAgJCgnYnRuTXV0ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHRvZ2dsZU11dGU6IHRy',
    'dWUgfSkudGhlbihmdW5jdGlvbigpeyBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjUwKTsgfSk7',
    'CiAgfSk7CgogIC8vIFBvd2VyICgyLXN0ZXAgY29uZmlybWF0aW9uKQogIGRvY3VtZW50LnF1ZXJ5',
    'U2VsZWN0b3JBbGwoJ1tkYXRhLXBvd2VyXScpLmZvckVhY2goZnVuY3Rpb24oYnRuKXsKICAgIGJ0',
    'bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgIHBlbmRpbmdQb3dl',
    'ciA9IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtcG93ZXInKTsKICAgICAgJCgncG93ZXJDb25maXJt',
    'VHh0JykudGV4dENvbnRlbnQgPSBULmNvbmZpcm1Qb3dlciArICcgKCcgKyBidG4udGV4dENvbnRl',
    'bnQgKyAnKSc7CiAgICAgICQoJ3Bvd2VyQ29uZmlybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuUG93ZXJObycpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsgcGVuZGluZ1Bvd2VyID0gJyc7ICQoJ3Bvd2VyQ29uZmlybScpLmNs',
    'YXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9KTsKICAkKCdidG5Qb3dlclllcycpLmFkZEV2ZW50TGlz',
    'dGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGlmICghcGVuZGluZ1Bvd2VyKSByZXR1cm47',
    'CiAgICB2YXIgYWN0ID0gcGVuZGluZ1Bvd2VyOwogICAgcGVuZGluZ1Bvd2VyID0gJyc7CiAgICAk',
    'KCdwb3dlckNvbmZpcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgIGFwaSgnL2FwaS9w',
    'b3dlcicsIHsgYWN0aW9uOiBhY3QgfSkudGhlbihmdW5jdGlvbigpeyBzaG93VG9hc3QoVC5zZW50',
    'KTsgfSk7CiAgfSk7CgogIC8vIFF1aWNrIEVkaXRvcgogIGZ1bmN0aW9uIGJ1aWxkU3dhdGNoZXMo',
    'KXsKICAgIHZhciBib3ggPSAkKCdhY2NlbnRTd2F0Y2hlcycpOwogICAgYm94LnRleHRDb250ZW50',
    'ID0gJyc7CiAgICBBQ0NFTlRTLmZvckVhY2goZnVuY3Rpb24oaGV4KXsKICAgICAgdmFyIGIgPSBk',
    'b2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgYi50eXBlID0gJ2J1dHRvbic7',
    'CiAgICAgIGIuY2xhc3NOYW1lID0gJ3N3JyArIChoZXgudG9Mb3dlckNhc2UoKSA9PT0gY2hvc2Vu',
    'QWNjZW50LnRvTG93ZXJDYXNlKCkgPyAnIHNlbCcgOiAnJyk7CiAgICAgIGIuc3R5bGUuYmFja2dy',
    'b3VuZCA9IGhleDsKICAgICAgYi5zZXRBdHRyaWJ1dGUoJ2FyaWEtbGFiZWwnLCBoZXgpOwogICAg',
    'ICBiLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgY2hvc2VuQWNjZW50ID0g',
    'aGV4OyBidWlsZFN3YXRjaGVzKCk7IH0pOwogICAgICBib3guYXBwZW5kQ2hpbGQoYik7CiAgICB9',
    'KTsKICB9CgogIGZ1bmN0aW9uIHJlbmRlckVkaXRvcigpewogICAgdmFyIHRhYnMgPSBzdGF0ZS50',
    'YWJzIHx8IFtdOwogICAgdmFyIGJhciA9ICQoJ2NhdEJhcicpOwogICAgYmFyLnRleHRDb250ZW50',
    'ID0gJyc7CiAgICB0YWJzLmZvckVhY2goZnVuY3Rpb24odGFiLCBpZHgpewogICAgICB2YXIgYiA9',
    'IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBiLmNsYXNzTmFtZSA9ICdj',
    'aGlwJyArIChpZHggPT09IHNlbFRhYiA/ICcgYWN0aXZlJyA6ICcnKTsKICAgICAgYi50ZXh0Q29u',
    'dGVudCA9IHRhYi5sYWJlbCB8fCAoJ1RhYiAnICsgKGlkeCArIDEpKTsKICAgICAgYi5hZGRFdmVu',
    'dExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHNlbFRhYiA9IGlkeDsgcmVuZGVyRWRpdG9y',
    'KCk7IH0pOwogICAgICBiYXIuYXBwZW5kQ2hpbGQoYik7CiAgICB9KTsKICAgICQoJ2J0bkNhdERl',
    'bCcpLmRpc2FibGVkID0gdGFicy5sZW5ndGggPD0gMTsKICAgICQoJ2J0bkNhdExlZnQnKS5kaXNh',
    'YmxlZCA9IHNlbFRhYiA8PSAwOwogICAgJCgnYnRuQ2F0UmlnaHQnKS5kaXNhYmxlZCA9IHNlbFRh',
    'YiA+PSB0YWJzLmxlbmd0aCAtIDE7CgogICAgdmFyIGxpc3QgPSAkKCd0aWxlTGlzdCcpOwogICAg',
    'bGlzdC50ZXh0Q29udGVudCA9ICcnOwogICAgdmFyIGN1clRhYiA9IHRhYnNbc2VsVGFiXTsKICAg',
    'IGlmICghY3VyVGFiKSByZXR1cm47CiAgICB2YXIgaXRlbXMgPSBjdXJUYWIuaXRlbXMgfHwgW107',
    'CiAgICBpZiAoaXRlbXMubGVuZ3RoID09PSAwKSB7CiAgICAgIHZhciBlbXB0eSA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ3AnKTsKICAgICAgZW1wdHkuY2xhc3NOYW1lID0gJ211dGVkJzsKICAg',
    'ICAgZW1wdHkudGV4dENvbnRlbnQgPSAnTm8gdGlsZXMgaW4gdGhpcyBjYXRlZ29yeSB5ZXQuJzsK',
    'ICAgICAgbGlzdC5hcHBlbmRDaGlsZChlbXB0eSk7CiAgICAgIHJldHVybjsKICAgIH0KICAgIGl0',
    'ZW1zLmZvckVhY2goZnVuY3Rpb24oaXQsIGlkeCl7CiAgICAgIHZhciByb3cgPSBkb2N1bWVudC5j',
    'cmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgcm93LmNsYXNzTmFtZSA9ICd0aWxlLWl0ZW0nOwoK',
    'ICAgICAgdmFyIHN3ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN3LmNs',
    'YXNzTmFtZSA9ICd0aWxlLXN3YXRjaCc7CiAgICAgIHN3LnN0eWxlLmJhY2tncm91bmQgPSBpdC5h',
    'Y2NlbnRDb2xvciB8fCAnIzM4YmRmOCc7CiAgICAgIHJvdy5hcHBlbmRDaGlsZChzdyk7CgogICAg',
    'ICB2YXIgbWV0YSA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBtZXRhLmNs',
    'YXNzTmFtZSA9ICd0aWxlLW1ldGEnOwogICAgICB2YXIgdGl0bGVFbCA9IGRvY3VtZW50LmNyZWF0',
    'ZUVsZW1lbnQoJ2RpdicpOwogICAgICB0aXRsZUVsLmNsYXNzTmFtZSA9ICd0aWxlLXRpdGxlJzsK',
    'ICAgICAgdGl0bGVFbC50ZXh0Q29udGVudCA9IGl0LnRpdGxlIHx8ICdBcHAnOwogICAgICB2YXIg',
    'YmRnID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnc3BhbicpOwogICAgICBiZGcuY2xhc3NOYW1l',
    'ID0gJ2JhZGdlJzsKICAgICAgYmRnLnRleHRDb250ZW50ID0gKGl0LmtpbmQgfHwgJ2FwcCcpICsg',
    'JyDCtyAnICsgKGl0LnRpbGVTaXplIHx8ICcxeDEnKTsKICAgICAgdGl0bGVFbC5hcHBlbmRDaGls',
    'ZChiZGcpOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHRpdGxlRWwpOwoKICAgICAgdmFyIHN1YkVs',
    'ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHN1YkVsLmNsYXNzTmFtZSA9',
    'ICd0aWxlLXN1Yic7CiAgICAgIHN1YkVsLnRleHRDb250ZW50ID0gaXQucHdhVXJsIHx8IGl0LnN1',
    'YnRpdGxlIHx8ICcnOwogICAgICBtZXRhLmFwcGVuZENoaWxkKHN1YkVsKTsKICAgICAgcm93LmFw',
    'cGVuZENoaWxkKG1ldGEpOwoKICAgICAgdmFyIGFjdGlvbnMgPSBkb2N1bWVudC5jcmVhdGVFbGVt',
    'ZW50KCdkaXYnKTsKICAgICAgYWN0aW9ucy5jbGFzc05hbWUgPSAncm93JzsKICAgICAgYWN0aW9u',
    'cy5zdHlsZS5nYXAgPSAnNHB4JzsKCiAgICAgIHZhciB1cEJ0biA9IGRvY3VtZW50LmNyZWF0ZUVs',
    'ZW1lbnQoJ2J1dHRvbicpOwogICAgICB1cEJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICB1cEJ0',
    'bi50ZXh0Q29udGVudCA9ICfilrInOwogICAgICB1cEJ0bi5kaXNhYmxlZCA9IGlkeCA9PT0gMDsK',
    'ICAgICAgdXBCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAg',
    'IGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1tb3ZlJywgeyB0YWJJbmRleDogc2VsVGFiLCBmcm9tSW5k',
    'ZXg6IGlkeCwgdG9JbmRleDogaWR4IC0gMSB9KS50aGVuKGZ1bmN0aW9uKCl7IHNldFRpbWVvdXQo',
    'cmVmcmVzaFN0YXRlLCAyMjApOyB9KTsKICAgICAgfSk7CiAgICAgIGFjdGlvbnMuYXBwZW5kQ2hp',
    'bGQodXBCdG4pOwoKICAgICAgdmFyIGRuQnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0',
    'dG9uJyk7CiAgICAgIGRuQnRuLmNsYXNzTmFtZSA9ICdzbSc7CiAgICAgIGRuQnRuLnRleHRDb250',
    'ZW50ID0gJ+KWvCc7CiAgICAgIGRuQnRuLmRpc2FibGVkID0gaWR4ID09PSBpdGVtcy5sZW5ndGgg',
    'LSAxOwogICAgICBkbkJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAg',
    'ICAgICAgYXBpKCcvYXBpL2VkaXRvci90aWxlLW1vdmUnLCB7IHRhYkluZGV4OiBzZWxUYWIsIGZy',
    'b21JbmRleDogaWR4LCB0b0luZGV4OiBpZHggKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGlt',
    'ZW91dChyZWZyZXNoU3RhdGUsIDIyMCk7IH0pOwogICAgICB9KTsKICAgICAgYWN0aW9ucy5hcHBl',
    'bmRDaGlsZChkbkJ0bik7CgogICAgICB2YXIgY292QnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVu',
    'dCgnYnV0dG9uJyk7CiAgICAgIGNvdkJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICBjb3ZCdG4u',
    'dGV4dENvbnRlbnQgPSAn8J+WvCc7CiAgICAgIGNvdkJ0bi5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7CiAgICAgICAgY292ZXJVcGxvYWRUYXJnZXQgPSB7IHRhYkluZGV4OiBz',
    'ZWxUYWIsIGl0ZW1JZDogaXQuaWQgfTsKICAgICAgICAkKCdjb3ZlckZpbGUnKS52YWx1ZSA9ICcn',
    'OwogICAgICAgICQoJ2NvdmVyRmlsZScpLmNsaWNrKCk7CiAgICAgIH0pOwogICAgICBhY3Rpb25z',
    'LmFwcGVuZENoaWxkKGNvdkJ0bik7CgogICAgICB2YXIgZWRCdG4gPSBkb2N1bWVudC5jcmVhdGVF',
    'bGVtZW50KCdidXR0b24nKTsKICAgICAgZWRCdG4uY2xhc3NOYW1lID0gJ3NtJzsKICAgICAgZWRC',
    'dG4udGV4dENvbnRlbnQgPSAn4pyOJzsKICAgICAgZWRCdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xp',
    'Y2snLCBmdW5jdGlvbigpeyBvcGVuVGlsZUZvcm0oaXQpOyB9KTsKICAgICAgYWN0aW9ucy5hcHBl',
    'bmRDaGlsZChlZEJ0bik7CgogICAgICB2YXIgZGVsQnRuID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVu',
    'dCgnYnV0dG9uJyk7CiAgICAgIGRlbEJ0bi5jbGFzc05hbWUgPSAnc20gZGFuZ2VyJzsKICAgICAg',
    'ZGVsQnRuLnRleHRDb250ZW50ID0gJ+KclSc7CiAgICAgIGRlbEJ0bi5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICAgICAgaWYgKGRlbEJ0bi5nZXRBdHRyaWJ1dGUoJ2Rh',
    'dGEtYXJtJykgIT09ICcxJykgewogICAgICAgICAgZGVsQnRuLnNldEF0dHJpYnV0ZSgnZGF0YS1h',
    'cm0nLCAnMScpOwogICAgICAgICAgZGVsQnRuLnRleHRDb250ZW50ID0gJz8nOwogICAgICAgICAg',
    'c2V0VGltZW91dChmdW5jdGlvbigpeyBkZWxCdG4ucmVtb3ZlQXR0cmlidXRlKCdkYXRhLWFybScp',
    'OyBkZWxCdG4udGV4dENvbnRlbnQgPSAn4pyVJzsgfSwgMzAwMCk7CiAgICAgICAgICByZXR1cm47',
    'CiAgICAgICAgfQogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1kZWxldGUnLCB7IHRhYklu',
    'ZGV4OiBzZWxUYWIsIGl0ZW1JZDogaXQuaWQgfSkudGhlbihmdW5jdGlvbigpewogICAgICAgICAg',
    'c2hvd1RvYXN0KFQuc2F2ZWQpOwogICAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0',
    'MCk7CiAgICAgICAgfSk7CiAgICAgIH0pOwogICAgICBhY3Rpb25zLmFwcGVuZENoaWxkKGRlbEJ0',
    'bik7CgogICAgICByb3cuYXBwZW5kQ2hpbGQoYWN0aW9ucyk7CiAgICAgIGxpc3QuYXBwZW5kQ2hp',
    'bGQocm93KTsKICAgIH0pOwogIH0KCiAgZnVuY3Rpb24gc3luY1VhRmllbGRWaXNpYmlsaXR5KCl7',
    'CiAgICAkKCdmVWFDdXN0b20nKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAkKCdmVWFQcmVz',
    'ZXQnKS52YWx1ZSAhPT0gJ19fY3VzdG9tX18nKTsKICB9CiAgJCgnZlVhUHJlc2V0JykuYWRkRXZl',
    'bnRMaXN0ZW5lcignY2hhbmdlJywgc3luY1VhRmllbGRWaXNpYmlsaXR5KTsKCiAgZnVuY3Rpb24g',
    'b3BlblRpbGVGb3JtKGl0ZW0pewogICAgZWRpdGluZ1RpbGVJZCA9IGl0ZW0gPyAoaXRlbS5pZCB8',
    'fCAnJykgOiAnJzsKICAgIGVkaXRpbmdUaWxlS2luZCA9IGl0ZW0gPyAoaXRlbS5raW5kIHx8ICdw',
    'd2EnKSA6ICdwd2EnOwogICAgJCgnZlRpdGxlJykudmFsdWUgPSBpdGVtID8gKGl0ZW0udGl0bGUg',
    'fHwgJycpIDogJyc7CiAgICAkKCdmU3ViJykudmFsdWUgPSBpdGVtID8gKGl0ZW0uc3VidGl0bGUg',
    'fHwgJycpIDogJyc7CiAgICAkKCdmVXJsJykudmFsdWUgPSBpdGVtID8gKGl0ZW0ucHdhVXJsIHx8',
    'ICcnKSA6ICdodHRwczovLyc7CiAgICAkKCdmU2l6ZScpLnZhbHVlID0gaXRlbSA/IChpdGVtLnRp',
    'bGVTaXplIHx8ICcxeDEnKSA6ICcxeDEnOwogICAgJCgnZklzbycpLnZhbHVlID0gKGl0ZW0gJiYg',
    'aXRlbS5wd2FJc29sYXRlZFByb2ZpbGUgPT09IGZhbHNlKSA/ICcwJyA6ICcxJzsKICAgIHZhciB1',
    'YSA9IChpdGVtICYmIGl0ZW0ucHdhVXNlckFnZW50KSA/IFN0cmluZyhpdGVtLnB3YVVzZXJBZ2Vu',
    'dCkudHJpbSgpIDogJyc7CiAgICBpZiAoIXVhIHx8IHVhID09PSAnc21hcnR0dicgfHwgdWEgPT09',
    'ICdjaHJvbWVvcycgfHwgdWEgPT09ICdhbmRyb2lkdHYnKSB7CiAgICAgICQoJ2ZVYVByZXNldCcp',
    'LnZhbHVlID0gdWE7CiAgICAgICQoJ2ZVYUN1c3RvbScpLnZhbHVlID0gJyc7CiAgICB9IGVsc2Ug',
    'ewogICAgICAkKCdmVWFQcmVzZXQnKS52YWx1ZSA9ICdfX2N1c3RvbV9fJzsKICAgICAgJCgnZlVh',
    'Q3VzdG9tJykudmFsdWUgPSB1YTsKICAgIH0KICAgIHN5bmNVYUZpZWxkVmlzaWJpbGl0eSgpOwog',
    'ICAgJCgnZkN0cmxQcm9mJykudmFsdWUgPSAoaXRlbSAmJiBpdGVtLnB3YUNvbnRyb2xQcm9maWxl',
    'KSA/IFN0cmluZyhpdGVtLnB3YUNvbnRyb2xQcm9maWxlKSA6ICdhdXRvJzsKICAgIGNob3NlbkFj',
    'Y2VudCA9IChpdGVtICYmIGl0ZW0uYWNjZW50Q29sb3IpID8gaXRlbS5hY2NlbnRDb2xvciA6ICcj',
    'MzhiZGY4JzsKICAgIHZhciBpc1B3YSA9IGVkaXRpbmdUaWxlS2luZCA9PT0gJ3B3YSc7CiAgICAk',
    'KCd1cmxGaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsICFpc1B3YSk7CiAgICAkKCdp',
    'c29GaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsICFpc1B3YSk7CiAgICAkKCd1YUZp',
    'ZWxkJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgIWlzUHdhKTsKICAgICQoJ2N0cmxGaWVs',
    'ZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRlbicsICFpc1B3YSk7CiAgICBidWlsZFN3YXRjaGVz',
    'KCk7CiAgICAkKCd0aWxlRm9ybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgn',
    'ZlRpdGxlJykuZm9jdXMoKTsKICB9CgogICQoJ2J0bkFkZFRpbGUnKS5hZGRFdmVudExpc3RlbmVy',
    'KCdjbGljaycsIGZ1bmN0aW9uKCl7IG9wZW5UaWxlRm9ybShudWxsKTsgfSk7CiAgJCgnYnRuVGls',
    'ZUNhbmNlbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgJCgndGlsZUZv',
    'cm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgnYnRuVGlsZVNhdmUnKS5hZGRF',
    'dmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgdGl0bGUgPSAoJCgnZlRp',
    'dGxlJykudmFsdWUgfHwgJycpLnRyaW0oKTsKICAgIGlmICghdGl0bGUpIHJldHVybjsKICAgIHZh',
    'ciB1YVZhbCA9ICQoJ2ZVYVByZXNldCcpLnZhbHVlID09PSAnX19jdXN0b21fXycgPyAoJCgnZlVh',
    'Q3VzdG9tJykudmFsdWUgfHwgJycpLnRyaW0oKSA6ICQoJ2ZVYVByZXNldCcpLnZhbHVlOwogICAg',
    'dmFyIHBheWxvYWQgPSB7CiAgICAgIHRhYkluZGV4OiBzZWxUYWIsCiAgICAgIGl0ZW1JZDogZWRp',
    'dGluZ1RpbGVJZCwKICAgICAgdGl0bGU6IHRpdGxlLAogICAgICBzdWJ0aXRsZTogKCQoJ2ZTdWIn',
    'KS52YWx1ZSB8fCAnJykudHJpbSgpLAogICAgICB0aWxlU2l6ZTogJCgnZlNpemUnKS52YWx1ZSwK',
    'ICAgICAgYWNjZW50Q29sb3I6IGNob3NlbkFjY2VudCwKICAgICAgcHdhVXJsOiBlZGl0aW5nVGls',
    'ZUtpbmQgPT09ICdwd2EnID8gKCQoJ2ZVcmwnKS52YWx1ZSB8fCAnJykudHJpbSgpIDogJycsCiAg',
    'ICAgIHB3YUlzb2xhdGVkUHJvZmlsZTogJCgnZklzbycpLnZhbHVlID09PSAnMScsCiAgICAgIHB3',
    'YVVzZXJBZ2VudDogZWRpdGluZ1RpbGVLaW5kID09PSAncHdhJyA/IHVhVmFsIDogJycsCiAgICAg',
    'IHB3YUNvbnRyb2xQcm9maWxlOiBlZGl0aW5nVGlsZUtpbmQgPT09ICdwd2EnID8gKCQoJ2ZDdHJs',
    'UHJvZicpLnZhbHVlIHx8ICdhdXRvJykgOiAnYXV0bycKICAgIH07CiAgICBhcGkoJy9hcGkvZWRp',
    'dG9yL3RpbGUnLCBwYXlsb2FkKS50aGVuKGZ1bmN0aW9uKHIpewogICAgICBpZiAociAmJiByLm9r',
    'KSB7CiAgICAgICAgJCgndGlsZUZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAgICAg',
    'ICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI2',
    'MCk7CiAgICAgIH0gZWxzZSBpZiAociAmJiByLmVycm9yKSB7CiAgICAgICAgc2hvd1RvYXN0KHIu',
    'ZXJyb3IpOwogICAgICB9CiAgICB9KTsKICB9KTsKCiAgLy8gQ2F0ZWdvcnkgZWRpdG9yIGFjdGlv',
    'bnMKICAkKCdidG5BZGRDYXQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7',
    'CiAgICBjYXRGb3JtTW9kZSA9ICdhZGQnOwogICAgJCgnY2F0TmFtZUlucHV0JykudmFsdWUgPSAn',
    'JzsKICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2Nh',
    'dE5hbWVJbnB1dCcpLmZvY3VzKCk7CiAgfSk7CiAgJCgnYnRuQ2F0UmVuYW1lJykuYWRkRXZlbnRM',
    'aXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgdmFyIGN1ciA9IChzdGF0ZS50YWJzIHx8',
    'IFtdKVtzZWxUYWJdOwogICAgaWYgKCFjdXIpIHJldHVybjsKICAgIGNhdEZvcm1Nb2RlID0gJ3Jl',
    'bmFtZSc7CiAgICAkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSA9IGN1ci5sYWJlbCB8fCAnJzsKICAg',
    'ICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2NhdE5hbWVJ',
    'bnB1dCcpLmZvY3VzKCk7CiAgfSk7CiAgJCgnYnRuQ2F0Q2FuY2VsJykuYWRkRXZlbnRMaXN0ZW5l',
    'cignY2xpY2snLCBmdW5jdGlvbigpeyAkKCdjYXRGb3JtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVu',
    'Jyk7IH0pOwogICQoJ2J0bkNhdFNhdmUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0',
    'aW9uKCl7CiAgICB2YXIgbmFtZSA9ICgkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSB8fCAnJykudHJp',
    'bSgpOwogICAgaWYgKCFuYW1lKSByZXR1cm47CiAgICBhcGkoJy9hcGkvZWRpdG9yL3RhYicsIHsg',
    'bW9kZTogY2F0Rm9ybU1vZGUsIHRhYkluZGV4OiBzZWxUYWIsIGxhYmVsOiBuYW1lIH0pLnRoZW4o',
    'ZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICAkKCdjYXRGb3JtJyku',
    'Y2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAgICAgc2hvd1RvYXN0KFQuc2F2ZWQpOwogICAg',
    'ICAgIGlmIChjYXRGb3JtTW9kZSA9PT0gJ2FkZCcpIHNlbFRhYiA9IChzdGF0ZS50YWJzIHx8IFtd',
    'KS5sZW5ndGg7CiAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI2MCk7CiAgICAgIH0K',
    'ICAgIH0pOwogIH0pOwogICQoJ2J0bkNhdExlZnQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICBpZiAoc2VsVGFiIDw9IDApIHJldHVybjsKICAgIGFwaSgnL2FwaS9l',
    'ZGl0b3IvdGFiLW1vdmUnLCB7IGZyb21JbmRleDogc2VsVGFiLCB0b0luZGV4OiBzZWxUYWIgLSAx',
    'IH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAgc2VsVGFiIC09IDE7IHNldFRpbWVvdXQocmVmcmVz',
    'aFN0YXRlLCAyNDApOwogICAgfSk7CiAgfSk7CiAgJCgnYnRuQ2F0UmlnaHQnKS5hZGRFdmVudExp',
    'c3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBpZiAoc2VsVGFiID49IChzdGF0ZS50YWJz',
    'IHx8IFtdKS5sZW5ndGggLSAxKSByZXR1cm47CiAgICBhcGkoJy9hcGkvZWRpdG9yL3RhYi1tb3Zl',
    'JywgeyBmcm9tSW5kZXg6IHNlbFRhYiwgdG9JbmRleDogc2VsVGFiICsgMSB9KS50aGVuKGZ1bmN0',
    'aW9uKCl7CiAgICAgIHNlbFRhYiArPSAxOyBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjQwKTsK',
    'ICAgIH0pOwogIH0pOwogICQoJ2J0bkNhdERlbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywg',
    'ZnVuY3Rpb24oKXsKICAgIGlmICgoc3RhdGUudGFicyB8fCBbXSkubGVuZ3RoIDw9IDEpIHJldHVy',
    'bjsKICAgIGlmICgkKCdidG5DYXREZWwnKS5nZXRBdHRyaWJ1dGUoJ2RhdGEtYXJtJykgIT09ICcx',
    'JykgewogICAgICAkKCdidG5DYXREZWwnKS5zZXRBdHRyaWJ1dGUoJ2RhdGEtYXJtJywgJzEnKTsK',
    'ICAgICAgJCgnYnRuQ2F0RGVsJykudGV4dENvbnRlbnQgPSBULmNvbmZpcm1EZWw7CiAgICAgIHNl',
    'dFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgnYnRuQ2F0RGVsJykucmVtb3ZlQXR0cmlidXRlKCdkYXRh',
    'LWFybScpOyAkKCdidG5DYXREZWwnKS50ZXh0Q29udGVudCA9ICdEZWxldGUnOyB9LCAzMDAwKTsK',
    'ICAgICAgcmV0dXJuOwogICAgfQogICAgJCgnYnRuQ2F0RGVsJykucmVtb3ZlQXR0cmlidXRlKCdk',
    'YXRhLWFybScpOwogICAgJCgnYnRuQ2F0RGVsJykudGV4dENvbnRlbnQgPSAnRGVsZXRlJzsKICAg',
    'IGFwaSgnL2FwaS9lZGl0b3IvdGFiLWRlbGV0ZScsIHsgdGFiSW5kZXg6IHNlbFRhYiB9KS50aGVu',
    'KGZ1bmN0aW9uKCl7CiAgICAgIGlmIChzZWxUYWIgPiAwKSBzZWxUYWIgLT0gMTsKICAgICAgc2hv',
    'd1RvYXN0KFQuc2F2ZWQpOwogICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAg',
    'IH0pOwogIH0pOwoKICAvLyBJbWFnZSB1cGxvYWQgaGVscGVyIChyZXNpemVzIGxhcmdlIGNhbWVy',
    'YSBwaG90b3MgY2xpZW50LXNpZGUgaW50byBjcmlzcCBKUEVHL1BORyA8IDJNQikKICBmdW5jdGlv',
    'biB1cGxvYWRJbWFnZUZpbGUoZmlsZSwgdGFyZ2V0LCBleHRyYSl7CiAgICBpZiAoIWZpbGUpIHJl',
    'dHVybjsKICAgIHZhciByZWFkZXIgPSBuZXcgRmlsZVJlYWRlcigpOwogICAgcmVhZGVyLm9ubG9h',
    'ZCA9IGZ1bmN0aW9uKCl7CiAgICAgIHZhciBpbWcgPSBuZXcgSW1hZ2UoKTsKICAgICAgaW1nLm9u',
    'bG9hZCA9IGZ1bmN0aW9uKCl7CiAgICAgICAgdmFyIG1heERpbSA9IHRhcmdldCA9PT0gJ3dhbGxw',
    'YXBlcicgPyAxOTIwIDogMTAyNDsKICAgICAgICB2YXIgdyA9IGltZy5uYXR1cmFsV2lkdGggfHwg',
    'aW1nLndpZHRoLCBoID0gaW1nLm5hdHVyYWxIZWlnaHQgfHwgaW1nLmhlaWdodDsKICAgICAgICBp',
    'ZiAodyA+IG1heERpbSB8fCBoID4gbWF4RGltKSB7CiAgICAgICAgICB2YXIgcmF0aW8gPSBNYXRo',
    'Lm1pbihtYXhEaW0gLyB3LCBtYXhEaW0gLyBoKTsKICAgICAgICAgIHcgPSBNYXRoLm1heCgxLCBN',
    'YXRoLnJvdW5kKHcgKiByYXRpbykpOwogICAgICAgICAgaCA9IE1hdGgubWF4KDEsIE1hdGgucm91',
    'bmQoaCAqIHJhdGlvKSk7CiAgICAgICAgfQogICAgICAgIHZhciBjYW52YXMgPSBkb2N1bWVudC5j',
    'cmVhdGVFbGVtZW50KCdjYW52YXMnKTsKICAgICAgICBjYW52YXMud2lkdGggPSB3OyBjYW52YXMu',
    'aGVpZ2h0ID0gaDsKICAgICAgICB2YXIgY3R4ID0gY2FudmFzLmdldENvbnRleHQoJzJkJyk7CiAg',
    'ICAgICAgY3R4LmRyYXdJbWFnZShpbWcsIDAsIDAsIHcsIGgpOwogICAgICAgIHZhciBpc1BuZyA9',
    'IGZpbGUudHlwZSA9PT0gJ2ltYWdlL3BuZycgJiYgdGFyZ2V0ID09PSAnY292ZXInOwogICAgICAg',
    'IHZhciBkYXRhVXJsID0gaXNQbmcgPyBjYW52YXMudG9EYXRhVVJMKCdpbWFnZS9wbmcnKSA6IGNh',
    'bnZhcy50b0RhdGFVUkwoJ2ltYWdlL2pwZWcnLCAwLjg4KTsKICAgICAgICB2YXIgY29tbWEgPSBk',
    'YXRhVXJsLmluZGV4T2YoJywnKTsKICAgICAgICB2YXIgYjY0ID0gY29tbWEgPj0gMCA/IGRhdGFV',
    'cmwuc2xpY2UoY29tbWEgKyAxKSA6IGRhdGFVcmw7CiAgICAgICAgdmFyIHBheWxvYWQgPSBPYmpl',
    'Y3QuYXNzaWduKHsgdGFyZ2V0OiB0YXJnZXQsIGRhdGFCYXNlNjQ6IGI2NCB9LCBleHRyYSB8fCB7',
    'fSk7CiAgICAgICAgYXBpKCcvYXBpL3VwbG9hZCcsIHBheWxvYWQpLnRoZW4oZnVuY3Rpb24ocil7',
    'CiAgICAgICAgICBpZiAociAmJiByLm9rKSB7CiAgICAgICAgICAgIHNob3dUb2FzdChULnVwbG9h',
    'ZGVkKTsKICAgICAgICAgICAgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDM1MCk7CiAgICAgICAg',
    'ICB9IGVsc2UgaWYgKHIgJiYgci5lcnJvcikgewogICAgICAgICAgICBzaG93VG9hc3Qoci5lcnJv',
    'cik7CiAgICAgICAgICB9CiAgICAgICAgfSkuY2F0Y2goZnVuY3Rpb24oKXt9KTsKICAgICAgfTsK',
    'ICAgICAgaW1nLnNyYyA9IHJlYWRlci5yZXN1bHQ7CiAgICB9OwogICAgcmVhZGVyLnJlYWRBc0Rh',
    'dGFVUkwoZmlsZSk7CiAgfQoKICAkKCdidG5QaWNrV2FsbCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2Ns',
    'aWNrJywgZnVuY3Rpb24oKXsgJCgnd2FsbEZpbGUnKS52YWx1ZSA9ICcnOyAkKCd3YWxsRmlsZScp',
    'LmNsaWNrKCk7IH0pOwogICQoJ3dhbGxGaWxlJykuYWRkRXZlbnRMaXN0ZW5lcignY2hhbmdlJywg',
    'ZnVuY3Rpb24oKXsKICAgIGlmICh0aGlzLmZpbGVzICYmIHRoaXMuZmlsZXNbMF0pIHVwbG9hZElt',
    'YWdlRmlsZSh0aGlzLmZpbGVzWzBdLCAnd2FsbHBhcGVyJywge30pOwogIH0pOwogICQoJ2NvdmVy',
    'RmlsZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NoYW5nZScsIGZ1bmN0aW9uKCl7CiAgICBpZiAodGhp',
    'cy5maWxlcyAmJiB0aGlzLmZpbGVzWzBdICYmIGNvdmVyVXBsb2FkVGFyZ2V0KSB7CiAgICAgIHVw',
    'bG9hZEltYWdlRmlsZSh0aGlzLmZpbGVzWzBdLCAnY292ZXInLCBjb3ZlclVwbG9hZFRhcmdldCk7',
    'CiAgICB9CiAgfSk7CgogIC8vIEJvb3QKICBhcHBseUxvY2FsZSgpOwogIGFwaSgnL2FwaS9pbmZv',
    'JykudGhlbihmdW5jdGlvbihpbmZvKXsKICAgIGlmIChpbmZvICYmIGluZm8uYXV0aGVudGljYXRl',
    'ZCkgewogICAgICBzaG93QXBwKCk7CiAgICB9IGVsc2UgewogICAgICBzaG93TG9naW4oJycpOwog',
    'ICAgfQogIH0pLmNhdGNoKGZ1bmN0aW9uKCl7IHNob3dMb2dpbignJyk7IH0pOwp9KSgpOwo8L3Nj',
    'cmlwdD4KPC9ib2R5Pgo8L2h0bWw+Cg=='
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
          if Pos('TELEBENTO-COMPANION-PROTO:8', Result) = 0 then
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

    // POST /api/send-url
    if Path = '/api/send-url' then
    begin
      Txt := Trim(Copy(Obj.Get('url', ''), 1, 2048));
      for I := Length(Txt) downto 1 do
        if Ord(Txt[I]) < 32 then Delete(Txt, I, 1);
      if (Pos('http://', LowerCase(Txt)) <> 1) and
         (Pos('https://', LowerCase(Txt)) <> 1) and
         (Pos('rtsp://', LowerCase(Txt)) <> 1) and
         (Pos('rtmp://', LowerCase(Txt)) <> 1) and
         (Pos('rtmps://', LowerCase(Txt)) <> 1) then
      begin
        SendJson(400, '{"ok":false,"error":"URL must start with http://, https://, rtsp:// or rtmp://"}');
        Exit;
      end;
      if (Pos('http://', LowerCase(Txt)) = 1) or (Pos('https://', LowerCase(Txt)) = 1) then
      begin
        NormUrl := NormalizePwaUrl(Txt);
        if NormUrl = '' then
        begin
          SendJson(400, '{"ok":false,"error":"Invalid URL"}');
          Exit;
        end;
        Txt := NormUrl;
      end;
      Cmd.Kind := ccOpenUrl;
      Cmd.TextVal := Txt;
      Cmd.StrVal1 := LowerCase(Trim(Obj.Get('mode', 'auto')));
      if (Cmd.StrVal1 <> 'auto') and (Cmd.StrVal1 <> 'browser') and
         (Cmd.StrVal1 <> 'smarttv') and (Cmd.StrVal1 <> 'mpv') then
        Cmd.StrVal1 := 'auto';
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/media
    if Path = '/api/media' then
    begin
      Txt := Trim(Obj.Get('action', ''));
      if (Txt <> 'playPause') and (Txt <> 'seekBack') and (Txt <> 'seekForward') and
         (Txt <> 'skipNext') and (Txt <> 'subtitles') and (Txt <> 'fullscreen') and
         (Txt <> 'mute') then
      begin
        SendJson(400, '{"ok":false,"error":"Invalid media action"}');
        Exit;
      end;
      Cmd.Kind := ccMediaAction;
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
      Cmd.StrVal6 := SanitizePwaUserAgent(Obj.Get('pwaUserAgent', ''));
      Cmd.StrVal7 := NormalizePwaControlProfile(Obj.Get('pwaControlProfile', 'auto'));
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
