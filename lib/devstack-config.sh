#!/bin/bash
# devstack-config.sh - Configuration management for devstack services
# Uses devstack-kson.cjs for KSON read/write operations

set -e

# Resolve script directory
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

source "${SCRIPT_DIR}/devstack-common.sh"

# KSON CLI utility
KSON_CLI="${SCRIPT_DIR}/devstack-kson.cjs"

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

# List all apps
list_apps() {
    check_kson_cli
    kson list-apps
}

# Get all config for an app
get_app_config() {
    local app_name="$1"
    check_kson_cli
    kson get-app "$app_name"
}

# Get a specific field value
get_field() {
    local app_name="$1"
    local field_name="$2"
    check_kson_cli
    kson get-app "$app_name" "$field_name"
}

# Get field with expanded variables
get_field_expanded() {
    local app_name="$1"
    local field_name="$2"
    check_kson_cli
    kson get-app "$app_name" "$field_name" --expand
}

# Set a field value
set_field() {
    local app_name="$1"
    local field_name="$2"
    local value="$3"
    check_kson_cli

    # Validate field name
    case "$field_name" in
        name|port|dir|deps|cmd|env|aws|app_type|git_worktree|locked_worktrees) ;;
        *)
            print_error "Invalid field: $field_name"
            print_info "Valid fields: name, port, dir, deps, cmd, env, aws, app_type, git_worktree, locked_worktrees"
            exit 1
            ;;
    esac

    local result
    if result=$(kson set-app "$app_name" "$field_name" "$value" 2>&1); then
        print_status "Updated $app_name.$field_name = $value"
    else
        print_error "$result"
        exit 1
    fi
}

# Add a new app
add_app() {
    local app_name="$1"
    local port="${2:-3000}"
    local dir="${3:-{DEVSTACK_APPS}/$app_name}"
    check_kson_cli

    local result
    if result=$(kson add-app "$app_name" "$port" "$dir" 2>&1); then
        print_status "Added app: $app_name (port $port)"
    else
        print_error "$result"
        exit 1
    fi
}

# Remove an app
remove_app() {
    local app_name="$1"
    check_kson_cli

    local result
    if result=$(kson remove-app "$app_name" 2>&1); then
        print_status "Removed app: $app_name"
    else
        print_error "$result"
        exit 1
    fi
}

# Open config in editor
edit_config() {
    local editor="${EDITOR:-${VISUAL:-vi}}"
    local config_file="${CONFIG_DIR}/services.kson"

    # Ensure user config exists
    if [ ! -f "$config_file" ]; then
        local default_config="${SCRIPT_DIR}/devstack-services.kson"
        if [ -f "$default_config" ]; then
            mkdir -p "${CONFIG_DIR}"
            cp "$default_config" "$config_file"
            print_status "Created user config at $config_file"
        else
            print_error "No default config to copy from"
            exit 1
        fi
    fi

    exec "$editor" "$config_file"
}

# Show config file path
show_path() {
    local config_file="${CONFIG_DIR}/services.kson"
    if [ -f "$config_file" ]; then
        echo "$config_file"
    elif [ -f "${SCRIPT_DIR}/devstack-services.kson" ]; then
        echo "${SCRIPT_DIR}/devstack-services.kson"
    else
        print_error "No config file found"
        exit 1
    fi
}

