#!/usr/bin/env bash
#
# agy-ide-updater-linux
# Safely update Google Antigravity IDE on Linux x86_64.
#
# Usage:
#   ./agy-ide-updater-linux.sh --check
#   ./agy-ide-updater-linux.sh
#   ./agy-ide-updater-linux.sh --allow-downgrade
#
set -Eeuo pipefail
umask 022

# -------------------------------------------------------------------
# Configuration
# -------------------------------------------------------------------

RELEASES_URL="https://antigravity-ide-auto-updater-974169037036.us-central1.run.app/releases"
ARCHIVE_BASE="https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable"

INSTALL_DIR="/opt/antigravity"
ARCHIVE_NAME="antigravity-ide.tar.gz"

CHECK_ONLY=0
ALLOW_DOWNGRADE=0

TMP_DIR=""
STAGING_DIR=""
BACKUP_DIR=""

REPLACEMENT_STARTED=0
SUCCESS=0

# -------------------------------------------------------------------
# Arguments
# -------------------------------------------------------------------

usage() {
    cat <<'EOF'
Usage:
  agy-ide-updater-linux.sh [OPTION]

Options:
  --check              Check installed and latest versions without installing.
  --allow-downgrade    Permit installation of an older release.
  -h, --help           Show this help.

The default behaviour refuses downgrades.
EOF
}

while (($#)); do
    case "$1" in
        --check)
            CHECK_ONLY=1
            ;;
        --allow-downgrade)
            ALLOW_DOWNGRADE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if (( CHECK_ONLY && ALLOW_DOWNGRADE )); then
    echo "--allow-downgrade is not applicable to --check." >&2
    exit 2
fi

# -------------------------------------------------------------------
# Logging
# -------------------------------------------------------------------

log() {
    printf '\n\033[1;34m==>\033[0m %s\n' "$*"
}

warn() {
    printf '\n\033[1;33mWARNING:\033[0m %s\n' "$*" >&2
}

error() {
    printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2
}

# -------------------------------------------------------------------
# Cleanup and rollback
# -------------------------------------------------------------------

cleanup() {
    local status=$?
    local rollback_ok=1

    trap - EXIT
    set +e

    # Remove temporary download and workspace.
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf -- "$TMP_DIR"
    fi

    # Remove incomplete staging directory.
    if [[ -n "$STAGING_DIR" ]] && sudo test -d "$STAGING_DIR"; then
        sudo rm -rf -- "$STAGING_DIR"
    fi

    if (( status != 0 && SUCCESS == 0 && REPLACEMENT_STARTED == 1 )); then
        error "Update failed. Attempting rollback..."

        if [[ -n "$BACKUP_DIR" ]] && sudo test -d "$BACKUP_DIR"; then

            # Never delete the backup. Restore it only after removing
            # the incomplete replacement.
            if sudo test -e "$INSTALL_DIR"; then
                if ! sudo rm -rf -- "$INSTALL_DIR"; then
                    error "Could not remove incomplete installation."
                    rollback_ok=0
                fi
            fi

            if (( rollback_ok == 1 )); then
                if sudo mv -- "$BACKUP_DIR" "$INSTALL_DIR"; then
                    log "Previous installation restored."
                    BACKUP_DIR=""
                else
                    error "Rollback failed. Your backup remains at:"
                    echo "$BACKUP_DIR" >&2
                    rollback_ok=0
                fi
            else
                error "Your previous installation remains backed up at:"
                echo "$BACKUP_DIR" >&2
            fi

        elif (( REPLACEMENT_STARTED == 1 )); then
            # There was no previous installation.
            if sudo test -e "$INSTALL_DIR"; then
                if sudo rm -rf -- "$INSTALL_DIR"; then
                    log "Incomplete installation removed."
                else
                    error "Could not remove incomplete installation."
                    rollback_ok=0
                fi
            fi
        fi

        if (( rollback_ok == 0 )); then
            error "Manual recovery may be required."
        fi

    elif (( SUCCESS == 1 )); then

        # Backup cleanup happens only after successful verification.
        if [[ -n "$BACKUP_DIR" ]] && sudo test -d "$BACKUP_DIR"; then
            if sudo rm -rf -- "$BACKUP_DIR"; then
                log "Previous installation backup removed."
            else
                warn "Could not remove backup: $BACKUP_DIR"
            fi
        fi
    fi

    exit "$status"
}

trap cleanup EXIT

# -------------------------------------------------------------------
# Preflight checks
# -------------------------------------------------------------------

log "Checking system requirements..."

if [[ "$(uname -m)" != "x86_64" ]]; then
    error "This updater supports Linux x86_64 only."
    exit 1
