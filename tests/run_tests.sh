#!/usr/bin/env bash
# Bootstrap test suite: no framework, no network, no sudo, no root.
#
# Scenario-catalog style (each test = one failure class). gh, sudo, ps,
# systemctl and id, and findmnt, journalctl, dmesg and sync for the NVMe check,
# are stubbed on PATH, so the real bootstrap code runs end to end inside a
# sandbox HOME. Most scenarios use real git against a small stand-in for the app
# repository: url.insteadOf maps the app's HTTPS URL and its deploy-key URL onto
# two paths in the sandbox, and each "works" only while its path exists
# (https.git after the stub sign-in, alias.git once the deploy key is
# registered). The absolute paths the bootstrap reads (/usr/local/bin, /etc/rso,
# /proc, /sys, /boot/firmware, /dev/tty, the reinstall's journal and the
# installer's lock) are redirected through its MB_* test
# seams, so no test reads or changes the computer it runs on.
#
# Run from the repo root:  bash tests/run_tests.sh   (Linux or macOS, bash 3.2+)
# The reinstall journal's scenarios also need python3 in /usr/bin or /bin: the
# bootstrap reads the journal with it.
#
# Assertions that read files after a run are passed to eval in single quotes,
# so their $variables expand when the assertion runs, not when it is written.
# shellcheck disable=SC2016
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$HERE/bootstrap.sh"
PASS=0; FAIL=0
REAL_GIT="$(command -v git || true)"
TEMPLATES="$(mktemp -d)"
CUR_SB=""
trap 'rm -rf "$TEMPLATES"; [ -z "$CUR_SB" ] || rm -rf "$CUR_SB"' EXIT

t_ok()   { PASS=$((PASS+1)); echo "  ok  - $1"; }
t_fail() {
    FAIL=$((FAIL+1)); echo "  FAIL - $1"
    if [ -n "$CUR_SB" ] && [ -f "$CUR_SB/out.txt" ]; then
        echo "         (exit $(cat "$CUR_SB/rc.txt" 2>/dev/null); output tail:)"
        tail -n 12 "$CUR_SB/out.txt" | sed 's/^/         /'
    fi
}
check() {  # check <description> <command...>
    local d="$1"; shift
    if "$@"; then t_ok "$d"; else t_fail "$d"; fi
}
out_has()   { grep -qF -- "$1" "$CUR_SB/out.txt"; }
out_hasnt() { ! grep -qF -- "$1" "$CUR_SB/out.txt"; }
out_before() {  # out_before <text> <later text>: both printed, the first one first
    local a b
    a="$(grep -nF -- "$1" "$CUR_SB/out.txt" | head -n 1 | cut -d: -f1)"
    b="$(grep -nF -- "$2" "$CUR_SB/out.txt" | head -n 1 | cut -d: -f1)"
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
rc_is()     { [ "$(cat "$CUR_SB/rc.txt")" = "$1" ]; }
event()     { grep -qF -- "$1" "$CUR_SB/events.log"; }
no_event()  { ! grep -qF -- "$1" "$CUR_SB/events.log"; }
call_has()  { grep -qxF -- "$1" "$CUR_SB/installer_call.txt" 2>/dev/null; }
line_of()   { grep -nF -- "$2" "$1" | head -n 1 | cut -d: -f1; }
before()    {  # before <first> <second>: both events happened, in this order
    local a b
    a="$(line_of "$CUR_SB/events.log" "$1")"; b="$(line_of "$CUR_SB/events.log" "$2")"
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
before_out() {  # before_out <first> <second>: both texts are in the output, in this order
    local a b
    a="$(line_of "$CUR_SB/out.txt" "$1")"; b="$(line_of "$CUR_SB/out.txt" "$2")"
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
done_sb() { chmod -R u+w "$CUR_SB" 2>/dev/null; rm -rf "$CUR_SB"; CUR_SB=""; }
pasted_parses() {  # pasted_parses <text>: the first output line with <text>, pasted from its indented command on, parses as shell
    local line
    line="$(grep -F -- "$1" "$CUR_SB/out.txt" | head -n 1)"
    case "$line" in *"    bash "*) ;; *) return 1 ;; esac
    bash -n -c "bash ${line#*    bash }" 2>/dev/null
}

# git as the harness uses it: the sandbox's HOME (its url.insteadOf rules), and
# an author for the stand-in repository's commits.
sgit() {
    HOME="$CUR_SB/home" GIT_CONFIG_NOSYSTEM=1 \
        GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid \
        GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid \
        "$REAL_GIT" "$@"
}

# --- Stub and stand-in templates ----------------------------------------------

cat > "$TEMPLATES/gh" <<'EOF'
#!/usr/bin/env bash
# gh stand-in. Its session is the file $STUB_DIR/gh_session.
# gh before 2.17 keeps its sign-in as an oauth_token under the host's entry in
# hosts.yml, in gh's configuration folder, which the bootstrap reads on such a
# gh: keep one in step with the session file. STUB_GH_HOSTS_FIXED=1 leaves the
# file as the test wrote it.
sync_hosts() {
    if [ -n "${GH_CONFIG_DIR:-}" ]; then d="$GH_CONFIG_DIR"
    elif [ -n "${XDG_CONFIG_HOME:-}" ]; then d="$XDG_CONFIG_HOME/gh"
    else d="$HOME/.config/gh"; fi
    [ "${STUB_GH_HOSTS_FIXED:-0}" = 0 ] || return 0
    if [ -f "$STUB_DIR/gh_session" ]; then
        mkdir -p "$d" && printf 'github.com:\n    oauth_token: stand-in-token\n    user: tester\n    git_protocol: https\n' > "$d/hosts.yml"
    else
        rm -f "$d/hosts.yml"
    fi
}
sync_hosts
case " $* " in
    *" --help "*)
        # Help is read, not run: logged as gh-help, so it never counts as the
        # command itself. STUB_GH_REVOKES=1 is a gh from 2.106.0 on, whose
        # logout revokes the token unless given --no-revoke.
        echo "gh-help $*" >> "$STUB_DIR/events.log"
        if [ "$*" = "auth --help" ]; then
            # STUB_GH_NO_AUTH_TOKEN=1 is a gh before 2.17 (Ubuntu 22.04's apt gh,
            # 2.4.0), which has no auth token.
            echo "AVAILABLE COMMANDS"
            echo "  login:         Log in to a GitHub account"
            echo "  logout:        Log out of a GitHub account"
            echo "  refresh:       Refresh stored authentication credentials"
            echo "  setup-git:     Setup git with GitHub CLI"
            echo "  status:        Display active account and authentication state on each known GitHub host"
            if [ "${STUB_GH_NO_AUTH_TOKEN:-0}" = 0 ]; then
                echo "  token:         Print the authentication token gh uses for a hostname and account"
            fi
        fi
        if [ "$1 ${2:-}" = "auth logout" ]; then
            echo "Remove authentication for a GitHub account."
            echo "  -h, --hostname string   The hostname of the GitHub instance to log out of"
            if [ "${STUB_GH_REVOKES:-0}" = 1 ]; then
                echo "      --no-revoke         Remove local credentials without revoking the token"
            fi
        fi
        exit 0 ;;
esac
echo "gh $*" >> "$STUB_DIR/events.log"
case "$1 ${2:-}" in
    "auth status")
        # A token in GH_TOKEN or GITHUB_TOKEN signs gh in, as with the real gh;
        # otherwise the session file does. The real command checks the token with
        # GitHub: STUB_GH_STATUS_OFFLINE_AFTER=<n> makes every call after the n-th
        # fail, as when GitHub cannot be reached from then on.
        if [ -n "${STUB_GH_STATUS_OFFLINE_AFTER:-}" ]; then
            n=$(( $(cat "$STUB_DIR/gh_status_calls" 2>/dev/null || echo 0) + 1 ))
            echo "$n" > "$STUB_DIR/gh_status_calls"
            [ "$n" -le "$STUB_GH_STATUS_OFFLINE_AFTER" ] || exit 1
        fi
        [ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] || exit 0
        # STUB_GH_SESSION_REVOKED=1: GitHub rejects the stored token (revoked).
        [ "${STUB_GH_SESSION_REVOKED:-0}" = 0 ] || exit 1
        [ -f "$STUB_DIR/gh_session" ] ;;
    "auth token")
        # Reads gh's own configuration only, so GitHub being unreachable does not
        # matter; prints the token, which the bootstrap discards.
        if [ "${STUB_GH_NO_AUTH_TOKEN:-0}" = 1 ]; then
            echo "unknown command \"token\" for \"gh auth\"" >&2; exit 1
        fi
        if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] || [ -f "$STUB_DIR/gh_session" ]; then
            echo "stand-in-token"; exit 0
        fi
        echo "no oauth token" >&2; exit 1 ;;
    "auth login")
        if [ -c /dev/stdin ] && [ ! -t 0 ]; then echo devnull; else echo other; fi \
            > "$STUB_DIR/gh_login_stdin"
        echo "${GH_PROMPT_DISABLED:-unset}" > "$STUB_DIR/gh_prompt_disabled"
        echo "! First copy your one-time code: TEST-CODE" >&2
        echo "Open this URL to continue in your web browser: https://github.com/login/device" >&2
        if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
            # The real gh refuses to sign in while a token is set.
            echo "The value of the GH_TOKEN environment variable is being used for authentication." >&2
            echo "To have GitHub CLI store credentials instead, first clear the value from the environment." >&2
            exit 1
        fi
        [ "${STUB_GH_LOGIN_RC:-0}" = 0 ] || exit "$STUB_GH_LOGIN_RC"
        touch "$STUB_DIR/gh_session"; sync_hosts
        # Signed in: the app's https URL now reaches the sandbox remote, unless
        # STUB_GH_LOGIN_NO_ACCESS=1, an account that cannot read the app repository.
        if [ -d "$STUB_DIR/remote.git" ] && [ "${STUB_GH_LOGIN_NO_ACCESS:-0}" = 0 ]; then
            ln -sfn "$STUB_DIR/remote.git" "$STUB_DIR/https.git"
        fi
        exit 0 ;;
    "auth setup-git")
        for h in github.com gist.github.com; do
            git config --global --replace-all "credential.https://$h.helper" ""
            git config --global --add "credential.https://$h.helper" "!/usr/bin/gh auth git-credential"
        done
        exit 0 ;;
    "auth logout")
        # gh refuses to sign out while a token is in GH_TOKEN or GITHUB_TOKEN.
        if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
            echo "The value of the GH_TOKEN environment variable is being used for authentication." >&2
            exit 1
        fi
        # STUB_GH_LOGOUT_KEEPS=1: a logout that reports success but leaves the session.
        [ "${STUB_GH_LOGOUT_KEEPS:-0}" = 0 ] || exit 0
        # STUB_GH_REVOKE_FAILS=1: a revoking logout whose revocation fails, which
        # keeps the session and exits 1, as gh 2.106.0 does.
        case " $* " in
            *" --no-revoke "*) ;;
            *) if [ "${STUB_GH_REVOKE_FAILS:-0}" = 1 ]; then
                   echo "failed to revoke GitHub CLI OAuth token" >&2; exit 1
               fi ;;
        esac
        rm -f "$STUB_DIR/gh_session"; sync_hosts; exit 0 ;;
    "repo deploy-key")
        # Registered: the deploy-key URL now reaches the sandbox remote. A
        # refusal prints STUB_GH_DEPLOYKEY_ERR (a non-admin's 404 by default).
        if [ "${STUB_GH_DEPLOYKEY_RC:-0}" != 0 ]; then
            echo "${STUB_GH_DEPLOYKEY_ERR:-HTTP 404: Not Found}" >&2; exit "$STUB_GH_DEPLOYKEY_RC"
        fi
        if [ -d "$STUB_DIR/remote.git" ]; then ln -sfn "$STUB_DIR/remote.git" "$STUB_DIR/alias.git"; fi
        exit 0 ;;
    "issue create")
        # A key request for the registrar: its repository, title and body are
        # kept, and gh's answer is the new issue's URL.
        if [ "${STUB_GH_ISSUE_CREATE_RC:-0}" != 0 ]; then
            echo "stub gh: could not create the issue" >&2; exit "$STUB_GH_ISSUE_CREATE_RC"
        fi
        shift 2
        while [ $# -gt 0 ]; do
            case "$1" in
                --repo) printf '%s\n' "$2" > "$STUB_DIR/issue_repo"; shift ;;
                --title) printf '%s\n' "$2" > "$STUB_DIR/issue_title"; shift ;;
                --body) printf '%s\n' "$2" > "$STUB_DIR/issue_body"; shift ;;
            esac
            shift
        done
        if [ "${STUB_GH_ISSUE_CREATE_NOURL:-0}" = 1 ]; then echo "created"; exit 0; fi
        echo "https://github.com/$(cat "$STUB_DIR/issue_repo")/issues/42"
        exit 0 ;;
    "issue view")
        # Only the exact look the bootstrap makes gets an answer: issue 42, the
        # request's repository, the state as bare text.
        if [ "$*" != "issue view 42 --repo $(cat "$STUB_DIR/issue_repo" 2>/dev/null) --json state --jq .state" ]; then
            echo "stub gh: unexpected arguments: $*" >&2; exit 1
        fi
        # The registrar's answer, at the STUB_REGISTRAR_AFTER-th look (default
        # the first): STUB_REGISTRAR=approve (the default, as on a working
        # registrar) adds the key and closes the request, refuse closes it
        # without a key, and none leaves it open.
        n=$(( $(cat "$STUB_DIR/issue_views" 2>/dev/null || echo 0) + 1 ))
        echo "$n" > "$STUB_DIR/issue_views"
        if [ "$n" -lt "${STUB_REGISTRAR_AFTER:-1}" ]; then echo OPEN; exit 0; fi
        # STUB_REGISTRAR_LATE=1: no answer until the installer has run.
        if [ "${STUB_REGISTRAR_LATE:-0}" = 1 ] && ! grep -q "^installer ran" "$STUB_DIR/events.log"; then
            echo OPEN; exit 0
        fi
        case "${STUB_REGISTRAR:-approve}" in
            approve)
                if [ -d "$STUB_DIR/remote.git" ]; then ln -sfn "$STUB_DIR/remote.git" "$STUB_DIR/alias.git"; fi
                echo CLOSED ;;
            refuse) echo CLOSED ;;
            *) echo OPEN ;;
        esac
        exit 0 ;;
    "api user")
        # The signed-in account's name: STUB_GH_USER, or nothing.
        echo "${STUB_GH_USER:-}"
        exit 0 ;;
    "api repos/JConeLab/RenAndStimPi")
        # The app repository itself (--silent): 404, as GitHub answers a private
        # repository, for an account that cannot read it (STUB_GH_LOGIN_NO_ACCESS=1).
        # STUB_GH_REPO_UNREACHABLE=1: GitHub cannot be reached, so no answer.
        if [ "$*" = "api repos/JConeLab/RenAndStimPi --silent" ]; then
            if [ "${STUB_GH_REPO_UNREACHABLE:-0}" = 1 ]; then echo "error connecting to api.github.com" >&2; exit 1; fi
            if [ "${STUB_GH_LOGIN_NO_ACCESS:-0}" = 1 ]; then echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
            exit 0
        fi
        # Whether the sign-in may add deploy keys (admin rights on the app
        # repository): STUB_GH_ADMIN=true or false; unset fails as gh does on an
        # HTTP error, with the error's JSON body on stdout.
        if [ "$*" != "api repos/JConeLab/RenAndStimPi --jq .permissions.admin" ]; then
            echo "stub gh: unexpected arguments: $*" >&2; exit 1
        fi
        if [ -z "${STUB_GH_ADMIN:-}" ]; then
            echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest"}'
            echo "gh: Not Found (HTTP 404)" >&2; exit 1
        fi
        echo "$STUB_GH_ADMIN"
        exit 0 ;;
    "api --paginate")
        # The app repository's deploy keys, as the bootstrap's --jq prints this
        # computer's: STUB_GH_KEY_LIST, for example "17 true"; unset prints
        # nothing, as for a key the list does not show.
        case "$*" in
            "api --paginate repos/JConeLab/RenAndStimPi/keys --jq "*) ;;
            *) echo "stub gh: unexpected arguments: $*" >&2; exit 1 ;;
        esac
        [ -z "${STUB_GH_KEY_LIST:-}" ] || echo "$STUB_GH_KEY_LIST"
        exit 0 ;;
    "api -X")
        # A deploy key removed: it no longer reaches the sandbox remote.
        case "$*" in
            "api -X DELETE repos/JConeLab/RenAndStimPi/keys/"*) ;;
            *) echo "stub gh: unexpected arguments: $*" >&2; exit 1 ;;
        esac
        [ "${STUB_GH_KEY_DELETE_RC:-0}" = 0 ] || exit "$STUB_GH_KEY_DELETE_RC"
        rm -f "$STUB_DIR/alias.git"
        exit 0 ;;
    "api repos/"*)
        # The request's close reason, read through the REST API once it closes:
        # completed when the registrar approved (the key is on the app
        # repository), not_planned when it refused. STUB_REGISTRAR_REASON
        # overrides it; STUB_REGISTRAR_REASON=error fails as gh does on an HTTP
        # error, with the error's JSON body on stdout.
        if [ "$*" != "api repos/$(cat "$STUB_DIR/issue_repo" 2>/dev/null)/issues/42 --jq .state_reason" ]; then
            echo "stub gh: unexpected arguments: $*" >&2; exit 1
        fi
        r="${STUB_REGISTRAR_REASON:-}"
        if [ -z "$r" ]; then
            case "${STUB_REGISTRAR:-approve}" in approve) r=completed ;; refuse) r=not_planned ;; *) r=null ;; esac
        fi
        if [ "$r" = error ]; then
            echo '{"message":"API rate limit exceeded","documentation_url":"https://docs.github.com/rest"}'
            echo "gh: API rate limit exceeded (HTTP 403)" >&2; exit 1
        fi
        echo "$r"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$TEMPLATES/hostname" <<'EOF'
#!/usr/bin/env bash
# hostname stand-in: the name a test gives, so no run names the computer it runs on.
echo "${STUB_HOSTNAME:-testpi}"
EOF

# gh stand-in for .github/scripts/register_deploy_key.sh: gh api only. Each
# call is logged to api.log with the token it used (app, issues or other), and
# each field it sends to api_fields.log; a comment's text also goes to
# comment.txt. The answers come from STUB_PERMISSION (a permission, or error),
# the file keys (the app repository's deploy keys, one per line), STUB_POST
# (ok, inuse, race: in use because just added, or error), STUB_KEYS_RC and
# STUB_ISSUE_STATE.
cat > "$TEMPLATES/ghapi" <<'EOF'
#!/usr/bin/env bash
case "${GH_TOKEN:-}" in
    app-token) who=app ;;
    issues-token) who=issues ;;
    *) who=other ;;
esac
[ "${1:-}" = api ] || { echo "stub gh: only gh api" >&2; exit 2; }
shift
method=GET path="" fields=()
while [ $# -gt 0 ]; do
    case "$1" in
        -X) method="$2"; shift ;;
        -f|-F) fields+=("$2"); shift ;;
        --jq) shift ;;
        --paginate) ;;
        *) path="$1" ;;
    esac
    shift
done
echo "$who $method $path" >> "$STUB_DIR/api.log"
for f in ${fields[@]+"${fields[@]}"}; do
    echo "$method $path: $f" >> "$STUB_DIR/api_fields.log"
    case "$method $path $f" in
        "POST "*"/comments body="*) printf '%s\n' "${f#body=}" >> "$STUB_DIR/comment.txt" ;;
    esac
done
case "$method $path" in
    "GET repos/"*"/collaborators/"*"/permission")
        if [ "${STUB_PERMISSION:-read}" = error ]; then
            echo "gh: Bad credentials (HTTP 401)" >&2; exit 1
        fi
        echo "${STUB_PERMISSION:-read}" ;;
    "GET repos/"*"/keys?per_page=100")
        [ "${STUB_KEYS_RC:-0}" = 0 ] || { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
        if [ -f "$STUB_DIR/keys" ]; then cat "$STUB_DIR/keys"; fi ;;
    "POST repos/"*"/keys")
        key=""
        for f in ${fields[@]+"${fields[@]}"}; do
            case "$f" in key=*) key="${f#key=}" ;; esac
        done
        case "${STUB_POST:-ok}" in
            ok) echo "$key" >> "$STUB_DIR/keys"; echo '{"id": 1}' ;;
            race|inuse)
                if [ "${STUB_POST:-}" = race ]; then echo "$key" >> "$STUB_DIR/keys"; fi
                echo '{"message":"Validation Failed","errors":[{"resource":"PublicKey","code":"custom","field":"key","message":"key is already in use"}],"status":"422"}'
                echo "gh: Validation Failed (HTTP 422)" >&2; exit 1 ;;
            *) echo "gh: Server Error (HTTP 500)" >&2; exit 1 ;;
        esac ;;
    "GET repos/"*"/issues/"*) echo "${STUB_ISSUE_STATE:-open}" ;;
    "PUT repos/"*"/lock") [ "${STUB_LOCK_RC:-0}" = 0 ] || { echo "gh: Forbidden (HTTP 403)" >&2; exit 1; } ;;
esac
exit 0
EOF

cat > "$TEMPLATES/sudo" <<'EOF'
#!/usr/bin/env bash
# sudo stand-in: no root, and an environment as bare as sudo's env_reset: the
# command line's VAR=value assignments plus what the stand-ins need.
assigns=()
while [ $# -gt 0 ]; do
    case "$1" in
        -*) shift ;;
        *=*) assigns+=("$1"); shift ;;
        *) break ;;
    esac
done
echo "sudo $*" >> "$STUB_DIR/events.log"
last="${!#}"
if [ "${STUB_SUDO_REFUSE_ALL:-0}" = 1 ]; then
    # Three wrong passwords, a user sudo does not allow, or no terminal to ask on.
    echo "stub sudo: a password is required" >&2; exit 1
fi
if [ "${STUB_CP_PARTIAL:-0}" = 1 ] && [ "$1" = cp ]; then
    # A full boot partition: the copy of the line starts, then fails part way.
    case "$last" in *.before-morebees-nvme*) head -c 10 "$3" > "$last"; echo "stub sudo: cp: no space left" >&2; exit 1 ;; esac
fi
if [ -n "${STUB_SUDO_FAIL:-}" ] && [ "$1" = "$STUB_SUDO_FAIL" ]; then
    echo "stub sudo: $1 failed" >&2; exit 1
fi
if [ -n "${STUB_SUDO_INTERRUPT:-}" ] && [ "$1" = "$STUB_SUDO_INTERRUPT" ]; then
    # A Ctrl+C while this command runs: the bootstrap gets SIGINT, the command never ran.
    kill -INT "$PPID"; exit 1
fi
if [ -n "${STUB_EDIT_BOOT_ON:-}" ] && [ "$1" = "$STUB_EDIT_BOOT_ON" ]; then
    # Someone else edits the boot line while the bootstrap works on it.
    printf ' edited' >> "$STUB_DIR/boot/firmware/cmdline.txt"
fi
# STUB_SUDO_PRETEND: these commands report success and do nothing (tee reads
# its input first), so a run gets past them without touching the host.
case " ${STUB_SUDO_PRETEND:-} " in *" $1 "*)
    if [ "$1" = tee ]; then cat >/dev/null || true; fi
    exit 0 ;;
esac
case "$1" in apt-get|install|tee|chmod) echo "stub sudo refuses: $*" >&2; exit 1 ;; esac
if [ "$1" = rm ]; then
    # Root could remove what the operator cannot: give the operator the rights.
    for a in "$@"; do
        case "$a" in /*) [ ! -e "$a" ] || chmod -R u+w "$a" 2>/dev/null ;; esac
    done
fi
keep=("PATH=$PATH" "HOME=$HOME" "STUB_DIR=$STUB_DIR")
for v in $(env | sed -n 's/^\(STUB_[A-Z0-9_]*\)=.*/\1/p'); do keep+=("$v=${!v}"); done
# STUB_CORRUPT: a file that does not read back as written. staged: the new
# line's copy in the boot folder; backup: the copy of the old line; moved: the
# boot line after the move; restore: that, and the copy back fails too;
# putback: that, and the copy back succeeds but does not read back either.
post=""
case "${STUB_CORRUPT:-}:$1" in
    staged:cp) case "$last" in *cmdline.txt.morebees-new.*) post=corrupt ;; esac ;;
    backup:cp) case "$last" in *.before-morebees-nvme*) post=corrupt ;; esac ;;
    moved:mv|restore:mv|putback:mv) post=corrupt ;;
    restore:cp) case "$last" in */cmdline.txt) echo "stub sudo: cp failed" >&2; exit 1 ;; esac ;;
    putback:cp) case "$last" in */cmdline.txt) post=corrupt ;; esac ;;
esac
# STUB_SUDO_INTERRUPT_AFTER: the command runs, then a Ctrl+C reaches the bootstrap.
if [ -n "${STUB_SUDO_INTERRUPT_AFTER:-}" ] && [ "$1" = "$STUB_SUDO_INTERRUPT_AFTER" ]; then
    post="$post interrupt"
fi
# STUB_SUDO_FAIL_AFTER: the command runs, and sudo still reports a failure.
if [ -n "${STUB_SUDO_FAIL_AFTER:-}" ] && [ "$1" = "$STUB_SUDO_FAIL_AFTER" ]; then
    post="$post fail"
fi
# STUB_SUDO_KILL_AFTER: the command runs, then the bootstrap is killed at once
# (SIGKILL): no trap runs. Unlike a power cut, what it wrote stays in the page
# cache, so this shows the order of its writes, not that they reached a disk.
if [ -n "${STUB_SUDO_KILL_AFTER:-}" ] && [ "$1" = "$STUB_SUDO_KILL_AFTER" ]; then
    post="$post kill"
fi
if [ -z "$post" ]; then exec env -i "${keep[@]}" "${assigns[@]}" "$@"; fi
rc=0
env -i "${keep[@]}" "${assigns[@]}" "$@" || rc=$?
case " $post " in *" corrupt "*) printf 'x' >> "$last" ;; esac
case " $post " in *" interrupt "*) kill -INT "$PPID" ;; esac
case " $post " in *" kill "*) kill -KILL "$PPID" ;; esac
case " $post " in *" fail "*) rc=1 ;; esac
exit "$rc"
EOF

# sha256sum stand-in with GNU's -c --quiet, which macOS's lacks: a file's sum,
# or -c with "<sum>  <file>" lines on standard input, as the undo command runs.
cat > "$TEMPLATES/sha256sum" <<'EOF'
#!/usr/bin/env bash
# As GNU's: FAILED lines on standard output; status 1 for a mismatch, a missing
# file, or no well-formed line at all.
hash_of() {
    [ -f "$1" ] || return 1
    if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"; else /usr/bin/sha256sum "$1"; fi | cut -d' ' -f1
}
if [ "${1:-}" = -c ]; then
    rc=0 lines=0
    while read -r sum file; do
        case "$sum" in *[!0-9a-f]* | "") continue ;; esac
        [ "${#sum}" = 64 ] && [ -n "$file" ] || continue
        lines=$((lines + 1))
        if [ "$(hash_of "$file" 2>/dev/null)" != "$sum" ]; then echo "$file: FAILED"; rc=1; fi
    done
    if [ "$lines" = 0 ]; then echo "sha256sum: -: no properly formatted checksum lines found" >&2; exit 1; fi
    exit "$rc"
fi
rc=0
for f in "$@"; do
    if s="$(hash_of "$f")"; then printf '%s  %s\n' "$s" "$f"; else echo "sha256sum: $f: No such file or directory" >&2; rc=1; fi
done
exit "$rc"
EOF

# lsblk stand-in: the device stack under the root, from $STUB_DIR/lsblk.txt.
cat > "$TEMPLATES/lsblk" <<'EOF'
#!/usr/bin/env bash
echo "lsblk $*" >> "$STUB_DIR/events.log"
[ -f "$STUB_DIR/lsblk.txt" ] || exit 1
cat "$STUB_DIR/lsblk.txt"
EOF

cat > "$TEMPLATES/ps" <<'EOF'
#!/usr/bin/env bash
if [ -f "$STUB_DIR/ps.txt" ]; then cat "$STUB_DIR/ps.txt"; fi
exit 0
EOF

cat > "$TEMPLATES/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/events.log"
case "$*" in
    *is-active*rigcam*) [ -f "$STUB_DIR/rigcam_active" ] ;;
    *) exit 0 ;;
esac
EOF

# The NVMe check's system reads: the root filesystem's device, this boot's
# kernel log (the journal, then the kernel's buffer), and sync.
cat > "$TEMPLATES/findmnt" <<'EOF'
#!/usr/bin/env bash
echo "findmnt $*" >> "$STUB_DIR/events.log"
[ -f "$STUB_DIR/root_source" ] || exit 1
cat "$STUB_DIR/root_source"
EOF

cat > "$TEMPLATES/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "journalctl $*" >> "$STUB_DIR/events.log"
if [ -f "$STUB_DIR/journal.log" ]; then cat "$STUB_DIR/journal.log"; fi
exit 0
EOF

cat > "$TEMPLATES/dmesg" <<'EOF'
#!/usr/bin/env bash
echo "dmesg $*" >> "$STUB_DIR/events.log"
[ -f "$STUB_DIR/dmesg.log" ] || exit 1
cat "$STUB_DIR/dmesg.log"
EOF

cat > "$TEMPLATES/sync" <<'EOF'
#!/usr/bin/env bash
echo "sync $*" >> "$STUB_DIR/events.log"
EOF

cat > "$TEMPLATES/id" <<'EOF'
#!/usr/bin/env bash
# Never root in a test, whoever runs the suite.
case "${1:-}" in
    -u) echo 1000 ;;
    -un) echo tester ;;
    *) exec /usr/bin/id "$@" ;;
esac
EOF

cat > "$TEMPLATES/gitwrap" <<'EOF'
#!/usr/bin/env bash
# STUB_FETCH_FAILS=1: a fetch fails, as when the network drops during a checkout's sync.
if [ "${STUB_FETCH_FAILS:-0}" = 1 ]; then
    case " $* " in
        *" fetch "*)
            echo "fatal: unable to access 'https://github.com/JConeLab/RenAndStimPi.git/': Could not resolve host: github.com" >&2
            exit 128 ;;
    esac
fi
# STUB_SET_URL_FAILS=1: switching ~/rso/current's origin fails, as for a release
# folder this account cannot write to.
if [ "${STUB_SET_URL_FAILS:-0}" = 1 ]; then
    case " $* " in
        *"/rso/current remote set-url origin "*)
            # What git prints when it cannot write .git/config (git 2.39).
            echo "error: could not lock config file .git/config: Permission denied" >&2
            echo "fatal: could not set 'remote.origin.url' to '$6'" >&2
            exit 128 ;;
    esac
fi
exec "$STUB_REAL_GIT" "$@"
EOF

# Fully stubbed git, for the scenarios that end before any clone.
cat > "$TEMPLATES/gitstub" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
    *"refs/tags/v0.4.7"*) exit 0 ;;              # the v-prefixed tag exists
    *"refs/tags/0.4.7"*)  exit 2 ;;              # the bare pin does not
    *"clone"*) touch "$STUB_DIR/clone_attempted"; exit 1 ;;
    *"ls-remote"*)
        if [ "${STUB_GIT_NO_ACCESS:-0}" = 1 ]; then exit 128; fi
        echo "deadbeef	HEAD"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

# The venv's python, as the recorder's status tool (ctl status --json).
cat > "$TEMPLATES/python" <<'EOF'
#!/usr/bin/env bash
echo "python $*" >> "$STUB_DIR/events.log"
case "${STUB_RIGCAM:-idle}" in
    open) echo '{"camera_running": true, "session_active": true}' ;;
    idle) echo '{"camera_running": true, "session_active": false}' ;;
    hang) exec sleep 30 ;;
    *) echo "could not reach the rigcam service"; exit 1 ;;
esac
EOF

# Stand-in for installers/standalone/install_standalone.sh at a release.
cat > "$TEMPLATES/installer" <<'EOF'
#!/usr/bin/env bash
# stand-in for the MoreBees standalone installer, release @TAG@
if [ "${1:-}" = "--help" ]; then
    if [ -n "@HELP@" ]; then cat "@HELP@"; exit 0; fi
    echo "Flags:"
    echo "  --only <k[,k...]>    run only these phases"
    if [ "@CAN@" = yes ] || [ "@CAN@" = full ]; then
        echo "  --reinstall keep|delete   what to do with the data on an installed Pi"
    fi
    if [ "@CAN@" = full ]; then
        echo "  --inventory          print what is installed and what a reinstall would do"
    fi
    exit 0
fi
if [ "@CAN@" != full ]; then
    for a in "$@"; do
        if [ "$a" = --inventory ]; then echo "Unknown option: --inventory" >&2; exit 1; fi
    done
fi
{
    echo "installer=$0"
    echo "release=@TAG@"
    echo "RSO_GIT_REF=${RSO_GIT_REF-<unset>}"
    echo "RSO_INSTALL_DIR=${RSO_INSTALL_DIR-<unset>}"
    echo "RSO_KEEP_BUILD_CLONE=${RSO_KEEP_BUILD_CLONE-<unset>}"
    echo "MB_REINSTALL_SOURCE=${MB_REINSTALL_SOURCE-<unset>}"
    echo "PYTHONDONTWRITEBYTECODE=${PYTHONDONTWRITEBYTECODE-<unset>}"
    for a in "$@"; do echo "arg=$a"; done
} > "$STUB_DIR/installer_call.txt"
echo "installer ran" >> "$STUB_DIR/events.log"
echo "INSTALLER-OUTPUT-MARKER"
if [ "${STUB_ROOT_FILES:-0}" = 1 ]; then
    # What root leaves in the tree it ran from: a folder the operator cannot empty.
    tree="$(cd "$(dirname "$0")/../.." && pwd)"
    mkdir -p "$tree/__pycache__" && : > "$tree/__pycache__/m.pyc" && chmod 555 "$tree/__pycache__"
fi
if [ "${STUB_CUT_OUTPUT:-0}" = 1 ]; then
    # The terminal goes away: end the reader of the bootstrap's output pipe and
    # wait until a write fails (SIGPIPE is ignored, so it fails with EPIPE, as a
    # write to a hung-up terminal fails with EIO).
    kill "$(cat "$STUB_DIR/reader.pid")" 2>/dev/null
    n=0
    while [ "$n" -lt 200 ]; do
        if ! echo probe 2>/dev/null; then echo "output cut" >> "$STUB_DIR/events.log"; break; fi
        sleep 0.05; n=$((n + 1))
    done
fi
if [ "${STUB_MAKE_LAYOUT:-0}" = 1 ]; then
    # What phase 70 leaves behind: ~/rso/current with the checkout's origin and
    # scripts, as its copy of the checkout has them. STUB_LAYOUT_ORIGIN gives it
    # another origin, as a Terminal PC's wizard does when it re-clones over HTTPS.
    rel="$HOME/rso/releases/@TAG@"
    mkdir -p "$rel/scripts"
    cp "$RSO_INSTALL_DIR/scripts/setup_terminal_deploy_key.sh" "$rel/scripts/"
    git -C "$rel" init -q
    git -C "$rel" remote add origin \
        "${STUB_LAYOUT_ORIGIN:-$(git -C "$RSO_INSTALL_DIR" config --get remote.origin.url)}"
    ln -sfn "$rel" "$HOME/rso/current"
fi
# STUB_WRITE_ROLE=1: phase 70's cutover ran too, which writes the role file last.
if [ "${STUB_WRITE_ROLE:-0}" = 1 ]; then echo standalone > "$STUB_DIR/etc/rso/role"; fi
# STUB_WRITE_JOURNAL=1: a release that can reinstall, stopped part way through a reinstall.
if [ "${STUB_WRITE_JOURNAL:-0}" = 1 ]; then
    mkdir -p "$STUB_DIR/var/lib/morebees"
    printf '{"schema": 2, "run": "20261211T120000Z-7", "mode": "keep", "O": "v0.4.9", "T": "@TAG@"}\n' \
        > "$STUB_DIR/var/lib/morebees/reinstall-run.json"
fi
exit "${STUB_INSTALLER_RC:-0}"
EOF

cat > "$TEMPLATES/wizard" <<'EOF'
#!/usr/bin/env bash
# stand-in for rso_core/tools/rso_deploy_wizard.sh, release @TAG@
{
    echo "wizard=$0"
    echo "RSO_KEEP_BUILD_CLONE=${RSO_KEEP_BUILD_CLONE-<unset>}"
    for a in "$@"; do echo "arg=$a"; done
} > "$STUB_DIR/installer_call.txt"
echo "wizard ran" >> "$STUB_DIR/events.log"
if [ "${STUB_MAKE_LAYOUT:-0}" = 1 ] && ! { [ -L "$HOME/rso/current" ] && [ -d "$HOME/rso/current/" ]; }; then
    # What the wizard's layout step leaves behind (scripts/setup_rso_layout.sh),
    # which does nothing when ~/rso/current already resolves to a folder:
    # ~/rso/current pointing at a new release folder with the checkout's origin,
    # or STUB_LAYOUT_ORIGIN, as when the wizard re-cloned the checkout over HTTPS.
    src="$(cd "$(dirname "$0")/../.." && pwd)"
    rel="$HOME/rso/releases/@TAG@"
    mkdir -p "$rel/scripts"
    cp "$src/scripts/setup_terminal_deploy_key.sh" "$rel/scripts/"
    git -C "$rel" init -q
    git -C "$rel" remote add origin \
        "${STUB_LAYOUT_ORIGIN:-$(git -C "$src" config --get remote.origin.url)}"
    ln -sfn "$rel" "$HOME/rso/current"
fi
if [ "${STUB_WIZARD_REMOVES_CHECKOUT:-0}" = 1 ]; then
    # As a re-clone that removed the checkout and then failed
    # (rso_terminal_installer/modules/30-project_management.sh).
    rm -rf "$(cd "$(dirname "$0")/../.." && pwd)"
fi
exit "${STUB_INSTALLER_RC:-0}"
EOF

# Stand-in for scripts/setup_terminal_deploy_key.sh: it switches the checkout's
# origin to the alias, then verifies through it, which works once alias.git exists.
cat > "$TEMPLATES/deploykey" <<'EOF'
#!/usr/bin/env bash
REPO="$HOME/projects/RenAndStimPi"
while [ $# -gt 0 ]; do
    case "$1" in --repo) REPO="$2"; shift ;; esac
    shift
done
echo "deploy-key setup --repo $REPO" >> "$STUB_DIR/events.log"
mkdir -p "$HOME/.ssh"
if [ ! -f "$HOME/.ssh/rso_deploy_ed25519" ]; then
    : > "$HOME/.ssh/rso_deploy_ed25519"
    echo "ssh-ed25519 AAAA stand-in" > "$HOME/.ssh/rso_deploy_ed25519.pub"
