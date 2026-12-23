# Cross-builds the Linux x86_64 binaries on the Apple Silicon Mac that runs release.sh, which sources this file.
#
# They are built against Amazon Linux 2023 (glibc 2.34), so they run there and on any newer distribution.
# Every download is pinned by checksum or commit, and kept in .build/linux for the next run.
# Needs: Homebrew llvm@21, lld@21, cmake and ninja; rustup target x86_64-unknown-linux-gnu.

LX="$HERE/.build/linux"
LLVM="${LLVM_DIR:-/opt/homebrew/opt/llvm@21}/bin"
LLD="${LLD_DIR:-/opt/homebrew/opt/lld@21}/bin"
LINUX_GLIBC=2.34
AL2023=https://cdn.amazonlinux.com/al2023/blobstore
SHERPA=sherpa-onnx-v2.0.2-linux-x64-static-lib
ORT_VERSION=1.32.0
COSYVOICE_VERSION=0.2.1
COSYVOICE_COMMIT=81ce60cd682ff44b8ab4a9226c097b4aff64d1f6
LLAMA_TAG=b12986
LLAMA_COMMIT=78ab1ed222410777bc1431254de47f2fae04428f

# <sha256> <file name> of the packages that make up the sysroot
linux_packages() {
  cat <<'EOF'
9e97afa2099a1a19bf161bac3c483a893e4dc1e0742e431cddd30c3994609fde glibc-2.34-231.amzn2023.0.8.x86_64.rpm
51c2f41445933019226f575fbf61e051350dd47cc682eaf436ace5ae403b65a0 glibc-devel-2.34-231.amzn2023.0.8.x86_64.rpm
5f1bc4727bd0f41946957161eb468740fe8eb3423d62bf6bf105be779b6c5d7d glibc-headers-x86-2.34-231.amzn2023.0.8.noarch.rpm
06bbe8999903c0839e8ce2cd329707ab066fccf7cde0655cdd2910bb62d8e80b kernel-headers-6.12.35-55.103.amzn2023.x86_64.rpm
f692316c4757407798832c98a899cf84d829ccda77864e707f58e0aafbfb2380 gcc14-14.2.1-7.amzn2023.0.3.x86_64.rpm
a66731c312f9f3dd58fb6bf54981b358e363cbcf47dbaa2b33424495b19c7cb0 gcc14-libstdc++-devel-14.2.1-7.amzn2023.0.3.x86_64.rpm
766dd4b7019a3d72727c8d46f4ce57b0d2c41ae678e1e706c4ea8f23d7bae15e libstdc++-14.2.1-7.amzn2023.0.3.x86_64.rpm
2b5c8835f23962be9a605ae5216e4b74e804aedd3d4f8d9140a08ae5becea3b8 libgcc-14.2.1-7.amzn2023.0.3.x86_64.rpm
6610aa9f08c4e19932daefea6d9e6d5ceb0385757f39c89263e0c0cddce0d00a libgomp-14.2.1-7.amzn2023.0.3.x86_64.rpm
5c3d3e2005e241257742416e89e832bcb05845b6ad294ad10f749d36c8ec65bc alsa-lib-1.2.7.2-1.amzn2023.0.6.x86_64.rpm
c0bd5a7d02f1c557e0649acfcf3c651ef722669fbc0ce0389216d2fa52c7740e alsa-lib-devel-1.2.7.2-1.amzn2023.0.6.x86_64.rpm
4292b80d5a83b1953f91ef96816f91f0d2d858e65069f4d6c3e712e3337abc34 openssl-libs-3.5.8-1.amzn2023.0.5.x86_64.rpm
82a17dc67e606281b5fe0710cc9a301f8a6056c56abd159bf55f58746b42c3a8 openssl-devel-3.5.8-1.amzn2023.0.5.x86_64.rpm
083bfd30bba9d65ad37d774a23b7c0ab7a22d15c893f1550fcd42d777214251f zlib-1.2.11-33.amzn2023.0.6.x86_64.rpm
049a3961490a24176b3bf15bb7cef3e5f6e17ff390b84ff49e41e570832011d2 zlib-devel-1.2.11-33.amzn2023.0.6.x86_64.rpm
EOF
}

