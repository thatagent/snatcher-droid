#!/bin/sh
# Prepares the files browser builds need to censor images, see .github/BUILDING.md#web
set -e
cd "$(dirname "$0")/.."

# https://www.npmjs.com/package/onnxruntime-web (MIT)
version=1.31.1
checksum=e46787f9b590f87c4cd74cfb7ab1a5b16aabcabc0c6d2be6ff5b6422c2934f8f20d1f235f555d5542e37e6de2ded5b0f75241e4bb366b993d7ad0ef793cd9447

out=web/censor
mkdir -p "$out"
if [ "$(cat "$out/version" 2>/dev/null)" != "$version" ]; then
  archive=$(mktemp)
  curl -fsSL --retry 3 -o "$archive" "https://registry.npmjs.org/onnxruntime-web/-/onnxruntime-web-$version.tgz"
  echo "$checksum  $archive" | sha512sum -c - >/dev/null
  tar -xzf "$archive" -C "$out" --strip-components=2 \
    package/dist/ort.wasm.min.js package/dist/ort-wasm-simd-threaded.mjs package/dist/ort-wasm-simd-threaded.wasm \
    package/dist/ort.webgpu.min.js package/dist/ort-wasm-simd-threaded.asyncify.mjs \
    package/dist/ort-wasm-simd-threaded.asyncify.wasm
  rm "$archive"
  echo "$version" > "$out/version"
fi
dart compile js -O2 --no-source-maps -o "$out/worker.js" lib/src/censor/censor_worker.dart
rm -f "$out/worker.js.deps"
