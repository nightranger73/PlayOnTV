# PlayOnTV


https://github.com/user-attachments/assets/8a573e35-94ee-4014-92ce-c1dc55a8edd5


A lightweight, native 10-foot TV launcher for **Windows** and **Linux**, designed for living-room navigation with TV remotes, gamepads, and keyboards.

## Features
- **10-Foot Resizable Bento Tile Grid**: Fullscreen dense Bento grid with per-tile sizes (`1x1`, `2x1`, `1x2`, `2x2`), 2D spatial D-pad/arrow navigation, customizable categories, submenus, wallpapers, tile scale, accent color, target TV monitor, and discreet header status indicators (date, network, gamepad).
- **Full-Bleed Cover Art & Online Image Search Studio**: Displays edge-to-edge cover artwork with gradient scrims directly on tiles; browse a 3×2 visual thumbnail preview grid with dedicated **Logo** (`<name> logo`), **Banner** (`<name> banner`), **Icon** (`<name> icon`), and **Gallery** tabs (all navigable via gamepad D-Pad/LB/RB, keyboard arrows/Q/E, and mouse), or import local PNG/JPG images from inside the 10-foot editor.
- **Built-in Gamepad & TV Remote (CEC/IR) Mouse Emulation**: Native 60 Hz mouse & keyboard engine built directly into PlayOnTV (Windows `SendInput`, Linux X11 `XTest` & Wayland `/dev/uinput`) with **zero external mapper dependencies** — controls Web Apps / PWAs (and opt-in Native Apps) smoothly with either a **Gamepad** (sticks + clicks) or a **TV Remote** (CEC/IR arrows move mouse by **16 px** with hold acceleration, **CH+ / CH-** scroll vertically, **OK** clicks).
- **Native App & Store Discovery**: Discovers installed applications on Linux and Windows (including Microsoft Store, Xbox, and PC Game Pass titles).
- **Web Apps (PWA) in Fullscreen Kiosk Mode**: Launches web streaming apps in fullscreen kiosk mode with optional isolated or shared browser profiles and seamless built-in gamepad & remote cursor control.
- **10-Foot Virtual Keyboard**: Built-in on-screen keyboard for typing logins, passwords, and URLs without leaving the couch.
- **Remote, Gamepad & HDMI-CEC**: Supports USB/Bluetooth/air-mouse remotes, XInput/Linux gamepads, and optional TV remote control via HDMI-CEC (`libcec`).
- **Autostart at Boot**: Optional automatic startup on Windows and Linux, configurable both during installation and from in-app Settings.
- **Full Backup & Quick Restore**: Export and restore all settings, categories, tiles, wallpapers, covers, and custom icons in a single `.zip` (Windows) or `.tar.gz` (Linux) archive directly from Settings, with one-click quick restore of recent backups.
- **Multi-Language UI**: Automatic system language detection with support for English, Italian, French, German, Spanish, and Portuguese (Portugal).

<img width="480" height="300" alt="screenshot_20261201_163853" src="https://github.com/user-attachments/assets/94774d8a-bd1f-4a7a-a05b-400aa2ca8075" />
<img width="480" height="300" alt="Screenshot 2026-12-21 071327" src="https://github.com/user-attachments/assets/2b17d88b-9913-4bcb-a568-93cc66d4a346" />
<img width="480" height="300" alt="screenshot_20261201_164324" src="https://github.com/user-attachments/assets/5ee3b1c2-3256-412c-9a12-9d063e8bf208" />
<img width="480" height="300" alt="screenshot_20261201_164916" src="https://github.com/user-attachments/assets/91ac2014-903d-4e74-93f2-2f654136991b" />

