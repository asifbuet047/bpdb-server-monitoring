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

### Implemented Now vs. Optional Future Enhancements

- **Implemented now:** Prometheus scraping (self, Node Exporter, cAdvisor), 7-day TSDB retention, staging alert rule definitions evaluated in Prometheus, Grafana with auto-provisioned Prometheus datasource and Host/Container dashboards, SSH-tunnel access model, operational scripts.
- **Not implemented yet (optional future enhancements):**
  - External alert notification delivery (requires **Alertmanager** or configuring **Grafana Alerting** contact points for Email/Slack/Telegram).
  - Database-internal metrics (requires **PostgreSQL Exporter**; see [Section 16](#16-adding-postgresql-exporter-later)).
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
│   └── container-overview.json               # Per-container CPU, RAM, network, FS dashboard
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

## 16. Adding PostgreSQL Exporter Later (Optional Future Enhancement)

PostgreSQL Exporter is **not** included in this initial deployment, but can be added later without redesigning the stack:

1. **Create a dedicated read-only monitoring role in PostgreSQL** (never reuse the application superuser):
   ```sql
   CREATE USER postgres_exporter WITH PASSWORD '<strong-password>';
   GRANT pg_monitor TO postgres_exporter;
   ```
2. **Attach PostgreSQL Exporter to both `bpdb_monitoring` and the existing PostgreSQL Docker network** (marked `external: true` in `compose.yaml`) so it can query PostgreSQL internally without exposing PostgreSQL or the exporter publicly.
3. **Supply the DSN via `.env`** (`DATA_SOURCE_URI` / `DATA_SOURCE_USER` / `DATA_SOURCE_PASS`) using a pinned `prometheuscommunity/postgres-exporter:<version>` image.
4. **Add a scrape job** in `prometheus/prometheus.yml`:
   ```yaml
   - job_name: "postgres-exporter"
     static_configs:
       - targets: ["postgres-exporter:9187"]
         labels:
           service: "postgres-exporter"
   ```
5. **Provision a PostgreSQL dashboard JSON** in `dashboards/` and run `./scripts/deploy.sh`.
