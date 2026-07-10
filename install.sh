#!/bin/bash
# install.sh - Install devstack locally for development
# Creates symlinks to the repo scripts so changes are immediately reflected

set -e

# Get the directory where this script lives (the repo root)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default installation paths
LOCAL_BIN="${LOCAL_BIN:-$HOME/.local/bin}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

print_info() { echo -e "${BLUE}==>${NC} $1"; }
print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }

usage() {
    cat <<EOF
install.sh - Install devstack locally for development

Usage: $0 [command] [options]

Commands:
    install     Install devstack with symlinks to this repo (default)
    uninstall   Remove local devstack installation
    status      Show current installation status

Options:
    --bin PATH  Set bin directory (default: ~/.local/bin)
    --help      Show this help message

Environment:
    LOCAL_BIN   Alternative to --bin flag

Examples:
    $0                          # Install to ~/.local/bin
    $0 install --bin ~/bin      # Install to ~/bin
    $0 uninstall                # Remove installation
    $0 status                   # Check installation status

Note: Make sure your bin directory is in your PATH.
EOF
}

# Scripts that should be linked to bin (main entry points)
BIN_SCRIPTS=(
    "lib/devstack.sh:devstack"
)

check_dependencies() {
    local missing=()

    for dep in node npm jq gum; do
        if ! command -v "$dep" &>/dev/null; then
            missing+=("$dep")
        fi
    done

    if [ ${#missing[@]} -gt 0 ]; then
        print_warning "Missing optional dependencies: ${missing[*]}"
        echo "  Some features may not work without these."
    fi
}

install_npm_deps() {
    if [ -f "${SCRIPT_DIR}/package.json" ]; then
        print_info "Installing pnpm dependencies..."
        cd "$SCRIPT_DIR"
        if pnpm install --prod 2>/dev/null; then
            print_success "pnpm dependencies installed"
        else
            print_warning "pnpm install failed - some features may not work"
        fi
    fi
}

do_install() {
    print_info "Installing devstack locally from: $SCRIPT_DIR"
    echo ""

    # Create bin directory if needed
    if [ ! -d "$LOCAL_BIN" ]; then
        print_info "Creating bin directory: $LOCAL_BIN"
        mkdir -p "$LOCAL_BIN"
    fi

    # Check if bin is in PATH
    if [[ ":$PATH:" != *":$LOCAL_BIN:"* ]]; then
        print_warning "$LOCAL_BIN is not in your PATH"
        echo "  Add this to your shell config:"
        echo "    export PATH=\"$LOCAL_BIN:\$PATH\""
        echo ""
    fi

    # Make scripts executable
    print_info "Making scripts executable..."
    chmod +x "${SCRIPT_DIR}/lib/devstack.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-common.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-proxy.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-apps.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-config.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-service.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-worktree.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-git.sh"
    chmod +x "${SCRIPT_DIR}/lib/devstack-kson.cjs"
    print_success "Scripts made executable"

    # Create symlinks in bin
    print_info "Creating symlinks in $LOCAL_BIN..."
    for entry in "${BIN_SCRIPTS[@]}"; do
        local script="${entry%%:*}"
        local name="${entry##*:}"
        local source="${SCRIPT_DIR}/${script}"
        local target="${LOCAL_BIN}/${name}"

        # Remove existing symlink or file
        if [ -L "$target" ] || [ -e "$target" ]; then
            rm -f "$target"
        fi

        ln -s "$source" "$target"
        print_success "  $name -> $source"
    done

    # Install npm dependencies
    install_npm_deps

    # Check dependencies
    echo ""
    check_dependencies

    echo ""
    print_success "devstack installed locally!"
    echo ""
    echo "Scripts are symlinked to this repo - any changes you make"
    echo "to the scripts will be immediately available."
    echo ""
    echo "Try: devstack help"
}

do_uninstall() {
    print_info "Uninstalling local devstack from $LOCAL_BIN..."

    local removed=0
    for entry in "${BIN_SCRIPTS[@]}"; do
        local name="${entry##*:}"
        local target="${LOCAL_BIN}/${name}"

        if [ -L "$target" ]; then
            # Check if it points to our repo
            local link_target
            link_target="$(readlink "$target")"
            if [[ "$link_target" == "${SCRIPT_DIR}/"* ]]; then
                rm -f "$target"
                print_success "  Removed $name"
                removed=$((removed + 1))
            else
                print_warning "  Skipped $name (points elsewhere: $link_target)"
            fi
        elif [ -e "$target" ]; then
            print_warning "  Skipped $name (not a symlink)"
        fi
    done

    if [ $removed -eq 0 ]; then
        print_warning "No local devstack installation found"
    else
        echo ""
        print_success "Uninstalled $removed symlinks"
    fi
}

do_status() {
    print_info "Local devstack installation status"
    echo ""
    echo "Repo scripts:  $SCRIPT_DIR"
    echo "Bin directory: $LOCAL_BIN"
    echo ""

    local installed=0
    local total=${#BIN_SCRIPTS[@]}

    for entry in "${BIN_SCRIPTS[@]}"; do
        local script="${entry%%:*}"
        local name="${entry##*:}"
        local target="${LOCAL_BIN}/${name}"
        local source="${SCRIPT_DIR}/${script}"

        if [ -L "$target" ]; then
            local link_target
            link_target="$(readlink "$target")"
            if [ "$link_target" = "$source" ]; then
                print_success "$name -> repo (local dev)"
                installed=$((installed + 1))
            else
                print_warning "$name -> $link_target (other)"
            fi
        elif [ -e "$target" ]; then
            print_warning "$name exists but is not a symlink"
        else
            echo -e "  ${RED}○${NC} $name (not installed)"
        fi
    done

    echo ""
    if [ $installed -eq $total ]; then
        print_success "All $total commands installed locally"
    elif [ $installed -gt 0 ]; then
        print_warning "$installed of $total commands installed locally"
    else
        echo "No local installation found. Run: $0 install"
    fi

    # Check PATH
    echo ""
    if [[ ":$PATH:" == *":$LOCAL_BIN:"* ]]; then
        print_success "$LOCAL_BIN is in PATH"
    else
        print_warning "$LOCAL_BIN is NOT in PATH"
    fi

    # Check for Homebrew installation conflict
    if command -v brew &>/dev/null; then
        local brew_devstack
        brew_devstack="$(brew --prefix 2>/dev/null)/bin/devstack"
        if [ -e "$brew_devstack" ]; then
            echo ""
            print_warning "Homebrew devstack also installed at: $brew_devstack"
            echo "  The one earlier in PATH will be used."
            echo "  To use local version, ensure $LOCAL_BIN comes first in PATH"
        fi
    fi
}

# Parse arguments
COMMAND="install"
while [[ $# -gt 0 ]]; do
    case $1 in
        install|uninstall|status)
            COMMAND="$1"
            shift
            ;;
        --bin)
            LOCAL_BIN="$2"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            print_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

# Execute command
case $COMMAND in
    install)
        do_install
        ;;
    uninstall)
        do_uninstall
        ;;
    status)
        do_status
        ;;
esac
