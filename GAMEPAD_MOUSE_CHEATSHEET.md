# Built-in Gamepad & TV Remote Mouse Cheatsheet

**TeleBento** includes a native 60 Hz **Gamepad** and **TV Remote (HDMI-CEC & IR/USB)** mouse & keyboard emulation engine — no external mapper or helper process required. It activates automatically for Web Apps / PWAs and can also be enabled per-tile for any Native App in the **Add / Edit** dialog.

---

## Gamepad — Mouse & Cursor Controls

| Xbox Controller | PlayStation Controller | Action | Details |
| :--- | :--- | :--- | :--- |
| **Left Stick** | **Left Stick** | **Move Mouse Cursor** | Smooth quadratic acceleration · Deadzone `4500` |
| **Right Stick Up / Down** | **Right Stick Up / Down** | **Mouse Wheel Scroll** | Continuous vertical scroll · Deadzone `6500` |
| **A** | **Cross (×)** | **Left Mouse Button** | Supports click, hold & drag |
| **Y** | **Triangle (△)** | **Right Mouse Button** | Context menu click & hold |

---

## Gamepad — Keyboard, Media & Navigation Controls

| Xbox Controller | PlayStation Controller | Action | Mapped Key |
| :--- | :--- | :--- | :--- |
| **D-Pad Up / Right / Down / Left** | **D-Pad ↑ / → / ↓ / ←** | **Arrow Keys** | `Up` / `Right` / `Down` / `Left` |
| **X** | **Square (□)** | **Confirm / Submit** | `Enter` (`Return`) |
| **B** | **Circle (○)** | **Cancel / Back / Exit Fullscreen** | `Esc` |
| **LB** | **L1** | **Scroll Page Up** | `Page Up` |
| **RB** | **R1** | **Scroll Page Down** | `Page Down` |
| **LT** | **L2** | **Volume Down** | `Media Volume Down` (auto-repeat) |
| **RT** | **R2** | **Volume Up** | `Media Volume Up` (auto-repeat) |

---

## TV Remote (HDMI-CEC & IR / USB) — Mouse & Scroll Controls

| TV Remote Button (CEC / IR) | Action in Browser / App | Details |
| :--- | :--- | :--- |
| **Arrows (↑ / ↓ / ← / →)** | **Move Mouse Cursor** | Exact **16 px** step on single tap; gentle hold acceleration up to **36–44 px** |
| **CH+ / Page Up** | **Scroll Page Up** | Vertical mouse wheel scroll up (+3 notches) |
| **CH- / Page Down** | **Scroll Page Down** | Vertical mouse wheel scroll down (-3 notches) |
| **OK / Select / Enter** | **Left Mouse Click** | Clicks the link/button under cursor *(typing on a physical keyboard keeps Enter normal for 2.5s)* |
| **Red / Menu / F2** | **Right Mouse Click** | Opens context menu |
| **Back / Return** | **Escape / Back** | Exit fullscreen video or go back |
| **Yellow / Green / Info / F3 / F4** | **10-Foot Virtual Keyboard** | Opens on-screen keyboard over the browser |
| **Exit / Stop / Home / Blue / F1** | **Close App & Return** | Closes browser/app and restores TeleBento |
| **F8** *(IR / Keyboard)* | **Toggle Remote Mouse** | Temporarily switch between Remote Mouse and raw arrow keys |

---

## Launcher Overlay & Exit Shortcuts

| Xbox Controller | PlayStation Controller | Fallback Combo / Remote | Action |
| :--- | :--- | :--- | :--- |
| **Start / Menu** (quick tap) | **Options** (quick tap) | **L3** (Left Stick click) · Remote **Yellow / Green / Info / F3 / F4** | **Open 10-Foot Virtual Keyboard** |
| **Back / Select** (quick tap) | **Share / Create** (quick tap) | **R3** (Right Stick click) · Keyboard/Remote **F9 / Sound Select / Top Menu / Setup Menu** | **Open Right-Side Quick Menu** *(Audio output, Volume/Mute, CPU/GPU Telemetry, Close PWA)* |
| **Xbox / Guide** | **PS Button** | **Hold Back + Start** (350 ms) · Remote **Exit / Stop / Home / Blue / F1** | **Close App / Browser & Return to TeleBento** |

> **Tip — Typing Passwords & URLs**: Move the cursor into a text field with **Left Stick** + **A** (or TV Remote **Arrows** + **OK**), then press **L3** / **Start** / **Yellow** to pop up the 10-foot Virtual Keyboard. Use **SEND** to type into the browser or **SEND+↵** to type and submit immediately.

---

## Platform Backends (Zero External Dependencies)

- **Windows**: Native Win32 `SendInput` + lightweight `WH_KEYBOARD_LL` remote hook (active only in PWA mouse mode; ignores `Ctrl/Alt/Shift` shortcuts and injected gamepad keys).
- **Linux (X11)**: Native X11 `XTest` (`libXtst.so.6`) + root-window `XGrabKey` for IR/USB remotes, plus `cec-client` for HDMI-CEC.
- **Linux (Wayland)**: Native kernel `/dev/uinput` virtual mouse & keyboard + automatic `evdev` IR/Remote reader (`/dev/input/event*`) and `cec-client` for HDMI-CEC (ensure your user is in the `input` group with udev rule: `KERNEL=="uinput", GROUP="input", MODE="0660"`).