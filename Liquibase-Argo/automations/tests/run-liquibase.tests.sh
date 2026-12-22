#!/usr/bin/env bash
set -euo pipefail

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/liquibase-runner-test.XXXXXXXX")
cleanup() {
  rm -f -- "$test_dir/install/liquibase" "$test_dir/work/changelog.xml" \
    "$test_dir/arguments" "$test_dir/cwd" "$test_dir/result" "$test_dir/console"
  rmdir -- "$test_dir/install" "$test_dir/work" "$test_dir"
}
trap cleanup EXIT
mkdir -- "$test_dir/install" "$test_dir/work"
touch "$test_dir/work/changelog.xml"

cat >"$test_dir/install/liquibase" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$MOCK_ARGUMENTS"
pwd >"$MOCK_CWD"
printf 'url=%s username=%s password=%s license=%s\n' \
  "$LIQUIBASE_COMMAND_URL" "${LIQUIBASE_COMMAND_USERNAME:-}" \
  "${LIQUIBASE_COMMAND_PASSWORD:-}" "${LIQUIBASE_LICENSE_KEY:-}"
exit "${MOCK_EXIT:-0}"
EOF
chmod +x "$test_dir/install/liquibase"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
runner="$script_dir/scripts/run-liquibase.sh"
export LIQUIBASE_INSTALL_DIR="$test_dir/install" LIQUIBASE_WORKING_DIR="$test_dir/work"
export CHANGELOG_FILE=changelog.xml AGENT_TEMPDIRECTORY="$test_dir"
export MOCK_ARGUMENTS="$test_dir/arguments" MOCK_CWD="$test_dir/cwd"
export LIQUIBASE_OUTPUT_FILE="$test_dir/result" LIQUIBASE_COMMAND_URL=offline:mssql
export LIQUIBASE_LICENSE_KEY=license-secret LIQUIBASE_COMMAND_USERNAME='' LIQUIBASE_COMMAND_PASSWORD=''

bash "$runner" validate >"$test_dir/console"
grep -Fx -- '--changelog-file=changelog.xml' "$test_dir/arguments" >/dev/null
grep -Fx -- validate "$test_dir/arguments" >/dev/null
[[ "$(cat "$test_dir/cwd")" == "$test_dir/work" ]]
grep -F '[REDACTED]' "$test_dir/result" >/dev/null
if grep -F 'license-secret' "$test_dir/result" "$test_dir/console" >/dev/null; then
  echo 'License leaked in output.' >&2
  exit 1
fi

bash "$runner" checks >"$test_dir/console"
grep -Fx -- checks "$test_dir/arguments" >/dev/null
grep -Fx -- run "$test_dir/arguments" >/dev/null
grep -Fx -- '--checks-scope=changelog' "$test_dir/arguments" >/dev/null

export LIQUIBASE_COMMAND_URL='jdbc:sqlserver://server' LIQUIBASE_COMMAND_USERNAME=user
export LIQUIBASE_COMMAND_PASSWORD=user-password
bash "$runner" status >"$test_dir/console"
grep -Fx -- '--changelog-file=changelog.xml' "$test_dir/arguments" >/dev/null
grep -Fx -- status "$test_dir/arguments" >/dev/null
[[ "$(cat "$test_dir/cwd")" == "$test_dir/work" ]]
if grep -E 'jdbc:sqlserver|user-password|license-secret' "$test_dir/result" "$test_dir/console" >/dev/null; then
  echo 'Connection settings leaked in status output.' >&2
  exit 1
fi

export MOCK_EXIT=7
exit_code=0
bash "$runner" status >"$test_dir/console" 2>&1 || exit_code=$?
[[ "$exit_code" == 7 ]] || { echo 'Liquibase status failure was not propagated.' >&2; exit 1; }
unset MOCK_EXIT

bash "$runner" update >"$test_dir/console"
grep -Fx -- update "$test_dir/arguments" >/dev/null
if grep -E 'jdbc:sqlserver|user-password|license-secret' "$test_dir/result" "$test_dir/console" >/dev/null; then
  echo 'Connection settings leaked in output.' >&2
  exit 1
fi

export MOCK_EXIT=7
exit_code=0
bash "$runner" validate >"$test_dir/console" 2>&1 || exit_code=$?
[[ "$exit_code" == 7 ]] || { echo 'Liquibase failure was not propagated.' >&2; exit 1; }
unset MOCK_EXIT

export LIQUIBASE_COMMAND_URL=offline:mssql LIQUIBASE_LICENSE_KEY=''
if bash "$runner" checks >"$test_dir/console" 2>&1; then
  echo 'Checks accepted a missing license.' >&2
  exit 1
fi
export LIQUIBASE_COMMAND_URL='jdbc:sqlserver://server' LIQUIBASE_COMMAND_PASSWORD=''
if bash "$runner" update >"$test_dir/console" 2>&1; then
  echo 'Update accepted a missing password.' >&2
  exit 1
fi

echo 'Liquibase runner tests passed.'
