#!/bin/sh
set -eu
src=$(CDPATH= cd "$(dirname "$0")" && pwd)
case $(uname -s) in
    Darwin) os=mac ;;
    Linux) os=lin ;;
    MINGW*|MSYS*|CYGWIN*) os=win ;;
    *) echo "Unsupported host OS" >&2; exit 1 ;;
esac

if ! command -v unsubscribe.py >/dev/null 2>&1; then
    echo 'Warning: unsubscribe.py is not executable on PATH. The unsubscribe MCP will be unavailable.' >&2
fi
echo "This overwrites opencode.json and matching files. Back up your config first."
printf 'OpenCode config directory [%s/.config/opencode]: ' "$HOME"
IFS= read -r dest
dest=${dest:-"$HOME/.config/opencode"}
case $dest in '~/'*) dest=$HOME/${dest#*/} ;; esac
mkdir -p "$dest"
dest=$(CDPATH= cd "$dest" && pwd -P)
cd "$src"
case "$dest/" in
    "$(pwd -P)/"*) echo 'Choose a directory outside the checkout.' >&2; exit 1 ;;
esac

find agents commands skills -name __pycache__ -prune -o -type f \
    ! -name '*.pyc' ! -name '.DS_Store' ! -path 'agents/local-*.md' -print |
while IFS= read -r file; do
    mkdir -p "$dest/${file%/*}"
    cp -f "$file" "$dest/$file"
done
cp -f "agents/local-$os.md" "$dest/agents/local.md"
cp -f baseline.json "$dest/opencode.json"
echo "Installed in $dest"
