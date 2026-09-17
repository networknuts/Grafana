#!/usr/bin/env bash
set -euo pipefail

# Override these with environment variables. DURATION=0 runs until Ctrl+C.
export PGHOST="${PGHOST:-localhost}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-myapp_user}"
export PGDATABASE="${PGDATABASE:-myapp_db}"
export PGAPPNAME="db_demo_workload"
export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-10}"
export PGOPTIONS="${PGOPTIONS:-} -c statement_timeout=10000 -c lock_timeout=3000"
CLIENTS="${CLIENTS:-4}"
RATE="${RATE:-20}"
DURATION="${DURATION:-0}"

for tool in psql pgbench; do
    command -v "$tool" >/dev/null || { echo "Missing $tool: install PostgreSQL client tools." >&2; exit 1; }
done
for value in "$CLIENTS" "$RATE"; do
    [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo 'CLIENTS and RATE must be positive integers.' >&2; exit 1; }
done
[[ "$DURATION" =~ ^(0|[1-9][0-9]*)$ ]] || { echo 'DURATION must be 0 or a positive integer (seconds).' >&2; exit 1; }

# -w fails promptly if credentials are missing. Use ~/.pgpass or PGPASSWORD.
seeded=$(psql -X -w -At -v ON_ERROR_STOP=1 -c \
    'SELECT (SELECT count(*) FROM db_demo.customers WHERE id BETWEEN 1 AND 10000) = 10000
        AND (SELECT count(*) FROM db_demo.orders WHERE id BETWEEN 1 AND 100000) = 100000;')
[[ "$seeded" == t ]] || { echo 'Run 01_seed.sql first; the demo dataset is incomplete.' >&2; exit 1; }

workdir=$(mktemp -d)
child_pid=''
cleanup() {
    if [[ -n "$child_pid" ]]; then
        kill -TERM "$child_pid" 2>/dev/null || true
        wait "$child_pid" 2>/dev/null || true
    fi
    rm -rf "$workdir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cat > "$workdir/mixed.sql" <<'SQL'
\set operation random(1, 100)
\set order_id random(1, 100000)
\set customer_id ((:order_id - 1) % 10000) + 1
\set cents random(1000, 100000)
BEGIN;
\if :operation <= 70
SELECT id, name, visits FROM db_demo.customers WHERE id = :customer_id;
SELECT id, amount, status, created_at FROM db_demo.orders
WHERE customer_id = :customer_id ORDER BY created_at DESC LIMIT 10;
\else
UPDATE db_demo.customers
SET visits = visits + 1, updated_at = now() WHERE id = :customer_id;
-- Recycle one existing order slot: committed row count stays at 100,000.
-- Customer lock above serializes writes for this customer's order slots.
DELETE FROM db_demo.orders WHERE id = :order_id;
INSERT INTO db_demo.orders (id, customer_id, amount, status, notes)
VALUES (:order_id, :customer_id, :cents / 100.0, 'paid', repeat(md5(random()::text), 4));
\endif
COMMIT;
SQL

echo "Database=$PGDATABASE host=$PGHOST clients=$CLIENTS target=$RATE transactions/sec"
echo 'Mix: approximately 70% read transactions, 30% write transactions. Stop with Ctrl+C.'
echo 'Progress prints every 5 seconds; the target rate is shared across all clients.'

while true; do
    seconds="$DURATION"
    [[ "$seconds" != 0 ]] || seconds=3600
    pgbench -n -c "$CLIENTS" -j 1 -R "$RATE" -T "$seconds" -P 5 -r \
        -f "$workdir/mixed.sql" "$PGDATABASE" &
    child_pid=$!
    status=0
    wait "$child_pid" || status=$?
    child_pid=''
    if [[ "$status" != 0 ]]; then
        echo "pgbench stopped with exit code $status." >&2
        exit "$status"
    fi
    [[ "$DURATION" == 0 ]] || break
done
