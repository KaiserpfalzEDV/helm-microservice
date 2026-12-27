#!/bin/sh
# Copyright (c) 2026 Roland T. Lichti
# SPDX-License-Identifier: Apache-2.0
#
# Init container of the db-update job (dbUpdate.waitForDatabase): waits until the PostgreSQL database accepts a
# read-write connection of the application account and, with postgres.extensions, contains the extensions. It only
# reads, needs no superuser, and writes only to /tmp.
#
# Exit codes: 0 ready, 1 not ready within WAIT_TIMEOUT_SECONDS, 2 wrong configuration.
#
# Environment:
#   SPRING_DATASOURCE_URL, SPRING_DATASOURCE_USERNAME, SPRING_DATASOURCE_PASSWORD   as in the container db-update
#   WAIT_TIMEOUT_SECONDS    seconds until the script gives up
#   WAIT_INTERVAL_SECONDS   pause between two attempts
#   MISSING_EXTENSIONS_SQL  query that returns the missing extensions as one line, empty when all exist (optional)
set -eu

errors="/tmp/wait-for-database.err"

# jdbc:postgresql://<host>:<port>/<database>?<parameters>: psql understands the part without "jdbc:". The parameters
# belong to the JDBC driver, and CloudNativePG puts the password there, so the script drops and never prints them.
database="${SPRING_DATASOURCE_URL#jdbc:}"
database="${database%%\?*}"
case "$database" in
  postgresql://*) ;;
  *)
    echo "ERROR: the JDBC URL of the database Secret does not start with jdbc:postgresql://." \
      "Set dbUpdate.waitForDatabase.enabled: false for another database." >&2
    exit 2
    ;;
esac

export PGUSER="$SPRING_DATASOURCE_USERNAME"
export PGPASSWORD="$SPRING_DATASOURCE_PASSWORD"
export PGCONNECT_TIMEOUT=5
# Only the primary counts: a standby and a read-only server are not ready for the update.
export PGTARGETSESSIONATTRS=read-write
export PGAPPNAME=wait-for-database

started="$(date +%s)"
echo "Waiting up to ${WAIT_TIMEOUT_SECONDS} s for ${database} as ${PGUSER}"

while true; do
  status=0
  missing="$(timeout 15 psql -X -q -A -t -w -v ON_ERROR_STOP=1 -d "$database" \
    -c "${MISSING_EXTENSIONS_SQL:-SELECT ''}" 2> "$errors")" || status=$?
  elapsed=$(( $(date +%s) - started ))
  if [ "$status" -eq 0 ] && [ -z "$missing" ]; then
    echo "The database is ready after ${elapsed} s"
    exit 0
  elif [ "$status" -eq 0 ]; then
    reason="the operator has not created these extensions yet: ${missing}"
  elif [ "$status" -eq 124 ]; then
    reason="no answer within 15 s"
  else
    reason="$(tr '\n' ' ' < "$errors")"
  fi
  if [ $(( elapsed + WAIT_INTERVAL_SECONDS )) -ge "$WAIT_TIMEOUT_SECONDS" ]; then
    echo "ERROR: ${database} is not ready after ${elapsed} s, the database update did not start." \
      "Last reason: ${reason}" >&2
    exit 1
  fi
  echo "Not ready after ${elapsed} s: ${reason}"
  sleep "$WAIT_INTERVAL_SECONDS"
done
