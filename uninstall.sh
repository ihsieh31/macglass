#!/bin/zsh
# Stops and removes MacGlass, its settings, its log and its permissions.
#
#   curl -fsSL https://raw.githubusercontent.com/ihsieh31/macglass/main/uninstall.sh | zsh
main() {
  local app=$HOME/Applications/MacGlass.app id
  id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) || { print "這台 Mac 沒有安裝 MacGlass"; return 1 }
  launchctl bootout "gui/$(id -u)/$id" 2>/dev/null
  rm -rf "$app" "$HOME/Library/LaunchAgents/$id.plist" "$HOME/Library/Application Support/MacGlass" "$HOME/Library/Logs/MacGlass.log"
  tccutil reset ScreenCapture "$id" >/dev/null; tccutil reset Accessibility "$id" >/dev/null
  print "✓ MacGlass 已移除"
}
main
