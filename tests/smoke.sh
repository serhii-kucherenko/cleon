#!/bin/bash
# tests/smoke.sh - the parts of cleon that differ per system, with no real claude and no login.
# Runs the same on macOS, Linux, WSL and Windows (Git Bash). Needs bash, jq and node.
#   1. kill   the swap hook ends the claude above it (a copy of node, named claude)
#   2. share  a file in ~/.claude shows in another account
#   3. quota  cleon ls reads an account's quota (Windows jq writes \r\n)
#   4. on Windows, share again without symlinks: a junction for a folder, a hard link for a file
#   5. one    with one account only, cleon says so: a wrong CLEON_HOME looks just like that
#   6. link   a linked accounts folder: claude gets the real path, since macOS ties each login to it
#   7. model  a limit on one model at every account: the chat goes on with opus at once
#   8. update a copy behind origin/main moves to it at a chat start; one it cannot move says so
#   9. accounts order moves named accounts to the top; login, rm; other folders are not accounts
#  10. copy   with cleon copy on, expect answers the "belongs to another account" screen
#  11. artifacts a page published on one account gets its own copy on the next
#  12. owner  in a repo whose origin owner is in .owners, cleon starts on that owner's account
#  13. today  the status line logs each weekly figure; cleon today adds up the use since midnight
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) exe=.exe ;; *) exe= ;; esac
# A path as claude and its hooks get it: C:/Users/... on Windows, where /tmp/... names nothing.
native() { if [ -n "$exe" ]; then cygpath -m "$1"; else echo "$1"; fi; }

# 1. kill
mkdir -p "$T/bin"
# A copy on Windows. A link elsewhere: Homebrew's node needs the library beside it.
if [ -n "$exe" ]; then cp "$(command -v node)" "$T/bin/claude.exe"; else ln -s "$(command -v node)" "$T/bin/claude"; fi
export CLEON_SWAP_FILE="$T/swap"
hook="$REPO/hooks/cleon-swap.sh"
[ -n "$exe" ] && hook="$(cygpath -m "$hook")" CLEON_SWAP_FILE="$(cygpath -m "$T/swap")"
stop_failure() { # stop_failure <message>: claude stops on a usage limit and runs the hook
	# Like the real claude, set the title: on Linux that is the name ps shows (Node 24 says "MainThread").
	"$T/bin/claude$exe" -e 'process.title = "claude";
		require("child_process").execFileSync("bash", [process.argv[1]], {input: JSON.stringify({session_id: "sid",
			hook_event_name: "StopFailure", error: "rate_limit", last_assistant_message: process.argv[2]})});
		setTimeout(() => {}, 30000);' "$hook" "$1"
}
start=$SECONDS
stop_failure "You've hit your weekly limit · resets Nov 29 at 9pm"
rc=$?
check "kill: the hook ends claude" '[ "$rc" -ne 0 ] && [ $((SECONDS - start)) -lt 20 ]'
check "kill: the hook tells cleon why" '[ "$(cat "$T/swap" 2>/dev/null)" = "sid limit" ]'
stop_failure "You've hit your Fable limit · resets Nov 29 at 9pm (America/Vancouver)"
check "kill: a model limit names the model" \
	'[ "$(cat "$T/swap" 2>/dev/null)" = "sid model Fable resets Nov 29 at 9pm (America/Vancouver)" ]'
# Read as a general limit, it ended no round on the model, so cleon never left it and retried every 30 min.
stop_failure "You've hit your individual spend limit · run /usage-credits to ask your admin for a higher limit · your Fable limit resets 12am (America/Vancouver)"
check "kill: a spend limit that names a model is that model's limit" \
	'[ "$(cat "$T/swap" 2>/dev/null)" = "sid model Fable resets 12am (America/Vancouver)" ]'
unset CLEON_SWAP_FILE

