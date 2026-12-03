#!/usr/bin/env bash
# Offline tests for bin/agy, bin/codex, bin/claude and tools/backfill_profile_settings.py:
# print the env var the wrapper is supposed to set. No network, no real CLIs.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { # name expected actual
  if [[ "$2" == "$3" ]]; then echo "ok   - $1"; else echo "FAIL - $1: expected [$2] got [$3]"; fail=1; fi
}

mkdir -p "$T/real" "$T/wrap"
for tool in agy codex; do
  printf '#!/usr/bin/env bash\necho "HOME=$HOME CODEX_HOME=${CODEX_HOME:-unset} ARGS=$*"\n' > "$T/real/$tool"
  chmod +x "$T/real/$tool"
  cp "$ROOT/bin/$tool" "$T/wrap/$tool"
  printf '%s\n' "$T/real/$tool" > "$T/wrap/.$tool-real-bin"
done
export HOME="$T/home"; mkdir -p "$HOME"

# codex: CODEX_HOME set, HOME untouched, args preserved in order.
out="$("$T/wrap/codex" --login_new iulia exec --foo bar 2>/dev/null)"
check "codex sets CODEX_HOME" "HOME=$HOME CODEX_HOME=$HOME/.codex-profiles/iulia ARGS=exec --foo bar" "$out"
out="$("$T/wrap/codex" exec x 2>/dev/null)"
check "codex without flag is untouched" "HOME=$HOME CODEX_HOME=unset ARGS=exec x" "$out"
out="$(CODEX_LOGIN_NEW_PROFILES_DIR="$T/p" "$T/wrap/codex" --login_new=w a 2>/dev/null)"
check "codex env override + --login_new=" "HOME=$HOME CODEX_HOME=$T/p/w ARGS=a" "$out"

# agy: HOME overridden, args preserved.
out="$("$T/wrap/agy" --login_new iulia models 2>/dev/null)"
check "agy sets HOME" "HOME=$HOME/.agy-profiles/iulia CODEX_HOME=unset ARGS=models" "$out"
out="$("$T/wrap/agy" --conversation abc 2>/dev/null)"
check "agy without flag is untouched" "HOME=$HOME CODEX_HOME=unset ARGS=--conversation abc" "$out"

# list / status
mkdir -p "$HOME/.codex-profiles/a" "$HOME/.codex-profiles/b"; touch "$HOME/.codex-profiles/a/auth.json"
out="$("$T/wrap/codex" --login_new --list)"
check "codex list shows login state" "yes" "$(grep -q 'a  *logged in' <<<"$out" && grep -q 'b  *not logged in' <<<"$out" && echo yes)"
mkdir -p "$HOME/.agy-profiles/a/.gemini/antigravity-cli"; touch "$HOME/.agy-profiles/a/.gemini/antigravity-cli/antigravity-oauth-token"
out="$("$T/wrap/agy" --login_new)"
check "agy list (no name) shows login state" "yes" "$(grep -q 'a  *logged in' <<<"$out" && echo yes)"

# agy: symlinks .gitconfig/.ssh from real home, never overwrites, never for codex.
echo "[user]" > "$HOME/.gitconfig"; mkdir -p "$HOME/.ssh"; echo KEY > "$HOME/.ssh/id_x"
"$T/wrap/agy" --login_new sym models >/dev/null 2>&1
check ".gitconfig symlinked" "$HOME/.gitconfig" "$(readlink "$HOME/.agy-profiles/sym/.gitconfig")"
check ".ssh symlinked (not copied)" "$HOME/.ssh" "$(readlink "$HOME/.agy-profiles/sym/.ssh")"
mkdir -p "$HOME/.agy-profiles/own"; echo mine > "$HOME/.agy-profiles/own/.gitconfig"
"$T/wrap/agy" --login_new own models >/dev/null 2>&1
check "existing profile .gitconfig not overwritten" "mine" "$(cat "$HOME/.agy-profiles/own/.gitconfig")"
check "no symlink created over existing file" "" "$(readlink "$HOME/.agy-profiles/own/.gitconfig")"
"$T/wrap/codex" --login_new cx exec >/dev/null 2>&1
check "codex profile gets no symlinks" "" "$(ls -A "$HOME/.codex-profiles/cx")"

# invalid name
"$T/wrap/codex" --login_new 'bad/name' >/dev/null 2>&1; check "invalid name rejected" "1" "$?"

# installer refuses to clobber a real regular-file binary at the target path
mkdir -p "$T/bin2"; cp "$T/real/agy" "$T/bin2/agy"
PATH="$T/bin2:$PATH" "$ROOT/install-extra.sh" agy "$T/bin2" >/dev/null 2>&1; check "installer refuses to overwrite real agy" "1" "$?"
check "real agy intact" "yes" "$(grep -q 'ARGS=' "$T/bin2/agy" && echo yes)"
# installer works into a separate dir
PATH="$T/bin2:$PATH" "$ROOT/install-extra.sh" agy "$T/wrapdir" >/dev/null 2>&1; check "installer into separate dir" "0" "$?"
check "real-bin recorded" "$T/bin2/agy" "$(<"$T/wrapdir/.agy-real-bin")"

