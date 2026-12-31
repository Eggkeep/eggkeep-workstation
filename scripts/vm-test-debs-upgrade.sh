#!/usr/bin/env bash
# The checks are strings run by eval, which shellcheck does not read.
# shellcheck disable=SC2016,SC2034
# eggkeep#940 in a test VM: apt upgrades Eggkeep from one version to a later one. vm-test-debs.sh installs
# the same version a second time; here the packages of $LH_OLD_TREE are installed and used, and then those of
# $LH_TREE take their place. The new programs must run, and what the person and the administrator set up must
# still be there: the PIN, the PAM files, a service that was turned off. Prints PASS or FAIL per check.
#
#   LH_OLD_TREE=<older eggkeep tree> LH_TREE=<newer one> scripts/vm-test-debs-upgrade.sh
#
# The VM must be up: make vm-up; Ubuntu 26.04: make vm-up VM_RELEASE=26.04. In a VM with a desktop it tests
# every package, in one without a desktop all but eggkeep-desktop and eggkeep-settings, which would bring all
# of Plasma along. Both trees are built with `make debs`, see vm-debs-common.sh; the version of a package is
# the last commit, so changes that are not committed do not count. It changes only the VM.
set -euo pipefail
source "$(dirname "$0")/../common.sh"
vm="$(dirname "$0")/vm.sh"
new_tree="${LH_TREE:-$CLONE_DIR}"
old_tree="${LH_OLD_TREE:-}"
r() { bash "$vm" ssh "$@"; }
[[ -n "$old_tree" ]] || die "set LH_OLD_TREE to a tree of the older version"
old_commit=$(git -C "$old_tree" rev-parse --short=7 HEAD)
new_commit=$(git -C "$new_tree" rev-parse --short=7 HEAD)
[[ "$old_commit" != "$new_commit" ]] || die "both trees are at $old_commit: there is nothing to upgrade"
bash "$vm" status | grep -q '^running' || die "the VM is not running: make vm-up"
source "$(dirname "$0")/vm-debs-common.sh"
fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }

r '[ -z "$(dpkg-query -W -f="\${db:Status-Abbrev}\${Package}\n" "*eggkeep*" 2>/dev/null | grep ^.i)" ]' \
  || die "Eggkeep is installed in the VM: purge it there first"
desktop=no; if r 'command -v startplasma-wayland >/dev/null'; then desktop=yes; fi
traces() { r 'sudo find /etc /usr /var/lib -xdev -iname "*eggkeep*" -not -path "/var/lib/apt/*" 2>/dev/null | sort' || true; }
traces_before=$(traces) # what other checks left in the VM
r 'rm -rf ~/debs-old'
tree=$old_tree; debs_into_vm; r 'mv ~/debs ~/debs-old'
tree=$new_tree; debs_into_vm
[[ "$desktop" == yes ]] || r 'rm -f ~/debs*/eggkeep-settings_*.deb ~/debs*/eggkeep-desktop_*.deb'

# "package version" of every installed package of Eggkeep.
versions() { r 'dpkg-query -W -f="\${db:Status-Abbrev} \${Package} \${Version}\n" "*eggkeep*" 2>/dev/null | sed -n "s/^ii *//p"'; }
all_from() { [[ -n "$1" ]] && ! grep -v "\.$2-1~ubuntu" <<<"$1"; }

log "the older version, $old_commit"
check "apt_installs_the_older_version" 'r "$apt install -y ~/debs-old/*.deb"'
installed=$(versions); sed 's/^/INFO /' <<<"$installed"
check "every_package_is_the_older_version" 'all_from "$installed" "$old_commit"'
bash "$vm" up >/dev/null # the policy file that allows a PIN on the VM's software TPM
# The Agent takes the TPM's limit over when it starts, so it starts again once the limit is raised.
r 'sudo tpm2_dictionarylockout --clear-lockout; sudo tpm2_dictionarylockout --setup-parameters --max-tries=100 --recovery-time=10 --lockout-recovery-time=10; sudo systemctl restart eggkeep-agent' >/dev/null 2>&1 || true
r 'id lhup >/dev/null 2>&1 || sudo useradd -m -s /bin/bash lhup; echo "lhup:account-pass" | sudo chpasswd; echo "lhup ALL=(ALL) ALL" | sudo tee /etc/sudoers.d/lhup >/dev/null'
said=$(r 'printf "246810\n246810\n" | sudo -u lhup eggkeep-ctl pin set' 2>&1 || true)
check "a_person_sets_a_pin" 'grep -q Done <<<"$said"'
check "sudo_is_turned_on" 'r "sudo eggkeep-pam enable sudo && eggkeep-pam status | grep -q \"^sudo  *enabled\""'
# An administrator's choice that an upgrade must not undo.
check "the_administrator_turns_the_virtual_key_off" 'r "sudo systemctl disable --now eggkeep-ctap"'

