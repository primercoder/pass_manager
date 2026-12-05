#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# build-termux-android.sh
#
# 使用 Android NDK 交叉编译 pass_manager，产物可在 Android / Termux 运行。
#
# 用法:
#   ./build-termux-android.sh                 # 构建 arm64-v8a (默认)
#   ./build-termux-android.sh arm64           # arm64-v8a
#   ./build-termux-android.sh armv7           # armeabi-v7a (32 位老设备)
#
# 依赖: cmake, ninja, curl, unzip, perl, 以及 Android NDK (r23+)
# 通过环境变量指定 NDK:  export ANDROID_NDK_HOME=~/Android/Sdk/ndk/27.1.12297006
# ---------------------------------------------------------------------------
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCH="${1:-arm64}"

case "$ARCH" in
  arm64|arm64-v8a|aarch64)
    ABIS="arm64-v8a"
    OPENSSL_TARGET="android-arm64"
    CC_TRIPLE="aarch64-linux-android"
    ;;
  armv7|armeabi-v7a|arm)
    ABIS="armeabi-v7a"
    OPENSSL_TARGET="android-arm"
    CC_TRIPLE="armv7a-linux-androideabi"
    ;;
  *)
    echo "未知架构: $ARCH (可选: arm64 | armv7)" >&2
    exit 1
    ;;
esac

API_LEVEL="${ANDROID_API_LEVEL:-24}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build-termux-$ARCH}"
DEPS_DIR="${DEPS_DIR:-$ROOT/.deps}"
PREFIX="$DEPS_DIR/prefix-$ARCH"

# --- 定位 NDK ---------------------------------------------------------------
find_ndk() {
  local candidates=()
  [[ -n "${ANDROID_NDK_HOME:-}" ]] && candidates+=("$ANDROID_NDK_HOME")
  [[ -n "${ANDROID_NDK_ROOT:-}" ]] && candidates+=("$ANDROID_NDK_ROOT")
  [[ -n "${ANDROID_NDK:-}" ]] && candidates+=("$ANDROID_NDK")
  candidates+=("$HOME/Android/Sdk/ndk/"*)
  candidates+=("/opt/android-ndk"*)
  for c in "${candidates[@]}"; do
    if [[ -f "$c/source.properties" ]]; then
      echo "$c"
      return 0
    fi
  done
  return 1
}

NDK="$(find_ndk)" || {
  echo "错误: 未找到 Android NDK。请设置 ANDROID_NDK_HOME 环境变量。" >&2
  exit 1
}
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
[[ -d "$TOOLCHAIN" ]] || TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/darwin-x86_64"
echo "==> NDK: $NDK"
echo "==> 目标架构: $ABIS (Android API $API_LEVEL)"

mkdir -p "$DEPS_DIR"

# --- 1. 交叉编译 OpenSSL 静态库 --------------------------------------------
if [[ ! -f "$PREFIX/lib/libcrypto.a" ]]; then
  OPENSSL_VER="3.0.15"
  OPENSSL_SRC="$DEPS_DIR/openssl-$OPENSSL_VER"
  if [[ ! -d "$OPENSSL_SRC" ]]; then
    echo "==> 下载 OpenSSL $OPENSSL_VER"
    OPENSSL_URLS=(
      "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VER/openssl-$OPENSSL_VER.tar.gz"
      "https://ghfast.top/https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VER/openssl-$OPENSSL_VER.tar.gz"
      "https://gh-proxy.com/https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VER/openssl-$OPENSSL_VER.tar.gz"
      "https://www.openssl.org/source/openssl-$OPENSSL_VER.tar.gz"
    )
    for url in "${OPENSSL_URLS[@]}"; do
      if curl -fL --retry 2 --connect-timeout 20 -o "$DEPS_DIR/openssl.tar.gz" "$url"; then
        break
      fi
    done
    [[ -s "$DEPS_DIR/openssl.tar.gz" ]] || { echo "错误: OpenSSL 下载失败" >&2; exit 1; }
    tar xzf "$DEPS_DIR/openssl.tar.gz" -C "$DEPS_DIR"
  fi

  echo "==> 配置并编译 OpenSSL ($OPENSSL_TARGET)"
  pushd "$OPENSSL_SRC" >/dev/null
  make clean >/dev/null 2>&1 || true
  ANDROID_NDK_ROOT="$NDK" PATH="$TOOLCHAIN/bin:$PATH" \
    ./Configure "$OPENSSL_TARGET" no-shared no-tests \
    --prefix="$PREFIX" >/dev/null
  ANDROID_NDK_ROOT="$NDK" PATH="$TOOLCHAIN/bin:$PATH" make -j"$(nproc)" build_libs
  ANDROID_NDK_ROOT="$NDK" PATH="$TOOLCHAIN/bin:$PATH" make install_sw
  popd >/dev/null
else
  echo "==> 复用已有 OpenSSL 静态库: $PREFIX/lib"
