#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2329  # scan_* and clean_* functions are called by name
#
#   clean-your-mac — see what's eating your disk, then clean it safely.
#   https://github.com/LittleBoy9/clean-your-mac
#
#   Scans caches, logs, developer junk (Xcode, Homebrew, npm, Gradle, Docker…)
#   and idle project folders, shows how big each one is and how safe it is to
#   delete, and removes only what you pick.
#
#   Runs on the bash 3.2 that ships with macOS. No dependencies.
#   MIT License.
#

VERSION="1.0.2"
REPO="LittleBoy9/clean-your-mac"
RAW_URL="https://raw.githubusercontent.com/$REPO/main/clean-your-mac.sh"

set -o pipefail
export LC_NUMERIC=C
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1

# launchd and cron start with a minimal PATH; make the usual tool locations visible.
for _d in /opt/homebrew/bin /usr/local/bin "$HOME/.cargo/bin" "$HOME/.bun/bin"; do
  case ":$PATH:" in *":$_d:"*) ;; *) [ -d "$_d" ] && PATH="$PATH:$_d" ;; esac
done
export PATH

# A trailing or doubled slash in $HOME would make every path fail the safety guard.
while :; do case $HOME in *//*) HOME=$(printf '%s' "$HOME" | tr -s '/') ;; ?*/) HOME=${HOME%/} ;; *) break ;; esac; done
export HOME

# ─────────────────────────────────────────────────────────────────────────────
#  Settings (CLI flags override ~/.config/clean-your-mac/config)
# ─────────────────────────────────────────────────────────────────────────────
CMD=""
POS_ARG=""
YES=0
DRY_RUN=0
USE_TRASH=0
NO_SUDO=0
QUIET=0
NO_COLOR_FLAG=0
PICK=""                 # safe | all
ONLY=""
EXCLUDE=""
DAYS=30                 # a project is "idle" after this many days
DOWNLOADS_DAYS=90
ROOTS=""
START_DOCKER="ask"      # ask | yes | no
MAX_JOBS=8

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/clean-your-mac"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/clean-your-mac"
IGNORE_FILE="$CONFIG_DIR/ignore"
LOG_FILE="$STATE_DIR/history.log"
LAUNCHD_LABEL="com.clean-your-mac.auto"

WORK=""
HAS_TTY=0
DOCKER_STATE="none"     # none | down | up
DOCKER_STARTED=""
SUDO_KEEPALIVE=""
ROOT_LIST=()
EXTRA_ALLOWED=()
ROW_IDS=()
CHOSEN=()
CI=0
TAB=$'\t'

# ─────────────────────────────────────────────────────────────────────────────
#  Output helpers
# ─────────────────────────────────────────────────────────────────────────────
setup_colors() {
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "$NO_COLOR_FLAG" != 1 ] && [ "${TERM:-}" != dumb ]; then
    B=$'\033[1m'; D=$'\033[2m'; R=$'\033[0m'
    RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; BLU=$'\033[34m'; MAG=$'\033[35m'; CYN=$'\033[36m'
    IS_TTY_OUT=1
  else
    B=""; D=""; R=""; RED=""; GRN=""; YLW=""; BLU=""; MAG=""; CYN=""
    IS_TTY_OUT=0
  fi
}

say()  { [ "$QUIET" = 1 ] || printf '%s\n' "$*"; }
warn() { printf '  %s!%s %s\n' "$YLW" "$R" "$*" >&2; }
die()  { printf '  %s✗%s %s\n' "$RED" "$R" "$*" >&2; exit 1; }

hr() { [ "$QUIET" = 1 ] || printf '  %s%s%s\n' "$D" "──────────────────────────────────────────────────────────────────────────" "$R"; }

# Print text word-wrapped to the terminal width (at most 100 columns), indented.
wrap() {  # <indent> <style> <text>
  local cols=100 pad line
  if [ -t 1 ]; then cols=$(stty size </dev/tty 2>/dev/null); cols=${cols##* }; fi
  case $cols in ""|*[!0-9]*) cols=100 ;; esac
  [ "$cols" -gt 100 ] && cols=100
  [ "$cols" -lt 50 ] && cols=50
  pad=$(printf "%*s" "$1" "")
  printf "%s\n" "$3" | fold -s -w $((cols - $1 - 1)) | while IFS= read -r line; do
    printf "%s%s%s%s\n" "$pad" "$2" "${line% }" "$R"
  done
}

# kilobytes → "1.2 GB" (decimal units, like Finder)
hsize() {
  awk -v k="${1:-0}" 'BEGIN { b = k * 1024
    if (b >= 1e12) printf "%.1f TB", b / 1e12
    else if (b >= 1e9) printf "%.1f GB", b / 1e9
    else if (b >= 1e6) printf "%.0f MB", b / 1e6
    else if (b >= 1e3) printf "%.0f KB", b / 1e3
    else printf "0 KB" }'
}

# "1.23GB", "4.5 MB", "512kB", "2GiB" → kilobytes
to_kb() {
  awk -v s="$1" 'BEGIN { gsub(/[ ,]/, "", s); n = s; sub(/[^0-9.].*$/, "", n)
    u = toupper(substr(s, length(n) + 1)); m = 1
    if (u ~ /^KI/) m = 1024; else if (u ~ /^MI/) m = 1048576
    else if (u ~ /^GI/) m = 1073741824; else if (u ~ /^TI/) m = 1099511627776
    else if (u ~ /^K/) m = 1e3; else if (u ~ /^M/) m = 1e6
    else if (u ~ /^G/) m = 1e9; else if (u ~ /^T/) m = 1e12
    printf "%d", (n + 0) * m / 1024 }'
}

# shellcheck disable=SC2088  # prints a literal ~ for display
tilde() {
  case $1 in
    "$HOME") printf '~' ;;
    "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

disk_free_kb() { df -k "$HOME" 2>/dev/null | awk 'NR==2 {print $4}'; }
disk_size_kb() { df -k "$HOME" 2>/dev/null | awk 'NR==2 {print $2}'; }

banner() {
  [ "$QUIET" = 1 ] && return
  # Bold block letters with a cyan → violet → pink gradient (256-colour, works in Terminal.app and iTerm2).
  local top=( "█▀▀" "█  " "█▀▀" "▄▀█" "█▄ █" "▄▄" "█▄█" "█▀█" "█ █" "█▀█" "▄▄" "█▀▄▀█" "▄▀█" "█▀▀" )
  local bot=( "█▄▄" "█▄▄" "██▄" "█▀█" "█ ▀█" "  " " █ " "█▄█" "█▄█" "█▀▄" "  " "█ ▀ █" "█▀█" "█▄▄" )
  local hue=( 87 81 75 69 105 105 141 141 177 177 213 213 212 211 )
  local row i g
  printf '\n'
  for row in top bot; do
    printf '  '
    for i in "${!top[@]}"; do
      if [ "$row" = top ]; then g=${top[$i]}; else g=${bot[$i]}; fi
      if [ -n "$R" ]; then printf '\033[1;38;5;%sm%s\033[0m ' "${hue[$i]}" "$g"; else printf '%s ' "$g"; fi
    done
    printf '\n'
  done
  printf '\n  %sv%s  ·  See what is eating your disk. Clean only what you pick.%s\n\n' "$D" "$VERSION" "$R"
  local free size
  free=$(disk_free_kb); size=$(disk_size_kb)
  if [ -n "$free" ] && [ -n "$size" ]; then
    printf '  Disk: %s%s free%s of %s\n\n' "$B" "$(hsize "$free")" "$R" "$(hsize "$size")"
  fi
}

# Run a command, killing it after N seconds. Works without GNU coreutils.
with_timeout() {
  local secs=$1; shift
  "$@" &
  local pid=$!
  ( trap - EXIT INT TERM; sleep "$secs" && kill -TERM "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  local watcher=$!
  wait "$pid"; local rc=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  return $rc
}

# ask "Question? [y/N]" n  → 0 for yes
ask() {
  local prompt=$1 def=${2:-n} a=""
  if [ "$HAS_TTY" != 1 ]; then [ "$def" = y ]; return; fi
  printf '%s ' "$prompt" >/dev/tty
  IFS= read -r a </dev/tty || a=""
  [ -z "$a" ] && a=$def
  case $a in y|Y|yes|Yes|YES) return 0 ;; *) return 1 ;; esac
}

log_event() {
  mkdir -p "$STATE_DIR" 2>/dev/null || return 0
  printf '%s\t%s\n' "$RUN_TS" "$*" >>"$LOG_FILE" 2>/dev/null
}

in_list() { case ",$2," in *",$1,"*) return 0 ;; esac; return 1; }
norm_ids() { printf '%s' "$1" | tr 'A-Z-' 'a-z_' | tr -d ' '; }

# ─────────────────────────────────────────────────────────────────────────────
#  Category registry
#  reg <id> <group> <level> <name> <description> [flags]
#    level: safe   – regenerates by itself, no data loss
#           review – fine to delete, but costs a re-download/rebuild or is yours to judge
#           info   – shown for your information, never deleted by this tool
#    flags: sudo (needs admin) · trash (moved to Trash) · upto (size is an upper bound)
#           nosize (size unknown)
# ─────────────────────────────────────────────────────────────────────────────
CAT_IDS=(); CAT_GROUP=(); CAT_LEVEL=(); CAT_NAME=(); CAT_DESC=(); CAT_FLAGS=()
reg() {
  CAT_IDS+=("$1"); CAT_GROUP+=("$2"); CAT_LEVEL+=("$3")
  CAT_NAME+=("$4"); CAT_DESC+=("$5"); CAT_FLAGS+=("${6:-}")
}

