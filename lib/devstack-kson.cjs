#!/usr/bin/env node
/**
 * devstack-kson - KSON read/write utility for bash scripts
 *
 * Provides CLI commands for bash scripts to read/write KSON config files
 * using the proper @kson_org/kson library.
 *
 * Usage:
 *   devstack-kson list-apps [config-file]
 *   devstack-kson get-app <app-name> [field] [config-file]
 *   devstack-kson set-app <app-name> <field> <value> [config-file]
 *   devstack-kson add-app <app-name> <port> [dir] [config-file]
 *   devstack-kson remove-app <app-name> [config-file]
 *   devstack-kson list-repos [config-file]
 *   devstack-kson get-repo <repo-name> [field] [config-file]
 *   devstack-kson read [config-file]
 */

const fs = require('fs');
const path = require('path');
const os = require('os');

// Configuration paths
const SCRIPT_DIR = __dirname;
const CONFIG_DIR = path.join(os.homedir(), '.devstack');
const USER_CONFIG = path.join(CONFIG_DIR, 'services.kson');
const DEFAULT_CONFIG = path.join(SCRIPT_DIR, 'devstack-services.kson');

// Load KSON module
let Kson, Result;
try {
    const ksonModule = require('@kson_org/kson');
    Kson = ksonModule.Kson;
    Result = ksonModule.Result;
} catch (e) {
    console.error('ERROR: KSON parser not found. Run: pnpm install (in scripts directory)');
    process.exit(1);
}

// Get config file path
function resolveConfigFile(explicitPath) {
    if (explicitPath) {
        if (fs.existsSync(explicitPath)) {
            return explicitPath;
        }
        console.error(`ERROR: Config file not found: ${explicitPath}`);
        process.exit(1);
    }

    if (fs.existsSync(USER_CONFIG)) {
        return USER_CONFIG;
    }
    if (fs.existsSync(DEFAULT_CONFIG)) {
        return DEFAULT_CONFIG;
    }

    console.error(`ERROR: No config found at ${USER_CONFIG} or ${DEFAULT_CONFIG}`);
    process.exit(1);
}

// Ensure user config exists
function ensureUserConfig() {
    if (!fs.existsSync(USER_CONFIG)) {
        if (fs.existsSync(DEFAULT_CONFIG)) {
            fs.mkdirSync(CONFIG_DIR, { recursive: true });
            fs.copyFileSync(DEFAULT_CONFIG, USER_CONFIG);
        } else {
            console.error('ERROR: No default config to copy from');
            process.exit(1);
        }
    }
    return USER_CONFIG;
}

// Load config with auto-migration for user config
function loadConfigWithMigration(configFile) {
    const config = loadConfig(configFile);

    // Auto-migrate if this is the user config and migration is needed
    if (configFile === USER_CONFIG && needsAppTypeMigration(config)) {
        console.error('INFO: Migrating config to add app_type fields...');
        migrateAppTypes(config);
        saveConfig(configFile, config);
        console.error('INFO: Migration complete');
    }

    return config;
}

// Parse KSON content to JS object
function parseKson(content) {
    const kson = Kson.getInstance();
    const result = kson.toJson(content);

    if (result instanceof Result.Success) {
        return JSON.parse(result.output);
    } else {
        console.error('ERROR: Failed to parse KSON:');
        if (result.errors && Array.isArray(result.errors)) {
            result.errors.forEach(err => {
                if (typeof err === 'object' && err.message) {
                    console.error(`  Line ${err.start?.line || '?'}: ${err.message}`);
                } else {
                    console.error(`  ${err}`);
                }
            });
        }
        process.exit(1);
    }
}

// Load and parse config file
function loadConfig(configFile) {
    const content = fs.readFileSync(configFile, 'utf8');
    return parseKson(content);
}

// Expand variables in directory paths
function expandDir(dir) {
    const devstackApps = process.env.DEVSTACK_APPS || path.join(os.homedir(), 'dev');
    return dir
        .replace(/\{DEVSTACK_APPS\}/g, devstackApps)
        .replace(/\$DEVSTACK_APPS/g, devstackApps)
        .replace(/^~/, os.homedir());
}

