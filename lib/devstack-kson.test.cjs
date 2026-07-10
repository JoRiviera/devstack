#!/usr/bin/env node
/**
 * Tests for devstack-kson repos commands
 * Run: node devstack-kson.test.cjs
 *
 * Note: Uses execSync intentionally to test CLI behavior.
 * All command arguments are controlled test fixtures, not user input.
 */

const { execSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const os = require('os');

const KSON_CLI = path.join(__dirname, 'devstack-kson.cjs');

// Test fixture with repos array
const TEST_CONFIG = `{
  apps: []
  repos: [
    {
      name: api
      dir: '{DEVSTACK_APPS}/example-api'
      remote_url: 'git@github.com:example-org/example-api.git'
      default_branch: develop
      git_worktree: true
      locked_worktrees: [main]
    }
    {
      name: auth
      dir: '{DEVSTACK_APPS}/example-authentication'
      git_worktree: false
    }
    {
      name: shared
      dir: '{DEVSTACK_APPS}/example-shared'
    }
  ]
}`;

let tempFile;
let testsPassed = 0;
let testsFailed = 0;
const tests = [];

function setup() {
    tempFile = path.join(os.tmpdir(), `devstack-kson-test-${Date.now()}.kson`);
    fs.writeFileSync(tempFile, TEST_CONFIG);
}

function teardown() {
    if (tempFile && fs.existsSync(tempFile)) {
        fs.unlinkSync(tempFile);
    }
}

function run(args) {
    try {
        return execSync(`node ${KSON_CLI} ${args} --config ${tempFile}`, {
            encoding: 'utf8',
            env: { ...process.env, DEVSTACK_APPS: '/home/dev' }
        }).trim();
    } catch (e) {
        return { error: true, stderr: e.stderr?.toString() || '', stdout: e.stdout?.toString() || '' };
    }
}

function test(name, fn) {
    tests.push({ name, fn });
}

function assertEqual(actual, expected) {
    if (actual !== expected) {
        const err = new Error('Assertion failed');
        err.actual = actual;
        err.expected = expected;
        throw err;
    }
}

function assertIncludes(actual, expected) {
    if (typeof actual !== 'string' || !actual.includes(expected)) {
        const err = new Error('Assertion failed');
        err.actual = actual;
        err.expected = `to include "${expected}"`;
        throw err;
    }
}

// ============================================
// Tests for list-repos
// ============================================

test('list-repos returns repo names one per line', () => {
    const result = run('list-repos');
    assertEqual(result, 'api\nauth\nshared');
});

// ============================================
// Tests for get-repo
// ============================================

test('get-repo returns full repo config', () => {
    const result = run('get-repo api');
    assertIncludes(result, 'name: api');
    assertIncludes(result, 'dir:');
    assertIncludes(result, 'remote_url:');
    assertIncludes(result, 'default_branch: develop');
    assertIncludes(result, 'git_worktree: true');
});

test('get-repo dir returns raw dir path', () => {
    const result = run('get-repo api dir');
    assertEqual(result, '{DEVSTACK_APPS}/example-api');
});

test('get-repo dir --expand returns expanded dir path', () => {
    const result = run('get-repo api dir --expand');
    assertEqual(result, '/home/dev/example-api');
});

test('get-repo locked_worktrees returns space-separated list with default_branch included', () => {
    // api has locked_worktrees: [main] and default_branch: develop
    // should return both: main develop
    const result = run('get-repo api locked_worktrees');
    assertIncludes(result, 'main');
    assertIncludes(result, 'develop');
});

test('get-repo git_worktree returns true or false', () => {
    const apiResult = run('get-repo api git_worktree');
    assertEqual(apiResult, 'true');

    const authResult = run('get-repo auth git_worktree');
    assertEqual(authResult, 'false');
});

test('get-repo missing optional fields return sensible defaults', () => {
    // shared repo has no remote_url, default_branch, git_worktree, locked_worktrees
    const gitWorktree = run('get-repo shared git_worktree');
    assertEqual(gitWorktree, 'false');

    const defaultBranch = run('get-repo shared default_branch');
    assertEqual(defaultBranch, 'main');

    // locked_worktrees should include default_branch even if not specified
    const lockedWorktrees = run('get-repo shared locked_worktrees');
    assertEqual(lockedWorktrees, 'main');
});

test('get-repo nonexistent repo returns error', () => {
    const result = run('get-repo nonexistent');
    assertEqual(result.error, true);
    assertIncludes(result.stderr, 'Repo not found');
});

// ============================================
// Run tests
// ============================================

console.log('\nRunning devstack-kson repos tests...\n');
setup();

try {
    for (const { name, fn } of tests) {
        try {
            fn();
            console.log(`✓ ${name}`);
            testsPassed++;
        } catch (e) {
            console.log(`✗ ${name}`);
            console.log(`  Expected: ${e.expected}`);
            console.log(`  Actual:   ${e.actual}`);
            testsFailed++;
        }
    }
} finally {
    teardown();
}

console.log(`\n${testsPassed} passed, ${testsFailed} failed`);
process.exit(testsFailed > 0 ? 1 : 0);
