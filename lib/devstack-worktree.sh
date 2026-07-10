#!/bin/bash
# devstack-worktree - Git worktree management for devstack repos
# Provides centralized worktree operations for repos with git_worktree enabled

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

# Repo list (populated by load_repos)
REPOS_LIST=""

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

# Load repo names into REPOS_LIST
load_repos() {
    REPOS_LIST=""
    REPOS_LIST=$(kson list-repos 2>/dev/null | tr '\n' ' ')
    REPOS_LIST="${REPOS_LIST% }"  # trim trailing space
}

# Get repo directory (expanded)
get_repo_dir() {
    local repo_name="$1"
    kson get-repo "$repo_name" dir --expand 2>/dev/null
}

# Get repo git_worktree setting
get_repo_worktree_enabled() {
    local repo_name="$1"
    local value
    value=$(kson get-repo "$repo_name" git_worktree 2>/dev/null)
    [ "$value" = "true" ]
}

# Get locked worktrees for a repo (returns space-separated list)
get_repo_locked_worktrees() {
    local repo_name="$1"
    kson get-repo "$repo_name" locked_worktrees 2>/dev/null
}

# Check if a worktree directory name is locked
is_worktree_locked() {
    local repo_name="$1"
    local worktree_name="$2"
    local locked
    locked=$(get_repo_locked_worktrees "$repo_name")

    # Check if worktree_name matches any locked name
    for locked_name in $locked; do
        if [ "$worktree_name" = "$locked_name" ]; then
            return 0
        fi
    done
    return 1
}

# Get current user's git username prefix (for branch naming)
get_user_prefix() {
    local git_user
    git_user=$(git config user.name 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | cut -d' ' -f1)
    if [ -z "$git_user" ]; then
        git_user=$(whoami)
    fi
    echo "$git_user"
}

# Check if directory is a worktree-enabled bare repository
# Returns 0 if it's a bare repo worktree structure, 1 otherwise
is_worktree_repo() {
    local dir="$1"

    # Check for .bare directory (our worktree convention)
    if [ -d "$dir/.bare" ]; then
        return 0
    fi

    # Check if .git is a file pointing to a bare repo (worktree checkout)
    if [ -f "$dir/.git" ]; then
        local git_dir
        git_dir=$(cat "$dir/.git" 2>/dev/null | sed 's/^gitdir: //')
        if [ -n "$git_dir" ] && [[ "$git_dir" == *".bare"* ]]; then
            return 0
        fi
    fi

    return 1
}

# Get the bare repo path for a worktree-enabled app
get_bare_repo_path() {
    local dir="$1"

    if [ -d "$dir/.bare" ]; then
        echo "$dir/.bare"
    elif [ -f "$dir/.git" ]; then
        local git_dir
        git_dir=$(cat "$dir/.git" 2>/dev/null | sed 's/^gitdir: //')
        # Navigate up from worktree gitdir to bare repo
        if [ -n "$git_dir" ]; then
            # The gitdir is like /path/to/repo/.bare/worktrees/branch-name
            # We want /path/to/repo/.bare
            echo "$git_dir" | sed 's|/worktrees/.*$||'
        fi
    fi
}

# Get the worktree base directory (parent of .bare and worktree dirs)
get_worktree_base() {
    local dir="$1"
    local bare_path
    bare_path=$(get_bare_repo_path "$dir")

    if [ -n "$bare_path" ]; then
        dirname "$bare_path"
    fi
}

# List all worktrees for a directory
list_worktrees() {
    local dir="$1"
    local base
    base=$(get_worktree_base "$dir")

    if [ -z "$base" ] || [ ! -d "$base/.bare" ]; then
        return 1
    fi

    git -C "$base/.bare" worktree list 2>/dev/null
}

# Get list of worktree-enabled repos
get_worktree_repos() {
    local repos=""
    for repo in $REPOS_LIST; do
        if get_repo_worktree_enabled "$repo"; then
            repos="$repos $repo"
        fi
    done
    echo "${repos# }"  # trim leading space
}

# Convert branch name to worktree directory name
branch_to_dirname() {
    local branch="$1"
    # Replace slashes with dashes for directory names
    echo "$branch" | tr '/' '-'
}

