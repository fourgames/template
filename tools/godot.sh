#!/bin/zsh
# Runs this project's Godot through the script all the games share: ~/.claude/skills/deck/godot.sh (kept in
# github.com/fourgames/claude-config, skills/deck/godot.sh). Its first lines explain every command and variable.
# Improve it there, not here, and every game has it. What only this game needs is in tools/godot.conf, if it has one.
#   tools/godot.sh import | check | run <scene> | headless <scene|-s script> | play | mode | doctor | status | <godot args>
ROOT="${0:A:h:h}"
SHARED="${GODOT_SH:-$HOME/.claude/skills/deck/godot.sh}"
[ -r "$SHARED" ] && exec /bin/zsh "$SHARED" "$ROOT" "$@"

# Another computer, without the shared script: the basic commands, with the Godot found here.
echo "[godot.sh] The shared script is not on this computer ($SHARED), so Godot runs right here: no test machine, no queue." >&2
setopt no_nomatch
G="${GODOT_MAC:-$GODOT_BIN}"
for g in "$HOME/Library/Application Support/Steam/steamapps/common/Godot Engine/Godot.app/Contents/MacOS/Godot" \
  /Applications/Godot.app/Contents/MacOS/Godot "$(whence -p godot4)" "$(whence -p godot)"; do [ -z "$G" ] && [ -x "$g" ] && G="$g"; done
[ -x "$G" ] || { echo "[godot.sh] No Godot found: set GODOT_MAC to its path." >&2; exit 1; }
PROJ="$ROOT"; [ -f "$ROOT/project.godot" ] || for d in "$ROOT"/*/project.godot(N); do PROJ="${d:h}"; break; done
cmd="$1"; [ $# -gt 0 ] && shift
case "$cmd" in
  import)   exec "$G" --headless --path "$PROJ" --import ;;
  check)    "$G" --headless --path "$PROJ" --import 2>&1 | grep -E "ERROR|Parse Error|WARNING: .*\.gd" | grep -v "addons/" | head -80; echo "check done" ;;
  run)      exec "$G" --path "$PROJ" --windowed --resolution 1280x720 "$@" ;;
  headless) exec "$G" --headless --path "$PROJ" "$@" ;;
  play)     "$G" --headless --path "$PROJ" --import > /dev/null 2>&1; exec "$G" --path "$PROJ" "$@" ;;
  -*|*/*|*.tscn|*.scn|*.gd) exec "$G" --path "$PROJ" "$cmd" "$@" ;;
  *) echo "[godot.sh] '$cmd' needs the shared script. Without it: import, check, run, headless, play, or raw Godot arguments." >&2; exit 1 ;;
esac