## Installation
Download the latest package for your system from the **Releases** page:
- **Windows**: `PlayOnTV-Setup-*-win64.exe` (includes optional autostart at login).
- **Debian / Ubuntu**: `PlayOnTV-*-linux-amd64.deb`.
- **Universal Linux**: `PlayOnTV-*-x86_64.AppImage` (portable, bundles Qt5 libraries and plugins).
- **Fedora / openSUSE**: `PlayOnTV-*-fedora.x86_64.rpm` or `PlayOnTV-*-opensuse.x86_64.rpm`.
- **Arch Linux & derivatives**: Install `playontv-git` from the AUR using any AUR package manager (e.g. `yay -S playontv-git` or `paru -S playontv-git`), or build directly using `packaging/arch/PKGBUILD`.

## Controls & Shortcuts
PlayOnTV starts in **clean daily-use mode** (immutable layout: no "+ Add App" tile, no "+ Category" button, and tile-editing shortcuts disabled to prevent accidental changes; **System Settings** stays always accessible).
- **Arrows / D-Pad + Enter / A**: 2D spatial navigation across Bento tiles (press **Up** from the top row to focus category tabs) and launch apps or open submenus.
- **Q / E**, **Tab**, **LB / RB**, or **CH- / CH+**: Switch category tabs.
- **S** (Keyboard) / **Select** (Gamepad) / **Yellow** (TV Remote): Open **System Settings** directly from any mode.
- **Hold X** (Gamepad, ~0.5s) / **INFO** (TV Remote) / **I**, **Context Menu**, or **Right-Click**: Open the **Tile Context Menu** (**Edit**, **Reorder**, **Delete**, **Enter / Exit Design Mode**, **Settings**).
- **D** (Keyboard) or **Tile Context Menu → Enter Design Mode**: Toggle **Design Mode** (press **D**, **Esc**, or **B** at root to exit back to locked daily view).
- **Inside Design Mode**:
  - **Add App** tile & **+ Category [C]** button become visible.
  - **T** / **R3** (Gamepad) / **F6**: Cycle the focused tile size (`1x1` → `2x1` → `1x2` → `2x2`).
  - **R** / **L3** (Gamepad) / **F5**: Toggle **Reorder Mode** (move tiles with Arrows/D-Pad, move a tile to another category with **Q / E** or **LB / RB**, or reorder category tabs when focused).
  - **M** / **Y** (Gamepad) / **Red**: Open the Add / Edit dialog (**Application**, **URL / PWA**, **Submenu**) with **Tile Size** and **Online Cover Studio**.
  - **Delete**: Remove selected item · **C** / **X** / **Green**: New Category · **S** / **Select** / **Yellow**: Settings.
- **O** / **F9** (Keyboard) / **R3** or **Guide** (Gamepad, daily mode) / **Audio / Top Menu** (TV Remote): Open the **Right-Side Quick Menu** (switch audio output device, adjust volume & mute, view system status, or close an active PWA). Also available during active **PWAs** via **R3**, quick tap **Back/Select**, or **F9** (disabled during native games).
- **P** / **Start** / **Power**: Power Menu (**0** Exit App, **1** Sleep / Standby, **2** Reboot, **3** Power Off, **4** Scheduled Sleep Timer, **5 / Esc** Cancel).
- **Hold Back + Start (1s)** (Gamepad): Emergency shortcut from any running game or background state to bring PlayOnTV back to fullscreen and reclaim gamepad control (without closing the game).
- **CLI Utilities**:
  - `PlayOnTV --kill-browser` (or `-k`): Closes the active PWA/external app and returns focus to PlayOnTV.
  - `PlayOnTV --virtual-keyboard` (or `--osk`): Opens the 10-foot Virtual Keyboard over the active window.
  - `PlayOnTV --quick-panel` (or `-q`): Opens the collapsible right-side Quick Menu drawer over PlayOnTV or an active PWA.

## Built-in Gamepad & TV Remote Mouse Cheatsheet (PWA & Desktop Apps)

PlayOnTV natively translates both **Gamepad** and **TV Remote (HDMI-CEC & IR/USB)** inputs into mouse movement, vertical scrolling, clicks, keyboard keys, and system volume — no external tools needed. Active by default on Web Apps / PWAs and toggleable per-tile for any Native App. See also [`GAMEPAD_MOUSE_CHEATSHEET.md`](GAMEPAD_MOUSE_CHEATSHEET.md).

