#!/usr/bin/env bash
# Build, check and publish compere, whisper and speaker for macOS arm64 and Linux x86_64, the CosyVoice 3 programs
# speaker needs on Linux, and the review-notebook VS Code extension.
#
#   ./release.sh [compere|whisper|speaker|cosyvoice|review-notebook|all] [--publish] [--version X.Y.Z]
#                [--target darwin-arm64|linux-x86_64]
#
# Without --publish nothing leaves this machine: it builds, checks and packs into ./dist and says what it
# would upload. With --publish it creates one GitHub release per component, tagged <name>-v<version>
# (compere-v0.4.0, whisper-v0.1.0, ...), so each component is released and versioned on its own.
#
# Every binary is built with the build machine's paths removed and is refused if one is still inside.
# A published file is never replaced: bump the version instead. A release that lacks a platform gets it added, when the
# source is still at the commit the release was built from.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OSS="${OSS_DIR:-$(cd "$HERE/.." && pwd)}"
REPO="${RELEASES_REPO:-LeafAI/releases}"
DIST="$HERE/dist"
# A local proxy is used when one is set up (direct access to api.github.com is unreliable on some networks).
[ -z "${RELEASE_PROXY:-}" ] || export HTTPS_PROXY="$RELEASE_PROXY" HTTP_PROXY="$RELEASE_PROXY"
export PATH="$HOME/.cargo/bin:$HOME/go/bin:/opt/homebrew/bin:/usr/local/go/bin:$PATH"

# component -> source directory and branch the release must be built from
src_dir() { case "$1" in cosyvoice) echo "$HERE" ;; compere) echo "$OSS/compere" ;; whisper) echo "$OSS/whisper" ;; speaker) echo "$OSS/TTS" ;; review-notebook) echo "${REVIEW_NOTEBOOK_SRC:-$OSS/../review-notebook}" ;; esac; }
src_branch() { case "$1" in cosyvoice) echo main ;; compere) echo main ;; whisper) echo main ;; speaker) echo mistral.rs ;; review-notebook) echo master ;; esac; }

die() { echo "release: $*" >&2; exit 1; }
say() { echo "==> $*"; }

. "$HERE/linux.sh"

COMPONENTS=()
PUBLISH=0
VERSION_OVERRIDE=""
TARGETS=(darwin-arm64 linux-x86_64)
while [ $# -gt 0 ]; do
  case "$1" in
    compere | whisper | speaker | cosyvoice | review-notebook) COMPONENTS+=("$1") ;;
    all) COMPONENTS=(compere whisper cosyvoice speaker review-notebook) ;;
    --target) shift; case "${1:-}" in darwin-arm64 | linux-x86_64) TARGETS=("$1") ;; *) die "--target is darwin-arm64 or linux-x86_64" ;; esac ;;
    --publish) PUBLISH=1 ;;
    --version) shift; VERSION_OVERRIDE="${1:-}"; [ -n "$VERSION_OVERRIDE" ] || die "--version needs a value" ;;
    -h | --help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done