fi

for cmd in curl python3 sudo tar stat mktemp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        error "Missing required dependency: $cmd"
        exit 1
    fi
done

if [[ -L "$INSTALL_DIR" ]]; then
    error "$INSTALL_DIR is a symbolic link. Refusing to continue."
    exit 1
fi

if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then
    error "$INSTALL_DIR exists but is not a directory."
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/agy-updater.XXXXXXXX")"

# -------------------------------------------------------------------
# Read installed version
# -------------------------------------------------------------------

INSTALLED_VERSION=""

if [[ -d "$INSTALL_DIR" ]]; then
    PRODUCT_JSON="$INSTALL_DIR/resources/app/product.json"

    if [[ ! -f "$PRODUCT_JSON" || -L "$PRODUCT_JSON" ]]; then
        error "Cannot safely identify the installed IDE version."
        error "Expected a regular file at: $PRODUCT_JSON"
        exit 1
    fi

    INSTALLED_VERSION="$(
        python3 - "$PRODUCT_JSON" <<'PY'
import json
import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
except Exception as exc:
    raise SystemExit(f"Could not read installed product.json: {exc}")

version = data.get("ideVersion")

if not isinstance(version, str) or not re.fullmatch(r"\d+(?:\.\d+)*", version):
    raise SystemExit("Installed product.json has no valid ideVersion.")

print(version)
PY
    )"

    log "Installed Antigravity IDE version: $INSTALLED_VERSION"
else
    log "No existing Antigravity installation detected."
fi

# -------------------------------------------------------------------
# Discover latest stable IDE release
# -------------------------------------------------------------------

log "Fetching Antigravity IDE release metadata..."

curl -fsSL \
    --retry 3 \
    --retry-delay 2 \
    --connect-timeout 20 \
    --max-time 60 \
    "$RELEASES_URL" \
    -o "$TMP_DIR/releases.json"

RELEASE_INFO="$(
    python3 - "$TMP_DIR/releases.json" <<'PY'
import json
import re
import sys

def version_key(value):
    return tuple(int(part) for part in value.split("."))

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
except Exception as exc:
    raise SystemExit(f"Could not parse release metadata: {exc}")

if isinstance(data, dict):
    data = data.get("versions")

if not isinstance(data, list) or not data:
    raise SystemExit("Release feed did not contain a non-empty release list.")

valid = []

for item in data:
    if not isinstance(item, dict):
        continue

    version = item.get("version")
    execution_id = item.get("execution_id")

    if not isinstance(version, str):
        continue

    if not re.fullmatch(r"\d+(?:\.\d+)*", version):
        continue

    if not isinstance(execution_id, (str, int)):
        continue

    execution_id = str(execution_id)

    if not re.fullmatch(r"\d+", execution_id):
        continue

    valid.append((version, execution_id))

if not valid:
    raise SystemExit("No valid stable IDE releases found in the feed.")

# Do not assume that the API returns releases in version order.
valid.sort(key=lambda item: version_key(item[0]), reverse=True)

version, execution_id = valid[0]

print(f"{version}\t{execution_id}")
PY
)"

IFS=$'\t' read -r LATEST_VERSION EXECUTION_ID <<< "$RELEASE_INFO"

if [[ -z "$LATEST_VERSION" || -z "$EXECUTION_ID" ]]; then
    error "Could not identify the latest IDE release."
    exit 1
fi

DOWNLOAD_URL="$ARCHIVE_BASE/$LATEST_VERSION-$EXECUTION_ID/linux-x64/Antigravity%20IDE.tar.gz"

log "Latest available version: $LATEST_VERSION"

# -------------------------------------------------------------------
# Compare versions
# -------------------------------------------------------------------

VERSION_COMPARISON=1

if [[ -n "$INSTALLED_VERSION" ]]; then
    VERSION_COMPARISON="$(
        python3 - "$INSTALLED_VERSION" "$LATEST_VERSION" <<'PY'
import sys

def key(value):
    return tuple(int(part) for part in value.split("."))

a = key(sys.argv[1])
b = key(sys.argv[2])

length = max(len(a), len(b))
a += (0,) * (length - len(a))
b += (0,) * (length - len(b))

print((a > b) - (a < b))
PY
    )"

    case "$VERSION_COMPARISON" in
        0)
            log "Antigravity IDE is already up to date."
            echo "Installed version: $INSTALLED_VERSION"
            echo "Latest version:    $LATEST_VERSION"
            exit 0
            ;;
        1)
            error "The release feed is older than the installed version."
            error "Installed: $INSTALLED_VERSION"
            error "Feed:      $LATEST_VERSION"
            error "Refusing to downgrade based on potentially stale metadata."
            exit 1
            ;;
        -1)
            log "An update is available: $INSTALLED_VERSION -> $LATEST_VERSION"
            ;;
        *)
            error "Unexpected version comparison result."
            exit 1
            ;;
    esac
