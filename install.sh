#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/os-detect.sh"
source "$SCRIPT_DIR/lib/deps.sh"
source "$SCRIPT_DIR/lib/skia.sh"
source "$SCRIPT_DIR/lib/build.sh"
source "$SCRIPT_DIR/lib/desktop.sh"

install_error_trap

PREFIX="${ASEPRITE_PREFIX:-$HOME/.local/share/aseprite-installer}"
BIN_DIR="${ASEPRITE_BIN_DIR:-$HOME/.local/bin}"
REF=""
JOBS=""
BUILD_TYPE="RelWithDebInfo"
SKIP_DEPS=0
REINSTALL=0
ASSUME_YES=0
DO_UNINSTALL=0
PURGE=0
VERBOSE=0

usage() {
    cat <<'EOF'
Usage: ./install.sh [options]

  -y, --yes            Don't prompt for confirmation
  -r, --ref <ref>      Git tag or branch to build (default: latest release)
  -j, --jobs <N>       Parallel build jobs
      --prefix <dir>   Install location
      --skip-deps      Skip OS package installation
      --reinstall      Rebuild even if this version is installed
      --debug          Debug build
      --uninstall      Remove the install and exit
      --purge          With --uninstall, also remove the source and skia cache
  -v, --verbose        Show build output live
  -h, --help           Show this help

Environment:
  ASEPRITE_PREFIX      Same as --prefix
  ASEPRITE_BIN_DIR     Where the aseprite command goes (default: ~/.local/bin)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes) ASSUME_YES=1; shift ;;
        -r|--ref) REF="${2:?--ref requires a value}"; shift 2 ;;
        -j|--jobs) JOBS="${2:?--jobs requires a value}"; shift 2 ;;
        --prefix) PREFIX="${2:?--prefix requires a value}"; shift 2 ;;
        --skip-deps) SKIP_DEPS=1; shift ;;
        --reinstall) REINSTALL=1; shift ;;
        --debug) BUILD_TYPE="Debug"; shift ;;
        -v|--verbose) VERBOSE=1; shift ;;
        --uninstall) DO_UNINSTALL=1; shift ;;
        --purge) PURGE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done
PREFIX="$(abs_path "$PREFIX")"
BIN_DIR="$(abs_path "$BIN_DIR")"

if [[ "$DO_UNINSTALL" == "1" ]]; then
    uninstall_args=(--prefix "$PREFIX")
    [[ "$ASSUME_YES" == "1" ]] && uninstall_args+=(--yes)
    [[ "$PURGE" == "1" ]] && uninstall_args+=(--purge)
    exec "$SCRIPT_DIR/uninstall.sh" "${uninstall_args[@]}"
fi

SOURCE_DIR="$PREFIX/src"
VERSIONS_DIR="$PREFIX/versions"
MARKER_FILE="$PREFIX/installed-ref"

# copies to a temp dir first so a failed copy can't destroy a working version
install_version() {
    local build_bin_dir="$1" version_dir="$2" build_id="$3"
    local tmp_dir="${version_dir}.tmp"

    [[ -f "$build_bin_dir/aseprite" ]] || die "expected build output at $build_bin_dir/aseprite, but it's missing"

    rm -rf "$tmp_dir"
    mkdir -p "$tmp_dir"
    cp -a "$build_bin_dir/." "$tmp_dir/"
    rm -f "$tmp_dir/gen"
    # macos links these into the build dir, which gets removed
    if [[ -d "$tmp_dir/Aseprite.app" ]]; then
        ln -sfn Aseprite.app/Contents/MacOS/aseprite "$tmp_dir/aseprite"
        ln -sfn Aseprite.app/Contents/Resources/data "$tmp_dir/data"
    fi
    echo "$build_id" > "$tmp_dir/.build-id"
    rm -rf "$version_dir"
    mv "$tmp_dir" "$version_dir"
}