// Infer app_type based on app name
function inferAppType(app) {
    // APIs: name is 'api' or ends with '-api'
    if (app.name === 'api' || app.name.endsWith('-api')) {
        return 'api';
    }
    return 'frontend';
}

// Check if any app is missing app_type
function needsAppTypeMigration(config) {
    return config.apps?.some(app => !app.app_type);
}

// Migrate apps by adding app_type where missing
function migrateAppTypes(config) {
    let migrated = false;
    for (const app of config.apps || []) {
        if (!app.app_type) {
            app.app_type = inferAppType(app);
            migrated = true;
        }
    }
    return migrated;
}

// Check if a string needs quoting in KSON (contains non-alphanumeric/underscore chars)
function needsQuoting(str) {
    return !/^[a-zA-Z0-9_]+$/.test(str);
}

// Quote a string value for KSON if needed
function quoteIfNeeded(str) {
    return needsQuoting(str) ? `'${str}'` : str;
}

// Format value for KSON output
function formatKsonValue(value, fieldName) {
    if (fieldName === 'port') {
        return String(value);
    }
    if (fieldName === 'aws') {
        return value ? 'true' : 'false';
    }
    if (fieldName === 'deps') {
        if (!value || (Array.isArray(value) && value.length === 0)) {
            return '[]';
        }
        if (Array.isArray(value)) {
            const items = value.map(v => quoteIfNeeded(v));
            return `[${items.join(' ')}]`;
        }
        return `[${quoteIfNeeded(value)}]`;
    }
    // Booleans
    if (typeof value === 'boolean') {
        return value ? 'true' : 'false';
    }
    // Strings - quote if has special chars
    if (typeof value === 'string') {
        return quoteIfNeeded(value);
    }
    return String(value);
}

// Generate KSON from config object
function generateKson(config) {
    let output = `# Devstack Services Configuration (KSON format)
# Defines local development apps and their start commands
#
# Copy to ~/.devstack/services.kson to customize
#
# Set DEVSTACK_APPS environment variable to your projects base path
# Example: export DEVSTACK_APPS=~/dev

{
  apps: [
`;

    for (let i = 0; i < config.apps.length; i++) {
        const app = config.apps[i];
        const name = quoteIfNeeded(app.name);
        const dir = quoteIfNeeded(app.dir);
        const cmd = quoteIfNeeded(app.cmd || 'pnpm dev');
        const deps = formatKsonValue(app.deps || [], 'deps');
        const aws = formatKsonValue(app.aws || false, 'aws');
        const appType = quoteIfNeeded(app.app_type || inferAppType(app));

        output += `    {\n`;
        output += `      name: ${name}\n`;
        if (app.route) {
            output += `      route: ${quoteIfNeeded(app.route)}\n`;
        }
        output += `      port: ${app.port}\n`;
        output += `      dir: ${dir}\n`;
        output += `      cmd: ${cmd}\n`;
        output += `      deps: ${deps}\n`;
        output += `      aws: ${aws}\n`;
        output += `      app_type: ${appType}\n`;
        output += `    }`;
        if (i < config.apps.length - 1) {
            output += '\n';
        }
    }

    output += `
  ]
}
`;

    return output;
}

// Save config to file
function saveConfig(configFile, config) {
    const kson = generateKson(config);
    fs.writeFileSync(configFile, kson);
}

// Commands

function listApps(configFile) {
    const config = loadConfig(configFile);
    if (config.apps) {
        config.apps.forEach(app => console.log(app.name));
    }
}

function listRepos(configFile) {
    const config = loadConfig(configFile);
    if (config.repos) {
        config.repos.forEach(repo => console.log(repo.name));
    }
}

