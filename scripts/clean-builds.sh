#!/usr/bin/env bash
# Remove old Tasks builds on this Mac, keeping only the newest one.
#
# Removes:
#   - Xcode archives of Tasks older than the newest build number of each app
#   - Xcode DerivedData folders for Tasks, except the newest one whose project still exists
#   - build output in other worktrees (apple/DerivedData*, apple/build, web/dist, test results)
#   - the unused apple/DerivedData-macOS folder in the main checkout
#   - stray copies of the Tasks apps outside ~/Applications and the folders above
#   - build logs from scripts/start.sh older than a day
#
# Keeps the checkout this runs from, the main checkout's builds (the running backend serves
# its web/dist), ~/Applications/Tasks.app, and any worktree marked with
#   touch "$(git rev-parse --git-dir)/keep-builds"
# run inside that worktree. The mark goes away with the worktree.
#
# Usage: scripts/clean-builds.sh [--dry-run] [--keep WORKTREE]...
#   --dry-run        List what would be removed without removing it.
#   --keep WORKTREE  Also keep this worktree's builds (its folder name under .claude/worktrees).
set -euo pipefail

dry_run=false
keep_names=" "
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true ;;
    --keep) keep_names="$keep_names${2:?--keep needs a worktree name} "; shift ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

here="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
main="$(git -C "$here" worktree list --porcelain | sed -n '1s/^worktree //p')"
xcode="$HOME/Library/Developer/Xcode"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null || true; }

if pgrep -f 'xcodebuild.*Tasks' >/dev/null; then
  echo "An Xcode build of Tasks is running. Run this again when it has finished." >&2
  exit 1
fi

freed_kb=0
remove() {
  local path="$1" kb
  [ -e "$path" ] || return 0
  kb="$(du -sk "$path" 2>/dev/null | cut -f1)"
  freed_kb=$((freed_kb + ${kb:-0}))
  if $dry_run; then
    echo "Would remove $path ($((${kb:-0} / 1024)) MB)"
  else
    echo "Removing $path ($((${kb:-0} / 1024)) MB)"
    rm -rf "$path"
  fi
}

# Archives: keep every archive with the newest build number of each app.
archives="$(find "$xcode/Archives" -mindepth 2 -maxdepth 2 -name '*.xcarchive' 2>/dev/null || true)"
newest="" # lines of "bundle-id build"
while IFS= read -r a; do
  [ -n "$a" ] || continue
  id="$(plist ApplicationProperties:CFBundleIdentifier "$a/Info.plist")"
  build="$(plist ApplicationProperties:CFBundleVersion "$a/Info.plist")"
  case "$id" in com.westley.tasks*|com.example.tasks*) ;; *) continue ;; esac
  id="${id##*tasks.}" # the same app under the old and new bundle ids
  best="$(printf '%s\n' "$newest" | awk -v id="$id" '$1 == id { print $2 }')"
  if [ -z "$best" ] || [ "$build" -gt "$best" ] 2>/dev/null; then
    newest="$(printf '%s\n' "$newest" | awk -v id="$id" '$1 != id')
$id $build"
  fi
done <<<"$archives"
while IFS= read -r a; do
  [ -n "$a" ] || continue
  id="$(plist ApplicationProperties:CFBundleIdentifier "$a/Info.plist")"
  build="$(plist ApplicationProperties:CFBundleVersion "$a/Info.plist")"
  case "$id" in com.westley.tasks*|com.example.tasks*) ;; *) continue ;; esac
  id="${id##*tasks.}" # the same app under the old and new bundle ids
  best="$(printf '%s\n' "$newest" | awk -v id="$id" '$1 == id { print $2 }')"
  [ "$build" = "$best" ] || remove "$a"
done <<<"$archives"
$dry_run || find "$xcode/Archives" -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null || true

# Worktrees whose builds stay: this checkout, the main checkout, and marked ones.
kept_worktrees="$here
$main"
other_worktrees=""
while IFS= read -r wt; do
  [ -n "$wt" ] && [ "$wt" != "$here" ] && [ "$wt" != "$main" ] || continue
  if [ -e "$(git -C "$wt" rev-parse --git-dir 2>/dev/null)/keep-builds" ] \
    || case "$keep_names" in *" $(basename "$wt") "*) true ;; *) false ;; esac; then
    echo "Keeping builds in $wt"
    kept_worktrees="$kept_worktrees
$wt"
  else
    other_worktrees="$other_worktrees
$wt"
  fi
done <<<"$(git -C "$here" worktree list --porcelain | sed -n 's/^worktree //p')"
is_kept() { # path
  local wt
  while IFS= read -r wt; do
    case "$1" in "$wt"/*) return 0 ;; esac
  done <<<"$kept_worktrees"
  return 1
}

# Xcode's own DerivedData: drop folders whose project is gone, then all but the newest.
newest_dd=""
for dd in $(ls -dt "$xcode"/DerivedData/Tasks-* 2>/dev/null); do
  ws="$(plist WorkspacePath "$dd/info.plist")"
  if [ -z "$ws" ] || [ ! -e "$ws" ]; then
    remove "$dd"
  elif [ -z "$newest_dd" ]; then
    newest_dd="$dd"
  elif ! is_kept "$ws"; then
    remove "$dd"
  fi
done

# Build output in other worktrees, and the unused macOS folder in the main checkout.
while IFS= read -r wt; do
  [ -n "$wt" ] || continue
  for p in apple/DerivedData apple/DerivedData-iOS apple/DerivedData-macOS apple/build \
    web/dist web/test-results web/playwright-report web/tsconfig.tsbuildinfo; do
    remove "$wt/$p"
  done
done <<<"$other_worktrees"
remove "$main/apple/DerivedData-macOS"

# Stray app copies that Spotlight knows about.
while IFS= read -r app; do
  case "$app" in
    "" | "$HOME/Applications/Tasks.app" | *.xcarchive/* | */DerivedData* | */apple/build/* \
      | */CoreSimulator/* | "$HOME/.Trash/"*) continue ;;
  esac
  is_kept "$app" || remove "$app"
done <<<"$(mdfind "kMDItemCFBundleIdentifier == 'com.westley.tasks.*' || kMDItemCFBundleIdentifier == 'com.example.tasks.*'" 2>/dev/null \
  | grep '\.app$' || true)"

# Logs that scripts/start.sh keeps after a failed build.
while IFS= read -r log; do
  [ -n "$log" ] && remove "$log"
done <<<"$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tasks-*' -type f -mtime +1 2>/dev/null || true)"

if $dry_run; then
  echo "Would free $((freed_kb / 1024)) MB."
else
  echo "Freed $((freed_kb / 1024)) MB."
fi
