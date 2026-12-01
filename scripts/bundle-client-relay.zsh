#!/bin/zsh
set -euo pipefail
app=$1
shift
if ! (( $+commands[cargo] )) && [[ -x "$PWD/.build/guard-tools/cargo/bin/cargo" ]]; then
    export CARGO_HOME="$PWD/.build/guard-tools/cargo" RUSTUP_HOME="$PWD/.build/guard-tools/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
(( $+commands[cargo] )) || { print -u2 'Для сборки client-relay нужен Cargo и цели Rust для выбранных архитектур macOS.'; exit 1; }
export CARGO_TARGET_DIR="$PWD/.build/client-relay" MACOSX_DEPLOYMENT_TARGET=13.0
typeset -a bins
for arch in "$@"; do
    case "$arch" in
        arm64) target=aarch64-apple-darwin ;;
        x86_64) target=x86_64-apple-darwin ;;
        *) exit 2 ;;
    esac
    cargo build --locked --release --manifest-path Helpers/client-relay/Cargo.toml --target "$target"
    bins+=("$CARGO_TARGET_DIR/$target/release/relaydesk-client-relay")
done
helper="$app/Contents/Helpers/client-relay"
/bin/mkdir -p "${helper:h}"
if (( ${#bins[@]} == 1 )); then /bin/cp "${bins[1]}" "$helper"
else /usr/bin/lipo -create "${bins[@]}" -output "$helper"
fi
# Ship the license notices for the exact locked dependency graph.
notices="$app/Contents/Resources/ClientRelayLicenses"
/bin/mkdir -p "$notices"
python3 - "$notices" <<'PY'
import json, pathlib, shutil, subprocess, sys
meta = json.loads(subprocess.check_output(["cargo", "metadata", "--locked", "--offline", "--format-version=1", "--manifest-path", "Helpers/client-relay/Cargo.toml"]))
for package in meta["packages"]:
    if not package["source"]:
        continue
    root = pathlib.Path(package["manifest_path"]).parent
    files = [p for p in root.iterdir() if p.is_file() and p.name.lower().startswith(("license", "licence", "copying", "notice", "copyright"))]
    dest = pathlib.Path(sys.argv[1], package["name"] + "-" + package["version"])
    dest.mkdir(exist_ok=True)
    for path in files:
        shutil.copyfile(path, dest / path.name)
    (dest / 'package.txt').write_text((package.get("license") or "")+"\n"+(package.get("repository") or "")+"\n")
PY
