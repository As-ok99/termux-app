#!/usr/bin/env bash
set -euo pipefail

readonly PACKAGES_REVISION="5a6d1c1eb868795dce83a6c269387b9f82d21805"
readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly APP_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
readonly WORK_DIR="$(mktemp -d)"
readonly PACKAGES_DIR="$WORK_DIR/termux-packages"
readonly BOOTSTRAP_PATH="$PACKAGES_DIR/bootstrap-aarch64.zip"

cleanup() {
  rm -rf -- "$WORK_DIR"
  docker rm -f termux-package-builder >/dev/null 2>&1 || true
}
trap cleanup EXIT

git clone --filter=blob:none https://github.com/termux/termux-packages.git "$PACKAGES_DIR"
git -C "$PACKAGES_DIR" checkout --detach "$PACKAGES_REVISION"

python3 - "$PACKAGES_DIR/scripts/properties.sh" <<'PY'
from pathlib import Path
import sys

properties = Path(sys.argv[1])
text = properties.read_text()
replacements = {
    'TERMUX_APP__PACKAGE_NAME="com.termux"':
        'TERMUX_APP__PACKAGE_NAME="com.termux.test"',
    'TERMUX_APP__NAME="$TERMUX__NAME"':
        'TERMUX_APP__NAME="Termux Test"',
}

for old, new in replacements.items():
    if text.count(old) != 1:
        raise SystemExit(f"Expected exactly one occurrence of {old!r} in {properties}")
    text = text.replace(old, new)

properties.write_text(text)
PY

(
  cd "$PACKAGES_DIR"
  ./scripts/run-docker.sh ./scripts/build-bootstraps.sh --architectures aarch64
)

if [[ ! -s "$BOOTSTRAP_PATH" ]]; then
  printf 'ERROR: bootstrap build did not create %s\n' "$BOOTSTRAP_PATH" >&2
  exit 1
fi

if ! unzip -Z1 "$BOOTSTRAP_PATH" | grep -Fxq 'bin/bash'; then
  printf 'ERROR: generated bootstrap is missing bin/bash\n' >&2
  exit 1
fi

if ! unzip -p "$BOOTSTRAP_PATH" bin/bash | strings | grep -Fq '/data/data/com.termux.test/files/usr'; then
  printf 'ERROR: generated bash does not contain the Termux Test prefix\n' >&2
  exit 1
fi

install -D "$BOOTSTRAP_PATH" "$APP_ROOT/app/src/main/cpp/bootstrap-aarch64.zip"
printf 'Custom aarch64 bootstrap installed for /data/data/com.termux.test/files/usr\n'
