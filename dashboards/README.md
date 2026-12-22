# Grafana Dashboards

This directory contains version-controlled Grafana dashboard JSON definitions that are automatically provisioned into the **BPDB Monitoring** folder by [dashboards.yml](../grafana/provisioning/dashboards/dashboards.yml).

## Included Dashboards

| File | Dashboard Title | Data Source | Primary Metrics |
| --- | --- | --- | --- |
| [host-overview.json](host-overview.json) | BPDB Staging — Host Overview | `prometheus` (`prom/node-exporter:v1.13.1`) | CPU utilization & breakdown, logical CPU count, available/used memory, filesystem free space, disk I/O throughput, and host network traffic |
| [container-overview.json](container-overview.json) | BPDB Staging — Container Overview | `prometheus` (`ghcr.io/google/cadvisor:v0.61.1`) | Running container count, per-container CPU cores, working-set memory, memory limit ratio, container network I/O, and container filesystem usage |
| [postgres-overview.json](postgres-overview.json) | BPDB Staging — PostgreSQL Overview | `prometheus` (`prometheuscommunity/postgres-exporter:v0.21.1`) | PostgreSQL connectivity (`pg_up`), exporter scrape status (`up`), active & max connections, commit/rollback rates, deadlocks, and database size |

## Design & Provenance

- Both dashboards were authored directly for this repository targeting **Prometheus v3.13.x**, **Grafana 13.4.x**, **Node Exporter v1.13.x**, and **cAdvisor v0.61.x**.
- Every panel explicitly references the provisioned Prometheus datasource UID `prometheus` (defined in [prometheus.yml](../grafana/provisioning/datasources/prometheus.yml)).
- Provisioned dashboards are mounted read-only (`./dashboards:/var/lib/grafana/dashboards:ro`) with `allowUiUpdates: false` so Git remains the single source of truth.

## Adding or Updating Dashboards

1. To modify an existing dashboard or add a community dashboard (such as Grafana Labs Node Exporter Full):
   - Export the dashboard JSON (with external datasource UID normalized to `"prometheus"`).
   - Save the `.json` file in this directory (`dashboards/`).
   - Commit the change to Git and pull it on the staging server.
2. Grafana automatically reloads files in `/var/lib/grafana/dashboards` every 30 seconds (no container restart required).
