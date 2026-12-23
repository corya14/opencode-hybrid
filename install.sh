#!/bin/sh
set -eu
# Physical checkout path: resolves symlinked/aliased directories (e.g. /tmp
# on macOS) so the boundary check and the payload/helper lookups are physical.
src=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
. "$src/config-paths.sh"
case $(uname -s) in
    Darwin) os=mac ;;
    Linux) os=lin ;;
    MINGW*|MSYS*|CYGWIN*) os=win ;;
    *) echo "Unsupported host OS" >&2; exit 1 ;;
esac

# preflight_file REL — fail closed on a symlink among the components of
# $dest/REL (a directory component redirected elsewhere, or a single file
# target replaced by a link) for one shipped managed output, mirroring the
# PowerShell twin's Test-ManagedDestSafe. Only the managed outputs are
# inspected; unrelated destination paths are never looked at. Status 1 on a
# symlink, non-directory component, or unsafe file leaf.
preflight_file() {
    pf_p=$dest
    pf_rest=$1
    while [ -n "$pf_rest" ]; do
        case $pf_rest in
            */*) pf_comp=${pf_rest%%/*}; pf_rest=${pf_rest#*/} ;;
            *) pf_comp=$pf_rest; pf_rest='' ;;
        esac
        pf_p=$pf_p/$pf_comp
        if [ -L "$pf_p" ]; then
            echo "A managed destination child is a symlink: $pf_p" >&2
            return 1
        fi
        if [ -n "$pf_rest" ] && [ -e "$pf_p" ] && [ ! -d "$pf_p" ]; then
            echo "A managed destination child is not a directory: $pf_p" >&2
            return 1
        fi
        if [ -z "$pf_rest" ] && [ -e "$pf_p" ] && [ "$1" != AGENTS.md ]; then
            if [ ! -f "$pf_p" ]; then
                echo "A managed destination child is not a regular file: $pf_p" >&2
                return 1
            fi
            # The existing installer copies in place; never write through a
            # name for a file also linked elsewhere.
            case $os in
                mac) pf_links=$(stat -f %l "$pf_p") || return 1 ;;
                *) pf_links=$(stat -c %h "$pf_p") || return 1 ;;
            esac
            if [ "$pf_links" != 1 ]; then
                echo "A managed destination child has multiple hard links: $pf_p" >&2
                return 1
            fi
        fi
    done
}

if ! command -v unsubscribe.py >/dev/null 2>&1; then
    echo 'Warning: unsubscribe.py is not executable on PATH. The unsubscribe MCP will be unavailable.' >&2
fi
echo "This overwrites opencode.json and matching files. Back up your config first."
printf 'OpenCode config directory [%s/.config/opencode]: ' "$HOME"
IFS= read -r dest
dest=${dest:-"$HOME/.config/opencode"}
case $dest in '~/'*) dest=$HOME/${dest#*/} ;; esac

# Conservative boundary on the raw answer, before mkdir could create anything
# (mirroring the PowerShell twin's OrdinalIgnoreCase check): a case alias of
# the checkout — or of a path inside it — is refused on every host, even when
# the alias does not exist yet.
case "$(lower_path "$dest")/" in
    "$(lower_path "$src")/"*)
        echo 'Choose a directory outside the checkout.' >&2
        exit 1
        ;;
esac

# The nearest existing ancestor decides where mkdir -p starts creating; the
# components below it are all absent. An ancestor already inside the checkout
# means the mkdir would create directories in the checkout, so it is resolved
# physically (spaces safe) and compared before anything is created. A
# checkout-internal directory cannot be created below an outside ancestor: it
# would have to be an existing ancestor of the checkout root, which this walk
# would have found. The check after the mkdir is the authority.
pre=$dest
while [ -n "$pre" ] && [ ! -d "$pre" ]; do
    case $pre in
        */*) pre=${pre%/*} ;;
        *) pre=. ;;
    esac
done
[ -n "$pre" ] || pre=/
pre_phys=$(phys_dir "$pre") || {
    echo "cannot resolve $pre physically" >&2
    exit 1
}
if inside_checkout "$pre_phys"; then
    echo 'Choose a directory outside the checkout.' >&2
    exit 1
fi

mkdir -p "$dest"
dest_phys=$(phys_dir "$dest") || {
    echo "cannot resolve $dest physically" >&2
    exit 1
}
cd "$src"
# The physical destination is the checkout root or a descendant of it (a
# symlinked or aliased path resolved here to the same place): refuse.
if inside_checkout "$dest_phys"; then
    echo 'Choose a directory outside the checkout.' >&2
    exit 1
fi
dest=$dest_phys

# Shipped files to copy, with their destination-relative paths (the platform
# local-*.md variants, caches and .DS_Store excluded).
shipped=$(find agents commands skills -name __pycache__ -prune -o -type f \
    ! -name '*.pyc' ! -name '.DS_Store' ! -path 'agents/local-*.md' -print)

# Fail closed on a symlinked managed destination child before the merge or the
# copies write anything: a directory component pointing into the checkout, a
# single file redirected into it, the merged AGENTS.md or the overwritten
# opencode.json would redirect the writes through it.
for file in AGENTS.md opencode.json agents/local.md; do
    preflight_file "$file"
done
while IFS= read -r file; do
    [ -n "$file" ] || continue
    preflight_file "$file"
done <<EOF
$shipped
EOF

# AGENTS.md: created or merged with the shipped scratch block after the
# destination is validated and before any other content is written. A
# malformed marker set or a symlinked/nonregular destination fails the merge
# and, with it, the install.
sh merge-user-agents.sh user/AGENTS.md "$dest"

while IFS= read -r file; do
    [ -n "$file" ] || continue
    mkdir -p "$dest/${file%/*}"
    cp -f "$file" "$dest/$file"
done <<EOF
$shipped
EOF
cp -f "agents/local-$os.md" "$dest/agents/local.md"
cp -f baseline.json "$dest/opencode.json"
echo "Installed in $dest"
