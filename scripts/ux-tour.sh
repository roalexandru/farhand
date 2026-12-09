#!/bin/zsh
# Screenshots of every Mac app state, in light and dark, for design reviews. Runs the
# Debug app in the test VM with its demo launch flags (FarhandMacApp.swift, DemoData in
# MacsWindow.swift), so no real devices or Macs are needed.
#
#   scripts/e2e-vm.sh up --no-build      # in another terminal: VM + local Worker + app
#   scripts/ux-tour.sh [out-dir]         # default docs/evidence/ux/tour/mac (gitignored)
#
# Not covered: a live remote screen (needs a second Mac), the permission guide (the VM's
# permissions are already granted) and the amber "being controlled" pill (it doesn't show
# up in the VM's VNC screenshots; -FarhandOverlayDemo exercises it).
set -uo pipefail

ROOT=${0:A:h:h}
VMDIR=${FARHAND_VM_DIR:-/Volumes/BotDisk/FarhandVM}
VMSH="$VMDIR/vm.sh"
OUT=${1:-$ROOT/docs/evidence/ux/tour/mac}
AGENT=http://127.0.0.1:8790
mkdir -p "$OUT"

vm() { "$VMSH" ssh "$1" >/dev/null 2>&1; }
asuser() { "$VMSH" ssh "U=\$(id -u tester); launchctl asuser \$U sudo -u tester $1" >/dev/null 2>&1; }
shot() { "$VMSH" shot "$OUT/$1.png" >/dev/null && echo "  $1"; }
vnc() { "$VMSH" vnc "$@" >/dev/null; }
option() { curl -fsS -X POST $AGENT/keys/option -d "{\"value\":$1}" >/dev/null; }

# Relaunches Farhand with demo flags; the window needs a moment to settle.
launch() {
  vm 'pkill -x Farhand; sleep 1; true'
  asuser "open -n /Applications/Farhand.app --args -FarhandAppearance $M $1"
  sleep ${2:-4}
}

# Light or dark: macOS 27 takes the system appearance from System Settings only (scripting
# it needs an Automation grant), so this clicks Light or Dark in Appearance settings, at
# their place in the VM's 1920×1080 screen. The menu bar and the status menu follow the
# system; `-FarhandAppearance` (Debug builds) also sets Farhand's windows.
system_appearance() {
  asuser 'open "x-apple.systempreferences:com.apple.Appearance-Settings.extension"'
  sleep 4
  vnc click $([[ $1 == dark ]] && echo 1181 || echo 1098) 298 sleep 2
  vm 'pkill -x "System Settings"; true'
  sleep 5   # the menu bar and menus take a moment to switch
}

# The menu is opened with a real click on its menu bar item (an AXPress opens it for
# accessibility only, so it isn't drawn). Items to its right are fixed in the VM.
MENU_X=${FARHAND_MENU_X:-1671}
menu_shot() {
  vnc click $MENU_X 14 sleep 1
  shot "$1"; vnc key escape sleep 0.5
}

# The same menu with ⌥ held (Macs become "Terminal on …"), and with Paired Devices open.
# VNC modifier keys don't reach menus, so the agent in the VM presses ⌥.
menu_option_shot() {
  vnc click $MENU_X 14 sleep 1; option true; sleep 0.7
  shot "$1"; option false; vnc key escape sleep 0.5
}
menu_submenu_shot() {
  vnc click $MENU_X 14 sleep 1 move $((MENU_X + 30)) 140 sleep 1.2
  shot "$1"; vnc key escape sleep 0.5
}

