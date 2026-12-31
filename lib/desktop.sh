#!/usr/bin/env bash

if [[ -n "${_ASEPRITE_INSTALLER_DESKTOP_SH:-}" ]]; then
    return 0
fi
_ASEPRITE_INSTALLER_DESKTOP_SH=1

DESKTOP_FILE="$HOME/.local/share/applications/aseprite.desktop"
ICON_ROOT="$HOME/.local/share/icons/hicolor"
MIME_DIR="$HOME/.local/share/mime"
ICON_SIZES=(16 24 32 48 64 128 256)
APP_PATH="$HOME/Applications/Aseprite.app"
APP_MARK="Contents/Resources/.aseprite-installer"

app_is_ours() {
    local prefix="$1"
    [[ -f "$APP_PATH/$APP_MARK" && "$(cat "$APP_PATH/$APP_MARK")" == "$prefix" ]]
}

# aseprite's Info.plist names these icons, but its build doesn't create them
_make_icns() {
    local png="$1" out="$2"
    local tmp size rc=0

    tmp="$(mktemp -d)"
    mkdir "$tmp/icon.iconset"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$png" --out "$tmp/icon.iconset/icon_${size}x${size}.png" >/dev/null 2>&1 || rc=1
        sips -z "$((size * 2))" "$((size * 2))" "$png" --out "$tmp/icon.iconset/icon_${size}x${size}@2x.png" >/dev/null 2>&1 || rc=1
    done
    iconutil -c icns "$tmp/icon.iconset" -o "$out" >/dev/null 2>&1 || rc=1
    rm -rf "$tmp"
    return "$rc"
}

_add_app_icons() {
    local icons="$1" resources="$2"
    local pair

    for pair in Aseprite:hd/asehd.png Document:doc256.png Extension:ext256.png; do
        _make_icns "$icons/${pair#*:}" "$resources/${pair%%:*}.icns" \
            || log_warn "couldn't create ${pair%%:*}.icns, macos will show a generic icon"
    done
}

# moves the bundle out of the version dir, so there's only one copy of it
install_app() {
    local version_dir="$1" prefix="$2" source_dir="$3"
    local bundle="$version_dir/Aseprite.app"

    [[ -d "$bundle" ]] || return 0
    if [[ -e "$APP_PATH" || -L "$APP_PATH" ]] && ! app_is_ours "$prefix"; then
        log_warn "$APP_PATH wasn't installed by this script, leaving it alone. move it away and use --reinstall to get the app"
        return 0
    fi

    echo "$prefix" > "$bundle/$APP_MARK"
    _add_app_icons "$source_dir/data/icons" "$bundle/Contents/Resources"
    mkdir -p "$(dirname "$APP_PATH")"
    rm -rf "$APP_PATH"
    mv "$bundle" "$APP_PATH"
    ln -sfn "$APP_PATH/Contents/MacOS/aseprite" "$version_dir/aseprite"
    ln -sfn "$APP_PATH/Contents/Resources/data" "$version_dir/data"
    log_ok "app installed -> $APP_PATH"
}

remove_app() {
    local prefix="$1"
    if app_is_ours "$prefix"; then
        rm -rf "$APP_PATH"
    fi
}

_refresh_desktop_caches() {
    if has_cmd update-desktop-database; then
        update-desktop-database "$(dirname "$DESKTOP_FILE")" >/dev/null 2>&1 || true
    fi
    if has_cmd update-mime-database; then
        update-mime-database "$MIME_DIR" >/dev/null 2>&1 || true
    fi
}

install_desktop_entry() {
    local source_dir="$1" bin="$2"
    local linux_dir="$source_dir/src/desktop/linux"
    local size icon_src icon_dir

    for size in "${ICON_SIZES[@]}"; do
        icon_src="$source_dir/data/icons/ase${size}.png"
        icon_dir="$ICON_ROOT/${size}x${size}/apps"
        if [[ -f "$icon_src" ]]; then
            mkdir -p "$icon_dir"
            cp -f "$icon_src" "$icon_dir/aseprite.png"
        fi
    done

    if [[ -f "$linux_dir/mime/aseprite.xml" ]]; then
        mkdir -p "$MIME_DIR/packages"
        cp -f "$linux_dir/mime/aseprite.xml" "$MIME_DIR/packages/aseprite.xml"
    fi

    if [[ -f "$linux_dir/aseprite.desktop" ]]; then
        mkdir -p "$(dirname "$DESKTOP_FILE")"
        sed -e "s|^Exec=.*|Exec=\"$bin\" %U|" -e "s|^TryExec=.*|TryExec=$bin|" \
            "$linux_dir/aseprite.desktop" > "$DESKTOP_FILE"
    else
        log_warn "this aseprite version has no desktop file, skipping the launcher"
    fi

    _refresh_desktop_caches
}

remove_desktop_entry() {
    local bin="$1"
    local size

    grep -qsF "$bin" "$DESKTOP_FILE" || return 0

    rm -f "$DESKTOP_FILE" "$MIME_DIR/packages/aseprite.xml"
    for size in "${ICON_SIZES[@]}"; do
        rm -f "$ICON_ROOT/${size}x${size}/apps/aseprite.png"
    done

    _refresh_desktop_caches
}