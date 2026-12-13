#!/usr/bin/env bash
# Every path through main() ends in exit, so the last line's "exit $?" only
# guards the curl | bash read (see the end of the file).
# shellcheck disable=SC2317
#
# MoreBees: one-line bootstrap installer
#
# Run it with the pinned one-liner in README.md, which downloads this file at a
# fixed commit, checks its SHA-256 and then runs it. A file cannot contain its
# own hash, so the pin lives in the README, and scripts/pin.sh rewrites it.
#
# Sets up MoreBees (RenAndStimPi) from one command. The app repository is
# PRIVATE, so on a new computer this script first signs you in to GitHub with
# your own account (a one-time browser device code, no tokens to paste), clones
# the latest release, provisions a read-only DEPLOY KEY for unattended updates,
# and hands off to the installer for this computer. The MoreBees key registrar,
# a workflow in this repository, adds the key through the lab's GitHub App for
# anyone who can read the app repository (request_key_from_registrar); an
# admin's own sign-in adds it only when the registrar gives no key that works.
# With the standalone role and a release whose key script takes --key-only and
# --verify-first (MoreBees v0.5.1 and later), the key steps run in this order:
# GitHub's published SSH host keys into ~/.ssh/known_hosts
# (seed_github_host_keys), the key and its SSH host block (--key-only), its
# registration, then the check, which switches the checkout to the key only once
# GitHub accepts it (--verify-first), so a key that does not work leaves the
# checkout on HTTPS. An admin's sign-in is asked first whether it may add keys,
# and a key it adds is checked to be read-only. A key that GitHub registered but
# that did not work yet is checked once more after the installer, through the
# release it built (_recheck_key). Older releases and the terminal role keep the
# single call that switches the checkout first and checks after.
# The sign-in is removed from this computer as soon as the deploy key works
# (standalone Pi), or after the installer (terminal). There, and at the end of a
# run whose key does not work, a sign-in, this run's or a reused one, stays only
# where the release this computer runs fetches over HTTPS, since its updates use
# it, or, while ~/rso/current holds no release, where the checkout fetches over
# HTTPS with it: it has no deploy key, or, with the newer key steps, a key that
# did not work (finish_auth, _release_not_on_key, _fetches_through_key). When the key
# works, a release folder that a new install's installer made is first pointed
# at it; one that was there before is left as it is, and the run prints the
# command that points it at the key (_point_at_key_line). A sign-in stored
# beside a token in GH_TOKEN or GITHUB_TOKEN counts as a reused one. A run that
# stops earlier signs out only a sign-in it created (refuse).
# GitHub CLI 2.106.0 and later also revoke the token on GitHub when they sign
# out, and GitHub then deletes every deploy key that token added, so sign_out
# keeps a token that added this computer's key, or may have, or that this run
# did not create. Older gh leaves the token valid on GitHub. Revoking "GitHub
# CLI" at https://github.com/settings/applications revokes every gh sign-in of
# the account at once, and deletes every deploy key they added, so the messages
# never suggest it without saying so (_revoke_warning).
#
# On a provisioned Raspberry Pi (standalone role: ~/rso/current exists and
# /etc/rso/role says standalone), it signs in only when the Pi's own deploy key
# cannot fetch the release, and it never changes ~/projects or ~/rso. --only
# re-runs phases with the installed release's own installer; a full run hands off
# to the target release's installer, run from a temporary local copy, and that
# installer asks what to do with the data. A Pi whose first install stopped
# before phase 70's cutover is finished with the steps of a new Pi.
#
# On a Raspberry Pi 5 that starts from an NVMe drive, the NVMe power settings
# are checked (nvme_power_check) on a new or unfinished Pi after the check that
# no installer runs and before the sign-in, and on a provisioned one before the
# hand-off. When the bootstrap adds them to the boot line it stops with status
# 5, because they take effect only at the next boot: restart the Pi, then run
# the same command again.
#
# Two roles, one bootstrap:
#   terminal    (default on a PC) Lab setup wizard: Terminal PC install +
#               Task Pi(s) + ML Module + API service + desktop icon in one run.
#   standalone  (default on a Raspberry Pi, or --standalone) Single-rig Pi:
#               GUI, local NWB data, blue-green update layout. No Terminal PC,
#               no database, no lab subnet.
#
# Environment overrides:
#   RSO_APP_REPO   app repo slug           (default: JConeLab/RenAndStimPi)
#   RSO_GIT_REF    tag/branch/SHA to install (default: latest stable vX.Y.Z);
#                  a reinstall on an installed Pi takes release tags only
#   GH_TOKEN       pre-issued token for fully headless installs (skips the
#                  browser step; needs read access to the app repo, and the
#                  right to open issues in the key registrar's repository; a
#                  classic token needs the repo and read:org scopes, without
#                  which gh before 2.40 calls it not signed in)
#   RSO_KEY_REGISTRAR       0: never ask the key registrar (default 1)
#   RSO_KEY_REGISTRAR_REPO  where the key requests go (default
#                           JConeLab/morebees-installer)
#
# The role flags and the two NVMe flags are consumed here; every other arg is
# forwarded to the installer:
#   ... --standalone                           # single-rig Pi
#   ... --skip-taskpi --skip-ml --dev-mode     # terminal-only test box
#   ... --start-rig-id 01                      # full lab
#   ... --standalone --skip-phase 20           # Pi, skip the DAQ HAT lib
#   ... --add-nvme-power-settings              # Pi 5 on NVMe: add them, no question
#   ... --no-nvme-power-settings               # Pi 5 on NVMe: never add them or stop for them
#
# Exit status: the installer's own (0 installed, 2 installed with problems,
# 3 stopped before installing, the installer having changed nothing, 4
# reinstall undone, 129/130/143 interrupted); 1 when the bootstrap itself fails, with a failure
# report to paste; 5 when the bootstrap added the NVMe power settings to the
# boot line and stopped for a restart, or found that restart still to come. An
# installer's own 5 becomes 1, with the failure report, and so does any other
# 5 on the way out (_on_exit), so that 5 always means the restart; an
# --inventory answer's 5 becomes 1 with a warning instead (_inventory_from_build).
#
# Log: ${XDG_STATE_HOME:-~/.local/state}/morebees/bootstrap-<date>-<pid>.log,
# mode 0600: the bootstrap's own messages only. The installer keeps its own log;
# copying its output here would turn off its live progress line.
#
# Test seams (the test suite points these into a sandbox): MB_BIN_DIR,
# MB_ROLE_FILE, MB_RIGCAM_ENV, MB_RIGCAM_TIMEOUT, MB_REINSTALL_JOURNAL and
# MB_RUN_LOCK (the app installer's own seam for its lock), and for the NVMe check
# MB_DT_MODEL, MB_BOOT_DIR, MB_SYSFS, MB_PROC_CMDLINE, MB_BOOT_ID and MB_TTY (the
# terminal stdin is reattached to and the question is read from). The commands
# the check runs (findmnt, lsblk, journalctl, dmesg, sudo, sync) are found on
# PATH. MB_REGISTRAR_WAIT and MB_REGISTRAR_POLL set how long, in seconds, the
# bootstrap waits for the key registrar's answer (300) and how often it looks (5).
#
# This file contains no secrets. Everything below runs inside main(), called
# on the last line, so a truncated download can never execute half a script.
set -Eeuo pipefail

APP_SLUG="${RSO_APP_REPO:-JConeLab/RenAndStimPi}"
# The name people read: GitHub renamed the app repository JConeLab/MoReBeES and
# forwards the old name, which every address and command here keeps until after V1.
APP_SHOWN="${RSO_APP_REPO:-JConeLab/MoReBeES}"
# The short install command (README: Install), for advice that adds an option to
# it: an option typed after a bare "| bash" never reaches the bootstrap.
INSTALL_URL="https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh"
DEPLOY_ALIAS="github-rso"                     # scripts/setup_terminal_deploy_key.sh
DEPLOY_KEY="$HOME/.ssh/rso_deploy_ed25519"
# GitHub's published SSH host keys (gh api meta --jq '.ssh_keys[]'; their SHA256
# fingerprints are on GitHub's page "GitHub's SSH key fingerprints"), read on
# 2026-12-10. seed_github_host_keys adds them to ~/.ssh/known_hosts before the
# key's first SSH contact. tests/run_tests.sh checks them against GitHub's
# published fingerprints, which it copies (GITHUB_FPS); nothing compares them with
# GitHub's live keys. If GitHub replaces them, replace both, and release again.
GITHUB_HOST_KEYS=(
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg="
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk="
)
# The key registrar (.github/workflows/register-deploy-key.yml in this repository)
# adds every computer's deploy key; an admin's own sign-in is the fallback.
KEY_REGISTRAR="${RSO_KEY_REGISTRAR:-1}"
KEY_REGISTRAR_REPO="${RSO_KEY_REGISTRAR_REPO:-JConeLab/morebees-installer}"
REGISTRAR_WAIT="${MB_REGISTRAR_WAIT:-300}"
REGISTRAR_POLL="${MB_REGISTRAR_POLL:-5}"
STANDALONE_ENTRY="installers/standalone/install_standalone.sh"
# The standalone installer's record (installers/standalone/lib/common.sh). sudo
# resets the environment, so its RSO_STANDALONE_LOG override never reaches it.
STANDALONE_LOG="/var/log/renandstimpi_standalone_installer.log"
WIZARD_LOG="the wizard's log (/tmp/rso_deploy_wizard_<date>.log, named at the top of its output)"
BIN_DIR="${MB_BIN_DIR:-/usr/local/bin}"
ROLE_FILE="${MB_ROLE_FILE:-/etc/rso/role}"
RIGCAM_ENV="${MB_RIGCAM_ENV:-/etc/rso/rigcam.env}"
RIGCAM_TIMEOUT="${MB_RIGCAM_TIMEOUT:-10}"
# What the app installer's reinstall (phase 3b) leaves while it runs, or after it
# was stopped part way: its run journal, root's and only read here, beside the
# maintenance stubs it writes in place of the launchers. And the installer's
# lock (phase 11), whose file holds its holder's process number.
REINSTALL_JOURNAL="${MB_REINSTALL_JOURNAL:-/var/lib/morebees/reinstall-run.json}"
RUN_LOCK="${MB_RUN_LOCK:-/run/lock/morebees-install.lock}"
DT_MODEL="${MB_DT_MODEL:-/proc/device-tree/model}"
BOOT_DIR="${MB_BOOT_DIR:-/boot/firmware}"
SYSFS="${MB_SYSFS:-/sys}"
PROC_CMDLINE="${MB_PROC_CMDLINE:-/proc/cmdline}"
TTY_DEV="${MB_TTY:-/dev/tty}"
BOOT_ID_FILE="${MB_BOOT_ID:-/proc/sys/kernel/random/boot_id}"

# The NVMe power settings: the three kernel settings the kernel itself suggested
# when a drive dropped off the PCIe bus of a Raspberry Pi 5 (app repository,
# WORKLIST W-191). They turn off the drive's and the PCIe link's power saving.
NVME_SETTINGS=(nvme_core.default_ps_max_latency_us=0 pcie_aspm=off pcie_port_pm=off)
# Drive models known to drop off the bus on a Pi 5 without those settings: the
# bootstrap adds them without asking on these. An entry matches, ignoring case,
# any part of the model the drive reports in sysfs (/sys/block/nvme0n1/device/model,
# "KINGSTON SKC3000S512G" for a Kingston KC3000). When a lab reports another
# model that drops, add a part of its model here.
NVME_DROP_MODELS=(KC3000 NM620)

DID_LOGIN=0          # this run created the GitHub session
SIGNIN_REACHED=0     # this run created or reused a GitHub session
SIGNIN_OK=0          # GitHub accepted the session it reused (or the token from GH_TOKEN), or this run's sign-in finished (github_signin)
ACCESS_OK=0          # that session read the app repository in this run (github_signin's check)
GH_HAS_AUTH_TOKEN="" # this gh has `gh auth token`: yes or no, once _gh_has_auth_token has asked
SSH_VERIFIED=0       # the deploy key reached the app repository in this run
KEY_VF=0             # the key steps are --key-only, registration, then --verify-first (provision_deploy_key)
KEY_ADDED_BY_SESSION=0  # this run's GitHub session added the deploy key itself (an admin's)
REGISTRAR_ISSUE=""   # the key request this run opened with the key registrar, as a URL
REGISTRAR_REASON=""  # why that request closed: completed (the key is on the app repository), not_planned, or unknown
KEY_ADD_UNCERTAIN=0  # this run's session tried to add the key and failed without a refusal from GitHub (it may exist)
APP_ADMIN=""         # GitHub said this run's account can (yes) or cannot (no) add deploy keys to the app repository
NO_ACCESS=0          # GitHub answered 404 for the app repository to this run's account (_no_access_yet)
APP_READABLE=0       # GitHub said this run's account can read the app repository, though git could not (_no_access_yet)
BECAME_PROVISIONED=0 # this run's installer made the Pi count as installed: ~/rso/current and the role file (new_install)
SIGNED_OUT=0           # sign_out ran to its end (it may not have removed the sign-in): set once its
                       # sign-out and gh's helper lines are done, so a run stopped before then still
                       # names the sign-in it leaves (_on_exit)
STORED_BESIDE_TOKEN=0  # sign_out found a sign-in stored here beside a token in GH_TOKEN or GITHUB_TOKEN
AUTH_FINISHED=0
IN_INSTALLER=0       # the installer is the foreground command
EXITING=0            # _on_exit has started: Ctrl+C, HUP and TERM are ignored from then on
APP_DIR=""           # the checkout this run cloned or synced (new installs only)
CUR_NEW=0            # ~/rso/current holds a release folder this run's installer made, or moved it to (new_install)
POINT_LINE_SHOWN=0   # _point_at_key_line has printed its command in this run
BUILD=""             # temporary clone holding the target installer (installed Pi)
REF=""               # the release this run installs
ROLE=""              # terminal | standalone -- resolved by parse_role
ARGS=()              # everything left after the role flags are consumed
LOG_FILE=""
INSTALLER_LOG=""
BOOTSTRAP_STEP="startup"
INSTALLED=0          # standalone role: a MoreBees install was found ...
PROVISIONED=0        # ... and it is finished: ~/rso/current and role standalone
CUR="$HOME/rso/current"
CUR_OK=0             # ~/rso/current resolves to a git checkout
O=""                 # the installed release tag, empty when unknown
INSTALL_DIR=""       # the install folder baked into the renandstimpi-gui wrapper
SRC=""               # the local checkout a reinstall copies from
SRC_URL=""           # its origin
ONLY_INSTALLER=""    # --only on an installed Pi: the installer to run ...
ONLY_REF=""          # ... the tag it belongs to ...
ONLY_FROM=""         # ... and where it came from, in words
REMOTE_TAGS=""
LS_OUT=""
REF_KIND=""
SEMVER_CMP=""
NVME_FORCE=0         # --add-nvme-power-settings: add the NVMe power settings without asking
NVME_DECLINE=0       # --no-nvme-power-settings: never add them, and never stop for them
HAVE_TTY=0           # stdin is a terminal to ask on (main reattaches it when it can)
NVME_LINE=""         # a boot line as read, without its newline ...
NVME_NL=""           # ... and its newline, or nothing when it has none
NVME_WHY=""          # why a boot line cannot be used ...
NVME_KIND=""         # ... and what kind of problem that is (_nvme_read_line)
NVME_MISSING=""      # the NVMe power settings a command line lacks ...
NVME_CONFLICT=""     # ... and its parameters that give one of them another value
NVME_WANT=""         # the new boot line, written outside the boot folder ...
NVME_STAGED=""       # ... and its temporary copy in the boot folder, until the move
NVME_NEW_BACKUP=""   # a backup this run made, removed again when the change fails
NVME_DASHDASH=0      # the command line has a bare --: the kernel passes what follows to init
NVME_FAILED=""       # why a change the bootstrap decided on was not made
NVME_PENDING_NAME="nvme-restart-pending"  # in _state_dir: the boot in which this bootstrap changed the line, and the line's SHA-256
NVME_PENDING_BOOT="" # read from that record: the boot ...
NVME_PENDING_SUM=""  # ... and the SHA-256 of the line written then
NVME_RECORDED=1      # 0 when this run changed the line but could not record the restart it stops for
NVME_RESTART=""      # how a message says to restart (_nvme_restart_words)
NVME_RESTART_EXIT=0  # 1 just before the NVMe restart's exit 5, the only 5 a run ends with
NVME_FIX_HOW=""      # how to fix a boot line the bootstrap will not read (_nvme_fix_line) ...
NVME_FIX_CMD=""      # ... and a command for that, when there is one
NVME_CAN_ASK=0       # 1 when the NVMe check may ask: a terminal, and no --non-interactive ...
NVME_NO_ASK=""       # ... and why it may not
MB_IN_USE=()         # what _morebees_in_use found running
JOURNAL=0            # a reinstall's run journal is on this Pi ...
JOURNAL_RUN=""       # ... its run ...
JOURNAL_T=""         # ... and the release it installs, when the journal says
STUBBED=0            # a launcher is a reinstall's maintenance stub
INSTALLER_ACTIVITY=() # what _installer_activity found: the lock's holder, installer processes
ACTIVITY_SHOWN=0     # this run has already printed INSTALLER_ACTIVITY
ONLY_REFUSED=0       # unfinished_reinstall_only's refusal named the unfinished reinstall (_blocked_note)
JOURNAL_T_REFUSED=0  # the same run again would stop the same way (the journal's target refused, or the card on a Pi with a journal or a stub): _blocked_note names RSO_GIT_REF
PREREQS_INSTALLED="" # what ensure_prereqs installed with apt-get in this run, in words
KEY_STEPS_RAN=0      # provision_deploy_key ran the release's deploy-key script in this run
INVENTORY_RUN=0      # --inventory through the target release's installer (inventory_run)
GH_HELPERS_SAVED=0   # _save_gh_git_helpers recorded gh's git helper lines, before github_signin's setup-git
GH_HELPERS_FILE=""   # ... in the file that setup-git writes (_gh_git_config_file)
GH_HELPERS_FILE_NEW=0 # ... which did not exist yet
GH_HELPER_GITHUB=""  # ... github.com's, as _gh_helper_record gives them
GH_HELPERS_COPY=""   # ... and, on the --inventory route, a byte copy of that file (_restore_gh_git_helpers)
GH_PUTBACK_TMP=""    # ... and the file _gh_put_back_copy writes beside it, until renamed over it
GH_HELPER_GIST=""    # ... gist.github.com's, the same way

BLUE='\033[0;34m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

_log() {
    [[ -n "$LOG_FILE" ]] || return 0
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null || true
}
# A closed terminal (a dropped SSH session) must not change the exit status.
info() { echo -e "${BLUE}[bootstrap]${NC} $*" || true; _log "INFO  $*"; }
ok()   { echo -e "${GREEN}[bootstrap]${NC} $*" || true; _log "OK    $*"; }
warn() { echo -e "${YELLOW}[bootstrap]${NC} $*" >&2 || true; _log "WARN  $*"; }

_failure_report() {
    # Paste-able failure report: what a maintainer needs to debug from a
    # chat message instead of a photo of scrollback.
    local report os_name
    # shellcheck disable=SC1091  # the Pi's own file, read only for its name
    os_name="$( (. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME") || uname -sr)"
    report="---- bootstrap failure report (copy/paste this) ----
time:  $(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)
step:  ${BOOTSTRAP_STEP:-startup}
ref:   ${REF:-${RSO_GIT_REF:-<latest>}}
role:  ${ROLE:-unknown}
model: $(tr -d '\0' 2>/dev/null <"$DT_MODEL" || uname -m)
os:    $os_name"
    if [[ -n "$INSTALLER_LOG" ]]; then
        report="$report
installer log: $INSTALLER_LOG"
    fi
    if [[ -n "$LOG_FILE" ]]; then
        report="$report
bootstrap log: $LOG_FILE"
    fi
    report="$report
----------------------------------------------------"
    printf '%s\n' "$report" >&2 || true
    _log "$report"
}

die() {
    echo -e "${RED}[bootstrap]${NC} $*" >&2 || true
    _log "ERROR $*"
    _failure_report
    exit 1
}

# refuse <line>...: stop before anything was changed (exit 3).
refuse() {
    local line
    for line in "$@"; do warn "$line"; done
    _blocked_note
    # A session this run created has nothing left to do once the run stops.
    if [[ "$DID_LOGIN" == 1 && "$SIGNED_OUT" == 0 ]]; then sign_out; fi
    exit 3
}

