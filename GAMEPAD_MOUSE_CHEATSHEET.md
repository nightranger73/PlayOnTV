# Built-in Gamepad & TV Remote Mouse Cheatsheet

**TeleBento** includes a native 60 Hz **Gamepad** and **TV Remote (HDMI-CEC & IR/USB)** mouse, keyboard, and per-site media control engine — no external mapper or helper process required. It activates automatically for Web Apps / PWAs and can also be enabled per-tile for any Native App in the **Add / Edit** dialog.

---

## Gamepad — Mouse & Cursor Controls

| Xbox Controller | PlayStation Controller | Action | Details |
| :--- | :--- | :--- | :--- |
| **Left Stick** | **Left Stick** | **Move Mouse Cursor** | Smooth quadratic acceleration · Deadzone `4500` |
| **Right Stick Up / Down** | **Right Stick Up / Down** | **Mouse Wheel Scroll** | Continuous vertical scroll · Deadzone `6500` |
| **A** | **Cross (×)** | **Left Mouse Button** | Supports click, hold & drag |
| **Y** *(generic sites)* | **Triangle (△)** | **Right Mouse Button** | Context menu click & hold *(on streaming profiles, see Smart Controls below)* |

---

## Gamepad — Keyboard, Navigation & Volume Controls

| Xbox Controller | PlayStation Controller | Action (Generic Sites) | Action (Streaming Site Profiles) |
| :--- | :--- | :--- | :--- |
| **D-Pad ↑ / → / ↓ / ←** | **D-Pad ↑ / → / ↓ / ←** | **Arrow Keys** (`Up/Right/Down/Left`) | **Arrow Keys** *(ideal for YouTube TV 10-foot)* |
| **X** *(tap)* | **Square (□)** *(tap)* | **Enter** (`Return`) | **Enter** *(preserves YouTube TV & D-Pad confirm)* |
| **X** *(hold 450 ms)* | **Square (□)** *(hold 450 ms)* | — | **Fullscreen** (`F`) |
| **Y** *(tap)* | **Triangle (△)** *(tap)* | **Right Mouse Click** | **Play / Pause** (`Space` or YouTube `K`) |
| **Y** *(hold 450 ms)* | **Triangle (△)** *(hold 450 ms)* | **Right Mouse Hold** | **Skip Intro / Next Video / Theater** |
| **B** | **Circle (○)** | **Escape** (`Esc`) | **Escape / Back / Exit Fullscreen** |
| **LB** | **L1** | **Page Up** | **Seek Back (−10s)** (`Left` or YouTube `J`) |
| **RB** | **R1** | **Page Down** | **Seek Forward (+10s)** (`Right` or YouTube `L`) |
| **LT / RT** | **L2 / R2** | **Volume Down / Up** | **Volume Down / Up** (auto-repeat) |

---

## Per-Site Smart Control Profiles

TeleBento automatically detects the active streaming platform from the tile URL (or you can pick a profile manually in the Tile Editor / Web Companion) and maps Gamepad, TV Remote media buttons, and the **Web Companion Player Controls** bar to each site's native shortcuts:

| Site Profile | Play / Pause | Seek −10s / +10s | Skip / Next / Mode | Subtitles | Fullscreen | Mute |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Netflix** | `Space` | `←` / `→` | **Skip Intro** (`S`) | `C` | `F` | `M` |
| **YouTube** | `K` | `J` / `L` | **Next Video** (`Shift+N`) | `C` | `F` | `M` |
| **Prime Video** | `Space` | `←` / `→` | **Skip Intro** (`S`) | `C` | `F` | `M` |
| **Disney+** | `Space` | `←` / `→` | **Skip Intro** (`S`) | `C` | `F` | `M` |
| **Twitch** | `Space` | `←` / `→` | **Theater Mode** (`Alt+T`) | `C` | `F` | `M` |
| **Plex / Jellyfin** | `Space` | `←` / `→` | **Next** (`Shift+N`) | `L` | `F` | `M` |
| **Generic Player** | `Space` | `←` / `→` | `S` | `C` | `F` | `M` |

---

## TV Remote (HDMI-CEC & IR / USB) Controls

