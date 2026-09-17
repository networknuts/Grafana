# Exporter setup and Grafana panel reference

Data path: PostgreSQL → postgres_exporter (`9187`) → your existing Prometheus → Grafana.
The setup below assumes a Linux VM with PostgreSQL and Prometheus running
directly on the same host. Remote/container networking differences are noted below.

## Install postgres_exporter

First, create a dedicated monitoring login as a database administrator:

```bash
sudo -u postgres psql -d myapp_db
```

At the psql prompt (create the role once; skip CREATE if it already exists):

```sql
CREATE ROLE postgres_exporter LOGIN;
\password postgres_exporter
GRANT pg_monitor TO postgres_exporter;
GRANT CONNECT ON DATABASE myapp_db TO postgres_exporter;
GRANT USAGE ON SCHEMA db_demo TO postgres_exporter;
\q
```

Run the seed before granting schema usage. No application-table SELECT grant
is needed for these statistics panels. `pg_monitor` supplies monitoring access.
The [exporter documentation](https://github.com/prometheus-community/postgres_exporter/blob/v0.20.1/README.md)
documents this non-superuser approach and split credential environment variables.

Download the [v0.20.1 release](https://github.com/prometheus-community/postgres_exporter/releases/tag/v0.20.1)
(Linux AMD64 or ARM64) and verify its release checksum:

```bash
(
set -e
VERSION=0.20.1
case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) echo 'Choose a matching binary from the release page'; exit 1 ;;
esac
mkdir -p exporter-download
cd exporter-download
ARCHIVE="postgres_exporter-${VERSION}.linux-${ARCH}.tar.gz"
BASE="https://github.com/prometheus-community/postgres_exporter/releases/download/v${VERSION}"
curl -fLO "$BASE/$ARCHIVE"
curl -fLO "$BASE/sha256sums.txt"
awk -v file="$ARCHIVE" '$2 == file || $2 == "*" file' sha256sums.txt > selected.sha256
sha256sum -c selected.sha256
tar -xzf "$ARCHIVE"
sudo install -m 0755 "postgres_exporter-${VERSION}.linux-${ARCH}/postgres_exporter" /usr/local/bin/postgres_exporter
cd ..
)
```

Run in a separate Bash terminal (or a tmux session to keep it alive after disconnect):

```bash
export DATA_SOURCE_URI='localhost:5432/myapp_db?sslmode=disable'
export DATA_SOURCE_USER='postgres_exporter'
read -rsp 'Exporter database password: ' DATA_SOURCE_PASS; echo
export DATA_SOURCE_PASS
postgres_exporter --web.listen-address=127.0.0.1:9187
```

Keep this process running during the demo. It does not automatically start at
boot. The disabled SSL setting above is for this loopback database connection.
Connecting the exporter to **myapp_db** matters: per-table collectors inspect
the connected database. These panels use default collectors; no extensions or
PostgreSQL restart are required.

In another terminal, verify the endpoint:

```bash
curl -fsS http://127.0.0.1:9187/metrics | grep -E '^pg_(up|stat_database_numbackends|stat_user_tables_n_dead_tup|database_size_bytes)'
```

Expect `pg_up 1` (possibly with labels), database metrics for `myapp_db`, and
table metrics for `db_demo`. If connection fails, test the login with
`psql -h localhost -U postgres_exporter -d myapp_db`; check exporter logs and
your existing `pg_hba.conf` authentication rules.

## Add the Prometheus scrape job

Append this job under the existing `scrape_configs` in your Prometheus config.
Do not replace your existing jobs or add a second top-level `scrape_configs` key.

```yaml
scrape_configs:
  # ... existing jobs ...
  - job_name: postgres
    scrape_interval: 15s
    scrape_timeout: 10s
    static_configs:
      - targets: ['127.0.0.1:9187']
```

Validate with `promtool check config /etc/prometheus/prometheus.yml` (adjust the
path to your installation), then reload or restart your existing Prometheus
service. For a systemd installation, for example:

```bash
sudo systemctl restart prometheus
```

Check the Prometheus Targets page for job `postgres`, then query
`up{job="postgres"}` and `pg_up{job="postgres"}`. Both should be `1`.
`up` verifies scraping; `pg_up` verifies the exporter's database connection.

If Prometheus is on another VM, bind the exporter to the database VM's private
IP instead of `127.0.0.1`, use that private IP in `targets`, and allow TCP 9187
from the Prometheus host. If Prometheus runs in a container, `127.0.0.1` refers
to that container: use a reachable host address or Linux host networking.
PostgreSQL can continue listening only on localhost when the exporter runs on
the database VM.

## Grafana panels

Select your existing Prometheus datasource. These queries assume the job is
named `postgres`. If you have multiple targets, add an `instance="host:9187"`
filter consistently, or keep separate series using the instance label.
Use a 15-second dashboard refresh and start with the last 15 minutes. Set the
datasource scrape interval/minimum step to 15 seconds so `$__rate_interval`
works correctly. In the Prometheus UI, replace `$__rate_interval` with `1m`.

### Core panels

| Panel | PromQL | Meaning | Best visualization / unit |
|---|---|---|---|
| Exporter reachable | `up{job="postgres"}` | Prometheus can scrape the exporter; 1=yes, 0=failed. | Stat, value mappings 1=UP and 0=DOWN; no data=UNKNOWN. |
| Database reachable | `pg_up{job="postgres"}` | The exporter can connect to PostgreSQL. This is server availability, not a per-database series. | Stat, same mappings. |
| Database connections | `pg_stat_database_numbackends{job="postgres",datname="myapp_db"}` | Current connections, including idle sessions. | Time series, connections; optional Stat for latest value. |
| Committed transactions/sec | `rate(pg_stat_database_xact_commit{job="postgres",datname="myapp_db"}[$__rate_interval])` | Transaction throughput; includes reads, writes, and monitoring activity. | Time series, transactions/sec. |
| Rollbacks/sec | `rate(pg_stat_database_xact_rollback{job="postgres",datname="myapp_db"}[$__rate_interval])` | Aborted or explicitly rolled-back transactions. | Time series, transactions/sec. |
| Rows inserted/sec | `rate(pg_stat_database_tup_inserted{job="postgres",datname="myapp_db"}[$__rate_interval])` | Row inserts across the database. | Time series, rows/sec. |
| Rows updated/sec | `rate(pg_stat_database_tup_updated{job="postgres",datname="myapp_db"}[$__rate_interval])` | Row updates across the database. | Same panel as inserts/deletes, separate line. |
| Rows deleted/sec | `rate(pg_stat_database_tup_deleted{job="postgres",datname="myapp_db"}[$__rate_interval])` | Row deletes across the database. | Same panel as inserts/updates, separate line. |
| Rows fetched/sec | `rate(pg_stat_database_tup_fetched{job="postgres",datname="myapp_db"}[$__rate_interval])` | Live rows fetched by index scans; a read-activity signal. | Time series, rows/sec. |
| Database size | `pg_database_size_bytes{job="postgres",datname="myapp_db"}` | Database storage footprint. | Time series with bytes (IEC); optional Stat for latest size. |
| Deadlocks in last 5 minutes | `increase(pg_stat_database_deadlocks{job="postgres",datname="myapp_db"}[5m])` | Detected deadlock events over a rolling window. | Time series as bars; unit count. Healthy demo should stay at zero. |
| Temporary-file writes/sec | `rate(pg_stat_database_temp_bytes{job="postgres",datname="myapp_db"}[$__rate_interval])` | Bytes written to temporary files, often from sorts/hash operations spilling. | Time series, bytes/sec. |

Counter names and labels match the exporter's
[database statistics collector](https://github.com/prometheus-community/postgres_exporter/blob/v0.20.1/collector/pg_stat_database.go)
and [database size collector](https://github.com/prometheus-community/postgres_exporter/blob/v0.20.1/collector/pg_database.go).

### Buffer cache hit ratio

Use a **Gauge, percent (0–100)** for the current value or a **Time series** to
show changes:

```promql
100 *
rate(pg_stat_database_blks_hit{job="postgres",datname="myapp_db"}[$__rate_interval])
/
(
  rate(pg_stat_database_blks_hit{job="postgres",datname="myapp_db"}[$__rate_interval])
  + rate(pg_stat_database_blks_read{job="postgres",datname="myapp_db"}[$__rate_interval])
)
```

This measures PostgreSQL buffer hits relative to hits plus block reads. It
does not include the OS cache; a block read need not cause physical disk I/O.
When no blocks are accessed, the ratio is undefined; show no value rather
than mapping that state to 0% or 100%. Near 100% is expected for this small demo.

### Table activity and vacuum

These queries isolate the demo tables. Use legend `{{relname}}` (and
`{{instance}}` when monitoring several targets).

| Panel | PromQL | Meaning | Best visualization / unit |
|---|---|---|---|
| Live rows by table | `pg_stat_user_tables_n_live_tup{job="postgres",datname="myapp_db",schemaname="db_demo"}` | Estimated live rows, not an exact count. | Bar gauge, rows; instant query. |
| Dead rows by table | `pg_stat_user_tables_n_dead_tup{job="postgres",datname="myapp_db",schemaname="db_demo"}` | Estimated old row versions awaiting cleanup. | Time series, rows. |
| Index scans/sec | `rate(pg_stat_user_tables_idx_scan{job="postgres",datname="myapp_db",schemaname="db_demo"}[$__rate_interval])` | Index scan activity by table. | Time series, scans/sec. |
| Sequential scans/sec | `rate(pg_stat_user_tables_seq_scan{job="postgres",datname="myapp_db",schemaname="db_demo"}[$__rate_interval])` | Sequential scan activity; not inherently a problem on small tables. | Time series, scans/sec. |
| Autovacuums in last 15 minutes | `increase(pg_stat_user_tables_autovacuum_count{job="postgres",datname="myapp_db",schemaname="db_demo"}[15m])` | Completed automatic vacuums over a rolling window. | Time series as bars, count. |

For demo-only writes, use `rate(pg_stat_user_tables_n_tup_ins{job="postgres",datname="myapp_db",schemaname="db_demo"}[$__rate_interval])`
and substitute `n_tup_upd` / `n_tup_del` for updates/deletes. These produce
separate series per table. The names and labels are from the
[table statistics collector](https://github.com/prometheus-community/postgres_exporter/blob/v0.20.1/collector/pg_stat_user_tables.go).

### Interpretation

- Use `rate()` for cumulative counters and raw values for gauges such as
  connections, size, and live/dead rows. Do not graph raw lifetime counters as
  current throughput. `increase()` uses extrapolation and may produce fractions.
- Rows/sec is not queries/sec. In particular, `tup_returned` includes rows
  scanned and index entries returned; it is not the number of rows delivered
  to the application. Do not add it to `tup_fetched` as a query-count estimate.
- Statistics can lag activity briefly. Allow at least four scrapes before
  interpreting rates. Database-wide panels include exporter queries and any
  other applications using this database.
- This workload should show steady insert/update/delete rates, high buffer
  cache hits, and near-zero rollbacks, deadlocks, and temp-file writes. Vacuum
  panels may take several minutes to change.
- CPU, RAM and host disk utilization require node_exporter or another host
  metrics source. These PostgreSQL metrics do not provide query p95/p99 latency.
  pgbench prints workload latency locally; application instrumentation is
  needed for latency percentiles in Grafana.

PostgreSQL documents the underlying counters, estimates and caching behavior in
[the cumulative statistics reference](https://www.postgresql.org/docs/current/monitoring-stats.html).
