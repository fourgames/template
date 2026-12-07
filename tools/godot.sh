#!/bin/zsh
# Godot command line for this project, safe from several agents at once. Test runs go to your docked Steam Deck.
# Comes with the game template and /deck-setup (~/.claude/skills/deck-setup); works as-is in any repo: its Deck
# folder is ~/deck/<repo name> on the SD card, made on first use. Edit freely.
#   tools/godot.sh import                 re-import assets
#   tools/godot.sh check                  import + parse every script, print errors
#   tools/godot.sh run <scene> [args...]  run a scene in a 1280x720 window (only for screenshots/visuals). User args go
#                                         after --, e.g. tools/godot.sh run res://main.tscn -- --quit-after=6
#   tools/godot.sh headless <scene|-s script> [args...]   same, without a window
#   tools/godot.sh play [args...]         start the game for the user to playtest, ON THE MAC
#   tools/godot.sh mode [deck|slow|fast|mac] where runs go: deck = only the Deck (wait for it); slow (default) = the
#                                         Deck first, headless runs overflow to the Mac; fast = whichever machine is
#                                         free, game windows on the Mac too; mac = only the Mac, the Deck is never
#                                         touched (you are playing on it). slow/fast is throughput, not one run's
#                                         speed: fast starts more at once. The old names mix/all still work.
#                                         Stored in ~/.claude/deck/mode (all repos) unless tools/.godot_mode exists.
#   tools/godot.sh doctor                checks the Deck link (Godot version, templates, a test run) and says how to fix
#   tools/godot.sh deck-reserve [hours] / deck-release / deck-status
#   tools/godot.sh <anything else>        passed straight to Godot on the Mac (--path is this project)
# STEAM DECK BY DEFAULT: changed files are rsynced to the Deck's copy (~/deck/<repo>/repo on the SD card; .godot/ and .git/
# stay local, the Deck keeps its own import cache, re-imported when assets change), each run gets a hardlinked
# snapshot, Mac paths in args (/tmp, /private/tmp, /var/folders, /Users/...) are mapped and every file a run writes
# there is copied back. Windowed runs render on the Deck's GPU in gamescope's headless backend (nothing on its screen,
# screenshots work). Output and exit code come back as usual. If the Deck doesn't answer in 4 s, runs go to the Mac.
# DECK_ON_MAC=1 forces the Mac for one call, DECK_MODE=deck|slow|fast|mac the mode; DECK_TIMEOUT (default 900 s) kills a stuck Deck run; always --quit-after.
# How many games run at once is measured, not fixed: see "how many games fit" below. Game windows on the Mac: up to 4,
# one per shared screen tile; on the Deck windowed runs draw off-screen, so memory alone decides there.
# Live status: /deck, or ~/.claude/skills/deck/deck_status.sh.
setopt no_nomatch
G="${GODOT_MAC:-$HOME/Library/Application Support/Steam/steamapps/common/Godot Engine/Godot.app/Contents/MacOS/Godot}"
ROOT="${0:A:h:h}"
NAME=${ROOT:t}
DECK=${DECK_HOST:-$(cat ~/.claude/deck/host 2>/dev/null || echo deck@steamdeck.local)}   # your Deck: user@address in ~/.claude/deck/host
DHOME=${DECK_DHOME:-/home/deck/deck/$NAME}           # this repo's folder on the Deck's SD card (made on first use)
# The Deck runs the same Godot version as the Mac's editor (cached: asking Godot takes a moment).
VER=$( { f=~/.claude/deck/mac_godot.ver; [ "$f" -nt "$G" ] && cat "$f"; } 2>/dev/null )
[ -n "$VER" ] || { VER=$("$G" --version 2>/dev/null | grep -oE '^[0-9]+\.[0-9]+(\.[0-9]+)?\.[a-z0-9]+' | head -1); mkdir -p ~/.claude/deck; echo $VER > ~/.claude/deck/mac_godot.ver; }
DG=/home/deck/deck/godot/${VER%.*}/Godot_v${VER%.*}-${VER##*.}_linux.x86_64
RESERVE=/tmp/deck_reserved                            # shared by all repos: epoch second the reservation ends
MODEFILE="$ROOT/tools/.godot_mode"; [ -f "$MODEFILE" ] || MODEFILE=~/.claude/deck/mode
SSHO=(-o BatchMode=yes -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPath=/tmp/deck_ssh_%C -o ControlPersist=120)
dssh() { ssh "${SSHO[@]}" "$DECK" "$@"; }
. ~/.claude/skills/deck/status_lib.sh 2>/dev/null
SLOT=""; RUNLOCK=""; SYNCLOCK=""; SNAP=""; P=/tmp/godot_$NAME
cleanup() {
  [ -n "$SLOT" ] && rm -rf "$SLOT"; [ -n "$RUNLOCK" ] && rm -rf "$RUNLOCK"; [ -n "$SYNCLOCK" ] && rm -rf "$SYNCLOCK"
  # A run stopped on the Mac (Ctrl-C, a tool timeout) leaves its game going on the Deck (ssh has no tty to hang up):
  # stop every Deck process working in this run's snapshot, then remove it.
  # (cwd links show the real SD-card path, so compare against the resolved snapshot path.)
  [ -n "$SNAP" ] && dssh "S=\$(readlink -f $SNAP) && [ -n \"\$S\" ] && for c in /proc/[0-9]*/cwd; do case \"\$(readlink \$c 2>/dev/null)\" in \"\$S\"|\"\$S\"/*) p=\${c#/proc/}; kill \${p%/cwd} 2>/dev/null;; esac; done; rm -rf $SNAP" 2>/dev/null; type deck_status_done >/dev/null && deck_status_done
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
take() {  # mkdir-lock owned by this shell's pid; dead owners' locks are freed
  mkdir "$1" 2>/dev/null && { echo $$ > "$1/pid"; return 0; }
  local owner=$(cat "$1/pid" 2>/dev/null)
  if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then rm -rf "$1"; mkdir "$1" 2>/dev/null && { echo $$ > "$1/pid"; return 0; }; fi
  return 1
}
trytake() { local i; for i in {1..$2}; do take $1.$i && { SLOT=$1.$i; return 0; }; done; return 1; }
# Mac game windows: up to 4 at once, each in its own tile of the second display so none covers another (macOS freezes
# a covered game window). Shared with every repo (Digging-A-Hole-In-A-Sandbox's tools/godot.sh uses the same lock
# names and places). Tile i -> MAC_TILES[i]; GODOT_POSITION overrides the place.
MAC_TILES=(6840,2050 5540,2050 6840,1300 5540,1300); WIN=/tmp/godot_mac_tile
wintry() { local i; for i in {1..${#MAC_TILES}}; do take $WIN.$i && { RUNLOCK=$WIN.$i; return 0; }; done; return 1; }
# macslot: wait for a Mac game slot the game fits in (grab: RAM as fits() counts it), for runs that go straight to the
# Mac (DECK_ON_MAC, the Deck unreachable). While it waits it is queued for the Mac alone, so /deck and the band show it.
macslot() { local n=0; until grab /tmp/godot_mac_slot $MAC_MAX mac; do
    [ $n -eq 0 ] && { echo "waiting for room on the Mac (memory or $MAC_MAX games)..."; mstat wait mac $cmd mac; }; sleep 2; n=$((n+1)); done
  [ $n -gt 0 ] && mstat run mac $cmd; true; }
winlock() { local n=0; until wintry; do [ $n -eq 0 ] && echo "waiting: all ${#MAC_TILES} game window spots on the Mac are in use..."; sleep 2; n=$((n+1)); done; }
reserved() { [ -f $RESERVE ] && [ "$(cat $RESERVE 2>/dev/null)" -gt "$(date +%s)" ] 2>/dev/null; }
run_mode() { local m=${DECK_MODE:-$(cat "$MODEFILE" 2>/dev/null)}; case $m in mix) echo slow ;; all) echo fast ;; deck|slow|fast|mac) echo $m ;; *) echo slow ;; esac; }
mstat() { type deck_status_run >/dev/null && deck_status_$1 "$2" "$NAME" "$3" "$4"; }

# ---------- how many games fit: measured, not fixed ----------
# A run starts when the machine's free memory, minus what runs that just started will still take, leaves room for this
# game's measured footprint plus HEADROOM_MB. The footprint is learned per repo (~/.claude/deck/est/<repo>.mb, updated
# after every Deck run from the drop in MemAvailable); until measured it is EST_DEFAULT_MB. One run is always allowed,
# and only one windowed game per machine. DECK_MAX / MAC_MAX are only a ceiling.
EST_DEFAULT_MB=${EST_DEFAULT_MB:-5000}; HEADROOM_MB=${HEADROOM_MB:-1500}; DECK_MAX=${DECK_MAX:-12}; MAC_MAX=${MAC_MAX:-12}
EST_FILE=~/.claude/deck/est/$NAME.mb
est_mb() { local e=$(cat "$EST_FILE" 2>/dev/null); [ "$e" -gt 0 ] 2>/dev/null && echo $e || echo $EST_DEFAULT_MB; }
# How long this repo's Deck runs usually take (~/.claude/deck/dur/<repo>.s, learned after each run), so a queued run
# can say how long it will wait. deck_wait_s: seconds until the first running Deck game should end (empty if unknown).
DUR_FILE=~/.claude/deck/dur/$NAME.s
dur_s() { local f=$DUR_FILE; [ "$1" = mac ] && f=${DUR_FILE%.s}.mac.s; local d=$(cat "$f" 2>/dev/null); [ "$d" -gt 0 ] 2>/dev/null && echo $d; }
deck_wait_s() {
  local d best="" now=$(date +%s) age want rem
  for d in /tmp/deck_slot.*(N); do want=$(cat "$d/dur" 2>/dev/null); [ -n "$want" ] || continue
    age=$(( now - $(stat -f %m "$d" 2>/dev/null || echo $now) )); rem=$(( want - age )); [ $rem -lt 5 ] && rem=5
    [ -z "$best" ] || [ $rem -lt $best ] && best=$rem
  done; echo $best
}

deck_free_mb() { dssh "awk '/MemAvailable/{print int(\$2/1024)}' /proc/meminfo" 2>/dev/null; }
mac_free_mb() { memory_pressure 2>/dev/null | awk -v t=$(( $(sysctl -n hw.memsize) / 1048576 )) '/free percentage/{gsub("%","",$NF); print int($NF*t/100)}'; }  # what macOS itself counts as free
# fits <slot prefix> <free MB>: our own slot is already taken (SLOT). Runs younger than 90 s may not have grown yet,
# so their estimate is still subtracted.
fits() {
  local d n=0 pending=0 now=$(date +%s)
  for d in $1.*(N); do [ "$d" = "$SLOT" ] && continue; n=$((n+1))
    [ $(( now - $(stat -f %m "$d" 2>/dev/null || echo 0) )) -lt 90 ] && pending=$(( pending + $(cat "$d/est" 2>/dev/null || echo $EST_DEFAULT_MB) ))
  done
  [ $n -eq 0 ] || [ $(( $2 - pending - $(est_mb) )) -ge $HEADROOM_MB ]
}
# grab <slot prefix> <max> <deck|mac>: take a slot and keep it only if the game fits.
grab() {
  trytake $1 $2 || return 1; est_mb > $SLOT/est; dur_s $3 > $SLOT/dur; echo ${ROOT:t} > $SLOT/repo
  local free; if [ $3 = deck ]; then free=$(deck_free_mb); else free=$(mac_free_mb); fi
  [ -n "$free" ] && fits $1 $free && return 0
  rm -rf $SLOT; SLOT=""; return 1
}

# ---------- Deck ----------
deck_sync() {  # rsync to the Deck under this repo's sync lock; re-import there when assets changed. Keeps the lock.
  dssh "mkdir -p $DHOME/repo $DHOME/snaps && test -x $DG" || { echo "[godot.sh] the Deck has no Godot $VER yet: run /deck-setup in this repo (it installs it). Using the Mac."; return 1; }
  local n=0; until take $P.sync.lock; do [ $n -eq 0 ] && echo "waiting for another session's Deck sync..."; sleep 1; n=$((n+1)); done
  SYNCLOCK=$P.sync.lock
  local out; out=$(cd "$ROOT" && /usr/bin/rsync -ai --delete -e "ssh ${SSHO[*]}" --exclude=.godot/ --exclude=.git/ --exclude=.DS_Store \
    --exclude=/build/ --exclude=/builds/ --exclude=/export/ ./ "$DECK:$DHOME/repo/") || { echo "deck: rsync failed"; return 1; }
  local need=$(print -r -- "$out" | grep -E '^(\*deleting|<f\+\+\+|<f.*\.(png|jpg|jpeg|webp|svg|glb|gltf|fbx|obj|blend|wav|ogg|mp3|ttf|otf|exr|hdr|import|gdextension|so|translation|csv)$)' | head -1)
  if [ -n "$need" ] || [ "$1" = force ] || ! dssh "test -d $DHOME/repo/.godot"; then
    dssh "cd $DHOME/repo && { timeout 1800 $DG --headless --path . --import 2>&1 || timeout 1800 $DG --headless --path . --import 2>&1; }" > $P.import.$$.log
    IMPORT_LOG=$P.import.$$.log
  fi
}
deck_snapshot() {
  SNAP=$DHOME/snaps/$(date +%s)-$$
  # Snapshots started over 3 h ago (the epoch in their name; cp -a keeps the repo's old mtime) are leftovers of runs
  # killed outright, with no cleanup; no run lasts that long.
  dssh "mkdir -p $DHOME/snaps && for d in $DHOME/snaps/*; do t=\${d##*/}; [ \"\${t%%-*}\" -lt \$(( \$(date +%s) - 10800 )) ] 2>/dev/null && rm -rf \"\$d\"; done; cp -al $DHOME/repo $SNAP" || return 1
  rm -rf "$SYNCLOCK"; SYNCLOCK=""
}
deck_game() {  # deck_game run|headless <scene> [args...]
  T0=$(date +%s)
  local mode=$1; shift
  local margs=() a mapped paths=() p
  for a in "$@"; do
    mapped=$(MROOT="$ROOT" SNAP="$SNAP" perl -pe 's{\Q$ENV{MROOT}\E}{$ENV{SNAP}}g; s{(?<![\w/])(/(?:private/tmp|tmp|var/folders|Users)/[^\s,;=]*)}{$ENV{SNAP}/_out$1}g unless /^\Q$ENV{SNAP}\E/' <<< "$a")
    margs+=("$mapped")
    for p in ${(f)"$(perl -ne 'print "$1\n" while m{(?<![\w/])(/(?:private/tmp|tmp|var/folders|Users)/[^\s,;=]*)}g' <<< "$a")"}; do
      [[ "$p" == "$ROOT"* ]] && continue; paths+=("$p")
    done
  done
  local mk="mkdir -p"; for p in $paths; do mk+=" ${(q)SNAP}/_out${(q)p:h}"; [ -d "$p" ] && mk+=" ${(q)SNAP}/_out${(q)p}"; done
  dssh "$mk"
  for p in $paths; do
    if [ -f "$p" ]; then /usr/bin/rsync -a -e "ssh ${SSHO[*]}" "$p" "$DECK:$SNAP/_out$p"
    elif [ -d "$p" ]; then /usr/bin/rsync -a -e "ssh ${SSHO[*]}" "$p/" "$DECK:$SNAP/_out$p/"; fi
  done
  dssh "touch $SNAP/.start"
  local env="cd $SNAP && export XDG_RUNTIME_DIR=/run/user/1000 &&" gcmd="timeout -k 10 ${DECK_TIMEOUT:-900}"
  if [ $mode = run ]; then
    gcmd+=" gamescope --backend headless -w 1280 -h 720 -- bash -c '\"\$0\" \"\$@\"; echo \$? > _rc' $DG --path . --audio-driver Dummy --resolution 1280x720"
  else gcmd+=" $DG --headless --path ."; fi
  local q="" x; for x in "${margs[@]}"; do q+=" ${(q)x}"; done
  local smp="m0=\$(awk '/MemAvailable/{print int(\$2/1024)}' /proc/meminfo); echo \$m0 > _mem0; echo \$m0 > _memmin; ( while sleep 2; do a=\$(awk '/MemAvailable/{print int(\$2/1024)}' /proc/meminfo); [ \$a -lt \$(cat _memmin) ] && echo \$a > _memmin; done ) & smp=\$!;"
  dssh "$env $smp $gcmd$q 2>&1; r=\$?; kill \$smp 2>/dev/null; [ -f _rc ] && r=\$(cat _rc); exit \$r" | SNAP="$SNAP" MROOT="$ROOT" perl -ne 'BEGIN{$|=1} next if /^The XKEYBOARD|^> |^Errors from xkbcomp|^ATTENTION: default value|^Tracing is enabled|^  (pApplicationName|applicationVersion|pEngineName|engineVersion|apiVersion|steam app id|window xid|wayland surface|layer client|server hdr|hdr formats)|^\[gamescope\]|^\(EE\) failed to read Wayland|^xdg_backend|^wlserver:|^vulkan:|^\[Gamescope WSI\]/; s{\Q$ENV{SNAP}\E/_out}{}g; s{\Q$ENV{SNAP}\E}{$ENV{MROOT}}g; print'; local rc=${pipestatus[1]}
  local dirs=() d; for p in $paths; do dirs+=("_out${p:h}"); done
  if [ ${#dirs} -gt 0 ]; then
    local qd=""; for d in ${(u)dirs}; do qd+=" ${(q)d}"; done
    local tmp=$(mktemp -d /tmp/godot_back.XXXXXX) f dst
    dssh "cd $SNAP && find$qd -type f -newer .start -print0 2>/dev/null | tar --null -T - -cf -" | tar -xf - -C "$tmp" 2>/dev/null
    [ -d "$tmp/_out" ] && (cd "$tmp/_out" && find . -type f) | while IFS= read -r f; do dst="${f#.}"; mkdir -p "${dst:h}"; mv -f "$tmp/_out/$f" "$dst"; done
    rm -rf "$tmp"
  fi
  local took=$(( $(date +%s) - T0 ))
  if [ -n "$LEARN" ] && [ $took -gt 3 ]; then mkdir -p ${DUR_FILE:h}; local od=$(dur_s); [ -n "$od" ] && echo $(( (od * 2 + took) / 3 )) > "$DUR_FILE" || echo $took > "$DUR_FILE"; fi
  # Learn this game's footprint (the drop in free memory during the run), smoothed so one odd run can't swing it.
  local used=$(dssh "cd $SNAP && echo \$(( \$(cat _mem0) - \$(cat _memmin) ))" 2>/dev/null)
  if [ -n "$LEARN" ] && [ "$used" -gt 300 ] 2>/dev/null; then mkdir -p ${EST_FILE:h}; local old=$(est_mb)
    [ -f "$EST_FILE" ] && echo $(( (old * 2 + used) / 3 )) > "$EST_FILE" || echo $used > "$EST_FILE"; fi
  return $rc
}

# ---------- Mac ----------
# Mac runs learn the same way: the Godot process's peak memory (its own resident size, sampled every 2 s) feeds the
# repo's footprint, and the run's length feeds ~/.claude/deck/dur/<repo>.mac.s.
mac_learn() {  # mac_learn <godot pid>: waits for it, then learns; returns its exit code
  local pid=$1 t0=$(date +%s) peak=0 r rc
  while kill -0 $pid 2>/dev/null; do
    r=$(ps -o rss= -p $pid 2>/dev/null | tr -d ' '); [ -n "$r" ] && [ "$r" -gt $peak ] && peak=$r; sleep 2
  done
  wait $pid; rc=$?
  local used=$(( peak / 1024 )) took=$(( $(date +%s) - t0 ))
  [ -n "$LEARN" ] || return $rc   # only game scenes teach the size and length, not small test scripts
  if [ $used -gt 300 ]; then mkdir -p ${EST_FILE:h}; local old=$(est_mb)
    [ -f "$EST_FILE" ] && echo $(( (old * 2 + used) / 3 )) > "$EST_FILE" || echo $used > "$EST_FILE"; fi
  if [ $took -gt 3 ]; then local mf=${DUR_FILE%.s}.mac.s od=$(dur_s mac); mkdir -p ${DUR_FILE:h}
    [ -n "$od" ] && echo $(( (od * 2 + took) / 3 )) > "$mf" || echo $took > "$mf"; fi
  return $rc
}
mac_run() {
  # A game needs a Mac slot it fits in, then a window tile (lock order everywhere: slot first); the Deck-unreachable
  # path comes here without either and waits for them.
  [ -z "$SLOT" ] && macslot; [ -z "$RUNLOCK" ] && winlock
  local scene="$1"; shift
  local front=$(lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null | sed -E 's/.*="?([^"]*)"?/\1/')
  "$G" --path "$ROOT" --windowed --always-on-top --resolution 1280x720 --screen "${GODOT_SCREEN:-1}" \
    --position "${GODOT_POSITION:-${MAC_TILES[${RUNLOCK##*.}]}}" "$scene" "$@" &
  local gpid=$!
  if [ -n "$front" ] && [ "$front" != "org.godotengine.godot" ]; then
    ( for i in {1..30}; do sleep 0.3; [ "$(lsappinfo info -only bundleid "$(lsappinfo front)" | sed -E 's/.*="?([^"]*)"?/\1/')" = "$front" ] || open -b "$front"; done ) &
  fi
  mac_learn $gpid
}
mac_headless() { [ -z "$SLOT" ] && macslot; local scene="$1"; shift; "$G" --headless --path "$ROOT" "$scene" "$@" & mac_learn $!; }
mac_import() { "$G" --headless --path "$ROOT" --import 2>&1 | grep -vE "^\s*$|Godot Engine v|^--- Debug"; }
mac_check()  { "$G" --headless --path "$ROOT" --import 2>&1 | grep -E "ERROR|SCRIPT ERROR|Parse Error|WARNING: .*\.gd" | grep -v "addons/" | head -80; echo "check done"; }
deck_ok() { [ -z "$DECK_ON_MAC" ] && [ "$(run_mode)" != mac ] && dssh true 2>/dev/null; }

cmd="$1"; [ $# -gt 0 ] && shift
case "$cmd" in
  import|check)
    if deck_ok && ! reserved && deck_sync force; then
      mstat run deck $cmd; rm -rf "$SYNCLOCK"; SYNCLOCK=""
      if [ $cmd = import ]; then grep -vE "^\s*$|Godot Engine v|^--- Debug" "$IMPORT_LOG"
      else grep -E "ERROR|SCRIPT ERROR|Parse Error|WARNING: .*\.gd" "$IMPORT_LOG" | grep -v "addons/" | head -80; echo "check done (Steam Deck)"; fi
      rm -f "$IMPORT_LOG"
    else echo "[godot.sh] running on: Mac"; mstat run mac $cmd; mac_$cmd; fi ;;
  run|headless)
    [[ "$1" == *.tscn ]] && LEARN=1
    m=$(run_mode)
    # mode mac: the Deck is the user's right now (playing on it) - nothing is synced or started there.
    if [ $m = mac ]; then echo "[godot.sh] running on: Mac (mode mac)"; mstat run mac $cmd; mac_$cmd "$@"; exit; fi
    if ! deck_ok; then echo "[godot.sh] Steam Deck not reachable ($DECK): running on the Mac."; mstat run mac $cmd; mac_$cmd "$@"; exit; fi
    n=0; on=""
    while [ -z "$on" ]; do
      if ! reserved; then
        if grab /tmp/deck_slot $DECK_MAX deck; then
          # Windowed runs draw off-screen on the Deck (gamescope's headless backend): memory alone decides, as for headless.
          on=deck
        fi
      elif [ $cmd = headless ]; then on=mac; fi
      if [ -z "$on" ] && { [ $m = fast ] || { [ $m = slow ] && [ $cmd = headless ]; }; }; then
        if grab /tmp/godot_mac_slot $MAC_MAX mac; then
          if [ $cmd = run ]; then wintry && on=mac || { rm -rf $SLOT; SLOT=""; }; else on=mac; fi
        fi
      fi
      if [ -z "$on" ]; then [ $n -eq 0 ] && { w=$(deck_wait_s); echo "waiting for the Deck${w:+: about $(( (w + 59) / 60 )) min} (mode $m$([ $m = fast ] || echo "; mode fast would use the Mac now if it has room"))..."; mstat wait deck $cmd "deck$({ [ $m = fast ] || { [ $m = slow ] && [ $cmd = headless ]; }; } && echo ' mac')"; }
        # Every 30 s: a Deck that went to sleep or was undocked while we wait sends the run to the Mac, not forever.
        if [ $((n % 15)) -eq 14 ] && ! deck_ok; then echo "[godot.sh] Steam Deck went away: running on the Mac."; mstat run mac $cmd; mac_$cmd "$@"; exit; fi
        sleep 2; n=$((n+1)); fi
    done
    if [ $on = mac ]; then echo "[godot.sh] running on: Mac (mode $m)"; mstat run mac $cmd; mac_$cmd "$@"; exit; fi
    echo "[godot.sh] running on: Steam Deck (mode $m)"; mstat run deck $cmd
    deck_sync && deck_snapshot || { echo "[godot.sh] Deck sync failed: running on the Mac."; cleanup; SLOT=""; RUNLOCK=""; SNAP=""; mstat run mac $cmd; mac_$cmd "$@"; exit; }
    [ -n "$IMPORT_LOG" ] && { grep -E "SCRIPT ERROR|Parse Error" "$IMPORT_LOG" | head -20; rm -f "$IMPORT_LOG"; }
    deck_game $cmd "$@"; exit $? ;;
  doctor)  # checks every link between this repo and the Deck; prints OK or FAIL with the fix
    ok() { echo "  OK    $1"; }; bad() { echo "  FAIL  $1"; echo "        fix: $2"; FAILED=1; }
    echo "tools/godot.sh doctor ($NAME)"
    [ -x "$G" ] && ok "Mac Godot $VER" || bad "no Godot at $G" "install Godot from Steam, or set GODOT_MAC"
    want=$(sed -n 's/^config\/features=PackedStringArray("\([0-9.]*\)".*/\1/p' "$ROOT/project.godot")
    [[ "$VER" == "$want"* ]] && ok "project wants Godot $want, the Mac has $VER" || bad "project wants Godot $want but the Mac has $VER" "open the project in a matching Godot (or update the Mac's Godot), then run /deck-setup"
    if dssh true 2>/dev/null; then ok "Steam Deck answers ($DECK)"
      dssh "test -x $DG" && ok "Godot $VER on the Deck" || bad "the Deck has no Godot $VER" "run /deck-setup in this repo"
      dssh "test -f ~/.local/share/godot/export_templates/$VER/version.txt" && ok "export templates $VER on the Deck (for /steam-ship)" || bad "no $VER export templates on the Deck" "run /deck-setup (exports fall back to the Mac until then)"
      if reserved; then echo "  SKIP  test run: the Deck is reserved for profiling until $(date -r $(cat $RESERVE) +%H:%M)"
      else
        t=$(mktemp -d /tmp/godot_doctor.XXXXXX); printf 'extends SceneTree\nfunc _init() -> void:\n\tvar f := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)\n\tf.store_string(OS.get_name())\n\tquit()\n' > $t/d.gd
        DECK_MODE=deck "$0" headless -s $t/d.gd -- $t/out.txt >/dev/null 2>&1
        [ "$(cat $t/out.txt 2>/dev/null)" = Linux ] && ok "test run on the Deck: synced, ran, output came back" || bad "the test run did not come back from the Deck" "run tools/godot.sh headless -s <script> by hand and read its output"
        rm -rf $t
      fi
    else bad "the Steam Deck does not answer ($DECK)" "wake it, check it's docked and on the network, and that ~/.claude/deck/host has its user@address (runs use the Mac meanwhile)"; fi
    [ -f ~/.claude/deck/est/$NAME.mb ] && ok "learned size: $(cat ~/.claude/deck/est/$NAME.mb) MB per game" || echo "  INFO  size not learned yet (5 GB guess until a game scene runs)"
    [ -z "$FAILED" ] && echo "all good" || exit 1 ;;
  mode) case "$1" in
      deck|slow|fast|mac|mix|all) mkdir -p ~/.claude/deck   # mix/all are the old names for slow/fast
        nm=$1; [ $nm = mix ] && nm=slow; [ $nm = all ] && nm=fast
        echo $nm > "$MODEFILE"; echo "test-run mode: $nm ($MODEFILE)" ;;
      "") echo "test-run mode: $(run_mode)" ;;
      *) echo "usage: tools/godot.sh mode deck|slow|fast|mac"; exit 1 ;;
    esac ;;
  play) "$G" --path "$ROOT" --screen "${GODOT_SCREEN:-1}" "$@" ;;
  deck-reserve) h=${1:-3}; secs=${$(( h*3600 ))%.*}; echo $(( $(date +%s) + secs )) > $RESERVE; echo "Steam Deck reserved for ${h} h. Headless runs go to the Mac; windowed runs wait."
    # Runs already going on the Deck (any repo) would skew the first measurements: return once they have finished.
    while :; do
      live=0; for d in /tmp/deck_slot.*(N); do kill -0 "$(cat $d/pid 2>/dev/null)" 2>/dev/null && live=$((live+1)); done
      [ $live -eq 0 ] && { echo "No other runs on the Deck: profile away."; break; }
      echo "waiting for $live run(s) already on the Deck to finish..."; sleep 5
    done ;;
  deck-release) rm -f $RESERVE; echo "Steam Deck released." ;;
  deck-status) ~/.claude/skills/deck/deck_status.sh ;;
  "") echo "usage: tools/godot.sh import|check|run|headless|play|mode|doctor|deck-reserve|deck-release|deck-status|<godot args>"; exit 1 ;;
  *) exec "$G" --path "$ROOT" "$cmd" "$@" ;;
esac