fi
if [ -d "$REPO/.git" ]; then git -C "$REPO" remote set-url origin "git@github-rso:JConeLab/RenAndStimPi.git"; fi
# STUB_KEY_VERIFY_FAILS=1: the check never passes, as on a network that blocks ssh.
[ "${STUB_KEY_VERIFY_FAILS:-0}" = 0 ] || exit 1
GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "git@github-rso:JConeLab/RenAndStimPi.git" HEAD >/dev/null 2>&1
EOF

# The same script from v0.5.1 on, which also takes --verify-first and --key-only:
# --verify-first checks the key first, and switches origin only once the key
# answers; --key-only makes the key and changes nothing else. Each call logs its
# mode, and how many lines ~/.ssh/known_hosts had then. STUB_KEY_ONLY_FAILS=1: the
# key cannot be made (--key-only fails before it writes anything). A failed
# --verify-first ends, as the real script does, with its own "then run again"
# line; STUB_KEY_HOSTKEY_FAILS=1 fails it on GitHub's host key, and
# STUB_KEY_VF_FAILS_FIRST=<n> fails its first n calls, as while GitHub takes a new
# key in.
cat > "$TEMPLATES/deploykey_vf" <<'EOF'
#!/usr/bin/env bash
REPO="$HOME/projects/RenAndStimPi"; MODE=""
while [ $# -gt 0 ]; do
    case "$1" in --repo) REPO="$2"; shift ;; --verify-first|--key-only) MODE=" $1" ;; esac
    shift
done
echo "deploy-key setup --repo $REPO$MODE" >> "$STUB_DIR/events.log"
n=0; [ ! -f "$HOME/.ssh/known_hosts" ] || n="$(wc -l < "$HOME/.ssh/known_hosts" | tr -d ' ')"
echo "deploy-key known_hosts $n" >> "$STUB_DIR/events.log"
if [ "$MODE" = " --key-only" ] && [ "${STUB_KEY_ONLY_FAILS:-0}" = 1 ]; then
    echo "[deploy-key] ssh-keygen not found -- install openssh-client"; exit 1
fi
mkdir -p "$HOME/.ssh"
if [ ! -f "$HOME/.ssh/rso_deploy_ed25519" ]; then
    : > "$HOME/.ssh/rso_deploy_ed25519"
    echo "ssh-ed25519 AAAA stand-in" > "$HOME/.ssh/rso_deploy_ed25519.pub"
fi
[ "$MODE" != " --key-only" ] || exit 0
answers() {
    [ "${STUB_KEY_VERIFY_FAILS:-0}" = 0 ] || return 1
    GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "git@github-rso:JConeLab/RenAndStimPi.git" HEAD >/dev/null 2>&1
}
if [ "$MODE" = " --verify-first" ]; then
    vf=$(( $(cat "$STUB_DIR/vf_calls" 2>/dev/null || echo 0) + 1 ))
    echo "$vf" > "$STUB_DIR/vf_calls"
    if [ "${STUB_KEY_HOSTKEY_FAILS:-0}" = 1 ]; then
        echo "[deploy-key] the check failed: Host key verification failed."
    elif [ "$vf" -gt "${STUB_KEY_VF_FAILS_FIRST:-0}" ] && answers; then
        # The real script runs under set -Eeuo pipefail: a failed set-url stops it.
        if [ -d "$REPO/.git" ]; then git -C "$REPO" remote set-url origin "git@github-rso:JConeLab/RenAndStimPi.git" || exit 1; fi
        exit 0
    fi
    # STUB_KEY_REFUSED_LINES=1: the real script's lines for a key GitHub
    # refuses: the refusal, the steps for an admin to add it, and the key.
    if [ "${STUB_KEY_REFUSED_LINES:-0}" = 1 ]; then
        echo "[deploy-key] GitHub refused the key: it is not registered on JConeLab/RenAndStimPi yet, or it was only just added."
    fi
    echo "[deploy-key] origin left as it was"
    if [ "${STUB_KEY_REFUSED_LINES:-0}" = 1 ]; then
        echo "[deploy-key] A repository admin adds this public key as a read-only deploy key:"
        echo "[deploy-key]   https://github.com/JConeLab/RenAndStimPi/settings/keys -> Add deploy key, 'Allow write access' unchecked"
        cat "$HOME/.ssh/rso_deploy_ed25519.pub"
    fi
    echo "[deploy-key] then run again: bash $0 --repo $REPO --verify-first"
    exit 1
fi
if [ -d "$REPO/.git" ]; then git -C "$REPO" remote set-url origin "git@github-rso:JConeLab/RenAndStimPi.git"; fi
answers
EOF

# --- Sandboxes ------------------------------------------------------------------

new_sandbox() {  # new_sandbox <real|stub>: a fresh HOME and stub bin; sets CUR_SB
    CUR_SB="$(mktemp -d)"
    mkdir -p "$CUR_SB/home" "$CUR_SB/bin" "$CUR_SB/etc/rso" "$CUR_SB/usr/local/bin" "$CUR_SB/tmp"
    : > "$CUR_SB/stdin.txt"
    : > "$CUR_SB/events.log"
    local f
    for f in gh sudo ps systemctl id findmnt lsblk journalctl dmesg sync sha256sum hostname; do cp "$TEMPLATES/$f" "$CUR_SB/bin/$f"; done
    if [ "$1" = real ]; then
        cp "$TEMPLATES/gitwrap" "$CUR_SB/bin/git"
        cat > "$CUR_SB/home/.gitconfig" <<EOF
[init]
	defaultBranch = main
[advice]
	detachedHead = false
[url "$CUR_SB/https.git"]
	insteadOf = https://github.com/JConeLab/RenAndStimPi.git
[url "$CUR_SB/alias.git"]
	insteadOf = git@github-rso:JConeLab/RenAndStimPi.git
EOF
    else
        cp "$TEMPLATES/gitstub" "$CUR_SB/bin/git"
    fi
    chmod +x "$CUR_SB"/bin/*
}

# The real --help output of two released installers, for the capability check
# (_installer_can_reinstall). Made from the app repository's tags with:
#   git archive <tag> installers/standalone rso_terminal_installer/lib | tar -x -C <dir>
#   bash <dir>/installers/standalone/install_standalone.sh --help
# v0.4.9 is 737737d2, v0.5.0-rc.2 is 15c6bc81.
HELP_V049="$HERE/tests/fixtures/install_standalone_help_v0.4.9.txt"
HELP_RC2="$HERE/tests/fixtures/install_standalone_help_v0.5.0-rc.2.txt"

add_release() {  # add_release <tag> <its installer can reinstall: yes, full (with --inventory) or no> [<--help text file>]
    local tag="$1" can="$2" help="${3:-}" src="$CUR_SB/src"
    [ -d "$src/.git" ] || sgit init -q "$src"
    mkdir -p "$src/installers/standalone" "$src/rso_core/tools" "$src/scripts"
    sed -e "s/@TAG@/$tag/g" -e "s/@CAN@/$can/g" -e "s|@HELP@|$help|g" "$TEMPLATES/installer" \
        > "$src/installers/standalone/install_standalone.sh"
    sed -e "s/@TAG@/$tag/g" "$TEMPLATES/wizard" > "$src/rso_core/tools/rso_deploy_wizard.sh"
    case "$tag" in   # the key script takes --verify-first from v0.5.1 on
        v0.4.*|v0.5.0*) cp "$TEMPLATES/deploykey" "$src/scripts/setup_terminal_deploy_key.sh" ;;
        *) cp "$TEMPLATES/deploykey_vf" "$src/scripts/setup_terminal_deploy_key.sh" ;;
    esac
    echo "$tag" > "$src/VERSION"
    sgit -C "$src" add -A
    sgit -C "$src" commit -q -m "release $tag"
    sgit -C "$src" tag -a -m "$tag" "$tag"
    if [ -d "$CUR_SB/remote.git" ]; then
        sgit -C "$src" push -q "$CUR_SB/remote.git" main "refs/tags/$tag"
    fi
}

fresh_sandbox() {  # a new Pi; the app repository has releases up to v0.4.9
    new_sandbox real
    add_release v0.4.8 no
    add_release v0.4.9 no
    sgit clone -q --bare "$CUR_SB/src" "$CUR_SB/remote.git"
}

write_gui_wrapper() {  # write_gui_wrapper <install folder>: phase 55's renandstimpi-gui
    {
        echo '#!/bin/bash'
        echo '# MoreBees GUI (written by installers/standalone/modules/55-cli.sh).'
        echo 'if [ -x /usr/local/bin/rso-standalone-gui ]; then'
        echo '    exec /usr/local/bin/rso-standalone-gui "$@"'
        echo 'fi'
        echo "source \"$1/venv/bin/activate\""
        echo "cd \"$1\" || exit 1"
        echo "export PYTHONPATH=\"$1\""
        echo 'exec python -m renandstimpi.gui_launcher.app "$@"'
    } > "$CUR_SB/usr/local/bin/renandstimpi-gui"
}

unfinished_sandbox() {  # a Pi whose first install stopped after phase 55, before phase 70
    local h
    fresh_sandbox
    h="$CUR_SB/home"
    mkdir -p "$h/projects"
    sgit clone -q "$CUR_SB/remote.git" "$h/projects/RenAndStimPi"
    sgit -C "$h/projects/RenAndStimPi" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
    sgit -C "$h/projects/RenAndStimPi" checkout -q --detach v0.4.9
    write_gui_wrapper "$h/projects/RenAndStimPi"
}

installed_sandbox() {  # installed_sandbox <tag> <its installer can reinstall: yes, full (with --inventory) or no> [<--help text file>]
    # A Pi installed at <tag> by the bootstrap: ~/rso/current and the install
    # folder ~/projects/RenAndStimPi, both fetching through the deploy key,
    # which works; the wrappers and the role file of phases 50, 55 and 70.
    local h
    new_sandbox real
    add_release v0.4.8 no
    add_release "$1" "$2" "${3:-}"
    sgit clone -q --bare "$CUR_SB/src" "$CUR_SB/remote.git"
    ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
    h="$CUR_SB/home"
    mkdir -p "$h/rso/releases" "$h/rso/shared/data" "$h/projects"
    sgit clone -q "git@github-rso:JConeLab/RenAndStimPi.git" "$h/rso/releases/$1"
    sgit -C "$h/rso/releases/$1" checkout -q --detach "$1"
    ln -s "$h/rso/releases/$1" "$h/rso/current"
    sgit clone -q "git@github-rso:JConeLab/RenAndStimPi.git" "$h/projects/RenAndStimPi"
    sgit -C "$h/projects/RenAndStimPi" checkout -q --detach "$1"
    write_gui_wrapper "$h/projects/RenAndStimPi"
    printf '#!/bin/bash\nexec "$HOME/rso/current/scripts/runtime/launch.sh" "$@"\n' \
        > "$CUR_SB/usr/local/bin/rso-standalone-gui"
    echo standalone > "$CUR_SB/etc/rso/role"
    mkdir -p "$h/rso/shared/venv/bin"
    cp "$TEMPLATES/python" "$h/rso/shared/venv/bin/python"
    chmod +x "$h/rso/shared/venv/bin/python"
}

# The seams for the NVMe check: a device-tree model, a boot folder, sysfs and
# /proc/cmdline that exist only when a test makes them, and a terminal that is a
# file of answers ($CUR_SB/tty) or, when there is no such file, none at all.
nvme_seams() {
    NVME_SEAMS=(MB_DT_MODEL="$CUR_SB/dt_model" MB_BOOT_DIR="$CUR_SB/boot/firmware"
                MB_SYSFS="$CUR_SB/sys" MB_PROC_CMDLINE="$CUR_SB/proc_cmdline" MB_TTY="$CUR_SB/tty"
                MB_BOOT_ID="$CUR_SB/boot_id")
}

run_bootstrap() {  # run_bootstrap [VAR=value ...] -- [bootstrap arguments ...]
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    if [ "${1:-}" = "--" ]; then shift; fi
    nvme_seams
    # TMPDIR in the sandbox: a run that is killed leaves its temporary files
    # there, never in the host's /tmp. The subshell's own stderr, where bash
    # reports a killed child, is dropped. A key request waits 2 s for the
    # registrar, not 5 min, unless a test says otherwise.
    ( cd "$CUR_SB/home" && env -i HOME="$CUR_SB/home" PATH="$CUR_SB/bin:/usr/bin:/bin" \
          STUB_DIR="$CUR_SB" STUB_REAL_GIT="$REAL_GIT" TERM=dumb GIT_CONFIG_NOSYSTEM=1 \
          GIT_SSH_COMMAND=false MB_BIN_DIR="$CUR_SB/usr/local/bin" TMPDIR="$CUR_SB/tmp" \
          MB_ROLE_FILE="$CUR_SB/etc/rso/role" MB_RIGCAM_ENV="$CUR_SB/etc/rso/rigcam.env" \
          MB_REINSTALL_JOURNAL="$CUR_SB/var/lib/morebees/reinstall-run.json" \
          MB_RUN_LOCK="$CUR_SB/run/lock/morebees-install.lock" \
          MB_REGISTRAR_WAIT=2 MB_REGISTRAR_POLL=0.2 \
          "${NVME_SEAMS[@]}" ${envs[@]+"${envs[@]}"} "$BASH" "$SCRIPT" "$@" \
          <"$CUR_SB/stdin.txt" >"$CUR_SB/out.txt" 2>&1 ) 2>/dev/null
    echo $? > "$CUR_SB/rc.txt"
}

run_bootstrap_cut() {  # run_bootstrap, with the output going away during the installer
    # stdout and stderr go to a pipe whose reader the installer stand-in ends
    # (STUB_CUT_OUTPUT=1), so every write after the installer fails.
    local envs=() reader
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    if [ "${1:-}" = "--" ]; then shift; fi
    mkfifo "$CUR_SB/out.fifo"
    cat "$CUR_SB/out.fifo" > "$CUR_SB/out.txt" &
    reader=$!
    echo "$reader" > "$CUR_SB/reader.pid"
    nvme_seams
    ( trap '' PIPE
      cd "$CUR_SB/home" && env -i HOME="$CUR_SB/home" PATH="$CUR_SB/bin:/usr/bin:/bin" \
          STUB_DIR="$CUR_SB" STUB_REAL_GIT="$REAL_GIT" TERM=dumb GIT_CONFIG_NOSYSTEM=1 \
          GIT_SSH_COMMAND=false MB_BIN_DIR="$CUR_SB/usr/local/bin" TMPDIR="$CUR_SB/tmp" \
          MB_ROLE_FILE="$CUR_SB/etc/rso/role" MB_RIGCAM_ENV="$CUR_SB/etc/rso/rigcam.env" \
          MB_REINSTALL_JOURNAL="$CUR_SB/var/lib/morebees/reinstall-run.json" \
          MB_RUN_LOCK="$CUR_SB/run/lock/morebees-install.lock" \
          MB_REGISTRAR_WAIT=2 MB_REGISTRAR_POLL=0.2 \
          "${NVME_SEAMS[@]}" STUB_CUT_OUTPUT=1 ${envs[@]+"${envs[@]}"} "$BASH" "$SCRIPT" "$@" \
          <"$CUR_SB/stdin.txt" >"$CUR_SB/out.fifo" 2>&1 )
    echo $? > "$CUR_SB/rc.txt"
    kill "$reader" 2>/dev/null
    wait "$reader" 2>/dev/null
}

snapshot() {  # snapshot <checkout>: HEAD, origin and working-tree state
    sgit -C "$1" rev-parse HEAD
    sgit -C "$1" config --get remote.origin.url
    sgit -C "$1" status --porcelain
}
no_build_left() {
    local d
    for d in "$CUR_SB"/home/.cache/morebees/build.*; do
        if [ -e "$d" ]; then return 1; fi
    done
    return 0
}
gh_helpers_gone() {
    ! sgit config --global --get-all credential.https://github.com.helper >/dev/null 2>&1 \
        && ! sgit config --global --get-all credential.https://gist.github.com.helper >/dev/null 2>&1
}
the_log() {
    local f
    for f in "$CUR_SB"/home/.local/state/morebees/bootstrap-*.log; do
        if [ -f "$f" ]; then echo "$f"; return 0; fi
    done
    return 1
}
mode_600() { [ -n "$1" ] && [ -n "$(find "$1" -prune -perm 600)" ]; }

# The key registrar's script, run as its workflow runs it: the issue (#7) and
# the two tokens in the environment, gh the api stand-in, and a real ed25519 key
# from ssh-keygen. The tokens are the words app-token and issues-token, so the
# stand-in can tell which one each call used.
REGISTRAR="$HERE/.github/scripts/register_deploy_key.sh"
reg_sandbox() {  # sets CUR_SB, KEY_PUB, KEY_BLOB and KEY_FP
    CUR_SB="$(mktemp -d)"
    mkdir -p "$CUR_SB/bin"
    : > "$CUR_SB/api.log"
    : > "$CUR_SB/api_fields.log"
    cp "$TEMPLATES/ghapi" "$CUR_SB/bin/gh"
    chmod +x "$CUR_SB/bin/gh"
    ssh-keygen -q -t ed25519 -N "" -C morebees-deploy -f "$CUR_SB/key" >/dev/null
    KEY_PUB="$(cat "$CUR_SB/key.pub")"
    KEY_BLOB="$(cut -d' ' -f2 "$CUR_SB/key.pub")"
    KEY_FP="$(ssh-keygen -l -E sha256 -f "$CUR_SB/key.pub" | cut -d' ' -f2)"
}
run_registrar() {  # run_registrar [VAR=value ...] -- [script arguments ...]
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    if [ "${1:-}" = "--" ]; then shift; fi
    ( cd "$CUR_SB" && env -i HOME="$CUR_SB" PATH="$CUR_SB/bin:/usr/bin:/bin" STUB_DIR="$CUR_SB" \
          TMPDIR="$CUR_SB" ISSUE_NUMBER=7 "ISSUE_TITLE=deploy key: lab-pi-07" "ISSUE_BODY=$KEY_PUB" \
          ISSUE_AUTHOR=alice ISSUES_REPO=JConeLab/morebees-installer ISSUES_TOKEN=issues-token \
          TARGET_REPO=JConeLab/MoReBeES APP_TOKEN=app-token REGISTRAR_DATE=2026-12-02 \
          ${envs[@]+"${envs[@]}"} "$BASH" "$REGISTRAR" "$@" >"$CUR_SB/out.txt" 2>&1 )
    echo $? > "$CUR_SB/rc.txt"
}
api_has()     { grep -qxF -- "$1" "$CUR_SB/api.log"; }
field_has()   { grep -qxF -- "$1" "$CUR_SB/api_fields.log"; }
comment_has() { grep -qF -- "$1" "$CUR_SB/comment.txt" 2>/dev/null; }
api_order()   {  # api_order <a> <b>: both calls were made, a first
    local a b
    a="$(grep -nxF -- "$1" "$CUR_SB/api.log" | head -n 1 | cut -d: -f1)"
    b="$(grep -nxF -- "$2" "$CUR_SB/api.log" | head -n 1 | cut -d: -f1)"
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
answered() {  # answered <completed|not_planned>: issue #7 commented, closed for that reason, then locked, with the workflow's token
    local p="repos/JConeLab/morebees-installer/issues/7"
    api_order "issues POST $p/comments" "issues PATCH $p" && api_order "issues PATCH $p" "issues PUT $p/lock" \
        && field_has "PATCH $p: state=closed" && field_has "PATCH $p: state_reason=$1"
}

if [ -z "$REAL_GIT" ]; then echo "git is required to run the tests"; exit 1; fi

# --- 1 to 3: the script as a file -----------------------------------------------

echo "1. syntax"
if bash -n "$SCRIPT"; then t_ok "bash -n clean"; else t_fail "bash -n"; fi

echo "2. curl|bash truncation armor (no top-level side effects)"
if [ "$(tail -1 "$SCRIPT")" = 'main "$@"; exit $?' ]; then
    t_ok "last line is the single entry point"
else
    t_fail "last line must be: main \"\$@\"; exit \$?"
fi
for n in 500 2000 8000; do
    sb="$(mktemp -d)"; mkdir -p "$sb/home"
    ( cd "$sb/home" && head -c "$n" "$SCRIPT" | env -i HOME="$sb/home" PATH=/usr/bin:/bin bash >/dev/null 2>&1 )
    if [ ! -e "$sb/home/projects" ] && [ ! -e "$sb/home/.local" ]; then
        t_ok "truncated at $n bytes: no side effects"
    else
        t_fail "truncated at $n bytes CREATED files in HOME"
    fi
    rm -rf "$sb"
done

echo "3. typo'd release pin dies early with the did-you-mean hint"
new_sandbox stub
touch "$CUR_SB/gh_session"
run_bootstrap RSO_GIT_REF=0.4.7 -- --standalone
check "nonzero exit" eval '! rc_is 0'
check "did-you-mean hint printed" out_has "did you mean v0.4.7"
check "died BEFORE any clone attempt" test ! -e "$CUR_SB/clone_attempted"
check "failure report names the failing step" eval 'out_has "step:  resolve-release" && out_has "failure report"'
done_sb

# --- 4 to 6: sign-in ------------------------------------------------------------

echo "4. the sign-in asks gh nothing interactive (no git question, no workflow scope)"
new_sandbox stub
run_bootstrap RSO_GIT_REF=0.4.7 -- --standalone
check "gh auth login reads stdin from /dev/null" test "$(cat "$CUR_SB/gh_login_stdin" 2>/dev/null)" = devnull
check "gh auth login runs with GH_PROMPT_DISABLED=1" test "$(cat "$CUR_SB/gh_prompt_disabled" 2>/dev/null)" = 1
check "operator told to open the URL on any device" out_has "Open the URL on any device"
done_sb

echo "5. the EXIT trap is armed before the sign-in"
new_sandbox stub
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GIT_NO_ACCESS=1 -- --standalone
check "git that cannot read the app repository while GitHub says the account can: the run says so" \
    eval 'out_has "could not read JConeLab/MoReBeES with git, although GitHub says this account can read it" && rc_is 1'
check "the session left behind is reported" out_has "your GitHub session is still signed in"
check "... with no doubt cast on what GitHub said: a run again reuses it, and how to remove it" \
    eval 'out_hasnt "This run could not confirm" && out_has "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com"'
check "the log path is printed" out_has "Bootstrap log:"
done_sb

echo "6. a failed sign-in is logged"
new_sandbox stub
run_bootstrap STUB_GH_LOGIN_RC=1 -- --standalone
check "exit 1 with a failure report" eval 'rc_is 1 && out_has "bootstrap failure report"'
check "the message names both causes, and which account to sign in with" \
    out_has "the GitHub sign-in did not finish, or GitHub could not be reached: run this again, and sign in with an account that can read JConeLab/MoReBeES."
check "the report names the bootstrap log" out_has "bootstrap log: $CUR_SB/home/.local/state/morebees/bootstrap-"
done_sb

# --- 7 to 10: a new Pi ----------------------------------------------------------

echo "7. standalone: the token leaves as soon as the deploy key verifies"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0" rc_is 0
check "signed out BEFORE the installer ran" before "gh auth logout" "installer ran"
check "the key registrar added the key, and it verified, first" before "gh issue create" "gh auth logout"
check "the admin's own sign-in added nothing" no_event "gh repo deploy-key"
check "gh's credential-helper lines removed from ~/.gitconfig" gh_helpers_gone
check "sign-out: the token stays valid on GitHub, and revoking gh's access there deletes keys" \
    eval 'out_has "The sign-in token stays valid on GitHub, unused, until GitHub revokes it after a year without use." && out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh" && out_hasnt "until you revoke it"'
check "sign-out says the computer updates with its own deploy key, which verified" \
    out_has "signed your GitHub account out of this computer (it updates with its own deploy key)."
check "installer got the release and the checkout" \
    eval 'call_has "RSO_GIT_REF=v0.4.9" && call_has "RSO_INSTALL_DIR=$CUR_SB/home/projects/RenAndStimPi"'
check "no --standalone forwarded" eval '! grep -q "^arg=--standalone$" "$CUR_SB/installer_call.txt"'
check "RSO_KEEP_BUILD_CLONE not passed when unset" call_has "RSO_KEEP_BUILD_CLONE=<unset>"
check "closing lines: installed, updates in the app" \
    eval 'out_has "MoreBees v0.4.9 is installed." && out_has "Future updates arrive inside the app."'
done_sb

echo "7b. a token from GH_TOKEN is not reported as signed out"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token -- --standalone
check "exit 0" rc_is 0
check "gh auth logout is not run against an environment token" no_event "gh auth logout"
check "says the token came from the environment" out_has "came from GH_TOKEN or GITHUB_TOKEN"
check "gh's credential-helper lines still removed" gh_helpers_gone
done_sb

echo "7c. RSO_KEEP_BUILD_CLONE reaches both installers through sudo's bare environment"
fresh_sandbox
run_bootstrap RSO_KEEP_BUILD_CLONE=1 -- --standalone
check "exit 0" rc_is 0
check "the standalone installer gets RSO_KEEP_BUILD_CLONE=1" call_has "RSO_KEEP_BUILD_CLONE=1"
done_sb
fresh_sandbox
run_bootstrap RSO_KEEP_BUILD_CLONE=1 -- --terminal
check "exit 0" rc_is 0
check "the wizard gets RSO_KEEP_BUILD_CLONE=1" call_has "RSO_KEEP_BUILD_CLONE=1"
done_sb

echo "8. terminal: the session stays until the wizard has finished"
fresh_sandbox
run_bootstrap -- --terminal
check "exit 0" rc_is 0
check "signed out AFTER the wizard ran" before "wizard ran" "gh auth logout"
check "gh's credential-helper lines removed" gh_helpers_gone
done_sb

echo "9. the closing line tells the truth"
fresh_sandbox
run_bootstrap -- --standalone
check "exit 0" rc_is 0
check "no update promise without ~/rso/current" out_hasnt "Future updates arrive inside the app."
check "says why" out_has "There is no release folder at ~/rso/current"
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "key not verified: the session does not stay (the Pi fetches through its key), no update promise" \
    eval 'out_has "so this run signs the session out." && out_hasnt "keeping your GitHub session" && out_hasnt "Future updates arrive inside the app."'
check "key not verified: signed out after the installer, not before" before "installer ran" "gh auth logout"
check "key not verified: no claim that it updates with its own deploy key" \
    eval 'out_has "signed your GitHub account out of this computer." && out_hasnt "(it updates with its own deploy key)"'
check "key not verified: the command to try again names the release, which outlives the checkout" \
    out_has "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current  # once the install has finished"
check "key not verified: that line, pasted whole, parses as shell (its note is a comment)" \
    pasted_parses "--repo ~/rso/current  # once the install has finished"
check "key not verified: no command names the checkout, which the install removes" \
    out_hasnt "projects/RenAndStimPi/scripts/setup_terminal_deploy_key.sh"
check "key not verified: the closing lines give the command" \
    out_has "Set the key up with: bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current"
done_sb

echo "10. the installer's exit status, said plainly and passed on"
for pair in "0|MoreBees v0.4.9 is installed." \
            "2|MoreBees v0.4.9 is installed with problems; see /var/log/renandstimpi_standalone_installer.log." \
            "3|Stopped before installing: see the installer's message above." \
            "4|The reinstall did not finish; the previous installation was put back." \
            "130|Interrupted. Run the same command again: it finishes or undoes what was started." \
            "5|the standalone installer stopped with status 5"; do
    code="${pair%%|*}"; text="${pair#*|}"
    fresh_sandbox
    run_bootstrap STUB_INSTALLER_RC="$code" -- --standalone
    if [ "$code" = 5 ]; then
        # 5 is the bootstrap's NVMe stop: an installer's own 5 must not look like it.
        check "installer exit 5: bootstrap exits 1, not the NVMe stop's 5" rc_is 1
    else
        check "installer exit $code: bootstrap exits $code" rc_is "$code"
    fi
    check "installer exit $code: says \"$text\"" out_has "$text"
    if [ "$code" = 5 ]; then
        check "installer exit 5: failure report" out_has "bootstrap failure report"
    else
        check "installer exit $code: no failure report" out_hasnt "bootstrap failure report"
    fi
    done_sb
done

echo "10b. terminal role: a status the wizard does not define gets the failure report"
fresh_sandbox
run_bootstrap STUB_INSTALLER_RC=2 -- --terminal
check "wizard exit 2: bootstrap exits 2" rc_is 2
check "wizard exit 2: failure report, not \"installed with problems\"" \
    eval 'out_has "the lab wizard stopped with status 2" && out_hasnt "installed with problems"'
done_sb

echo "11. the bootstrap's own log"
fresh_sandbox
run_bootstrap -- --standalone
log="$(the_log)"
check "log under ~/.local/state/morebees" test -n "$log"
check "log is mode 0600" mode_600 "$log"
check "log path printed at the end" eval 'tail -n 1 "$CUR_SB/out.txt" | grep -qF "Bootstrap log: $log"'
check "log has the installer's command and status" \
    eval 'grep -q "running: sudo RSO_GIT_REF=v0.4.9" "$log" && grep -q "installer exit status: 0" "$log"'
check "log is not a copy of the installer's output" eval '! grep -q INSTALLER-OUTPUT-MARKER "$log"'
done_sb
fresh_sandbox
run_bootstrap XDG_STATE_HOME="$CUR_SB/state" -- --standalone
check "XDG_STATE_HOME is honoured" eval 'ls "$CUR_SB"/state/morebees/bootstrap-*.log >/dev/null 2>&1'
done_sb

# --- 12 to 19: a Pi that already has MoreBees -------------------------------------

echo "12. --only on an installed Pi: the installed release's installer, no sign-in"
installed_sandbox v0.4.9 no
before_projects="$(snapshot "$CUR_SB/home/projects/RenAndStimPi")"
run_bootstrap -- --standalone --only 75
check "exit 0" rc_is 0
check "ran ~/rso/current's installer" call_has "installer=$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh"
check "with the installed tag" call_has "RSO_GIT_REF=v0.4.9"
check "with the install folder from the renandstimpi-gui wrapper" \
    call_has "RSO_INSTALL_DIR=$CUR_SB/home/projects/RenAndStimPi"
check "arguments forwarded without --standalone" \
    eval 'call_has "arg=--only" && call_has "arg=75" && ! call_has "arg=--standalone"'
check "no GitHub sign-in" no_event "gh auth login"
check "the checkout in ~/projects is untouched" test "$(snapshot "$CUR_SB/home/projects/RenAndStimPi")" = "$before_projects"
done_sb
installed_sandbox v0.4.9 no
rm -rf "$CUR_SB/home/projects"
run_bootstrap -- --standalone --only camera
check "no clone into ~/projects" test ! -e "$CUR_SB/home/projects"
check "the installer still ran" event "installer ran"
done_sb
installed_sandbox v0.4.9 no
rm "$CUR_SB/home/rso/current"
run_bootstrap -- --standalone --only 40
check "no ~/rso/current: the install folder's installer runs" \
    call_has "installer=$CUR_SB/home/projects/RenAndStimPi/installers/standalone/install_standalone.sh"
check "... with RSO_INSTALL_DIR set to it" call_has "RSO_INSTALL_DIR=$CUR_SB/home/projects/RenAndStimPi"
done_sb

echo "13. --only refuses while MoreBees is in use (phases 20, 70, 75, 90)"
installed_sandbox v0.4.9 no
echo "4321 $CUR_SB/home/rso/shared/venv/bin/python -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "a running window: exit 3" rc_is 3
check "says what is running" eval 'out_has "MoreBees is in use" && out_has "pid 4321"'
check "the installer did not run" no_event "installer ran"
done_sb
installed_sandbox v0.4.9 no
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "a phase that does not touch running code is not held back" event "installer ran"
done_sb
installed_sandbox v0.4.9 no
echo "77 /usr/bin/python3 -m renandstimpi.modules.camera.service --width 1280" > "$CUR_SB/ps.txt"
touch "$CUR_SB/rigcam_active"
run_bootstrap STUB_RIGCAM=idle -- --standalone --only camera
check "an idle recorder is not in use" event "installer ran"
done_sb
installed_sandbox v0.4.9 no
touch "$CUR_SB/rigcam_active"
run_bootstrap STUB_RIGCAM=open -- --standalone --only camera
check "a recorder with a session open: exit 3" eval 'rc_is 3 && out_has "has a session open"'
done_sb
installed_sandbox v0.4.9 no
touch "$CUR_SB/rigcam_active"
run_bootstrap STUB_RIGCAM=hang MB_RIGCAM_TIMEOUT=1 -- --standalone --only 90
check "a recorder that does not answer: exit 3" eval 'rc_is 3 && out_has "did not answer its status request within 1 s"'
done_sb

echo "14. a full run whose target installer cannot reinstall: guidance, nothing changed"
installed_sandbox v0.4.9 no
add_release v0.5.0-rc.2 no
before_projects="$(snapshot "$CUR_SB/home/projects/RenAndStimPi")"
before_current="$(snapshot "$CUR_SB/home/rso/current")"
run_bootstrap RSO_GIT_REF=v0.5.0-rc.2 -- --standalone
check "exit 3" rc_is 3
check "the guidance card" \
    eval 'out_has "MoreBees v0.4.9 is installed on this Pi." && out_has "never remove ~/rso" && out_has "Nothing was changed."'
check "... with no reinstall's journal, it offers --only for one part" out_has "To repair one part without reinstalling: --only <phase>."
check "lists the newest release tags" out_has "Newest release tags: v0.5.0-rc.2 v0.4.9 v0.4.8"
check "the temporary copy is removed" no_build_left
check "the checkout in ~/projects keeps its HEAD and origin" test "$(snapshot "$CUR_SB/home/projects/RenAndStimPi")" = "$before_projects"
check "the release in ~/rso/current is unchanged" test "$(snapshot "$CUR_SB/home/rso/current")" = "$before_current"
check "no installer ran and no sign-in" eval 'no_event "installer ran" && no_event "gh auth login"'
done_sb
installed_sandbox v0.4.9 no
run_bootstrap -- --standalone
check "no newer release: the same card, exit 3" eval 'rc_is 3 && out_has "Reinstalling it needs a release"'
done_sb

echo "15. a full run whose target installer can reinstall: the hand-off"
installed_sandbox v0.4.9 no
add_release v0.5.0-rc.3 yes
add_release v0.5.0 yes
before_projects="$(snapshot "$CUR_SB/home/projects/RenAndStimPi")"
run_bootstrap -- --standalone --reinstall keep --non-interactive --verbose
check "exit 0" rc_is 0
check "the newest stable release newer than the installed one" call_has "RSO_GIT_REF=v0.5.0"
check "MB_REINSTALL_SOURCE=bootstrap" call_has "MB_REINSTALL_SOURCE=bootstrap"
check "no RSO_INSTALL_DIR" call_has "RSO_INSTALL_DIR=<unset>"
check "the installer runs from the temporary copy" \
    eval 'grep -q "^installer=$CUR_SB/home/.cache/morebees/build\." "$CUR_SB/installer_call.txt"'
check "the operator's arguments, verbatim, without --standalone" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--reinstall arg=keep arg=--non-interactive arg=--verbose "
check "the temporary copy is removed afterwards" no_build_left
check "the checkout in ~/projects is untouched" test "$(snapshot "$CUR_SB/home/projects/RenAndStimPi")" = "$before_projects"
check "no GitHub sign-in (the deploy key fetched the release)" no_event "gh auth login"
done_sb
installed_sandbox v0.5.0-rc.3 yes
run_bootstrap -- --standalone
check "the installed release's installer can reinstall: it is the target" call_has "RSO_GIT_REF=v0.5.0-rc.3"
done_sb

echo "16. a full run when the Pi's deploy key no longer reaches GitHub"
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.0 -- --standalone
check "exit 0" rc_is 0
check "signed in with the device code" event "gh auth login"
check "the deploy key provisioned against the temporary copy only" \
    eval 'grep -q "deploy-key setup --repo $CUR_SB/home/.cache/morebees/build\." "$CUR_SB/events.log"'
check "signed out before the installer ran" before "gh auth logout" "installer ran"
check "the target installer ran" call_has "RSO_GIT_REF=v0.5.0"
done_sb

echo "16b. a refused reinstall after this run's own sign-in takes the token away"
installed_sandbox v0.4.9 no
add_release v0.5.0-rc.2 no
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.0-rc.2 -- --standalone
check "exit 3 with the guidance card" eval 'rc_is 3 && out_has "Reinstalling it needs a release"'
check "signed in, then out again" before "gh auth login" "gh auth logout"
check "the deploy key was not provisioned for a refused run" no_event "deploy-key setup"
check "the tags could not be listed through the deploy key: said so" out_has "could not be listed"
done_sb

echo "17. a full run refuses targets that are not newer release tags"
installed_sandbox v0.5.0 yes
run_bootstrap RSO_GIT_REF=v0.4.8 -- --standalone
check "an older tag: exit 3" eval 'rc_is 3 && out_has "older than the installed v0.5.0"'
check "an older tag: nothing ran" no_event "installer ran"
done_sb
installed_sandbox v0.5.0 yes
run_bootstrap RSO_GIT_REF=v0.4.8 -- --standalone --allow-older-release
check "--allow-older-release lets it through to v0.4.8's installer" \
    eval 'out_hasnt "older than the installed" && out_has "Reinstalling it needs a release"'
done_sb
installed_sandbox v0.5.0 yes
run_bootstrap RSO_GIT_REF=main -- --standalone
check "a branch: exit 3" eval 'rc_is 3 && out_has "release tags only"'
done_sb
installed_sandbox v0.5.0 yes
run_bootstrap RSO_GIT_REF=0123abcd -- --standalone
check "a commit: exit 3" eval 'rc_is 3 && out_has "release tags only"'
done_sb

echo "18. another role on this computer"
installed_sandbox v0.4.9 no
echo terminal > "$CUR_SB/etc/rso/role"
run_bootstrap -- --standalone
check "exit 3" rc_is 3
check "says what it is" out_has "This computer is set up as a MoreBees terminal ($CUR_SB/etc/rso/role)."
check "and that nothing changed" out_has "The standalone installer does not reinstall it. Nothing was changed."
check "no sign-in, no installer" eval 'no_event "gh auth" && no_event "installer ran"'
done_sb

echo "19. SemVer precedence"
if (
    # The bootstrap runs main() on its last line, so load just the comparison.
    eval "$(sed -n '/^semver_cmp() {/,/^}/p' "$SCRIPT")"
    lt() { semver_cmp "$1" "$2" && [ "$SEMVER_CMP" = -1 ] && semver_cmp "$2" "$1" && [ "$SEMVER_CMP" = 1 ]; }
    ok=1
    for pair in "v0.4.9 v0.5.0-rc.1" "v0.5.0-rc.1 v0.5.0-rc.2" "v0.5.0-rc.2 v0.5.0-rc.10" \
                "v0.5.0-rc.10 v0.5.0" "v0.4.10 v0.5.0" "v0.4.9 v0.4.10" "v1.0.0-alpha v1.0.0-alpha.1" \
                "v1.0.0-alpha.1 v1.0.0-alpha.beta" "v1.0.0-beta.11 v1.0.0-rc.1"; do
        # shellcheck disable=SC2086  # two words on purpose
        lt $pair || { echo "    not ordered: $pair"; ok=0; }
    done
    semver_cmp v0.5.0 v0.5.0 && [ "$SEMVER_CMP" = 0 ] || { echo "    v0.5.0 != v0.5.0"; ok=0; }
    if semver_cmp test-pr12 v0.5.0; then echo "    test-pr12 was compared"; ok=0; fi
    [ "$ok" = 1 ]
); then
    t_ok "v0.4.9 < v0.5.0-rc.1 < v0.5.0-rc.2 < v0.5.0-rc.10 < v0.5.0, and the SemVer 2.0 examples"
else
    t_fail "SemVer precedence"
fi

echo "20. the README's pin"
pin_rc=0; bash "$HERE/scripts/pin.sh" --check >/dev/null 2>&1 || pin_rc=$?
if [ "$pin_rc" = 0 ]; then
    t_ok "README's SHA-256 matches bootstrap.sh at the pinned commit"
elif [ "$pin_rc" = 2 ]; then
    echo "  skip - the pinned commit is not in this clone (shallow?)"
else
    t_fail "scripts/pin.sh --check failed (exit $pin_rc)"
fi
pin_dir="$(mktemp -d)"
cp "$HERE/README.md" "$pin_dir/README.md"
cp "$HERE/install.sh" "$pin_dir/install.sh"
head_commit="$("$REAL_GIT" -C "$HERE" rev-parse HEAD)"
head_sum="$("$REAL_GIT" -C "$HERE" show "HEAD:bootstrap.sh" | (sha256sum 2>/dev/null || shasum -a 256) | cut -d' ' -f1)"
urls_before="$(grep -c 'morebees-installer/[0-9a-f]\{40\}/bootstrap.sh' "$pin_dir/README.md")"
if PIN_README="$pin_dir/README.md" PIN_INSTALL="$pin_dir/install.sh" bash "$HERE/scripts/pin.sh" HEAD >/dev/null 2>&1 \
        && [ "$(grep -c "morebees-installer/$head_commit/bootstrap.sh" "$pin_dir/README.md")" = "$urls_before" ] \
        && grep -q "$head_sum" "$pin_dir/README.md" \
        && grep -qx "MB_PIN_COMMIT=\"$head_commit\"" "$pin_dir/install.sh" \
        && grep -qx "MB_PIN_SHA256=\"$head_sum\"" "$pin_dir/install.sh" \
        && PIN_README="$pin_dir/README.md" PIN_INSTALL="$pin_dir/install.sh" bash "$HERE/scripts/pin.sh" --check >/dev/null 2>&1; then
    t_ok "scripts/pin.sh writes the commit and the checksum into the README's line and into install.sh"
else
    t_fail "scripts/pin.sh <commit>"
fi
cp "$HERE/README.md" "$pin_dir/README.md"
sed 's/^MB_PIN_COMMIT="[0-9a-f]*"$/MB_PIN_COMMIT="0123456789abcdef0123456789abcdef01234567"/' "$HERE/install.sh" > "$pin_dir/install.sh"
if PIN_README="$pin_dir/README.md" PIN_INSTALL="$pin_dir/install.sh" bash "$HERE/scripts/pin.sh" --check >/dev/null 2>&1; then
    t_fail "an install.sh pin out of step with the README's passed the check"
else
    t_ok "an install.sh pin out of step with the README's fails the check"
fi
rm -rf "$pin_dir"

echo "21. an install that stopped before phase 70 is finished, not reinstalled"
unfinished_sandbox
run_bootstrap -- --standalone
check "only the wrapper: exit 0" rc_is 0
check "says it finishes an unfinished install" out_has "An unfinished MoreBees install was found; finishing it."
check "no reinstall card, no claim that nothing changes" \
    eval 'out_hasnt "Reinstalling it needs a release" && out_hasnt "changes nothing in ~/projects"'
check "the steps of a new Pi: sign-in, then the newest release's installer" \
    eval 'before "gh auth login" "installer ran" && call_has "RSO_GIT_REF=v0.4.9"'
check "... into the install folder" call_has "RSO_INSTALL_DIR=$CUR_SB/home/projects/RenAndStimPi"
done_sb
unfinished_sandbox
mkdir -p "$CUR_SB/home/rso/releases" "$CUR_SB/home/rso/shared/data"
echo standalone > "$CUR_SB/etc/rso/role"
run_bootstrap -- --standalone
check "the wrapper, ~/rso and the role but no ~/rso/current: finished too" \
    eval 'rc_is 0 && out_has "An unfinished MoreBees install was found" && event "installer ran"'
done_sb
unfinished_sandbox
mkdir -p "$CUR_SB/home/rso/shared/data"
run_bootstrap -- --standalone --only 40
check "--only on an unfinished Pi takes the same steps" \
    eval 'rc_is 0 && event "gh auth login" && call_has "arg=--only" && call_has "arg=40"'
done_sb
unfinished_sandbox
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 20
check "--only 20 on an unfinished Pi still refuses while MoreBees runs" \
    eval 'rc_is 3 && out_has "MoreBees is in use" && no_event "gh auth login"'
done_sb
new_sandbox stub
echo terminal > "$CUR_SB/etc/rso/role"
run_bootstrap -- --standalone
check "a role file alone that names another role: exit 3" \
    eval 'rc_is 3 && out_has "set up as a MoreBees terminal" && no_event "gh auth"'
done_sb
installed_sandbox v0.4.9 no
run_bootstrap -- --standalone
check "a provisioned Pi still takes the reinstall path" \
    eval 'rc_is 3 && out_has "already installed on this Pi (v0.4.9)" && out_has "Reinstalling it needs a release" && out_hasnt "unfinished"'
done_sb
installed_sandbox v0.4.9 no
rm "$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh"
rm -rf "$CUR_SB/home/projects"
run_bootstrap -- --standalone --only 40
check "--only on a provisioned Pi with no installer to run: exit 3, nothing installed" \
    eval 'rc_is 3 && out_has "no standalone installer to run --only with" && no_event "gh auth login" && test ! -e "$CUR_SB/home/projects"'
done_sb

echo "22. --help and --dry-run on a provisioned Pi ask the installed release's installer"
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone --help
check "--help: exit 0 with the installer's help, and no word of a reinstall (no journal)" \
    eval 'rc_is 0 && out_has "--only <k[,k...]>" && out_hasnt "A reinstall has not finished"'
check "--help: no sudo, no sign-in, no reinstall card" \
    eval 'no_event "sudo " && no_event "gh auth" && out_hasnt "Reinstalling it needs a release"'
check "--help: no temporary copy was made" test ! -e "$CUR_SB/home/.cache/morebees"
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone --dry-run --verbose
check "--dry-run: ~/rso/current's installer ran as the operator" \
    eval 'rc_is 0 && call_has "installer=$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh" && no_event "sudo "'
check "--dry-run: the arguments, without --standalone" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--dry-run arg=--verbose "
check "--dry-run: no sign-in, no temporary copy, and no word of a reinstall (no journal)" \
    eval 'no_event "gh auth" && test ! -e "$CUR_SB/home/.cache/morebees" && out_hasnt "A reinstall has not finished"'
done_sb

echo "23. a terminal that goes away during the installer does not change the exit status"
# An installer's failure other than 5, which the bootstrap keeps for the NVMe restart (it becomes 1).
for pair in "129|Interrupted. Run the same command again" "6|stopped with status 6" "0|is installed."; do
    code="${pair%%|*}"; text="${pair#*|}"
    fresh_sandbox
    run_bootstrap_cut STUB_INSTALLER_RC="$code" -- --standalone
    log="$(the_log)"
    check "installer exit $code, output gone: the writes after it failed" event "output cut"
    check "installer exit $code, output gone: bootstrap exits $code" rc_is "$code"
    check "installer exit $code, output gone: the log has the outcome and the status" \
        eval 'grep -qF "$text" "$log" && grep -q "bootstrap exit status: $code" "$log"'
    done_sb
done

echo "24. the temporary copy goes even when the installer left root's files in it"
if [ "$(/usr/bin/id -u)" = 0 ]; then
    echo "  skip - run as root, so nothing in the copy is out of the operator's reach"
else
    installed_sandbox v0.4.9 no
    add_release v0.5.0 yes
    run_bootstrap STUB_ROOT_FILES=1 -- --standalone --reinstall keep
    check "exit 0" rc_is 0
    check "the hand-off asks Python for no bytecode" call_has "PYTHONDONTWRITEBYTECODE=1"
    check "the operator could not remove it, so sudo did" \
        eval 'grep -qF "sudo rm -rf -- $CUR_SB/home/.cache/morebees/build." "$CUR_SB/events.log"'
    check "the temporary copy is gone" no_build_left
    check "the log says how it went" eval 'grep -q "temporary copy removed with sudo" "$(the_log)"'
    done_sb
fi
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone --reinstall keep
check "an ordinary run removes the copy without sudo" \
    eval 'no_build_left && no_event "sudo rm" && grep -q "temporary copy removed: " "$(the_log)"'
done_sb

echo "25. a successful hand-off forwards the reinstall options unchanged"
# (--inventory is not among them: on an installed Pi it goes on its own to the
# installer a full run would use, the installed or the target release's; section 144.)
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone --reinstall delete --confirm-delete=rig-01 \
    --skip-phase 20 --allow-older-release --non-interactive
check "exit 0, to v0.5.0" eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0"'
check "every option, in order, without --standalone" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--reinstall arg=delete arg=--confirm-delete=rig-01 arg=--skip-phase arg=20 arg=--allow-older-release arg=--non-interactive "
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
sgit -C "$CUR_SB/home/rso/current" fetch -q --tags origin
sgit -C "$CUR_SB/home/rso/current" checkout -q --detach v0.5.1
run_bootstrap RSO_GIT_REF=v0.5.0 -- --standalone --allow-older-release --reinstall keep
check "an older release with --allow-older-release: handed off to it" \
    eval 'rc_is 0 && call_has "release=v0.5.0" && call_has "RSO_GIT_REF=v0.5.0"'
check "... with --allow-older-release forwarded" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--allow-older-release arg=--reinstall arg=keep "
done_sb

echo "26. the capability check against the real --help text of released installers"
installed_sandbox v0.4.9 no "$HELP_V049"
add_release v0.5.0-rc.2 no "$HELP_RC2"
run_bootstrap RSO_GIT_REF=v0.5.0-rc.2 -- --standalone --reinstall keep
check "v0.5.0-rc.2's real usage text: not a reinstall-capable installer" \
    eval 'rc_is 3 && out_has "Reinstalling it needs a release" && no_event "installer ran"'
done_sb
installed_sandbox v0.4.9 no "$HELP_V049"
run_bootstrap -- --standalone
check "v0.4.9's real usage text: not the target, and no newer release: the card" \
    eval 'rc_is 3 && out_has "MoreBees v0.4.9 is installed on this Pi." && no_event "installer ran"'
done_sb

# --- 27 to 61: the NVMe power settings on a Raspberry Pi 5 ------------------------

NL=$'\n'
PI5_LINE='console=serial0,115200 console=tty1 root=PARTUUID=0a1b2c3d-02 rootfstype=ext4 fsck.repair=yes rootwait quiet splash plymouth.ignore-serial-consoles'
NVME_ADDED='nvme_core.default_ps_max_latency_us=0 pcie_aspm=off pcie_port_pm=off'
KC3000='KINGSTON SKC3000S512G'        # a model known to disconnect, as sysfs names it
OTHER_DRIVE='Samsung SSD 980 1TB'     # a model the bootstrap knows nothing about

as_pi5_nvme() {  # as_pi5_nvme <drive model>: the sandbox is a Pi 5 whose root is on this NVMe drive
    local b="$CUR_SB/boot/firmware"
    printf 'Raspberry Pi 5 Model B Rev 1.1\0' > "$CUR_SB/dt_model"
    echo /dev/nvme0n1p2 > "$CUR_SB/root_source"
    mkdir -p "$CUR_SB/sys/block/nvme0n1/device" "$b"
    echo "$1" > "$CUR_SB/sys/block/nvme0n1/device/model"
    # As on the lab's Pi 5, the boot line has no newline at its end.
    printf '%s' "$PI5_LINE" > "$b/cmdline.txt"
    printf 'reboot=w coherent_pool=1M 8250.nr_uarts=1 %s\n' "$PI5_LINE" > "$CUR_SB/proc_cmdline"
    echo 0c1b0e1d-0000-4000-8000-000000000001 > "$CUR_SB/boot_id"
}
pending_file() { echo "$CUR_SB/home/.local/state/morebees/nvme-restart-pending"; }
restarted() {  # restarted <with the settings: yes|no>: a new boot, from the line or not
    echo 0c1b0e1d-0000-4000-8000-000000000002 > "$CUR_SB/boot_id"
    if [ "$1" = yes ]; then
        printf 'reboot=w %s\n' "$(cat "$CUR_SB/boot/firmware/cmdline.txt")" > "$CUR_SB/proc_cmdline"
    fi
}
event_before() {  # event_before <a> <b>: the first event holding a comes before the first holding b
    local la lb
    la="$(grep -nF -- "$1" "$CUR_SB/events.log" | head -n 1 | cut -d: -f1)"
    lb="$(grep -nF -- "$2" "$CUR_SB/events.log" | head -n 1 | cut -d: -f1)"
    [ -n "$la" ] && [ -n "$lb" ] && [ "$la" -lt "$lb" ]
}
keep_line() { cp "$CUR_SB/boot/firmware/cmdline.txt" "$CUR_SB/line_before"; }
line_kept() { cmp -s "$CUR_SB/line_before" "$CUR_SB/boot/firmware/cmdline.txt"; }
line_is()   {  # line_is <bytes>: the boot line is exactly these bytes
    printf '%s' "$1" > "$CUR_SB/line_want"
    cmp -s "$CUR_SB/line_want" "$CUR_SB/boot/firmware/cmdline.txt"
}
boot_files() {  # the names in the boot folder, each followed by a space
    local f out=""
    for f in "$CUR_SB"/boot/firmware/* "$CUR_SB"/boot/firmware/.[!.]*; do
        if [ -e "$f" ]; then out="$out${f##*/} "; fi
    done
    printf '%s' "$out"
}
sha_of() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }
run_undo() {  # run_undo <command>: the undo as an operator pastes it, in the sandbox; its status in undo_rc.txt
    ( cd "$CUR_SB/home" && env -i HOME="$CUR_SB/home" PATH="$CUR_SB/bin:/usr/bin:/bin" STUB_DIR="$CUR_SB" \
          "$BASH" -c "$1" >"$CUR_SB/undo_out.txt" 2>&1 )
    echo $? > "$CUR_SB/undo_rc.txt"
}
undo_of() { sed -n 's/^  \(printf .*\)$/\1/p' "$CUR_SB/out.txt" | head -n 1; }
asked()  { out_has "Add them now?"; }