fi

# --- 2. 交叉编译 SQLite3 静态库 --------------------------------------------
if [[ ! -f "$PREFIX/lib/libsqlite3.a" ]]; then
  SQLITE_VER="3460100"   # 3.46.1
  SQLITE_SRC="$DEPS_DIR/sqlite-amalgamation-$SQLITE_VER"
  if [[ ! -d "$SQLITE_SRC" ]]; then
    echo "==> 下载 SQLite amalgamation $SQLITE_VER"
    curl -fL --retry 3 -o "$DEPS_DIR/sqlite.zip" \
      "https://www.sqlite.org/2024/sqlite-amalgamation-$SQLITE_VER.zip"
    unzip -q -o "$DEPS_DIR/sqlite.zip" -d "$DEPS_DIR"
  fi

  echo "==> 编译 SQLite3"
  mkdir -p "$PREFIX/lib" "$PREFIX/include"
  "${TOOLCHAIN}/bin/${CC_TRIPLE}${API_LEVEL}-clang" -O2 -fPIC \
    -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_DQS=0 \
    -c "$SQLITE_SRC/sqlite3.c" -o "$DEPS_DIR/sqlite3-$ARCH.o"
  "${TOOLCHAIN}/bin/llvm-ar" rcs "$PREFIX/lib/libsqlite3.a" "$DEPS_DIR/sqlite3-$ARCH.o"
  cp "$SQLITE_SRC/sqlite3.h" "$SQLITE_SRC/sqlite3ext.h" "$PREFIX/include/"
else
  echo "==> 复用已有 SQLite3 静态库: $PREFIX/lib"
fi

# --- 3. 生成 CMake package 配置 --------------------------------------------
mkdir -p "$PREFIX/lib/cmake/OpenSSL" "$PREFIX/lib/cmake/SQLite3"
cat > "$PREFIX/lib/cmake/OpenSSL/OpenSSLConfig.cmake" <<'EOF'
get_filename_component(_openssl_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
set(OPENSSL_INCLUDE_DIR "${_openssl_prefix}/include")
set(OPENSSL_SSL_LIBRARY "${_openssl_prefix}/lib/libssl.a")
set(OPENSSL_CRYPTO_LIBRARY "${_openssl_prefix}/lib/libcrypto.a")
if(NOT TARGET OpenSSL::Crypto)
  add_library(OpenSSL::Crypto STATIC IMPORTED)
  set_target_properties(OpenSSL::Crypto PROPERTIES
    IMPORTED_LOCATION "${OPENSSL_CRYPTO_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${OPENSSL_INCLUDE_DIR}")
endif()
if(NOT TARGET OpenSSL::SSL)
  add_library(OpenSSL::SSL STATIC IMPORTED)
  set_target_properties(OpenSSL::SSL PROPERTIES
    IMPORTED_LOCATION "${OPENSSL_SSL_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${OPENSSL_INCLUDE_DIR}"
    INTERFACE_LINK_LIBRARIES OpenSSL::Crypto)
endif()
set(OpenSSL_FOUND TRUE)
set(OPENSSL_FOUND TRUE)
EOF

cat > "$PREFIX/lib/cmake/SQLite3/SQLite3Config.cmake" <<'EOF'
get_filename_component(_sqlite_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
set(SQLite3_INCLUDE_DIR "${_sqlite_prefix}/include")
set(SQLite3_LIBRARY "${_sqlite_prefix}/lib/libsqlite3.a")
if(NOT TARGET SQLite::SQLite3)
  add_library(SQLite::SQLite3 STATIC IMPORTED)
  set_target_properties(SQLite::SQLite3 PROPERTIES
    IMPORTED_LOCATION "${SQLite3_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${SQLite3_INCLUDE_DIR}")
endif()
set(SQLite3_FOUND TRUE)
set(SQLITE3_FOUND TRUE)
EOF

# --- 4. 交叉编译 pass_manager ----------------------------------------------
echo "==> 配置 pass_manager ($ABIS)"
cmake -S "$ROOT" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABIS" \
  -DANDROID_PLATFORM="android-$API_LEVEL" \
  -DANDROID_STL=c++_static \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
  -DCMAKE_PREFIX_PATH="$PREFIX" \
  -DCMAKE_FIND_PACKAGE_PREFER_CONFIG=ON \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,-z,max-page-size=16384"

echo "==> 编译 pass_manager"
cmake --build "$BUILD_DIR" -j"$(nproc)"

echo "==> 裁剪符号"
"${TOOLCHAIN}/bin/llvm-strip" --strip-unneeded \
  "$BUILD_DIR/pass_manager" -o "$BUILD_DIR/pass_manager.stripped"
mv "$BUILD_DIR/pass_manager.stripped" "$BUILD_DIR/pass_manager"

echo
echo "构建完成: $BUILD_DIR/pass_manager"
file "$BUILD_DIR/pass_manager"