# 2. share and 3. quota, on a fake claude that answers only what cleon ls asks
export HOME="$T/home" CLEON_HOME="$T/home/.cleon" PATH="$T/fake:$PATH"
mkdir -p "$HOME/.claude/skills" "$CLEON_HOME/b" "$T/fake"
date +%s >"$CLEON_HOME/.update-checked" # checked today: no chat start below fetches this repo
cat >"$T/fake/claude" <<EOF
#!/bin/bash
echo "\${CLAUDE_CONFIG_DIR:-}" >>"$T/dirs"
echo '{"loggedIn": true}'
EOF
chmod +x "$T/fake/claude"
echo '{"oauthAccount": {"emailAddress": "a@example.com"}}' >"$HOME/.claude.json"
echo '{"oauthAccount": {"emailAddress": "b@example.com"}}' >"$CLEON_HOME/b/.claude.json"
echo '{}' >"$HOME/.claude/settings.json"
echo "{\"account\": \"b@example.com\", \"updated_at\": $(date +%s), \"seven_day\": {\"used_percentage\": 50, \"resets_at\": $(($(date +%s) + 3600))}}" >"$CLEON_HOME/b/quota.json"
out="$(NO_COLOR=1 "$REPO/bin/cleon" ls 2>&1)"
echo 'shared' >"$HOME/.claude/skills/note"
echo '{"shared": true}' >"$HOME/.claude/settings.json"
check "share: a folder" '[ "$(cat "$CLEON_HOME/b/skills/note" 2>/dev/null)" = shared ]'
check "share: a file" 'grep -q shared "$CLEON_HOME/b/settings.json" 2>/dev/null'
check "quota: cleon ls reads 50%" 'grep -q "week .* 50%" <<<"$out"'
check "quota: no shell errors" '! grep -qiE "integer|syntax|command not found" <<<"$out"'

if [ -n "$exe" ]; then
	mkdir -p "$CLEON_HOME/c"
	echo '{"oauthAccount": {"emailAddress": "c@example.com"}}' >"$CLEON_HOME/c/.claude.json"
	fallback="$(CLEON_SYMLINKS=0 NO_COLOR=1 "$REPO/bin/cleon" ls 2>&1)"
	echo 'shared again' >"$HOME/.claude/skills/note"
	echo '{"shared": "again"}' >"$HOME/.claude/settings.json"
	check "share without symlinks: a folder (junction)" '[ "$(cat "$CLEON_HOME/c/skills/note" 2>/dev/null)" = "shared again" ]'
	check "share without symlinks: a file (hard link)" 'grep -q again "$CLEON_HOME/c/settings.json" 2>/dev/null'
	check "share without symlinks: says to turn on Developer Mode" 'grep -q "Developer Mode" <<<"$fallback"'
	out="$out$fallback"
fi

# 7. model: every account hit a limit on one model (all have room): the chat goes on with opus, with no wait
mkdir -p "$T/model"
cat >"$T/model/claude" <<EOF
#!/bin/bash
case " \$* " in
*" --model opus "*) echo "\$*" >>"$T/model/runs" ;;
*) echo "sid model Fable resets Nov 29 at 9pm (America/Vancouver)" >"\$CLEON_SWAP_FILE"; exit 1 ;;
esac
EOF
chmod +x "$T/model/claude"
model="$(PATH="$T/model:$PATH" perl -e 'alarm 20; exec @ARGV' "$REPO/bin/cleon" --model fable "say hi" 2>&1)"
check "model: cleon says why it switches" 'grep -q "every account hit its Fable limit. It resets Nov 29" <<<"$model"'
check "model: the chat goes on with opus at once" \
	'[ "$(cat "$T/model/runs" 2>/dev/null)" = "--model opus --resume sid Continue where you stopped." ]'
out="$out$model"
# One account names the model limit and the last reads as a general limit: still go on with opus.
# With only the last stop read, cleon waited 30 min and ran the same model again, round after round.
cat >"$T/model/claude" <<EOF
#!/bin/bash
case " \$* " in
*" --model opus "*) echo "\$*" >>"$T/model/mixed" ;;
*) [ -z "\${CLAUDE_CONFIG_DIR:-}" ] && echo "sid model Fable resets 12am" >"\$CLEON_SWAP_FILE" ||
	echo "sid limit" >"\$CLEON_SWAP_FILE"; exit 1 ;;
esac
EOF
mixed="$(PATH="$T/model:$PATH" perl -e 'alarm 20; exec @ARGV' "$REPO/bin/cleon" --model fable "say hi" 2>&1)"
check "model: one model stop in the round is enough for opus" \
	'[ "$(cat "$T/model/mixed" 2>/dev/null)" = "--model opus --resume sid Continue where you stopped." ]'
