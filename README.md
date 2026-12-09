# Server Monitoring Dashboard

[![AWS EC2](https://img.shields.io/badge/AWS-EC2-FF9900?style=for-the-badge&logo=amazon-aws&logoColor=white)](https://aws.amazon.com/ec2/)
[![Node Exporter](https://img.shields.io/badge/Node_Exporter-Linux_Metrics-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](https://github.com/prometheus/node_exporter)
[![Prometheus](https://img.shields.io/badge/Prometheus-Metrics-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](https://prometheus.io/)
[![Grafana](https://img.shields.io/badge/Grafana-Dashboard-F46800?style=for-the-badge&logo=grafana&logoColor=white)](https://grafana.com/)

Real-time Linux server monitoring stack deployed on an **AWS EC2** (Ubuntu) instance using **Node Exporter**, **Prometheus**, and **Grafana** to expose host telemetry, scrape time-series metrics, and visualize system performance.

---

## Architecture

![Architecture](docs/images/Architecture.excalidraw.svg)

## 🏗️ Monitoring Flow

```mermaid
flowchart LR
    EC2["AWS EC2 Linux Host (Node Exporter :9100)"] -->|"Scrapes /metrics at regular intervals"| Prom["Prometheus Server (TSDB & PromQL :9090)"]
    Prom -->|"Configured as Data Source"| Graf["Grafana Web UI (Dashboards :3000)"]
```

---

## Metrics Dashboard

![Dashboard](docs/images/Linkedin-Dashbaord.jpg)

---

## 🔐 EC2 Security Group Ports

Ensure the EC2 Security Group allows inbound TCP access on the ports below (restrict source CIDRs to your IP in production):

| Service           |  Port  | Endpoint                              | Purpose                                         |
| :---------------- | :----: | :------------------------------------ | :---------------------------------------------- |
| **Node Exporter** | `9100` | `http://<ec2-public-ip>:9100/metrics` | Exposes raw Linux kernel and OS metrics         |
| **Prometheus**    | `9090` | `http://<ec2-public-ip>:9090`         | Web UI, target status, and PromQL query console |
| **Grafana**       | `3000` | `http://<ec2-public-ip>:3000`         | Visualization web interface and dashboards      |

---

## ⚡ Automated Setup (`scripts/install.sh`)

To automate deployment on future Ubuntu/Debian EC2 instances, run [scripts/install.sh](scripts/install.sh) directly from GitHub or after cloning the repository:

### One-Line Remote Execution (`curl | bash`)

```bash
# All-in-one setup on a single EC2 instance (Node Exporter + Prometheus + Grafana OSS)
curl -fsSL https://raw.githubusercontent.com/Pratik02-07/Server-Monitoring-Dashboard/main/scripts/install.sh | bash

# Pass script flags using `bash -s --` (e.g., Node Exporter only on a target EC2)
curl -fsSL https://raw.githubusercontent.com/Pratik02-07/Server-Monitoring-Dashboard/main/scripts/install.sh | bash -s -- --node-only

# Dedicated monitoring EC2 scraping multiple target nodes
curl -fsSL https://raw.githubusercontent.com/Pratik02-07/Server-Monitoring-Dashboard/main/scripts/install.sh | bash -s -- --monitoring-only --targets 10.0.1.10:9100,10.0.1.11:9100
```

### Local Execution (After Cloning)

```bash
chmod +x scripts/install.sh

# All-in-one setup on a single EC2 instance (Node Exporter + Prometheus + Grafana OSS)
./scripts/install.sh

# Target EC2 instance only (installs and enables Node Exporter on :9100)
./scripts/install.sh --node-only

# Dedicated monitoring EC2 scraping multiple target nodes
./scripts/install.sh --monitoring-only --targets 10.0.1.10:9100,10.0.1.11:9100

# Optional: auto-provision Prometheus as Grafana's default data source
./scripts/install.sh --provision-datasource

# View all options (--scrape-interval, --grafana-edition, --grafana-channel)
./scripts/install.sh --help
```

---

## 🚀 Manual Implementation Walkthrough

### 1. Install & Verify Node Exporter

Update the package index, install `prometheus-node-exporter`, enable it on boot, and verify it is listening on port `9100`:

```bash
sudo apt update
sudo apt install prometheus-node-exporter -y

sudo systemctl enable prometheus-node-exporter
sudo systemctl status prometheus-node-exporter

sudo ss -tulnp | grep 9100
```

Verify the exposed metrics endpoint in your browser at:

```text
http://<ec2-public-ip>:9100/metrics
```

![Node Exporter metrics endpoint](docs/images/node-exporter.png)

---

### 2. Install, Configure & Query Prometheus

Install Prometheus, start and enable the systemd service, and check its status:

```bash
sudo apt install prometheus -y
sudo systemctl start prometheus
sudo systemctl enable prometheus
sudo systemctl status prometheus
```

Open the Prometheus configuration file and ensure `scrape_configs` includes both Prometheus (`localhost:9090`) and Node Exporter (`localhost:9100`):

```bash
sudo nano /etc/prometheus/prometheus.yml
```

```yaml
scrape_configs:
  - job_name: "prometheus"
    static_configs:
      - targets: ["localhost:9090"]

  - job_name: "node"
    static_configs:
      - targets: ["localhost:9100"]
```

If you modified `prometheus.yml`, restart Prometheus to apply changes:

```bash
sudo systemctl restart prometheus
```

Access the Prometheus UI at `http://<ec2-public-ip>:9090` and verify target health and `node_*` metrics using PromQL:

1. **Target Health (`up`)** — Confirms both `job="prometheus"` (`localhost:9090`) and `job="node"` (`localhost:9100`) return `1`:

   ![Prometheus up query](docs/images/prometheus-metrics-up.png)

2. **Available Memory (`node_memory_MemAvailable_bytes`)** — Tracks available system RAM over time:

   ![Prometheus node_memory_MemAvailable_bytes graph](docs/images/prometheus-metrics-mem-available.png)

3. **Filesystem Capacity (`node_filesystem_size_bytes`)** — Inspects mounted disk and filesystem sizes (`/`, `/tmp`, `/boot/efi`):

   ![Prometheus node_filesystem_size_bytes graph](docs/images/prometheus-metrics-file-system.png)

---

### 3. Install & Start Grafana

Following the official [Grafana Debian/Ubuntu APT installation guide](https://grafana.com/docs/grafana/latest/setup-grafana/installation/debian/) (7 steps):

```bash
# 1. Install prerequisite packages
sudo apt-get install -y apt-transport-https wget gnupg

# 2. Import the GPG key
sudo mkdir -p /etc/apt/keyrings
sudo wget -O /etc/apt/keyrings/grafana.asc https://apt.grafana.com/gpg-full.key
sudo chmod 644 /etc/apt/keyrings/grafana.asc

# 3. Add the Grafana APT repository for stable releases
echo "deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com stable main" | sudo tee -a /etc/apt/sources.list.d/grafana.list

# 4. (Optional) Add the repository for beta releases — skip if using stable
# echo "deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com beta main" | sudo tee -a /etc/apt/sources.list.d/grafana.list

# 5. Update the list of available packages
sudo apt-get update

# 6. Install Grafana OSS
sudo apt-get install -y grafana

# 7. (Alternative) Install Grafana Enterprise instead of OSS
# sudo apt-get install -y grafana-enterprise
```

Start, enable, and verify the Grafana service:

```bash
sudo systemctl start grafana-server
sudo systemctl enable grafana-server
sudo systemctl status grafana-server
```

Access Grafana in your browser and connect Prometheus (`http://localhost:9090`) as a data source to build real-time monitoring dashboards:

```text
http://<ec2-public-ip>:3000/
```

![Grafana Web UI](docs/images/Grafana.png)

---

## 📊 Monitored Metrics

| Category              | Example Metric / Signal                | Purpose                                                            |
| :-------------------- | :------------------------------------- | :----------------------------------------------------------------- |
| **Target Health**     | `up`                                   | Confirms scrape targets (`prometheus`, `node`) are reachable (`1`) |
| **Memory Usage**      | `node_memory_MemAvailable_bytes`       | Tracks available RAM and memory pressure                           |
| **Disk & Filesystem** | `node_filesystem_size_bytes`           | Monitors filesystem sizes across mountpoints                       |
| **CPU & System Load** | `node_cpu_seconds_total`, `node_load1` | Tracks CPU utilization and overall system load                     |

---

## ⚖️ Prometheus vs. Grafana (Detailed Comparison)

Although Prometheus and Grafana are often deployed together, they solve **different layers** of the observability stack and complement rather than replace each other.

| Dimension                  | Prometheus                                                                                          | Grafana                                                                                                                                |
| :------------------------- | :-------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------- |
| **Primary Role**           | Metrics collection, scraping, storage, and alerting engine                                          | Unified visualization, analytics, and dashboarding platform                                                                            |
| **Architecture**           | Pull-based monitoring system with a built-in Time-Series Database (TSDB)                            | Stateless visualization layer that connects to external data sources                                                                   |
| **Data Collection**        | Actively scrapes HTTP `/metrics` endpoints (e.g., Node Exporter on `:9100`) at configured intervals | Does **not** scrape or store raw metrics; queries data from backends on demand                                                         |
| **Storage**                | Stores time-series data locally (metric name + key-value labels + timestamp + float64 value)        | Stores dashboard JSON, user permissions, data source configs, and alert rules (SQLite/Postgres/MySQL)                                  |
| **Data Sources Supported** | Prometheus targets, exporters, Pushgateway, and remote-write compatible sources                     | Prometheus, Loki, Tempo, AWS CloudWatch, Elasticsearch, InfluxDB, PostgreSQL, MySQL, and many more                                     |
| **Query Language**         | **PromQL** (built specifically for time-series math, aggregations, rates, and histograms)           | Uses each connected data source's native query language (PromQL, LogQL, SQL, etc.) via a unified UI and visual query builder           |
| **Visualization**          | Basic built-in Graph/Console expression browser mainly for quick ad-hoc queries and debugging       | Rich interactive dashboards: time-series charts, gauges, stat cards, heatmaps, tables, variables, annotations, and community templates |
| **Alerting**               | Evaluates PromQL alert rules and delegates routing, grouping, and deduplication to **Alertmanager** | Built-in **Grafana Alerting** across multiple data sources with notification channels (Slack, email, PagerDuty, webhooks)              |
| **Default Port**           | `9090`                                                                                              | `3000`                                                                                                                                 |

### How They Work Together

1. **Node Exporter (`:9100`)** collects Linux OS metrics and exposes them at `/metrics`.
2. **Prometheus (`:9090`)** pulls those metrics on a regular schedule, stores them in its TSDB, and evaluates PromQL queries.
3. **Grafana (`:3000`)** connects to Prometheus as a data source, executes PromQL queries behind the scenes, and renders them into real-time operational dashboards.

---

## 🛠️ Technologies Used

| Technology         | Role                                                                                |
| :----------------- | :---------------------------------------------------------------------------------- |
| **AWS EC2**        | Cloud compute instance hosting the monitored Linux environment and monitoring stack |
| **Ubuntu / Linux** | Host operating system monitored via Node Exporter                                   |
| **Node Exporter**  | Exposes kernel, CPU, memory, and filesystem metrics on port `9100`                  |
| **Prometheus**     | Time-series metrics scraper and storage engine on port `9090`                       |
| **Grafana**        | Real-time dashboard and visualization platform on port `3000`                       |

---

## 💡 Key Learnings

- Configured end-to-end Linux host telemetry on AWS EC2 using `prometheus-node-exporter`, Prometheus, and Grafana.
- Verified service listening sockets (`ss -tulnp | grep 9100`), systemd unit management, and Prometheus scrape targets in `/etc/prometheus/prometheus.yml`.
- Executed PromQL queries (`up`, `node_memory_MemAvailable_bytes`, `node_filesystem_size_bytes`) to validate live metric ingestion before visualization.
- Understood the clear architectural separation between **Prometheus** (pull-based collection, TSDB storage, PromQL) and **Grafana** (multi-source querying and dashboard visualization).
