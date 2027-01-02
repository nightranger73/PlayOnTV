%global debug_package %{nil}
%{!?pkg_version: %define pkg_version 1.7.5}

Name:           telebento
Version:        %{pkg_version}
Release:        1%{?dist}
Summary:        10-foot TV launcher built in Lazarus/FPC (Qt6)
License:        CC0-1.0
URL:            https://github.com/nightranger73/TeleBento
Source0:        telebento.tar.gz
Obsoletes:      playontv <= 1.6.0
Conflicts:      playontv

%if 0%{?suse_version}
Requires:       libQt6Pas.so.6()(64bit), libQt6Gui6, libX11-6
Recommends:     mpv, curl, rsvg-convert, libcec-utils, libXtst6, xdotool, wtype, ydotool, wireplumber, pulseaudio-utils, alsa-utils
Suggests:       gamescope
%else
Requires:       qt6pas, qt6-qtbase-gui, libX11
Recommends:     mpv, curl, librsvg2-tools, cec-utils, libXtst, xdotool, wtype, ydotool, wireplumber, pulseaudio-utils, alsa-utils
Suggests:       gamescope
%endif

%description
Fullscreen 10-foot media launcher for TVs optimized for remotes, gamepads,
and keyboards with native Live TV/IPTV player (Free-TV, iptv-org, FAST channels,
custom M3U/EPG), TV-friendly configuration, PWA web apps, built-in gamepad mouse
& keyboard emulation, and automatic input suspension.

%prep
%setup -q -n telebento-%{pkg_version}

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/share/telebento/assets
mkdir -p %{buildroot}/usr/share/telebento/locales
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/share/icons/hicolor/256x256/apps
mkdir -p %{buildroot}/usr/share/icons/hicolor/scalable/apps

install -m 755 bin/TeleBento %{buildroot}/usr/bin/telebento
if [ -f packaging/linux/telebento-session ]; then
  install -m 755 packaging/linux/telebento-session %{buildroot}/usr/bin/telebento-session
fi
if [ -f packaging/linux/telebento-wayland-session.desktop ]; then
  install -m 644 packaging/linux/telebento-wayland-session.desktop %{buildroot}/usr/share/telebento/telebento-wayland-session.desktop