out="$out$mixed"

# 8. update: a clone of a repo that got a new commit, as the install is after a merge on GitHub
git_() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }
mkdir -p "$T/up" && cp -R "$REPO/bin" "$REPO/hooks" "$T/up/"
git_ -C "$T/up" init -q && git_ -C "$T/up" add -A && git_ -C "$T/up" commit -qm one
git_ clone -q "$T/up" "$T/inst"
echo two >"$T/up/two" && git_ -C "$T/up" add two && git_ -C "$T/up" commit -qm "the fix"
rm -f "$CLEON_HOME/.update-checked"
update="$("$T/inst/bin/cleon" @b 2>&1)"
check "update: a copy behind origin/main moves to it" '[ "$(git -C "$T/inst" rev-parse HEAD)" = "$(git -C "$T/up" rev-parse HEAD)" ]'
check "update: cleon says what it moved to" 'grep -q "cleon: updated .* the fix" <<<"$update"'
# A copy with changes of its own is never moved: cleon says how far behind it is, once a day.
echo three >"$T/up/three" && git_ -C "$T/up" add three && git_ -C "$T/up" commit -qm three
echo mine >"$T/inst/mine"
rm -f "$CLEON_HOME/.update-checked"
behind="$("$T/inst/bin/cleon" @b 2>&1)"
again="$("$T/inst/bin/cleon" @b 2>&1)"
check "update: a copy it cannot move says it is behind" 'grep -q "is 1 commit(s) behind origin/main" <<<"$behind"'
check "update: once a day" '! grep -q "behind origin/main" <<<"$again"'
# The command it prints works on a clone with no upstream, as the install's main had none.
git -C "$T/inst" branch -q --unset-upstream
rm "$T/inst/mine"
hint="$(sed -n 's/.*Update it: //p' <<<"$behind")"
eval "$hint" >/dev/null 2>&1
check "update: the command it prints moves the copy" '[ "$(git -C "$T/inst" rev-parse HEAD)" = "$(git -C "$T/up" rev-parse HEAD)" ]'
out="$out$update$behind"

mkdir -p "$T/none" && date +%s >"$T/none/.update-checked"
one="$(CLEON_HOME="$T/none" "$REPO/bin/cleon" 2>&1)"
check "one account: cleon says so" 'grep -q "only one account" <<<"$one"'
out="$out$one"

# 9. accounts: order, log in again, remove; a folder no command added is not an account
mkdir -p "$T/acct" "$CLEON_HOME/c" "$CLEON_HOME/desktop-app"
echo '{"oauthAccount": {"emailAddress": "c@example.com"}}' >"$CLEON_HOME/c/.claude.json"
cat >"$T/acct/claude" <<EOF
#!/bin/bash
echo "\${CLAUDE_CONFIG_DIR:-main} \$*" >>"$T/acct/calls"
[ "\$1 \$2" = "auth status" ] && echo '{"loggedIn": true}'
exit 0
EOF
chmod +x "$T/acct/claude"
acct() { PATH="$T/acct:$PATH" NO_COLOR=1 "$REPO/bin/cleon" "$@" </dev/null 2>&1; }
# The folder as claude gets it: the real path, in Windows form on Windows (C:/Users/...).
dir_of() { native "$(cd "$CLEON_HOME" && pwd -P)/$1"; }
acct order b c main >/dev/null
acct order c >/dev/null
check "order: a named account moves to the top, the rest keep their place" \
	'[ "$(tr "\n" " " <"$CLEON_HOME/order")" = "c b main " ]'
check "order: a folder no command added is not an account" '! acct ls | grep -q desktop-app'
check "order: an unknown name is refused" '! acct order nobody >/dev/null && [ "$(head -1 "$CLEON_HOME/order")" = c ]'
acct login b >/dev/null
check "login: logs in to that account again" 'grep -qx "$(dir_of b) auth login" "$T/acct/calls"'
acct rm c >/dev/null
check "rm: logs the account out" 'grep -qx "$(dir_of c) auth logout" "$T/acct/calls"'
check "rm: drops it from the order" '[ "$(tr "\n" " " <"$CLEON_HOME/order")" = "b main " ]'
check "rm: keeps its folder aside, so it can come back" \
	'[ ! -e "$CLEON_HOME/c" ] && ls "$CLEON_HOME/.removed/" | grep -q "^c-"'
