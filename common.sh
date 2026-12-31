# Shared defaults; every script sources this and may be run on its own.
: "${ORG:=Eggkeep}"
: "${REPO:=eggkeep}"
: "${OWNER:=atterdag}"
# Where a clone is: ~/projects/<organisation>/<repository>. A clone from before the renaming of 2026-12-30
# (~/projects/LinuxHello/linux-hello ...), or under a short name (architecture), is still found.
if [[ -z "${CLONE_DIR:-}" ]]; then
  old=${REPO/#eggkeep.github.io/linuxhello.github.io}; [[ "$old" != "$REPO" ]] || old=${REPO/#eggkeep/linux-hello}
  for CLONE_DIR in "$HOME/projects"/{"$ORG",LinuxHello}/{"$REPO","$old","${REPO#eggkeep-}"} "$HOME/projects/$ORG/$REPO"; do
    [[ -d "$CLONE_DIR" ]] && break
  done
  unset old
fi
: "${ARCH_SRC:=}"
BOOTSTRAP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${TEMPLATE_DIR:=$BOOTSTRAP_DIR/repo}"
log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
