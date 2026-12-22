#!/usr/bin/env bash
set -euo pipefail

operation=${1:?Liquibase operation is required}
case "$operation" in
  validate|checks|status|update) ;;
  *) echo "Unsupported Liquibase operation: $operation" >&2; exit 1 ;;
esac

require_setting() {
  if [[ -z "$2" || "$2" == '$('*')' ]]; then
    echo "Required setting $1 is missing or unresolved." >&2
    exit 1
  fi
}
require_setting LIQUIBASE_INSTALL_DIR "${LIQUIBASE_INSTALL_DIR:-}"
require_setting LIQUIBASE_WORKING_DIR "${LIQUIBASE_WORKING_DIR:-}"
require_setting CHANGELOG_FILE "${CHANGELOG_FILE:-}"
require_setting LIQUIBASE_COMMAND_URL "${LIQUIBASE_COMMAND_URL:-}"
if [[ "$LIQUIBASE_COMMAND_URL" != offline:* ]]; then
  require_setting LIQUIBASE_COMMAND_USERNAME "${LIQUIBASE_COMMAND_USERNAME:-}"
  require_setting LIQUIBASE_COMMAND_PASSWORD "${LIQUIBASE_COMMAND_PASSWORD:-}"
fi
if [[ "$operation" == checks && ( -z "${LIQUIBASE_LICENSE_KEY:-}" || "$LIQUIBASE_LICENSE_KEY" == '$('*')' ) ]]; then
  echo "LIQUIBASE_LICENSE_KEY is required for Liquibase Secure checks." >&2
  exit 1
fi
redactions=("${LIQUIBASE_COMMAND_PASSWORD:-}" "${LIQUIBASE_COMMAND_USERNAME:-}"
  "${LIQUIBASE_COMMAND_URL:-}" "${LIQUIBASE_LICENSE_KEY:-}")
for value in "${redactions[@]}"; do
  if [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
    echo 'Liquibase connection settings and license must not contain line breaks.' >&2
    exit 1
  fi
done
for ((i = 0; i < ${#redactions[@]}; i++)); do
  for ((j = i + 1; j < ${#redactions[@]}; j++)); do
    if (( ${#redactions[j]} > ${#redactions[i]} )); then
      value=${redactions[i]}
      redactions[i]=${redactions[j]}
      redactions[j]=$value
    fi
  done
done

liquibase="$LIQUIBASE_INSTALL_DIR/liquibase"
if [[ ! -x "$liquibase" ]]; then
  echo "Liquibase executable is unavailable: $liquibase" >&2
  exit 1
fi
if [[ ! -f "$LIQUIBASE_WORKING_DIR/$CHANGELOG_FILE" ]]; then
  echo "Changelog not found in working directory: $CHANGELOG_FILE" >&2
  exit 1
fi

arguments=("--changelog-file=$CHANGELOG_FILE")
case "$operation" in
  validate) arguments+=(validate) ;;
  checks) arguments+=(checks run --checks-scope=changelog) ;;
  status) arguments+=(status) ;;
  update) arguments+=(update) ;;
esac

temporary_log=$(mktemp "${AGENT_TEMPDIRECTORY:?Agent temporary directory is required}/liquibase-output.XXXXXXXX")
trap 'rm -f -- "$temporary_log"' EXIT

cd "$LIQUIBASE_WORKING_DIR"
exit_code=0
"$liquibase" "${arguments[@]}" >"$temporary_log" 2>&1 || exit_code=$?

if [[ -n "${LIQUIBASE_OUTPUT_FILE:-}" ]]; then
  mkdir -p -- "$(dirname "$LIQUIBASE_OUTPUT_FILE")"
  : >"$LIQUIBASE_OUTPUT_FILE"
fi
while IFS= read -r line || [[ -n "$line" ]]; do
  for value in "${redactions[@]}"; do
    if [[ -n "$value" ]]; then
      line=${line//"$value"/'[REDACTED]'}
    fi
  done
  printf 'Liquibase | %s\n' "$line"
  if [[ -n "${LIQUIBASE_OUTPUT_FILE:-}" ]]; then
    printf '%s\n' "$line" >>"$LIQUIBASE_OUTPUT_FILE"
  fi
done <"$temporary_log"

if (( exit_code != 0 )); then
  echo "Liquibase $operation failed with exit code $exit_code." >&2
  exit "$exit_code"
fi