function getApp(appName, field, configFile, expandVars = false) {
    const config = loadConfig(configFile);
    const app = config.apps?.find(a => a.name === appName);

    if (!app) {
        console.error(`ERROR: App not found: ${appName}`);
        process.exit(1);
    }

    if (field) {
        let value = app[field];
        if (value === undefined) {
            // Return empty for missing optional fields
            process.exit(0);
        }
        if (field === 'dir' && expandVars) {
            value = expandDir(value);
        }
        if (field === 'deps' && Array.isArray(value)) {
            console.log(value.join(' '));
        } else {
            console.log(value);
        }
    } else {
        // Output all fields as key: value
        for (const [key, value] of Object.entries(app)) {
            let output = value;
            if (key === 'dir' && expandVars) {
                output = expandDir(value);
            }
            if (key === 'deps' && Array.isArray(value)) {
                output = value.join(' ');
            }
            console.log(`${key}: ${output}`);
        }
    }
}

function getRepo(repoName, field, configFile, expandVars = false) {
    const config = loadConfig(configFile);
    const repo = config.repos?.find(r => r.name === repoName);

    if (!repo) {
        console.error(`ERROR: Repo not found: ${repoName}`);
        process.exit(1);
    }

    // Default values for optional fields
    const defaultBranch = repo.default_branch || 'main';
    const gitWorktree = repo.git_worktree || false;
    // locked_worktrees should always include default_branch
    const lockedWorktrees = repo.locked_worktrees || [];
    const lockedWithDefault = lockedWorktrees.includes(defaultBranch)
        ? lockedWorktrees
        : [...lockedWorktrees, defaultBranch];

    if (field) {
        let value;
        switch (field) {
            case 'default_branch':
                value = defaultBranch;
                break;
            case 'git_worktree':
                value = gitWorktree;
                break;
            case 'locked_worktrees':
                console.log(lockedWithDefault.join(' '));
                return;
            case 'dir':
                value = repo.dir;
                if (expandVars) {
                    value = expandDir(value);
                }
                break;
            default:
                value = repo[field];
                if (value === undefined) {
                    // Return empty for missing optional fields
                    process.exit(0);
                }
        }
        console.log(value);
    } else {
        // Output all fields as key: value, including defaults
        const output = {
            name: repo.name,
            dir: expandVars ? expandDir(repo.dir) : repo.dir,
            ...(repo.remote_url && { remote_url: repo.remote_url }),
            default_branch: defaultBranch,
            git_worktree: gitWorktree,
            locked_worktrees: lockedWithDefault.join(' '),
        };
        for (const [key, value] of Object.entries(output)) {
            console.log(`${key}: ${value}`);
        }
    }
}

function setApp(appName, field, value, configFile) {
    const config = loadConfigWithMigration(configFile);
    const appIndex = config.apps?.findIndex(a => a.name === appName);

    if (appIndex === -1 || appIndex === undefined) {
        console.error(`ERROR: App not found: ${appName}`);
        process.exit(1);
    }

    // Validate and convert value
    let parsedValue = value;
    if (field === 'port') {
        parsedValue = parseInt(value, 10);
        if (isNaN(parsedValue)) {
            console.error('ERROR: Port must be a number');
            process.exit(1);
        }
    } else if (field === 'aws') {
        // Parse boolean: "true", "false", "1", "0"
        parsedValue = value === 'true' || value === '1';
    } else if (field === 'deps') {
        // Parse array: "[]", "", "auth api", "auth,api"
        if (value === '[]' || value === '') {
            parsedValue = [];
        } else {
            parsedValue = value.replace(/,/g, ' ').split(/\s+/).filter(Boolean);
        }
    }

    // Setting route to empty removes it
    if (field === 'route' && !parsedValue) {
        delete config.apps[appIndex][field];
    } else {
        config.apps[appIndex][field] = parsedValue;
    }
    saveConfig(configFile, config);
    console.log(`OK: ${appName}.${field} = ${value}`);
}

function addApp(appName, port, dir, configFile) {
    const config = loadConfigWithMigration(configFile);

    // Check if app exists
    if (config.apps?.some(a => a.name === appName)) {
        console.error(`ERROR: App already exists: ${appName}`);
        process.exit(1);
    }

    const newApp = {
        name: appName,
        port: parseInt(port, 10) || 3000,
        dir: dir || `{DEVSTACK_APPS}/${appName}`,
        cmd: 'pnpm dev',
        deps: [],
        aws: false,
        app_type: inferAppType({ name: appName }),
    };

    config.apps = config.apps || [];
    config.apps.push(newApp);
    saveConfig(configFile, config);
    console.log(`OK: Added ${appName}`);
}

