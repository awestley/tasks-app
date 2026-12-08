#!/usr/bin/env bash
# Remove old Tasks builds on this Mac, keeping only the newest one, so that Spotlight and
# Launchpad show a single Tasks app: ~/Applications/Tasks.app.
#
# Removes:
#   - Xcode archives of Tasks older than the newest build number of each app
#   - build output in other worktrees (apple/DerivedData*, apple/build*, web/dist, test results)
#   - Xcode's own DerivedData folders for Tasks (~/Library/Developer/Xcode/DerivedData/Tasks-*)
#   - build folders under names used before December 8, 2026, which Spotlight indexed
#   Build folders changed in the last 30 minutes, or used by a running program, stay.
#   - every other copy of the Tasks apps that Spotlight or LaunchServices knows about,
#     and the LaunchServices records of copies that no longer exist
#   - build logs from scripts/start.sh older than a day
#
# Keeps ~/Applications/Tasks.app, apps installed in simulators, the newest archives, the
# checkout this runs from, the main checkout's web/dist (the running backend serves it), and
# any worktree marked with
#   touch "$(git rev-parse --git-dir)/keep-builds"
# run inside that worktree. The mark goes away with the worktree.
#
# The Tasks-iOS and Tasks-macOS targets run this after every build with --after-build, and
# scripts/start.sh runs it after building. Nothing runs when the CI variable is set.
#
# Usage: scripts/clean-builds.sh [--dry-run] [--keep WORKTREE]... [--after-build BUILD_DIR]
#   --dry-run              List what would be removed without removing it.
#   --keep WORKTREE        Also keep this worktree's builds (its folder name under .claude/worktrees).
#   --after-build BUILD_DIR  Keep BUILD_DIR, and clean in the background once no Xcode build of
#                          Tasks is running. Output goes to ~/Library/Logs/tasks-clean-builds.log.
set -euo pipefail

dry_run=false
keep_names=" "
keep_path=""
args=("$@")
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true ;;
    --keep) keep_names="$keep_names${2:?--keep needs a worktree name} "; shift ;;
    --after-build) keep_path="${2:?--after-build needs a build folder}"; shift ;;
    -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

[ -z "${CI:-}" ] || exit 0
if [ -n "$keep_path" ]; then
  if [ -z "${TASKS_CLEAN_BUILDS_CHILD:-}" ]; then
    # Return to Xcode at once and do the work after the build ends.
    log="$HOME/Library/Logs/tasks-clean-builds.log"
    TASKS_CLEAN_BUILDS_CHILD=1 nohup "$0" "${args[@]}" >"$log" 2>&1 </dev/null &
    echo "Removing older Tasks builds in the background. Log: $log"
    exit 0
  fi
fi

here="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
main="$(git -C "$here" worktree list --porcelain | sed -n '1s/^worktree //p')"
xcode="$HOME/Library/Developer/Xcode"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null || true; }
building() { pgrep -f '^[^ ]*xcodebuild .*Tasks' >/dev/null; }

if [ -n "$keep_path" ]; then
  for _ in $(seq 240); do building || break; sleep 5; done
fi
if building; then
  echo "An Xcode build of Tasks is running. Run this again when it has finished." >&2
  exit 1
fi

# One cleanup at a time.
lock="$HOME/Library/Caches/tasks-clean-builds.lock"
for _ in $(seq 120); do
  mkdir "$lock" 2>/dev/null && break
  if [ -z "$(find "$lock" -maxdepth 0 -mmin -30 2>/dev/null)" ]; then rm -rf "$lock"; continue; fi
  sleep 5
done
[ -d "$lock" ] || { echo "Another cleanup is still running." >&2; exit 1; }
trap 'rmdir "$lock" 2>/dev/null || true' EXIT

freed_kb=0
remove() {
  local path="$1" kb
  [ -e "$path" ] || return 0
  if in_use "$path"; then
    echo "Keeping $path, which a running program uses"
    return 0
  fi
  kb="$(du -sk "$path" 2>/dev/null | cut -f1)"
  freed_kb=$((freed_kb + ${kb:-0}))
  if $dry_run; then
    echo "Would remove $path ($((${kb:-0} / 1024)) MB)"
  else
    echo "Removing $path ($((${kb:-0} / 1024)) MB)"
    case "$path" in *.app) "$lsregister" -u "$path" 2>/dev/null || true ;; esac
    rm -rf "$path" || echo "Could not remove all of $path" >&2
  fi
}
in_use() { ps -axo command= | awk -v p="$1/" 'index($0, p) == 1 { found = 1 } END { exit !found }'; }
recent() { [ -n "$(find "$1" -maxdepth 4 -mmin -30 -print -quit 2>/dev/null)" ]; }
app_kind() { # bundle id -> ios or macos, for Tasks apps only
  case "$1" in
    com.westley.tasks.ios|com.example.tasks.ios|io.github.awestley.tasks.ios) echo ios ;;
    com.westley.tasks.macos|com.example.tasks.macos|io.github.awestley.tasks.macos) echo macos ;;
  esac
}

# Archives: keep every archive with the newest build number of each app.
archives="$(find "$xcode/Archives" -mindepth 2 -maxdepth 2 -name '*.xcarchive' 2>/dev/null || true)"
newest="" # lines of "kind build"
while IFS= read -r a; do
  [ -n "$a" ] || continue
  kind="$(app_kind "$(plist ApplicationProperties:CFBundleIdentifier "$a/Info.plist")")"
  build="$(plist ApplicationProperties:CFBundleVersion "$a/Info.plist")"
  [ -n "$kind" ] || continue
  best="$(printf '%s\n' "$newest" | awk -v k="$kind" '$1 == k { print $2 }')"
  if [ -z "$best" ] || [ "$build" -gt "$best" ] 2>/dev/null; then
    newest="$(printf '%s\n' "$newest" | awk -v k="$kind" '$1 != k')
