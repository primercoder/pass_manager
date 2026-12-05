# Android / Termux 交叉编译说明

本项目使用 Android NDK 交叉编译为 ARM 原生可执行文件，可直接在 **Termux**（以及普通 Android shell）中运行。

关键点：**编译产物与原始数据库、密钥文件完全兼容**。只要把现有的 `default.key` 和 `passwords.db` 放到指定目录（默认 `~/.passmanager/`），即可直接读写原有数据，无需任何迁移或重新加密。

## 一、产物

`dist/` 目录下已生成：

| 文件 | 架构 | 说明 |
|------|------|------|
| `pass_manager-arm64` | arm64-v8a (aarch64) | 绝大多数现代 Android 手机，**首选** |
| `pass_manager-armv7` | armeabi-v7a (32 位 ARM) | 老旧 32 位设备 |

- 均为 **PIE 可执行文件**，解释器 `/system/bin/linker64` / `/system/bin/linker`
- 目标 API：Android 24+（Android 7.0 及以上）
- OpenSSL 与 SQLite 均为**静态链接**（`libcrypto.a` / `libssl.a` / `libsqlite3.a`），运行时只依赖系统 `libc.so` / `libm.so` / `libdl.so`，因此无需在 Termux 中额外安装 OpenSSL/SQLite
- 已 strip 符号，arm64 约 5 MB

## 二、在 Termux 中使用

### 1. 部署二进制

把对应架构的文件拷贝到手机，例如：

```bash
# 在 Termux 中（假设文件已放到 ~/storage/downloads/）
cp ~/storage/downloads/pass_manager-arm64 ~/pass_manager
chmod +x ~/pass_manager
```

> 如果 `~/storage` 不可用，先执行 `termux-setup-storage`；也可以用 `adb push`、`scp`、`send file` 等方式传输。

### 2. 放入现有密钥和数据库

默认数据目录为 `~/.passmanager/`：

```bash
mkdir -p ~/.passmanager
cp /path/to/your/default.key   ~/.passmanager/default.key
cp /path/to/your/passwords.db  ~/.passmanager/passwords.db
chmod 600 ~/.passmanager/default.key
```

然后直接使用：

```bash
~/pass_manager --list
~/pass_manager --show -n github --reveal
~/pass_manager --tui
```

如果密钥/数据库放在其它位置，用 `-k` / `-d` 指定：

```bash
~/pass_manager -k ~/mykeys/work.key -d ~/mydata/work.db --list
```

### 3. 可选：复制密码到剪贴板

Android/Termux 没有 X11/Wayland 剪贴板。程序会依次尝试 `termux-clipboard-set`、`xclip`、`wl-copy`。要在 Termux 中使用剪贴板：

```bash
pkg install termux-api
# 并安装 Termux:API 配套 App
```

未安装时仅提示 `[WARN] Clipboard not available.`，其它功能不受影响。

## 三、兼容性验证

编译产物已在 Android 模拟器（arm64 环境，经 NDK translation 执行 arm64 ELF）中实测：

1. **主机 x86_64 原生程序写入的数据库 + 密钥 → ARM 程序读取并解密**：通过
2. **ARM 程序写入 → 主机原生程序读取并解密**：通过
3. 中文/特殊字符密码（`S3cret!密码`、`p@ss w0rd`）加解密：通过
4. 错误密钥解密被 GCM 认证拒绝：通过
5. 首次运行自动生成密钥（64 字节，0600）、WAL 模式数据库：通过
6. TUI 模式与命令行模式：通过

加密格式与数据库结构完全未改动，故与 Linux/macOS 上构建的版本互通。

## 四、重新构建

脚本：`build-termux-android.sh`

```bash
export ANDROID_NDK_HOME=~/Android/Sdk/ndk/27.1.12297006

./build-termux-android.sh arm64   # arm64-v8a
./build-termux-android.sh armv7   # armeabi-v7a
```

脚本会自动：

1. 下载并交叉编译 OpenSSL 3.0.15（静态库，`android-arm64` / `android-arm`）
2. 下载并交叉编译 SQLite 3.46.1 amalgamation（静态库）
3. 生成 OpenSSL / SQLite3 的 CMake package 配置
4. 用 NDK toolchain 编译 `pass_manager`，链接静态依赖，`max-page-size=16384`（兼容 Android 15+ 16 KB 页），并 strip

依赖工具：`cmake`、`ninja`、`curl`、`unzip`、`perl`、Android NDK r23+。

> 网络受限时脚本会依次尝试 GitHub、ghfast.top、gh-proxy.com、openssl.org 镜像下载 OpenSSL。

## 五、关于 `src/cli.cpp` 的改动

仅改动剪贴板逻辑：在原有 `xclip` / `wl-copy` 之前增加 `termux-clipboard-set`，使 Termux 下可复制密码。加密、数据库、密钥派生逻辑**零改动**，因此不影响与原始数据的兼容性。
