#!/usr/bin/env bash
set -Eeuo pipefail

# Reusable Ubuntu/Debian installer for Node Exporter, Prometheus, and Grafana.
# Supports single-host all-in-one setup or split monitoring/target EC2 nodes.

MODE="all"
MODE_EXPLICIT=false
TARGETS_RAW=""
SCRAPE_INTERVAL="15s"
GRAFANA_EDITION="oss"
GRAFANA_CHANNEL="stable"
PROVISION_DATASOURCE=false
APT_UPDATED=false

TMP_FILES=()

cleanup() {
  local f
  for f in "${TMP_FILES[@]:-}"; do
    if [[ -n "$f" && -e "$f" ]]; then
      rm -f "$f"
    fi
  done
}
trap cleanup EXIT

log_info() {
  printf '[INFO] %s\n' "$*"
}

log_warn() {
  printf '[WARN] %s\n' "$*" >&2
}

log_error() {
  printf '[ERROR] %s\n' "$*" >&2
}

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Install and configure Node Exporter, Prometheus, and Grafana on Ubuntu/Debian.

Modes (mutually exclusive, default: --all):
  --all                         Install Node Exporter, Prometheus, and Grafana
  --node-only                   Install and enable only Node Exporter (target node)
  --monitoring-only             Install and configure only Prometheus and Grafana

Prometheus options:
  --targets <list>              Comma-separated Node Exporter targets
                                (e.g. "10.0.1.10:9100,10.0.1.11:9100"; bare hosts
                                default to port 9100)
  --scrape-interval <duration>  Prometheus global scrape interval (default: 15s)

Grafana options:
  --grafana-edition <edition>   Grafana package: oss (default) or enterprise
  --grafana-channel <channel>   Grafana APT repo channel: stable (default) or beta
  --provision-datasource        Auto-provision Prometheus (http://localhost:9090)
                                as the default Grafana data source

Other:
  -h, --help                    Show this help message and exit

Examples:
  # Single EC2 instance (Node Exporter + Prometheus + Grafana OSS)
  ./scripts/install.sh

  # Target EC2 instance (Node Exporter only)
  ./scripts/install.sh --node-only

  # Dedicated monitoring EC2 scraping multiple target nodes
  ./scripts/install.sh --monitoring-only --targets 10.0.1.10:9100,10.0.1.11:9100

  # All-in-one with Grafana Enterprise and auto-provisioned Prometheus data source
  ./scripts/install.sh --grafana-edition enterprise --provision-datasource
EOF
}

set_mode() {
  local requested="$1"
  if [[ "$MODE_EXPLICIT" == true && "$MODE" != "$requested" ]]; then
    log_error "Conflicting mode flags: --$MODE and --$requested cannot be combined."
    exit 1
  fi
  MODE="$requested"
  MODE_EXPLICIT=true
}

require_arg() {
  local flag="$1"
  local value="${2:-}"
  if [[ -z "$value" || "$value" == -* ]]; then
    log_error "Option $flag requires a non-empty argument."
    exit 1
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --all)
        set_mode "all"
        shift
        ;;
      --node-only)
        set_mode "node-only"
        shift
        ;;
      --monitoring-only)
        set_mode "monitoring-only"
        shift
        ;;
      --targets)
        require_arg "$1" "${2:-}"
        TARGETS_RAW="$2"
        shift 2
        ;;
      --targets=*)
        TARGETS_RAW="${1#*=}"
        require_arg "--targets" "$TARGETS_RAW"
        shift
        ;;
      --scrape-interval)
        require_arg "$1" "${2:-}"
        SCRAPE_INTERVAL="$2"
        shift 2
        ;;
      --scrape-interval=*)
        SCRAPE_INTERVAL="${1#*=}"
        require_arg "--scrape-interval" "$SCRAPE_INTERVAL"
        shift
        ;;
      --grafana-edition)
        require_arg "$1" "${2:-}"
        GRAFANA_EDITION="$2"
        shift 2
        ;;
      --grafana-edition=*)
        GRAFANA_EDITION="${1#*=}"
        require_arg "--grafana-edition" "$GRAFANA_EDITION"
        shift
        ;;
      --grafana-channel)
        require_arg "$1" "${2:-}"
        GRAFANA_CHANNEL="$2"
        shift 2
        ;;
      --grafana-channel=*)
        GRAFANA_CHANNEL="${1#*=}"
        require_arg "--grafana-channel" "$GRAFANA_CHANNEL"
        shift
        ;;
      --provision-datasource)
        PROVISION_DATASOURCE=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log_error "Unknown option: $1"
        usage >&2
        exit 1
        ;;
    esac
  done
}