$kind $build"
  fi
done <<<"$archives"
while IFS= read -r a; do
  [ -n "$a" ] || continue
  kind="$(app_kind "$(plist ApplicationProperties:CFBundleIdentifier "$a/Info.plist")")"
  build="$(plist ApplicationProperties:CFBundleVersion "$a/Info.plist")"
  [ -n "$kind" ] || continue
  best="$(printf '%s\n' "$newest" | awk -v k="$kind" '$1 == k { print $2 }')"
  [ "$build" = "$best" ] || remove "$a"
done <<<"$archives"
$dry_run || find "$xcode/Archives" -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null || true

# Folders whose builds stay.
kept="$here"
other_worktrees=""
while IFS= read -r wt; do
  [ -n "$wt" ] && [ "$wt" != "$here" ] || continue
  if [ "$wt" != "$main" ] && { [ -e "$(git -C "$wt" rev-parse --git-dir 2>/dev/null)/keep-builds" ] \
    || case "$keep_names" in *" $(basename "$wt") "*) true ;; *) false ;; esac; }; then
    echo "Keeping builds in $wt"
    kept="$kept
$wt"
  else
    other_worktrees="$other_worktrees
$wt"
  fi
done <<<"$(git -C "$here" worktree list --porcelain | sed -n 's/^worktree //p')"
[ -z "$keep_path" ] || kept="$kept
$keep_path"
is_kept() { # path: inside a kept folder, or a folder that holds the build being kept
  local k
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    case "$1/" in "$k"/*) return 0 ;; esac
    case "$k/" in "$1"/*) return 0 ;; esac
  done <<<"$kept"
  return 1
}

# Build folders under names Spotlight indexes, in every checkout including this one.
holds_build() { [ -n "$keep_path" ] && case "$keep_path/" in "$1"/*) true ;; *) false ;; esac; }
while IFS= read -r wt; do
  [ -n "$wt" ] || continue
  for p in apple/DerivedData apple/DerivedData-iOS apple/DerivedData-macOS; do
    [ -e "$wt/$p" ] && ! holds_build "$wt/$p" || continue
    if recent "$wt/$p"; then
      echo "Keeping $wt/$p, built in the last 30 minutes"
      kept="$kept
$wt/$p"
    else
      remove "$wt/$p"
    fi
  done
done <<<"$here$other_worktrees"

# Build output in other worktrees. The main checkout keeps web/dist, which the backend serves.
while IFS= read -r wt; do
  [ -n "$wt" ] || continue
  for p in apple/DerivedData.noindex apple/DerivedData-iOS.noindex apple/build apple/build.noindex \
    web/dist web/test-results web/playwright-report web/tsconfig.tsbuildinfo; do
    [ -e "$wt/$p" ] || continue
    [ "$wt" = "$main" ] && [ "$p" = web/dist ] && continue
    if recent "$wt/$p"; then
      echo "Keeping $wt/$p, built in the last 30 minutes"
      kept="$kept
$wt/$p"
    else
      remove "$wt/$p"
    fi
  done
done <<<"$other_worktrees"

# Xcode's own DerivedData, except the folder of the build that just finished.
for dd in "$xcode"/DerivedData/Tasks-*; do
  [ -e "$dd" ] || continue
  is_kept "$dd" && continue
  if recent "$dd"; then
    echo "Keeping $dd, built in the last 30 minutes"
    kept="$kept
$dd"
  else
    remove "$dd"
  fi
done

# Every other copy of the Tasks apps, found through LaunchServices and Spotlight.
apps="$("$lsregister" -dump 2>/dev/null | awk '
  /^path:/ { sub(/^path: */, ""); sub(/ \(0x[0-9a-f]+\)$/, ""); p = $0 }
  /^identifier:/ { if ($2 ~ /^(com\.westley|com\.example|io\.github\.awestley)\.tasks\.(ios|macos)$/ && p ~ /\.app$/) print p }')
$(mdfind "kMDItemCFBundleIdentifier == 'com.westley.tasks.*' || kMDItemCFBundleIdentifier == 'com.example.tasks.*' \
  || kMDItemCFBundleIdentifier == 'io.github.awestley.tasks.*'" 2>/dev/null | grep '\.app$' || true)"
while IFS= read -r app; do
  case "$app" in
    "" | "$HOME/Applications/Tasks.app" | */CoreSimulator/* | "$HOME/.Trash/"*) continue ;;
    "$xcode/Archives/"*) [ -e "$app" ] && continue ;;
    */*.app/*) continue ;; # a bundle inside another app, such as a test runner's host
  esac
  if [ ! -e "$app" ]; then
    if $dry_run; then echo "Would forget the missing app $app"; else
      echo "Forgetting the missing app $app"
      "$lsregister" -u "$app" 2>/dev/null || true
    fi
  elif is_kept "$app"; then
    continue
  elif pgrep -f "$app/Contents/MacOS/" >/dev/null; then
    echo "Keeping $app, which is running"
  else
    remove "$app"
  fi
done <<<"$(printf '%s\n' "$apps" | sort -u)"

# Logs that scripts/start.sh keeps after a failed build.
while IFS= read -r log; do
  [ -n "$log" ] && remove "$log"
done <<<"$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tasks-*' -type f -mtime +1 2>/dev/null || true)"

if $dry_run; then
  echo "Would free $((freed_kb / 1024)) MB."
else
  echo "Freed $((freed_kb / 1024)) MB."
fi