# fetch <url> <sha256> : into $LX/downloads, resuming an interrupted transfer; a file with another checksum is refused
fetch() {
  local url="$1" sum="$2" file n=0
  file="$LX/downloads/$(basename "${url//%2B/+}")"
  mkdir -p "$LX/downloads"
  until [ "$(shasum -a 256 "$file" 2>/dev/null | cut -c1-64)" = "$sum" ]; do
    n=$((n + 1)); [ $n -le 8 ] || die "cannot download $url with checksum $sum"
    curl -fsSL -C - --speed-limit 5000 --speed-time 30 -o "$file" "$url" || sleep 2
    [ $n -lt 4 ] || [ "$(shasum -a 256 "$file" 2>/dev/null | cut -c1-64)" = "$sum" ] || rm -f "$file"
  done
  echo "$file"
}

linux_sysroot() {
  local root="$LX/sysroot" stamp file sum name
  stamp="$(linux_packages | shasum -a 256 | cut -c1-16)"
  [ "$(cat "$root/.stamp" 2>/dev/null)" != "$stamp" ] || return 0
  rm -rf "$root"; mkdir -p "$root/usr/lib" "$root/usr/lib64"
  while read -r sum name; do
    file="$(fetch "$AL2023/$sum/${name//+/%2B}" "$sum")" || exit 1
    tar -xf "$file" -C "$root" || die "cannot unpack $name"
  done < <(linux_packages)
  # as on the distribution, /lib and /lib64 are links into /usr (some packages put files under the old names)
  for name in lib lib64; do
    if [ -d "$root/$name" ]; then cp -a "$root/$name/." "$root/usr/$name/" && rm -rf "${root:?}/$name"; fi
    ln -s "usr/$name" "$root/$name"
  done
  [ -e "$root/usr/lib/gcc/x86_64-amazon-linux/14/libstdc++.so" ] || ln -s ../../../../lib64/libstdc++.so.6 "$root/usr/lib/gcc/x86_64-amazon-linux/14/libstdc++.so"
  [ -L "$root/lib" ] && [ -L "$root/lib64" ] && [ -f "$root/usr/lib64/libc.so.6" ] && [ -f "$root/usr/lib/gcc/x86_64-amazon-linux/14/crtbeginS.o" ] || die "the sysroot is incomplete"
  echo "$stamp" > "$root/.stamp"
}

# compiler wrappers and a pkg-config that only knows the two libraries the Rust tools ask for
linux_toolchain() {
  [ -x "$LLVM/clang" ] && [ -x "$LLD/ld.lld" ] || die "Linux builds need Homebrew llvm@21 and lld@21"
  linux_sysroot
  local root="$LX/sysroot" x
  mkdir -p "$LX/bin"
  for x in "" ++; do
    printf '#!/bin/sh\nexec %s --target=x86_64-linux-gnu --sysroot=%s --gcc-install-dir=%s -B%s -fuse-ld=lld -Wno-unused-command-line-argument "$@"\n' \
      "$LLVM/clang$x" "$root" "$root/usr/lib/gcc/x86_64-amazon-linux/14" "$LLD" > "$LX/bin/clang$x"
  done
  cat > "$LX/bin/pkg-config" <<EOF
#!/bin/sh
case "\$*" in --version) echo 0.29.2; exit 0 ;; esac
for a in "\$@"; do case "\$a" in alsa*) n=alsa; l=-lasound ;; openssl*) n=openssl; l="-lssl -lcrypto" ;; esac; done
[ -n "\$n" ] || exit 1
case "\$*" in *--modversion*) sed -n 's/^Version: *//p' $root/usr/lib64/pkgconfig/\$n.pc ;; *) echo "-L$root/usr/lib64 \$l" ;; esac
EOF
  chmod +x "$LX/bin/"*
}

linux_sherpa() {
  local file
  [ -d "$LX/$SHERPA/lib" ] || {
    file="$(fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.2/$SHERPA.tar.bz2" "$SHERPA_SHA256")" || exit 1
    tar -xjf "$file" -C "$LX"
  }
}

# build_linux_rust <name> <source> <out>
build_linux_rust() {
  local c="$1" dir="$2" out="$3" root="$LX/sysroot" target="$LX/target/$1"
  linux_toolchain; linux_sherpa
  (cd "$dir" && env \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="$LX/bin/clang" \
    CC_x86_64_unknown_linux_gnu="$LX/bin/clang" CXX_x86_64_unknown_linux_gnu="$LX/bin/clang++" AR_x86_64_unknown_linux_gnu="$LLVM/llvm-ar" \
    PKG_CONFIG="$LX/bin/pkg-config" PKG_CONFIG_ALLOW_CROSS=1 \
    OPENSSL_LIB_DIR="$root/usr/lib64" OPENSSL_INCLUDE_DIR="$root/usr/include" OPENSSL_NO_VENDOR=1 \
    SHERPA_ONNX_LIB_DIR="$LX/$SHERPA/lib" CARGO_TARGET_DIR="$target" \
    RUSTFLAGS="--remap-path-prefix=$HOME/.cargo=/cargo --remap-path-prefix=$HOME/.rustup=/rustup --remap-path-prefix=$dir=/src -C strip=symbols" \
    cargo build --release --locked --target x86_64-unknown-linux-gnu) || die "$c: the Linux build failed"
  cp "$target/x86_64-unknown-linux-gnu/release/$c" "$out"
}

# clone_at <repository> <tag> <commit> <directory> [extra git clone options]
clone_at() {
  local url="$1" tag="$2" commit="$3" dir="$4"; shift 4
  [ -d "$dir/.git" ] || git clone -q --depth 1 -b "$tag" "$@" "$url" "$dir" || die "cannot clone $url"
  [ "$(git -C "$dir" rev-parse HEAD)" = "$commit" ] || die "$dir is not at $commit"
}

