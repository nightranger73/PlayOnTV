# PlayOnTV (Lazarus / Free Pascal)

## Remote Control (HID + Optional HDMI-CEC) & AntiMicroX PWA Support
- **USB / Bluetooth / Air-Mouse Remotes (HID)**: Work natively without extra DLLs (`VK_MEDIA_PLAY_PAUSE`, `VK_BROWSER_BACK`, Arrow keys, F1..F4, `VK_SLEEP`).
- **Tab Navigation**: Use **LB / RB** on a gamepad, **CH- / CH+** or **PageUp / PageDown** on a remote, **Q / E** or **Tab** on a keyboard, or press **Up** from the first grid row to move directly across tabs with **Left / Right**.
- **TV Remote via HDMI-CEC (`libcec` / `cec-client`)**: `uInputManager.pas` automatically detects `cec-client` when available. For **Kodi** or native apps, `cec-client` stops so the app has exclusive control; for **PWAs**, it keeps listening for **Exit / Stop / Home / Blue** to close the kiosk browser and return to the launcher.
- **Automatic AntiMicroX for PWAs**: When launching a Web App / PWA, if `antimicrox` is installed, it starts automatically alongside the browser with `assets/antimicrox_pwa.gamecontroller.amgp`.

## AntiMicroX Mouse & Gamepad Cheatsheet (PWA Mode)

See also the standalone printable guide in [`ANTIMICROX_CHEATSHEET.md`](ANTIMICROX_CHEATSHEET.md).

| Gamepad Control (Xbox / PlayStation) | Action in Browser / PWA | Details |
| :--- | :--- | :--- |
| **Left Stick** | **Move Mouse Cursor** | Speed `38`, deadzone `4500` |
| **Right Stick Up / Down** | **Mouse Scroll Up / Down** | Mouse wheel up/down, deadzone `6000` |
| **A / Cross (×)** | **Left Mouse Click** | Primary click |
| **Y / Triangle (△)** | **Right Mouse Click** | Context menu click |
| **D-Pad** | **Arrow Keys** | `Up / Right / Down / Left` |
| **X / Square (□)** | **Enter** | Submit / Play / Select |
| **B / Circle (○)** | **Escape** | Back / Close modal / Exit fullscreen |
| **LB / L1** · **RB / R1** | **Page Up / Page Down** | Fast page navigation |
| **LT / L2** · **RT / R2** | **Volume Down / Volume Up** | System media volume keys |
| **Start / Options** (or **L3**) | **10-Foot Virtual Keyboard** | Runs `--virtual-keyboard` (`!@#`, `***`, `SEND+↵`) |
| **Guide / PS** (or **Hold Back+Start**) | **Close Browser & Return** | Runs `--kill-browser` and restores launcher focus |