[ ${#COMPONENTS[@]} -gt 0 ] || COMPONENTS=(compere whisper cosyvoice speaker review-notebook)
if [ -n "$VERSION_OVERRIDE" ] && [ ${#COMPONENTS[@]} -ne 1 ]; then die "--version applies to one component"; fi

[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die "this script must run on an Apple Silicon Mac"
for tool in git shasum tar gh; do command -v "$tool" >/dev/null || die "$tool is required"; done

# The version of a component: an explicit one, else Cargo.toml (Rust) or the newest v* tag (compere).
version_of() {
  local c="$1" dir="$2"
  if [ -n "$VERSION_OVERRIDE" ]; then echo "${VERSION_OVERRIDE#v}"; return; fi
  case "$c" in
    cosyvoice) echo "$COSYVOICE_VERSION" ;;
    compere)
      local t; t="$(git -C "$dir" describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
      [ -n "$t" ] || die "compere has no v* tag; pass --version"
      # a commit after the tag is not that tag: the next patch is proposed, never silently reused
      if [ "$(git -C "$dir" rev-list --count "$t"..HEAD)" != 0 ]; then
        die "compere has commits after $t; pass --version X.Y.Z for what this release is called"
      fi
      echo "${t#v}" ;;
    review-notebook) sed -n 's/^  "version": "\(.*\)",$/\1/p' "$dir/package.json" | head -1 ;;
    *) sed -n 's/^version *= *"\(.*\)"/\1/p' "$dir/Cargo.toml" | head -1 ;;
  esac
}

# The source must be exactly what is on the remote, or the release is something nobody can reproduce.
check_source() {
  local c="$1" dir="$2" want; want="$(src_branch "$c")"
  [ -d "$dir/.git" ] || die "$c: $dir is not a git checkout"
  [ "$(git -C "$dir" branch --show-current)" = "$want" ] || die "$c: build from branch $want (now on $(git -C "$dir" branch --show-current))"
  [ -z "$(git -C "$dir" status --porcelain)" ] || die "$c: uncommitted changes in $dir"
  git -C "$dir" fetch -q origin "$want" || die "$c: cannot reach origin"
  [ "$(git -C "$dir" rev-parse HEAD)" = "$(git -C "$dir" rev-parse "origin/$want")" ] || die "$c: HEAD is not origin/$want (push or pull first)"
}

build() {
  local c="$1" dir="$2" version="$3" out="$4"
  case "$c" in
    compere)
      (cd "$dir" && CGO_ENABLED=0 go build -trimpath -buildvcs=false \
        -ldflags "-s -w -X github.com/LeafAI/compere/internal/cli.Version=v$version" -o "$out" .) ;;
    whisper | speaker)
      local target="$HERE/.build/$c" lib=""
      # sherpa-onnx's build script downloads its static libraries (about 100 MB) from GitHub, which can
      # stall for many minutes. A copy already on this machine from an earlier build is used instead.
      lib="${SHERPA_ONNX_LIB_DIR:-$(ls -d "$OSS"/*/target/sherpa-onnx-prebuilt/sherpa-onnx-v*-osx-arm64-static-lib/lib 2>/dev/null | head -1 || true)}"
      [ -z "$lib" ] || echo "    using the sherpa-onnx libraries in $lib"
      # Paths of this machine are rewritten to fixed names; the object-file prefix keeps them out of debug info.
      local envs=(RUSTFLAGS="--remap-path-prefix=$HOME/.cargo=/cargo --remap-path-prefix=$HOME/.rustup=/rustup --remap-path-prefix=$dir=/src -C link-arg=-Wl,-oso_prefix,/src" CARGO_TARGET_DIR="$target")
      [ -z "$lib" ] || envs+=(SHERPA_ONNX_LIB_DIR="$lib")
      (cd "$dir" && env "${envs[@]}" cargo build --release --locked)
      cp "$target/release/$c" "$out" ;;
  esac
}

# review-notebook is TypeScript: the extension (.vsix) and the scripts that check and drive a review, with the packages they need inside.
# The scripts are source code, so what is published is searched for names that must not be public ($PRIVATE_NAMES, a grep pattern, may add some).
pack_review_notebook() {
  local dir="$1" version="$2" name="review-notebook-$2" stage="$DIST/.stage/review-notebook-$2" tree="$HERE/.build/review-notebook"
  rm -rf "$stage" "$tree"; mkdir -p "$stage" "$tree"
  git -C "$dir" archive HEAD | tar -xf - -C "$tree"
  (cd "$tree" && bun install --frozen-lockfile >/dev/null 2>&1 && bun run typecheck >/dev/null 2>&1 && bun test >/dev/null 2>&1 && bun run package >/dev/null 2>&1) || die "review-notebook: its own checks fail"
  cp -R "$tree/scripts" "$tree/src" "$tree/package.json" "$tree/bun.lock" "$tree/README.md" "$tree/LICENSE" "$stage/"
  cp "$tree/review-notebook.vsix" "$stage/review-notebook.vsix"
  (cd "$stage" && bun install --frozen-lockfile --production >/dev/null) || die "review-notebook: cannot install its packages"
  local inside; inside="$(unzip -p "$stage/review-notebook.vsix" extension/package.json | sed -n 's/^  "version": "\(.*\)",$/\1/p')"
  [ "$inside" = "$version" ] || die "review-notebook: the extension says $inside, not $version"
  mkdir -p "$tree/vsix" && unzip -q "$stage/review-notebook.vsix" -d "$tree/vsix"
  local found; found="$(grep -rlIiE "$HOME|/$(id -un)/|gho_[A-Za-z0-9]{20}|BEGIN [A-Z ]*PRIVATE KEY${PRIVATE_NAMES:+|$PRIVATE_NAMES}" "$stage" "$tree/vsix" --exclude-dir=node_modules || true)"
  [ -z "$found" ] || die "review-notebook: these files hold something that must not be public: $found"
  local script said
  for script in drive preflight outline; do   # run without arguments they print their usage and exit 2
    said="$(cd "$stage" && bun "scripts/$script.ts" 2>&1 || true)"
    case "$said" in *usage*) ;; *) die "review-notebook: scripts/$script.ts does not run from the package: ${said:0:200}" ;; esac
  done
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$DIST/.stage" -czf "$DIST/$name.tar.gz" "$name"
  (cd "$DIST" && shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha256")
  echo "$DIST/$name.tar.gz"
}

