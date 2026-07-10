#!/bin/bash
# devstack-proxy.sh - Local Development Reverse Proxy
# Manages the Caddy reverse proxy via docker-compose (devstack-service)

set -e

# Resolve script directory (follow symlinks for Homebrew compatibility)
_resolve_script_dir() {
    local source="${BASH_SOURCE[0]}"
    while [ -L "$source" ]; do
        local dir="$(cd -P "$(dirname "$source")" && pwd)"
        source="$(readlink "$source")"
        [[ $source != /* ]] && source="$dir/$source"
    done
    cd -P "$(dirname "$source")" && pwd
}
SCRIPT_DIR="$(_resolve_script_dir)"

# Source common utilities
source "${SCRIPT_DIR}/devstack-common.sh"

# Script-specific configuration
DOMAIN="${DEVSTACK_DOMAIN}"
COMPOSE_FILE="${CONFIG_DIR}/docker-compose.yml"

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack-proxy' 'Local development reverse proxy'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack-proxy [COMMAND]"
        echo ""
        gum style --foreground 86 --bold "DESCRIPTION"
        echo "    Manages the Caddy reverse proxy via docker-compose."
        echo "    Routes requests from https://${DOMAIN}/* to local services."
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    (no command)    Start the proxy (same as 'start')
    start           Start the Caddy reverse proxy
    stop            Stop the Caddy proxy container
    restart         Restart the Caddy reverse proxy
    status          Show proxy status and configured routes
    logs [-f]       Show Caddy container logs (-f to follow)
    cert            Export CA certificate for browser import
    hosts           Setup /etc/hosts entry (no Docker)
    help            Show this help message
EOF
        echo ""
        gum style --foreground 86 --bold "EXAMPLES"
        cat << 'EOF'
    devstack-proxy              # Start the proxy
    devstack-proxy status       # Check status and routes
    devstack-proxy logs -f      # Follow logs
    devstack-proxy cert         # Export certificate
EOF
    else
        cat << EOF
devstack-proxy - Local development reverse proxy

USAGE:
    devstack-proxy [COMMAND]

DESCRIPTION:
    Manages the Caddy reverse proxy via docker-compose.
    Routes requests from https://${DOMAIN}/* to your local services.

    Routes are automatically generated from ~/.devstack/services.kson.

COMMANDS:
    (no command)    Start the proxy (same as 'start')
    start           Start the Caddy reverse proxy
    stop            Stop the Caddy proxy container
    restart         Restart the Caddy reverse proxy
    status          Show proxy status and configured routes
    logs [-f]       Show Caddy container logs (-f to follow)
    cert            Export CA certificate for browser import
    hosts           Setup /etc/hosts entry (no Docker)
    help            Show this help message

EXAMPLES:
    devstack-proxy              # Start the proxy
    devstack-proxy status       # Check status and routes
    devstack-proxy logs -f      # Follow logs
    devstack-proxy cert         # Export certificate
    devstack-proxy stop         # Stop the proxy
EOF
    fi
}

# Setup /etc/hosts entry
setup_hosts() {
    print_header "Checking /etc/hosts for ${DOMAIN}..."

    if grep -q "${DOMAIN}" /etc/hosts; then
        print_status "${DOMAIN} already configured in /etc/hosts"
        return 0
    fi

    print_warning "${DOMAIN} not found in /etc/hosts. Adding entry..."

    # Check if we can write to /etc/hosts
    if [[ -w /etc/hosts ]]; then
        echo "127.0.0.1 ${DOMAIN}" >> /etc/hosts
    else
        print_status "Requesting sudo to modify /etc/hosts..."
        echo "127.0.0.1 ${DOMAIN}" | sudo tee -a /etc/hosts > /dev/null
    fi

    if grep -q "${DOMAIN}" /etc/hosts; then
        print_status "${DOMAIN} successfully added to /etc/hosts"
    else
        print_error "Failed to add ${DOMAIN} to /etc/hosts"
        exit 1
    fi
}

# Check if proxy container is running
is_proxy_running() {
    docker compose -f "$COMPOSE_FILE" ps --status running proxy 2>/dev/null | grep -q proxy
}

# Check if dns container is running
is_dns_running() {
    docker compose -f "$COMPOSE_FILE" ps --status running dns 2>/dev/null | grep -q dns
}

# Show configured routes
show_routes() {
    local caddyfile="${CONFIG_DIR}/Caddyfile"

    if [ ! -f "$caddyfile" ]; then
        print_warning "No Caddyfile found. Run 'devstack-proxy start' first."
        return
    fi

    print_header "Configured Routes"
    echo ""
    print_table_header "$(printf "%-40s -> %s" "ROUTE" "TARGET")"
    echo "─────────────────────────────────────────────────────────────"

    # Parse routes from Caddyfile
    grep -E "handle /|reverse_proxy" "$caddyfile" | while read -r line; do
        if [[ "$line" =~ handle\ /([^*]+) ]]; then
            route="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ reverse_proxy\ ([^ ]+) ]]; then
            target="${BASH_REMATCH[1]}"
            printf "https://${DOMAIN}/%-20s/* -> %s\n" "${route%/}" "$target"
        fi
    done

    echo ""
}

# Start proxy via devstack-service
start_proxy() {
    setup_hosts

    print_header "Starting Caddy reverse proxy..."

    # Track if proxy was already running (needs config reload, not fresh start)
    local was_running=false
    is_proxy_running && was_running=true

    # Generate compose file and start proxy
    bash "${SCRIPT_DIR}/devstack-service.sh" generate >/dev/null 2>&1

    # Start proxy and dns (if configured)
    local services_to_start="proxy"
    if docker compose -f "$COMPOSE_FILE" config --services 2>/dev/null | grep -q dns; then
        services_to_start="proxy dns"
    fi
    docker compose -f "$COMPOSE_FILE" up -d --remove-orphans $services_to_start

    # Wait for it to start
    sleep 2

    if is_proxy_running; then
        # Reload Caddy config if it was already running (Caddy only reads Caddyfile at startup)
        if [ "$was_running" = true ]; then
            docker compose -f "$COMPOSE_FILE" exec proxy caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1
            print_status "Caddy config reloaded"
        fi
        print_status "Caddy is now running!"
        echo ""
        show_routes
        print_warning "Note: Your browser will warn about the self-signed certificate."
        print_status "Accept the certificate to proceed, or run 'devstack-proxy cert' to export it."
    else
        print_error "Failed to start Caddy container."
        docker compose -f "$COMPOSE_FILE" logs proxy 2>/dev/null || true
        exit 1
    fi
}

# Stop proxy
stop_proxy() {
    print_header "Stopping Caddy reverse proxy..."

    if [ ! -f "$COMPOSE_FILE" ]; then
        print_warning "No docker-compose.yml found."
        return
    fi

    if is_proxy_running; then
        docker compose -f "$COMPOSE_FILE" stop proxy
        print_status "Caddy stopped."
    else
        print_warning "Caddy is not running."
    fi
}

# Show status
show_status() {
    print_header "Proxy Status"

    if [ ! -f "$COMPOSE_FILE" ]; then
        print_warning "No docker-compose.yml found. Run 'devstack-proxy start' first."
    elif is_proxy_running; then
        print_status "Caddy is running"
        docker compose -f "$COMPOSE_FILE" ps proxy
    else
        print_warning "Caddy is not running"
    fi

    echo ""
    print_header "Hosts Entry"
    if grep -q "${DOMAIN}" /etc/hosts 2>/dev/null; then
        print_status "${DOMAIN} is configured in /etc/hosts"
    else
        print_warning "${DOMAIN} is NOT configured in /etc/hosts"
    fi

    echo ""
    print_header "Tailscale DNS"
    if docker compose -f "$COMPOSE_FILE" config --services 2>/dev/null | grep -q dns; then
        if is_dns_running; then
            local ts_ip
            ts_ip=$(tailscale ip -4 2>/dev/null || echo "unknown")
            print_status "DNS responder running (${DOMAIN} -> ${ts_ip})"
            docker compose -f "$COMPOSE_FILE" ps dns
        else
            print_warning "DNS responder is not running"
        fi
    else
        print_warning "DNS responder not configured (Tailscale not detected at generation time)"
    fi

    echo ""
    show_routes
}

# Show logs
show_logs() {
    if [ ! -f "$COMPOSE_FILE" ]; then
        print_error "No docker-compose.yml found. Run 'devstack-proxy start' first."
        exit 1
    fi

    if [[ "$1" == "-f" ]] || [[ "$1" == "--follow" ]]; then
        docker compose -f "$COMPOSE_FILE" logs -f proxy
    else
        docker compose -f "$COMPOSE_FILE" logs proxy
    fi
}

# Export CA certificate for browser import
export_cert() {
    print_header "Exporting Caddy CA certificate..."

    if ! is_proxy_running; then
        print_error "Caddy is not running. Start it first with: devstack-proxy start"
        exit 1
    fi

    mkdir -p "${CONFIG_DIR}"
    local cert_file="${CONFIG_DIR}/caddy-root-ca.crt"
    local container_cert_path="/data/caddy/pki/authorities/local/root.crt"

    # Get container name from compose
    local container_name
    container_name=$(docker compose -f "$COMPOSE_FILE" ps -q proxy)

    # Check if certificate exists in container
    if ! docker exec "$container_name" test -f "${container_cert_path}" 2>/dev/null; then
        print_warning "Certificate not found. Caddy may not have generated it yet."
        print_status "Try accessing https://${DOMAIN} first, then run this command again."
        exit 1
    fi

    # Copy certificate from container
    docker cp "${container_name}:${container_cert_path}" "${cert_file}"

    if [[ -f "${cert_file}" ]]; then
        print_status "Certificate exported successfully!"
        echo ""
        echo "Certificate saved to: ${cert_file}"
        echo ""
        print_header "Import Instructions"
        echo ""
        echo "Firefox:"
        echo "  1. Open Settings -> Privacy & Security -> Certificates"
        echo "  2. Click 'View Certificates'"
        echo "  3. Go to 'Authorities' tab"
        echo "  4. Click 'Import' and select: ${cert_file}"
        echo "  5. Check 'Trust this CA to identify websites'"
        echo "  6. Click OK"
        echo ""
        echo "Chrome/Chromium (Linux):"
        echo "  1. Open Settings -> Privacy and security -> Security"
        echo "  2. Click 'Manage certificates'"
        echo "  3. Go to 'Authorities' tab"
        echo "  4. Click 'Import' and select: ${cert_file}"
        echo "  5. Check 'Trust this certificate for identifying websites'"
        echo ""
        echo "System-wide (Linux - optional):"
        echo "  sudo cp ${cert_file} /usr/local/share/ca-certificates/caddy-root-ca.crt"
        echo "  sudo update-ca-certificates"
        echo ""
        echo "macOS (Keychain):"
        echo "  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ${cert_file}"
        echo ""
    else
        print_error "Failed to export certificate."
        exit 1
    fi
}

# Main
main() {
    init_config_dirs

    local cmd="${1:-start}"
    shift || true

    case "$cmd" in
        start)
            start_proxy
            ;;
        stop)
            stop_proxy
            ;;
        restart)
            stop_proxy
            sleep 1
            start_proxy
            ;;
        status)
            show_status
            ;;
        routes)
            show_routes
            ;;
        logs)
            show_logs "$@"
            ;;
        cert)
            export_cert
            ;;
        hosts)
            setup_hosts
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            print_error "Unknown command: $cmd"
            show_help
            exit 1
            ;;
    esac
}

main "$@"
