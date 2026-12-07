#!/bin/bash
#
# One-click deployment for the Robot WiPi service.
#
#   sudo ./deploy.sh                 install/update, enable, start, verify
#   sudo ./deploy.sh --uninstall     stop, disable, remove the unit
#   sudo ./deploy.sh --uninstall --purge
#   ./deploy.sh --dry-run            print the plan without changing anything

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV_DIR="$APP_DIR/venv"
ENV_FILE="$APP_DIR/.env"
ENV_EXAMPLE="$APP_DIR/.env.example"
REQUIREMENTS="$APP_DIR/requirements.txt"

SERVICE_NAME="robot-wipi"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
OLD_SERVICE_NAME="wipi"
OLD_SERVICE_FILE="/etc/systemd/system/${OLD_SERVICE_NAME}.service"
SERVICE_PORT=8899
HEALTH_URL="http://127.0.0.1:${SERVICE_PORT}/login"
HEALTH_TIMEOUT=30

UNINSTALL=0
PURGE=0
DRY_RUN=0
MISSING=0

info() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }
warn() { printf '[%s] WARNING: %s\n' "$SCRIPT_NAME" "$*" >&2; }
die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage:
  sudo ./${SCRIPT_NAME}                            install/update, enable, start, verify
  sudo ./${SCRIPT_NAME} --uninstall                stop and remove the robot-wipi unit
  sudo ./${SCRIPT_NAME} --uninstall --purge        also remove venv/ and .env
  ./${SCRIPT_NAME} --dry-run                       print the plan without changing anything
  ./${SCRIPT_NAME} --help                          show this help
EOF
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# In dry-run mode, print the command instead of executing it.
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  [dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
}

fail_or_warn() {
    MISSING=1
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "$1"
    else
        die "$1"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall) UNINSTALL=1 ;;
        --purge) PURGE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown option: $1 (use --help)" ;;
    esac
    shift
done

if [ "$PURGE" -eq 1 ] && [ "$UNINSTALL" -eq 0 ]; then
    die "--purge requires --uninstall"
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    die "Run as root: sudo ./${SCRIPT_NAME}"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    info "Dry run: no files or services will be changed."
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

port_in_use() {
    have_cmd ss || return 1
    ss -ltn 2>/dev/null | tail -n +2 | awk '{print $4}' | grep -qE "[:.]${SERVICE_PORT}$"
}

old_service_present() {
    have_cmd systemctl || return 1
    systemctl list-unit-files "${OLD_SERVICE_NAME}.service" 2>/dev/null \
        | grep -q "^${OLD_SERVICE_NAME}.service"
}

wait_for_port_release() {
    local attempt
    for attempt in 1 2 3 4 5; do
        port_in_use || return 0
        sleep 1
    done
    return 1
}

wait_for_service() {
    local attempt
    for attempt in $(seq 1 "$HEALTH_TIMEOUT"); do
        if have_cmd curl; then
            if curl -fsS -o /dev/null --max-time 2 "$HEALTH_URL"; then
                return 0
            fi
        elif have_cmd ss; then
            if port_in_use; then
                warn "curl is not available; verified only that port ${SERVICE_PORT} is listening."
                return 0
            fi
        else
            warn "Neither curl nor ss is available; skipping the readiness check."
            return 0
        fi
        sleep 1
    done
    return 1
}

