#!/bin/bash
# devstack - Local development tools
# Unified CLI for proxy and app management

set -e

# Resolve script directory (follow symlinks)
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

# Auto-migrate from legacy apps.conf if needed (silent check on every run)
_check_and_migrate() {
    local old_conf="${CONFIG_DIR}/apps.conf"
    local new_kson="${CONFIG_DIR}/services.kson"

    # Only migrate if old config exists and new one doesn't
    if [ -f "$old_conf" ] && [ ! -f "$new_kson" ]; then
        # Source config script for migration function
        source "${SCRIPT_DIR}/devstack-config.sh" 2>/dev/null || return 0
        auto_migrate 2>/dev/null || true
    fi
}

# Run migration check (lightweight - just file existence checks)
_check_and_migrate

# Start everything (proxy + apps)
cmd_up() {
    local apps=("$@")

    # Start proxy first
    print_header "Starting proxy..."
    "${SCRIPT_DIR}/devstack-proxy.sh" start

    echo ""

    # Start apps
    if [ ${#apps[@]} -eq 0 ]; then
        print_header "Starting all apps..."
        "${SCRIPT_DIR}/devstack-apps.sh" start all
    else
        print_header "Starting apps: ${apps[*]}..."
        for app in "${apps[@]}"; do
            "${SCRIPT_DIR}/devstack-apps.sh" start "$app"
        done
    fi
}

# Stop everything (apps + proxy)
cmd_down() {
    print_header "Stopping all apps..."
    "${SCRIPT_DIR}/devstack-apps.sh" stop all

    echo ""

    print_header "Stopping proxy..."
    "${SCRIPT_DIR}/devstack-proxy.sh" stop
}

# KSON CLI utility
KSON_CLI="${SCRIPT_DIR}/devstack-kson.cjs"

# Run KSON CLI command
kson() {
    node "$KSON_CLI" "$@"
}

# Check if proxy container is running
is_proxy_running() {
    local compose_file="${CONFIG_DIR}/docker-compose.yml"
    [ -f "$compose_file" ] && docker compose -f "$compose_file" ps --status running proxy 2>/dev/null | grep -q proxy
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

# Get docker container status for a service
get_docker_status() {
    local service="$1"
    local compose_file="${CONFIG_DIR}/docker-compose.yml"
    [ ! -f "$compose_file" ] && return 0

    local status
    status=$(docker compose -f "$compose_file" ps -a --format "{{.Service}}\t{{.Status}}" 2>/dev/null | grep "^${service}	" | cut -f2 || true)
    [ -n "$status" ] && echo "$status"
    return 0
}

# Show unified status
cmd_status() {
    local json_output=false
    local filter_app=""

    # Parse arguments
    while [ $# -gt 0 ]; do
        case "$1" in
            --json|-j)
                json_output=true
                shift
                ;;
            *)
                filter_app="$1"
                shift
                ;;
        esac
    done

    if [ "$json_output" = true ]; then
        "${SCRIPT_DIR}/devstack-apps.sh" json
        return
    fi

    # Check proxy status
    local proxy_running=false
    local domain="${DEVSTACK_DOMAIN}"
    if is_proxy_running; then
        proxy_running=true
    fi

    # Get all apps from KSON
    local apps_list
    apps_list=$(kson list-apps 2>/dev/null)

    echo ""

    # Show proxy status line
    if [ "$proxy_running" = true ]; then
        print_status "Proxy running at https://${domain}"
    else
        print_warning "Proxy not running (start with: devstack proxy)"
    fi

    echo ""
    print_table_header "$(printf "%-24s %-10s %-8s %-6s %s" "SERVICE" "STATUS" "MODE" "PORT" "DOMAIN")"
    echo "─────────────────────────────────────────────────────────────────────────────────────"

    # Convert to array to avoid stdin issues (while-read is portable to Bash 3.2+)
    local -a apps_array=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        apps_array+=("$line")
    done <<< "$apps_list"

    for app in "${apps_array[@]}"; do
        [ -z "$app" ] && continue

        # Filter if requested
        if [ -n "$filter_app" ] && [ "$app" != "$filter_app" ]; then
            continue
        fi

        local port
        port=$(kson get-app "$app" port 2>/dev/null)

        # Determine status and mode: check docker first, then local process
        local status=""
        local mode=""
        local status_display=""
        local docker_status
        docker_status=$(get_docker_status "$app")

        if [ -n "$docker_status" ]; then
            mode="docker"
            if [[ "$docker_status" == *"Up"* ]]; then
                status="running"
            elif [[ "$docker_status" == *"Exited"* ]]; then
                status="exited"
            else
                status="stopped"
            fi
        elif is_port_active "$port"; then
            mode="local"
            status="running"
        else
            mode="-"
            status="stopped"
        fi

        # Format status with color (strip newlines from gum output)
        if [ "$HAS_GUM" = true ]; then
            case "$status" in
                running) status_display=$(gum style --foreground 82 "$status" | tr -d '\n') ;;
                exited)  status_display=$(gum style --foreground 208 "$status" | tr -d '\n') ;;
                *)       status_display=$(gum style --foreground 244 "$status" | tr -d '\n') ;;
            esac
        else
            case "$status" in
                running) status_display="${GREEN}${status}${NC}" ;;
                exited)  status_display="${YELLOW}${status}${NC}" ;;
                *)       status_display="${RED}${status}${NC}" ;;
            esac
        fi

        # Domain column: show route if proxy running, OFF otherwise
        local domain_display
        local route_path
        route_path=$(kson get-app "$app" route 2>/dev/null)
        [ -z "$route_path" ] && route_path="$app"
        if [ "$proxy_running" = true ]; then
            domain_display="https://${domain}/${route_path}"
        else
            if [ "$HAS_GUM" = true ]; then
                domain_display=$(gum style --foreground 244 "OFF" | tr -d '\n')
            else
                domain_display="${YELLOW}OFF${NC}"
            fi
        fi

        printf "%-24s %-10b %-8s %-6s %b\n" "$app" "$status_display" "$mode" "${port:-?}" "$domain_display"
    done

    echo ""
}

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack' 'Local development tools'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack [COMMAND] [OPTIONS]"
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    (no command)          Show status of proxy, apps, and services
    up [app...]           Start proxy and apps (all apps if none specified)
    down                  Stop all apps and proxy

    start <app|all> [path]  Start app(s); optional path runs current dir as the app
    stop <app|all>        Stop app(s)
    restart <app|all>     Restart app(s)
    status [app] [--json] Show status of apps (and proxy)
    logs <app> [-f]       Show app logs (-f to follow)
    list                  List configured apps
    config [app] [field] [value]
                          View or edit app configuration

    proxy [cmd]           Proxy management (start if no cmd)
    service [cmd]         Docker service management (status if no cmd)
                          Commands: start, stop, build, generate, sync-dockerfiles
    dashboard [cmd]       Web dashboard (start in foreground if no cmd)
    git [cmd]             Git utilities across apps (branch if no cmd)
    worktree [cmd]        Git worktree management (status if no cmd)
                          Commands: status, list, create, delete, prune, setup

    help                  Show this help message