fi

if (( CHECK_ONLY == 1 )); then
    echo
    if [[ -n "$INSTALLED_VERSION" ]]; then
        echo "Installed version : $INSTALLED_VERSION"
    else
        echo "Installed version : Not installed"
    fi
    echo "Latest version    : $LATEST_VERSION"
    echo "Release status    : Update available"
    echo "Download URL      : $DOWNLOAD_URL"
    echo
    log "Check complete. No installation changes were made."
    exit 0
fi

if [[ -n "$INSTALLED_VERSION" ]] &&
   (( VERSION_COMPARISON == 1 )) &&
   (( ALLOW_DOWNGRADE == 0 )); then
    error "Downgrades are disabled by default."
    exit 1
fi

# -------------------------------------------------------------------
# Installation preflight
# -------------------------------------------------------------------

log "Obtaining administrator privileges..."

sudo -v

# -------------------------------------------------------------------
# Download
# -------------------------------------------------------------------

log "Downloading Antigravity IDE $LATEST_VERSION..."

ARCHIVE="$TMP_DIR/$ARCHIVE_NAME"

curl -fL \
    --retry 3 \
    --retry-delay 2 \
    --connect-timeout 20 \
    --max-time 1800 \
    --proto '=https' \
    --proto-redir '=https' \
    "$DOWNLOAD_URL" \
    -o "$ARCHIVE"

if [[ ! -s "$ARCHIVE" ]]; then
    error "Downloaded archive is empty."
    exit 1
fi

# -------------------------------------------------------------------
# Archive validation and embedded version verification
# -------------------------------------------------------------------

log "Validating archive integrity and contents..."

tar -tzf "$ARCHIVE" >/dev/null

ARCHIVE_VERSION="$(
    python3 - "$ARCHIVE" <<'PY'
import json
import re
import sys
import tarfile

EXPECTED_ROOT = "Antigravity IDE"
PRODUCT_PATH = f"{EXPECTED_ROOT}/resources/app/product.json"
EXECUTABLE_PATH = f"{EXPECTED_ROOT}/antigravity-ide"
SANDBOX_PATH = f"{EXPECTED_ROOT}/chrome-sandbox"

seen = set()
found_executable = False
found_sandbox = False
product_version = None

try:
    archive = tarfile.open(sys.argv[1], "r:gz")
except Exception as exc:
    raise SystemExit(f"Cannot open archive: {exc}")

with archive:
    for item in archive:
        name = item.name

        while name.startswith("./"):
            name = name[2:]

        name = name.rstrip("/")

        if not name:
            raise SystemExit("Empty archive entry detected.")

        parts = name.split("/")

        if (
            name.startswith("/")
            or "\\" in name
            or parts[0] != EXPECTED_ROOT
            or any(part in ("", ".", "..") for part in parts)
        ):
            raise SystemExit(f"Unsafe archive path: {item.name}")

        if name in seen:
            raise SystemExit(f"Duplicate archive entry: {name}")

        seen.add(name)

        # Reject symbolic links, hard links and special files.
        if item.issym() or item.islnk():
            raise SystemExit(f"Archive links are not permitted: {name}")

        if not (item.isfile() or item.isdir()):
            raise SystemExit(f"Unsupported archive entry: {name}")

        if name == EXECUTABLE_PATH:
            found_executable = item.isfile()

        if name == SANDBOX_PATH:
            found_sandbox = item.isfile()

        if name == PRODUCT_PATH:
            if not item.isfile():
                raise SystemExit("Archive product.json is not a regular file.")

            if item.size > 2 * 1024 * 1024:
                raise SystemExit("Archive product.json is unexpectedly large.")

            stream = archive.extractfile(item)

            if stream is None:
                raise SystemExit("Could not read archive product.json.")

            try:
                metadata = json.load(stream)
            except Exception as exc:
                raise SystemExit(f"Invalid archive product.json: {exc}")

            product_version = metadata.get("ideVersion")

if not found_executable:
    raise SystemExit("Archive is missing antigravity-ide.")

if not found_sandbox:
    raise SystemExit("Archive is missing chrome-sandbox.")

if not isinstance(product_version, str):
    raise SystemExit("Archive product.json has no ideVersion.")

