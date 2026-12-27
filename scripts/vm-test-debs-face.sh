#!/usr/bin/env bash
# The checks are strings run by eval, which shellcheck does not read; $apt comes from vm-debs-common.sh.
# shellcheck disable=SC2016,SC2034,SC2154
# linux-hello#773 in a VM: the face is ready after nothing but installing Linux Hello's packages and Howdy,
# in either order. Howdy is a stand-in package here, made in the VM, that puts files where Howdy 3.0.2 puts
# them and adds itself to the sign-in files as Howdy does; it recognises everybody. The real Howdy is
# checked by vm-test-face.sh. The infrared camera is the kernel's v4l2loopback with a grey picture, beside
# a colour one. Prints PASS or FAIL per check.
#
#   export LH_VM_NAME=linux-hello-vm-2604-desktop LH_VM_RELEASE=26.04 LH_VM_SSH_PORT=2224
#   scripts/vm.sh up && scripts/vm-test-debs-face.sh
#
# $LH_TREE and $LH_DEBS are as in vm-test-debs-kubuntu.sh. $LH_DEBS_OLD, a directory with packages from
# before linux-hello#773, adds the check of an upgrade. It changes only the VM and takes everything it
# installed out again, but for the camera's kernel module and GStreamer.
set -euo pipefail
source "$(dirname "$0")/../common.sh"
source "$(dirname "$0")/vm-config.sh"
: "${LH_VM_DIR:=$LH_VM_ROOT/${LH_VM_NAME:-linux-hello-vm}}"
vm="$(dirname "$0")/vm.sh"
tree="${LH_TREE:-$CLONE_DIR}"
r() { bash "$vm" ssh "$@"; }
bash "$vm" status | grep -q '^running' || die "the VM is not running: scripts/vm.sh up"
source "$(dirname "$0")/vm-debs-common.sh"
fail=0
check() { local said; if said=$(eval "$2" 2>&1); then echo "PASS $1"; else echo "FAIL $1"; tail -n 4 <<<"$said" | sed 's/^/     /'; fail=$((fail + 1)); fi; }

if [[ -n "${LH_DEBS:-}" ]]; then r 'rm -rf ~/debs && mkdir ~/debs'; tar -C "$LH_DEBS" -c . | r 'tar -C ~/debs -x'; else debs_into_vm; fi
r 'rm -f ~/debs/linuxhello-greeter_*.deb'
purge="$apt purge -y 'linuxhello*' libpam-linuxhello howdy >/dev/null 2>&1"
r "$purge" || true # of a run that was stopped
r '! test -e /lib/security/howdy/compare.py' || die "the VM holds a Howdy that no package owns: remove /lib/security/howdy and /etc/howdy there first"