EOF
        echo ""
        gum style --foreground 86 --bold "EXAMPLES"
        cat << 'EOF'
    devstack                    # Show status
    devstack up                 # Start proxy + all apps
    devstack up api auth        # Start proxy + specific apps
    devstack down               # Stop everything
    devstack start api          # Start the API service
    devstack start api .        # Run current dir as api (stops existing first)
    devstack logs api -f        # Follow API logs
    devstack config api port    # Get api port
    devstack service generate   # Regenerate docker-compose.yml
    devstack service build      # Build Docker images
    devstack service sync-dockerfiles  # Refresh shared Dockerfiles
    devstack git                # Show branches for all apps
    devstack worktree           # Show worktree-enabled apps status
    devstack worktree create api feat/new-thing  # Create worktree
EOF
        echo ""
        gum style --foreground 86 --bold "CONFIGURATION"
        echo "    Config file: ~/.devstack/services.kson"
        echo "    Dockerfiles: ~/.devstack/dockerfiles/ (auto-synced)"
        echo "    Edit with:   devstack config edit"
        echo ""
        gum style --foreground 244 "For more information: https://github.com/JoRiviera/devstack"
    else
        cat << 'EOF'
devstack - Local development tools

USAGE:
    devstack [COMMAND] [OPTIONS]

COMMANDS:
    (no command)          Show status of proxy, apps, and services
    up [app...]           Start proxy and apps (all apps if none specified)
    down                  Stop all apps and proxy

    start <app|all> [path]  Start app(s); optional path runs that dir as the app
    stop <app|all>        Stop app(s)
    restart <app|all>     Restart app(s)
    status [app] [--json] Show status of apps (and proxy)
    logs <app> [-f]       Show app logs (-f to follow)
    list                  List configured apps
    config [app] [field] [value]
                          View or edit app configuration

    proxy [cmd]           Proxy management (start if no cmd)
                          Commands: start, stop, restart, status, logs, cert, hosts
    service [cmd]         Docker service management (status if no cmd)
                          Commands: start, stop, logs, build, status, generate,
                                    sync-dockerfiles, config
    dashboard [cmd]       Web dashboard (start in foreground if no cmd)
                          Commands: start, stop, restart, status, logs
    git [cmd]             Git utilities across apps (branch if no cmd)
                          Commands: branch, status, branches, checkout, fetch, pull
    worktree [cmd]        Git worktree management (status if no cmd)
                          Commands: status, list, create, delete, prune, setup

    help                  Show this help message