# A sudo in a session at the machine (see vm-test-debs.sh): "<pin> 0" when the PIN opens it.
r 'cat > ~/console-session.sh' < "$new_tree/scripts/ci/console-session.sh"
try_pins() {
  r 'bash -s' "$@" <<'REMOTE' 2>&1 || true
source ~/console-session.sh
console_start lhup
for _ in $(seq 25); do console_at_this_machine && break; sleep 0.2; done
for pin in "$@"; do printf '%s\n' "$pin" | console_run "timeout 60 sudo -S -k -p PASSWORD: id -u" | sed "s/^/$pin /"; done
REMOTE
}
opens() { grep -qE "^$1 (.*:)?0$" <<<"$said"; }
said=$(try_pins 246810); sed 's/^/INFO /' <<<"$said"
check "the_pin_unlocks_sudo_before_the_upgrade" 'opens 246810'

# What people and administrators set up. The lockout record changes at every try, so it is left out.
kept() { r 'sudo find /var/lib/eggkeep /etc/pam.d /etc/eggkeep /etc/greetd -type f -not -name "*lockout*" -exec sha256sum {} + 2>/dev/null | sort -k2' || true; }
kept_before=$(kept)
since=$(r 'date "+%F %T"')

log "the upgrade to $new_commit"
check "apt_upgrades_it" 'r "$apt install -y ~/debs/*.deb"'
installed_new=$(versions); sed 's/^/INFO /' <<<"$installed_new"
check "every_package_is_the_new_version" 'all_from "$installed_new" "$new_commit"'
check "no_package_came_or_went" '[ "$(cut -d" " -f1 <<<"$installed")" = "$(cut -d" " -f1 <<<"$installed_new")" ]'
check "dpkg_has_nothing_left_to_finish" '[ -z "$(r "sudo dpkg --audit")" ]'
kept_after=$(kept)
changed=$(diff <(echo "$kept_before") <(echo "$kept_after") || true)
[[ -z "$changed" ]] || sed 's/^/INFO changed: /' <<<"$changed"
check "the_pin_the_policy_and_the_sign_in_files_are_as_they_were" '[ -n "$kept_before" ] && [ -z "$changed" ]'
check "the_agent_and_the_provider_run" 'r "systemctl is-active eggkeep-agent eggkeep-tpm-provider"'
# A program that was replaced while it ran shows as "(deleted)".
check "they_are_the_new_programs" 'r "for s in agent tpm-provider; do p=\$(systemctl show -p MainPID --value eggkeep-\$s); [ \"\$p\" != 0 ] && exe=\$(sudo readlink /proc/\$p/exe) && case \$exe in *deleted*) exit 1 ;; esac || exit 1; done"'
check "each_runs_under_its_own_profile_in_enforce_mode" 'r "for s in agent tpm-provider; do sudo grep -q \"eggkeep-\$s.*(enforce)\" /proc/\$(systemctl show -p MainPID --value eggkeep-\$s)/attr/current || exit 1; done"'
check "the_virtual_key_stays_off" '! r "systemctl is-enabled --quiet eggkeep-ctap" && ! r "systemctl is-active --quiet eggkeep-ctap"'

log "using the new version"
said=$(try_pins 246810 999999); sed 's/^/INFO /' <<<"$said"
check "the_old_pin_unlocks_sudo" 'opens 246810'
check "a_wrong_pin_does_not" 'grep -q "^999999 " <<<"$said" && ! opens 999999'
changed_pin=$(r 'printf "246810\n135791\n135791\n" | sudo -u lhup eggkeep-ctl pin change' 2>&1 || true)
sed 's/^/INFO /' <<<"$changed_pin"
said=$(try_pins 135791 246810); sed 's/^/INFO /' <<<"$said"
check "a_new_pin_takes_the_place_of_the_old_one" 'opens 135791 && ! opens 246810'
check "the_administrator_turns_the_virtual_key_on_again" 'r "sudo systemctl enable --now eggkeep-ctap && sleep 2 && systemctl is-active eggkeep-ctap"'
if [[ "$desktop" == yes && "$(r '. /etc/os-release && echo "$VERSION_ID"')" != 24.04 ]]; then
  check "system_settings_lists_all_six_pages" '[ "$(r "QT_QPA_PLATFORM=offscreen kcmshell6 --list 2>/dev/null" | grep -cE "^kcm_eggkeep(_pin|_fingerprint|_face|_passkeys|_methods)? ")" = 6 ]'
fi
denied=$(r "sudo journalctl --since '$since' -o cat --no-pager | grep 'apparmor=\"DENIED\"' | grep eggkeep" || true)
[[ -z "$denied" ]] || sed 's/^/INFO /' <<<"$denied" | head -5
check "no_profile_denies_anything" '[ -z "$denied" ]'

log "removal"
r "sudo rm -f /etc/eggkeep/policy.d/10-test-vm.toml; $apt purge -y 'eggkeep*' libpam-eggkeep >/dev/null 2>&1" || true
r 'sudo userdel -r lhup 2>/dev/null; sudo rm -rf /etc/sudoers.d/lhup ~/debs ~/debs-old ~/lh-src ~/lh.bundle ~/debs.log ~/console-session.sh' || true
left=$(comm -13 <(echo "$traces_before") <(traces))
[[ -z "$left" ]] || sed 's/^/INFO left behind: /' <<<"$left"
check "a_purge_leaves_no_file_behind" '[ -z "$left" ]'
bash "$vm" up >/dev/null # for the next check in this VM
[[ "$fail" -eq 0 ]] && echo "ALL PASSED" || echo "$fail FAILED"
exit "$fail"