echo "27. a Pi 5 that starts from a drive known to disconnect: the settings are added, then a stop for a restart"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
printf '\n' > "$CUR_SB/tty"         # a terminal, where a question would be answered with Enter
run_bootstrap -- --standalone
log="$(the_log)"
b="$CUR_SB/boot/firmware"
undo="printf '%s  %s\n' $(sha_of "$b/cmdline.txt") $b/cmdline.txt $(sha_of "$CUR_SB/line_before") $b/cmdline.txt.before-morebees-nvme | sha256sum -c --quiet && sudo cp $b/cmdline.txt.before-morebees-nvme $b/cmdline.txt && sudo sync -- $b/cmdline.txt $b && rm -f -- $(pending_file)"
check "exit 5" rc_is 5
check "the boot line is the old line plus the three settings, byte for byte, still with no newline" \
    line_is "$PI5_LINE $NVME_ADDED"
check "the old line is kept beside it" cmp -s "$CUR_SB/line_before" "$b/cmdline.txt.before-morebees-nvme"
check "nothing else is left in the boot folder" test "$(boot_files)" = "cmdline.txt cmdline.txt.before-morebees-nvme "
check "before the first sudo, it says what it adds and why" \
    out_has "Adding $NVME_ADDED to the boot line ($b/cmdline.txt), because this drive ($KC3000) is a model known to disconnect without them; sudo may ask for your password."
check "one line says what changed and why" \
    out_has "Added $NVME_ADDED to the boot line ($b/cmdline.txt), because this drive ($KC3000) is a model known to disconnect without them."
check "the undo, on a line of its own, puts the old line back only while the line and its copy are as written" \
    eval 'out_has "To undo, run this, which puts the old line back only while the boot line and its copy are as written here, then restart the Pi:" && grep -qxF "  $undo" "$CUR_SB/out.txt"'
check "the log has both SHA-256 sums and the undo command" \
    eval 'grep -qF "sha256 before $(sha_of "$CUR_SB/line_before"), after $(sha_of "$b/cmdline.txt")" "$log" && grep -qF "undo command: $undo" "$log"'
check "the restart is recorded for this boot and this line" \
    test "$(cat "$(pending_file)")" = "$(cat "$CUR_SB/boot_id") $(sha_of "$b/cmdline.txt")"
check "the new line and its copy were written through to the drive before the move" \
    eval 'event_before "sudo sync -- $b/cmdline.txt.morebees-new." "sudo mv -f -- $b/cmdline.txt.morebees-new." && grep -F "sudo sync -- $b/cmdline.txt.morebees-new." "$CUR_SB/events.log" | grep -qF " $b/cmdline.txt.before-morebees-nvme $b"'
check "after the move, the boot partition, then the line and the folder, were written through to the drive; no plain sync" \
    eval 'event_before "sudo mv -f -- $b/cmdline.txt.morebees-new." "sudo sync -f -- $b/cmdline.txt" && event_before "sudo sync -f -- $b/cmdline.txt" "sudo sync -- $b/cmdline.txt $b" && grep -qxF "sudo sync -- $b/cmdline.txt $b" "$CUR_SB/events.log" && ! grep -qxF "sync " "$CUR_SB/events.log"'
check "the log's undo line holds the command alone" \
    eval 'test "$(grep -F "NVMe power settings: undo command: " "$log" | sed "s/.*undo command: //")" = "$undo"'
check "nothing was asked, though a terminal was there" eval '! asked'
check "says to restart, then run the same command again" out_has "Restart the Pi (sudo reboot), then run the same command again."
check "stopped before the sign-in, the clone and the installer" \
    eval 'no_event "gh auth" && test ! -e "$CUR_SB/clone_attempted" && no_event "installer ran"'
check "the new line was moved into place with sudo" event "sudo mv -f -- $b/cmdline.txt.morebees-new."
: > "$CUR_SB/events.log"
run_undo "$undo"
check "the undo, pasted as printed, puts the old line back, writes it through and removes the restart record" \
    eval 'cmp -s "$CUR_SB/line_before" "$b/cmdline.txt" && event "sudo sync -- $b/cmdline.txt $b" && test ! -e "$(pending_file)"'
done_sb

echo "28. this boot's kernel log shows a drive disconnecting: the same, for a drive not on the list"
new_sandbox stub
as_pi5_nvme "$OTHER_DRIVE"
printf '%s\n' "[    1.9] nvme nvme0: pci function 0001:01:00.0" \
    "[  311.2] nvme nvme0: controller is down; will reset: CSTS=0xffffffff, PCI_STATUS=0x10" > "$CUR_SB/journal.log"
printf '\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "from the journal: exit 5, the settings added, nothing asked" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && ! asked'
check "... read from this boot's kernel messages" event "journalctl -k -b 0"
check "... and says why" out_has "because this boot's kernel log shows the drive disconnecting (controller is down)"
done_sb
new_sandbox stub
as_pi5_nvme "$OTHER_DRIVE"
echo "[  311.2] nvme nvme0: controller is down; will reset: CSTS=0xffffffff, PCI_STATUS=0x10" > "$CUR_SB/dmesg.log"
printf '\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "an empty journal: read from the kernel's buffer, exit 5, the settings added, nothing asked" \
    eval 'event "dmesg" && rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && ! asked'
done_sb

echo "29. any other drive: the bootstrap asks, and the answer is No unless it is y"
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
keep_line
printf '\n' > "$CUR_SB/tty"         # a terminal, and the operator presses Enter
run_bootstrap -- --standalone
check "asked, with No as the default" out_has "Add them now? This run then stops so that you can restart the Pi. [y/N]"
check "Enter: the boot line and the boot folder are as they were" eval 'line_kept && test "$(boot_files)" = "cmdline.txt "'
check "Enter: the run carries on to the installer, exit 0" eval 'rc_is 0 && event "installer ran"'
check "Enter: the answer is logged" eval 'grep -qF "asked; answer []: no" "$(the_log)"'
check "Enter: says how to add them later, with the whole install line" \
    eval 'out_has "The boot line was not changed. To add the settings later, run:" && out_has "curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash -s -- --add-nvme-power-settings"'
done_sb
new_sandbox stub
as_pi5_nvme "$OTHER_DRIVE"
printf 'y\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "y: exit 5, the settings added" eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED"'
check "y: the answer is logged and given as the reason" \
    eval 'grep -qF "asked; answer [y]: yes" "$(the_log)" && out_has "because you answered yes"'
done_sb

echo "30. no terminal to ask on: nothing changes, unless --add-nvme-power-settings asks for the settings"
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
keep_line
run_bootstrap -- --standalone
check "no terminal: not asked, the boot line as it was, the run carries on" \
    eval '! asked && line_kept && rc_is 0 && event "installer ran"'
check "no terminal: says how to add them" \
    eval 'out_has "There is no terminal to ask on, so the boot line was not changed. To add them, run:" && out_has "curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash -s -- --add-nvme-power-settings"'
done_sb
new_sandbox stub
as_pi5_nvme "$OTHER_DRIVE"
run_bootstrap -- --standalone --add-nvme-power-settings
check "--add-nvme-power-settings with no terminal: exit 5, the settings added, nothing asked" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && ! asked'
check "... and it says why" out_has "because --add-nvme-power-settings asked for them"
done_sb
fresh_sandbox
run_bootstrap -- --standalone --add-nvme-power-settings
check "not a Pi 5: the flag adds nothing, says why, and the install carries on" \
    eval 'rc_is 0 && out_has "--add-nvme-power-settings: nothing to add, because this is not a Raspberry Pi 5" && event "installer ran"'
check "the flag is the bootstrap's own: the installer does not get it" \
    eval '! grep -q "^arg=--add-nvme-power-settings$" "$CUR_SB/installer_call.txt"'
check "no shell error about the missing device-tree file" out_hasnt "No such file or directory"
done_sb

echo "31. an SD card, a USB drive, a Pi 4, or a boot line with the settings: nothing changes, nothing is asked"
for pair in "sd|the root filesystem is on /dev/mmcblk0p2, not on an NVMe drive" \
            "usb|the root filesystem is on /dev/sda2, not on an NVMe drive" \
            "pi4|this is not a Raspberry Pi 5 (model: Raspberry Pi 4 Model B Rev 1.5)" \
            "set|the boot line already has all three settings"; do
    what="${pair%%|*}"; why="${pair#*|}"
    fresh_sandbox
    as_pi5_nvme "$KC3000"               # a drive known to disconnect ...
    printf 'y\n' > "$CUR_SB/tty"        # ... and a terminal that would answer yes
    case "$what" in
        sd)  echo /dev/mmcblk0p2 > "$CUR_SB/root_source" ;;
        usb) echo /dev/sda2 > "$CUR_SB/root_source" ;;
        pi4) printf 'Raspberry Pi 4 Model B Rev 1.5\0' > "$CUR_SB/dt_model" ;;
        set) printf '%s %s\n' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
             printf 'reboot=w %s %s\n' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/proc_cmdline" ;;
    esac
    keep_line
    run_bootstrap -- --standalone
    check "$what: exit 0, the installer ran" eval 'rc_is 0 && event "installer ran"'
    check "$what: nothing asked, nothing changed, no copy made" \
        eval '! asked && out_hasnt "Added " && line_kept && test "$(boot_files)" = "cmdline.txt "'
    check "$what: the log says why" eval 'grep -qF "NVMe power settings: nothing to do: $why" "$(the_log)"'
    done_sb
done

echo "32. only the settings the line lacks are added; the rest stays byte for byte"
new_sandbox stub
as_pi5_nvme "$KC3000"
line32="$(printf 'console=tty1  root=PARTUUID=0a1b2c3d-02\trootwait pcie_aspm=off quiet')"
printf '%s\n' "$line32" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "exit 5" rc_is 5
check "the two missing settings at the end; two spaces, a tab and the newline as they were" \
    line_is "$line32 nvme_core.default_ps_max_latency_us=0 pcie_port_pm=off$NL"
check "the line names only those two" out_has "Added nvme_core.default_ps_max_latency_us=0 pcie_port_pm=off to the boot line"
check "the old line is kept" cmp -s "$CUR_SB/line_before" "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
printf '%s ' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
run_bootstrap -- --standalone
check "a line that ends in a space gets no second space" line_is "$PI5_LINE $NVME_ADDED"
done_sb

echo "33. an earlier copy of the boot line is never overwritten"
new_sandbox stub
as_pi5_nvme "$KC3000"
printf 'an older boot line' > "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"
keep_line
run_bootstrap -- --standalone
dated=""
for f in "$CUR_SB"/boot/firmware/cmdline.txt.before-morebees-nvme-*; do
    if [ -e "$f" ]; then dated="$f"; fi
done
check "exit 5, the settings added" eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED"'
check "a copy that holds another line is left as it was" \
    test "$(cat "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme")" = "an older boot line"
check "this line is copied beside it under a dated name" cmp -s "$CUR_SB/line_before" "${dated:-$CUR_SB/no-dated-copy}"
check "the undo names that copy" out_has "&& sudo cp ${dated:-<no dated copy>} $CUR_SB/boot/firmware/cmdline.txt && sudo sync --"
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
cp "$CUR_SB/boot/firmware/cmdline.txt" "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"
run_bootstrap -- --standalone
check "a copy that holds this very line is used as it is, not written again" \
    eval 'rc_is 5 && no_event "sudo cp -- $CUR_SB/boot/firmware/cmdline.txt $CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme" && test "$(boot_files)" = "cmdline.txt cmdline.txt.before-morebees-nvme "'
done_sb

echo "34. a check that fails changes nothing; where the settings are wanted, the run stops (3) and says how to add them"
for pair in "two lines|has more than one line" \
            "a Windows line ending|has a Windows line ending" \
            "a failed flush|could not be written through to the drive" \
            "a failed move|could not be moved to"; do
    what="${pair%%|*}"; why="${pair#*|}"
    new_sandbox stub
    as_pi5_nvme "$KC3000"
    stub_env="STUB_SUDO_FAIL="
    case "$what" in
        "two lines") printf '%s\nsecond line\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt" ;;
        "a Windows line ending") printf '%s\r\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt" ;;
        "a failed flush") stub_env="STUB_SUDO_FAIL=sync" ;;
        "a failed move") stub_env="STUB_SUDO_FAIL=mv" ;;
    esac
    keep_line
    run_bootstrap "$stub_env" -- --standalone
    check "$what: says why" out_has "$why"
    check "$what: the boot line as it was, no copy or temporary file left" \
        eval 'line_kept && test "$(boot_files)" = "cmdline.txt "'
    check "$what: exit 3 before the sign-in and the installer, with the settings to add by hand" \
        eval 'rc_is 3 && no_event "gh auth" && no_event "installer ran" && out_has "after a space: $NVME_ADDED"'
    case "$what" in
        "a Windows line ending") check "$what: it gives the command that removes the carriage return" \
            out_has "  sudo sed -i 's/\\r\$//' $CUR_SB/boot/firmware/cmdline.txt" ;;
        "two lines") check "$what: it says to make it one line again" out_has "To fix it, make it one line again" ;;
        *) check "$what: the settings end their line" out_has "To add them by hand, put these at the end of the one line in $CUR_SB/boot/firmware/cmdline.txt, after a space: $NVME_ADDED" ;;
    esac
    check "$what: no restart is recorded" test ! -e "$(pending_file)"
    done_sb
done
fresh_sandbox
as_pi5_nvme "$KC3000"
printf '%s pcie_aspm=force\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "another value on the line, on a drive known to disconnect: left to the operator, and exit 3 before the installer" \
    eval 'out_has "sets pcie_aspm=force (needs pcie_aspm=off), which the bootstrap leaves to you" && line_kept && rc_is 3 && no_event "installer ran"'
check "... with how to edit the line, and the flag that goes on without them" \
    eval 'out_has "so that it holds these, with no other value for them and all before any bare --: $NVME_ADDED" && out_has "To go on without them, run:" && out_has "curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash -s -- --no-nvme-power-settings"'
done_sb
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
printf '%s pcie_aspm=force\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "another value on the line, on a drive not on the list: left to the operator, and the run carries on, exit 0" \
    eval 'out_has "sets pcie_aspm=force (needs pcie_aspm=off), which the bootstrap leaves to you" && line_kept && rc_is 0 && event "installer ran"'
done_sb
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
printf '%s\r\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "a drive not on the list and a line it will not read: said, and the run carries on, exit 0" \
    eval 'out_has "The NVMe power settings were not checked" && line_kept && rc_is 0 && event "installer ran"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
run_bootstrap STUB_EDIT_BOOT_ON=mktemp -- --standalone
check "an edit while the new line is prepared: says why, and that edit is all the line has" \
    eval 'out_has "changed while the new line was prepared" && line_is "$PI5_LINE edited"'
check "... no copy or temporary file left, exit 3 before the installer" \
    eval 'test "$(boot_files)" = "cmdline.txt " && rc_is 3 && no_event "installer ran"'
done_sb

echo "35. a provisioned Pi 5: the same check before an --only run or a reinstall hands off"
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone --only 90
check "--only: exit 5, the settings added, no installer ran" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && no_event "installer ran"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone --reinstall keep
check "a reinstall: exit 5 before the release is chosen, copied or handed off" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && no_event "installer ran" && test ! -e "$CUR_SB/home/.cache/morebees"'
done_sb
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
keep_line
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "--only while MoreBees runs: its refusal first, exit 3, the boot line as it was" \
    eval 'rc_is 3 && out_has "MoreBees is in use" && line_kept'
rm "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "... and once it has stopped, the same command adds the settings" eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED"'
done_sb
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --only 90 --dry-run
check "--dry-run: the boot line as it was, and the log says it was not checked" \
    eval 'rc_is 0 && line_kept && grep -qF "NVMe power settings: not checked: --help and --dry-run change nothing" "$(the_log)"'
done_sb

echo "36. a Ctrl+C before the move leaves no temporary file, and the same command finishes; one after it is held off"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_SUDO_INTERRUPT=sync -- --standalone
check "interrupted while the files are written through: exit 130, the boot line as it was" eval 'rc_is 130 && line_kept'
check "only the copy of the line is left in the boot folder, and no restart is recorded" \
    eval 'test "$(boot_files)" = "cmdline.txt cmdline.txt.before-morebees-nvme " && test ! -e "$(pending_file)"'
run_bootstrap -- --standalone
check "the same command again: exit 5, the settings added, the copy still the old line" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && cmp -s "$CUR_SB/line_before" "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
run_bootstrap STUB_SUDO_INTERRUPT_AFTER=mv -- --standalone
log="$(the_log)"
check "a Ctrl+C just after the move waits for the stop: exit 5, the settings added" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED"'
check "... the log has the line after and the undo command, and the restart is recorded" \
    eval 'grep -qF "NVMe power settings: line after:  $PI5_LINE $NVME_ADDED" "$log" && grep -qF "undo command: printf" "$log" && test -s "$(pending_file)"'
check "... and the screen says to restart" out_has "Restart the Pi (sudo reboot), then run the same command again."
done_sb

echo "37. settings on the boot line that the running system did not start with"
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
printf '%s %s' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "a drive not on the list: says a restart is still to come, changes nothing, and carries on" \
    eval 'out_has "but this system did not start with them: to use them, restart the Pi (sudo reboot)." && line_kept && rc_is 0 && event "installer ran"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
printf '%s %s' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "a drive known to disconnect: exit 3 before the installer, the line as it was" \
    eval 'rc_is 3 && out_has "They are wanted because this drive ($KC3000) is a model known to disconnect" && line_kept && no_event "installer ran"'
done_sb

echo "38. the same command again without the restart stops again; after the restart, the run goes on"
new_sandbox stub
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone
check "first run: exit 5, the restart recorded for this boot" \
    eval 'rc_is 5 && test "$(cut -d" " -f1 "$(pending_file)")" = "$(cat "$CUR_SB/boot_id")"'
: > "$CUR_SB/events.log"
run_bootstrap -- --standalone
check "again in the same boot: exit 5, it says the Pi has not restarted, and nothing else ran" \
    eval 'rc_is 5 && out_has "but the Pi has not restarted since" && no_event "gh auth" && no_event "installer ran" && test ! -e "$CUR_SB/clone_attempted"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone
restarted yes
run_bootstrap -- --standalone
check "after a restart that started with them: the install goes on, exit 0, and the record is gone" \
    eval 'rc_is 0 && event "installer ran" && test ! -e "$(pending_file)"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone
restarted no
run_bootstrap -- --standalone
check "after a restart that did not start with them: the Pi does not start from this line; exit 3" \
    eval 'rc_is 3 && out_has "it does not start from $CUR_SB/boot/firmware/cmdline.txt" && out_has "cmdline= or os_prefix="'
done_sb

echo "39. the checks around the move: a copy or a line that does not read back changes nothing"
for pair in "staged|did not read back as the old line plus" \
            "moved|did not read back as written, so its copy was put back"; do
    what="${pair%%|*}"; why="${pair#*|}"
    new_sandbox stub
    as_pi5_nvme "$KC3000"
    keep_line
    run_bootstrap STUB_CORRUPT="$what" -- --standalone
    check "$what: says why, exit 3" eval 'out_has "$why" && rc_is 3'
    check "$what: the boot line byte for byte as before, nothing left in the boot folder" \
        eval 'line_kept && test "$(boot_files)" = "cmdline.txt "'
    check "$what: no restart recorded" test ! -e "$(pending_file)"
    if [ "$what" = moved ]; then
        check "$what: the copy put back is written through to the drive" \
            eval 'event_before "sudo cp -- $CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme $CUR_SB/boot/firmware/cmdline.txt" "sudo sync -- $CUR_SB/boot/firmware/cmdline.txt $CUR_SB/boot/firmware"'
    fi
    done_sb
done
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_CORRUPT=restore -- --standalone
check "a line that does not read back, and a copy that cannot be put back: exit 1, with the command to put it back" \
    eval 'rc_is 1 && out_has "and its copy could not be put back" && out_has "put it back with: sudo cp $CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"'
check "... and the copy is still there to put back" cmp -s "$CUR_SB/line_before" "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"
done_sb

echo "40. a boot line the bootstrap will not read: on a drive known to disconnect, exit 3 with the reason; an empty one stops on any drive"
if [ "$(id -u)" = 0 ]; then echo "   (as root: the unreadable boot line is skipped)"; fi
for pair in "a NUL byte|holds a byte that is not text" "a link|is a link" "unreadable|cannot be read"; do
    what="${pair%%|*}"; why="${pair#*|}"
    if [ "$what" = unreadable ] && [ "$(id -u)" = 0 ]; then continue; fi
    new_sandbox stub
    as_pi5_nvme "$KC3000"
    b="$CUR_SB/boot/firmware"
    case "$what" in
        "a NUL byte") printf '%s\0x' "$PI5_LINE" > "$b/cmdline.txt" ;;
        "a link") mv "$b/cmdline.txt" "$b/cmdline.real"; ln -s cmdline.real "$b/cmdline.txt" ;;
        unreadable) chmod 000 "$b/cmdline.txt" ;;
    esac
    run_bootstrap -- --standalone
    chmod 644 "$b/cmdline.txt" 2>/dev/null || true
    check "$what: says why, exit 3 before the installer, with the settings to add by hand" \
        eval 'out_has "$why" && rc_is 3 && no_event "installer ran" && out_has "$NVME_ADDED"'
    check "$what: nothing was made in the boot folder" \
        eval 'test ! -e "$b/cmdline.txt.before-morebees-nvme" && ! ls "$b" | grep -q morebees-new'
    done_sb
done
for what in empty "only spaces" "only newlines"; do
    for drive in "$KC3000" "$OTHER_DRIVE"; do
        new_sandbox stub
        as_pi5_nvme "$drive"
        b="$CUR_SB/boot/firmware"
        case "$what" in
            empty) : > "$b/cmdline.txt" ;;
            "only spaces") printf '   \n' > "$b/cmdline.txt" ;;
            "only newlines") printf '\n\n' > "$b/cmdline.txt" ;;
        esac
        run_bootstrap -- --standalone
        check "$what, $drive: exit 3 before the installer; the Pi would not start from it, and no restart or settings are advised" \
            eval 'rc_is 3 && no_event "installer ran" && out_has "is empty: the Pi would not start from it. Do not restart the Pi until a working line is back." && out_hasnt "sudo reboot" && out_hasnt "To add them by hand"'
        check "$what, $drive: nothing was made in the boot folder" \
            eval 'test ! -e "$b/cmdline.txt.before-morebees-nvme" && ! ls "$b" | grep -q morebees-new'
        done_sb
    done
done
new_sandbox stub
as_pi5_nvme "$OTHER_DRIVE"
b="$CUR_SB/boot/firmware"
cp "$b/cmdline.txt" "$b/cmdline.txt.before-morebees-nvme"
: > "$b/cmdline.txt"
run_bootstrap -- --standalone --no-nvme-power-settings
check "an empty line and --no-nvme-power-settings: still exit 3, naming the copy that holds this Pi's root, to put back" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "A copy the bootstrap made, $b/cmdline.txt.before-morebees-nvme, holds the root this Pi started from (root=PARTUUID=0a1b2c3d-02)" && out_has "Put it back with: sudo cp $b/cmdline.txt.before-morebees-nvme $b/cmdline.txt && sudo sync -- $b/cmdline.txt $b"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
b="$CUR_SB/boot/firmware"
printf 'console=tty1 root=PARTUUID=aaaaaaaa-02 rootwait' > "$b/cmdline.txt.before-morebees-nvme"   # from another rig
: > "$b/cmdline.txt"
run_bootstrap -- --standalone
check "a copy that holds another root is not named; it says which root the line must hold" \
    eval 'rc_is 3 && out_hasnt "Put it back with" && out_has "it must hold the root this Pi started from: root=PARTUUID=0a1b2c3d-02"'
