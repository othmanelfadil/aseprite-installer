#!/usr/bin/env bash

if [[ -n "${_ASEPRITE_INSTALLER_DESKTOP_SH:-}" ]]; then
    return 0
fi
_ASEPRITE_INSTALLER_DESKTOP_SH=1

DESKTOP_FILE="$HOME/.local/share/applications/aseprite.desktop"
ICON_ROOT="$HOME/.local/share/icons/hicolor"
MIME_DIR="$HOME/.local/share/mime"
ICON_SIZES=(16 24 32 48 64 128 256)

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