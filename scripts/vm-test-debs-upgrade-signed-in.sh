#!/usr/bin/env bash
# The checks are strings run by eval, which shellcheck does not read; $apt comes from vm-debs-common.sh.
# shellcheck disable=SC2016,SC2034,SC2154
# eggkeep#940 in the desktop VM: apt upgrades Eggkeep while a person is signed in to Plasma, once while they
# use the desktop and once while the screen is locked, as an unattended upgrade does it. The session must go
# on, the PIN must open the lock screen, and what runs in the session since before the upgrade (the program
# that tells of wrong PINs) must still work with the new Agent. vm-test-debs-upgrade.sh tests the rest of an
# upgrade, with nobody signed in. Prints PASS or FAIL per check.
#
#   export LH_VM_NAME=linux-hello-vm-2604-desktop LH_VM_RELEASE=26.04 LH_VM_SSH_PORT=2224
#   scripts/vm.sh up
#   LH_OLD_TREE=<older eggkeep tree> LH_TREE=<newer one> scripts/vm-test-debs-upgrade-signed-in.sh [DIR]
#
# Screenshots go to DIR. Run it directly: `make` points at the VM without a desktop. Packages that are built
# already can stand in for the trees: LH_OLD_DEBS=<directory> LH_DEBS=<directory>. It changes only the VM,
# and puts back what scripts/vm-desktop.sh made.
set -euo pipefail
source "$(dirname "$0")/../common.sh"
source "$(dirname "$0")/vm-config.sh"
: "${LH_VM_DIR:=$LH_VM_ROOT/${LH_VM_NAME:-linux-hello-vm}}"
vm="$(dirname "$0")/vm.sh"
out="${1:-upgrade-shots}"
mkdir -p "$out"
r() { bash "$vm" ssh "$@"; }
bash "$vm" status | grep -q '^running' || die "the VM is not running: scripts/vm.sh up"
r 'command -v startplasma-wayland >/dev/null' || die "the VM has no desktop: scripts/vm-desktop.sh"
r '[ -z "$(dpkg-query -W -f="\${db:Status-Abbrev}\${Package}\n" "*eggkeep*" 2>/dev/null | grep ^.i)" ]' \
  || die "Eggkeep is installed in the VM: purge it there first"
source "$(dirname "$0")/vm-debs-common.sh"
source "$(dirname "$0")/vm-passkey-common.sh" # keys()
fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }
wait_for() { r "for _ in \$(seq $1); do $2 && exit 0; sleep 0.5; done; exit 1"; }

if [[ -n "${LH_OLD_DEBS:-}" && -n "${LH_DEBS:-}" ]]; then
  r 'rm -rf ~/debs ~/debs-old && mkdir ~/debs ~/debs-old'
  tar -C "$LH_OLD_DEBS" -c . | r 'tar -C ~/debs-old -x'
  tar -C "$LH_DEBS" -c . | r 'tar -C ~/debs -x'
else
  [[ -n "${LH_OLD_TREE:-}" ]] || die "set LH_OLD_TREE to a tree of the older version"
  r 'rm -rf ~/debs-old'
  tree=$LH_OLD_TREE; debs_into_vm; r 'mv ~/debs ~/debs-old'
  tree="${LH_TREE:-$CLONE_DIR}"; debs_into_vm
fi
r 'rm -f ~/debs/eggkeep-greeter_*.deb ~/debs-old/eggkeep-greeter_*.deb' # SDDM is the login screen here
version_in() { r "dpkg-deb -f ~/$1/eggkeep_*.deb Version"; }
old_version=$(version_in debs-old); new_version=$(version_in debs)
echo "INFO from $old_version to $new_version"
r "dpkg --compare-versions '$old_version' lt '$new_version'" || die "$new_version is not newer than $old_version"

session='XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
# The pattern starts at the program's path, so that it does not find the shell that runs pgrep.
greeter='pgrep -u lh -f "^(/usr)?/lib/.*/libexec/kscreenlocker_greet" >/dev/null'
locked() { r "$greeter"; }
opens() { wait_for 10 "! $greeter"; } # within 5 seconds
lock() { r "$session busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver Lock" >/dev/null; wait_for 40 "$greeter"; sleep 4; }
pin() { keys 2 4 6 8 1 0 ret; }
wrong_pins() { for _ in 1 2 3; do keys 9 9 9 9 9 9 ret; sleep 5; done; }
notifier='pgrep -u lh -f "^/usr/bin/eggkeep-ctl notify --stay"'
# The desktop and the person's session: the same processes after the upgrade as before.
desktop_now() { r 'pgrep -u lh -x kwin_wayland; pgrep -u lh -x plasmashell; loginctl show-seat seat0 -p ActiveSession --value'; }

