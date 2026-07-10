#compdef devstack
# Zsh completion for devstack
# Install: copy to a directory in your $fpath, or source directly
#   e.g., cp devstack-completion.zsh ~/.zsh/completions/_devstack
#   or: source /path/to/devstack-completion.zsh

_devstack_get_apps() {
    local script_dir
    if (( $+commands[devstack] )); then
        script_dir="$(dirname "$(readlink -f "$(command -v devstack)")")"
    fi

    if [[ -n "$script_dir" && -f "$script_dir/devstack-kson.cjs" ]]; then
        local cache_file="/tmp/.devstack_apps_cache_zsh"
        if [[ ! -f "$cache_file" || $(find "$cache_file" -mmin +1 2>/dev/null) ]]; then
            node "$script_dir/devstack-kson.cjs" list-apps 2>/dev/null > "$cache_file"
        fi
        cat "$cache_file" 2>/dev/null
    fi
}

_devstack() {
    local -a commands apps

    commands=(
        'up:Start proxy and apps'
        'down:Stop all apps and proxy'
        'start:Start app(s)'
        'stop:Stop app(s)'
        'restart:Restart app(s)'
        'status:Show status of apps'
        'logs:Show app logs'
        'list:List configured apps'
        'config:View or edit configuration'
        'proxy:Proxy management'
        'service:Docker service management'
        'dashboard:Web dashboard'
        'git:Git utilities across apps'
        'worktree:Manage git worktrees for apps'
        'help:Show help message'
    )

    local -a proxy_cmds=(
        'start:Start the proxy'
        'stop:Stop the proxy'
        'restart:Restart the proxy'
        'status:Show proxy status'
        'logs:Show proxy logs'
        'cert:Manage certificates'
        'hosts:Manage hosts file'
    )

    local -a service_cmds=(
        'start:Start docker services'
        'stop:Stop docker services'
        'down:Stop and remove containers'
        'restart:Restart docker services'
        'logs:Show service logs'
        'status:Show service status'
        'ps:Show running containers'
        'build:Build services'
        'generate:Generate docker-compose'
        'sync-dockerfiles:Force refresh shared Dockerfiles'
        'config:Edit services config'
        'list:List configured services'
    )

    local -a git_cmds=(
        'branch:Show current branches'
        'status:Show git status'
        'branches:List all branches'
        'checkout:Checkout branch'
        'fetch:Fetch from remote'
        'pull:Pull from remote'
    )

    local -a worktree_cmds=(
        'status:Show worktree-enabled apps status'
        'list:List worktrees for app'
        'create:Create worktree'
        'delete:Delete worktree'
        'prune:Prune stale worktrees'
        'setup:Set up worktree support'
    )

    local -a dashboard_cmds=(
        'start:Start dashboard'
        'stop:Stop dashboard'
        'restart:Restart dashboard'
        'status:Show dashboard status'
        'logs:Show dashboard logs'
    )

    local -a config_fields=(
        'name:App name'
        'port:App port'
        'dir:App directory'
        'cmd:Start command'
        'deps:Dependencies'
        'env:Environment variables'
        'aws:AWS credentials needed'
        'app_type:Application type (api, frontend)'
    )

    _arguments -C \
        '1: :->command' \
        '*: :->args'

    case "$state" in
        command)
            _describe -t commands 'devstack commands' commands
            ;;
        args)
            case "${words[2]}" in
                start)
                    if (( CURRENT == 3 )); then
                        apps=($(_devstack_get_apps))
                        _describe -t apps 'apps' apps
                        _values 'special' 'all[all apps]'
                    else
                        _files -/
                    fi
                    ;;
                up|stop|restart)
                    apps=($(_devstack_get_apps))
                    _describe -t apps 'apps' apps
                    _values 'special' 'all[all apps]'
                    ;;
                logs)
                    if (( CURRENT == 3 )); then
                        apps=($(_devstack_get_apps))
                        _describe -t apps 'apps' apps
                    else
                        _arguments '-f[follow logs]' '--follow[follow logs]'
                    fi
                    ;;
                status)
                    if (( CURRENT == 3 )); then
                        apps=($(_devstack_get_apps))
                        _describe -t apps 'apps' apps
                        _arguments '--json[output as JSON]' '-j[output as JSON]'
                    fi
                    ;;
                config)
                    if (( CURRENT == 3 )); then
                        apps=($(_devstack_get_apps))
                        _describe -t apps 'apps' apps
                        _values 'special' 'edit[edit config file]'
                    elif (( CURRENT == 4 )); then
                        _describe -t fields 'config fields' config_fields
                    fi
                    ;;
                proxy)
                    _describe -t proxy_cmds 'proxy commands' proxy_cmds
                    ;;
                service)
                    _describe -t service_cmds 'service commands' service_cmds
                    ;;
                worktree|wt)
                    _describe -t worktree_cmds 'worktree commands' worktree_cmds
                    ;;
                git)
                    if (( CURRENT == 3 )); then
                        _describe -t git_cmds 'git commands' git_cmds
                    else
                        apps=($(_devstack_get_apps))
                        _describe -t apps 'apps' apps
                    fi
                    ;;
                dashboard)
                    _describe -t dashboard_cmds 'dashboard commands' dashboard_cmds
                    ;;
            esac
            ;;
    esac
}

_devstack "$@"
