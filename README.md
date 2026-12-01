# Antigravity IDE Updater for Linux

A Bash-based updater for Google Antigravity IDE on Linux x86_64.

## Features
- Retrieves official release metadata.
- Detects the installed IDE version.
- Compares installed and latest versions.
- Downloads only when an update is required.
- Validates downloaded archives before installation.
- Uses staging and backup directories.
- Supports rollback if installation fails.
- Provides a read-only version check.

## Requirements
- Linux x86_64
- Bash
- curl
- Python 3
- tar
- sudo privileges

## Installation

```bash
git clone https://github.com/YOUR_USERNAME/antigravity-ide-updater-linux.git
cd antigravity-ide-updater-linux
chmod +x agy-ide-updater-linux.sh
```

Optional: symlink so you can run it from anywhere:

```bash
ln -s ~/scripts/agy-ide-updater-linux/agy-ide-updater-linux.sh ~/agy-ide-updater
```

## Usage

```bash
./agy-ide-updater-linux.sh --check   # check version only, no download
./agy-ide-updater-linux.sh           # download & install update (asks for sudo)
./agy-ide-updater-linux.sh --help    # show options
```

## How It Works

1. Check tools exist.
2. Read your version from `/opt/antigravity/resources/app/product.json` (`ideVersion`).
3. Ask Google what latest version is (`antigravity-ide-auto-updater-974169037036.us-central1.run.app/releases`).
4. Same version? Stop. Do nothing.
5. Newer version? Download archive from Google (`edgedl.me.gvt1.com`).
6. Check archive not broken, weird, or sneaky.
7. Extract to temp folder. Fix file and Chrome sandbox permissions.
8. Move old IDE to temp backup. Put new IDE in `/opt/antigravity`.
9. Something break? Put old IDE back.
10. Check new IDE looks good. Done.

## Security Considerations

- Needs `sudo` to write to `/opt/antigravity` — don't run the whole script as root.
- Pulls metadata and archives from Google endpoints; inspect the script before running.
- Validates archive structure and version, **not** cryptographic signatures.
- Backs up your old install before swapping, but rollback isn't magic against disk failure.

## Troubleshooting

- **"Not installed"**: Expects IDE at `/opt/antigravity` with `resources/app/product.json`.
- **Metadata/download fails**: Check internet/firewall, or test with `curl -I https://antigravity.google/releases?platform=linux`.
- **Validation fails**: Corrupt/unexpected archive — don't bypass it, retry or open an issue.
- **Permission denied**: Run `chmod +x agy-ide-updater-linux.sh` and make sure `sudo` works.
- **Chrome sandbox error**:
  ```bash
  sudo chown root:root /opt/antigravity/chrome-sandbox
  sudo chmod 4755 /opt/antigravity/chrome-sandbox
  ```
- **Install fails mid-way**: Script tries to restore the old version; check before retrying and open an issue with the output.
- **Check script syntax**: `bash -n agy-ide-updater-linux.sh`.

## Disclaimer

Independent community project — not affiliated with, endorsed by, or supported by Google. Antigravity IDE is Google's product. Use at your own risk.