# ---- bin/claude: settings seed + --login_new parsing ----
printf '#!/usr/bin/env bash\necho "CFG=${CLAUDE_CONFIG_DIR:-unset}"\n' > "$T/real/claude"; chmod +x "$T/real/claude"
cp "$ROOT/bin/claude" "$T/wrap/claude"
printf '%s\n' "$T/real/claude" > "$T/wrap/.claude-real-bin"
cp "$ROOT/share/default-settings.json" "$T/wrap/.claude-default-settings.json"
CP="$HOME/.claude-profiles"

out="$("$T/wrap/claude" --login_new fresh -p hi 2>/dev/null)"
check "claude sets CLAUDE_CONFIG_DIR" "CFG=$CP/fresh" "$out"
check "new profile seeded with template" "yes" "$(cmp -s "$ROOT/share/default-settings.json" "$CP/fresh/settings.json" && echo yes)"
check "seeded settings.json mode 644" "644" "$(stat -c %a "$CP/fresh/settings.json")"
check "seeded settings has only modelSettings" '["modelSettings"]' "$(python3 -c 'import json,sys;print(json.dumps(list(json.load(open(sys.argv[1])))))' "$CP/fresh/settings.json")"
mkdir -p "$CP/mine"; echo '{"theme":"dark"}' > "$CP/mine/settings.json"
"$T/wrap/claude" --login_new mine -p hi >/dev/null 2>&1
check "existing settings.json not overwritten" '{"theme":"dark"}' "$(cat "$CP/mine/settings.json")"
# symlinked install resolves share/default-settings.json in the repo checkout
mkdir -p "$T/linkdir"; ln -s "$ROOT/bin/claude" "$T/linkdir/claude"
out="$(PATH="$T/real:$PATH" "$T/linkdir/claude" --login_new viasym -p hi 2>/dev/null)"
check "symlinked wrapper launches" "CFG=$CP/viasym" "$out"
check "symlinked wrapper seeds from share/" "yes" "$(cmp -s "$ROOT/share/default-settings.json" "$CP/viasym/settings.json" && echo yes)"
# missing template never blocks the launch
rm "$T/wrap/.claude-default-settings.json"
out="$("$T/wrap/claude" --login_new notpl -p hi 2>/dev/null)"; rc=$?
check "missing template: launch still works" "0 CFG=$CP/notpl" "$rc $out"
check "missing template: no settings.json" "no" "$([[ -e "$CP/notpl/settings.json" ]] && echo yes || echo no)"

# flag token after --login_new is rejected, no dir created
"$T/wrap/claude" --login_new --plugin-dir x >/dev/null 2>&1; check "--login_new <flag> exits 2" "2" "$?"
check "--login_new <flag> creates no dir" "no" "$([[ -e "$CP/--plugin-dir" ]] && echo yes || echo no)"
"$T/wrap/claude" --login_new=--plugin-dir >/dev/null 2>&1; check "--login_new=-name exits 2" "2" "$?"
check "--login_new=-name creates no dir" "no" "$([[ -e "$CP/--plugin-dir" ]] && echo yes || echo no)"
"$T/wrap/claude" --login_new= -p hi >/dev/null 2>&1; check "--login_new= (empty) exits 2" "2" "$?"
out="$("$T/wrap/claude" --login_new --help 2>&1)"; rc=$?
check "--login_new --help still shows help" "0 yes" "$rc $(grep -q 'claude --login_new <profile>' <<<"$out" && echo yes)"
check "--login_new --help creates no dir" "no" "$([[ -e "$CP/--help" ]] && echo yes || echo no)"
out="$("$T/wrap/claude" --login_new --list 2>&1)"; check "--login_new --list lists profiles" "yes" "$(grep -q 'fresh' <<<"$out" && echo yes)"
"$T/wrap/claude" --login_new >/dev/null 2>&1; check "--login_new (no name) lists, exit 0" "0" "$?"

# ---- bin/claude: retry while the real binary is missing (npm reinstall gap) ----
# Recorded path points at a not-yet-existing file; PATH has no claude and HOME
# has no nvm/volta/pnpm, so only the late-appearing stub can be found.
mkdir -p "$T/rwrap" "$T/late"
cp "$ROOT/bin/claude" "$T/rwrap/claude"
printf '%s\n' "$T/late/claude" > "$T/rwrap/.claude-real-bin"
RPATH="/usr/bin:/bin"
if [[ -x /usr/bin/claude || -x /bin/claude || -x /usr/local/bin/claude ]]; then
  echo "skip - claude retry tests (a system-wide claude would satisfy the lookup)"
