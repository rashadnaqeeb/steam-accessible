#!/bin/sh
# Steam Accessible launcher.
#
#   steam-a11y.sh             same as "show"
#   steam-a11y.sh show        make sure Steam is running with CEF accessibility + Big Picture and bring it forward
#   steam-a11y.sh steam://... open a steam:// link (game shortcuts, browser links); launches Steam
#                             accessibly first if it is not already running that way
#   steam-a11y.sh uninstall   put game shortcuts back, give steam:// links back to Steam, and
#                             delete Steam Accessible and its log

FLAGS="-cef-force-accessibility -gamepadui"
CLIENT="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steam_osx"
LOG="$HOME/Library/Logs/steam-a11y.log"
HERE=$(cd "$(dirname "$0")" && pwd)
SET_HANDLER="$HERE/set-url-handler"   # tiny Swift tool: make this applet the default app for steam:// links
GUARD="$HERE/focus-guard.dylib"       # stops Steam from bringing itself to the front (src/focus-guard.m)

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG" 2>/dev/null; }

# pid of the real Steam client: its command line starts with the exact binary path.
client_pid() {
  ps -axo pid=,args= | while read -r p args; do
    case "$args" in
      "$CLIENT"|"$CLIENT "*) echo "$p"; break ;;
    esac
  done
}

# succeeds if the focus guard is mapped into process $1, or if this build has no guard to load.
# A Steam that relaunches itself goes back through Launch Services, which starts it with Steam.app's
# own environment and so without the guard, while keeping the flags.
guarded() {
  [ -f "$GUARD" ] || return 0
  lsof -a -p "$1" -Fn 2>/dev/null | grep -q '/focus-guard\.dylib$'
}

# succeeds only if the running client has both flags (and not -silent, which forces the desktop UI)
# and has the focus guard loaded
accessible_pid() {
  pid=$(client_pid)
  [ -n "$pid" ] || return 1
  args=$(ps -o args= -p "$pid")
  case "$args" in *" -silent"*) return 1 ;; esac
  case "$args" in
    *" -cef-force-accessibility"*" -gamepadui"*|*" -gamepadui"*" -cef-force-accessibility"*) ;;
    *) return 1 ;;
  esac
  if ! guarded "$pid"; then
    log "Steam (pid $pid) is running without the focus guard"
    return 1
  fi
  echo "$pid"
}