# _install_line <option>...: how to run the install again with these options
# added. The whole short command only for a run that had no options or settings
# of its own (a Pi's role flag aside); otherwise the person's own command, which
# may carry more (a pinned release, a token, --only), with these added. The run's
# NVMe answer goes with it, so the new run does not undo it.
_install_line() {
    local opts="$*"
    if [[ "$NVME_DECLINE" == 1 && " $opts " != *" --no-nvme-power-settings "* ]]; then
        opts="$opts --no-nvme-power-settings"
    fi
    if [[ "$NVME_FORCE" == 1 && " $opts " != *" --add-nvme-power-settings "* ]]; then
        opts="$opts --add-nvme-power-settings"
    fi
    local i words="" without=""
    if [[ " $opts " == *" --only "* ]]; then
        # An installer that can reinstall refuses --reinstall with --only: name
        # its words (a value given as the next word goes with it).
        for ((i = 0; i < ${#ARGS[@]}; i++)); do
            case "${ARGS[i]}" in
                --reinstall=*) words="${words:+$words }${ARGS[i]}" ;;
                --reinstall)
                    words="${words:+$words }--reinstall"
                    if [[ -n "${ARGS[i+1]:-}" && "${ARGS[i+1]}" != -* ]]; then
                        words="$words ${ARGS[i+1]}"
                        i=$((i + 1))
                    fi
                    ;;
            esac
        done
        [[ -z "$words" ]] || without=" without $words,"
    fi
    if [[ ${#ARGS[@]} -eq 0 && "$ROLE" != terminal
          && -z "${RSO_GIT_REF:-}${RSO_APP_REPO:-}${RSO_KEY_REGISTRAR:-}${RSO_KEY_REGISTRAR_REPO:-}" \
          && -z "${RSO_KEEP_BUILD_CLONE:-}${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        printf 'curl -fsSL %s | bash -s -- %s\n' "$INSTALL_URL" "$opts"
    else
        printf 'the same command again,%s with %s at its end (a command that ends in a bare "bash" becomes "bash -s -- %s")\n' "$without" "$opts" "$opts"
    fi
}

# _state_dir: the bootstrap's own folder, for its log and the record of a
# restart it asked for. XDG_STATE_HOME counts only when it is absolute.
_state_dir() {
    local base="${XDG_STATE_HOME:-}"
    [[ "$base" == /* ]] || base="$HOME/.local/state"   # XDG: relative paths are invalid
    printf '%s/morebees\n' "$base"
}

log_init() {
    # The bootstrap's own record: its messages, the installer's command line and
    # exit status. Not a copy of the installer's output: teeing it would make the
    # installer's stderr a pipe, and its live progress line needs a terminal
    # (rso_terminal_installer/lib/ui.sh, mb_ui_init).
    local dir stamp file sum=""
    dir="$(_state_dir)"
    stamp="$(date '+%Y%m%d-%H%M%S')"
    file="$dir/bootstrap-$stamp-$$.log"
    if ! ( umask 077 && mkdir -p "$dir" && : > "$file" ) 2>/dev/null; then
        warn "could not create a log under $dir; continuing without one."
        return 0
    fi
    chmod 600 "$file" 2>/dev/null || true
    LOG_FILE="$file"
    # The file this run came from, when it is one (curl | bash has none).
    local self="${BASH_SOURCE[0]:-}"
    if [[ -n "$self" && -f "$self" ]] && grep -qxF 'main "$@"; exit $?' "$self" 2>/dev/null; then
        sum="$( (sha256sum "$self" 2>/dev/null || shasum -a 256 "$self" 2>/dev/null) | cut -d' ' -f1)"
    fi
    _log "MoreBees bootstrap: role=$ROLE user=$(id -un 2>/dev/null || true) bootstrap.sh sha256=${sum:-unknown (piped)}"
    _log "arguments for the installer: ${ARGS[*]+"${ARGS[*]}"}"
}

parse_role() {
    # Consume the bootstrap's own flags, the role and the two NVMe flags;
    # everything else is forwarded in order, with split_equals_forms writing
    # --only=<k> and --skip-phase=<k> as two words (the installers refuse an
    # option they do not know).
    local a
    for a in "$@"; do
        case "$a" in
            --standalone) ROLE="standalone" ;;
            --terminal)   ROLE="terminal" ;;
            --add-nvme-power-settings) NVME_FORCE=1 ;;
            --no-nvme-power-settings) NVME_DECLINE=1 ;;
            *) ARGS+=("$a") ;;
        esac
    done

    if [[ -z "$ROLE" ]]; then
        # A Raspberry Pi cannot run the lab wizard (it provisions a Terminal
        # PC: PostgreSQL, the API service, the rig subnet), so defaulting to
        # it here would be a guaranteed-wrong install. Detect and say so.
        if grep -qi "raspberry pi" "$DT_MODEL" 2>/dev/null; then
            ROLE="standalone"
            info "Raspberry Pi detected: this sets up MoreBees for a single rig (the standalone setup)."
        else
            ROLE="terminal"
        fi
    fi
}

split_equals_forms() {
    # Every released standalone installer and lab wizard reads --only and
    # --skip-phase as two words ("--only 20") and refuses "--only=20" as an
    # unknown option, while this script accepts both. Every hand-off forwards
    # ARGS, so rewriting the = forms here gives the installer or wizard of any
    # version the form it reads. An empty value is left as given, so it is
    # still refused instead of reaching an installer as an empty list, which
    # the standalone installer would read as every phase.
    local a split=()
    for a in ${ARGS[@]+"${ARGS[@]}"}; do
        case "$a" in
            --only=?*)       split+=(--only "${a#--only=}") ;;
            --skip-phase=?*) split+=(--skip-phase "${a#--skip-phase=}") ;;
            *)               split+=("$a") ;;
        esac
    done
    ARGS=(${split[@]+"${split[@]}"})
}

ensure_prereqs() {
    BOOTSTRAP_STEP="prerequisites"
    local missing=() cmd
    for cmd in git curl; do
        command -v "$cmd" >/dev/null || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        info "installing prerequisites: ${missing[*]}"
        sudo apt-get update -qq || die "apt-get update failed while installing ${missing[*]}."
        sudo apt-get install -y --no-install-recommends "${missing[@]}" \
            || die "could not install ${missing[*]} with apt-get."
        PREREQS_INSTALLED="$(printf '%s, ' "${missing[@]}")"
        PREREQS_INSTALLED="${PREREQS_INSTALLED%, }"
    fi

    if ! command -v gh >/dev/null; then
        info "installing the GitHub CLI (gh)…"
        if ! sudo apt-get install -y gh 2>/dev/null; then
            # Not in this system's apt sources: use the official GitHub CLI apt
            # repository (their documented install). Raspberry Pi OS Bookworm's
            # own sources have Debian's gh 2.23.0, which the line above installs
            # when the package lists are current.
            sudo install -d -m 0755 /usr/share/keyrings
            curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
                | sudo tee /usr/share/keyrings/githubcli-archive-keyring.gpg >/dev/null \
                || die "could not download the GitHub CLI's signing key."
            sudo chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
                | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
            sudo apt-get update -qq || die "apt-get update failed after adding the GitHub CLI repository."
            sudo apt-get install -y gh || die "could not install the GitHub CLI (gh)."
        fi
        PREREQS_INSTALLED="${PREREQS_INSTALLED:+$PREREQS_INSTALLED, }the GitHub CLI"
    fi
}

github_signin() {
    BOOTSTRAP_STEP="github-sign-in"
    SIGNIN_REACHED=1
    if gh auth status --hostname github.com >/dev/null 2>&1; then
        local who
        who="$(gh api user --jq .login </dev/null 2>/dev/null || true)"
        [[ "$who" =~ ^[A-Za-z0-9-]+$ ]] || who=""
        info "already signed in to GitHub${who:+ as $who} -- reusing that session."
        if [[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] && ! _release_not_on_key; then
            # --no-revoke on a gh that revokes: this run did not make that sign-in.
            local out="gh auth logout --hostname github.com"
            if _gh_revokes_on_logout; then out="$out --no-revoke"; fi
            info "(To use another account, sign this one out first with $out, then run this again.)"
        fi
        SIGNIN_OK=1
    elif [[ "$INVENTORY_RUN" == 1 && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] && _stored_signin; then
        # --inventory leaves a sign-in that was here as it found it, and a new one
        # would replace it (gh keeps one per host): GitHub did not accept it now,
        # or could not be reached.
        warn "GitHub did not accept the GitHub sign-in stored on this computer, or could not be reached."
        warn "--inventory does not sign in over it, since a new sign-in would replace that one."
        if _release_not_on_key; then
            refuse "The release in ~/rso/current fetches over HTTPS with it, so it stays: run --inventory" \
                "again once GitHub accepts it. Nothing was changed."
        fi
        warn "Run it again later; or remove that sign-in, then run it again."
        _logout_advice "To remove it:"
        refuse "Nothing was changed."
    elif [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        # gh auth status checked the token, and gh refuses to sign in while one
        # is set: name the token, and offer no sign-in.
        die "GitHub did not accept the token from GH_TOKEN or GITHUB_TOKEN, or could not be reached: check the token (see GH_TOKEN in the README: a classic token needs repo and read:org), or run this again later."
    else
        echo
        info "One-time GitHub sign-in: a one-time code and a URL appear below."
        info "Open the URL on any device (your phone works), enter the code, and"
        info "authorize with the GitHub account that has access to $APP_SHOWN."
        if [[ "$INVENTORY_RUN" == 1 ]]; then
            info "GitHub asks you to let \"GitHub CLI\" use your repositories: this run uses that sign-in only to"
            info "download the release whose installer says what a reinstall would do, and signs it out at its end."
        else
            info "GitHub asks you to let \"GitHub CLI\" use your repositories: this computer uses that sign-in to"
            info "download MoreBees and to get its own key (an admin's sign-in may add the key itself), and signs it"
            info "out once the computer can update without it."
        fi
        info "Nothing else is asked here, and no browser opens on this computer."
        echo
        # gh asks questions only when its stdin and stdout are both terminals
        # (IOStreams.CanPrompt), so with stdin from /dev/null it asks no git
        # question (a yes there adds the workflow scope), does not wait for
        # Enter, never opens a browser, and prints the URL; the device flow
        # still polls GitHub until you authorize. GH_PROMPT_DISABLED=1 says the
        # same through gh's own setting. Read in gh v2.23.0 (Debian Bookworm's)
        # and v2.104.0: auth/login/login.go sets Interactive only when
        # CanPrompt(); authflow's BrowseURL prints the URL when not interactive;
        # cli/oauth's DeviceFlow then waits in device.Wait, reading no stdin.
        GH_PROMPT_DISABLED=1 gh auth login --hostname github.com --git-protocol https --web </dev/null \
            || die "the GitHub sign-in did not finish, or GitHub could not be reached: run this again, and sign in with an account that can read $APP_SHOWN."
        DID_LOGIN=1
        SIGNIN_OK=1
        _log "signed in to GitHub with a device code"
    fi
    # Let plain git use gh's credentials (the clone runs over https).
    [[ "$GH_HELPERS_SAVED" == 1 ]] || _save_gh_git_helpers
    gh auth setup-git --hostname github.com </dev/null \
        || die "could not let git use the GitHub sign-in (gh auth setup-git failed)."
    # Fail early if the account (or the token from GH_TOKEN) cannot see the app repo.
    if ! GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "https://github.com/$APP_SLUG.git" HEAD >/dev/null 2>&1; then
        if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
            die "could not read $APP_SHOWN with the token from GH_TOKEN or GITHUB_TOKEN: it cannot read the repository (use one that can: see GH_TOKEN in the README), or GitHub could not be reached (run this again later)."
        fi
        _no_access_yet
        if [[ "$APP_READABLE" == 1 ]]; then
            die "could not read $APP_SHOWN with git, although GitHub says this account can read it (a network problem, or this computer's git settings): run this again."
        fi
        die "could not read $APP_SHOWN with this GitHub account: it lacks read access (ask an admin for it), or GitHub could not be reached (run this again later)."
    fi
    ACCESS_OK=1
    ok "GitHub access to $APP_SHOWN confirmed"
}

# _no_access_yet: GitHub answers a private repository that an account cannot read
# with 404. Most often the account was invited and has not accepted yet, so say
# so and stop; refuse signs out a sign-in this run made, which added no key. An
# answer that the account can read it sets APP_READABLE; any other, a network
# failure among them, returns for the message after it.
_no_access_yet() {
    local out who also=""
    if out="$(gh api "repos/$APP_SLUG" --silent </dev/null 2>&1)"; then
        APP_READABLE=1
        return 0
    fi
    [[ "$out" == *"HTTP 404"* ]] || return 0
    APP_ADMIN=no
    NO_ACCESS=1
    # A name of the person's own may name no repository at all.
    [[ -z "${RSO_APP_REPO:-}" ]] || also=" (or RSO_APP_REPO names no such repository)"
    who="$(gh api user --jq .login </dev/null 2>/dev/null || true)"
    [[ "$who" =~ ^[A-Za-z0-9-]+$ ]] || who="This GitHub account"
    _log "the app repository answered 404 to this run's account ($who): no access yet"
    if [[ "$DID_LOGIN" == 1 ]]; then
        refuse "$who cannot read $APP_SHOWN yet$also." \
            "If a lab admin invited you, accept the invitation in the email GitHub sent you; if not, ask one to." \
            "Then run the same command again. To use another GitHub account, run it again and sign in with that one."
    fi
    refuse "$who cannot read $APP_SHOWN yet$also." \
        "If a lab admin invited you, accept the invitation in the email GitHub sent you; if not, ask one to," \
        "then run the same command again. To use another GitHub account, sign this one out first (below)."
}

# _gh_git_config_file: the file that git config --global writes, and so gh auth
# setup-git (git's builtin/config.c): GIT_CONFIG_GLOBAL when it is set; otherwise
# ~/.gitconfig, unless that cannot be read and the XDG file can.
_gh_git_config_file() {
    local xdg="${XDG_CONFIG_HOME:-$HOME/.config}/git/config"
    if [[ -n "${GIT_CONFIG_GLOBAL:-}" ]]; then
        printf '%s\n' "$GIT_CONFIG_GLOBAL"
    elif [[ ! -r "$HOME/.gitconfig" && -r "$xdg" ]]; then
        printf '%s\n' "$xdg"
    else
        printf '%s\n' "$HOME/.gitconfig"
    fi
}

# _gh_helper_record <key>: the key's values in GH_HELPERS_FILE, in order, after
# "values " and quoted for eval (any byte but NUL, an empty value included: gh
# writes one to cut the chain of helpers); "absent" when it has none (or the file
# cannot be opened, which setup-git then fails on too); "unknown" when git cannot
# parse the file, which is then left alone.
_gh_helper_record() {
    local v rec="" rc=0
    git config --file "$GH_HELPERS_FILE" --get-all "$1" >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) ;;
        1) printf 'absent'; return 0 ;;
        *) printf 'unknown'; return 0 ;;
    esac
    while IFS= read -r -d '' v; do
        rec+="$(printf '%q' "$v") "
    done < <(git config --file "$GH_HELPERS_FILE" --get-all -z "$1" 2>/dev/null)
    printf 'values %s' "$rec"
}

# _save_gh_git_helpers: record gh's git helper lines (github.com's and
# gist.github.com's) as they are, before gh auth setup-git writes them, so that a
# run that must leave them as it found them (--inventory) can put them back.
_save_gh_git_helpers() {
    GH_HELPERS_FILE="$(_gh_git_config_file)"
    GH_HELPERS_FILE_NEW=0
    [[ -e "$GH_HELPERS_FILE" || -L "$GH_HELPERS_FILE" ]] || GH_HELPERS_FILE_NEW=1
    GH_HELPER_GITHUB="$(_gh_helper_record "credential.https://github.com.helper")"
    GH_HELPER_GIST="$(_gh_helper_record "credential.https://gist.github.com.helper")"
    # --inventory puts the file back byte for byte when only gh's lines changed
    # (_restore_gh_git_helpers): a copy of a regular file, private, removed then.
    GH_HELPERS_COPY=""
    if [[ "$INVENTORY_RUN" == 1 && -f "$GH_HELPERS_FILE" && ! -L "$GH_HELPERS_FILE" && -r "$GH_HELPERS_FILE" ]]; then
        GH_HELPERS_COPY="$(mktemp "${TMPDIR:-/tmp}/morebees-gitconfig.XXXXXX" 2>/dev/null)" || GH_HELPERS_COPY=""
        if [[ -n "$GH_HELPERS_COPY" ]] && ! cat -- "$GH_HELPERS_FILE" > "$GH_HELPERS_COPY" 2>/dev/null; then
            rm -f "$GH_HELPERS_COPY"
            GH_HELPERS_COPY=""
        fi
    fi
    GH_HELPERS_SAVED=1
}

# _gh_helpers_only_change: GH_HELPERS_FILE differs from GH_HELPERS_COPY in gh's
# two keys at most: both, with those keys removed, are the same bytes.
_gh_helpers_only_change() {
    local a b k rc=1
    [[ -f "$GH_HELPERS_FILE" && ! -L "$GH_HELPERS_FILE" && -f "$GH_HELPERS_COPY" ]] || return 1
    a="$(mktemp "${TMPDIR:-/tmp}/morebees-gitconfig.XXXXXX" 2>/dev/null)" || return 1
    b="$(mktemp "${TMPDIR:-/tmp}/morebees-gitconfig.XXXXXX" 2>/dev/null)" || { rm -f "$a"; return 1; }
    if cat -- "$GH_HELPERS_COPY" > "$a" 2>/dev/null && cat -- "$GH_HELPERS_FILE" > "$b" 2>/dev/null; then
        for k in credential.https://github.com.helper credential.https://gist.github.com.helper; do
            git config --file "$a" --unset-all "$k" >/dev/null 2>&1 || true
            git config --file "$b" --unset-all "$k" >/dev/null 2>&1 || true
        done
        if cmp -s "$a" "$b"; then rc=0; fi
    fi
    rm -f "$a" "$b"
    return "$rc"
}

# _gh_put_back_copy: GH_HELPERS_COPY's bytes over GH_HELPERS_FILE, through a file
# beside it that keeps its mode, renamed over it: only if, checked just before the
# rename, the file still differs from the copy in gh's lines alone, and git does
# not hold its lock (<file>.lock, through which git config writes it).
_gh_put_back_copy() {
    local tmp
    GH_PUTBACK_TMP="$(mktemp "$(dirname -- "$GH_HELPERS_FILE")/.gitconfig.morebees.XXXXXX" 2>/dev/null)" \
        || { GH_PUTBACK_TMP=""; return 1; }
    tmp="$GH_PUTBACK_TMP"
    if cp -p -- "$GH_HELPERS_FILE" "$tmp" 2>/dev/null && cat -- "$GH_HELPERS_COPY" > "$tmp" 2>/dev/null \
            && _gh_helpers_only_change && [[ ! -e "$GH_HELPERS_FILE.lock" ]] \
            && mv -f -- "$tmp" "$GH_HELPERS_FILE" 2>/dev/null; then
        GH_PUTBACK_TMP=""
        return 0
    fi
    rm -f "$tmp"
    GH_PUTBACK_TMP=""
    return 1
}

# _restore_gh_git_helper <key> <record>: the key as recorded, when the byte copy
# cannot be used. Values that are as recorded stay where they are; others are put
# back with --replace-all, which writes at the key's last line (so a line can move
# within its section, or to the key's last section), or the key goes when it had
# none. A valueless helper line comes back with an empty value: git config cannot
# write one.
_restore_gh_git_helper() {
    local key="$1" rec="$2" v
    local -a vals=()
    [[ "$rec" == absent || "$rec" == "values "* ]] || return 0
    [[ "$(_gh_helper_record "$key")" != "$rec" ]] || return 0
    if [[ "$rec" == absent ]]; then
        git config --file "$GH_HELPERS_FILE" --unset-all "$key" >/dev/null 2>&1 || true
        return 0
    fi
    eval "vals=(${rec#values })"
    git config --file "$GH_HELPERS_FILE" --replace-all "$key" "${vals[0]}" >/dev/null 2>&1 || true
    for v in "${vals[@]:1}"; do
        git config --file "$GH_HELPERS_FILE" --add "$key" "$v" >/dev/null 2>&1 || true
    done
}

_restore_gh_git_helpers() {
    [[ "$GH_HELPERS_SAVED" == 1 ]] || return 0
    # A put-back cut short (a signal between its write and its rename; this is
    # then _on_exit's pass) left its file beside the config.
    if [[ -n "$GH_PUTBACK_TMP" ]]; then
        rm -f "$GH_PUTBACK_TMP"
        GH_PUTBACK_TMP=""
    fi
    if [[ -n "$GH_HELPERS_COPY" ]]; then
        # Unchanged since the copy: nothing is written. Only gh's lines changed
        # (the usual case): the copy's bytes go back, every line where it was.
        # Otherwise, the keys one by one.
        if cmp -s "$GH_HELPERS_COPY" "$GH_HELPERS_FILE" || _gh_put_back_copy; then
            rm -f "$GH_HELPERS_COPY"
            GH_HELPERS_COPY=""
            _log "the git config file is as github_signin found it, byte for byte"
            return 0
        fi
        rm -f "$GH_HELPERS_COPY"
        GH_HELPERS_COPY=""
    fi
    _restore_gh_git_helper "credential.https://github.com.helper" "$GH_HELPER_GITHUB"
    _restore_gh_git_helper "credential.https://gist.github.com.helper" "$GH_HELPER_GIST"
    # A file that setup-git created, and that is empty again, goes too.
    if [[ "$GH_HELPERS_FILE_NEW" == 1 && -f "$GH_HELPERS_FILE" && ! -L "$GH_HELPERS_FILE" \
            && ! -s "$GH_HELPERS_FILE" ]]; then
        rm -f "$GH_HELPERS_FILE"
    fi
    _log "gh's git helper lines put back as github_signin found them"
}

_remove_gh_git_helpers() {
    # gh auth setup-git writes, per host, an empty helper (which cuts the chain
    # of helpers) and then "!<path>/gh auth git-credential". Without a session
    # they serve nothing, so both go; another tool's helper stays. On the
    # --inventory route they are put back as github_signin found them instead
    # (_restore_gh_git_helpers): removed first, git would drop the emptied
    # section, and the lines would come back at the end of the file.
    if [[ "$INVENTORY_RUN" == 1 && "$GH_HELPERS_SAVED" == 1 ]]; then
        return 0
    fi
    local key rest
    for key in "credential.https://github.com.helper" "credential.https://gist.github.com.helper"; do
        git config --global --get-all "$key" >/dev/null 2>&1 || continue
        git config --global --unset-all "$key" "gh'? auth git-credential\$" >/dev/null 2>&1 || true
        rest="$(git config --global --get-all "$key" 2>/dev/null || true)"
        if [[ -z "${rest//[[:space:]]/}" ]]; then
            git config --global --unset-all "$key" >/dev/null 2>&1 || true
        fi
    done
}

# _gh_revokes_on_logout: this gh revokes the token on GitHub when it signs out
# (GitHub CLI 2.106.0 and later), which its --no-revoke turns off. GitHub then
# deletes every deploy key that token added.
_gh_revokes_on_logout() {
    local help
    help="$(gh auth logout --help </dev/null 2>&1 || true)"
    [[ "$help" == *--no-revoke* ]]
}

# _gh_has_auth_token: this gh has `gh auth token` (GitHub CLI 2.17 and later),
# which reads a stored sign-in without asking GitHub. Ubuntu 22.04's apt gh,
# 2.4.0, does not. Asked once, from gh auth --help's list of commands.
_gh_has_auth_token() {
    if [[ -z "$GH_HAS_AUTH_TOKEN" ]]; then
        local help
        help="$(gh auth --help </dev/null 2>&1 || true)"
        GH_HAS_AUTH_TOKEN=no
        if grep -qE '^[[:space:]]+token:' <<<"$help"; then GH_HAS_AUTH_TOKEN=yes; fi
    fi
    [[ "$GH_HAS_AUTH_TOKEN" == yes ]]
}

# _keep_token: signing out must not revoke the token on GitHub, because it added
# this computer's deploy key (an admin's sign-in), or may have (an add that failed
# without GitHub's refusal), or because this run did not create it and it may
# have added keys before. A key the key registrar added belongs to the lab's
# GitHub App, so a token this run created can go then.
_keep_token() {
    [[ "$KEY_ADDED_BY_SESSION" == 1 || "$KEY_ADD_UNCERTAIN" == 1 || "$DID_LOGIN" != 1 ]]
}

# _revoke_warning: GitHub's page for revoking gh's access revokes every gh
# sign-in of the account at once, and GitHub then deletes every deploy key those
# sign-ins added, on every computer: say so wherever that page could come to mind.
_revoke_warning() {
    # APP_ADMIN describes this run's account on the app repository, so it speaks
    # for a stored sign-in only when no token is set. An account that cannot add
    # deploy keys there holds none of the keys this bootstrap adds (keys it added
    # to repositories of its own are its business): say calmly where to revoke.
    if [[ "$APP_ADMIN" == no && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        info "(It can be revoked at https://github.com/settings/applications, under \"GitHub CLI\", which signs"
        info "out all your gh sign-ins; no MoreBees deploy key depends on them.)"
        return 0
    fi
    warn "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"
    warn "sign-ins at once, and deletes every deploy key they added (README of $KEY_REGISTRAR_REPO:"
    warn "\"Your GitHub sign-in\")."
}

# _logout_advice <lead>: tell the person how to sign this computer out later.
_logout_advice() {
    if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        # gh refuses to sign out while a token is in the environment: the sign-in
        # this advice is for is the one stored here, beside the token.
        _env_logout_advice "$1"
    elif ! _gh_revokes_on_logout; then
        warn "$1 gh auth logout --hostname github.com"
        warn "(this gh leaves its token valid on GitHub, unused, until GitHub revokes it after a year without use)"
        _revoke_warning
    elif _keep_token; then
        warn "$1 gh auth logout --hostname github.com --no-revoke"
        warn "(--no-revoke keeps its token valid on GitHub: revoking it would delete any deploy key it added)"
    else
        warn "$1 gh auth logout --hostname github.com"
        warn "(this gh also revokes its token on GitHub)"
    fi
}

# _key_tied_warning: a deploy key that this run's sign-in or token added hangs on
# it, so say what deletes the key, wherever that sign-in or token is named.
_key_tied_warning() {
    [[ "$KEY_ADDED_BY_SESSION" == 1 ]] || return 0
    if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        warn "That token added this computer's deploy key: deleting the token also deletes the key."
    else
        warn "That sign-in added this computer's deploy key, so revoking it deletes the key, and GitHub"
        warn "itself revokes a sign-in after a year without use: replace the key with one the key"
        warn "registrar adds (README of $KEY_REGISTRAR_REPO: \"Your GitHub sign-in\")."
    fi
}

# _gh_hosts_file: where gh before 2.17 keeps its sign-ins: hosts.yml in its
# configuration folder (GH_CONFIG_DIR, else $XDG_CONFIG_HOME/gh, else
# ~/.config/gh), as internal/config/config_file.go has it in gh 2.4.0.
_gh_hosts_file() {
    if [[ -n "${GH_CONFIG_DIR:-}" ]]; then
        printf '%s\n' "$GH_CONFIG_DIR/hosts.yml"
    elif [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
        printf '%s\n' "$XDG_CONFIG_HOME/gh/hosts.yml"
    else
        printf '%s\n' "$HOME/.config/gh/hosts.yml"
    fi
}

# _stored_signin: a sign-in is stored on this computer, apart from any token in
# GH_TOKEN or GITHUB_TOKEN (which gh's commands use instead while it is set).
# It asks gh's own configuration, never GitHub, so the answer holds when GitHub
# cannot be reached, where gh auth status, which checks the token with GitHub,
# fails: gh auth token, or on a gh before 2.17, which lacks it, an oauth_token
# with a value under the host's entry in hosts.yml, which gh auth logout
# removes (the entry alone can hold settings, as gh config set -h writes them).
_stored_signin() {
    if _gh_has_auth_token; then
        env -u GH_TOKEN -u GITHUB_TOKEN gh auth token --hostname github.com >/dev/null 2>&1
    else
        awk '/^[^ \t]/ { gh = ($0 ~ /^github\.com:[ \t]*$/) }
             gh && /^[ \t]+oauth_token:[ \t]*[^ \t]/ { f = 1 }
             END { exit !f }' "$(_gh_hosts_file)" 2>/dev/null
    fi
}

# _env_token_note: a token from GH_TOKEN or GITHUB_TOKEN is never stored here,
# and stays valid where it was made: say so, and what deletes a key it added.
_env_token_note() {
    info "the GitHub token came from GH_TOKEN or GITHUB_TOKEN; this run did not store it on this computer."
    info "That token stays valid on GitHub until you revoke it where it was made"
    info "(a personal access token: https://github.com/settings/tokens)."
    _key_tied_warning
}

# _env_logout_advice <lead>: how to sign out the sign-in stored here while a token
# is in GH_TOKEN or GITHUB_TOKEN, without revoking its token. This run did not
# check that sign-in, so the advice says nothing of whether its token is valid.
_env_logout_advice() {
    if _gh_revokes_on_logout; then
        warn "$1 env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com --no-revoke"
        warn "(--no-revoke does not revoke its token: revoking it would delete any deploy key it added)"
    else
        warn "$1 env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com"
        warn "(this gh does not revoke its token when it signs out)"
        _revoke_warning
    fi
}

# _env_signout_stored: sign out the sign-in stored on this computer, with the
# token in GH_TOKEN or GITHUB_TOKEN out of the way (gh refuses to log out while
# one is set), and without revoking it: this run did not create it (F34).
_env_signout_stored() {
    local revokes=0
    if _gh_revokes_on_logout; then revokes=1; fi
    if [[ "$revokes" == 1 ]]; then
        env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com --no-revoke </dev/null >/dev/null 2>&1 || true
    else
        env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com </dev/null >/dev/null 2>&1 || true
    fi
    if _stored_signin; then
        warn "the GitHub session stored on this computer could not be removed."
        _env_logout_advice "Remove it with:"
        _log "sign-out of the sign-in stored beside GH_TOKEN failed"
        return 0
    fi
    info "signed out the GitHub session stored on this computer, without revoking it (this run did not create it)."
    if [[ "$revokes" == 0 ]]; then
        info "This gh does not revoke its token when it signs out; GitHub revokes it after a year without use."
        _revoke_warning
    fi
    _log "signed out the sign-in stored beside GH_TOKEN, without revoking it"
}

sign_out() {
    if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        # gh refuses to log out a token that comes from the environment, and this
        # run stored nothing. A sign-in stored here beside that token is a reused
        # one, which goes too, without revoking it (F34), with the reason that a
        # sign-out without a token gives.
        if _stored_signin; then
            STORED_BESIDE_TOKEN=1
            if [[ "$SSH_VERIFIED" == 1 ]] && _fetches_through_key; then
                info "this computer updates with its own deploy key, so this run signs out the GitHub session stored here."
            fi
            _env_signout_stored
        fi
        _remove_gh_git_helpers
        SIGNED_OUT=1
        _env_token_note
        return 0
    fi
    local revokes=0 keep=0 not_revoked=0
    if _gh_revokes_on_logout; then
        revokes=1
        if _keep_token; then keep=1; fi
    fi
    # A gh that does not revoke leaves the token valid, and the run then warns
    # about revoking it, which matters only to an account that can add deploy
    # keys: ask GitHub, while the sign-in is still here, whether this one can.
    # Not on the way out (an --inventory run's, _on_exit), where Ctrl+C no longer
    # stops a call GitHub does not answer, and the answer only shapes that warning.
    if [[ "$revokes" == 0 && -z "$APP_ADMIN" && "$EXITING" == 0 ]]; then _learn_app_admin; fi
    if [[ "$keep" == 1 ]]; then
        gh auth logout --hostname github.com --no-revoke </dev/null >/dev/null 2>&1 || true
    elif ! gh auth logout --hostname github.com </dev/null >/dev/null 2>&1 && [[ "$revokes" == 1 ]]; then
        # A gh that revokes keeps the credentials and fails when the revocation
        # fails or cannot be confirmed: take the token off this computer anyway.
        not_revoked=1
        gh auth logout --hostname github.com --no-revoke </dev/null >/dev/null 2>&1 || true
    fi
    _remove_gh_git_helpers
    SIGNED_OUT=1
    if _stored_signin; then
        warn "the GitHub sign-in could not be removed from this computer."
        _logout_advice "Remove it with:"
        _log "sign-out failed: a sign-in is still stored"
        return 0
    fi
    if [[ "$SSH_VERIFIED" == 1 ]] && _fetches_through_key; then
        info "signed your GitHub account out of this computer (it updates with its own deploy key)."
    else
        info "signed your GitHub account out of this computer."
    fi
    if [[ "$not_revoked" == 1 ]]; then
        warn "gh could not revoke the sign-in token on GitHub, so it is still valid there, unused."
        _revoke_warning
    elif [[ "$revokes" == 1 && "$keep" == 0 ]]; then
        info "This version of gh also revoked the sign-in token on GitHub."
    else
        info "The sign-in token stays valid on GitHub, unused, until GitHub revokes it after a year without use."
        _revoke_warning
    fi
    if [[ "$KEY_ADDED_BY_SESSION" == 1 ]]; then
        _key_tied_warning
    elif [[ "$keep" == 1 && "$KEY_ADD_UNCERTAIN" == 1 ]]; then
        info "(adding the key with that sign-in failed without GitHub refusing it, so the key may exist:"
        info "it signed out without revoking the sign-in)"
    elif [[ "$keep" == 1 ]]; then
        info "(this run did not create that sign-in, so it signed out without revoking it)"
    fi
    local lines="gh's git credential helper lines removed from ~/.gitconfig"
    if [[ "$INVENTORY_RUN" == 1 && "$GH_HELPERS_SAVED" == 1 ]]; then
        lines="gh's git credential helper lines left for --inventory to put back"
    fi
    if [[ "$keep" == 1 ]]; then
        _log "signed out of GitHub with --no-revoke; $lines"
    else
        _log "signed out of GitHub; $lines"
    fi
}

resolve_release_ref() {
    BOOTSTRAP_STEP="resolve-release"
    # Sets $REF to $RSO_GIT_REF or the latest stable vX.Y.Z tag.
    REF="${RSO_GIT_REF:-}"
    if [[ -n "$REF" && ! "$REF" =~ ^[0-9a-f]{7,40}$ ]]; then
        # Validate an explicit pin BEFORE any work: a typo'd tag (the
        # classic: 0.4.7 for v0.4.7, field-found 2026-09-04) otherwise
        # survives until checkout and dies there with a cryptic "could not
        # check out". Raw SHAs are exempt -- ls-remote cannot list them.
        if ! GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code \
                "https://github.com/$APP_SLUG.git" \
                "refs/tags/$REF" "refs/heads/$REF" >/dev/null 2>&1; then
            if GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code \
                    "https://github.com/$APP_SLUG.git" \
                    "refs/tags/v$REF" >/dev/null 2>&1; then
                die "RSO_GIT_REF=$REF does not exist -- did you mean v$REF? (release tags carry the v prefix)"
            fi
            die "RSO_GIT_REF=$REF does not exist on $APP_SHOWN (release tags look like vX.Y.Z)"
        fi
    fi
    if [[ -z "$REF" ]]; then
        # Two steps with explicit errors: a transient ls-remote failure used
        # to abort silently inside the $() under set -e, so neither message
        # below could ever print.
        local raw
        raw="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "https://github.com/$APP_SLUG.git" 'v*')" \
            || die "could not list release tags on $APP_SHOWN (network problem? try again)."
        REF="$(printf '%s\n' "$raw" \
            | sed 's#.*refs/tags/##' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)"
    fi
    [[ -n "$REF" ]] || die "no stable release tag (vX.Y.Z) found on $APP_SHOWN"
    info "installing release: $REF"
}

# _checkout_back_on_https: with the standalone role, a setup copy on the
# deploy-key alias is put back on HTTPS before it is fetched. A first run that
# stopped after the app's key script pointed the copy at the alias (release 5
# and earlier switch it before the key is checked) and before the key was added
# left a copy that no later run could fetch (Jose, 2026-12-10). This run's
# sign-in has just read the app repository over HTTPS (github_signin), so the
# fetch works, and the key steps point the copy at the key again once the key
# works (--verify-first). The terminal role keeps its alias: its wizard needs it.
_checkout_back_on_https() {
    local url err
    [[ "$ROLE" == standalone ]] || return 0
    url="$(_origin_url "$APP_DIR")"
    [[ "$url" == "git@$DEPLOY_ALIAS:"* ]] || return 0
    if err="$(git -C "$APP_DIR" remote set-url origin "https://github.com/$APP_SLUG.git" 2>&1)"; then
        info "the setup copy in $APP_DIR downloads with your GitHub sign-in for now: an earlier"
        info "run left it on this computer's key, and it goes back to the key once the key works."
        _log "origin of $APP_DIR set back to HTTPS before the fetch (it was $url)"
    else
        warn "could not point the checkout in $APP_DIR back at HTTPS; the fetch goes through the deploy key"
        _log "could not set the origin of $APP_DIR back to HTTPS: $(printf '%s\n' "$err" | tail -n 1)"
    fi
}

ensure_app_clone() {
    BOOTSTRAP_STEP="clone-app"
    # Clone (or sync) the app at its canonical location, pinned to $REF.
    # ONE full download; the wizard's installer phase reuses this checkout.
    APP_DIR="$HOME/projects/RenAndStimPi"
    if [[ -d "$APP_DIR/.git" ]]; then
        info "existing checkout at $APP_DIR -- syncing to $REF"
        _checkout_back_on_https
        # --force: without it a tag moved upstream (mistag corrected at the
        # source) makes every rerun die here with a cryptic refusal.
        GIT_TERMINAL_PROMPT=0 git -C "$APP_DIR" fetch --tags --force origin \
            || die "could not download the release into $APP_DIR (network problem? run the same command again)."
        # Prefer the freshly fetched remote ref: `checkout --detach <branch>`
        # resolves the STALE local branch tip (fetch does not advance it), so
        # RSO_GIT_REF=main would silently install outdated code. Tags fall
        # through to the second form.
        GIT_TERMINAL_PROMPT=0 git -C "$APP_DIR" checkout --quiet --detach "origin/$REF" 2>/dev/null \
            || GIT_TERMINAL_PROMPT=0 git -C "$APP_DIR" checkout --quiet --detach "$REF" \
            || die "could not switch the setup copy in $APP_DIR to $REF: it has changes of its own, or an earlier run was cut off there. If you made no changes there, move it aside (mv $APP_DIR $APP_DIR.old) and run the same command again."
    else
        mkdir -p "$(dirname "$APP_DIR")"
        info "downloading MoreBees to $APP_DIR (about 1 GB, progress below)…"
        GIT_TERMINAL_PROMPT=0 git clone --progress "https://github.com/$APP_SLUG.git" "$APP_DIR" \
            || die "could not download $APP_SHOWN into $APP_DIR (network problem? run the same command again)."
        # origin/<ref> first: a bare branch name here trips git's DWIM
        # local-branch creation, which is incompatible with --detach
        # ("fatal: '--detach' cannot be used with '-b/-B/--orphan'",
        # field-found 2026-07-24 on the first branch-ref fresh install).
        GIT_TERMINAL_PROMPT=0 git -C "$APP_DIR" checkout --quiet --detach "origin/$REF" 2>/dev/null \
            || GIT_TERMINAL_PROMPT=0 git -C "$APP_DIR" checkout --quiet --detach "$REF" \
            || die "could not check out $REF in $APP_DIR."
    fi

    # The wizard flow needs the release-sync + credential fixes from v0.2.5.
    if [[ "$REF" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && \
       [[ "$(printf '%s\n' v0.2.5 "$REF" | sort -V | head -1)" != "v0.2.5" ]]; then
        die "this bootstrap requires release v0.2.5 or newer (found $REF)."
    fi

    # Assert the ENTRY POINT this role needs, rather than a second version
    # floor: the file is the fact, and a floor would have to be bumped by hand
    # every time the layout moves.
    if [[ "$ROLE" == "standalone" ]]; then
        [[ -f "$APP_DIR/$STANDALONE_ENTRY" ]] || die \
            "release $REF does not ship the standalone installer ($STANDALONE_ENTRY).
   Install a newer release (RSO_GIT_REF=vX.Y.Z before bash in the one-liner),
   or run the lab wizard flow instead with --terminal."
    else
        [[ -f "$APP_DIR/rso_core/tools/rso_deploy_wizard.sh" ]] \
            || die "lab wizard missing from $REF."
    fi
}

# _registrar_name: this computer's name as a key request gives it: the host name
# without its domain, every character other than a letter, digit, ".", "_" or
# "-" made a "-", at most 63 characters ("morebees-computer" when empty).
_registrar_name() {
    local name
    name="$(hostname 2>/dev/null || true)"
    name="${name%%.*}"
    name="$(printf '%s' "$name" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | cut -c 1-63)"
    printf '%s\n' "${name:-morebees-computer}"
}

_secs_words() {  # _secs_words <seconds>: "5 minutes", "1 minute", "45 seconds" or "1 second"
    if (( $1 == 60 )); then
        printf '1 minute\n'
    elif (( $1 > 60 && $1 % 60 == 0 )); then
        printf '%s minutes\n' "$(( $1 / 60 ))"
    elif (( $1 == 1 )); then
        printf '1 second\n'
    else
        printf '%s seconds\n' "$1"
    fi
}

# request_key_from_registrar <public key file>: ask the key registrar
# (.github/workflows/register-deploy-key.yml in $KEY_REGISTRAR_REPO) to add this
# computer's deploy key. It opens an issue titled "deploy key: <name>" with the
# public key as its body, with this run's GitHub session, and waits until the
# registrar answers by closing it. The registrar adds the key, read-only, when
# the issue's author can read the app repository, which github_signin checked.
# Returns 0 when the request closed (the caller then checks the key;
# REGISTRAR_REASON says whether the key is on the app repository), 1 when the
# registrar is off, the request could not be opened, or no answer came in time.
request_key_from_registrar() {
    local pub="$1" name out url num state wait_for="$REGISTRAR_WAIT" poll="$REGISTRAR_POLL"
    local start next_note
    REGISTRAR_ISSUE=""
    REGISTRAR_REASON=""
    case "$(printf '%s' "$KEY_REGISTRAR" | tr '[:upper:]' '[:lower:]')" in
        0|false|no|off)
            info "the key registrar is off (RSO_KEY_REGISTRAR=$KEY_REGISTRAR)."
            return 1 ;;
    esac
    [[ "$wait_for" =~ ^[0-9]+$ ]] || wait_for=300
    if ! [[ "$poll" =~ ^[0-9]*\.?[0-9]+$ ]] || [[ "$poll" =~ ^[0.]+$ ]]; then poll=5; fi
    name="$(_registrar_name)"
    info "asking the MoreBees key registrar to add it: a request (a GitHub issue) goes to"
    info "$KEY_REGISTRAR_REPO from your account. It is public and shows your GitHub name,"
    info "this computer's name ($name) and its public key; nothing secret."
    if ! out="$(gh issue create --repo "$KEY_REGISTRAR_REPO" --title "deploy key: $name" \
            --body "$(cat "$pub")" </dev/null 2>&1)"; then
        warn "could not open the key request in $KEY_REGISTRAR_REPO."
        _log "gh issue create failed: $(printf '%s\n' "$out" | tail -n 1)"
        return 1
    fi
    url="$(printf '%s\n' "$out" | grep -Eo 'https://[^[:space:]]+/issues/[0-9]+' | tail -n 1 || true)"
    num="${url##*/}"
    if ! [[ "$num" =~ ^[0-9]+$ ]]; then
        warn "opened a key request in $KEY_REGISTRAR_REPO, but gh did not name it."
        return 1
    fi
    REGISTRAR_ISSUE="$url"
    _log "key request opened: $url (computer $name)"
    info "request opened: $url"
    info "waiting for the registrar's answer (up to $(_secs_words "$wait_for"))…"
    start=$SECONDS
    next_note=$((SECONDS + 15))
    while :; do
        state="$(gh issue view "$num" --repo "$KEY_REGISTRAR_REPO" --json state --jq .state </dev/null 2>/dev/null || true)"
        if [[ "$state" == CLOSED ]]; then
            # The close reason tells a registered key (completed) from a refusal
            # or a failure (not_planned). gh 2.23's --json has no stateReason,
            # so it comes from the REST API, which any gh reaches with gh api.
            # On an HTTP error gh prints the error's body instead: anything but
            # the two answers counts as unknown.
            REGISTRAR_REASON="$(gh api "repos/$KEY_REGISTRAR_REPO/issues/$num" --jq .state_reason \
                </dev/null 2>/dev/null || true)"
            case "$REGISTRAR_REASON" in completed|not_planned) ;; *) REGISTRAR_REASON="" ;; esac
            info "the registrar answered (the request is closed); checking the key…"
            _log "key request answered after $((SECONDS - start)) s (${REGISTRAR_REASON:-reason unknown})"
            return 0
        fi
        if (( SECONDS - start >= wait_for )); then
            break
        fi
        if (( SECONDS >= next_note )); then
            info "… still waiting ($((SECONDS - start)) s)"
            next_note=$((next_note + 15))
        fi
        sleep "$poll"
    done
    warn "the key registrar did not answer within $(_secs_words "$wait_for"); the request stays open: $url"
    _log "no answer to the key request within $wait_for s"
    return 1
}

# _key_steps <deploy-key script>: that script takes --key-only and --verify-first
# (MoreBees v0.5.1 and later), the key steps provision_deploy_key uses with the
# standalone role. A script that has the options names them; older ones name
# neither, anywhere in the file.
_key_steps() {
    [[ -f "$1" ]] && grep -qF -- '--key-only' "$1" 2>/dev/null && grep -qF -- '--verify-first' "$1" 2>/dev/null
}

# _key_check <checkout> <deploy-key script>: the key's check after a registration.
# With the newer steps (KEY_VF), --verify-first, which switches the checkout to the
# key only once GitHub accepts it; else the single call of older releases, which
# switches it first and checks after.
# Its output is shown as it comes, less the script's own "then run again" line,
# which names this run's checkout (a reinstall removes its temporary copy, and an
# install retires the checkout): the run prints the command for ~/rso/current
# instead. A check that fails on GitHub's host key gets a pointer to the README.
_key_check() {
    local line admin_steps=0
    if [[ "$KEY_VF" != 1 ]]; then
        bash "$2" --repo "$1"
        return
    fi
    bash "$2" --repo "$1" --verify-first 2>&1 | while IFS= read -r line; do
        case "$line" in
            "[deploy-key] then run again: "*) continue ;;
        esac
        # The registrar added the key: the script's steps for an admin to add it,
        # and the key it prints after them, do not apply.
        if [[ "$REGISTRAR_REASON" == completed ]]; then
            case "$line" in
                "[deploy-key] A repository admin adds this public key"*) admin_steps=1; continue ;;
                "[deploy-key]   https://github.com/"*"/settings/keys -> Add deploy key"*) continue ;;
                ssh-*) if [[ "$admin_steps" == 1 ]]; then admin_steps=0; continue; fi ;;
            esac
        fi
        printf '%s\n' "$line" || true
        if [[ "$line" == *"Host key verification failed"* ]]; then
            warn "GitHub's SSH host key did not match the keys this bootstrap carries: see \"Host key"
            warn "verification failed\" in the README of $KEY_REGISTRAR_REPO."
        fi
    done
    return "${PIPESTATUS[0]}"
}

