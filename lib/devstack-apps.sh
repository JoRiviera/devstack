#!/bin/bash
# devstack-apps - Local Application Manager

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

# KSON CLI utility
KSON_CLI="${SCRIPT_DIR}/devstack-kson.cjs"

# App list (populated by load_apps)
APPS_LIST=""

# Check if KSON CLI is available
check_kson_cli() {
    if [ ! -f "$KSON_CLI" ]; then
        print_error "KSON utility not found: $KSON_CLI"
        exit 1
    fi
}

# Run KSON CLI command
kson() {
    node "$KSON_CLI" "$@"
}

# Initialize configuration
init_config() {
    init_config_dirs
    check_kson_cli
}

# Load app names into APPS_LIST
load_apps() {
    APPS_LIST=""
    APPS_LIST=$(kson list-apps 2>/dev/null | tr '\n' ' ')
    APPS_LIST="${APPS_LIST% }"  # trim trailing space
}

# Get app property (port, dir, cmd, deps)
get_app_property() {
    local app_name="$1"
    local property="$2"

    local value
    if [ "$property" = "dir" ]; then
        # Use --expand for directory to resolve variables
        value=$(kson get-app "$app_name" "$property" --expand 2>/dev/null)
    else
        value=$(kson get-app "$app_name" "$property" 2>/dev/null)
    fi

    [ -z "$value" ] && return 1
    echo "$value"
}

# Check if a port is in use
is_port_active() {
    local port="$1"
    if command -v lsof >/dev/null 2>&1; then
        lsof -i ":${port}" -sTCP:LISTEN >/dev/null 2>&1
    elif command -v ss >/dev/null 2>&1; then
        ss -tlnp 2>/dev/null | grep -q ":${port} "
    else
        return 1
    fi
}

# Get PID using a port
get_port_pid() {
    local port="$1"
    if command -v lsof >/dev/null 2>&1; then
        lsof -i ":${port}" -sTCP:LISTEN -t 2>/dev/null | head -1
    elif command -v ss >/dev/null 2>&1; then
        ss -tlnp 2>/dev/null | grep ":${port} " | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -1
    fi
}

# Get app status
get_app_status() {
    local app="$1"
    local port="$(get_app_property "$app" port)"

    if [ -z "$port" ]; then
        echo "unknown"
        return
    fi

    if is_port_active "$port"; then
        echo "running"
    else
        echo "stopped"
    fi
}

# Ensure /etc/hosts has the devstack domain
ensure_hosts() {
    bash "${SCRIPT_DIR}/devstack-proxy.sh" hosts
}

# Start an application
# Usage: start_app <app> [dir_override]
#   dir_override: optional path to run the app from for this run only
#                 (config is never modified). When set, a port-busy
#                 instance is stopped first, then relaunched from this path.
start_app() {
    local app="$1"
    local dir_override="$2"
    local port="$(get_app_property "$app" port)"
    local cmd="$(get_app_property "$app" cmd)"
    local dir=""

    # Default command if not specified
    [ -z "$cmd" ] && cmd="pnpm dev"

    if [ -n "$dir_override" ]; then
        # Resolve to an absolute path and validate it is a directory.
        # `cd && pwd` both validates existence and yields the absolute path,
        # portably across macOS and Linux (no realpath dependency).
        if ! dir="$(cd "$dir_override" 2>/dev/null && pwd)"; then
            print_error "Directory not found: $dir_override"
            return 1
        fi
    else
        dir="$(get_app_property "$app" dir)"
    fi

    if [ -z "$port" ] || [ -z "$dir" ]; then
        print_error "App '$app' is not configured. Run: devstack config $app"
        return 1
    fi

    if is_port_active "$port"; then
        if [ -n "$dir_override" ]; then
            print_info "$app already running on port $port; stopping it first..."
            if ! stop_app "$app"; then
                print_error "Could not free port $port; aborting override start of $app"
                return 1
            fi
        else
            print_warning "$app is already running on port $port"
            return 0
        fi
    fi

    if [ ! -d "$dir" ]; then
        print_error "Directory not found: $dir"
        print_info "Set DEVSTACK_APPS or update with: devstack config $app dir <path>"
        return 1
    fi

    local log_file="${LOGS_DIR}/${app}.log"
    local pid_file="${PIDS_DIR}/${app}.pid"

    if [ -n "$dir_override" ]; then
        print_info "Starting $app from $dir..."
    else
        print_info "Starting $app..."
    fi

    # Start the app in background
    (
        cd "$dir"
        eval "$cmd"
    ) >> "$log_file" 2>&1 &
    local pid=$!
    echo "$pid" > "$pid_file"

    # Wait for port to become active (up to 30 seconds)
    local count=0
    local max_wait=30
    while ! is_port_active "$port" && [ $count -lt $max_wait ]; do
        # Check if process died
        if ! kill -0 $pid 2>/dev/null && ! is_port_active "$port"; then
            echo ""
            print_error "Failed to start $app. Check logs: $log_file"
            rm -f "$pid_file"
            return 1
        fi
        sleep 1
        count=$((count + 1))
        printf "."
    done
    echo ""

    if is_port_active "$port"; then
        local actual_pid="$(get_port_pid "$port")"
        print_status "$app started (PID: ${actual_pid:-$pid}, Port: $port)"
        print_info "Logs: $log_file"
    else
        print_warning "$app process started but port $port not yet active"
        print_info "Check logs: $log_file"
    fi
}

