#!/bin/sh
# Builds the speech-to-text program (whisper.cpp) as one self-contained file
# that the app carries inside itself, so nobody has to install it.
# Output: build/whisper/whisper-cli
set -e
cd "$(dirname "$0")/.."
VERSION="v1.9.6"
SRC=".build/whisper.cpp"
OUT="build/whisper"
if [ -x "$OUT/whisper-cli" ] && [ "$(cat "$OUT/VERSION" 2>/dev/null)" = "$VERSION" ]; then
  echo "whisper-cli $VERSION already built"
  exit 0
fi
command -v cmake >/dev/null || { echo "cmake is needed to build the speech program (brew install cmake)"; exit 1; }
if [ ! -d "$SRC" ]; then
  git clone --quiet --depth 1 --branch "$VERSION" https://github.com/ggml-org/whisper.cpp "$SRC"
fi
cmake -S "$SRC" -B "$SRC/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_SERVER=OFF \
  -DWHISPER_SDL2=OFF >/dev/null
cmake --build "$SRC/build" --target whisper-cli --config Release -j >/dev/null
mkdir -p "$OUT"
cp "$SRC/build/bin/whisper-cli" "$OUT/whisper-cli"
cp "$SRC/LICENSE" "$OUT/LICENSE-whisper.cpp"
echo "$VERSION" > "$OUT/VERSION"
echo "Built $OUT/whisper-cli ($VERSION)"