# Migrate from old apps.conf format to KSON
migrate_conf_to_kson() {
    local old_conf="${CONFIG_DIR}/apps.conf"
    local new_kson="${CONFIG_DIR}/services.kson"
    local backup_conf="${CONFIG_DIR}/apps.conf.bak"

    # Check if old config exists
    if [ ! -f "$old_conf" ]; then
        print_info "No legacy apps.conf found at $old_conf"
        print_info "Nothing to migrate."
        return 0
    fi

    # Check if new config already exists
    if [ -f "$new_kson" ]; then
        print_warning "KSON config already exists at $new_kson"
        if ! gum_confirm "Overwrite existing services.kson?"; then
            print_info "Migration cancelled."
            return 0
        fi
    fi

    print_header "Migrating apps.conf to services.kson..."

    # Build KSON content
    local kson_content="# Devstack Services Configuration (KSON format)
# Migrated from apps.conf on $(date +%Y-%m-%d)
#
# Set DEVSTACK_APPS environment variable to your projects base path
# Example: export DEVSTACK_APPS=~/dev

{
  apps: ["

    local first=true
    local app_count=0

    # Read the old config file
    while IFS= read -r line || [ -n "$line" ]; do
        # Skip empty lines and comments
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

        # Parse pipe-delimited format: APP_NAME|PORT|WORKING_DIRECTORY|START_COMMAND
        IFS='|' read -r name port dir cmd <<< "$line"

        # Skip if missing required fields
        [[ -z "$name" || -z "$port" ]] && continue

        # Convert $DEVSTACK_APPS to {DEVSTACK_APPS}
        dir="${dir//\$DEVSTACK_APPS/{DEVSTACK_APPS}}"
        # Also handle ${DEVSTACK_APPS} format
        dir="${dir//\$\{DEVSTACK_APPS\}/{DEVSTACK_APPS}}"

        # Default command if not specified
        [[ -z "$cmd" ]] && cmd="pnpm dev"

        # Add comma separator after first entry
        if [ "$first" = true ]; then
            first=false
        else
            kson_content+=""
        fi

        # Build the app entry (KSON format - no commas between properties)
        kson_content+="
    {
      name: '${name}'
      port: ${port}
      dir: '${dir}'
      cmd: '${cmd}'
      deps: []
      aws: false
    }"

        app_count=$((app_count + 1))

    done < "$old_conf"

    # Close the KSON structure
    kson_content+="
  ]
}
"

    if [ "$app_count" -eq 0 ]; then
        print_warning "No apps found in apps.conf"
        return 1
    fi

    # Ensure config directory exists
    mkdir -p "${CONFIG_DIR}"

    # Write new KSON file
    echo "$kson_content" > "$new_kson"
    print_status "Created $new_kson with $app_count apps"

    # Backup old config
    mv "$old_conf" "$backup_conf"
    print_status "Backed up old config to $backup_conf"

    print_status "Migration complete!"
    print_info "Run 'devstack config list' to verify the migration"
    print_info "Edit dependencies with 'devstack config <app> deps \"dep1 dep2\"'"

    return 0
}

# Check if migration is needed (for auto-migration on install)
check_migration_needed() {
    local old_conf="${CONFIG_DIR}/apps.conf"
    local new_kson="${CONFIG_DIR}/services.kson"

    # Migration needed if old config exists and new one doesn't
    if [ -f "$old_conf" ] && [ ! -f "$new_kson" ]; then
        return 0  # true - migration needed
    fi
    return 1  # false - no migration needed
}

# Auto-migrate (non-interactive, for use in install scripts)
auto_migrate() {
    local old_conf="${CONFIG_DIR}/apps.conf"
    local new_kson="${CONFIG_DIR}/services.kson"

    if ! check_migration_needed; then
        return 0
    fi

    print_info "Detected legacy apps.conf, auto-migrating to KSON format..."

    # Run migration without confirmation prompts
    local backup_conf="${CONFIG_DIR}/apps.conf.bak"

    # Build KSON content (same logic as migrate_conf_to_kson but non-interactive)
    local kson_content="# Devstack Services Configuration (KSON format)
# Auto-migrated from apps.conf on $(date +%Y-%m-%d)
#
# Set DEVSTACK_APPS environment variable to your projects base path
# Example: export DEVSTACK_APPS=~/dev

{
  apps: ["

    local first=true
    local app_count=0

    while IFS= read -r line || [ -n "$line" ]; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        IFS='|' read -r name port dir cmd <<< "$line"
        [[ -z "$name" || -z "$port" ]] && continue

        dir="${dir//\$DEVSTACK_APPS/{DEVSTACK_APPS}}"
        dir="${dir//\$\{DEVSTACK_APPS\}/{DEVSTACK_APPS}}"
        [[ -z "$cmd" ]] && cmd="pnpm dev"

        if [ "$first" = true ]; then
            first=false
        fi

        kson_content+="
    {
      name: '${name}'
      port: ${port}
      dir: '${dir}'
      cmd: '${cmd}'
      deps: []
      aws: false
    }"
        app_count=$((app_count + 1))
    done < "$old_conf"

    kson_content+="
  ]
}
"

    if [ "$app_count" -eq 0 ]; then
        return 1
    fi

    mkdir -p "${CONFIG_DIR}"
    echo "$kson_content" > "$new_kson"
    mv "$old_conf" "$backup_conf"
    print_status "Auto-migrated $app_count apps from apps.conf to services.kson"

    return 0
}

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack config' 'Service configuration manager'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack config [COMMAND] [OPTIONS]"
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    (no args)             List all configured apps
    list                  List all configured apps
    <app>                 Show all config for an app
    <app> <field>         Get a field value
    <app> <field> <value> Set a field value
    add <app> [port] [dir] Add a new app
    rm <app>              Remove an app
    edit                  Open config in $EDITOR
    path                  Show config file path
    migrate               Migrate from legacy apps.conf to KSON
    help                  Show this help
