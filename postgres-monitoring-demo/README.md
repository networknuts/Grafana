# PostgreSQL monitoring demo

This kit uses your connection: `psql -h localhost -U myapp_user -d myapp_db`.
Run the commands below on your database VM from this folder. Your existing
Prometheus and Grafana stay in place; add postgres_exporter as described in
[MONITORING.md](MONITORING.md). No dashboard JSON is included.

## 1. Seed the database

Requires `psql` and `pgbench`. On Ubuntu/Debian, `pgbench` is normally included
in the versioned PostgreSQL client package, such as `postgresql-client-16`;
use the client major version appropriate for your installation.

```bash
psql -X -h localhost -U myapp_user -d myapp_db -v ON_ERROR_STOP=1 -f 01_seed.sql
```

Creates a separate `db_demo` schema with 10,000 customers and 100,000 orders,
including primary keys, a foreign key, and an index for customer order reads.
Rerunning fills missing IDs without resetting existing demo rows. The script
does not alter your application tables. Do not run a reseed while the workload
is running. If schema creation is denied, a database administrator can grant
`CREATE ON DATABASE myapp_db TO myapp_user`.

## 2. Start continuous read/write traffic

Use Bash. Supply the password once without putting it in shell history:

```bash
read -rsp 'Database password: ' PGPASSWORD; echo
export PGPASSWORD
bash 02_workload.sh
unset PGPASSWORD
```

Alternatively configure a libpq `~/.pgpass` file with permissions `0600`.
The script uses noninteractive authentication, so it fails promptly if no
working credentials are available.

Defaults: four persistent connections, target **20 transactions/second total**,
approximately 70% read transactions and 30% write transactions, until Ctrl+C.
A read transaction fetches a customer and their latest ten orders. A write
transaction updates that customer's visit count and deletes/reinserts one
order slot. Each transaction is committed. Failed transactions and latency
appear in pgbench output; this workload does not intentionally generate errors.

```bash
# Ten-minute demo at higher traffic; set credentials as above first.
CLIENTS=8 RATE=100 DURATION=600 bash 02_workload.sh

# Lower traffic, indefinitely:
CLIENTS=2 RATE=5 bash 02_workload.sh

# Optional connection overrides:
PGHOST=localhost PGPORT=5432 PGUSER=myapp_user PGDATABASE=myapp_db \
  DURATION=60 bash 02_workload.sh
```

`RATE` is a target shared by all clients, not a guaranteed throughput. If the
VM cannot keep up, pgbench reports schedule lag. Progress prints every five
seconds. `DURATION=0` repeats one-hour runs indefinitely (briefly reconnecting
between runs); a positive value runs once for that many seconds. Ctrl+C stops
the workload and removes temporary script files.

Committed table row counts stay fixed. Updates/deletes still generate WAL and
dead tuples, so disk use is not strictly bounded; leave autovacuum enabled.
The sample is small and indexed, so high cache hits and low physical reads
are expected after warm-up. Deadlocks and temporary-file writes should normally
remain zero. This is a monitoring demonstration rather than a capacity benchmark.

## 3. Add monitoring

Follow [MONITORING.md](MONITORING.md) to install the exporter, add its scrape
target to Prometheus, and build panels from the supplied PromQL.

For a visual demonstration, run at `RATE=5` for two minutes, stop, run at
`RATE=100` for two minutes, then stop. Transaction and write rates should rise
and fall. Connections rise while the workload is active; live row counts stay
stable while dead tuples can rise and later fall after vacuum.

The workload uses PostgreSQL's [custom pgbench scripts and rate control](https://www.postgresql.org/docs/17/pgbench.html).
