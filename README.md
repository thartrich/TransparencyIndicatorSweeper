# IndicatorSweeper

Keeps the macOS 27.3 "System & App Protection Override in use" indicator off your menu bar.

## Before you use it

The indicator is a macOS privacy warning: it shows when an app can see or control other
apps. IndicatorSweeper hides that warning, so only use it when you trust every app that
has System & App Protection Override or Accessibility access.

This is an unofficial tool, provided as is. It isn't made by or affiliated with Apple, and
a future macOS update may stop it working.

## Why

macOS 27.3 shows a menu bar indicator whenever an app uses Accessibility or
System & App Protection Override access. You can ⌘-drag it off the menu bar, but macOS
doesn't save that, so it comes back after every sleep, unlock or restart.

IndicatorSweeper redoes that ⌘-drag for you. It has no menu bar icon, menu or settings.

## First, hide it with the Reddit fix

IndicatorSweeper only redoes the ⌘-drag. Run these two steps in Terminal first, from the
r/MacOSBeta 27.3 RC thread (the first one found by u/JBMLHHT for the previous beta):

1. Turn off the indicator's menu bar item:
   ```
   defaults -currentHost write com.apple.accessibility.AXVisualSupportAgent "NSStatusItem VisibleCC Item-0" -bool false
   ```
2. Mark it as not allowed in Control Center's menu bar list:
   ```
   D=~/Library/Group\ Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter; B=com.apple.accessibility.AXVisualSupportAgent; K='{"bundle":{"_0":"'$B'"}}'; T=$(mktemp); defaults export "$D" - | plutil -extract trackedApplications raw -o - - | base64 -d > $T && for ((i=0;;i+=2)); do plutil -type $i $T >/dev/null 2>&1 || break; [ "$(plutil -extract $i.bundle._0 raw -o - $T 2>/dev/null)" = "$B" ] && { plutil -remove $((i+1)) $T && plutil -remove $i $T; break; }; done && plutil -insert 0 -json '{"isAllowed":false,"location":'$K',"menuItemLocations":['$K']}' $T && plutil -insert 0 -json "$K" $T && plutil -convert binary1 $T && defaults write "$D" trackedApplications -data $(xxd -p $T | tr -d '\n') && killall MenuBarAgent && echo "BE GONE $B" || echo "something went wrong :("; rm -f $T
   ```
3. ⌘-drag the indicator off the menu bar. From here on, IndicatorSweeper repeats that
   drag after every wake and restart.

## What it does

- Drags the indicator off once at launch, once after each wake or unlock, and once when
  the indicator's agent restarts. Anything within a minute of the last drag is skipped.
- Hides the pointer during the drag, which takes about a quarter of a second, then puts
  it back. The alert volume is turned down to zero for about 2 seconds around the drop,
  so the poof isn't heard, then put back; other sound keeps playing.
- Adds itself to Login Items so it runs after a restart.

## Build and install

1. Install Apple's command line tools if you haven't: `xcode-select --install`
2. Clone and build:
   ```
   git clone https://github.com/thartrich/indicatorsweeper.git
   cd indicatorsweeper
   bash build.sh --install
   ```
   This builds `IndicatorSweeper.app`, copies it to /Applications and opens it.
3. In System Settings > Privacy & Security > System & App Protection Override, switch
   IndicatorSweeper on. It needs this to find the icon and drag it. If it's already on
   after a rebuild, switch it off and back on.

Builds are signed ad hoc, so the permission has to be granted again after each rebuild.
To keep it, create a code-signing certificate in Keychain Access and build with
`SIGN_CERT="Your Certificate Name" bash build.sh --install`.

## Stop or remove it

Remove it in System Settings > General > Login Items, then quit it in Activity Monitor
and delete it from /Applications.

## Troubleshooting

- Log: `~/Library/Logs/IndicatorSweeper.log`
- `capture.sh` is read-only. It saves the indicator's menu bar settings to a file on your
  Desktop, to compare what macOS restores after sleep:
  `bash capture.sh 1-showing`, `bash capture.sh 2-dragged`, `bash capture.sh 3-after-sleep`

## Requirements

macOS 27.3 or later (built for macOS 14+), Apple Silicon or Intel.

## License

MIT. macOS is a trademark of Apple Inc.