check "rm: refuses the ~/.claude account" '! acct rm main >/dev/null && [ -d "$HOME/.claude" ]'

# 10. copy: with cleon copy on, cleon answers Claude's "belongs to another account" screen
if command -v expect >/dev/null; then
	mkdir -p "$T/copy"
	cat >"$T/copy/claude" <<EOF
#!/bin/bash
key() { IFS= read -rsn1 k; [ "\$k" = \$'\e' ] && { IFS= read -rsn2 r; k="ESC\$r"; }; printf '%s' "\${k:-enter} "; }
keys=""
for round in 1 2; do # a second check, as after /resume inside the chat
	printf 'This session belongs to another account\r\n  ❯ Exit Claude Code\r\n'
	keys="\$keys\$(key)\$(key)"
	printf '  ❯ Copy to b@example.com and continue\r\n'
	keys="\$keys\$(key)"
	printf 'Copy this session to b@example.com?\r\n  ❯ Go Back\r\n'
	keys="\$keys\$(key)"
	printf '  ❯ Continue\r\n'
	keys="\$keys\$(key)"
done
echo "\$keys\$*" >"$T/copy/keys"
EOF
	chmod +x "$T/copy/claude"
	acct copy on >/dev/null
	PATH="$T/copy:$PATH" perl -e 'alarm 20; exec @ARGV' "$REPO/bin/cleon" @b < <(sleep 20) >/dev/null 2>&1
	check "copy: answers each check in a chat, also one cleon did not resume" \
		'[ "$(cat "$T/copy/keys" 2>/dev/null)" = "ESC[B ESC[B enter ESC[A enter ESC[B ESC[B enter ESC[A enter " ]'
	acct copy off >/dev/null
fi

# 11. artifacts: a page published on one account gets its own copy on the next
PY=python3 && { "$PY" -c '' 2>/dev/null || PY=python; }
art() { # art <account> <event> <tool_input json> [result]: run the hook as claude would
	CLAUDE_CONFIG_DIR="$CLEON_HOME/$1" "$PY" "$REPO/hooks/cleon-artifacts.py" <<<"{\"hook_event_name\": \"$2\",
		\"tool_name\": \"Artifact\", \"tool_use_id\": \"t-$1\", \"tool_input\": $3, \"tool_response\": \"${4:-}\"}"
}
U1=https://claude.ai/artifact/AAA111 U2=https://claude.ai/artifact/BBB222
page="$(native "$T/page.html")"
echo '<p>v1</p>' >"$page"
art a PostToolUse "{\"file_path\": \"$page\"}" "Published $page at $U1 (Version 1)" >/dev/null
rm "$page" # the old chat's scratchpad is gone
first="$(art b PreToolUse "{\"file_path\": \"$page\", \"url\": \"$U1\"}")"
check "artifacts: on a new account, the page goes out as that account's copy" \
	'jq -e ".hookSpecificOutput.updatedInput | has(\"url\") | not" <<<"$first" >/dev/null &&
	 grep -q "<p>v1</p>" "$(jq -r ".hookSpecificOutput.updatedInput.file_path" <<<"$first")"'
art b PostToolUse "$(jq -c .hookSpecificOutput.updatedInput <<<"$first")" "Published x at $U2 (Version 1)" >/dev/null
again="$(art b PreToolUse "{\"action\": \"read\", \"url\": \"$U1\"}")"
check "artifacts: the next time, that account goes to its own copy" \
	'[ "$(jq -r .hookSpecificOutput.updatedInput.url <<<"$again")" = "$U2" ]'
asset="$(art c PreToolUse "{\"url\": \"$U1\", \"file_path\": \"$T/logo.png\", \"asset\": true}")"
check "artifacts: an upload to a page keeps its link" '[ -z "$asset" ]'
home="$(art a PreToolUse "{\"action\": \"read\", \"url\": \"$U1\"}")"
check "artifacts: the account that made a page keeps its link" '[ -z "$home" ]'