# _ssh_words: what a network blocks when the key's check cannot reach GitHub.
# --verify-first checks on port 22, or on GitHub's SSH over the HTTPS port where
# port 22 does not answer; the single call of older releases uses port 22 only.
_ssh_words() {
    if [[ "$KEY_VF" == 1 ]]; then
        printf 'SSH to GitHub on port 22, and on port 443 where port 22 does not answer'
    else
        printf 'outbound ssh port 22'
    fi
}

# seed_github_host_keys: GitHub's published host keys (GITHUB_HOST_KEYS) into
# ~/.ssh/known_hosts, for github.com and for GitHub's SSH over the HTTPS port
# ([ssh.github.com]:443), before the key's first SSH contact. The deploy-key
# script's check, and the app's update checks after it, which read the same
# file, then refuse a host that shows another ED25519, ECDSA or RSA key as
# GitHub's, where they would otherwise trust the first key they are shown
# (StrictHostKeyChecking accept-new); a key of a type GitHub does not publish is
# still taken on first use, as before. Only the lines not there yet are added
# (ssh-keygen -F finds hashed ones too), after a newline when the file does not
# end in one; nothing is removed. When the file cannot be written, the check
# trusts the first key, as before.
seed_github_host_keys() {
    local kh="$HOME/.ssh/known_hosts" host key found nl added=0
    if ! { mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"; } 2>/dev/null; then
        _log "could not prepare ~/.ssh for GitHub's host keys"
        return 0
    fi
    for host in github.com "[ssh.github.com]:443"; do
        for key in "${GITHUB_HOST_KEYS[@]}"; do
            if [[ -f "$kh" ]]; then
                found="$(ssh-keygen -F "$host" -f "$kh" 2>/dev/null || true)"
                if [[ "$found" == *"${key#* }"* ]] || grep -qxF -- "$host $key" "$kh" 2>/dev/null; then
                    continue
                fi
            fi
            nl=""
            if [[ "$added" == 0 && -s "$kh" && -n "$(tail -c 1 "$kh" 2>/dev/null)" ]]; then
                nl=$'\n'   # the file's last line has no newline: end it first
            fi
            if ! ( umask 077; printf '%s%s %s\n' "$nl" "$host" "$key" >> "$kh" ) 2>/dev/null; then
                _log "could not add GitHub's host keys to $kh"
                return 0
            fi
            added=$((added + 1))
        done
    done
    if (( added > 0 )); then
        _log "added $added lines of GitHub's published host keys to $kh"
    fi
}

# _prepare_key <checkout> <deploy-key script>: the first key steps with the newer
# steps (KEY_VF): GitHub's host keys into known_hosts, then the key and its SSH
# host block (--key-only), which changes no origin. A key that was here before
# this run is then checked once (--verify-first), so that a key already
# registered needs no request; its output goes to the log, since a key that does
# not work yet is added next. Returns 0 when that key works, 1 when the key needs
# adding, and 2 when the script could not make it.
_prepare_key() {
    local repo_dir="$1" setup="$2" had_key=0 out
    [[ ! -f "$DEPLOY_KEY" ]] || had_key=1
    seed_github_host_keys
    bash "$setup" --repo "$repo_dir" --key-only || return 2
    [[ "$had_key" == 1 ]] || return 1
    info "checking the deploy key that is here already (this can take half a minute)…"
    if out="$(bash "$setup" --repo "$repo_dir" --verify-first 2>&1)"; then
        ok "the deploy key that was here works"
        _log "deploy key verified (it was here before this run)"
        return 0
    fi
    info "it does not work yet."
    _log "the deploy key here before this run does not work yet: $(printf '%s\n' "$out" | grep -m1 -E 'refused|did not answer|failed' || true)"
    return 1
}

# _may_add_keys: whether this run's GitHub sign-in may add deploy keys to the app
# repository, which needs admin rights on it: 0 yes, 1 no (GitHub says so), 2
# unknown (the question failed; on an HTTP error gh prints the error's body).
_may_add_keys() {
    local admin
    admin="$(gh api "repos/$APP_SLUG" --jq .permissions.admin </dev/null 2>/dev/null || true)"
    case "$admin" in
        true) return 0 ;;
        false) return 1 ;;
    esac
    return 2
}

# _learn_app_admin: APP_ADMIN from _may_add_keys, left empty when unknown.
_learn_app_admin() {
    local rc=0
    _may_add_keys || rc=$?
    case "$rc" in 0) APP_ADMIN=yes ;; 1) APP_ADMIN=no ;; esac
}

# _check_key_read_only <public key file>: GitHub lists the deploy key this run's
# sign-in just added as read-only, as gh adds it without --allow-write. When
# GitHub lists it as able to write, the key goes again, since a computer's key
# must not be able to change the app repository, and this returns 1. When the
# list does not answer, or does not show the key, that is logged and the key stays.
_check_key_read_only() {
    local want found id="" ro=""
    want="$(awk 'NR == 1 {print $1 " " $2}' "$1")"
    found="$(gh api --paginate "repos/$APP_SLUG/keys" \
        --jq ".[] | select(.key == \"$want\") | \"\(.id) \(.read_only)\"" </dev/null 2>/dev/null || true)"
    read -r id ro _ <<< "$found" || true
    case "$ro" in
        true)
            _log "GitHub lists the deploy key as read-only (key $id)"
            return 0 ;;
        false) ;;
        *)
            _log "could not confirm that the deploy key is read-only: GitHub's list of deploy keys did not answer, or did not show it"
            return 0 ;;
    esac
    warn "GitHub lists the deploy key this run added as able to write to $APP_SHOWN. A computer's"
    warn "key must be read-only, so this run removes it."
    # Either way the sign-in's token no longer holds a key to keep: revoking it
    # deletes a key it could not remove, as that key should go.
    KEY_ADDED_BY_SESSION=0
    if [[ "$id" =~ ^[0-9]+$ ]] && gh api -X DELETE "repos/$APP_SLUG/keys/$id" </dev/null >/dev/null 2>&1; then
        _log "removed deploy key $id, which could write"
    else
        warn "could not remove it: delete it under https://github.com/$APP_SLUG/settings/keys"
        warn "(revoking this run's GitHub sign-in also deletes it)."
        _log "could not remove deploy key ${id:-(no id)}, which can write"
    fi
    return 1
}

# provision_deploy_key <checkout> [<re-run command>]
provision_deploy_key() {
    BOOTSTRAP_STEP="deploy-key"
    # Give the box its own least-privilege, read-only SSH deploy key so updates
    # never depend on a person's account -- equally true for a standalone Pi,
    # whose in-app update pill runs `git ls-remote` against origin. The key
    # registrar adds it for anyone who can read the app repository, admins
    # included, so the key never depends on a person's token
    # (request_key_from_registrar). When the registrar gives no key that works,
    # an admin's own sign-in adds it; when that fails too, the public key is
    # printed for an admin to add. --repo names the checkout whose origin the
    # setup script switches to the key (every release since v0.2.5 takes it).
    # With the standalone role and a release whose script has the newer steps (KEY_VF), the
    # key is made first (_prepare_key) and checked only after its registration
    # (_key_check), and an admin's sign-in is asked first whether it may add keys
    # (_may_add_keys); a key it adds is checked to be read-only.
    local repo_dir="$1"
    local setup="$repo_dir/scripts/setup_terminal_deploy_key.sh"
    local rerun="${2:-bash $setup}"
    local pub="$DEPLOY_KEY.pub"

    [[ -d "$repo_dir/.git" ]] || return 0   # clone missing (should not happen)
    if [[ ! -f "$setup" ]]; then
        warn "this release has no deploy-key setup script, so this run sets up no deploy key."
        return 0
    fi

    echo
    info "giving this computer its own read-only key for updates (a deploy key)…"
    KEY_STEPS_RAN=1
    if [[ "$ROLE" == standalone ]] && _key_steps "$setup"; then
        KEY_VF=1
        local prep=0
        _prepare_key "$repo_dir" "$setup" || prep=$?
        if [[ "$prep" == 0 ]]; then
            SSH_VERIFIED=1
            return 0
        fi
        if [[ "$prep" == 2 ]]; then
            warn "could not set up the deploy key (its key file, or its entry in ~/.ssh/config): the deploy-key script"
            warn "above says why. Once that is fixed, run the command below; if it then says GitHub refused"
            warn "the key, ask the key registrar by hand (\"Asking the key registrar by hand\" in the README"
            warn "of $KEY_REGISTRAR_REPO) or an admin:"
            warn "    $rerun"
            return 0
        fi
    elif bash "$setup" --repo "$repo_dir"; then
        SSH_VERIFIED=1
        _log "deploy key verified"
        return 0
    fi

    # The key is made, but GitHub does not know it yet: the key registrar adds it.
    local answered=0
    if [[ -f "$pub" ]] && request_key_from_registrar "$pub"; then
        answered=1
        if _key_check "$repo_dir" "$setup"; then
            SSH_VERIFIED=1
            ok "the key registrar added the deploy key, and it works"
            _log "deploy key added by the key registrar ($REGISTRAR_ISSUE) and verified"
            return 0
        fi
        if [[ "$REGISTRAR_REASON" == completed ]]; then
            # The key is on the app repository (the registrar's answer), so an
            # admin's sign-in could not add it again: say what is left.
            warn "the key registrar registered this computer's key ($REGISTRAR_ISSUE), but it does"
            warn "not work from here yet: GitHub may need a minute more to accept a new key, or this"
            warn "network blocks $(_ssh_words). Nothing more is needed from an admin."
            warn "Check the key again with:"
            warn "    $rerun"
            warn "(if it prints steps for adding the key, skip them: the key is there)"
            _rerun_caution "$rerun"
            _log "deploy key on $APP_SLUG ($REGISTRAR_ISSUE) but not verified from here"
            return 0
        fi
    fi

    # No key that works from the registrar: an admin's own sign-in can add it.
    # gh's error, when it fails, tells a key that is in use already from a
    # sign-in that may not add keys.
    local add_err="" admin=0 not_admin=0 write_removed=0 unreachable=0
    if [[ -f "$pub" && "$KEY_VF" == 1 ]]; then
        # Ask first whether this sign-in may add keys, so that an account that may
        # not is told so, rather than trying an add whose refusal says less.
        _may_add_keys || admin=$?
        case "$admin" in 0) APP_ADMIN=yes ;; 1) APP_ADMIN=no ;; esac
        if [[ "$admin" == 1 ]]; then
            not_admin=1
            _log "this run's sign-in has no admin rights on $APP_SLUG, so it does not add the key"
        fi
    fi
    if [[ -f "$pub" && "$not_admin" == 0 ]]; then
        info "adding the key with your own sign-in instead (that needs admin rights on $APP_SHOWN)…"
        if add_err="$(gh repo deploy-key add "$pub" --repo "$APP_SLUG" \
                --title "MoreBees $(hostname) read-only ($(date +%F))" 2>&1 >/dev/null)"; then
            # The key now hangs on this session's token: sign_out keeps the token.
            KEY_ADDED_BY_SESSION=1
            ok "deploy key registered on $APP_SHOWN with your sign-in"
            [[ "$KEY_VF" != 1 ]] || _check_key_read_only "$pub" || write_removed=1
            if [[ "$write_removed" == 0 ]]; then
                # Guard the verify pass: an unguarded failure here (key-propagation
                # delay beyond the setup script's retry budget, or outbound ssh :22
                # blocked) used to abort the whole bootstrap BEFORE the wizard ran,
                # with the key already registered. Degrade instead: finish_auth
                # decides whether the session stays, and says why.
                if _key_check "$repo_dir" "$setup"; then
                    SSH_VERIFIED=1
                    _log "deploy key registered with this run's sign-in and verified"
                else
                    warn "deploy key registered but not verified yet (GitHub propagation delay,"
                    warn "or this network blocks $(_ssh_words)). Continuing; verify later with:"
                    warn "    $rerun"
                    _rerun_caution "$rerun"
                fi
                return 0
            fi
        # GitHub's own refusal (an HTTP 4xx: no admin rights, a key in use) means
        # the key was not added. Any other failure, a lost reply or a 5xx, may
        # have left a key on this session's token: sign_out keeps the token then.
        # A connection that never opened (gh's "error connecting to" a host it could
        # not look up, or "dial tcp" for one that did not answer) added nothing.
        elif [[ "$add_err" == *"error connecting to"* || "$add_err" == *"dial tcp"* ]]; then
            unreachable=1
            _log "deploy-key add: GitHub could not be reached: $(printf '%s\n' "$add_err" | tail -n 1)"
        elif [[ "$add_err" != *"HTTP 4"[0-9][0-9]* ]]; then
            KEY_ADD_UNCERTAIN=1
            _log "deploy-key add failed without a refusal from GitHub: $(printf '%s\n' "$add_err" | tail -n 1)"
        fi
    fi

    warn "could not register the deploy key automatically."
    if [[ "$not_admin" == 1 ]]; then
        warn "Only the key registrar or an admin of $APP_SHOWN can add this key, so this run did not try"
        warn "with your sign-in; nothing is wrong with your account."
    fi
    if [[ "$KEY_VF" == 1 && -f "$pub" ]]; then
        # The newer steps print the key only when a check fails, which not every
        # path here ran, and the lines below refer to it.
        info "this computer's public key, for an admin of $APP_SHOWN to add as a read-only deploy key:"
        cat "$pub" || true
    fi
    if [[ "$KEY_ADD_UNCERTAIN" == 1 ]]; then
        warn "Adding it with your own sign-in failed without GitHub refusing it, so the key may be on"
        warn "$APP_SHOWN already, tied to your sign-in: if it is there, replace it with one the key"
        warn "registrar adds (README of $KEY_REGISTRAR_REPO: \"Your GitHub sign-in\")."
    fi
    if [[ "$add_err" == *"already in use"* ]]; then
        # On the app repository already (the registrar's answer, or an earlier
        # run's) but not working from here, or on another repository or account.
        warn "GitHub says this computer's key is already in use: on $APP_SHOWN already, where it"
        warn "does not work from here (this network may block $(_ssh_words)), or on another"
        warn "repository or an account, and then it needs replacing: see \"A key that is in use"
        warn "elsewhere\" in the README of $KEY_REGISTRAR_REPO. Once the key works, re-run:"
    elif [[ "$answered" == 1 && "$REGISTRAR_REASON" == not_planned ]]; then
        warn "The key registrar did not confirm the key: its answer at $REGISTRAR_ISSUE says why."
        warn "Once that is sorted, or a repository admin has added the public key printed above, re-run:"
    elif [[ "$answered" == 1 ]]; then
        warn "The key registrar answered at $REGISTRAR_ISSUE, but the key does not work from"
        warn "here yet: its answer there says why, or this network blocks $(_ssh_words)."
        warn "Once that is sorted, or a repository admin has added the public key printed above, re-run:"
    elif [[ -n "$REGISTRAR_ISSUE" ]]; then
        warn "Once the key request above is answered, or a repository admin has added the"
        warn "public key printed above, re-run:"
    elif [[ "$unreachable" == 1 ]]; then
        warn "GitHub could not be reached, so the key was not added. Once it can be, ask the key registrar"
        warn "by hand (\"Asking the key registrar by hand\" in the README of $KEY_REGISTRAR_REPO), or send"
        warn "the public key printed above to a repository admin; then re-run:"
    else
        warn "Send the public key printed above to a repository admin, then re-run:"
    fi
    warn "    $rerun"
    _rerun_caution "$rerun"
}

