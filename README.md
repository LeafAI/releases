# releases

Prebuilt binaries of LeafAI command-line tools for macOS (Apple Silicon) and Linux (x86_64), and the `review-notebook` VS Code extension. Each tool has its own releases,
tagged `<tool>-v<version>`, so they are versioned and published on their own.

| tool | what it is | latest tag |
|---|---|---|
| `compere` | hosts a code review, a talk or a podcast in the browser | see [releases](https://github.com/LeafAI/releases/releases?q=compere-v) |
| `whisper` | offline speech-to-text for the command line | see [releases](https://github.com/LeafAI/releases/releases?q=whisper-v) |
| `speaker` | text-to-speech MCP server and player | see [releases](https://github.com/LeafAI/releases/releases?q=speaker-v) |
| `cosyvoice` | the programs `speaker` runs for its CosyVoice 3 voice on Linux; `speaker` downloads them itself | see [releases](https://github.com/LeafAI/releases/releases?q=cosyvoice-v) |
| `review-notebook` | VS Code extension and scripts that play a review from notebooks (any system) | see [releases](https://github.com/LeafAI/releases/releases?q=review-notebook-v) |

## Install

Every file has a `.sha256` next to it: check it before installing.

```sh
TOOL=compere VERSION=0.4.28         # a tool and a version from the releases page
case "$(uname -s)-$(uname -m)" in Darwin-arm64) TARGET=darwin-arm64 ;; Linux-x86_64) TARGET=linux-x86_64 ;; *) echo "no build for this machine" >&2; exit 1 ;; esac
ASSET=$TOOL-$VERSION-$TARGET.tar.gz
BASE=https://github.com/LeafAI/releases/releases/download/$TOOL-v$VERSION
curl -fsSL -O $BASE/$ASSET -O $BASE/$ASSET.sha256
shasum -a 256 -c $ASSET.sha256 2>/dev/null || sha256sum -c $ASSET.sha256
tar -xzf $ASSET && mkdir -p ~/.local/bin && install -m 755 ${ASSET%.tar.gz}/$TOOL ~/.local/bin/$TOOL
```

The Linux binaries need glibc 2.34 or newer (Amazon Linux 2023, RHEL 9, Ubuntu 22.04, Debian 12). `speaker` and `whisper` also need
OpenSSL 3, ALSA's library and libstdc++ (`libssl3 libasound2 libstdc++6` on Debian and Ubuntu, `openssl-libs alsa-lib libstdc++` elsewhere).
A server without a sound card can still write speech to a file (`speaker speak --no-play --output FILE`).

`review-notebook` is installed another way; its release page has the commands.

The binaries are not signed or notarized. A file downloaded with `curl` is not quarantined, so macOS runs it.
If you downloaded one in a browser, run `xattr -d com.apple.quarantine <tool>` once.

Every binary is built with the build machine's paths removed. The macOS ones link nothing but macOS's own libraries.

## Publish (maintainers)

`release.sh` builds, checks and publishes. It needs an Apple Silicon Mac with Go, Rust, bun, `git` and an
authenticated `gh`; for the Linux builds also Homebrew `llvm@21`, `lld@21`, `cmake`, `ninja` and `rustup target add x86_64-unknown-linux-gnu`
(see `linux.sh`: it cross-builds against Amazon Linux 2023 packages pinned by checksum, without a container). The source checkouts are expected next to this one (`../compere`, `../whisper`, `../TTS` for
speaker; set `OSS_DIR` to change where) and at `../../review-notebook` (`REVIEW_NOTEBOOK_SRC`). The scripts of
review-notebook are published as source: name what must not be in them in `PRIVATE_NAMES` (a grep pattern).

```sh
./release.sh                       # dry run for everything: build, check, pack into dist/; uploads nothing
./release.sh compere --publish     # publish one tool as compere-v<version>
./release.sh all --publish         # publish everything that is not published yet
./release.sh speaker --target linux-x86_64 --publish   # one platform only
./release.sh compere --version 0.3.2 --publish   # name a version that is not the newest tag
```

It refuses to publish when the checkout is dirty, is not the remote's tip of its release branch (compere and
whisper `main`, speaker `mistral.rs`, review-notebook `master`), when a binary still names this machine, is not for
its platform, needs a newer glibc than 2.34 (Linux) or links a non-macOS library (macOS). A published file is never replaced: bump the version.
A release that lacks a platform gets it added, when the source is still at the commit it was built from.
The version comes from `Cargo.toml` (whisper, speaker), `package.json` (review-notebook) or the newest `v*` tag (compere, which must have no
commits after it unless `--version` is given).

If GitHub is unreachable or slow from your network, set a proxy for the run: `RELEASE_PROXY=http://127.0.0.1:1080 ./release.sh all --publish`.
A failed upload is safe to run again: an existing release is detected and a missing asset is reported, never silently replaced.