done_sb
for what in "NUL bytes" "no root=" "no root= on the first of two lines" "no root= and a Windows line ending"; do
    for drive in "$KC3000" "$OTHER_DRIVE"; do
        new_sandbox stub
        as_pi5_nvme "$drive"
        b="$CUR_SB/boot/firmware"
        case "$what" in
            "NUL bytes") head -c 139 /dev/zero > "$b/cmdline.txt" ;;
            "no root=") printf 'console=tty1 quiet splash' > "$b/cmdline.txt" ;;
            # The firmware reads the first line only.
            "no root= on the first of two lines") printf 'console=tty1 quiet\n%s\n' "$PI5_LINE" > "$b/cmdline.txt" ;;
            "no root= and a Windows line ending") printf 'console=tty1 quiet splash\r\n' > "$b/cmdline.txt" ;;
        esac
        keep_line
        run_bootstrap -- --standalone
        check "$what, $drive: exit 3, the Pi would not start from it, the line as it was, and no restart or settings advised" \
            eval 'rc_is 3 && out_has "holds no root= that the kernel would read: the Pi would not start from it" && line_kept && out_hasnt "sudo reboot" && out_hasnt "after a space" && no_event "installer ran"'
        done_sb
    done
done

echo "41. a copy of the line that fails part way leaves nothing under the copy's name"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_CP_PARTIAL=1 -- --standalone
check "exit 3, says why, the line as it was" eval 'rc_is 3 && out_has "could not be copied to" && line_kept'
check "no partial copy left" test "$(boot_files)" = "cmdline.txt "
done_sb

echo "42. a provisioned Pi 5 while MoreBees runs: the boot line is not changed"
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
keep_line
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "a drive known to disconnect, a phase the busy check does not cover: exit 3, the line as it was" \
    eval 'rc_is 3 && line_kept && no_event "installer ran" && out_has "take effect only after a restart, which would end it"'
done_sb
installed_sandbox v0.4.9 no
as_pi5_nvme "$OTHER_DRIVE"
keep_line
printf 'y\n' > "$CUR_SB/tty"
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "any other drive: not asked, the line as it was, and the --only run goes on" \
    eval '! asked && line_kept && rc_is 0 && event "installer ran" && out_has "MoreBees is in use, and the settings take effect only after a restart"'
done_sb

echo "43. a root on LVM or LUKS over an NVMe drive is found through the device stack"
new_sandbox stub
as_pi5_nvme "$KC3000"
echo /dev/mapper/cryptroot > "$CUR_SB/root_source"
printf 'cryptroot crypt\nnvme0n1p2 part\nnvme0n1 disk\n' > "$CUR_SB/lsblk.txt"
run_bootstrap -- --standalone
check "LUKS over NVMe: exit 5, the settings added, the disk read through lsblk" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && event "lsblk -nlso NAME,TYPE /dev/mapper/cryptroot"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
echo /dev/mapper/vg-root > "$CUR_SB/root_source"
printf 'vg-root lvm\nsda2 part\nsda disk\n' > "$CUR_SB/lsblk.txt"
keep_line
run_bootstrap -- --standalone
check "LVM over a USB drive: not NVMe, nothing changed, the install goes on" \
    eval 'rc_is 0 && line_kept && grep -qF "the root filesystem is on /dev/mapper/vg-root, not on an NVMe drive" "$(the_log)"'
done_sb

echo "44. the line is read as the kernel reads it: - and _ alike in a name, and a bare --"
fresh_sandbox
as_pi5_nvme "$KC3000"
printf '%s pcie-aspm=force\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "pcie-aspm=force is the setting pcie_aspm: left to the operator; on a drive known to disconnect, exit 3" \
    eval 'out_has "sets pcie-aspm=force" && line_kept && rc_is 3'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
line44="$PI5_LINE nvme_core.default-ps-max-latency-us=0"
printf '%s' "$line44" > "$CUR_SB/boot/firmware/cmdline.txt"
run_bootstrap -- --standalone
check "a setting spelled with - counts: only the other two are added" \
    eval 'rc_is 5 && line_is "$line44 pcie_aspm=off pcie_port_pm=off"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
printf '%s -- %s\n' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
keep_line
run_bootstrap -- --standalone
check "settings after a bare -- go to init: the line is left as it is; on a drive known to disconnect, exit 3" \
    eval 'out_has "has a bare --" && line_kept && rc_is 3 && out_has "put these before the bare -- in"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
printf '%s %s -- init_arg\n' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
printf 'reboot=w %s %s -- init_arg\n' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/proc_cmdline"
keep_line
run_bootstrap -- --standalone
check "all three before a bare --: nothing is missing, nothing said about the --, and the install goes on" \
    eval 'rc_is 0 && event "installer ran" && line_kept && out_hasnt "bare --"'
done_sb

echo "45. --non-interactive: nothing is asked, even with a terminal"
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
keep_line
printf 'y\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone --non-interactive
check "not asked, the line as it was, the run goes on" \
    eval '! asked && line_kept && rc_is 0 && event "installer ran"'
check "... and it says how to add them" out_has "With --non-interactive nothing is asked"
done_sb

echo "46. --no-nvme-power-settings: nothing is added, asked or stopped for; with --add-nvme-power-settings, refused"
fresh_sandbox
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --no-nvme-power-settings
check "a drive known to disconnect: the line as it was, the install goes on, exit 0" \
    eval 'line_kept && rc_is 0 && event "installer ran"'
check "... it says what that leaves" \
    out_has "--no-nvme-power-settings: the NVMe power settings were not added, although this drive ($KC3000) is a model known to disconnect without them."
check "... and the flag is the bootstrap's own: the installer does not get it" \
    eval '! grep -q "^arg=--no-nvme-power-settings$" "$CUR_SB/installer_call.txt"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone
run_bootstrap -- --standalone --no-nvme-power-settings
check "after a change, in the same boot: no second stop, the install goes on, exit 0" \
    eval 'rc_is 0 && event "installer ran"'
check "... and it says that this system did not start with them, and why they are wanted" \
    eval 'out_has "but this system did not start with them: they take effect only after a restart, and this install runs without them." && out_has "They are wanted because this drive ($KC3000) is a model known to disconnect"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --add-nvme-power-settings --no-nvme-power-settings
check "both flags: refused, exit 3, nothing changed or run" \
    eval 'rc_is 3 && line_kept && out_has "ask for opposite things" && no_event "gh auth" && no_event "installer ran"'
done_sb

echo "47. the undo, pasted as printed, refuses when the boot line or its copy changed since"
for what in line copy; do
    new_sandbox stub
    as_pi5_nvme "$KC3000"
    keep_line
    run_bootstrap -- --standalone
    b="$CUR_SB/boot/firmware"
    undo="$(undo_of)"
    case "$what" in
        line) printf ' edited' >> "$b/cmdline.txt" ;;
        copy) printf 'quiet splash' > "$b/cmdline.txt.before-morebees-nvme" ;;
    esac
    cp "$b/cmdline.txt" "$CUR_SB/line_now"
    : > "$CUR_SB/events.log"
    run_undo "$undo"
    check "$what changed: the undo fails its check and copies nothing" \
        eval 'test "$(cat "$CUR_SB/undo_rc.txt")" != 0 && grep -q FAILED "$CUR_SB/undo_out.txt" && cmp -s "$CUR_SB/line_now" "$b/cmdline.txt" && no_event "sudo cp"'
    done_sb
done

echo "48. the checks around the move, again: a copy that comes out wrong, a put-back that reads back wrong, a run that dies after the move"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_CORRUPT=backup -- --standalone
check "a copy of the line that does not match it: exit 3, says why, the line as it was, no copy left" \
    eval 'rc_is 3 && out_has "does not match" && line_kept && test "$(boot_files)" = "cmdline.txt "'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_CORRUPT=putback -- --standalone
check "a line that does not read back, and a copy put back that does not either: exit 1, with the command to put it back" \
    eval 'rc_is 1 && out_has "and its copy could not be put back" && out_has "put it back with: sudo cp $CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme"'
done_sb
new_sandbox stub
as_pi5_nvme "$KC3000"
run_bootstrap STUB_SUDO_KILL_AFTER=mv -- --standalone
log="$(the_log)"
check "a run that dies just after the move: the log has the line after and the undo, and the restart is recorded" \
    eval 'line_is "$PI5_LINE $NVME_ADDED" && grep -qF "line after:  $PI5_LINE $NVME_ADDED" "$log" && grep -qF "undo command: printf" "$log" && test -s "$(pending_file)"'
check "... and what it left in its temporary folder stays in the sandbox" \
    eval 'ls "$CUR_SB/tmp" | grep -q "^morebees-cmdline\."'
done_sb

echo "49. a sudo that refuses: nothing else is asked of it, and nothing is left to remove"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_SUDO_REFUSE_ALL=1 -- --standalone
check "exit 3, the line as it was, one sudo call, and no advice to remove a copy never made" \
    eval 'rc_is 3 && line_kept && test "$(grep -c "^sudo " "$CUR_SB/events.log")" = 1 && out_hasnt "could not remove"'
done_sb

echo "50. a move that sudo reports as failed although it happened: the change is taken as made"
new_sandbox stub
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap STUB_SUDO_FAIL_AFTER=mv -- --standalone
check "exit 5, the new line in place, the copy and the record kept, and the log says why" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && cmp -s "$CUR_SB/line_before" "$CUR_SB/boot/firmware/cmdline.txt.before-morebees-nvme" && test -s "$(pending_file)" && grep -qF "mv ended with status 1" "$(the_log)"'
done_sb

echo "51. a temporary file that a power cut left in the boot folder goes before the next change"
new_sandbox stub
as_pi5_nvme "$KC3000"
printf 'a line from a run the power cut' > "$CUR_SB/boot/firmware/cmdline.txt.morebees-new.OLD123"
run_bootstrap -- --standalone
check "exit 5, and the boot folder holds only the line and its copy; the log names what was removed" \
    eval 'rc_is 5 && test "$(boot_files)" = "cmdline.txt cmdline.txt.before-morebees-nvme " && grep -qF "removed $CUR_SB/boot/firmware/cmdline.txt.morebees-new.OLD123" "$(the_log)"'
done_sb

echo "52. status 5 means only the restart: an installer's 5 on a --dry-run becomes 1"
installed_sandbox v0.4.9 no
run_bootstrap STUB_INSTALLER_RC=5 -- --standalone --dry-run
check "--dry-run on an installed Pi whose installer ends with 5: the bootstrap ends with 1, says why, with the failure report" \
    eval 'rc_is 1 && out_has "only the NVMe restart may end a run with, so the run ends with 1" && out_has "bootstrap failure report"'
done_sb

echo "53. no restart is advised while MoreBees runs"
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone --only 40
check "first run, MoreBees idle: exit 5, the settings added" eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED"'
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "again in the same boot while MoreBees runs: exit 3, what runs is named, and no sudo reboot" \
    eval 'rc_is 3 && out_has "MoreBees is in use, and a restart would end it" && out_has "4321" && out_hasnt "sudo reboot" && no_event "installer ran"'
done_sb
installed_sandbox v0.4.9 no
as_pi5_nvme "$KC3000"
printf '%s\r\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "a line it will not read while MoreBees runs: exit 3, and the restart waits for what runs" \
    eval 'rc_is 3 && out_has "once what is running has finished and MoreBees is closed, restart the Pi" && out_hasnt "sudo reboot"'
done_sb

echo "54. the restart record names the line it was made for"
new_sandbox stub
as_pi5_nvme "$KC3000"
b="$CUR_SB/boot/firmware"
run_bootstrap -- --standalone
cp "$b/cmdline.txt.before-morebees-nvme" "$b/cmdline.txt"     # the undo
restarted no                                                  # the Pi restarts from the old line
printf '%s  %s' "$PI5_LINE" "$NVME_ADDED" > "$b/cmdline.txt"  # the settings added by hand: another line
run_bootstrap -- --standalone
check "a record of another line is dropped: no claim that the Pi starts from elsewhere; exit 3, the plain reason" \
    eval 'rc_is 3 && out_hasnt "does not start from" && out_has "but this system did not start with them" && test ! -e "$(pending_file)"'
done_sb

echo "55. a restart that cannot be recorded: the stop says so"
new_sandbox stub
as_pi5_nvme "$KC3000"
mkdir -p "$(pending_file)"     # a folder where the record goes
run_bootstrap -- --standalone
check "the log says why the record could not be made" \
    eval 'grep -qF "the pending restart could not be recorded: $(pending_file) could not be written" "$(the_log)"'
check "exit 5, the settings added, and it says a run before the restart would not stop" \
    eval 'rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && out_has "could not record the restart it needs"'
done_sb

echo "56. --add-nvme-power-settings on a line it cannot change stops (3), like a drive known to disconnect"
for what in "a Windows line ending" "another value" "a bare --"; do
    fresh_sandbox
    as_pi5_nvme "$OTHER_DRIVE"
    case "$what" in
        "a Windows line ending") printf '%s\r\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt" ;;
        "another value") printf '%s pcie_aspm=force\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt" ;;
        "a bare --") printf '%s -- init_arg\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt" ;;
    esac
    keep_line
    run_bootstrap -- --standalone --add-nvme-power-settings
    check "$what: exit 3 before the installer, the line as it was, the flag given as the reason" \
        eval 'rc_is 3 && no_event "installer ran" && line_kept && out_has "They are wanted because --add-nvme-power-settings asked for them"'
    done_sb
done

echo "57. settings that are wanted but cannot be put in effect: what is wrong and why, then a question whether to go on without them"
for answer in y Enter; do
    fresh_sandbox
    as_pi5_nvme "$KC3000"
    printf '%s pcie_aspm=force\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
    keep_line
    if [ "$answer" = y ]; then printf 'y\n' > "$CUR_SB/tty"; else printf '\n' > "$CUR_SB/tty"; fi
    run_bootstrap -- --standalone
    check "$answer: it says what is wrong, why they are wanted and how to fix it, then asks" \
        eval 'out_has "sets pcie_aspm=force (needs pcie_aspm=off)" && out_has "They are wanted because this drive ($KC3000)" && out_has "so that it holds these, with no other value for them and all before any bare --: $NVME_ADDED" && out_has "Go on without them? Nothing on the boot line changes. [y/N]"'
    if [ "$answer" = y ]; then
        check "y: the line as it was, and the install goes on, exit 0; the answer is logged" \
            eval 'line_kept && rc_is 0 && event "installer ran" && grep -qF "go on without them; answer [y]: yes" "$(the_log)"'
    else
        check "Enter: stopped, exit 3, nothing changed or run" \
            eval 'line_kept && rc_is 3 && no_event "installer ran" && out_has "Stopped, as you answered. Nothing was changed."'
    fi
    done_sb
done
new_sandbox stub
as_pi5_nvme "$KC3000"
printf '%s\r\n' "$PI5_LINE" > "$CUR_SB/boot/firmware/cmdline.txt"
printf 'y\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone --non-interactive
check "--non-interactive with a terminal: not asked, exit 3, and it says why" \
    eval 'rc_is 3 && out_hasnt "Go on without them?" && out_has "since --non-interactive asks nothing" && no_event "installer ran"'
done_sb
fresh_sandbox
as_pi5_nvme "$KC3000"
run_bootstrap -- --standalone
restarted no
printf 'y\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "the settings on the line, but the Pi did not start with them: it says so, asks, and y goes on, exit 0" \
    eval 'out_has "it does not start from" && out_has "Go on without them?" && rc_is 0 && event "installer ran"'
done_sb

echo "58. a Ctrl+C while the restart is being recorded is held off, as is one during the move"
new_sandbox stub
as_pi5_nvme "$KC3000"
# mkdir stand-in, in this sandbox only: once the record of the change is in the
# log, its next call (the restart record's folder) sends SIGINT to the bootstrap.
cat > "$CUR_SB/bin/mkdir" <<'EOF'
#!/usr/bin/env bash
if [ ! -e "$STUB_DIR/interrupted" ] && grep -qs "NVMe power settings: changing" "$HOME"/.local/state/morebees/bootstrap-*.log; then
    : > "$STUB_DIR/interrupted"
    # The outermost bootstrap process: a subshell it forked has the same args.
    pid="$PPID" top=""
    while [ -n "$pid" ] && [ "$pid" != 1 ]; do
        if /bin/ps -o args= -p "$pid" 2>/dev/null | grep -q "bootstrap.sh"; then top="$pid"; fi
        pid="$(/bin/ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    done
    [ -z "$top" ] || kill -INT "$top"
fi
exec /bin/mkdir "$@"
EOF
chmod +x "$CUR_SB/bin/mkdir"
run_bootstrap -- --standalone
check "interrupted while the restart is recorded: the change goes through, exit 5, recorded" \
    eval 'test -e "$CUR_SB/interrupted" && rc_is 5 && line_is "$PI5_LINE $NVME_ADDED" && test -s "$(pending_file)"'
done_sb

echo "59. the running check names what runs instead of advising a restart"
for drive in "$OTHER_DRIVE" "$KC3000"; do
    installed_sandbox v0.4.9 no
    as_pi5_nvme "$drive"
    printf '%s %s' "$PI5_LINE" "$NVME_ADDED" > "$CUR_SB/boot/firmware/cmdline.txt"
    echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
    run_bootstrap -- --standalone --only 40
    check "$drive, the settings on the line but not in effect, MoreBees running: it names what runs, and no sudo reboot" \
        eval 'out_has "MoreBees is in use, and a restart would end it" && out_has "once what is running has finished and MoreBees is closed, restart the Pi" && out_hasnt "sudo reboot"'
    if [ "$drive" = "$OTHER_DRIVE" ]; then
        check "... a drive not on the list: the --only run goes on, exit 0" eval 'rc_is 0 && event "installer ran"'
    else
        check "... a drive known to disconnect: no terminal to ask on, exit 3" eval 'rc_is 3 && no_event "installer ran"'
    fi
    done_sb
done

echo "60. a GitHub CLI key that cannot be downloaded stops the run with a failure report"
if [ -x /usr/bin/gh ] || [ -x /bin/gh ]; then
    echo "  skip - this computer has gh in /usr/bin, which the sandbox's PATH cannot hide"
else
fresh_sandbox
rm -f "$CUR_SB/bin/gh"
cat > "$CUR_SB/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/events.log"
echo "curl: (5) Could not resolve proxy" >&2
exit 5
EOF
chmod +x "$CUR_SB/bin/curl"
run_bootstrap STUB_SUDO_PRETEND="install tee chmod" -- --standalone
check "exit 1, it says the key could not be downloaded, with the failure report" \
    eval 'rc_is 1 && out_has "could not download the GitHub CLI'"'"'s signing key." && out_has "bootstrap failure report" && no_event "installer ran"'
done_sb
fi

echo "61. a temporary file of this boot, another run's, is left alone"
new_sandbox stub
as_pi5_nvme "$KC3000"
printf 'another run at work' > "$CUR_SB/boot/firmware/cmdline.txt.morebees-new.0c1b0e1d.ABC123"
run_bootstrap -- --standalone
check "the change is made, and the other run's file is still there" \
    eval 'rc_is 5 && test -e "$CUR_SB/boot/firmware/cmdline.txt.morebees-new.0c1b0e1d.ABC123"'
done_sb

echo "62. the short command: install.sh downloads the pinned bootstrap, checks it and runs it"
if [ "$(tail -1 "$HERE/install.sh")" = '{ main "$@"; exit $?; }' ]; then
    t_ok "install.sh's last line is its single entry point, in braces"
else
    t_fail "install.sh's last line must be: { main \"\$@\"; exit \$?; }"
