#!/usr/bin/env bash
# runs the real install.sh against a local git repo and fake curl/unzip/cmake/ninja,
# nothing is downloaded or compiled. usage: bash tests/check.sh

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ORIGIN="$WORK/origin"
STUBS="$WORK/stubs"
FAILURES=0
HOMES=0

check() {
    local name="$1"
    shift
    if "$@"; then
        printf 'ok    %s\n' "$name"
    else
        printf 'FAIL  %s\n' "$name"
        FAILURES=$((FAILURES + 1))
    fi
}

make_stub() {
    local name="$1" body="${2:-}"
    {
        echo '#!/usr/bin/env bash'
        echo "echo \"$name \$*\" >>\"\$HOME/calls.log\""
        echo "$body"
    } >"$STUBS/$name"
    chmod +x "$STUBS/$name"
}

mkdir -p "$STUBS"

# the stand-in for the built binary: runs, prints a version, and can be told to fail
printf '#!/bin/sh\n[ -z "$FAKE_BAD_BIN" ] || exit 127\necho "Aseprite 1.3.0-test"\n' >"$STUBS/fake-aseprite"
chmod +x "$STUBS/fake-aseprite"
cat >"$STUBS/fake-layout" <<'EOS'
#!/bin/sh
mkdir -p "$1"
: >"$1/gen"
if [ "$FAKE_UNAME_S" = Darwin ]; then
    app="$(cd "$1" && pwd)/Aseprite.app/Contents"
    mkdir -p "$app/MacOS" "$app/Resources/data"
    cp "$FAKE_BIN" "$app/MacOS/aseprite"
    ln -sfn "$app/MacOS/aseprite" "$1/aseprite"
    ln -sfn "$app/Resources/data" "$1/data"
else
    mkdir -p "$1/data"
    cp "$FAKE_BIN" "$1/aseprite"