## User Data, Template Config & Assets
- **Bundled Read-Only Template**: During installation, the template `launcher_config.json` and default `assets/` are installed alongside the app (`{app}` on Windows Inno Setup, `/usr/share/playontv/` on Linux packages, or the project root when running from `bin/`).
- **Per-User Data Folder (Seeded at Install & First Launch)**:
  - **Windows**: `%APPDATA%\PlayOnTV\` (`launcher_config.json`, `assets/`, `assets/pwa_icons/`, `assets/custom_icons/`, `assets/wallpapers/`, `pwa_profiles/`). The Windows Inno Setup installer installs `launcher_config.json` and `assets/` directly into `{userappdata}\PlayOnTV` (without overwriting existing user files), and first launch also seeds them automatically via Win32 `SHGetFolderPathW(CSIDL_APPDATA)`.
  - **Linux**: `~/.config/PlayOnTV/` (or `$XDG_CONFIG_HOME/PlayOnTV/`).
  - On first launch, bundled `assets/` and the template `launcher_config.json` are copied into the user data folder automatically. Downloaded PWA icons, custom browsed icons, and custom wallpapers are stored inside the user data `assets/` folder so app updates never overwrite your customizations.

## PWA Browser Profile Mode (Isolated vs. Shared for VPN / Addons)
- Each Web App / PWA item lets you choose **Browser Profile Mode**:
  - **Isolated Profile** (default): Launches the browser with a dedicated profile under `<UserData>/pwa_profiles/` for a clean app session.
  - **Shared Default Profile**: Launches without `--user-data-dir` / `--no-remote --profile` so the PWA reuses your normal browser profile, keeping pre-enabled **VPN extensions**, addons, and active logins intact.

## Autostart at System Boot (Windows & Linux)
- **In-App Settings (`Settings [S]`)**: Toggle **Start automatically at system boot** anytime directly from the 10-foot Settings dialog:
  - **Windows**: Manages `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\PlayOnTV`.
  - **Linux**: Manages `~/.config/autostart/playontv.desktop` (automatically preserves `$APPIMAGE` path for AppImages, and writes a per-user `Hidden=true` override if a system-wide `/etc/xdg/autostart/playontv.desktop` was installed by a package, requiring no root permissions).
- **During Installation**:
  - **Windows Installer (Inno Setup)**: Includes a localized **"Start PlayOnTV automatically when Windows starts"** task checkbox in the wizard (automatically wired in `.github/workflows/release.yml`).
  - **Linux Packages (`.deb`, Fedora/openSUSE `.rpm`, Arch `PKGBUILD`)**: Install `/etc/xdg/autostart/playontv.desktop` automatically so the launcher starts at desktop login (and can be toggled off per-user in Settings).

## Linux Dependencies & Windows DLLs
- **Linux**:
  - **Arch Linux / Fedora / openSUSE (Qt6)**: Build with `lazbuild --widgetset=qt6 --build-mode=Release PlayOnTV.lpi`; runtime dependencies: `qt6pas`, `qt6-base`, `libx11`.
  - **Debian / Ubuntu (Qt5 + AppImage)**: Build with `lazbuild --widgetset=qt5 --build-mode=Release PlayOnTV.lpi`; runtime dependencies: `libqt5pas1`, Qt5 (`libqt5widgets5`/`gui5`), `libx11-6`. The **AppImage** bundles Qt5 libraries, `libQt5Pas`, `xcb`/`wayland` plugins, and automatically configures `QT_PLUGIN_PATH` and `QT_QPA_PLATFORM` inside `AppRun`.
  - **Optional**: `curl` (or `wget` fallback, for HTTPS PWA icon fetching), `librsvg2-bin` / `librsvg` (`.svg` desktop icons), `cec-utils` / `libcec` (HDMI-CEC), `antimicrox` (gamepad profiles for PWAs), `xdotool` (X11) / `wtype` / `ydotool` (Wayland) to inject text from the Virtual Keyboard directly into browsers.
- **Windows**:
  - Zero mandatory external DLLs: UI, Gamepad, HID Remote, Virtual Keyboard text injection (`SendInput` native Win32), and **HTTPS PWA Icon Fetching** (uses Windows' built-in `System32\curl.exe` with native Schannel TLS — no `libeay32.dll`, `ssleay32.dll`, or OpenSSL DLLs required).
  - **HDMI-CEC TV**: Optional via **Pulse-Eight libCEC** (`cec-client.exe` + `libcec.dll`) in PATH or next to the executable.

## Localization (External JSON Catalogs)
- **Supported Languages**: English (`en`), Italian (`it`), French (`fr`), German (`de`), and Spanish (`es`), loaded from external JSON files in `locales/` (`locales/en.json`, `locales/it.json`, etc.).
- **System Language Detection & Fallback**: By default (`"language": "auto"` in `launcher_config.json`), the launcher detects the OS language (`GetUserDefaultUILanguage` on Windows, `LC_ALL` / `LC_MESSAGES` / `LANG` on Linux) and automatically falls back to **English (`en`)** for unsupported locales. You can also override it anytime from **Settings [S]**.

## GitHub Release (.github/workflows/release.yml) & Arch AUR (PKGBUILD)
1. Extract the ZIP to the root of your GitHub repository (keeping `.github/workflows/release.yml`, `packaging/`, `assets/`, `locales/`, `ANTIMICROX_CHEATSHEET.md`, and `.pas`/`.lpi`/`.lfm` sources).
2. Push a git tag (e.g. `git tag v1.3.0 && git push --tags`) or trigger the workflow manually under **Actions** to build `.deb`, `.rpm` (Fedora + openSUSE), `.AppImage`, and the **Windows Installer (`.exe`)**.
3. For **Arch Linux (AUR)**, use `packaging/arch/PKGBUILD` (`pkgname=playontv-git`) and replace `YOUR-USERNAME` with your GitHub username.

## Keyboard & CLI Shortcuts
- `PlayOnTV --kill-browser` (or `-k`): Immediately closes the active PWA/external app and restores focus to the launcher (useful for compositor hotkeys, remotes, or AntiMicroX).
- `PlayOnTV --virtual-keyboard` (or `--osk`): Opens the 10-foot Virtual Keyboard over the browser to type credentials and send them to the active window.
- **Arrows + Enter**: Navigate tiles (press **Up** from the top row to select tabs) and launch items, open submenus, or trigger **Add App**
- **M**: 10-foot configuration dialog (3 tabs: **Application**, **URL / PWA**, **Submenu**)
- **Delete**: Remove selected item · **C**: New Category · **S**: Settings
- **Q / E** or **Tab / LB / RB / CH-/CH+**: Switch tab
- **P**: Power Menu (**0** Exit App, **1** Reboot, **2** Power Off, **3 / Esc** Cancel)