fi
FAKE_COMMIT=0123456789abcdef0123456789abcdef01234567
install_sandbox() {  # a sandbox where curl serves a stand-in bootstrap at FAKE_COMMIT, and install.sh pins it; sets CUR_SB
    CUR_SB="$(mktemp -d)"
    mkdir -p "$CUR_SB/bin" "$CUR_SB/tmp" "$CUR_SB/raw/$FAKE_COMMIT"
    : > "$CUR_SB/events.log"
    cp "$TEMPLATES/sha256sum" "$CUR_SB/bin/sha256sum"
    cat > "$CUR_SB/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/events.log"
out="" url=""
while [ $# -gt 0 ]; do
    case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac
done
src="$STUB_DIR/raw/${url#https://raw.githubusercontent.com/JConeLab/morebees-installer/}"
[ -f "$src" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
cp "$src" "$out"
EOF
    cat > "$CUR_SB/raw/$FAKE_COMMIT/bootstrap.sh" <<'EOF'
#!/usr/bin/env bash
# One [arg] per argument; with none, printf would still print one "[]".
{ printf 'args:'; for a in "$@"; do printf ' [%s]' "$a"; done; printf '\n'
  printf 'ref: %s\n' "${RSO_GIT_REF:-}"
  first=""; IFS= read -r first || true
  printf 'stdin: %s\n' "${first:-<nothing>}"; } > "$STUB_DIR/bootstrap_ran.txt"
exit "${FAKE_RC:-0}"
EOF
    chmod +x "$CUR_SB"/bin/*
    sed -E -e "s/^MB_PIN_COMMIT=\"[0-9a-f]{40}\"$/MB_PIN_COMMIT=\"$FAKE_COMMIT\"/" \
        -e "s/^MB_PIN_SHA256=\"[0-9a-f]{64}\"$/MB_PIN_SHA256=\"$(sha_of "$CUR_SB/raw/$FAKE_COMMIT/bootstrap.sh")\"/" \
        "$HERE/install.sh" > "$CUR_SB/install.sh"
}
run_install() {  # run_install [VAR=value ...] -- <shell command>: in the sandbox, as a terminal would run it
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    if [ "${1:-}" = "--" ]; then shift; fi
    ( cd "$CUR_SB" && env -i HOME="$CUR_SB" PATH="$CUR_SB/bin:/usr/bin:/bin" STUB_DIR="$CUR_SB" \
          TMPDIR="$CUR_SB/tmp" MB_TTY="$CUR_SB/tty" ${envs[@]+"${envs[@]}"} "$BASH" -c "$1" >"$CUR_SB/out.txt" 2>&1 )
    echo $? > "$CUR_SB/rc.txt"
}
install_sandbox
printf 'an answer typed at the terminal\n' > "$CUR_SB/tty"
run_install FAKE_RC=5 -- '{ cat install.sh; echo "echo REST-OF-THE-PIPE"; } | RSO_GIT_REF=v9.9.9 bash -s -- --standalone --only 90'
check "piped, with options and a variable: the bootstrap gets both, and the terminal as its input" \
    eval 'grep -qxF "args: [--standalone] [--only] [90]" "$CUR_SB/bootstrap_ran.txt" && grep -qxF "ref: v9.9.9" "$CUR_SB/bootstrap_ran.txt" && grep -qxF "stdin: an answer typed at the terminal" "$CUR_SB/bootstrap_ran.txt"'
check "... its status is the line's, nothing after install.sh's last line runs, and the temporary file is gone" \
    eval 'rc_is 5 && out_hasnt "REST-OF-THE-PIPE" && test -z "$(ls -A "$CUR_SB/tmp")"'
check "... and it was downloaded at the pinned commit" \
    event "https://raw.githubusercontent.com/JConeLab/morebees-installer/$FAKE_COMMIT/bootstrap.sh"
done_sb
install_sandbox
run_install -- '{ cat install.sh; echo "the rest of the pipe"; } | bash'
check "no terminal: the bootstrap reads nothing, not the rest of the pipe, and runs with no options" \
    eval 'rc_is 0 && grep -qxF "args:" "$CUR_SB/bootstrap_ran.txt" && grep -qxF "stdin: <nothing>" "$CUR_SB/bootstrap_ran.txt"'
done_sb
install_sandbox
printf 'echo tampered\n' >> "$CUR_SB/raw/$FAKE_COMMIT/bootstrap.sh"
run_install -- 'cat install.sh | bash'
check "a download that does not match the pin: exit 1, it says so, and nothing ran" \
    eval 'rc_is 1 && out_has "does not match its pinned SHA-256; nothing was run." && test ! -e "$CUR_SB/bootstrap_ran.txt" && test -z "$(ls -A "$CUR_SB/tmp")"'
done_sb
install_sandbox
rm "$CUR_SB/raw/$FAKE_COMMIT/bootstrap.sh"
run_install -- 'cat install.sh | bash'
check "a download that fails: exit 1, it says so, and nothing ran" \
    eval 'rc_is 1 && out_has "could not download bootstrap.sh at commit 0123456; nothing was run." && out_has "Check this computer'"'"'s internet connection, then run the same command again." && test ! -e "$CUR_SB/bootstrap_ran.txt"'
done_sb
install_sandbox
size="$(wc -c <"$CUR_SB/install.sh" | tr -d ' ')"
# The last line, { main "$@"; exit $?; }, is 24 bytes with its newline: cut
# before it, after "{ main ", after "{ main "$@"; ", and before its brace.
for n in 200 800 $((size - 24)) $((size - 17)) $((size - 11)) $((size - 2)); do
    : > "$CUR_SB/events.log"
    run_install -- "head -c $n install.sh | bash"
    check "install.sh cut short at $n of $size bytes: nothing downloaded and nothing run" \
        eval 'no_event "curl" && test ! -e "$CUR_SB/bootstrap_ran.txt"'
done
done_sb

echo "63. --only=<k> and --skip-phase=<k> reach the installer or wizard as two words"
installed_sandbox v0.4.9 no
run_bootstrap -- --standalone --only=75
check "an installed Pi: exit 0, its installer ran" eval 'rc_is 0 && event "installer ran"'
check "... with --only and 75 as two arguments" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--only arg=75 "
check "... and the log names them as forwarded" \
    grep -qF "arguments for the installer: --only 75" "$(the_log)"
done_sb
installed_sandbox v0.4.9 no
run_bootstrap -- --standalone --only=camera --skip-phase=20 --verbose
check "each = form split, the other options as given, in order" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--only arg=camera arg=--skip-phase arg=20 arg=--verbose "
done_sb
fresh_sandbox
run_bootstrap -- --standalone --skip-phase=20
check "a new Pi: exit 0" rc_is 0
check "... the installer gets --skip-phase and 20 as two arguments" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--skip-phase arg=20 "
done_sb
fresh_sandbox
run_bootstrap -- --terminal --only=1,4,5 --skip-phase=6
check "the terminal role: the wizard ran" event "wizard ran"
check "... with --only 1,4,5 and --skip-phase 6 as two arguments each" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--only arg=1,4,5 arg=--skip-phase arg=6 "
done_sb
installed_sandbox v0.4.9 no
run_bootstrap -- --standalone --only=
check "an empty --only= is passed on as given, so the installer still refuses it" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--only= "
done_sb
installed_sandbox v0.4.9 no
touch "$CUR_SB/rigcam_active"
run_bootstrap STUB_RIGCAM=open -- --standalone --only=camera
check "--only=camera while the recorder has a session open: exit 3, the installer not run" \
    eval 'rc_is 3 && out_has "has a session open" && no_event "installer ran"'
done_sb

# --- 64 to 74: the key registrar, from the bootstrap's side ---------------------

echo "64. a new Pi installed by someone who is not an admin: the key registrar adds the key"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_DEPLOYKEY_RC=1 STUB_GH_REVOKES=1 STUB_REGISTRAR=approve \
    STUB_REGISTRAR_AFTER=3 STUB_HOSTNAME=lab-pi-07.example.org -- --standalone
check "exit 0" rc_is 0
check "one key request, in the installer repository" \
    eval 'test "$(grep -c "^gh issue create " "$CUR_SB/events.log")" = 1 && test "$(cat "$CUR_SB/issue_repo")" = JConeLab/morebees-installer'
check "titled with the host name, without its domain" test "$(cat "$CUR_SB/issue_title")" = "deploy key: lab-pi-07"
check "the public key is the body, and nothing else" cmp -s "$CUR_SB/issue_body" "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
check "the registrar is asked first, and the person's own sign-in adds nothing" no_event "gh repo deploy-key"
check "it waited for the answer, looking until the request closed" test "$(cat "$CUR_SB/issue_views")" = 3
check "then checked the key a second time" test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 2
check "says the request is public, and what it shows" out_has "It is public and shows your GitHub name,"
check "names the request, and how long it waits" \
    eval 'out_has "request opened: https://github.com/JConeLab/morebees-installer/issues/42" && out_has "waiting for the registrar'"'"'s answer (up to 2 seconds)"'
check "the key works: signed out before the installer ran" before "gh auth logout" "installer ran"
check "a plain sign-out: the App's key does not hang on this token" no_event "--no-revoke"
check "... which this gh revokes, and says so" out_has "This version of gh also revoked the sign-in token on GitHub."
check "updates arrive inside the app" out_has "Future updates arrive inside the app."
check "the log names the request" \
    eval 'grep -qF "key request opened: https://github.com/JConeLab/morebees-installer/issues/42 (computer lab-pi-07)" "$(the_log)"'
done_sb

echo "65. the registrar does not answer in time: the install goes on, and the session leaves after it"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=none -- --standalone
check "exit 0" rc_is 0
check "says no answer came, and where the request stays open" \
    out_has "the key registrar did not answer within 2 seconds; the request stays open: https://github.com/JConeLab/morebees-installer/issues/42"
check "looked more than once" eval 'test "$(cat "$CUR_SB/issue_views")" -gt 1'
check "then tried the person's own sign-in, which a non-admin's cannot do" \
    eval 'before "gh issue view" "gh repo deploy-key" && out_has "adding the key with your own sign-in instead (that needs admin rights on"'
check "the key was not checked again" test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 1
check "how to finish once the request is answered" \
    eval 'out_has "Once the key request above is answered, or a repository admin has added the" && out_has "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current  # once the install has finished"'
check "the Pi fetches through its key, so the session leaves after the installer; no update promise" \
    eval 'out_has "so this run signs the session out." && before "installer ran" "gh auth logout" && out_hasnt "Future updates arrive inside the app."'
check "no close reason to read: the request never closed" no_event "gh api repos/JConeLab/morebees-installer"
done_sb

echo "66. the registrar closes the request without a key: the person is sent to its answer"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=refuse -- --standalone
check "exit 0" rc_is 0
check "the key was checked again after the answer" test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 2
check "read the close reason, which says the registrar refused" \
    event "gh api repos/JConeLab/morebees-installer/issues/42 --jq .state_reason"
check "so the admin's own sign-in was tried" event "gh repo deploy-key"
check "points to the answer, which says why" \
    out_has "The key registrar did not confirm the key: its answer at https://github.com/JConeLab/morebees-installer/issues/42 says why."
check "the session leaves after the installer, no update promise" \
    eval 'out_has "so this run signs the session out." && before "installer ran" "gh auth logout" && out_hasnt "Future updates arrive inside the app."'
done_sb

echo "67. RSO_KEY_REGISTRAR=0: no request; an admin adds the key, as before"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "exit 0" rc_is 0
check "no request opened" no_event "gh issue"
check "says the registrar is off" out_has "the key registrar is off (RSO_KEY_REGISTRAR=0)."
check "asks for an admin" out_has "Send the public key printed above to a repository admin, then re-run:"
done_sb

echo "68. a request that cannot be opened: an admin adds the key, as before"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 STUB_GH_ISSUE_CREATE_RC=1 -- --standalone
check "exit 0" rc_is 0
check "says so" out_has "could not open the key request in JConeLab/morebees-installer."
check "nothing to wait for" no_event "gh issue view"
check "asks for an admin" out_has "Send the public key printed above to a repository admin, then re-run:"
done_sb

echo "69. RSO_KEY_REGISTRAR_REPO sends the request elsewhere; an odd host name is made safe"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=approve RSO_KEY_REGISTRAR_REPO=someone/registrar-test \
    "STUB_HOSTNAME=pi 5 (lab)" -- --standalone
check "the request went to that repository" test "$(cat "$CUR_SB/issue_repo")" = someone/registrar-test
check "the name holds only letters, digits, ., _ and -" test "$(cat "$CUR_SB/issue_title")" = "deploy key: pi-5--lab-"
done_sb

echo "70. a gh that revokes on sign-out: an admin's sign-in that added the key, after the registrar gave none, is kept"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_REGISTRAR=none -- --standalone
check "exit 0" rc_is 0
check "the registrar was asked first, then the admin's own sign-in added the key" \
    eval 'before "gh issue create" "gh repo deploy-key" && out_has "deploy key registered on JConeLab/MoReBeES with your sign-in"'
check "signed out with --no-revoke" event "gh auth logout --hostname github.com --no-revoke"
check "the token stays valid on GitHub, and revoking gh's access there deletes keys: said" \
    eval 'out_has "The sign-in token stays valid on GitHub, unused, until GitHub revokes it after a year without use." && out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"'
check "and revoking it would delete the key: said" \
    out_has "That sign-in added this computer's deploy key, so revoking it deletes the key, and GitHub"
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "the registrar off: no request, and the admin's own sign-in adds the key" \
    eval 'no_event "gh issue create" && event "gh repo deploy-key"'
check "a gh without --no-revoke: a plain sign-out" \
    eval 'event "gh auth logout --hostname github.com" && no_event "--no-revoke"'
check "... and the same warning" out_has "That sign-in added this computer's deploy key, so revoking it deletes the key, and GitHub"
done_sb

echo "71. a gh that revokes on sign-out: a sign-in this run did not create is not revoked"
fresh_sandbox
touch "$CUR_SB/gh_session"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 -- --standalone
check "exit 0" rc_is 0
check "the key already worked: neither route was needed" eval 'no_event "gh repo deploy-key" && no_event "gh issue create"'
check "signed out with --no-revoke" event "gh auth logout --hostname github.com --no-revoke"
check "says why" out_has "this run did not create that sign-in, so it signed out without revoking it"
done_sb

echo "72. a gh that revokes on sign-out: this run's own sign-in, which added no key, is revoked"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 -- --standalone
check "exit 0" rc_is 0
check "a plain sign-out" eval 'event "gh auth logout --hostname github.com" && no_event "--no-revoke"'
check "says gh revokes the token" out_has "This version of gh also revoked the sign-in token on GitHub."
done_sb

echo "73. a Pi that has MoreBees, whose key no longer works, set up again by a non-admin"
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.0 STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=approve -- --standalone
check "exit 0" rc_is 0
check "one key request" test "$(grep -c "^gh issue create " "$CUR_SB/events.log")" = 1
check "the key checked twice, against the temporary copy only" \
    eval 'test "$(grep -c "deploy-key setup --repo $CUR_SB/home/.cache/morebees/build\." "$CUR_SB/events.log")" = 2 && test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 2'
check "signed out before the installer ran" before "gh auth logout" "installer ran"
check "the target installer ran" call_has "RSO_GIT_REF=v0.5.0"
done_sb

echo "74. the terminal role: the registrar's key works, and the session goes after the wizard"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=approve -- --terminal
check "exit 0, one key request" eval 'rc_is 0 && test "$(grep -c "^gh issue create " "$CUR_SB/events.log")" = 1'
check "signed out after the wizard ran" before "wizard ran" "gh auth logout"
done_sb

# --- 75 to 84: the key registrar's workflow and script ---------------------------

echo "75. the registrar adds a well-formed request's key, read-only, for an account that can read the app repository"
reg_sandbox
run_registrar --
check "exit 0" rc_is 0
check "asked, with the App's token, whether the author can read the app repository" \
    api_has "app GET repos/JConeLab/MoReBeES/collaborators/alice/permission"
check "looked for the key among the deploy keys first" \
    api_order "app GET repos/JConeLab/MoReBeES/keys?per_page=100" "app POST repos/JConeLab/MoReBeES/keys"
check "added the key with the App's token, read-only" \
    eval 'api_has "app POST repos/JConeLab/MoReBeES/keys" && field_has "POST repos/JConeLab/MoReBeES/keys: read_only=true"'
check "the key without its comment" field_has "POST repos/JConeLab/MoReBeES/keys: key=ssh-ed25519 $KEY_BLOB"
check "titled with the computer, the date, the author and the issue" \
    field_has "POST repos/JConeLab/MoReBeES/keys: title=MoreBees lab-pi-07 read-only (2026-12-02, alice, installer issue #7)"
check "answered, closed as completed and locked, with the workflow's own token" answered completed
check "the answer says registered, with the key's fingerprint" \
    eval 'comment_has "Registered: the read-only deploy key for \`lab-pi-07\`" && comment_has "$KEY_FP"'
check "the log names the computer and the fingerprint" out_has "computer lab-pi-07, key $KEY_FP"
check "the log holds no token, and nothing else of the body" \
    eval 'out_hasnt app-token && out_hasnt issues-token && out_hasnt "$KEY_BLOB" && out_hasnt morebees-deploy'
done_sb

echo "76. the body may come with blank lines, carriage returns, spaces and a comment"
reg_sandbox
run_registrar "ISSUE_BODY=$(printf '\r\n\r\n  %s  \r\n\r\n' "$KEY_PUB")" --
check "registered" eval 'rc_is 0 && api_has "app POST repos/JConeLab/MoReBeES/keys" && answered completed'
done_sb

echo "77. a malformed key is refused, without looking up its author or adding a key; an issue that is not a request is left alone"
reg_sandbox
long="$(printf '%064d' 0 | tr 0 a)"
bad_len="AAAAC3NzaC1lZDI1NTE5AAAAJ${KEY_BLOB:25}"
i=0
for body in "" \
             "$KEY_PUB
$KEY_PUB" \
             "$KEY_PUB
please add this key" \
             "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC7" \
             "ssh-ed25519 ${KEY_BLOB:0:67}" \
             "ssh-ed25519 $bad_len"; do
    i=$((i + 1))
    : > "$CUR_SB/api.log"
    : > "$CUR_SB/api_fields.log"
    rm -f "$CUR_SB/comment.txt"
    run_registrar "ISSUE_BODY=$body" --
    check "malformed key $i: exit 0, refused (closed as not planned, locked)" eval 'rc_is 0 && answered not_planned'
    check "malformed key $i: the answer says the body is not one ed25519 public key" comment_has "is not one ed25519 public key"
    check "malformed key $i: no permission lookup, no key added" \
        eval '! grep -q "collaborators" "$CUR_SB/api.log" && ! grep -q "/keys" "$CUR_SB/api.log"'
done
i=0
for title in "Deploy key: lab-pi-07" "deploy key: lab pi" "deploy key: " "deploy key: $long" "deploy keys: lab-pi-07" ""; do
    i=$((i + 1))
    : > "$CUR_SB/api.log"
    run_registrar "ISSUE_TITLE=$title" --
    check "not a request $i: exit 0, left alone (no call at all)" eval 'rc_is 0 && test ! -s "$CUR_SB/api.log"'
    check "not a request $i: the log says so" out_has "not a key request"
done
: > "$CUR_SB/api.log"
SECONDS=0
run_registrar "ISSUE_BODY=a$(printf '%65000s' '')
b" --
secs=$SECONDS
check "a body of 65,000 characters is refused at once, unparsed ($secs s)" eval 'rc_is 0 && answered not_planned && test "$secs" -le 5'
done_sb

echo "78. an account that cannot read the app repository is refused, and no key is added"
reg_sandbox
run_registrar STUB_PERMISSION=none --
check "exit 0, refused: closed as not planned and locked" eval 'rc_is 0 && answered not_planned'
check "the answer says the account cannot read the app repository" \
    comment_has "this GitHub account cannot read the MoreBees app repository"
check "no deploy key looked up or added" eval '! grep -q "/keys" "$CUR_SB/api.log"'
done_sb
reg_sandbox
run_registrar "ISSUE_AUTHOR=octo[bot]" --
check "an author that is not a user account: refused before any lookup" \
    eval 'rc_is 0 && answered not_planned && ! grep -q "collaborators" "$CUR_SB/api.log"'
done_sb

echo "79. every level that can read the repository is accepted"
for p in read triage write maintain admin; do
    reg_sandbox
    run_registrar "STUB_PERMISSION=$p" --
    check "permission $p: registered" eval 'rc_is 0 && api_has "app POST repos/JConeLab/MoReBeES/keys"'
    done_sb
done

echo "80. a key that is a deploy key already: nothing is added, and the answer says so"
reg_sandbox
echo "ssh-ed25519 $KEY_BLOB" > "$CUR_SB/keys"
run_registrar --
check "exit 0, closed as completed" eval 'rc_is 0 && answered completed'
check "nothing added" eval '! api_has "app POST repos/JConeLab/MoReBeES/keys"'
check "the answer says it was there already" comment_has "Already registered: the key for \`lab-pi-07\`"
done_sb

echo "81. GitHub calls the key in use: added a moment ago, or used elsewhere"
reg_sandbox
run_registrar STUB_POST=race --
check "added between the look and the add: closed as already registered" \
    eval 'rc_is 0 && answered completed && comment_has "Already registered"'
done_sb
reg_sandbox
run_registrar STUB_POST=inuse --
check "in use elsewhere: refused, and the answer says to make a new key" \
    eval 'rc_is 0 && answered not_planned && comment_has "already in use (by another repository or an account)"'
done_sb

echo "82. a failure before an answer leaves the issue to the workflow's last step"
for stub in STUB_PERMISSION=error STUB_KEYS_RC=1 STUB_POST=error APP_TOKEN=; do
    reg_sandbox
    run_registrar "$stub" --
    check "$stub: exit 1, the issue untouched" eval 'rc_is 1 && ! grep -q "^issues " "$CUR_SB/api.log"'
    done_sb
done

echo "83. --failed: an open request gets an answer with the run's link; a closed one keeps its own"
reg_sandbox
run_registrar RUN_URL=https://github.com/JConeLab/morebees-installer/actions/runs/123 -- --failed
check "exit 0, closed as not planned and locked" eval 'rc_is 0 && answered not_planned'
check "the answer says the computer stops waiting, and links the run" \
    comment_has "could not finish this request, so the computer that asked stops waiting and falls back to asking a lab admin. A lab admin can see in the run what happened, and whether the key was added: https://github.com/JConeLab/morebees-installer/actions/runs/123"
check "the App's token is not used" eval '! grep -q "^app " "$CUR_SB/api.log"'
done_sb
reg_sandbox
run_registrar STUB_ISSUE_STATE=closed -- --failed
check "an issue closed already: exit 0, nothing posted" eval 'rc_is 0 && ! grep -q "comments" "$CUR_SB/api.log"'
done_sb
reg_sandbox
run_registrar "ISSUE_TITLE=Deploy key: why does it fail?" -- --failed
check "an issue that is not a request: exit 0, left alone (no call at all)" eval 'rc_is 0 && test ! -s "$CUR_SB/api.log"'
done_sb
reg_sandbox
run_registrar STUB_LOCK_RC=1 --
check "a lock that fails: answered and closed all the same, exit 0" \
    eval 'rc_is 0 && field_has "PATCH repos/JConeLab/morebees-installer/issues/7: state_reason=completed"'
done_sb

echo "84. the workflow: run for new issues only, every action pinned, the issue only through env"
WF="$HERE/.github/workflows/register-deploy-key.yml"
check "triggered by issues opened, and by nothing else" \
    eval 'grep -q "^  issues:$" "$WF" && grep -q "^    types: \[opened\]$" "$WF" && test "$(sed -n "/^on:/,/^[a-z]/p" "$WF" | grep -c "^  [a-z_]*:$")" = 1'
# Quoted, because a plain YAML value cannot hold ": " (CI's actionlint checks the file).
check "only for a title that starts \"deploy key: \"" \
    grep -qF "if: \"startsWith(github.event.issue.title, 'deploy key: ')\"" "$WF"
check "the workflow's own token may read the code and write issues, nothing more" \
    eval 'test "$(sed -n "/^permissions:/,/^[a-z]/p" "$WF" | grep -c "^  ")" = 2 && grep -q "^  contents: read$" "$WF" && grep -q "^  issues: write$" "$WF"'
check "the job uses the key-registrar environment" grep -q "^    environment: key-registrar$" "$WF"
check "every action pinned to a full commit" \
    eval '! grep -E "uses:" "$WF" | grep -vqE "uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}( |$)"'
check "no expression inside a run line" eval '! grep -E "^ *run:" "$WF" | grep -qF "\${{"'
check "the App's token: the app repository only, with two permissions" \
    eval 'grep -q "^          repositories: MoReBeES$" "$WF" && grep -q "^          permission-administration: write$" "$WF" && grep -q "^          permission-metadata: read$" "$WF" && test "$(grep -c "permission-" "$WF")" = 2'
check "the request is answered when a step fails, runs out of time or is cancelled" \
    eval 'grep -q "^        if: failure() || cancelled()$" "$WF" && grep -q "^        timeout-minutes: 3$" "$WF" && grep -A 9 "if: failure() || cancelled()" "$WF" | grep -qF "ISSUE_TITLE: \${{ github.event.issue.title }}"'
check "every path in the repository has code owners" \
    grep -qE '^\* +@[A-Za-z0-9-]+' "$HERE/.github/CODEOWNERS"

# --- 85 to 91: the key registrar: sign-out and the request's edge cases ----------

echo "85. a revoking sign-out that fails: the token still leaves the computer, and the run says it is still valid"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_GH_REVOKE_FAILS=1 -- --standalone
check "exit 0" rc_is 0
check "a plain sign-out first, then one with --no-revoke" \
    before "gh auth logout --hostname github.com" "gh auth logout --hostname github.com --no-revoke"
check "the session is gone from the computer" test ! -e "$CUR_SB/gh_session"
check "says the token is still valid on GitHub, and what revoking gh's access there deletes" \
    eval 'out_has "gh could not revoke the sign-in token on GitHub, so it is still valid there, unused." && out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"'
check "never says it was revoked" out_hasnt "also revoked the sign-in token"
done_sb

echo "86. a sign-out that leaves the session: said, with how to remove it"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
cat > "$CUR_SB/bin/gh.real" < "$CUR_SB/bin/gh"
chmod +x "$CUR_SB/bin/gh.real"
# A gh whose logout does nothing: the session survives every sign-out.
printf '#!/usr/bin/env bash\nif [ "$1 $2" = "auth logout" ]; then echo "gh $*" >> "$STUB_DIR/events.log"; exit 0; fi\nexec "$(dirname "$0")/gh.real" "$@"\n' > "$CUR_SB/bin/gh"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0" rc_is 0
check "says the sign-in is still on the computer, with the command" \
    eval 'out_has "the GitHub sign-in could not be removed from this computer." && out_has "Remove it with: gh auth logout --hostname github.com"'
check "never says it signed out" out_hasnt "signed your GitHub account out of this computer"
done_sb

echo "87. a key that does not work yet, on a Pi that fetches through it: the session leaves, never revoking a token that added the key"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "exit 0, the session leaves after the installer" \
    eval 'rc_is 0 && out_hasnt "keeping your GitHub session" && before "installer ran" "gh auth logout"'
check "the admin's sign-in added the key: signed out with --no-revoke only, so the key stays" \
    eval 'event "gh auth logout --hostname github.com --no-revoke" && ! grep -qx "gh auth logout --hostname github.com" "$CUR_SB/events.log"'
check "and says that revoking that sign-in deletes the key, as GitHub does after a year unused" \
    eval 'out_has "That sign-in added this computer'"'"'s deploy key, so revoking it deletes the key, and GitHub" && out_has "itself revokes a sign-in after a year without use: replace the key with one the key"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=none -- --standalone
check "no key added by the session: a plain sign-out, which this gh revokes" \
    eval 'event "gh auth logout --hostname github.com" && no_event "--no-revoke" && out_has "This version of gh also revoked the sign-in token on GitHub."'
done_sb

echo "88. a token from GH_TOKEN: no sign-out advice that gh would refuse"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "exit 0" rc_is 0
check "says this run did not store the token, and gives no gh auth logout" \
    eval 'out_has "the GitHub token came from GH_TOKEN or GITHUB_TOKEN; this run did not store it on this computer." && out_hasnt "sign it out with" && no_event "gh auth logout"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "beside a sign-in stored here, on a Pi that fetches through its key: that sign-in is signed out, the token set aside" \
    eval 'rc_is 0 && event "gh auth logout --hostname github.com" && test ! -e "$CUR_SB/gh_session" && gh_helpers_gone'
check "... and the run says why, and that this gh does not revoke its token" \
    eval 'out_has "nothing on this computer fetches through the GitHub session stored here, so this run signs it out." && out_has "This gh does not revoke its token when it signs out; GitHub revokes it after a year without use."'
done_sb

echo "89. a key GitHub calls in use: the reason, and where to read what to do"
IN_USE_ERR="STUB_GH_DEPLOYKEY_ERR=HTTP 422: Validation Failed (https://api.github.com/repos/JConeLab/RenAndStimPi/keys)
key is already in use"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 STUB_REGISTRAR=refuse "$IN_USE_ERR" -- --standalone
check "the registrar refused, then the admin's own sign-in was told the key is in use: exit 0" \
    eval 'rc_is 0 && before "gh issue create" "gh repo deploy-key"'
check "says the key is in use, and where to read what to do" \
    eval 'out_has "GitHub says this computer'"'"'s key is already in use" && out_has "see \"A key that is in use"'
done_sb
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 "$IN_USE_ERR" -- --standalone
check "the registrar off: no request, and the same reason" \
    eval 'rc_is 0 && no_event "gh issue create" && out_has "GitHub says this computer'"'"'s key is already in use"'
done_sb

echo "90. RSO_KEY_REGISTRAR=false, no or off also turn the request off"
for v in false No OFF; do
    fresh_sandbox
    run_bootstrap STUB_GH_DEPLOYKEY_RC=1 "RSO_KEY_REGISTRAR=$v" -- --standalone
    check "RSO_KEY_REGISTRAR=$v: no request" eval 'rc_is 0 && no_event "gh issue" && out_has "the key registrar is off"'
    done_sb
done

echo "91. a request gh does not name: no waiting, the admin route"
fresh_sandbox
run_bootstrap STUB_GH_DEPLOYKEY_RC=1 STUB_GH_ISSUE_CREATE_NOURL=1 -- --standalone
check "exit 0, said, and no waiting" \
    eval 'rc_is 0 && out_has "but gh did not name it." && no_event "gh issue view" && out_has "Send the public key printed above to a repository admin"'
done_sb

# --- 92 to 97: after the review of release 5 --------------------------------------

echo "92. the registrar registered the key, but it does not work from here: no admin add, and the run says so"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=approve -- --standalone
check "exit 0" rc_is 0
check "read the request's close reason" event "gh api repos/JConeLab/morebees-installer/issues/42 --jq .state_reason"
check "the key is on the app repository: the person's own sign-in is not tried" no_event "gh repo deploy-key"
check "says the registrar registered it, and what may be wrong" \
    eval 'out_has "the key registrar registered this computer'"'"'s key (https://github.com/JConeLab/morebees-installer/issues/42), but it does" && out_has "network blocks outbound ssh port 22. Nothing more is needed from an admin."'
check "never says it could not register the key, or that the key is in use" \
    eval 'out_hasnt "could not register the deploy key automatically" && out_hasnt "already in use"'
check "the command to check again names the release" \
    out_has "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current  # once the install has finished"
check "says that steps for adding the key, if that command prints them, are not needed" \
    out_has "(if it prints steps for adding the key, skip them: the key is there)"
check "no put-back caution: the release is built later from the checkout, which fetches through the key" \
    out_hasnt "put the release back with"
check "the session leaves after the installer, revoked: the App's key does not hang on it" \
    eval 'before "installer ran" "gh auth logout --hostname github.com" && no_event "--no-revoke" && out_has "This version of gh also revoked the sign-in token on GitHub."'
check "no claim that it updates with its own deploy key" out_hasnt "(it updates with its own deploy key)"
done_sb

echo "93. an add with the person's own sign-in that fails without GitHub refusing it: the key may exist, so the token is not revoked"
for run in 'EOF|1' '502|1' 'EOF|0'; do
    case "${run%|*}" in
        EOF) err='Post "https://api.github.com/repos/JConeLab/RenAndStimPi/keys": EOF' ;;
        502) err='HTTP 502: Bad Gateway (https://api.github.com/repos/JConeLab/RenAndStimPi/keys)' ;;
    esac
    revokes="${run#*|}"
    fresh_sandbox
    run_bootstrap STUB_MAKE_LAYOUT=1 "STUB_GH_REVOKES=$revokes" STUB_GH_DEPLOYKEY_RC=1 "STUB_GH_DEPLOYKEY_ERR=$err" \
        RSO_KEY_REGISTRAR=0 -- --standalone
    check "${run%|*}, gh revokes=$revokes: exit 0, and says the key may be there, tied to the sign-in" \
        eval 'rc_is 0 && out_has "Adding it with your own sign-in failed without GitHub refusing it, so the key may be on" && out_has "JConeLab/MoReBeES already, tied to your sign-in: if it is there, replace it with one the key"'
    if [ "$revokes" = 1 ]; then
        check "${run%|*}: signed out with --no-revoke only" \
            eval 'event "gh auth logout --hostname github.com --no-revoke" && ! grep -qx "gh auth logout --hostname github.com" "$CUR_SB/events.log"'
        check "${run%|*}: says why the sign-in was not revoked" \
            out_has "(adding the key with that sign-in failed without GitHub refusing it, so the key may exist:"
    fi
    done_sb
done

echo "94. a close reason that cannot be read: the person's own sign-in is tried, as before"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=approve STUB_REGISTRAR_REASON=error -- --standalone
check "exit 0" rc_is 0
check "the person's own sign-in was tried after the answer" before "gh api repos/" "gh repo deploy-key"
check "the log says the reason is unknown, not the error's text" \
    eval 'grep -qF "(reason unknown)" "$(the_log)" && ! grep -qF "rate limit" "$(the_log)"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=approve STUB_REGISTRAR_REASON=error \
    STUB_GH_DEPLOYKEY_RC=1 -- --standalone
check "and when that add fails too: names the answer, and both possible causes" \
    eval 'rc_is 0 && out_has "The key registrar answered at https://github.com/JConeLab/morebees-installer/issues/42, but the key does not work from" && out_has "here yet: its answer there says why, or this network blocks outbound ssh port 22."'
done_sb

echo "95. a release without the key script fetches over HTTPS: the session stays, with the advice"
for revokes in 0 1; do
    fresh_sandbox
    sgit -C "$CUR_SB/src" rm -q scripts/setup_terminal_deploy_key.sh
    sgit -C "$CUR_SB/src" commit -q -m "release v0.5.0"
    sgit -C "$CUR_SB/src" tag -a -m v0.5.0 v0.5.0
    sgit -C "$CUR_SB/src" push -q "$CUR_SB/remote.git" main refs/tags/v0.5.0
    run_bootstrap "STUB_GH_REVOKES=$revokes" STUB_MAKE_LAYOUT=1 -- --standalone
    check "gh revokes=$revokes: v0.5.0, which has no key script, installed" \
        eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_has "this release has no deploy-key setup script, so this run sets up no deploy key."'
    check "gh revokes=$revokes: the session stays, and says why" \
        eval 'out_has "keeping your GitHub session: this computer fetches over HTTPS, and its updates use it." && no_event "gh auth logout"'
    check "gh revokes=$revokes: the sign-out command" \
        out_has "When you no longer need it, sign it out with: gh auth logout --hostname github.com"
    check "gh revokes=$revokes: no command to point the release at a key that does not exist" \
        out_hasnt "point the release at it"
    if [ "$revokes" = 1 ]; then
        check "a gh that revokes: says so" out_has "(this gh also revokes its token on GitHub)"
    else
        check "an older gh: the token stays valid, and what revoking gh's access there deletes" \
            eval 'out_has "(this gh leaves its token valid on GitHub, unused, until GitHub revokes it after a year without use)" && out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"'
    fi
    done_sb
done

echo "96. an installed Pi whose key fails, stopped at the guidance card: signed out, with no claim about its key"
installed_sandbox v0.4.9 no
add_release v0.5.0-rc.2 no
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.0-rc.2 -- --standalone
check "exit 3 at the card, after a sign-in" eval 'rc_is 3 && out_has "Reinstalling it needs a release" && event "gh auth login"'
check "signed out, without saying it updates with its own deploy key" \
    eval 'out_has "signed your GitHub account out of this computer." && out_hasnt "(it updates with its own deploy key)"'
done_sb

echo "97. CI: the actionlint gate also runs after another gate failed"
check "the actionlint install step runs unless the job was cancelled" \
    eval 'grep -A2 -F "name: Install actionlint 1.7.12" "$HERE/.github/workflows/ci.yml" | grep -qF "if: \${{ !cancelled() }}"'
check "the gate runs unless the job was cancelled, once actionlint is installed" \
    grep -qF "if: \${{ !cancelled() && steps.actionlint.outcome == 'success' }}" "$HERE/.github/workflows/ci.yml"

echo "98. a release folder that fetches over HTTPS, and a key that does not work: the session stays"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git \
    STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "exit 0, the session stays, and says why" \
    eval 'rc_is 0 && out_has "keeping your GitHub session: this computer fetches over HTTPS, and its updates use it." && no_event "gh auth logout"'
check "the release's origin is left as it was" \
    test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = https://github.com/JConeLab/RenAndStimPi.git
check "once the key works, point the release at it, then sign out; no set-up command at the end" \
    eval 'out_has "Once the deploy key works, point the release at it with:" && out_has "git ls-remote git@github-rso:JConeLab/RenAndStimPi.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_has "Then sign the session out with:" && out_hasnt "When you no longer need it" && out_hasnt "Set the key up with:"'
done_sb

echo "99. a key file and no release folder, and the key does not work: the session leaves"
fresh_sandbox
run_bootstrap STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "no ~/rso/current: the checkout this run made decides" test ! -e "$CUR_SB/home/rso/current"
check "exit 0, signed out after the installer" \
    eval 'rc_is 0 && out_has "so this run signs the session out." && before "installer ran" "gh auth logout"'
done_sb

echo "100. a new install whose release folder fetches over HTTPS while the key works: pointed at the key"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git -- --standalone
check "exit 0, and says so" \
    eval 'rc_is 0 && out_has "pointed the release in ~/rso/current at this computer'"'"'s deploy key (it did not fetch through it)"'
check "the release now fetches through the key" \
    test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"
check "updates arrive inside the app" out_has "Future updates arrive inside the app."
done_sb

echo "101. a reused sign-in, and a key that does not work on a Pi that fetches through it: signed out, not revoked"
fresh_sandbox
touch "$CUR_SB/gh_session"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone
check "exit 0, no new sign-in" eval 'rc_is 0 && no_event "gh auth login"'
check "the reused sign-in leaves after the installer, with --no-revoke only" \
    eval 'before "installer ran" "gh auth logout --hostname github.com --no-revoke" && ! grep -qx "gh auth logout --hostname github.com" "$CUR_SB/events.log"'
check "says why it was not revoked, and leaves no session behind" \
    eval 'out_has "this run did not create that sign-in, so it signed out without revoking it" && out_hasnt "a reused GitHub session is still signed in"'
check "the set-up command at the end has no caution: the release fetches through the key" \
    eval 'out_has "Set the key up with: bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current" && out_hasnt "put the release back with"'
done_sb

echo "102. an installed Pi whose release fetches over HTTPS, though its key works: no claim that it updates with the key"
installed_sandbox v0.4.9 no
add_release v0.5.0-rc.2 no
sgit -C "$CUR_SB/home/rso/current" remote set-url origin https://github.com/JConeLab/RenAndStimPi.git
# A key file that works, which origin does not use: the run reaches GitHub through it.
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
run_bootstrap RSO_GIT_REF=v0.5.0-rc.2 -- --standalone
check "exit 3 at the card, after a sign-in" eval 'rc_is 3 && out_has "Reinstalling it needs a release" && event "gh auth login"'
check "signed out, with no claim that it updates with its own deploy key" \
    eval 'out_has "signed your GitHub account out of this computer." && out_hasnt "(it updates with its own deploy key)"'
done_sb

echo "103. a Terminal PC run again, whose release folder fetches over HTTPS while the key works: that folder is left alone"
fresh_sandbox
mkdir -p "$CUR_SB/home/rso/releases/v0.4.8"
sgit init -q "$CUR_SB/home/rso/releases/v0.4.8"
sgit -C "$CUR_SB/home/rso/releases/v0.4.8" remote add origin https://github.com/JConeLab/RenAndStimPi.git
ln -s "$CUR_SB/home/rso/releases/v0.4.8" "$CUR_SB/home/rso/current"
run_bootstrap -- --terminal
check "exit 0, the key works" eval 'rc_is 0 && out_has "the key registrar added the deploy key, and it works"'
check "the release folder that was there before keeps its origin" \
    eval 'test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = https://github.com/JConeLab/RenAndStimPi.git && out_hasnt "pointed the release in ~/rso/current"'
check "no claim that it updates with its own deploy key" out_hasnt "(it updates with its own deploy key)"
check "the session its updates use stays, and the run says why" \
    eval 'no_event "gh auth logout" && out_has "keeping your GitHub session: the release in ~/rso/current fetches over HTTPS, and"'
check "the command that points that release at the key, given once" \
    eval '[ "$(grep -cF "git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" "$CUR_SB/out.txt")" = 1 ]'
done_sb

# A Terminal PC's release folder from before this run, fetching over HTTPS.
https_release() {
    mkdir -p "$CUR_SB/home/rso/releases/v0.4.8"
    sgit init -q "$CUR_SB/home/rso/releases/v0.4.8"
    sgit -C "$CUR_SB/home/rso/releases/v0.4.8" remote add origin https://github.com/JConeLab/RenAndStimPi.git
    ln -s "$CUR_SB/home/rso/releases/v0.4.8" "$CUR_SB/home/rso/current"
}

echo "104. a Terminal PC run again and refused (status 3), whose release fetches over HTTPS with a reused sign-in, while the key works: the sign-in stays"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_GH_REVOKES=1 STUB_INSTALLER_RC=3 -- --terminal
check "exit 3, with a reused sign-in and a key that works" \
    eval 'rc_is 3 && no_event "gh auth login" && out_has "the key registrar added the deploy key, and it works"'
check "the sign-in stays: no sign-out, and gh's credential helper is still there" \
    eval 'no_event "gh auth logout" && test -f "$CUR_SB/gh_session" && ! gh_helpers_gone'
check "the release keeps its origin" \
    test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = https://github.com/JConeLab/RenAndStimPi.git
check "says why, with the command that points the release at the key, then how to sign out without revoking" \
    eval 'out_has "keeping the reused GitHub session: the release in ~/rso/current fetches over HTTPS, and" && out_has "    git ls-remote git@github-rso:JConeLab/RenAndStimPi.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_has "Then sign the session out with: gh auth logout --hostname github.com --no-revoke"'
check "never says it signed out" out_hasnt "signed your GitHub account out of this computer"
done_sb

echo "105. a new install whose release fetches over HTTPS, and pointing it at the key fails: the run gives git's reason, and the sign-in stays (terminal)"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git STUB_SET_URL_FAILS=1 -- --terminal
check "exit 0, and the run gives git's reason, not its restatement" \
    eval 'rc_is 0 && out_has "could not point the release in ~/rso/current at this computer'"'"'s deploy key:" && out_has "    error: could not lock config file .git/config: Permission denied" && out_hasnt "fatal: could not set"'
check "the release keeps its origin" \
    test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = https://github.com/JConeLab/RenAndStimPi.git
check "once that is fixed, the command that points the release at the key, given once; the sign-in stays" \
    eval 'out_has "Once that is fixed, point the release at the key with:" && no_event "gh auth logout" && out_has "keeping your GitHub session: the release in ~/rso/current fetches over HTTPS, and" && [ "$(grep -cF "git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" "$CUR_SB/out.txt")" = 1 ]'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git STUB_SET_URL_FAILS=1 -- --standalone
check "standalone: signed out before the installer, as always; the command comes once, after git's reason" \
    eval 'rc_is 0 && before "gh auth logout" "installer ran" && out_has "Once that is fixed, point the release at the key with:" && [ "$(grep -cF "git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" "$CUR_SB/out.txt")" = 1 ] && out_hasnt "Set the key up with:"'
done_sb

echo "106. a Terminal PC whose ~/rso/current pointed at a folder that is gone: the release the wizard makes is this run's, and is pointed at the key"
fresh_sandbox
mkdir -p "$CUR_SB/home/rso"
ln -s "$CUR_SB/home/rso/releases/gone" "$CUR_SB/home/rso/current"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git -- --terminal
check "exit 0, and the new release is pointed at the key" \
    eval 'rc_is 0 && out_has "pointed the release in ~/rso/current at this computer'"'"'s deploy key (it did not fetch through it)" && test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
check "signed out after the wizard, since it updates with its own deploy key" \
    eval 'before "wizard ran" "gh auth logout" && out_has "(it updates with its own deploy key)" && out_has "Future updates arrive inside the app."'
done_sb

echo "107. a token from GH_TOKEN and no sign-in stored here, with a Terminal PC's release that fetches over HTTPS while the key works: gh's helper lines go, and the command that points the release at the key"
fresh_sandbox
https_release
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token -- --terminal
check "exit 0, with the token and no new sign-in" \
    eval 'rc_is 0 && no_event "gh auth login" && out_has "the GitHub token came from GH_TOKEN or GITHUB_TOKEN; this run did not store it on this computer."'
check "no sign-in is stored here, so gh's credential-helper lines go" gh_helpers_gone
check "says its updates need a sign-in, with the command that points it at the key, and no sign-out advice" \
    eval 'out_has "The release in ~/rso/current fetches over HTTPS, so its updates need a GitHub sign-in." && out_has "git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_hasnt "sign the session out with"'
done_sb

echo "108. a token from GH_TOKEN beside a sign-in stored here, with a Terminal PC's release that fetches over HTTPS while the key works: the stored sign-in and gh's helper lines stay"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token -- --terminal
check "exit 0, and nothing signed out" eval 'rc_is 0 && no_event "gh auth logout" && test -f "$CUR_SB/gh_session"'
check "gh's helper lines stay for the stored sign-in, and the run says so" \
    eval '! gh_helpers_gone && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches"'
check "with the command that points the release at the key, then how to sign that session out" \
    eval 'out_has "git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_has "Then sign that session out with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com"'
check "says this run did not store the token, not that nothing is stored here" \
    eval 'out_has "this run did not store it on this computer." && out_hasnt "nothing is stored" && out_hasnt "nothing was stored"'
done_sb

echo "109. a token from GH_TOKEN that added the key itself, with a release that fetches over HTTPS: deleting the token deletes the key, and the run says so"
fresh_sandbox
https_release
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the token added the key, which works" \
    eval 'rc_is 0 && event "gh repo deploy-key add" && out_has "deploy key registered on JConeLab/MoReBeES with your sign-in"'
check "says that deleting the token deletes the key, and how long the token lasts" \
    eval 'out_has "That token added this computer'"'"'s deploy key: deleting the token also deletes the key." && out_has "That token stays valid on GitHub until you revoke it where it was made"'
done_sb

echo "110. a reused sign-in that added the key itself, with a release that fetches over HTTPS: it stays, and the run says what revoking it deletes"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_GH_REVOKES=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the sign-in added the key and stays" \
    eval 'rc_is 0 && event "gh repo deploy-key add" && no_event "gh auth logout" && test -f "$CUR_SB/gh_session"'
check "says that revoking it deletes the key, and to replace the key with one the registrar adds" \
    eval 'out_has "That sign-in added this computer'"'"'s deploy key, so revoking it deletes the key, and GitHub" && out_has "itself revokes a sign-in after a year without use: replace the key with one the key"'
check "with the sign-out advice that keeps the token" \
    out_has "Then sign the session out with: gh auth logout --hostname github.com --no-revoke"
done_sb

echo "111. a Terminal PC whose wizard removed the checkout and then failed, leaving no release folder, while the key works: the sign-in serves nothing, so it leaves"
fresh_sandbox
run_bootstrap STUB_WIZARD_REMOVES_CHECKOUT=1 STUB_INSTALLER_RC=1 -- --terminal
check "exit 1, with no release folder and no checkout" \
    eval 'rc_is 1 && test ! -e "$CUR_SB/home/rso/current" && test ! -e "$CUR_SB/home/projects/RenAndStimPi"'
check "signed out, with no claim that a release fetches over HTTPS" \
    eval 'event "gh auth logout" && out_hasnt "keeping your GitHub session" && out_hasnt "fetches over HTTPS, and its updates use it" && out_hasnt "fetches over HTTPS, so its updates need"'
done_sb

echo "112. a Terminal PC run again and refused, whose release fetches over HTTPS with a reused sign-in, while the key does not work: point the release at the key once it works, then sign out"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 STUB_INSTALLER_RC=3 -- --terminal
check "exit 3, and the sign-in stays" eval 'rc_is 3 && no_event "gh auth logout" && test -f "$CUR_SB/gh_session"'
check "says that the release's updates use it" \
    out_has "a reused GitHub session is still signed in on this box: the release in ~/rso/current"
check "point the release at the key once it works, then sign out; never sign out first" \
    eval 'out_has "Once the deploy key works, point the release at it with:" && out_has "git ls-remote git@github-rso:JConeLab/RenAndStimPi.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_has "Then sign the session out with: gh auth logout --hostname github.com --no-revoke" && out_hasnt "Once the deploy key works, sign it out with:"'
done_sb

echo "113. a token from GH_TOKEN, and a new Terminal PC release that fetches over HTTPS while the key does not work: the closing line gives the command that sets the key up"
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git \
    STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the closing line gives the set-up command, not the one for a key that works" \
    eval 'rc_is 0 && out_has "Set the key up with: bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current" && out_hasnt "which works, with:"'
check "with the caution for this release's older script, which the release on HTTPS needs" \
    eval 'grep -A3 -F "Set the key up with:" "$CUR_SB/out.txt" | grep -F "put the release back with: git -C ~/rso/current remote set-url origin https://github.com/JConeLab/RenAndStimPi.git" | grep -q "RenAndStimPi\.git$"'
check "the put-back command, copied to the end of its line, parses as shell" \
    eval 'l="$(grep -F "put the release back with: " "$CUR_SB/out.txt" | head -n 1 | sed "s/.*put the release back with: //")" && [ -n "$l" ] && bash -n -c "$l" 2>/dev/null'
done_sb

echo "114. a release whose key script takes --verify-first (v0.5.1 on): the commands use it, with no caution"
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=approve -- --standalone
check "exit 0, with v0.5.1" eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.1"'
check "the command to check the key again takes --verify-first" \
    out_has "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first  # once the install has finished"
check "with the note about steps for adding the key, and no caution" \
    eval 'out_has "(if it prints steps for adding the key, skip them: the key is there)" && out_hasnt "put the release back with"'
done_sb
fresh_sandbox
add_release v0.5.1 no
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git \
    STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "a release on HTTPS whose script takes --verify-first: the closing set-up command uses it, with no caution" \
    eval 'rc_is 0 && out_has "Set the key up with: bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first" && out_hasnt "put the release back with"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git STUB_SET_URL_FAILS=1 -- --terminal
check "pointing the release fails: the command is the release's own script with --verify-first, given once" \
    eval 'rc_is 0 && out_has "Once that is fixed, point the release at the key with:" && [ "$(grep -cF "bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first" "$CUR_SB/out.txt")" = 1 ] && out_hasnt "git ls-remote git@github-rso"'
done_sb

echo "115. a token from GH_TOKEN beside a sign-in stored here, on a Pi that fetches through its key: the stored sign-in goes, without revoking it"
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_REVOKES=1 STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0, and the stored sign-in is signed out with --no-revoke, the token set aside" \
    eval 'rc_is 0 && event "gh auth logout --hostname github.com --no-revoke" && test ! -e "$CUR_SB/gh_session"'
check "its helper lines go, and the run says what it did" \
    eval 'gh_helpers_gone && out_has "signed out the GitHub session stored on this computer, without revoking it (this run did not create it)."'
check "... and why: the computer updates with its own deploy key" \
    eval 'before_out "this computer updates with its own deploy key, so this run signs out the GitHub session stored here." "signed out the GitHub session stored on this computer"'
done_sb

echo "116. a reused sign-in that added the key, which does not work yet, on a refused Terminal PC run whose release fetches over HTTPS: what revoking it deletes"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 RSO_KEY_REGISTRAR=0 STUB_INSTALLER_RC=3 -- --terminal
check "exit 3; the sign-in added the key, which does not work yet, and stays" \
    eval 'rc_is 3 && event "gh repo deploy-key add" && out_has "deploy key registered but not verified yet" && test -f "$CUR_SB/gh_session"'
check "says that revoking it deletes the key" \
    out_has "That sign-in added this computer's deploy key, so revoking it deletes the key, and GitHub"
done_sb

echo "117. a token from GH_TOKEN that added the key, which does not work yet: deleting the token deletes the key, and gh's helper lines go"
fresh_sandbox
https_release
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_KEY_VERIFY_FAILS=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the token added the key, which does not work yet" \
    eval 'rc_is 0 && event "gh repo deploy-key add" && out_has "deploy key registered but not verified yet"'
check "says that deleting the token deletes the key, and how long the token lasts" \
    eval 'out_has "That token added this computer'"'"'s deploy key: deleting the token also deletes the key." && out_has "That token stays valid on GitHub until you revoke it where it was made"'
check "no sign-in is stored here, so gh's helper lines go" gh_helpers_gone
done_sb

echo "118. a Terminal PC whose wizard removed the checkout and then failed, with a key that does not work: nothing is left to serve, so the sign-in leaves"
fresh_sandbox
run_bootstrap STUB_WIZARD_REMOVES_CHECKOUT=1 STUB_INSTALLER_RC=1 STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 1, signed out, and the run says why" \
    eval 'rc_is 1 && event "gh auth logout" && out_has "no release or checkout is left on this computer for a GitHub session to serve, so this" && out_has "run signs the session out."'
check "with no claim that something fetches over HTTPS" \
    eval 'out_hasnt "fetches over HTTPS, and its updates use it" && out_hasnt "keeping your GitHub session"'
done_sb

echo "119. a reinstall whose target's key script takes --verify-first, on a Pi whose own does not: the re-run command takes it, and a reinstall that does not finish ends with the command for the release still there"
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --standalone --reinstall keep
check "the key failed, so the run signed in and handed off to the v0.5.1 installer" \
    eval 'event "gh auth login" && call_has "release=v0.5.1"'
check "the re-run command names ~/rso/current, with the target's --verify-first" \
    out_has "/rso/current/scripts/setup_terminal_deploy_key.sh --repo $CUR_SB/home/rso/current --verify-first  # once the reinstall has finished"
check "that line, pasted whole, parses as shell (its note is a comment)" \
    pasted_parses "--verify-first  # once the reinstall has finished"
check "the reinstall finished: the set-up command once, from the closing lines" \
    eval 'test "$(grep -cF "Set the key up with:" "$CUR_SB/out.txt")" = 1 && before_out "The deploy key did not reach GitHub in this run" "Set the key up with:"'
done_sb
for code in 3 4; do
    if [ "$code" = 3 ]; then ending="Stopped before installing"; else ending="The reinstall did not finish"; fi
    installed_sandbox v0.5.0 yes
    add_release v0.5.1 yes
    rm "$CUR_SB/alias.git"
    run_bootstrap RSO_GIT_REF=v0.5.1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 STUB_INSTALLER_RC="$code" -- --standalone --reinstall keep
    check "a reinstall that ends with $code, with v0.5.0 still in ~/rso/current: the set-up command for its script, without --verify-first" \
        eval 'rc_is '"$code"' && out_has "Set the key up with: bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current" && test "$(grep -F "Set the key up with:" "$CUR_SB/out.txt" | grep -cF -- "--verify-first")" = 0'
    check "... after the run says how the reinstall ended" before_out "$ending" "Set the key up with:"
    done_sb
done

echo "120. a token from GH_TOKEN beside a sign-in stored here, a Terminal PC's release on HTTPS, and a key that does not work yet: the sign-in stays, with what to do once the key works"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_REVOKES=1 STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the stored sign-in and gh's helper lines stay" \
    eval 'rc_is 0 && no_event "gh auth logout" && test -f "$CUR_SB/gh_session" && ! gh_helpers_gone'
check "says why, then to point the release at the key once it works, then how to sign out without revoking" \
    eval 'out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches" && out_has "over HTTPS with it." && out_has "Once the deploy key works, point the release at it with:" && out_has "Then sign that session out with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com --no-revoke"'
done_sb

echo "121. a sign-in stored beside a token that a sign-out leaves in place: the run says so, with how to remove it"
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_LOGOUT_KEEPS=1 STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0, and the stored sign-in is still there" eval 'rc_is 0 && test -f "$CUR_SB/gh_session"'
check "says it could not be removed, and how to remove it" \
    eval 'out_has "the GitHub session stored on this computer could not be removed." && out_has "Remove it with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com"'
done_sb

echo "122. a new Terminal PC whose wizard builds the release over HTTPS, with an older key script and a key that does not work: the re-run command carries the caution"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_LAYOUT_ORIGIN=https://github.com/JConeLab/RenAndStimPi.git \
    STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 -- --terminal
check "exit 0, and the release ends on HTTPS" \
    eval 'rc_is 0 && test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = https://github.com/JConeLab/RenAndStimPi.git'
check "the re-run command, printed before the wizard ran, carries the caution" \
    eval 'grep -A4 -F "then re-run:" "$CUR_SB/out.txt" | grep -qF "put the release back with: git -C ~/rso/current remote set-url origin https://github.com/JConeLab/RenAndStimPi.git"'
done_sb

echo "123. a run that ends early, after the sign-in, on a Terminal PC whose release fetches over HTTPS through it: no advice to remove the sign-in its updates need"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap RSO_GIT_REF=v9.9.9 -- --terminal
check "a failed run, with the reused sign-in left in place" eval '! rc_is 0 && test -f "$CUR_SB/gh_session"'
check "says the release's updates use it, and to remove it only when it is no longer needed" \
    eval 'out_has "this run ended early; your GitHub session is still signed in on this box." && out_has "The release in ~/rso/current fetches over HTTPS with that session." && out_has "When you no longer need it, remove it with: gh auth logout --hostname github.com" && out_hasnt "Remove it with:"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token RSO_GIT_REF=v9.9.9 -- --terminal
check "with a token beside a stored sign-in: the same, with gh told to set the token aside" \
    eval '! rc_is 0 && test -f "$CUR_SB/gh_session" && out_has "this run ended early; a GitHub session is still stored on this box (this run used the token, not that session)." && out_has "When you no longer need it, remove it with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com"'
done_sb

echo "124. a reused sign-in with a release on HTTPS that has no key script: it stays, and the run says why"
fresh_sandbox
sgit -C "$CUR_SB/src" rm -q scripts/setup_terminal_deploy_key.sh
sgit -C "$CUR_SB/src" commit -q -m "release v0.5.0"
sgit -C "$CUR_SB/src" tag -a -m v0.5.0 v0.5.0
sgit -C "$CUR_SB/src" push -q "$CUR_SB/remote.git" main refs/tags/v0.5.0
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0, with no key script and the reused sign-in kept" \
    eval 'rc_is 0 && out_has "this release has no deploy-key setup script, so this run sets up no deploy key." && test -f "$CUR_SB/gh_session"'
check "says the release's updates use it, and to sign it out only when it is no longer needed" \
    eval 'out_has "a reused GitHub session is still signed in on this box: the release in ~/rso/current" && out_has "When you no longer need it, sign it out with:" && out_hasnt "point the release at it"'
done_sb

echo "125. a run that stops at the access check: the session could not be shown to read the app repository, and the run says so with how to remove it"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_REPO_UNREACHABLE=1 -- --terminal
check "a reused sign-in without access, on a Terminal PC whose release fetches over HTTPS: the run stops there, the sign-in left in place" \
    eval 'rc_is 1 && out_has "could not read JConeLab/MoReBeES with this GitHub account" && test -f "$CUR_SB/gh_session"'
check "... says so, to keep it only if GitHub could not be reached, and how to remove it" \
    eval 'out_has "This run could not confirm that the session can read JConeLab/MoReBeES." && out_has "keep it if GitHub could not be" && out_has "In that case, remove it with: gh auth logout --hostname github.com"'
check "... with no plain word that the release's updates use it" \
    eval 'out_hasnt "fetches over HTTPS with that session." && out_hasnt "When you no longer need it"'
done_sb
fresh_sandbox
https_release
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --terminal
check "this run's own sign-in, which GitHub says cannot read the app repository: accept the invitation, stop with 3, and the sign-in leaves" \
    eval 'rc_is 3 && event "gh auth login" && out_has "This GitHub account cannot read JConeLab/MoReBeES yet." && out_has "accept the invitation in the email GitHub sent you" && event "gh auth logout" && out_hasnt "Remove it with: gh auth logout" && out_hasnt "bootstrap failure report" && out_hasnt "Revoking \"GitHub CLI\""'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_REPO_UNREACHABLE=1 -- --standalone
check "a new Pi with a reused sign-in without access: the same, with no release to keep it for" \
    eval 'rc_is 1 && out_has "This run could not confirm that the session can read JConeLab/MoReBeES." && out_has "Remove it with: gh auth logout --hostname github.com" && out_hasnt "keep it if GitHub could not be"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap GH_TOKEN=test-token -- --terminal
check "a token from GH_TOKEN without access, beside a stored sign-in the release uses: the token failed the check, not that sign-in" \
    eval 'rc_is 1 && out_has "could not read JConeLab/MoReBeES with the token from GH_TOKEN or GITHUB_TOKEN: it cannot read the repository" && out_hasnt "This run could not confirm" && out_has "The release in ~/rso/current fetches over HTTPS with that session." && out_has "When you no longer need it, remove it with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com"'
done_sb

echo "126. a run that ends early after the access check, on a Terminal PC whose release fetches over HTTPS, with a deploy key here: point the release at the key, then remove the session"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
mkdir -p "$CUR_SB/home/.ssh"; touch "$CUR_SB/home/.ssh/rso_deploy_ed25519"
run_bootstrap RSO_GIT_REF=v9.9.9 -- --terminal
check "a failed run, with the reused sign-in left in place" eval '! rc_is 0 && test -f "$CUR_SB/gh_session"'
check "the command that points the release at the key, then how to remove the session" \
    eval 'out_has "Once the deploy key works, point the release at it with:" && out_has "    git ls-remote git@github-rso:JConeLab/RenAndStimPi.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin git@github-rso:JConeLab/RenAndStimPi.git" && out_has "Then remove the session with: gh auth logout --hostname github.com" && out_hasnt "When you no longer need it"'
done_sb

echo "127. a reused sign-in, a release without the key script, and no ~/rso/current: the sign-in stays for the checkout, and the run says why"
fresh_sandbox
sgit -C "$CUR_SB/src" rm -q scripts/setup_terminal_deploy_key.sh
sgit -C "$CUR_SB/src" commit -q -m "release v0.5.0"
sgit -C "$CUR_SB/src" tag -a -m v0.5.0 v0.5.0
sgit -C "$CUR_SB/src" push -q "$CUR_SB/remote.git" main refs/tags/v0.5.0
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap -- --standalone
check "exit 0, no ~/rso/current, and the reused sign-in kept" \
    eval 'rc_is 0 && test ! -e "$CUR_SB/home/rso/current" && test -f "$CUR_SB/gh_session"'
check "says why it stays, and to sign it out when no longer needed, with no word of a deploy key there is not" \
    eval 'out_has "a reused GitHub session is still signed in on this box: the checkout in $CUR_SB/home/projects/RenAndStimPi" && out_has "fetches over HTTPS with it." && out_has "When you no longer need it, sign it out with: gh auth logout --hostname github.com" && out_hasnt "Once the deploy key works"'
check "... and no claim about updates, which the closing lines say do not arrive in the app yet" \
    eval 'out_hasnt "its updates use it" && out_hasnt "updates will use" && out_has "There is no release folder at ~/rso/current"'
done_sb
for who in signin token; do
    fresh_sandbox
    sgit -C "$CUR_SB/src" rm -q scripts/setup_terminal_deploy_key.sh
    sgit -C "$CUR_SB/src" commit -q -m "release v0.5.0"
    sgit -C "$CUR_SB/src" tag -a -m v0.5.0 v0.5.0
    sgit -C "$CUR_SB/src" push -q "$CUR_SB/remote.git" main refs/tags/v0.5.0
    if [ "$who" = signin ]; then
        run_bootstrap -- --standalone
        lead="keeping your GitHub session: the checkout in $CUR_SB/home/projects/RenAndStimPi"
    else
        touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
        run_bootstrap GH_TOKEN=test-token -- --standalone
        lead="The GitHub session stored on this computer stays: the checkout in $CUR_SB/home/projects/RenAndStimPi"
    fi
    check "$who: the same state names the checkout, with no claim about updates" \
        eval 'rc_is 0 && out_has "'"$lead"'" && out_has "fetches over HTTPS with it." && out_hasnt "its updates use it" && out_hasnt "updates will use"'
    done_sb
done

echo "128. a reinstall that ends with 3 or 4: the set-up command only after a sign-in, with a key that does not work, and no command given for the release yet"
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/releases/v0.5.0" remote set-url origin https://github.com/JConeLab/RenAndStimPi.git
run_bootstrap RSO_GIT_REF=v0.5.1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 STUB_INSTALLER_RC=3 -- --standalone --reinstall keep
check "a Pi whose v0.5.0 fetches over HTTPS, signed in by this run, stopped with 3: the command that points the release at the key, once" \
    eval 'rc_is 3 && event "gh auth login" && out_has "Once the deploy key works, point the release at it with:" && test "$(grep -cF "git ls-remote git@github-rso:JConeLab/RenAndStimPi.git HEAD >/dev/null && git -C ~/rso/current remote set-url origin" "$CUR_SB/out.txt")" = 1'
check "... and no set-up command, whose older script would move the release first" out_hasnt "Set the key up with:"
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.1 STUB_INSTALLER_RC=4 -- --standalone --reinstall keep
check "a key that the registrar's answer made work, and a reinstall put back (4): no set-up command" \
    eval 'rc_is 4 && event "gh auth login" && event "gh issue create" && out_hasnt "Set the key up with:"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
sgit -C "$CUR_SB/home/rso/releases/v0.5.0" remote set-url origin https://github.com/JConeLab/RenAndStimPi.git
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap RSO_GIT_REF=v0.5.1 STUB_INSTALLER_RC=4 -- --standalone --reinstall keep
check "no sign-in in this run (its release answered over HTTPS), and a reinstall put back (4): no set-up command" \
    eval 'rc_is 4 && no_event "gh auth login" && out_hasnt "Set the key up with:"'
done_sb
fresh_sandbox
mkdir -p "$CUR_SB/home/rso/releases/v0.4.9/scripts"
sgit init -q "$CUR_SB/home/rso/releases/v0.4.9"
sgit -C "$CUR_SB/home/rso/releases/v0.4.9" remote add origin git@github-rso:JConeLab/RenAndStimPi.git
cp "$TEMPLATES/deploykey" "$CUR_SB/home/rso/releases/v0.4.9/scripts/setup_terminal_deploy_key.sh"
ln -s "$CUR_SB/home/rso/releases/v0.4.9" "$CUR_SB/home/rso/current"
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_KEY_VERIFY_FAILS=1 STUB_GH_DEPLOYKEY_RC=1 RSO_KEY_REGISTRAR=0 STUB_INSTALLER_RC=3 -- --terminal
check "a Terminal PC refused (3), whose release has the key script and fetches through a key that does not work: no set-up command" \
    eval 'rc_is 3 && out_has "Stopped before installing" && out_hasnt "Set the key up with:"'
done_sb

echo "129. a token from GH_TOKEN beside a stored sign-in, signed out where nothing is left to fetch through the key: no claim that the computer updates with its key"
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_WIZARD_REMOVES_CHECKOUT=1 STUB_INSTALLER_RC=1 -- --terminal
check "no release and no checkout left, the key working: the stored sign-in is signed out" \
    eval 'rc_is 1 && test ! -e "$CUR_SB/home/projects/RenAndStimPi" && event "gh auth logout" && test ! -e "$CUR_SB/gh_session"'
check "... with no reason that names updates through the key" \
    eval 'out_has "signed out the GitHub session stored on this computer" && out_hasnt "this computer updates with its own deploy key"'
done_sb

echo "130. GitHub that cannot be reached after the sign-in check: what the run leaves is still named, and gh's helper lines stay for a stored sign-in"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_STATUS_OFFLINE_AFTER=1 STUB_GH_REPO_UNREACHABLE=1 -- --terminal
check "a reused sign-in, a release on HTTPS, and the access check failing with GitHub out of reach: the early-end advice still comes" \
    eval 'rc_is 1 && out_has "this run ended early; your GitHub session is still signed in on this box." && out_has "This run could not confirm that the session can read JConeLab/MoReBeES." && out_has "keep it if GitHub could not be"'
done_sb
fresh_sandbox
run_bootstrap STUB_GH_STATUS_OFFLINE_AFTER=1 RSO_GIT_REF=v9.9.9 -- --standalone
check "this run's own sign-in on a new Pi, gh auth status failing after it as when GitHub goes out of reach, and the run stopping later: named, with how to remove it" \
    eval '! rc_is 0 && event "gh auth login" && out_has "this run ended early; your GitHub session is still signed in on this box." && out_has "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_STATUS_OFFLINE_AFTER=1 STUB_INSTALLER_RC=1 -- --terminal
check "a token beside a stored sign-in, a release on HTTPS and a key that works, with GitHub out of reach at the end: the stored sign-in and gh's helper lines stay" \
    eval 'rc_is 1 && test -f "$CUR_SB/gh_session" && ! gh_helpers_gone && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches" && out_hasnt "so its updates need a GitHub sign-in"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap STUB_GH_STATUS_OFFLINE_AFTER=1 STUB_GH_LOGOUT_KEEPS=1 STUB_MAKE_LAYOUT=1 -- --standalone
check "a sign-out that leaves the sign-in, with GitHub out of reach: the run says it could not be removed" \
    eval 'test -f "$CUR_SB/gh_session" && out_has "the GitHub sign-in could not be removed from this computer." && out_has "Remove it with: gh auth logout --hostname github.com" && out_hasnt "signed your GitHub account out of this computer"'
done_sb

echo "131. a gh without auth token (before 2.17, as Ubuntu 22.04's apt gh): a stored sign-in is still found, while GitHub can be reached"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_NO_AUTH_TOKEN=1 -- --terminal
check "108's case: the stored sign-in and gh's helper lines stay, and the run says so" \
    eval 'rc_is 0 && test -f "$CUR_SB/gh_session" && ! gh_helpers_gone && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches" && no_event "gh auth token"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_NO_AUTH_TOKEN=1 STUB_GH_REPO_UNREACHABLE=1 -- --terminal
check "125's first case: the early-end advice still comes" \
    eval 'rc_is 1 && out_has "this run ended early; your GitHub session is still signed in on this box." && out_has "This run could not confirm that the session can read JConeLab/MoReBeES."'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_NO_AUTH_TOKEN=1 STUB_MAKE_LAYOUT=1 -- --standalone
check "115's case: the stored sign-in beside the token is signed out" \
    eval 'rc_is 0 && event "gh auth logout --hostname github.com" && test ! -e "$CUR_SB/gh_session" && out_has "signed out the GitHub session stored on this computer"'
check "... with gh's list of commands read once" test "$(grep -c "^gh-help auth --help" "$CUR_SB/events.log")" = 1
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_NO_AUTH_TOKEN=1 STUB_GH_STATUS_OFFLINE_AFTER=1 STUB_INSTALLER_RC=1 -- --terminal
check "108's case with GitHub out of reach at the end: the sign-in, found in hosts.yml, and gh's helper lines stay" \
    eval 'rc_is 1 && test -f "$CUR_SB/gh_session" && ! gh_helpers_gone && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_NO_AUTH_TOKEN=1 STUB_GH_STATUS_OFFLINE_AFTER=1 STUB_GH_REPO_UNREACHABLE=1 -- --terminal
check "125's first case with GitHub out of reach at the end: what the run leaves is still named" \
    eval 'rc_is 1 && out_has "this run ended early; your GitHub session is still signed in on this box." && out_has "This run could not confirm that the session can read JConeLab/MoReBeES."'
done_sb

echo "132. a stored sign-in that this run did not check, or that GitHub rejected: the run says only what holds for it"
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token -- --terminal
check "beside a token, which is what this run checked, with a release on HTTPS: it stays, with what fetches with it, and no claim that it works" \
    eval 'rc_is 0 && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches" && out_has "over HTTPS with it." && out_hasnt "its updates use it" && out_hasnt "its token valid"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_SESSION_REVOKED=1 STUB_GH_LOGIN_RC=1 -- --terminal
check "rejected, without a token, the new sign-in failing, with a release on HTTPS: not used, and it stays, with no choice to make" \
    eval 'rc_is 1 && out_has "this run ended early; a GitHub session is still stored on this box." && out_has "This run did not use it: GitHub rejected it, or could not be reached." && out_has "fetches over HTTPS with it, so it stays: a run again uses it if" && out_hasnt "emove it with" && out_hasnt "a run again reuses it" && out_hasnt "This run could not confirm" && out_hasnt "its token valid"'
done_sb
for revokes in 0 1; do
    fresh_sandbox
    touch "$CUR_SB/gh_session"
    run_bootstrap STUB_GH_SESSION_REVOKED=1 STUB_GH_LOGIN_RC=1 "STUB_GH_REVOKES=$revokes" -- --standalone
    if [ "$revokes" = 1 ]; then cmd="gh auth logout --hostname github.com --no-revoke"; else cmd="gh auth logout --hostname github.com"; fi
    check "gh revokes=$revokes: rejected, on a new Pi: not used, with the command that removes it, and no word on its token" \
        eval 'rc_is 1 && out_has "This run did not use it: GitHub rejected it, or could not be reached." && grep -q "Remove it with: '"$cmd"'\$" "$CUR_SB/out.txt" && out_hasnt "keep it if" && out_hasnt "its token valid"'
    done_sb
done

echo "133. a token that GitHub does not accept at the sign-in step, and an old gh's hosts.yml"
fresh_sandbox
run_bootstrap GH_TOKEN=test-token STUB_GH_STATUS_OFFLINE_AFTER=0 -- --standalone
check "a token that gh auth status rejects: the run names the token, and offers no sign-in" \
    eval 'rc_is 1 && out_has "GitHub did not accept the token from GH_TOKEN or GITHUB_TOKEN, or could not be reached: check the token" && no_event "gh auth login" && out_hasnt "One-time GitHub sign-in"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap GH_TOKEN=test-token STUB_GH_STATUS_OFFLINE_AFTER=0 STUB_GH_REVOKES=1 -- --terminal
check "... beside a stored sign-in a release on HTTPS fetches with: stored, not signed in, and no word on its token's validity" \
    eval 'rc_is 1 && out_has "this run ended early; a GitHub session is still stored on this box (this run used the token, not that session)." && out_has "The release in ~/rso/current fetches over HTTPS with that session." && out_has "(--no-revoke does not revoke its token: revoking it would delete any deploy key it added)" && out_hasnt "its token valid"'
done_sb
fresh_sandbox
https_release
mkdir -p "$CUR_SB/home/.config/gh"; printf 'github.com:\n    git_protocol: ssh\n' > "$CUR_SB/home/.config/gh/hosts.yml"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_NO_AUTH_TOKEN=1 STUB_GH_HOSTS_FIXED=1 -- --terminal
check "an old gh's hosts.yml holding a setting and no token: no sign-in stored, no sign-out, and the setting kept" \
    eval 'rc_is 0 && gh_helpers_gone && out_has "The release in ~/rso/current fetches over HTTPS, so its updates need a GitHub sign-in." && no_event "gh auth logout" && grep -q "git_protocol: ssh" "$CUR_SB/home/.config/gh/hosts.yml"'
done_sb
for where in GH_CONFIG_DIR XDG_CONFIG_HOME; do
    fresh_sandbox
    https_release
    touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
    if [ "$where" = GH_CONFIG_DIR ]; then cfg="GH_CONFIG_DIR=$CUR_SB/ghcfg"; hosts="$CUR_SB/ghcfg/hosts.yml"
    else cfg="XDG_CONFIG_HOME=$CUR_SB/xdg"; hosts="$CUR_SB/xdg/gh/hosts.yml"; fi
    run_bootstrap GH_TOKEN=test-token STUB_GH_NO_AUTH_TOKEN=1 "$cfg" -- --terminal
    check "an old gh with $where set: the stored sign-in is found in that folder's hosts.yml" \
        eval 'rc_is 0 && test -f "'"$hosts"'" && ! gh_helpers_gone && out_has "The GitHub session stored on this computer stays: the release in ~/rso/current fetches"'
    done_sb
done
fresh_sandbox
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_NO_AUTH_TOKEN=1 STUB_GH_SESSION_REVOKED=1 STUB_GH_LOGIN_RC=1 -- --standalone
check "an old gh, a stored sign-in GitHub rejected, and the new sign-in failing on a new Pi: not used, with the command that removes it" \
    eval 'rc_is 1 && out_has "this run ended early; a GitHub session is still stored on this box." && out_has "This run did not use it: GitHub rejected it, or could not be reached." && grep -q "Remove it with: gh auth logout --hostname github.com\$" "$CUR_SB/out.txt"'
done_sb

echo "134. a standalone Pi whose release's key script has --key-only (v0.5.1 on): GitHub's host keys, the key, its registration, then --verify-first"
# GitHub's published SHA256 fingerprints of its SSH host keys, ED25519, ECDSA and
# RSA (gh api meta --jq .ssh_key_fingerprints, and GitHub's page "GitHub's SSH
# key fingerprints"): the keys bootstrap.sh carries must have them.
GITHUB_FPS="SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"
github_keys_in() {  # github_keys_in <known_hosts>: each of GitHub's published keys, for github.com and for [ssh.github.com]:443
    local h fp
    for h in github.com "[ssh.github.com]:443"; do
        for fp in $GITHUB_FPS; do
            ssh-keygen -l -F "$h" -f "$1" 2>/dev/null | grep -qF -- "$fp" || return 1
        done
    done
}
lines_in() { wc -l < "$1" | tr -d ' '; }
nth_line_of() { grep -nF -- "$2" "$1" | sed -n "${3}p" | cut -d: -f1; }  # nth_line_of <file> <text> <n>
github_key_lines() {  # the bootstrap's own copy of GitHub's keys, one "<host> <type> <key>" line each
    grep -E '^    "(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) ' "$SCRIPT" | sed -e "s/^ *\"/$1 /" -e 's/"$//'
}
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "exit 0, with v0.5.1, and the key the registrar added works" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.1" && out_has "the key registrar added the deploy key, and it works"'
check "the key alone first, then the request, then the check, which comes last" \
    eval 'before "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi --key-only" "gh issue create" && before "gh issue create" "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi --verify-first" && test "$(grep "^deploy-key setup" "$CUR_SB/events.log" | tail -n 1)" = "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi --verify-first"'
check "two calls, and no single call: a new key is not checked before its request" \
    eval 'test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 2 && ! grep -qxF "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi" "$CUR_SB/events.log"'
check "GitHub's host keys were in known_hosts before the script's first call: six lines" \
    eval 'test "$(grep "^deploy-key known_hosts" "$CUR_SB/events.log" | head -n 1)" = "deploy-key known_hosts 6"'
check "they are GitHub's published keys, by fingerprint, for github.com and for [ssh.github.com]:443" \
    eval 'github_keys_in "$CUR_SB/home/.ssh/known_hosts" && test "$(lines_in "$CUR_SB/home/.ssh/known_hosts")" = 6'
check "the checkout fetches through the key, and the sign-in went before the installer" \
    eval 'test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git" && before "gh auth logout" "installer ran"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
github_key_lines github.com > "$CUR_SB/home/.ssh/known_hosts"
ssh-keygen -H -f "$CUR_SB/home/.ssh/known_hosts" >/dev/null 2>&1
rm -f "$CUR_SB/home/.ssh/known_hosts.old"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a known_hosts holding GitHub's keys for github.com, hashed: only the three for port 443 are added" \
    eval 'rc_is 0 && test "$(lines_in "$CUR_SB/home/.ssh/known_hosts")" = 6 && test "$(grep -c "^|1|" "$CUR_SB/home/.ssh/known_hosts")" = 3 && github_keys_in "$CUR_SB/home/.ssh/known_hosts"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
{ github_key_lines github.com; github_key_lines "[ssh.github.com]:443"; } > "$CUR_SB/home/.ssh/known_hosts"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a known_hosts that already holds all six lines, written plainly: nothing is added" \
    eval 'rc_is 0 && test "$(lines_in "$CUR_SB/home/.ssh/known_hosts")" = 6 && github_keys_in "$CUR_SB/home/.ssh/known_hosts"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
ssh-keygen -q -t ed25519 -N "" -C "" -f "$CUR_SB/other_host_key" >/dev/null 2>&1
printf 'example.org %s' "$(cut -d' ' -f1,2 "$CUR_SB/other_host_key.pub")" > "$CUR_SB/home/.ssh/known_hosts"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a known_hosts whose last line has no final newline: that line is kept whole, and GitHub's six lines follow it" \
    eval 'rc_is 0 && ssh-keygen -l -F example.org -f "$CUR_SB/home/.ssh/known_hosts" 2>/dev/null | grep -q ED25519 && test "$(lines_in "$CUR_SB/home/.ssh/known_hosts")" = 7 && github_keys_in "$CUR_SB/home/.ssh/known_hosts"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
echo "example.org ssh-ed25519 AAAA" > "$CUR_SB/home/.ssh/known_hosts"
cp "$CUR_SB/home/.ssh/known_hosts" "$CUR_SB/known_hosts_before"
chmod 444 "$CUR_SB/home/.ssh/known_hosts"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a known_hosts that cannot be written: left as it is, and the key steps go on" \
    eval 'rc_is 0 && cmp -s "$CUR_SB/known_hosts_before" "$CUR_SB/home/.ssh/known_hosts" && event "--key-only" && out_has "the key registrar added the deploy key, and it works"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a key that was here and works: checked once, after --key-only, with no request" \
    eval 'rc_is 0 && out_has "the deploy key that was here works" && no_event "gh issue create" && test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 2 && before "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi --key-only" "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi --verify-first"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a key that was here but does not work: checked quietly, then the request, then checked again" \
    eval 'rc_is 0 && out_has "it does not work yet." && event "gh issue create" && test "$(grep -c "^deploy-key setup" "$CUR_SB/events.log")" = 3 && out_has "the key registrar added the deploy key, and it works" && out_hasnt "[deploy-key] origin left as it was"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a release whose key script has no --key-only (v0.4.9): the single call, and known_hosts left alone" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.4.9" && event "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi" && ! grep -qE "^deploy-key setup .*--(key-only|verify-first)" "$CUR_SB/events.log" && test ! -e "$CUR_SB/home/.ssh/known_hosts"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 -- --terminal
check "the terminal role, with that script: the single call, and known_hosts left alone" \
    eval 'rc_is 0 && event "wizard ran" && event "deploy-key setup --repo $CUR_SB/home/projects/RenAndStimPi" && ! grep -qE "^deploy-key setup .*--(key-only|verify-first)" "$CUR_SB/events.log" && test ! -e "$CUR_SB/home/.ssh/known_hosts"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=refuse STUB_GH_DEPLOYKEY_RC=1 -- --standalone
check "a key that does not work: the checkout and the release stay on HTTPS, and the sign-in stays for them" \
    eval 'rc_is 0 && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "https://github.com/JConeLab/RenAndStimPi.git" && test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = "https://github.com/JConeLab/RenAndStimPi.git" && test -f "$CUR_SB/gh_session" && out_has "keeping your GitHub session"'
check "... with the public key printed for an admin, and the command to try again, with --verify-first" \
    eval 'out_has "public key, for an admin of JConeLab/MoReBeES to add as a read-only deploy key:" && out_has "ssh-ed25519 AAAA stand-in" && out_has "--verify-first  # once the install has finished"'
check "... an unknown answer to the admin question tries the add, the script's own run-again line is not shown, and a key nobody registered is not checked again" \
    eval 'event "gh repo deploy-key add" && out_hasnt "[deploy-key] then run again:" && out_has "[deploy-key] origin left as it was" && no_event "deploy-key setup --repo $CUR_SB/home/rso/current"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=refuse STUB_GH_DEPLOYKEY_RC=1 -- --standalone
check "a key that does not work and no release yet: the checkout stays on HTTPS, and the sign-in stays for it" \
    eval 'rc_is 0 && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "https://github.com/JConeLab/RenAndStimPi.git" && test -f "$CUR_SB/gh_session" && out_has "keeping your GitHub session: the checkout in" && out_hasnt "signs the session out"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_ONLY_FAILS=1 -- --standalone
check "a key the script cannot make: the run says so with the command to run once that is fixed, asks nobody to add a key, and goes on" \
    eval 'rc_is 0 && out_has "could not set up the deploy key (its key file, or its entry in ~/.ssh/config): the deploy-key script" && out_has "the key, ask the key registrar by hand" && out_has "--verify-first  # once the install has finished" && no_event "gh issue create" && no_event "gh repo deploy-key add" && out_hasnt "could not register the deploy key automatically" && event "installer ran"'
done_sb
unfinished_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
sgit -C "$CUR_SB/home/projects/RenAndStimPi" remote set-url origin "git@github-rso:JConeLab/RenAndStimPi.git"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a setup copy an earlier run left on the deploy key, whose key never worked: back on HTTPS before the fetch, then on the key once the registrar's key works" \
    eval 'rc_is 0 && out_has "downloads with your GitHub sign-in for now: an earlier" && out_hasnt "could not download the release into" && call_has "RSO_GIT_REF=v0.5.1" && out_has "the key registrar added the deploy key, and it works" && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
done_sb
fresh_sandbox
add_release v0.5.1 no
mkdir -p "$CUR_SB/home/projects" "$CUR_SB/home/.ssh"
sgit clone -q "$CUR_SB/remote.git" "$CUR_SB/home/projects/RenAndStimPi"
sgit -C "$CUR_SB/home/projects/RenAndStimPi" remote set-url origin "git@github-rso:JConeLab/RenAndStimPi.git"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
run_bootstrap -- --terminal
check "the terminal role's checkout on the deploy key, which works: left on the key, and fetched through it" \
    eval 'rc_is 0 && event "wizard ran" && out_hasnt "downloads with your GitHub sign-in for now" && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
done_sb
unfinished_sandbox
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
run_bootstrap STUB_FETCH_FAILS=1 -- --standalone
check "a standalone run that ends before the key steps, with an earlier run's key that never worked: the checkout stays on HTTPS" \
    eval 'rc_is 1 && out_has "could not download the release into $CUR_SB/home/projects/RenAndStimPi (network problem? run the same command again)." && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "https://github.com/JConeLab/RenAndStimPi.git" && out_hasnt "restoring the deploy-key SSH origin"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VERIFY_FAILS=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=false -- --standalone
check "an account that may not add keys: asked after the request, told so, and no add is tried" \
    eval 'rc_is 0 && before "gh issue create" "gh api repos/JConeLab/RenAndStimPi --jq .permissions.admin" && no_event "gh repo deploy-key add" && out_has "Only the key registrar or an admin of JConeLab/MoReBeES can add this key, so this run did not try"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=true "STUB_GH_KEY_LIST=17 true" -- --standalone
check "an admin, when the registrar gives no key: asked first, the add, this key's read-only check, then a second --verify-first after it" \
    eval 'rc_is 0 && before "gh api repos/JConeLab/RenAndStimPi --jq .permissions.admin" "gh repo deploy-key add" && before "gh repo deploy-key add" "gh api --paginate repos/JConeLab/RenAndStimPi/keys" && event "select(.key == \"ssh-ed25519 AAAA\")" && test "$(grep -c -- "--verify-first$" "$CUR_SB/events.log")" = 2 && test "$(nth_line_of "$CUR_SB/events.log" "--verify-first" 2)" -gt "$(nth_line_of "$CUR_SB/events.log" "gh api --paginate repos/JConeLab/RenAndStimPi/keys" 1)" && out_has "deploy key registered on JConeLab/MoReBeES with your sign-in" && no_event "gh api -X DELETE"'
check "... and that check switched the checkout to the key" \
    eval 'test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=true -- --standalone
check "an admin's key that GitHub's list does not show: logged, kept, and checked" \
    eval 'rc_is 0 && no_event "gh api -X DELETE" && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git" && grep -q "could not confirm that the deploy key is read-only" "$(the_log)"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=true "STUB_GH_KEY_LIST=17 false" -- --standalone
check "a key GitHub lists as able to write: removed again and not checked, and the run says so" \
    eval 'rc_is 0 && event "gh api -X DELETE repos/JConeLab/RenAndStimPi/keys/17" && test "$(grep -c "^deploy-key setup .*--verify-first$" "$CUR_SB/events.log")" = 1 && out_has "key must be read-only, so this run removes it." && out_has "could not register the deploy key automatically."'
check "... and the sign-in kept for the release is no longer said to hold a key" \
    eval 'out_has "keeping your GitHub session" && out_hasnt "That sign-in added this computer'"'"'s deploy key"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=true "STUB_GH_KEY_LIST=17 false" STUB_GH_KEY_DELETE_RC=1 -- --standalone
check "a write key whose removal fails: the run says where to delete it, and that revoking the sign-in deletes it" \
    eval 'rc_is 0 && out_has "could not remove it: delete it under https://github.com/JConeLab/RenAndStimPi/settings/keys" && out_has "(revoking this run'"'"'s GitHub sign-in also deletes it)." && out_hasnt "That sign-in added this computer'"'"'s deploy key"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
rm "$CUR_SB/alias.git"
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$CUR_SB/home/.ssh/rso_deploy_ed25519.pub"
run_bootstrap RSO_GIT_REF=v0.5.1 RSO_KEY_REGISTRAR=0 STUB_GH_ADMIN=false -- --standalone --reinstall keep
check "a reinstall to v0.5.1 whose key fails: the newer steps run on the temporary copy, and an account that may not add keys tries no add" \
    eval 'call_has "release=v0.5.1" && grep -q "^deploy-key setup --repo $CUR_SB/home/\.cache/morebees/build\.[^ ]* --key-only$" "$CUR_SB/events.log" && no_event "gh repo deploy-key add" && out_has "Only the key registrar or an admin of"'
check "... the Pi's own key is checked quietly on the temporary copy first" \
    eval 'grep -q "^deploy-key setup --repo $CUR_SB/home/\.cache/morebees/build\.[^ ]* --verify-first$" "$CUR_SB/events.log" && out_has "it does not work yet." && out_hasnt "then run again:" && out_hasnt "[deploy-key] origin left as it was"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
rm "$CUR_SB/alias.git"
run_bootstrap RSO_GIT_REF=v0.5.1 STUB_KEY_VERIFY_FAILS=1 -- --standalone --reinstall keep
check "a reinstall whose registered key fails its check on the temporary copy: the check is shown, without its run-again line, which names the copy" \
    eval 'call_has "release=v0.5.1" && out_has "registered this computer'"'"'s key" && out_has "[deploy-key] origin left as it was" && out_hasnt "then run again:" && out_hasnt ".cache/morebees/build."'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VF_FAILS_FIRST=1 -- --standalone
check "a key the registrar registered that GitHub takes in only later: checked again after the installer, through the release, which then fetches through it" \
    eval 'rc_is 0 && out_has "registered this computer'"'"'s key" && before "installer ran" "deploy-key setup --repo $CUR_SB/home/rso/current --verify-first" && out_has "the deploy key works now, and the release in ~/rso/current fetches through it" && test "$(sgit -C "$CUR_SB/home/rso/current" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
check "... and the sign-in leaves, since nothing fetches with it now" \
    eval 'event "gh auth logout" && test ! -e "$CUR_SB/gh_session" && out_hasnt "keeping your GitHub session"'
check "... and the kept checkout is pointed at the key on exit, with no claim of a re-clone" \
    eval 'out_has "pointing the checkout in $CUR_SB/home/projects/RenAndStimPi at the deploy key, which works now" && out_hasnt "a re-clone had reset it" && test "$(sgit -C "$CUR_SB/home/projects/RenAndStimPi" config --get remote.origin.url)" = "git@github-rso:JConeLab/RenAndStimPi.git"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VF_FAILS_FIRST=1 STUB_INSTALLER_RC=130 -- --standalone
check "a registered key that GitHub takes in late, and an installer that was interrupted: no check after it" \
    eval 'rc_is 130 && no_event "deploy-key setup --repo $CUR_SB/home/rso/current" && out_hasnt "checking the deploy key once more"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_HOSTKEY_FAILS=1 -- --standalone
check "a check that fails on GitHub's host key: the run points to the README's entry" \
    eval 'rc_is 0 && out_has "GitHub'"'"'s SSH host key did not match the keys this bootstrap carries: see \"Host key" && out_has "Host key verification failed"'
done_sb

echo "135. first-install messages (2026-12-11): what a new person meets, said plainly"
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_LOGIN_NO_ACCESS=1 STUB_GH_USER=new-member -- --standalone
check "an account GitHub says cannot read the app repository yet: named, told to accept the invitation, exit 3, no failure report" \
    eval 'rc_is 3 && out_has "new-member cannot read JConeLab/MoReBeES yet." && out_has "accept the invitation in the email GitHub sent you" && out_hasnt "bootstrap failure report" && no_event "installer ran"'
check "... the sign-in this run made leaves, with no warning about deploy keys, which it never added" \
    eval 'event "gh auth logout" && out_hasnt "Revoking \"GitHub CLI\"" && out_hasnt "Remove it with:"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_USER=lab-member -- --standalone
check "a sign-in already on the computer is named, with how to use another account" \
    eval 'out_has "already signed in to GitHub as lab-member -- reusing that session." && out_has "(To use another account, sign this one out first with gh auth logout --hostname github.com, then run this again.)"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "the sign-in step says what GitHub will ask, and why; the app repository by its new name; no lab-wizard line on a Pi" \
    eval 'out_has "GitHub asks you to let \"GitHub CLI\" use your repositories" && out_has "authorize with the GitHub account that has access to JConeLab/MoReBeES." && out_has "GitHub access to JConeLab/MoReBeES confirmed" && out_hasnt "Pass --terminal" && out_has "downloading MoreBees to" && out_has "(about 1 GB, progress below)"'
check "the key step in plain words" out_has "giving this computer its own read-only key for updates (a deploy key)"
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_ADMIN=false -- --standalone
check "a gh that does not revoke, and an account GitHub says cannot add deploy keys: a calm sign-out, no warning about revoking" \
    eval 'rc_is 0 && out_has "The sign-in token stays valid on GitHub, unused, until GitHub revokes it after a year without use." && out_hasnt "Revoking \"GitHub CLI\"" && event "gh api repos/JConeLab/RenAndStimPi --jq .permissions.admin"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_ADMIN=true -- --standalone
check "... an admin's account keeps the warning: its sign-ins may have added keys elsewhere" \
    out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_INSTALLER_RC=130 -- --standalone
check "an interrupt after phase 70's cutover (~/rso/current and the role file): the install line with --only for the last steps" \
    eval 'rc_is 130 && out_has "Interrupted after the installer had set up ~/rso/current, so this Pi now counts as" && out_has "curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash -s -- --only 75,80,90" && out_hasnt "it finishes or undoes what was started"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_INSTALLER_RC=130 -- --standalone
check "... before the cutover, ~/rso/current alone: the next run finishes the install, so the plain line" \
    eval 'rc_is 130 && out_has "Interrupted. Run the same command again: it finishes or undoes what was started." && out_hasnt "counts as"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_INSTALLER_RC=130 RSO_GIT_REF=v0.4.9 -- --standalone
check "... with a setting of the person's own (RSO_GIT_REF): their own command, with --only added" \
    eval 'rc_is 130 && out_has "the same command again, with --only 75,80,90 at its end (a command that ends in a bare \"bash\" becomes \"bash -s -- --only 75,80,90\")" && out_hasnt "| bash -s -- --only"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_INSTALLER_RC=130 -- --standalone --no-nvme-power-settings
check "... a declined NVMe answer goes with the line, so the new run does not undo it" \
    eval 'rc_is 130 && out_has "| bash -s -- --only 75,80,90 --no-nvme-power-settings"'
done_sb
fresh_sandbox
mkdir -p "$CUR_SB/etc/rso" && echo standalone > "$CUR_SB/etc/rso/role"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_INSTALLER_RC=130 -- --standalone
check "... a role file left without ~/rso/current: once this run makes both, the --only line too" \
    eval 'rc_is 130 && out_has "| bash -s -- --only 75,80,90" && out_hasnt "it finishes or undoes what was started"'
done_sb
fresh_sandbox
mv "$CUR_SB/bin/gh" "$CUR_SB/bin/gh.stub"
cat > "$CUR_SB/bin/gh" <<'GHEOF'
#!/usr/bin/env bash
# A Ctrl+C while the key request is opened: SIGINT to the outermost bootstrap.
if [ "$1 $2" = "issue create" ]; then
    pid="$PPID" top=""
    while [ -n "$pid" ] && [ "$pid" != 1 ]; do
        if /bin/ps -o args= -p "$pid" 2>/dev/null | grep -q "bootstrap.sh"; then top="$pid"; fi
        pid="$(/bin/ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    done
    [ -z "$top" ] || kill -INT "$top"
fi
exec "$(dirname "$0")/gh.stub" "$@"
GHEOF
chmod +x "$CUR_SB/bin/gh"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a Ctrl+C before the installer: run the same command again to carry on, and the sign-in it leaves is named" \
    eval 'rc_is 130 && out_has "Interrupted. Run the same command again to carry on." && out_has "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com" && no_event "installer ran"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR_LATE=1 STUB_GH_ADMIN=false -- --standalone
check "a key registrar that answers only during the installer: asked once more, and the key checked through the release" \
    eval 'rc_is 0 && out_has "did not answer within" && event "gh api repos/JConeLab/morebees-installer/issues/42 --jq .state_reason" && out_has "the key registrar has since added this computer'"'"'s key" && out_has "the deploy key works now, and the release in ~/rso/current fetches through it" && event "gh auth logout"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=none STUB_GH_ADMIN=false -- --standalone
check "a key request still open after the installer: its address again, the command that finishes, and who to ask if it stays open" \
    eval 'rc_is 0 && out_has "Your key request is still open: https://github.com/JConeLab/morebees-installer/issues/42" && out_has "Once the key registrar answers it, point the release at the key with:" && out_has "If it stays open, send this computer" && out_has "Only the key registrar or an admin of JConeLab/MoReBeES can add this key"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VF_FAILS_FIRST=1 STUB_KEY_REFUSED_LINES=1 -- --standalone
check "a key the registrar added that GitHub does not take in yet: the key script's steps for an admin, and the key after them, are left out" \
    eval 'rc_is 0 && out_has "GitHub refused the key" && out_has "Nothing more is needed from an admin" && out_hasnt "A repository admin adds this public key" && out_hasnt "ssh-ed25519 AAAA stand-in" && out_hasnt "/settings/keys -> Add deploy key"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_KEY_VERIFY_FAILS=1 STUB_KEY_REFUSED_LINES=1 STUB_REGISTRAR=refuse STUB_GH_ADMIN=false -- --standalone
check "... a request the registrar refused keeps them: an admin may still add the key" \
    out_has "A repository admin adds this public key"
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_DEPLOYKEY_RC=1 "STUB_GH_DEPLOYKEY_ERR=error connecting to api.github.com" RSO_KEY_REGISTRAR=0 -- --standalone
check "an add whose connection never opened: no claim that a key may be tied to the sign-in, and the cause named" \
    eval 'rc_is 0 && out_has "GitHub could not be reached, so the key was not added." && out_hasnt "so the key may be on"'
done_sb
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_REGISTRAR=none -- --standalone
check "a key the person's own sign-in added: the closing lines say that sign-in holds it" \
    eval 'rc_is 0 && out_has "Future updates arrive inside the app." && out_has "This computer'"'"'s key was added with your own GitHub sign-in, and goes when that sign-in is revoked:" && out_has "GitHub revokes it a year after its last use"'
done_sb
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_REGISTRAR=none -- --standalone
check "... a key a token added: it goes with the token, and no year is claimed for a token" \
    eval 'rc_is 0 && out_has "This computer'"'"'s key was added with your own GitHub token, and goes when that token is deleted or expires." && out_hasnt "about a year from now"'
done_sb

echo "136. first-install messages, after their review (2026-12-11)"
fresh_sandbox
printf 'Raspberry Pi 4 Model B Rev 1.5\0' > "$CUR_SB/dt_model"
run_bootstrap STUB_MAKE_LAYOUT=1 --
check "no role flag on a Pi: the detection line, and no lab-wizard hint" \
    eval 'rc_is 0 && out_has "Raspberry Pi detected: this sets up MoreBees for a single rig (the standalone setup)." && out_hasnt "Pass --terminal"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 -- --standalone
check "a reused sign-in on a gh that revokes: the hint to sign it out keeps its token (--no-revoke)" \
    out_has "(To use another account, sign this one out first with gh auth logout --hostname github.com --no-revoke, then run this again.)"
done_sb
fresh_sandbox
https_release
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 STUB_GH_REPO_UNREACHABLE=1 -- --terminal
check "this run's own sign-in failing the access check with GitHub out of reach: could not confirm, and how to remove it" \
    eval 'rc_is 1 && event "gh auth login" && out_has "This run could not confirm that the session can read JConeLab/MoReBeES." && out_has "Remove it with: gh auth logout --hostname github.com" && out_hasnt "keep it if GitHub could not be" && out_hasnt "cannot read JConeLab/MoReBeES yet"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --standalone
check "a reused sign-in GitHub says cannot read the app repository: exit 3, sign it out first, and how" \
    eval 'rc_is 3 && out_has "This GitHub account cannot read JConeLab/MoReBeES yet." && out_has "sign this one out first (below)" && out_has "Remove it with: gh auth logout --hostname github.com" && out_hasnt "could not confirm" && no_event "gh auth logout"'
done_sb
fresh_sandbox
add_release v0.5.1 no
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_REGISTRAR=none STUB_GH_ADMIN=true STUB_KEY_VF_FAILS_FIRST=1 -- --standalone
check "a key the admin's own sign-in added after the registrar's wait: no late look at the request, no advice to send the key" \
    eval 'rc_is 0 && out_has "deploy key registered on JConeLab/MoReBeES with your sign-in" && out_hasnt "Your key request is still open" && out_hasnt "If it stays open, send this computer"'
done_sb
fresh_sandbox
add_release v0.5.1 no
touch "$CUR_SB/gh_session"
run_bootstrap STUB_MAKE_LAYOUT=1 GH_TOKEN=test-token STUB_REGISTRAR=refuse STUB_GH_ADMIN=false -- --standalone
check "with GH_TOKEN, what GitHub says of the token's account does not hide the warning about the stored sign-in" \
    out_has "Revoking \"GitHub CLI\" at https://github.com/settings/applications revokes all your gh"
done_sb
fresh_sandbox
as_pi5_nvme "$OTHER_DRIVE"
keep_line
printf '\n' > "$CUR_SB/tty"
run_bootstrap RSO_GIT_REF=v0.4.9 -- --standalone
check "NVMe advice for a run with a setting of the person's own: their own command, with the option added" \
    eval 'out_has "To add the settings later, run:" && out_has "the same command again, with --add-nvme-power-settings at its end (a command that ends in a bare \"bash\" becomes \"bash -s -- --add-nvme-power-settings\")" && out_hasnt "| bash -s -- --add-nvme-power-settings"'
done_sb
fresh_sandbox
https_release
touch "$CUR_SB/gh_session"
run_bootstrap -- --terminal
check "git that cannot read the app repository while GitHub says the account can, on a release that fetches over HTTPS: the sign-in is not doubted, and the release's use of it is named" \
    eval 'rc_is 1 && out_has "although GitHub says this account can read it" && out_hasnt "This run could not confirm" && out_hasnt "keep it if GitHub could not be" && out_has "The release in ~/rso/current fetches over HTTPS with that session." && test -f "$CUR_SB/gh_session"'
done_sb

# A reinstall's run journal (the app installer's phase 3b) on the sandbox's Pi.
write_journal() {  # write_journal <its target T> [<mode: keep (default) or delete>]
    mkdir -p "$CUR_SB/var/lib/morebees"
    printf '{"schema": 2, "run": "20261210T120000Z-42", "mode": "%s", "O": "v0.4.9", "T": "%s"}\n' "${2:-keep}" "$1" \
        > "$CUR_SB/var/lib/morebees/reinstall-run.json"
}
write_stub() {  # write_stub <launcher>: a reinstall's maintenance stub in its place
    printf '#!/bin/bash\n# MoreBees maintenance stub (reinstall run 20261210T120000Z-42), written by the standalone\nexit 75\n' \
        > "$CUR_SB/usr/local/bin/$1"
}
lock_file() { echo "$CUR_SB/run/lock/morebees-install.lock"; }

echo "137. a reinstall that has not finished: --only refused before routing, and how MoreBees is released"
installed_sandbox v0.5.0 yes
write_journal v0.5.0
write_stub renandstimpi-gui
run_bootstrap -- --standalone --only 75
check "exit 3, the installer not run" eval 'rc_is 3 && no_event "installer ran"'
check "says the reinstall must be finished first" \
    eval 'out_has "A reinstall has not finished on this Pi (run 20261210T120000Z-42), so --only is not run:" && out_has "that reinstall must be finished or undone first. Nothing was changed."'
check "says MoreBees stays blocked, and how that ends" \
    eval 'out_has "MoreBees stays blocked until an installer that can reinstall finishes or undoes the" && out_has "run the one-line command again, without --only (it hands the Pi to the v0.5.0 installer, the release that reinstall installs)."'
check "no GitHub sign-in" no_event "gh auth login"
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
: > "$CUR_SB/etc/rso/role"
run_bootstrap -- --standalone --only 90
check "an empty role file (a power cut): still this refusal, not the role check's" \
    eval 'rc_is 3 && out_has "so --only is not run:" && out_hasnt "This computer is set up as a MoreBees"'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
printf '    999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall keep\n' > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "--only while the reinstall's installer runs (ps's pid right-justified): exit 3, naming it" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "A MoreBees installer is running on this Pi:" && out_has "pid 999: sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh"'
check "... the unfinished reinstall, and to let that installer end" \
    eval 'out_has "so --only is not run:" && out_has "Let the installer that is running end" && out_hasnt "To finish or undo it"'
check "... the installer named before the refusal, and only once" \
    eval 'out_before "A MoreBees installer is running on this Pi:" "so --only is not run:" && [ "$(grep -cF "A MoreBees installer is running on this Pi:" "$CUR_SB/out.txt")" = 1 ]'
done_sb

installed_sandbox v0.5.0 yes
write_journal v0.5.0
run_bootstrap -- --standalone --only 20
check "a journal and no stub (the stubs not yet in place, or taken away): --only's refusal names the reinstall once, and no word that MoreBees is blocked" \
    eval 'rc_is 3 && [ "$(grep -c "A reinstall has not finished" "$CUR_SB/out.txt")" = 1 ] && out_has "To finish or undo it, run the one-line command again, without --only" && out_hasnt "maintenance stubs until then" && out_hasnt "MoreBees stays blocked"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v0.5.0
rm "$CUR_SB/alias.git"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --standalone
check "... and after another refusal: the note says --only waits, and no word that MoreBees is blocked" \
    eval 'rc_is 3 && out_has "A reinstall has not finished on this Pi (run 20261210T120000Z-42): until an installer that can reinstall" && out_has "finishes or undoes it, the one-line command runs no --only." && out_hasnt "MoreBees stays blocked"'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --only 10 --add-nvme-power-settings
check "--only 10 --add-nvme-power-settings: refused with the boot line unchanged, and told how the settings still go in" \
    eval 'rc_is 3 && line_kept && out_has "To add the NVMe power settings first, keep --add-nvme-power-settings and leave out --only:" && out_has "that run adds them where this Pi needs them, and stops for a restart, before it hands the Pi over."'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --add-nvme-power-settings
check "... and that run: the settings added, exit 5, before the hand-off" \
    eval 'rc_is 5 && ! line_kept && no_event "installer ran"'
done_sb

echo "138. a reinstall that has not finished: a full run is routed as provisioned, to the journal's target"
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.0
: > "$CUR_SB/etc/rso/role"
run_bootstrap -- --standalone --reinstall keep --non-interactive
check "exit 0, the installer ran" eval 'rc_is 0 && event "installer ran"'
check "the role check is left to the installer" out_hasnt "This computer is set up as a MoreBees"
check "not the steps of a new install" eval 'out_hasnt "An unfinished MoreBees install was found" && no_event "gh auth login"'
check "the journal's target, not the newest release" call_has "RSO_GIT_REF=v0.5.0"
check "... said so" out_has "reinstall target: v0.5.0 (the target of the reinstall that has not finished)"
check "MB_REINSTALL_SOURCE=bootstrap" call_has "MB_REINSTALL_SOURCE=bootstrap"
check "the operator's arguments, verbatim" \
    test "$(grep '^arg=' "$CUR_SB/installer_call.txt" | tr '\n' ' ')" = "arg=--reinstall arg=keep arg=--non-interactive "
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v0.5.0
rm -f "$CUR_SB/etc/rso/role" "$CUR_SB/home/rso/current"
ln -s "$CUR_SB/home/rso/releases/gone" "$CUR_SB/home/rso/current"
run_bootstrap -- --standalone
check "no role file and ~/rso/current dangling: still routed as provisioned" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_hasnt "An unfinished MoreBees install was found"'
done_sb
new_sandbox real
add_release v0.4.8 no
add_release v0.5.1 yes
sgit clone -q --bare "$CUR_SB/src" "$CUR_SB/remote.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/alias.git"
write_journal v0.5.1
run_bootstrap -- --standalone
check "a journal on a Pi with no ~/rso, role file, launcher or deploy key: routed as provisioned, to the journal's target" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.1" && call_has "MB_REINSTALL_SOURCE=bootstrap" && out_has "reinstall target: v0.5.1 (the target of the reinstall that has not finished)" && test ! -e "$CUR_SB/home/projects/RenAndStimPi" && out_hasnt "An unfinished MoreBees install was found"'
check "... the temporary copy, made from nothing, gets an origin, so the key steps run on it cleanly" \
    eval 'out_hasnt "No such remote" && out_hasnt "not work from here yet" && out_has "the key registrar added the deploy key, and it works" && grep -q "^deploy-key setup --repo $CUR_SB/home/\.cache/morebees/build\.[^ ]* --verify-first$" "$CUR_SB/events.log"'
done_sb

unfinished_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_WRITE_JOURNAL=1 STUB_INSTALLER_RC=130 -- --standalone
check "an install interrupted after its installer left a reinstall's journal: run the same command again, not --only (refused there)" \
    eval 'rc_is 130 && out_has "Interrupted. Run the same command again: it finishes or undoes what was started." && out_hasnt "--only 75,80,90"'
done_sb

echo "139. the journal's target: not refused as older than the installed release; RSO_GIT_REF still chooses"
installed_sandbox v0.5.1 yes
add_release v0.5.0 yes
write_journal v0.5.0
run_bootstrap -- --standalone
check "an older target, handed over without --allow-older-release" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_hasnt "is older than the installed"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.0
run_bootstrap RSO_GIT_REF=v0.5.1 -- --standalone
check "RSO_GIT_REF chooses another target" eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.1"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
mkdir -p "$CUR_SB/var/lib/morebees"
echo "not json" > "$CUR_SB/var/lib/morebees/reinstall-run.json"
: > "$CUR_SB/etc/rso/role"
rm -f "$CUR_SB/home/rso/current"
ln -s "$CUR_SB/home/rso/releases/gone" "$CUR_SB/home/rso/current"
run_bootstrap -- --standalone
check "a journal that cannot be read, an empty role file and ~/rso/current dangling: still routed as provisioned, the newest release" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_hasnt "An unfinished MoreBees install was found" && out_hasnt "This computer is set up as a MoreBees"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal "--upload-pack=touch"
run_bootstrap -- --standalone
check "a journal target that is not tag-shaped is dropped: the newest release, and the text reaches no command line" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_hasnt "upload-pack" && ! grep -q "upload-pack" "$CUR_SB/events.log" "$CUR_SB/installer_call.txt"'
done_sb
installed_sandbox v0.5.1 yes
add_release v0.5.0 yes
write_journal v0.5.1
run_bootstrap RSO_GIT_REF=v0.5.0 -- --standalone
check "an RSO_GIT_REF older than the installed release is still refused on a Pi with a journal" \
    eval 'rc_is 3 && out_has "RSO_GIT_REF=v0.5.0 is older than the installed v0.5.1" && no_event "installer ran"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v9.9.9
run_bootstrap -- --standalone
check "a journal whose target is gone: refused, with RSO_GIT_REF as the way out, not the same run again" \
    eval 'rc_is 3 && out_has "v9.9.9 (the target of the reinstall that has not finished) does not exist" && out_has "RSO_GIT_REF=<a release tag whose installer can reinstall> before bash." && out_hasnt "it hands the Pi to the v9.9.9 installer"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 no
write_journal v0.5.0
run_bootstrap -- --standalone
check "a journal whose target's installer cannot reinstall: the card, then RSO_GIT_REF as the way out, not --only" \
    eval 'rc_is 3 && out_has "Reinstalling it needs a release" && out_hasnt "To repair one part without reinstalling" && out_has "RSO_GIT_REF=<a release tag whose installer can reinstall> before bash." && out_hasnt "it hands the Pi to the v0.5.0 installer"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v9.9.9
run_bootstrap RSO_GIT_REF=v9.9.9 -- --standalone
check "RSO_GIT_REF naming the journal's own target, which is gone (the stub's advice): the same way out as without it" \
    eval 'rc_is 3 && out_has "v9.9.9 (the target of the reinstall that has not finished) does not exist" && out_has "RSO_GIT_REF=<a release tag whose installer can reinstall> before bash." && out_hasnt "it hands the Pi to the v9.9.9 installer"'
done_sb
installed_sandbox v0.5.1 yes
add_release v0.5.0 yes
write_journal v0.5.0
run_bootstrap RSO_GIT_REF=v0.5.0 -- --standalone
check "RSO_GIT_REF naming the journal's own target, older than the installed release: not refused as older" \
    eval 'rc_is 0 && call_has "RSO_GIT_REF=v0.5.0" && out_hasnt "is older than the installed"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v9.9.9
run_bootstrap RSO_GIT_REF=v0.5.9 -- --standalone
check "a journal whose target is gone, and a mistyped RSO_GIT_REF: the note names a release tag that can reinstall too" \
    eval 'rc_is 3 && out_has "RSO_GIT_REF=v0.5.9 does not exist" && out_has "run the one-line command again, without --only: with RSO_GIT_REF set to" && out_has "a release tag whose installer can reinstall, or without RSO_GIT_REF (it hands the Pi to the v9.9.9 installer"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.2-rc.1 yes
write_stub renandstimpi-gui
run_bootstrap -- --standalone
check "a stub but no journal, and the card: RSO_GIT_REF as the way out, not the same run again; --only still offered" \
    eval 'rc_is 3 && out_has "Reinstalling it needs a release" && out_has "To repair one part without reinstalling: --only <phase>." && out_has "RSO_GIT_REF=<a release tag whose installer can reinstall> before bash." && out_hasnt "run the one-line command again, without --only."'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.1
run_bootstrap -- --standalone --dry-run
check "--dry-run on a Pi with a journal: says a full run goes to the journal's release, then asks ~/rso/current's installer" \
    eval 'rc_is 0 && out_before "A reinstall has not finished on this Pi: a full run hands it to the installer of" "INSTALLER-OUTPUT-MARKER" && out_has "v0.5.1, which finishes or undoes it first" && out_hasnt "A full run refuses" && out_hasnt "If neither can reinstall" && call_has "arg=--dry-run" && call_has "release=v0.5.0" && call_has "MB_REINSTALL_SOURCE=<unset>"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
add_release v0.5.2 yes
write_journal v0.5.1
run_bootstrap RSO_GIT_REF=v0.5.2 -- --standalone --dry-run
check "... with RSO_GIT_REF naming another release: says a full run goes there" \
    eval 'rc_is 0 && out_has "a full run with this RSO_GIT_REF hands it to the installer of" && out_has "v0.5.2, which finishes or undoes it first" && out_has "A full run refuses RSO_GIT_REF=v0.5.2, with nothing changed, if it is a branch, a commit, a missing or older tag, or a release whose installer cannot reinstall."'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.2 yes
write_journal v0.5.1
run_bootstrap RSO_GIT_REF=v0.5.2 -- --standalone --dry-run --allow-older-release
check "... and with --allow-older-release: an older tag is not named as refused" \
    eval 'rc_is 0 && out_has "A full run refuses RSO_GIT_REF=v0.5.2, with nothing changed, if it is a branch, a commit, a missing tag, or a release whose installer cannot reinstall."'
done_sb
installed_sandbox v0.5.1 yes
add_release v0.5.0 yes
write_journal v0.5.0
run_bootstrap RSO_GIT_REF=v0.5.0 -- --standalone --dry-run
check "... with RSO_GIT_REF naming the journal's own target (the stub's advice): that release, and no refusal sentence" \
    eval 'rc_is 0 && out_has "a full run with this RSO_GIT_REF hands it to the installer of" && out_has "v0.5.0, which finishes or undoes it first" && out_hasnt "A full run refuses"'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
echo "  4242 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --dry-run
check "... while an installer runs: it lists that installer, and says a full run stops until it ends" \
    eval 'rc_is 0 && out_before "A MoreBees installer is running on this Pi:" "A full run stops until it ends." && out_has "pid 4242: sudo bash"'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
echo "  4242 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
rm "$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh"
run_bootstrap -- --standalone --dry-run
check "... and when the refusal that follows (no installer to ask) would list it again: listed once" \
    eval 'rc_is 3 && [ "$(grep -c "A MoreBees installer is running on this Pi:" "$CUR_SB/out.txt")" = 1 ] && out_has "has no standalone installer to ask"'
done_sb
installed_sandbox v0.5.0 yes
write_journal v0.5.0
rm "$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh"
run_bootstrap -- --standalone --dry-run
check "... with no installer in ~/rso/current: it does not say it shows that installer" \
    eval 'out_has "v0.5.0, which finishes or undoes it first." && out_hasnt "this shows ~/rso/current'"'"'s installer" && out_has "has no standalone installer to ask"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
write_journal v0.5.0
rm "$CUR_SB/alias.git"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --standalone
check "the journal's target only on GitHub, and a sign-in that cannot read the app: refused for the account, with the plain way out (the target was not refused)" \
    eval 'rc_is 3 && out_has "cannot read JConeLab/MoReBeES yet" && out_has "run the one-line command again, without --only (it hands the Pi to the v0.5.0 installer" && out_hasnt "with RSO_GIT_REF=<a release tag"'
done_sb
installed_sandbox v0.5.0 yes
mkdir -p "$CUR_SB/var/lib/morebees"
echo "not json" > "$CUR_SB/var/lib/morebees/reinstall-run.json"
run_bootstrap -- --standalone --dry-run
check "... with a journal that cannot be read: names no release it cannot know" \
    eval 'rc_is 0 && out_has "the release a full run picks (the installed one when its installer can reinstall, otherwise the newest), which finishes" && out_has "If neither can reinstall, a full run stops with nothing changed." && out_hasnt "the release it was installing"'
done_sb

echo "140. --only while an installer runs: refused, naming it, whatever the phase; a full run on a new or unfinished Pi too"
installed_sandbox v0.4.9 no
mkdir -p "$CUR_SB/run/lock"
if command -v flock >/dev/null 2>&1; then
    flock "$(lock_file)" sh -c 'echo $$ > "$1"; exec sleep 20' _ "$(lock_file)" &
    holder=$!
    n=0
    while [ ! -s "$(lock_file)" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    held_by="$(head -n 1 "$(lock_file)")"
    run_bootstrap -- --standalone --only 40
    check "the lock held: exit 3, the installer not run" eval 'rc_is 3 && no_event "installer ran"'
    check "names the lock's holder" eval 'out_has "A MoreBees installer is running on this Pi:" && out_has "the installer'"'"'s lock is held by process $held_by"'
    check "the lock file is left as it was" test "$(head -n 1 "$(lock_file)")" = "$held_by"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
else
    sleep 20 &
    holder=$!
    echo "$holder" > "$(lock_file)"
    run_bootstrap -- --standalone --only 40
    check "the lock's holder alive (no flock here): exit 3, the installer not run" eval 'rc_is 3 && no_event "installer ran"'
    check "names the lock's holder" out_has "the installer's lock is held by process $holder"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
fi
done_sb
installed_sandbox v0.4.9 no
echo "999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall keep" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "an install_standalone.sh process: exit 3, the installer not run" eval 'rc_is 3 && no_event "installer ran"'
check "names the process" out_has "pid 999: sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh"
check "no journal and no stub: no word of a blocked MoreBees or of a reinstall that has not finished" \
    eval 'out_hasnt "MoreBees stays blocked" && out_hasnt "A reinstall has not finished" && out_hasnt "To finish or undo it"'
done_sb
installed_sandbox v0.4.9 no
mkdir -p "$CUR_SB/run/lock"
echo 999999 > "$(lock_file)"
run_bootstrap -- --standalone --only 40
check "a lock file nobody holds: the --only run goes on" eval 'rc_is 0 && event "installer ran"'
done_sb
installed_sandbox v0.4.9 no
{
    echo "  4242 zenity --warning --title=MoreBees --text=MoreBees is being reinstalled. or: sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh"
    echo "  4243 nano /home/pi/rso/current/installers/standalone/install_standalone.sh"
    echo "  4244 sudo nano /home/pi/rso/current/installers/standalone/install_standalone.sh"
    echo "  4245 sudo less /home/pi/rso/current/installers/standalone/install_standalone.sh"
    echo "  4246 less /home/pi/rso/current/installers/standalone/install_standalone.sh"
} > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "the stub's dialog, and an editor or pager naming install_standalone.sh through sudo or not, are not installers: the --only run goes on" \
    eval 'rc_is 0 && event "installer ran" && out_hasnt "A MoreBees installer is running on this Pi"'
done_sb
installed_sandbox v0.4.9 no
{
    echo "   997 sudo -E PATH=/usr/sbin:/usr/bin RSO_GIT_REF=v0.5.2 bash /home/pi/.cache/morebees/build.Ab12/installers/standalone/install_standalone.sh"
    echo "   998 /bin/bash /home/pi/.cache/morebees/build.Ab12/installers/standalone/install_standalone.sh --reinstall keep"
} > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "sudo with options and VAR=value words before the shell, and a shell by its full path: both installers, both named" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "pid 997: sudo -E PATH=/usr/sbin:/usr/bin RSO_GIT_REF=v0.5.2" && out_has "pid 998: /bin/bash /home/pi/.cache/morebees/build.Ab12"'
done_sb
fresh_sandbox
echo "999 sudo bash /home/pi/projects/RenAndStimPi/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 40
check "a fresh Pi: refused before any sign-in" eval 'rc_is 3 && no_event "gh auth login" && no_event "installer ran"'
done_sb
fresh_sandbox
echo "  4242 sudo bash /home/pi/projects/RenAndStimPi/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone
check "a full run on a new Pi while an installer runs: exit 3, before the NVMe check, the sign-in and the copy" \
    eval 'rc_is 3 && out_has "A MoreBees installer is running on this Pi" && no_event "gh auth login" && no_event "installer ran" && out_has "Wait for it to end, then run this again. Nothing was changed."'
done_sb
fresh_sandbox
echo "  4242 sudo bash /home/pi/projects/RenAndStimPi/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
as_pi5_nvme "$KC3000"
keep_line
printf '\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "a full run on a new Pi 5 whose drive is known to disconnect, while an installer runs: exit 3 with the boot line unchanged (no NVMe change or restart)" \
    eval 'rc_is 3 && line_kept'
done_sb
unfinished_sandbox
echo "  4242 sudo bash /home/pi/projects/RenAndStimPi/installers/standalone/install_standalone.sh" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone
check "a full run on a Pi whose install stopped part way, while an installer runs: exit 3, before it says it is finishing" \
    eval 'rc_is 3 && out_has "A MoreBees installer is running on this Pi" && out_hasnt "An unfinished MoreBees install was found" && no_event "gh auth login" && no_event "installer ran"'
done_sb
fresh_sandbox
run_bootstrap -- --standalone
check "a full run on a new Pi with no installer running: not refused" eval 'rc_is 0 && event "installer ran"'
done_sb

echo "141. a maintenance stub without a journal: a refusal says MoreBees stays blocked"
installed_sandbox v0.4.9 no
write_stub rso-standalone-gui
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "exit 3, MoreBees in use" eval 'rc_is 3 && out_has "MoreBees is in use"'
check "... and blocked until a reinstall is finished" \
    eval 'out_has "MoreBees stays blocked until an installer that can reinstall finishes or undoes the" && out_has "To finish or undo it, run the one-line command again, without --only."'
done_sb
installed_sandbox v0.4.9 no
echo "4321 python3 -m renandstimpi.gui_launcher.app" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --only 75
check "no stub and no journal: the refusal alone" \
    eval 'rc_is 3 && out_hasnt "MoreBees stays blocked" && out_hasnt "A reinstall has not finished" && out_hasnt "To finish or undo it"'
done_sb

echo "142. RSO_KEEP_BUILD_CLONE reaches a reinstall's installer"
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap RSO_KEEP_BUILD_CLONE=1 -- --standalone
check "set: on the installer's command line" eval 'rc_is 0 && call_has "RSO_KEEP_BUILD_CLONE=1"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone
check "unset: not passed" eval 'rc_is 0 && call_has "RSO_KEEP_BUILD_CLONE=<unset>"'
done_sb

echo "143. a reinstall that has not finished, with v0.5.1's key steps: a full run while an installer runs, and a key set up on the temporary copy only"
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.1
echo "999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall delete" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone
check "a full run while the reinstall's installer runs: exit 3, before any sign-in or the installer" \
    eval 'rc_is 3 && no_event "installer ran" && no_event "gh auth login" && out_has "pid 999: sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh"'
check "... and it says nothing was changed" out_has "Wait for it to end, then run this again. Nothing was changed."
check "... and to let that installer end, not to run the same command again" \
    eval 'out_has "Let the installer that is running end" && out_hasnt "To finish or undo it"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.1
echo "999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall delete" > "$CUR_SB/ps.txt"
rm "$CUR_SB/alias.git"
run_bootstrap -- --standalone
check "... with a deploy key that does not answer: still no sign-in before the refusal" eval 'rc_is 3 && no_event "gh auth login"'
done_sb
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
write_journal v0.5.1
echo "999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall delete" > "$CUR_SB/ps.txt"
as_pi5_nvme "$KC3000"
keep_line
printf '\n' > "$CUR_SB/tty"
run_bootstrap -- --standalone
check "... on a Pi 5 whose drive is known to disconnect: exit 3 with the boot line unchanged (no NVMe change or restart)" \
    eval 'rc_is 3 && line_kept'
done_sb
# A Delete stopped while ~/rso/current pointed at nothing: the journal's
# target is not on the Pi, the old release and the old setup copy are in a
# trash folder, and the Pi's key does not work, so the run signs in and sets one
# up. (Stopped after the switch instead, ~/rso/current is the target: the copy
# needs no download, so no sign-in and no key step runs at all.)
installed_sandbox v0.5.0 yes
add_release v0.5.1 yes
h="$CUR_SB/home"
write_journal v0.5.1 delete
trash="$h/.morebees-trash-20261210T120000Z-42"
mkdir -p "$trash" "$h/rso/.morebees-trash-20261210T120000Z-42"
mv "$h/projects/RenAndStimPi" "$trash/00"
mv "$h/rso/releases/v0.5.0" "$h/rso/.morebees-trash-20261210T120000Z-42/01"
ln -sfn "$h/rso/releases/v0.5.1" "$h/rso/current"
setup_origin="$(sgit -C "$trash/00" remote get-url origin)"
release_origin="$(sgit -C "$h/rso/.morebees-trash-20261210T120000Z-42/01" remote get-url origin)"
rm "$CUR_SB/alias.git"
mkdir -p "$h/.ssh"
: > "$h/.ssh/rso_deploy_ed25519"
echo "ssh-ed25519 AAAA stand-in" > "$h/.ssh/rso_deploy_ed25519.pub"
run_bootstrap RSO_KEY_REGISTRAR=0 STUB_GH_ADMIN=false -- --standalone
check "routed to the journal's target, the key steps on the temporary copy" \
    eval 'call_has "RSO_GIT_REF=v0.5.1" && grep -q "^deploy-key setup --repo $CUR_SB/home/\.cache/morebees/build\.[^ ]* --key-only$" "$CUR_SB/events.log" && grep -q "^deploy-key setup --repo $CUR_SB/home/\.cache/morebees/build\.[^ ]* --verify-first$" "$CUR_SB/events.log"'
check "... no key step on ~/rso or ~/projects" \
    eval '! grep -qE "^deploy-key setup --repo $CUR_SB/home/(rso|projects)" "$CUR_SB/events.log"'
check "... no new setup copy made" test ! -e "$h/projects/RenAndStimPi"
check "... the trashed setup copy keeps its origin" test "$(sgit -C "$trash/00" remote get-url origin)" = "$setup_origin"
check "... the trashed release keeps its origin" \
    test "$(sgit -C "$h/rso/.morebees-trash-20261210T120000Z-42/01" remote get-url origin)" = "$release_origin"
done_sb

echo "144. --inventory reads only, through the installed or the target release's installer; the reinstall's flags on a Pi with no finished install are refused (B1, B9)"
installed_sandbox v0.5.2 full
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --inventory
check "--inventory, the installed release's installer has it: exit 0, that installer ran as the operator, with --inventory" \
    eval 'rc_is 0 && call_has "arg=--inventory" && grep -q "^installer=$CUR_SB/home/rso/current/installers/standalone/install_standalone.sh$" "$CUR_SB/installer_call.txt"'
check "... no sudo, no sign-in, no temporary copy, and no NVMe change on a drive known to disconnect" \
    eval '! grep -q "^sudo " "$CUR_SB/events.log" && no_event "gh auth" && test ! -e "$CUR_SB/home/.cache/morebees" && line_kept'
check "... and no install claimed" out_hasnt "is installed."
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --inventory
check "--inventory, the installed installer lacks it: the target release's installer answers, from the temporary copy, as the operator" \
    eval 'rc_is 0 && call_has "release=v0.5.2" && call_has "RSO_GIT_REF=v0.5.2" && call_has "MB_REINSTALL_SOURCE=bootstrap" && call_has "arg=--inventory"'
check "... no sudo, no NVMe change, the copy removed, and the run ends with nothing installed" \
    eval '! grep -q "^sudo " "$CUR_SB/events.log" && line_kept && no_build_left && out_has "Done; nothing was installed." && out_hasnt "is installed."'
check "... the bootstrap says what it changed before it asks" \
    eval 'out_before "before this hand-off, the bootstrap changed nothing on this Pi." "asking the MoreBees v0.5.2 installer, run from the temporary copy as you"'
done_sb
installed_sandbox v0.4.9 no
add_release v0.5.0 yes
run_bootstrap -- --standalone --inventory
check "--inventory, and the target release's installer lacks it too: exit 3, nothing run" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "The MoreBees v0.5.0 installer has no --inventory to ask (the first release with it is planned for v0.5.2). Nothing was changed." && no_build_left'
done_sb
installed_sandbox v0.5.2 full
add_release v0.5.3 full
run_bootstrap RSO_GIT_REF=v0.5.3 -- --standalone --inventory
check "--inventory with RSO_GIT_REF naming another release: that release's installer answers, not the installed one" \
    eval 'rc_is 0 && call_has "release=v0.5.3" && call_has "RSO_GIT_REF=v0.5.3" && out_has "Done; nothing was installed."'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
write_journal v0.5.2
run_bootstrap -- --standalone --inventory
check "--inventory on a Pi with a reinstall's journal: the journal's release answers, nothing installed" \
    eval 'rc_is 0 && call_has "release=v0.5.2" && call_has "arg=--inventory" && out_has "Done; nothing was installed."'
done_sb
installed_sandbox v0.5.2 full
as_pi5_nvme "$KC3000"
keep_line
run_bootstrap -- --standalone --inventory --only 20
check "--inventory with --only: refused before any check that could change the Pi, as the installer itself refuses it" \
    eval 'rc_is 3 && no_event "installer ran" && line_kept && ! grep -q "^sudo " "$CUR_SB/events.log" && out_has "--inventory only reads, so it goes on its own (or with --verbose), not with --only. Nothing was changed."'
done_sb
installed_sandbox v0.5.2 full
run_bootstrap -- --standalone --inventory --verbose
check "--inventory with --verbose: allowed, passed on" eval 'rc_is 0 && call_has "arg=--inventory" && call_has "arg=--verbose"'
done_sb
for flags in "--reinstall=delete" "--confirm-delete=testpi" "--confirm-delete testpi" "--inventory"; do
    fresh_sandbox
    # shellcheck disable=SC2086  # the flags are split on purpose
    run_bootstrap -- --standalone $flags
    first="${flags%% *}"
    case "$flags" in --reinstall*) first="--reinstall delete" ;; --confirm-delete*) first="--confirm-delete" ;; esac
    check "a new Pi, $flags: exit 3 before the sign-in, the clone and the installer" \
        eval 'rc_is 3 && out_has "Run the one-line command without it to install MoreBees. Nothing was changed." && no_event "gh auth login" && no_event "installer ran" && test ! -e "$CUR_SB/home/projects/RenAndStimPi"'
    check "... naming $first" eval 'out_has "$first needs a finished MoreBees install, and this Pi has no MoreBees install." && out_hasnt "takes keep or delete"'
    done_sb
done
fresh_sandbox
run_bootstrap -- --standalone --reinstall delete --confirm-delete=testpi
check "a new Pi, the Delete pair: both named in one refusal, before the sign-in" \
    eval 'rc_is 3 && out_has "--reinstall delete and --confirm-delete need a finished MoreBees install, and this Pi has no MoreBees install." && out_has "Run the one-line command without them to install MoreBees. Nothing was changed." && no_event "gh auth login"'
done_sb
fresh_sandbox
run_bootstrap -- --terminal --inventory --confirm-delete=x
check "the Terminal PC role: the standalone installer's options refused before the sign-in" \
    eval 'rc_is 3 && out_has "The lab setup wizard does not take the standalone Pi installer'"'"'s --inventory and --confirm-delete." && no_event "gh auth login" && no_event "wizard ran"'
done_sb
fresh_sandbox
run_bootstrap -- --terminal --reinstall keep
check "the Terminal PC role: --reinstall keep refused too (the wizard takes no --reinstall)" \
    eval 'rc_is 3 && out_has "The lab setup wizard does not take the standalone Pi installer'"'"'s --reinstall." && no_event "gh auth login"'
done_sb
fresh_sandbox
run_bootstrap -- --standalone --reinstall keep --non-interactive
check "a new Pi, --reinstall keep: not refused; the installer gets it" \
    eval 'rc_is 0 && event "installer ran" && call_has "arg=--reinstall" && call_has "arg=keep"'
check "... and just before the hand-off the bootstrap says what it changed itself" \
    eval 'out_before "before this hand-off, the bootstrap itself: signed in to GitHub and out again; downloaded or updated ~/projects/RenAndStimPi; ran this Pi'"'"'s deploy-key steps (the key works)." "handing off to the MoreBees standalone-Pi installer" && out_has "What the installer reports from here covers only what the installer does."'
done_sb
for r in "--reinstall keep" "--reinstall=keep"; do
    fresh_sandbox
    # shellcheck disable=SC2086  # "--reinstall keep" goes as its two words
    run_bootstrap STUB_MAKE_LAYOUT=1 STUB_WRITE_ROLE=1 STUB_INSTALLER_RC=130 -- --standalone $r
    check "... $r, interrupted after phase 70's cutover: the --only advice names the words to leave out (the installer refuses --reinstall with --only)" \
        eval 'rc_is 130 && out_has "the same command again, without $r, with --only 75,80,90 at its end"'
    done_sb
done
unfinished_sandbox
run_bootstrap -- --standalone --reinstall delete
check "an install that stopped part way, --reinstall delete: exit 3, before the steps that finish it" \
    eval 'rc_is 3 && out_has "--reinstall delete needs a finished MoreBees install, and the install on this Pi stopped part way." && out_has "Run the one-line command without it: it finishes the install. Nothing was changed." && out_hasnt "An unfinished MoreBees install was found" && no_event "gh auth login" && no_event "installer ran"'
done_sb
installed_sandbox v0.5.0 yes
run_bootstrap -- --standalone --reinstall keep --non-interactive
check "a reinstall whose deploy key works: just before the hand-off, the bootstrap says it changed nothing" \
    eval 'rc_is 0 && event "installer ran" && out_before "before this hand-off, the bootstrap changed nothing on this Pi." "handing off to the MoreBees v0.5.0 installer"'
done_sb
fresh_sandbox
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token -- --standalone
check "a token from GH_TOKEN and no sign-in stored here: the note claims no sign-out, since there was none to remove" \
    eval 'rc_is 0 && out_has "before this hand-off, the bootstrap itself: downloaded or updated ~/projects/RenAndStimPi; ran this Pi'"'"'s deploy-key steps (the key works)." && out_hasnt "signed out the GitHub sign-in that was already on this computer"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_GH_REVOKES=1 -- --standalone
check "... and with a sign-in stored beside the token, which the run signs out: the note names it" \
    eval 'rc_is 0 && test ! -e "$CUR_SB/gh_session" && out_has "before this hand-off, the bootstrap itself: signed out the GitHub sign-in that was already on this computer; downloaded or updated ~/projects/RenAndStimPi; ran this Pi'"'"'s deploy-key steps (the key works)."'
done_sb
installed_sandbox v0.5.2 full
add_release v0.5.3 full
write_journal v0.5.3
run_bootstrap -- --standalone --inventory
check "--inventory on a Pi whose installed release has it, with a journal naming another: the journal's release answers, from the copy" \
    eval 'rc_is 0 && call_has "release=v0.5.3" && grep -q "^installer=$CUR_SB/home/\.cache/morebees/build\.[^/]*/installers/standalone/install_standalone.sh$" "$CUR_SB/installer_call.txt"'
done_sb
installed_sandbox v0.5.0 yes
run_bootstrap -- --standalone --inventory
check "--inventory, the installed release can reinstall but lacks --inventory: its copy is asked, and the run stops with nothing run" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "The MoreBees v0.5.0 installer has no --inventory to ask (the first release with it is planned for v0.5.2). Nothing was changed." && no_build_left'
done_sb
installed_sandbox v0.5.2 full
add_release v0.5.3 full
sgit -C "$CUR_SB/home/rso/releases/v0.5.2" commit -q --allow-empty -m untagged
run_bootstrap -- --standalone --inventory
check "--inventory with ~/rso/current at no tag: the release a full run picks answers (the newest), not ~/rso/current's" \
    eval 'rc_is 0 && call_has "release=v0.5.3" && call_has "RSO_GIT_REF=v0.5.3" && out_hasnt "asking the installed release'"'"'s installer"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
write_journal v0.5.2
echo "999 sudo bash /home/pi/rso/current/installers/standalone/install_standalone.sh --reinstall keep" > "$CUR_SB/ps.txt"
run_bootstrap -- --standalone --inventory
check "--inventory from the target release while a reinstall's installer runs: exit 3, no copy, no sign-in" \
    eval 'rc_is 3 && out_has "A MoreBees installer is running on this Pi" && no_event "installer ran" && no_event "gh auth" && test ! -e "$CUR_SB/home/.cache/morebees"'
done_sb
installed_sandbox v0.5.3 full
add_release v0.5.2 full
run_bootstrap RSO_GIT_REF=v0.5.2 -- --standalone --inventory
check "--inventory with RSO_GIT_REF older than the installed release: not refused; that release's inventory answers" \
    eval 'rc_is 0 && call_has "release=v0.5.2" && call_has "RSO_GIT_REF=v0.5.2" && out_hasnt "is older than the installed" && out_has "Done; nothing was installed."'
done_sb
installed_sandbox v0.5.2 full
run_bootstrap -- --standalone --inventory --help
check "--inventory with --help: the installed release's installer prints its help, given --help without --inventory" \
    eval 'rc_is 0 && out_has "  --inventory          print what is installed and what a reinstall would do" && no_event "installer ran" && out_hasnt "--inventory only reads"'
done_sb
installed_sandbox v0.5.1 no
run_bootstrap -- --standalone --inventory --help
check "... and on a Pi whose installed release has no --inventory (v0.5.1 and older), which would stop at it: its help, no copy, no sign-in" \
    eval 'rc_is 0 && out_has "  --only <k[,k...]>    run only these phases" && out_hasnt "Unknown option" && no_event "installer ran" && no_event "gh auth" && out_hasnt "temporary"'
done_sb
installed_sandbox v0.5.1 no
run_bootstrap -- --standalone --inventory -h
check "... -h too: the installed release's installer gets -h, and no --inventory" \
    eval 'rc_is 0 && call_has "arg=-h" && ! call_has "arg=--inventory" && call_has "release=v0.5.1"'
done_sb
installed_sandbox v0.5.1 no
run_bootstrap -- --standalone --inventory -h --only 20
check "... and with --only: the --only run gets -h and --only, and no --inventory" \
    eval 'rc_is 0 && call_has "arg=-h" && call_has "arg=--only" && ! call_has "arg=--inventory" && out_hasnt "Unknown option"'
done_sb
installed_sandbox v0.5.2 full
run_bootstrap -- --standalone --no-nvme-power-settings --inventory
check "--inventory with --no-nvme-power-settings: accepted, and the installed release answers" \
    eval 'rc_is 0 && call_has "arg=--inventory" && out_hasnt "--inventory only reads"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
write_journal v0.5.2
run_bootstrap -- --standalone --inventory --help
check "... on a Pi with an unfinished reinstall: the reinstall is named first, as for --help alone" \
    eval 'rc_is 0 && out_before "A reinstall has not finished on this Pi: a full run hands it to the installer of" "  --only <k[,k...]>    run only these phases" && no_event "installer ran"'
done_sb
installed_sandbox v0.5.2 full
run_bootstrap -- --standalone --add-nvme-power-settings --inventory
check "--inventory with --add-nvme-power-settings: refused, since --inventory skips the NVMe check" \
    eval 'rc_is 3 && no_event "installer ran" && out_has "--inventory only reads and skips the NVMe check, so --add-nvme-power-settings would do nothing; leave it out. Nothing was changed."'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
mkdir -p "$CUR_SB/home/.ssh"
: > "$CUR_SB/home/.ssh/rso_deploy_ed25519"
run_bootstrap -- --standalone --inventory
check "--inventory, ~/rso/current on HTTPS with no sign-in, and a deploy key that works: fetched through the key, no sign-in" \
    eval 'rc_is 0 && no_event "gh auth login" && call_has "release=v0.5.2" && out_has "Done; nothing was installed."'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
run_bootstrap -- --standalone --inventory
check "--inventory that reused a sign-in already here: the sign-in stays, and gh's git helper lines are as they were (none)" \
    eval 'rc_is 0 && event "gh auth setup-git" && test -f "$CUR_SB/gh_session" && no_event "gh auth logout" && gh_helpers_gone && out_has "Done; nothing was installed."'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
for h in github.com gist.github.com; do
    sgit config --global --add "credential.https://$h.helper" ""
    sgit config --global --add "credential.https://$h.helper" "!/usr/bin/gh auth git-credential"
done
sgit config --global credential.helper store
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap -- --standalone --inventory
check "--inventory that reused a sign-in, gh's lines already here and another helper after them: ~/.gitconfig byte for byte as before (their place and order kept)" \
    eval 'rc_is 0 && event "gh auth setup-git" && test -f "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
sgit config --global --add credential.https://github.com.helper "/usr/local/bin/other-tool"
sgit config --global credential.helper store
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap -- --standalone --inventory
check "--inventory that had to sign in, with another tool's helper for github.com and another helper after it: signed out, and ~/.gitconfig byte for byte as before" \
    eval 'rc_is 0 && event "gh auth login" && event "gh auth setup-git" && event "gh auth logout" && test ! -e "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 STUB_GH_REPO_UNREACHABLE=1 -- --standalone --inventory
check "--inventory that signed in, then could not read the app with GitHub out of reach: the run fails, and its exit signs that sign-in out and puts ~/.gitconfig back" \
    eval 'rc_is 1 && event "gh auth login" && event "gh auth logout" && test ! -e "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig" && no_event "installer ran"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --standalone --inventory
check "--inventory that signed in with an account GitHub says cannot read the app: refused, signed out, and ~/.gitconfig put back" \
    eval 'rc_is 3 && out_has "cannot read JConeLab/MoReBeES yet" && event "gh auth logout" && test ! -e "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig" && no_event "installer ran"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
touch "$CUR_SB/gh_session"
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap STUB_GH_LOGIN_NO_ACCESS=1 -- --standalone --inventory
check "--inventory with a sign-in already here that GitHub says cannot read the app: it stays, and the command that removes it follows the refusal" \
    eval 'rc_is 3 && out_before "sign this one out first (below)." "Remove it with: gh auth logout --hostname github.com" && test -f "$CUR_SB/gh_session" && no_event "gh auth logout" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
sgit config --global --add credential.https://github.com.helper "/usr/local/bin/other-tool"
sgit config --global credential.https://github.com.username me
sgit config --global credential.helper store
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap -- --standalone --inventory
check "--inventory that signed in, with another key after another tool's helper in github.com's section: ~/.gitconfig byte for byte as before" \
    eval 'rc_is 0 && event "gh auth setup-git" && event "gh auth logout" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
for h in github.com gist.github.com; do
    sgit config --global --add "credential.https://$h.helper" ""
    sgit config --global --add "credential.https://$h.helper" "!/usr/bin/gh auth git-credential"
done
sgit config --global credential.https://github.com.username me
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap -- --standalone --inventory
check "--inventory that reused a sign-in, with gh's lines and another key after them in github.com's section: ~/.gitconfig byte for byte as before" \
    eval 'rc_is 0 && event "gh auth setup-git" && test -f "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
sgit config --global --add credential.https://github.com.helper ""
sgit config --global --add credential.https://github.com.helper "!/usr/bin/gh auth git-credential"
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
run_bootstrap -- --standalone --inventory
check "--inventory that had to sign in: that sign-in goes, and gh's git helper lines are put back as they were (~/.gitconfig byte for byte)" \
    eval 'rc_is 0 && event "gh auth login" && event "gh auth logout" && test ! -e "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
check "... and the sign-in's explanation is this run's: only to download the release whose installer answers" \
    eval 'out_has "this run uses that sign-in only to" && out_hasnt "this computer uses that sign-in to"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_SESSION_REVOKED=1 -- --standalone --inventory
check "--inventory with a sign-in stored here that GitHub does not accept: refused, and no sign-in over it" \
    eval 'rc_is 3 && out_has "--inventory does not sign in over it, since a new sign-in would replace that one." && no_event "gh auth login" && no_event "gh auth logout" && test -f "$CUR_SB/gh_session" && no_event "installer ran"'
check "... and the command that removes it, as the other routes give it" \
    eval 'out_before "Run it again later; or remove that sign-in, then run it again." "To remove it: gh auth logout --hostname github.com"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_SESSION_REVOKED=1 STUB_GH_REVOKES=1 -- --standalone --inventory
check "... on a gh that revokes when it signs out: --no-revoke, which keeps any deploy key that sign-in added" \
    eval 'rc_is 3 && out_has "To remove it: gh auth logout --hostname github.com --no-revoke" && test -f "$CUR_SB/gh_session"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
touch "$CUR_SB/gh_session"
run_bootstrap STUB_GH_SESSION_REVOKED=1 -- --standalone --inventory
check "... with ~/rso/current fetching over HTTPS with that sign-in: it stays, and no command removes it" \
    eval 'rc_is 3 && out_has "The release in ~/rso/current fetches over HTTPS with it, so it stays" && out_hasnt "gh auth logout" && test -f "$CUR_SB/gh_session" && no_event "gh auth login"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.0 no
rm "$CUR_SB/alias.git"
ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
touch "$CUR_SB/gh_session"
run_bootstrap -- --standalone --inventory
check "--inventory refused after reusing a sign-in (the card: no release newer than v0.5.1 can reinstall): the sign-in stays, and the helper lines are as they were" \
    eval 'rc_is 3 && event "gh auth setup-git" && test -f "$CUR_SB/gh_session" && no_event "gh auth logout" && gh_helpers_gone'
done_sb
for flags in "--reinstall" "--reinstall=foo"; do
    fresh_sandbox
    run_bootstrap -- --standalone "$flags"
    check "a new Pi, $flags with no value it takes: exit 3 before the sign-in, as --reinstall delete, saying what --reinstall takes" \
        eval 'rc_is 3 && out_has "--reinstall needs a finished MoreBees install, and this Pi has no MoreBees install." && out_has "(--reinstall takes keep or delete: keep goes on to the installer here, delete has nothing to delete.)" && no_event "gh auth login" && no_event "installer ran"'
    done_sb
done
# shellcheck disable=SC2034,SC2329  # read and called by the function loaded with eval
if (
    # signin_fallback on the inventory route: no package is installed (C7), and
    # only what the sign-in uses is needed (git and gh, not curl).
    eval "$(sed -n '/^signin_fallback() {/,/^}/p' "$SCRIPT")"
    warn() { :; }
    refuse() { printf 'REFUSED: %s\n' "$*"; exit 3; }
    ensure_prereqs() { echo "ENSURE"; }
    github_signin() { echo "SIGNIN"; }
    MISSING=""
    command() {
        if [ "$1" = -v ]; then
            case " $MISSING " in *" $2 "*) return 1 ;; esac
            case "$2" in git | gh | curl) return 0 ;; esac
        fi
        builtin command "$@"
    }
    APP_SLUG=JConeLab/RenAndStimPi APP_SHOWN=JConeLab/MoReBeES SIGNIN_REACHED=0 INVENTORY_RUN=1
    MISSING=gh
    out="$(signin_fallback || true)"
    case "$out" in *"REFUSED: --inventory installs nothing, and signing in to GitHub here needs gh, which is not installed. To see the inventory, install the GitHub CLI (https://github.com/cli/cli/blob/trunk/docs/install_linux.md), then run the same command again. Without --inventory, the command reinstalls. Nothing was changed."*) ;; *) echo "    got (no gh): $out"; exit 1 ;; esac
    case "$out" in *ENSURE*|*SIGNIN*) echo "    got (no gh): $out"; exit 1 ;; esac
    MISSING=git
    out="$(signin_fallback || true)"
    case "$out" in *"needs git, which is not installed. To see the inventory, install git (sudo apt-get install git), then"*) ;; *) echo "    got (no git): $out"; exit 1 ;; esac
    MISSING=curl
    out="$(signin_fallback || true)"
    [ "$out" = "SIGNIN" ] || { echo "    got (no curl): $out"; exit 1; }
    MISSING="" INVENTORY_RUN=0
    out="$(signin_fallback || true)"
    [ "$out" = "ENSURE${NL}SIGNIN" ] || { echo "    got (full run): $out"; exit 1; }
); then
    echo "  ok  - --inventory never installs a package: no git or gh is a refusal that says how to install it, no curl is no refusal; a full run installs what is missing"; PASS=$((PASS + 1))
