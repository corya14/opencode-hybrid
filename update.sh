#!/bin/sh
set -eu
printf 'OpenCode config directory [%s/.config/opencode]: ' "$HOME"
IFS= read -r dest
dest=${dest:-"$HOME/.config/opencode"}
case $dest in '~/'*) dest=$HOME/${dest#*/} ;; esac
cd "$dest/agents"

primary=openai/gpt-6.1-sol#medium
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