# Show status of all worktree-enabled repos
cmd_status() {
    echo ""
    print_header "Worktree-enabled Repos"
    echo ""

    local worktree_repos
    worktree_repos=$(get_worktree_repos)

    if [ -z "$worktree_repos" ]; then
        print_warning "No repos have git_worktree enabled"
        echo ""
        echo "Add repos with git_worktree: true in services.kson"
        echo ""
        return 0
    fi

    print_table_header "$(printf "%-20s %-12s %-8s %s" "REPO" "STATUS" "TREES" "DIRECTORY")"
    echo "────────────────────────────────────────────────────────────────────────────"

    for repo in $worktree_repos; do
        local dir
        dir=$(get_repo_dir "$repo")

        local status="not setup"
        local tree_count="-"
        local status_display

        if [ -d "$dir" ]; then
            if is_worktree_repo "$dir"; then
                status="active"
                local base
                base=$(get_worktree_base "$dir")
                if [ -n "$base" ]; then
                    tree_count=$(git -C "$base/.bare" worktree list 2>/dev/null | wc -l | tr -d ' ')
                fi
            else
                status="regular"
            fi
        else
            status="missing"
        fi

        # Color the status
        if [ "$HAS_GUM" = true ]; then
            case "$status" in
                active)
                    status_display=$(gum style --foreground 46 "$status")
                    ;;
                regular)
                    status_display=$(gum style --foreground 226 "$status")
                    ;;
                *)
                    status_display=$(gum style --foreground 244 "$status")
                    ;;
            esac
        else
            case "$status" in
                active)
                    status_display="${GREEN}${status}${NC}"
                    ;;
                regular)
                    status_display="${YELLOW}${status}${NC}"
                    ;;
                *)
                    status_display="${RED}${status}${NC}"
                    ;;
            esac
        fi

        printf "%-20s %-12b %-8s %s\n" "$repo" "$status_display" "$tree_count" "$dir"
    done

    echo ""
    echo "Status: active = worktree structure, regular = standard git repo, not setup = needs 'devstack worktree setup'"
    echo ""
}

# List worktrees for a repo (or all worktree-enabled repos)
cmd_list() {
    local filter_repo="$1"

    if [ -n "$filter_repo" ]; then
        # List worktrees for specific repo
        local dir
        dir=$(get_repo_dir "$filter_repo")

        if [ -z "$dir" ]; then
            print_error "Unknown repo: $filter_repo"
            return 1
        fi

        if ! is_worktree_repo "$dir"; then
            print_error "$filter_repo is not using worktree structure"
            echo "Run 'devstack worktree setup $filter_repo' to convert it"
            return 1
        fi

        echo ""
        print_header "$filter_repo worktrees"
        echo "  Base: $(get_worktree_base "$dir")"
        echo ""

        local base
        base=$(get_worktree_base "$dir")
        git -C "$base/.bare" worktree list
        echo ""
    else
        # List worktrees for all worktree-enabled repos
        local worktree_repos
        worktree_repos=$(get_worktree_repos)

        if [ -z "$worktree_repos" ]; then
            print_warning "No repos have git_worktree enabled"
            return 0
        fi

        for repo in $worktree_repos; do
            local dir
            dir=$(get_repo_dir "$repo")

            if [ -d "$dir" ] && is_worktree_repo "$dir"; then
                echo ""
                print_header "$repo"
                local base
                base=$(get_worktree_base "$dir")
                git -C "$base/.bare" worktree list
            fi
        done
        echo ""
    fi
}

