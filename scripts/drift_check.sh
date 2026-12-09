#!/usr/bin/env bash
#
# Local drift check: runs the package, demo app, iOS and greenfield checks
# against a chosen Flutter version without touching the repo's .fvmrc.
#
# Usage: scripts/drift_check.sh [flutter-version] [--keep]
#   flutter-version  stable (default), beta, master, or a release like 3.50.2
#   --keep           keep the files the demo build rewrote instead of
#                    restoring them with git at the end
#
# Every group runs even if an earlier one failed, and a failed check does not
# stop its group; only a failed prerequisite (pub get, mosaic build, ...)
# skips the steps after it that depend on it. Exits non-zero if any step
# failed.

set -euo pipefail

usage() {
  sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'
}

version="stable"
keep=false
version_given=false
for arg in "$@"; do
  case "$arg" in
    --keep) keep=true ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
    *)
      if $version_given; then
        echo "Only one flutter-version may be given." >&2
        exit 2
      fi
      version="$arg"
      version_given=true
      ;;
  esac
done

if [[ ! "$version" =~ ^(stable|beta|master|[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?)$ ]]; then
  echo "Invalid flutter-version '$version': expected stable, beta, master or X.Y.Z." >&2
  exit 2
fi

for tool in fvm git jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Required tool not found on PATH: $tool" >&2
    exit 2
  fi
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_dir="$repo_root/packages/mosaic_widgets"
demo_dir="$repo_root/examples/demo_app"
demo_rel="examples/demo_app"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/mosaic-drift.XXXXXX")"

# Paths the build may rewrite. The package's own sources are deliberately not
# listed: only the lockfiles pub get rewrites are restored there.
restore_scope=(
  "$demo_rel"
  "packages/mosaic_widgets/pubspec.lock"
  "packages/mosaic_widgets/example/pubspec.lock"
)

dirty_paths() {
  # Prints "XY<TAB>path" for every modified, deleted or untracked path under
  # the restore scope, unquoted and sorted bytewise.
  local entry
  git -C "$repo_root" -c core.quotePath=false status --porcelain=v1 -z \
    --untracked-files=all -- "${restore_scope[@]}" \
    | while IFS= read -r -d '' entry; do
        printf '%s\t%s\n' "${entry:0:2}" "${entry:3}"
      done | LC_ALL=C sort
}

dirty_before="$work_dir/dirty_before.txt"
dirty_paths > "$dirty_before"

restore_tree() {
  if $keep; then
    echo "--keep given: leaving the files the build rewrote in place."
    return 0
  fi
  local dirty_after="$work_dir/dirty_after.txt"
  dirty_paths > "$dirty_after"
  local tracked=() untracked=() status path
  # Only paths that were clean before the run (or in a different state) count
  # as rewritten by it; changes that predate the run are left alone.
  while IFS=$'\t' read -r status path; do
    [[ -z "$path" ]] && continue
    if [[ "$status" == "??" ]]; then
      untracked+=("$path")
    else
      tracked+=("$path")
    fi
  done < <(LC_ALL=C comm -13 "$dirty_before" "$dirty_after")
  if ((${#tracked[@]} == 0)); then
    echo "No tracked files were rewritten."
  else
    echo "Restoring tracked files the build rewrote (pass --keep to keep them):"
    printf '  %s\n' "${tracked[@]}"
    git -C "$repo_root" checkout -- "${tracked[@]}"
  fi
  if ((${#untracked[@]} > 0)); then
    echo "New untracked files appeared during the run (left in place):"
    printf '  %s\n' "${untracked[@]}"
  fi
}

cleanup() {
  local rc=$?
  trap - EXIT
  echo
  echo "==> Cleanup"
  restore_tree || { echo "Restoring the tree failed." >&2; rc=1; }
  rm -rf -- "$work_dir"
  exit "$rc"
}
trap cleanup EXIT

# --- Flutter SDK ------------------------------------------------------------

echo "==> Resolving Flutter $version through fvm"
# Run fvm outside the repo so nothing it does can touch the project config.
(cd "$work_dir" && fvm install "$version")
bin_path="$(cd "$work_dir" && fvm api list | jq -r --arg v "$version" \
  '.versions[] | select(.name == $v) | .binPath')"
if [[ -z "$bin_path" || ! -x "$bin_path/flutter" ]]; then
  echo "fvm did not report an installed SDK for '$version'." >&2
  exit 2
fi
if [[ ! "$version" =~ ^[0-9] ]]; then
  # A channel install is a git checkout; move it to the channel's tip.
  "$bin_path/flutter" upgrade
fi
# Put the chosen SDK first so `flutter` and `dart` both resolve to it.
export PATH="$bin_path:$PATH"

# --- Toolchain report ---------------------------------------------------------

echo
echo "==> Toolchain"
flutter --version
if [[ "$(uname -s)" == "Darwin" ]] && command -v xcodebuild >/dev/null 2>&1; then
  xcodebuild -version
else
  echo "Xcode: not available on this machine"
fi
if command -v java >/dev/null 2>&1; then
  echo "java on PATH: $(java -version 2>&1 | head -1)"
else
  echo "java on PATH: not found"
fi
flutter_java="$(flutter doctor -v 2>/dev/null | grep -m1 -i 'Java version' | sed 's/^[[:space:]]*//' || true)"
echo "Java used by Flutter: ${flutter_java:-unknown}"

# --- Step runner --------------------------------------------------------------

results=()
failed=0
group_failed=false

begin_group() {
  group_failed=false
  echo
  echo "################################################################"
  echo "## $1"
  echo "################################################################"
}

# run <kind> <label> <dir> <command...>: runs the command in dir and records
# the result. kind is one of:
#   prereq       later steps of the group depend on it; a failure skips them
#   check        an independent check; a failure is recorded, the group goes on
#   expect_fail  an independent check that passes only if the command fails
run() {
  local kind="$1" label="$2" dir="$3"
  shift 3
  echo
  echo "==> $label"
  if $group_failed; then
    echo "SKIP (a prerequisite step in this group failed)"
    results+=("SKIP  $label")
    return 0
  fi
  local rc
  set +e
  (cd "$dir" && "$@")
  rc=$?
  set -e
  if [[ "$kind" == "expect_fail" ]]; then
    if ((rc == 0)); then
      echo "Expected this command to fail, but it succeeded."
      rc=1
    else
      rc=0
    fi
  fi
  if ((rc == 0)); then
    results+=("PASS  $label")
    return 0
  fi
  results+=("FAIL  $label (exit $rc)")
  failed=$((failed + 1))
  if [[ "$kind" == "prereq" ]]; then
    group_failed=true
  fi
}

mosaic() {
  dart run mosaic_widgets:mosaic "$@"
}

# --- 1. Package ---------------------------------------------------------------

begin_group "1. Package (packages/mosaic_widgets)"
run prereq "package: flutter pub get" "$package_dir" flutter pub get
run check "package: flutter analyze" "$package_dir" flutter analyze
run check "package: flutter test" "$package_dir" flutter test

# --- 2. Demo app --------------------------------------------------------------

begin_group "2. Demo app (examples/demo_app)"
run prereq "demo: flutter pub get" "$demo_dir" flutter pub get
run prereq "demo: mosaic build" "$demo_dir" mosaic build
run check "demo: mosaic doctor" "$demo_dir" mosaic doctor
run check "demo: flutter build apk --debug" "$demo_dir" flutter build apk --debug

# --- 3. iOS (macOS only) ------------------------------------------------------

if [[ "$(uname -s)" == "Darwin" ]]; then
  begin_group "3. iOS simulator build (Runner + widget extension)"
  run check "ios: xcodebuild -version" "$demo_dir" xcodebuild -version
  run check "ios: flutter build ios --simulator --no-codesign --debug" "$demo_dir" \
    flutter build ios --simulator --no-codesign --debug
else
  echo
  echo "## 3. iOS: skipped (not macOS)"
  results+=("SKIP  ios: not macOS")
fi

# --- 4. Greenfield ------------------------------------------------------------

begin_group "4. Greenfield (a new project scaffolds and builds)"
gf_root="$work_dir/greenfield-root"
gf_dir="$gf_root/greenfield"
mkdir -p "$gf_root"
run prereq "greenfield: flutter create" "$gf_root" \
  flutter create --org com.acme --project-name gf greenfield
run prereq "greenfield: pub add mosaic_widgets (path)" "$gf_dir" \
  flutter pub add mosaic_widgets --path "$package_dir"
run prereq "greenfield: mosaic init" "$gf_dir" mosaic init
run prereq "greenfield: mosaic add widget Steps" "$gf_dir" mosaic add widget Steps
run prereq "greenfield: mosaic add live-activity Delivery" "$gf_dir" mosaic add live-activity Delivery
run prereq "greenfield: mosaic add control Torch" "$gf_dir" mosaic add control Torch
run check "greenfield: mosaic list" "$gf_dir" mosaic list
run prereq "greenfield: mosaic build" "$gf_dir" mosaic build
run check "greenfield: flutter analyze" "$gf_dir" flutter analyze
run check "greenfield: flutter build apk --debug" "$gf_dir" flutter build apk --debug
# A fresh project has no Widget Extension target and no App Group, so doctor
# must report it and exit non-zero rather than pass silently.
run expect_fail "greenfield: mosaic doctor reports missing iOS wiring" "$gf_dir" mosaic doctor

# --- Summary ------------------------------------------------------------------

echo
echo "################################################################"
echo "## Summary (Flutter $version)"
echo "################################################################"
printf '%s\n' "${results[@]}"
echo
if ((failed > 0)); then
  echo "$failed step(s) failed."
  exit 1
fi
echo "All steps passed."
