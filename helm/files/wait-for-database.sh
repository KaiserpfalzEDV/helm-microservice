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
#   DB_SSLMODE, DB_SSLROOTCERT   TLS settings of the chart (dbUpdate.database), used when the URL has none (optional)
#   REQUIRE_AUTH            accepted authentication methods of the server, e.g. scram-sha-256
#   WAIT_TIMEOUT_SECONDS    seconds until the script gives up
#   WAIT_INTERVAL_SECONDS   pause between two attempts
#   MISSING_EXTENSIONS_SQL  query that returns the missing extensions as one line, empty when all exist (optional)
set -eu

errors="/tmp/wait-for-database.err"

# Stops before the first connection. The messages never contain the URL or its values.
refuse() {
  echo "ERROR: $1 The script did not connect to the database." >&2
  exit 2
}

# jdbc:postgresql://<host>:<port>/<database>?<parameters>: psql understands the part without "jdbc:" and parameters.
database="${SPRING_DATASOURCE_URL#jdbc:}"
database="${database%%\?*}"
case "$database" in
  *@*) refuse "The JDBC URL of the database Secret contains credentials in front of the host." ;;
  postgresql://*) ;;
  *)
    refuse "The JDBC URL of the database Secret does not start with jdbc:postgresql://. Set \
dbUpdate.waitForDatabase.enabled: false for another database."
    ;;
esac

# The parameters of the URL belong to the JDBC driver. The script passes the TLS settings on to psql, so that it never
# connects with less protection than the db-updater, and it stops when it cannot honour one. As in the driver, the last
# value of a parameter wins, the URL wins over the settings of the chart, and "ssl" counts only without "sslmode".
query=""
case "$SPRING_DATASOURCE_URL" in
  *\?*) query="${SPRING_DATASOURCE_URL#*\?}" ;;
esac
sslmode="${DB_SSLMODE:-}"
sslrootcert="${DB_SSLROOTCERT:-}"
ssl="false"
channelbinding="prefer"
while [ -n "$query" ]; do
  parameter="${query%%&*}"
  case "$query" in
    *\&*) query="${query#*&}" ;;
    *) query="" ;;
  esac
  name="${parameter%%=*}"
  value=""
  case "$parameter" in
    *=*) value="${parameter#*=}" ;;
  esac
  case "$name" in
    sslmode)
      sslmode="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')"
      [ -n "$sslmode" ] || refuse "The parameter sslmode of the JDBC URL is empty."
      ;;
    ssl)
      ssl="$(printf '%s' "${value:-true}" | tr '[:upper:]' '[:lower:]')"
      case "$ssl" in
        true | false) ;;
        *) refuse "The parameter ssl of the JDBC URL is neither true nor false." ;;
      esac
      ;;
    sslrootcert)
      sslrootcert="$(printf '%s' "$value" | sed 's/%2[Ff]/\//g')"
      case "$sslrootcert" in
        *%* | *+*) refuse "The parameter sslrootcert of the JDBC URL has encoded characters other than %2F." ;;
        /*) ;;
        *) refuse "The parameter sslrootcert of the JDBC URL is no absolute path." ;;
      esac
      ;;
    channelBinding)
      channelbinding="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')"
      case "$channelbinding" in
        disable | prefer | require) ;;
        *) refuse "The parameter channelBinding of the JDBC URL has an unknown value." ;;
      esac
      ;;
    gssEncMode)
      case "$value" in
        disable | allow | prefer) ;;
        *) refuse "The wait cannot honour the parameter gssEncMode of the JDBC URL." ;;
      esac
      ;;
    sslResponseTimeout) ;;
    # Client certificates, own socket factories, and the like, and parameters that name another server.
    [sS][sS][lL]*) refuse "The wait supports only the TLS parameters ssl, sslmode, and sslrootcert of the JDBC URL." ;;
    service | requireAuth | host | port | dbname | PG*)
      refuse "The wait cannot honour service, requireAuth, or a server in the parameters of the JDBC URL."
      ;;
  esac
done
if [ -z "$sslmode" ]; then
  # The defaults of the JDBC driver.
  if [ "$ssl" = "true" ]; then sslmode="verify-full"; else sslmode="prefer"; fi
fi
case "$sslmode" in
  disable) sslrootcert="" ;;
  allow | prefer | require) ;;
  verify-ca | verify-full)
    [ -n "$sslrootcert" ] || refuse "The sslmode $sslmode needs a CA. Set dbUpdate.database.caSecretName."
    ;;
  *) refuse "The sslmode of the connection is unknown." ;;
esac
if [ -n "$sslrootcert" ]; then
  [ -r "$sslrootcert" ] || refuse "The CA file of the connection does not exist in this container. Set \
dbUpdate.database.caSecretName."
  export PGSSLROOTCERT="$sslrootcert"
fi
export PGSSLMODE="$sslmode"
export PGCHANNELBINDING="$channelbinding"

# The server must ask for one of these methods, so psql never sends the password in clear text. An older libpq ignores
# PGREQUIREAUTH without a message.
version="$(psql --version)"
version="${version#*PostgreSQL) }"
version="${version%%[!0-9]*}"
[ "${version:-0}" -ge 16 ] || refuse "The image of dbUpdate.waitForDatabase needs psql 16 or newer."
export PGREQUIREAUTH="$REQUIRE_AUTH"

export PGUSER="$SPRING_DATASOURCE_USERNAME"
export PGPASSWORD="$SPRING_DATASOURCE_PASSWORD"
export PGCONNECT_TIMEOUT=5
# Only the primary counts: a standby and a read-only server are not ready for the update.
export PGTARGETSESSIONATTRS=read-write
export PGAPPNAME=wait-for-database

started="$(date +%s)"
echo "Waiting up to ${WAIT_TIMEOUT_SECONDS} s for the database, sslmode ${PGSSLMODE}"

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
    echo "ERROR: the database is not ready after ${elapsed} s, the database update did not start." \
      "Last reason: ${reason}" >&2
    exit 1
  fi
  echo "Not ready after ${elapsed} s: ${reason}"
  sleep "$WAIT_INTERVAL_SECONDS"
done
