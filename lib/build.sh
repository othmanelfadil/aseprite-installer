#!/usr/bin/env bash

if [[ -n "${_ASEPRITE_INSTALLER_BUILD_SH:-}" ]]; then
    return 0
fi
_ASEPRITE_INSTALLER_BUILD_SH=1

ASEPRITE_REPO_URL="${ASEPRITE_REPO_URL:-https://github.com/aseprite/aseprite.git}"

resolve_latest_tag() {
    local source_dir="$1"
    git -C "$source_dir" tag -l 'v*' | { grep -vE '(-beta|-rc|-alpha)' || true; } | sort -V | tail -n1
}

resolve_remote_tag() {
    git ls-remote --tags --refs "$ASEPRITE_REPO_URL" 'v*' | sed 's|.*refs/tags/||' \
        | { grep -vE '(-beta|-rc|-alpha)' || true; } | sort -V | tail -n1
}

resolve_remote_commit() {
    local ref="$1" commit
    # an annotated tag lists the commit on the ^{} line
    commit=$(git ls-remote "$ASEPRITE_REPO_URL" "refs/heads/$ref" "refs/tags/$ref" "refs/tags/$ref^{}" | awk '
        $2 ~ /^refs\/heads\// { branch = $1; next }
        $2 ~ /\^\{\}$/ { peeled = $1; next }
        { tag = $1 }
        END { print (branch ? branch : (peeled ? peeled : tag)) }
    ') || return 1
    if [[ -z "$commit" && "$ref" =~ ^[0-9a-f]{40}$ ]]; then
        commit="$ref"
    fi
    echo "$commit"
}

RESOLVED_REF=""
RESOLVED_COMMIT=""

# fetch only moves origin/<branch>, so a bare branch name would check out the old local one
checkout_target() {
    local source_dir="$1" ref="$2"
    if git -C "$source_dir" show-ref --verify --quiet "refs/remotes/origin/$ref"; then
        echo "origin/$ref"
    else
        echo "$ref"
    fi
}

# sets RESOLVED_REF instead of echoing it, because set -e and die don't work inside $(...)
fetch_source() {
    local source_dir="$1"
    local ref="$2"

    if [[ -d "$source_dir/.git" ]]; then
        log_step "updating aseprite source"
        run_logged git -C "$source_dir" fetch --tags --prune --progress origin
    else
        log_step "cloning aseprite"
        mkdir -p "$(dirname "$source_dir")"
        run_logged git clone --filter=blob:none --progress "$ASEPRITE_REPO_URL" "$source_dir"
    fi

    if [[ -z "$ref" ]]; then
        ref=$(resolve_latest_tag "$source_dir")
        [[ -n "$ref" ]] || die "could not resolve a latest release tag, pass --ref <tag|branch> explicitly"
    fi
    log_info "ref: ${ref}"

    run_logged git -C "$source_dir" checkout --force --detach "$(checkout_target "$source_dir" "$ref")"
    log_step "fetching submodules"
    run_logged git -C "$source_dir" submodule sync --recursive
    run_logged git -C "$source_dir" submodule update --init --force --recursive --progress

    # shellcheck disable=SC2034  # read by install.sh
    RESOLVED_REF="$ref"
    # shellcheck disable=SC2034  # read by install.sh
    RESOLVED_COMMIT="$(git -C "$source_dir" rev-parse HEAD)"
}

# a build tree from another version keeps stale cmake cache entries and bin/ files
prepare_build_dir() {
    local build_dir="$1" build_id="$2"
    local stamp="$build_dir/.build-id"
    if [[ -d "$build_dir" && "$(cat "$stamp" 2>/dev/null)" != "$build_id" ]]; then
        log_info "build directory is from another version, starting clean"
        rm -rf "$build_dir"
    fi
    mkdir -p "$build_dir"
    echo "$build_id" > "$stamp"
}

build_aseprite() {
    local source_dir="$1"
    local skia_dir="$2"
    local build_type="${3:-RelWithDebInfo}"
    local jobs="${4:-}"
    local build_dir="$source_dir/build"
    local skia_lib_dir="${skia_dir}/out/Release-${ARCH}"

    log_step "building (${build_type})"
    # without this a failed build leaves the previous binary here and passes the check below
    rm -f "$build_dir/bin/aseprite"
    local use_ccache=0
    if has_cmd ccache; then
        use_ccache=1
        log_info "ccache found, rebuilds after this one will be faster"
    fi

    # build.sh --auto always builds release, so debug builds go through cmake directly
    if [[ "$OS_KIND" == "macos" && "$build_type" != "Debug" ]]; then
        # build.sh exits 0 even when the build fails, so check for the binary as well
        if [[ -x "$source_dir/build.sh" ]] && try_upstream_auto_build "$source_dir" "$skia_dir" "$jobs" "$use_ccache" && [[ -f "$build_dir/bin/aseprite" ]]; then
            return 0
        fi
        log_warn "build.sh --auto didn't finish, falling back to cmake and ninja"
    fi

    local -a cmake_args=(
        -B "$build_dir" -S "$source_dir" -G Ninja
        "-DCMAKE_BUILD_TYPE=${build_type}"
        -DLAF_BACKEND=skia
        "-DSKIA_DIR=${skia_dir}"
        "-DSKIA_LIBRARY_DIR=${skia_lib_dir}"
        "-DSKIA_LIBRARY=${skia_lib_dir}/libskia.a"
    )

    if [[ "$use_ccache" == 1 ]]; then
        cmake_args+=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    fi

    case "$OS_KIND" in
        linux)
            cmake_args+=(
                -DCMAKE_CXX_FLAGS:STRING=-stdlib=libstdc++
                -DCMAKE_EXE_LINKER_FLAGS:STRING=-stdlib=libstdc++
            )
            export CC="${CC:-clang}"
            export CXX="${CXX:-clang++}"
            ;;
        macos)
            cmake_args+=(
                "-DCMAKE_OSX_ARCHITECTURES=${ARCH/x64/x86_64}"
                "-DCMAKE_OSX_SYSROOT=$(xcrun --show-sdk-path)"
            )
            if [[ "$ARCH" == "arm64" ]]; then
                cmake_args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 -DPNG_ARM_NEON:STRING=on)
            else
                cmake_args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=10.14)
            fi
            ;;
    esac

    log_info "configuring..."
    run_logged cmake "${cmake_args[@]}"

    local -a ninja_args=(-C "$build_dir" aseprite)
    [[ -n "$jobs" ]] && ninja_args=(-j "$jobs" "${ninja_args[@]}")
    run_ninja_with_bar "${ninja_args[@]}"

    [[ -f "$build_dir/bin/aseprite" ]] || die "build finished but $build_dir/bin/aseprite was not produced"
}