# 12. owner: a personal repo starts on the personal account, though work accounts come first in the order
mkdir -p "$CLEON_HOME/p" "$T/proj"
echo '{"oauthAccount": {"emailAddress": "p@example.com"}}' >"$CLEON_HOME/p/.claude.json"
echo p >>"$CLEON_HOME/order"
echo "me p" >"$CLEON_HOME/.owners"
git -C "$T/proj" init -q && git -C "$T/proj" remote add origin git@github.com:me/app.git
(cd "$T/proj" && "$REPO/bin/cleon" >/dev/null 2>&1)
check "owner: a repo of an owner in .owners starts on its account" '[ "$(tail -1 "$T/dirs")" = "$(dir_of p)" ]'

# 13. today: the status line logs each weekly figure; cleon today adds up each account's rise since midnight
read -r h m s now <<<"$(date '+%H %M %S %s')"
mid=$((now - 10#$h * 3600 - 10#$m * 60 - 10#$s)) week=604800
statusline() { # statusline <account dir> <used> <resets_at>: claude sends the status line its quota
	CLAUDE_CONFIG_DIR="$(native "$1")" CLEON_HOME="$T/no-next" "$PY" "$REPO/hooks/cleon-statusline.py" \
		<<<"{\"rate_limits\": {\"seven_day\": {\"used_percentage\": $2, \"resets_at\": $3}}}" >/dev/null
}
statusline "$CLEON_HOME/b" 40 $((mid + 3 * 86400))
statusline "$CLEON_HOME/b" 40.4 $((mid + 3 * 86400)) # the same whole percent: no new line
check "today: the status line logs a weekly figure once" '[ "$(wc -l <"$CLEON_HOME/b/quota-log.jsonl")" -eq 1 ]'
# b: 40% before midnight, 52% now. main: its week reset today, 90% before it, 5% now. p: no log.
r=$((mid + 3 * 86400))
cat >"$CLEON_HOME/b/quota-log.jsonl" <<EOF
{"at": $((mid - 3600)), "account": "b@example.com", "used": 40, "resets_at": $r}
{"at": $((mid + 1)), "account": "b@example.com", "used": 45, "resets_at": $((r + 2))}
{"at": $((mid + 2)), "account": "x@example.com", "used": 99, "resets_at": $r}
{"at": $((mid + 3)), "account": "b@example.com", "used": 52, "resets_at": $r}
EOF
cat >"$HOME/.claude/quota-log.jsonl" <<EOF
{"at": $((mid - 60)), "account": "a@example.com", "used": 90, "resets_at": $((mid + 1))}
{"at": $((mid + 2)), "account": "a@example.com", "used": 3, "resets_at": $((mid + 1 + week))}
{"at": $((mid + 3)), "account": "a@example.com", "used": 5, "resets_at": $((mid + 1 + week))}
EOF
echo '{"oauthAccount": {"emailAddress": "a.much.longer.name@example.com"}}' >"$CLEON_HOME/p/.claude.json"
today="$(acct today)"
check "today: the percents line up under a long email" \
	'[ "$(grep % <<<"$today" | while IFS= read -r l; do l="${l%%%*}"; echo "${#l}"; done | sort -u | wc -l)" -eq 1 ]'
check "today: an account's rise since midnight, from the log of its own login" 'grep -q "^ b .* 12%" <<<"$today"'
check "today: a week that reset today counts from 0" 'grep -q "^ main .* 5%" <<<"$today"'
check "today: an account with no log used 0" 'grep -q "^ p .* 0%" <<<"$today"'
check "today: the total across accounts" 'grep -q "total .* 17%" <<<"$today"'
out="$out$today"

if [ -z "$exe" ]; then # Git Bash makes a copy for ln -s without Developer Mode
	mv "$CLEON_HOME" "$T/accounts" && ln -s "$T/accounts" "$CLEON_HOME"
	"$REPO/bin/cleon" @b >/dev/null 2>&1
	check "link: claude gets the real folder" '[ "$(tail -1 "$T/dirs")" = "$(cd "$T/accounts" && pwd -P)/b" ]'
fi
[ "$fails" -eq 0 ] || { printf '\n%s\n' "$out"; exit 1; }