# _fetches_through_key: the release this computer runs fetches through the
# deploy-key alias, so a GitHub session cannot help its updates, even while the
# key does not work: ~/rso/current when it is a checkout, else the checkout this
# run made. A terminal role's checkout counts once a key exists, since
# _ensure_ssh_origin points it at the alias on exit (the wizard may re-clone it);
# a standalone one by its origin, which the key script switches (the older
# single call before its check, --verify-first only once the key works), and
# _ensure_ssh_origin only on exit after a key that worked.
_fetches_through_key() {
    if [[ -d "$CUR/.git" ]]; then
        [[ "$(_origin_url "$CUR")" == "git@$DEPLOY_ALIAS:"* ]]
        return
    fi
    [[ -n "$APP_DIR" && -d "$APP_DIR/.git" && -f "$DEPLOY_KEY" ]] || return 1
    [[ "$ROLE" != standalone ]] || [[ "$(_origin_url "$APP_DIR")" == "git@$DEPLOY_ALIAS:"* ]]
}

# _release_not_on_key: ~/rso/current is a release checkout whose origin is not
# the deploy-key alias (in practice HTTPS), so its updates need a GitHub sign-in.
_release_not_on_key() {
    [[ -d "$CUR/.git" && "$(_origin_url "$CUR")" != "git@$DEPLOY_ALIAS:"* ]]
}

# _nothing_fetches: no release checkout at ~/rso/current and no checkout from
# this run, so a GitHub session serves nothing here.
_nothing_fetches() {
    [[ ! -d "$CUR/.git" ]] && ! [[ -n "$APP_DIR" && -d "$APP_DIR/.git" ]]
}

finish_auth() {
    # A release folder this run's installer made that does not fetch through the
    # key, while the key works: the terminal wizard can re-clone the checkout
    # over HTTPS before it builds ~/rso/current from it. Point that release at the
    # key, as _ensure_ssh_origin does for the checkout (F14), so that its updates
    # need no GitHub session. A release folder that was there before is left
    # alone, and so is the session its updates use (below).
    local err reason line whose="your"
    if [[ "$SSH_VERIFIED" == 1 && "$CUR_NEW" == 1 ]] && _release_not_on_key; then
        if err="$(git -C "$CUR" remote set-url origin "git@$DEPLOY_ALIAS:$APP_SLUG.git" 2>&1)"; then
            info "pointed the release in ~/rso/current at this computer's deploy key (it did not fetch through it)"
            _log "origin of $CUR set to the deploy-key alias"
        else
            # git says why first ("error: could not lock config file ..."), then
            # what failed ("fatal: could not set 'remote.origin.url' to ...").
            reason=""
            while IFS= read -r line; do
                if [[ "$line" == "error: "* ]]; then reason="$line"; break; fi
                [[ -n "$reason" ]] || reason="$line"
            done <<< "$err"
            warn "could not point the release in ~/rso/current at this computer's deploy key:"
            [[ -z "$reason" ]] || warn "    $reason"
            _log "could not set the origin of $CUR to the deploy-key alias: ${reason:-no message}"
            _point_at_key_line "Once that is fixed, point the release at the key with:"
        fi
    fi
    if [[ "$SIGNED_OUT" == 1 ]]; then
        :   # already signed out, right after the key verified (standalone)
    elif [[ "$SSH_VERIFIED" == 1 && "$SIGNIN_REACHED" == 1 ]] && ! _release_not_on_key; then
        # The box now updates via its own deploy key -- drop the broad
        # personal token that was only needed for this bootstrap. F34: sign
        # out on the REUSE path too (not just when this run logged in) -- a
        # session left behind by an earlier aborted run otherwise lingers on
        # the box forever, and "whose session is it" is unknowable anyway.
        sign_out
    elif [[ "$SSH_VERIFIED" == 1 && "$SIGNIN_REACHED" == 1 ]]; then
        # The key works, but the release in ~/rso/current does not fetch through
        # it: it was there before this run, which leaves it as it is, or pointing
        # it at the key failed. Its updates fetch over HTTPS with gh's
        # credentials, so the sign-in they use stays, with the command that moves
        # them to the key.
        if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
            _env_token_note
            if _stored_signin; then
                # This run used the token, not that sign-in, so it says only what
                # fetches with it, not that it works.
                warn "The GitHub session stored on this computer stays: the release in ~/rso/current fetches"
                warn "over HTTPS with it."
                _point_at_key_line
                _env_logout_advice "Then sign that session out with:"
            else
                # gh's helper lines serve nothing without a sign-in stored here.
                _remove_gh_git_helpers
                warn "The release in ~/rso/current fetches over HTTPS, so its updates need a GitHub sign-in."
                _point_at_key_line
            fi
        else
            [[ "$DID_LOGIN" == 1 ]] || whose="the reused"
            warn "keeping $whose GitHub session: the release in ~/rso/current fetches over HTTPS, and"
            warn "its updates use it."
            _point_at_key_line
            _logout_advice "Then sign the session out with:"
            _key_tied_warning
        fi
    elif [[ "$SIGNIN_REACHED" == 1 && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] \
            && { _fetches_through_key || _nothing_fetches; }; then
        # The key does not work from here yet, but this computer fetches through
        # it, never through gh's HTTPS credentials, or nothing is left here to
        # fetch: a session, this run's or a reused one, would only sit on the
        # computer, so it goes (a reused one without revoking it: _keep_token).
        if _fetches_through_key; then
            info "the deploy key does not work from here yet, but this computer fetches through it, not"
            info "through a GitHub session, so this run signs the session out."
        else
            info "no release or checkout is left on this computer for a GitHub session to serve, so this"
            info "run signs the session out."
        fi
        sign_out
    elif [[ "$DID_LOGIN" == 1 ]]; then
        if [[ -d "$CUR/.git" ]]; then
            warn "keeping your GitHub session: this computer fetches over HTTPS, and its updates use it."
        else
            # No release in ~/rso/current yet: the checkout is what fetches with it.
            warn "keeping your GitHub session: the checkout in $APP_DIR"
            warn "fetches over HTTPS with it."
        fi
        if _release_not_on_key && [[ -f "$DEPLOY_KEY" ]]; then
            # Signing out once the key works would stop those updates: the
            # release has to fetch through the key first.
            _point_at_key_line "Once the deploy key works, point the release at it with:"
            _logout_advice "Then sign the session out with:"
        else
            _logout_advice "When you no longer need it, sign it out with:"
        fi
        _key_tied_warning
    elif [[ "$SIGNIN_REACHED" == 1 ]]; then
        if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
            _env_token_note
            if ! _stored_signin; then
                _remove_gh_git_helpers   # they serve nothing without a sign-in stored here
            elif _fetches_through_key || _nothing_fetches; then
                # A sign-in stored beside the token is a reused one (F34): it goes
                # where it serves nothing, and gh's helper lines with it.
                info "nothing on this computer fetches through the GitHub session stored here, so this run signs it out."
                _env_signout_stored
                _remove_gh_git_helpers
            else
                if [[ -d "$CUR/.git" ]]; then
                    warn "The GitHub session stored on this computer stays: the release in ~/rso/current fetches"
                    warn "over HTTPS with it."
                else
                    warn "The GitHub session stored on this computer stays: the checkout in $APP_DIR"
                    warn "fetches over HTTPS with it."
                fi
                if _release_not_on_key && [[ -f "$DEPLOY_KEY" ]]; then
                    _point_at_key_line "Once the deploy key works, point the release at it with:"
                    _env_logout_advice "Then sign that session out with:"
                else
                    _env_logout_advice "When you no longer need it, sign it out with:"
                fi
            fi
        elif _release_not_on_key; then
            warn "a reused GitHub session is still signed in on this box: the release in ~/rso/current"
            warn "fetches over HTTPS, and its updates use it."
            if [[ -f "$DEPLOY_KEY" ]]; then
                _point_at_key_line "Once the deploy key works, point the release at it with:"
                _logout_advice "Then sign the session out with:"
            else
                _logout_advice "When you no longer need it, sign it out with:"
            fi
            _key_tied_warning
        else
            # Left here: no release in ~/rso/current, and a checkout that fetches
            # over HTTPS: it has no deploy key, or, with the newer key steps, a key
            # that did not work (_fetches_through_key, _nothing_fetches).
            warn "a reused GitHub session is still signed in on this box: the checkout in $APP_DIR"
            warn "fetches over HTTPS with it."
            _logout_advice "When you no longer need it, sign it out with:"
            _key_tied_warning
        fi
    fi
    AUTH_FINISHED=1
}

# _run_installer_cmd <command...>: run the installer as the foreground command
# and return its exit status. While it runs, a Ctrl+C or a hang-up is the
# installer's to handle, and _on_signal leaves it alone.
_run_installer_cmd() {
    local rc=0
    _log "running: $*"
    IN_INSTALLER=1
    "$@" || rc=$?
    IN_INSTALLER=0
    _log "installer exit status: $rc"
    return "$rc"
}

run_installer() {
    BOOTSTRAP_STEP="run-installer"
    # sudo's env_reset drops the operator's environment, so a setting the
    # installers read goes on sudo's command line, as RSO_GIT_REF does, and only
    # when it is set: RSO_KEEP_BUILD_CLONE=1 keeps ~/projects/RenAndStimPi,
    # which both installers remove once the release in ~/rso works.
    local keep=()
    [[ -z "${RSO_KEEP_BUILD_CLONE:-}" ]] || keep=("RSO_KEEP_BUILD_CLONE=$RSO_KEEP_BUILD_CLONE")
    echo
    if [[ "$ROLE" == "standalone" ]]; then
        INSTALLER_LOG="$STANDALONE_LOG"
        _bootstrap_changes_note
        info "handing off to the MoreBees standalone-Pi installer (sudo password may be requested)…"
        echo
        # RSO_INSTALL_DIR points the installer at the checkout we already made:
        # without it phase 30 would clone the repo a SECOND time (~600 MB on a
        # Pi's SD card). The blue-green layout is adopted from this tree, after
        # which the app runs from ~/rso/current and this location is incidental.
        # Run as a child (NOT exec): the closing lines come after it.
        _run_installer_cmd sudo RSO_GIT_REF="$REF" RSO_INSTALL_DIR="$APP_DIR" ${keep[@]+"${keep[@]}"} \
            bash "$APP_DIR/$STANDALONE_ENTRY" "$@"
    else
        INSTALLER_LOG="$WIZARD_LOG"
        info "handing off to the MoreBees lab setup wizard (sudo password may be requested)…"
        echo
        _run_installer_cmd sudo RSO_GIT_REF="$REF" ${keep[@]+"${keep[@]}"} bash "$APP_DIR/rso_core/tools/rso_deploy_wizard.sh" "$@"
    fi
}

_git_net() {
    # git against the network with no prompts: no password question, and an
    # ssh that neither asks nor waits long for a port that is blocked.
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=20}" git "$@"
}

_origin_url() {
    # _origin_url <checkout>: origin's URL as configured (git remote get-url
    # would expand any url.insteadOf rule).
    git -C "$1" config --get remote.origin.url 2>/dev/null || true
}

_key_answers() {
    # _key_answers <checkout>: its origin is the deploy-key alias, and it answers.
    local origin
    origin="$(_origin_url "$1")"
    [[ "$origin" == "git@$DEPLOY_ALIAS:"* ]] || return 1
    _git_net -C "$1" ls-remote --exit-code origin HEAD >/dev/null 2>&1
}

_closing_update_line() {
    # "Future updates arrive inside the app" only when it is true: the app runs
    # from ~/rso/current, whose origin is the deploy-key alias, and the key
    # reached GitHub in this run.
    local origin=""
    if [[ -d "$CUR/.git" ]]; then
        origin="$(_origin_url "$CUR")"
    fi
    if [[ "$SSH_VERIFIED" != 1 ]] && _key_answers "$CUR"; then
        SSH_VERIFIED=1
    fi
    if [[ "$SSH_VERIFIED" == 1 && "$origin" == "git@$DEPLOY_ALIAS:"* ]]; then
        ok "Future updates arrive inside the app."
        if [[ "$KEY_ADDED_BY_SESSION" == 1 ]]; then
            if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
                warn "This computer's key was added with your own GitHub token, and goes when that token is deleted or expires."
            else
                warn "This computer's key was added with your own GitHub sign-in, and goes when that sign-in is revoked:"
                warn "GitHub revokes it a year after its last use, about a year from now, since nothing here uses it."
            fi
            warn "Have the key registrar add the key instead (README of $KEY_REGISTRAR_REPO: \"Your GitHub sign-in\")."
        fi
    elif [[ -z "$origin" ]]; then
        warn "There is no release folder at ~/rso/current, so updates do not arrive inside the app yet."
    elif [[ "$origin" != "git@$DEPLOY_ALIAS:"* ]]; then
        warn "The release in ~/rso/current does not fetch through this computer's deploy key ($origin),"
        warn "so updates inside the app need a GitHub sign-in."
        # When the key works, or the run said how to point the release at the key
        # once it does, that command; else the one that sets the key up.
        if [[ "$SSH_VERIFIED" == 1 || "$POINT_LINE_SHOWN" == 1 ]]; then _point_at_key_line; else _key_setup_line; fi
    else
        warn "The deploy key did not reach GitHub in this run, so updates inside the app may not work yet."
        _key_setup_line
    fi
}

_key_setup_line() {
    # The command that sets the key up for the release the app runs from, when
    # that release has it.
    local script="$CUR/scripts/setup_terminal_deploy_key.sh" cmd
    [[ -f "$script" ]] || return 0
    cmd="bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current$(_vf "$script")"
    warn "Set the key up with: $cmd"
    _rerun_caution "$cmd"
}

# _vf <deploy-key script>: " --verify-first" where that release's script has the
# option (v0.5.1 and later). It then checks the key, also over GitHub's SSH on
# port 443 where port 22 is blocked, before it changes ~/.ssh/config or origin.
_vf() {
    if [[ -f "$1" ]] && grep -qF -- '--verify-first' "$1" 2>/dev/null; then
        printf ' --verify-first'
    fi
}

# _rerun_caution <command>: a deploy-key script without --verify-first points the
# release at the key before it checks it, and leaves it there when the check
# fails. A release that fetched over HTTPS then stops updating where SSH to
# GitHub is blocked, so say so for such a release. Before ~/rso/current exists,
# a Pi's release is still to be built from the checkout, which that script's
# first pass points at the key; a Terminal PC's wizard can instead re-clone the
# checkout over HTTPS and build the release from that, so there the caution
# stays (rso_terminal_installer/modules/30-project_management.sh in the app).
_rerun_caution() {
    [[ "$1" != *--verify-first* ]] || return 0
    if [[ -d "$CUR/.git" ]]; then
        _release_not_on_key || return 0
    elif [[ "$ROLE" != terminal ]]; then
        return 0
    fi
    warn "That script points the release at the key before it checks the key, and leaves it there if"
    warn "the check fails. For a release that fetches over HTTPS, run it where SSH to GitHub works, or"
    warn "put the release back with: git -C ~/rso/current remote set-url origin https://github.com/$APP_SLUG.git"
}

# _point_cmd: the command that points the release in ~/rso/current at the deploy
# key and changes nothing until GitHub accepts the key: the release's own script
# with --verify-first where it has it, else a check through the key, then set-url.
_point_cmd() {
    if [[ -n "$(_vf "$CUR/scripts/setup_terminal_deploy_key.sh")" ]]; then
        printf '%s\n' "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first"
    else
        printf '%s\n' "git ls-remote git@$DEPLOY_ALIAS:$APP_SLUG.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin git@$DEPLOY_ALIAS:$APP_SLUG.git"
    fi
}

# _point_at_key_line [<lead>]: for a release in ~/rso/current that does not fetch
# through the deploy key, the command that points it at the key, once a run.
_point_at_key_line() {
    [[ "$POINT_LINE_SHOWN" == 0 ]] || return 0
    POINT_LINE_SHOWN=1
    local lead="Point the release at this computer's deploy key, which works, with:"
    [[ $# -eq 0 ]] || lead="$1"
    warn "$lead"
    warn "    $(_point_cmd)"
    warn "(it changes nothing until GitHub accepts the key)"
}

# _release_dir: the folder ~/rso/current resolves to when it holds a release
# checkout, else nothing.
_release_dir() {
    if [[ -d "$CUR/.git" ]]; then
        (cd "$CUR" 2>/dev/null && pwd -P) || true
    fi
}

_installer_failed() {
    local rc="$1" what="the standalone installer"
    [[ "$ROLE" == standalone ]] || what="the lab wizard"
    echo -e "${RED}[bootstrap]${NC} $what stopped with status $rc; see its output above." >&2 || true
    _log "ERROR $what stopped with status $rc"
    _failure_report
}

# run_end <installer exit status>: say what the status means, then exit with it.
run_end() {
    local rc="$1" what="MoreBees${REF:+ $REF}"
    BOOTSTRAP_STEP="run-installer"
    # Every write from here on is best effort: after a hang-up the terminal is
    # gone, and a failed write must not turn the installer's status into 1.
    echo || true
    if [[ "$ROLE" == standalone ]]; then
        case "$rc" in
            0) ok "$what is installed." ;;
            2) warn "$what is installed with problems; see $INSTALLER_LOG." ;;
            3) warn "Stopped before installing: see the installer's message above." ;;
            4) warn "The reinstall did not finish; the previous installation was put back. See $INSTALLER_LOG." ;;
            129|130|143)
                if [[ "$BECAME_PROVISIONED" == 1 ]]; then
                    # Phase 70's cutover had run, so a run again finds MoreBees
                    # installed: --only runs the phases after it.
                    warn "Interrupted after the installer had set up ~/rso/current, so this Pi now counts as"
                    warn "installed. To finish the install's last steps (75 the camera recorder, 80 the deploy"
                    warn "key, 90 the hardware setup), run:"
                    warn "    $(_install_line --only 75,80,90)"
                else
                    warn "Interrupted. Run the same command again: it finishes or undoes what was started."
                fi ;;
            *) _installer_failed "$rc" ;;
        esac
    else
        # The wizard defines 0, 1 and 3 (its re-run refusal); anything else
        # gets the failure report, as before.
        case "$rc" in
            0) ok "$what is installed." ;;
            3) warn "Stopped before installing: see the installer's message above." ;;
            *) _installer_failed "$rc" ;;
        esac
    fi
    if [[ "$rc" == 0 || "$rc" == 2 ]]; then
        _closing_update_line
    elif [[ "$ROLE" == standalone && ( "$rc" == 3 || "$rc" == 4 ) && "$SIGNIN_REACHED" == 1 \
            && "$SSH_VERIFIED" != 1 && "$POINT_LINE_SHOWN" != 1 ]]; then
        # ~/rso/current still holds the release that was there: the key command
        # printed for after a reinstall can name an option its script lacks. A
        # run that has given the command that points that release at the key
        # adds nothing, as in _closing_update_line.
        _key_setup_line
    fi
    # 5 means the NVMe restart (nvme_power_check). An installer's own 5 is a
    # failure like any other, and the report above names it.
    if [[ "$rc" == 5 ]]; then
        rc=1
    fi
    exit "$rc"
}

# --- NVMe power settings on a Raspberry Pi 5 ----------------------------------
#
# Some NVMe drives drop off the PCIe bus of a Raspberry Pi 5 under heavy writes,
# and the root filesystem then turns read-only, unless the boot line turns off
# their power saving (app repository, WORKLIST W-191). On a Pi 5 whose root
# filesystem is on NVMe and whose boot line lacks any of NVME_SETTINGS,
# nvme_power_check adds the missing ones by itself when the drive is in
# NVME_DROP_MODELS or this boot's kernel log shows a drop. Otherwise it asks
# (No unless the answer is y), and with no terminal to ask on, or with
# --non-interactive, it adds them only for --add-nvme-power-settings. The kernel
# reads the boot line only at boot, so after a change the run stops with status
# 5 for a restart, and a run in that same boot stops again. Every change is
# reversible: a copy of the old line stays beside it, and the log has both
# SHA-256 sums and the undo command. A check that fails changes nothing; when
# the settings are needed or were asked for and cannot be added (a line it will
# not read, one that gives a setting another value, or one with a bare --), the
# run says what is wrong and why they are wanted, and asks whether to go on
# without them; No, or no terminal to ask on, stops it with status 3 rather
# than install without them. An empty boot line, from which the Pi would not
# start, stops the run on any drive. On an
# installed Pi nothing is changed, and no restart is advised, while MoreBees is
# in use. --no-nvme-power-settings turns the settings off: nothing is added,
# asked or stopped for, and the run says what that leaves.

_sha256() {
    (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null) | cut -d' ' -f1
}

# _nvme_nothing <reason>: there is nothing to add on this computer.
_nvme_nothing() {
    _log "NVMe power settings: nothing to do: $1"
    if [[ "$NVME_FORCE" == 1 ]]; then
        info "--add-nvme-power-settings: nothing to add, because $1."
    fi
}

# _nvme_root_source: the device the root filesystem is mounted from.
_nvme_root_source() {
    local src=""
    src="$(findmnt -n -o SOURCE / 2>/dev/null | tail -n 1)" || src=""
    printf '%s\n' "${src%%\[*}"     # a btrfs subvolume reads /dev/nvme0n1p2[/@]
}

