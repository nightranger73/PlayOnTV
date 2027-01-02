# TeleBento


https://github.com/user-attachments/assets/8a573e35-94ee-4014-92ce-c1dc55a8edd5


A lightweight, native 10-foot TV launcher for **Windows** and **Linux**, designed for the living room to watch **built-in Live TV / IPTV** and run full-screen PWAs, games, and native apps.

### Why "TeleBento"?
The name **TeleBento** combines **Television** and **Bento Box** — inspired by its modular bento-grid tile layout where every streaming service, app, game, and Live TV channel has its own neat compartment on the big screen.

**Philosophy:** TeleBento is **not** meant to replace dedicated media centers or applications that already work great on their own (such as **Kodi** or **Plex**). Instead, it is built to **complement and integrate them** side by side — filling the gap where traditional media apps are weakest, especially when running and controlling web streaming sites and PWAs from the couch with a TV remote, gamepad, or smartphone.

I had to rename the project to avoid potential trademarks infringement with playon.tv service. **The new package should take care migrating settings and removing the old package**. If you want to be on the safe spot just **backup your old config in PlayOnTV and save it in your Documents folder** to be imported later in TeleBento.

> **New to TeleBento?** Check the step-by-step **[TeleBento Wiki](https://github.com/nightranger73/TeleBento/wiki)** for easy guides on setting up YouTube TV (10-foot), Live TV, Gamepad/Remote controls, Smartphone Web Companion, and Living-Room TV mode.

## Supported Controls
- Keyboard and mouse
- Bluetooth/IR Remote controls
- TV Remote with HDMI/CEC compliant devices
- Gamepad
- Smartphone or another PC through local network via web

## Features
- **Built-in Live TV / IPTV Player (with EPG, Channel Logos, Favorites & Picture Controls)**: Watch free Live TV directly inside TeleBento with translucent fullscreen overlays (**Bottom Programme Info Banner** auto-shown on zap and next show, **Collapsible Right-Side Channel List + EPG**, **Live TV Context Menu**, and **Fullscreen Multi-Channel TV Guide**), asynchronous cached **channel logos**, **Favorite Channels** (auto-selected on launch when resuming a favorite), and live **TV Picture Controls** (**Brightness**, **Contrast**, **Color Temperature**) in the Quick Menu. Supports **Free-TV**, **iptv-org**, **combined mode** with automatic fallback, **custom M3U/M3U8 playlists** (local file or remote URL + custom/auto XMLTV EPG), regional **Pluto TV**, **Samsung TV Plus**, and **Rakuten TV** streams (`★ Fav` · `All` · `TV` · `Pluto` · `Samsung` · `Rakuten`), and configurable **Live TV tiles** anywhere in your grid.
- **3 grid layouts** (Bento, Android TV, Side Rail) with customizable **Rounded or Square tile corners** and an automatic **Favorites & Recent** category tab
- **Apps, Games, PWAs and Live TV** presented as resizable tiles (`1x1`, `2x1`, `1x2`, `2x2`) with customizable cover artwork (built-in **Cover Studio** with online image search)
- **Built-in Mouse Emulation & 10-Foot Virtual Keyboard** (control PWAs and desktop apps via TV remote or gamepad with zero external tools)
- **Quick Menu Overlay** to switch audio outputs, adjust volume/mute, tune **Live TV & per-PWA Picture settings** (Brightness, Contrast, Color Temperature), view system stats, or close active PWAs / Live TV
- **PWA in kiosk mode with Per-Tile User-Agent & Smart Control Profiles**: Run web apps with shared or isolated profiles, pick a per-tile **User-Agent** preset (including **Smart TV / YouTube TV 10-foot** with automatic per-UA isolated profile on Chromium and Firefox), and enjoy **Per-Site Smart Control Profiles** (auto-detected for **Netflix**, **YouTube**, **Prime Video**, **Disney+**, **Twitch**, and **Plex / Jellyfin**) mapping Gamepad, TV Remote, and Web Companion buttons directly to native playback shortcuts (`Play/Pause`, `±10s`, `Skip Intro` / `Next` / `Theater`, `Subtitles`, `Fullscreen`, `Mute`)
- **LAN Web Companion with Send-to-TV & Player Controls**: Type or paste passwords, **send any URL or direct video stream (`.m3u8`/`.mp4`) straight to the TV** (opening in Browser, Smart TV 10-foot, or `mpv` + 1-tap `+ Tile`), control playback with an automatic **Player Controls** bar, navigate via touchpad/D-Pad, adjust volume, and manage tiles from any smartphone or PC on your local network
- **OLED Inactivity Screen Dimmer, Home Button Hand-off & Optional Gamescope Session**: Protect OLED TVs with an inactivity screen dimmer and drifting clock, configure the **Home** button to either close the active app or return to TeleBento keeping it open in the background, and optionally enable a dedicated **Linux Wayland HTPC Session (`gamescope`)** from Settings
- **Power Off, Suspend and Sleep Timer** (including auto-suspend on display off / HDMI-CEC TV standby)
- **Update notification** (and one-click auto-update on Windows)
- **Full Backup/restore** of settings, categories, tiles, and artwork
- **Multi-Language UI** (English, Italian, French, German, Spanish and Portuguese)


https://github.com/user-attachments/assets/d08b8122-b1e2-4f87-8454-874d97af59a7



## Screenshots
| | |
| :---: | :---: |
| <img width="480" height="300" alt="screenshot_20261201_163853" src="https://github.com/user-attachments/assets/94774d8a-bd1f-4a7a-a05b-400aa2ca8075" /><br>**Tile & PWA Configuration** | <img width="480" height="300" alt="Screenshot 2026-12-21 071327" src="https://github.com/user-attachments/assets/2b17d88b-9913-4bcb-a568-93cc66d4a346" /><br>**Quick Menu Overlay over Active PWA** |
| <img width="480" height="300" alt="screenshot_20261201_164324" src="https://github.com/user-attachments/assets/5ee3b1c2-3256-412c-9a12-9d063e8bf208" /><br>**Built-in 10-Foot Virtual Keyboard** | <img width="480" height="300" alt="screenshot_20261201_164916" src="https://github.com/user-attachments/assets/91ac2014-903d-4e74-93f2-2f654136991b" /><br>**System Settings & Categories** |
| <img width="480" height="300" alt="screenshot_20261223_064135" src="https://github.com/user-attachments/assets/22c4a31b-9324-4e8a-9a78-f49beac897bd" /><br>**Web Companion Login info** | <img width="100" height="300" alt="FireShot Capture 001 - TeleBento Companion -  192 168 1 28" src="https://github.com/user-attachments/assets/d3c2f6c0-bac3-4fc9-942f-a44de9cd03d1" /><br>**Web Companion on smartphone** |


## Installation
Download the latest package for your system from the **Releases** page:
- **Windows**: `TeleBento-Setup-*-win64.exe` (bundles `mpv` for out-of-the-box Live TV playback and includes optional autostart at login).
- **Debian / Ubuntu**: `TeleBento-*-linux-amd64.deb` (pulls `mpv` automatically via `apt`).
- **Universal Linux**: `TeleBento-*-x86_64.AppImage` (portable, bundles Qt5 libraries and plugins; install `mpv` from your distro package manager to use built-in Live TV).
- **Fedora / openSUSE**: `TeleBento-*-fedora.x86_64.rpm` or `TeleBento-*-opensuse.x86_64.rpm` (recommends `mpv`; on Fedora, enable RPM Fusion to install `mpv`).
- **Arch Linux & derivatives**: Install `telebento-git` from the AUR using any AUR package manager (e.g. `yay -S telebento-git` or `paru -S telebento-git`), or build directly using `packaging/arch/PKGBUILD` (includes `mpv` as a dependency).

## Built-in Live TV / IPTV
TeleBento includes a native fullscreen Live TV player powered by `mpv` (bundled automatically on Windows, installed via package dependencies on Linux):
- **Add as a Tile**: Enter **Design Mode (`D`) → `+ Add App` → `Live TV` tab** to place one or more Live TV tiles anywhere in your grid (each tile can inherit global Settings or target a specific provider, country, or custom `.m3u`/`.m3u8` playlist). You can also launch Live TV anytime with **`L` / `F8`** (or **Guide** in the Web Companion).
- **Providers, FAST Channels & Multi-Source EPG**: Choose between **Free-TV (Curated)**, **iptv-org**, **Free-TV + iptv-org (Combined)**, or **Custom M3U/M3U8** (local file or remote URL + optional custom XMLTV EPG) in **Settings (`S`) → System & Updates** or from the in-player **Live TV Context Menu (`Hold X` / `Info`)**. With **Include FAST Channels** enabled (on by default), regional **Pluto TV**, **Samsung TV Plus**, and **Rakuten TV** streams are merged into your selected country along with multi-source XMLTV EPG (cached for 6 hours, auto-refreshed in the background).
- **Favorites, Async Logos & Auto-Retry**:
  - Pin any channel as a **Favorite** from the Live TV Context Menu (`Hold X` / `Info` / right-click, or click the star `★` / press `S`). When favorites exist, **`★ Fav`** appears as the first filter chip — and if the last watched channel is a favorite, Live TV automatically opens in **`★ Fav`** mode so zapping stays within your favorites.
  - Channel logos (`tvg-logo`) are downloaded asynchronously on demand, cached on disk for 7 days, and rendered smoothly in the Info Banner, Channel List, and EPG detail card.
  - Transient stream failures trigger one automatic reconnect after 1.5s; if a stream remains unavailable, press **`OK`** while the error banner is shown to retry immediately.
- **Live TV Picture Controls (Quick Menu)**: Open the right-side Quick Menu over Live TV (**Gamepad `R3`** / Keyboard **`O` / `F9`** / Web Companion **`Menu`** / Context Menu → **Quick Menu**) to adjust **Brightness**, **Contrast**, and GPU-accelerated **Color Temperature** (`3500K` Warm → `6500K` Neutral → `9500K` Cool) with live preview over the video. Settings are saved automatically and reapplied every time Live TV starts.

### Live TV Controls Reference
| Action | Keyboard / Mouse | Gamepad | TV Remote / Web Companion |
| :--- | :--- | :--- | :--- |
| **Zap Channel** *(within active filter)* | `Up` / `Down`, `Ch+` / `Ch-`, `0–9`, Mouse Wheel | `D-Pad Up / Down`, `LB / RB` *(fullscreen)* | `Up` / `Down`, `CH+` / `CH-` |
| **Open / Close Channel List** | `Right`, `Enter`, `L`, Click right edge | `A` / `D-Pad Right` *(fullscreen)* | `OK` / `Right` / `List` |
| **Fast Page Scroll** *(in List & Guide)* | `PgUp` / `PgDn`, `Ch+` / `Ch-` | `LB` / `RB` | `CH-` / `CH+` |
| **Live TV Context Menu** *(Fav, Filter, Provider, Country, Refresh, Quick Menu)* | `I` *(in List/Guide)*, **Right-Click** | **Hold `X`** *(~0.5s)* | `Info` *(in List/Guide)* |
| **Toggle Programme Info Banner** | `I`, `Tab`, `Left`, Click bottom *(fullscreen)* | `Y` / `D-Pad Left` *(fullscreen)* | `Info` / `Left` *(fullscreen)* |
| **Fullscreen TV Guide** | `G`, `F2` | `Select` / `Back` | `Guide` / `Yellow` |
| **Quick Menu** *(Volume, Audio Output, Brightness, Contrast, Color Temp)* | `O`, `F9` | **`R3`** *(Right Stick click)* / `Guide` | `Menu` / `Setup` |
| **Quick Filter / Favorite / Provider / Refresh** | `F` (Filter), `S` / `*` (★ Fav), `P` (Provider), `R` (Refresh) | `Y` (Filter in List/Guide) | Companion `Filter`, `★ Fav`, `Provider` |
| **Back / Close Overlay / Exit Live TV** | `Esc`, `Backspace` | `B` (close overlay/exit), `Start` (exit) | `Back` / `Close App` |

## Controls & Shortcuts
TeleBento starts in **clean daily-use mode** (immutable layout: no "+ Add App" tile, no "+ Category" button, and tile-editing shortcuts disabled to prevent accidental changes; **System Settings** stays always accessible).
- **Arrows / D-Pad + Enter / A**: 2D spatial navigation across tiles (press **Up** from the top row to focus category tabs, or **Left** from col 0 in Side Rail layout) and launch apps or open submenus.
- **Q / E**, **Tab**, **LB / RB**, or **CH- / CH+**: Switch category tabs.
- **S** / **F3** (Keyboard) / **Select** (Gamepad) / **Yellow** (TV Remote): Open **System Settings** directly from any mode.
- **Hold X** (Gamepad, ~0.5s) / **INFO** (TV Remote) / **I**, **F7**, **Context Menu** (`Menu` key), or **Right-Click**: Open the **Tile Context Menu** (**Edit**, **Reorder**, **Delete**, **Enter / Exit Design Mode**, **Settings**).
- **D** (Keyboard) or **Tile Context Menu → Enter Design Mode**: Toggle **Design Mode** (press **D**, **Esc**, or **B** at root to exit back to locked daily view).
- **Inside Design Mode**:
  - **Add App** tile & **+ Category [C]** button become visible.
  - **T** / **R3** (Gamepad) / **F6**: Cycle the focused tile size (`1x1` → `2x1` → `1x2` → `2x2`).
  - **R** / **L3** (Gamepad) / **F5**: Toggle **Reorder Mode** (move tiles with Arrows/D-Pad, move a tile to another category with **Q / E** or **LB / RB**, or reorder category tabs when focused).
  - **M** / **F1** / **Y** (Gamepad) / **Red**: Open the Add / Edit dialog (**Application**, **URL / PWA**, **Submenu**, **Live TV**) with **Tile Size** and **Online Cover Studio**.
  - **Delete**: Remove selected item · **C** / **F2** / **X** / **Green**: New Category · **S** / **F3** / **Select** / **Yellow**: Settings.
- **O** / **F9** (Keyboard) / **R3** or **Guide** (Gamepad, daily mode) / **Sound Select / Top Menu / Setup Menu** (TV Remote): Open the **Right-Side Quick Menu** (switch audio output device, adjust volume & mute, view CPU/GPU & system telemetry, or close an active PWA). Also available during active **PWAs** via **R3**, quick tap **Back/Select**, or **F9** (disabled during native games).
- **P** / **F4** / **Start** / **Power**: Power Menu (**0** Exit App, **1** Sleep / Standby, **2** Reboot, **3** Power Off, **4** Scheduled Sleep Timer, **5 / Esc** Cancel).
- **Guide / PS** or **Hold Back + Start (350 ms)** (Gamepad in PWA): Closes the active PWA/browser and returns to TeleBento. **Hold Back + Start (1s)** from a native game brings TeleBento back to fullscreen without closing the game.
- **CLI Utilities**:
  - `TeleBento --kill-browser` (or `-k`): Closes the active PWA/external app and returns focus to TeleBento.
  - `TeleBento --virtual-keyboard` (or `--osk`): Opens the 10-foot Virtual Keyboard over the active window.
  - `TeleBento --quick-panel` (or `-q`): Opens the collapsible right-side Quick Menu drawer over TeleBento or an active PWA.

## Built-in Gamepad & TV Remote Mouse Cheatsheet (PWA & Desktop Apps)

TeleBento natively translates both **Gamepad** and **TV Remote (HDMI-CEC & IR/USB)** inputs into mouse movement, vertical scrolling, clicks, keyboard keys, and system volume — no external tools needed. Active by default on Web Apps / PWAs and toggleable per-tile for any Native App. See also [`GAMEPAD_MOUSE_CHEATSHEET.md`](GAMEPAD_MOUSE_CHEATSHEET.md).

### Gamepad Controls
| Gamepad Control (Xbox / PlayStation) | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Left Stick** | **Move Mouse Cursor** | Smooth quadratic curve, deadzone `4500` |
| **Right Stick Up / Down** | **Mouse Scroll Up / Down** | Continuous vertical wheel, deadzone `6500` |
| **A / Cross (×)** | **Left Mouse Click** | Supports click, hold & drag |
| **Y / Triangle (△)** | **Right Mouse Click** *(or **Play/Pause** tap · **Skip Intro / Next / Theater** hold on streaming sites)* | Context menu on generic sites; native playback shortcuts on Netflix, YouTube, Prime, Disney+, Twitch, Plex |
| **D-Pad** | **Arrow Keys** | `Up / Right / Down / Left` |
| **X / Square (□)** | **Enter** *(hold 450 ms = **Fullscreen** on streaming sites)* | Submit / Play / Select (keeps YouTube TV 10-foot navigation intact) |
| **B / Circle (○)** | **Escape** | Back / Close modal / Exit fullscreen |
| **LB / L1** · **RB / R1** | **Page Up / Page Down** *(or **Seek −10s / +10s** on streaming sites)* | Fast page scroll on generic sites; native rewind/forward on streaming platforms |
| **LT / L2** · **RT / R2** | **Volume Down / Volume Up** | System media volume keys |
| **Start / Options** (quick tap) or **L3** | **10-Foot Virtual Keyboard** | Opens Virtual Keyboard (`!@#`, `***`, `SEND+↵`) |
| **Back / Select** (quick tap) or **R3** | **Right-Side Quick Menu** | Audio output, volume/mute, CPU/GPU telemetry, close PWA |
| **Guide / PS** (or **Hold Back+Start 350 ms**) | **Close App & Return** | Closes browser/app and restores TeleBento |

### TV Remote Controls (HDMI-CEC & IR / USB)
| TV Remote Button | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Arrows (↑ / ↓ / ← / →)** | **Move Mouse Cursor** | **16 px** precision on single tap; gentle hold acceleration up to **36–44 px** |
| **CH+ / CH-** (or **Page Up / Down**) | **Scroll Page Up / Down** | Vertical mouse wheel scroll (±3 notches) |
| **OK / Select / Enter** | **Left Mouse Click** | Clicks under cursor (press **F8** to toggle IR/keyboard remote mouse on/off) |
| **Red / Menu / F2** | **Right Mouse Click** | Context menu click |
| **Back / Return** | **Escape / Back** | Exit fullscreen / go back |
| **Yellow / Green / Info / F3 / F4** | **10-Foot Virtual Keyboard** | Opens Virtual Keyboard over browser |
| **Play / Pause · Rewind · FF · Next · Subtitle · Mute** | **Per-Site Player Shortcuts** | Maps directly to native site shortcuts (Netflix, YouTube, Prime, Disney+, Twitch, Plex) |
| **Sound Select / Top Menu / Setup Menu / F9** | **Right-Side Quick Menu** | Opens Quick Menu drawer over browser |
| **Home / Root Menu** | **Home Hand-off (Configurable)** | Closes the active app or returns to TeleBento keeping the app open (**Settings → System**) |
| **Exit / Stop / Blue / F1** | **Close App & Return** | Closes browser/app and restores TeleBento |

## Configuration & User Data
On first launch, TeleBento copies the default configuration template and bundled assets into your user data folder so updates never overwrite your customizations (if a legacy `PlayOnTV` configuration folder is detected, TeleBento migrates your settings, artwork, and PWA profiles automatically):
- **Windows**: `%APPDATA%\TeleBento\`
- **Linux**: `~/.config/TeleBento/` (or `$XDG_CONFIG_HOME/TeleBento/`)

### PWA Browser Profiles, User-Agent & Smart Site Control Profiles
Each Web App / PWA tile can be customized in the 10-foot Editor or Web Companion:
- **Isolated Profile** (default): Dedicated browser profile stored under `<UserData>/pwa_profiles/`. When a custom **User-Agent** is selected, TeleBento automatically uses a separate profile folder per User-Agent so Smart TV tiles never clash with desktop browser windows. Use the **Open Browser (Add-ons / Profile)** button in the `URL / PWA` tile editor to open that exact profile in normal windowed mode (with address bar & extensions page) whenever you want to install add-ons (such as *uBlock Origin Lite*, *SponsorBlock*, or *Consent-O-Matic*) or manage logins.
- **Shared Default Profile**: Reuses your standard browser profile, preserving active logins, addons, and pre-enabled **VPN extensions**.
- **Per-Tile User-Agent**: Pick **Default**, **Smart TV (10-foot / YouTube TV)** (automatically launches root `youtube.com` as `youtube.com/tv` for full arrow-key 10-foot navigation), **ChromeOS Desktop**, **Android TV**, or a **Custom** User-Agent string (supported on Chromium-family browsers and isolated Firefox profiles).
- **Per-Site Smart Control Profiles**: Set to **Auto (Detect from URL)** by default, or manually choose **Netflix**, **YouTube**, **Prime Video**, **Disney+**, **Twitch**, **Plex / Jellyfin**, or **Generic Video Player**. Automatically enables native playback shortcuts on Gamepad, TV Remote, and the Web Companion **Player Controls** bar.

### Home Button Hand-off, OLED Screen Dimmer & Optional Gamescope Session
- **Home Button Action**: Configure in **Settings [S] → System & Updates** whether pressing **Home** on your TV remote returns to TeleBento by **closing the active app** (default) or **keeping the app open in the background**.
- **OLED Inactivity Screen Dimmer**: Configure an inactivity timeout (`Off`, `1–15 min`) and dimming strength (`50%–90%`) in **Settings [S] → System & Updates** to smoothly dim the launcher with a gently drifting clock and wake immediately on any input.
- **Optional Linux Wayland HTPC Session (`gamescope`)**: Disabled by default. On Linux, if `gamescope` is installed, you can enable **Wayland HTPC Session (Gamescope)** in **Settings [S] → System & Updates** to register `/usr/share/wayland-sessions/telebento.desktop` (using `pkexec`). Log out and select **TeleBento (HTPC Session)** at your login screen for a dedicated full-screen TV session with zero desktop underneath.

### Per-PWA Picture Controls (Brightness, Contrast & Color Temperature)
When a PWA is active, opening the **Right-Side Quick Menu** (`O` / `F9` / Gamepad `R3` / Web Companion `Menu`) lets you adjust **Brightness** (`-50..+50`), **Contrast** (`-50..+50`), and **Color Temperature** (`3500K–9500K`) independently for each PWA tile (including Widevine DRM streams such as Netflix, Disney+, and Prime Video). Values are saved per tile in `launcher_config.json`, applied automatically when that PWA launches, and restored to neutral as soon as you close the PWA or return to TeleBento.
- **Supported Backends**:
  - **Linux Wayland**: native `zwlr_gamma_control_manager_v1` hardware gamma LUT (**Umbriel**, **Niri**, **Hyprland**, **Sway**, **River**, **Labwc**, **Wayfire**, and other wlroots-based compositors).
  - **Linux X11**: native `XRandR` CRTC gamma LUT (`libXrandr` — XFCE, Cinnamon, MATE, KDE X11, i3, Openbox).
  - **Windows**: native display gamma ramp (`SetDeviceGammaRamp`).
- **GNOME Wayland & KDE Plasma Wayland Note**: Mutter (GNOME Wayland) and KWin (KDE Plasma Wayland) do **not** implement the `zwlr_gamma_control_manager_v1` protocol. TeleBento detects this automatically via `wl_registry` and hides the PWA picture sliders on those sessions (Live TV Picture Controls continue to work everywhere because they run inside `mpv`'s GPU pipeline).
- **Coexistence with Other Gamma / Night Light Clients**: On Wayland, `zwlr_gamma_control_manager_v1` grants exclusive control per display output. If another gamma/Night Light daemon is already running (e.g., `wlsunset`, `gammastep`, `hyprsunset`, `wl-gammarelay`), the compositor will reject a second gamma client and PWA picture adjustments will not take effect until that daemon is paused or stopped. Neutral PWAs (`0 / 0 / 6500K`) never acquire gamma control, so they do not interfere with your Night Light daemon.

### Autostart & Languages
- **Autostart**: Toggle **Start automatically at system boot** anytime in **Settings [S]** (manages `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` on Windows and `~/.config/autostart/telebento.desktop` on Linux).
- **Localization**: Language files live in `locales/` (`en`, `it`, `fr`, `de`, `es`, `pt-pt`). Defaults to automatic OS language detection with English fallback; override anytime in **Settings [S]**.

### Auto-Suspend on Display Off (Smart TV & HDMI-CEC Note)
Enable **Suspend PC when display turns off** in **Settings [S] → System & Updates** to put the PC to sleep automatically after a configurable cancellable grace countdown (`5–30 s`) when your selected display output turns off:
- **Per-Output Selection (Laptop & Multi-Display Friendly)**: Pick a specific connector/display (for example `HDMI-A-1` or `eDP-1` on Linux, or `HDMI - <TV Name>` on Windows) so turning off your TV suspends the laptop even while the built-in panel remains active. TeleBento only arms suspension after observing an **ON → OFF** transition (with post-wake cooldown) to prevent suspend loops.
- **Linux vs. Windows Detection**: On **Linux** (X11 & Wayland), TeleBento reads `/sys/class/drm/card*-*` (`status`, `dpms`, and EDID monitor name) directly per connector. On **Windows**, it queries the Windows CCD API (`QueryDisplayConfig`) per active display path/target.
- **Important Note for Smart TVs without HDMI-CEC**: Many modern **Smart TVs** (Samsung, LG webOS, Sony/Android TV, Hisense, etc.) use *Quick Start+*, *Fast Boot*, or *Networked Standby* modes that keep the **HDMI Hot-Plug Detect (HPD)** line and EDID chip powered even when the screen is turned off with the remote. Because the HDMI link never actually drops from the OS's perspective, OS-level display-off detection **might not trigger suspension reliably on a Smart TV without HDMI-CEC**. If your TV behaves this way, you have two options:
  1. **Use HDMI-CEC** (recommended — e.g. Raspberry Pi built-in CEC or a USB HDMI-CEC adapter with `cec-utils` / `libcec`): TeleBento listens for the TV's CEC standby frame directly (and even offers an **HDMI-CEC TV Standby only** output mode), triggering suspension reliably even when HDMI HPD stays high.
  2. **Disable Quick Start / Fast Boot / Standby+** in your TV's power settings so the TV fully drops HDMI HPD when powered off.

### LAN Companion Web (Send-to-TV, Player Controls, Remote, Keyboard & Quick Editor)
Enable **Enable Web Companion (LAN)** in **Settings [S] → System & Updates** (disabled by default for security) and open **Companion QR Code & Port** (or **Quick Menu [O / F9] → Companion Web QR**) to scan the QR Code, view or change your Companion password, and connect any smartphone or PC on the same local network (devices that sign in with the password stay trusted automatically).
- **Send URL to TV**: Paste any website, YouTube link, or direct video stream (`.m3u8`, `.mp4`, `.mkv`, `rtsp://`, etc.) to open it fullscreen on the TV in **Auto** (Browser / `mpv`), **Smart TV 10-foot**, **Browser**, or **MPV Player** mode — or tap **`+ Tile`** to save it straight into your grid.
- **Automatic Player Controls**: When a streaming PWA is open, the Remote tab automatically reveals dedicated playback controls (`-10s`, `Play/Pause`, `+10s`, dynamic `Skip Intro` / `Next` / `Theater`, `CC`, `Fullscreen`, `Mute`).
- **Home Screen Shortcut**: Add the Companion web page to your smartphone's home screen with the TeleBento icon.

#### Opening the Firewall Port on Linux (default TCP `8765`)
Web Companion listens on TCP port **`8765`** by default (configurable in **Settings [S] → System & Updates**). If your Linux firewall blocks incoming LAN connections, allow TCP `8765` (replace `8765` if you chose a custom port):
- **UFW** *(Ubuntu, Debian, Linux Mint, Arch with UFW)*:
  ```bash
  sudo ufw allow 8765/tcp
  ```
  *(To restrict access to your local LAN subnet only, e.g. `192.168.1.0/24`: `sudo ufw allow from 192.168.1.0/24 to any port 8765 proto tcp`.)*
- **firewalld** *(Fedora, openSUSE, Arch KDE, EndeavourOS, CachyOS)*:
  ```bash
  sudo firewall-cmd --add-port=8765/tcp --permanent
  sudo firewall-cmd --reload
  ```
- **nftables** *(minimal Arch / Debian setups using `/etc/nftables.conf`)*:
  ```bash
  sudo nft add rule inet filter input tcp dport 8765 accept
  ```
  *(Add `tcp dport 8765 accept` inside your `input` chain in `/etc/nftables.conf` and reload `nftables.service` to make it permanent.)*
- **Windows**: Allow `TeleBento.exe` on **Private networks** when Windows Defender Firewall prompts on first enable (or add an inbound TCP rule for port `8765`).

## Disclosure
- This app has been developed with large use of AI. The code has been reviewed and tested because I use this app daily on my main TV to watch IPTV Channels, movies streaming, Gaming and web apps for guitar playing (backtracks, chordify, etc).

## Building from Source
TeleBento is built with **Lazarus / Free Pascal**:
- **Windows**: `lazbuild --build-mode=Release TeleBento.lpi` (place `mpv.exe` in `mpv\mpv.exe` next to `TeleBento.exe` or on `PATH` for built-in Live TV — bundled automatically in official GitHub Release installers; optional Pulse-Eight `libCEC` for HDMI-CEC).
- **Linux (Qt6 — Arch / Fedora / openSUSE)**: `lazbuild --widgetset=qt6 --build-mode=Release TeleBento.lpi` (requires `lazarus-lcl-qt6` on Fedora/openSUSE, `qt6pas`, `qt6-base`, `libx11`, and `mpv` for Live TV).
- **Linux (Qt5 — Debian / Ubuntu)**: `lazbuild --widgetset=qt5 --build-mode=Release TeleBento.lpi` (requires `libqt5pas1`, Qt5, `libx11-6`, and `mpv` for Live TV).
- **Optional Linux Tools**: `mpv` (built-in Live TV / IPTV player & direct video streams), `gamescope` (optional dedicated Wayland HTPC session), `layer-shell-qt` (Qt6 native Wayland Layer Shell overlay positioning over PWAs on Niri, Plasma, Hyprland, Sway), `curl` (or `wget`), `librsvg2-bin` / `librsvg` (SVG icons), `cec-utils` (HDMI-CEC), `libxtst6` (X11 built-in gamepad & remote mouse), `xdotool` (X11) / `wtype` or `ydotool` (Wayland) for Virtual Keyboard input, `wireplumber` / `pulseaudio-utils` / `alsa-utils` (Quick Menu audio control & UI sounds), and `tar` (full backups).

## ARM64 (Raspberry Pi & Pine64 / Pinebook)
TeleBento compiles natively on 64-bit ARM (`aarch64`) devices such as **Raspberry Pi 4 / 5** and **Pine64** hardware (**Pinebook Pro**, **ROCKPro64**, **Quartz64**). A 64-bit Linux OS is recommended for DRM streaming and browser compatibility.

### Dependencies & Compilation
- **Raspberry Pi OS (64-bit) / Debian / Armbian (Qt5)**:
  ```bash
  sudo apt update
  sudo apt install lazarus fpc lcl-qt5 lcl-units libqt5pas-dev qtbase5-dev libx11-dev mpv
  lazbuild --widgetset=qt5 --build-mode=Release TeleBento.lpi
  ```
- **Arch Linux ARM / Manjaro ARM (Qt6 — Raspberry Pi, Pinebook Pro, Pine64 SBCs)**:
  Install `telebento-git` from the AUR using any AUR package manager (e.g. `yay -S telebento-git` or `paru -S telebento-git`), build via `packaging/arch/PKGBUILD` (`makepkg -si`, already supports `aarch64`), or compile directly with:
  ```bash
  sudo pacman -S lazarus-qt6 fpc qt6pas qt6-base libx11 mpv
  lazbuild --widgetset=qt6 --build-mode=Release TeleBento.lpi
  ```
  *(If `qt6pas` is not pre-built in your ARM mirror, either build it from Lazarus `lcl/interfaces/qt6/cbindings` or compile TeleBento with `--widgetset=qt5` using `qt5pas`.)*

### Streaming DRM (Widevine) on ARM64
- **Raspberry Pi OS (64-bit)**: Install Widevine directly from the official repository:
  ```bash
  sudo apt install chromium-browser libwidevinecdm0
  ```
- **Arch Linux ARM / Manjaro ARM (Pinebook / Raspberry Pi)**: Install `widevine-aarch64` from AUR and run its browser registration helper (`register_widevine_chromium` / `register_widevine_firefox`).
- *Note*: Linux ARM64 uses Widevine L3 (software decoding — Raspberry Pi 4/5 or RK3399/RK3566+ recommended; some streaming portals may also require a desktop/ChromeOS User-Agent).

### Built-in Gamepad & Remote Mouse, Wayland & HDMI-CEC on ARM64
- **Gamepad & Remote Mouse (X11 & Wayland)**: Built directly into TeleBento with zero external apps. Works out of the box on X11 via `libXtst` and on Wayland (including Raspberry Pi OS Wayfire/labwc and Pine64 images) via `/dev/uinput` + `evdev` IR detection (add your user to the `input` group if `/dev/uinput` or `/dev/input/event*` requires permission).
- **HDMI-CEC**: Raspberry Pi HDMI ports support HDMI-CEC directly with `cec-utils` (`libcec`) — no external USB-CEC adapter required, including full remote mouse movement (16 px + hold acceleration), OK click, and CH+/CH- vertical scrolling inside PWAs.


--------------------------------------------------------------------
<a href="https://buymeacoffee.com/nightranger73" target="_blank">
  <img src="https://storage.ghost.io/c/82/26/8226fcac-0ba5-48ac-bc0b-f7d857cc1992/content/images/2024/04/IMG_1172.png" alt="Buy Me A Coffee" height="80">
</a>