# older_version_in_use: the older version is installed, lh is signed in to Plasma and has a PIN.
older_version_in_use() {
  check "apt_installs_the_older_version" 'r "$apt install -y ~/debs-old/*.deb"'
  bash "$vm" up >/dev/null # the policy file that allows a PIN on the VM's software TPM
  r 'sudo tpm2_dictionarylockout --clear-lockout; sudo tpm2_dictionarylockout --setup-parameters --max-tries=100 --recovery-time=10 --lockout-recovery-time=10' 2>/dev/null || true
  restart "$1-signed-in"
  check "a_person_sets_a_pin" 'r "printf \"246810\n246810\n\" | eggkeep-ctl pin set"'
  r 'pkill -x eggkeep-setup' || true
  lock; keys shift; sleep 2; pin
  check "the_pin_opens_the_lock_screen_before_the_upgrade" opens
  desktop_before=$(desktop_now); notifier_before=$(r "$notifier" || true)
  check "the_program_that_tells_of_wrong_pins_runs" '[ -n "$notifier_before" ]'
}

upgrade() {
  since=$(r 'date "+%F %T"')
  check "apt_upgrades_it" 'r "$apt install -y ~/debs/*.deb"'
  check "the_new_version_is_installed" '[ "$(r "dpkg-query -W -f=\"\\\${Version}\" eggkeep")" = "$new_version" ]'
  check "the_agent_runs" 'wait_for 20 "systemctl is-active --quiet eggkeep-agent"'
  check "the_session_and_the_desktop_go_on" '[ "$(desktop_now)" = "$desktop_before" ]'
}

# What the desktop is told, from now on; told_of_wrong_pins reads it.
listen() {
  r "$session systemd-run --user --quiet --collect --unit=lh940-listen sh -c 'exec dbus-monitor --session \"interface=org.freedesktop.Notifications,member=Notify\" > /tmp/lh940-told.txt'"
  sleep 2
}
told_of_wrong_pins() { wait_for 20 'grep -q "Somebody typed wrong PINs" /tmp/lh940-told.txt'; }

nothing_denied() {
  denied=$(r "sudo journalctl --since '$since' -o cat --no-pager | grep 'apparmor=\"DENIED\"' | grep eggkeep" || true)
  [[ -z "$denied" ]] || sed 's/^/INFO /' <<<"$denied" | head -5
  check "no_profile_denies_anything" '[ -z "$denied" ]'
}
agent_said() { r "sudo journalctl --since '$since' --no-pager -o short-precise -t eggkeep-agent | grep -v GetDefault | cut -c8-170 | tail -n 60" || true; }
purge() { r "$session systemctl --user stop lh940-listen; $apt purge -y 'eggkeep*' libpam-eggkeep; rm -rf /tmp/lh940-told.txt ~/.local/state/eggkeep" >/dev/null 2>&1 || true; }

log "a computer like Kubuntu"
sddm_instead_of_greetd
r 's=$(ls /usr/share/wayland-sessions | grep -m1 -E "^plasma(wayland)?\.desktop"); sudo mkdir -p /etc/sddm.conf.d; printf "[Autologin]\nUser=lh\nSession=%s\n" "$s" | sudo tee /etc/sddm.conf.d/lh748.conf >/dev/null'

log "an upgrade while the desktop is in use"
older_version_in_use 1
upgrade
check "the_program_that_tells_of_wrong_pins_still_runs" '[ "$(r "$notifier")" = "$notifier_before" ]'
listen
lock; keys shift; sleep 2; wrong_pins
check "a_wrong_pin_does_not_open_the_lock_screen" locked
bash "$vm" screenshot "$out/1-lock-screen.png" >/dev/null
pin
check "the_pin_opens_the_lock_screen_after_the_upgrade" opens
check "the_person_hears_of_the_wrong_pins" told_of_wrong_pins
bash "$vm" screenshot "$out/1-told.png" >/dev/null
nothing_denied
failed_in_use=$fail; [[ "$fail" -eq 0 ]] || agent_said
purge

log "an upgrade while the screen is locked"
older_version_in_use 2
listen
lock; keys shift; sleep 3
upgrade
check "the_screen_is_still_locked" locked
bash "$vm" screenshot "$out/2-after-the-upgrade.png" >/dev/null
# The question on the screen is from before the upgrade, and the Agent that asked it is gone. ADR-0023 leaves
# that one question to the account password (amendment of 2026-12-26, second part, point 8). KDE keeps the PIN
# in the field, so the field is emptied first.
keys shift; sleep 1; pin
if opens; then
  echo "INFO the PIN opened the question from before the upgrade"
else
  echo "INFO the PIN did not open the question from before the upgrade"
  bash "$vm" screenshot "$out/2-after-the-pin.png" >/dev/null
  keys ctrl-a delete 1 3 5 7 9 1 1 ret
fi
check "the_pin_or_after_it_the_account_password_opens_it" opens
lock; keys shift; sleep 2; pin
check "the_pin_opens_the_lock_screen_the_next_time" opens
lock; keys shift; sleep 2; wrong_pins; pin
check "the_pin_opens_it_after_wrong_ones" opens
check "the_person_hears_of_the_wrong_pins" told_of_wrong_pins
nothing_denied
[[ "$fail" -eq "$failed_in_use" ]] || agent_said

log "put the VM back"
purge
greetd_instead_of_sddm
r 'rm -rf ~/debs-old'
[[ "$fail" -eq 0 ]] && echo "ALL PASSED" || echo "$fail FAILED"
exit "$fail"