register_categories() {
  # System & apps
  reg user_caches          system safe   "App caches"                         "Temporary files apps keep in ~/Library/Caches. Apps rebuild them; quit apps first for best results."
  reg app_caches           system safe   "Electron & Chromium app caches"     "Cache, Code Cache and GPUCache folders of apps like Slack, Discord, VS Code, Teams and Notion."
  reg browser_caches       system safe   "Browser caches"                     "Cached web pages and images. History, passwords, cookies and tabs are not touched. Quit browsers first."
  reg user_logs            system safe   "Logs & crash reports"               "Log files and crash reports in ~/Library/Logs."
  reg ios_updates          system safe   "Old iOS firmware files"             "iPhone/iPad firmware (.ipsw) downloaded by Finder for updates or restores."
  reg trash                system review "Trash"                              "Everything currently in your Trash. Deleting it here is permanent."
  reg downloads_installers system review "Installers in Downloads"            "Installer files (.dmg, .pkg, .iso, .xip) left in Downloads. Moved to the Trash, not deleted." "trash"
  reg downloads_old        system review "Downloads untouched for ${DOWNLOADS_DAYS}+ days" "Files in Downloads not modified for ${DOWNLOADS_DAYS}+ days. Moved to the Trash so you can restore them." "trash"
  reg system_junk          system review "System caches & logs"               "System-wide caches, crash reports and old compressed logs. Needs your admin password." "sudo"
  reg tm_snapshots         system review "Time Machine local snapshots"       "Snapshots kept on this Mac; they can hold on to space from deleted files. Your backup disk is not touched." "sudo nosize"

  # Developer tools
  reg xcode_derived        dev    safe   "Xcode DerivedData"                  "Build products and indexes. Xcode rebuilds them; the next build is slower."
  reg xcode_caches         dev    safe   "Xcode & Simulator caches"           "Xcode, SwiftUI preview, Simulator, SwiftPM and Carthage caches."
  reg xcode_simulators     dev    safe   "Unavailable simulators"             "Simulators whose iOS runtime is no longer installed."
  reg xcode_device_support dev    review "Old iOS DeviceSupport"              "Debug symbols for older OS versions of devices you plugged in. The newest per platform is kept; others come back if you reconnect that device."
  reg xcode_archives       dev    review "Xcode Archives"                     "Archived app builds. They hold the dSYMs you need to read crash reports of builds you shipped."
  reg homebrew             dev    safe   "Homebrew downloads & old versions"  "Downloaded bottles and outdated versions of installed packages."
  reg brew_autoremove      dev    review "Unused Homebrew dependencies"       "Packages installed only as dependencies of things you've since removed."
  reg npm                  dev    safe   "npm cache"                          "npm and npx download caches. npm re-downloads packages when needed."
  reg yarn                 dev    safe   "Yarn cache"                         "Yarn package cache."
  reg pnpm                 dev    safe   "pnpm store"                         "'pnpm store prune' removes only packages no project uses, so the real saving can be smaller." "upto"
  reg bun                  dev    safe   "Bun cache"                          "Bun package cache."
  reg python               dev    safe   "Python package caches"              "pip, Poetry, Pipenv and uv download caches. Your virtualenvs are not touched."
  reg conda                dev    safe   "Conda package archives"             "Downloaded conda package archives. Installed environments are not touched."
  reg cocoapods            dev    safe   "CocoaPods cache"                    "Downloaded pod sources. CocoaPods re-downloads them when needed."
  reg cocoapods_repos      dev    review "Old CocoaPods spec repo"            "The legacy 'master' spec repo. CocoaPods uses its CDN by default since 1.8."
  reg gradle               dev    safe   "Gradle caches"                      "Gradle caches, daemon logs and wrapper downloads. Re-downloaded on the next build; quit Android Studio first."
  reg android_studio       dev    safe   "Android Studio caches"              "Android Studio caches and the Android build cache."
  reg maven                dev    review "Maven repository"                   "Maven's local repository (~/.m2). Everything is re-downloaded on the next build."
  reg cargo                dev    safe   "Cargo registry cache"               "Cargo's downloaded crates and git checkouts. Re-downloaded on the next build."
  reg go                   dev    review "Go build & module cache"            "Go build cache and downloaded modules. Re-downloaded on the next build."
  reg dart                 dev    review "Dart/Flutter pub cache"             "Run 'flutter pub get' afterwards; globally activated packages need re-activating."
  reg jetbrains            dev    safe   "JetBrains IDE caches"               "IntelliJ, PyCharm, WebStorm, Android Studio… caches and indexes. Rebuilt when you open a project."
  reg test_browsers        dev    review "Playwright/Puppeteer/Cypress browsers" "Browsers downloaded for testing. Reinstall with e.g. 'npx playwright install'."
  reg huggingface          dev    review "Hugging Face & PyTorch model cache" "Downloaded models and datasets. They download again when used."

  # Docker
  reg docker_cache         docker safe   "Docker build cache & dangling images" "Build cache and untagged images left over from rebuilds."
  reg docker_containers    docker review "Stopped Docker containers"          "Anything stored inside these containers (not in a volume) is lost."
  reg docker_images        docker review "Unused Docker images"               "Images no container uses. They're pulled again when needed."

  # Your projects
  reg proj_builds          projects safe   "Build output in idle projects"    "target, build, .next, .gradle, .dart_tool… in projects you haven't touched lately. Rebuilt on the next build."
  reg proj_deps            projects review "node_modules & Pods in idle projects" "Installed dependencies. Run npm install / pod install / terraform init to get them back."
  reg proj_venvs           projects review "Virtualenvs in idle projects"     "Python virtual environments. Recreate them from requirements.txt / pyproject.toml."

  # Worth a look (never deleted by this tool)
  reg large_files          info   info   "Large files (over 1 GB)"            "Big files in your home folder. Check whether you still need them."
  reg unused_apps          info   info   "Apps not opened in 6+ months"       "Remove an app by dragging it to the Trash, or 'brew uninstall --cask <name>'."
  reg docker_volumes       info   info   "Unused Docker volumes"              "May hold databases. Remove only if you're sure: docker volume prune"
  reg toolchains           info   info   "Extra SDK & toolchain versions"     "Old Node (nvm), Rust, Python (pyenv), Flutter (fvm) and Xcode versions."
  reg emulators            info   info   "Emulators & simulator runtimes"     "Remove unused ones in Android Studio › Device Manager or Xcode › Settings › Components."
  reg ai_models            info   info   "Local AI models"                    "Remove unused ones with 'ollama rm <model>' or in LM Studio."
  reg ios_backups          info   info   "iPhone/iPad backups"                "Manage them in Finder › your device › Manage Backups."
  reg messages             info   info   "Messages attachments"               "Review in System Settings › General › Storage › Messages."
  reg vm_disks             info   info   "Docker & VM disk images"            "Virtual disks of Docker apps and VMs. They grow over time and rarely shrink on their own: prune inside Docker, or reset/compact the VM from its app."
}

find_cat() {
  local i
  for i in "${!CAT_IDS[@]}"; do
    if [ "${CAT_IDS[$i]}" = "$1" ]; then CI=$i; return 0; fi
  done
  return 1
}
has_flag() { find_cat "$1" || return 1; case " ${CAT_FLAGS[$CI]} " in *" $2 "*) return 0 ;; esac; return 1; }
level_of() { find_cat "$1" && printf '%s' "${CAT_LEVEL[$CI]}"; }
is_custom() { type "clean_$1" >/dev/null 2>&1; }

group_title() {
  case $1 in
    system)   printf 'System & apps' ;;
    dev)      printf 'Developer tools' ;;
    docker)   printf 'Docker' ;;
    projects) printf 'Your projects (idle for %s+ days)' "$DAYS" ;;
    info)     printf 'Worth a look (never deleted automatically)' ;;
  esac
}

action_text() {
  case $1 in
    homebrew)          printf 'Runs: brew cleanup --prune=all -s' ;;
    brew_autoremove)   printf 'Runs: brew autoremove' ;;
    pnpm)              printf 'Runs: pnpm store prune' ;;
    xcode_simulators)  printf 'Runs: xcrun simctl delete unavailable' ;;
    docker_cache)      printf 'Runs: docker builder prune -af && docker image prune -f' ;;
    docker_containers) printf 'Runs: docker container prune -f' ;;
    docker_images)     printf 'Runs: docker image prune -af' ;;
    go)                printf 'Runs: go clean -cache -modcache' ;;
    conda)             printf 'Runs: conda clean --tarballs --yes' ;;
    tm_snapshots)      printf 'Runs: sudo tmutil deletelocalsnapshots <date> for each snapshot' ;;
    *)
      if [ "$(level_of "$1")" = info ]; then printf 'Nothing is deleted. This is for your information.'
      elif has_flag "$1" trash || { [ "$USE_TRASH" = 1 ] && [ "$1" != trash ]; }; then printf 'Moves the items below to the Trash.'
      elif has_flag "$1" sudo; then printf 'Permanently deletes the items below (with admin rights).'
      else printf 'Permanently deletes the items below.'
      fi ;;
  esac
}

# ─────────────────────────────────────────────────────────────────────────────
#  Safety guard — every path goes through this before it is removed
# ─────────────────────────────────────────────────────────────────────────────
path_depth() {
  local s=$1 n=0
  while :; do
    n=$((n + 1))
    case $s in */*) s=${s#*/} ;; *) break ;; esac
  done
  printf '%s' "$n"
}

is_safe_path() {
  local p=$1 rel r
  case $p in /*) ;; *) return 1 ;; esac
  case $p in *$'\n'*|*/./*|*/../*|*/.|*/..|*//*|*/) return 1 ;; esac
  case $p in
    "$HOME/Library/Mobile Documents"*|"$HOME/Library/CloudStorage"*|"$HOME/Library/Mail"*|\
    "$HOME/Library/Messages"*|"$HOME/Library/Keychains"*|"$HOME/Library/Photos"*|\
    "$HOME/Library/Containers"*|"$HOME/Library/Group Containers"*|"$HOME/Library/Preferences"*|\
    "$HOME/Library/Application Support/MobileSync"*|*.photoslibrary*|"$HOME/.ssh"*|"$HOME/.gnupg"*)
      return 1 ;;
  esac
  case $p in
    "$HOME"/*)
      rel=${p#"$HOME"/}
      case $rel in
        Library/*) [ "$(path_depth "$rel")" -ge 3 ]; return ;;
        *)         [ "$(path_depth "$rel")" -ge 2 ]; return ;;
      esac ;;
    /Library/Caches/?*)
      rel=${p#/Library/Caches/}; case $rel in */*) return 1 ;; esac; return 0 ;;
    /Library/Logs/DiagnosticReports/?*)
      rel=${p#/Library/Logs/DiagnosticReports/}; case $rel in */*) return 1 ;; esac; return 0 ;;
    /private/var/log/*)
      case $p in *.gz|*.bz2) return 0 ;; esac; return 1 ;;
    /Volumes/*/.Trashes/*/?*)
      return 0 ;;
  esac
  for r in "${EXTRA_ALLOWED[@]}"; do
    case $p in "$r"/*/*) return 0 ;; esac
  done
  return 1
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scan helpers — each scan appends "kilobytes<TAB>path<TAB>label" lines to $OUT
# ─────────────────────────────────────────────────────────────────────────────
emit() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >>"$OUT"; }
note() { printf '%s\n' "$*" >>"$WORK/$CUR_ID.note"; }

add_path() {  # add_path <path> [label]
  [ -e "$1" ] || return 0
  local kb
  kb=$(du -skx "$1" 2>/dev/null | awk 'NR==1 {print $1}')
  [ -n "$kb" ] && emit "$kb" "$1" "${2:-}"
  return 0
}

