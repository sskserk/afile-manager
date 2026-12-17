#!/bin/bash
# Builds Vendor/ArchiveKit.xcframework: the open-source archive libraries of spec 050, compiled as one static
# library for arm64 + x86_64 and linked into the app's own binary (constitution 6.0.0, Principle I exception).
#
#   libarchive 3.8.1 (BSD-2-Clause)  zip, tar and its compressions, cpio, iso, cab, lha, rar / rar5 reading
#   zstd 1.5.7 (BSD)                 tar.zst
#   lz4 1.10.0 (BSD-2-Clause)        tar.lz4 reading
#   xz 5.8.1 (0BSD)                  tar.xz, .xz
#   LZMA SDK 25.01 (public domain)   7z with AES-256 and hidden names, split 7z: its 7z handler behind the
#                                    small C API in scripts/archivekit/sz.h (sz.cpp is the app's own code)
#
# Not used: OpenSSL (CommonCrypto does ZIP AES), libxml2, iconv, lzo, b2; 7-Zip's 7zz program; unRAR.
#
# Usage: scripts/archive-libs.sh            (downloads the pinned sources, checks SHA-256, builds)
#        ARCHIVE_LIBS_SOURCES=/dir scripts/archive-libs.sh   (takes the tarballs from /dir instead; still checked)
# Output: Vendor/ArchiveKit.xcframework and Vendor/Licenses/ (both gitignored; run this before `swift build`).
# Work files: .build/archive-libs/ (removed and made again on each run).
#
# Decision (T003, 2026-12-14): the script, the checksums and the sz sources are checked in; the xcframework is
# built locally (and in CI) by this script, never checked in. Same sources + same toolchain = same library.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/archive-libs"
OUT="$ROOT/Vendor"
SZ_SRC="$ROOT/scripts/archivekit"
ARCHS="${ARCHIVE_LIBS_ARCHS:-arm64 x86_64}"
MIN_MACOS=26.0
JOBS="$(sysctl -n hw.ncpu)"

# The Command Line Tools' linker can't read the macOS 27 SDK on this Mac (plan R3): use Xcode's toolchain.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS

# name|file|url|sha256
SOURCES=(
  "libarchive|libarchive-3.8.1.tar.xz|https://github.com/libarchive/libarchive/releases/download/v3.8.1/libarchive-3.8.1.tar.xz|19f917d42d530f98815ac824d90c7eaf648e9d9a50e4f309c812457ffa5496b5"
  "zstd|zstd-1.5.7.tar.gz|https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz|eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3"
  "lz4|lz4-1.10.0.tar.gz|https://github.com/lz4/lz4/releases/download/v1.10.0/lz4-1.10.0.tar.gz|537512904744b35e232912055ccf8ec66d768639ff3abe5788d90d792ec5f48b"
  "xz|xz-5.8.1.tar.gz|https://github.com/tukaani-project/xz/releases/download/v5.8.1/xz-5.8.1.tar.gz|507825b599356c10dca1cd720c9d0d0c9d5400b9de300af00e4d1ea150795543"
  "lzma|lzma2501.7z|https://www.7-zip.org/a/lzma2501.7z|cbc3babd589d971e45971d787ff100be8aaa5eab15b2694497ec3e447009e1f2"
)

log() { printf '== %s\n' "$*"; }

fetch() {
  mkdir -p "$WORK/dl"
  for row in "${SOURCES[@]}"; do
    IFS='|' read -r name file url sum <<<"$row"
    local dest="$WORK/dl/$file"
    if [ -n "${ARCHIVE_LIBS_SOURCES:-}" ] && [ -f "$ARCHIVE_LIBS_SOURCES/$file" ]; then
      cp "$ARCHIVE_LIBS_SOURCES/$file" "$dest"
    elif [ ! -f "$dest" ]; then
      log "download $file"
      curl -fsSL --proto '=https' -o "$dest" "$url"
    fi
    local got
    got="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [ "$got" != "$sum" ]; then
      echo "SHA-256 mismatch for $file: got $got, want $sum" >&2
      rm -f "$dest"
      exit 1
    fi
  done
}

