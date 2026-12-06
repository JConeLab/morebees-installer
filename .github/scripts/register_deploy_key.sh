#!/usr/bin/env bash
# The MoreBees key registrar: add the read-only deploy key that a computer asks
# for to the private app repository, when the person who asked can read that
# repository. .github/workflows/register-deploy-key.yml runs it for every issue
# opened with a title that starts "deploy key: ". The bootstrap opens those
# issues itself (request_key_from_registrar in bootstrap.sh) for every computer,
# signed in as the person installing it, admins included.
#
# Usage:
#   register_deploy_key.sh            answer the issue: register the key, or say why not
#   register_deploy_key.sh --failed   the run failed before an answer: say so, close the issue
#
# Environment, set by the workflow (tests/run_tests.sh sets it with a gh stand-in):
#   ISSUE_NUMBER, ISSUE_TITLE, ISSUE_BODY, ISSUE_AUTHOR
#                   the issue and its author's login. Anyone can open an issue
#                   on this public repository, so all four are untrusted: each is
#                   checked before it is used, and none is ever run.
#   ISSUES_REPO     this repository (owner/name), where the issue is
#   ISSUES_TOKEN    the workflow's GITHUB_TOKEN, which may write issues here
#   TARGET_REPO     the app repository (owner/name) that gets the key
#   APP_TOKEN       the GitHub App's installation token for TARGET_REPO
#   RUN_URL         (--failed) the run's page, which the answer links to
#   REGISTRAR_DATE  the date in the key's title, YYYY-MM-DD (default: today, UTC)
#
# The request, as the bootstrap makes it: the title "deploy key: <name>", where
# <name> is 1 to 63 letters, digits, ".", "_" or "-"; the body one line, an
# ed25519 public key ("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5" and 48 more base64
# characters, then an optional comment, which is dropped). ssh-keygen checks the
# key too. The key is added read-only, with the title
# "MoreBees <name> read-only (<date>, <author>, installer issue #<n>)".
#
# This script's own lines in the run's log name only the issue's number, the
# validated name, the key's fingerprint and the outcome: no token, and nothing
# else from the issue. GitHub also prints each step's environment in that log:
# the issue's title, body and author as they were sent (all public in the issue
# already), and the tokens masked.
#
# Only an issue whose title is exactly "deploy key: <name>", as the bootstrap
# writes it, is a request. The workflow's filter (startsWith) ignores letter case
# and takes any text after the prefix, so anything else that reaches the script,
# a person's question titled "Deploy key: ..." for example, is left alone: no
# answer, no close, no lock.
#
# Exit status: 0 when the issue has its answer and is closed (the key registered,
# already there, or refused), and locked unless the lock failed, which the log
# says; 0 too when it is not a request; 1 when something failed first, and the
# workflow's last step then answers with --failed; 2 for a wrong argument.
set -Eeuo pipefail

# The permission levels that can read the repository: GitHub's legacy levels
# (read, write, admin) and the role names (triage, maintain).
ALLOWED_PERMISSIONS=" read triage write maintain admin "
# A request's body is one line of about 100 characters; anything much longer is
# refused before it is parsed, so a huge body cannot keep the runner busy.
MAX_BODY=1024

MALFORMED="Not registered: the body of this request is not one ed25519 public key, so nothing was added. The MoreBees bootstrap opens these requests itself, with the computer's public key (\`ssh-ed25519 AAAA...\`) as the only line of the body."
NO_ACCESS="Not registered: this GitHub account cannot read the MoreBees app repository, so the key registrar adds no key for it. Ask a lab admin for access, then run the install again."
IN_USE="Not registered: GitHub reports this key as already in use (by another repository or an account), so it cannot be added here. The computer needs a new key: see \"A key that is in use elsewhere\" in this repository's README."

log() { printf 'registrar: %s\n' "$*"; }

need() {  # need <variable name>: it is set and not empty
    if [[ -z "${!1:-}" ]]; then
        log "$1 is not set"
        exit 1
    fi
}

issues_api() { GH_TOKEN="$ISSUES_TOKEN" gh api "$@"; }
app_api()    { GH_TOKEN="$APP_TOKEN" gh api "$@"; }

