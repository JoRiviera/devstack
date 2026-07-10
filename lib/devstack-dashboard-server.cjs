#!/usr/bin/env node
/**
 * devstack-dashboard-server - Web dashboard for managing local dev services
 *
 * Provides a REST API and serves the dashboard HTML interface.
 * Supports both local (devstack-apps) and docker (devstack-service) modes.
 * Run with: node devstack-dashboard-server.cjs
 */

const http = require('http');
const fs = require('fs');
const path = require('path');
const { spawn, execSync } = require('child_process');

const PORT = 3333;
const SCRIPT_DIR = __dirname;
const DAEMON_MODE = process.argv.includes('-d');
const DEVSTACK_APPS_SCRIPT = path.join(SCRIPT_DIR, 'devstack-apps.sh');
const DEVSTACK_SERVICE_SCRIPT = path.join(SCRIPT_DIR, 'devstack-service.sh');
const CONFIG_DIR = path.join(process.env.HOME, '.devstack');
const COMPOSE_FILE = path.join(CONFIG_DIR, 'docker-compose.yml');
const DASHBOARD_HTML = path.join(SCRIPT_DIR, 'devstack-dashboard.html');
const LOGO_SVG = path.join(SCRIPT_DIR, 'icon.svg');

// Execute devstack-apps.sh command and return output
function runDevstackApps(args) {
    return new Promise((resolve, reject) => {
        try {
            const result = execSync(`"${DEVSTACK_APPS_SCRIPT}" ${args}`, {
                encoding: 'utf8',
                timeout: 30000,
                shell: '/bin/zsh'
            });
            resolve(result);
        } catch (error) {
            reject(error.message || 'Command failed');
        }
    });
}

// Execute devstack-service.sh command and return output
function runDevstackService(args) {
    return new Promise((resolve, reject) => {
        try {
            const result = execSync(`"${DEVSTACK_SERVICE_SCRIPT}" ${args}`, {
                encoding: 'utf8',
                timeout: 60000,
                shell: '/bin/zsh'
            });
            resolve(result);
        } catch (error) {
            reject(error.message || 'Command failed');
        }
    });
}

// Get docker container status for all services
function getDockerStatuses() {
    if (!fs.existsSync(COMPOSE_FILE)) {
        return {};
    }
    try {
        const result = execSync(
            `docker compose -f "${COMPOSE_FILE}" ps -a --format "{{.Service}}\t{{.Status}}"`,
            { encoding: 'utf8', timeout: 10000, shell: '/bin/zsh' }
        );
        const statuses = {};
        for (const line of result.trim().split('\n')) {
            if (!line) continue;
            const [service, status] = line.split('\t');
            if (service && status) {
                statuses[service] = status;
            }
        }
        return statuses;
    } catch (error) {
        return {};
    }
}

// Check if port is active
function isPortActive(port) {
    try {
        execSync(`lsof -i :${port} -sTCP:LISTEN`, { encoding: 'utf8', timeout: 5000, shell: '/bin/zsh' });
        return true;
    } catch {
        try {
            const result = execSync(`ss -tlnp 2>/dev/null | grep ":${port} "`, { encoding: 'utf8', timeout: 5000, shell: '/bin/zsh' });
            return result.trim().length > 0;
        } catch {
            return false;
        }
    }
}

// Get git branch for a directory
function getGitBranch(dir) {
    if (!dir || !fs.existsSync(dir)) return null;
    try {
        const branch = execSync(`git -C "${dir}" rev-parse --abbrev-ref HEAD 2>/dev/null`, {
            encoding: 'utf8',
            timeout: 5000,
            shell: '/bin/zsh'
        }).trim();
        return branch || null;
    } catch {
        return null;
    }
}

// Get status as JSON with mode detection
async function getStatus() {
    try {
        const output = await runDevstackApps('json');
        const data = JSON.parse(output);
        const dockerStatuses = getDockerStatuses();

        // Enhance each app with mode information
        for (const app of data.apps || []) {
            const dockerStatus = dockerStatuses[app.name];
            if (dockerStatus) {
                // Docker container exists for this app
                app.mode = 'docker';
                app.dockerStatus = dockerStatus;
                if (dockerStatus.includes('Up')) {
                    app.status = 'running';
                } else if (dockerStatus.includes('Exited')) {
                    app.status = 'exited';
                } else {
                    app.status = 'stopped';
                }
            } else if (app.status === 'running' || isPortActive(app.port)) {
                // Running locally (no docker container)
                app.mode = 'local';
                app.status = 'running';
            } else {
                // Not running in either mode
                app.mode = '-';
            }

            // Add git branch info
            app.branch = getGitBranch(app.directory);
        }

        return data;
    } catch (error) {
        console.error('Error getting status:', error);
        return { apps: [], error: error.toString() };
    }
}

