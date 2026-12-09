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
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) exe=.exe ;; *) exe= ;; esac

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

one="$(CLEON_HOME="$T/none" "$REPO/bin/cleon" 2>&1)"
check "one account: cleon says so" 'grep -q "only one account" <<<"$one"'
out="$out$one"

if [ -z "$exe" ]; then # Git Bash makes a copy for ln -s without Developer Mode
	mv "$CLEON_HOME" "$T/accounts" && ln -s "$T/accounts" "$CLEON_HOME"
	"$REPO/bin/cleon" @b >/dev/null 2>&1
	check "link: claude gets the real folder" '[ "$(tail -1 "$T/dirs")" = "$(cd "$T/accounts" && pwd -P)/b" ]'
fi
[ "$fails" -eq 0 ] || { printf '\n%s\n' "$out"; exit 1; }
