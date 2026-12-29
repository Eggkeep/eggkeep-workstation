#!/usr/bin/env bash
# The checks are strings run by eval, which shellcheck does not read; $apt comes from vm-debs-common.sh.
# shellcheck disable=SC2016,SC2034,SC2154
# linux-hello#799 in the desktop VM: KDE's window "Authentication Required" takes the PIN or a finger, except for the
# reset of a forgotten PIN and the early end of a PIN lock, which need the account password. polkit, its agent in
# Plasma, logind and the keyboard are the real ones; the finger is libfprint's virtual device. Prints PASS or FAIL
# per check.
#
#   export LH_VM_NAME=linux-hello-vm-2604-desktop LH_VM_RELEASE=26.04 LH_VM_SSH_PORT=2224
#   scripts/vm.sh up && scripts/vm-test-debs-admin-window.sh [DIR]   screenshots go to DIR
#
# Run it directly: `make` points at the VM without a desktop. $LH_TREE and $LH_DEBS are as in
# vm-test-debs-kubuntu.sh. It changes only the VM, and puts back what scripts/vm-desktop.sh made.
set -euo pipefail
source "$(dirname "$0")/../common.sh"
source "$(dirname "$0")/vm-config.sh"
: "${LH_VM_DIR:=$LH_VM_ROOT/${LH_VM_NAME:-linux-hello-vm}}"
vm="$(dirname "$0")/vm.sh"
out="${1:-admin-window-shots}"
tree="${LH_TREE:-$CLONE_DIR}"
mkdir -p "$out"
r() { bash "$vm" ssh "$@"; }
bash "$vm" status | grep -q '^running' || die "the VM is not running: scripts/vm.sh up"
r 'command -v startplasma-wayland >/dev/null' || die "the VM has no desktop: scripts/vm-desktop.sh"
r '[ -f /usr/lib/systemd/system/polkit-agent-helper@.service ]' || die "polkit starts its helper in another way here: this check is for Ubuntu 26.04"
source "$(dirname "$0")/vm-debs-common.sh"
source "$(dirname "$0")/vm-passkey-common.sh" # keys()
fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }
screen() { bash "$vm" screenshot "$out/$1.png" >/dev/null; }

if [[ -n "${LH_DEBS:-}" ]]; then r 'rm -rf ~/debs && mkdir ~/debs'; tar -C "$LH_DEBS" -c . | r 'tar -C ~/debs -x'; else debs_into_vm; fi
r 'rm -f ~/debs/linuxhello-greeter_*.deb'
log "a computer like Kubuntu, whose person is an administrator, with a virtual fingerprint reader"
sddm_instead_of_greetd
in_sudo_before=$(r 'id -nG lh | grep -cw sudo' || true)
r 'sudo usermod -aG sudo lh'
had_pkexec=$(r 'command -v pkexec' || true)
check "apt_installs_everything" 'r "$apt install -y ~/debs/*.deb fprintd python3-gi pkexec"'
check "the_installation_turns_the_window_on" 'r "grep -q context=admin-window /etc/pam.d/polkit-1 && ! grep -q linuxhello /usr/lib/pam.d/polkit-1"'
r 'sudo tpm2_dictionarylockout --clear-lockout; sudo tpm2_dictionarylockout --setup-parameters --max-tries=100 --recovery-time=10 --lockout-recovery-time=10' 2>/dev/null || true
r 's=$(ls /usr/share/wayland-sessions | grep -m1 -E "^plasma(wayland)?\.desktop"); sudo mkdir -p /etc/sddm.conf.d; printf "[Autologin]\nUser=lh\nSession=%s\n" "$s" | sudo tee /etc/sddm.conf.d/lh748.conf >/dev/null
# As in vm-test-debs-finger.sh: the virtual device, and its socket in a runtime directory of its own.
sudo install -d /etc/systemd/system/fprintd.service.d
printf "[Service]\nUnsetEnvironment=LD_LIBRARY_PATH\nEnvironment=FP_VIRTUAL_DEVICE=/run/fprint-virtual/dev.sock\nRuntimeDirectory=fprint-virtual\nRuntimeDirectoryPreserve=yes\n" | sudo tee /etc/systemd/system/fprintd.service.d/zz-lh750.conf >/dev/null
cat > /tmp/scan.py; sudo install -m644 /tmp/scan.py /usr/local/share/lh750-scan.py' <<'PY'
# Touches the virtual reader with the finger of that name; the driver listens once a client claims it.
import socket, sys, time
for _ in range(100):
    try:
        s = socket.socket(socket.AF_UNIX); s.connect("/run/fprint-virtual/dev.sock"); break
    except OSError:
        time.sleep(0.1)