add_children() {  # add_children <dir> [exclude-glob ...]
  local dir=$1; shift
  [ -d "$dir" ] || return 0
  local list=() f name x skip
  for f in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    name=${f##*/}; skip=0
    for x in "$@"; do
      # shellcheck disable=SC2254
      case $name in $x) skip=1; break ;; esac
    done
    [ "$skip" = 1 ] && continue
    list+=("$f")
  done
  [ ${#list[@]} -gt 0 ] || return 0
  du -skx -- "${list[@]}" 2>/dev/null | awk -F'\t' '{print $1 "\t" $2 "\t"}' >>"$OUT"
  return 0
}

du_stdin0() {  # NUL-separated paths on stdin → du lines in $OUT
  xargs -0 du -skx 2>/dev/null | awk -F'\t' '{print $1 "\t" $2 "\t"}' >>"$OUT"
}

brew_run() {  # brew is not safe to run twice at once
  while ! mkdir "$WORK/brew.mutex" 2>/dev/null; do sleep 0.2; done
  brew "$@"; local rc=$?
  rmdir "$WORK/brew.mutex" 2>/dev/null
  return $rc
}

# Same, for scanning: give up after 60s so a slow network (brew refreshing its
# package list) can never hang the whole scan.
brew_scan() {
  while ! mkdir "$WORK/brew.mutex" 2>/dev/null; do sleep 0.2; done
  with_timeout 60 brew "$@"; local rc=$?
  rmdir "$WORK/brew.mutex" 2>/dev/null
  if [ $rc -ge 128 ] && [ "$CUR_ID" = homebrew ]; then note "Homebrew didn't answer within 60 seconds (it may be refreshing its package list), so it was skipped this time."; fi
  return $rc
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scanners: System & apps
# ─────────────────────────────────────────────────────────────────────────────
scan_user_caches() {
  # Folders handled by their own category, plus Apple caches that are better left alone.
  add_children "$HOME/Library/Caches" \
    Homebrew pip pypoetry pipenv CocoaPods Yarn com.apple.dt.Xcode org.swift.swiftpm \
    org.carthage.CarthageKit JetBrains Google BraveSoftware com.brave.Browser Firefox Mozilla \
    com.apple.Safari "Microsoft Edge" com.microsoft.edgemac 'com.operasoftware.*' \
    'company.thebrowser.*' com.vivaldi.Vivaldi 'ms-playwright*' Cypress go-build \
    com.apple.bird CloudKit com.apple.nsurlsessiond com.apple.akd com.apple.containermanagerd \
    FamilyCircle familycircled com.apple.HomeKit com.apple.homed com.apple.passd \
    'com.apple.findmy.*' com.apple.cache_delete com.apple.appstoreagent
}

scan_app_caches() {
  local as="$HOME/Library/Application Support"
  [ -d "$as" ] || return 0
  find "$as" -maxdepth 4 \
    \( -path "$as/MobileSync" -o -path "$as/com.apple.*" -o -path "$as/CloudDocs" -o -path "$as/Knowledge" \
       -o -path "$as/AddressBook" -o -path "$as/CallHistoryDB" -o -path "$as/FileProvider" -o -name "*.photoslibrary" \) -prune -o \
    -type d \( -name Cache -o -name "Code Cache" -o -name GPUCache -o -name CachedData -o -name CachedExtensionVSIXs \
       -o -name DawnCache -o -name DawnGraphiteCache -o -name DawnWebGPUCache -o -name GraphiteDawnCache \
       -o -name ShaderCache -o -name GrShaderCache \) -print0 -prune 2>/dev/null | du_stdin0
}

scan_browser_caches() {
  local c="$HOME/Library/Caches"
  add_path "$c/Google/Chrome" "Chrome"
  add_path "$c/Google/Chrome Canary" "Chrome Canary"
  add_path "$c/BraveSoftware" "Brave"
  add_path "$c/com.brave.Browser" "Brave"
  add_path "$c/com.microsoft.edgemac" "Microsoft Edge"
  add_path "$c/Microsoft Edge" "Microsoft Edge"
  add_path "$c/Firefox" "Firefox"
  add_path "$c/Mozilla" "Firefox"
  add_path "$c/company.thebrowser.Browser" "Arc"
  add_path "$c/company.thebrowser.dia" "Dia"
  add_path "$c/com.operasoftware.Opera" "Opera"
  add_path "$c/com.operasoftware.OperaGX" "Opera GX"
  add_path "$c/com.vivaldi.Vivaldi" "Vivaldi"
  add_path "$c/com.apple.Safari" "Safari"
}

scan_user_logs() { add_children "$HOME/Library/Logs"; }

scan_ios_updates() {
  local d
  for d in "$HOME/Library/iTunes/"*"Software Updates"; do
    [ -d "$d" ] || continue
    find "$d" -type f -name '*.ipsw' -print0 2>/dev/null | du_stdin0
  done
}

scan_trash() {
  [ -d "$HOME/.Trash" ] || return 0
  if ! ls "$HOME/.Trash" >/dev/null 2>&1; then
    note "Couldn't read your Trash. Give your terminal Full Disk Access (System Settings › Privacy & Security), or empty it from Finder."
    return 0
  fi
  add_children "$HOME/.Trash"
  local v uid
  uid=$(id -u)
  for v in /Volumes/*/.Trashes/"$uid"; do
    [ -d "$v" ] && add_children "$v"
  done
}

scan_downloads_installers() {
  local d="$HOME/Downloads"
  [ -d "$d" ] || return 0
  find "$d" -maxdepth 2 -type f \( -iname '*.dmg' -o -iname '*.pkg' -o -iname '*.mpkg' -o -iname '*.iso' \
    -o -iname '*.xip' -o -iname '*.ipsw' \) -mtime +0 -print0 2>/dev/null | du_stdin0
}

scan_downloads_old() {
  local d="$HOME/Downloads"
  [ -d "$d" ] || return 0
  find "$d" -mindepth 1 -maxdepth 1 ! -name '.*' -mtime +"$DOWNLOADS_DAYS" \
    ! \( -type f \( -iname '*.dmg' -o -iname '*.pkg' -o -iname '*.mpkg' -o -iname '*.iso' -o -iname '*.xip' -o -iname '*.ipsw' \) \) \
    -print0 2>/dev/null | du_stdin0
}

scan_system_junk() {
  add_children /Library/Caches
  add_children /Library/Logs/DiagnosticReports
  find /private/var/log -maxdepth 2 -type f \( -name '*.gz' -o -name '*.bz2' \) -print0 2>/dev/null | du_stdin0
}

scan_tm_snapshots() {
  command -v tmutil >/dev/null 2>&1 || return 0
  local s d
  tmutil listlocalsnapshots / 2>/dev/null | grep -o 'com\.apple\.TimeMachine\.[0-9-]*' | while IFS= read -r s; do
    d=${s#com.apple.TimeMachine.}
    emit 0 "$d" "Local snapshot from $d"
  done
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scanners: Developer tools
# ─────────────────────────────────────────────────────────────────────────────
scan_xcode_derived() { add_children "$HOME/Library/Developer/Xcode/DerivedData"; }

scan_xcode_caches() {
  add_path "$HOME/Library/Caches/com.apple.dt.Xcode" "Xcode cache"
  add_path "$HOME/Library/Developer/Xcode/DocumentationCache" "Xcode documentation cache"
  add_path "$HOME/Library/Developer/Xcode/Products" "Xcode Products"
  add_path "$HOME/Library/Developer/Xcode/UserData/Previews" "SwiftUI previews"
  add_path "$HOME/Library/Developer/CoreSimulator/Caches" "Simulator caches"
  add_path "$HOME/Library/Caches/org.swift.swiftpm" "SwiftPM cache"
  add_path "$HOME/Library/Caches/org.carthage.CarthageKit" "Carthage cache"
}

scan_xcode_simulators() {
  xcrun --find simctl >/dev/null 2>&1 || return 0
  local devs="$HOME/Library/Developer/CoreSimulator/Devices" udid name
  xcrun simctl list devices unavailable 2>/dev/null |
    sed -nE 's/^[[:space:]]+(.*) \(([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\).*/\2'"$TAB"'\1/p' |
    while IFS=$'\t' read -r udid name; do
      add_path "$devs/$udid" "$name ($udid)"
    done
}

scan_xcode_device_support() {
  local d newest child
  for d in "$HOME/Library/Developer/Xcode/"*" DeviceSupport"; do
    [ -d "$d" ] || continue
    newest=$(ls -t "$d" 2>/dev/null | head -1)
    for child in "$d"/*; do
      [ -e "$child" ] || continue
      [ "${child##*/}" = "$newest" ] && continue
      add_path "$child"
    done
  done
}

scan_xcode_archives() { add_children "$HOME/Library/Developer/Xcode/Archives"; }

scan_homebrew() {
  command -v brew >/dev/null 2>&1 || return 0
  local out line path size kb tot
  out=$(brew_scan cleanup --prune=all -n 2>/dev/null)
  printf '%s\n' "$out" | sed -n 's/^Would remove: //p' | while IFS= read -r line; do
    case $line in
      *" ("*")") path=${line% (*}; size=${line##*(}; size=${size%)}; size=${size##*, }; kb=$(to_kb "$size") ;;
      *) path=$line; kb=0 ;;
    esac
    emit "$kb" "$path"
  done
  tot=$(printf '%s\n' "$out" | sed -n 's/.*free approximately \([0-9.]*[A-Za-z]*\) of disk space.*/\1/p' | tail -1)
  [ -n "$tot" ] && to_kb "$tot" >"$WORK/homebrew.total"
  return 0
}

scan_brew_autoremove() {
  command -v brew >/dev/null 2>&1 || return 0
  local cellar f
  cellar=$(brew --cellar 2>/dev/null)
  brew_scan autoremove -n 2>/dev/null | grep -v '^==>' | while IFS= read -r f; do
    [ -n "$f" ] && [ -d "$cellar/$f" ] && add_path "$cellar/$f" "$f"
  done
}

scan_npm() {
  add_path "$HOME/.npm/_cacache" "npm cache"
  add_path "$HOME/.npm/_npx" "npx cache"
  add_path "$HOME/.npm/_logs" "npm logs"
}

scan_yarn() {
  add_path "$HOME/Library/Caches/Yarn" "Yarn cache"
  add_path "$HOME/.yarn/berry/cache" "Yarn Berry cache"
  add_path "$HOME/.cache/yarn" "Yarn cache"
}

scan_pnpm() {
  local store=""
  if command -v pnpm >/dev/null 2>&1; then
    store=$(with_timeout 15 pnpm store path 2>/dev/null | tail -1)
  else
    return 0   # without pnpm we can't prune safely
  fi
  [ -d "$store" ] || store="$HOME/Library/pnpm/store"
  [ -d "$store" ] && add_path "$store" "pnpm store (prune keeps packages still in use)"
  return 0
}

scan_bun() { add_path "$HOME/.bun/install/cache" "Bun cache"; }

scan_python() {
  add_path "$HOME/Library/Caches/pip" "pip cache"
  add_path "$HOME/.cache/pip" "pip cache"
  add_path "$HOME/Library/Caches/pypoetry/cache" "Poetry cache"
  add_path "$HOME/Library/Caches/pypoetry/artifacts" "Poetry artifacts"
  add_path "$HOME/Library/Caches/pipenv" "Pipenv cache"
  add_path "$HOME/.cache/uv" "uv cache"
}

scan_conda() {
  local base
  for base in "$HOME/miniconda3" "$HOME/anaconda3" "$HOME/miniforge3" "$HOME/mambaforge" \
              "$HOME/opt/miniconda3" "$HOME/opt/anaconda3" /opt/homebrew/Caskroom/miniconda/base; do
    [ -d "$base/pkgs" ] || continue
    find "$base/pkgs" -maxdepth 1 -type f \( -name '*.tar.bz2' -o -name '*.conda' \) -print0 2>/dev/null | du_stdin0
  done
}

scan_cocoapods() { add_path "$HOME/Library/Caches/CocoaPods" "CocoaPods cache"; }

scan_cocoapods_repos() {
  add_path "$HOME/.cocoapods/repos/master" "master spec repo"
  add_path "$HOME/.cocoapods/repos/cocoapods" "master spec repo"
}

scan_gradle() {
  local g="${GRADLE_USER_HOME:-$HOME/.gradle}"
  add_path "$g/caches" "Gradle caches"
  add_path "$g/daemon" "Gradle daemon logs"
  add_path "$g/wrapper/dists" "Gradle wrapper downloads"
  add_path "$g/.tmp" "Gradle temp"
}

scan_android_studio() {
  local d
  for d in "$HOME/Library/Caches/Google/AndroidStudio"*; do
    [ -d "$d" ] && add_path "$d"
  done
  add_path "$HOME/.android/cache" "Android cache"
  add_path "$HOME/.android/build-cache" "Android build cache"
}

scan_maven() { add_path "$HOME/.m2/repository" "Maven repository"; }

scan_cargo() {
  local c="${CARGO_HOME:-$HOME/.cargo}"
  add_path "$c/registry/cache" "crate downloads"
  add_path "$c/registry/src" "extracted crate sources"
  add_path "$c/git/checkouts" "git checkouts"
}

scan_go() {
  local mod=""
  if command -v go >/dev/null 2>&1; then mod=$(go env GOMODCACHE 2>/dev/null); fi
  [ -n "$mod" ] || mod="${GOPATH:-$HOME/go}/pkg/mod"
  add_path "$HOME/Library/Caches/go-build" "Go build cache"
  add_path "$mod" "Go module cache"
}

scan_dart() {
  local p="${PUB_CACHE:-$HOME/.pub-cache}"
  add_path "$p/hosted" "pub packages"
  add_path "$p/git" "pub git packages"
  add_path "$p/_temp" "pub temp"
}

scan_jetbrains() { add_children "$HOME/Library/Caches/JetBrains"; }

scan_test_browsers() {
  add_path "$HOME/Library/Caches/ms-playwright" "Playwright browsers"
  add_path "$HOME/Library/Caches/ms-playwright-go" "Playwright (Go) browsers"
  add_path "$HOME/.cache/puppeteer" "Puppeteer browsers"
  add_path "$HOME/Library/Caches/Cypress" "Cypress binaries"
}

scan_huggingface() {
  local hub="${HF_HOME:-$HOME/.cache/huggingface}/hub" d n
  if [ -d "$hub" ]; then
    for d in "$hub"/models--* "$hub"/datasets--*; do
      [ -d "$d" ] || continue
      n=${d##*/}; n=${n#models--}; n=${n#datasets--}
      add_path "$d" "$(printf '%s' "$n" | sed 's/--/\//')"
    done
  fi
  add_path "$HOME/.cache/torch" "PyTorch hub cache"
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scanners: Docker
# ─────────────────────────────────────────────────────────────────────────────
docker_df() {  # runs `docker system df` once per scan and shares the result
  if mkdir "$WORK/docker.lock" 2>/dev/null; then
    with_timeout 60 docker system df --format '{{.Type}}\t{{.Reclaimable}}' >"$WORK/docker.df.tmp" 2>/dev/null
    mv "$WORK/docker.df.tmp" "$WORK/docker.df" 2>/dev/null
    touch "$WORK/docker.ready"
  else
    while [ ! -f "$WORK/docker.ready" ]; do sleep 0.2; done
  fi
}
docker_reclaimable_kb() {  # <Type>
  local v
  v=$(awk -F'\t' -v t="$1" '$1 == t {print $2}' "$WORK/docker.df" 2>/dev/null)
  v=${v%% (*}
  [ -n "$v" ] && to_kb "$v" || printf '0'
}
docker_dangling_kb() {
  local s total=0
  while IFS= read -r s; do
    [ -n "$s" ] && total=$((total + $(to_kb "$s")))
  done <<EOF
$(with_timeout 30 docker images -f dangling=true --format '{{.Size}}' 2>/dev/null)
EOF
  printf '%s' "$total"
}

scan_docker_cache() {
  if [ "$DOCKER_STATE" = down ]; then
    note "Docker is installed but not running. Start it and scan again to include images and build cache."
  fi
  [ "$DOCKER_STATE" = up ] || return 0
  docker_df
  local bc dang id size
  bc=$(docker_reclaimable_kb "Build Cache")
  [ "$bc" -gt 0 ] 2>/dev/null && emit "$bc" "docker:build-cache" "Build cache"
  with_timeout 30 docker images -f dangling=true --format '{{.ID}}\t{{.Size}}' 2>/dev/null | while IFS=$'\t' read -r id size; do
    [ -n "$id" ] && emit "$(to_kb "$size")" "docker:image:$id" "Untagged image $id"
  done
  return 0
}

scan_docker_containers() {
  [ "$DOCKER_STATE" = up ] || return 0
  local size name image status
  with_timeout 60 docker ps -a --size -f status=exited -f status=created -f status=dead \
    --format '{{.Size}}\t{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null |
    while IFS=$'\t' read -r size name image status; do
      [ -n "$name" ] || continue
      emit "$(to_kb "${size%% (*}")" "docker:container:$name" "$name  ($image, $status)"
    done
}

scan_docker_images() {
  [ "$DOCKER_STATE" = up ] || return 0
  docker_df
  local used id repo size since reclaim dang
  used=$(with_timeout 30 docker ps -aq 2>/dev/null | xargs docker inspect --format '{{.Image}}' 2>/dev/null)
  with_timeout 30 docker images --no-trunc --format '{{.ID}}\t{{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedSince}}' 2>/dev/null |
    while IFS=$'\t' read -r id repo size since; do
      [ -n "$id" ] || continue
      [ "$repo" = "<none>:<none>" ] && continue
      case $used in *"$id"*) continue ;; esac
      emit "$(to_kb "$size")" "docker:image:$id" "$repo  (created $since)"
    done
  # Image sizes share layers, so trust Docker's own "reclaimable" number for the total.
  reclaim=$(docker_reclaimable_kb "Images")
  dang=$(docker_dangling_kb)
  [ "$reclaim" -gt 0 ] 2>/dev/null && printf '%s' $((reclaim > dang ? reclaim - dang : 0)) >"$WORK/docker_images.total"
  return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scanners: idle projects
# ─────────────────────────────────────────────────────────────────────────────
project_last_active() {  # newest mtime among the project, its files and its git metadata
  local dir=$1 art=$2 up=$1 i=0 f
  local files=("$dir" "$art")
  for f in "$dir"/* "$dir"/.[!.]*; do
    [ "$f" = "$art" ] && continue
    [ -e "$f" ] && files+=("$f")
  done
  while [ $i -lt 6 ] && [ -n "$up" ] && [ "$up" != / ]; do
    if [ -e "$up/.git" ]; then
      files+=("$up/.git/index" "$up/.git/HEAD" "$up/.git/FETCH_HEAD")
      break
    fi
    [ "$up" = "$HOME" ] && break
    up=${up%/*}; i=$((i + 1))
  done
  stat -f %m "${files[@]}" 2>/dev/null | sort -n | tail -1
}

do_project_scan() {
  local raw="$WORK/projects.found" meta="$WORK/projects.meta"
  local now cutoff root d name parent cls last idle
  : >"$raw"; : >"$meta"
  now=$(date +%s); cutoff=$((now - DAYS * 86400))
  for root in "${ROOT_LIST[@]}"; do
    [ -d "$root" ] || continue
    local prune=( -name .git -o -name '*.photoslibrary' -o -name '*.app' -o -name .Trash -o -name .Trashes )
    case "$HOME/" in
      "$root"/*)
        prune+=( -o -path "$HOME/Library" -o -path "$HOME/.*" -o -path "$HOME/Applications" -o -path "$HOME/Pictures"
                 -o -path "$HOME/Music" -o -path "$HOME/Movies" -o -path "$HOME/go/pkg" -o -path "$HOME/miniconda3"
                 -o -path "$HOME/anaconda3" -o -path "$HOME/miniforge3" -o -path "$HOME/fvm" ) ;;
    esac
    find "$root" -xdev \( "${prune[@]}" \) -prune -o -type d \
      \( -name node_modules -o -name Pods -o -name .terraform -o -name target -o -name build -o -name .gradle \
         -o -name .build -o -name .dart_tool -o -name .next -o -name .nuxt -o -name .turbo -o -name .parcel-cache \
         -o -name .svelte-kit -o -name .angular -o -name .venv -o -name venv \) -print -prune 2>/dev/null >>"$raw"
  done

  while IFS= read -r d; do
    name=${d##*/}; parent=${d%/*}; cls=""
    case $name in
      node_modules) [ -f "$parent/package.json" ] && cls=deps ;;
      Pods)         [ -f "$parent/Podfile" ] && cls=deps ;;
      .terraform)   cls=deps ;;
      target)       if [ -f "$parent/Cargo.toml" ] || [ -f "$parent/pom.xml" ]; then cls=builds; fi ;;
      build)        if [ -f "$parent/build.gradle" ] || [ -f "$parent/build.gradle.kts" ] || [ -f "$parent/pubspec.yaml" ]; then cls=builds; fi ;;
      .gradle)      if [ -e "$parent/gradlew" ] || [ -f "$parent/settings.gradle" ] || [ -f "$parent/settings.gradle.kts" ] \
                       || [ -f "$parent/build.gradle" ] || [ -f "$parent/build.gradle.kts" ]; then cls=builds; fi ;;
      .build)       [ -f "$parent/Package.swift" ] && cls=builds ;;
      .dart_tool)   [ -f "$parent/pubspec.yaml" ] && cls=builds ;;
      .next|.nuxt|.turbo|.parcel-cache|.svelte-kit|.angular) cls=builds ;;
      .venv|venv)   [ -f "$d/pyvenv.cfg" ] && cls=venvs ;;
    esac
    [ -n "$cls" ] || continue
    last=$(project_last_active "$parent" "$d")
    [ -n "$last" ] || continue
    [ "$last" -lt "$cutoff" ] || continue
    idle=$(( (now - last) / 86400 ))
    printf '%s\t%s\t%s\n' "$d" "$cls" "$(tilde "$parent")  ·  $name  ·  idle ${idle}d" >>"$meta"
  done <"$raw"

  : >"$WORK/projects.deps"; : >"$WORK/projects.builds"; : >"$WORK/projects.venvs"
  [ -s "$meta" ] || return 0
  : >"$WORK/projects.du"
  cut -f1 "$meta" | tr '\n' '\0' | xargs -0 -P 4 -n 8 du -skx 2>/dev/null >>"$WORK/projects.du"
  awk -F'\t' -v dir="$WORK" 'NR == FNR { kb[$2] = $1; next }
    ($1 in kb) { print kb[$1] "\t" $1 "\t" $3 >> (dir "/projects." $2) }' "$WORK/projects.du" "$meta"
}

project_scan_shared() {
  if mkdir "$WORK/projects.lock" 2>/dev/null; then
    do_project_scan
    touch "$WORK/projects.ready"
  else
    while [ ! -f "$WORK/projects.ready" ]; do sleep 0.2; done
  fi
}
scan_proj_builds() { project_scan_shared; cat "$WORK/projects.builds" >>"$OUT" 2>/dev/null; return 0; }
scan_proj_deps()   { project_scan_shared; cat "$WORK/projects.deps"   >>"$OUT" 2>/dev/null; return 0; }
scan_proj_venvs()  { project_scan_shared; cat "$WORK/projects.venvs"  >>"$OUT" 2>/dev/null; return 0; }

# ─────────────────────────────────────────────────────────────────────────────
#  Scanners: worth a look (information only)
# ─────────────────────────────────────────────────────────────────────────────
scan_large_files() {
  command -v mdfind >/dev/null 2>&1 || return 0
  local f b
  with_timeout 30 mdfind -onlyin "$HOME" 'kMDItemFSSize >= 1000000000' 2>/dev/null | head -300 | while IFS= read -r f; do
    case $f in "$HOME/Library/"*|*/node_modules/*|"$HOME/.Trash/"*) continue ;; esac
    [ -f "$f" ] || continue
    b=$(stat -f %z "$f" 2>/dev/null) || continue
    emit $((b / 1024)) "$f" "$(tilde "$f")  ·  modified $(stat -f %Sm -t %Y-%m-%d "$f" 2>/dev/null)"
  done
}

scan_unused_apps() {
  local now cutoff app bid lu ts kb
  now=$(date +%s); cutoff=$((now - 180 * 86400))
  for app in /Applications/*.app "$HOME/Applications"/*.app; do
    [ -d "$app" ] || continue
    bid=$(mdls -raw -name kMDItemCFBundleIdentifier "$app" 2>/dev/null)
    case $bid in com.apple.*) continue ;; esac
    lu=$(mdls -raw -name kMDItemLastUsedDate "$app" 2>/dev/null)
    case $lu in ""|"(null)") continue ;; esac
    ts=$(date -j -f '%Y-%m-%d %H:%M:%S %z' "$lu" +%s 2>/dev/null) || continue
    [ "$ts" -lt "$cutoff" ] || continue
    kb=$(du -sk "$app" 2>/dev/null | awk '{print $1}')
    [ -n "$kb" ] && emit "$kb" "$app" "${app##*/}  ·  last opened ${lu%% *}"
  done
}

scan_docker_volumes() {
  [ "$DOCKER_STATE" = up ] || return 0
  docker_df
  local kb n
  kb=$(docker_reclaimable_kb "Local Volumes")
  n=$(with_timeout 30 docker volume ls -qf dangling=true 2>/dev/null | grep -c .)
  [ "${n:-0}" -gt 0 ] && emit "$kb" "docker:volumes" "$n unused volume(s)  ·  docker volume ls -f dangling=true"
  return 0
}

scan_toolchains() {
  local d cur n def
  # Node versions installed with nvm
  local nvm="${NVM_DIR:-$HOME/.nvm}/versions/node"
  if [ -d "$nvm" ]; then
    n=$(ls -d "$nvm"/v* 2>/dev/null | wc -l | tr -d ' ')
    if [ "${n:-0}" -gt 1 ]; then
      cur=$(command -v node 2>/dev/null)
      for d in "$nvm"/v*; do
        case $cur in "$d"/*) continue ;; esac
        add_path "$d" "Node ${d##*/} (nvm)  ·  nvm uninstall ${d##*/}"
      done
    fi
  fi
  # Rust toolchains
  local rt="${RUSTUP_HOME:-$HOME/.rustup}/toolchains"
  if [ -d "$rt" ]; then
    n=$(ls -d "$rt"/*/ 2>/dev/null | wc -l | tr -d ' ')
    if [ "${n:-0}" -gt 1 ]; then
      def=$(rustup default 2>/dev/null | awk '{print $1}')
      for d in "$rt"/*; do
        [ "${d##*/}" = "$def" ] && continue
        add_path "$d" "Rust ${d##*/}  ·  rustup toolchain uninstall ${d##*/}"
      done
    fi
  fi
  # pyenv / fvm
  for d in "$HOME/.pyenv/versions"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] && add_path "$d" "Python ${d##*/} (pyenv)  ·  pyenv uninstall ${d##*/}"
  done
  for d in "$HOME/fvm/versions"/*; do
    [ -d "$d" ] && add_path "$d" "Flutter ${d##*/} (fvm)  ·  fvm remove ${d##*/}"
  done
  # More than one Xcode
  n=$(ls -d /Applications/Xcode*.app 2>/dev/null | wc -l | tr -d ' ')
  if [ "${n:-0}" -gt 1 ]; then
    for d in /Applications/Xcode*.app; do add_path "$d" "${d##*/}"; done
  fi
}

scan_emulators() {
  local d label
  for d in "$HOME/Library/Android/sdk/system-images"/*/*/*; do
    [ -d "$d" ] || continue
    label="Android image ${d#"$HOME/Library/Android/sdk/system-images/"}"
    if [ "$(uname -m)" = arm64 ]; then
      case $d in */x86|*/x86_64) label="$label  ·  x86 image, can't run on Apple silicon" ;; esac
    fi
    add_path "$d" "$label"
  done
  for d in "$HOME/.android/avd"/*.avd; do
    [ -d "$d" ] && add_path "$d" "Android emulator ${d##*/}"
  done
  for d in /Library/Developer/CoreSimulator/Images/*.dmg /Library/Developer/CoreSimulator/Profiles/Runtimes/*.simruntime; do
    [ -e "$d" ] && add_path "$d" "Simulator runtime ${d##*/}"
  done
}

scan_ai_models() {
  add_path "$HOME/.ollama/models" "Ollama models  ·  ollama list / ollama rm <model>"
  add_path "$HOME/.lmstudio/models" "LM Studio models"
  add_path "$HOME/.cache/lm-studio/models" "LM Studio models"
}

scan_ios_backups() {
  local b="$HOME/Library/Application Support/MobileSync/Backup" d name date
  [ -d "$b" ] || return 0
  if ! ls "$b" >/dev/null 2>&1; then return 0; fi
  for d in "$b"/*; do
    [ -d "$d" ] || continue
    name=$(plutil -extract "Device Name" raw -o - "$d/Info.plist" 2>/dev/null)
    date=$(plutil -extract "Last Backup Date" raw -o - "$d/Info.plist" 2>/dev/null)
    add_path "$d" "${name:-Backup ${d##*/}}  ·  ${date%%T*}"
  done
}

