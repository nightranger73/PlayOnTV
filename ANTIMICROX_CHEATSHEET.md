# AntiMicroX Mouse & Gamepad Cheatsheet (PWA Profile)

This cheatsheet documents all mouse, scroll, keyboard, volume, and launcher bindings configured in `assets/antimicrox_pwa.gamecontroller.amgp`, automatically loaded by **PlayOnTV** whenever you launch a Web App / PWA.

---

## Mouse & Cursor Controls

| Xbox Controller | PlayStation Controller | Generic / SDL Input | Action | Profile Details |
| :--- | :--- | :--- | :--- | :--- |
| **Left Stick** | **Left Stick (L3 axis)** | `stick 1` | **Move Mouse Cursor** | Cursor mode · Speed `38` · Deadzone `4500` |
| **Right Stick Up** | **Right Stick Up** | `stick 2` Up | **Mouse Wheel Up (Scroll Up)** | `mousebutton 4` · Deadzone `6000` |
| **Right Stick Down** | **Right Stick Down** | `stick 2` Down | **Mouse Wheel Down (Scroll Down)** | `mousebutton 5` · Deadzone `6000` |
| **A** | **Cross (×)** | `button 1` | **Left Mouse Click** | `mousebutton 1` |
| **Y** | **Triangle (△)** | `button 4` | **Right Mouse Click** | `mousebutton 3` |

---

## Keyboard, Media & Navigation Controls

| Xbox Controller | PlayStation Controller | Generic / SDL Input | Action | Mapped Key / Code |
| :--- | :--- | :--- | :--- | :--- |
| **D-Pad Up / Right / Down / Left** | **D-Pad ↑ / → / ↓ / ←** | `dpad 1` | **Arrow Keys** | `Up` / `Right` / `Down` / `Left` |
| **X** | **Square (□)** | `button 3` | **Confirm / Submit** | `Enter` (`Return`) |
| **B** | **Circle (○)** | `button 2` | **Cancel / Back / Exit Fullscreen** | `Esc` |
| **LB** | **L1** | `button 10` | **Scroll Page Up** | `Page Up` |
| **RB** | **R1** | `button 11` | **Scroll Page Down** | `Page Down` |
| **LT** | **L2** | `trigger 5` | **Volume Down** | `Media Volume Down` |
| **RT** | **R2** | `trigger 6` | **Volume Up** | `Media Volume Up` |

---

## Launcher Overlay & Exit Shortcuts (Active Inside Any PWA)

| Xbox Controller | PlayStation Controller | Fallback Combo / Remote | Action | Command Executed |
| :--- | :--- | :--- | :--- | :--- |
| **Start / Menu** | **Options** | **L3** (Left Stick click) · CEC **Yellow / Green / Info** | **Open 10-Foot Virtual Keyboard** | `PlayOnTV --virtual-keyboard` |
| **Xbox / Guide** | **PS Button** | **Hold Back + Start** (350 ms) · CEC **Exit / Stop / Home / Blue** | **Close Browser & Return to Launcher** | `PlayOnTV --kill-browser` |

> **Tip — Typing Passwords & URLs**: Move the cursor into a text field with **Left Stick** + **A** (Left Click), then press **Start / Options** (or **L3**) to pop up the 10-foot Virtual Keyboard. Use **SEND** to type into the browser or **SEND+↵** to type and submit immediately.

---

## Customizing Mouse Speed or Bindings

1. Open `assets/antimicrox_pwa.gamecontroller.amgp` in **AntiMicroX** (or edit the XML directly).
2. Adjust `<mouseSpeedX>38</mouseSpeedX>` and `<mouseSpeedY>38</mouseSpeedY>` under `<stick index="1">` to make cursor movement faster or slower on your TV resolution.
3. Keep `<path>__LAUNCHER_EXE__</path>` intact on `button 6` (`--kill-browser`) and `button 8` (`--virtual-keyboard`) — PlayOnTV replaces `__LAUNCHER_EXE__` at runtime with its own executable path before launching AntiMicroX.