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

python3 - "$PACKAGES_DIR/scripts/properties.sh" "$PACKAGES_DIR/x11-packages/foot/build.sh" <<'PY'
from pathlib import Path
import sys

properties = Path(sys.argv[1])
properties_text = properties.read_text()
replacements = {
    'TERMUX_APP__PACKAGE_NAME="com.termux"':
        'TERMUX_APP__PACKAGE_NAME="com.termux.test"',
    'TERMUX_APP__NAME="$TERMUX__NAME"':
        'TERMUX_APP__NAME="Termux Test"',
}

for old, new in replacements.items():
    if properties_text.count(old) != 1:
        raise SystemExit(f"Expected exactly one occurrence of {old!r} in {properties}")
    properties_text = properties_text.replace(old, new)

properties.write_text(properties_text)

foot_build = Path(sys.argv[2])
foot_text = foot_build.read_text()
# Codeberg regenerated this archive after the pinned package revision was created.
old_checksum = "TERMUX_PKG_SHA256=b93b196a3fbab86678c54be627557bdc7b1fc8042d99b14c4a74b149f60bcd52"
new_checksum = "TERMUX_PKG_SHA256=18044ce49099b01ca1db3c6b1b23300fdaa23848577835a72ec9481f9713b4fe"
if foot_text.count(old_checksum) != 1:
    raise SystemExit(f"Expected exactly one pinned foot checksum in {foot_build}")
foot_build.write_text(foot_text.replace(old_checksum, new_checksum))
PY

if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
  printf 'ERROR: ANDROID_NDK_HOME must point to an installed Android NDK.\n' >&2
  exit 1
fi

cp -a -- "$ANDROID_NDK_HOME" "$PACKAGES_DIR/android-ndk-r27c"

(
  cd "$PACKAGES_DIR"
  ./scripts/run-docker.sh bash -c '
    set -euo pipefail
    expected_revision=27.2.12479018

    echo "Package-builder OS information:"
    if command -v lsb_release >/dev/null 2>&1; then
      lsb_release -a
    elif [[ -r /etc/os-release ]]; then
      cat /etc/os-release
    fi

    echo "Available Python executables:"
    command -v python3 || true
    python3 --version 2>&1 || true
    command -v python3.12 || true

    if [[ ! -x /usr/bin/python3.12 ]]; then
      sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        software-properties-common
      sudo add-apt-repository -y ppa:deadsnakes/ppa
      sudo apt-get update
      sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        python3.12 python3.12-venv python3.12-dev
    fi

    if [[ ! -x /usr/bin/python3.12 ]]; then
      echo "ERROR: python3.12 is still unavailable after package installation." >&2
      exit 1
    fi
    /usr/bin/python3.12 --version

    ndk_dir=""
    for candidate in "${NDK:-}" "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}" \
      "${HOME:-/home/builder}/lib/android-ndk-r27c" \
      /home/builder/termux-packages/android-ndk-r27c \
      /opt/android-ndk-r27c /opt/android-ndk \
      /usr/local/lib/android/sdk/ndk/27.2.12479018 \
      /usr/local/lib/android/sdk/ndk/* \
      /opt/android-sdk/ndk/27.2.12479018 \
      /opt/android-sdk/ndk/*; do
      if [[ -d "$candidate" ]]; then
        ndk_dir="$(cd -- "$candidate" && pwd -P)"
        break
      fi
    done

    if [[ -z "$ndk_dir" ]]; then
      echo "ERROR: Android NDK r27c not found in the package-builder container." >&2
      echo "Checked NDK/ANDROID_NDK_HOME/ANDROID_NDK_ROOT and standard SDK locations." >&2
      exit 1
    fi

    if [[ ! -r "$ndk_dir/source.properties" ]]; then
      echo "ERROR: NDK directory has no readable source.properties: $ndk_dir" >&2
      exit 1
    fi
    ndk_revision="$(sed -n "s/^Pkg.Revision = //p" "$ndk_dir/source.properties" | head -n 1)"
    if [[ "$ndk_revision" != "$expected_revision" ]]; then
      echo "ERROR: Expected Android NDK r27c ($expected_revision), found ${ndk_revision:-unknown} at $ndk_dir" >&2
      exit 1
    fi

    arm64_clang="$ndk_dir/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android21-clang"
    if [[ ! -x "$arm64_clang" ]]; then
      echo "ERROR: NDK r27c is missing the arm64-v8a compiler: $arm64_clang" >&2
      exit 1
    fi

    export NDK="$ndk_dir"
    export ANDROID_NDK_HOME="$ndk_dir"
    export ANDROID_NDK_ROOT="$ndk_dir"
    printf "Android NDK directory: %s\nAndroid NDK revision: %s\n" "$NDK" "$ndk_revision"

    exec ./scripts/build-bootstraps.sh --architectures aarch64
  '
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