# Create a new worktree for a repo
cmd_create() {
    local repo="$1"
    local branch="$2"
    local base_branch=""

    # Parse remaining args
    shift 2 2>/dev/null || true
    while [ $# -gt 0 ]; do
        case "$1" in
            -*)
                print_error "Unknown flag: $1"
                echo ""
                echo "Usage: devstack worktree create <repo> <branch> [base-branch]"
                return 1
                ;;
            *)
                # If not a flag, it's the base branch
                if [ -z "$base_branch" ]; then
                    base_branch="$1"
                fi
                ;;
        esac
        shift
    done

    if [ -z "$repo" ] || [ -z "$branch" ]; then
        print_error "Usage: devstack worktree create <repo> <branch> [base-branch]"
        echo ""
        echo "Examples:"
        echo "  devstack worktree create api feat/lea-1234/new-feature"
        echo "  devstack worktree create api fix/hotfix main"
        return 1
    fi

    local dir
    dir=$(get_repo_dir "$repo")

    if [ -z "$dir" ]; then
        print_error "Unknown repo: $repo"
        return 1
    fi

    if ! is_worktree_repo "$dir"; then
        print_error "$repo is not using worktree structure"
        echo "Run 'devstack worktree setup $repo' to convert it first"
        return 1
    fi

    local base
    base=$(get_worktree_base "$dir")
    local bare_repo="$base/.bare"

    # Get default branch from repo config if base_branch not specified
    if [ -z "$base_branch" ]; then
        base_branch=$(kson get-repo "$repo" default_branch 2>/dev/null)
        [ -z "$base_branch" ] && base_branch="main"
    fi

    # Add user prefix to branch if not already present
    local user_prefix
    user_prefix=$(get_user_prefix)
    if [[ "$branch" != "$user_prefix/"* ]] && [[ "$branch" != "feat/"* ]] && [[ "$branch" != "fix/"* ]] && [[ "$branch" != "feature/"* ]]; then
        branch="$user_prefix/$branch"
        print_info "Using branch name: $branch"
    fi

    # Convert branch to directory name
    local worktree_dirname
    worktree_dirname=$(branch_to_dirname "$branch")
    local worktree_path="$base/$worktree_dirname"

    # Check if worktree already exists
    if [ -d "$worktree_path" ]; then
        print_error "Worktree directory already exists: $worktree_path"
        return 1
    fi

    print_header "Creating worktree for $repo"
    echo "  Branch: $branch"
    echo "  Base: $base_branch"
    echo "  Path: $worktree_path"
    echo ""

    # Fetch latest
    print_info "Fetching latest from remote..."
    git -C "$bare_repo" fetch --all --prune

    # Check if branch already exists (remote or local)
    local branch_exists=false
    if git -C "$bare_repo" show-ref --verify --quiet "refs/heads/$branch" 2>/dev/null; then
        branch_exists=true
        print_info "Branch $branch already exists locally"
    elif git -C "$bare_repo" show-ref --verify --quiet "refs/remotes/origin/$branch" 2>/dev/null; then
        branch_exists=true
        print_info "Branch $branch exists on remote"
    fi

    # Create the worktree
    if [ "$branch_exists" = true ]; then
        print_info "Creating worktree from existing branch..."
        git -C "$bare_repo" worktree add "$worktree_path" "$branch"
    else
        print_info "Creating worktree with new branch from $base_branch..."
        # Make sure base branch is up to date
        if git -C "$bare_repo" show-ref --verify --quiet "refs/remotes/origin/$base_branch" 2>/dev/null; then
            git -C "$bare_repo" worktree add -b "$branch" "$worktree_path" "origin/$base_branch"
        else
            git -C "$bare_repo" worktree add -b "$branch" "$worktree_path" "$base_branch"
        fi
    fi

    print_status "Worktree created at $worktree_path"

    # Install dependencies
    if [ -f "$worktree_path/package.json" ]; then
        print_info "Installing dependencies..."
        cd "$worktree_path"
        if command -v pnpm >/dev/null 2>&1; then
            pnpm install
        elif command -v npm >/dev/null 2>&1; then
            npm install
        fi
        print_status "Dependencies installed"
    fi

    # Generate environment files if .env.example exists
    if [ -f "$worktree_path/.env.example" ] && [ ! -f "$worktree_path/.env" ]; then
        print_info "Copying .env.example to .env..."
        cp "$worktree_path/.env.example" "$worktree_path/.env"
        print_status "Environment file created (review and update as needed)"
    fi

    echo ""
    print_status "Worktree ready: $worktree_path"
    echo ""
    echo "To work in this worktree:"
    echo "  cd $worktree_path"
    echo ""
    echo "To switch devstack to use this worktree:"
    echo "  devstack config $repo dir '$worktree_path'"
    echo ""
}