# _nvme_root_disk <device>: the disk under the root filesystem's device, through
# any LVM or LUKS layer (lsblk walks the stack); when lsblk cannot say, the
# device's own disk from its name.
_nvme_root_disk() {
    local src="$1" disk=""
    if [[ "$src" == /dev/* ]] && command -v lsblk >/dev/null 2>&1; then
        disk="$(lsblk -nlso NAME,TYPE "$src" 2>/dev/null | awk '$2 == "disk" { print $1; exit }')" || disk=""
    fi
    if [[ -z "$disk" && "$src" =~ ^/dev/(nvme[0-9]+n[0-9]+)(p[0-9]+)?$ ]]; then
        disk="${BASH_REMATCH[1]}"
    fi
    printf '%s\n' "$disk"
}

# _nvme_read_line <file>: read a boot line exactly. Sets NVME_LINE to the line
# and NVME_NL to its newline, or to nothing when the file has none. When the
# file is not one line of text, says why in NVME_WHY and what kind of problem
# in NVME_KIND (link, unreadable, changed, binary, lines, crlf, empty), and
# returns 1, or 2 when it holds no line at all (empty, or only blanks).
_nvme_read_line() {
    local f="$1" content="" all="" text="" LC_ALL=C
    NVME_LINE=""; NVME_NL=""; NVME_WHY=""; NVME_KIND=""
    if [[ -L "$f" ]]; then
        NVME_WHY="$f is a link"; NVME_KIND="link"
        return 1
    fi
    if [[ ! -f "$f" || ! -r "$f" ]]; then
        NVME_WHY="$f cannot be read"; NVME_KIND="unreadable"
        return 1
    fi
    all="$(wc -c <"$f" | tr -d '[:space:]')" || all=""
    text="$(tr -d '\000' <"$f" | wc -c | tr -d '[:space:]')" || text=""
    if [[ -z "$all" || "$all" != "$text" ]]; then
        NVME_WHY="$f holds a byte that is not text"; NVME_KIND="binary"
        return 1
    fi
    # The x keeps the newlines at the end, which command substitution drops.
    { content="$(cat -- "$f" && printf x)"; } 2>/dev/null || {
        NVME_WHY="$f cannot be read"; NVME_KIND="unreadable"
        return 1
    }
    content="${content%x}"
    if [[ "${#content}" != "$all" ]]; then
        NVME_WHY="$f changed while it was being read"; NVME_KIND="changed"
        return 1
    fi
    # Only blanks, newlines included: no line the Pi could start from.
    if [[ -z "${content//[[:space:]]/}" ]]; then
        NVME_WHY="$f is empty"; NVME_KIND="empty"
        return 2
    fi
    if [[ "$content" == *$'\n' ]]; then
        NVME_NL=$'\n'
        content="${content%$'\n'}"
    fi
    if [[ "$content" == *$'\n'* ]]; then
        NVME_WHY="$f has more than one line"; NVME_KIND="lines"
        return 1
    fi
    if [[ "$content" == *$'\r'* ]]; then
        NVME_WHY="$f has a Windows line ending (a carriage return)"; NVME_KIND="crlf"
        return 1
    fi
    NVME_LINE="$content"
}

# _nvme_root_word <file or text>: the root= word the kernel would read from a
# boot line, the first line up to any NUL byte and any bare --; nothing, and
# status 1, when there is none. With -t, the argument is the text itself.
_nvme_root_word() {
    local text="" w
    local -a ws=()
    if [[ "$1" == -t ]]; then
        text="$2"
    else
        IFS= read -r -d '' text <"$1" 2>/dev/null || true
    fi
    text="${text%%$'\n'*}"
    read -r -a ws <<<"$text" || true
    for w in ${ws[@]+"${ws[@]}"}; do
        [[ "$w" != "--" ]] || break
        w="${w%$'\r'}"
        if [[ "$w" == root=?* ]]; then
            printf '%s' "$w"
            return 0
        fi
    done
    return 1
}

# _nvme_scan <command line>: sets NVME_MISSING to the NVME_SETTINGS it lacks,
# NVME_CONFLICT to its parameters that give one of them another value, and
# NVME_DASHDASH to 1 when it has a bare --. It reads the line as the kernel
# does: - and _ are the same in a parameter's name, and what follows a bare --
# goes to init, not to the kernel.
_nvme_scan() {
    local s key w name found
    local -a words=()
    NVME_MISSING=""; NVME_CONFLICT=""; NVME_DASHDASH=0
    read -r -a words <<<"$1" || true
    for w in ${words[@]+"${words[@]}"}; do
        if [[ "$w" == "--" ]]; then
            NVME_DASHDASH=1
            break
        fi
    done
    for s in "${NVME_SETTINGS[@]}"; do
        key="${s%%=*}"
        found=0
        for w in ${words[@]+"${words[@]}"}; do
            [[ "$w" != "--" ]] || break
            name="${w%%=*}"
            [[ "${name//-/_}" == "$key" ]] || continue
            if [[ "$w" == *=* && "${w#*=}" == "${s#*=}" ]]; then
                found=1
            else
                NVME_CONFLICT="${NVME_CONFLICT:+$NVME_CONFLICT }$w"
            fi
        done
        if [[ "$found" == 0 ]]; then
            NVME_MISSING="${NVME_MISSING:+$NVME_MISSING }$s"
        fi
    done
}

# _nvme_model <disk>: the drive's model as sysfs reports it, trimmed.
_nvme_model() {
    local m=""
    m="$(cat "$SYSFS/block/$1/device/model" 2>/dev/null)" || m=""
    m="${m#"${m%%[![:space:]]*}"}"
    printf '%s\n' "${m%"${m##*[![:space:]]}"}"
}

# _nvme_known_drop <model>: the model matches an entry of NVME_DROP_MODELS.
_nvme_known_drop() {
    local model entry
    [[ -n "$1" ]] || return 1
    model="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    for entry in "${NVME_DROP_MODELS[@]}"; do
        entry="$(printf '%s' "$entry" | tr '[:upper:]' '[:lower:]')"
        if [[ -n "$entry" && "$model" == *"$entry"* ]]; then
            return 0
        fi
    done
    return 1
}

# _nvme_drop_logged: this boot's kernel log shows an NVMe drive dropping off the
# bus ("nvme nvme0: controller is down; will reset: ..."): the journal's kernel
# messages, else the kernel's own buffer.
_nvme_drop_logged() {
    local out=""
    out="$(journalctl -k -b 0 --no-pager -q 2>/dev/null)" || out=""
    if [[ -z "$out" ]]; then
        out="$(dmesg 2>/dev/null)" || out=""
    fi
    grep -qE 'nvme[0-9]+: controller is down' <<<"$out"
}

# _nvme_ask <model>: ask on the terminal; returns 0 for yes. Anything but y or
# yes, an empty answer included, is No.
_nvme_ask() {
    local ans="" verdict=no
    warn "This Raspberry Pi 5 starts from an NVMe drive (${1:-its model could not be read}), and its boot line"
    warn "($BOOT_DIR/cmdline.txt) lacks: $NVME_MISSING"
    warn "Without these settings some drives disconnect on a Pi 5, and the Pi then cannot write to its"
    warn "disk until it restarts. They turn off the drive's power saving, so it runs a little warmer."
    warn "This drive is not a model known to disconnect, and this boot's kernel log shows no disconnect."
    printf '%b' "${YELLOW}[bootstrap]${NC} Add them now? This run then stops so that you can restart the Pi. [y/N] " >&2 || true
    read -r ans || true
    # A terminal echoes the Enter that ends the answer; anything else does not.
    [[ -t 0 ]] || { echo >&2 || true; }
    case "$ans" in
        [Yy]|[Yy][Ee][Ss]) verdict=yes ;;
    esac
    _log "NVMe power settings: asked; answer [$ans]: $verdict"
    [[ "$verdict" == yes ]]
}

# _nvme_cleanup: remove what a change that did not happen left: the temporary
# file in the boot folder, a backup this run made, and the prepared new line.
# Only what is there: a sudo that refused the first command must not be asked
# again for a file it never made.
_nvme_cleanup() {
    if [[ -n "$NVME_STAGED" ]]; then
        if [[ -e "$NVME_STAGED" || -L "$NVME_STAGED" ]]; then
            sudo rm -f -- "$NVME_STAGED" </dev/null 2>/dev/null \
                || warn "could not remove $NVME_STAGED; remove it with: sudo rm -f -- $NVME_STAGED"
        fi
        NVME_STAGED=""
    fi
    if [[ -n "$NVME_NEW_BACKUP" ]]; then
        if [[ -e "$NVME_NEW_BACKUP" || -L "$NVME_NEW_BACKUP" ]]; then
            sudo rm -f -- "$NVME_NEW_BACKUP" </dev/null 2>/dev/null \
                || warn "could not remove $NVME_NEW_BACKUP; remove it with: sudo rm -f -- $NVME_NEW_BACKUP"
        fi
        NVME_NEW_BACKUP=""
    fi
    if [[ -n "$NVME_WANT" ]]; then
        rm -f -- "$NVME_WANT" 2>/dev/null || true
        NVME_WANT=""
    fi
}

# _nvme_not_changed <why>: a check failed: undo what was made, and keep why in
# NVME_FAILED for the caller (_nvme_go_on_or_stop).
_nvme_not_changed() {
    _nvme_cleanup
    NVME_FAILED="$1"
    _log "NVMe power settings: not changed: $1"
}

# _nvme_restart_words: sets NVME_RESTART to how to say "restart the Pi". On an
# installed Pi while MoreBees is in use, a restart would end it: the run lists
# what runs, the words say to wait for it, and the function returns 1.
_nvme_restart_words() {
    local found
    NVME_RESTART="restart the Pi (sudo reboot)"
    if [[ "$INSTALLED" == 1 ]] && _morebees_in_use; then
        warn "MoreBees is in use, and a restart would end it:"
        for found in "${MB_IN_USE[@]}"; do warn "  $found"; done
        NVME_RESTART="once what is running has finished and MoreBees is closed, restart the Pi"
        return 1
    fi
    return 0
}

# _nvme_go_on_or_stop <what is wrong> <why they are wanted> <how to fix it, or
# nothing> [<a command for that, on a line of its own>]: the settings are
# wanted, and the bootstrap cannot put them in effect itself. It says what is
# wrong, why they are wanted and how to fix it, then asks whether to go on
# without them (No unless y); No stops the run with nothing changed (status 3).
# With no terminal to ask on, or with --non-interactive, nothing is asked, and
# the run stops the same way. Settings and commands to copy end their line.
_nvme_go_on_or_stop() {
    local ans=""
    warn "$1"
    warn "They are wanted because $2: a drive that disconnects leaves the Pi unable to write to its disk until it restarts."
    _nvme_restart_words || true
    if [[ -n "$3" ]]; then
        warn "$3"
        # printf, not warn: echo -e would read a backslash in the command.
        if [[ -n "${4:-}" ]]; then printf '  %s\n' "$4" >&2 || true; fi
        warn "Then ${NVME_RESTART}, and run the same command again."
    else
        warn "To use them, ${NVME_RESTART}, and run the same command again."
    fi
    if [[ "$NVME_CAN_ASK" != 1 ]]; then
        _log "NVMe power settings: not asked whether to go on without them ($NVME_NO_ASK); stopped"
        refuse "The bootstrap stops here rather than install without them, since $NVME_NO_ASK. Nothing was changed." \
            "To go on without them, run:" "    $(_install_line --no-nvme-power-settings)"
    fi
    printf '%b' "${YELLOW}[bootstrap]${NC} Go on without them? Nothing on the boot line changes. [y/N] " >&2 || true
    read -r ans || true
    # A terminal echoes the Enter that ends the answer; anything else does not.
    [[ -t 0 ]] || { echo >&2 || true; }
    case "$ans" in
        [Yy]|[Yy][Ee][Ss])
            _log "NVMe power settings: asked whether to go on without them; answer [$ans]: yes"
            warn "Going on without the NVMe power settings, as you answered. If the drive disconnects, the Pi cannot write to its disk until it restarts."
            return 0 ;;
    esac
    _log "NVMe power settings: asked whether to go on without them; answer [$ans]: no"
    refuse "Stopped, as you answered. Nothing was changed." \
        "To go on without them next time, without this question, run:" \
        "    $(_install_line --no-nvme-power-settings)"
}

# _nvme_conflict_words: each word of NVME_CONFLICT with the value that its
# setting needs, as "pcie_aspm=force (needs pcie_aspm=off)".
_nvme_conflict_words() {
    local w s name out=""
    local -a ws=()
    read -r -a ws <<<"$NVME_CONFLICT" || true
    for w in ${ws[@]+"${ws[@]}"}; do
        name="${w%%=*}"
        for s in "${NVME_SETTINGS[@]}"; do
            if [[ "${name//-/_}" == "${s%%=*}" ]]; then
                out="${out:+$out, }$w (needs $s)"
            fi
        done
    done
    printf '%s' "$out"
}

# _nvme_after_dashdash <line>: what follows the line's bare --, which the
# kernel passes to init.
_nvme_after_dashdash() {
    local w seen=0 out=""
    local -a ws=()
    read -r -a ws <<<"$1" || true
    for w in ${ws[@]+"${ws[@]}"}; do
        if [[ "$seen" == 1 ]]; then
            out="${out:+$out }$w"
        elif [[ "$w" == "--" ]]; then
            seen=1
        fi
    done
    printf '%s' "$out"
}

# _nvme_by_hand <settings>: how to add these settings to the boot line by hand,
# ending with the settings, so that nothing follows them when they are copied.
_nvme_by_hand() {
    printf 'To add them by hand, put these at the end of the one line in %s, after a space: %s' "$BOOT_DIR/cmdline.txt" "$1"
}

# _nvme_fix_line <settings>: for a boot line the bootstrap will not read
# (NVME_KIND), sets NVME_FIX_HOW to how to fix it and then add these settings
# by hand, ending with the settings, and NVME_FIX_CMD to a command for the fix
# when there is one.
_nvme_fix_line() {
    local f="$BOOT_DIR/cmdline.txt"
    NVME_FIX_CMD=""
    case "$NVME_KIND" in
        crlf)
            NVME_FIX_CMD="sudo sed -i 's/\r\$//' $f"
            NVME_FIX_HOW="To fix it, remove the carriage return with the command below, then put these at the end of the line, after a space: $1" ;;
        lines)
            NVME_FIX_HOW="To fix it, make it one line again, then put these at the end of it, after a space: $1" ;;
        binary)
            NVME_FIX_HOW="To fix it, remove the bytes that are not text (it must be one line of plain text), then put these at the end of it, after a space: $1" ;;
        changed)
            NVME_FIX_HOW="It changed while the bootstrap read it: run the same command again once nothing else edits it. To add them by hand, put these at the end of its one line, after a space: $1" ;;
        *)
            NVME_FIX_HOW="To fix it, make $f a plain file of one line that you can read, then put these at the end of it, after a space: $1" ;;
    esac
}

# _nvme_unbootable_stop <file> <what is wrong> <root device>: the boot line holds
# no root= that the kernel would read, so the Pi would not start from it: stop
# on any drive, and never advise a restart. A copy the bootstrap made is named
# only when it holds the root this Pi started from (/proc/cmdline's root=).
_nvme_unbootable_stop() {
    local f="$1" running="" root="" copy found="" put dev="$3"
    [[ -n "$dev" ]] || dev="its root filesystem's device"
    running="$(cat "$PROC_CMDLINE" 2>/dev/null)" || running=""
    root="$(_nvme_root_word -t "$running")" || root=""
    if [[ -n "$root" ]]; then
        # Newest last: the dated copies sort after the first, by date.
        for copy in "$BOOT_DIR"/cmdline.txt.before-morebees-nvme*; do
            if [[ -f "$copy" ]] && _nvme_read_line "$copy" && [[ "$(_nvme_root_word -t "$NVME_LINE")" == "$root" ]]; then
                found="$copy"
            fi
        done
    fi
    if [[ -n "$found" ]]; then
        put="A copy the bootstrap made, $found, holds the root this Pi started from ($root). Put it back with: sudo cp $found $f && sudo sync -- $f $BOOT_DIR"
    elif [[ -n "$root" ]]; then
        put="Write the line back from a copy or by hand; it must hold the root this Pi started from: $root"
    else
        put="Write the line back from a copy or by hand; it must name this Pi's root partition, $dev"
    fi
    _log "NVMe power settings: stopped: $f $2"
    refuse "$f $2: the Pi would not start from it. Do not restart the Pi until a working line is back." \
        "$put" \
        "Then run the same command again. The bootstrap changed nothing."
}

# _boot_id: this boot's ID, which changes at every start; empty when unknown.
_boot_id() {
    tr -d '[:space:]' 2>/dev/null <"$BOOT_ID_FILE" || true
}

# _nvme_mark_pending <sha256 of the new line>: record, before the move, that this
# run changes the boot line to that line in this boot and stops for a restart
# (_nvme_running_check reads it). The record is the running user's, in
# _state_dir; when it cannot be made, NVME_RECORDED is 0, and the stop says so.
_nvme_mark_pending() {
    local id dir
    id="$(_boot_id)"
    dir="$(_state_dir)"
    if [[ -z "$id" ]]; then
        NVME_RECORDED=0
        _log "NVMe power settings: the pending restart could not be recorded: no boot ID in $BOOT_ID_FILE"
    elif ( umask 077 && mkdir -p "$dir" && printf '%s %s\n' "$id" "$1" >"$dir/$NVME_PENDING_NAME" ) 2>/dev/null; then
        _log "NVMe power settings: restart pending, recorded for boot $id and the line with sha256 $1"
    else
        NVME_RECORDED=0
        _log "NVMe power settings: the pending restart could not be recorded: $dir/$NVME_PENDING_NAME could not be written"
    fi
}
# _nvme_read_pending: NVME_PENDING_BOOT and NVME_PENDING_SUM from the record, or
# empty when there is none.
_nvme_read_pending() {
    NVME_PENDING_BOOT=""; NVME_PENDING_SUM=""
    read -r NVME_PENDING_BOOT NVME_PENDING_SUM _ 2>/dev/null <"$(_state_dir)/$NVME_PENDING_NAME" || true
}
_nvme_clear_pending() {
    rm -f -- "$(_state_dir)/$NVME_PENDING_NAME" 2>/dev/null || true
}

# _nvme_apply <reason>: append NVME_MISSING to the boot line, reversibly.
# Returns 0 once the new line is in place, with INT, HUP and TERM ignored until
# the run stops for the restart, and 1 when a check failed and nothing was
# changed (NVME_FAILED says why). No sudo here reads the terminal: under
# Raspberry Pi OS's use_pty, a Ctrl+C would reach that command alone.
_nvme_apply() {
    local reason="$1" f="$BOOT_DIR/cmdline.txt" backup="$BOOT_DIR/cmdline.txt.before-morebees-nvme"
    local old_line="$NVME_LINE" nl="$NVME_NL" added="$NVME_MISSING" sep=" " new old_sum new_sum undo
    local stale stag mv_rc=0 rec
    NVME_FAILED=""
    # The settings go at the end of the line; the rest stays byte for byte.
    if [[ "$old_line" == *[[:blank:]] ]]; then
        sep=""
    fi
    new="$old_line$sep$added"
    NVME_WANT="$(mktemp "${TMPDIR:-/tmp}/morebees-cmdline.XXXXXX")" || NVME_WANT=""
    if [[ -z "$NVME_WANT" ]] || ! printf '%s%s' "$new" "$nl" >"$NVME_WANT"; then
        _nvme_not_changed "the new line could not be written to a temporary file"
        return 1
    fi
    # Said before the first sudo, which may ask for a password.
    info "Adding $added to the boot line ($f), because $reason; sudo may ask for your password."
    # A temporary file that an earlier run left when the power was cut before
    # its move: nothing names it after a restart, and the firmware never reads
    # it. It goes now. Each name carries the boot it was made in, so a file of
    # this boot, another run's that is still at work, is left alone.
    stag="$(_boot_id)"
    stag="${stag:0:8}"
    [[ -n "$stag" ]] || stag="noboot"
    for stale in "$BOOT_DIR"/cmdline.txt.morebees-new.*; do
        [[ -e "$stale" || -L "$stale" ]] || continue
        case "${stale##*/}" in "cmdline.txt.morebees-new.$stag".*) continue ;; esac
        if sudo rm -f -- "$stale" </dev/null; then
            _log "NVMe power settings: removed $stale, which an earlier run left"
        else
            warn "could not remove $stale, which an earlier run left; remove it with: sudo rm -f -- $stale"
        fi
    done
    # A copy of the line as it is now. An earlier copy is never overwritten:
    # when it holds another line, this one is copied under a dated name.
    if [[ -e "$backup" ]] && ! cmp -s "$backup" "$f"; then
        backup="$backup-$(date '+%Y%m%d-%H%M%S')"
    fi
    if [[ -e "$backup" ]]; then
        if ! cmp -s "$backup" "$f"; then
            _nvme_not_changed "$backup exists and holds another line"
            return 1
        fi
        _log "NVMe power settings: $backup already holds this line; it is kept as it is"
    else
        # Named before the copy, so that a copy that fails part way (a full boot
        # partition) leaves nothing under the name the undo uses.
        NVME_NEW_BACKUP="$backup"
        if ! sudo cp -- "$f" "$backup" </dev/null; then
            _nvme_not_changed "$f could not be copied to $backup"
            return 1
        fi
        if ! cmp -s "$f" "$backup"; then
            _nvme_not_changed "the copy $backup does not match $f"
            return 1
        fi
    fi
    # The new line goes to a temporary file in the same folder, which must read
    # back as one line holding the old line plus the settings and nothing else,
    # and is then moved into place in one step.
    NVME_STAGED="$(sudo mktemp "$BOOT_DIR/cmdline.txt.morebees-new.$stag.XXXXXX" </dev/null)" || NVME_STAGED=""
    if [[ -z "$NVME_STAGED" ]]; then
        _nvme_not_changed "no temporary file could be made in $BOOT_DIR"
        return 1
    fi
    if ! sudo cp -- "$NVME_WANT" "$NVME_STAGED" </dev/null; then
        _nvme_not_changed "the new line could not be written to $NVME_STAGED"
        return 1
    fi
    if ! _nvme_read_line "$NVME_STAGED"; then
        _nvme_not_changed "$NVME_WHY"
        return 1
    fi
    if [[ "$NVME_LINE" != "$new" || "$NVME_NL" != "$nl" ]] || ! cmp -s "$NVME_STAGED" "$NVME_WANT"; then
        _nvme_not_changed "$NVME_STAGED did not read back as the old line plus $added"
        return 1
    fi
    # The move replaces the whole file, so it must still hold the line read.
    if ! _nvme_read_line "$f" || [[ "$NVME_LINE" != "$old_line" || "$NVME_NL" != "$nl" ]]; then
        _nvme_not_changed "$f changed while the new line was prepared"
        return 1
    fi
    # Both files, and the folder's entries for them, reach the drive before the
    # rename points the boot line at the new one. The boot partition is FAT,
    # with no journal: after a power cut during a sync that follows the move,
    # cmdline.txt could name data never written (no root=, and the Pi does not
    # start), and the copy could be lost.
    if ! sudo sync -- "$NVME_STAGED" "$backup" "$BOOT_DIR" </dev/null; then
        _nvme_not_changed "the new line and its copy could not be written through to the drive"
        return 1
    fi
    old_sum="$(_sha256 "$f")"
    new_sum="$(_sha256 "$NVME_WANT")"
    # The undo puts the old line back only while the boot line is still the one
    # written here and its copy still the line before: a line changed since (a
    # clone given new partition IDs, raspi-config) is left as it is, and so is
    # a copy that no longer holds the line it was made from. It writes the line
    # in place, so it writes it through to the drive before anyone restarts.
    # It also removes the restart record, which names the line written here.
    printf -v rec '%q' "$(_state_dir)/$NVME_PENDING_NAME"
    undo="printf '%s  %s\n' $new_sum $f $old_sum $backup | sha256sum -c --quiet && sudo cp $backup $f && sudo sync -- $f $BOOT_DIR && rm -f -- $rec"
    # Nothing interrupts the record, the move and the stop that follows: a
    # Ctrl+C or a hang-up between them would leave a change with no record, no
    # undo line or no restart message, or a record of a change never made.
    trap '' INT HUP TERM
    _log "NVMe power settings: changing $f, because $reason"
    _log "NVMe power settings: line before: $old_line"
    _log "NVMe power settings: line after:  $new"
    _log "NVMe power settings: sha256 before $old_sum, after $new_sum"
    _log "NVMe power settings: the line before is kept in $backup"
    _log "NVMe power settings: undo command: $undo"
    _log "NVMe power settings: after the undo, restart the Pi"
    _nvme_mark_pending "$new_sum"
    # The status alone does not decide: the rename happened exactly when the
    # temporary file is gone.
    sudo mv -f -- "$NVME_STAGED" "$f" </dev/null || mv_rc=$?
    if [[ "$mv_rc" != 0 ]]; then
        if [[ -e "$NVME_STAGED" || -L "$NVME_STAGED" ]]; then
            _nvme_clear_pending
            _bootstrap_traps
            _nvme_not_changed "$NVME_STAGED could not be moved to $f"
            return 1
        fi
        _log "NVMe power settings: mv ended with status $mv_rc, but $NVME_STAGED is gone, so the line was moved"
    fi
    NVME_STAGED=""
    if ! cmp -s "$f" "$NVME_WANT"; then
        # The move went through, but the line did not read back: put the copy
        # back, written in place, so through to the drive as well.
        _nvme_clear_pending
        if sudo cp -- "$backup" "$f" </dev/null && cmp -s "$f" "$backup"; then
            sudo sync -- "$f" "$BOOT_DIR" </dev/null \
                || _log "NVMe power settings: sync -- $f $BOOT_DIR failed after the copy was put back"
            _bootstrap_traps
            _nvme_not_changed "$f did not read back as written, so its copy was put back"
            return 1
        fi
        die "$f did not read back as written, and its copy could not be put back.
   Before the Pi restarts, put it back with: sudo cp $backup $f && sudo sync -- $f $BOOT_DIR"
    fi
    # On the drive before anyone pulls the plug instead of restarting. On FAT a
    # plain sync writes the folder, where the temporary name is removed, and
    # the FAT after the drive's last flush, which can leave them in the drive's
    # cache. syncfs of the boot partition (sync -f) writes all of it, an entry
    # that unrelated writeback already took from the line's inode included;
    # fsync of the line, then of the folder, then flushes the drive. Neither
    # waits on an unrelated network mount the way sync(2) can while Ctrl+C is
    # held off.
    sudo sync -f -- "$f" </dev/null || _log "NVMe power settings: sync -f -- $f failed after the move"
    if ! sudo sync -- "$f" "$BOOT_DIR" </dev/null; then
        warn "the new boot line could not be written through to the drive; run sync before restarting the Pi."
        _log "NVMe power settings: sync -- $f $BOOT_DIR failed after the move"
    fi
    NVME_NEW_BACKUP=""
    rm -f -- "$NVME_WANT" 2>/dev/null || true
    NVME_WANT=""
    _log "NVMe power settings: changed $f"
    ok "Added $added to the boot line ($f), because $reason."
    info "To undo, run this, which puts the old line back only while the boot line and its copy are as written here, then restart the Pi:"
    # printf, not echo -e: the command holds a \n of its own.
    printf '  %s\n' "$undo" || true
    return 0
}

# _nvme_running_check <why the settings are needed, or nothing>: the settings
# are on the boot line. When the running system did not start with them: in
# the boot in which this bootstrap wrote this very line, the restart is still to
# come, so the run stops for it again (status 5, or 3 while MoreBees is in use);
# after a restart, the Pi does not start from this boot line. A record of
# another line is stale, and goes. Where the settings are needed, the run then
# stops (status 3) rather than install without them; elsewhere it says so and
# carries on.
_nvme_running_check() {
    local needed="$1" running="" now="" sum="" what="" fix=""
    running="$(cat "$PROC_CMDLINE" 2>/dev/null)" || return 0
    _nvme_scan "$running"
    if [[ -z "$NVME_MISSING" ]]; then
        _nvme_clear_pending
        return 0
    fi
    _log "NVMe power settings: not in effect: $PROC_CMDLINE lacks $NVME_MISSING"
    _nvme_read_pending
    now="$(_boot_id)"
    sum="$(_sha256 "$BOOT_DIR/cmdline.txt")"
    if [[ -n "$NVME_PENDING_BOOT" && "$NVME_PENDING_SUM" != "$sum" ]]; then
        _log "NVMe power settings: the restart record names another line, so it is dropped"
        _nvme_clear_pending
        NVME_PENDING_BOOT=""
    fi
    if [[ -n "$NVME_PENDING_BOOT" && -n "$now" && "$NVME_PENDING_BOOT" == "$now" ]]; then
        warn "The NVMe power settings were added to the boot line, but the Pi has not restarted since."
        if ! _nvme_restart_words; then
            refuse "The new boot line takes effect only after a restart, which would end what is running." \
                "Then, ${NVME_RESTART} and run the same command again. Nothing was changed."
        fi
        _nvme_restart_stop
    fi
    if [[ -n "$NVME_PENDING_BOOT" && -n "$now" ]]; then
        what="The Pi has restarted since the NVMe power settings were added, but it did not start with them: it does not start from $BOOT_DIR/cmdline.txt. Look for cmdline= or os_prefix= in $BOOT_DIR/config.txt."
        fix="To use them, have it start from the boot line that holds them."
    else
        what="The NVMe power settings are on the boot line, but this system did not start with them."
        fix=""
    fi
    if [[ -n "$needed" ]]; then
        _nvme_go_on_or_stop "$what" "$needed" "$fix"
    elif [[ -n "$fix" ]]; then
        warn "$what"
    else
        _nvme_restart_words || true
        warn "The NVMe power settings are on the boot line, but this system did not start with them: to use them, ${NVME_RESTART}."
    fi
}

# _nvme_declined <file> <why the settings are needed, or nothing>:
# --no-nvme-power-settings. The bootstrap neither adds the NVMe power settings
# nor stops for them, and says what that leaves, the running system included.
_nvme_declined() {
    local f="$1" needed="$2" state="could not be read" running=""
    if _nvme_read_line "$f"; then
        _nvme_scan "$NVME_LINE"
        if [[ -z "$NVME_MISSING" ]]; then
            state="has them"
        else
            state="lacks $NVME_MISSING"
            _nvme_clear_pending
        fi
    fi
    _log "NVMe power settings: declined (--no-nvme-power-settings): the boot line $state${needed:+; wanted because $needed}"
    if [[ "$state" == "has them" ]]; then
        running="$(cat "$PROC_CMDLINE" 2>/dev/null)" || running=""
        _nvme_scan "$running"
        if [[ -n "$running" && -n "$NVME_MISSING" ]]; then
            _log "NVMe power settings: not in effect: $PROC_CMDLINE lacks $NVME_MISSING"
            warn "--no-nvme-power-settings: the boot line ($f) has the NVMe power settings, but this system did not start with them: they take effect only after a restart, and this install runs without them."
            if [[ -n "$needed" ]]; then
                warn "They are wanted because $needed: if the drive disconnects during the install, the Pi cannot write to its disk until it restarts."
            fi
        else
            info "--no-nvme-power-settings: the boot line ($f) already has the NVMe power settings, and the bootstrap leaves it as it is."
        fi
    elif [[ -n "$needed" ]]; then
        warn "--no-nvme-power-settings: the NVMe power settings were not added, although $needed. If the drive disconnects, the Pi cannot write to its disk until it restarts."
    else
        info "--no-nvme-power-settings: the NVMe power settings were not added to the boot line ($f)."
    fi
}

# _nvme_restart_stop: the new line takes effect at the next boot (status 5, the
# only 5 a run ends with).
_nvme_restart_stop() {
    warn "Restart needed: the new boot line takes effect only after a restart, so this run stops here."
    if [[ "$NVME_RECORDED" == 0 ]]; then
        warn "This run could not record the restart it needs, so a run before the restart would not stop for it with status 5: restart first."
    fi
    warn "Restart the Pi (sudo reboot), then run the same command again."
    NVME_RESTART_EXIT=1
    exit 5
}

# nvme_power_check [installer arguments...]: the NVMe power settings, run before
# the first heavy write or the hand-off. --help and --dry-run change nothing, so
# they skip it.
nvme_power_check() {
    BOOTSTRAP_STEP="nvme-power-settings"
    local dt="" src="" disk="" model="" reason="" needed="" want="" why="" how="" found rl=0
    local f="$BOOT_DIR/cmdline.txt"
    if _has_info_flag "$@"; then
        _log "NVMe power settings: not checked: --help and --dry-run change nothing"
        return 0
    fi
    # Whether a question can be asked, here and in _nvme_go_on_or_stop.
    NVME_CAN_ASK=0
    NVME_NO_ASK="there is no terminal to ask on"
    if [[ "$HAVE_TTY" == 1 ]]; then
        if _args_have --non-interactive "$@"; then
            NVME_NO_ASK="--non-interactive asks nothing"
        else
            NVME_CAN_ASK=1
        fi
    fi
    # 2>/dev/null first: a missing file is reported by the shell, on its stderr.
    dt="$(tr -d '\0' 2>/dev/null <"$DT_MODEL")" || dt=""
    if [[ "$dt" != "Raspberry Pi 5 "* ]]; then
        _nvme_nothing "this is not a Raspberry Pi 5 (model: ${dt:-unknown})"
        return 0
    fi
    src="$(_nvme_root_source)"
    disk="$(_nvme_root_disk "$src")"
    if [[ ! "$disk" =~ ^nvme[0-9]+n[0-9]+$ ]]; then
        _nvme_nothing "the root filesystem is on ${src:-a device that could not be read}, not on an NVMe drive"
        return 0
    fi
    model="$(_nvme_model "$disk")"
    # A drive known to disconnect, or one that did this boot: the settings are
    # needed, and a run that cannot add them stops instead of installing.
    if _nvme_known_drop "$model"; then
        needed="this drive ($model) is a model known to disconnect without them"
    elif _nvme_drop_logged; then
        needed="this boot's kernel log shows the drive disconnecting (controller is down)"
    fi
    # Wanted without a question: needed, or asked for with the flag. A run that
    # cannot add what it wants asks whether to go on without them, and
    # otherwise stops with status 3 rather than install without them.
    want="$needed"
    if [[ -z "$want" && "$NVME_FORCE" == 1 ]]; then
        want="--add-nvme-power-settings asked for them"
    fi
    _nvme_read_line "$f" || rl=$?
    # A line the Pi would not start from, on any drive and whatever the flags:
    # empty, or with no root= that the kernel would read (a line of NUL bytes,
    # text that lost it, or a first line without it).
    if [[ "$rl" == 2 ]]; then
        _nvme_unbootable_stop "$f" "is empty" "$src"
    fi
    if [[ "$rl" == 0 || "$NVME_KIND" =~ ^(binary|lines|crlf)$ ]] && ! _nvme_root_word "$f" >/dev/null; then
        _nvme_unbootable_stop "$f" "holds no root= that the kernel would read" "$src"
    fi
    if [[ "$NVME_DECLINE" == 1 ]]; then
        _nvme_declined "$f" "$needed"
        return 0
    fi
    if [[ "$rl" != 0 ]]; then
        if [[ -n "$want" ]]; then
            _nvme_fix_line "${NVME_SETTINGS[*]}"
            _nvme_go_on_or_stop "The NVMe power settings were not added: $NVME_WHY. The boot line was not changed." \
                "$want" "$NVME_FIX_HOW" "$NVME_FIX_CMD"
            return 0
        fi
        warn "The NVMe power settings were not checked: $NVME_WHY. The boot line was not changed."
        return 0
    fi
    _nvme_scan "$NVME_LINE"
    if [[ -n "$NVME_MISSING" ]]; then
        # A restart record from a line that had them is stale now.
        _nvme_clear_pending
    fi
    if [[ -z "$NVME_MISSING$NVME_CONFLICT" ]]; then
        # All three are there, before any bare --, which then takes nothing.
        _nvme_nothing "the boot line already has all three settings"
        _nvme_running_check "$needed"
        return 0
    fi
    _log "NVMe power settings: Raspberry Pi 5, root on $src (drive $disk), model [$model], boot line lacks: ${NVME_MISSING:-nothing}"
    # A line the bootstrap leaves to the operator: another value for one of the
    # settings, or a bare --, after which the kernel passes everything to init.
    if [[ -n "$NVME_CONFLICT" || "$NVME_DASHDASH" == 1 ]]; then
        if [[ -n "$NVME_CONFLICT" ]]; then
            why="the boot line ($f) sets $(_nvme_conflict_words), which the bootstrap leaves to you"
            how="To use them, edit the one line in $f so that it holds these, with no other value for them and all before any bare --: ${NVME_SETTINGS[*]}"
        else
            found="$(_nvme_after_dashdash "$NVME_LINE")"
            why="the boot line ($f) has a bare --, after which the kernel passes everything to init (here: ${found:-nothing}), and the bootstrap leaves that to you"
            how="To add them by hand, put these before the bare -- in $f: $NVME_MISSING"
        fi
        if [[ -n "$want" ]]; then
            _nvme_go_on_or_stop "The NVMe power settings were not added: $why." "$want" "$how"
            return 0
        fi
        warn "The NVMe power settings were not added: $why."
        _log "NVMe power settings: not changed: $why"
        return 0
    fi
    if [[ -n "$want" ]]; then
        reason="$want"
    elif [[ "$HAVE_TTY" != 1 ]]; then
        info "This Pi 5 starts from an NVMe drive (${model:-model unknown}) whose boot line lacks $NVME_MISSING."
        info "There is no terminal to ask on, so the boot line was not changed. To add them, run:"
        info "    $(_install_line --add-nvme-power-settings)"
        _log "NVMe power settings: not asked (no terminal); not changed"
        return 0
    elif _args_have --non-interactive "$@"; then
        info "This Pi 5 starts from an NVMe drive (${model:-model unknown}) whose boot line lacks $NVME_MISSING."
        info "With --non-interactive nothing is asked, so the boot line was not changed. To add them, run:"
        info "    $(_install_line --add-nvme-power-settings)"
        _log "NVMe power settings: not asked (--non-interactive); not changed"
        return 0
    elif [[ "$INSTALLED" == 1 ]] && _morebees_in_use; then
        info "This Pi 5 starts from an NVMe drive (${model:-model unknown}) whose boot line lacks $NVME_MISSING."
        info "MoreBees is in use, and the settings take effect only after a restart, so nothing was asked or changed. To add them once it is idle, run:"
        info "    $(_install_line --add-nvme-power-settings)"
        _log "NVMe power settings: not asked (MoreBees in use: ${MB_IN_USE[*]}); not changed"
        return 0
    elif _nvme_ask "$model"; then
        reason="you answered yes"
    else
        info "The boot line was not changed. To add the settings later, run:"
        info "    $(_install_line --add-nvme-power-settings)"
        return 0
    fi
    # A change needs a restart: on an installed Pi, never while MoreBees runs.
    if [[ "$INSTALLED" == 1 ]] && _morebees_in_use; then
        warn "MoreBees is in use:"
        for found in "${MB_IN_USE[@]}"; do warn "  $found"; done
        refuse "The NVMe power settings ($NVME_MISSING) take effect only after a restart, which would end it." \
            "Let it finish, close MoreBees, and run this again. Nothing was changed."
    fi
    if _nvme_apply "$reason"; then
        _nvme_restart_stop
    fi
    _nvme_go_on_or_stop "The NVMe power settings were not added: $NVME_FAILED. The boot line ($f) was not changed." \
        "$reason" "$(_nvme_by_hand "$NVME_MISSING")"
}

# --- An installed standalone Pi ----------------------------------------------

detect_installed() {
    # Read-only: any one of these means an install was at least started here.
    # read_installed_facts then tells a finished install from an unfinished one.
    if [[ -e "$HOME/rso" || -L "$HOME/rso" || -e "$ROLE_FILE" \
          || -e "$BIN_DIR/rso-standalone-gui" || -e "$BIN_DIR/renandstimpi-gui" ]]; then
        INSTALLED=1
    fi
}

check_installed_role() {
    [[ -e "$ROLE_FILE" ]] || return 0
    local role=""
    role="$(head -n 1 "$ROLE_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ "$role" == standalone ]] && return 0
    refuse "This computer is set up as a MoreBees ${role:-(unnamed role)} ($ROLE_FILE)." \
           "The standalone installer does not reinstall it. Nothing was changed."
}

