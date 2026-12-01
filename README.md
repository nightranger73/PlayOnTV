# PlayOnTV

<img width="960" height="600" alt="screenshot_20261201_164003" src="https://github.com/user-attachments/assets/f351dab4-a624-4d1e-8a40-834ad83cb17d" />

A lightweight, native 10-foot TV launcher for **Windows** and **Linux**, designed for living-room navigation with TV remotes, gamepads, and keyboards.

## Features
- **10-Foot TV Interface**: Fullscreen tile grid with customizable categories, submenus, icons, and wallpapers.
- **Native App & Store Discovery**: Discovers installed applications on Linux and Windows (including Microsoft Store, Xbox, and PC Game Pass titles).
- **Web Apps (PWA) with Gamepad Mouse**: Launches web streaming apps in fullscreen kiosk mode with optional isolated or shared browser profiles and automatic [**AntiMicroX**](https://github.com/AntiMicroX/antimicrox) gamepad-to-mouse control.
- **10-Foot Virtual Keyboard**: Built-in on-screen keyboard for typing logins, passwords, and URLs without leaving the couch.
- **Remote, Gamepad & HDMI-CEC**: Supports USB/Bluetooth/air-mouse remotes, XInput/Linux gamepads, and optional TV remote control via HDMI-CEC (`libcec`).
- **Autostart at Boot**: Optional automatic startup on Windows and Linux, configurable both during installation and from in-app Settings.
- **Multi-Language UI**: Automatic system language detection with support for English, Italian, French, German, and Spanish.

<img width="430" height="300" alt="screenshot_20261201_163853" src="https://github.com/user-attachments/assets/94774d8a-bd1f-4a7a-a05b-400aa2ca8075" />
<img width="430" height="300" alt="screenshot_20261201_164333" src="https://github.com/user-attachments/assets/3a38aaec-8438-40dc-890a-82b2b7f759e3" />
<img width="430" height="300" alt="screenshot_20261201_164324" src="https://github.com/user-attachments/assets/5ee3b1c2-3256-412c-9a12-9d063e8bf208" />
<img width="1920" height="1200" alt="screenshot_20261201_164916" src="https://github.com/user-attachments/assets/91ac2014-903d-4e74-93f2-2f654136991b" />

## Installation
Download the latest package for your system from the **Releases** page:
- **Windows**: `PlayOnTV-Setup-*-win64.exe` (includes optional autostart at login).
- **Debian / Ubuntu**: `PlayOnTV-*-linux-amd64.deb`.
- **Universal Linux**: `PlayOnTV-*-x86_64.AppImage` (portable, bundles Qt5 libraries and plugins).
- **Fedora / openSUSE**: `PlayOnTV-*-fedora.x86_64.rpm` or `PlayOnTV-*-opensuse.x86_64.rpm`.
- **Arch Linux**: Build directly using `packaging/arch/PKGBUILD`.

## Controls & Shortcuts
- **Arrows / D-Pad + Enter / A**: Navigate tiles (press **Up** from the first row to focus category tabs) and launch apps, open submenus, or trigger **Add App**.
- **Q / E**, **Tab**, **LB / RB**, or **CH- / CH+**: Switch category tabs.
- **M**: Open the Add / Edit dialog (**Application**, **URL / PWA**, **Submenu**).
- **Delete**: Remove selected item · **C**: New Category · **S**: Settings.
- **P**: Power Menu (**0** Exit App, **1** Reboot, **2** Power Off, **3 / Esc** Cancel).
- **CLI Utilities**:
  - `PlayOnTV --kill-browser` (or `-k`): Closes the active PWA/external app and returns focus to PlayOnTV.
  - `PlayOnTV --virtual-keyboard` (or `--osk`): Opens the 10-foot Virtual Keyboard over the active window.

## AntiMicroX Mouse & Gamepad Cheatsheet (PWA Mode)

When launching a Web App / PWA, PlayOnTV automatically starts [**AntiMicroX**](https://github.com/AntiMicroX/antimicrox) (if installed) using `assets/antimicrox_pwa.gamecontroller.amgp`. See also the printable guide in [`ANTIMICROX_CHEATSHEET.md`](ANTIMICROX_CHEATSHEET.md).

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
| **Start / Options** (or **L3**) | **10-Foot Virtual Keyboard** | Opens Virtual Keyboard (`!@#`, `***`, `SEND+↵`) |
| **Guide / PS** (or **Hold Back+Start**) | **Close Browser & Return** | Closes browser and restores PlayOnTV |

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
- **Localization**: Language files live in `locales/` (`en`, `it`, `fr`, `de`, `es`). Defaults to automatic OS language detection with English fallback; override anytime in **Settings [S]**.

## Building from Source
PlayOnTV is built with **Lazarus / Free Pascal**:
- **Windows**: `lazbuild --build-mode=Release PlayOnTV.lpi` (no external runtime DLLs required; optional Pulse-Eight `libCEC` for HDMI-CEC).
- **Linux (Qt6 — Arch / Fedora / openSUSE)**: `lazbuild --widgetset=qt6 --build-mode=Release PlayOnTV.lpi` (requires `lazarus-lcl-qt6` on Fedora/openSUSE, `qt6pas`, `qt6-base`, `libx11`).
- **Linux (Qt5 — Debian / Ubuntu)**: `lazbuild --widgetset=qt5 --build-mode=Release PlayOnTV.lpi` (requires `libqt5pas1`, Qt5, `libx11-6`).
- **Optional Linux Tools**: `curl` (or `wget`), `librsvg2-bin` / `librsvg` (SVG icons), `cec-utils` (HDMI-CEC), `antimicrox` (PWA gamepad mouse), `xdotool` (X11) / `wtype` or `ydotool` (Wayland) for Virtual Keyboard input.