EXAMPLES:
    devstack                    # Show status
    devstack up                 # Start proxy + all apps
    devstack up api auth        # Start proxy + specific apps
    devstack down               # Stop everything

    devstack start api          # Start the API service
    devstack start api .        # Run current dir as api (stops existing first)
    devstack stop all           # Stop all apps
    devstack logs api -f        # Follow API logs
    devstack status --json      # Output status as JSON

    devstack proxy              # Start the proxy
    devstack proxy status       # Check proxy status
    devstack dashboard          # Open web dashboard

    devstack service generate   # Regenerate docker-compose.yml from config
    devstack service build      # Build Docker images (uses shared Dockerfile)
    devstack service sync-dockerfiles  # Force refresh shared Dockerfiles

    devstack git                # Show branches for all apps
    devstack git status         # Show git status for all apps
    devstack git checkout api main  # Checkout main in api

    devstack worktree           # Show worktree-enabled apps status
    devstack worktree list api  # List worktrees for api
    devstack worktree create api feat/new-thing  # Create worktree

    devstack config             # List all apps
    devstack config api         # Show api config
    devstack config api port    # Get api port
    devstack config api app_type  # Get api type (nest-api/svelte-frontend)

CONFIGURATION:
    Config file:  ~/.devstack/services.kson
    Dockerfiles:  ~/.devstack/dockerfiles/ (auto-synced from source)
    Edit with:    devstack config edit
    Fields:       name, port, dir, cmd, deps, aws, app_type, git_worktree

For more information: https://github.com/JoRiviera/devstack
EOF
    fi
}

# Main
main() {
    local cmd="${1:-}"
    shift 2>/dev/null || true

    case "$cmd" in
        # No command - show status
        "")
            cmd_status
            ;;

        # Stack commands
        up)
            cmd_up "$@"
            ;;
        down)
            cmd_down
            ;;

        # App commands (delegate to devstack-apps.sh)
        start|stop|restart)
            if [ -z "$1" ]; then
                print_error "Specify an app name or 'all'"
                exit 1
            fi
            exec "${SCRIPT_DIR}/devstack-apps.sh" "$cmd" "$@"
            ;;
        status)
            cmd_status "$@"
            ;;
        logs)
            if [ -z "$1" ]; then
                print_error "Specify an app name"
                exit 1
            fi
            exec "${SCRIPT_DIR}/devstack-apps.sh" logs "$@"
            ;;
        list)
            exec "${SCRIPT_DIR}/devstack-apps.sh" list
            ;;
        config)
            exec "${SCRIPT_DIR}/devstack-config.sh" "$@"
            ;;

        # Proxy commands
        proxy)
            if [ -z "$1" ]; then
                # Default to start
                exec "${SCRIPT_DIR}/devstack-proxy.sh" start
            else
                exec "${SCRIPT_DIR}/devstack-proxy.sh" "$@"
            fi
            ;;

        # Docker service commands
        service)
            if [ -z "$1" ]; then
                # Default to status
                exec "${SCRIPT_DIR}/devstack-service.sh" status
            else
                exec "${SCRIPT_DIR}/devstack-service.sh" "$@"
            fi
            ;;

        # Dashboard
        dashboard)
            exec "${SCRIPT_DIR}/devstack-apps.sh" dashboard "$@"
            ;;

        # Git commands
        git)
            if [ -z "$1" ]; then
                # Default to branch (show all branches)
                exec "${SCRIPT_DIR}/devstack-git.sh" branch
            else
                exec "${SCRIPT_DIR}/devstack-git.sh" "$@"
            fi
            ;;

        # Worktree commands
        worktree|wt)
            if [ -z "$1" ]; then
                exec "${SCRIPT_DIR}/devstack-worktree.sh" status
            else
                exec "${SCRIPT_DIR}/devstack-worktree.sh" "$@"
            fi
            ;;

        # Other commands
        help|--help|-h)
            show_help
            ;;

        # Legacy aliases (hidden, for backwards compatibility)
        apps|app)
            exec "${SCRIPT_DIR}/devstack-apps.sh" "$@"
            ;;

        *)
            print_error "Unknown command: $cmd"
            echo ""
            echo "Run 'devstack help' for usage information."
            exit 1
            ;;
    esac
}

main "$@"