_baked_install_dir() {
    # The install folder that installers/standalone/modules/55-cli.sh baked into
    # the renandstimpi-gui wrapper, as the line:  cd "<dir>" || exit 1
    local wrapper="$BIN_DIR/renandstimpi-gui" line
    [[ -f "$wrapper" && -r "$wrapper" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in
            'cd "'*'" || exit 1')
                line="${line#cd \"}"
                printf '%s\n' "${line%\" || exit 1}"
                return 0
                ;;
        esac
    done < "$wrapper"
    return 1
}

read_installed_facts() {
    local where="none"
    if [[ -d "$CUR/.git" ]]; then
        CUR_OK=1
        O="$(git -C "$CUR" describe --tags --exact-match 2>/dev/null || true)"
        where="$(readlink "$CUR" 2>/dev/null || echo "$CUR")"
    fi
    INSTALL_DIR="$(_baked_install_dir || true)"
    # The installer's own rule (install_standalone.sh, refuse_if_provisioned):
    # a Pi is provisioned once ~/rso/current exists and /etc/rso/role says
    # standalone, which phase 70 writes at its cutover. Other markers without
    # both are an install that stopped part way. check_installed_role has
    # already refused any other role.
    if [[ "$CUR_OK" == 1 && -e "$ROLE_FILE" ]]; then
        PROVISIONED=1
    fi
    _log "installed: ~/rso/current -> $where, tag ${O:-none}, install folder ${INSTALL_DIR:-none}, provisioned $PROVISIONED"
}

_args_have() {
    # _args_have <flag> <args...>
    local want="$1" a
    shift
    for a in "$@"; do [[ "$a" == "$want" ]] && return 0; done
    return 1
}

_has_only() {
    local a
    for a in "$@"; do
        case "$a" in --only|--only=*) return 0 ;; esac
    done
    return 1
}

_has_info_flag() {
    # --help or --dry-run: the installer only prints, needing no root and no network.
    # (--inventory only reads too; inventory_run routes it before the NVMe check.)
    local a
    for a in "$@"; do
        case "$a" in --help|-h|--dry-run) return 0 ;; esac
    done
    return 1
}

installed_info_run() {
    # --help, --dry-run or --inventory without --only on a provisioned Pi: the
    # installed release's installer answers as the operator, before any target is chosen,
    # any sign-in or any copy. Its status is passed on as it is, but for a 5,
    # which only the NVMe restart ends a run with: _on_exit makes it 1.
    BOOTSTRAP_STEP="installed-info"
    local rc=0
    [[ -f "$CUR/$STANDALONE_ENTRY" ]] || refuse \
        "The installed release in ~/rso/current has no standalone installer to ask." \
        "Nothing was changed."
    info "asking the installed release's installer (${O:-untagged}, ~/rso/current); nothing is changed."
    echo || true
    _log "running: bash $CUR/$STANDALONE_ENTRY $*"
    bash "$CUR/$STANDALONE_ENTRY" "$@" || rc=$?
    _log "installer exit status: $rc"
    exit "$rc"
}

_only_list() {
    # The --only value(s) among the arguments, comma-joined.
    local prev="" a out=""
    for a in "$@"; do
        [[ "$prev" == "--only" ]] && out="$out,$a"
        case "$a" in --only=*) out="$out,${a#--only=}" ;; esac
        prev="$a"
    done
    printf '%s' "${out#,}"
}

_needs_busy_check() {
    # Phases that stop or replace what a running MoreBees uses, by number or
    # name (the installer's phase table): 20 daqhats, 70 blue_green,
    # 75 camera, 90 hardware.
    local list="$1" item IFS=,
    for item in $list; do
        case "$item" in 20|daqhats|70|blue_green|75|camera|90|hardware) return 0 ;; esac
    done
    return 1
}

# _run_with_timeout <seconds> <command...>: status 124 when it overran.
_run_with_timeout() {
    local secs="$1" pid ticks=0
    shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "$secs" "$@"
        return $?
    fi
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [[ "$ticks" -ge $((secs * 10)) ]]; then
            kill -TERM "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            return 124
        fi
        sleep 0.1
        ticks=$((ticks + 1))
    done
    wait "$pid"
}

_rigcam_busy() {
    # Prints why the camera recorder is busy and returns 0; returns 1 when it
    # is not running or reports no open session. It does not answer its status
    # request while it finishes a session, so silence counts as busy.
    command -v systemctl >/dev/null 2>&1 || return 1
    systemctl is-active --quiet rigcam 2>/dev/null || return 1
    local tree="" py="python3" name="cam0" out rc=0 line
    if [[ "$CUR_OK" == 1 ]]; then
        tree="$CUR"
    elif [[ -n "$INSTALL_DIR" && -d "$INSTALL_DIR" ]]; then
        tree="$INSTALL_DIR"
    fi
    if [[ -x "$HOME/rso/shared/venv/bin/python" ]]; then
        py="$HOME/rso/shared/venv/bin/python"
    elif [[ -n "$INSTALL_DIR" && -x "$INSTALL_DIR/venv/bin/python" ]]; then
        py="$INSTALL_DIR/venv/bin/python"
    fi
    if [[ -r "$RIGCAM_ENV" ]]; then
        line="$(sed -n 's/^RIGCAM_NAME=//p' "$RIGCAM_ENV" | tail -n 1 | tr -d "\"' ")"
        [[ -z "$line" ]] || name="$line"
    fi
    if [[ -z "$tree" ]]; then
        echo "the camera recorder (rigcam) is running, and no MoreBees release here can ask whether it has a session open"
        return 0
    fi
    out="$(mktemp "${TMPDIR:-/tmp}/morebees-rigcam.XXXXXX")" || {
        echo "the camera recorder (rigcam) is running, and its status could not be read"
        return 0
    }
    # PYTHONDONTWRITEBYTECODE: asking must not write caches into the release.
    ( cd "$tree" || exit 1
      export PYTHONPATH="$tree" PYTHONDONTWRITEBYTECODE=1
      _run_with_timeout "$RIGCAM_TIMEOUT" "$py" -m renandstimpi.modules.camera.ctl \
          status --json --name "$name" </dev/null ) >"$out" 2>&1 || rc=$?
    _log "rigcam status (exit $rc): $(tr '\n' ' ' < "$out" | cut -c1-300)"
    if [[ "$rc" == 0 ]] && grep -q '"session_active": *false' "$out"; then
        rm -f "$out"
        return 1
    fi
    if [[ "$rc" == 0 ]] && grep -q '"session_active": *true' "$out"; then
        echo "the camera recorder (rigcam) has a session open"
    elif [[ "$rc" == 124 ]]; then
        echo "the camera recorder (rigcam) did not answer its status request within $RIGCAM_TIMEOUT s"
    elif [[ "$rc" == 0 ]]; then
        echo "the camera recorder (rigcam) did not say whether a session is open"
    else
        echo "the camera recorder (rigcam) did not answer its status request (exit status $rc)"
    fi
    rm -f "$out"
    return 0
}

