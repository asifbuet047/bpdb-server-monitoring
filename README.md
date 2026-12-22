# BPDB Staging Server Monitoring Stack

A standalone, security-hardened Docker Compose monitoring stack for the **Bangladesh Power Development Board (BPDB)** Ubuntu staging server (8 CPU cores, 32 GB RAM, running Laravel, Nginx, PostgreSQL, and supporting Docker services).

This repository deploys as an isolated Docker Compose project (`bpdb-monitoring`) and **never modifies, stops, or recreates** existing application containers.

---

## 1. Architecture and Component Responsibilities

```mermaid
flowchart LR
  Admin["Admin Workstation\n(Windows PowerShell)\nSSH Tunnel"]
  subgraph UbuntuHost["Ubuntu Staging Server"]
    subgraph Loopback["Host Loopback (127.0.0.1 only)"]
      GPort["127.0.0.1:3000"]
      PPort["127.0.0.1:9090"]
    end
    subgraph MonNet["Dedicated Bridge: bpdb_monitoring (172.30.250.0/24)"]
      Grafana["Grafana 13.4.0\nDashboards & Auth"]
      Prom["Prometheus v3.13.7\n15s Scrape / 7d TSDB"]
      cAdv["cAdvisor v0.61.1\nContainer Metrics"]
    end
    NodeExp["Node Exporter v1.13.1\n(network_mode: host, pid: host)\nBound only to 172.30.250.1:9100"]
  end

  Admin -->|"ssh -L 3000:127.0.0.1:3000"| GPort --> Grafana
  Admin -->|"ssh -L 9090:127.0.0.1:9090"| PPort --> Prom
  Grafana -->|"http://prometheus:9090"| Prom
  Prom -->|"http://cadvisor:8080/metrics"| cAdv
  Prom -->|"http://node-exporter:9100/metrics\n(extra_hosts -> 172.30.250.1)"| NodeExp
```

| Service | Pinned Image | Responsibility | Network & Exposure |
| --- | --- | --- | --- |
| **Prometheus** | `prom/prometheus:v3.13.7` (LTS) | Scrapes metrics every 15s, evaluates alert rules, stores 7 days of TSDB data | `bpdb_monitoring` bridge; UI bound strictly to `127.0.0.1:9090` |
| **Grafana** | `grafana/grafana:13.4.0` | Visualization, provisioned Prometheus datasource & dashboards, authenticated UI | `bpdb_monitoring` bridge; UI bound strictly to `127.0.0.1:3000` |
| **Node Exporter** | `prom/node-exporter:v1.13.1` | Host CPU, RAM, filesystems, disk I/O, and physical NIC metrics | `network_mode: host` + `pid: host` (required for host `/proc/net/dev`), listening **only** on `172.30.250.1:9100` |
| **cAdvisor** | `ghcr.io/google/cadvisor:v0.61.1` | Per-container CPU, memory, network, and filesystem metrics | `bpdb_monitoring` bridge only; **no host ports published** |
| **PostgreSQL Exporter** | `prometheuscommunity/postgres-exporter:v0.21.1` | PostgreSQL connectivity, connections, transactions, rollbacks, deadlocks, and database size metrics | `bpdb_monitoring` + external PostgreSQL Docker network; **no host ports published** (internal port `9187` only) |

### Implemented Now vs. Optional Future Enhancements

- **Implemented now:** Prometheus scraping (self, Node Exporter, cAdvisor, PostgreSQL Exporter), 7-day TSDB retention, staging alert rule definitions evaluated in Prometheus, Grafana with auto-provisioned Prometheus datasource and Host/Container/PostgreSQL dashboards, SSH-tunnel access model, operational scripts.
- **Not implemented yet (optional future enhancements):**
  - External alert notification delivery (requires **Alertmanager** or configuring **Grafana Alerting** contact points for Email/Slack/Telegram).
  - Application-level metrics (Laravel/PHP-FPM/Nginx exporters).