validate_options() {
  if [[ ! "$SCRAPE_INTERVAL" =~ ^[0-9]+(ms|s|m|h|d|w|y)$ ]]; then
    log_error "Invalid --scrape-interval '$SCRAPE_INTERVAL'. Expected format like 15s, 1m, 500ms."
    exit 1
  fi

  case "$GRAFANA_EDITION" in
    oss|enterprise) ;;
    *)
      log_error "Invalid --grafana-edition '$GRAFANA_EDITION'. Use 'oss' or 'enterprise'."
      exit 1
      ;;
  esac

  case "$GRAFANA_CHANNEL" in
    stable|beta) ;;
    *)
      log_error "Invalid --grafana-channel '$GRAFANA_CHANNEL'. Use 'stable' or 'beta'."
      exit 1
      ;;
  esac

  if [[ "$MODE" == "node-only" ]]; then
    if [[ -n "$TARGETS_RAW" || "$PROVISION_DATASOURCE" == true ]]; then
      log_error "--targets and --provision-datasource cannot be used with --node-only."
      exit 1
    fi
  fi
}

run_priv() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

check_prerequisites() {
  if ! command -v apt-get >/dev/null 2>&1; then
    log_error "apt-get not found. This script supports Ubuntu/Debian systems."
    exit 1
  fi

  if ! command -v systemctl >/dev/null 2>&1; then
    log_error "systemctl not found. systemd is required to manage services."
    exit 1
  fi

  if [[ "${EUID:-$(id -u)}" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    log_error "sudo is required when running as a non-root user."
    exit 1
  fi
}

apt_update_once() {
  if [[ "$APT_UPDATED" == false ]]; then
    log_info "Updating APT package index..."
    run_priv env DEBIAN_FRONTEND=noninteractive apt-get update
    APT_UPDATED=true
  fi
}

normalize_targets() {
  local raw="$1"
  local -n out_ref="$2"
  local item trimmed

  out_ref=()
  if [[ -z "$raw" ]]; then
    out_ref+=("localhost:9100")
    return
  fi

  local IFS=','
  read -r -a raw_items <<< "$raw"
  for item in "${raw_items[@]}"; do
    trimmed="${item//[[:space:]]/}"
    if [[ -z "$trimmed" ]]; then
      log_error "Empty entry found in --targets '$raw'."
      exit 1
    fi

    if [[ "$trimmed" =~ ^\[[0-9a-fA-F:]+\](:[0-9]+)?$ ]]; then
      if [[ "$trimmed" != *]:* ]]; then
        trimmed="${trimmed}:9100"
      fi
    elif [[ "$trimmed" =~ ^[a-zA-Z0-9._-]+(:[0-9]+)?$ ]]; then
      if [[ "$trimmed" != *:* ]]; then
        trimmed="${trimmed}:9100"
      fi
    else
      log_error "Invalid target '$trimmed' in --targets. Use host:port (e.g. 10.0.1.10:9100)."
      exit 1
    fi

    out_ref+=("$trimmed")
  done
}

install_node_exporter() {
  log_info "Installing prometheus-node-exporter..."
  apt_update_once
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get install -y prometheus-node-exporter

  log_info "Enabling and starting prometheus-node-exporter..."
  run_priv systemctl enable --now prometheus-node-exporter

  if ! run_priv systemctl is-active --quiet prometheus-node-exporter; then
    log_error "prometheus-node-exporter failed to start."
    run_priv systemctl status prometheus-node-exporter --no-pager || true
    exit 1
  fi

  if command -v ss >/dev/null 2>&1; then
    log_info "Listening socket check for Node Exporter (port 9100):"
    run_priv ss -tulnp | grep -E ':9100\b' || log_warn "Port 9100 not visible yet via ss."
  fi
}

install_and_configure_prometheus() {
  local -a node_targets=()
  if [[ "$MODE" == "monitoring-only" && -z "$TARGETS_RAW" ]]; then
    log_warn "No --targets specified in --monitoring-only mode; defaulting node target to localhost:9100."
  fi
  normalize_targets "$TARGETS_RAW" node_targets

  log_info "Installing prometheus..."
  apt_update_once
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get install -y prometheus

  local prom_cfg="/etc/prometheus/prometheus.yml"
  local tmp_cfg
  tmp_cfg="$(mktemp)"
  TMP_FILES+=("$tmp_cfg")

  {
    printf 'global:\n'
    printf '  scrape_interval: %s\n' "$SCRAPE_INTERVAL"
    printf '  evaluation_interval: %s\n\n' "$SCRAPE_INTERVAL"
    printf 'scrape_configs:\n'
    printf '  - job_name: "prometheus"\n'
    printf '    static_configs:\n'
    printf '      - targets: ["localhost:9090"]\n\n'
    printf '  - job_name: "node"\n'
    printf '    static_configs:\n'
    printf '      - targets:\n'
    local target
    for target in "${node_targets[@]}"; do
      printf '          - "%s"\n' "$target"
    done
  } > "$tmp_cfg"

  local backup_cfg=""
  if run_priv test -f "$prom_cfg"; then
    if ! run_priv cmp -s "$tmp_cfg" "$prom_cfg"; then
      backup_cfg="${prom_cfg}.bak.$(date +%Y%m%d%H%M%S)"
      log_info "Backing up existing $prom_cfg to $backup_cfg..."
      run_priv cp "$prom_cfg" "$backup_cfg"
      run_priv install -m 0644 "$tmp_cfg" "$prom_cfg"
    else
      log_info "$prom_cfg is already up to date."
    fi
  else
    run_priv install -d -m 0755 "$(dirname "$prom_cfg")"
    run_priv install -m 0644 "$tmp_cfg" "$prom_cfg"
  fi

  if command -v promtool >/dev/null 2>&1; then
    log_info "Validating $prom_cfg with promtool..."
    if ! run_priv promtool check config "$prom_cfg"; then
      log_error "Prometheus config validation failed."
      if [[ -n "$backup_cfg" ]] && run_priv test -f "$backup_cfg"; then
        log_warn "Restoring backup $backup_cfg..."
        run_priv cp "$backup_cfg" "$prom_cfg"
      fi
      exit 1
    fi
  fi

  log_info "Enabling and restarting prometheus..."
  run_priv systemctl enable prometheus
  run_priv systemctl restart prometheus

  if ! run_priv systemctl is-active --quiet prometheus; then
    log_error "prometheus service failed to start."
    run_priv systemctl status prometheus --no-pager || true
    exit 1
  fi
}

install_grafana() {
  local grafana_pkg="grafana"
  if [[ "$GRAFANA_EDITION" == "enterprise" ]]; then
    grafana_pkg="grafana-enterprise"
  fi

  log_info "Installing Grafana prerequisite packages..."
  apt_update_once
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get install -y apt-transport-https wget gnupg

  log_info "Importing Grafana GPG key..."
  local tmp_gpg
  tmp_gpg="$(mktemp)"
  TMP_FILES+=("$tmp_gpg")
  wget -qO "$tmp_gpg" https://apt.grafana.com/gpg-full.key
  run_priv install -d -m 0755 /etc/apt/keyrings
  run_priv install -m 0644 "$tmp_gpg" /etc/apt/keyrings/grafana.asc

  log_info "Configuring Grafana APT repository (channel: $GRAFANA_CHANNEL)..."
  local tmp_repo
  tmp_repo="$(mktemp)"
  TMP_FILES+=("$tmp_repo")
  printf 'deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com %s main\n' "$GRAFANA_CHANNEL" > "$tmp_repo"
  run_priv install -m 0644 "$tmp_repo" /etc/apt/sources.list.d/grafana.list

  log_info "Updating APT package list for Grafana..."
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get update

  log_info "Installing $grafana_pkg..."
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get install -y "$grafana_pkg"

  local datasource_updated=false
  if [[ "$PROVISION_DATASOURCE" == true ]]; then
    local ds_dir="/etc/grafana/provisioning/datasources"
    local ds_file="${ds_dir}/prometheus.yaml"
    local tmp_ds
    tmp_ds="$(mktemp)"
    TMP_FILES+=("$tmp_ds")

    cat > "$tmp_ds" <<'EOF'
apiVersion: 1

datasources:
  - name: Prometheus
    type: prometheus
    access: proxy
    url: http://localhost:9090
    isDefault: true
    editable: true
EOF

    run_priv install -d -m 0755 "$ds_dir"
    if ! run_priv test -f "$ds_file" || ! run_priv cmp -s "$tmp_ds" "$ds_file"; then
      log_info "Provisioning Prometheus data source in $ds_file..."
      run_priv install -m 0644 "$tmp_ds" "$ds_file"
      datasource_updated=true
    else
      log_info "Grafana Prometheus data source is already provisioned."
    fi
  fi

  log_info "Starting and enabling grafana-server..."
  run_priv systemctl daemon-reload
  run_priv systemctl enable grafana-server
  if [[ "$datasource_updated" == true ]]; then
    run_priv systemctl restart grafana-server
  else
    run_priv systemctl start grafana-server
  fi

  if ! run_priv systemctl is-active --quiet grafana-server; then
    log_error "grafana-server failed to start."
    run_priv systemctl status grafana-server --no-pager || true
    exit 1
  fi
}

print_summary() {
  printf '\n'
  log_info "Setup completed (mode: $MODE)."
  if [[ "$MODE" == "all" || "$MODE" == "node-only" ]]; then
    printf '  - Node Exporter : http://<ec2-public-ip>:9100/metrics\n'
  fi
  if [[ "$MODE" == "all" || "$MODE" == "monitoring-only" ]]; then
    printf '  - Prometheus    : http://<ec2-public-ip>:9090\n'
    printf '  - Grafana       : http://<ec2-public-ip>:3000/\n'
  fi
}

main() {
  parse_args "$@"
  validate_options
  check_prerequisites

  case "$MODE" in
    all)
      install_node_exporter
      install_and_configure_prometheus
      install_grafana
      ;;
    node-only)
      install_node_exporter
      ;;
    monitoring-only)
      install_and_configure_prometheus
      install_grafana
      ;;
  esac

  print_summary
}

main "$@"