scan_messages() { add_path "$HOME/Library/Messages/Attachments" "Messages attachments"; }

scan_vm_disks() {
  local d f
  add_path "$HOME/Library/Application Support/Kiri/vm/data.img" "Kiri VM disk"
  add_path "$HOME/.orbstack/data/data.img" "OrbStack disk"
  for d in "$HOME/.colima/_lima"/*/; do
    [ -f "$d/diffdisk" ] && add_path "$d/diffdisk" "Colima disk ($(basename "$d"))"
  done
  for d in "$HOME/.rd/lima"/*/ "$HOME/Library/Application Support/rancher-desktop/lima"/*/; do
    [ -f "$d/diffdisk" ] && add_path "$d/diffdisk" "Rancher Desktop disk"
  done
  for f in "$HOME/Parallels"/*.pvm "$HOME/Virtual Machines.localized"/*.vmwarevm "$HOME/Virtual Machines"/*.vmwarevm; do
    [ -e "$f" ] && add_path "$f" "${f##*/}"
  done
  return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Scan orchestration
# ─────────────────────────────────────────────────────────────────────────────
apply_ignore() {
  [ -f "$IGNORE_FILE" ] || return 0
  local pats=() l kb path label p keep
  while IFS= read -r l || [ -n "$l" ]; do
    l=$(printf '%s' "$l" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    # shellcheck disable=SC2088  # matching a literal ~ the user typed
    case $l in ""|\#*) continue ;; '~/'*) l="$HOME/${l#\~/}" ;; esac
    pats+=("$l")
  done <"$IGNORE_FILE"
  [ ${#pats[@]} -gt 0 ] || return 0
  while IFS=$'\t' read -r kb path label; do
    keep=1
    for p in "${pats[@]}"; do
      # shellcheck disable=SC2254
      case $path in $p|$p/*) keep=0; break ;; esac
    done
    [ "$keep" = 1 ] && printf '%s\t%s\t%s\n' "$kb" "$path" "$label"
  done <"$OUT" >"$OUT.tmp"
  mv "$OUT.tmp" "$OUT"
}

run_scan() {
  CUR_ID=$1
  OUT="$WORK/$1.items"
  : >"$OUT"
  rm -f "$WORK/$1.total" "$WORK/$1.note"
  "scan_$1"
  apply_ignore
  touch "$WORK/$1.done"
}

cat_total() {
  if [ -f "$WORK/$1.total" ]; then cat "$WORK/$1.total"; return; fi
  awk -F'\t' '{ s += $1 } END { printf "%d", s }' "$WORK/$1.items" 2>/dev/null || printf '0'
}
cat_count() { [ -f "$WORK/$1.items" ] && awk 'END { print NR }' "$WORK/$1.items" || printf '0'; }

SPIN=( '⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏' )
SPIN_I=0
spin_line() {  # spin_line "text"
  [ "$IS_TTY_OUT" = 1 ] && [ "$QUIET" != 1 ] || return 0
  SPIN_I=$(( (SPIN_I + 1) % 10 ))
  printf '\r\033[K  %s%s%s %s' "$CYN" "${SPIN[$SPIN_I]}" "$R" "$1"
}
spin_clear() { [ "$IS_TTY_OUT" = 1 ] && [ "$QUIET" != 1 ] && printf '\r\033[K'; return 0; }

scan_all() {  # scan_all id...
  local total=$# id done_n start=$SECONDS
  [ "$IS_TTY_OUT" = 1 ] && printf '\033[?25l'
  for id in "$@"; do
    while [ "$(jobs -rp | wc -l)" -ge "$MAX_JOBS" ]; do
      done_n=$(ls "$WORK"/*.done 2>/dev/null | wc -l | tr -d ' ')
      spin_line "Scanning your Mac… $done_n/$total"
      sleep 0.1
    done
    ( trap - EXIT INT TERM; run_scan "$id" ) &
  done
  while [ "$(jobs -rp | wc -l)" -gt 0 ]; do
    done_n=$(ls "$WORK"/*.done 2>/dev/null | wc -l | tr -d ' ')
    spin_line "Scanning your Mac… $done_n/$total  ${D}($((SECONDS - start))s)${R}"
    sleep 0.1
  done
  wait
  spin_clear
  [ "$IS_TTY_OUT" = 1 ] && printf '\033[?25h'
  return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Docker: offer to start it so it can be scanned
# ─────────────────────────────────────────────────────────────────────────────
docker_alive() { with_timeout 10 docker info >/dev/null 2>&1; }

docker_start_method() {
  local ctx desc name dir
  ctx=$(docker context show 2>/dev/null)
  case $ctx in colima*) command -v colima >/dev/null 2>&1 && { printf 'colima'; return; } ;; esac
  desc=$(docker context inspect --format '{{.Metadata.Description}}' 2>/dev/null)
  for name in "$desc" "${desc% Desktop}" "$ctx" Docker OrbStack "Rancher Desktop" "Podman Desktop"; do
    [ -n "$name" ] || continue
    for dir in /Applications "$HOME/Applications"; do
      [ -d "$dir/$name.app" ] && { printf 'app:%s' "$name"; return; }
    done
  done
  command -v colima >/dev/null 2>&1 && printf 'colima'
}

docker_preflight() {
  DOCKER_STATE=none
  command -v docker >/dev/null 2>&1 || return 0
  if docker_alive; then DOCKER_STATE=up; return 0; fi
  DOCKER_STATE=down
  local how want=0 label waited=0
  how=$(docker_start_method)
  [ -n "$how" ] || return 0
  label=${how#app:}; [ "$how" = colima ] && label="Colima"
  case $START_DOCKER in
    yes) want=1 ;;
    ask) if [ "$HAS_TTY" = 1 ] && [ "$YES" != 1 ]; then
           ask "  ${CYN}?${R} Docker isn't running. Start ${B}$label${R} so I can check images & build cache? [y/N]" n && want=1
         fi ;;
  esac
  [ "$want" = 1 ] || return 0
  if [ "$how" = colima ]; then
    ( trap - EXIT INT TERM; colima start >/dev/null 2>&1 ) &
  else
    open -ga "$label" 2>/dev/null || { warn "Couldn't open $label."; return 0; }
  fi
  while [ $waited -lt 120 ]; do
    spin_line "Waiting for $label to start… ${D}(${waited}s)${R}"
    if docker_alive; then DOCKER_STATE=up; DOCKER_STARTED=$how; break; fi
    sleep 2; waited=$((waited + 2))
  done
  spin_clear
  if [ "$DOCKER_STATE" = up ]; then say "  ${GRN}✓${R} $label is running"
  else warn "$label didn't start within 2 minutes. Skipping Docker."; fi
}

docker_restore() {
  [ -n "$DOCKER_STARTED" ] || return 0
  local label=${DOCKER_STARTED#app:}
  if ask "  ${CYN}?${R} I started $label for the scan. Quit it again? [Y/n]" y; then
    if [ "$DOCKER_STARTED" = colima ]; then colima stop >/dev/null 2>&1
    else osascript -e "quit app \"$label\"" >/dev/null 2>&1; fi
  fi
  DOCKER_STARTED=""
}

# ─────────────────────────────────────────────────────────────────────────────
#  Report
# ─────────────────────────────────────────────────────────────────────────────
level_badge() {  # <id>
  local lvl b
  lvl=$(level_of "$1")
  case $lvl in
    safe)   b="${GRN}● safe${R}" ;;
    review) b="${YLW}▲ review${R}" ;;
    *)      b="${D}info${R}" ;;
  esac
  has_flag "$1" sudo && b="$b ${D}· admin${R}"
  { has_flag "$1" trash || { [ "$USE_TRASH" = 1 ] && [ "$1" != trash ]; }; } && b="$b ${D}· to Trash${R}"
  printf '%s' "$b"
}

level_dot() {
  case $(level_of "$1") in
    safe)   printf '%s●%s' "$GRN" "$R" ;;
    review) printf '%s▲%s' "$YLW" "$R" ;;
    *)      printf '•' ;;
  esac
}

# printf pads by bytes; "≤" is 3 bytes but 1 column, so widen the field for it.
size_w() { if has_flag "$1" upto; then printf '12'; else printf '10'; fi; }

size_text() {  # <id> <kb> <count>
  if has_flag "$1" nosize; then printf '%s' "$3 snaps"
  elif has_flag "$1" upto; then printf '≤%s' "$(hsize "$2")"
  else hsize "$2"
  fi
}

print_items() {  # print_items <id> <limit> <indent>
  local id=$1 limit=$2 ind=${3:-6} kb path label n=0 cnt
  cnt=$(cat_count "$id")
  sort -t$'\t' -k1,1nr "$WORK/$id.items" 2>/dev/null | while IFS=$'\t' read -r kb path label; do
    n=$((n + 1))
    if [ "$limit" -gt 0 ] && [ $n -gt "$limit" ]; then
      printf '%*s%s… and %s more%s\n' "$ind" '' "$D" $((cnt - limit)) "$R"
      break
    fi
    [ -n "$label" ] || label=$(tilde "$path")
    if has_flag "$id" nosize; then
      printf '%*s%s\n' "$ind" '' "$label"
    else
      printf '%*s%9s  %s\n' "$ind" '' "$(hsize "$kb")" "$label"
    fi
  done
}

visible() {  # is a scanned category worth showing?
  [ -f "$WORK/$1.done" ] || return 1
  local t c
  t=$(cat_total "$1"); c=$(cat_count "$1")
  if has_flag "$1" nosize; then [ "$c" -gt 0 ]; return; fi
  [ "$t" -ge 1024 ]
}

render_report() {
  local g i id rows total cnt n=0 name
  ROW_IDS=(); SAFE_KB=0; REVIEW_KB=0
  for g in system dev docker projects; do
    rows=""
    for i in "${!CAT_IDS[@]}"; do
      [ "${CAT_GROUP[$i]}" = "$g" ] || continue
      id=${CAT_IDS[$i]}
      visible "$id" || continue
      rows="$rows$(cat_total "$id")${TAB}$i
"
    done
    [ -n "$rows" ] || continue
    printf '\n  %s%s%s\n' "$B$BLU" "$(group_title "$g")" "$R"
    while IFS=$'\t' read -r total i; do
      [ -n "$i" ] || continue
      id=${CAT_IDS[$i]}
      n=$((n + 1)); ROW_IDS+=("$id")
      cnt=$(cat_count "$id")
      name=${CAT_NAME[$i]}
      [ "$cnt" -gt 1 ] && ! has_flag "$id" nosize && name="$name ($cnt)"
      printf '  %s%3d%s  %-44.44s %*s   %s\n' "$B" "$n" "$R" "$name" "$(size_w "$id")" "$(size_text "$id" "$total" "$cnt")" "$(level_badge "$id")"
      if [ "${CAT_LEVEL[$i]}" = review ]; then
        wrap 7 "$D" "${CAT_DESC[$i]}"
        REVIEW_KB=$((REVIEW_KB + total))
      else
        SAFE_KB=$((SAFE_KB + total))
      fi
    done <<EOF
$(printf '%s' "$rows" | sort -t$'\t' -k1,1nr)
EOF
  done

  # Worth a look
  local shown=0
  for i in "${!CAT_IDS[@]}"; do
    [ "${CAT_GROUP[$i]}" = info ] || continue
    id=${CAT_IDS[$i]}
    visible "$id" || continue
    if [ $shown = 0 ]; then printf '\n  %s%s%s\n' "$B$MAG" "$(group_title info)" "$R"; shown=1; fi
    printf '  %s•%s %s%s%s  %s— %s%s\n' "$MAG" "$R" "$B" "${CAT_NAME[$i]}" "$R" "$D" "$(hsize "$(cat_total "$id")")" "$R"
    print_items "$id" 3 6
    wrap 6 "$D" "${CAT_DESC[$i]}"
  done

  # Notes
  local f first=1
  for f in "$WORK"/*.note; do
    [ -f "$f" ] || continue
    if [ $first = 1 ]; then printf '\n'; first=0; fi
    while IFS= read -r l; do printf '  %s!%s %s%s%s\n' "$YLW" "$R" "$D" "$l" "$R"; done <"$f"
  done

  printf '\n'
  hr
  if [ $n -eq 0 ]; then
    printf '  %s✓ Nothing worth cleaning right now. Your Mac is in good shape.%s\n' "$GRN" "$R"
  else
    printf '  %sSafe to clean:%s %s%s%s     %sNeeds your review:%s %s%s%s\n' \
      "$GRN" "$R" "$B" "$(hsize $SAFE_KB)" "$R" "$YLW" "$R" "$B" "$(hsize $REVIEW_KB)" "$R"
  fi
  hr
}

inspect_category() {  # <id> [limit]
  local id=$1 limit=${2:-0}
  find_cat "$id" || return 1
  local i=$CI cnt total
  cnt=$(cat_count "$id"); total=$(cat_total "$id")
  printf '\n  %s%s%s  %s(%s)%s  %s\n' "$B" "${CAT_NAME[$i]}" "$R" "$D" "$id" "$R" "$(level_badge "$id")"
  wrap 2 "" "${CAT_DESC[$i]}"
  printf '  %s%s%s\n\n' "$CYN" "$(action_text "$id")" "$R"
  if [ "$cnt" -eq 0 ]; then
    printf '  %sNothing found.%s\n' "$D" "$R"
  else
    print_items "$id" "$limit" 4
    has_flag "$id" nosize || printf '\n  %sTotal: %s%s in %s item(s)\n' "$B" "$(hsize "$total")" "$R" "$cnt"
  fi
  [ -f "$WORK/$id.note" ] && while IFS= read -r l; do printf '  %s!%s %s\n' "$YLW" "$R" "$l"; done <"$WORK/$id.note"
  return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Cleaning
# ─────────────────────────────────────────────────────────────────────────────
clean_homebrew()          { brew_run cleanup --prune=all -s >/dev/null 2>&1; }
clean_brew_autoremove()   { brew_run autoremove >/dev/null 2>&1; }
clean_pnpm()              { command -v pnpm >/dev/null 2>&1 && pnpm store prune >/dev/null 2>&1; }
clean_xcode_simulators()  { xcrun simctl delete unavailable >/dev/null 2>&1; }
clean_docker_cache()      { docker builder prune -af >/dev/null 2>&1; docker image prune -f >/dev/null 2>&1; }
clean_docker_containers() { docker container prune -f >/dev/null 2>&1; }
clean_docker_images()     { docker image prune -af >/dev/null 2>&1; }
clean_conda() {
  if command -v conda >/dev/null 2>&1; then conda clean --tarballs --yes >/dev/null 2>&1
  else clean_default conda; fi
}
clean_go() {
  if command -v go >/dev/null 2>&1; then go clean -cache -modcache >/dev/null 2>&1
  else clean_default go; fi
}
clean_tm_snapshots() {
  local d
  while IFS=$'\t' read -r _ d _ <&3; do
    case $d in [0-9]*-[0-9]*) sudo tmutil deletelocalsnapshots "$d" >/dev/null 2>&1 ;; esac
  done 3<"$WORK/tm_snapshots.items"
}

remove_path() {  # remove_path <path> <rm|trash> <sudo 0|1>
  local p=$1
  if [ "$2" = trash ]; then
    if [ -x /usr/bin/trash ]; then /usr/bin/trash "$p" >/dev/null 2>&1 && return 0; fi
    osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' \
      -e 'end run' "$p" >/dev/null 2>&1 && return 0
    local dest="$HOME/.Trash/${p##*/}"
    [ -e "$dest" ] && dest="$dest $(date +%H.%M.%S)"
    mv "$p" "$dest" 2>/dev/null
  elif [ "$3" = 1 ]; then
    sudo rm -rf -- "$p" 2>/dev/null
  else
    rm -rf -- "$p" 2>/dev/null || { chmod -R u+w -- "$p" 2>/dev/null; rm -rf -- "$p" 2>/dev/null; }
  fi
}

clean_default() {  # deletes every item path of a category, through the safety guard
  local id=$1 kb path label action=rm sudo=0 left
  has_flag "$id" sudo && sudo=1
  if has_flag "$id" trash || { [ "$USE_TRASH" = 1 ] && [ "$id" != trash ]; }; then action=trash; fi
  while IFS=$'\t' read -r kb path label <&3; do
    [ -n "$path" ] || continue
    if ! is_safe_path "$path"; then
      FAILED=$((FAILED + 1)); log_event "skipped (guard)${TAB}$path"; continue
    fi
    [ -e "$path" ] || [ -L "$path" ] || continue
    if [ "$DRY_RUN" = 1 ]; then
      printf '      %swould %s%s %9s  %s\n' "$D" "$( [ $action = trash ] && echo 'trash ' || echo 'delete')" "$R" "$(hsize "$kb")" "$(tilde "$path")"
      FREED=$((FREED + kb)); continue
    fi
    remove_path "$path" "$action" "$sudo"
    if [ -e "$path" ] || [ -L "$path" ]; then
      left=$(du -skx "$path" 2>/dev/null | awk '{print $1}')
      [ -n "$left" ] && [ "$left" -lt "$kb" ] && FREED=$((FREED + kb - left))
      FAILED=$((FAILED + 1)); log_event "partly removed${TAB}$path"
    else
      FREED=$((FREED + kb))
      [ $action = trash ] && MOVED=$((MOVED + kb))
      log_event "$( [ $action = trash ] && echo trashed || echo deleted)${TAB}${kb}KB${TAB}$path"
    fi
  done 3<"$WORK/$id.items"
}

clean_category() {  # <id>  → updates TOTAL_FREED / TOTAL_MOVED
  local id=$1 before after name
  find_cat "$id" || return
  name=${CAT_NAME[$CI]}
  FREED=0; FAILED=0; MOVED=0
  if is_custom "$id"; then
    before=$(cat_total "$id")
    if [ "$DRY_RUN" = 1 ]; then
      printf '  %s→%s %s  %s(%s)%s\n' "$CYN" "$R" "$name" "$D" "$(action_text "$id")" "$R"
      TOTAL_FREED=$((TOTAL_FREED + before)); return
    fi
    spin_line "$name…"
    "clean_$id"
    case $id in docker_*) rm -rf "$WORK/docker.lock" "$WORK/docker.ready" "$WORK/docker.df" ;; esac
    run_scan "$id"
    after=$(cat_total "$id")
    FREED=$((before > after ? before - after : 0))
    log_event "ran $id${TAB}${FREED}KB"
  else
    [ "$DRY_RUN" = 1 ] && printf '  %s→%s %s\n' "$CYN" "$R" "$name"
    [ "$DRY_RUN" = 1 ] || spin_line "$name…"
    clean_default "$id"
    [ "$DRY_RUN" = 1 ] && { TOTAL_FREED=$((TOTAL_FREED + FREED)); return; }
  fi
  spin_clear
  local what
  what="freed $(hsize $FREED)"
  [ "$MOVED" -gt 0 ] && what="moved $(hsize $MOVED) to Trash"
  has_flag "$id" nosize && what="done"
  if [ "$FAILED" -gt 0 ]; then
    printf '  %s!%s %-44.44s %s  %s(%s item(s) could not be removed)%s\n' "$YLW" "$R" "$name" "$what" "$D" "$FAILED" "$R"
  else
    printf '  %s✓%s %-44.44s %s\n' "$GRN" "$R" "$name" "$what"
  fi
  TOTAL_FREED=$((TOTAL_FREED + FREED - MOVED))
  TOTAL_MOVED=$((TOTAL_MOVED + MOVED))
}

ensure_sudo() {
  sudo -n true 2>/dev/null && return 0
  [ "$HAS_TTY" = 1 ] || return 1
  printf '\n  Some items need your admin password.\n'
  sudo -v </dev/tty || return 1
  ( trap - EXIT INT TERM; while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) >/dev/null 2>&1 &
  SUDO_KEEPALIVE=$!
  return 0
}

confirm_and_clean() {  # uses CHOSEN
  local id total=0 any_sudo=0 any_trash=0 t
  printf '\n  %sYou picked:%s\n' "$B" "$R"
  for id in "${CHOSEN[@]}"; do
    find_cat "$id"
    t=$(cat_total "$id"); total=$((total + t))
    printf '    %s  %-44.44s %*s\n' "$(level_dot "$id")" "${CAT_NAME[$CI]}" "$(size_w "$id")" "$(size_text "$id" "$t" "$(cat_count "$id")")"
    if [ "${CAT_LEVEL[$CI]}" = review ]; then
      is_custom "$id" || print_items "$id" 4 10
    fi
    has_flag "$id" sudo && any_sudo=1
    { has_flag "$id" trash || [ "$USE_TRASH" = 1 ]; } && any_trash=1
  done
  printf '\n  Total: %s%s%s\n' "$B" "$(hsize $total)" "$R"
  [ "$DRY_RUN" = 1 ] && printf '  %sDry run: nothing will be deleted.%s\n' "$CYN" "$R"
  [ $any_trash = 1 ] && printf '  %sItems marked "to Trash" go to the Trash; everything else is deleted permanently.%s\n' "$D" "$R"
  printf '  %sTip: quit the apps you are cleaning (browsers, Xcode, Slack…) for the best result.%s\n' "$D" "$R"

  if [ "$DRY_RUN" != 1 ] && [ "$YES" != 1 ]; then
    if [ "$HAS_TTY" != 1 ]; then die "No terminal to confirm. Re-run with --yes to clean without asking."; fi
    printf '\n'
    ask "  ${B}Clean these now?${R} [y/N]" n || { say "  Nothing was deleted."; return 1; }
  fi

  if [ $any_sudo = 1 ] && [ "$DRY_RUN" != 1 ]; then
    if [ "$NO_SUDO" = 1 ] || ! ensure_sudo; then
      warn "No admin rights, so I'm skipping the items that need them."
      local keep=()
      for id in "${CHOSEN[@]}"; do has_flag "$id" sudo || keep+=("$id"); done
      CHOSEN=("${keep[@]}")
    fi
  fi

  local free_before start=$SECONDS
  free_before=$(disk_free_kb)
  TOTAL_FREED=0; TOTAL_MOVED=0
  printf '\n'
  # clean in registry order (e.g. containers before images)
  local i
  for i in "${!CAT_IDS[@]}"; do
    for id in "${CHOSEN[@]}"; do
      [ "$id" = "${CAT_IDS[$i]}" ] && clean_category "$id"
    done
  done

  printf '\n'
  hr
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %sDry run complete.%s Would free about %s%s%s. Nothing was deleted.\n' "$B" "$R" "$B" "$(hsize $TOTAL_FREED)" "$R"
  else
    local free_after
    free_after=$(disk_free_kb)
    printf '  %s✓ Done in %ss.%s Freed %s%s%s' "$GRN$B" $((SECONDS - start)) "$R" "$B" "$(hsize $TOTAL_FREED)" "$R"
    [ "$TOTAL_MOVED" -gt 0 ] && printf ', moved %s%s%s to the Trash' "$B" "$(hsize $TOTAL_MOVED)" "$R"
    printf '.\n'
    if [ -n "$free_before" ] && [ -n "$free_after" ]; then
      if [ $((free_after - free_before)) -ge $((TOTAL_FREED / 2)) ]; then
        printf '  Free space: %s → %s%s%s\n' "$(hsize "$free_before")" "$B" "$(hsize "$free_after")" "$R"
      else
        # APFS often reports freed space late (local snapshots, purgeable space, cloned files),
        # so "57 GB → 57 GB" would look wrong. Say what's going on instead.
        printf '  Free space now: %s%s%s  %s(macOS can take a while to show space freed by deletes)%s\n' \
          "$B" "$(hsize "$free_after")" "$R" "$D" "$R"
        if case $(tmutil listlocalsnapshots / 2>/dev/null) in *TimeMachine*) true ;; *) false ;; esac; then
          printf '  %sLocal Time Machine snapshots are holding some of it; macOS releases them automatically.%s\n' "$D" "$R"
        fi
      fi
    fi
    [ "$TOTAL_MOVED" -gt 0 ] && printf '  %sEmpty the Trash when you are sure, to get that space back too.%s\n' "$D" "$R"
    printf '  %sLog: %s%s\n' "$D" "$(tilde "$LOG_FILE")" "$R"
  fi
  hr
  return 0
}