| TV Remote Button (CEC / IR) | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Arrows (↑ / ↓ / ← / →)** | **Move Mouse Cursor** | Exact **16 px** step on single tap; gentle hold acceleration up to **36–44 px** |
| **CH+ / Page Up** | **Scroll Page Up** | Vertical mouse wheel scroll up (+3 notches) |
| **CH- / Page Down** | **Scroll Page Down** | Vertical mouse wheel scroll down (−3 notches) |
| **OK / Select / Enter** | **Left Mouse Click** | Clicks the link/button under cursor *(typing on a physical keyboard keeps Enter normal for 2.5s)* |
| **Red / Menu / F2** | **Right Mouse Click** | Opens context menu |
| **Back / Return** | **Escape / Back** | Exit fullscreen video or go back |
| **Play / Pause** | **Play / Pause** | Uses active site profile shortcut |
| **Rewind / Fast Forward** | **Seek −10s / +10s** | Uses active site profile shortcut |
| **Next / Skip** | **Skip Intro / Next / Theater** | Uses active site profile shortcut |
| **Subtitle** | **Toggle Subtitles** | Uses active site profile shortcut on streaming sites |
| **Mute** | **Mute Video** | Uses active site profile shortcut |
| **Yellow / Green / Info / F3 / F4** | **10-Foot Virtual Keyboard** | Opens on-screen keyboard over the browser |
| **Sound Select / Top Menu / Setup Menu / F9** | **Right-Side Quick Menu** | Volume, audio output, per-PWA Picture Controls, CPU/GPU telemetry, Close App |
| **Home / Root Menu** | **Home Hand-off (Configurable)** | Closes active app or returns to TeleBento keeping app open (**Settings → System**) |
| **Exit / Stop / Blue / F1** | **Close App & Return** | Closes browser/app and restores TeleBento |
| **F8** *(IR / Keyboard)* | **Toggle Remote Mouse** | Temporarily switch between Remote Mouse and raw arrow keys |

---

## Launcher Overlay & Exit Shortcuts

| Xbox Controller | PlayStation Controller | Fallback Combo / Remote | Action |
| :--- | :--- | :--- | :--- |
| **Start / Menu** (quick tap) | **Options** (quick tap) | **L3** (Left Stick click) · Remote **Yellow / Green / Info / F3 / F4** | **Open 10-Foot Virtual Keyboard** |
| **Back / Select** (quick tap) | **Share / Create** (quick tap) | **R3** (Right Stick click) · Keyboard/Remote **F9 / Sound Select / Top Menu / Setup Menu** | **Open Right-Side Quick Menu** *(Audio, Volume, Picture Controls, Telemetry, Close App)* |
| **Xbox / Guide** | **PS Button** | **Hold Back + Start** (350 ms) · Remote **Exit / Stop / Blue / F1** | **Close App / Browser & Return to TeleBento** |
| **Hold Back + Start** (1 s in native game) | **Hold Share + Options** (1 s) | Remote **Home / Root Menu** *(when set to Return)* | **Return to TeleBento** *(keeps background app open)* |

> **Tip — Typing Passwords & URLs**: Move the cursor into a text field with **Left Stick** + **A** (or TV Remote **Arrows** + **OK**), then press **L3** / **Start** / **Yellow** to open the 10-foot Virtual Keyboard — or simply type/paste from your smartphone using the **LAN Web Companion**.

---

## Platform Backends (Zero External Dependencies)

- **Windows**: Native Win32 `SendInput` + lightweight `WH_KEYBOARD_LL` remote hook (active only in PWA mouse mode; ignores `Ctrl/Alt/Shift` shortcuts and injected gamepad keys).
- **Linux (X11)**: Native X11 `XTest` (`libXtst.so.6`) + root-window `XGrabKey` for IR/USB remotes, plus `cec-client` for HDMI-CEC.
- **Linux (Wayland)**: Native kernel `/dev/uinput` virtual mouse & keyboard + automatic `evdev` IR/Remote reader (`/dev/input/event*`) and `cec-client` for HDMI-CEC (ensure your user is in the `input` group with udev rule: `KERNEL=="uinput", GROUP="input", MODE="0660"`).