else
    echo "  FAIL - --inventory never installs a package: no git or gh is a refusal that says how to install it, no curl is no refusal; a full run installs what is missing"; FAIL=$((FAIL + 1))
fi
# shellcheck disable=SC2034,SC2329  # read and called by the functions loaded with eval
if (
    # gh's git helper lines go back as they were, in the file that git config
    # --global writes: the record and restore loaded alone, with git. The cases
    # run twice: key by key (no byte copy, as the --inventory route goes for a
    # file it cannot copy), then from the --inventory route's byte copy. The last
    # two are that route's own: the section twice, and a symlinked file.
    eval "$(sed -n -e '/^_gh_git_config_file() {/,/^}/p' -e '/^_gh_helper_record() {/,/^}/p' \
        -e '/^_save_gh_git_helpers() {/,/^}/p' -e '/^_restore_gh_git_helper() {/,/^}/p' \
        -e '/^_restore_gh_git_helpers() {/,/^}/p' -e '/^_gh_helpers_only_change() {/,/^}/p' \
        -e '/^_gh_put_back_copy() {/,/^}/p' "$SCRIPT")"
    _log() { :; }
    GH_PUTBACK_TMP=""   # a global of the bootstrap's, as it starts
    t="$(mktemp -d)"
    trap 'rm -rf "$t"' EXIT
    export HOME="$t/h" XDG_CONFIG_HOME="$t/h/.config" GIT_CONFIG_NOSYSTEM=1 TMPDIR="$t/tmp"
    mkdir -p "$HOME" "$TMPDIR"
    setup_git() {   # as gh auth setup-git, through git config --global
        local h
        for h in github.com gist.github.com; do
            git config --global --replace-all "credential.https://$h.helper" ""
            git config --global --add "credential.https://$h.helper" "!/usr/bin/gh auth git-credential"
        done
    }
    fail() { echo "    ($mode) $*"; exit 1; }
    # After a save: a byte copy on the --inventory route only.
    copy_made() {
        if [ "$mode" = "byte copy" ]; then
            [ -f "$GH_HELPERS_COPY" ] || fail "$1: no byte copy made"
        else
            [ -z "$GH_HELPERS_COPY" ] || fail "$1: a byte copy made without --inventory"
        fi
    }
    # After a restore: no byte copy left, and no file beside the config.
    left_nothing() {
        { [ -z "$GH_HELPERS_COPY" ] && [ -z "$(ls -A "$TMPDIR")" ] \
            && [ -z "$(find "$t" -name '.gitconfig.morebees.*')" ]; } || fail "$1: a temporary file left behind"
    }
    cases() {
        unset GIT_CONFIG_GLOBAL
        rm -rf "$HOME/.gitconfig" "$XDG_CONFIG_HOME"
        # No file before: none after.
        _save_gh_git_helpers; setup_git; _restore_gh_git_helpers
        [ ! -e "$HOME/.gitconfig" ] || fail "no ~/.gitconfig before, one after: $(cat "$HOME/.gitconfig")"
        left_nothing "no file"
        # Values git escapes (a newline, double quotes) and values the record's printf %q
        # and eval must carry ($, ! and '), then another section.
        git config --global --add credential.https://github.com.helper "!f() { echo a
b; }; f"
        git config --global --add credential.https://github.com.helper "it's \"q\" \$HOME !x"
        git config --global credential.helper store
        chmod 640 "$HOME/.gitconfig"
        cp "$HOME/.gitconfig" "$t/before"
        _save_gh_git_helpers; copy_made "quoted values"; setup_git; _restore_gh_git_helpers
        cmp -s "$t/before" "$HOME/.gitconfig" || fail "not as before: $(cat "$HOME/.gitconfig")"
        [ -n "$(find "$HOME/.gitconfig" -perm 640)" ] || fail "the file's mode not kept"
        left_nothing "quoted values"
        # Another change meanwhile (another program's): kept, and gh's keys as before.
        printf '[credential "https://github.com"]\n\thelper = other\n' > "$HOME/.gitconfig"
        _save_gh_git_helpers; copy_made "another change meanwhile"; setup_git
        git config --global user.name meanwhile
        _restore_gh_git_helpers
        { [ "$(git config --global user.name)" = meanwhile ] \
            && [ "$(git config --global --get-all credential.https://github.com.helper)" = other ] \
            && ! git config --global --get-all credential.https://gist.github.com.helper >/dev/null; } \
            || fail "another change meanwhile: not kept, or gh's keys not as before: $(cat "$HOME/.gitconfig")"
        left_nothing "another change meanwhile"
        # A file git cannot parse is left alone: not even written again (the same inode).
        printf '[broken\n' > "$HOME/.gitconfig"
        cp "$HOME/.gitconfig" "$t/before"
        ln "$HOME/.gitconfig" "$t/same"
        _save_gh_git_helpers
        [ "$GH_HELPER_GITHUB" = unknown ] || fail "a file git cannot parse recorded as: $GH_HELPER_GITHUB"
        setup_git 2>/dev/null; _restore_gh_git_helpers
        { cmp -s "$t/before" "$HOME/.gitconfig" && [ "$HOME/.gitconfig" -ef "$t/same" ]; } \
            || fail "a file git cannot parse was written"
        rm -f "$t/same"
        left_nothing "unparsable"
        # Only the XDG file: setup-git writes it, it is put back, and no ~/.gitconfig appears.
        rm -f "$HOME/.gitconfig"
        mkdir -p "$XDG_CONFIG_HOME/git"
        printf '[credential "https://github.com"]\n\thelper = other\n[credential]\n\thelper = store\n' > "$XDG_CONFIG_HOME/git/config"
        cp "$XDG_CONFIG_HOME/git/config" "$t/before"
        _save_gh_git_helpers
        [ "$GH_HELPERS_FILE" = "$XDG_CONFIG_HOME/git/config" ] || fail "the XDG file not chosen: $GH_HELPERS_FILE"
        copy_made "the XDG file"
        setup_git; _restore_gh_git_helpers
        { cmp -s "$t/before" "$XDG_CONFIG_HOME/git/config" && [ ! -e "$HOME/.gitconfig" ]; } || fail "the XDG file not as before: $(cat "$XDG_CONFIG_HOME/git/config")"
        left_nothing "the XDG file"
        # GIT_CONFIG_GLOBAL: that file.
        export GIT_CONFIG_GLOBAL="$t/global"
        printf '[credential "https://github.com"]\n\thelper = other\n' > "$GIT_CONFIG_GLOBAL"
        cp "$GIT_CONFIG_GLOBAL" "$t/before"
        _save_gh_git_helpers; copy_made "GIT_CONFIG_GLOBAL"; setup_git; _restore_gh_git_helpers
        cmp -s "$t/before" "$GIT_CONFIG_GLOBAL" || fail "GIT_CONFIG_GLOBAL's file not as before: $(cat "$GIT_CONFIG_GLOBAL")"
        left_nothing "GIT_CONFIG_GLOBAL"
        unset GIT_CONFIG_GLOBAL
    }
    mode="key by key" INVENTORY_RUN=0; cases
    mode="byte copy" INVENTORY_RUN=1; cases
    # github.com's section twice, another helper between them. Key by key,
    # --replace-all writes the first section's helper in the second, after that
    # helper (another order); the byte copy keeps it where it was.
    rm -rf "$HOME/.gitconfig" "$XDG_CONFIG_HOME"
    printf '[credential "https://github.com"]\n\thelper = other\n[credential]\n\thelper = store\n[credential "https://github.com"]\n\tusername = me\n' > "$HOME/.gitconfig"
    cp "$HOME/.gitconfig" "$t/before"
    _save_gh_git_helpers; copy_made "the section twice"; setup_git; _restore_gh_git_helpers
    cmp -s "$t/before" "$HOME/.gitconfig" || fail "the section twice: not as before: $(cat "$HOME/.gitconfig")"
    left_nothing "the section twice"
    # A symlinked ~/.gitconfig (a dotfiles manager): no byte copy, which would put
    # a file in place of the link; key by key, git writes through the link.
    rm -f "$HOME/.gitconfig"
    mkdir -p "$t/dotfiles"
    printf '[credential "https://github.com"]\n\thelper = other\n' > "$t/dotfiles/gitconfig"
    ln -s "$t/dotfiles/gitconfig" "$HOME/.gitconfig"
    cp "$t/dotfiles/gitconfig" "$t/before"
    _save_gh_git_helpers
    [ -z "$GH_HELPERS_COPY" ] || fail "a byte copy of a symlinked file"
    setup_git; _restore_gh_git_helpers
    { [ -L "$HOME/.gitconfig" ] && cmp -s "$t/before" "$t/dotfiles/gitconfig"; } \
        || fail "the symlinked file: no longer a link, or not as before: $(cat "$t/dotfiles/gitconfig")"
    left_nothing "a symlinked file"
    # git holding the file's lock (git config writes through <file>.lock): the copy
    # is not put back over it (key by key, git config then waits for no one and
    # changes nothing either).
    rm -f "$HOME/.gitconfig"
    printf '[credential "https://github.com"]\n\thelper = other\n' > "$HOME/.gitconfig"
    _save_gh_git_helpers; setup_git
    cp "$HOME/.gitconfig" "$t/after_setup"
    : > "$HOME/.gitconfig.lock"
    _restore_gh_git_helpers 2>/dev/null
    { cmp -s "$t/after_setup" "$HOME/.gitconfig" && [ -e "$HOME/.gitconfig.lock" ]; } \
        || fail "git's lock held: the copy was put back over it"
    rm -f "$HOME/.gitconfig.lock"
    left_nothing "git's lock"
    # A put-back cut short (a signal between its write and its rename) left its
    # file beside the config: the next restore, _on_exit's, removes it.
    printf '[credential "https://github.com"]\n\thelper = other\n' > "$HOME/.gitconfig"
    cp "$HOME/.gitconfig" "$t/before"
    _save_gh_git_helpers; setup_git
    GH_PUTBACK_TMP="$HOME/.gitconfig.morebees.cutshort"
    cp "$HOME/.gitconfig" "$GH_PUTBACK_TMP"
    _restore_gh_git_helpers
    cmp -s "$t/before" "$HOME/.gitconfig" || fail "after a put-back cut short: not as before: $(cat "$HOME/.gitconfig")"
    left_nothing "a put-back cut short"
); then
    echo "  ok  - gh's git helper lines go back as they were, key by key and from the --inventory route's byte copy (none, quoted values and the mode, another change meanwhile, unparsable, XDG, GIT_CONFIG_GLOBAL; the section twice, a symlinked file, git's lock, a put-back cut short)"; PASS=$((PASS + 1))