---

## 2. Prerequisites and Minimum Permissions

On the Ubuntu staging server:

- **Ubuntu Linux** (20.04 / 22.04 / 24.04 LTS) with **Docker Engine** and **Docker Compose v2+** (`docker compose version`).
- **Git** and **OpenSSL** (for password generation).
- **Administrator account** with membership in the `docker` group (or `sudo` privileges) and SSH access.
- **Confirm CPU topology** (physical cores vs. logical threads) before setting CPU alert thresholds:
  ```bash
  lscpu | grep -E 'Model name|Socket|Core|Thread|CPU\(s\):'
  ```
- **Confirm no subnet conflict** with the default monitoring bridge (`172.30.250.0/24`):
  ```bash
  ip route
  docker network ls
  ```
  If `172.30.250.0/24` overlaps with any existing LAN or Docker route, set a different `MONITORING_SUBNET` and `MONITORING_GATEWAY` in `.env`.

---

## 3. Repository Structure

```text
bpdb-server-monitoring/
├── compose.yaml                              # Isolated bpdb-monitoring Compose stack
├── .env.example                              # Template for local .env (no real secrets)
├── .gitignore                                # Excludes .env, secrets, overrides, backups, data
├── README.md                                 # Operations and security runbook
├── prometheus/
│   ├── prometheus.yml                        # 15s scrape config & rule_files reference
│   └── rules/
│       └── monitoring-alerts.yml             # Conservative staging alert rules
├── grafana/
│   └── provisioning/
│       ├── datasources/
│       │   └── prometheus.yml                # Default Prometheus datasource (uid: prometheus)
│       └── dashboards/
│           └── dashboards.yml                # Auto-provisions JSON files from dashboards/
├── dashboards/
│   ├── README.md                             # Dashboard provenance and maintenance guide
│   ├── host-overview.json                    # Host CPU, RAM, disk, I/O, network dashboard
│   ├── container-overview.json               # Per-container CPU, RAM, network, FS dashboard
│   └── postgres-overview.json                # PostgreSQL availability, connections, xacts, size
└── scripts/
    ├── validate.sh                           # Pre-flight config, env, YAML, JSON validation
    ├── deploy.sh                             # Non-destructive pull & deploy of this stack only
    ├── status.sh                             # Container status, health checks, local endpoints
    └── logs.sh                               # Safe log viewer for monitoring services
```

---

## 4. Initial Installation on Ubuntu

1. **Clone the repository** into a dedicated administrative directory (separate from application code):
   ```bash
   sudo mkdir -p /opt/bpdb-server-monitoring
   sudo chown "$USER":"$USER" /opt/bpdb-server-monitoring
   git clone <YOUR_GIT_REPO_URL> /opt/bpdb-server-monitoring
   cd /opt/bpdb-server-monitoring
   ```
2. **Ensure operational scripts are executable:**
   ```bash
   chmod +x scripts/*.sh
   ```
3. **If UFW firewall is enabled on Ubuntu**, allow Prometheus containers on the dedicated monitoring bridge (`172.30.250.0/24`) to reach Node Exporter on the bridge gateway (`172.30.250.1:9100`):
   ```bash
   sudo ufw status
   # Only run the line below if UFW is active:
   sudo ufw allow from 172.30.250.0/24 to 172.30.250.1 port 9100 proto tcp comment 'Prometheus scrape Node Exporter'
   ```
   *(This rule allows only the internal `bpdb_monitoring` Docker bridge to reach port 9100; port 9100 remains unreachable from the public NIC.)*

---

## 5. Creating the Local `.env` Securely

1. Copy the template and lock down file permissions **before** inserting credentials:
   ```bash
   cp .env.example .env
   chmod 600 .env
   ```
2. Generate a strong random Grafana administrator password (32 random bytes):
   ```bash
   openssl rand -base64 32
   ```