else:
    sys.exit(1)
s.sendall(("SCAN %s\n" % sys.argv[1]).encode()); time.sleep(0.3); s.close()
PY
r 'cat > /tmp/ask.py; sudo install -m644 /tmp/ask.py /usr/local/share/lh799-ask.py' <<'PY'
# Does what the settings page does: opens a prompt, calls Reset or EndPinLock and writes the result to a file.
import secrets, sys
from gi.repository import Gio, GLib
name, path = "io.github.LinuxHello.Agent1", "/io/github/LinuxHello/Agent1"
member, answer, uid, prompt = sys.argv[1], sys.argv[2], int(sys.argv[3]), secrets.token_hex(32)
bus, loop = Gio.bus_get_sync(Gio.BusType.SYSTEM), GLib.MainLoop()
def call(method, signature, *values):
    bus.call_sync(name, path, name, method, GLib.Variant(signature, values), None, 0, 5000, None)
def done(_bus, _sender, _path, _interface, _signal, values):
    if values[0] == prompt:
        open(answer, "w").write("%s %s" % (values[1], values[2])); loop.quit()
bus.signal_subscribe(name, name, "Result", path, None, 0, done)
try:
    call("OpenPrompt", "(sx)", prompt, uid); call("Subscribe", "(s)", prompt); call(member, "(s)", prompt)
except GLib.Error as error:
    open(answer, "w").write(error.message); sys.exit(1)
GLib.timeout_add_seconds(100, loop.quit)
loop.run()
PY
restart 1-login
check "a_person_sets_a_pin" 'r "printf \"246810\n246810\n\" | linuxhello-ctl pin set"'
r 'pkill -x linuxhello-setu' || true
# Plasma opens the programs of the last session again, and a key pressed while no window asks would land there.
r 'pkill -u lh -x firefox; pkill -u lh -f /firefox/' || true
r '(sudo timeout 40 fprintd-enroll lh > /tmp/enroll.out 2>&1 &) ; sleep 2; for _ in 1 2 3 4 5 6 7; do sudo python3 /usr/local/share/lh750-scan.py index || true; sleep 0.7; done; sleep 1; cat /tmp/enroll.out' || true
check "a_finger_is_enrolled" 'r "sudo fprintd-list lh | grep -qi finger"'

# Starts a program in the person's Plasma session three seconds from now, from a timer, so that no SSH session is
# open when the window asks: with one, Linux Hello offers nothing there. Waits until the window is there. A finger
# comes from a timer too.
start() { # seconds after which the reader is touched, or 0; then the command
  local touch=$1; shift
  r "sudo rm -f /tmp/lh799; export XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
  systemctl --user stop lh799.service lh799.timer 2>/dev/null; systemctl --user reset-failed 2>/dev/null
  systemd-run --user --quiet --collect --on-active=3 --timer-property=AccuracySec=100ms --unit=lh799 -E WAYLAND_DISPLAY=wayland-0 -E QT_QPA_PLATFORM=wayland $*
  [ $touch = 0 ] || sudo systemd-run --quiet --collect --on-active=$touch --timer-property=AccuracySec=100ms --unit=lh799-scan python3 /usr/local/share/lh750-scan.py index"
  sleep 8
}
as_root() { start "$1" 'pkexec sh -c "id -u > /tmp/lh799"'; }
page() { start 0 "python3 /usr/local/share/lh799-ask.py $1 /tmp/lh799 1000"; } # Reset or EndPinLock
answer() { r 'cat /tmp/lh799 2>/dev/null' || true; }
waits() { r 'XDG_RUNTIME_DIR=/run/user/1000 systemctl --user is-active --quiet lh799.service'; } # still no answer
give_up() { keys esc; sleep 2; r 'XDG_RUNTIME_DIR=/run/user/1000 systemctl --user stop lh799.service 2>/dev/null; true'; sleep 1; }
pin() { keys 2 4 6 8 1 0 ret; }
wrong_pin() { keys 9 9 9 9 9 9 ret; }
password() { keys 1 3 5 7 9 1 1 ret; }
# The code of the condition, which no change of a sentence breaks.
locked_pin() { r 'linuxhello-ctl status --json 2>/dev/null || linuxhello-ctl status' | grep -Eq "pin-locked|PIN is locked"; }