else
    echo "  FAIL - gh's git helper lines go back as they were, key by key and from the --inventory route's byte copy (none, quoted values and the mode, another change meanwhile, unparsable, XDG, GIT_CONFIG_GLOBAL; the section twice, a symlinked file, git's lock, a put-back cut short)"; FAIL=$((FAIL + 1))
fi
# shellcheck disable=SC2034,SC2329  # read and called by the function loaded with eval
if (
    # The note itself, each branch, loaded alone as section 19 loads semver_cmp.
    eval "$(sed -n '/^_bootstrap_changes_note() {/,/^}/p' "$SCRIPT")"
    unset GH_TOKEN GITHUB_TOKEN   # as run_bootstrap's env -i: the note reads both
    info() { echo "$*"; }
    gh() { :; }
    stored=0 STORED_BESIDE_TOKEN=0
    _stored_signin() { [ "$stored" = 1 ]; }
    HOME=/home/pi
    ok=1
    # Both lines: the second follows a change and only a change.
    want() {
        local exp="$1"
        case "$exp" in
            *"changed nothing on this Pi.") ;;
            *) exp="$exp"$'\n'"What the installer reports from here covers only what the installer does." ;;
        esac
        got="$(_bootstrap_changes_note)"
        [ "$got" = "$exp" ] || { echo "    got: $got"; echo "    want: $exp"; ok=0; }
    }
    PREREQS_INSTALLED="git, curl, the GitHub CLI" DID_LOGIN=1 SIGNED_OUT=1 APP_DIR=/home/pi/projects/RenAndStimPi KEY_STEPS_RAN=1 SSH_VERIFIED=1
    want "before this hand-off, the bootstrap itself: installed git, curl and the GitHub CLI; signed in to GitHub and out again; downloaded or updated ~/projects/RenAndStimPi; ran this Pi's deploy-key steps (the key works)."
    PREREQS_INSTALLED="curl" stored=1 SSH_VERIFIED=0
    want "before this hand-off, the bootstrap itself: installed curl; signed in to GitHub (the sign-in could not be removed: see above); downloaded or updated ~/projects/RenAndStimPi; ran this Pi's deploy-key steps (the key does not work yet)."
    PREREQS_INSTALLED="" DID_LOGIN=0 SIGNED_OUT=1 stored=0 APP_DIR="" KEY_STEPS_RAN=0
    want "before this hand-off, the bootstrap itself: signed out the GitHub sign-in that was already on this computer."
    DID_LOGIN=1 SIGNED_OUT=0
    want "before this hand-off, the bootstrap itself: signed in to GitHub."
    DID_LOGIN=0 SIGNED_OUT=0
    want "before this hand-off, the bootstrap changed nothing on this Pi."
    # A token in GH_TOKEN: a sign-out removes only a sign-in stored beside it.
    GH_TOKEN=test-token SIGNED_OUT=1
    want "before this hand-off, the bootstrap changed nothing on this Pi."
    STORED_BESIDE_TOKEN=1
    want "before this hand-off, the bootstrap itself: signed out the GitHub sign-in that was already on this computer."
    unset GH_TOKEN
    [ "$ok" = 1 ]
); then
    echo "  ok  - the note before a hand-off, each of its branches"; PASS=$((PASS + 1))