log "two cameras: a colour one and an infrared one"
r "$apt update -q >/dev/null 2>&1; sudo modprobe -n v4l2loopback 2>/dev/null || $apt install -y -q v4l2loopback-dkms linux-headers-\$(uname -r) >/dev/null 2>&1
$apt install -y -q gstreamer1.0-tools gstreamer1.0-plugins-good gstreamer1.0-plugins-base >/dev/null 2>&1
sudo systemctl stop lh773-cam8 lh773-cam9 2>/dev/null; sudo modprobe -r v4l2loopback 2>/dev/null
sudo modprobe v4l2loopback devices=2 video_nr=8,9 card_label=colour,infrared exclusive_caps=1,1
for c in 8:YUY2 9:GRAY8; do
  sudo systemd-run -q --unit=lh773-cam\${c%:*} gst-launch-1.0 -q videotestsrc ! video/x-raw,format=\${c#*:},width=320,height=240,framerate=5/1 ! v4l2sink device=/dev/video\${c%:*}
done; sleep 3; systemctl is-active -q lh773-cam8 lh773-cam9" || die "the cameras did not start"

log "a stand-in for Howdy's package"
r 'rm -rf ~/howdy ~/howdy.deb; mkdir -p ~/howdy/DEBIAN ~/howdy/lib/security/howdy ~/howdy/etc/howdy/models ~/howdy/etc/howdy/dlib-data ~/howdy/usr/share/pam-configs; cd ~/howdy
cp /usr/lib/x86_64-linux-gnu/security/pam_deny.so lib/security/howdy/pam_howdy.so
echo "raise SystemExit(0)" > lib/security/howdy/compare.py
printf "import sys\nopen(\"/etc/howdy/models/%%s.dat\" %% sys.argv[-1], \"w\").write(\"face\")\n" > lib/security/howdy/cli.py
printf "[core]\nuse_cnn = false\n[video]\ntimeout = 4\ndevice_path = none\nmax_height = 320\n" > etc/howdy/config.ini
printf "Name: Howdy\nDefault: yes\nPriority: 512\nAuth-Type: Primary\nAuth:\n\t[success=end default=ignore]\t/lib/security/howdy/pam_howdy.so\n" > usr/share/pam-configs/howdy
printf "Package: howdy\nVersion: 3.0.2\nArchitecture: amd64\nMaintainer: test\nDescription: stand-in for Howdy\n" > DEBIAN/control
printf "#!/bin/sh\n[ -n \"\$2\" ] || pam-auth-update --package\n" > DEBIAN/postinst
printf "#!/bin/sh\n[ \"\$1\" != remove ] || pam-auth-update --package --remove howdy\n" > DEBIAN/prerm
printf "#!/bin/sh\n[ \"\$1\" != purge ] || rm -rf /etc/howdy\n" > DEBIAN/postrm
echo "for f in shape_predictor_5_face_landmarks dlib_face_recognition_resnet_model_v1; do echo data > \$f.dat; done" > etc/howdy/dlib-data/install.sh
chmod 755 DEBIAN/p*; dpkg-deb --root-owner-group -b . ~/howdy.deb >/dev/null
cat > /tmp/ask.py' <<'PY'
# One request to the face helper's socket; prints the number it answers.
import socket, sys
s = socket.socket(socket.AF_UNIX); s.connect("/run/linuxhello-face/" + sys.argv[1]); s.sendall(sys.argv[2].encode() + b"\n"); s.settimeout(30)
d = s.recv(1); print(d[0] if d else "none")
PY
r 'cp /etc/pam.d/common-auth ~/common-auth.before'

linuxhello="$apt install -y ~/debs/*.deb"
howdy="$apt install -y ~/howdy.deb"
has='busctl --system call io.github.LinuxHello.Agent1 /io/github/LinuxHello/Agent1 io.github.LinuxHello.Agent1 HasFace'
ready='systemctl is-active -q linuxhello-face.socket linuxhello-face-enrol.socket && grep -qx "device_path = /dev/.*" /etc/howdy/config.ini && ! grep -q pam_howdy /etc/pam.d/common-auth'
off='! systemctl is-active -q linuxhello-face.socket && ! systemctl is-enabled -q linuxhello-face.socket'

log "Linux Hello first, then Howdy"
check "linux_hello_installs_without_howdy" 'r "$linuxhello"'
check "without_howdy_the_face_is_off_and_status_says_why" 'r "$off && linuxhello-face status | grep -q \"not installed\""'
check "without_howdy_the_agent_says_unavailable" 'r "$has 2>&1 | grep -qi unavailable"'
check "howdy_installs" 'r "$howdy"'
check "the_face_is_ready_after_howdy_came" 'r "$ready"'
r 'linuxhello-face status' | sed 's/^/INFO /' || true
check "the_infrared_camera_was_chosen" 'r "test \$(readlink -f \$(sed -n \"s/^device_path = //p\" /etc/howdy/config.ini)) = /dev/video9"'
check "the_agent_says_that_no_face_is_recorded" 'r "$has | grep -qx \"b false\""'
check "a_face_is_recorded" 'r "test \$(sudo python3 /tmp/ask.py enrol.sock \"add lh ir\") = 0 && $has | grep -qx \"b true\""'
check "a_face_is_recognised" 'r "test \$(sudo python3 /tmp/ask.py face.sock \"check lh ir\") = 0"'
check "the_colour_camera_is_refused" 'r "sudo sed -i s,^device_path.*,device_path\ =\ /dev/video8, /etc/howdy/config.ini; test \$(sudo python3 /tmp/ask.py face.sock \"check lh ir\") = 22"'

check "howdys_data_were_fetched" 'r "test -s /etc/howdy/dlib-data/shape_predictor_5_face_landmarks.dat && sudo linuxhello-face status | grep -q \"data .*there\""'

log "off, on, and Howdy once more"
r 'sudo linuxhello-face disable >/dev/null'
check "disable_switches_it_off" 'r "$off"'
r "$apt install -y --reinstall ~/debs/*.deb >/dev/null 2>&1; $apt install -y --reinstall ~/howdy.deb >/dev/null 2>&1"
check "a_later_installation_leaves_it_off" 'r "$off"'
check "enable_switches_it_on" 'r "sudo linuxhello-face enable && $ready"'
r "$apt purge -y howdy >/dev/null 2>&1; $howdy >/dev/null 2>&1"
check "ready_again_after_howdy_was_installed_anew" 'r "$ready"'

log "removal, and Howdy first"
check "linux_hello_is_removed" 'r "$apt remove -y linuxhello"'
check "howdy_is_back_in_the_sign_in_files" 'r "grep -q pam_howdy /etc/pam.d/common-auth"'
check "with_howdy_there_the_face_is_ready_after_one_installation" 'r "$linuxhello && $ready"'
if [[ -n "${LH_DEBS_OLD:-}" ]]; then
  r "$purge; rm -rf ~/debs-old && mkdir ~/debs-old"; tar -C "$LH_DEBS_OLD" -c . | r 'tar -C ~/debs-old -x; rm -f ~/debs-old/linuxhello-greeter_*.deb'
  r "$apt install -y ~/debs-old/*.deb ~/howdy.deb >/dev/null 2>&1"
  check "the_old_packages_leave_the_face_off" 'r "$off"'
  check "the_upgrade_makes_it_ready" 'r "$linuxhello && $ready"'
fi
denied=$(r 'sudo journalctl -k -b --no-pager | grep "apparmor=\"DENIED\"" | grep linuxhello-face | tail -3' || true)
if [[ -z "$denied" ]]; then echo "PASS no_apparmor_denial_of_the_face_helper"; else echo "FAIL no_apparmor_denial_of_the_face_helper"; echo "$denied"; fail=$((fail + 1)); fi

r "$purge" || true
check "after_the_removal_of_both_the_sign_in_file_is_as_before" 'r "cmp /etc/pam.d/common-auth ~/common-auth.before && ! test -e /var/lib/linuxhello-face"'
r 'sudo systemctl stop lh773-cam8 lh773-cam9; sudo modprobe -r v4l2loopback; rm -rf ~/howdy ~/howdy.deb ~/common-auth.before ~/debs ~/debs-old ~/lh-src ~/lh.bundle ~/debs.log /tmp/ask.py' || true
echo
if [[ $fail -eq 0 ]]; then echo "All checks passed."; else echo "$fail check(s) failed."; exit 1; fi