function removeApp(appName, configFile) {
    const config = loadConfigWithMigration(configFile);
    const initialLength = config.apps?.length || 0;

    config.apps = config.apps?.filter(a => a.name !== appName) || [];

    if (config.apps.length === initialLength) {
        console.error(`ERROR: App not found: ${appName}`);
        process.exit(1);
    }

    saveConfig(configFile, config);
    console.log(`OK: Removed ${appName}`);
}

function readConfig(configFile) {
    const config = loadConfig(configFile);
    // Expand directories
    if (config.apps) {
        config.apps = config.apps.map(app => ({
            ...app,
            dir: expandDir(app.dir),
        }));
    }
    console.log(JSON.stringify(config, null, 2));
}

function showHelp() {
    console.log(`devstack-kson - KSON read/write utility for bash scripts

USAGE:
    devstack-kson <command> [args...] [--config <file>]

COMMANDS:
    list-apps                       List all app names
    get-app <app> [field]           Get app config or specific field
                                    --expand  Expand variables in paths
    set-app <app> <field> <value>   Set an app field value
    add-app <app> <port> [dir]      Add a new app
    remove-app <app>                Remove an app
    list-repos                      List all repo names
    get-repo <repo> [field]         Get repo config or specific field
                                    --expand  Expand variables in paths
    read                            Output full config as JSON
    help                            Show this help

OPTIONS:
    --config <file>    Use specific config file instead of default

EXAMPLES:
    devstack-kson list-apps
    devstack-kson get-app api port
    devstack-kson get-app api dir --expand
    devstack-kson set-app api port 3001
    devstack-kson set-app api deps "auth db"
    devstack-kson add-app myapp 8080
    devstack-kson remove-app myapp
    devstack-kson list-repos
    devstack-kson get-repo api dir --expand
    devstack-kson get-repo api locked_worktrees
    devstack-kson read --config /path/to/services.kson
`);
}

// Main
function main() {
    const args = process.argv.slice(2);

    if (args.length === 0 || args[0] === 'help' || args[0] === '--help' || args[0] === '-h') {
        showHelp();
        process.exit(0);
    }

    // Parse --config option
    let configFile = null;
    const configIdx = args.indexOf('--config');
    if (configIdx !== -1 && args[configIdx + 1]) {
        configFile = args[configIdx + 1];
        args.splice(configIdx, 2);
    }

    // Parse --expand option
    const expandVars = args.includes('--expand');
    if (expandVars) {
        args.splice(args.indexOf('--expand'), 1);
    }

    const cmd = args[0];

    switch (cmd) {
        case 'list-apps':
            listApps(resolveConfigFile(configFile));
            break;

        case 'get-app':
            if (!args[1]) {
                console.error('ERROR: App name required');
                process.exit(1);
            }
            getApp(args[1], args[2], resolveConfigFile(configFile), expandVars);
            break;

        case 'set-app':
            if (!args[1] || !args[2] || args[3] === undefined) {
                console.error('ERROR: Usage: set-app <app> <field> <value>');
                process.exit(1);
            }
            setApp(args[1], args[2], args[3], ensureUserConfig());
            break;

        case 'add-app':
            if (!args[1] || !args[2]) {
                console.error('ERROR: Usage: add-app <app> <port> [dir]');
                process.exit(1);
            }
            addApp(args[1], args[2], args[3], ensureUserConfig());
            break;

        case 'remove-app':
            if (!args[1]) {
                console.error('ERROR: App name required');
                process.exit(1);
            }
            removeApp(args[1], ensureUserConfig());
            break;

        case 'list-repos':
            listRepos(resolveConfigFile(configFile));
            break;

        case 'get-repo':
            if (!args[1]) {
                console.error('ERROR: Repo name required');
                process.exit(1);
            }
            getRepo(args[1], args[2], resolveConfigFile(configFile), expandVars);
            break;

        case 'read':
            readConfig(resolveConfigFile(configFile));
            break;

        default:
            console.error(`ERROR: Unknown command: ${cmd}`);
            showHelp();
            process.exit(1);
    }
}

main();
