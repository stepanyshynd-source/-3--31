#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln):
#   bash publish.sh                      # зібрати для всіх платформ
#   bash publish.sh osx-arm64 win-x64    # лише вказані
#
# Результат — архіви в папці publish/ (self-contained: .NET на цільовому комп'ютері не потрібен).
set -e
[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }

APP=src/SystemMonitor.App
OUT=publish
APP_NAME="SystemMonitor.App"   # назва виконуваного файлу = назва збірки

if [ $# -gt 0 ]; then RIDS=("$@"); else RIDS=(osx-arm64 osx-x64 win-x64 linux-x64); fi

rm -rf "$OUT"
mkdir -p "$OUT"

# Пакує .NET-публікацію macOS у стандартний бандл .app
make_mac_app() {
  local rid=$1
  local src="$OUT/$rid/SystemMonitor"
  local app="$OUT/$rid/SystemMonitor.app"

  mkdir -p "$app/Contents/MacOS"
  cp -R "$src/." "$app/Contents/MacOS/"

  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>System Monitor</string>
  <key>CFBundleDisplayName</key><string>System Monitor</string>
  <key>CFBundleIdentifier</key><string>ua.coursework.systemmonitor</string>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

  # Ad-hoc підпис: на Apple Silicon непідписані бінарники macOS не запускає
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$app" >/dev/null 2>&1 || echo "  (codesign не вдався — не критично для запуску на цьому Mac)"
  fi

  (cd "$OUT/$rid" && zip -qr "../SystemMonitor-$rid.zip" "SystemMonitor.app")
}

for rid in "${RIDS[@]}"; do
  echo "=== Публікація: $rid ==="
  dotnet publish "$APP" -c Release -r "$rid" --self-contained true -o "$OUT/$rid/SystemMonitor"

  case "$rid" in
    osx-*)   make_mac_app "$rid" ;;
    win-*)   (cd "$OUT/$rid" && zip -qr "../SystemMonitor-$rid.zip" "SystemMonitor") ;;
    linux-*) tar -czf "$OUT/SystemMonitor-$rid.tar.gz" -C "$OUT/$rid" "SystemMonitor" ;;
  esac
done

echo
echo "Готово. Архіви:"
ls -lh "$OUT"/*.zip "$OUT"/*.tar.gz 2>/dev/null || true
echo
echo "Запуск на macOS: відкрийте publish/<rid>/SystemMonitor.app"
echo "Якщо macOS блокує програму (завантажена з інтернету):  xattr -cr SystemMonitor.app"