# Unpacks each source into its own folder for one architecture (configure / make build in place).
unpack() {
  local arch="$1" b="$WORK/build/$1"
  rm -rf "$b"; mkdir -p "$b"
  for row in "${SOURCES[@]}"; do
    IFS='|' read -r name file url sum <<<"$row"
    mkdir -p "$b/$name"
    # macOS's own tar reads .tar.gz, .tar.xz and .7z.
    tar -xf "$WORK/dl/$file" -C "$b/$name"
  done
}

build_arch() {
  local arch="$1" b="$WORK/build/$1" p="$WORK/prefix/$1"
  local host
  case "$arch" in arm64) host=aarch64-apple-darwin ;; x86_64) host=x86_64-apple-darwin ;; *) exit 1 ;; esac
  local cflags="-O2 -arch $arch -isysroot $SDKROOT -mmacosx-version-min=$MIN_MACOS -fPIC"
  export CC="xcrun clang" CXX="xcrun clang++"

  if [ -n "${ARCHIVE_LIBS_SZ_ONLY:-}" ]; then   # developer shortcut: rebuild sz.cpp only, keep the rest
    log "$arch sz only"; build_sz "$arch" "$b/lzma" "$p" "$cflags"; link_arch "$p"; return
  fi
  rm -rf "$p"; mkdir -p "$p/include" "$p/lib"

  log "$arch zstd"
  make -C "$b/zstd/zstd-1.5.7/lib" -j"$JOBS" libzstd.a CFLAGS="$cflags" >/dev/null
  cp "$b/zstd/zstd-1.5.7/lib/libzstd.a" "$p/lib/"
  cp "$b/zstd/zstd-1.5.7/lib/"{zstd.h,zstd_errors.h,zdict.h} "$p/include/"

  log "$arch lz4"
  make -C "$b/lz4/lz4-1.10.0/lib" -j"$JOBS" liblz4.a CFLAGS="$cflags" >/dev/null
  cp "$b/lz4/lz4-1.10.0/lib/liblz4.a" "$p/lib/"
  cp "$b/lz4/lz4-1.10.0/lib/"{lz4.h,lz4hc.h,lz4frame.h} "$p/include/"

  log "$arch xz"
  (cd "$b/xz/xz-5.8.1" && CFLAGS="$cflags" ./configure --host="$host" --prefix="$p" --disable-shared \
      --enable-static --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-lzma-links \
      --disable-scripts --disable-doc --disable-nls >/dev/null && make -j"$JOBS" >/dev/null && make install >/dev/null)

  log "$arch libarchive"
  (cd "$b/libarchive/libarchive-3.8.1" && CFLAGS="$cflags" CPPFLAGS="-I$p/include" LDFLAGS="-L$p/lib" \
      ./configure --host="$host" --prefix="$p" --disable-shared --enable-static --without-openssl \
      --without-xml2 --without-expat --without-lzo2 --without-libb2 --without-iconv --without-mbedtls \
      --without-nettle --disable-bsdtar --disable-bsdcpio --disable-bsdcat --disable-bsdunzip \
      --disable-acl >config.out 2>&1 && make -j"$JOBS" libarchive.la >/dev/null 2>make.err \
      && make install-libLTLIBRARIES install-includeHEADERS >/dev/null)
  for want in HAVE_ZSTD_H HAVE_LZ4_H HAVE_LZMA_H HAVE_BZLIB_H HAVE_ZLIB_H ARCHIVE_CRYPTO_SHA1_LIBSYSTEM; do
    grep -q "define $want 1" "$b/libarchive/libarchive-3.8.1/config.h" || { echo "libarchive: $want missing" >&2; exit 1; }
  done

  log "$arch sz (LZMA SDK 7z handler)"
  build_sz "$arch" "$b/lzma" "$p" "$cflags"

  link_arch "$p"
}

