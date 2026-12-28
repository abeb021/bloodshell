#!/usr/bin/env bash
# layouts: the keyboard in Sway, and in a niri and a Hyprland that are not real; and its locks.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/../lib.sh"
unset XDG_CURRENT_DESKTOP
export BLOODSHELL_SYS=$XDG_RUNTIME_DIR/sys
caps=$BLOODSHELL_SYS/class/leds/input3::capslock; mkdir -p "$caps" "${caps%caps*}numlock"; echo 0 > "$caps/brightness"; echo 1 > "${caps%caps*}numlock/brightness"
coproc KEYS { INPUT_LAYOUT=us,es "$root/build/bench/input"; }
echo "key space" >&"${KEYS[1]}"; read -r _ <&"${KEYS[0]}"
start "$root/tests/layouts"
until_is "in Sway" "true 1 us English (US) us,es" call get keyboard
call go next; until_is "the next one" "true 2 es Spanish us,es" call get keyboard
swaymsg -q 'input type:keyboard xkb_switch_layout 0'; until_is "changed outside" "true 1 us *" call get keyboard
call go set 2; until_is "by its number" "true 2 es *" call get keyboard
check "the locks" "false true" "$(call get locks)"
echo 1 > "$caps/brightness"; until_is "and they are followed" "true true" call get locks
fds=$(find "/proc/$pid/fd" -lname 'socket:*' | wc -l)
call show 0; sleep 0.3
check "nobody reads it: the connection closes" "$((fds - 1))" "$(find "/proc/$pid/fd" -lname 'socket:*' | wc -l)"
kill "$pid"; wait "$pid" 2> /dev/null

far=
other() { unset SWAYSOCK; : > "$XDG_RUNTIME_DIR/other.log"; python3 "$root/tests/layouts/other.py" "$1" & far=$!; until grep -q ready "$XDG_RUNTIME_DIR/other.log"; do sleep 0.02; done; }
other niri
NIRI_SOCKET=$XDG_RUNTIME_DIR/niri.sock start "$root/tests/layouts"
until_is "in niri" "true 1 us English (US) us,latam" call get keyboard
call go next; until_is "the next one" "true 2 latam Spanish (Latin American) us,latam" call get keyboard
call go set 1; until_is "by its number" "true 1 us *" call get keyboard
call query KeyboardLayouts; until_is "a question to niri" '*"current_idx":0*' call answer
call query Nothing; until_is "that it does not know" "no such thing" call answer
call action FocusColumnLeft; until_is "an action" '*{"Action": {"FocusColumnLeft": {}}}' tail -n1 "$XDG_RUNTIME_DIR/other.log"
call output '{"scale":1.25}'; until_is "an output scale" "ok" call answer
until_is "as niri asks" '*{"Output": {"output": "eDP-1", "action": {"Scale": {"scale": {"Specific": 1.25}}}}}' tail -n1 "$XDG_RUNTIME_DIR/other.log"
call output '"off"'; until_is "an output off" "ok" call answer
until_is "as a word" '*{"Output": {"output": "eDP-1", "action": "Off"}}' tail -n1 "$XDG_RUNTIME_DIR/other.log"
kill "$pid" "$far"; wait "$pid" 2> /dev/null

other hyprland
HYPRLAND_INSTANCE_SIGNATURE=fake start "$root/tests/layouts"
until_is "in Hyprland" "true 1 us English (US) us,latam" call get keyboard
call go previous; until_is "the previous one" "true 2 latam Spanish (Latin American) us,latam" call get keyboard
check "in its words" "switchxkblayout all prev" "$(grep -o 'switch.*' "$XDG_RUNTIME_DIR/other.log")"
kill "$far"
finish
