#!/usr/bin/env bash
# Build an armv7 wheel for skia-pathops.
#
# Usage: build_skia_pathops.sh <PKG> <PIP_EXTRA_ARGS...>
#   e.g. build_skia_pathops.sh 'skia-pathops==0.9.2'
#
# Runs inside the armv7 build-env container (see docker/build-env.Dockerfile).
# Output wheel(s) go to /output.
#
# Why not just `pip wheel skia-pathops`? The sdist bundles Skia's
# bin/fetch-gn, which maps platform.machine() through
# {'aarch64': 'arm64', 'amd64': 'amd64', 'arm64': 'arm64', 'x86_64': 'amd64'}
# and KeyErrors on 'armv7l'. There is also no linux-arm GN package on
# Chrome infra (404), so patching the mapping to 'arm' cannot work.
# Instead we copy the system `gn` (Debian generate-ninja package, native
# armv7) into Skia's bin/ and build with --no-fetch-gn, so build_skia.py
# never calls fetch-gn at all.
set -euo pipefail

PKG="$1"
shift || true

VER="${PKG#skia-pathops==}"
SRC_DIR="/tmp/skia-pathops-src"

echo "Building $PKG (version $VER) against system gn: $(command -v gn)"

# Clean slate in case the container is ever reused.
rm -rf "$SRC_DIR"
mkdir -p "$SRC_DIR"

# Download the sdist and extract it. Note the tarball's top-level dir
# uses an underscore (skia_pathops-<ver>), not a hyphen.
pip download --no-deps --dest "$SRC_DIR" "$PKG"
tar -xzf "$SRC_DIR"/skia_pathops-"$VER".tar.gz -C "$SRC_DIR"
SRC_PACKAGE="$(find "$SRC_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
if [ -z "$SRC_PACKAGE" ] || [ ! -f "$SRC_PACKAGE/setup.py" ]; then
  echo "ERROR: could not find extracted sdist under $SRC_DIR" >&2
  ls -la "$SRC_DIR" >&2
  exit 1
fi
cd "$SRC_PACKAGE"

# Install a native armv7 `gn` where fetch-gn would have put it.
# build_skia.py then uses it directly via --no-fetch-gn (see setup.py:
# it never passes --target-cpu on Linux, so GN builds for the host armv7
# automatically).
GN_DEST="src/cpp/skia-builder/skia/bin/gn"
cp "$(command -v gn)" "$GN_DEST"
chmod +x "$GN_DEST"
"$GN_DEST" --version

# Build the wheel. Passing --no-fetch-gn through BUILD env is not
# possible, so invoke build_skia.py --no-fetch-gn is unnecessary here:
# setup.py calls build_skia.py with --no-sync-deps only, which still
# triggers fetch-gn. To skip it, place our gn at bin/gn AND additionally
# make fetch-gn a no-op success when bin/gn already exists.
cat > src/cpp/skia-builder/skia/bin/fetch-gn <<'EOF'
#!/usr/bin/env python3
# Patched for armv7: a native gn is already present at bin/gn (copied from
# the system generate-ninja package). Upstream fetch-gn KeyErrors on
# armv7l and there is no linux-arm GN CIPD package, so do nothing.
import os, sys
here = os.path.dirname(os.path.abspath(__file__))
if os.path.exists(os.path.join(here, "gn")):
    sys.exit(0)
sys.exit("fetch-gn: no gn binary found next to this script")
EOF
chmod +x src/cpp/skia-builder/skia/bin/fetch-gn

# Build. --no-build-isolation: build deps (setuptools, wheel,
# setuptools_scm, packaging, cython) are expected in the image; install
# them explicitly so this works even if the image pip set changes.
pip install --quiet setuptools wheel setuptools_scm packaging "cython>=3.2.0"
pip wheel . --no-build-isolation -w /output "$@"

cd /
rm -rf "$SRC_DIR"