# The programs speaker runs for CosyVoice 3, for Linux x86_64: the same source as the project's own release, which
# needs a newer glibc than the long-term distributions have. ggml is not inside: speaker takes it from llama.cpp.
# build_linux_cosyvoice <stage directory>
build_linux_cosyvoice() {
  local stage="$1" src="$LX/cosyvoice-src" llama="$LX/llama-src" ort="$LX/ort" build="$LX/cosyvoice-build" file f
  linux_toolchain
  clone_at https://github.com/Lourdle/cosyvoice.cpp "v$COSYVOICE_VERSION" "$COSYVOICE_COMMIT" "$src" --recurse-submodules --shallow-submodules
  clone_at https://github.com/ggml-org/llama.cpp "$LLAMA_TAG" "$LLAMA_COMMIT" "$llama" --filter=blob:none --sparse
  git -C "$llama" sparse-checkout set ggml
  file="$(fetch "https://github.com/microsoft/onnxruntime/releases/download/v$ORT_VERSION/onnxruntime-linux-x64-$ORT_VERSION.tgz" "$ORT_SHA256")" || exit 1
  rm -rf "$ort" "$build"; mkdir -p "$ort"; tar -xzf "$file" -C "$ort" --strip-components 1
  local flags="--gcc-install-dir=$LX/sysroot/usr/lib/gcc/x86_64-amazon-linux/14 -ffile-prefix-map=$LX=/src"
  cat > "$LX/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER $LLVM/clang)
set(CMAKE_CXX_COMPILER $LLVM/clang++)
set(CMAKE_CXX_COMPILER_CLANG_SCAN_DEPS $LLVM/clang-scan-deps)
set(CMAKE_AR $LLVM/llvm-ar)
set(CMAKE_RANLIB $LLVM/llvm-ranlib)
foreach(l C CXX)
  set(CMAKE_\${l}_COMPILER_TARGET x86_64-linux-gnu)
  set(CMAKE_\${l}_COMPILER_AR $LLVM/llvm-ar)
  set(CMAKE_\${l}_COMPILER_RANLIB $LLVM/llvm-ranlib)
  set(CMAKE_\${l}_FLAGS_INIT "$flags")
endforeach()
foreach(k EXE SHARED MODULE)
  set(CMAKE_\${k}_LINKER_FLAGS_INIT "-B$LLD -fuse-ld=lld")
endforeach()
set(CMAKE_SYSROOT $LX/sysroot)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
  { cmake -S "$src" -B "$build" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$LX/toolchain.cmake" -DCMAKE_BUILD_TYPE=Release \
      -DGGML_SOURCE_DIR="$llama/ggml" -DORT_PREBUILT_DIR="$ort" -DGGML_BACKEND_DL=ON -DGGML_NATIVE=OFF \
      -DCOSYVOICE_NO_ICU=ON -DCOSYVOICE_AUDIO_BACKEND=MINIAUDIO -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON \
    && cmake --build "$build"; } > "$LX/cosyvoice.log" 2>&1 || die "cosyvoice: the build failed, see $LX/cosyvoice.log"
  cp "$build/bin/cosyvoice-cli" "$build/bin/cosyvoice-server" "$stage/"
  cp -a "$build"/lib/libcosyvoice.so* "$ort"/lib/libonnxruntime.so* "$stage/"
  for f in cosyvoice-cli cosyvoice-server "libcosyvoice.so.$COSYVOICE_VERSION"; do "$LLVM/llvm-strip" "$stage/$f"; done
  cp "$src/LICENSE" "$src/THIRD_PARTY_NOTICES.md" "$stage/"
  cp "$src/vendor/pcre2/LICENCE.md" "$stage/LICENSE.pcre2.md"
  cp "$ort/LICENSE" "$stage/LICENSE.onnxruntime"; cp "$ort/ThirdPartyNotices.txt" "$stage/ThirdPartyNotices.onnxruntime.txt"
}

# Refuse a binary that is not for x86_64, needs a newer glibc than promised, or names this machine.
verify_linux() {
  local c="$1" bin="$2" newest
  # no `grep -q` behind a pipe here: with pipefail its early exit fails the pipe, and a leak would pass unnoticed
  [[ "$("$LLVM/llvm-readelf" -h "$bin")" == *X86-64* ]] || die "$c: $(basename "$bin") is not x86_64"
  newest="$({ echo "$LINUX_GLIBC"; "$LLVM/llvm-objdump" -T "$bin" 2>/dev/null | grep -oE 'GLIBC_[0-9.]+' | cut -d_ -f2 || true; } | sort -V | tail -1)"
  [ "$newest" = "$LINUX_GLIBC" ] || die "$c: $(basename "$bin") needs glibc $newest"
  if [ "$(strings -a "$bin" | grep -cF -e "$HOME" -e "/$(id -un)/")" != 0 ]; then die "$c: $(basename "$bin") still names this machine"; fi
}

SHERPA_SHA256=082743c80ec9d3fd739df174b9e46ab08ac77c9f57a1d2b09977a7fd5324727d
ORT_SHA256=bb169b7e374731730d2ae406fb39de7be4b315f413a9132efe896261c31bb503