link_arch() {
  local p="$1"
  libtool -static -o "$p/libArchiveKit.a" "$p/sz_all.o" "$p/lib/libarchive.a" "$p/lib/libzstd.a" \
      "$p/lib/liblz4.a" "$p/lib/liblzma.a" 2>/dev/null
}

# The LZMA SDK's 7z handler with LZMA, LZMA2, PPMd, BCJ / BCJ2 / ARM filters, Delta, Copy and 7zAES, plus sz.cpp.
# All objects are joined into one relocatable object so the codec registrations (static initialisers) stay
# together, and every symbol except sz_* is made private to it.
build_sz() {
  local arch="$1" s="$2" p="$3" cflags="$4" o="$WORK/build/$1/sz-obj"
  mkdir -p "$o"
  local defs="-DNDEBUG -D_REENTRANT -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE"
  local c_files="7zCrc 7zCrcOpt 7zStream Aes AesOpt Alloc Bcj2 Bcj2Enc Bra Bra86 BraIA64 CpuArch Delta LzFind
    LzFindMt LzFindOpt Lzma2Dec Lzma2DecMt Lzma2Enc LzmaDec LzmaEnc MtCoder MtDec Ppmd7 Ppmd7Dec Ppmd7Enc Sha256
    Sha256Opt SwapBytes Threads Xz XzCrc64 XzCrc64Opt"
  local cpp_files="Common/CRC Common/CrcReg Common/IntToString Common/LzFindPrepare Common/MyString
    Common/MyVector Common/MyWindows Common/Sha256Prepare Common/Sha256Reg Common/StringConvert
    Common/StringToInt Common/UTFConvert Common/Wildcard Common/XzCrc64Init Common/XzCrc64Reg
    Windows/FileDir Windows/FileFind Windows/FileIO Windows/FileName Windows/PropVariant
    Windows/PropVariantConv Windows/System Windows/TimeUtils
    7zip/Common/CreateCoder 7zip/Common/CWrappers 7zip/Common/FileStreams 7zip/Common/InBuffer
    7zip/Common/InOutTempBuffer 7zip/Common/FilterCoder 7zip/Common/LimitedStreams 7zip/Common/MethodId
    7zip/Common/MethodProps 7zip/Common/OutBuffer 7zip/Common/ProgressUtils 7zip/Common/PropId
    7zip/Common/StreamBinder 7zip/Common/StreamObjects 7zip/Common/StreamUtils 7zip/Common/UniqBlocks
    7zip/Common/VirtThread
    7zip/Compress/Bcj2Coder 7zip/Compress/Bcj2Register 7zip/Compress/BcjCoder 7zip/Compress/BcjRegister
    7zip/Compress/BranchMisc 7zip/Compress/BranchRegister 7zip/Compress/ByteSwap 7zip/Compress/CopyCoder
    7zip/Compress/CopyRegister 7zip/Compress/DeltaFilter 7zip/Compress/Lzma2Decoder 7zip/Compress/Lzma2Encoder
    7zip/Compress/Lzma2Register 7zip/Compress/LzmaDecoder 7zip/Compress/LzmaEncoder 7zip/Compress/LzmaRegister
    7zip/Compress/PpmdDecoder 7zip/Compress/PpmdEncoder 7zip/Compress/PpmdRegister
    7zip/Crypto/7zAes 7zip/Crypto/7zAesRegister 7zip/Crypto/MyAes 7zip/Crypto/MyAesReg 7zip/Crypto/RandGen
    7zip/Archive/Common/CoderMixer2 7zip/Archive/Common/HandlerOut 7zip/Archive/Common/InStreamWithCRC
    7zip/Archive/Common/ItemNameUtils 7zip/Archive/Common/OutStreamWithCRC 7zip/Archive/Common/ParseProperties
    7zip/Archive/7z/7zCompressionMode 7zip/Archive/7z/7zDecode 7zip/Archive/7z/7zEncode
    7zip/Archive/7z/7zExtract 7zip/Archive/7z/7zFolderInStream 7zip/Archive/7z/7zHandler
    7zip/Archive/7z/7zHandlerOut 7zip/Archive/7z/7zHeader 7zip/Archive/7z/7zIn 7zip/Archive/7z/7zOut
    7zip/Archive/7z/7zProperties 7zip/Archive/7z/7zSpecStream 7zip/Archive/7z/7zUpdate"
  local f objs=()
  for f in $c_files; do
    xcrun clang $cflags $defs -w -c "$s/C/$f.c" -o "$o/c_$f.o"; objs+=("$o/c_$f.o")
  done
  for f in $cpp_files; do
    local name="${f//\//_}"
    xcrun clang++ $cflags $defs -w -std=c++11 -c "$s/CPP/$f.cpp" -o "$o/$name.o"; objs+=("$o/$name.o")
  done
  xcrun clang++ $cflags $defs -Wall -std=c++11 -I"$s/CPP" -I"$s/CPP/7zip/Bundles/Format7zR" -I"$SZ_SRC" \
      -c "$SZ_SRC/sz.cpp" -o "$o/sz.o"
  objs+=("$o/sz.o")
  nm -gU "$o/sz.o" | awk '$3 ~ /^_sz_/ {print $3}' >"$o/exported.txt"
  xcrun ld -r -arch "$arch" -o "$p/sz_all.o" "${objs[@]}" -exported_symbols_list "$o/exported.txt"
}