### Gamepad Controls
| Gamepad Control (Xbox / PlayStation) | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Left Stick** | **Move Mouse Cursor** | Smooth quadratic curve, deadzone `4500` |
| **Right Stick Up / Down** | **Mouse Scroll Up / Down** | Continuous vertical wheel, deadzone `6500` |
| **A / Cross (×)** | **Left Mouse Click** | Supports click, hold & drag |
| **Y / Triangle (△)** | **Right Mouse Click** | Context menu click & hold |
| **D-Pad** | **Arrow Keys** | `Up / Right / Down / Left` |
| **X / Square (□)** | **Enter** | Submit / Play / Select |
| **B / Circle (○)** | **Escape** | Back / Close modal / Exit fullscreen |
| **LB / L1** · **RB / R1** | **Page Up / Page Down** | Fast page navigation |
| **LT / L2** · **RT / R2** | **Volume Down / Volume Up** | System media volume keys |
| **Start / Options** (tap) or **L3** | **10-Foot Virtual Keyboard** | Opens Virtual Keyboard (`!@#`, `***`, `SEND+↵`) |
| **Guide / PS** (or **Hold Back+Start**) | **Close App & Return** | Closes browser/app and restores PlayOnTV |

### TV Remote Controls (HDMI-CEC & IR / USB)
| TV Remote Button | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Arrows (↑ / ↓ / ← / →)** | **Move Mouse Cursor** | **16 px** precision on single tap; gentle hold acceleration up to **36–44 px** |
| **CH+ / CH-** (or **Page Up / Down**) | **Scroll Page Up / Down** | Vertical mouse wheel scroll (±3 notches) |
| **OK / Select / Enter** | **Left Mouse Click** | Clicks under cursor (press **F8** to toggle IR/keyboard remote mouse on/off) |
| **Red / Menu / F2** | **Right Mouse Click** | Context menu click |
| **Back / Return** | **Escape / Back** | Exit fullscreen / go back |
| **Yellow / Green / Info / F3 / F4** | **10-Foot Virtual Keyboard** | Opens Virtual Keyboard over browser |
| **Exit / Stop / Home / Blue / F1** | **Close App & Return** | Closes browser/app and restores PlayOnTV |