# _morebees_in_use: true when a MoreBees window, a task, the hardware setup or a
# camera session is running; MB_IN_USE lists what was found. Read-only.
_morebees_in_use() {
    local line pid args reason
    MB_IN_USE=()
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        pid="${line%%[[:space:]]*}"
        args="${line#"$pid"}"
        args="${args#"${args%%[![:space:]]*}"}"
        [[ -n "$pid" && "$pid" != "$$" ]] || continue
        case "$args" in
            # The recorder is judged by its own status, below.
            *renandstimpi.modules.camera.service*|*renandstimpi.modules.camera.ctl*) ;;
            *renandstimpi.gui_launcher*|*scripts/runtime/launch.sh*|*renandstimpi.tasks*|*"-m renandstimpi"*)
                MB_IN_USE+=("pid $pid: ${args:0:110}") ;;
        esac
    done < <(ps -Ao pid=,args= 2>/dev/null || true)
    if reason="$(_rigcam_busy)"; then
        MB_IN_USE+=("$reason")
    fi
    [[ ${#MB_IN_USE[@]} -gt 0 ]]
}

# _journal_field <key>: a one-line string field of the reinstall's run journal;
# nothing when the journal cannot be read or the field is something else.
_journal_field() {
    command -v python3 >/dev/null 2>&1 || return 0
    python3 -I -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        doc = json.load(fh)
except (OSError, ValueError):
    sys.exit(0)
value = doc.get(sys.argv[2]) if isinstance(doc, dict) else None
if isinstance(value, str) and value and "\n" not in value:
    print(value)' "$REINSTALL_JOURNAL" "$1" 2>/dev/null || true
}

# read_reinstall_traces: what a reinstall (the app installer's phase 3b) leaves
# while it runs or after it was stopped part way: its run journal, and the
# maintenance stubs it writes in place of the launchers. Read-only.
read_reinstall_traces() {
    local n
    if [[ -e "$REINSTALL_JOURNAL" || -L "$REINSTALL_JOURNAL" ]]; then
        JOURNAL=1
        JOURNAL_RUN="$(_journal_field run)"
        JOURNAL_T="$(_journal_field T)"
        # The journal is root's, but its target goes on a command line: a tag only.
        [[ "$JOURNAL_T" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || JOURNAL_T=""
        [[ "$JOURNAL_RUN" =~ ^[A-Za-z0-9._:-]+$ ]] || JOURNAL_RUN=""
    fi
    for n in renandstimpi-gui renandstimpi-gui-launcher renandstimpi-setup rso-standalone-gui; do
        if [[ -f "$BIN_DIR/$n" ]] && grep -qF "MoreBees maintenance stub" "$BIN_DIR/$n" 2>/dev/null; then
            STUBBED=1
        fi
    done
    if [[ "$JOURNAL" == 1 || "$STUBBED" == 1 ]]; then
        _log "reinstall traces: journal $JOURNAL (run ${JOURNAL_RUN:-unknown}, target ${JOURNAL_T:-unknown}), stubs $STUBBED"
    fi
}

# _installer_activity: whether an installer runs now: the installer's lock held
# (probed in a subshell, read-only, so the file is never created and the lock
# never kept), or an install_standalone.sh process. INSTALLER_ACTIVITY says
# what was found; true when anything was.
_installer_activity() {
    local pid="" args="" held=0 rc=0 line
    INSTALLER_ACTIVITY=()
    if [[ -f "$RUN_LOCK" && ! -L "$RUN_LOCK" ]]; then
        pid="$(head -n 1 "$RUN_LOCK" 2>/dev/null || true)"
        [[ "$pid" =~ ^[0-9]+$ ]] || pid=""
        if command -v flock >/dev/null 2>&1; then
            ( exec 9<"$RUN_LOCK" || exit 2; flock -n -s 9 || exit 1 ) 2>/dev/null || rc=$?
            [[ "$rc" != 1 ]] || held=1
        elif [[ -n "$pid" ]] && { [[ -d "/proc/$pid" ]] || kill -0 "$pid" 2>/dev/null; }; then
            held=1   # without flock: the live process the file names (kill -0 cannot see root's)
        fi
        if [[ "$held" == 1 ]]; then
            [[ -z "$pid" ]] || args="$(ps -o args= -p "$pid" 2>/dev/null | head -n 1 || true)"
            INSTALLER_ACTIVITY+=("the installer's lock is held${pid:+ by process $pid}${args:+ (${args:0:100})}")
        fi
    fi
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        pid="${line%%[[:space:]]*}"
        args="${line#"$pid"}"
        args="${args#"${args%%[![:space:]]*}"}"
        [[ -n "$pid" && "$pid" != "$$" ]] || continue
        _runs_installer "$args" && INSTALLER_ACTIVITY+=("pid $pid: ${args:0:110}")
    done < <(ps -Ao pid=,args= 2>/dev/null || true)
    [[ ${#INSTALLER_ACTIVITY[@]} -gt 0 ]]
}

# _runs_installer <args>: a process that runs the standalone installer: a shell
# (after sudo, its options and VAR=value words, if any) with install_standalone.sh
# itself as one of its words. A command that only names it (the maintenance
# stub's dialog, an editor or a pager, through sudo or not) is not one.
_runs_installer() {
    local w shell=0
    local -a words=()
    read -r -a words <<<"$1"
    [[ ${#words[@]} -gt 0 ]] || return 1
    for w in "${words[@]}"; do
        if [[ "$shell" == 0 ]]; then
            case "$w" in
                -* | [A-Za-z_]*=*) continue ;;   # sudo's options, VAR=value (a value may hold a /)
            esac
            case "${w##*/}" in
                bash | sh | dash) shell=1 ;;
                sudo) ;;
                *) return 1 ;;
            esac
            continue
        fi
        case "$w" in
            install_standalone.sh | */install_standalone.sh) return 0 ;;
        esac
    done
    return 1
}

_show_activity() {
    local f
    warn "A MoreBees installer is running on this Pi:"
    for f in "${INSTALLER_ACTIVITY[@]}"; do warn "  $f"; done
    ACTIVITY_SHOWN=1
}

# _blocked_note: on a Pi where a reinstall left its journal or a maintenance
# stub, a refusal also says how that reinstall ends: with a stub, that MoreBees
# stays blocked until then; with a journal and no stub (the reinstall had not
# yet put the stubs in place, or had already taken them away), that --only
# waits for it, unless the refusal (--only's) has just said so.
_blocked_note() {
    local via="" still="MoreBees is still blocked"
    [[ "$JOURNAL" == 1 || "$STUBBED" == 1 ]] || return 0
    if [[ "$ACTIVITY_SHOWN" != 1 ]] && _installer_activity; then
        _show_activity
    fi
    if [[ "$STUBBED" == 1 ]]; then
        warn "MoreBees stays blocked until an installer that can reinstall finishes or undoes the"
        warn "reinstall that has not finished here${JOURNAL_RUN:+ (run $JOURNAL_RUN)}: its launchers stay maintenance stubs until then."
    else
        if [[ "$ONLY_REFUSED" != 1 ]]; then
            warn "A reinstall has not finished on this Pi${JOURNAL_RUN:+ (run $JOURNAL_RUN)}: until an installer that can reinstall"
            warn "finishes or undoes it, the one-line command runs no --only."
        fi
        still="that reinstall has still not finished"
    fi
    if [[ ${#INSTALLER_ACTIVITY[@]} -gt 0 ]]; then
        warn "Let the installer that is running end, then run the one-line command again if $still."
    elif [[ "$JOURNAL_T_REFUSED" == 1 ]]; then
        warn "To finish or undo it, run the one-line command again, without --only, with"
        warn "RSO_GIT_REF=<a release tag whose installer can reinstall> before bash."
    else
        [[ -z "$JOURNAL_T" ]] || via=" (it hands the Pi to the $JOURNAL_T installer, the release that reinstall installs)"
        if [[ -n "${RSO_GIT_REF:-}" && "${RSO_GIT_REF:-}" != "$JOURNAL_T" ]]; then
            # The same command again goes to RSO_GIT_REF, which may be what was refused.
            warn "To finish or undo it, run the one-line command again, without --only: with RSO_GIT_REF set to"
            warn "a release tag whose installer can reinstall, or without RSO_GIT_REF$via."
        else
            warn "To finish or undo it, run the one-line command again, without --only$via."
        fi
    fi
}

# installer_busy_check: before every --only hand-off, not only for the phases
# busy_check covers, before a full run on a Pi with a reinstall's journal, and
# before a full run on a new Pi or one whose install stopped part way:
# an installer released before the lock (the app's phase 11) cannot keep a
# second one out, so an installer that runs now stops this run.
installer_busy_check() {
    BOOTSTRAP_STEP="installer-check"
    _installer_activity || return 0
    _show_activity
    refuse "Wait for it to end, then run this again. Nothing was changed."
}

# unfinished_reinstall_only: --only on a Pi with a reinstall's journal: the
# phases of a release cannot run while a reinstall is unfinished (B2).
unfinished_reinstall_only() {
    BOOTSTRAP_STEP="unfinished-reinstall"
    if _installer_activity; then
        _show_activity
    fi
    local nvme=()
    if [[ "$NVME_FORCE" == 1 ]]; then
        # nvme_power_check runs before a full run's hand-off, so the settings still go in first.
        nvme=("To add the NVMe power settings first, keep --add-nvme-power-settings and leave out --only:"
              "that run adds them where this Pi needs them, and stops for a restart, before it hands the Pi over.")
    fi
    ONLY_REFUSED=1
    refuse "A reinstall has not finished on this Pi${JOURNAL_RUN:+ (run $JOURNAL_RUN)}, so --only is not run:" \
           "that reinstall must be finished or undone first. Nothing was changed." ${nvme[@]+"${nvme[@]}"}
}

busy_check() {
    # Read-only. Installers released before the app's reinstall feature have no
    # busy guard of their own, so an --only run of a phase that stops or
    # replaces what MoreBees uses refuses here while MoreBees runs.
    BOOTSTRAP_STEP="busy-check"
    local f
    _morebees_in_use || return 0
    warn "MoreBees is in use:"
    for f in "${MB_IN_USE[@]}"; do warn "  $f"; done
    refuse "Stop it or let it finish, close MoreBees, and run this again. Nothing was changed."
}

installed_only_select() {
    # The installer an --only run uses on an installed Pi: the installed
    # release's own, else the install folder's at its current commit.
    if [[ "$CUR_OK" == 1 && -f "$CUR/$STANDALONE_ENTRY" ]]; then
        ONLY_INSTALLER="$CUR/$STANDALONE_ENTRY"
        ONLY_REF="$O"
        ONLY_FROM="the installed release (${O:-untagged}, ~/rso/current)"
        return 0
    fi
    if [[ -n "$INSTALL_DIR" && -d "$INSTALL_DIR/.git" && -f "$INSTALL_DIR/$STANDALONE_ENTRY" ]]; then
        ONLY_INSTALLER="$INSTALL_DIR/$STANDALONE_ENTRY"
        # Nothing is checked out; its own tag keeps phase 30 where it is.
        ONLY_REF="$(git -C "$INSTALL_DIR" describe --tags --exact-match 2>/dev/null || true)"
        ONLY_FROM="the install folder $INSTALL_DIR, at its current commit"
        return 0
    fi
    return 1
}

installed_only_run() {
    # --only on an installed Pi: no sign-in, no clone, no change to ~/projects
    # or ~/rso. The installer's --only also skips its re-provision refusal.
    BOOTSTRAP_STEP="installed-only"
    local env_args=() rc=0
    REF="$ONLY_REF"
    INSTALLER_LOG="$STANDALONE_LOG"
    [[ -z "$ONLY_REF" ]] || env_args+=("RSO_GIT_REF=$ONLY_REF")
    if [[ -n "$INSTALL_DIR" ]]; then
        env_args+=("RSO_INSTALL_DIR=$INSTALL_DIR")
    else
        warn "no install folder is recorded in $BIN_DIR/renandstimpi-gui; the installer uses its default."
    fi
    echo
    info "re-running --only $(_only_list "$@") with the installer of $ONLY_FROM"
    info "(no GitHub sign-in; sudo password may be requested)…"
    echo
    _run_installer_cmd sudo ${env_args[@]+"${env_args[@]}"} bash "$ONLY_INSTALLER" "$@" || rc=$?
    run_end "$rc"
}

# semver_cmp <a> <b>: sets SEMVER_CMP to -1, 0 or 1 by SemVer 2.0 precedence for
# vMAJOR.MINOR.PATCH[-PRE] tags, and returns 1 when either is not such a tag.
# Numeric parts compare as numbers, a pre-release ranks below its release, and
# numeric identifiers compare as numbers (rc.2 < rc.10).
semver_cmp() {
    SEMVER_CMP=""
    local LC_ALL=C re='^v([0-9]+)\.([0-9]+)\.([0-9]+)(-([0-9A-Za-z.-]+))?$'
    local a1 a2 a3 ap b1 b2 b3 bp k=0 n m x y
    local -a pa pb
    [[ "$1" =~ $re ]] || return 1
    a1="${BASH_REMATCH[1]}"; a2="${BASH_REMATCH[2]}"; a3="${BASH_REMATCH[3]}"; ap="${BASH_REMATCH[5]}"
    [[ "$2" =~ $re ]] || return 1
    b1="${BASH_REMATCH[1]}"; b2="${BASH_REMATCH[2]}"; b3="${BASH_REMATCH[3]}"; bp="${BASH_REMATCH[5]}"
    for k in 1 2 3; do
        case "$k" in
            1) x="$a1"; y="$b1" ;;
            2) x="$a2"; y="$b2" ;;
            3) x="$a3"; y="$b3" ;;
        esac
        if ((10#$x < 10#$y)); then SEMVER_CMP=-1; return 0; fi
        if ((10#$x > 10#$y)); then SEMVER_CMP=1; return 0; fi
    done
    if [[ -z "$ap" && -z "$bp" ]]; then SEMVER_CMP=0; return 0; fi
    if [[ -z "$ap" ]]; then SEMVER_CMP=1; return 0; fi
    if [[ -z "$bp" ]]; then SEMVER_CMP=-1; return 0; fi
    IFS=. read -r -a pa <<< "$ap"
    IFS=. read -r -a pb <<< "$bp"
    n=${#pa[@]}; m=${#pb[@]}; k=0
    while ((k < n && k < m)); do
        x="${pa[k]}"; y="${pb[k]}"
        if [[ "$x" != "$y" ]]; then
            if [[ "$x" =~ ^[0-9]+$ && "$y" =~ ^[0-9]+$ ]]; then
                if ((10#$x < 10#$y)); then SEMVER_CMP=-1; else SEMVER_CMP=1; fi
            elif [[ "$x" =~ ^[0-9]+$ ]]; then
                SEMVER_CMP=-1          # numeric identifiers rank below others
            elif [[ "$y" =~ ^[0-9]+$ ]]; then
                SEMVER_CMP=1
            elif [[ "$x" < "$y" ]]; then
                SEMVER_CMP=-1
            else
                SEMVER_CMP=1
            fi
            return 0
        fi
        k=$((k + 1))
    done
    if ((n < m)); then SEMVER_CMP=-1; elif ((n > m)); then SEMVER_CMP=1; else SEMVER_CMP=0; fi
    return 0
}

_newest_tags() {
    # _newest_tags <count>: up to <count> release tags from REMOTE_TAGS, newest first.
    local count="$1" chosen=" " best tag i=0
    while ((i < count)); do
        best=""
        while IFS= read -r tag; do
            [[ -n "$tag" && "$chosen" != *" $tag "* ]] || continue
            semver_cmp "$tag" "$tag" || continue
            if [[ -z "$best" ]]; then
                best="$tag"
            elif semver_cmp "$tag" "$best" && [[ "$SEMVER_CMP" == 1 ]]; then
                best="$tag"
            fi
        done <<< "$REMOTE_TAGS"
        [[ -n "$best" ]] || break
        printf '%s\n' "$best"
        chosen="$chosen$best "
        i=$((i + 1))
    done
}

signin_fallback() {
    # The Pi's own origin and deploy key did not answer: sign in as on a new
    # Pi. The deploy key is then provisioned again, before the hand-off.
    [[ "$SIGNIN_REACHED" == 1 ]] && return 0
    warn "this Pi's deploy key could not reach $APP_SHOWN; signing in to GitHub instead."
    if [[ "$INVENTORY_RUN" == 1 ]]; then
        # --inventory installs nothing, so not ensure_prereqs (apt-get): the
        # sign-in itself needs only git and gh (github_signin).
        local cmd how
        for cmd in git gh; do
            command -v "$cmd" >/dev/null 2>&1 && continue
            case "$cmd" in
                git) how="install git (sudo apt-get install git)" ;;
                *) how="install the GitHub CLI (https://github.com/cli/cli/blob/trunk/docs/install_linux.md)" ;;
            esac
            refuse "--inventory installs nothing, and signing in to GitHub here needs $cmd, which is not installed." \
                "To see the inventory, $how, then run the same command again. Without --inventory, the command reinstalls. Nothing was changed."
        done
    else
        ensure_prereqs
    fi
    github_signin
}

_remote_urls() {
    # Where this Pi fetches from without a sign-in: its own origin, then the
    # deploy-key alias when the key exists and origin is something else.
    if [[ -n "$SRC_URL" ]]; then
        printf '%s\n' "$SRC_URL"
    fi
    if [[ "$SRC_URL" != "git@$DEPLOY_ALIAS:"* && -f "$DEPLOY_KEY" ]]; then
        printf '%s\n' "git@$DEPLOY_ALIAS:$APP_SLUG.git"
    fi
}

# _ls_remote <sign-in allowed: 0|1> <tags|refs> [pattern...]: git ls-remote on
# the app repository; fills LS_OUT. Returns 1 when nothing answered.
_ls_remote() {
    local allow="$1" mode="$2" url
    shift 2
    local opts=()
    [[ "$mode" != tags ]] || opts=(--tags)
    for url in $(_remote_urls); do
        if LS_OUT="$(_git_net ls-remote ${opts[@]+"${opts[@]}"} "$url" "$@" 2>/dev/null)"; then
            if [[ "$url" == "git@$DEPLOY_ALIAS:"* ]]; then SSH_VERIFIED=1; fi
            return 0
        fi
    done
    [[ "$allow" == 1 ]] || return 1
    signin_fallback
    LS_OUT="$(GIT_TERMINAL_PROMPT=0 git ls-remote ${opts[@]+"${opts[@]}"} "https://github.com/$APP_SLUG.git" "$@" 2>/dev/null)"
}

_fill_remote_tags() {
    # _fill_remote_tags <sign-in allowed: 0|1>: REMOTE_TAGS, one tag per line.
    [[ -z "$REMOTE_TAGS" ]] || return 0
    _ls_remote "$1" tags 'v*' || return 1
    REMOTE_TAGS="$(printf '%s\n' "$LS_OUT" | sed 's#.*refs/tags/##' | grep -v '\^{}$' || true)"
}

_ls_has() {
    # _ls_has <ref>: LS_OUT lists exactly this ref.
    printf '%s\n' "$LS_OUT" | awk -v r="$1" '$2 == r { f = 1 } END { exit !f }'
}

_ref_kind() {
    # _ref_kind <ref>: REF_KIND = tag, branch, missing_v (v<ref> exists) or missing.
    local t="$1"
    REF_KIND=missing
    if [[ -n "$SRC" ]] && git -C "$SRC" show-ref --verify --quiet "refs/tags/$t"; then
        REF_KIND=tag
        return 0
    fi
    _ls_remote 1 refs "refs/tags/$t" "refs/heads/$t" "refs/tags/v$t" \
        || die "could not reach $APP_SHOWN to look up the release $t (network problem? try again)."
    if _ls_has "refs/tags/$t"; then
        REF_KIND=tag
    elif _ls_has "refs/heads/$t"; then
        REF_KIND=branch
    elif _ls_has "refs/tags/v$t"; then
        REF_KIND=missing_v
    fi
}

_installer_lists() {
    # _installer_lists <tree> <flag>: its standalone installer lists <flag> in
    # --help, which needs no root and changes nothing.
    local entry="$1/$STANDALONE_ENTRY" out
    [[ -f "$entry" ]] || return 1
    out="$(_run_with_timeout 30 bash "$entry" --help </dev/null 2>&1 || true)"
    printf '%s\n' "$out" | grep -qE "^[[:space:]]*$2([[:space:]=]|\$)"
}

_installer_can_reinstall() {
    # _installer_can_reinstall <tree>: its standalone installer lists --reinstall.
    _installer_lists "$1" --reinstall
}

# _reinstall_flags <args...>: the reinstall's options a Pi with no finished
# install refuses (B9), one a line: --inventory, --confirm-delete in either form,
# and --reinstall with any value but keep: delete ("--reinstall delete"), another
# value, or none at all ("--reinstall"). --reinstall keep goes on to the installer.
_reinstall_flags() {
    local i a next
    local -a args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
        a="${args[i]}"
        case "$a" in
            --inventory) echo "--inventory" ;;
            --confirm-delete | --confirm-delete=*) echo "--confirm-delete" ;;
            --reinstall=keep) ;;
            --reinstall=delete) echo "--reinstall delete" ;;
            --reinstall=*) echo "--reinstall" ;;
            --reinstall)
                next="${args[i+1]:-}"
                case "$next" in
                    keep) ;;
                    delete) echo "--reinstall delete" ;;
                    *) echo "--reinstall" ;;
                esac
                ;;
        esac
    done
}

# _words_list: lines on stdin as "a", "a and b" or "a, b and c".
_words_list() {
    local w out="" last="" n=0
    while IFS= read -r w; do
        [[ -n "$w" ]] || continue
        n=$((n + 1))
        if [[ -n "$last" ]]; then out="${out:+$out, }$last"; fi
        last="$w"
    done
    if [[ "$n" -le 1 ]]; then printf '%s\n' "$last"; else printf '%s and %s\n' "$out" "$last"; fi
}

# refuse_reinstall_flags_uninstalled <what this Pi has> <what to run instead,
# with @ for the options> <args...>: on a Pi with no finished install, --reinstall delete,
# --confirm-delete and --inventory have nothing to act on, so they are refused
# before the sign-in, the clone and the deploy key (B9). --reinstall keep goes
# on to the installer: one that can reinstall ignores it there; an older one
# stops with "Unknown option".
refuse_reinstall_flags_uninstalled() {
    local has="$1" instead="$2" found n note=""
    shift 2
    found="$(_reinstall_flags "$@" | awk '!seen[$0]++')"
    [[ -n "$found" ]] || return 0
    BOOTSTRAP_STEP="reinstall-flags"
    # A bare --reinstall, or one with another value: say what it takes.
    if [[ $'\n'"$found"$'\n' == *$'\n--reinstall\n'* ]]; then
        note="(--reinstall takes keep or delete: keep goes on to the installer here, delete has nothing to delete.)"
    fi
    n="$(printf '%s\n' "$found" | wc -l | tr -d ' ')"
    if [[ "$n" == 1 ]]; then
        refuse "$found needs a finished MoreBees install, and $has." ${note:+"$note"} \
               "${instead/@/it} Nothing was changed."
    fi
    refuse "$(printf '%s\n' "$found" | _words_list) need a finished MoreBees install, and $has." ${note:+"$note"} \
           "${instead/@/them} Nothing was changed."
}

# refuse_reinstall_flags_terminal <args...>: the reinstall's options are the
# standalone Pi installer's; the lab setup wizard does not take them, so they
# are refused before the sign-in and the clone.
refuse_reinstall_flags_terminal() {
    local a w found=""
    for a in "$@"; do
        w=""
        case "$a" in
            --reinstall | --reinstall=*) w="--reinstall" ;;
            --confirm-delete | --confirm-delete=*) w="--confirm-delete" ;;
            --inventory) w="--inventory" ;;
        esac
        if [[ -n "$w" && $'\n'"$found"$'\n' != *$'\n'"$w"$'\n'* ]]; then
            found="${found:+$found$'\n'}$w"
        fi
    done
    [[ -n "$found" ]] || return 0
    BOOTSTRAP_STEP="reinstall-flags"
    refuse "The lab setup wizard does not take the standalone Pi installer's $(printf '%s\n' "$found" | _words_list)." \
           "Nothing was changed."
}

# inventory_run <args...>: --inventory on an installed Pi (B1). It only reads,
# so it goes on its own (or with --verbose), as the installer itself requires
# (with --help, main asks for help instead); it never meets the NVMe check, never installs a
# package (signin_fallback refuses instead) and leaves GitHub as it found it
# (_inventory_leave_github). When a full run would reinstall the installed
# release (~/rso/current at a tag, no other RSO_GIT_REF, no unfinished reinstall
# of another release) and its installer has --inventory, that installer answers,
# as for --help. Otherwise the target release's installer does, from the
# temporary copy a full run would use, run as the operator, once no installer
# runs a reinstall that has not finished (_inventory_from_build); its answer
# ending with 0 ends the run with "Done; nothing was installed."
inventory_run() {
    BOOTSTRAP_STEP="inventory"
    local a
    for a in "$@"; do
        case "$a" in
            --inventory | --verbose) ;;
            *) refuse "--inventory only reads, so it goes on its own (or with --verbose), not with $a. Nothing was changed." ;;
        esac
    done
    [[ "$NVME_FORCE" != 1 ]] || refuse \
        "--inventory only reads and skips the NVMe check, so --add-nvme-power-settings would do nothing; leave it out. Nothing was changed."
    # The installed release answers when a full run would reinstall it, which
    # needs a tag at ~/rso/current, as resolve_reinstall_target does.
    if [[ -n "$O" ]] && { [[ -z "${RSO_GIT_REF:-}" ]] || [[ "${RSO_GIT_REF:-}" == "$O" ]]; } \
            && { [[ "$JOURNAL" != 1 ]] || [[ -z "$JOURNAL_T" ]] || [[ "$JOURNAL_T" == "$O" ]]; } \
            && _installer_can_reinstall "$CUR" && _installer_lists "$CUR" --inventory; then
        installed_info_run "$@"
    fi
    # The target route copies ~/rso/current and may sign in: not while an
    # installer runs a reinstall that has not finished, as a full run (B3).
    if [[ "$JOURNAL" == 1 ]]; then
        installer_busy_check
    fi
    INVENTORY_RUN=1
    installed_full_run "$@"
}

# _inventory_from_build <args...>: the target release's installer, from the
# temporary copy, answers --inventory as the operator; nothing is installed.
_inventory_from_build() {
    local rc=0
    _installer_lists "$BUILD" --inventory || refuse \
        "The MoreBees $REF installer has no --inventory to ask (the first release with it is planned for v0.5.2). Nothing was changed."
    echo || true
    _bootstrap_changes_note
    info "asking the MoreBees $REF installer, run from the temporary copy as you, what a reinstall would do."
    echo || true
    INSTALLER_LOG="$STANDALONE_LOG"
    _run_installer_cmd env RSO_GIT_REF="$REF" MB_REINSTALL_SOURCE=bootstrap \
        bash "$BUILD/$STANDALONE_ENTRY" "$@" || rc=$?
    _inventory_leave_github
    echo || true
    if [[ "$rc" == 0 ]]; then
        ok "Done; nothing was installed."
    else
        warn "The MoreBees $REF installer's --inventory ended with status $rc: see its message above. Nothing was installed."
    fi
    [[ "$rc" != 5 ]] || rc=1
    exit "$rc"
}

# _inventory_leave_github: an --inventory run leaves GitHub as it found it: a
# session this run created goes, as refuse does; one that was here stays; and
# gh's git helper lines go back to how github_signin found them. Also from
# _on_exit, for a refusal or a failure on the way.
_inventory_leave_github() {
    if [[ "$DID_LOGIN" == 1 && "$SIGNED_OUT" == 0 ]]; then sign_out; fi
    _restore_gh_git_helpers
    AUTH_FINISHED=1
    # A sign-in that was here and cannot read the app (_no_access_yet runs only
    # without a token): it stays, and the command that removes it follows the
    # refusal, which says "(below)". On the other routes _on_exit gives it
    # (_early_end_advice); here AUTH_FINISHED skips that block.
    if [[ "$NO_ACCESS" == 1 && "$DID_LOGIN" != 1 ]]; then
        _logout_advice "Remove it with:"
    fi
}