licences() {
  local b="$WORK/build/$(echo $ARCHS | awk '{print $1}')" l="$OUT/Licenses"
  rm -rf "$l"; mkdir -p "$l"
  cp "$b/libarchive/libarchive-3.8.1/COPYING" "$l/libarchive.txt"
  cp "$b/zstd/zstd-1.5.7/LICENSE" "$l/zstd.txt"
  cp "$b/lz4/lz4-1.10.0/lib/LICENSE" "$l/lz4.txt"
  cp "$b/xz/xz-5.8.1/COPYING.0BSD" "$l/xz.txt"
  # The LZMA SDK is in the public domain (DOC/lzma-sdk.txt, "LICENSE"); its statement is kept with the others.
  sed -n '/^LICENSE$/,/^$/p;/^LZMA SDK is written/,/^LZMA SDK code is compatible/p' "$b/lzma/DOC/lzma-sdk.txt" >"$l/lzma-sdk.txt"
  grep -q "public domain" "$l/lzma-sdk.txt" || { echo "LZMA SDK licence statement not found" >&2; exit 1; }
}

main() {
  fetch
  local libs=() a
  for a in $ARCHS; do
    [ -n "${ARCHIVE_LIBS_SZ_ONLY:-}" ] || unpack "$a"
    build_arch "$a"
    libs+=("$WORK/prefix/$a/libArchiveKit.a")
  done
  log "xcframework"
  local u="$WORK/universal"
  rm -rf "$u"; mkdir -p "$u/Headers"
  lipo -create "${libs[@]}" -output "$u/libArchiveKit.a"
  local first
  first="$(echo $ARCHS | awk '{print $1}')"
  cp "$WORK/prefix/$first/include/archive.h" "$WORK/prefix/$first/include/archive_entry.h" "$SZ_SRC/sz.h" "$u/Headers/"
  mkdir -p "$OUT"
  rm -rf "$OUT/ArchiveKit.xcframework"
  xcodebuild -create-xcframework -library "$u/libArchiveKit.a" -headers "$u/Headers" \
      -output "$OUT/ArchiveKit.xcframework" >/dev/null
  licences
  log "done: $(du -sh "$OUT/ArchiveKit.xcframework" | awk '{print $1}') $OUT/ArchiveKit.xcframework"
  lipo -info "$u/libArchiveKit.a"
}

main "$@"