## Configuration & User Data
On first launch, PlayOnTV copies the default configuration template and bundled assets into your user data folder so updates never overwrite your customizations:
- **Windows**: `%APPDATA%\PlayOnTV\`
- **Linux**: `~/.config/PlayOnTV/` (or `$XDG_CONFIG_HOME/PlayOnTV/`)

### PWA Browser Profiles (Isolated vs. Shared)
Each Web App / PWA entry can use either:
- **Isolated Profile** (default): Dedicated browser profile stored under `<UserData>/pwa_profiles/`.
- **Shared Default Profile**: Reuses your standard browser profile, preserving active logins, addons, and pre-enabled **VPN extensions**.

### Autostart & Languages
- **Autostart**: Toggle **Start automatically at system boot** anytime in **Settings [S]** (manages `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` on Windows and `~/.config/autostart/playontv.desktop` on Linux).
- **Localization**: Language files live in `locales/` (`en`, `it`, `fr`, `de`, `es`, `pt-pt`). Defaults to automatic OS language detection with English fallback; override anytime in **Settings [S]**.

## Disclosure
- This app has been developed with large use of AI. The code has been reviewed and tested because I use this app daily on my main TV to watch IPTV Channels, movies streaming, Gaming and web apps for guitar playing (backtracks, chordify, etc).

## Building from Source
PlayOnTV is built with **Lazarus / Free Pascal**:
- **Windows**: `lazbuild --build-mode=Release PlayOnTV.lpi` (no external runtime DLLs required; optional Pulse-Eight `libCEC` for HDMI-CEC).
- **Linux (Qt6 — Arch / Fedora / openSUSE)**: `lazbuild --widgetset=qt6 --build-mode=Release PlayOnTV.lpi` (requires `lazarus-lcl-qt6` on Fedora/openSUSE, `qt6pas`, `qt6-base`, `libx11`).
- **Linux (Qt5 — Debian / Ubuntu)**: `lazbuild --widgetset=qt5 --build-mode=Release PlayOnTV.lpi` (requires `libqt5pas1`, Qt5, `libx11-6`).
- **Optional Linux Tools**: `curl` (or `wget`), `librsvg2-bin` / `librsvg` (SVG icons), `cec-utils` (HDMI-CEC), `libxtst6` (X11 built-in gamepad & remote mouse), `xdotool` (X11) / `wtype` or `ydotool` (Wayland) for Virtual Keyboard input.

## ARM64 (Raspberry Pi & Pine64 / Pinebook)
PlayOnTV compiles natively on 64-bit ARM (`aarch64`) devices such as **Raspberry Pi 4 / 5** and **Pine64** hardware (**Pinebook Pro**, **ROCKPro64**, **Quartz64**). A 64-bit Linux OS is recommended for DRM streaming and browser compatibility.

### Dependencies & Compilation
- **Raspberry Pi OS (64-bit) / Debian / Armbian (Qt5)**:
  ```bash
  sudo apt update
  sudo apt install lazarus fpc lcl-qt5 lcl-units libqt5pas-dev qtbase5-dev libx11-dev
  lazbuild --widgetset=qt5 --build-mode=Release PlayOnTV.lpi
  ```
- **Arch Linux ARM / Manjaro ARM (Qt6 — Raspberry Pi, Pinebook Pro, Pine64 SBCs)**:
  Install `playontv-git` from the AUR using any AUR package manager (e.g. `yay -S playontv-git` or `paru -S playontv-git`), build via `packaging/arch/PKGBUILD` (`makepkg -si`, already supports `aarch64`), or compile directly with:
  ```bash
  sudo pacman -S lazarus-qt6 fpc qt6pas qt6-base libx11
  lazbuild --widgetset=qt6 --build-mode=Release PlayOnTV.lpi
  ```
  *(If `qt6pas` is not pre-built in your ARM mirror, either build it from Lazarus `lcl/interfaces/qt6/cbindings` or compile PlayOnTV with `--widgetset=qt5` using `qt5pas`.)*

### Streaming DRM (Widevine) on ARM64
- **Raspberry Pi OS (64-bit)**: Install Widevine directly from the official repository:
  ```bash
  sudo apt install chromium-browser libwidevinecdm0
  ```
- **Arch Linux ARM / Manjaro ARM (Pinebook / Raspberry Pi)**: Install `widevine-aarch64` from AUR and run its browser registration helper (`register_widevine_chromium` / `register_widevine_firefox`).
- *Note*: Linux ARM64 uses Widevine L3 (software decoding — Raspberry Pi 4/5 or RK3399/RK3566+ recommended; some streaming portals may also require a desktop/ChromeOS User-Agent).

### Built-in Gamepad & Remote Mouse, Wayland & HDMI-CEC on ARM64
- **Gamepad & Remote Mouse (X11 & Wayland)**: Built directly into PlayOnTV with zero external apps. Works out of the box on X11 via `libXtst` and on Wayland (including Raspberry Pi OS Wayfire/labwc and Pine64 images) via `/dev/uinput` + `evdev` IR detection (add your user to the `input` group if `/dev/uinput` or `/dev/input/event*` requires permission).
- **HDMI-CEC**: Raspberry Pi HDMI ports support HDMI-CEC directly with `cec-utils` (`libcec`) — no external USB-CEC adapter required, including full remote mouse movement (16 px + hold acceleration), OK click, and CH+/CH- vertical scrolling inside PWAs.


--------------------------------------------------------------------
<a href="https://buymeacoffee.com/nightranger73" target="_blank">
  <img src="https://storage.ghost.io/c/82/26/8226fcac-0ba5-48ac-bc0b-f7d857cc1992/content/images/2024/04/IMG_1172.png" alt="Buy Me A Coffee" height="80">
</a>
