#!/bin/bash
# devstack-common.sh - Shared utilities for devstack scripts
# This file is sourced by devstack.sh, devstack-proxy.sh, and devstack-apps.sh

# Common configuration constants
CONFIG_DIR="${HOME}/.devstack"
APPS_CONFIG="${CONFIG_DIR}/apps.conf"
PIDS_DIR="${CONFIG_DIR}/pids"
LOGS_DIR="${CONFIG_DIR}/logs"

# Base path for projects (can be overridden via environment variable)
: ${DEVSTACK_APPS:="${HOME}/dev"}

# Local domain served by the reverse proxy (override with DEVSTACK_DOMAIN)
: ${DEVSTACK_DOMAIN:="devstack.test"}

# Resolve symlinks to get actual script location (works for both bash and zsh)
get_script_dir() {
    local source="${BASH_SOURCE[0]:-$0}"
    while [ -L "$source" ]; do
        local dir="$(cd -P "$(dirname "$source")" && pwd)"
        source="$(readlink "$source")"
        [[ $source != /* ]] && source="$dir/$source"
    done
    cd -P "$(dirname "$source")" && pwd
}

# Check if gum is available
HAS_GUM=false
if command -v gum &> /dev/null; then
    HAS_GUM=true
fi

# Colors for fallback output (when gum is not available)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Standardized print functions using gum with fallback
print_status() {
    if [ "$HAS_GUM" = true ]; then
        gum log --level info "$1"
    else
        echo -e "${GREEN}[✓]${NC} $1"
    fi
}

print_warning() {
    if [ "$HAS_GUM" = true ]; then
        gum log --level warn "$1"
    else
        echo -e "${YELLOW}[!]${NC} $1"
    fi
}

print_error() {
    if [ "$HAS_GUM" = true ]; then
        gum log --level error "$1"
    else
        echo -e "${RED}[✗]${NC} $1"
    fi
}

print_info() {
    if [ "$HAS_GUM" = true ]; then
        gum log --level debug "$1"
    else
        echo -e "${BLUE}[i]${NC} $1"
    fi
}

print_header() {
    if [ "$HAS_GUM" = true ]; then
        gum style --foreground 86 --bold "$1"
    else
        echo -e "${CYAN}[→]${NC} $1"
    fi
}

# Styled banner for major sections
print_banner() {
    local text="$1"
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --padding "0 2" \
            "$text"
    else
        echo ""
        echo "═══════════════════════════════════════════════════"
        echo "  $text"
        echo "═══════════════════════════════════════════════════"
        echo ""
    fi
}

# Spinner for long-running operations
# Usage: run_with_spinner "message" command args...
run_with_spinner() {
    local title="$1"
    shift
    if [ "$HAS_GUM" = true ]; then
        gum spin --spinner dot --title "$title" -- "$@"
    else
        echo -n "$title "
        "$@" &
        local pid=$!
        while kill -0 $pid 2>/dev/null; do
            echo -n "."
            sleep 0.5
        done
        wait $pid
        local status=$?
        echo ""
        return $status
    fi
}

# Confirmation prompt
# Usage: if gum_confirm "Are you sure?"; then ...
gum_confirm() {
    local prompt="$1"
    if [ "$HAS_GUM" = true ]; then
        gum confirm "$prompt"
    else
        read -p "$prompt [y/N] " -n 1 -r
        echo ""
        [[ $REPLY =~ ^[Yy]$ ]]
    fi
}

# Selection menu
# Usage: choice=$(gum_choose "Option 1" "Option 2" "Option 3")
gum_choose() {
    if [ "$HAS_GUM" = true ]; then
        gum choose "$@"
    else
        # Fallback: simple numbered selection
        local i=1
        for opt in "$@"; do
            echo "  $i) $opt"
            i=$((i + 1))
        done
        read -p "Select (1-$#): " choice
        local idx=1
        for opt in "$@"; do
            if [ "$idx" = "$choice" ]; then
                echo "$opt"
                return 0
            fi
            idx=$((idx + 1))
        done
        return 1
    fi
}

# Format a table header
print_table_header() {
    if [ "$HAS_GUM" = true ]; then
        gum style --foreground 86 "$1"
    else
        echo -e "${CYAN}$1${NC}"
    fi
}

# Resolve config file path (user config or default)
resolve_config_file() {
    local script_dir="$1"
    local config_file="${APPS_CONFIG}"
    local default_config="${script_dir}/devstack-apps.conf"

    if [[ ! -f "${config_file}" ]]; then
        config_file="${default_config}"
    fi

    if [[ ! -f "${config_file}" ]]; then
        print_error "No apps configuration found at ${APPS_CONFIG} or ${default_config}"
        exit 1
    fi

    echo "${config_file}"
}

# Initialize configuration directories
init_config_dirs() {
    mkdir -p "${CONFIG_DIR}" "${PIDS_DIR}" "${LOGS_DIR}"
}

# Check if running script is being sourced (for testing)
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    # Script is being sourced
    SCRIPT_DIR="$(get_script_dir)"
    DEFAULT_APPS_CONFIG="${SCRIPT_DIR}/devstack-apps.conf"
fi