try_upstream_auto_build() {
    local source_dir="$1" skia_dir="$2" jobs="$3" use_ccache="${4:-0}"
    local deps_dir="$HOME/deps"
    local tag link
    tag=$(skia_read_tag "$source_dir")
    # upstream looks for skia-m124, not skia-m124-08a5439a6b
    link="$deps_dir/skia-${tag%%-*}"
    mkdir -p "$deps_dir"
    if [[ ! -e "$link" ]]; then
        ln -s "$skia_dir" "$link" 2>/dev/null || return 1
    fi
    (
        cd "$source_dir" || exit 1
        [[ -n "$jobs" ]] && export CMAKE_BUILD_PARALLEL_LEVEL="$jobs"
        export NINJA_STATUS="[%p %f/%t] "
        # cmake reads these on first configure, which is how build.sh's cmake call picks them up
        if [[ "$use_ccache" == 1 ]]; then
            export CMAKE_C_COMPILER_LAUNCHER=ccache CMAKE_CXX_COMPILER_LAUNCHER=ccache
        fi
        run_logged ./build.sh --auto --norun
    )
}

# runs the fresh binary with a throwaway HOME and config folder, so it can't touch the user's real settings.
# called before install_version, so a build that doesn't start never replaces a working one
smoke_test_build() {
    local bin="$1"
    local tmp out rc=0 missing
    local -a limit=()

    log_step "smoke-testing the new build"
    [[ -x "$bin" ]] || die "$bin is not executable"

    if has_cmd timeout; then
        limit=(timeout 60)
    elif has_cmd gtimeout; then
        limit=(gtimeout 60)
    fi

    tmp="$(mktemp -d)"
    out=$(env HOME="$tmp" ASEPRITE_USER_FOLDER="$tmp/config" \
        ${limit[@]+"${limit[@]}"} "$bin" --version 2>&1) || rc=$?
    rm -rf "$tmp"

    if [[ "$rc" -ne 0 ]]; then
        [[ -n "$LOG_FILE" ]] && printf '%s\n' "$out" >>"$LOG_FILE"
        log_error "the new build failed to start (exit $rc): ${out:-no output}"
        die "the new build doesn't run, your existing install was left untouched"
    fi

    if [[ "$OS_KIND" == "linux" ]] && has_cmd ldd; then
        missing=$(ldd "$bin" 2>&1 | grep 'not found' || true)
        if [[ -n "$missing" ]]; then
            log_error "the new build is missing shared libraries:"
            printf '%s\n' "$missing" >&2
            die "the new build can't load its libraries, your existing install was left untouched"
        fi
    fi

    log_ok "${out%%$'\n'*}"
}