# Refuse a binary that would leak where it was built, or that is not what the page promises.
verify() {
  local c="$1" bin="$2" version="$3" leaks
  [ "$(lipo -archs "$bin" 2>/dev/null)" = arm64 ] || die "$c: not an arm64-only binary"
  # What must not be inside is this machine: the user name and the home directory. A path from a
  # prebuilt third-party library (sherpa-onnx's own CI machine, /Users/runner/...) is not ours.
  leaks="$(strings -a "$bin" | grep -cF -e "$HOME" -e "/$(id -un)/" || true)"
  [ "$leaks" = 0 ] || { strings -a "$bin" | grep -F -e "$HOME" -e "/$(id -un)/" | head -5 >&2; die "$c: $leaks lines still name this machine"; }
  if otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' | grep -q .; then
    otool -L "$bin" >&2; die "$c: links a library that is not part of macOS"
  fi
  case "$c" in
    compere) [ "$("$bin" --version)" = "compere v$version" ] || die "compere: --version says '$("$bin" --version)'" ;;
    whisper) "$bin" --version >/dev/null || die "whisper: does not run" ;;
    speaker) "$bin" --help >/dev/null || die "speaker: does not run" ;;
  esac
}

# archive <name> : the stage directory of that name as a reproducible tarball (no extended attributes) and its digest
archive() {
  local name="$1"
  COPYFILE_DISABLE=1 tar --no-xattrs -C "$DIST/.stage" -czf "$DIST/$name.tar.gz" "$name"
  (cd "$DIST" && shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha256")
  echo "$DIST/$name.tar.gz"
}

# make_asset <component> <source> <version> <target> : builds, checks and packs; prints the tarball
make_asset() {
  local c="$1" dir="$2" version="$3" target="$4"
  local name="$c-$version-$target" stage="$DIST/.stage/$c-$version-$target" bin="$HERE/.build/$c-$target.bin" f
  rm -rf "$stage"; mkdir -p "$stage"
  if [ "$c" = cosyvoice ]; then
    build_linux_cosyvoice "$stage" >&2
    for f in cosyvoice-cli cosyvoice-server "libcosyvoice.so.$version"; do verify_linux "$c" "$stage/$f"; done
  else
    case "$target:$c" in
      linux-x86_64:compere)
        (cd "$dir" && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -buildvcs=false \
          -ldflags "-s -w -X github.com/LeafAI/compere/internal/cli.Version=v$version" -o "$bin" .) >&2; verify_linux "$c" "$bin" ;;
      linux-x86_64:*) build_linux_rust "$c" "$dir" "$bin" >&2; verify_linux "$c" "$bin" ;;
      darwin-arm64:*) build "$c" "$dir" "$version" "$bin" >&2; verify "$c" "$bin" "$version" >&2 ;;
    esac
    cp "$bin" "$stage/$c"; chmod 755 "$stage/$c"
    [ ! -f "$dir/LICENSE" ] || cp "$dir/LICENSE" "$stage/LICENSE"
  fi
  archive "$name"
}