# Stop an application
stop_app() {
    local app="$1"
    local port="$(get_app_property "$app" port)"
    local pid_file="${PIDS_DIR}/${app}.pid"

    if [ -z "$port" ]; then
        print_error "Unknown app: $app"
        return 1
    fi

    # Clean up PID file first
    rm -f "$pid_file"

    # Get PID from port (most reliable)
    local pid=""
    if is_port_active "$port"; then
        pid="$(get_port_pid "$port")"
    fi

    if [ -z "$pid" ]; then
        print_warning "$app is not running"
        return 0
    fi

    print_info "Stopping $app (PID: $pid)..."

    # Kill the process and its children
    pkill -P "$pid" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true

    # Wait for port to be released
    local count=0
    while is_port_active "$port" && [ $count -lt 20 ]; do
        sleep 0.5
        count=$((count + 1))
    done

    # Force kill if still running
    if is_port_active "$port"; then
        print_warning "Force killing $app..."
        local remaining_pid="$(get_port_pid "$port")"
        [ -n "$remaining_pid" ] && kill -9 "$remaining_pid" 2>/dev/null || true
        sleep 1
    fi

    if is_port_active "$port"; then
        print_error "Failed to stop $app - port $port still in use"
        return 1
    fi

    print_status "$app stopped"
}

# Restart an application
restart_app() {
    local app="$1"
    stop_app "$app"
    sleep 1
    start_app "$app"
}

# Show application status
show_status() {
    local filter_app="$1"

    if [ -n "$filter_app" ]; then
        # Single app status
        local port="$(get_app_property "$filter_app" port)"
        local app_status="$(get_app_status "$filter_app")"
        local pid=""

        if [ "$app_status" = "running" ]; then
            pid="$(get_port_pid "$port")"
        fi

        printf "%-22s %-10s %-8s %s\n" "$filter_app" "$app_status" "${pid:--}" "Port: ${port:-?}"
    else
        # All apps status
        echo ""
        print_table_header "$(printf "%-22s %-10s %-8s %s" "APPLICATION" "STATUS" "PID" "PORT")"
        echo "───────────────────────────────────────────────────────"

        for app in $APPS_LIST; do
            local port="$(get_app_property "$app" port)"
            local app_status="$(get_app_status "$app")"
            local pid=""
            local status_display=""

            case "$app_status" in
                running)
                    pid="$(get_port_pid "$port")"
                    if [ "$HAS_GUM" = true ]; then
                        status_display=$(gum style --foreground 46 "$app_status")
                    else
                        status_display="${GREEN}${app_status}${NC}"
                    fi
                    ;;
                starting)
                    if [ "$HAS_GUM" = true ]; then
                        status_display=$(gum style --foreground 226 "$app_status")
                    else
                        status_display="${YELLOW}${app_status}${NC}"
                    fi
                    ;;
                stopped)
                    if [ "$HAS_GUM" = true ]; then
                        status_display=$(gum style --foreground 196 "$app_status")
                    else
                        status_display="${RED}${app_status}${NC}"
                    fi
                    ;;
                *)
                    status_display="$app_status"
                    ;;
            esac

            printf "%-22s %-10b %-8s %s\n" "$app" "$status_display" "${pid:--}" "${port:-?}"
        done
        echo ""
    fi
}

# Show logs for an application
show_logs() {
    local app="$1"
    local follow="$2"
    local log_file="${LOGS_DIR}/${app}.log"

    if [ ! -f "$log_file" ]; then
        print_warning "No logs found for $app"
        return 1
    fi

    if [ "$follow" = "-f" ]; then
        tail -f "$log_file"
    else
        tail -100 "$log_file"
    fi
}

