#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Runs the Mac app's UI tests (apple/TasksMacUITests) against a separate backend and database, never the
# personal workspace. The tests click the app's window, so leave the mouse alone while they run. The first
# run asks to let the test runner control the Mac (Accessibility). Extra arguments go to xcodebuild, such as
# -only-testing:Tasks-macOS-UITests/MacShellTests/testSpaceSwitchChangesSpace.
port="${TASKS_TEST_PORT:-8002}"
test_directory="$(mktemp -d /tmp/tasks-macos-test.XXXXXX)"
backend_pid=""
# The app keeps its session for the test backend in the login keychain. Each ad hoc build has a new signature, so
# macOS would ask before letting the next build read the session the last one saved, and the prompt stops the app
# from launching. Only the test backend's entry is removed.
forget_test_session() {
  security delete-generic-password -s Tasks -a "http://127.0.0.1:$port" >/dev/null 2>&1 || true
}
cleanup() {
  if [ -n "$backend_pid" ]; then
    forget_test_session
    kill "$backend_pid" 2>/dev/null || true
    wait "$backend_pid" 2>/dev/null || true
  fi
  rm -rf "$test_directory"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
if lsof -tiTCP:"$port" -sTCP:LISTEN >/dev/null; then
  echo "Port $port is already in use. Stop its test backend, or set TASKS_TEST_PORT to another port." >&2
  exit 1
fi
# The app loads the web app from the test backend, so it serves a fresh build of web/.
npm --prefix web run build >/dev/null
(
  cd api
  exec env DEV_LOGIN=true PUBLIC_URL="http://127.0.0.1:$port" STATIC_DIRECTORY=../web/dist \
    DATABASE_URL="sqlite:///$test_directory/tasks.db" \
    .venv/bin/uvicorn tasks.main:app --host 127.0.0.1 --port "$port"
) >"$test_directory/api.log" 2>&1 &
backend_pid=$!
for attempt in {1..30}; do
  if curl --silent --fail "http://127.0.0.1:$port/health" >/dev/null; then break; fi
  sleep 1
done
curl --silent --fail "http://127.0.0.1:$port/health" >/dev/null
xcodegen generate --spec apple/project.yml
forget_test_session
# Signed to run locally: Sign in with Apple and push need a provisioning profile, and the tests use neither.
# Ad hoc signatures have no team, so the hardened runtime's library validation would stop the test runner from
# loading the test bundle ("different Team IDs"); the tests run without it.
entitlements="$test_directory/macOS-tests.entitlements"
cp apple/macOS.entitlements "$entitlements"
for key in com.apple.developer.applesignin com.apple.developer.aps-environment \
  com.apple.developer.usernotifications.time-sensitive; do
  /usr/libexec/PlistBuddy -c "Delete :$key" "$entitlements"
done
# The app under test has its own bundle id, so it gets its own sandbox container, preferences and cookies.
# With the installed app's id, signing the test app out and in to the test backend would also change the
# installed app's saved server and clear its web session.
# TEST_RUNNER_ variables reach the UI tests as TASKS_TEST_BASE.
TEST_RUNNER_TASKS_TEST_BASE="http://127.0.0.1:$port" xcodebuild -project apple/Tasks.xcodeproj -scheme Tasks-macOS \
  -configuration Debug -destination "platform=macOS" \
  -derivedDataPath apple/DerivedData.noindex \
  TASKS_BUNDLE_ID=com.westley.tasks.uitesting \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO \
  TASKS_MACOS_ENTITLEMENTS="$entitlements" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 180 \
  "$@" test