render_unit() {
    cat <<EOF
[Unit]
Description=Robot WiPi - Fallback Hotspot and Web Server
After=network-online.target NetworkManager.service
Wants=network-online.target NetworkManager.service

[Service]
Type=simple
WorkingDirectory=${APP_DIR}
ExecStart=/bin/bash "${APP_DIR}/wipi.sh"
User=root
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

print_summary() {
    info "Deployment complete."
    info "Service:   ${SERVICE_NAME}.service"
    info "URL:       http://<device-ip>:${SERVICE_PORT}"
    info "Status:    sudo systemctl status ${SERVICE_NAME}"
    info "Logs:      sudo journalctl -u ${SERVICE_NAME} -f"
    info "Restart:   sudo systemctl restart ${SERVICE_NAME}"
    info "Uninstall: sudo ./${SCRIPT_NAME} --uninstall"
}

# ---------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------

if [ "$UNINSTALL" -eq 1 ]; then
    info "Removing ${SERVICE_NAME}.service..."
    run systemctl stop "${SERVICE_NAME}.service" || true
    run systemctl disable "${SERVICE_NAME}.service" || true
    run rm -f "$SERVICE_FILE"
    run systemctl daemon-reload

    if [ "$PURGE" -eq 1 ]; then
        info "Removing ${VENV_DIR} and ${ENV_FILE}..."
        run rm -rf "$VENV_DIR" "$ENV_FILE"
    else
        info "Kept ${VENV_DIR} and ${ENV_FILE} (use --purge to remove)."
    fi

    info "Uninstall complete."
    exit 0
fi

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

info "Preflight checks..."

have_cmd systemctl || fail_or_warn "systemctl not found; this script requires systemd."
have_cmd nmcli || fail_or_warn "nmcli not found; install NetworkManager (package: network-manager)."
have_cmd python3 || fail_or_warn "python3 not found."

if have_cmd python3; then
    python3 -c 'import venv, ensurepip' >/dev/null 2>&1 \
        || fail_or_warn "python3 venv support is missing; try: sudo apt install python3-venv"
fi

if [ -d "$VENV_DIR" ] && [ ! -x "$VENV_DIR/bin/pip" ]; then
    fail_or_warn "Existing virtual environment at ${VENV_DIR} has no pip; remove it and rerun."
fi

if ! have_cmd curl && ! have_cmd ss; then
    fail_or_warn "Neither curl nor ss is available for the readiness check."
fi

if [ ! -f "$REQUIREMENTS" ]; then
    fail_or_warn "$REQUIREMENTS not found."
fi

if [ ! -f "$ENV_EXAMPLE" ]; then
    fail_or_warn "$ENV_EXAMPLE not found."
fi

if [ "$DRY_RUN" -eq 1 ] && [ "$MISSING" -ne 0 ]; then
    warn "Some prerequisites are missing; the plan below is for review only."
fi

# ---------------------------------------------------------------------------
# Virtual environment and dependencies
# ---------------------------------------------------------------------------

if [ -x "$VENV_DIR/bin/python" ]; then
    info "Using existing virtual environment at ${VENV_DIR}."
else
    info "Creating virtual environment at ${VENV_DIR}..."
    run python3 -m venv "$VENV_DIR"
fi

info "Installing dependencies from requirements.txt..."
run "$VENV_DIR/bin/pip" install --disable-pip-version-check -r "$REQUIREMENTS"

# ---------------------------------------------------------------------------
# Configuration file
# ---------------------------------------------------------------------------

if [ -f "$ENV_FILE" ]; then
    info "Keeping existing ${ENV_FILE}."
else
    info "Creating ${ENV_FILE} from .env.example..."
    run install -m 600 "$ENV_EXAMPLE" "$ENV_FILE"
    if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
        run chown "${SUDO_USER}" "$ENV_FILE"
    fi
    warn "Edit ${ENV_FILE} and replace the example credentials before relying on login."
fi

if [ -f "$ENV_FILE" ] && grep -qE 'your_user|your_pass' "$ENV_FILE" 2>/dev/null; then
    warn "${ENV_FILE} still contains placeholder credentials."
fi

# ---------------------------------------------------------------------------
# Migrate an existing wipi.service
# ---------------------------------------------------------------------------

if old_service_present; then
    warn "Found ${OLD_SERVICE_NAME}.service; stopping and disabling it to free port ${SERVICE_PORT}."
    run systemctl stop "${OLD_SERVICE_NAME}.service" || warn "Could not stop ${OLD_SERVICE_NAME}.service."
    run systemctl disable "${OLD_SERVICE_NAME}.service" || warn "Could not disable ${OLD_SERVICE_NAME}.service."
    warn "Unit file ${OLD_SERVICE_FILE} was left in place; do not start it manually."
else
    info "No existing ${OLD_SERVICE_NAME}.service found."
fi

# ---------------------------------------------------------------------------
# Port availability
# ---------------------------------------------------------------------------

if [ "$DRY_RUN" -eq 1 ]; then
    if port_in_use; then
        if old_service_present; then
            warn "Port ${SERVICE_PORT} is in use by ${OLD_SERVICE_NAME}.service; a real run would stop it first."
        else
            warn "Port ${SERVICE_PORT} is currently in use by another process."
        fi
    fi
else
    wait_for_port_release || die "Port ${SERVICE_PORT} is still in use by another process."
fi

# ---------------------------------------------------------------------------
# systemd unit
# ---------------------------------------------------------------------------

info "Writing ${SERVICE_FILE}..."
if [ "$DRY_RUN" -eq 1 ]; then
    render_unit
else
    tmp_unit="$(mktemp)"
    render_unit > "$tmp_unit"
    install -m 644 "$tmp_unit" "$SERVICE_FILE"
    rm -f "$tmp_unit"
fi

# ---------------------------------------------------------------------------
# Enable and start
# ---------------------------------------------------------------------------

info "Reloading systemd and starting ${SERVICE_NAME}..."
run systemctl daemon-reload
run systemctl enable "${SERVICE_NAME}.service"
run systemctl restart "${SERVICE_NAME}.service"

# ---------------------------------------------------------------------------
# Readiness check
# ---------------------------------------------------------------------------

if [ "$DRY_RUN" -eq 1 ]; then
    info "Would wait up to ${HEALTH_TIMEOUT}s for ${HEALTH_URL} to return HTTP 200."
else
    info "Waiting up to ${HEALTH_TIMEOUT}s for ${HEALTH_URL}..."
    if ! wait_for_service; then
        warn "${SERVICE_NAME} did not become ready within ${HEALTH_TIMEOUT}s."
        systemctl status --no-pager "${SERVICE_NAME}.service" || true
        journalctl -n 50 --no-pager -u "${SERVICE_NAME}.service" || true
        exit 1
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    info "Dry run complete; no changes were made."
    exit 0
fi

print_summary