# Delete a worktree for a repo
cmd_delete() {
    local repo=""
    local worktree_name=""
    local delete_remote=false
    local close_pr=false

    # Parse arguments
    while [ $# -gt 0 ]; do
        case "$1" in
            --delete-remote|-r)
                delete_remote=true
                ;;
            --close-pr|-p)
                close_pr=true
                ;;
            -rp|-pr)
                delete_remote=true
                close_pr=true
                ;;
            -*)
                print_error "Unknown flag: $1"
                return 1
                ;;
            *)
                if [ -z "$repo" ]; then
                    repo="$1"
                elif [ -z "$worktree_name" ]; then
                    worktree_name="$1"
                fi
                ;;
        esac
        shift
    done

    if [ -z "$repo" ]; then
        print_error "Usage: devstack worktree delete <repo> [worktree] [--delete-remote|-r] [--close-pr|-p]"
        echo ""
        echo "Options:"
        echo "  --delete-remote, -r  Also delete the remote branch"
        echo "  --close-pr, -p       Also close any PR for this branch"
        return 1
    fi

    local dir
    dir=$(get_repo_dir "$repo")

    if [ -z "$dir" ]; then
        print_error "Unknown repo: $repo"
        return 1
    fi

    if ! is_worktree_repo "$dir"; then
        print_error "$repo is not using worktree structure"
        return 1
    fi

    local base
    base=$(get_worktree_base "$dir")
    local bare_repo="$base/.bare"

    if [ -z "$worktree_name" ]; then
        # Interactive selection with gum
        print_header "Select worktree to delete"
        echo ""

        local worktrees
        worktrees=$(git -C "$bare_repo" worktree list --porcelain | grep "^worktree " | sed 's/^worktree //' | grep -v "\.bare$")

        if [ -z "$worktrees" ]; then
            print_warning "No worktrees to delete (only bare repo exists)"
            return 0
        fi

        if [ "$HAS_GUM" = true ]; then
            local selected
            selected=$(echo "$worktrees" | gum choose --header "Select worktree to delete:")
            if [ -z "$selected" ]; then
                print_info "Cancelled"
                return 0
            fi
            worktree_name=$(basename "$selected")
        else
            echo "Available worktrees:"
            echo "$worktrees" | nl -ba
            echo ""
            read -p "Enter worktree path or number (or 'q' to cancel): " choice
            if [ "$choice" = "q" ] || [ -z "$choice" ]; then
                print_info "Cancelled"
                return 0
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]]; then
                worktree_name=$(echo "$worktrees" | sed -n "${choice}p")
            else
                worktree_name="$choice"
            fi
        fi
    fi

    # Find the worktree path
    local worktree_path=""
    local worktrees_output
    worktrees_output=$(git -C "$bare_repo" worktree list)

    # Check if worktree_name is a full path or just a name
    if [ -d "$worktree_name" ]; then
        worktree_path="$worktree_name"
    elif [ -d "$base/$worktree_name" ]; then
        worktree_path="$base/$worktree_name"
    else
        # Search in worktree list
        worktree_path=$(echo "$worktrees_output" | grep -E "^.*/$worktree_name\s" | awk '{print $1}')
        if [ -z "$worktree_path" ]; then
            # Try partial match
            worktree_path=$(echo "$worktrees_output" | grep "$worktree_name" | head -1 | awk '{print $1}')
        fi
    fi

    if [ -z "$worktree_path" ] || [ ! -d "$worktree_path" ]; then
        print_error "Worktree not found: $worktree_name"
        echo ""
        echo "Available worktrees:"
        git -C "$bare_repo" worktree list
        return 1
    fi

    # Don't allow deleting the bare repo
    if [[ "$worktree_path" == *".bare" ]]; then
        print_error "Cannot delete the bare repository"
        return 1
    fi

    # Check if worktree is locked (uses repo's locked_worktrees which includes default_branch)
    local worktree_dirname
    worktree_dirname=$(basename "$worktree_path")
    if is_worktree_locked "$repo" "$worktree_dirname"; then
        print_error "Worktree '$worktree_dirname' is locked"
        echo "This worktree is protected in the repo's locked_worktrees configuration"
        return 1
    fi

    # Get the branch name before we delete
    local branch_name
    branch_name=$(git -C "$worktree_path" rev-parse --abbrev-ref HEAD 2>/dev/null)

    # Confirm deletion
    echo ""
    print_warning "This will delete the worktree at: $worktree_path"
    if [ "$delete_remote" = true ]; then
        echo "  Also delete remote branch: origin/$branch_name"
    fi
    if [ "$close_pr" = true ]; then
        echo "  Also close any PR for branch: $branch_name"
    fi
    echo ""

    if ! gum_confirm "Delete this worktree?"; then
        print_info "Cancelled"
        return 0
    fi

    # Remove the worktree
    print_info "Removing worktree..."
    git -C "$bare_repo" worktree remove "$worktree_path" --force
    print_status "Worktree deleted: $worktree_path"

    # Delete remote branch if requested
    if [ "$delete_remote" = true ] && [ -n "$branch_name" ]; then
        print_info "Deleting remote branch origin/$branch_name..."
        if git -C "$bare_repo" push origin --delete "$branch_name" 2>/dev/null; then
            print_status "Remote branch deleted"
        else
            print_warning "Could not delete remote branch (may not exist or insufficient permissions)"
        fi
    fi

    # Close PR if requested
    if [ "$close_pr" = true ] && [ -n "$branch_name" ]; then
        if command -v gh >/dev/null 2>&1; then
            print_info "Closing PR for branch $branch_name..."
            # Get the repo from the remote URL
            local remote_url
            remote_url=$(git -C "$bare_repo" remote get-url origin 2>/dev/null)
            local gh_repo_path
            gh_repo_path=$(echo "$remote_url" | sed -E 's|.*github\.com[:/]||' | sed 's|\.git$||')

            if [ -n "$gh_repo_path" ]; then
                # Find and close PR by head branch
                local pr_number
                pr_number=$(gh pr list --repo "$gh_repo_path" --head "$branch_name" --json number --jq '.[0].number' 2>/dev/null)
                if [ -n "$pr_number" ] && [ "$pr_number" != "null" ]; then
                    if gh pr close "$pr_number" --repo "$gh_repo_path" 2>/dev/null; then
                        print_status "PR #$pr_number closed"
                    else
                        print_warning "Could not close PR #$pr_number"
                    fi
                else
                    print_info "No open PR found for branch $branch_name"
                fi
            fi
        else
            print_warning "gh CLI not installed, skipping PR close"
        fi
    fi

    echo ""
}