3. Edit `.env` (`nano .env`) and set:
   - `GF_SECURITY_ADMIN_USER` (non-default admin username, e.g., `bpdb_admin`)
   - `GF_SECURITY_ADMIN_PASSWORD` (paste the generated password)
   - Review `MONITORING_SUBNET`, `MONITORING_GATEWAY`, `GRAFANA_PORT`, `PROMETHEUS_PORT`, and `TZ`.
4. Verify permissions:
   ```bash
   ls -l .env
   # Expected: -rw------- 1 <user> <group> ... .env
   ```

### Secret Rotation Procedure

Grafana initializes its admin password from `GF_SECURITY_ADMIN_PASSWORD` only on first startup (when the `bpdb_monitoring_grafana_data` volume is empty). To rotate the password later:

1. Generate a new password with `openssl rand -base64 32`.
2. Update `GF_SECURITY_ADMIN_PASSWORD` in `.env` (keep `chmod 600 .env`).
3. Apply the new password inside the running Grafana container using `grafana cli` (do not pass the password via shell history; read it from `.env` or enter interactively):
   ```bash
   docker exec -it bpdb-grafana grafana cli admin reset-admin-password --password-from-stdin
   ```
   Paste the new password and press `Ctrl+D`.

---

## 6. Validating the Configuration

Always run validation before deploying or after editing any configuration file:

```bash
./scripts/validate.sh
```

`validate.sh` checks Docker Compose availability, required files, `.env` permissions and credential strength (without printing secret values), Compose syntax/interpolation (`docker compose config --quiet`), YAML syntax (if `yamllint` or `python3`+`PyYAML` is installed), dashboard JSON syntax (`jq` or `python3`), and `promtool` if installed.

---

## 7. Starting and Stopping the Monitoring Project Safely

### Start or Update (Recommended)

```bash
./scripts/deploy.sh
```

This runs `validate.sh`, pulls pinned images, starts/updates **only** the `bpdb-monitoring` project, and prints status.

### Check Status and Logs

```bash
./scripts/status.sh
./scripts/logs.sh --tail 50
./scripts/logs.sh -f prometheus grafana
```

### Stop Without Removing Data

```bash
docker compose stop
```

### Stop and Remove Only Monitoring Containers/Network (Preserves Named Volumes)

```bash
docker compose down
```

> **WARNING:** Never run `docker compose down -v` unless you intentionally want to destroy Prometheus TSDB history and Grafana state. Never run `docker system prune` or `docker volume prune` on the staging host, as it can affect unrelated application resources.

---

## 8. Accessing Grafana and Prometheus via SSH Tunnels (Windows PowerShell)

Neither Grafana nor Prometheus is exposed on public network interfaces. Access them from your Windows workstation using OpenSSH local port forwarding in **Windows PowerShell**.

### Grafana Only (Recommended Daily Access)

```powershell
ssh -N -L 127.0.0.1:3000:127.0.0.1:3000 <ubuntu-user>@<staging-server-ip>
```

Open **http://localhost:3000** in your browser and sign in with `GF_SECURITY_ADMIN_USER` and `GF_SECURITY_ADMIN_PASSWORD`.

### Grafana + Prometheus Simultaneously (Troubleshooting / Target Inspection)

```powershell
ssh -N -L 127.0.0.1:3000:127.0.0.1:3000 -L 127.0.0.1:9090:127.0.0.1:9090 <ubuntu-user>@<staging-server-ip>
```

- Grafana UI: **http://localhost:3000**
- Prometheus UI: **http://localhost:9090**

*(If your server uses a non-default SSH port or a specific private key, add `-p <ssh-port>` and `-i C:\Users\<you>\.ssh\<key>`.)* Press `Ctrl+C` in PowerShell to close the tunnel when finished.

---

## 9. Verifying Prometheus Targets Are UP

1. **Via Browser (with SSH tunnel active):** Open **http://localhost:9090/targets** and verify all three jobs show state **`UP`**:
   - `prometheus` (`127.0.0.1:9090`)
   - `node-exporter` (`node-exporter:9100`)
   - `cadvisor` (`cadvisor:8080`)
