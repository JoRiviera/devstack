# Bash completion for devstack
# Source this file or add to ~/.bashrc:
#   source /path/to/devstack-completion.bash
# Or install to /etc/bash_completion.d/ or ~/.local/share/bash-completion/completions/

_devstack_completions() {
    local cur prev words cword
    _init_completion 2>/dev/null || {
        COMPREPLY=()
        cur="${COMP_WORDS[COMP_CWORD]}"
        prev="${COMP_WORDS[COMP_CWORD-1]}"
        words=("${COMP_WORDS[@]}")
        cword=$COMP_CWORD
    }

    # Find devstack script directory
    local script_dir
    if command -v devstack &>/dev/null; then
        script_dir="$(dirname "$(readlink -f "$(command -v devstack)")")"
    else
        script_dir="${DEVSTACK_SCRIPT_DIR:-}"
    fi

    # Cache app list (refresh every 60 seconds)
    local cache_file="/tmp/.devstack_apps_cache"
    local cache_age=60
    local apps=""

    if [ -n "$script_dir" ] && [ -f "$script_dir/devstack-kson.cjs" ]; then
        if [ ! -f "$cache_file" ] || [ "$(find "$cache_file" -mmin +1 2>/dev/null)" ]; then
            apps=$(node "$script_dir/devstack-kson.cjs" list-apps 2>/dev/null | tr '\n' ' ')
            echo "$apps" > "$cache_file" 2>/dev/null || true
        else
            apps=$(cat "$cache_file" 2>/dev/null)
        fi
    fi

    # Main commands
    local commands="up down start stop restart status logs list config proxy service dashboard git worktree wt help"

    # Subcommands
    local proxy_cmds="start stop restart status logs cert hosts"
    local service_cmds="start stop down restart logs status ps build generate sync-dockerfiles config list"
    local git_cmds="branch status branches checkout fetch pull"
    local dashboard_cmds="start stop restart status logs"
    local worktree_cmds="status list create delete prune setup"
    local config_cmds="edit $apps"

    case "$cword" in
        1)
            # First argument: main command
            COMPREPLY=($(compgen -W "$commands" -- "$cur"))
            ;;
        2)
            # Second argument: depends on command
            case "$prev" in
                up|start|stop|restart)
                    COMPREPLY=($(compgen -W "all $apps" -- "$cur"))
                    ;;
                logs|status)
                    COMPREPLY=($(compgen -W "$apps" -- "$cur"))
                    ;;
                config)
                    COMPREPLY=($(compgen -W "edit $apps" -- "$cur"))
                    ;;
                proxy)
                    COMPREPLY=($(compgen -W "$proxy_cmds" -- "$cur"))
                    ;;
                service)
                    COMPREPLY=($(compgen -W "$service_cmds" -- "$cur"))
                    ;;
                worktree|wt)
                    COMPREPLY=($(compgen -W "$worktree_cmds" -- "$cur"))
                    ;;
                git)
                    COMPREPLY=($(compgen -W "$git_cmds" -- "$cur"))
                    ;;
                dashboard)
                    COMPREPLY=($(compgen -W "$dashboard_cmds" -- "$cur"))
                    ;;
                *)
                    COMPREPLY=()
                    ;;
            esac
            ;;
        3)
            # Third argument: specific cases
            local cmd="${words[1]}"
            case "$cmd" in
                start)
                    # 3rd token after `start <app>` is an optional path
                    COMPREPLY=($(compgen -d -- "$cur"))
                    ;;
                up|stop|restart)
                    # Allow multiple apps
                    COMPREPLY=($(compgen -W "$apps" -- "$cur"))
                    ;;
                config)
                    # Config fields after app name
                    if [ "$prev" != "edit" ]; then
                        COMPREPLY=($(compgen -W "name port dir cmd deps env aws app_type" -- "$cur"))
                    fi
                    ;;
                git)
                    # Git subcommands that take app names
                    case "$prev" in
                        checkout|status|pull|fetch)
                            COMPREPLY=($(compgen -W "$apps" -- "$cur"))
                            ;;
                    esac
                    ;;
                status)
                    COMPREPLY=($(compgen -W "--json -j" -- "$cur"))
                    ;;
                logs)
                    COMPREPLY=($(compgen -W "-f --follow" -- "$cur"))
                    ;;
                *)
                    COMPREPLY=()
                    ;;
            esac
            ;;
        *)
            # Fourth+ argument: allow more apps for multi-app commands
            local cmd="${words[1]}"
            case "$cmd" in
                up|start|stop|restart)
                    COMPREPLY=($(compgen -W "$apps" -- "$cur"))
                    ;;
                *)
                    COMPREPLY=()
                    ;;
            esac
            ;;
    esac
}

complete -F _devstack_completions devstack