# Prune worktrees whose remote branches no longer exist
cmd_prune() {
    local repo="$1"
    local dry_run=false
    local prune_all=false

    # Parse flags
    shift 2>/dev/null || true
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run|-n)
                dry_run=true
                ;;
            --all|-a)
                prune_all=true
                ;;
        esac
        shift
    done

    if [ -z "$repo" ]; then
        print_error "Usage: devstack worktree prune <repo> [--dry-run] [--all]"
        echo ""
        echo "Options:"
        echo "  --dry-run, -n  Show what would be pruned without deleting"
        echo "  --all, -a      Remove all stale worktrees (with confirmation)"
        return 1
    fi

    local dir
    dir=$(get_repo_dir "$repo")

    if [ -z "$dir" ]; then
        print_error "Unknown repo: $repo"
        return 1
    fi

    if ! is_worktree_repo "$dir"; then
        print_error "$repo is not using worktree structure"
        return 1
    fi

    local base
    base=$(get_worktree_base "$dir")
    local bare_repo="$base/.bare"

    # Fetch latest to ensure we have current remote refs
    print_info "Fetching latest from remote..."
    git -C "$bare_repo" fetch --all --prune

    # Get all worktrees and check their status
    local stale_worktrees=()
    local stale_info=()

    echo ""
    print_header "Checking worktrees for $repo"
    echo ""

    # Parse worktree list
    local worktree_path=""
    local worktree_branch=""

    while IFS= read -r line; do
        if [[ "$line" == "worktree "* ]]; then
            worktree_path="${line#worktree }"
        elif [[ "$line" == "branch "* ]]; then
            worktree_branch="${line#branch refs/heads/}"
        elif [[ -z "$line" ]] && [[ -n "$worktree_path" ]]; then
            # End of worktree entry, process it
            if [[ "$worktree_path" != *".bare" ]] && [[ -n "$worktree_branch" ]]; then
                # Check if worktree is locked via config (includes default_branch)
                local worktree_dirname
                worktree_dirname=$(basename "$worktree_path")

                if ! is_worktree_locked "$repo" "$worktree_dirname"; then
                    # Check if remote branch exists
                    if ! git -C "$bare_repo" show-ref --verify --quiet "refs/remotes/origin/$worktree_branch" 2>/dev/null; then
                        # Branch doesn't exist on remote - check for local issues
                        local status_info=""
                        local has_issues=false

                        # Check for uncommitted changes
                        if [ -d "$worktree_path" ]; then
                            if ! git -C "$worktree_path" diff --quiet 2>/dev/null || \
                               ! git -C "$worktree_path" diff --cached --quiet 2>/dev/null; then
                                status_info="uncommitted changes"
                                has_issues=true
                            fi

                            # Check for unpushed commits
                            local unpushed
                            unpushed=$(git -C "$worktree_path" log --oneline "origin/$worktree_branch..HEAD" 2>/dev/null | wc -l | tr -d ' ')
                            if [ "$unpushed" -gt 0 ] 2>/dev/null; then
                                if [ -n "$status_info" ]; then
                                    status_info="$status_info, $unpushed unpushed commit(s)"
                                else
                                    status_info="$unpushed unpushed commit(s)"
                                fi
                                has_issues=true
                            fi
                        fi

                        stale_worktrees+=("$worktree_path")
                        if [ -n "$status_info" ]; then
                            stale_info+=("$worktree_branch [$status_info]")
                        else
                            stale_info+=("$worktree_branch")
                        fi
                    fi
                fi
            fi
            # Reset for next entry
            worktree_path=""
            worktree_branch=""
        fi
    done < <(git -C "$bare_repo" worktree list --porcelain; echo "")

    if [ ${#stale_worktrees[@]} -eq 0 ]; then
        print_status "No stale worktrees found"
        echo ""
        return 0
    fi

    # Display stale worktrees
    print_warning "Found ${#stale_worktrees[@]} stale worktree(s) (remote branch deleted):"
    echo ""

    for i in "${!stale_worktrees[@]}"; do
        local wt_path="${stale_worktrees[$i]}"
        local wt_info="${stale_info[$i]}"

        if [ "$HAS_GUM" = true ]; then
            if [[ "$wt_info" == *"["* ]]; then
                # Has issues - show in yellow
                gum style --foreground 226 "  $(basename "$wt_path"): $wt_info"
            else
                echo "  $(basename "$wt_path"): $wt_info"
            fi
        else
            if [[ "$wt_info" == *"["* ]]; then
                echo -e "  ${YELLOW}$(basename "$wt_path"): $wt_info${NC}"
            else
                echo "  $(basename "$wt_path"): $wt_info"
            fi
        fi
    done
    echo ""

    # Dry run - just show what would be deleted
    if [ "$dry_run" = true ]; then
        print_info "Dry run - no worktrees deleted"
        return 0
    fi

    # Interactive or all mode
    local to_delete=()

    if [ "$prune_all" = true ]; then
        # Warn about worktrees with issues
        local has_issues=false
        for info in "${stale_info[@]}"; do
            if [[ "$info" == *"["* ]]; then
                has_issues=true
                break
            fi
        done

        if [ "$has_issues" = true ]; then
            print_warning "Some worktrees have uncommitted changes or unpushed commits!"
            echo ""
        fi

        if ! gum_confirm "Delete all ${#stale_worktrees[@]} stale worktree(s)?"; then
            print_info "Cancelled"
            return 0
        fi

        to_delete=("${stale_worktrees[@]}")
    else
        # Interactive selection
        if [ "$HAS_GUM" = true ]; then
            local choices=()
            for i in "${!stale_worktrees[@]}"; do
                choices+=("$(basename "${stale_worktrees[$i]}"): ${stale_info[$i]}")
            done

            local selected
            selected=$(printf '%s\n' "${choices[@]}" | gum choose --no-limit --header "Select worktrees to delete (space to select, enter to confirm):")

            if [ -z "$selected" ]; then
                print_info "No worktrees selected"
                return 0
            fi

            # Map selections back to paths
            while IFS= read -r sel; do
                local sel_name="${sel%%:*}"
                for i in "${!stale_worktrees[@]}"; do
                    if [ "$(basename "${stale_worktrees[$i]}")" = "$sel_name" ]; then
                        to_delete+=("${stale_worktrees[$i]}")
                        break
                    fi
                done
            done <<< "$selected"
        else
            echo "Select worktrees to delete (enter numbers separated by spaces, or 'all'):"
            for i in "${!stale_worktrees[@]}"; do
                echo "  $((i+1)). $(basename "${stale_worktrees[$i]}"): ${stale_info[$i]}"
            done
            echo ""
            read -p "Selection: " selection

            if [ "$selection" = "all" ]; then
                to_delete=("${stale_worktrees[@]}")
            elif [ -n "$selection" ]; then
                for num in $selection; do
                    local idx=$((num-1))
                    if [ $idx -ge 0 ] && [ $idx -lt ${#stale_worktrees[@]} ]; then
                        to_delete+=("${stale_worktrees[$idx]}")
                    fi
                done
            fi

            if [ ${#to_delete[@]} -eq 0 ]; then
                print_info "No worktrees selected"
                return 0
            fi
        fi
    fi

    # Delete selected worktrees
    echo ""
    local deleted=0
    for wt_path in "${to_delete[@]}"; do
        print_info "Removing $(basename "$wt_path")..."
        if git -C "$bare_repo" worktree remove "$wt_path" --force 2>/dev/null; then
            print_status "Deleted: $(basename "$wt_path")"
            deleted=$((deleted + 1))
        else
            print_error "Failed to delete: $(basename "$wt_path")"
        fi
    done

    echo ""
    print_status "Pruned $deleted worktree(s)"
    echo ""
}

# Setup worktree structure for a repo
cmd_setup() {
    local repo="$1"

    if [ -z "$repo" ]; then
        print_error "Usage: devstack worktree setup <repo>"
        return 1
    fi

    local dir
    dir=$(get_repo_dir "$repo")

    if [ -z "$dir" ]; then
        print_error "Unknown repo: $repo"
        return 1
    fi

    # Get remote_url from config (for fresh clones)
    local config_remote_url
    config_remote_url=$(kson get-repo "$repo" remote_url 2>/dev/null)

    # Get default_branch from config
    local config_default_branch
    config_default_branch=$(kson get-repo "$repo" default_branch 2>/dev/null)
    [ -z "$config_default_branch" ] && config_default_branch="main"

    # Check if already a worktree structure
    if is_worktree_repo "$dir"; then
        print_info "$repo is already using worktree structure"
        echo "  Base: $(get_worktree_base "$dir")"
        return 0
    fi

    # Check if directory exists
    if [ ! -d "$dir" ]; then
        # Directory doesn't exist - need remote_url for fresh clone
        if [ -z "$config_remote_url" ]; then
            print_error "Directory does not exist and no remote_url configured for $repo"
            echo "Add remote_url to the repo config in services.kson"
            return 1
        fi

        echo ""
        print_header "Setting up worktree structure for $repo (fresh clone)"
        echo ""
        echo "This will:"
        echo "  1. Create directory: $dir"
        echo "  2. Clone bare repository from: $config_remote_url"
        echo "  3. Create '$config_default_branch' worktree as the default"
        echo ""

        if ! gum_confirm "Proceed with setup?"; then
            print_info "Cancelled"
            return 0
        fi

        # Create new directory structure
        print_info "Creating worktree structure..."
        mkdir -p "$dir"

        # Clone as bare repo
        print_info "Cloning bare repository..."
        git clone --bare "$config_remote_url" "$dir/.bare"

        # Configure the bare repo
        cd "$dir/.bare"
        git config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
        git fetch origin

        # Create the default worktree
        print_info "Creating default worktree ($config_default_branch)..."
        git worktree add "$dir/$config_default_branch" "$config_default_branch"

        # Install dependencies in the worktree
        if [ -f "$dir/$config_default_branch/package.json" ]; then
            print_info "Installing dependencies..."
            cd "$dir/$config_default_branch"
            if command -v pnpm >/dev/null 2>&1; then
                pnpm install
            elif command -v npm >/dev/null 2>&1; then
                npm install
            fi
        fi

        echo ""
        print_status "Worktree structure created for $repo"
        echo ""
        echo "Structure:"
        echo "  $dir/"
        echo "    .bare/         (bare repository)"
        echo "    $config_default_branch/          (default worktree)"
        echo ""
        echo "Create new worktrees with:"
        echo "  devstack worktree create $repo feat/my-feature"
        echo ""
        return 0
    fi

    # Directory exists - check if it's a git repo
    if [ ! -d "$dir/.git" ]; then
        print_error "$dir exists but is not a git repository"
        return 1
    fi

    # Converting existing repo - DANGEROUS
    echo ""
    print_error "WARNING: DESTRUCTIVE OPERATION"
    echo ""
    echo "This command will:"
    echo "  1. DELETE the existing directory: $dir"
    echo "  2. Create a new bare repository structure"
    echo "  3. Create a '$config_default_branch' worktree as the default"
    echo ""
    print_warning "Any uncommitted changes will be LOST!"
    echo ""

    # First confirmation
    if ! gum_confirm "Do you understand this will DESTROY the existing directory?"; then
        print_info "Cancelled"
        return 0
    fi

    echo ""
    # Second confirmation - type repo name
    if [ "$HAS_GUM" = true ]; then
        local confirm_name
        confirm_name=$(gum input --placeholder "Type '$repo' to confirm")
        if [ "$confirm_name" != "$repo" ]; then
            print_error "Confirmation failed. You typed: $confirm_name"
            return 1
        fi
    else
        read -p "Type '$repo' to confirm: " confirm_name
        if [ "$confirm_name" != "$repo" ]; then
            print_error "Confirmation failed"
            return 1
        fi
    fi

    print_header "Setting up worktree structure for $repo"

    # Get remote URL - prefer config, fall back to existing repo
    local remote_url="$config_remote_url"
    if [ -z "$remote_url" ]; then
        remote_url=$(git -C "$dir" remote get-url origin 2>/dev/null)
    fi

    if [ -z "$remote_url" ]; then
        print_error "Could not determine remote URL"
        return 1
    fi

    # Remove original directory
    print_info "Removing original directory..."
    rm -rf "$dir"

    # Create new directory structure
    print_info "Creating worktree structure..."
    mkdir -p "$dir"

    # Clone as bare repo
    print_info "Cloning bare repository..."
    git clone --bare "$remote_url" "$dir/.bare"

    # Configure the bare repo
    cd "$dir/.bare"
    git config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
    git fetch origin

    # Use configured default_branch, verify it exists
    local default_branch="$config_default_branch"
    if ! git show-ref --verify --quiet "refs/remotes/origin/$default_branch" 2>/dev/null; then
        # Fall back to common defaults
        if git show-ref --verify --quiet "refs/remotes/origin/develop" 2>/dev/null; then
            default_branch="develop"
        elif git show-ref --verify --quiet "refs/remotes/origin/main" 2>/dev/null; then
            default_branch="main"
        elif git show-ref --verify --quiet "refs/remotes/origin/master" 2>/dev/null; then
            default_branch="master"
        fi
    fi

    print_info "Creating default worktree ($default_branch)..."
    git worktree add "$dir/$default_branch" "$default_branch"

    # Install dependencies in the worktree
    if [ -f "$dir/$default_branch/package.json" ]; then
        print_info "Installing dependencies..."
        cd "$dir/$default_branch"
        if command -v pnpm >/dev/null 2>&1; then
            pnpm install
        elif command -v npm >/dev/null 2>&1; then
            npm install
        fi
    fi

    echo ""
    print_status "Worktree structure created for $repo"
    echo ""
    echo "Structure:"
    echo "  $dir/"
    echo "    .bare/         (bare repository)"
    echo "    $default_branch/          (default worktree)"
    echo ""
    echo "Create new worktrees with:"
    echo "  devstack worktree create $repo feat/my-feature"
    echo ""
}

# Show help
show_help() {
    if [ "$HAS_GUM" = true ]; then
        gum style \
            --foreground 212 --border-foreground 212 --border rounded \
            --align center --width 50 --margin "1 0" --padding "0 2" \
            'devstack-worktree' 'Git Worktree Management for devstack Repos'
        echo ""
        gum style --foreground 86 --bold "USAGE"
        echo "    devstack worktree [COMMAND] [OPTIONS]"
        echo ""
        gum style --foreground 86 --bold "COMMANDS"
        cat << 'EOF'
    status                Show worktree-enabled repos and status (default)
    list [repo]           List worktrees for repo (or all worktree repos)
    create <repo> <branch> [base]
                          Create new worktree with branch
    delete <repo> [worktree] [-r] [-p]
                          Delete worktree (interactive if no worktree)
                          -r, --delete-remote  Also delete remote branch
                          -p, --close-pr       Also close PR for branch
    prune <repo> [--dry-run] [--all]
                          Remove worktrees whose remote branch was deleted
    setup <repo>          Setup bare repo worktree structure
                          Fresh clone if dir missing (uses remote_url)
                          Convert if exists (DANGEROUS)
    help                  Show this help message
EOF
        echo ""
        gum style --foreground 86 --bold "EXAMPLES"
        cat << 'EOF'
    devstack worktree                    # Show status
    devstack worktree list api           # List api worktrees
    devstack worktree create api feat/lea-1234/new-feature
    devstack worktree create api fix/hotfix main
    devstack worktree delete api         # Interactive selection
    devstack worktree delete api feat-lea-1234-new-feature
    devstack worktree delete api my-branch -r   # Also delete remote
    devstack worktree delete api my-branch -rp  # Delete remote + close PR
    devstack worktree prune api          # Clean up stale worktrees
    devstack worktree prune api --dry-run  # Preview what would be pruned
    devstack worktree setup api          # Setup worktrees
EOF
        echo ""
        gum style --foreground 86 --bold "CONFIGURATION"
        echo "    Configure repos in services.kson with git_worktree: true"
    else
        cat << 'EOF'
devstack-worktree - Git Worktree Management for devstack Repos

USAGE:
    devstack worktree [COMMAND] [OPTIONS]

COMMANDS:
    status                Show worktree-enabled repos and status (default)
    list [repo]           List worktrees for repo (or all worktree repos)
    create <repo> <branch> [base]
                          Create new worktree with branch
                          Base branch defaults to repo's default_branch config
    delete <repo> [worktree] [--delete-remote|-r] [--close-pr|-p]
                          Delete worktree (interactive if no worktree specified)
                          --delete-remote, -r  Also delete the remote branch
                          --close-pr, -p       Also close any PR for the branch
    prune <repo> [--dry-run] [--all]
                          Remove worktrees whose remote branch was deleted
                          Warns about uncommitted changes or unpushed commits
                          Respects repo's locked_worktrees (includes default_branch)
    setup <repo>          Setup bare repo worktree structure
                          - If dir missing: fresh clone using remote_url
                          - If dir exists: convert (DANGEROUS, double confirm)
    help                  Show this help message

BRANCH NAMING:
    Branch names are automatically prefixed with your git username
    unless they start with feat/, fix/, or feature/

EXAMPLES:
    devstack worktree                    # Show status
    devstack worktree list               # List all worktrees
    devstack worktree list api           # List api worktrees

    devstack worktree create api feat/lea-1234/new-feature
    devstack worktree create api fix/hotfix main

    devstack worktree delete api         # Interactive selection
    devstack worktree delete api feat-lea-1234-new-feature
    devstack worktree delete api my-branch -r   # Also delete remote branch
    devstack worktree delete api my-branch -rp  # Delete remote + close PR

    devstack worktree prune api          # Clean up stale worktrees
    devstack worktree prune api --dry-run  # Preview what would be pruned
    devstack worktree prune api --all    # Remove all stale without prompting

    devstack worktree setup api          # Setup worktree structure

CONFIGURATION:
    Repos are configured in services.kson:

    repos: [
      {
        name: api
        dir: '{DEVSTACK_APPS}/example-api'
        remote_url: 'git@github.com:org/repo.git'  # For fresh clones
        default_branch: main                        # Base for new branches
        git_worktree: true                          # Enable worktree commands
        locked_worktrees: [main]                    # Protected (+ default_branch)
      }
    ]

    Worktree structure after setup:
        /path/to/repo/
          .bare/         (bare repository)
          main/          (default worktree)
          feat-branch/   (feature worktree)
EOF
    fi
}

# Main
main() {
    init_config
    load_repos

    local cmd="${1:-status}"
    shift 2>/dev/null || true

    case "$cmd" in
        status|st)
            cmd_status
            ;;
        list|ls)
            cmd_list "$@"
            ;;
        create|new|add)
            cmd_create "$@"
            ;;
        delete|rm|remove)
            cmd_delete "$@"
            ;;
        prune|cleanup|clean)
            cmd_prune "$@"
            ;;
        setup|init|convert)
            cmd_setup "$@"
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