2. **Via Ubuntu Server CLI:**
   ```bash
   curl -s http://127.0.0.1:9090/api/v1/targets | python3 -m json.tool | grep -E '"job"|"health"|"lastError"'
   ```
3. **Verify Alert Rules Loaded:** Open **http://localhost:9090/alerts** to confirm the `bpdb_monitoring_targets`, `bpdb_host_resources`, and `bpdb_container_resources` rule groups are active.

---

## 10. Example PromQL Queries

Use these in Prometheus (**http://localhost:9090/graph**) or Grafana Explore:

- **Host CPU Utilization (%):**
  ```promql
  100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)
  ```
- **Host Available Memory (%):**
  ```promql
  (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100
  ```
- **Host Filesystem Free Space (% by mountpoint):**
  ```promql
  (node_filesystem_avail_bytes{fstype!~"tmpfs|fuse\\.lxcfs|squashfs|vfat"} / node_filesystem_size_bytes{fstype!~"tmpfs|fuse\\.lxcfs|squashfs|vfat"}) * 100
  ```
- **Host Disk Write Throughput (bytes/sec):**
  ```promql
  rate(node_disk_written_bytes_total{device!~"loop.*|ram.*"}[5m])
  ```
- **Host Network Receive Throughput (bytes/sec, non-loopback):**
  ```promql
  rate(node_network_receive_bytes_total{device!~"lo|veth.*"}[5m])
  ```
- **Top 5 Containers by CPU Usage (cores):**
  ```promql
  topk(5, sum by (name) (rate(container_cpu_usage_seconds_total{name!=""}[5m])))
  ```
- **Top 5 Containers by Working Set Memory (MiB):**
  ```promql
  topk(5, sum by (name) (container_memory_working_set_bytes{name!=""}) / 1024 / 1024)
  ```

---

## 11. Persistent Storage and Retention

- **Named Volumes:**
  - `bpdb_monitoring_prometheus_data` (`/prometheus`) — Prometheus TSDB blocks and WAL.
  - `bpdb_monitoring_grafana_data` (`/var/lib/grafana`) — Grafana SQLite database, users, sessions, and UI preferences.
- **Prometheus Retention:** Configured to `7d` (`PROMETHEUS_RETENTION_TIME`) and capped at `10GB` (`PROMETHEUS_RETENTION_SIZE`) so metrics cannot exhaust host disk space. Increase these in `.env` and re-run `./scripts/deploy.sh` if longer history is needed.
- **Repository Isolation:** The repository directory is mounted read-only into containers; no runtime data is written into the Git working tree.

---

## 12. Updating Images and Configuration Through Git

1. Edit pinned image tags in `compose.yaml`, alert rules in `prometheus/rules/monitoring-alerts.yml`, or dashboards in `dashboards/`, then commit and push to Git.
2. On the Ubuntu staging server:
   ```bash
   cd /opt/bpdb-server-monitoring
   git pull --ff-only
   ./scripts/deploy.sh
   ```
3. Verify all targets remain `UP` via `./scripts/status.sh` and Prometheus `/targets`.

---

## 13. Backup and Restore of Named Volumes

### Backup

Create a local backup directory (excluded by `.gitignore`) and archive the volumes cleanly:

```bash
mkdir -p backups
TS="$(date +%Y%m%d-%H%M%S)"

# Stop monitoring containers briefly for a consistent filesystem snapshot
docker compose stop prometheus grafana

docker run --rm \
  -v bpdb_monitoring_prometheus_data:/source:ro \
  -v "$(pwd)/backups":/backup \
  alpine:3.21 tar -czf "/backup/prometheus-data-${TS}.tar.gz" -C /source .

docker run --rm \
  -v bpdb_monitoring_grafana_data:/source:ro \
  -v "$(pwd)/backups":/backup \
  alpine:3.21 tar -czf "/backup/grafana-data-${TS}.tar.gz" -C /source .

docker compose start prometheus grafana
```

### Restore (Example for Grafana)

```bash
docker compose stop grafana

docker run --rm \
  -v bpdb_monitoring_grafana_data:/target \
  -v "$(pwd)/backups":/backup:ro \
  alpine:3.21 sh -c "rm -rf /target/* && tar -xzf /backup/<grafana-backup-file>.tar.gz -C /target"

docker compose start grafana
```

---

## 14. Troubleshooting

| Symptom | Likely Cause | Resolution |
| --- | --- | --- |
| `node-exporter` target shows `context deadline exceeded` | Ubuntu UFW is blocking traffic from `bpdb_monitoring` (`172.30.250.0/24`) to `172.30.250.1:9100` | Add the UFW allow rule from [Section 4](#4-initial-installation-on-ubuntu) and verify `sudo ufw status`. |
| `node-exporter` fails to bind `172.30.250.1:9100` | Subnet overlap or bridge not yet created | Check `ip route` and `docker network inspect bpdb_monitoring`. Change `MONITORING_SUBNET`/`MONITORING_GATEWAY` in `.env` if needed. |
| `cadvisor` fails to start (`Failed to create a Container Manager`) | Missing `/sys/fs/cgroup` mount or `privileged: true` on cgroup v2 Ubuntu | Ensure `compose.yaml` keeps `/sys/fs/cgroup:/sys/fs/cgroup:ro` and `privileged: true`. Check `./scripts/logs.sh cadvisor`. |
| `grafana` exits with permission denied on `/var/lib/grafana` | Volume ownership mismatch | Grafana runs as UID/GID `472:472`. Ensure `bpdb_monitoring_grafana_data` is owned by `472:472`. |
| `prometheus` exits with permission denied on `/prometheus` | Volume ownership mismatch | Prometheus runs as UID/GID `65534:65534`. Ensure `bpdb_monitoring_prometheus_data` is owned by `65534:65534`. |
| Container dashboard shows no data | cAdvisor not yet scraped or container labels filtered | Check `http://localhost:9090/targets` for `cadvisor` health and query `container_last_seen{name!=""}`. |

---

## 15. Security Implications and Trade-Offs

Binding Grafana (`127.0.0.1:3000`) and Prometheus (`127.0.0.1:9090`) to localhost prevents direct remote network access, **but localhost binding alone does not make a stack secure**:

- **cAdvisor (`privileged: true` + host mounts):**
  - On modern Ubuntu (cgroup v2), cAdvisor requires `privileged: true`, `/dev/kmsg`, and read-only mounts of `/`, `/var/run`, `/sys`, `/sys/fs/cgroup`, `/var/lib/docker`, and `/dev/disk` to inspect container cgroups and map container IDs to names.
  - **Risk:** A compromise inside a `privileged: true` container with `/var/run` mounted is equivalent to host root access.
  - **Mitigations applied:** cAdvisor's HTTP port (`8080`) is **never published to the host**; it is reachable only on the internal `bpdb_monitoring` bridge. Root filesystem is `read_only: true` (with `/tmp` tmpfs), and the image is pinned to a specific version (`ghcr.io/google/cadvisor:v0.61.1`).
- **Node Exporter (`network_mode: host`, `pid: host`, `/` mounted `:ro,rslave`):**
  - **Why:** In a bridge network, `/proc/net/dev` inside Linux containers resolves to the container's own network namespace (`eth0`/`lo`), silently hiding the Ubuntu host's real NICs.
  - **Mitigations applied:** Runs with `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, read-only host mounts, and `--web.listen-address=172.30.250.1:9100` so it never listens on public interfaces.
- **Localhost Access Surface:** Any local user or process on the Ubuntu host can reach `127.0.0.1:9090` (Prometheus has no built-in authentication) and `127.0.0.1:3000` (Grafana requires authentication). Restrict SSH access to trusted administrators only.
- **Alert Notifications:** Prometheus alert rules in `prometheus/rules/monitoring-alerts.yml` evaluate conditions locally; adding Alertmanager later should follow the same internal-network-only pattern.

---

## 16. PostgreSQL Monitoring (PostgreSQL Exporter)

### 16.1 What PostgreSQL Exporter Does

`bpdb-postgres-exporter` (`prometheuscommunity/postgres-exporter:v0.21.1`) connects to the existing PostgreSQL instance over its internal Docker network and exposes PostgreSQL health and performance metrics on internal port `9187` (`/metrics`). Prometheus scrapes it every 15 seconds under the `postgres` job, and Grafana visualizes the metrics using the existing provisioned `Prometheus` datasource (`dashboards/postgres-overview.json`).

- **No host ports are published** for PostgreSQL Exporter or PostgreSQL.
- **Network isolation is preserved:** only `postgres-exporter` joins the external PostgreSQL Docker network; Prometheus, Grafana, cAdvisor, and Node Exporter remain isolated on `bpdb_monitoring`.

### 16.2 Required PostgreSQL Permissions

Use a dedicated, least-privilege monitoring role rather than the application or `postgres` superuser:

- **`pg_monitor`** (built-in PostgreSQL 10+ predefined role): grants read-only access to `pg_stat_*` views, `pg_database_size()`, and `pg_settings` needed by the default `postgres_exporter` collectors.
- **No superuser, `CREATEDB`, `CREATEROLE`, or application table `SELECT`/`INSERT`/`UPDATE`/`DELETE` privileges** are required for the default collectors.
- *(Note: If you later enable custom queries or `pg_stat_statements`, grant `CONNECT` on the target database and `EXECUTE`/view access only as needed.)*

### 16.3 Creating the Dedicated Monitoring User

1. Generate a strong random password on the Ubuntu host:
   ```bash
   openssl rand -base64 32
   ```
2. Identify the running PostgreSQL container name (do not assume it):
   ```bash
   docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}'
   ```
3. Connect to PostgreSQL inside that container and create the monitoring role (replace `<pg-container>` and `<strong-password>`):
   ```bash
   docker exec -it <pg-container> psql -U postgres -d postgres
   ```
   ```sql
   CREATE USER postgres_exporter WITH PASSWORD '<strong-password>';
   GRANT pg_monitor TO postgres_exporter;
   ```
   Verify the role is not a superuser:
   ```sql
   \du postgres_exporter
   ```

### 16.4 Identifying the PostgreSQL Docker Network and Service Name

Do not guess the Docker network or hostname. Inspect the running PostgreSQL container:

```bash
# List attached Docker network name(s)
docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' <pg-container>

# Check DNS aliases / service name on that network
docker inspect -f '{{json .NetworkSettings.Networks}}' <pg-container>
```

Use the exact Docker network name for `POSTGRES_DOCKER_NETWORK` and the PostgreSQL container/service DNS alias (e.g., `postgres` or the container name) for `POSTGRES_EXPORTER_URI`.

### 16.5 Configuring Credentials in `.env`

Add or update the following variables in `.env` (never commit `.env` to Git; keep `chmod 600 .env`):

```dotenv
POSTGRES_DOCKER_NETWORK=<actual-postgres-docker-network>
POSTGRES_EXPORTER_URI=<pg-service-or-container>:5432/postgres?sslmode=disable
POSTGRES_EXPORTER_USER=postgres_exporter
POSTGRES_EXPORTER_PASSWORD=<strong-password>
```

*(If your PostgreSQL server enforces TLS on the internal Docker network, use `sslmode=require` instead of `sslmode=disable`.)*

### 16.6 Deploying PostgreSQL Exporter

Validate and deploy non-destructively using the existing scripts:

```bash
./scripts/validate.sh
./scripts/deploy.sh
```

### 16.7 Verifying Reachability, Scraping, and Database Connectivity

1. **Check container health and Prometheus scrape/DB status:**
   ```bash
   ./scripts/status.sh
   ```
2. **Verify Prometheus is scraping the exporter (`up{job="postgres"} == 1`):**
   ```bash
   curl -s --get --data-urlencode 'query=up{job="postgres"}' http://127.0.0.1:9090/api/v1/query
   ```
3. **Verify the exporter can connect to PostgreSQL (`pg_up{job="postgres"} == 1`):**
   ```bash
   curl -s --get --data-urlencode 'query=pg_up{job="postgres"}' http://127.0.0.1:9090/api/v1/query
   ```
4. **Verify via Prometheus Targets UI** (with SSH tunnel active): open **http://localhost:9090/targets** and confirm job `postgres` (`postgres-exporter:9187`) is `UP`.

#### Understanding `up` vs. `pg_up`

- **`up{job="postgres"}`**: indicates whether **Prometheus successfully scraped `postgres-exporter:9187`**. If `0`, the exporter container is down, unhealthy, or unreachable on `bpdb_monitoring`.
- **`pg_up{job="postgres"}`**: indicates whether **`postgres-exporter` successfully connected to PostgreSQL**. If `up == 1` and `pg_up == 0`, the exporter is running, but database connectivity, DNS resolution, `pg_hba.conf`, TLS (`sslmode`), or credentials failed.

### 16.8 Querying PostgreSQL Metrics in Grafana

Open Grafana via SSH tunnel (**http://localhost:3000**), navigate to **Dashboards -> BPDB Monitoring -> BPDB Staging - PostgreSQL Overview**, or run queries in **Explore** using the existing `Prometheus` datasource:

- **Exporter scrape health:** `up{job="postgres"}`
- **PostgreSQL connectivity:** `pg_up{job="postgres"}`
- **Active connections per database:** `pg_stat_database_numbackends{job="postgres"}`
- **Transaction commit rate (5m):** `rate(pg_stat_database_xact_commit{job="postgres"}[5m])`
- **Transaction rollback rate (5m):** `rate(pg_stat_database_xact_rollback{job="postgres"}[5m])`
- **Deadlocks:** `pg_stat_database_deadlocks{job="postgres"}`
- **Database size (bytes):** `pg_database_size_bytes{job="postgres"}`

### 16.9 Troubleshooting

| Symptom | Likely Cause | Resolution |
| --- | --- | --- |
| `docker compose up` fails with `network ... declared as external, but could not be found` | `POSTGRES_DOCKER_NETWORK` in `.env` does not match an existing Docker network | Run `docker network ls` and `docker inspect <pg-container>` to get the exact network name and update `.env`. |
| `up{job="postgres"} == 1` but `pg_up == 0` | Wrong hostname/port in `POSTGRES_EXPORTER_URI`, wrong password, `sslmode` mismatch, or `pg_hba.conf` rejects connection | Inspect exporter logs with `./scripts/logs.sh --tail 50 postgres-exporter` (no credentials are printed). |
| `up{job="postgres"} == 0` | `bpdb-postgres-exporter` container stopped or crashing | Check `docker ps -a` and `./scripts/logs.sh postgres-exporter`. |
| `pg_database_size_bytes` missing or zero for a database | Role lacks `pg_monitor` membership | Verify `GRANT pg_monitor TO postgres_exporter;` was applied. |

### 16.10 Disabling or Removing PostgreSQL Exporter Safely

Stopping or removing the exporter never affects PostgreSQL or application containers:

```bash
# Stop only the exporter container
docker compose stop postgres-exporter

# Or stop and remove only the exporter container
docker compose rm -sf postgres-exporter
```

To permanently remove it from the stack, remove the `postgres-exporter` service and `postgres_network` from `compose.yaml` and the `postgres` scrape job from `prometheus/prometheus.yml`, then run `./scripts/deploy.sh`. Optionally drop the monitoring role in PostgreSQL (`DROP USER postgres_exporter;`).