EOF
        echo ""
        gum style --foreground 86 --bold "FIELDS"
        cat << 'EOF'
    name             App identifier (used in commands)
    port             Port number the app runs on
    dir              Working directory (supports {DEVSTACK_APPS})
    deps             Dependencies (space-separated app names)
    cmd              Custom start command (optional)
    aws              Mount ~/.aws into container (true/false)
    app_type         App type: api or frontend
    git_worktree     Enable worktree management (true/false)
    locked_worktrees Worktrees protected from deletion (space-separated)
EOF
        echo ""
        gum style --foreground 86 --bold "EXAMPLES"
        cat << 'EOF'
    devstack config                     # List all apps
    devstack config api                 # Show api config
    devstack config api port 3333       # Set api port
    devstack config add myapp 8080      # Add new app
    devstack config edit                # Open in editor
EOF
        echo ""
        gum style --foreground 86 --bold "CONFIG FILE"
        echo "    ~/.devstack/services.kson"
    else
        cat << 'EOF'
devstack config - Manage service configuration

USAGE:
    devstack config [COMMAND] [OPTIONS]

COMMANDS:
    (no args)             List all configured apps
    list                  List all configured apps
    <app>                 Show all config for an app
    <app> <field>         Get a field value
    <app> <field> <value> Set a field value
    add <app> [port] [dir] Add a new app
    rm <app>              Remove an app
    edit                  Open config in $EDITOR
    path                  Show config file path
    migrate               Migrate from legacy apps.conf to KSON
    help                  Show this help

FIELDS:
    name             App identifier (used in commands)
    port             Port number the app runs on
    dir              Working directory (supports {DEVSTACK_APPS} variable)
    deps             Dependencies (space-separated app names)
    cmd              Custom start command (optional)
    aws              Mount ~/.aws into container (true/false)
    app_type         App type: api or frontend
    git_worktree     Enable worktree management (true/false)
    locked_worktrees Worktrees protected from deletion (space-separated)

EXAMPLES:
    devstack config                     # List all apps
    devstack config api                 # Show api config
    devstack config api port            # Get api port
    devstack config api port 3333       # Set api port to 3333
    devstack config api deps "auth db"  # Set api dependencies
    devstack config api aws true        # Enable AWS credentials mount
    devstack config add myapp 8080      # Add new app on port 8080
    devstack config rm myapp            # Remove myapp
    devstack config edit                # Open in editor

CONFIG FILE:
    User config: ~/.devstack/services.kson
    Default: <install-dir>/devstack-services.kson

    The user config is created automatically when you first modify settings.
EOF
    fi
}

# Main
main() {
    init_config_dirs

    local cmd="${1:-}"
    shift 2>/dev/null || true

    case "$cmd" in
        ""|list)
            list_apps
            ;;
        help|--help|-h)
            show_help
            ;;
        edit)
            edit_config
            ;;
        path)
            show_path
            ;;
        migrate)
            migrate_conf_to_kson
            ;;
        auto-migrate)
            auto_migrate
            ;;
        add)
            if [ -z "$1" ]; then
                print_error "Specify app name: devstack config add <name> [port] [dir]"
                exit 1
            fi
            add_app "$@"
            ;;
        rm|remove)
            if [ -z "$1" ]; then
                print_error "Specify app name: devstack config rm <name>"
                exit 1
            fi
            remove_app "$1"
            ;;
        *)
            # First arg is app name
            local app_name="$cmd"
            local field="${1:-}"
            local value="${2:-}"

            if [ -z "$field" ]; then
                # Show all config for app
                if ! get_app_config "$app_name" 2>/dev/null; then
                    print_error "App not found: $app_name"
                    exit 1
                fi
            elif [ -z "$value" ]; then
                # Get field value
                local result
                if result=$(get_field "$app_name" "$field" 2>/dev/null); then
                    echo "$result"
                else
                    print_error "Field not found: $app_name.$field"
                    exit 1
                fi
            else
                # Set field value
                set_field "$app_name" "$field" "$value"
            fi
            ;;
    esac
}

main "$@"
