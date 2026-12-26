#!/bin/zsh
# Installs MacGlass for the current user. Needs no administrator rights.
#
#   curl -fsSL https://raw.githubusercontent.com/ihsieh31/macglass/main/install.sh | zsh
#
# Options: --app <path>   install an app you built yourself instead of downloading the released one
#          --no-start     only put the app in place, do not start it
set -euo pipefail

REPO=ihsieh31/macglass
TAILSCALE=/Applications/Tailscale.app/Contents/MacOS/Tailscale

fail() { print -u2 -- "✗ $1"; exit 1 }

# Everything sits in a function, so an interrupted download never runs half a script.
main() {
  local source="" start=1
  while (( $# )); do
    case $1 in
      --app) source=${2:?--app needs a path}; shift 2 ;;
      --no-start) start=0; shift ;;
      *) fail "不認得的選項：$1" ;;
    esac
  done

  [[ $(uname -m) == arm64 ]] || fail "MacGlass 只支援 Apple 晶片（M1 以後）的 Mac。"
  (( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || fail "需要 macOS 26 或更新的版本，這台是 $(sw_vers -productVersion)。"
  [[ -x $TAILSCALE ]] || fail "找不到 Tailscale。請先到 https://tailscale.com/download 安裝並登入，再執行一次。"

  WORK=$(mktemp -d)
  trap 'rm -rf "$WORK"' EXIT
  if [[ -z $source ]]; then
    print "下載 MacGlass…"
    local from=https://github.com/$REPO/releases/latest/download
    curl -fsSL -o "$WORK/MacGlass.zip" "$from/MacGlass.zip" || fail "下載失敗，請檢查網路。"
    curl -fsSL -o "$WORK/MacGlass.zip.sha256" "$from/MacGlass.zip.sha256" || fail "下載失敗，請檢查網路。"
    (cd "$WORK" && shasum -a 256 -c MacGlass.zip.sha256 >/dev/null) || fail "下載的檔案不完整，請再試一次。"
    ditto -x -k "$WORK/MacGlass.zip" "$WORK/app"
    source=$WORK/app/MacGlass.app
  fi
  codesign --verify --strict "$source" 2>/dev/null || fail "App 的內容不完整，沒有安裝。"

  local app=$HOME/Applications/MacGlass.app agents=$HOME/Library/LaunchAgents id old=""
  id=$(plutil -extract CFBundleIdentifier raw "$source/Contents/Info.plist")
  [[ -f $app/Contents/Info.plist ]] && old=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
  if (( start )); then
    for each in $id $old; do launchctl bootout "gui/$(id -u)/$each" 2>/dev/null || true; done
  fi
  [[ -n $old && $old != $id ]] && rm -f "$agents/$old.plist"

  mkdir -p "$HOME/Applications" "$agents"
  rm -rf "$app"
  ditto "$source" "$app"
  cat > "$agents/$id.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$id</string>
<key>AssociatedBundleIdentifiers</key><string>$id</string>
<key>ProgramArguments</key><array><string>$app/Contents/MacOS/MacGlass</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>3</integer>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>ProcessType</key><string>Interactive</string>
</dict></plist>
PLIST
  if (( ! start )); then print "✓ 已放到 $app（沒有啟動）"; return; fi

  local ok=0
  for i in 1 2 3 4 5; do launchctl bootstrap "gui/$(id -u)" "$agents/$id.plist" 2>/dev/null && { ok=1; break }; sleep 1; done
  (( ok )) || fail "App 已安裝，但沒有成功啟動。請登出再登入一次。"

  local domain
  domain=$(TAILSCALE_BE_CLI=1 $TAILSCALE status --json 2>/dev/null | sed -n '/"CertDomains"/,/]/p' | grep -oE '"[^"]+\.ts\.net"' | head -1 | tr -d '"') || true
  print "\n✓ MacGlass 已安裝並啟動\n"
  print "1. 在 Mac 跳出的視窗允許「螢幕錄製」和「輔助使用」"
  print "   （系統設定 → 隱私權與安全性，把 MacGlass 打開）"
  if [[ -n $domain ]]; then
    print "2. 用 iPad 的 Safari 打開：https://$domain"
  else
    print "2. Tailscale 還沒有開 HTTPS。請到 https://login.tailscale.com/admin/dns"
    print "   打開 MagicDNS 和 HTTPS Certificates，再用 iPad 的 Safari 打開 https://<這台 Mac 的 Tailscale 網址>"
  fi
  print "3. 在 Safari 按「分享 → 加入主畫面」，以後從主畫面打開\n"
}
main "$@"