# install_lines <component> <version> <target>
install_lines() {
  local c="$1" version="$2" asset="$1-$2-$3.tar.gz" base="https://github.com/$REPO/releases/download/$1-v$2"
  printf '```sh\ncurl -fsSL -O %s/%s -O %s/%s.sha256\n' "$base" "$asset" "$base" "$asset"
  case "$3" in darwin-arm64) printf 'shasum -a 256 -c %s.sha256\n' "$asset" ;; *) printf 'sha256sum -c %s.sha256\n' "$asset" ;; esac
  if [ "$c" != cosyvoice ]; then printf 'tar -xzf %s && mkdir -p ~/.local/bin && install -m 755 %s/%s ~/.local/bin/%s\n' "$asset" "${asset%.tar.gz}" "$c" "$c"; fi
  printf '```\n'
}

platform_notes() {
  local c="$1" version="$2" target
  shift 2
  for target in "$@"; do
    case "$target" in
      darwin-arm64) printf '\n### macOS (Apple Silicon)\n\n' ;;
      linux-x86_64) printf '\n### Linux x86_64 (glibc %s or newer)\n\n' "$LINUX_GLIBC" ;;
    esac
    install_lines "$c" "$version" "$target"
  done
}

notes() {
  local c="$1" version="$2" dir="$3" sha="$4" asset="$5"
  if [ "$c" = review-notebook ]; then
    cat <<EOF
review-notebook $version: the VS Code extension that plays a code, document or test review from notebooks, and the scripts that check and drive one.

Built from commit \`$sha\`. Needs VS Code 1.90 or newer (Insiders is fine), [bun](https://bun.sh) for the scripts, git, and \`ffplay\` to play narration when the review is opened on the same machine (over SSH, in a container or in WSL the sound plays in the VS Code window, no \`ffplay\` needed).

Install:

\`\`\`sh
curl -fsSL -O https://github.com/$REPO/releases/download/$c-v$version/$asset
curl -fsSL -O https://github.com/$REPO/releases/download/$c-v$version/$asset.sha256
shasum -a 256 -c $asset.sha256
mkdir -p ~/.local/share/review-notebook && tar -xzf $asset -C ~/.local/share/review-notebook --strip-components 1
code --install-extension ~/.local/share/review-notebook/review-notebook.vsix --force     # or code-insiders
\`\`\`
EOF
    return
  fi
  if [ "$c" = cosyvoice ]; then
    cat <<EOF
The programs \`speaker\` runs for the CosyVoice 3 voice on Linux x86_64. \`speaker models pull cosyvoice3\` downloads them by itself; there is nothing to install by hand.

Built from [cosyvoice.cpp](https://github.com/Lourdle/cosyvoice.cpp) $version (commit \`${COSYVOICE_COMMIT:0:7}\`, MIT) with ggml of llama.cpp $LLAMA_TAG, for glibc $LINUX_GLIBC, because the project's own Linux build needs a newer one. ONNX Runtime $ORT_VERSION is included; the licences are inside.
EOF
  else
    printf '%s %s.\n\nBuilt from `%s` at commit `%s`, with the build machine'"'"'s paths removed.\n' "$c" "$version" \
      "$(git -C "$dir" remote get-url origin | sed -E 's#^git@github.com:#https://github.com/#; s#\.git$##')" "$sha"
  fi
  shift 5; platform_notes "$c" "$version" "$@"
  case " $* " in *darwin-arm64*) printf '\nThe macOS binary is not signed or notarized. A file fetched with `curl` is not quarantined; if you downloaded it in a browser, run `xattr -d com.apple.quarantine %s` first.\n' "$c" ;; esac
}

# publish <component> <version> <source> <commit> <targets...> -- <tarballs...> : creates the release, or adds what it lacks
publish() {
  local c="$1" version="$2" dir="$3" sha="$4" tag="$1-v$2" targets=() assets=() n=0
  shift 4
  while [ "$1" != -- ]; do targets+=("$1"); shift; done; shift
  for n in "$@"; do assets+=("$n" "$n.sha256"); done
  n=0
  if ! gh release view "$tag" -R "$REPO" >/dev/null 2>&1; then
    notes "$c" "$version" "$dir" "$sha" "" ${targets[@]+"${targets[@]}"} > "$DIST/$tag.notes.md"
    # A network failure can happen after GitHub has already created the release, so every retry first asks whether it exists.
    until gh release view "$tag" -R "$REPO" >/dev/null 2>&1; do
      n=$((n + 1)); [ $n -le 4 ] || die "$tag: could not publish after 4 attempts (network?)"
      gh release create "$tag" "${assets[@]}" -R "$REPO" --title "$c $version" --notes-file "$DIST/$tag.notes.md" --target main || sleep $((n * 5))
    done
  else
    gh release upload "$tag" "${assets[@]}" -R "$REPO" || die "$tag: could not add the files"
    { gh release view "$tag" -R "$REPO" --json body -q .body; platform_notes "$c" "$version" "${targets[@]}"; } > "$DIST/$tag.notes.md"
    gh release edit "$tag" -R "$REPO" --title "$c $version" --notes-file "$DIST/$tag.notes.md" >/dev/null || die "$tag: could not update the notes"
  fi
  local have; have="$(gh release view "$tag" -R "$REPO" --json assets --jq '.assets[].name')"
  for n in "${assets[@]}"; do grep -qxF "$(basename "$n")" <<<"$have" || die "$tag: $(basename "$n") is not in the release"; done
}

mkdir -p "$DIST" "$HERE/.build"
rm -rf "$DIST/.stage"
SUMMARY=()
for c in "${COMPONENTS[@]}"; do
  dir="$(cd "$(src_dir "$c")" 2>/dev/null && pwd)" || die "$c: no source at $(src_dir "$c")"
  say "$c: checking the source in $dir"
  check_source "$c" "$dir"
  version="$(version_of "$c" "$dir")"; [ -n "$version" ] || die "$c: cannot find a version"
  tag="$c-v$version"
  sha="$(git -C "$dir" rev-parse --short HEAD)"
  case "$c" in cosyvoice) wanted=(linux-x86_64) ;; review-notebook) wanted=(any) ;; *) wanted=("${TARGETS[@]}") ;; esac
  case "$c" in cosyvoice) case " ${TARGETS[*]} " in *linux-x86_64*) ;; *) continue ;; esac ;; esac
  # what is already published stays as it is
  if out="$(gh release view "$tag" -R "$REPO" --json assets,body 2>&1)"; then
    todo=()
    for target in "${wanted[@]}"; do
      suffix="-$target"; [ "$target" != any ] || suffix=""
      case "$out" in *"$c-$version$suffix.tar.gz\""*) say "$tag: $target is already published" ;; *) todo+=("$target") ;; esac
    done
    [ ${#todo[@]} -gt 0 ] || { SUMMARY+=("unchanged  $tag"); continue; }
    [ "$c" = cosyvoice ] || case "$out" in *"$sha"*) ;; *) die "$tag was built from another commit than $sha; bump the version" ;; esac
    wanted=("${todo[@]}")
  elif ! printf '%s' "$out" | grep -qi "release not found"; then
    die "cannot tell whether $tag exists ($out); check the network and try again"
  fi
  built=()
  for target in "${wanted[@]}"; do
    say "$c: building $version for $target"
    if [ "$c" = review-notebook ]; then asset_path="$(set -e; pack_review_notebook "$dir" "$version")"  # bash 3.2 drops -e inside $( )
    else asset_path="$(set -e; make_asset "$c" "$dir" "$version" "$target")"; fi
    [ -f "$asset_path" ] || die "$c: nothing was built for $target"
    built+=("$asset_path")
  done
  if [ "$PUBLISH" = 1 ]; then
    say "$c: publishing $tag"
    if [ "$c" = review-notebook ]; then
      notes "$c" "$version" "$dir" "$sha" "$(basename "${built[0]}")" > "$DIST/$tag.notes.md"
      gh release create "$tag" "${built[0]}" "${built[0]}.sha256" -R "$REPO" --title "$c $version" --notes-file "$DIST/$tag.notes.md" --target main || die "$tag: could not publish"
    else
      publish "$c" "$version" "$dir" "$sha" "${wanted[@]}" -- "${built[@]}"
    fi
    for asset_path in "${built[@]}"; do SUMMARY+=("published  $tag  $(basename "$asset_path")"); done
  else
    for asset_path in "${built[@]}"; do SUMMARY+=("built      $tag  $(basename "$asset_path")  (dry run: nothing uploaded; add --publish)"); done
  fi
done
rm -rf "$DIST/.stage"
echo; printf '%s\n' "${SUMMARY[@]}"
