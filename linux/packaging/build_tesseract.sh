#!/bin/sh
# Builds the Tesseract that ships inside the Linux app: one libtesseract.so with
# Leptonica linked in, and no network (curl), archive, TIFF or image-codec code.
# Line images stay in memory (TESSERACT_IMAGEDATA_AS_PIX) instead of being
# encoded as PNG for every text line, which without codecs only warned and slowed.
# CardKeep hands it raw pixels, so none of that is needed, and leaving it out
# keeps the app from carrying its own copy of OpenSSL and friends.
#
#   linux/packaging/build_tesseract.sh OUT_DIR
#
# Writes OUT_DIR/libtesseract.so.5 and OUT_DIR/tessdata/eng.traineddata.
# Needs git, cmake, ninja and a C++ compiler. Takes a few minutes; CI caches OUT_DIR.
set -eu

out=$(mkdir -p "$1" && cd "$1" && pwd)
work=${TMPDIR:-/tmp}/cardkeep-tesseract-build
leptonica_tag=1.85.0
tesseract_tag=5.5.1
# tessdata_fast English, pinned: small (4 MB) and the model Tesseract 5 reads fastest.
tessdata_commit=87416418657359cb625c412a48b6e1d6d41c29bd
tessdata_sha256=7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2

rm -rf "$work" && mkdir -p "$work" && cd "$work"
git clone -q --depth 1 -b "$leptonica_tag" https://github.com/DanBloomberg/leptonica.git leptonica
git clone -q --depth 1 -b "$tesseract_tag" https://github.com/tesseract-ocr/tesseract.git tesseract

cmake -S leptonica -B lept-build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$work/lept" -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DSW_BUILD=OFF -DBUILD_PROG=OFF -DENABLE_ZLIB=OFF -DENABLE_PNG=OFF -DENABLE_GIF=OFF -DENABLE_JPEG=OFF \
  -DENABLE_TIFF=OFF -DENABLE_WEBP=OFF -DENABLE_OPENJPEG=OFF >/dev/null
cmake --build lept-build >/dev/null
cmake --install lept-build >/dev/null

cmake -S tesseract -B tess-build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$work/tess" -DBUILD_SHARED_LIBS=ON -DSW_BUILD=OFF \
  -DLeptonica_DIR="$work/lept/lib/cmake/leptonica" \
  -DBUILD_TRAINING_TOOLS=OFF -DBUILD_TESTS=OFF -DDISABLE_CURL=ON -DDISABLE_ARCHIVE=ON -DDISABLE_TIFF=ON \
  -DGRAPHICS_DISABLED=ON -DOPENMP_BUILD=OFF -DINSTALL_CONFIGS=OFF -DENABLE_NATIVE=OFF \
  -DCMAKE_CXX_FLAGS="-DTESSERACT_IMAGEDATA_AS_PIX" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--as-needed" >/dev/null
cmake --build tess-build --target libtesseract >/dev/null

lib=$(find tess-build -maxdepth 2 -name 'libtesseract.so.*.*.*' | head -n 1)
[ -n "$lib" ] || { echo "libtesseract was not built" >&2; exit 1; }
cp "$lib" "$out/libtesseract.so.5"
strip --strip-unneeded "$out/libtesseract.so.5"

mkdir -p "$out/tessdata"
git clone -q --filter=blob:none --no-checkout https://github.com/tesseract-ocr/tessdata_fast.git tessdata
git -C tessdata checkout -q "$tessdata_commit" -- eng.traineddata
cp tessdata/eng.traineddata "$out/tessdata/eng.traineddata"
echo "$tessdata_sha256  $out/tessdata/eng.traineddata" | sha256sum -c - >/dev/null

echo "Built $out/libtesseract.so.5 ($(du -h "$out/libtesseract.so.5" | cut -f1)), needs:"
ldd "$out/libtesseract.so.5" | awk '{print "  " $1}'
rm -rf "$work"
