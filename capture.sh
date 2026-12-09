#!/bin/bash
# Read-only. Saves the menu bar settings macOS keeps for the indicator, so we can see
# what changes when you drag it off and what macOS puts back after sleep.
# Run it three times:
#   bash capture.sh 1-showing      (indicator on the bar)
#   bash capture.sh 2-dragged      (right after you ⌘-drag it off)
#   bash capture.sh 3-after-sleep  (after sleep, once it's back)
# Each run writes a text file to your Desktop. Send all three.
LABEL="${1:-capture}"
OUT="$HOME/Desktop/indicator-$LABEL-$(date +%H%M%S).txt"
CC="$HOME/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter"
B=com.apple.accessibility.AXVisualSupportAgent
{
  echo "=== $LABEL  $(date)"
  echo; echo "=== Control Center trackedApplications"
  defaults export "$CC" - 2>&1 | plutil -extract trackedApplications raw -o - - 2>&1 | base64 -d 2>/dev/null \
    | plutil -convert xml1 -o - - 2>&1
  echo; echo "=== Control Center group keys (other than trackedApplications)"
  defaults export "$CC" - 2>&1 | plutil -remove trackedApplications -o - - 2>/dev/null | plutil -convert xml1 -o - - 2>&1 | head -400
  echo; echo "=== $B (this Mac)";      defaults -currentHost read $B 2>&1
  echo; echo "=== $B (all Macs)";      defaults read $B 2>&1
  echo; echo "=== com.apple.MenuBarAgent";            defaults read com.apple.MenuBarAgent 2>&1
  echo; echo "=== com.apple.MenuBarAgent (this Mac)"; defaults -currentHost read com.apple.MenuBarAgent 2>&1
  echo; echo "=== com.apple.controlcenter (this Mac)"; defaults -currentHost read com.apple.controlcenter 2>&1 | head -200
  echo; echo "=== IndicatorSweeper log (last 80 lines)"; tail -80 "$HOME/Library/Logs/IndicatorSweeper.log" 2>&1
} > "$OUT"
echo "Saved $OUT"
