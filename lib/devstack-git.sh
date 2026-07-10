#!/bin/bash
# devstack-git - Git utilities for devstack apps
# Provides git operations across configured local development apps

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

# Get app directory (expanded)
get_app_dir() {
    local app_name="$1"
    kson get-app "$app_name" dir --expand 2>/dev/null
}

# Check if directory is a git repository
is_git_repo() {
    local dir="$1"
    [ -d "$dir/.git" ] || git -C "$dir" rev-parse --git-dir >/dev/null 2>&1
}

# Get current branch name
get_branch() {
    local dir="$1"
    git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null
}

# Check if branch has remote tracking
has_remote_tracking() {
    local dir="$1"
    git -C "$dir" rev-parse --abbrev-ref '@{upstream}' >/dev/null 2>&1
}

# Get remote tracking branch
get_tracking_branch() {
    local dir="$1"
    git -C "$dir" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null
}

# Check if local is ahead of remote
get_ahead_behind() {
    local dir="$1"
    local result=""

    if has_remote_tracking "$dir"; then
        local ahead=$(git -C "$dir" rev-list --count '@{upstream}..HEAD' 2>/dev/null || echo 0)
        local behind=$(git -C "$dir" rev-list --count 'HEAD..@{upstream}' 2>/dev/null || echo 0)

        if [ "$ahead" -gt 0 ] && [ "$behind" -gt 0 ]; then
            result="↑${ahead} ↓${behind}"
        elif [ "$ahead" -gt 0 ]; then
            result="↑${ahead}"
        elif [ "$behind" -gt 0 ]; then
            result="↓${behind}"
        else
            result="="
        fi
    else
        result="no remote"
    fi

    echo "$result"
}

# Check if there are uncommitted changes
has_uncommitted_changes() {
    local dir="$1"
    ! git -C "$dir" diff --quiet 2>/dev/null || ! git -C "$dir" diff --cached --quiet 2>/dev/null
}

# Check if there are untracked files
has_untracked_files() {
    local dir="$1"
    [ -n "$(git -C "$dir" ls-files --others --exclude-standard 2>/dev/null)" ]
}

# Get working tree status summary
get_working_status() {
    local dir="$1"
    local status=""

    if has_uncommitted_changes "$dir"; then
        status="modified"
    fi

    if has_untracked_files "$dir"; then
        [ -n "$status" ] && status="$status, "
        status="${status}untracked"
    fi

    [ -z "$status" ] && status="clean"
    echo "$status"
}

# Show branch for one or all apps
cmd_branch() {
    local filter_app="$1"

    if [ -n "$filter_app" ]; then
        local dir="$(get_app_dir "$filter_app")"
        if [ -z "$dir" ]; then
            print_error "Unknown app: $filter_app"
            return 1
        fi
        if [ ! -d "$dir" ]; then
            print_error "Directory not found: $dir"
            return 1
        fi
        if ! is_git_repo "$dir"; then
            print_error "Not a git repository: $dir"
            return 1
        fi
        get_branch "$dir"
    else
        echo ""
        print_table_header "$(printf "%-22s %-30s %s" "APP" "BRANCH" "SYNC")"
        echo "──────────────────────────────────────────────────────────────────"

        for app in $APPS_LIST; do
            local dir="$(get_app_dir "$app")"
            if [ -d "$dir" ] && is_git_repo "$dir"; then
                local branch="$(get_branch "$dir")"
                local sync="$(get_ahead_behind "$dir")"

                local sync_display="$sync"
                if [ "$HAS_GUM" = true ]; then
                    case "$sync" in
                        "=")
                            sync_display=$(gum style --foreground 46 "$sync")
                            ;;
                        "no remote")
                            sync_display=$(gum style --foreground 208 "$sync")
                            ;;
                        *)
                            sync_display=$(gum style --foreground 226 "$sync")
                            ;;
                    esac
                else
                    case "$sync" in
                        "=")
                            sync_display="${GREEN}${sync}${NC}"
                            ;;
                        "no remote")
                            sync_display="${YELLOW}${sync}${NC}"
                            ;;
                        *)
                            sync_display="${YELLOW}${sync}${NC}"
                            ;;
                    esac
                fi

                printf "%-22s %-30s %b\n" "$app" "$branch" "$sync_display"
            else
                printf "%-22s %-30s %s\n" "$app" "-" "(not a git repo)"
            fi
        done
        echo ""
    fi
}