link_version() {
    local version_dir="$1"
    local bin="$BIN_DIR/aseprite"

    mkdir -p "$BIN_DIR"
    if [[ -e "$bin" || -L "$bin" ]] && ! bin_is_ours "$bin" "$PREFIX"; then
        confirm "$bin wasn't installed by this script, replace it?" || die "aborted"
    fi

    if [[ "$OS_KIND" == "macos" ]]; then
        # aseprite looks for data/ next to the path it was started from, and macos doesn't resolve symlinks there
        rm -f "$bin"
        cat > "$bin" <<EOF
#!/bin/sh
# $INSTALLER_MARK
exec "$version_dir/aseprite" "\$@"
EOF
        chmod +x "$bin"
    else
        ln -sf "$version_dir/aseprite" "$bin"
    fi
}

clean_up() {
    local keep="$1" dir

    for dir in "$VERSIONS_DIR"/*; do
        # a ref like feature/x is nested, so its parent has to stay too
        [[ "$keep" == "$dir" || "$keep" == "$dir"/* ]] && continue
        rm -rf "$dir"
    done
    rm -rf "$SOURCE_DIR"
    remove_skia_cache
}

detect_os
check_skia_platform

# older macos installs have no app, a different build id makes them rebuild once
LAYOUT=""
[[ "$OS_KIND" == "macos" ]] && LAYOUT=" app"

init_log_file "$PREFIX/install.log"
log_info "full build output goes to $PREFIX/install.log (use --verbose to see it live)"

# "<ref> <commit> <build type>", fails if the ref can't be resolved yet
wanted_build_id() {
    local ref commit
    ref="${REF:-$(resolve_remote_tag)}"
    [[ -n "$ref" ]] || return 1
    commit=$(resolve_remote_commit "$ref") || return 1
    [[ -n "$commit" ]] || return 1
    echo "$ref $commit $BUILD_TYPE$LAYOUT"
}

wanted_id=""
if [[ "$REINSTALL" != "1" && -f "$MARKER_FILE" ]] && has_cmd git; then
    wanted_id="$(wanted_build_id)" || wanted_id=""
fi

if [[ -n "$wanted_id" && "$wanted_id" == "$(cat "$MARKER_FILE")" && -x "$VERSIONS_DIR/${wanted_id%% *}/aseprite" ]]; then
    log_ok "aseprite ${wanted_id%% *} already installed (${BIN_DIR}/aseprite), use --reinstall to force a rebuild"
    rm -f "$LOG_FILE"
    exit 0
fi

avail_gb=$(free_space_gb "$PREFIX")
if [[ -n "$avail_gb" && "$avail_gb" -lt 8 ]]; then
    log_warn "only ~${avail_gb}GB free under $PREFIX, the build typically needs 5-10GB"
    confirm "continue anyway?" || die "aborted"
fi

if [[ "$SKIP_DEPS" != "1" ]]; then
    install_dependencies
    check_clang_version
fi

for tool in git cmake ninja curl unzip; do
    has_cmd "$tool" || die "'$tool' not found, install it or drop --skip-deps"
done

fetch_source "$SOURCE_DIR" "$REF"
ensure_skia "$SOURCE_DIR"
build_id="$RESOLVED_REF $RESOLVED_COMMIT $BUILD_TYPE$LAYOUT"
prepare_build_dir "$SOURCE_DIR/build" "$build_id"
build_aseprite "$SOURCE_DIR" "$SKIA_DIR" "$BUILD_TYPE" "$JOBS"
smoke_test_build "$SOURCE_DIR/build/bin/aseprite"

log_step "installing"
version_dir="$VERSIONS_DIR/$RESOLVED_REF"
install_version "$SOURCE_DIR/build/bin" "$version_dir" "$build_id"
link_version "$version_dir"
if [[ "$OS_KIND" == "macos" ]]; then
    install_app "$version_dir" "$PREFIX" "$SOURCE_DIR"
fi
echo "$build_id" > "$MARKER_FILE"

if [[ "$OS_KIND" == "linux" ]]; then
    install_desktop_entry "$SOURCE_DIR" "$BIN_DIR/aseprite"
fi

log_step "removing build files"
clean_up "$version_dir"
rm -f "$LOG_FILE"

log_ok "aseprite ${RESOLVED_REF} installed -> ${BIN_DIR}/aseprite"

if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
    log_warn "$BIN_DIR is not on your PATH, add: export PATH=\"$BIN_DIR:\$PATH\""
fi