fi
if [ -d assets ]; then
  cp -a assets/* %{buildroot}/usr/share/telebento/assets/
fi
if [ -d locales ]; then
  cp -a locales/* %{buildroot}/usr/share/telebento/locales/
fi
if [ -f launcher_config.json ]; then
  install -m 644 launcher_config.json %{buildroot}/usr/share/telebento/launcher_config.json
fi
if [ -f GAMEPAD_MOUSE_CHEATSHEET.md ]; then
  install -m 644 GAMEPAD_MOUSE_CHEATSHEET.md %{buildroot}/usr/share/telebento/GAMEPAD_MOUSE_CHEATSHEET.md
fi
if [ -f README.md ]; then
  install -m 644 README.md %{buildroot}/usr/share/telebento/README.md
fi
install -m 644 packaging/linux/telebento.desktop %{buildroot}/usr/share/applications/telebento.desktop
if [ -f packaging/linux/icon.png ]; then
  install -m 644 packaging/linux/icon.png %{buildroot}/usr/share/icons/hicolor/256x256/apps/telebento.png
elif [ -f assets/app_icon.png ]; then
  install -m 644 assets/app_icon.png %{buildroot}/usr/share/icons/hicolor/256x256/apps/telebento.png
fi
if [ -f packaging/linux/icon.svg ]; then
  install -m 644 packaging/linux/icon.svg %{buildroot}/usr/share/icons/hicolor/scalable/apps/telebento.svg
elif [ -f assets/app_icon.svg ]; then
  install -m 644 assets/app_icon.svg %{buildroot}/usr/share/icons/hicolor/scalable/apps/telebento.svg
fi

rm -f rpm_files.list
echo "/usr/bin/telebento" >> rpm_files.list
if [ -f %{buildroot}/usr/bin/telebento-session ]; then
  echo "/usr/bin/telebento-session" >> rpm_files.list
fi
echo "/usr/share/telebento" >> rpm_files.list
echo "/usr/share/applications/telebento.desktop" >> rpm_files.list
if [ -f %{buildroot}/usr/share/icons/hicolor/256x256/apps/telebento.png ]; then
  echo "/usr/share/icons/hicolor/256x256/apps/telebento.png" >> rpm_files.list
fi
if [ -f %{buildroot}/usr/share/icons/hicolor/scalable/apps/telebento.svg ]; then
  echo "/usr/share/icons/hicolor/scalable/apps/telebento.svg" >> rpm_files.list
fi

%files -f rpm_files.list
%license LICENSE.txt

%changelog
* Wed Dec 30 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.7.5-1
- TeleBento 1.7.5: Add Open Browser (Add-ons / Profile) button in the URL/PWA tile editor to install extensions (e.g. uBlock Origin Lite, SponsorBlock, Consent-O-Matic) and manage logins directly in each tile's exact browser profile, plus updated README, Gamepad/Remote cheatsheet, and full user Wiki

* Tue Dec 29 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.7.2-1
- TeleBento 1.7.2: Per-site Smart Control Profiles (Auto-detected or per-tile for Netflix, YouTube, Prime Video, Disney+, Twitch, Plex/Jellyfin) with automatic Web Companion Player Controls bar and native shortcut bindings for Gamepad, Linux IR, HDMI-CEC, and Windows media remotes

* Tue Dec 29 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.7.0-1
- TeleBento 1.7.0: Configurable Home button hand-off (Close active app or Return to launcher keeping app open) for HDMI-CEC/IR/Windows remotes, reduced desktop flash on app exit, and optional Linux Wayland HTPC session powered by gamescope (disabled by default, toggleable in Settings -> System)

* Tue Dec 29 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.6.5-1
- TeleBento 1.6.5: Rebrand from PlayOnTV to TeleBento with automatic config/profile migration and package replacements (AUR/DEB/RPM/Inno Setup), Web Companion Send-to-TV (Browser/Smart TV/MPV + Save as Tile), and per-tile PWA User-Agent presets including Smart TV 10-foot (YouTube TV)

* Tue Dec 29 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.6.0-1
- TeleBento 1.6.0: Per-PWA hardware Picture Controls (Brightness, Contrast, Color Temperature 3500K-9500K via zwlr_gamma_control_manager_v1 / XRandR / Win32) with per-tile persistence, and OLED-friendly launcher inactivity screen dimmer with drifting clock & Settings UI

* Mon Dec 28 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.5.0-1
- TeleBento 1.5.0: Native Wayland Layer Shell (zwlr_layer_shell_v1) overlays & foreign-toplevel close (zwlr_foreign_toplevel_manager_v1), shared TInputManager eliminating HDMI-CEC restarts, Web Companion background routing fix, Live TV IPC/mpv reliability, and Linux IR/Wayland uinput diagnostics

* Mon Dec 28 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.4.5.2-1
- TeleBento 1.4.5.2: Fix Web Companion Quick Panel toggle & gamepad B handling over Live TV, fixed 1.5x1.5 uniform tiles in Favorites & Recent (Bento/Side Rail), and fix mpv Wayland Vulkan wp_color_manager_v1 crash (--gpu-api=opengl)

* Sun Dec 27 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.4.5-1
- TeleBento 1.4.5: Async channel logos in Live TV, Live TV context menu (Hold X), page scrolling (LB/RB), auto-retry & critical mpv/Windows ASS overlay fixes

* Sun Dec 27 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.4.3-1
- TeleBento 1.4.3: Live TV Picture controls (Brightness, Contrast, Color Temperature) in Quick Panel with persistent settings, improved Web Companion TV remote D-Pad

* Sun Dec 27 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.4.1-1
- TeleBento 1.4.1: Live TV favorites filter, Quick Panel over Live TV, Windows non-blocking IPC/EPG, Gamepad re-entrancy fix

* Sun Dec 27 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.4.0-1
- TeleBento 1.4.0 release (Qt6) with native Live TV / IPTV player, multi-provider & FAST channels

* Sat Dec 26 2026 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.3.0-1
- TeleBento 1.3.0 release (Qt6)

* Sun Dec 21 2025 TeleBento Maintainers <telebento@users.noreply.github.com> - 1.2.5-1
- TeleBento 1.2.5 release (Qt6)