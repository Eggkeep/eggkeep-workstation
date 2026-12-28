#!/usr/bin/env bash
# The checks are strings run by eval, which shellcheck does not read; $apt comes from vm-debs-common.sh.
# shellcheck disable=SC2016,SC2034,SC2154
# linux-hello#765 in the desktop VM: signing in at SDDM, the login screen of Kubuntu, with the account
# password, the PIN and a finger, after nothing but the installation of the packages. SDDM gives every
# question the same typed text, so the password is tried first (ADR-0023, amendment of 2026-12-26, third
# part). The finger is a virtual one: fprintd is the real service with libfprint's virtual device.
# Prints PASS or FAIL per check.
#
#   export LH_VM_NAME=linux-hello-vm-2604-desktop LH_VM_RELEASE=26.04 LH_VM_SSH_PORT=2224
#   scripts/vm.sh up && scripts/vm-test-debs-sddm-sign-in.sh [DIR]   screenshots go to DIR
#
# Run it directly: `make` points at the VM without a desktop. $LH_TREE and $LH_DEBS are as in
# vm-test-debs-kubuntu.sh. $LH_DEBS_OLD, a directory with packages from before linux-hello#765, adds the
# check of an upgrade. It changes only the VM, and puts back what scripts/vm-desktop.sh made.
set -euo pipefail
source "$(dirname "$0")/../common.sh"
source "$(dirname "$0")/vm-config.sh"
: "${LH_VM_DIR:=$LH_VM_ROOT/${LH_VM_NAME:-linux-hello-vm}}"
vm="$(dirname "$0")/vm.sh"
out="${1:-sddm-shots}"
tree="${LH_TREE:-$CLONE_DIR}"
mkdir -p "$out"
r() { bash "$vm" ssh "$@"; }
bash "$vm" status | grep -q '^running' || die "the VM is not running: scripts/vm.sh up"
r 'command -v startplasma-wayland >/dev/null' || die "the VM has no desktop: scripts/vm-desktop.sh"
source "$(dirname "$0")/vm-debs-common.sh"
source "$(dirname "$0")/vm-passkey-common.sh" # keys()
fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }

if [[ -n "${LH_DEBS:-}" ]]; then r 'rm -rf ~/debs && mkdir ~/debs'; tar -C "$LH_DEBS" -c . | r 'tar -C ~/debs -x'; else debs_into_vm; fi
r 'rm -f ~/debs/linuxhello-greeter_*.deb'

log "a computer like Kubuntu, with a virtual fingerprint reader"
r "$apt purge -y 'linuxhello*' libpam-linuxhello >/dev/null 2>&1" || true # of a run that was stopped
sddm_instead_of_greetd
r "$apt install -y -q sddm-theme-breeze >/dev/null 2>&1"
# The theme of Kubuntu, with the password field ready for the person lh.
r 'sudo mkdir -p /etc/sddm.conf.d; printf "[Theme]\nCurrent=breeze\n\n[General]\nInputMethod=\nGreeterEnvironment=\n" | sudo tee /etc/sddm.conf.d/lh748.conf >/dev/null
s=$(ls /usr/share/wayland-sessions/plasma*.desktop | head -n 1); sudo install -d -o sddm -g sddm /var/lib/sddm
printf "[Last]\nUser=lh\nSession=%s\n" "$s" | sudo tee /var/lib/sddm/state.conf >/dev/null; sudo chown sddm: /var/lib/sddm/state.conf
sudo rm -f /etc/pam.d/sddm.linuxhello-orig; sudo cp /etc/pam.d/sddm /root/sddm.before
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

sddm_lines='[ "$(grep -c "# linux-hello" /etc/pam.d/sddm)" = 3 ]'
if [[ -n "${LH_DEBS_OLD:-}" ]]; then
  log "an upgrade from packages that did not know SDDM"
  r 'rm -rf ~/debs-old && mkdir ~/debs-old'; tar -C "$LH_DEBS_OLD" -c . | r 'tar -C ~/debs-old -x; rm -f ~/debs-old/linuxhello-greeter_*.deb'
  r "$apt install -y ~/debs-old/*.deb fprintd >/dev/null 2>&1"
  check "the_old_packages_leave_sddm_alone" 'r "sudo cmp /etc/pam.d/sddm /root/sddm.before"'
  check "the_upgrade_installs" 'r "$apt install -y ~/debs/*.deb"'
  check "the_upgrade_turns_sddm_on" 'r "$sddm_lines"'
  r 'sudo linuxhello-pam disable sddm >/dev/null'
  r "$apt install -y --reinstall ~/debs/*.deb >/dev/null 2>&1"
  check "a_later_installation_leaves_it_off" 'r "sudo cmp /etc/pam.d/sddm /root/sddm.before"'
  r "$apt purge -y 'linuxhello*' libpam-linuxhello >/dev/null 2>&1; rm -rf ~/debs-old"
fi