# answer <completed|not_planned> <comment>: comment on the issue, close it for
# that reason and lock it, then exit 0.
answer() {
    local reason="$1" text="$2" path="repos/$ISSUES_REPO/issues/$ISSUE_NUMBER"
    issues_api -X POST "$path/comments" -f body="$text" >/dev/null
    issues_api -X PATCH "$path" -f state=closed -f state_reason="$reason" >/dev/null
    # The lock keeps the thread to its answer; the answer stands without it.
    if ! issues_api -X PUT "$path/lock" -f lock_reason=resolved >/dev/null; then
        log "issue #$ISSUE_NUMBER is answered and closed, but could not be locked"
    fi
    exit 0
}

# request_name: the computer's name when the issue's title is exactly
# "deploy key: <name>" with a valid name; fails for any other title.
request_name() {
    local name=""
    if [[ "${ISSUE_TITLE:-}" == "deploy key: "* ]]; then
        name="${ISSUE_TITLE#deploy key: }"
    fi
    [[ "$name" =~ ^[A-Za-z0-9._-]{1,63}$ ]] || return 1
    printf '%s\n' "$name"
}

# key_blob <body>: the base64 part of the ed25519 public key that the body holds
# as its only non-blank line. Fails for anything else, a body over MAX_BODY
# characters included.
key_blob() {
    (( ${#1} <= MAX_BODY )) || return 1
    local body="${1//$'\r'/}" line found="" n=0
    local re='^ssh-ed25519 (AAAAC3NzaC1lZDI1NTE5[A-Za-z0-9+/]{48})( .*)?$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -n "$line" ]] || continue
        n=$((n + 1))
        found="$line"
    done <<< "$body"
    [[ "$n" == 1 && "$found" =~ $re ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

# key_fingerprint <blob>: the key's SHA256 fingerprint from ssh-keygen, which
# also checks that the blob is a well-formed ed25519 key. Fails otherwise.
key_fingerprint() {
    local tmp out bits fp rest
    tmp="$(mktemp)"
    printf 'ssh-ed25519 %s\n' "$1" > "$tmp"
    if ! out="$(ssh-keygen -l -E sha256 -f "$tmp" 2>/dev/null)"; then
        rm -f "$tmp"
        return 1
    fi
    rm -f "$tmp"
    read -r bits fp rest <<< "$out"
    [[ "$bits" == 256 && "$fp" == SHA256:* && "$rest" == *"(ED25519)" ]] || return 1
    printf '%s\n' "$fp"
}

# key_present <blob>: the app repository has this key as a deploy key already.
key_present() {
    local keys type key
    if ! keys="$(app_api --paginate "repos/$TARGET_REPO/keys?per_page=100" --jq '.[].key')"; then
        log "could not list the deploy keys of $TARGET_REPO"
        exit 1
    fi
    while read -r type key _; do
        if [[ "$type" == ssh-ed25519 && "$key" == "$1" ]]; then return 0; fi
    done <<< "$keys"
    return 1
}

register() {
    local v name="" blob fp perm title out status
    for v in ISSUE_NUMBER ISSUE_AUTHOR ISSUES_REPO ISSUES_TOKEN TARGET_REPO APP_TOKEN; do
        need "$v"
    done
    if ! [[ "$ISSUE_NUMBER" =~ ^[0-9]+$ ]]; then
        log "ISSUE_NUMBER is not a number"
        exit 1
    fi
    if ! [[ "$ISSUES_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$TARGET_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        log "ISSUES_REPO and TARGET_REPO must each be owner/name"
        exit 1
    fi

    # 1. The request's form: a name in the title, one ed25519 key in the body.
    if ! name="$(request_name)"; then
        log "issue #$ISSUE_NUMBER: not a key request (its title is not \"deploy key: <name>\"); left alone"
        exit 0
    fi
    if ! blob="$(key_blob "${ISSUE_BODY:-}")" || ! fp="$(key_fingerprint "$blob")"; then
        log "issue #$ISSUE_NUMBER ($name): the body is not one ed25519 public key; refused"
        answer not_planned "$MALFORMED"
    fi
    log "issue #$ISSUE_NUMBER: computer $name, key $fp"

    # 2. Who asked: an account that can read the app repository.
    if ! [[ "$ISSUE_AUTHOR" =~ ^[A-Za-z0-9](-?[A-Za-z0-9]){0,38}$ ]]; then
        log "issue #$ISSUE_NUMBER: not opened by a user account; refused"
        answer not_planned "$NO_ACCESS"
    fi
    if ! perm="$(app_api "repos/$TARGET_REPO/collaborators/$ISSUE_AUTHOR/permission" --jq .permission)"; then
        log "could not read the author's permission on $TARGET_REPO"
        exit 1
    fi
    if [[ "$ALLOWED_PERMISSIONS" != *" $perm "* ]]; then
        log "issue #$ISSUE_NUMBER: the author cannot read $TARGET_REPO (permission: ${perm:-none}); refused"
        answer not_planned "$NO_ACCESS"
    fi

    # 3. A key that is there already needs nothing more.
    if key_present "$blob"; then
        log "issue #$ISSUE_NUMBER: already a deploy key on $TARGET_REPO"
        answer completed "Already registered: the key for \`$name\` ($fp) is already a deploy key on the MoreBees app repository, so nothing was added. This request is now closed and locked."
    fi

    # 4. Add it, read-only.
    title="MoreBees $name read-only (${REGISTRAR_DATE:-$(date -u +%F)}, $ISSUE_AUTHOR, installer issue #$ISSUE_NUMBER)"
    if out="$(app_api -X POST "repos/$TARGET_REPO/keys" -f title="$title" -f key="ssh-ed25519 $blob" -F read_only=true 2>&1)"; then
        log "issue #$ISSUE_NUMBER: registered on $TARGET_REPO"
        answer completed "Registered: the read-only deploy key for \`$name\` ($fp) is now on the MoreBees app repository. The computer that asked checks it next, and from then on updates with it. This request is now closed and locked."
    fi
    if [[ "$out" == *"key is already in use"* ]]; then
        # Added between the list and the add (a second request for the same
        # key), or in use by another repository or an account.
        if key_present "$blob"; then
            log "issue #$ISSUE_NUMBER: already a deploy key on $TARGET_REPO"
            answer completed "Already registered: the key for \`$name\` ($fp) is already a deploy key on the MoreBees app repository, so nothing was added. This request is now closed and locked."
        fi
        log "issue #$ISSUE_NUMBER: GitHub reports the key in use elsewhere; refused"
        answer not_planned "$IN_USE"
    fi
    status="$(printf '%s\n' "$out" | grep -Eo 'HTTP [0-9]{3}' | tail -n 1 || true)"
    log "could not add the key to $TARGET_REPO (${status:-no HTTP status})"
    exit 1
}

failed_answer() {
    local v state link=""
    for v in ISSUE_NUMBER ISSUES_REPO ISSUES_TOKEN; do
        need "$v"
    done
    if ! [[ "$ISSUE_NUMBER" =~ ^[0-9]+$ ]]; then
        log "ISSUE_NUMBER is not a number"
        exit 1
    fi
    if ! request_name >/dev/null; then
        log "issue #$ISSUE_NUMBER: not a key request; left alone"
        exit 0
    fi
    # An issue that already has its answer keeps it.
    state="$(issues_api "repos/$ISSUES_REPO/issues/$ISSUE_NUMBER" --jq .state)"
    if [[ "$state" == closed ]]; then
        log "issue #$ISSUE_NUMBER is already closed"
        exit 0
    fi
    if [[ "${RUN_URL:-}" =~ ^https://[A-Za-z0-9./_-]+$ ]]; then
        link=" A lab admin can see in the run what happened, and whether the key was added: $RUN_URL"
    fi
    log "issue #$ISSUE_NUMBER: the run failed before an answer; closing the request"
    answer not_planned "The key registrar could not finish this request, so the computer that asked stops waiting and falls back to asking a lab admin.${link}"
}

case "${1:-}" in
    "") register ;;
    --failed) failed_answer ;;
    *) log "unknown argument: $1"; exit 2 ;;
esac