log "an administrator's action"
as_root 0; screen 2-window; pin; sleep 5
check "the_window_takes_the_pin" '[ "$(answer)" = 0 ]'
as_root 0; wrong_pin; sleep 6; screen 3-wrong-pin
check "a_wrong_pin_is_refused" '[ -z "$(answer)" ] && waits'
sleep 1; pin; sleep 5
check "and_the_right_one_works_after_it" '[ "$(answer)" = 0 ]'
as_root 6; keys ret; sleep 6
check "the_window_takes_a_finger" '[ "$(answer)" = 0 ]'
as_root 0; keys p a s s w o r d ret; sleep 4; screen 4-the-word; password; sleep 5
check "the_word_password_leads_to_the_account_password" '[ "$(answer)" = 0 ]'

log "somebody is signed in over SSH"
r 'sleep 90' & ssh_session=$!
sleep 1; as_root 0; screen 5-ssh; pin; sleep 6
check "the_pin_does_not_count_while_an_ssh_session_is_open" '[ -z "$(answer)" ]'
password; sleep 5
check "the_account_password_does" '[ "$(answer)" = 0 ]'
kill "$ssh_session" 2>/dev/null || true; r 'pkill -x sleep' || true; sleep 2

log "the Agent is stopped"
r 'sudo systemctl stop linuxhello-agent; sudo systemctl mask --runtime linuxhello-agent' 2>/dev/null || true
as_root 0; screen 6-agent-stopped; password; sleep 5
check "without_the_agent_the_account_password_works" '[ "$(answer)" = 0 ]'
r 'sudo systemctl unmask --runtime linuxhello-agent; sudo systemctl start linuxhello-agent; sleep 2' 2>/dev/null || true

log "the reset of a forgotten PIN"
page Reset; screen 7-reset; pin; sleep 6; screen 8-reset-after-the-pin
check "the_pin_does_not_reset_the_pin" '[ "$(answer | cut -d" " -f1)" != success ] && waits'
password; sleep 5
result=$(answer); echo "INFO the page heard: $result"
check "the_account_password_resets_it" '[ "${result%% *}" = success ]'

log "the early end of a PIN lock"
check "a_person_sets_a_pin_again" 'r "printf \"246810\n246810\n\" | linuxhello-ctl pin set"'
echo "INFO the lock is tested with wrong PINs in the window"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if locked_pin; then break; fi
  as_root 0; wrong_pin; sleep 5; give_up
done
check "wrong_pins_lock_the_pin" locked_pin
page EndPinLock; screen 9-end-lock; pin; sleep 6
check "the_pin_does_not_end_its_own_lock" '[ "$(answer | cut -d" " -f1)" != success ]'
password; sleep 5
result=$(answer); echo "INFO the page heard: $result"
check "the_account_password_ends_the_lock" '[ "${result%% *}" = success ]'
as_root 0; pin; sleep 5
check "and_the_pin_works_in_the_window_again" '[ "$(answer)" = 0 ]'

log "turning it off"
check "disable_sudo_gives_the_window_back" 'r "sudo linuxhello-pam disable sudo && [ ! -e /etc/pam.d/polkit-1 ]"'
r 'sudo linuxhello-pam enable sudo' >/dev/null

log "put the VM back"
r 'sudo fprintd-delete lh >/dev/null 2>&1; sudo rm -f /etc/systemd/system/fprintd.service.d/zz-lh750.conf /usr/local/share/lh750-scan.py /usr/local/share/lh799-ask.py /tmp/lh799; sudo systemctl daemon-reload; sudo systemctl stop fprintd' || true
[[ "$in_sudo_before" != 0 ]] || r 'sudo gpasswd -d lh sudo' >/dev/null 2>&1 || true
[[ -n "$had_pkexec" ]] || r "$apt purge -y pkexec >/dev/null 2>&1" || true
greetd_instead_of_sddm
check "nothing_is_left_of_the_window" 'r "[ ! -e /etc/pam.d/polkit-1 ]"'
[[ "$fail" -eq 0 ]] && echo "ALL PASSED" || echo "$fail FAILED"
exit "$fail"