# Every state of the menu bar item and its menu (`-FarhandDemoStatus`, host not started),
# each checked by text first: the agent reads the menu's items, which must contain the
# expected status line; then the real menu is shot. A mismatch is reported at the end.
STATUSES=(
  "setup|Setup Required|Finish Setup…"
  "connecting|Connecting…|Pause Sharing"
  "reconnecting|Reconnecting…|Pause Sharing"
  "rejected|Can't Connect to Farhand|This Mac isn't registered. Pair it again."
  "offline|Offline|Pause Sharing"
  "emergency|Sharing Stopped|With the emergency shortcut"
  "hotkey|Sharing On|⌃⌥⌘. unavailable: another app uses it"
  "incoming|Alex's iPhone is connecting…|End Session"
  "live|Controlled from Alex's iPhone|1920×1080 · 60 fps"
  "relay|Controlled from Alex's iPhone|Relayed"
  "terminal|Terminal open from Alex's iPhone|End Session"
)
FAILS=()
check_menu() {   # name, expected texts...
  local name=$1; shift
  local texts=$(curl -fsS -X POST $AGENT/farhand/menu/open 2>/dev/null)
  vnc key escape sleep 0.5
  for want in "$@"; do
    [[ "$texts" == *"$want"* ]] || FAILS+=("$name: missing \"$want\" in $texts")
  done
}

for M in light dark; do
  echo "== $M"
  system_appearance $M

  launch "-FarhandDemoMacs YES" 6
  menu_shot menu-$M
  menu_option_shot menu-option-$M
  menu_submenu_shot menu-paired-devices-$M
  curl -fsS -X POST $AGENT/farhand/pause -d '{"value":true}' >/dev/null && sleep 1 && menu_shot menu-paused-$M
  curl -fsS -X POST $AGENT/farhand/pause -d '{"value":false}' >/dev/null

  launch "-FarhandDemoMacs YES -FarhandDemoSession live" 6
  menu_shot menu-controlled-$M

  for entry in $STATUSES; do
    IFS='|' read -r st want1 want2 <<< "$entry"
    launch "-FarhandDemoMacs YES -FarhandDemoStatus $st" 5
    shot status-$st-$M-icon            # the menu bar item on its own
    check_menu "status-$st-$M" "$want1" "$want2"
    menu_shot status-$st-$M
    # The emergency stop really pauses hosting (stored): resume before the next state.
    [[ $st == emergency ]] && curl -fsS -X POST $AGENT/farhand/pause -d '{"value":false}' >/dev/null
  done

  launch "-FarhandDemoWindows macs"; shot macs-empty-$M
  launch "-FarhandDemoMacs YES -FarhandDemoWindows macs"; shot macs-$M
  launch "-FarhandDemoMacs many -FarhandDemoWindows macs"; shot macs-many-$M   # with search
  launch "-FarhandDemoWindows macs -FarhandDemoAddMac entry"; shot macs-add-link-$M
  launch "-FarhandDemoWindows macs -FarhandDemoAddMac confirm"; shot macs-add-confirm-$M
  launch "-FarhandDemoWindows macs -FarhandDemoAddMac code"; shot macs-add-code-$M

  launch "-FarhandDemoWindows onboarding"; shot onboarding-$M
  launch "-FarhandShowWindows pair" 7; shot pair-qr-$M
  launch "-FarhandDemoWindows pair -FarhandDemoPairing confirming"; shot pair-confirm-$M
  launch "-FarhandDemoWindows pair -FarhandDemoPairing wrong"; shot pair-wrong-code-$M

  for T in general sharing devices remote privacy; do
    asuser "defaults write ai.pmnotes.farhand.mac settings.tab -string $T"
    launch "-FarhandDemoMacs YES -FarhandShowWindows settings" 6; shot settings-$T-$M
  done

  launch "-FarhandDemoWindows about"; shot about-$M
  launch "-FarhandTerminalDemo" 6; shot terminal-$M
done

# Back to how the E2E run left it.
M=light
system_appearance light
asuser "defaults delete ai.pmnotes.farhand.mac settings.tab"
launch "" 4
# The emergency-stop state paused hosting (stored); turn it back on.
curl -fsS -X POST $AGENT/farhand/pause -d '{"value":false}' >/dev/null
echo "Screenshots in $OUT"
if (( ${#FAILS} )); then
  print -l "Menu text checks failed:" $FAILS
  exit 1
fi
echo "Menu text checks: ${#STATUSES} states × 2 appearances passed"