if not re.fullmatch(r"\d+(?:\.\d+)*", product_version):
    raise SystemExit("Archive contains an invalid ideVersion.")

print(product_version)
PY
)"

if [[ "$ARCHIVE_VERSION" != "$LATEST_VERSION" ]]; then
    error "Downloaded archive version does not match release metadata."
    error "Feed version:    $LATEST_VERSION"
    error "Archive version: $ARCHIVE_VERSION"
    exit 1
fi

log "Archive validated. Embedded IDE version: $ARCHIVE_VERSION"

# -------------------------------------------------------------------
# Staged extraction
# -------------------------------------------------------------------

log "Preparing staging directory..."

STAGING_DIR="$(sudo mktemp -d /opt/.antigravity-new.XXXXXXXX)"

log "Extracting archive..."

sudo tar -xzf "$ARCHIVE" \
    -C "$STAGING_DIR" \
    --strip-components=1 \
    --no-same-owner \
    --no-same-permissions

# Verify the extracted metadata independently.
EXTRACTED_VERSION="$(
    sudo python3 - "$STAGING_DIR/resources/app/product.json" <<'PY'
import json
import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
except Exception as exc:
    raise SystemExit(f"Cannot read staged product.json: {exc}")

version = data.get("ideVersion")

if not isinstance(version, str) or not re.fullmatch(r"\d+(?:\.\d+)*", version):
    raise SystemExit("Staged installation has an invalid ideVersion.")

print(version)
PY
)"

if [[ "$EXTRACTED_VERSION" != "$LATEST_VERSION" ]]; then
    error "Staged installation version does not match the expected release."
    exit 1
fi

if ! sudo test -f "$STAGING_DIR/antigravity-ide" ||
   ! sudo test -f "$STAGING_DIR/chrome-sandbox"; then
    error "Required installation files are missing."
    exit 1
fi

# -------------------------------------------------------------------
# Permissions
# -------------------------------------------------------------------

log "Applying required permissions..."

sudo chown root:root "$STAGING_DIR/chrome-sandbox"
sudo chmod 4755 "$STAGING_DIR/chrome-sandbox"

sudo chmod 755 "$STAGING_DIR"
sudo chmod 755 "$STAGING_DIR/antigravity-ide"

# -------------------------------------------------------------------
# Replace existing installation
# -------------------------------------------------------------------

log "Preparing installation replacement..."

if sudo test -e "$INSTALL_DIR"; then
    BACKUP_DIR="$(sudo mktemp -d /opt/.antigravity-backup.XXXXXXXX)"
    sudo rmdir "$BACKUP_DIR"

    log "Moving existing installation to backup..."

    sudo mv -- "$INSTALL_DIR" "$BACKUP_DIR"
fi

# From this point, any failure must trigger rollback or cleanup.
REPLACEMENT_STARTED=1

log "Installing Antigravity IDE $LATEST_VERSION..."

sudo mv -- "$STAGING_DIR" "$INSTALL_DIR"
STAGING_DIR=""

# -------------------------------------------------------------------
# Final verification
# -------------------------------------------------------------------

log "Verifying installed version and permissions..."

if [[ ! -x "$INSTALL_DIR/antigravity-ide" ]]; then
    error "IDE executable is missing or not executable."
    exit 1
fi

if [[ ! -x "$INSTALL_DIR/chrome-sandbox" ]]; then
    error "Chrome sandbox is missing or not executable."
    exit 1
fi

if [[ "$(stat -c '%u:%g' "$INSTALL_DIR/chrome-sandbox")" != "0:0" ]]; then
    error "Chrome sandbox ownership is incorrect."
    exit 1
fi

if [[ "$(stat -c '%a' "$INSTALL_DIR/chrome-sandbox")" != "4755" ]]; then
    error "Chrome sandbox permissions are incorrect."
    exit 1
fi

FINAL_VERSION="$(
    python3 - "$INSTALL_DIR/resources/app/product.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as f:
    print(json.load(f).get("ideVersion", ""))
PY
)"

if [[ "$FINAL_VERSION" != "$LATEST_VERSION" ]]; then
    error "Final installation version verification failed."
    exit 1
fi

# -------------------------------------------------------------------
# Completion
# -------------------------------------------------------------------

echo
log "Antigravity IDE updated successfully!"
echo
echo "Installed version : $FINAL_VERSION"
echo "Installation     : $INSTALL_DIR"
echo "Executable       : $INSTALL_DIR/antigravity-ide"
echo "Chrome sandbox   : $INSTALL_DIR/chrome-sandbox"
echo
echo "Temporary download will be removed automatically."

# Set success only after all installation checks and output complete.
SUCCESS=1

exit 0
