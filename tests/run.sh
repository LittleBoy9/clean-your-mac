#!/usr/bin/env bash
#
# Test suite for clean-your-mac. Runs on macOS bash 3.2.
#   bash tests/run.sh
#
# Part 1 tests the safety guard and helpers directly.
# Part 2 builds a fake home folder, runs real cleans against it, and checks
# what was removed and what was left alone. Your real files are never touched.

set -u
# shellcheck disable=SC2034  # some variables are read by the sourced script or inside check strings
# shellcheck disable=SC2088  # the ignore file deliberately contains a literal ~
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../clean-your-mac.sh"
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  \033[31m✗ %s\033[0m\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

TMP_BASE=${TMPDIR:-/tmp}; TMP_BASE=${TMP_BASE%/}
SANDBOX=$(cd "$(mktemp -d "$TMP_BASE/cym-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$SANDBOX"' EXIT
FAKE="$SANDBOX/home"
mkdir -p "$FAKE"

# ─── Part 1: unit tests ──────────────────────────────────────────────────────
printf '\nSafety guard & helpers\n'
(
  export HOME="$FAKE"
  CLEAN_YOUR_MAC_SOURCE_ONLY=1
  # shellcheck source=/dev/null
  . "$SCRIPT"
  EXTRA_ALLOWED=("/Volumes/Code")

  allow() { if is_safe_path "$1"; then ok "allows   $1"; else bad "should allow $1"; fi; }
  deny()  { if is_safe_path "$1"; then bad "should deny $1"; else ok "denies   $1"; fi; }

  allow "$HOME/Library/Caches/com.example.app"
  allow "$HOME/Library/Developer/Xcode/DerivedData/App-abc"
  allow "$HOME/code/project/node_modules"
  allow "$HOME/.npm/_cacache"
  allow "$HOME/Downloads/old.dmg"
  allow "/Library/Caches/com.example"
  allow "/Library/Logs/DiagnosticReports/crash.ips"
  allow "/private/var/log/system.log.0.gz"
  allow "/Volumes/Code/project/node_modules"

  deny  "$HOME"
  deny  "$HOME/"
  deny  "$HOME/Documents"
  deny  "$HOME/Downloads"
  deny  "$HOME/Library"
  deny  "$HOME/Library/Caches"
  deny  "$HOME/Library/Application Support"
  deny  "$HOME/node_modules"
  deny  "$HOME/Library/Mobile Documents/com~apple~CloudDocs/file"
  deny  "$HOME/Library/Mail/V10"
  deny  "$HOME/Library/Messages/chat.db"
  deny  "$HOME/Library/Containers/com.docker.docker/Data"
  deny  "$HOME/Library/Application Support/MobileSync/Backup/abc"
  deny  "$HOME/Pictures/Photos Library.photoslibrary/originals"
  deny  "$HOME/.ssh/id_ed25519"
  deny  "$HOME/code/../Documents/x"
  deny  "$HOME/code/./x"
  deny  "$HOME//code/x"
  deny  "relative/path"
  deny  ""
  deny  "/"
  deny  "/Library/Caches"
  deny  "/Library/Caches/a/b"
  deny  "/private/var/log/system.log"
  deny  "/System/Library/Caches/x"
  deny  "/Applications/Xcode.app"
  deny  "/Volumes/Code"
  deny  "/Volumes/Code/project"
  deny  "/Volumes/Other/project/node_modules"
  deny  "$HOME/code/line
break"

  [ "$(to_kb 1GB)" = 976562 ] && ok "to_kb 1GB" || bad "to_kb 1GB = $(to_kb 1GB)"
  [ "$(to_kb '2.5 MB')" = 2441 ] && ok "to_kb 2.5 MB" || bad "to_kb 2.5 MB = $(to_kb '2.5 MB')"
  [ "$(to_kb 1GiB)" = 1048576 ] && ok "to_kb 1GiB" || bad "to_kb 1GiB = $(to_kb 1GiB)"
  [ "$(to_kb 0B)" = 0 ] && ok "to_kb 0B" || bad "to_kb 0B"
  [ "$(hsize 976563)" = "1.0 GB" ] && ok "hsize 1 GB" || bad "hsize = $(hsize 976563)"
  [ "$(path_depth a/b/c)" = 3 ] && ok "path_depth" || bad "path_depth"
  echo "$PASS" >"$SANDBOX/unit.pass"
  exit $FAIL
) || FAIL=$((FAIL + $?))
PASS=$((PASS + $(cat "$SANDBOX/unit.pass" 2>/dev/null || echo 0)))

# ─── Part 2: end-to-end in a fake home folder ────────────────────────────────
printf '\nEnd-to-end in a fake home folder\n'
old() { touch -t 202001010000 "$@"; }

mkdir -p "$FAKE/Library/Caches/com.example.app" "$FAKE/Library/Caches/keepme" "$FAKE/Library/Caches/com.apple.bird" \
         "$FAKE/Library/Caches/Homebrew" "$FAKE/Library/Logs/SomeApp" \
         "$FAKE/Library/Developer/Xcode/DerivedData/MyApp-abc" \
         "$FAKE/Library/Application Support/Slack/Cache" "$FAKE/Library/Application Support/Slack/storage" \
         "$FAKE/.npm/_cacache" "$FAKE/Downloads" "$FAKE/Documents" \
         "$FAKE/code/oldproj/node_modules/left-pad" "$FAKE/code/oldproj/target" "$FAKE/code/oldproj/src" \
         "$FAKE/code/newproj/node_modules/left-pad" "$FAKE/code/notaproject/node_modules" \
         "$FAKE/.config/clean-your-mac"
for f in "$FAKE/Library/Caches/com.example.app/blob" "$FAKE/Library/Caches/keepme/blob" \
         "$FAKE/Library/Caches/com.apple.bird/blob" "$FAKE/Library/Caches/Homebrew/bottle" \
         "$FAKE/Library/Logs/SomeApp/app.log" "$FAKE/Library/Developer/Xcode/DerivedData/MyApp-abc/build" \
         "$FAKE/Library/Application Support/Slack/Cache/data" "$FAKE/Library/Application Support/Slack/storage/db" \
         "$FAKE/.npm/_cacache/index" "$FAKE/Documents/thesis.docx" \
         "$FAKE/code/oldproj/node_modules/left-pad/index.js" "$FAKE/code/oldproj/target/app" \
         "$FAKE/code/oldproj/src/main.rs" "$FAKE/code/newproj/node_modules/left-pad/index.js" \
         "$FAKE/code/notaproject/node_modules/x"; do
  dd if=/dev/zero of="$f" bs=1024 count=2048 2>/dev/null
done
printf '{}' >"$FAKE/code/oldproj/package.json"; printf '[package]' >"$FAKE/code/oldproj/Cargo.toml"
printf '{}' >"$FAKE/code/newproj/package.json"
dd if=/dev/zero of="$FAKE/Downloads/old-report.pdf" bs=1024 count=2048 2>/dev/null
dd if=/dev/zero of="$FAKE/Downloads/Installer.dmg" bs=1024 count=2048 2>/dev/null
dd if=/dev/zero of="$FAKE/Downloads/new-file.pdf" bs=1024 count=2048 2>/dev/null
old "$FAKE/Downloads/old-report.pdf"; touch -t "$(date -v-3d +%Y%m%d%H%M)" "$FAKE/Downloads/Installer.dmg"
# Make oldproj idle: every file and folder in it gets an old date.
find "$FAKE/code/oldproj" -exec touch -t 202001010000 {} +
printf '~/Library/Caches/keepme\n' >"$FAKE/.config/clean-your-mac/ignore"

# brew and pnpm look outside the fake home, so the tests leave them out.
run() { env -u XDG_CONFIG_HOME -u XDG_STATE_HOME HOME="$FAKE" /bin/bash "$SCRIPT" --no-color --no-docker --exclude homebrew,brew_autoremove,pnpm,conda "$@" </dev/null 2>&1; }

out=$(run scan)
check "scan finds Xcode DerivedData"       'printf "%s" "$out" | grep -q "Xcode DerivedData"'
check "scan finds idle node_modules"       'printf "%s" "$out" | grep -q "node_modules & Pods in idle projects"'
check "scan finds idle Rust target"        'printf "%s" "$out" | grep -q "Build output in idle projects"'
check "scan deletes nothing"               '[ -d "$FAKE/Library/Developer/Xcode/DerivedData/MyApp-abc" ]'

out=$(run clean --safe --dry-run)
check "dry run lists DerivedData"          'printf "%s" "$out" | grep -q "would delete.*DerivedData/MyApp-abc"'
check "dry run deletes nothing"            '[ -d "$FAKE/Library/Developer/Xcode/DerivedData/MyApp-abc" ] && [ -d "$FAKE/.npm/_cacache" ]'

out=$(run clean --safe)
check "clean without --yes and no terminal refuses" '[ -d "$FAKE/.npm/_cacache" ]'

out=$(run clean --only user_caches,user_logs,xcode_derived,npm,app_caches,proj_builds,proj_deps --yes)
check "removes app cache"                  '[ ! -e "$FAKE/Library/Caches/com.example.app" ]'
check "keeps ignored path"                 '[ -d "$FAKE/Library/Caches/keepme" ]'
check "keeps iCloud cache (com.apple.bird)" '[ -d "$FAKE/Library/Caches/com.apple.bird" ]'
check "leaves Homebrew cache to brew"      '[ -d "$FAKE/Library/Caches/Homebrew" ]'
check "keeps ~/Library/Caches itself"      '[ -d "$FAKE/Library/Caches" ]'
check "removes logs"                       '[ ! -e "$FAKE/Library/Logs/SomeApp" ]'
check "removes DerivedData contents"       '[ ! -e "$FAKE/Library/Developer/Xcode/DerivedData/MyApp-abc" ] && [ -d "$FAKE/Library/Developer/Xcode/DerivedData" ]'
check "removes npm cache"                  '[ ! -e "$FAKE/.npm/_cacache" ]'
check "removes Electron cache"             '[ ! -e "$FAKE/Library/Application Support/Slack/Cache" ]'
check "keeps Electron app data"            '[ -f "$FAKE/Library/Application Support/Slack/storage/db" ]'
check "removes idle node_modules"          '[ ! -e "$FAKE/code/oldproj/node_modules" ]'
check "removes idle Rust target"           '[ ! -e "$FAKE/code/oldproj/target" ]'
check "keeps project source"               '[ -f "$FAKE/code/oldproj/src/main.rs" ] && [ -f "$FAKE/code/oldproj/package.json" ]'
check "keeps active project node_modules"  '[ -d "$FAKE/code/newproj/node_modules" ]'
check "ignores node_modules without package.json" '[ -d "$FAKE/code/notaproject/node_modules" ]'
check "keeps Documents"                    '[ -f "$FAKE/Documents/thesis.docx" ]'
check "keeps Downloads (not selected)"     '[ -f "$FAKE/Downloads/old-report.pdf" ]'
check "writes a history log"               'grep -q "deleted" "$FAKE/.local/state/clean-your-mac/history.log"'
check "reports freed space"                'printf "%s" "$out" | grep -q "Freed"'

out=$(run clean --only downloads_old,downloads_installers --dry-run)
check "old download would go to Trash"     'printf "%s" "$out" | grep -q "would trash.*old-report.pdf"'
check "installer would go to Trash"        'printf "%s" "$out" | grep -q "would trash.*Installer.dmg"'
check "new download is left alone"        '! printf "%s" "$out" | grep -q "new-file.pdf"'

out=$(run clean --only nonsense --yes)
check "unknown category is rejected"       'printf "%s" "$out" | grep -q "Unknown category"'

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