# Show git status for one or all apps
cmd_status() {
    local filter_app="$1"

    if [ -n "$filter_app" ]; then
        local dir="$(get_app_dir "$filter_app")"
        if [ -z "$dir" ]; then
            print_error "Unknown app: $filter_app"
            return 1
        fi
        if [ ! -d "$dir" ]; then
            print_error "Directory not found: $dir"
            return 1
        fi
        if ! is_git_repo "$dir"; then
            print_error "Not a git repository: $dir"
            return 1
        fi

        echo ""
        print_header "$filter_app"
        echo "  Directory:  $dir"
        echo "  Branch:     $(get_branch "$dir")"

        if has_remote_tracking "$dir"; then
            echo "  Tracking:   $(get_tracking_branch "$dir")"
            echo "  Sync:       $(get_ahead_behind "$dir")"
        else
            echo "  Tracking:   (none)"
        fi

        echo "  Working:    $(get_working_status "$dir")"
        echo ""

        # Show brief git status
        print_header "Git status:"
        git -C "$dir" status --short
        echo ""
    else
        echo ""
        print_table_header "$(printf "%-22s %-25s %-12s %-12s %s" "APP" "BRANCH" "TRACKING" "SYNC" "WORKING")"
        echo "──────────────────────────────────────────────────────────────────────────────────────"

        for app in $APPS_LIST; do
            local dir="$(get_app_dir "$app")"
            if [ -d "$dir" ] && is_git_repo "$dir"; then
                local branch="$(get_branch "$dir")"
                local tracking="yes"
                local sync="$(get_ahead_behind "$dir")"
                local working="$(get_working_status "$dir")"

                if ! has_remote_tracking "$dir"; then
                    tracking="no"
                fi

                # Color coding
                local working_display="$working"
                local tracking_display="$tracking"

                if [ "$HAS_GUM" = true ]; then
                    if [ "$working" = "clean" ]; then
                        working_display=$(gum style --foreground 46 "$working")
                    else
                        working_display=$(gum style --foreground 226 "$working")
                    fi
                    if [ "$tracking" = "yes" ]; then
                        tracking_display=$(gum style --foreground 46 "$tracking")
                    else
                        tracking_display=$(gum style --foreground 208 "$tracking")
                    fi
                else
                    if [ "$working" = "clean" ]; then
                        working_display="${GREEN}${working}${NC}"
                    else
                        working_display="${YELLOW}${working}${NC}"
                    fi
                    if [ "$tracking" = "yes" ]; then
                        tracking_display="${GREEN}${tracking}${NC}"
                    else
                        tracking_display="${YELLOW}${tracking}${NC}"
                    fi
                fi

                printf "%-22s %-25s %-12b %-12s %b\n" "$app" "$branch" "$tracking_display" "$sync" "$working_display"
            else
                printf "%-22s %-25s %-12s %-12s %s\n" "$app" "-" "-" "-" "(not a git repo)"
            fi
        done
        echo ""
    fi
}

# List branches for an app
cmd_branches() {
    local app="$1"
    local show_remote="$2"

    if [ -z "$app" ]; then
        print_error "App name required"
        echo "Usage: devstack-git branches <app> [--remote|-r|--all|-a]"
        return 1
    fi

    local dir="$(get_app_dir "$app")"
    if [ -z "$dir" ]; then
        print_error "Unknown app: $app"
        return 1
    fi
    if [ ! -d "$dir" ]; then
        print_error "Directory not found: $dir"
        return 1
    fi
    if ! is_git_repo "$dir"; then
        print_error "Not a git repository: $dir"
        return 1
    fi

    echo ""
    print_header "$app branches"
    echo "  Directory: $dir"
    echo ""

    case "$show_remote" in
        --remote|-r)
            print_header "Remote branches:"
            git -C "$dir" branch -r
            ;;
        --all|-a)
            print_header "All branches:"
            git -C "$dir" branch -a
            ;;
        *)
            print_header "Local branches:"
            git -C "$dir" branch
            ;;
    esac
    echo ""
}

# Checkout a branch for an app
cmd_checkout() {
    local app="$1"
    local branch="$2"
    local create_flag="$3"

    if [ -z "$app" ] || [ -z "$branch" ]; then
        print_error "App name and branch required"
        echo "Usage: devstack-git checkout <app> <branch> [-b]"
        return 1
    fi

    local dir="$(get_app_dir "$app")"
    if [ -z "$dir" ]; then
        print_error "Unknown app: $app"
        return 1
    fi
    if [ ! -d "$dir" ]; then
        print_error "Directory not found: $dir"
        return 1
    fi
    if ! is_git_repo "$dir"; then
        print_error "Not a git repository: $dir"
        return 1
    fi

    echo "Checking out '$branch' in $app..."

    if [ "$create_flag" = "-b" ]; then
        git -C "$dir" checkout -b "$branch"
    else
        git -C "$dir" checkout "$branch"
    fi

    print_status "$app is now on branch: $(get_branch "$dir")"
}