else
    echo "  FAIL - the note before a hand-off, each of its branches"; FAIL=$((FAIL + 1))
fi

echo "145. a Ctrl+C while the run signs out of GitHub: the sign-in it leaves is named, and a run again signs it out; --inventory signs it out on its way out; a sign-out that ran to its end is not repeated"
# sign_out sets SIGNED_OUT once its sign-out and gh's helper lines are done, so a
# run stopped before then still says what it leaves (_on_exit). The interruption lands in its two calls to GitHub: the
# question whether the account can add deploy keys (a gh that does not revoke
# on logout, as Debian's 2.23.0), and a revoking gh's logout. The gh stand-in
# sends SIGINT to the outermost bootstrap and, interrupted with it, gives no
# answer; it does so once, and later calls get the stub's answers.
interrupt_gh() {  # interrupt_gh <case pattern for gh's arguments>
    mv "$CUR_SB/bin/gh" "$CUR_SB/bin/gh.stub"
    cat > "$CUR_SB/bin/gh" <<GHEOF
#!/usr/bin/env bash
case " \$* " in *" --help "*) exec "\$(dirname "\$0")/gh.stub" "\$@" ;; esac
case "\$*" in
    $1)
        [ ! -e "\$STUB_DIR/gh_interrupted" ] || exec "\$(dirname "\$0")/gh.stub" "\$@"
        : > "\$STUB_DIR/gh_interrupted"
        echo "gh \$* (interrupted)" >> "\$STUB_DIR/events.log"
        pid="\$PPID" top=""
        # The top of the unbroken chain of bootstrap processes (its subshells
        # have the same arguments), not a shell above it that names the script.
        while [ -n "\$pid" ] && [ "\$pid" != 1 ]; do
            if /bin/ps -o args= -p "\$pid" 2>/dev/null | grep -q "bootstrap.sh"; then top="\$pid"
            elif [ -n "\$top" ]; then break; fi
            pid="\$(/bin/ps -o ppid= -p "\$pid" 2>/dev/null | tr -d ' ')"
        done
        [ -z "\$top" ] || kill -INT "\$top"
        exit 130 ;;
esac
exec "\$(dirname "\$0")/gh.stub" "\$@"
GHEOF
    chmod +x "$CUR_SB/bin/gh"
}
fresh_sandbox
interrupt_gh '"api repos/JConeLab/RenAndStimPi --jq .permissions.admin"'
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "a Ctrl+C while the sign-out asks GitHub about the account (a gh that does not revoke): the sign-in it leaves is named" \
    eval 'rc_is 130 && out_before "the key registrar added the deploy key, and it works" "Interrupted. Run the same command again to carry on." && event "--jq .permissions.admin (interrupted)" && out_has "this run ended early; your GitHub session is still signed in on this box." && grep -q "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com\$" "$CUR_SB/out.txt" && out_hasnt "signed your GitHub account out" && out_hasnt "added this computer'"'"'s deploy key" && test -f "$CUR_SB/gh_session" && no_event "gh auth logout" && no_event "installer ran"'
mv "$CUR_SB/bin/gh.stub" "$CUR_SB/bin/gh"
: > "$CUR_SB/events.log"
run_bootstrap STUB_MAKE_LAYOUT=1 -- --standalone
check "... a run again reuses that sign-in and signs it out once the deploy key works" \
    eval 'rc_is 0 && no_event "gh auth login" && event "gh auth logout --hostname github.com" && out_has "signed your GitHub account out of this computer" && test ! -f "$CUR_SB/gh_session" && event "installer ran"'
done_sb
fresh_sandbox
interrupt_gh '"auth logout --hostname github.com"'
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 -- --standalone
check "a Ctrl+C during a revoking gh's logout: the sign-in it leaves is named, with the command that removes it" \
    eval 'rc_is 130 && event "gh auth logout --hostname github.com (interrupted)" && out_has "this run ended early; your GitHub session is still signed in on this box." && grep -q "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com\$" "$CUR_SB/out.txt" && out_has "(this gh also revokes its token on GitHub)" && out_hasnt "signed your GitHub account out" && test -f "$CUR_SB/gh_session" && no_event "--no-revoke" && no_event "installer ran"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
interrupt_gh '"auth logout --hostname github.com"'
run_bootstrap GH_TOKEN=test-token STUB_MAKE_LAYOUT=1 -- --standalone
check "with a token from GH_TOKEN, a Ctrl+C while the sign-in stored beside it is signed out: that sign-in is named" \
    eval 'rc_is 130 && event "gh auth logout --hostname github.com (interrupted)" && out_has "this run ended early; a GitHub session is still stored on this box (this run used the token, not that session)." && out_has "Remove it with: env -u GH_TOKEN -u GITHUB_TOKEN gh auth logout --hostname github.com" && out_hasnt "signed out the GitHub session stored on this computer" && test -f "$CUR_SB/gh_session" && no_event "installer ran"'
done_sb
installed_sandbox v0.5.1 no
add_release v0.5.2 full
rm "$CUR_SB/alias.git"
sgit -C "$CUR_SB/home/rso/current" remote set-url origin "https://github.com/JConeLab/RenAndStimPi.git"
sgit config --global --add credential.https://github.com.helper ""
sgit config --global --add credential.https://github.com.helper "!/usr/bin/gh auth git-credential"
cp "$CUR_SB/home/.gitconfig" "$CUR_SB/gitconfig_before"
interrupt_gh '"api repos/JConeLab/RenAndStimPi --jq .permissions.admin"'
run_bootstrap -- --standalone --inventory
check "--inventory that had to sign in, stopped while signing out: the way out signs that sign-in out, without asking GitHub again, and ~/.gitconfig is as before" \
    eval 'rc_is 130 && event "--jq .permissions.admin (interrupted)" && test "$(grep -c -- "--jq .permissions.admin" "$CUR_SB/events.log")" = 1 && event "gh auth logout --hostname github.com" && out_has "signed your GitHub account out of this computer" && test ! -e "$CUR_SB/gh_session" && cmp -s "$CUR_SB/gitconfig_before" "$CUR_SB/home/.gitconfig"'
done_sb
fresh_sandbox
interrupt_gh '"auth logout --hostname github.com --no-revoke"'
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_REVOKES=1 STUB_REGISTRAR=none -- --standalone
check "a Ctrl+C while an admin's sign-in that added the key is signed out (--no-revoke): the advice keeps the key, and says the key hangs on that sign-in" \
    eval 'rc_is 130 && event "gh auth logout --hostname github.com --no-revoke (interrupted)" && grep -q "A run again reuses this sign-in; if you stop here, remove it with: gh auth logout --hostname github.com --no-revoke\$" "$CUR_SB/out.txt" && out_has "That sign-in added this computer'"'"'s deploy key, so revoking it deletes the key, and GitHub" && test -f "$CUR_SB/gh_session" && no_event "installer ran"'
done_sb
# A sign-out that ran to its end sets SIGNED_OUT on each of its two paths, so finish_auth does not sign out again.
fresh_sandbox
run_bootstrap STUB_MAKE_LAYOUT=1 STUB_GH_LOGOUT_KEEPS=1 -- --standalone
check "a sign-out that could not remove the sign-in: tried and reported once, and the hand-off note says so" \
    eval 'rc_is 0 && test "$(grep -c "^gh auth logout" "$CUR_SB/events.log")" = 1 && test "$(grep -cF "the GitHub sign-in could not be removed from this computer." "$CUR_SB/out.txt")" = 1 && out_has "signed in to GitHub (the sign-in could not be removed: see above)"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
run_bootstrap GH_TOKEN=test-token STUB_MAKE_LAYOUT=1 -- --standalone
check "with a token from GH_TOKEN and a sign-in stored beside it: signed out once, and the token's note said once" \
    eval 'rc_is 0 && test "$(grep -c "^gh auth logout" "$CUR_SB/events.log")" = 1 && test "$(grep -cF "the GitHub token came from GH_TOKEN or GITHUB_TOKEN; this run did not store it on this computer." "$CUR_SB/out.txt")" = 1 && test ! -f "$CUR_SB/gh_session"'
done_sb
fresh_sandbox
touch "$CUR_SB/gh_session"; ln -s "$CUR_SB/remote.git" "$CUR_SB/https.git"
interrupt_gh '"auth logout --hostname github.com"'
run_bootstrap GH_TOKEN=test-token STUB_REGISTRAR=none STUB_KEY_VERIFY_FAILS=1 -- --standalone
check "a token that added the key, and a Ctrl+C while the sign-in stored beside it is signed out: the token's key warning is said once, before the stop" \
    eval 'rc_is 130 && event "gh auth logout --hostname github.com (interrupted)" && test "$(grep -cF "That token added this computer'"'"'s deploy key" "$CUR_SB/out.txt")" = 1 && out_before "That token added this computer'"'"'s deploy key" "this run ended early; a GitHub session is still stored on this box (this run used the token, not that session)."'
done_sb

echo
echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