fi
EOS
chmod +x "$STUBS/fake-layout"
make_stub sips 'while [[ $# -gt 0 ]]; do [[ "$1" == --out ]] && echo png >"$2"; shift; done'
make_stub iconutil 'while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && echo icns >"$2"; shift; done'
make_stub clang
make_stub xcrun 'echo /fake/sdk'
make_stub uname 'case "$1" in -s) echo "${FAKE_UNAME_S:-Linux}" ;; -m) echo "${FAKE_UNAME_M:-x86_64}" ;; esac'
make_stub cmake
make_stub ccache
make_stub ldd '[[ -z "${FAKE_LDD_MISSING:-}" ]] || echo "libfake.so.1 => not found"'
make_stub curl '[[ -z "${FAKE_CURL_FAIL:-}" ]] || exit 22
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && : >"$2"; shift; done'
make_stub unzip 'mkdir -p "${@: -1}/out/Release-x64"'
make_stub ninja '[[ -z "${FAKE_NINJA_FAIL:-}" ]] || { echo "FAILED: foo.o"; exit 1; }
while [[ $# -gt 0 ]]; do [[ "$1" == -C ]] && dir="$2"; shift; done
"$FAKE_LAYOUT" "$dir/bin"'

git_origin() { git -C "$ORIGIN" -c user.name=fake -c user.email=fake@example.invalid "$@"; }

git init -q -b main "$ORIGIN"
mkdir -p "$ORIGIN/laf/misc" "$ORIGIN/data/icons"
echo m000-test >"$ORIGIN/laf/misc/skia-tag.txt"
: >"$ORIGIN/data/icons/ase256.png"
mkdir -p "$ORIGIN/data/icons/hd"
for icon in hd/asehd.png doc256.png ext256.png; do : >"$ORIGIN/data/icons/$icon"; done
mkdir -p "$ORIGIN/src/desktop/linux/mime"
printf '[Desktop Entry]\nExec=aseprite %%U\nTryExec=aseprite\n' >"$ORIGIN/src/desktop/linux/aseprite.desktop"
: >"$ORIGIN/src/desktop/linux/mime/aseprite.xml"
git_origin add -A
git_origin commit -qm one
git_origin tag v1.0.0
git_origin commit -q --allow-empty -m two
git_origin tag -a -m v2 v2.0.0
git_origin branch dev
git_origin branch feature/x

git_origin checkout -q -b fake-auto
cat >"$ORIGIN/build.sh" <<'EOS'
#!/bin/sh
# stands in for upstream's build.sh, which exits 0 even when the build fails
[ -n "$FAKE_NINJA_FAIL" ] && exit 0
[ -L "$HOME/deps/skia-m000" ] || exit 0
"$FAKE_LAYOUT" build/bin
EOS
chmod +x "$ORIGIN/build.sh"
git_origin add -A
git_origin commit -qm fake-auto
git_origin checkout -q main

new_home() {
    HOMES=$((HOMES + 1))
    TEST_HOME="$WORK/home-$HOMES"
    mkdir -p "$TEST_HOME"
    : >"$TEST_HOME/calls.log"
}

run_install() {
    env -i HOME="$TEST_HOME" PATH="$STUBS:$PATH" ASEPRITE_REPO_URL="$ORIGIN" \
        "FAKE_NINJA_FAIL=${FAKE_NINJA_FAIL:-}" "FAKE_CURL_FAIL=${FAKE_CURL_FAIL:-}" \
        "FAKE_UNAME_S=${FAKE_UNAME_S:-}" "FAKE_UNAME_M=${FAKE_UNAME_M:-}" \
        "FAKE_BIN=$STUBS/fake-aseprite" "FAKE_LAYOUT=$STUBS/fake-layout" "FAKE_BAD_BIN=${FAKE_BAD_BIN:-}" "FAKE_LDD_MISSING=${FAKE_LDD_MISSING:-}" \
        "$ROOT/install.sh" -y --skip-deps "$@" >"$TEST_HOME/out.log" 2>&1
}

installed_ref() { cut -d' ' -f1 "$TEST_HOME/.local/share/aseprite-installer/installed-ref" 2>/dev/null; }
ninja_runs() { grep -c '^ninja ' "$TEST_HOME/calls.log"; }
cmake_runs() { grep -c '^cmake ' "$TEST_HOME/calls.log"; }
bin_works() { [[ -f "$TEST_HOME/.local/bin/aseprite" ]]; }
is_eq() { [[ "$1" == "$2" ]]; }
failed() { ! "$@"; }

new_home
run_install
check "fresh install exits 0" is_eq "$?" 0
check "fresh install picks the latest tag" is_eq "$(installed_ref)" v2.0.0
check "fresh install leaves a working binary" bin_works
prefix="$TEST_HOME/.local/share/aseprite-installer"
check "fresh install removes the source and build" failed test -e "$prefix/src"
check "fresh install removes the skia download" failed test -e "$TEST_HOME/.cache/aseprite-installer"
check "a successful install leaves no log" failed test -e "$prefix/install.log"
check "the build's code generator isn't installed" failed test -e "$prefix/versions/v2.0.0/gen"

run_install
check "second run exits 0" is_eq "$?" 0
check "second run doesn't rebuild" is_eq "$(ninja_runs)" 1

run_install
check "the update check works without the source" is_eq "$(ninja_runs)" 1

new_home
run_install --ref v1.0.0
FAKE_NINJA_FAIL=1 run_install --ref v2.0.0
check "failed build exits non-zero" failed is_eq "$?" 0
check "failed build keeps the old version" is_eq "$(installed_ref)" v1.0.0
check "failed build keeps the log" test -f "$TEST_HOME/.local/share/aseprite-installer/install.log"

new_home
run_install --ref v1.0.0
run_install --ref does-not-exist
check "bad ref exits non-zero" failed is_eq "$?" 0
check "bad ref keeps the old version" is_eq "$(installed_ref)" v1.0.0

new_home
FAKE_CURL_FAIL=1 run_install
check "failed skia download exits non-zero" failed is_eq "$?" 0
check "failed skia download never reaches cmake" is_eq "$(cmake_runs)" 0

new_home
run_install
check "ccache is passed to cmake" grep -q 'CMAKE_CXX_COMPILER_LAUNCHER=ccache' "$TEST_HOME/calls.log"

new_home
run_install --ref v1.0.0
FAKE_BAD_BIN=1 run_install --ref v2.0.0
check "a build that won't start exits non-zero" failed is_eq "$?" 0
check "a build that won't start keeps the old version" is_eq "$(installed_ref)" v1.0.0
check "a build that won't start says why" grep -q "doesn't run" "$TEST_HOME/out.log"

new_home
run_install --ref v1.0.0
FAKE_LDD_MISSING=1 run_install --ref v2.0.0
check "a build with missing libraries exits non-zero" failed is_eq "$?" 0
check "a build with missing libraries keeps the old version" is_eq "$(installed_ref)" v1.0.0

new_home
run_install
run_install --uninstall
check "--uninstall exits 0" is_eq "$?" 0
check "--uninstall removes the binary" failed bin_works
check "--uninstall doesn't build" is_eq "$(ninja_runs)" 1

new_home
run_install --ref dev
git_origin checkout -q dev
git_origin commit -q --allow-empty -m three
git_origin checkout -q main
run_install --ref dev
check "--ref on a branch picks up new commits" is_eq "$(ninja_runs)" 2

new_home
run_install --ref v1.0.0
run_install --debug --ref v1.0.0
check "--debug rebuilds an installed version" is_eq "$(ninja_runs)" 2

new_home
run_install --ref v1.0.0
run_install --ref v2.0.0
run_install --ref v1.0.0
versions="$TEST_HOME/.local/share/aseprite-installer/versions"
check "going back to an older version installs it" is_eq "$(installed_ref)" v1.0.0
check "going back to an older version rebuilds it" is_eq "$(ninja_runs)" 3
check "only the current version is kept" is_eq "$(ls "$versions")" v1.0.0

run_install --ref feature/x
check "a ref with a slash survives the cleanup" test -x "$versions/feature/x/aseprite"
check "a ref with a slash replaces the old version" failed test -e "$versions/v1.0.0"

new_home
mkdir -p "$TEST_HOME/.local/bin"
run_install --prefix "$TEST_HOME/custom"
ln -sf /usr/bin/true "$TEST_HOME/.local/bin/aseprite"
run_install --prefix "$TEST_HOME/custom" --uninstall
check "uninstall leaves a binary it didn't install" is_eq "$(readlink "$TEST_HOME/.local/bin/aseprite")" /usr/bin/true

new_home
(cd "$TEST_HOME" && run_install --prefix relative)
check "relative --prefix gives a working link" bin_works

new_home
FAKE_UNAME_M=aarch64 run_install
check "linux arm64 is rejected" failed is_eq "$?" 0
check "linux arm64 stops before downloading" is_eq "$(grep -c '^curl ' "$TEST_HOME/calls.log")" 0

new_home
FAKE_UNAME_S=Darwin FAKE_UNAME_M=arm64 run_install
check "macos install exits 0" is_eq "$?" 0
check "macos asks for the right skia" grep -q 'Skia-macOS-Release-arm64.zip' "$TEST_HOME/calls.log"
check "macos passes the sysroot to cmake" grep -q 'CMAKE_OSX_SYSROOT=/fake/sdk' "$TEST_HOME/calls.log"
check "macos installs a wrapper, not a symlink" failed test -L "$TEST_HOME/.local/bin/aseprite"
check "macos wrapper points at the real binary" grep -q 'versions/v2.0.0/aseprite' "$TEST_HOME/.local/bin/aseprite"
version="$TEST_HOME/.local/share/aseprite-installer/versions/v2.0.0"
check "macos install doesn't need the build dir" test -x "$version/aseprite" -a -d "$version/data"
mac_install() { FAKE_UNAME_S=Darwin FAKE_UNAME_M=arm64 run_install "$@"; }
app="$TEST_HOME/Applications/Aseprite.app"
marker="$TEST_HOME/.local/share/aseprite-installer/installed-ref"
check "macos installs the app" test -x "$app/Contents/MacOS/aseprite"
check "macos app gets its icons" test -s "$app/Contents/Resources/Aseprite.icns" -a -s "$app/Contents/Resources/Document.icns"
check "macos keeps only one copy of the app" failed test -e "$version/Aseprite.app"
mac_install
check "macos second run doesn't rebuild" is_eq "$(ninja_runs)" 1
sed 's/ app$//' "$marker" >"$marker.old" && mv "$marker.old" "$marker"
mac_install
check "macos rebuilds an install that has no app" is_eq "$(ninja_runs)" 2
rm -rf "$app"
mac_install
check "macos brings back a deleted app" test -x "$app/Contents/MacOS/aseprite"
mac_install --uninstall
check "macos uninstall removes the wrapper" failed bin_works
check "macos uninstall removes the app" failed test -e "$app"

new_home
mkdir -p "$TEST_HOME/Applications/Aseprite.app/theirs"
mac_install
check "macos leaves someone else's app alone" test -d "$TEST_HOME/Applications/Aseprite.app/theirs"
check "macos command still works next to it" test -x "$TEST_HOME/.local/share/aseprite-installer/versions/v2.0.0/aseprite"
mac_install --uninstall
check "macos uninstall leaves it too" test -d "$TEST_HOME/Applications/Aseprite.app/theirs"

new_home
FAKE_UNAME_S=Darwin FAKE_UNAME_M=arm64 run_install --ref fake-auto
check "macos uses build.sh --auto" is_eq "$(ninja_runs)" 0
check "macos removes the ~/deps link after installing" failed test -L "$TEST_HOME/deps/skia-m000"
FAKE_UNAME_S=Darwin FAKE_UNAME_M=arm64 FAKE_NINJA_FAIL=1 run_install --reinstall --ref fake-auto
check "macos catches build.sh failing silently" failed is_eq "$?" 0
FAKE_UNAME_S=Darwin FAKE_UNAME_M=arm64 run_install --uninstall --purge
check "--purge removes the prefix" failed test -e "$TEST_HOME/.local/share/aseprite-installer"

new_home
run_install
desktop="$TEST_HOME/.local/share/applications/aseprite.desktop"
check "launcher runs the installed binary" grep -q "^Exec=\"$TEST_HOME/.local/bin/aseprite\" %U" "$desktop"
run_install --uninstall
check "uninstall removes the launcher" failed test -f "$desktop"

self="$WORK/self"
mkdir -p "$self" "$WORK/tmp"
cp -R "$ROOT/get.sh" "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/lib" "$self/"
git init -q -b main "$self"
git -C "$self" add -A
git -C "$self" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm self
env -i HOME="$WORK" PATH="$PATH" TMPDIR="$WORK/tmp" ASEPRITE_INSTALLER_REPO="$self" \
    bash -s -- --help <"$ROOT/get.sh" >/dev/null 2>&1
check "get.sh exits 0" is_eq "$?" 0
check "get.sh removes its temp dir" is_eq "$(find "$WORK/tmp" -mindepth 1 | wc -l | tr -d ' ')" 0

echo
if [[ "$FAILURES" -gt 0 ]]; then
    echo "$FAILURES check(s) failed"
    exit 1
fi
echo "all checks passed"