# Fetch updates for one or all apps
cmd_fetch() {
    local filter_app="$1"

    if [ -n "$filter_app" ]; then
        local dir="$(get_app_dir "$filter_app")"
        if [ -z "$dir" ]; then
            print_error "Unknown app: $filter_app"
            return 1
        fi
        if [ ! -d "$dir" ] || ! is_git_repo "$dir"; then
            print_error "Not a git repository: $dir"
            return 1
        fi

        echo "Fetching $filter_app..."
        git -C "$dir" fetch --all --prune
        print_status "Fetched $filter_app"
    else
        echo "Fetching all apps..."
        for app in $APPS_LIST; do
            local dir="$(get_app_dir "$app")"
            if [ -d "$dir" ] && is_git_repo "$dir"; then
                printf "  %-20s " "$app"
                if git -C "$dir" fetch --all --prune 2>/dev/null; then
                    echo "✓"
                else
                    echo "✗"
                fi
            fi
        done
        print_status "Fetch complete"
    fi
}

# Pull updates for one or all apps
cmd_pull() {
    local filter_app="$1"

    if [ -n "$filter_app" ]; then
        local dir="$(get_app_dir "$filter_app")"
        if [ -z "$dir" ]; then
            print_error "Unknown app: $filter_app"
            return 1
        fi
        if [ ! -d "$dir" ] || ! is_git_repo "$dir"; then
            print_error "Not a git repository: $dir"
            return 1
        fi

        echo "Pulling $filter_app..."
        git -C "$dir" pull
        print_status "Pulled $filter_app"
    else
        echo "Pulling all apps..."
        for app in $APPS_LIST; do
            local dir="$(get_app_dir "$app")"
            if [ -d "$dir" ] && is_git_repo "$dir" && has_remote_tracking "$dir"; then
                printf "  %-20s " "$app"
                if git -C "$dir" pull 2>/dev/null; then
                    echo "✓"
                else
                    echo "✗ (conflicts or no tracking)"
                fi
            fi
        done
        print_status "Pull complete"
    fi
}

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack-git' 'Git Utilities for devstack Apps'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack-git [COMMAND] [APP_NAME] [OPTIONS]"
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    branch [app]              Show current branch (all apps if no app specified)
    status [app]              Show git status with tracking info
    branches <app> [-r|-a]    List branches (-r remote, -a all)
    checkout <app> <branch>   Checkout a branch (-b to create)
    fetch [app]               Fetch from remote (all apps if no app specified)
    pull [app]                Pull from remote (all apps if no app specified)
    help                      Show this help message
EOF
        echo ""
        gum style --foreground 86 --bold "EXAMPLES"
        cat << 'EOF'
    devstack-git branch              # Show branches for all apps
    devstack-git branch api          # Show branch for api app
    devstack-git status              # Show git status for all apps
    devstack-git status auth         # Show detailed status for auth
    devstack-git branches api -a     # List all branches for api
    devstack-git checkout api main   # Checkout main branch in api
    devstack-git checkout api feat -b  # Create and checkout new branch
    devstack-git fetch               # Fetch all apps
    devstack-git pull api            # Pull latest for api
EOF
    else
        cat << 'EOF'
devstack-git - Git Utilities for devstack Apps

USAGE:
    devstack-git [COMMAND] [APP_NAME] [OPTIONS]

COMMANDS:
    branch [app]              Show current branch (all apps if no app specified)
    status [app]              Show git status with tracking info
    branches <app> [-r|-a]    List branches (-r remote, -a all)
    checkout <app> <branch>   Checkout a branch (-b to create)
    fetch [app]               Fetch from remote (all apps if no app specified)
    pull [app]                Pull from remote (all apps if no app specified)
    help                      Show this help message

EXAMPLES:
    devstack-git branch              # Show branches for all apps
    devstack-git branch api          # Show branch for api app
    devstack-git status              # Show git status for all apps
    devstack-git status auth         # Show detailed status for auth
    devstack-git branches api -a     # List all branches for api
    devstack-git checkout api main   # Checkout main branch in api
    devstack-git checkout api feat -b  # Create and checkout new branch
    devstack-git fetch               # Fetch all apps
    devstack-git pull api            # Pull latest for api
EOF
    fi
}

# Main
main() {
    init_config
    load_apps

    local cmd="${1:-branch}"
    shift 2>/dev/null || true

    case "$cmd" in
        branch|br)
            cmd_branch "$1"
            ;;
        status|st)
            cmd_status "$1"
            ;;
        branches|brs)
            cmd_branches "$1" "$2"
            ;;
        checkout|co)
            cmd_checkout "$1" "$2" "$3"
            ;;
        fetch)
            cmd_fetch "$1"
            ;;
        pull)
            cmd_pull "$1"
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
