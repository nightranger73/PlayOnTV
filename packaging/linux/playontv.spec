%global debug_package %{nil}
%{!?pkg_version: %define pkg_version 1.6.0}

Name:           playontv
Version:        %{pkg_version}
Release:        1%{?dist}
Summary:        10-foot TV launcher built in Lazarus/FPC (Qt6)
License:        CC0-1.0
URL:            https://github.com/nightranger73/PlayOnTV
Source0:        playontv.tar.gz

%if 0%{?suse_version}
Requires:       libQt6Pas.so.6()(64bit), libQt6Gui6, libX11-6
Recommends:     mpv, curl, rsvg-convert, libcec-utils, libXtst6, xdotool, wtype, ydotool, wireplumber, pulseaudio-utils, alsa-utils
%else
Requires:       qt6pas, qt6-qtbase-gui, libX11
Recommends:     mpv, curl, librsvg2-tools, cec-utils, libXtst, xdotool, wtype, ydotool, wireplumber, pulseaudio-utils, alsa-utils
%endif

%description
Fullscreen 10-foot media launcher for TVs optimized for remotes, gamepads,
and keyboards with native Live TV/IPTV player (Free-TV, iptv-org, FAST channels,
custom M3U/EPG), TV-friendly configuration, PWA web apps, built-in gamepad mouse
& keyboard emulation, and automatic input suspension.

%prep
%setup -q -n playontv-%{pkg_version}

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/share/playontv/assets
mkdir -p %{buildroot}/usr/share/playontv/locales
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/share/icons/hicolor/256x256/apps
mkdir -p %{buildroot}/usr/share/icons/hicolor/scalable/apps

install -m 755 bin/PlayOnTV %{buildroot}/usr/bin/playontv
if [ -d assets ]; then
  cp -a assets/* %{buildroot}/usr/share/playontv/assets/
fi
if [ -d locales ]; then
  cp -a locales/* %{buildroot}/usr/share/playontv/locales/
fi
if [ -f launcher_config.json ]; then
  install -m 644 launcher_config.json %{buildroot}/usr/share/playontv/launcher_config.json
fi
if [ -f GAMEPAD_MOUSE_CHEATSHEET.md ]; then
  install -m 644 GAMEPAD_MOUSE_CHEATSHEET.md %{buildroot}/usr/share/playontv/GAMEPAD_MOUSE_CHEATSHEET.md
fi
if [ -f README.md ]; then
  install -m 644 README.md %{buildroot}/usr/share/playontv/README.md
fi
install -m 644 packaging/linux/playontv.desktop %{buildroot}/usr/share/applications/playontv.desktop
if [ -f packaging/linux/icon.png ]; then
  install -m 644 packaging/linux/icon.png %{buildroot}/usr/share/icons/hicolor/256x256/apps/playontv.png
elif [ -f assets/app_icon.png ]; then
  install -m 644 assets/app_icon.png %{buildroot}/usr/share/icons/hicolor/256x256/apps/playontv.png
fi
if [ -f packaging/linux/icon.svg ]; then
  install -m 644 packaging/linux/icon.svg %{buildroot}/usr/share/icons/hicolor/scalable/apps/playontv.svg
elif [ -f assets/app_icon.svg ]; then
  install -m 644 assets/app_icon.svg %{buildroot}/usr/share/icons/hicolor/scalable/apps/playontv.svg
fi

rm -f rpm_files.list
echo "/usr/bin/playontv" >> rpm_files.list
echo "/usr/share/playontv" >> rpm_files.list
echo "/usr/share/applications/playontv.desktop" >> rpm_files.list
if [ -f %{buildroot}/usr/share/icons/hicolor/256x256/apps/playontv.png ]; then
  echo "/usr/share/icons/hicolor/256x256/apps/playontv.png" >> rpm_files.list
fi
if [ -f %{buildroot}/usr/share/icons/hicolor/scalable/apps/playontv.svg ]; then
  echo "/usr/share/icons/hicolor/scalable/apps/playontv.svg" >> rpm_files.list
fi

%files -f rpm_files.list
%license LICENSE.txt

%changelog
* Tue Dec 29 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.6.0-1
- PlayOnTV 1.6.0: Per-PWA hardware Picture Controls (Brightness, Contrast, Color Temperature 3500K-9500K via zwlr_gamma_control_manager_v1 / XRandR / Win32) with per-tile persistence, and OLED-friendly launcher inactivity screen dimmer with drifting clock & Settings UI

* Mon Dec 28 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.5.0-1
- PlayOnTV 1.5.0: Native Wayland Layer Shell (zwlr_layer_shell_v1) overlays & foreign-toplevel close (zwlr_foreign_toplevel_manager_v1), shared TInputManager eliminating HDMI-CEC restarts, Web Companion background routing fix, Live TV IPC/mpv reliability, and Linux IR/Wayland uinput diagnostics

* Mon Dec 28 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.4.5.2-1
- PlayOnTV 1.4.5.2: Fix Web Companion Quick Panel toggle & gamepad B handling over Live TV, fixed 1.5x1.5 uniform tiles in Favorites & Recent (Bento/Side Rail), and fix mpv Wayland Vulkan wp_color_manager_v1 crash (--gpu-api=opengl)

* Sun Dec 27 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.4.5-1
- PlayOnTV 1.4.5: Async channel logos in Live TV, Live TV context menu (Hold X), page scrolling (LB/RB), auto-retry & critical mpv/Windows ASS overlay fixes

* Sun Dec 27 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.4.3-1
- PlayOnTV 1.4.3: Live TV Picture controls (Brightness, Contrast, Color Temperature) in Quick Panel with persistent settings, improved Web Companion TV remote D-Pad

* Sun Dec 27 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.4.1-1
- PlayOnTV 1.4.1: Live TV favorites filter, Quick Panel over Live TV, Windows non-blocking IPC/EPG, Gamepad re-entrancy fix

* Sun Dec 27 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.4.0-1
- PlayOnTV 1.4.0 release (Qt6) with native Live TV / IPTV player, multi-provider & FAST channels

* Sat Dec 26 2026 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.3.0-1
- PlayOnTV 1.3.0 release (Qt6)

* Sun Dec 21 2025 PlayOnTV Maintainers <playontv@users.noreply.github.com> - 1.2.5-1
- PlayOnTV 1.2.5 release (Qt6)