# quit a Steam that is running without the flags (e.g. Steam.app opened directly)
stop_client() {
  log "stopping inaccessible Steam"
  osascript -e 'tell application "Steam" to quit' >/dev/null 2>&1
  i=0; while [ -n "$(client_pid)" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
  pid=$(client_pid); [ -n "$pid" ] && { kill "$pid" 2>/dev/null; sleep 2; }
}

# Steam re-registers /Applications/Steam.app as the steam:// handler ~6s after every start,
# which would send the next cold game launch to the inaccessible client. Take it back.
claim_url_scheme() {
  [ -x "$SET_HANDLER" ] || return 0
  out=$("$SET_HANDLER" "$(cd "$HERE/../.." && pwd)" steam 2>&1 | tr '\n' ' ')
  log "claim steam:// handler: $out"
}
reclaim_url_scheme_later() {
  ( sleep 15; claim_url_scheme; sleep 15; claim_url_scheme; sleep 30; claim_url_scheme ) >/dev/null 2>&1 </dev/null &
}

# Steam's "Create Desktop Shortcut" writes ~/Applications/<Game>.app whose run.sh is just
# "open steam://run/<id>". Point any new ones at this launcher so they never depend on the handler.
patch_shortcuts() {
  for f in "$HOME/Applications"/*.app/Contents/MacOS/run.sh; do
    [ -f "$f" ] || continue
    grep -q '^open steam://run/' "$f" || continue
    sed -i '' -E 's|^open (steam://run/[0-9]+)$|# Route through the accessible launcher so Steam never starts without its flags.\
open -a "Steam Accessible" "\1"|' "$f" && log "patched shortcut: $f"
  done
}

# Steam installs an update it finds at startup, quits, and relaunches itself through Launch Services
# without the guard (2026-12-18: client 1342 installed an update and was replaced by 2613 seven
# seconds after launch). Nothing announces the relaunch, so for two minutes after a launch watch
# the client, and restart it once with the guard if one runs without it.
watch_for_relaunch() {
  i=0
  while [ $i -lt 60 ]; do
    sleep 2; i=$((i+1))
    pid=$(client_pid)
    [ -n "$pid" ] || continue
    guarded "$pid" && continue
    sleep 1   # a client caught between exec and dyld loading its libraries
    [ "$(client_pid)" = "$pid" ] || continue
    guarded "$pid" && continue
    log "Steam relaunched itself (pid $pid, likely after an update) without the focus guard; restarting it"
    stop_client
    RELAUNCH=1 launch_client
    return 0
  done
}

# launch Steam with the flags and wait until the real client has checked in with Launch Services
launch_client() {
  log "launching Steam $FLAGS"
  if [ -f "$GUARD" ]; then
    # --env replaces Steam.app's own LSEnvironment value (NotProton puts its library there), so keep it
    inserts=$GUARD
    for app in /Applications/Steam.app "$HOME/Applications/Steam.app"; do
      [ -f "$app/Contents/Info.plist" ] || continue
      theirs=$(/usr/libexec/PlistBuddy -c "Print :LSEnvironment:DYLD_INSERT_LIBRARIES" "$app/Contents/Info.plist" 2>/dev/null)
      [ -n "$theirs" ] && inserts="$theirs:$GUARD"
      break
    done
    /usr/bin/open --env "DYLD_INSERT_LIBRARIES=$inserts" -a Steam --args $FLAGS
  else
    /usr/bin/open -a Steam --args $FLAGS
  fi
  i=0
  while [ $i -lt 120 ]; do
    if [ -n "$(client_pid)" ] && lsappinfo find bundleid=com.valvesoftware.steam 2>/dev/null | grep -q ASN; then
      sleep 3
      reclaim_url_scheme_later
      if [ -f "$GUARD" ] && [ -z "${RELAUNCH:-}" ]; then
        ( watch_for_relaunch ) >/dev/null 2>&1 </dev/null &
      fi
      return 0
    fi
    sleep 0.5; i=$((i+1))
  done
  log "launch: client did not check in within 60s"
  return 1
}

# hand a link to the running client; game launches leave Steam in the background
open_url() {
  case "$1" in
    steam://run/*|steam://rungameid/*|steam://launch/*) exec /usr/bin/open -g -a Steam "$1" ;;
    *) exec /usr/bin/open -a Steam "$1" ;;
  esac
}

cmd=${1:-show}
case "$cmd" in
  show)
    claim_url_scheme
    patch_shortcuts
    if accessible_pid >/dev/null; then exec /usr/bin/open -a Steam; fi
    [ -n "$(client_pid)" ] && stop_client
    launch_client
    exec /usr/bin/open -a Steam
    ;;

  steam://*|steamlink://*)
    url=$cmd
    patch_shortcuts
    if accessible_pid >/dev/null; then
      log "url (running): $url"
      claim_url_scheme
      open_url "$url"
    fi
    [ -n "$(client_pid)" ] && stop_client
    # The URL cannot ride along on the launch: /Applications/Steam.app is only a bootstrapper that
    # spawns the real client as a new process, which never sees the launch event. Launch, wait, then send it.
    launch_client
    log "url (after launch): $url"
    open_url "$url"
    ;;

  uninstall)
    for f in "$HOME/Applications"/*.app/Contents/MacOS/run.sh; do
      [ -f "$f" ] || continue
      grep -q '^open -a "Steam Accessible" "steam://run/' "$f" || continue
      sed -i '' -E -e '/^# Route through the accessible launcher/d' \
        -e 's|^open -a "Steam Accessible" "(steam://run/[0-9]+)"$|open \1|' "$f" \
        && echo "restored shortcut: $(basename "$(dirname "$(dirname "$(dirname "$f")")")")"
    done
    # Delete the app before handing the links back: a reclaim still pending from a recent launch
    # then finds no set-url-handler and cannot take them again.
    app=$(cd "$HERE/../.." && pwd)
    tmp=$(mktemp -d)
    cp "$SET_HANDLER" "$tmp/" 2>/dev/null
    rm -f "$LOG"
    rm -rf "$app" && echo "deleted $app"
    steam_app=$(mdfind "kMDItemCFBundleIdentifier == 'com.valvesoftware.steam'" 2>/dev/null | grep -v "/Library/Application Support/" | head -n 1)
    [ -n "$steam_app" ] || steam_app=/Applications/Steam.app
    if [ -x "$tmp/set-url-handler" ] && [ -d "$steam_app" ]; then
      "$tmp/set-url-handler" "$steam_app" steam >/dev/null 2>&1 && echo "steam:// links now open in Steam"
    fi
    rm -rf "$tmp"
    ;;

  *)
    echo "usage: $0 [show|steam://...|uninstall]" >&2
    exit 2
    ;;
esac
