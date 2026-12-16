#!/bin/sh
# Apply the groups migrations to a throwaway database and run the SQL checks.
# Requires a local Postgres server. Nothing here touches the hosted Supabase project.
set -eu
cd "$(dirname "$0")/../.."
DB="${GROUPS_TEST_DB:-applab_groups_test}"
PSQL="psql -v ON_ERROR_STOP=1 -d $DB"

if command -v sudo >/dev/null 2>&1 && sudo -u postgres psql -c "select 1" >/dev/null 2>&1; then
  RUN() { sudo -u postgres "$@"; }
else
  RUN() { "$@"; }
fi

RUN psql -d postgres -c "drop database if exists $DB;"
RUN psql -d postgres -c "create database $DB;"
RUN $PSQL -f tests/groups/auth_stub.sql
for file in supabase/migrations/*.sql; do
  RUN $PSQL -f "$file"
done
RUN $PSQL -f tests/groups/logic.sql