# ─────────────────────────────────────────────────────────────────────────────
#  Selecting categories
# ─────────────────────────────────────────────────────────────────────────────
select_ids() {  # select_ids scan|clean → ids, one per line
  local mode=$1 i id lvl
  for i in "${!CAT_IDS[@]}"; do
    id=${CAT_IDS[$i]}; lvl=${CAT_LEVEL[$i]}
    [ "$NO_SUDO" = 1 ] && has_flag "$id" sudo && continue
    [ -n "$EXCLUDE" ] && in_list "$id" "$EXCLUDE" && continue
    [ -n "$ONLY" ] && ! in_list "$id" "$ONLY" && continue
    if [ "$mode" = clean ]; then
      [ "$lvl" = info ] && continue
      [ "$PICK" = safe ] && [ "$lvl" != safe ] && ! in_list "$id" "$ONLY" && continue
    fi
    printf '%s\n' "$id"
  done
}

validate_ids() {
  local csv=$1 id
  local IFS=,
  for id in $csv; do
    [ -z "$id" ] && continue
    find_cat "$id" || die "Unknown category '$id'. Run 'clean-your-mac list' to see them all."
  done
}

ids_needing_docker() {
  local id
  for id in "$@"; do case $id in docker_*) return 0 ;; esac; done
  return 1
}