else
  out="$(PATH="$RPATH" CLAUDE_WRAPPER_FIND_ATTEMPTS=1 "$T/rwrap/claude" -p hi 2>"$T/r1.err")"; rc=$?
  check "retry: attempts=1 absent exits 1, no stdout" "1 " "$rc $out"
  check "retry: attempts=1 prints no waiting line" "no" "$(grep -q 'waiting for it to reappear' "$T/r1.err" && echo yes || echo no)"
  out="$(PATH="$RPATH" CLAUDE_WRAPPER_FIND_ATTEMPTS=3 CLAUDE_WRAPPER_FIND_SLEEP_S=0.1 "$T/rwrap/claude" -p hi 2>"$T/r2.err")"; rc=$?
  check "retry: absent after 3 attempts exits 1" "1 " "$rc $out"
  check "retry: waiting line printed once on stderr" "1" "$(grep -c 'waiting for it to reappear (up to 3 attempts, 0.1s apart)' "$T/r2.err")"
  check "retry: final error on stderr" "yes" "$(grep -q 'could not find the real claude binary' "$T/r2.err" && echo yes)"
  ( sleep 0.6; cp "$T/real/claude" "$T/late/claude.tmp"; chmod +x "$T/late/claude.tmp"; mv "$T/late/claude.tmp" "$T/late/claude" ) &
  out="$(PATH="$RPATH" CLAUDE_WRAPPER_FIND_ATTEMPTS=40 CLAUDE_WRAPPER_FIND_SLEEP_S=0.1 "$T/rwrap/claude" --login_new late -p hi 2>"$T/r3.err")"; rc=$?
  wait
  check "retry: binary appearing later is picked up, stdout clean" "0 CFG=$CP/late" "$rc $out"
  check "retry: waiting line went to stderr" "yes" "$(grep -q 'waiting for it to reappear' "$T/r3.err" && echo yes)"
  out="$(PATH="$RPATH" CLAUDE_WRAPPER_FIND_ATTEMPTS=abc CLAUDE_WRAPPER_FIND_SLEEP_S=zz "$T/rwrap/claude" --login_new late -p hi 2>"$T/r4.err")"; rc=$?
  check "retry: garbage tunables + present binary run at once" "0 CFG=$CP/late no" "$rc $out $(grep -q 'waiting for it to reappear' "$T/r4.err" && echo yes || echo no)"
fi

# ---- tools/backfill_profile_settings.py ----
B="$T/bf"; mkdir -p "$B/p/a" "$B/p/b" "$B/p/c" "$B/p/-x" "$B/def"
echo '{"theme":"dark","modelSettings":{"claude-sonnet-5-5":{"effortLevel":"medium"}}}' > "$B/p/a/settings.json"; chmod 600 "$B/p/a/settings.json"
echo '{bad' > "$B/p/c/settings.json"
echo '{"model":"opus"}' > "$B/def/settings.json"
python3 "$ROOT/tools/backfill_profile_settings.py" --profiles-dir "$B/p" --default-dir "$B/def" --backup-suffix bak-test --dry-run >/dev/null
check "backfill dry-run writes nothing" "no no" "$([[ -e "$B/p/a/settings.json.bak-test" ]] && echo yes || echo no) $([[ -e "$B/p/b/settings.json" ]] && echo yes || echo no)"
python3 "$ROOT/tools/backfill_profile_settings.py" --profiles-dir "$B/p" --default-dir "$B/def" --backup-suffix bak-test >/dev/null
check "backfill keeps other keys + effortLevel" "dark medium 1000000" "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));m=d["modelSettings"]["claude-sonnet-5-5"];print(d["theme"],m["effortLevel"],m["autoCompactWindow"])' "$B/p/a/settings.json")"
check "backfill backup is the original" '{"theme":"dark","modelSettings":{"claude-sonnet-5-5":{"effortLevel":"medium"}}}' "$(cat "$B/p/a/settings.json.bak-test")"
check "backfill preserves mode" "600" "$(stat -c %a "$B/p/a/settings.json")"
check "backfill creates missing from template" "yes" "$(cmp -s <(python3 -m json.tool "$ROOT/share/default-settings.json") <(python3 -m json.tool "$B/p/b/settings.json") && echo yes)"
check "backfill leaves malformed alone" "{bad" "$(cat "$B/p/c/settings.json")"
check "backfill skips '-' dirs" "no" "$([[ -e "$B/p/-x/settings.json" ]] && echo yes || echo no)"
check "backfill default dir merged" "opus 9" "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["model"],len(d["modelSettings"]))' "$B/def/settings.json")"
echo '{"theme":"changed"}' > "$B/p/a/settings.json"
python3 "$ROOT/tools/backfill_profile_settings.py" --profiles-dir "$B/p" --default-dir "" --backup-suffix bak-test >/dev/null
check "backfill never overwrites existing backup" '{"theme":"dark","modelSettings":{"claude-sonnet-5-5":{"effortLevel":"medium"}}}' "$(cat "$B/p/a/settings.json.bak-test")"

exit $fail