# List all configured applications
list_apps() {
    echo ""
    print_header "Configured Applications"
    echo ""

    if [ -z "$APPS_LIST" ]; then
        print_warning "No applications configured."
        print_info "Add with: devstack config add <name> <port>"
        return
    fi

    print_table_header "$(printf "%-22s %-8s %-40s %s" "NAME" "PORT" "DIRECTORY" "COMMAND")"
    echo "──────────────────────────────────────────────────────────────────────────────────────────"

    for app in $APPS_LIST; do
        local dir="$(get_app_property "$app" dir)"
        local cmd="$(get_app_property "$app" cmd)"
        [ -z "$cmd" ] && cmd="pnpm dev"
        printf "%-22s %-8s %-40s %s\n" \
            "$app" \
            "$(get_app_property "$app" port)" \
            "$dir" \
            "$cmd"
    done
    echo ""
}

# Start all applications
start_all() {
    ensure_hosts
    print_info "Starting all applications..."
    for app in $APPS_LIST; do
        start_app "$app"
    done
}

# Stop all applications
stop_all() {
    print_info "Stopping all applications..."
    for app in $APPS_LIST; do
        stop_app "$app"
    done
}

# Output status as JSON (for dashboard API)
status_json() {
    local apps_json="[]"

    for app in $APPS_LIST; do
        local port="$(get_app_property "$app" port)"
        local dir="$(get_app_property "$app" dir)"
        local cmd="$(get_app_property "$app" cmd)"
        [ -z "$cmd" ] && cmd="pnpm dev"
        local deps="$(get_app_property "$app" deps)"
        local app_status="$(get_app_status "$app")"
        local pid=""
        [[ "$app_status" == "running" ]] && pid="$(get_port_pid "$port")"

        # Build JSON object with proper escaping using jq
        local app_json
        app_json=$(jq -n \
            --arg name "$app" \
            --argjson port "${port:-0}" \
            --arg status "$app_status" \
            --argjson pid "${pid:-null}" \
            --arg dir "$dir" \
            --arg cmd "$cmd" \
            --arg deps "$deps" \
            '{
                name: $name,
                port: $port,
                status: $status,
                pid: $pid,
                configured: true,
                directory: $dir,
                command: $cmd,
                deps: $deps
            }')

        apps_json=$(echo "$apps_json" | jq --argjson app "$app_json" '. += [$app]')
    done

    jq -n --argjson apps "$apps_json" '{ apps: $apps }'
}

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack-apps' 'Local Application Manager'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack-apps [COMMAND] [APP_NAME] [OPTIONS]"
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    start <app|all> [path]  Start an app (or all); optional path = run that dir
    stop <app|all>      Stop an application (or all)
    restart <app|all>   Restart an application (or all)
    status [app]        Show status of applications (default)
    logs <app> [-f]     Show logs for an application
    list                List all configured applications
    json                Output status as JSON
    dashboard [cmd]     Web dashboard (start|stop|restart|status|logs)
    help                Show this help message
EOF
        echo ""
        gum style --foreground 86 --bold "CONFIGURATION"
        echo "    Config: ~/.devstack/services.kson"
        echo "    Edit with: devstack config edit"
    else
        cat << 'EOF'
devstack-apps - Local Application Manager

NOTE: Prefer using 'devstack' command directly (e.g., 'devstack start api')

USAGE:
    devstack-apps [COMMAND] [APP_NAME] [OPTIONS]

COMMANDS:
    start <app|all> [path]  Start an app (or all); optional path = run that dir
    stop <app|all>      Stop an application (or all)
    restart <app|all>   Restart an application (or all)
    status [app]        Show status of applications (default)
    logs <app> [-f]     Show logs for an application
    list                List all configured applications
    json                Output status as JSON
    dashboard [cmd]     Web dashboard (start|stop|restart|status|logs)
    help                Show this help message

CONFIGURATION:
    Config: ~/.devstack/services.kson (KSON format)
    Edit with: devstack config edit

    Each app has: name, port, dir, cmd, deps
    Example: devstack config api port 3001
EOF
    fi
}

# Dashboard management
DASHBOARD_PORT=3333
DASHBOARD_PID_FILE="${PIDS_DIR}/dashboard.pid"
DASHBOARD_LOG_FILE="${LOGS_DIR}/dashboard.log"

