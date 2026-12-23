#!/bin/sh
set -eu
# Physical checkout path: resolves symlinked/aliased directories (e.g. /tmp
# on macOS) so the boundary check and the payload/helper lookups are physical.
# Captured before the script descends into $dest/agents.
src=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
. "$src/config-paths.sh"

printf 'OpenCode config directory [%s/.config/opencode]: ' "$HOME"
IFS= read -r dest
dest=${dest:-"$HOME/.config/opencode"}
case $dest in '~/'*) dest=$HOME/${dest#*/} ;; esac

# Conservative boundary on the raw answer, before anything is resolved or
# read (mirroring the PowerShell twin's OrdinalIgnoreCase check): a case
# alias of the checkout — or of a path inside it — is refused on every host.
case "$(lower_path "$dest")/" in
    "$(lower_path "$src")/"*)
        echo 'Choose a directory outside the checkout.' >&2
        exit 1
        ;;
esac

# The config directory must exist; pwd -P resolves symlinked components so
# the boundary walk compares physical paths.
dest_phys=$(phys_dir "$dest") || {
    echo "Cannot resolve the config directory physically (missing or not a directory): $dest" >&2
    exit 1
}
# The physical destination is the checkout root or a descendant of it (a
# symlinked or aliased path resolved here to the same place): refuse.
if inside_checkout "$dest_phys"; then
    echo 'Choose a directory outside the checkout.' >&2
    exit 1
fi
dest=$dest_phys

# Fail closed on a symlinked managed destination child — the merged AGENTS.md
# and the agents/ directory the re-pins write through — decided from the entry
# itself, never by following the path; a link redirecting either into the
# checkout would redirect the writes through it. The agents directory must be
# a directory in its own right.
for child in AGENTS.md agents; do
    if [ -L "$dest/$child" ]; then
        echo "A managed destination child is a symlink: $dest/$child" >&2
        exit 1
    fi
done
if [ ! -d "$dest/agents" ]; then
    echo "agents directory is missing or not a directory: $dest/agents" >&2
    exit 1
fi

# Independent check: the physical agents directory must sit outside the
# checkout in its own right — a directory that resolves into the checkout is
# refused even when $dest itself is outside it.
agents_phys=$(phys_dir "$dest/agents") || {
    echo "cannot resolve $dest/agents physically" >&2
    exit 1
}
if inside_checkout "$agents_phys"; then
    echo 'Choose a directory outside the checkout.' >&2
    exit 1
fi
cd "$dest/agents"

primary=openai/gpt-6.2-sol#medium
expert=openai/gpt-6.3-astra#medium
local_model=basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k
printf 'Primary model (hybrid) [%s]: ' "$primary"
IFS= read -r answer
primary=${answer:-$primary}
printf 'Expert model [%s]: ' "$expert"
IFS= read -r answer
expert=${answer:-$expert}
printf 'Use GPT-6 Luna (OpenAI) for local agents, including Gmail and unsubscribe? [y/N]: '
IFS= read -r answer
case $answer in
    [Yy]|[Yy][Ee][Ss]) local_model=openai/gpt-6-luna ;;
    *)
        printf 'Local model [%s]: ' "$local_model"
        IFS= read -r answer
        local_model=${answer:-$local_model}
        ;;
esac
for model in "$primary" "$expert" "$local_model"; do
    printf '%s\n' "$model" | grep -Eq '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.:/-]+(#[a-zA-Z0-9_.-]+)?$' ||
        { echo 'Expected provider/model or provider/model#variant' >&2; exit 1; }
done

# AGENTS.md: created or merged with the shipped scratch block after the model
# answers are validated and before the re-pins write anything. A malformed
# marker set or a symlinked/nonregular destination fails the merge and, with
# it, the update.
sh "$src/merge-user-agents.sh" "$src/user/AGENTS.md" "$dest"

for agent in hybrid expert local qybrid scout worker verifier gmail unsubscribe; do
    file=$agent.md
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    model=$local_model
    case $agent in
        hybrid) model=$primary ;;
        expert) model=$expert ;;
        worker|verifier) case $model in *'#'*) ;; *) model=$model#high ;; esac ;;
    esac
    line=$(LC_ALL=C awk '
        NR == 1 { sub(/^\357\273\277/, ""); if ($0 !~ /^---\r?$/) exit; next }
        /^---\r?$/ { if (count == 1) print number; exit }
        /^model:/ { number = NR; count++ }
    ' "$file")
    if [ -z "$line" ]; then
        echo "Skipping $file: expected one frontmatter model line" >&2
        continue
    fi
    tmp=$(mktemp "./$file.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    cp -p "$file" "$tmp"
    sed "${line}s|^model:[^$(printf '\r')]*|model: \"$model\"|" "$file" > "$tmp"
    mv "$tmp" "$file"
    echo "Updated $file"
done