// Start an app
async function startApp(appName) {
    try {
        await runDevstackApps(`start ${appName}`);
        return { success: true, message: `Started ${appName}` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Stop an app
async function stopApp(appName) {
    try {
        await runDevstackApps(`stop ${appName}`);
        return { success: true, message: `Stopped ${appName}` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Restart an app (local mode)
async function restartApp(appName) {
    try {
        await runDevstackApps(`restart ${appName}`);
        return { success: true, message: `Restarted ${appName}` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Get logs for an app (local mode)
async function getLogs(appName) {
    try {
        const output = await runDevstackApps(`logs ${appName}`);
        return { success: true, logs: output };
    } catch (error) {
        return { success: false, logs: '', message: error.toString() };
    }
}

// Start an app in Docker mode
async function startAppDocker(appName) {
    try {
        // First stop any local instance to free the port
        try {
            await runDevstackApps(`stop ${appName}`);
        } catch (e) {
            // Ignore - may not be running locally
        }
        await runDevstackService(`start ${appName}`);
        return { success: true, message: `Started ${appName} in Docker` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Stop an app in Docker mode
async function stopAppDocker(appName) {
    try {
        await runDevstackService(`stop ${appName}`);
        return { success: true, message: `Stopped ${appName} Docker container` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Restart an app in Docker mode
async function restartAppDocker(appName) {
    try {
        await runDevstackService(`restart ${appName}`);
        return { success: true, message: `Restarted ${appName} in Docker` };
    } catch (error) {
        return { success: false, message: error.toString() };
    }
}

// Get logs for a Docker app
async function getLogsDocker(appName) {
    try {
        const result = execSync(
            `docker compose -f "${COMPOSE_FILE}" logs --tail=100 ${appName}`,
            { encoding: 'utf8', timeout: 10000, shell: '/bin/zsh' }
        );
        return { success: true, logs: result };
    } catch (error) {
        return { success: false, logs: '', message: error.message || 'Failed to get docker logs' };
    }
}

// Parse JSON body from request
function parseBody(req) {
    return new Promise((resolve, reject) => {
        let body = '';
        req.on('data', chunk => body += chunk);
        req.on('end', () => {
            try {
                resolve(body ? JSON.parse(body) : {});
            } catch (e) {
                reject(e);
            }
        });
        req.on('error', reject);
    });
}

// Send JSON response
function sendJson(res, data, statusCode = 200) {
    res.writeHead(statusCode, {
        'Content-Type': 'application/json',
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers': 'Content-Type'
    });
    res.end(JSON.stringify(data));
}

// Send HTML response
function sendHtml(res, html) {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(html);
}

// Send SVG response
function sendSvg(res, svg) {
    res.writeHead(200, { 
        'Content-Type': 'image/svg+xml',
        'Cache-Control': 'public, max-age=86400'
    });
    res.end(svg);
}

// Request handler
async function handleRequest(req, res) {
    const url = new URL(req.url, `http://localhost:${PORT}`);
    const pathname = url.pathname;
    
    // Handle CORS preflight
    if (req.method === 'OPTIONS') {
        res.writeHead(204, {
            'Access-Control-Allow-Origin': '*',
            'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
            'Access-Control-Allow-Headers': 'Content-Type'
        });
        res.end();
        return;
    }
    
    try {
        // Serve dashboard HTML
        if (pathname === '/' || pathname === '/dashboard') {
            const html = fs.readFileSync(DASHBOARD_HTML, 'utf8');
            sendHtml(res, html);
            return;
        }
        
        // Serve logo SVG
        if (pathname === '/icon.svg') {
            const svg = fs.readFileSync(LOGO_SVG, 'utf8');
            sendSvg(res, svg);
            return;
        }
        
        // API endpoints
        if (pathname === '/api/status') {
            const status = await getStatus();
            sendJson(res, status);
            return;
        }
        
        if (pathname === '/api/start' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await startApp(body.app);
            sendJson(res, result);
            return;
        }
        
        if (pathname === '/api/stop' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await stopApp(body.app);
            sendJson(res, result);
            return;
        }
        
        if (pathname === '/api/restart' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await restartApp(body.app);
            sendJson(res, result);
            return;
        }
        
        if (pathname.startsWith('/api/logs/')) {
            const appName = pathname.split('/').pop();
            const result = await getLogs(appName);
            sendJson(res, result);
            return;
        }

        // Docker mode endpoints
        if (pathname === '/api/docker/start' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await startAppDocker(body.app);
            sendJson(res, result);
            return;
        }

        if (pathname === '/api/docker/stop' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await stopAppDocker(body.app);
            sendJson(res, result);
            return;
        }

        if (pathname === '/api/docker/restart' && req.method === 'POST') {
            const body = await parseBody(req);
            const result = await restartAppDocker(body.app);
            sendJson(res, result);
            return;
        }

        if (pathname.startsWith('/api/docker/logs/')) {
            const appName = pathname.split('/').pop();
            const result = await getLogsDocker(appName);
            sendJson(res, result);
            return;
        }

        if (pathname === '/api/shutdown' && req.method === 'POST') {
            sendJson(res, { success: true, message: 'Dashboard shutting down...' });
            setTimeout(() => process.exit(0), 100);
            return;
        }

        // 404
        sendJson(res, { error: 'Not found' }, 404);
        
    } catch (error) {
        console.error('Request error:', error);
        sendJson(res, { error: error.message }, 500);
    }
}

// Create and start server
const server = http.createServer(handleRequest);

server.listen(PORT, () => {
    if (!DAEMON_MODE) {
        console.log(`\nDevstack Dashboard: https://${process.env.DEVSTACK_DOMAIN || 'devstack.test'}/dashboard\n`);
    }
});

// Graceful shutdown
process.on('SIGINT', () => {
    console.log('\nShutting down dashboard server...');
    server.close(() => {
        process.exit(0);
    });
});