start_dashboard() {
    local background="$1"
    local dashboard_server="${SCRIPT_DIR}/devstack-dashboard-server.cjs"

    if [ ! -f "$dashboard_server" ]; then
        print_error "Dashboard server not found: $dashboard_server"
        exit 1
    fi

    if ! command -v node >/dev/null 2>&1; then
        print_error "Node.js is required for the dashboard. Please install it."
        exit 1
    fi

    # Check if already running
    if is_port_active "$DASHBOARD_PORT"; then
        print_warning "Dashboard is already running on port $DASHBOARD_PORT"
        return 0
    fi

    if [ "$background" = "bg" ]; then
        print_info "Starting dashboard in background..."
        node "$dashboard_server" -d >> "$DASHBOARD_LOG_FILE" 2>&1 &
        local pid=$!
        echo "$pid" > "$DASHBOARD_PID_FILE"

        # Wait for it to start
        local count=0
        while ! is_port_active "$DASHBOARD_PORT" && [ $count -lt 10 ]; do
            sleep 0.5
            count=$((count + 1))
        done

        if is_port_active "$DASHBOARD_PORT"; then
            print_status "Dashboard: https://${DEVSTACK_DOMAIN}/dashboard"
        else
            print_error "Failed to start dashboard. Check logs: $DASHBOARD_LOG_FILE"
            return 1
        fi
    else
        node "$dashboard_server"
    fi
}

stop_dashboard() {
    rm -f "$DASHBOARD_PID_FILE"

    if ! is_port_active "$DASHBOARD_PORT"; then
        print_warning "Dashboard is not running"
        return 0
    fi

    local pid="$(get_port_pid "$DASHBOARD_PORT")"

    if [ -n "$pid" ]; then
        print_info "Stopping dashboard (PID: $pid)..."
        kill "$pid" 2>/dev/null || true
        sleep 1

        if is_port_active "$DASHBOARD_PORT"; then
            kill -9 "$pid" 2>/dev/null || true
        fi

        print_status "Dashboard stopped"
    fi
}

restart_dashboard() {
    stop_dashboard
    sleep 1
    start_dashboard "bg"
}

dashboard_status() {
    if is_port_active "$DASHBOARD_PORT"; then
        local pid="$(get_port_pid "$DASHBOARD_PORT")"
        print_status "Dashboard is running (PID: ${pid:-?}, Port: $DASHBOARD_PORT)"
    else
        print_warning "Dashboard is not running"
    fi
}

dashboard_logs() {
    local follow="$1"
    if [ ! -f "$DASHBOARD_LOG_FILE" ]; then
        print_warning "No dashboard logs found"
        return 1
    fi

    if [ "$follow" = "-f" ]; then
        tail -f "$DASHBOARD_LOG_FILE"
    else
        tail -50 "$DASHBOARD_LOG_FILE"
    fi
}

# Main
main() {
    init_config
    load_apps

    local cmd="${1:-status}"
    shift 2>/dev/null || true

    case "$cmd" in
        start)
            if [ "$1" = "all" ]; then
                start_all
            elif [ -n "$1" ]; then
                ensure_hosts
                start_app "$1" "$2"
            else
                print_error "Specify an app name or 'all'"
                exit 1
            fi
            ;;
        stop)
            if [ "$1" = "all" ]; then
                stop_all
            elif [ -n "$1" ]; then
                stop_app "$1"
            else
                print_error "Specify an app name or 'all'"
                exit 1
            fi
            ;;
        restart)
            if [ "$1" = "all" ]; then
                stop_all
                sleep 1
                start_all
            elif [ -n "$1" ]; then
                ensure_hosts
                restart_app "$1"
            else
                print_error "Specify an app name or 'all'"
                exit 1
            fi
            ;;
        status)
            show_status "$1"
            ;;
        logs)
            if [ -z "$1" ]; then
                print_error "Specify an app name"
                exit 1
            fi
            show_logs "$1" "$2"
            ;;
        list)
            list_apps
            ;;
        json)
            status_json
            ;;
        dashboard)
            local subcmd="${1:-}"
            case "$subcmd" in
                start)
                    start_dashboard "bg"
                    ;;
                stop)
                    stop_dashboard
                    ;;
                restart)
                    restart_dashboard
                    ;;
                status)
                    dashboard_status
                    ;;
                logs)
                    dashboard_logs "$2"
                    ;;
                "")
                    start_dashboard
                    ;;
                *)
                    print_error "Unknown dashboard command: $subcmd"
                    echo "Usage: devstack-apps dashboard [start|stop|restart|status|logs]"
                    exit 1
                    ;;
            esac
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