# _bootstrap_changes_note: just before a standalone hand-off, what this run
# itself changed on the Pi, since an installer that stops says only what it
# changed ("The installer changed nothing", B9; spec F23).
_bootstrap_changes_note() {
    local done=() d text="" tools="$PREREQS_INSTALLED" clone="$APP_DIR" gone=0
    case "$tools" in
        *", "*) tools="${tools%, *} and ${tools##*, }" ;;
    esac
    case "$clone" in
        "$HOME"/*) clone="~${clone#"$HOME"}" ;;
    esac
    [[ -z "$tools" ]] || done+=("installed $tools")
    # Whether a sign-out removed the sign-in: gh's configuration says, with no
    # network (_stored_signin); SIGNED_OUT only says one ran to its end. With a token
    # in GH_TOKEN or GITHUB_TOKEN, a sign-out removes only a sign-in stored
    # beside it (STORED_BESIDE_TOKEN): with none stored, nothing was removed.
    if [[ "$SIGNED_OUT" == 1 ]] && command -v gh >/dev/null 2>&1 && ! _stored_signin \
            && { [[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] || [[ "$STORED_BESIDE_TOKEN" == 1 ]]; }; then
        gone=1
    fi
    if [[ "$DID_LOGIN" == 1 && "$gone" == 1 ]]; then
        done+=("signed in to GitHub and out again")
    elif [[ "$DID_LOGIN" == 1 && "$SIGNED_OUT" == 1 ]]; then
        done+=("signed in to GitHub (the sign-in could not be removed: see above)")
    elif [[ "$DID_LOGIN" == 1 ]]; then
        done+=("signed in to GitHub")
    elif [[ "$gone" == 1 ]]; then
        done+=("signed out the GitHub sign-in that was already on this computer")
    fi
    [[ -z "$clone" ]] || done+=("downloaded or updated $clone")
    if [[ "$KEY_STEPS_RAN" == 1 && "$SSH_VERIFIED" == 1 ]]; then
        done+=("ran this Pi's deploy-key steps (the key works)")
    elif [[ "$KEY_STEPS_RAN" == 1 ]]; then
        done+=("ran this Pi's deploy-key steps (the key does not work yet)")
    fi
    if [[ ${#done[@]} -eq 0 ]]; then
        info "before this hand-off, the bootstrap changed nothing on this Pi."
        return 0
    fi
    for d in "${done[@]}"; do
        text="${text:+$text; }$d"
    done
    info "before this hand-off, the bootstrap itself: $text."
    info "What the installer reports from here covers only what the installer does."
}

reinstall_guidance_card() {
    local tags installed="MoreBees is installed on this Pi (its version could not be read)."
    [[ -z "$O" ]] || installed="MoreBees $O is installed on this Pi."
    warn "$installed Reinstalling it needs a release"
    warn "whose installer can keep or delete your data (the first is planned for v0.5.2)."
    warn "Run again with RSO_GIT_REF=<a newer tag> when one exists."
    # On a Pi with a journal or a stub, the same run again stops here again: the
    # blocked note names RSO_GIT_REF as the way out. --only waits for a reinstall
    # whose journal is there.
    if [[ "$JOURNAL" == 1 || "$STUBBED" == 1 ]]; then
        JOURNAL_T_REFUSED=1
    fi
    if [[ "$JOURNAL" != 1 ]]; then
        warn "To repair one part without reinstalling: --only <phase>."
    fi
    warn "Your recorded sessions are in ~/rso/shared/data: never remove ~/rso."
    if _fill_remote_tags 0; then
        tags="$(_newest_tags 5 | tr '\n' ' ')"
        warn "Newest release tags: ${tags:-none found}"
    else
        warn "(The newest release tags could not be listed: the deploy key did not answer.)"
    fi
    refuse "Nothing was changed."
}

resolve_reinstall_target() {
    BOOTSTRAP_STEP="reinstall-target"
    local t="${RSO_GIT_REF:-}" best="" tag what from="RSO_GIT_REF"
    if [[ -n "$JOURNAL_T" ]] && { [[ -z "$t" ]] || [[ "$t" == "$JOURNAL_T" ]]; }; then
        # The release whose installer started the unfinished reinstall: it can
        # finish or undo it, whether the journal names it or RSO_GIT_REF does (as
        # the maintenance stub advises). RSO_GIT_REF still chooses another.
        t="$JOURNAL_T"
        from="the target of the reinstall that has not finished"
    fi
    if [[ -n "$t" ]]; then
        what="RSO_GIT_REF=$t"
        [[ "$from" == RSO_GIT_REF ]] || what="$t ($from)"
        # A refusal of the journal's own target names the way out (_blocked_note).
        # Set at those refusals only: _ref_kind may sign in first, and a refusal
        # on the way there (an account that cannot read the app) is not about it.
        local own=0
        [[ "$from" == RSO_GIT_REF ]] || own=1
        if [[ "$t" =~ ^[0-9a-f]{7,40}$ ]]; then
            JOURNAL_T_REFUSED=$own
            refuse "$what looks like a commit: a reinstall installs release tags only. Nothing was changed."
        fi
        _ref_kind "$t"
        JOURNAL_T_REFUSED=$own
        case "$REF_KIND" in
            tag) ;;
            branch) refuse "$what is a branch: a reinstall installs release tags only. Nothing was changed." ;;
            missing_v) refuse "$what does not exist. Did you mean v$t? Nothing was changed." ;;
            *) refuse "$what does not exist on $APP_SHOWN (release tags look like vX.Y.Z). Nothing was changed." ;;
        esac
        JOURNAL_T_REFUSED=0
        if [[ "$from" != RSO_GIT_REF ]]; then
            _log "not compared with the installed release: $t is the unfinished reinstall's own target"
        elif [[ -n "$O" ]] && semver_cmp "$t" "$O"; then
            # --inventory only reads: the target's own inventory says that a full
            # run would need --allow-older-release, which --inventory does not take.
            if [[ "$SEMVER_CMP" == -1 ]] && ! _args_have --allow-older-release "$@" \
                    && [[ "$INVENTORY_RUN" != 1 ]]; then
                refuse "RSO_GIT_REF=$t is older than the installed $O." \
                       "To install it anyway, run again with --allow-older-release. Nothing was changed."
            fi
        elif [[ -n "$O" ]]; then
            _log "not compared by version: $t and $O are not both vX.Y.Z[-pre] tags"
        fi
        REF="$t"
        info "reinstall target: $REF ($from)"
        return 0
    fi
    if [[ -n "$O" ]] && _installer_can_reinstall "$CUR"; then
        REF="$O"
        info "reinstall target: $REF, the installed release (its installer can reinstall)"
        return 0
    fi
    _fill_remote_tags 1 || die "could not list release tags on $APP_SHOWN (network problem? try again)."
    while IFS= read -r tag; do
        [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        if [[ -n "$O" ]] && semver_cmp "$tag" "$O" && [[ "$SEMVER_CMP" != 1 ]]; then
            continue    # never older than the installed release, nor the same
        fi
        if [[ -z "$best" ]]; then
            best="$tag"
        elif semver_cmp "$tag" "$best" && [[ "$SEMVER_CMP" == 1 ]]; then
            best="$tag"
        fi
    done <<< "$REMOTE_TAGS"
    if [[ -z "$best" ]]; then
        reinstall_guidance_card
    fi
    REF="$best"
    info "reinstall target: $REF, the newest release${O:+ newer than $O}"
}

prepare_build_clone() {
    # The target's installer, from a temporary clone outside ~/projects and
    # ~/rso: a local copy of the installed release (no network), plus the
    # target tag through the Pi's own origin when the copy lacks it.
    BOOTSTRAP_STEP="reinstall-copy"
    mkdir -p "$HOME/.cache/morebees" || die "could not create $HOME/.cache/morebees."
    BUILD="$(mktemp -d "$HOME/.cache/morebees/build.XXXXXX")" \
        || die "could not create a temporary folder under $HOME/.cache/morebees."
    _log "temporary copy: $BUILD (from ${SRC:-the network})"
    if [[ -n "$SRC" ]]; then
        info "preparing the $REF installer in a temporary local copy of ${SRC}…"
        git clone --quiet --no-checkout "$SRC" "$BUILD" || die "could not make a local copy of $SRC."
        if [[ -n "$SRC_URL" ]]; then
            git -C "$BUILD" remote set-url origin "$SRC_URL"
        else
            git -C "$BUILD" remote remove origin 2>/dev/null || true
        fi
    else
        git init --quiet "$BUILD" || die "could not prepare $BUILD."
        if [[ -f "$DEPLOY_KEY" ]]; then
            git -C "$BUILD" remote add origin "git@$DEPLOY_ALIAS:$APP_SLUG.git"
        fi
    fi
    if ! git -C "$BUILD" rev-parse --verify --quiet "refs/tags/$REF^{commit}" >/dev/null; then
        info "fetching ${REF}…"
        if [[ -n "$(_origin_url "$BUILD")" ]] \
                && _git_net -C "$BUILD" fetch --quiet origin "refs/tags/$REF:refs/tags/$REF" 2>/dev/null; then
            if [[ "$(_origin_url "$BUILD")" == "git@$DEPLOY_ALIAS:"* ]]; then
                SSH_VERIFIED=1
            fi
        elif [[ "$INVENTORY_RUN" == 1 && -f "$DEPLOY_KEY" ]] \
                && [[ "$(_origin_url "$BUILD")" != "git@$DEPLOY_ALIAS:"* ]] \
                && _git_net -C "$BUILD" fetch --quiet "git@$DEPLOY_ALIAS:$APP_SLUG.git" \
                    "refs/tags/$REF:refs/tags/$REF" 2>/dev/null; then
            # --inventory only reads: the deploy key, when it answers, saves a
            # sign-in. (A full run signs in here, then sets the key up on the copy.)
            SSH_VERIFIED=1
        else
            signin_fallback
            GIT_TERMINAL_PROMPT=0 git -C "$BUILD" fetch --quiet "https://github.com/$APP_SLUG.git" \
                "refs/tags/$REF:refs/tags/$REF" || die "could not fetch $REF from $APP_SHOWN."
            # A copy with no origin (no release, install folder or deploy key to
            # copy it from) gets the address it was fetched from, as a new Pi's
            # clone has: the key script switches origin, and stops without one.
            [[ -n "$(_origin_url "$BUILD")" ]] \
                || git -C "$BUILD" remote add origin "https://github.com/$APP_SLUG.git"
        fi
    fi
    git -C "$BUILD" checkout --quiet --detach "refs/tags/$REF" \
        || die "could not check out $REF in $BUILD."
}

installed_full_run() {
    # A full run on an installed Pi: the target release's installer, run from
    # BUILD, asks what to do with the data. Here the bootstrap asks nothing and
    # changes nothing in ~/projects, the install folder or ~/rso; the NVMe check
    # before it (nvme_power_check, in main) may ask its question and add the
    # settings to the boot line, before the release is chosen.
    if [[ "$CUR_OK" == 1 ]]; then
        SRC="$CUR"
    elif [[ -n "$INSTALL_DIR" && -d "$INSTALL_DIR/.git" ]]; then
        SRC="$INSTALL_DIR"
    fi
    if [[ -n "$SRC" ]]; then
        SRC_URL="$(_origin_url "$SRC")"
    fi
    resolve_reinstall_target "$@"
    prepare_build_clone
    BOOTSTRAP_STEP="reinstall-check"
    if ! _installer_can_reinstall "$BUILD"; then
        reinstall_guidance_card
    fi
    if [[ "$INVENTORY_RUN" == 1 ]]; then
        _inventory_from_build "$@"
    fi
    if [[ "$SIGNIN_REACHED" == 1 ]]; then
        # The deploy key failed earlier in this run: provision it as on a new
        # Pi, against the temporary copy only.
        local rerun="bash <the release>/scripts/setup_terminal_deploy_key.sh"
        if [[ -f "$CUR/scripts/setup_terminal_deploy_key.sh" ]]; then
            # The command is for after the reinstall, which puts the target's
            # release (its script is in BUILD) at ~/rso/current: an older release
            # left there by a reinstall that ended with 3 or 4 refuses
            # --verify-first, and run_end then gives the set-up command for that
            # release, unless finish_auth has given the command that points it at
            # the key. The note is a shell comment, so the line can be pasted whole.
            rerun="bash $CUR/scripts/setup_terminal_deploy_key.sh --repo $CUR$(_vf "$BUILD/scripts/setup_terminal_deploy_key.sh")  # once the reinstall has finished"
        fi
        provision_deploy_key "$BUILD" "$rerun"
        if [[ "$SSH_VERIFIED" == 1 ]]; then
            sign_out
        fi
    fi
    INSTALLER_LOG="$STANDALONE_LOG"
    echo
    _bootstrap_changes_note
    info "handing off to the MoreBees $REF installer, run from the temporary copy; it asks"
    info "what to do with the data on this Pi (sudo password may be requested)…"
    echo
    local rc=0 keep=()
    # As run_installer does: sudo resets the environment, so the setting goes on
    # its command line, and only when it is set.
    [[ -z "${RSO_KEEP_BUILD_CLONE:-}" ]] || keep=("RSO_KEEP_BUILD_CLONE=$RSO_KEEP_BUILD_CLONE")
    # PYTHONDONTWRITEBYTECODE: the installer runs as root from BUILD, and root's
    # caches there would keep the operator from removing it (_remove_build).
    _run_installer_cmd sudo RSO_GIT_REF="$REF" MB_REINSTALL_SOURCE=bootstrap PYTHONDONTWRITEBYTECODE=1 \
        ${keep[@]+"${keep[@]}"} bash "$BUILD/$STANDALONE_ENTRY" "$@" || rc=$?
    finish_auth
    run_end "$rc"
}

# --- Exit handling -------------------------------------------------------------

# shellcheck disable=SC2329  # run by a trap
_on_signal() {
    # Bash runs this once the foreground command has returned. The installer
    # reports an interruption itself (129, 130 or 143), and run_end says so.
    [[ "$IN_INSTALLER" == 1 ]] && return 0
    # Before the installer (INSTALLER_LOG names its log once it starts).
    [[ -n "$INSTALLER_LOG" ]] || warn "Interrupted. Run the same command again to carry on."
    exit "$1"
}
# _bootstrap_traps: the run's signal traps, set once in main and again after a
# failed NVMe change, whose move nothing may interrupt.
_bootstrap_traps() {
    trap '_on_signal 129' HUP
    trap '_on_signal 130' INT
    trap '_on_signal 143' TERM
}

# _early_end_advice: after a run that ended early, how to remove the sign-in
# still on this box, unless the release fetches over HTTPS through it: then its
# updates need it until the release points at the key. A sign-in that did not
# read the app repository in this run (ACCESS_OK), and that GitHub did not say
# can read it (APP_READABLE: git alone failed), may be one that cannot, and a run
# again reuses it, so the run says so. One that GitHub did not accept at the
# sign-in step (SIGNIN_OK), revoked or out of reach, was not used: a run again
# uses it if GitHub accepts it then, and signs in anew if not. Nothing printed
# tells the two apart, so a release on HTTPS keeps it, which costs nothing if it
# was revoked; elsewhere the run gives the command that removes it, without a
# word on whether its token is valid, and with --no-revoke where gh revokes,
# since this run did not make it. With a token from GH_TOKEN, those checks were
# the token's, not the stored sign-in's.
# shellcheck disable=SC2329  # run from _on_exit, a trap
_early_end_advice() {
    if [[ "$SIGNIN_OK" != 1 && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        warn "This run did not use it: GitHub rejected it, or could not be reached."
        if _release_not_on_key; then
            warn "The release in ~/rso/current fetches over HTTPS with it, so it stays: a run again uses it if"
            warn "GitHub accepts it then, and signs in anew if not."
        elif _gh_revokes_on_logout; then
            warn "Remove it with: gh auth logout --hostname github.com --no-revoke"
        else
            warn "Remove it with: gh auth logout --hostname github.com"
        fi
        return 0
    fi
    if [[ "$ACCESS_OK" != 1 && "$APP_READABLE" != 1 && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
        if [[ "$NO_ACCESS" == 1 ]]; then
            # GitHub answered: this account cannot read the app repository (_no_access_yet).
            _logout_advice "Remove it with:"
            return 0
        fi
        warn "This run could not confirm that the session can read $APP_SHOWN."
        if [[ "$DID_LOGIN" != 1 ]] && _release_not_on_key; then
            warn "The release in ~/rso/current fetches over HTTPS with it: keep it if GitHub could not be"
            warn "reached. If its account has no access, a run again reuses it and stops at the same check."
            _logout_advice "In that case, remove it with:"
        else
            _logout_advice "Remove it with:"
        fi
        return 0
    fi
    if ! _release_not_on_key; then
        if [[ -z "$INSTALLER_LOG" && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
            _logout_advice "A run again reuses this sign-in; if you stop here, remove it with:"
        else
            _logout_advice "Remove it with:"
        fi
        return 0
    fi
    warn "The release in ~/rso/current fetches over HTTPS with that session."
    if [[ -f "$DEPLOY_KEY" ]]; then
        _point_at_key_line "Once the deploy key works, point the release at it with:"
        _logout_advice "Then remove the session with:"
    else
        _logout_advice "When you no longer need it, remove it with:"
    fi
}

# shellcheck disable=SC2329  # run by a trap
_on_exit() {
    # Single EXIT trap, armed before the sign-in: remove the temporary copy,
    # keep the deploy-key origin (F14), tell the operator about a session left
    # behind on an early death, and name the log.
    local rc=$?
    set +e
    trap '' HUP INT TERM
    EXITING=1
    _remove_build
    _nvme_remove_staged
    [[ -z "$APP_DIR" ]] || _ensure_ssh_origin
    # --inventory leaves GitHub as it found it, however the run ended.
    if [[ "$INVENTORY_RUN" == 1 && "$AUTH_FINISHED" == 0 ]]; then
        _inventory_leave_github
    fi
    # A token from GH_TOKEN or GITHUB_TOKEN is not stored here, so there is
    # nothing of its own to sign out; a sign-in stored beside it is named. Both
    # checks ask gh's configuration, not GitHub, so a run that ended because
    # GitHub could not be reached still says what it leaves (_stored_signin).
    if [[ "$rc" -ne 0 && "$SIGNIN_REACHED" == 1 && "$AUTH_FINISHED" == 0 && "$SIGNED_OUT" == 0 ]] \
            && [[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] \
            && command -v gh >/dev/null 2>&1 && _stored_signin; then
        if [[ "$SIGNIN_OK" == 1 ]]; then
            warn "this run ended early; your GitHub session is still signed in on this box."
        else
            warn "this run ended early; a GitHub session is still stored on this box."
        fi
        _early_end_advice
        _key_tied_warning
    elif [[ "$rc" -ne 0 && "$SIGNIN_REACHED" == 1 && "$AUTH_FINISHED" == 0 && "$SIGNED_OUT" == 0 ]] \
            && [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] \
            && command -v gh >/dev/null 2>&1 && _stored_signin; then
        warn "this run ended early; a GitHub session is still stored on this box (this run used the token, not that session)."
        # No key warning here: the advice is for the stored sign-in, which this run
        # did not use; the token's own note says when the token added the key
        # (_env_token_note).
        _early_end_advice
    fi
    # 5 means the NVMe restart and nothing else: any other 5, such as a failing
    # command's status under set -e, ends the run with 1 instead.
    if [[ "$rc" == 5 && "$NVME_RESTART_EXIT" != 1 ]]; then
        echo -e "${RED}[bootstrap]${NC} a step ended with status 5, which only the NVMe restart may end a run with, so the run ends with 1." >&2 || true
        _log "exit status 5 was not the NVMe restart, so the run ends with 1"
        _failure_report
        rc=1
    fi
    if [[ -n "$LOG_FILE" ]]; then
        _log "bootstrap exit status: $rc"
        info "Bootstrap log: $LOG_FILE"
    fi
    exit "$rc"
}

# shellcheck disable=SC2329  # run by a trap
_remove_build() {
    # The temporary copy, and only it: a folder mktemp made directly under
    # ~/.cache/morebees. The installer ran as root from it, so when the
    # operator cannot remove it, root's files are inside and sudo removes it.
    [[ -n "$BUILD" && -d "$BUILD" ]] || return 0
    local base="$HOME/.cache/morebees/build." rest
    rest="${BUILD#"$base"}"
    if [[ "$rest" == "$BUILD" || -z "$rest" || "$rest" == */* ]]; then
        _log "temporary copy not removed: $BUILD is not a folder made under ~/.cache/morebees"
        return 0
    fi
    rm -rf "$BUILD" 2>/dev/null
    if [[ ! -e "$BUILD" ]]; then
        _log "temporary copy removed: $BUILD"
        return 0
    fi
    # sudo -n: this runs on exit, often long after the last sudo, and must never
    # stop to ask for a password; the warning below gives the command instead.
    if sudo -n rm -rf -- "$BUILD" 2>/dev/null && [[ ! -e "$BUILD" ]]; then
        _log "temporary copy removed with sudo (it held files owned by root): $BUILD"
    else
        warn "could not remove the temporary copy $BUILD; remove it with: sudo rm -rf -- $BUILD"
    fi
}

# shellcheck disable=SC2329  # run by a trap
_nvme_remove_staged() {
    # A run stopped while the boot line was changing: the new line's temporary
    # files go, the one in the boot folder with sudo -n, because nothing may ask
    # for a password on the way out. The boot line itself is either the old one
    # or the new one: the move is a single rename.
    if [[ -n "$NVME_STAGED" && -e "$NVME_STAGED" ]]; then
        if sudo -n rm -f -- "$NVME_STAGED" </dev/null 2>/dev/null && [[ ! -e "$NVME_STAGED" ]]; then
            _log "NVMe power settings: temporary file removed: $NVME_STAGED"
        else
            warn "could not remove $NVME_STAGED; remove it with: sudo rm -f -- $NVME_STAGED"
        fi
    fi
    NVME_STAGED=""
    if [[ -n "$NVME_WANT" ]]; then
        rm -f -- "$NVME_WANT" 2>/dev/null || true
        NVME_WANT=""
    fi
}

# shellcheck disable=SC2329  # run by a trap
_ensure_ssh_origin() {
    # The wizard's installer may re-clone the repo (operator answers "yes" to
    # "Remove and re-clone?"), which resets origin to HTTPS. Guarantee the box
    # ends with the deploy-key SSH origin no matter how the run exits -- else
    # unattended updates break once the gh session is gone (F14, field-tested).
    # Only the checkout this run made: an installed Pi's folders are not touched.
    local repo="$APP_DIR"
    [[ -f "$DEPLOY_KEY" && -d "$repo/.git" ]] || return 0
    # A standalone checkout is never re-cloned. The key script switches it (the
    # older single call before its check, --verify-first only once the key
    # works), and this hook only after a key that worked in this run, which
    # covers a key the check after the installer found working (_recheck_key): a
    # key that did not work, or a run that ended before the key steps, leaves the
    # checkout on HTTPS, where it still fetches.
    [[ "$ROLE" != standalone || "$SSH_VERIFIED" == 1 ]] || return 0
    local want="git@$DEPLOY_ALIAS:$APP_SLUG.git"
    [[ "$(_origin_url "$repo")" == "$want" ]] && return 0
    if [[ "$ROLE" == standalone ]]; then
        # Reached only after the check after the installer (_recheck_key): the
        # key works now, and this run left the checkout on HTTPS until then.
        info "pointing the checkout in $repo at the deploy key, which works now"
    else
        info "restoring the deploy-key SSH origin (a re-clone had reset it)"
    fi
    git -C "$repo" remote set-url origin "$want" 2>/dev/null || true
}

# _recheck_key: with the newer key steps, a key that GitHub registered in this
# run (the registrar's answer, or an admin's add) but that did not work then,
# because GitHub was still taking it in or SSH did not answer for a while, is
# checked once more after the installer, through the release it built, which
# fetches over HTTPS until then. When GitHub accepts it, --verify-first points
# that release at it, and finish_auth signs the session out.
_recheck_key() {
    local setup="$CUR/scripts/setup_terminal_deploy_key.sh" out
    [[ "$KEY_VF" == 1 && "$SSH_VERIFIED" != 1 && "$CUR_NEW" == 1 && -f "$DEPLOY_KEY" ]] || return 0
    # A key this run's own sign-in added is on GitHub already: no request to ask about.
    [[ "$KEY_ADDED_BY_SESSION" == 1 ]] || _late_registrar_answer
    [[ "$REGISTRAR_REASON" == completed || "$KEY_ADDED_BY_SESSION" == 1 ]] || return 0
    if ! _release_not_on_key || ! _key_steps "$setup"; then
        return 0
    fi
    info "checking the deploy key once more, through the release in ~/rso/current (this can take half a minute)…"
    if out="$(bash "$setup" --repo "$CUR" --verify-first 2>&1)"; then
        SSH_VERIFIED=1
        ok "the deploy key works now, and the release in ~/rso/current fetches through it"
        _log "deploy key verified after the installer; ~/rso/current now fetches through it"
        return 0
    fi
    info "it still does not work from here."
    _log "the deploy key still does not work after the installer: $(printf '%s\n' "$out" | grep -m1 -E 'refused|did not answer|failed' || true)"
}

# _late_registrar_answer: a key request the wait gave up on, or whose answer it
# could not read, may have been answered during the installer: ask once more,
# while this run's sign-in is still here, and say where it stands if still open.
_late_registrar_answer() {
    local num state
    [[ -n "$REGISTRAR_ISSUE" && -z "$REGISTRAR_REASON" ]] || return 0
    num="${REGISTRAR_ISSUE##*/}"
    state="$(gh issue view "$num" --repo "$KEY_REGISTRAR_REPO" --json state --jq .state </dev/null 2>/dev/null || true)"
    if [[ "$state" == CLOSED ]]; then
        REGISTRAR_REASON="$(gh api "repos/$KEY_REGISTRAR_REPO/issues/$num" --jq .state_reason \
            </dev/null 2>/dev/null || true)"
        case "$REGISTRAR_REASON" in completed|not_planned) ;; *) REGISTRAR_REASON="" ;; esac
        _log "key request answered during the installer (${REGISTRAR_REASON:-reason unknown})"
        if [[ "$REGISTRAR_REASON" == completed ]]; then
            info "the key registrar has since added this computer's key ($REGISTRAR_ISSUE): nothing more is"
            info "needed from an admin."
        elif [[ "$REGISTRAR_REASON" == not_planned ]]; then
            warn "The key registrar did not confirm the key: its answer at $REGISTRAR_ISSUE says why."
        fi
    elif [[ "$state" == OPEN ]]; then
        warn "Your key request is still open: $REGISTRAR_ISSUE"
        _point_at_key_line "Once the key registrar answers it, point the release at the key with:"
        warn "If it stays open, send this computer's public key (~/.ssh/rso_deploy_ed25519.pub) to a"
        warn "repository admin."
        _log "key request still open after the installer"
    fi
}

new_install() {
    # A Terminal PC's re-run comes here too, with ~/rso/current already there:
    # only a release folder this run's installer makes, or points ~/rso/current
    # at, is this run's to change (finish_auth).
    local cur_before cur_after installed_before=0
    cur_before="$(_release_dir)"
    if [[ -e "$ROLE_FILE" && -d "$CUR/.git" ]]; then installed_before=1; fi
    # First: a stop for a restart must come before the sign-in and the clone.
    nvme_power_check "$@"
    ensure_prereqs
    github_signin
    resolve_release_ref
    ensure_app_clone
    # The command to try the key again names the release, not this checkout:
    # both installers remove the checkout once the release in ~/rso works. It
    # takes --verify-first where the script of the release that will be there has
    # it: the one already there, else the one this run installs.
    local probe="$CUR/scripts/setup_terminal_deploy_key.sh"
    [[ -f "$probe" ]] || probe="$APP_DIR/scripts/setup_terminal_deploy_key.sh"
    provision_deploy_key "$APP_DIR" \
        "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current$(_vf "$probe")  # once the install has finished"
    if [[ "$ROLE" == "standalone" && "$SSH_VERIFIED" == 1 ]]; then
        # The standalone installer needs no GitHub credentials once origin is
        # the deploy key (its git runs through origin), so the token leaves now
        # rather than after the package installs that run as this account. The
        # terminal role keeps the old timing: the wizard may re-clone over https
        # with gh's credentials (rso_terminal_installer/modules/30-project_management.sh).
        sign_out
    fi
    local rc=0
    run_installer "$@" || rc=$?
    cur_after="$(_release_dir)"
    if [[ -n "$cur_after" && "$cur_after" != "$cur_before" ]]; then CUR_NEW=1; fi
    # read_installed_facts' rule: ~/rso/current and the role file phase 70's
    # cutover writes. A run that made them both there leaves a Pi that the next
    # run finds installed, so an interrupt after that needs --only (run_end).
    # Either one alone before (a role file left without ~/rso/current) does not.
    # Nor does an installer that left a reinstall's journal (a release that can
    # reinstall, on a Pi this run took as unfinished): a run again finishes that
    # reinstall, and refuses --only until then (B2).
    if [[ "$installed_before" == 0 && -e "$ROLE_FILE" && -d "$CUR/.git" && ! -e "$REINSTALL_JOURNAL" ]]; then
        BECAME_PROVISIONED=1
    fi
    # Only after an installer that finished, as run_end's closing check: an
    # interrupted run ends now.
    if [[ "$rc" == 0 || "$rc" == 2 ]]; then
        _recheck_key
    fi
    finish_auth
    run_end "$rc"
}

main() {
    echo
    echo "========================================"
    echo " MoreBees installer — many rigs, one hive"
    echo "========================================"
    echo

    [[ $(id -u) -ne 0 ]] || die "run as your normal user, not root -- it will sudo when needed."

    parse_role "$@"
    split_equals_forms                 # --only=<k> becomes --only <k>, the form every installer reads
    set -- "${ARGS[@]+"${ARGS[@]}"}"   # role flags consumed; forward the rest

    # Piped from curl, stdin is the pipe; reattach the real terminal so the
    # installer's prompts and the NVMe question work. The subshell probe keeps a
    # failed open (no controlling terminal) from killing the script.
    if [[ -t 0 ]]; then
        HAVE_TTY=1
    elif (exec <"$TTY_DEV") 2>/dev/null; then
        exec <"$TTY_DEV"
        HAVE_TTY=1
    fi

    log_init
    trap _on_exit EXIT   # before the sign-in: every exit cleans up and names the log
    _bootstrap_traps

    if [[ "$NVME_FORCE" == 1 && "$NVME_DECLINE" == 1 ]]; then
        refuse "--add-nvme-power-settings and --no-nvme-power-settings ask for opposite things; give one of them." \
            "Nothing was changed."
    fi

    if [[ "$ROLE" == "standalone" ]]; then
        detect_installed
        read_reinstall_traces
        if [[ "$INSTALLED" == 1 || "$JOURNAL" == 1 ]]; then
            BOOTSTRAP_STEP="installed-pi"
            if [[ "$JOURNAL" == 1 ]]; then
                # Before the role check: a power cut during a reinstall can leave
                # /etc/rso/role empty, and the installer that finishes it repairs it.
                _log "a reinstall's journal is on this Pi ($REINSTALL_JOURNAL): the role check is left to the installer that finishes it"
                if _has_only "$@"; then
                    unfinished_reinstall_only
                fi
            else
                check_installed_role
            fi
            read_installed_facts
            if [[ "$JOURNAL" == 1 && "$PROVISIONED" != 1 ]]; then
                PROVISIONED=1
                _log "routed as provisioned: the reinstall's journal says a reinstall has not finished, whatever ~/rso/current and the role file look like"
            fi
            if _has_only "$@"; then
                installer_busy_check
                if _needs_busy_check "$(_only_list "$@")"; then
                    busy_check
                fi
            fi
            if [[ "$PROVISIONED" == 1 ]]; then
                info "MoreBees is already installed on this Pi${O:+ ($O)}; the bootstrap changes nothing in ~/projects or ~/rso."
                # --help wins over --inventory, as in the installer itself: on every
                # route below, the installed release's installer gets the help flag
                # without --inventory (one without it, v0.5.1 and older, would stop at it).
                if _args_have --inventory "$@" && { _args_have --help "$@" || _args_have -h "$@"; }; then
                    local a kept=()
                    for a in "$@"; do
                        [[ "$a" == --inventory ]] || kept+=("$a")
                    done
                    set -- ${kept[@]+"${kept[@]}"}
                fi
                if _args_have --inventory "$@"; then
                    inventory_run "$@"
                fi
                if _has_only "$@"; then
                    [[ -z "${RSO_GIT_REF:-}" ]] \
                        || warn "RSO_GIT_REF is ignored with --only on an installed Pi: --only re-runs phases of the installed release."
                    installed_only_select || refuse \
                        "The installed release in ~/rso/current has no standalone installer to run --only with." \
                        "Nothing was changed."
                    # After every check that stops with nothing changed, before the hand-off.
                    nvme_power_check "$@"
                    installed_only_run "$@"
                fi
                if _has_info_flag "$@"; then
                    if [[ "$JOURNAL" == 1 ]]; then
                        # The release resolve_reinstall_target starts from: RSO_GIT_REF, else
                        # the journal's, else its own pick. Only the journal's own target
                        # started the reinstall; a full run may refuse the others, and the
                        # note says when (resolve_reinstall_target, reinstall_guidance_card).
                        local next cond=""
                        if [[ -n "${RSO_GIT_REF:-}" && "${RSO_GIT_REF:-}" != "$JOURNAL_T" ]]; then
                            next="$RSO_GIT_REF"
                            local tags="a missing or older tag"
                            if _args_have --allow-older-release "$@"; then tags="a missing tag"; fi
                            cond="A full run refuses RSO_GIT_REF=$RSO_GIT_REF, with nothing changed, if it is a branch, a commit, $tags, or a release whose installer cannot reinstall."
                        elif [[ -n "$JOURNAL_T" ]]; then
                            next="$JOURNAL_T"
                        else
                            next="the release a full run picks (the installed one when its installer can reinstall, otherwise the newest)"
                            cond="If neither can reinstall, a full run stops with nothing changed."
                        fi
                        local shows="; this shows ~/rso/current's installer."
                        [[ -f "$CUR/$STANDALONE_ENTRY" ]] || shows="."
                        warn "A reinstall has not finished on this Pi: a full run${RSO_GIT_REF:+ with this RSO_GIT_REF} hands it to the installer of"
                        warn "$next, which finishes or undoes it first$shows"
                        [[ -z "$cond" ]] || warn "$cond"
                        # A full run checks for one first (installer_busy_check) and stops until it ends.
                        if _installer_activity; then
                            _show_activity
                            warn "A full run stops until it ends."
                        fi
                    fi
                    installed_info_run "$@"
                fi
                # A reinstall that has not finished, with an installer still
                # running (that reinstall, most likely): stop before a sign-in,
                # the key steps or the NVMe boot line, as --only does (B3).
                if [[ "$JOURNAL" == 1 ]]; then
                    installer_busy_check
                fi
                # Before the release is chosen: that may sign in or make a copy.
                nvme_power_check "$@"
                installed_full_run "$@"
            fi
            # Stopped before phase 70's cutover: the steps of a new Pi finish it,
            # as running the one-liner again always did. A full run here, as on a
            # new Pi, first checks that no installer runs: one still running (that
            # first install, most likely) works from ~/projects/RenAndStimPi, which
            # this run would sign in for, fetch into and check out, after the NVMe
            # check. (--only was checked above.)
            refuse_reinstall_flags_uninstalled "the install on this Pi stopped part way" \
                "Run the one-line command without @: it finishes the install." "$@"
            _has_only "$@" || installer_busy_check
            info "An unfinished MoreBees install was found; finishing it."
            if [[ -n "$INSTALL_DIR" && "$INSTALL_DIR" != "$HOME/projects/RenAndStimPi" ]]; then
                warn "The unfinished install used $INSTALL_DIR; this run installs into ~/projects/RenAndStimPi."
            fi
        else
            refuse_reinstall_flags_uninstalled "this Pi has no MoreBees install" \
                "Run the one-line command without @ to install MoreBees." "$@"
            # A new Pi, for --only and for a full run alike: a full run would
            # sign in, then fetch into ~/projects/RenAndStimPi and check it out
            # while a running installer works from it.
            installer_busy_check
        fi
    else
        refuse_reinstall_flags_terminal "$@"
    fi
    new_install "$@"
}

# exit on the SAME parsed line as main: with `curl | bash`, bash reads this
# script from stdin, and main() re-points stdin at the terminal for the
# prompts -- if anything had to be read after main returns, bash would sit
# waiting for "script" typed on the keyboard (field-tested hang).
main "$@"; exit $?