check "apt_installs_everything" 'r "$apt install -y ~/debs/*.deb fprintd"'
check "the_installation_turns_sddm_on" 'r "$sddm_lines"'
r 'sudo tpm2_dictionarylockout --clear-lockout; sudo tpm2_dictionarylockout --setup-parameters --max-tries=100 --recovery-time=10 --lockout-recovery-time=10' 2>/dev/null || true
restart 1-sddm
check "a_person_sets_a_pin" 'r "printf \"246810\n246810\n\" | linuxhello-ctl pin set"'
r '(sudo timeout 40 fprintd-enroll lh > /tmp/enroll.out 2>&1 &) ; sleep 2; for _ in 1 2 3 4 5 6 7; do sudo python3 /usr/local/share/lh750-scan.py index || true; sleep 0.7; done; sleep 1; cat /tmp/enroll.out' || true
check "a_finger_is_enrolled" 'r "sudo fprintd-list lh | grep -qi finger"'

# The service manager of lh goes too: what is left of the last desktop keeps the next one from starting.
# A fresh login screen; what the journal says from here on belongs to the next check.
fresh() {
  r 'sudo systemctl stop sddm; sudo systemctl stop user@1000; sudo systemctl start sddm; for _ in $(seq 60); do pgrep -u sddm sddm-greeter >/dev/null && break; sleep 0.5; done; sleep 5' || true
  since=$(r 'date +%s')
}
journal() { r "sudo journalctl --no-pager -o cat --since @$since -t sddm -t sddm-helper"; }
signed_in() { for _ in $(seq "${1:-20}"); do journal | grep -q 'session opened for user lh' && return 0; sleep 0.5; done; return 1; }
desktop() { r 'for _ in $(seq 60); do pgrep -u lh -x plasmashell >/dev/null && exit 0; sleep 0.5; done; exit 1'; }
refused() { ! signed_in 12; }
touch_reader() { r 'sudo timeout 8 python3 /usr/local/share/lh750-scan.py index' >/dev/null 2>&1 || true; }
password() { keys 1 3 5 7 9 1 1 ret; }
pin() { keys 2 4 6 8 1 0 ret; }
wrong() { keys 9 9 9 9 9 9 ret; }
shot() { bash "$vm" screenshot "$out/$1.png" >/dev/null; }

log "signing in at SDDM"
fresh; password
check "the_account_password_signs_in" signed_in
check "and_the_desktop_starts" desktop
# pam_kwallet5 says this when it was given the password that opens the wallet.
journal | grep -i kwallet | sort -u | sed 's/^/INFO /' || true
check "kde_wallet_gets_the_password_as_without_linux_hello" 'journal | grep -qi "pam_kwallet5.*pam_sm_authenticate"'
fresh; pin
check "the_pin_signs_in" signed_in
check "and_the_desktop_starts_after_the_pin" desktop
fresh; keys ret; sleep 1; touch_reader
check "enter_and_then_a_finger_sign_in" signed_in
fresh; wrong
check "a_text_that_is_neither_is_refused" refused
shot 2-refused; password
check "the_password_signs_in_after_that" signed_in
fresh; keys ret
check "an_empty_enter_alone_is_refused" refused

log "after a restart only the PIN (linux-hello#829)"
restart 3-restarted; fresh
keys ret; sleep 1; touch_reader
check "after_a_start_a_finger_does_not_sign_in" refused
sleep 2; pin
check "after_a_start_the_pin_signs_in" signed_in
check "and_the_desktop_starts_after_it" desktop
fresh; keys ret; sleep 1; touch_reader
check "after_the_pin_a_finger_signs_in" signed_in
restart 4-restarted; fresh; password
check "after_a_start_the_account_password_signs_in" signed_in

log "when Linux Hello cannot help"
fresh; for _ in 1 2 3 4 5; do wrong; sleep 6; done
r 'linuxhello-ctl status 2>&1 | head -n 3' | sed 's/^/INFO /' || true
pin; check "the_pin_is_locked_after_wrong_ones" refused
password
check "the_password_signs_in_while_the_pin_is_locked" signed_in
r 'sudo systemctl mask --runtime --now linuxhello-agent >/dev/null 2>&1' || true
fresh; wrong
check "without_the_agent_a_wrong_text_is_refused" refused
sleep 2; password
check "without_the_agent_the_password_signs_in" signed_in
r 'sudo systemctl unmask --runtime linuxhello-agent >/dev/null 2>&1; sudo systemctl start linuxhello-agent' || true

log "removal"
check "apt_removes_everything" 'r "$apt purge -y \"linuxhello*\" libpam-linuxhello"'
check "removal_gives_back_the_file_of_sddm_byte_for_byte" 'r "sudo cmp /etc/pam.d/sddm /root/sddm.before && [ ! -e /etc/pam.d/sddm.linuxhello-orig ]"'
fresh; password
check "the_password_signs_in_after_removal" signed_in

log "put the VM back"
r 'sudo fprintd-delete lh >/dev/null 2>&1; sudo rm -f /etc/systemd/system/fprintd.service.d/zz-lh750.conf /usr/local/share/lh750-scan.py /root/sddm.before; sudo systemctl daemon-reload; sudo systemctl stop fprintd' || true
greetd_instead_of_sddm
[[ "$fail" -eq 0 ]] && echo "ALL PASSED" || echo "$fail FAILED"
exit "$fail"
