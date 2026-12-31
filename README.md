# aseprite-installer

Neatly builds Aseprite from source on linux or macOS.

```sh
curl -fsSL https://othmanelfadil.github.io/aseprite-installer/get.sh | bash
```
That fetches a remote script which clones this repo into a temp directory and runs the real installer from there. If you'd rather read the code before running it, (which is a reasonable thing to want for anything piped into bash),clone it yourself instead and run it locally:

```sh
git clone https://github.com/othmanelfadil/aseprite-installer.git
cd aseprite-installer
./install.sh
```

This clones the Aseprite repo, then installs whatever build packages are missing and grabs the matching prebuilt Skia Library, after that it compiles with CMake and Ninja , drops the binary , finally it makes a desktop launcher on linux, or puts `Aseprite.app` in `~/Applications` on macOS. Running it again would update Aseprite. Once it's installed, everything that was only needed for building is removed.

## Is this actually allowed?

TLDR Yes. 

long version: Aseprite's EULA restricts handing out pre-built binaries. Compiling the source yourself is the documented, supported path; the project's own INSTALL.md explains how to do it, and ships `build.sh`/`build.cmd` scripts for it. This script automates the same steps from INSTALL.md and never downloads or redistributes a built copy of Aseprite.

## Requirements

- Linux (x64 or x86) or macOS (Intel or Apple Silicon). On Linux, detection goes by package manager family not by the exact distro name so Fedora/Debian/Arch/openSUSE and so on, are all covered with their derivatives. Linux on arm64 isn't supported because upstream has no prebuilt Skia for it. (future feature?)
- about 10 Gb of free disk space.
- sudo, to install missing packages (they vary per distro).
- git and curl.

Windows support is currently in the works as Aseprite needs Visual Studio 2022 there (?), to bypass this current limitation consider using WSL.

## Usage

```sh
./install.sh [options]
```

| Flag | Description |
|---|---|
| `-y`, `--yes` | Don't ask for confirmation |
| `-r`, `--ref <ref>` | Build this tag/branch instead of the latest release |
| `-j`, `--jobs <N>` | Parallel build jobs for ninja |
| `--prefix <dir>` | Where to install (default `~/.local/share/aseprite-installer`) |
| `--skip-deps` | Don't touch OS packages |
| `--reinstall` | Rebuild even if this ref is already installed |
| `--debug` | Debug build instead of RelWithDebInfo |
| `--uninstall` | Remove the installed build and exit |
| `--purge` | With `--uninstall`, also remove the source and cached Skia |
| `-v`, `--verbose` | Show build output live |
| `-h`, `--help` | Usage |

A few examples:

```sh
./install.sh                  # latest stable release
./install.sh -y -j 8          # skip prompts, 8 build jobs
./install.sh --ref v1.3.13    # a specific version
./install.sh --ref main       # main branch
```

> [!NOTE]
> `ASEPRITE_PREFIX` does the same job as `--prefix`, and `ASEPRITE_BIN_DIR` changes where the `aseprite` command goes (default `~/.local/bin`).

Flags pass through the curl install too, after `bash -s --`:

```sh
curl -fsSL https://othmanelfadil.github.io/aseprite-installer/get.sh | bash -s -- -y -j 8
```

### Pin a version

The short URL above always serves the latest `main`. To install a tagged release of this installer, use the tag's raw URL and set `ASEPRITE_INSTALLER_REF` to the same tag (the variable goes on `bash`, after the pipe):

```sh
curl -fsSL https://raw.githubusercontent.com/othmanelfadil/aseprite-installer/v1.0.0/get.sh | ASEPRITE_INSTALLER_REF=v1.0.0 bash
```

This pins the installer, not Aseprite. To pick the Aseprite version, use `--ref`.

## How it builds

1. Installs missing packages for your distro.
2. Clones `aseprite/aseprite` and checks out the resolved ref.
3. Reads the required Skia version from `laf/misc/skia-tag.txt`, then builds the download URL the same way Aseprite's own `skia-url.sh` does, and downloads it.
4. Compiles. On Linux this is a direct `cmake` + `ninja` call using the flags INSTALL.md documents for Linux, notably `-stdlib=libstdc++`, which the prebuilt Skia needs to link correctly. On macOS it uses Aseprite's own `build.sh --auto`, since that platform doesn't have the stdlib mismatch problem, and upstream's script tracks Xcode/SDK changes better than a hardcoded flag list would. `--debug` builds use `cmake` and `ninja` directly there, because `--auto` only does release builds.
5. Copies the binary into a versioned directory and links it in. On macOS that link is a small wrapper script, so Aseprite can find its `data` folder, and the app is moved to `~/Applications` with its icons. An `Aseprite.app` there that this installer didn't create is left alone.

## Where things end up

```
~/.local/share/aseprite-installer/
├── versions/<ref>/  built binary + data of the current version
└── installed-ref     which one is currently linked
~/.local/bin/aseprite  link to the current version
~/.local/share/applications/aseprite.desktop  Linux launcher
~/Applications/Aseprite.app     macOS app
```

After a successful install the source, build files, Skia download, older versions and log are removed, so every update downloads and builds from the start. If a build fails, those files are left for the next try and your installed version isn't touched.

## Uninstalling

```sh
./uninstall.sh            # remove the binary, symlink, launcher or app
./uninstall.sh --purge    # also wipe what a failed build left behind
```

If you installed with curl you won't have `uninstall.sh`, so use the same one-liner with `--uninstall`:

```sh
curl -fsSL https://othmanelfadil.github.io/aseprite-installer/get.sh | bash -s -- --uninstall
```

## Troubleshooting

- **The build failed:** the last lines of the log are printed when a build fails. The full output is in `~/.local/share/aseprite-installer/install.log`, and `--verbose` shows it live.
- **`aseprite: command not found`:** the installer warns if `~/.local/bin` isn't on your `PATH`, and prints the line to add.
- **Something looks broken after an update:** run with `--reinstall`.

## License

The scripts here are MIT, see [LICENSE](LICENSE). Aseprite itself has its
own license, see "Is this actually allowed?" above.