# ─────────────────────────────────────────────────────────────────────────────
#  Commands
# ─────────────────────────────────────────────────────────────────────────────
cmd_interactive() {
  banner
  local ids=() id
  while IFS= read -r id; do ids+=("$id"); done < <(select_ids scan)
  ids_needing_docker "${ids[@]}" && docker_preflight
  scan_all "${ids[@]}"
  render_report
  if [ ${#ROW_IDS[@]} -eq 0 ]; then docker_restore; return 0; fi

  local input re_i='^[[:space:]]*[iI][[:space:]]*([0-9]+)[[:space:]]*$' tok a b k sel ok
  while :; do
    printf '\n  %sWhat should I clean?%s\n' "$B" "$R"
    printf '  %ss%s all safe (%s)   %sa%s everything above   %s1 3 5-7%s pick   %si 4%s details   %sq%s quit\n' \
      "$GRN$B" "$R" "$(hsize $SAFE_KB)" "$B" "$R" "$B" "$R" "$B" "$R" "$B" "$R"
    printf '  %s›%s ' "$CYN" "$R" >/dev/tty
    IFS= read -r input </dev/tty || { input=q; }
    if [[ $input =~ $re_i ]]; then
      k=${BASH_REMATCH[1]}
      if [ "$k" -ge 1 ] && [ "$k" -le ${#ROW_IDS[@]} ]; then inspect_category "${ROW_IDS[$((k - 1))]}" 25
      else warn "There's no row $k."; fi
      continue
    fi
    sel=","; ok=1
    for tok in $(printf '%s' "$input" | tr ',' ' '); do
      case $tok in
        q|Q|quit|exit) docker_restore; say "  Nothing was deleted. Bye!"; return 0 ;;
        s|S) for k in "${!ROW_IDS[@]}"; do [ "$(level_of "${ROW_IDS[$k]}")" = safe ] && sel="$sel${ROW_IDS[$k]},"; done ;;
        a|A) for k in "${!ROW_IDS[@]}"; do sel="$sel${ROW_IDS[$k]},"; done ;;
        *-*) a=${tok%-*}; b=${tok#*-}
             case "$a$b" in ''|*[!0-9]*) ok=0; break ;; esac
             [ "$a" -ge 1 ] && [ "$b" -le ${#ROW_IDS[@]} ] && [ "$a" -le "$b" ] || { ok=0; break; }
             for ((k = a; k <= b; k++)); do sel="$sel${ROW_IDS[$((k - 1))]},"; done ;;
        *[!0-9]*|'') ok=0; break ;;
        *) [ "$tok" -ge 1 ] && [ "$tok" -le ${#ROW_IDS[@]} ] || { ok=0; break; }
           sel="$sel${ROW_IDS[$((tok - 1))]}," ;;
      esac
    done
    if [ $ok = 0 ]; then warn "I didn't understand '$input'. Try e.g.  s   or   1 3 5-7"; continue; fi
    CHOSEN=()
    for id in "${CAT_IDS[@]}"; do case $sel in *",$id,"*) CHOSEN+=("$id") ;; esac; done
    if [ ${#CHOSEN[@]} -eq 0 ]; then warn "Nothing selected."; continue; fi
    if confirm_and_clean; then break; fi
  done
  docker_restore
}

cmd_scan() {
  banner
  local ids=() id
  while IFS= read -r id; do ids+=("$id"); done < <(select_ids scan)
  ids_needing_docker "${ids[@]}" && docker_preflight
  scan_all "${ids[@]}"
  render_report
  if [ ${#ROW_IDS[@]} -gt 0 ]; then
    printf '\n  Run %sclean-your-mac%s to pick what to clean, %sclean-your-mac inspect <id>%s for details,\n' "$B" "$R" "$B" "$R"
    printf '  or %sclean-your-mac clean --safe%s to clean everything marked safe.\n' "$B" "$R"
    printf '  %sRow ids: %s%s\n' "$D" "$(printf '%s ' "${ROW_IDS[@]}")" "$R"
  fi
  docker_restore
}

cmd_clean() {
  [ -n "$PICK" ] || [ -n "$ONLY" ] || die "Tell me what to clean: --safe, --all, or --only <ids>. See 'clean-your-mac help'."
  banner
  local ids=() id
  while IFS= read -r id; do ids+=("$id"); done < <(select_ids clean)
  [ ${#ids[@]} -gt 0 ] || die "No categories match."
  ids_needing_docker "${ids[@]}" && docker_preflight
  scan_all "${ids[@]}"
  CHOSEN=()
  for id in "${ids[@]}"; do visible "$id" && CHOSEN+=("$id"); done
  if [ ${#CHOSEN[@]} -eq 0 ]; then
    say "  ${GRN}✓${R} Nothing to clean."
    docker_restore; return 0
  fi
  confirm_and_clean
  docker_restore
}

cmd_inspect() {
  [ -n "$POS_ARG" ] || die "Usage: clean-your-mac inspect <id>   (see 'clean-your-mac list')"
  local id
  id=$(norm_ids "$POS_ARG")
  find_cat "$id" || die "Unknown category '$POS_ARG'. Run 'clean-your-mac list'."
  case $id in docker_*) docker_preflight ;; esac
  scan_all "$id"
  inspect_category "$id" 0
  printf '\n'
  docker_restore
}

cmd_list() {
  local i g
  for g in system dev docker projects info; do
    printf '\n  %s%s%s\n' "$B$BLU" "$(group_title "$g")" "$R"
    for i in "${!CAT_IDS[@]}"; do
      [ "${CAT_GROUP[$i]}" = "$g" ] || continue
      printf '  %-22s %-38.38s %s\n' "${CAT_IDS[$i]}" "${CAT_NAME[$i]}" "$(level_badge "${CAT_IDS[$i]}")"
    done
  done
  printf '\n'
}

self_path() {
  local p=$0
  case $p in /*) ;; */*) p="$PWD/$p" ;; *) p=$(command -v "$p" 2>/dev/null) ;; esac
  case $p in ""|/dev/fd/*|/proc/*|*/bash|*/sh) return 1 ;; esac
  [ -f "$p" ] && printf '%s' "$p"
}

cmd_schedule() {
  local plist="$HOME/Library/LaunchAgents/$LAUNCHD_LABEL.plist" uid self when interval
  uid=$(id -u)
  case $POS_ARG in
    off|remove|disable)
      launchctl bootout "gui/$uid/$LAUNCHD_LABEL" >/dev/null 2>&1 || launchctl unload "$plist" >/dev/null 2>&1
      rm -f "$plist"
      say "  ${GRN}✓${R} Automatic cleaning is off."; return 0 ;;
    status|"")
      if [ -f "$plist" ]; then
        say "  Automatic cleaning is ${GRN}on${R}: $(sed -n 's/.*<!-- when: \(.*\) -->.*/\1/p' "$plist")"
        say "  ${D}Log: $(tilde "$STATE_DIR/schedule.log")${R}"
      else
        say "  Automatic cleaning is off. Turn it on with: clean-your-mac schedule weekly"
      fi
      return 0 ;;
    daily)   when="every day at 12:00";    interval="<key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer>" ;;
    weekly)  when="every Monday at 12:00"; interval="<key>Weekday</key><integer>1</integer><key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer>" ;;
    monthly) when="on the 1st of every month at 12:00"; interval="<key>Day</key><integer>1</integer><key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer>" ;;
    *) die "Usage: clean-your-mac schedule daily|weekly|monthly|off|status" ;;
  esac
  self=$(self_path) || die "Install clean-your-mac first (see the README), then run schedule again."
  case $self in "${TMPDIR:-/tmp}"*|/tmp/*|/private/tmp/*|/private/var/folders/*) die "Install clean-your-mac to a permanent location first." ;; esac
  mkdir -p "$HOME/Library/LaunchAgents" "$STATE_DIR"
  local xself
  xself=$(printf '%s' "$self" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
  cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- when: $when -->
<plist version="1.0">
<dict>
  <key>Label</key><string>$LAUNCHD_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$xself</string>
    <string>clean</string>
    <string>--safe</string>
    <string>--yes</string>
    <string>--no-sudo</string>
    <string>--no-color</string>
    <string>--exclude</string>
    <string>user_caches,app_caches,browser_caches</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>$interval</dict>
  <key>StandardOutPath</key><string>$STATE_DIR/schedule.log</string>
  <key>StandardErrorPath</key><string>$STATE_DIR/schedule.log</string>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
</dict>
</plist>
EOF
  launchctl bootout "gui/$uid/$LAUNCHD_LABEL" >/dev/null 2>&1
  launchctl bootstrap "gui/$uid" "$plist" 2>/dev/null || launchctl load -w "$plist" 2>/dev/null
  say "  ${GRN}✓${R} I'll clean the ${GRN}safe${R} developer caches and logs $when."
  say "  ${D}App and browser caches are skipped so running apps aren't disturbed. Nothing marked 'review' is touched.${R}"
  say "  ${D}Turn it off with: clean-your-mac schedule off${R}"
}

cmd_update() {
  local self tmp newv
  self=$(self_path) || die "Couldn't find the installed script. Re-run the installer from the README."
  tmp=$(mktemp "${TMPDIR:-/tmp}/clean-your-mac.XXXXXX") || die "Couldn't create a temp file."
  say "  Checking for updates…"
  if ! curl -fsSL "$RAW_URL" -o "$tmp"; then rm -f "$tmp"; die "Download failed."; fi
  local first=""
  IFS= read -r first <"$tmp"
  if [ "$first" != "#!/usr/bin/env bash" ] || ! grep -q '^VERSION=' "$tmp"; then
    rm -f "$tmp"; die "The download doesn't look like clean-your-mac. Not updating."
  fi
  newv=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$tmp" | head -1)
  if [ "$newv" = "$VERSION" ]; then rm -f "$tmp"; say "  ${GRN}✓${R} You already have the latest version ($VERSION)."; return 0; fi
  # Replace the real file, not a symlink pointing at it.
  local link
  while [ -L "$self" ]; do
    link=$(readlink "$self")
    case $link in /*) self=$link ;; *) self="$(dirname "$self")/$link" ;; esac
  done
  # Write the new version next to the old one and rename it into place. bash
  # reads a running script as it goes, so overwriting it in place would make
  # this process read the new file from the middle.
  local dir new
  dir=$(dirname "$self"); new="$dir/.clean-your-mac.new.$$"
  if [ -w "$dir" ]; then
    cp "$tmp" "$new" && chmod 755 "$new" && mv -f "$new" "$self" || { rm -f "$tmp" "$new"; die "Couldn't write $self."; }
  else
    sudo sh -c 'cp "$1" "$2" && chmod 755 "$2" && mv -f "$2" "$3"' _ "$tmp" "$new" "$self" \
      || { rm -f "$tmp"; sudo rm -f "$new"; die "Couldn't write $self."; }
  fi
  rm -f "$tmp"
  say "  ${GRN}✓${R} Updated $VERSION → $newv"
}

usage() {
  cat <<EOF

  ${B}clean-your-mac${R} $VERSION — see what's eating your disk, then clean it safely.

  ${B}USAGE${R}
    clean-your-mac                 Scan, show what can go, and let you pick (interactive)
    clean-your-mac scan            Only show the report; delete nothing
    clean-your-mac clean --safe    Clean everything marked safe
    clean-your-mac clean --only xcode_derived,npm
    clean-your-mac inspect <id>    List every file/folder in one category
    clean-your-mac list            Show all categories and their ids
    clean-your-mac schedule weekly Clean safe developer caches automatically (daily|weekly|monthly|off|status)
    clean-your-mac update          Update to the latest version

  ${B}OPTIONS${R}
    -s, --safe           Pick every category marked safe
    -a, --all            Pick everything (safe + review); never includes "worth a look"
        --only <ids>     Only these categories (comma-separated)
        --exclude <ids>  Skip these categories
    -n, --dry-run        Show exactly what would be deleted, delete nothing
    -y, --yes            Don't ask for confirmation
        --trash          Move items to the Trash instead of deleting them
        --days <n>       A project counts as idle after <n> days (default: $DAYS)
        --roots <paths>  Where to look for projects, comma-separated (default: ~)
        --start-docker   Start Docker if it isn't running, without asking
        --no-docker      Never start Docker
        --no-sudo        Skip everything that needs an admin password
        --no-color       Plain output
    -q, --quiet          Less output
    -h, --help           This help
    -v, --version        Print the version

  ${B}SAFETY${R}
    ${GRN}● safe${R}    Rebuilds by itself (caches, logs, build output). No data loss.
    ${YLW}▲ review${R}  Fine to delete, but costs a re-download or is yours to judge.
    ${D}info${R}      Shown for your information only. Never deleted.

    Paths in $(tilde "$IGNORE_FILE") (one per line) are never touched.
    Everything that gets deleted is logged to $(tilde "$LOG_FILE").

EOF
}

load_config() {
  local f="$CONFIG_DIR/config" k v
  [ -f "$f" ] || return 0
  while IFS='=' read -r k v || [ -n "$k" ]; do
    k=$(printf '%s' "$k" | tr -d ' ')
    v=$(printf '%s' "$v" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"\(.*\)"$/\1/')
    case $k in
      DAYS)           DAYS=$v ;;
      DOWNLOADS_DAYS) DOWNLOADS_DAYS=$v ;;
      ROOTS)          ROOTS=$v ;;
      EXCLUDE)        EXCLUDE=$v ;;
      START_DOCKER)   START_DOCKER=$v ;;
    esac
  done <"$f"
}

parse_args() {
  while [ $# -gt 0 ]; do
    case $1 in
      scan|clean|inspect|list|schedule|update|help|version)
        if [ -z "$CMD" ]; then CMD=$1
        elif [ -z "$POS_ARG" ]; then POS_ARG=$1
        else die "Unexpected argument: $1"; fi ;;
      -s|--safe)      PICK=safe ;;
      -a|--all)       PICK=all ;;
      --only)         ONLY=$2; shift ;;
      --only=*)       ONLY=${1#*=} ;;
      --exclude)      EXCLUDE="$EXCLUDE,$2"; shift ;;
      --exclude=*)    EXCLUDE="$EXCLUDE,${1#*=}" ;;
      -n|--dry-run)   DRY_RUN=1 ;;
      -y|--yes)       YES=1 ;;
      --trash)        USE_TRASH=1 ;;
      --days)         DAYS=$2; shift ;;
      --days=*)       DAYS=${1#*=} ;;
      --roots|--root) ROOTS=$2; shift ;;
      --roots=*|--root=*) ROOTS=${1#*=} ;;
      --start-docker) START_DOCKER=yes ;;
      --no-docker)    START_DOCKER=no ;;
      --no-sudo)      NO_SUDO=1 ;;
      --no-color)     NO_COLOR_FLAG=1 ;;
      -q|--quiet)     QUIET=1 ;;
      -h|--help)      CMD=help ;;
      -v|-V|--version) CMD=version ;;
      -*)             die "Unknown option: $1  (see 'clean-your-mac help')" ;;
      *)              if [ -z "$POS_ARG" ] && { [ "$CMD" = inspect ] || [ "$CMD" = schedule ]; }; then POS_ARG=$1
                      else die "Unexpected argument: $1  (see 'clean-your-mac help')"; fi ;;
    esac
    shift
  done
}

on_exit() {
  local rc=$?
  [ -n "$SUDO_KEEPALIVE" ] && kill "$SUDO_KEEPALIVE" 2>/dev/null
  jobs -p | xargs kill 2>/dev/null
  case $WORK in "${TMPDIR:-/tmp}"*|/tmp/*|/private/*) [ -d "$WORK" ] && rm -rf "$WORK" ;; esac
  [ "${IS_TTY_OUT:-0}" = 1 ] && printf '\033[?25h'
  exit $rc
}

main() {
  load_config
  parse_args "$@"
  setup_colors

  [ "$(uname -s)" = Darwin ] || die "clean-your-mac only runs on macOS."
  if [ "$(id -u)" -eq 0 ]; then
    die "Please don't run this with sudo. It asks for your password only when an item needs it."
  fi

  if { : </dev/tty; } 2>/dev/null; then HAS_TTY=1; fi
  [ -z "$CMD" ] && { [ "$HAS_TTY" = 1 ] && CMD=interactive || CMD=scan; }

  case $DAYS in ''|*[!0-9]*) die "--days needs a whole number." ;; esac
  case $DOWNLOADS_DAYS in ''|*[!0-9]*) DOWNLOADS_DAYS=90 ;; esac
  ONLY=$(norm_ids "$ONLY"); EXCLUDE=$(norm_ids "$EXCLUDE")

  register_categories
  validate_ids "$ONLY"; validate_ids "$EXCLUDE"

  local r
  while IFS= read -r r; do
    r=$(printf '%s' "$r" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    # shellcheck disable=SC2088  # matching a literal ~ the user typed
    case $r in '~') r=$HOME ;; '~/'*) r="$HOME/${r#\~/}" ;; esac
    [ "$r" != / ] && r=${r%/}
    [ -n "$r" ] || continue
    ROOT_LIST+=("$r")
    # Project roots outside your home folder are allowed for deletion too (never system folders).
    case $r in
      "$HOME"|"$HOME"/*) ;;
      /|/System*|/Library*|/Applications*|/usr*|/bin*|/sbin*|/private*|/Users|/Volumes|/opt|/etc*|/var*) ;;
      *) EXTRA_ALLOWED+=("$r") ;;
    esac
  done <<EOF
$(printf '%s' "${ROOTS:-$HOME}" | tr ',' '\n')
EOF

  RUN_TS=$(date '+%Y-%m-%d %H:%M:%S')
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/clean-your-mac.XXXXXX") || die "Couldn't create a temp folder."
  trap on_exit EXIT
  trap 'printf "\n"; exit 130' INT TERM

  case $CMD in
    interactive) cmd_interactive ;;
    scan)        cmd_scan ;;
    clean)       cmd_clean ;;
    inspect)     cmd_inspect ;;
    list)        cmd_list ;;
    schedule)    cmd_schedule ;;
    update)      cmd_update ;;
    help)        usage ;;
    version)     printf 'clean-your-mac %s\n' "$VERSION" ;;
  esac
}

# Tests source this file with CLEAN_YOUR_MAC_SOURCE_ONLY=1 to reach the functions.
[ "${CLEAN_YOUR_MAC_SOURCE_ONLY:-}" = 1 ] || main "$@"
