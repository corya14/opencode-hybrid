#!/bin/sh
# tests/test-merge-user-agents.sh — offline tests for merge-user-agents.sh
# and its wiring into install.sh / update.sh, plus the opencode.json config
# staging in install.sh: one private 0700 stage per install holds the
# snapshot and the merge result — a fresh target gets the exact baseline
# through a no-clobber ln (no Ruby), a config byte-identical to the baseline
# is a no-op (no Ruby), and a customized config is merged through
# merge-opencode.rb with the target's mode, owner and group carried onto the
# published file through a staged carrier. POSIX sh; no network, no live
# config: every merge case works in its own temp directory, and the installer
# cases install/update a temp destination from this checkout.
#
#   sh tests/test-merge-user-agents.sh
#
# Exits 0 when every case passes, 1 otherwise; one FAIL line per failure
# (stderr) and a final tally (stdout).
set -u

REPO=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
MERGE=$REPO/merge-user-agents.sh
PAYLOAD=$REPO/user/AGENTS.md
BEG='<!-- opencode-hybrid:scratch:begin -->'
ENDM='<!-- opencode-hybrid:scratch:end -->'

PASS=0
FAIL=0
OUT=''
RC=0

WORK=$(mktemp -d "${TMPDIR:-/tmp}/mua-tests.XXXXXX") || {
    echo 'cannot create work directory' >&2
    exit 1
}
# Physical work path: mktemp's template may sit behind a symlink (e.g. /var
# on macOS) and the message-path assertions compare against the resolved
# destination paths the installers print.
WORK=$(CDPATH= cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT

pass() { PASS=$((PASS + 1)); }
fail() {
    echo "FAIL: $1" >&2
    FAIL=$((FAIL + 1))
}
eq() { # eq DESC EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then pass; else fail "$1: expected [$2] got [$3]"; fi
}
has() { # has DESC NEEDLE — substring of the last runmerge output
    if [ -n "$2" ] && [ "${OUT#*"$2"}" != "$OUT" ]; then
        pass
    else
        fail "$1: output missing [$2]: $OUT"
    fi
}
runmerge() { # runmerge PAYLOAD DIR -> sets OUT and RC
    OUT=$(sh "$MERGE" "$1" "$2" 2>&1)
    RC=$?
}
noleft() { # noleft DESC DIR — no AGENTS.md.* temps left behind
    found=$(find "$2" -maxdepth 1 -name 'AGENTS.md.*' -print)
    if [ -z "$found" ]; then
        pass
    else
        fail "$1: temp files left behind: $(printf '%s' "$found" | tr '\n' ' ')"
    fi
}
nocfgleft() { # nocfgleft DESC DIR — no opencode.json.* stage/snapshot temps left behind
    found=$(find "$2" -maxdepth 1 -name 'opencode.json.*' -print)
    if [ -z "$found" ]; then
        pass
    else
        fail "$1: config stage temps left behind: $(printf '%s' "$found" | tr '\n' ' ')"
    fi
}
nlinks() {
    case $(uname -s) in
        Darwin) stat -f %l "$1" ;;
        *) stat -c %h "$1" ;;
    esac
}
mtime() {
    case $(uname -s) in
        Darwin) stat -f %m "$1" ;;
        *) stat -c %Y "$1" ;;
    esac
}
owner_gid() {
    case $(uname -s) in
        Darwin) stat -f %u:%g "$1" ;;
        *) stat -c %u:%g "$1" ;;
    esac
}
mkbom() { awk 'BEGIN { printf "\357\273\277" }'; }
mkpayload() { # mkpayload FILE — 5-line LF test payload
    printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM" > "$1"
}

# ---------------------------------------------------------------- syntax ---
d=$WORK/syntax
if sh -n "$MERGE" && sh -n "$REPO/install.sh" && sh -n "$REPO/update.sh" &&
    sh -n "$REPO/config-paths.sh" && sh -n "$0"; then
    pass
else
    fail 'syntax: sh -n'
fi

# ------------------------------------------------------- copy mode (absent) ---
d=$WORK/c01; mkdir -p "$d"
mkpayload "$d/pl"
runmerge "$d/pl" "$d"
eq 'c01 rc' 0 "$RC"
has 'c01 message' 'copied from payload'
if cmp -s "$d/pl" "$d/AGENTS.md"; then pass; else fail 'c01 bytes'; fi

d=$WORK/c02; mkdir -p "$d"
mkpayload "$d/pl"
chmod 640 "$d/pl"
runmerge "$d/pl" "$d"
eq 'c02 rc' 0 "$RC"
eq 'c02 mode' '-rw-r-----' "$(ls -l "$d/AGENTS.md" | awk '{print $1}')"

# A read-only target: the merge must not leave the temp unwritable, and the
# 0444 mode is carried over to the result.
d=$WORK/c02b; mkdir -p "$d"
mkpayload "$d/pl"
printf 'one\n' > "$d/AGENTS.md"
chmod 444 "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c02b rc' 0 "$RC"
has 'c02b message' 'appended'
eq 'c02b mode' '-r--r--r--' "$(ls -l "$d/AGENTS.md" | awk '{print $1}')"
{ printf 'one\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c02b bytes'; fi

# ------------------------------------------------------- append separators ---
d=$WORK/c03; mkdir -p "$d"
mkpayload "$d/pl"
: > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c03 rc' 0 "$RC"
has 'c03 message' 'appended'
if cmp -s "$d/pl" "$d/AGENTS.md"; then pass; else fail 'c03 bytes: empty target, no separator'; fi

# A BOM payload appended to an empty target keeps its BOM (the target is
# empty, so the payload bytes land at the file's start).
d=$WORK/c03b; mkdir -p "$d"
{ mkbom; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/pl"
: > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c03b rc' 0 "$RC"
has 'c03b message' 'appended'
if cmp -s "$d/pl" "$d/AGENTS.md"; then pass; else fail 'c03b bytes: BOM kept at file start'; fi

d=$WORK/c04; mkdir -p "$d"
mkpayload "$d/pl"
printf 'one\n' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c04 rc' 0 "$RC"
{ printf 'one\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c04 bytes: trailing LF, one separator'; fi

d=$WORK/c05; mkdir -p "$d"
mkpayload "$d/pl"
printf 'one' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c05 rc' 0 "$RC"
{ printf 'one\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c05 bytes: no trailing LF, two separators'; fi

d=$WORK/c06; mkdir -p "$d"
mkpayload "$d/pl"
printf 'one\r\n' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c06 rc' 0 "$RC"
{ printf 'one\r\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c06 bytes: trailing CRLF, one separator'; fi

d=$WORK/c07; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'ends'; head -c 1 /dev/zero; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c07 rc' 0 "$RC"
{ printf 'ends'; head -c 1 /dev/zero; printf '\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c07 bytes: trailing NUL, two separators'; fi

# --------------------------------------------- append idempotence and mtime ---
d=$WORK/c08; mkdir -p "$d"
mkpayload "$d/pl"
printf 'one\n' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c08 first run' 0 "$RC"
has 'c08 first message' 'appended'
m1=$(mtime "$d/AGENTS.md")
sleep 2
runmerge "$d/pl" "$d"
eq 'c08 second rc' 0 "$RC"
has 'c08 second message' 'already up to date'
m2=$(mtime "$d/AGENTS.md")
eq 'c08 mtime untouched' "$m1" "$m2"
{ printf 'one\n\n'; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c08 bytes'; fi

# ------------------------------------------------------------- replace mode ---
d=$WORK/c09; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'before\n'; printf '%s\n' "$BEG" 'old scratch' "$ENDM"; printf 'after\n'; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c09 rc' 0 "$RC"
has 'c09 message' 'block replaced'
{ printf 'before\n'; cat "$d/pl"; printf 'after\n'; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c09 bytes'; fi

d=$WORK/c10; mkdir -p "$d"
mkpayload "$d/pl"
{ printf '%s\n' "$BEG" 'old' "$ENDM"; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c10 rc' 0 "$RC"
has 'c10 message' 'block replaced'
if cmp -s "$d/pl" "$d/AGENTS.md"; then pass; else fail 'c10 bytes: block at offset 0'; fi

# CRLF opening marker -> CRLF replacement lines even though the payload is
# LF; the end marker's own LF terminator stays put (it lies outside the
# span), so the mixed file ends with END + LF only.
d=$WORK/c11; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'before\r\n'
  printf '%s\r\n' "$BEG" 'old'
  printf '%s\n' "$ENDM"
  printf 'after\n'
} > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c11 rc' 0 "$RC"
has 'c11 message' 'block replaced'
{ printf 'before\r\n'
  printf '%s\r\n' "$BEG" '# Scratch space' '' '- item'
  printf '%s\n' "$ENDM"
  printf 'after\n'
} > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c11 bytes: CRLF block, LF terminator kept'; fi

# End marker with no terminator: EOFF == size, no suffix, result ends at END.
d=$WORK/c12; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'x\n'; printf '%s\n' "$BEG" 'old'; printf '%s' "$ENDM"; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c12 rc' 0 "$RC"
has 'c12 message' 'block replaced'
{ printf 'x\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item'; printf '%s' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c12 bytes: END terminator none'; fi

# End marker with a CRLF terminator: both bytes stay put.
d=$WORK/c13; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'x\n'; printf '%s\n' "$BEG" 'old'; printf '%s\r\n' "$ENDM"; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c13 rc' 0 "$RC"
has 'c13 message' 'block replaced'
{ printf 'x\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item'; printf '%s\r\n' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c13 bytes: END terminator CRLF'; fi

# ------------------------------- replace idempotence, BOM and mixed EOLs ---
d=$WORK/c14; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'x\n'; printf '%s\n' "$BEG" 'old' "$ENDM"; printf 'y\n'; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c14 first run' 0 "$RC"
has 'c14 first message' 'block replaced'
m1=$(mtime "$d/AGENTS.md")
sleep 2
runmerge "$d/pl" "$d"
eq 'c14 second rc' 0 "$RC"
has 'c14 second message' 'already up to date'
m2=$(mtime "$d/AGENTS.md")
eq 'c14 mtime untouched' "$m1" "$m2"

d=$WORK/c15; mkdir -p "$d"
mkpayload "$d/pl"
{ mkbom; printf '%s\n' "$BEG" 'old' "$ENDM"; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c15 rc' 0 "$RC"
has 'c15 message' 'block replaced'
{ mkbom; cat "$d/pl"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c15 bytes: BOM before begin marker'; fi

d=$WORK/c16; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'a\r\nb\nc\n'; printf '%s\n' "$BEG" 'old' "$ENDM"; printf 'd\r\n'; } > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c16 rc' 0 "$RC"
has 'c16 message' 'block replaced'
{ printf 'a\r\nb\nc\n'; cat "$d/pl"; printf 'd\r\n'; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c16 bytes: mixed EOLs around the block'; fi

# ------------------------------------------------- refused target marker sets ---
# Each: RC 1, diagnostic, target bytes and mode untouched, no temps left
# behind.
refused() { # refused DESC DIR NEEDLE
    cp "$2/AGENTS.md" "$2/orig"
    m_before=$(ls -l "$2/AGENTS.md" | awk '{print $1}')
    runmerge "$2/pl" "$2"
    eq "$1 rc" 1 "$RC"
    has "$1 message" "$3"
    if cmp -s "$2/orig" "$2/AGENTS.md"; then pass; else fail "$1 bytes: target mutated"; fi
    m_after=$(ls -l "$2/AGENTS.md" | awk '{print $1}')
    eq "$1 mode" "$m_before" "$m_after"
    noleft "$1 temps" "$2"
}

d=$WORK/c17; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'top\n'; printf '%s\n' "$BEG" 'x' "$ENDM" '<!-- opencode-hybrid:scratch:custom -->'; printf 'bot\n'; } > "$d/AGENTS.md"
refused 'c17 malformed' "$d" 'malformed reserved marker line at line 5'

d=$WORK/c18; mkdir -p "$d"
mkpayload "$d/pl"
{ printf '%s\n' "$BEG" 'x' "$BEG" "$ENDM"; } > "$d/AGENTS.md"
refused 'c18 duplicate begin' "$d" 'duplicate begin marker line'

d=$WORK/c19; mkdir -p "$d"
mkpayload "$d/pl"
{ printf '%s\n' "$BEG" 'x' "$ENDM" "$ENDM"; } > "$d/AGENTS.md"
refused 'c19 duplicate end' "$d" 'duplicate end marker line'

d=$WORK/c20; mkdir -p "$d"
mkpayload "$d/pl"
{ printf '%s\n' "$BEG" 'x'; } > "$d/AGENTS.md"
refused 'c20 orphaned begin' "$d" 'orphaned begin marker line'

d=$WORK/c21; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'x\n'; printf '%s\n' "$ENDM"; } > "$d/AGENTS.md"
refused 'c21 orphaned end' "$d" 'orphaned end marker line'

d=$WORK/c22; mkdir -p "$d"
mkpayload "$d/pl"
{ printf '%s\n' "$ENDM" 'x' "$BEG" 'y'; } > "$d/AGENTS.md"
refused 'c22 reversed' "$d" 'end marker precedes begin marker'

# A read-only target with a malformed marker set: refused before any write,
# so the mode survives alongside the bytes.
d=$WORK/c40; mkdir -p "$d"
mkpayload "$d/pl"
{ printf 'top\n'; printf '%s\n' "$BEG" 'x' "$ENDM" '<!-- opencode-hybrid:scratch:custom -->'; printf 'bot\n'; } > "$d/AGENTS.md"
chmod 444 "$d/AGENTS.md"
refused 'c40 malformed, read-only target' "$d" 'malformed reserved marker line at line 5'

# ---------------------------------------------------- refused target shapes ---
d=$WORK/c23; mkdir -p "$d"
mkpayload "$d/pl"
printf '%s\n' "$BEG" 'old' "$ENDM" > "$d/real.md"
ln -s "$d/real.md" "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c23 rc' 1 "$RC"
has 'c23 message' 'target is a symlink'

d=$WORK/c24; mkdir -p "$d"
mkpayload "$d/pl"
ln -s "$d/nowhere.md" "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c24 rc' 1 "$RC"
has 'c24 message' 'target is a symlink'

d=$WORK/c25; mkdir -p "$d"
mkpayload "$d/pl"
mkdir "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c25 rc' 1 "$RC"
has 'c25 message' 'target is not a regular file'

# ------------------------------------------------------ payload validation ---
d=$WORK/c26; mkdir -p "$d"
printf '%s\n' '# not a marker' 'x' "$ENDM" > "$d/pl"
runmerge "$d/pl" "$d"
eq 'c26 rc' 1 "$RC"
has 'c26 message' 'payload first line is not the begin marker'
if [ ! -e "$d/AGENTS.md" ]; then pass; else fail 'c26: target created despite invalid payload'; fi

d=$WORK/c27; mkdir -p "$d"
printf '%s\n' "$BEG" 'x' '# tail' > "$d/pl"
runmerge "$d/pl" "$d"
eq 'c27 rc' 1 "$RC"
has 'c27 message' 'payload last line is not the end marker'

d=$WORK/c28; mkdir -p "$d"
printf '%s\n' "$BEG" 'x opencode-hybrid:scratch:mid y' "$ENDM" > "$d/pl"
runmerge "$d/pl" "$d"
eq 'c28 rc' 1 "$RC"
has 'c28 message' 'reserved marker line inside the block body'

d=$WORK/c29; mkdir -p "$d"
: > "$d/pl"
runmerge "$d/pl" "$d"
eq 'c29 rc' 1 "$RC"
has 'c29 message' 'payload is empty or a single line'

d=$WORK/c30; mkdir -p "$d"
printf '%s\r\n' "$BEG" '# Scratch space' '' '- item' "$ENDM" > "$d/pl"
printf 'pre\n' > "$d/AGENTS.md"
printf '%s\n' "$BEG" 'old' "$ENDM" >> "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c30 rc' 0 "$RC"
has 'c30 message' 'block replaced'
{ printf 'pre\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c30 bytes: CRLF payload normalized to LF block'; fi

d=$WORK/c31; mkdir -p "$d"
{ mkbom; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/pl"
printf 'pre\n' > "$d/AGENTS.md"
printf '%s\n' "$BEG" 'old' "$ENDM" >> "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c31 rc' 0 "$RC"
has 'c31 message' 'block replaced'
{ printf 'pre\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c31 bytes: payload BOM stripped'; fi

# Payload BOM stripped when appending to nonempty input; the snapshot's own
# bytes are preserved as-is.
d=$WORK/c31b; mkdir -p "$d"
{ mkbom; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/pl"
printf 'pre\n' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c31b rc' 0 "$RC"
has 'c31b message' 'appended'
{ printf 'pre\n'; printf '\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c31b bytes: payload BOM stripped on append'; fi

# The BOM-stripped append stays well-formed: a repeat merge of the same
# target reports already up to date and leaves the bytes and mtime untouched.
d=$WORK/c31c; mkdir -p "$d"
{ mkbom; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/pl"
printf 'pre\n' > "$d/AGENTS.md"
runmerge "$d/pl" "$d"
eq 'c31c first run' 0 "$RC"
has 'c31c first message' 'appended'
m1=$(mtime "$d/AGENTS.md")
sleep 2
runmerge "$d/pl" "$d"
eq 'c31c second rc' 0 "$RC"
has 'c31c second message' 'already up to date'
m2=$(mtime "$d/AGENTS.md")
eq 'c31c mtime untouched' "$m1" "$m2"
{ printf 'pre\n'; printf '\n'; printf '%s\n' "$BEG" '# Scratch space' '' '- item' "$ENDM"; } > "$d/exp"
if cmp -s "$d/exp" "$d/AGENTS.md"; then pass; else fail 'c31c bytes'; fi

# ------------------------------------------------------ argument diagnostics ---
d=$WORK/c32; mkdir -p "$d"
mkpayload "$d/pl"
ln -s "$d/pl" "$d/pl-link"
OUT=$(sh "$MERGE" "$d/pl-link" "$d" 2>&1)
RC=$?
eq 'c32 rc' 1 "$RC"
has 'c32 message' 'payload is not a regular file'

d=$WORK/c33; mkdir -p "$d"
mkpayload "$d/pl"
OUT=$(sh "$MERGE" "$d/pl" "$d/pl" 2>&1)
RC=$?
eq 'c33 rc' 1 "$RC"
has 'c33 message' 'target directory is not a directory'

OUT=$(sh "$MERGE" 2>&1)
RC=$?
eq 'c34 rc' 1 "$RC"
has 'c34 message' 'usage: sh merge-user-agents.sh'

# ------------------------------------------------------- installer wiring ---
# install.sh: temp destination, AGENTS.md created from the shipped payload,
# the exact baseline published from the private stage, platform local agent
# installed.
DEST=$WORK/dest-install
mkdir -p "$DEST"
OUT=$(printf '%s\n' "$DEST" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c35 install rc' 0 "$RC"
has 'c35 install message' 'Installed in'
has 'c35 merge message' 'copied from payload'
if cmp -s "$PAYLOAD" "$DEST/AGENTS.md"; then pass; else fail 'c35: AGENTS.md not byte-for-byte the payload'; fi
if cmp -s "$REPO/baseline.json" "$DEST/opencode.json"; then pass; else fail 'c35: opencode.json not the baseline'; fi
# The fresh target's config is the staged baseline published with the
# no-clobber ln: it carries the baseline file's mode and ends up a single
# hard link once the stage side is unlinked, and no stage temp survives.
has 'c35 config message' 'copied from baseline'
eq 'c35 config mode' "$(ls -l "$REPO/baseline.json" | awk '{print $1}')" "$(ls -l "$DEST/opencode.json" | awk '{print $1}')"
eq 'c35 config link count' 1 "$(nlinks "$DEST/opencode.json")"
nocfgleft 'c35 config stage temps' "$DEST"
if [ -f "$DEST/agents/local.md" ] && [ -f "$DEST/agents/hybrid.md" ]; then
    pass
else
    fail 'c35: agents not installed'
fi
# A fresh install ships neither mail companion agent.
if [ ! -e "$DEST/agents/gmail.md" ] && [ ! -e "$DEST/agents/unsubscribe.md" ]; then
    pass
else
    fail 'c35: mail companion agents installed'
fi
# The installed baseline carries no mail MCP registrations.
if grep -Eiq 'gmail|unsubscribe' "$DEST/opencode.json"; then
    fail 'c35: mail MCP in the installed baseline'
else
    pass
fi
# No unsubscribe PATH warning survives (the merge warning stays).
case "$OUT" in
    *unsubscribe*) fail 'c35: unsubscribe PATH warning survived' ;;
    *) pass ;;
esac
case "$OUT" in
    *'opencode.json is merged'*) pass ;;
    *) fail 'c35: merge warning missing' ;;
esac

# Test refusal only against a disposable checkout.
probe=$WORK/checkout-probe
mkdir -p "$probe/skills"
cp "$REPO/install.sh" "$REPO/config-paths.sh" "$probe/"
OUT=$(printf '%s\n' "$probe/skills" | sh "$probe/install.sh" 2>&1)
RC=$?
eq 'c36 refused rc' 1 "$RC"
has 'c36 refused message' 'Choose a directory outside the checkout'
if [ ! -e "$probe/skills/AGENTS.md" ]; then pass; else fail 'c36: merge ran despite refusal'; fi

# update.sh: default answers re-pin the agents and run the merge (the
# already-current block is left untouched); custom guidance is appended.
DEST=$WORK/dest-update
mkdir -p "$DEST"
OUT=$(printf '%s\n' "$DEST" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c37 install rc' 0 "$RC"
if cmp -s "$REPO/agents/coordinator.md" "$DEST/agents/coordinator.md"; then pass; else fail 'c37: coordinator not copied exactly'; fi
OUT=$(printf '%s\n' "$DEST" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c37 update rc' 0 "$RC"
has 'c37 merge message' 'Merged'
has 'c37 up to date' 'already up to date'
eq 'c37 hybrid pin' 'model: "openai/gpt-6.2-sol#medium"' "$(grep '^model:' "$DEST/agents/hybrid.md")"
eq 'c37 expert pin' 'model: "openai/gpt-6.3-astra#medium"' "$(grep '^model:' "$DEST/agents/expert.md")"
eq 'c37 worker pin' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' "$(grep '^model:' "$DEST/agents/worker.md")"
eq 'c37 coordinator pin' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' "$(grep '^model:' "$DEST/agents/coordinator.md")"
if cmp -s "$PAYLOAD" "$DEST/AGENTS.md"; then pass; else fail 'c37: AGENTS.md changed on a no-op merge'; fi

# update.sh: Luna re-pins every shipped local agent — qybrid, local and scout
# plain, worker/verifier/coordinator with #high; hybrid keeps the primary and expert the
# expert model. Machine-local gmail/unsubscribe companions (private additions,
# no longer shipped) are skipped: their pins stay untouched, and the Luna
# prompt no longer mentions them. The update also never touches
# opencode.json: a synthetic, noncredentialed MCP entry planted in the
# installed config survives byte-for-byte.
printf -- '---\nmodel: "native/machine-local"\n---\n' > "$DEST/agents/gmail.md"
printf -- '---\nmodel: "native/machine-local"\n---\n' > "$DEST/agents/unsubscribe.md"
{ sed '$d' "$REPO/baseline.json"; printf ',\n  "mcp": {\n    "servers": {\n      "synthetic": {\n        "type": "local",\n        "command": ["synthetic-mcp.py"],\n        "protocol": "legacy",\n        "codemode": false\n      }\n    }\n  }\n}\n'; } > "$DEST/opencode.json"
if grep -q 'synthetic-mcp.py' "$DEST/opencode.json"; then
    pass
else
    fail 'c38: synthetic MCP entry missing from the fixture config'
fi
cp "$DEST/opencode.json" "$WORK/c38-opencode-before"
OUT=$(printf '%s\n' "$DEST" '' '' 'y' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c38 update rc' 0 "$RC"
if cmp -s "$WORK/c38-opencode-before" "$DEST/opencode.json"; then
    pass
else
    fail 'c38: opencode.json changed during the update'
fi
eq 'c38 hybrid pin' 'model: "openai/gpt-6.2-sol#medium"' "$(grep '^model:' "$DEST/agents/hybrid.md")"
eq 'c38 expert pin' 'model: "openai/gpt-6.3-astra#medium"' "$(grep '^model:' "$DEST/agents/expert.md")"
eq 'c38 qybrid pin' 'model: "openai/gpt-6-luna"' "$(grep '^model:' "$DEST/agents/qybrid.md")"
eq 'c38 local pin' 'model: "openai/gpt-6-luna"' "$(grep '^model:' "$DEST/agents/local.md")"
eq 'c38 scout pin' 'model: "openai/gpt-6-luna"' "$(grep '^model:' "$DEST/agents/scout.md")"
eq 'c38 worker pin' 'model: "openai/gpt-6-luna#high"' "$(grep '^model:' "$DEST/agents/worker.md")"
eq 'c38 verifier pin' 'model: "openai/gpt-6-luna#high"' "$(grep '^model:' "$DEST/agents/verifier.md")"
eq 'c38 coordinator pin' 'model: "openai/gpt-6-luna#high"' "$(grep '^model:' "$DEST/agents/coordinator.md")"
eq 'c38 gmail untouched' 'model: "native/machine-local"' "$(grep '^model:' "$DEST/agents/gmail.md")"
eq 'c38 unsubscribe untouched' 'model: "native/machine-local"' "$(grep '^model:' "$DEST/agents/unsubscribe.md")"
case "$OUT" in
    *Gmail*|*unsubscribe*) fail 'c38: Luna prompt still mentions Gmail/unsubscribe: $OUT' ;;
    *) pass ;;
esac

OUT=$(printf '%s\n' "$DEST" '' '' 'n' 'test/local#low' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c38a custom variant rc' 0 "$RC"
eq 'c38a coordinator variant' 'model: "test/local#low"' "$(grep '^model:' "$DEST/agents/coordinator.md")"

# update.sh: default answers again — the coordinator pin round-trips back to
# the shipped #high pin.
OUT=$(printf '%s\n' "$DEST" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c38b round-trip rc' 0 "$RC"
eq 'c38b coordinator pin restored' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' "$(grep '^model:' "$DEST/agents/coordinator.md")"

# update.sh: an older install without agents/coordinator.md — the missing file
# is skipped and never created, and the other agents still re-pin.
legacy=$WORK/dest-legacy
mkdir -p "$legacy"
OUT=$(printf '%s\n' "$legacy" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c38c legacy install rc' 0 "$RC"
rm "$legacy/agents/coordinator.md"
OUT=$(printf '%s\n' "$legacy" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c38c legacy update rc' 0 "$RC"
if [ ! -e "$legacy/agents/coordinator.md" ]; then pass; else fail 'c38c: update created the missing coordinator file'; fi
has 'c38c re-pin message' 'Updated hybrid.md'

# update.sh: an AGENTS.md without markers gets the block appended.
printf 'custom guidance\n' > "$DEST/AGENTS.md"
OUT=$(printf '%s\n' "$DEST" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c39 update rc' 0 "$RC"
has 'c39 append message' 'appended'
mkdir -p "$WORK/c39"
{ printf 'custom guidance\n'; printf '\n'; cat "$PAYLOAD"; } > "$WORK/c39/exp"
if cmp -s "$WORK/c39/exp" "$DEST/AGENTS.md"; then pass; else fail 'c39 bytes: custom guidance preserved'; fi

# ------------------------------- checkout protection, symlinked managed children ---
# The installer and the updater must refuse a config directory that is the
# checkout root, a descendant of it, or a case-aliased duplicate of either,
# before anything is created, merged or re-pinned. The stale branches run
# against a disposable copy of the checkout, so a regression that writes
# through (the merge appending to the copy's AGENTS.md, the re-pins rewriting
# the copy's agent pins) is detectable and confined to the copy.
CK=$WORK/checkout
mkdir -p "$CK"
for item in AGENTS.md baseline.json install.sh update.sh merge-user-agents.sh merge-opencode.rb config-paths.sh; do
    cp "$REPO/$item" "$CK/"
done
cp -R "$REPO/agents" "$CK/agents"
cp -R "$REPO/user" "$CK/user"
# A stale pin in the copy: a re-pin through the copy would rewrite it, so its
# survival proves no write reached the checkout.
sed 's|^model:.*|model: "stale/before"|' "$REPO/agents/hybrid.md" > "$CK/agents/hybrid.md"

# Updater: the config directory is the checkout root itself — the stale
# branch: the merge would append to the copy's AGENTS.md and the re-pins
# would rewrite its pins.
OUT=$(printf '%s\n' "$CK" '' '' '' '' | sh "$CK/update.sh" 2>&1)
RC=$?
eq 'c41 root rc' 1 "$RC"
has 'c41 root message' 'Choose a directory outside the checkout'
if cmp -s "$REPO/AGENTS.md" "$CK/AGENTS.md"; then
    pass
else
    fail 'c41 root: the copy AGENTS.md was mutated'
fi
eq 'c41 root pin' 'model: "stale/before"' "$(grep '^model:' "$CK/agents/hybrid.md")"

# Updater: a descendant of the checkout (the agents directory).
OUT=$(printf '%s\n' "$CK/agents" '' '' '' '' | sh "$CK/update.sh" 2>&1)
RC=$?
eq 'c42 descendant rc' 1 "$RC"
has 'c42 descendant message' 'Choose a directory outside the checkout'
if cmp -s "$REPO/AGENTS.md" "$CK/AGENTS.md"; then
    pass
else
    fail 'c42 descendant: the copy AGENTS.md was mutated'
fi
eq 'c42 descendant pin' 'model: "stale/before"' "$(grep '^model:' "$CK/agents/hybrid.md")"

# Updater: a case-aliased descendant. On a case-insensitive file system the
# alias is the checkout itself; on a case-sensitive one it is a distinct path
# that does not exist — the refusal must precede any creation, so no alias
# tree may appear either.
upper_ck=$WORK/CHECKOUT/AGENTS
upper_ck_existed=no
if [ -e "$upper_ck" ]; then
    upper_ck_existed=yes
fi
OUT=$(printf '%s\n' "$upper_ck" '' '' '' '' | sh "$CK/update.sh" 2>&1)
RC=$?
eq 'c43 alias rc' 1 "$RC"
has 'c43 alias message' 'Choose a directory outside the checkout'
if [ "$upper_ck_existed" = no ]; then
    if [ ! -e "$upper_ck" ]; then
        pass
    else
        fail 'c43 alias: an alias tree was created despite the refusal'
    fi
fi

# Updater: reject a different descendant through a directory alias.
mkdir -p "$CK/skills"
ln -s "$CK" "$WORK/checkout-link"
OUT=$(printf '%s\n' "$WORK/checkout-link/skills" '' '' '' '' | sh "$CK/update.sh" 2>&1)
RC=$?
eq 'c44 aliased checkout rc' 1 "$RC"
has 'c44 aliased checkout message' 'Choose a directory outside the checkout'
if [ ! -e "$CK/skills/AGENTS.md" ]; then
    pass
else
    fail 'c44 aliased checkout: merge ran despite refusal'
fi

# Installer: a non-existent destination under the checkout copy — an
# unchecked mkdir -p would create it inside the copy; the refusal must
# precede the mkdir.
OUT=$(printf '%s\n' "$CK/install-probe" | sh "$CK/install.sh" 2>&1)
RC=$?
eq 'c45 install probe rc' 1 "$RC"
has 'c45 install probe message' 'Choose a directory outside the checkout'
if [ ! -e "$CK/install-probe" ]; then
    pass
else
    fail 'c45 install probe: a checkout directory was created despite the refusal'
fi

# Updater: a config directory without an agents directory fails closed with
# its own diagnostic instead of a cd error.
d=$WORK/c46; mkdir -p "$d"
OUT=$(printf '%s\n' "$d" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c46 agents missing rc' 1 "$RC"
has 'c46 agents missing message' 'agents directory is missing or not a directory'

# Installer: a symlinked agents/ child pointing into the checkout fails the
# install closed, before the merge or the copy — and the checkout is never
# written through (no local.md lands in it).
cp "$CK/agents/hybrid.md" "$WORK/c47-hybrid-before.md"
d=$WORK/c47-dest; mkdir -p "$d"
ln -s "$CK/agents" "$d/agents"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c47 symlinked agents rc' 1 "$RC"
has 'c47 symlinked agents message' 'A managed destination child is a symlink'
has 'c47 symlinked agents path' "$d/agents"
if [ ! -e "$d/AGENTS.md" ]; then
    pass
else
    fail 'c47: merge ran despite refusal'
fi
if cmp -s "$WORK/c47-hybrid-before.md" "$CK/agents/hybrid.md"; then
    pass
else
    fail 'c47: the checkout agents were written through'
fi
if [ ! -e "$CK/agents/local.md" ]; then
    pass
else
    fail 'c47: local.md was written into the checkout'
fi

# Installer: the overwritten opencode.json is a managed output too — a
# symlinked baseline target fails the install before the copy.
d=$WORK/c48-dest; mkdir -p "$d"
printf 'sentinel\n' > "$d/json-target"
cp "$d/json-target" "$WORK/c48-orig"
ln -s "$d/json-target" "$d/opencode.json"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c48 symlinked baseline rc' 1 "$RC"
has 'c48 symlinked baseline message' 'A managed destination child is a symlink'
has 'c48 symlinked baseline path' "$d/opencode.json"
if cmp -s "$WORK/c48-orig" "$d/json-target"; then
    pass
else
    fail 'c48: the link target was overwritten'
fi

# Installer: the platform local agent target (agents/local.md) is a managed
# output too.
d=$WORK/c49-dest; mkdir -p "$d/agents"
printf 'sentinel\n' > "$d/local-target"
cp "$d/local-target" "$WORK/c49-orig"
ln -s "$d/local-target" "$d/agents/local.md"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c49 symlinked local.md rc' 1 "$RC"
has 'c49 symlinked local.md message' 'A managed destination child is a symlink'
has 'c49 symlinked local.md path' "$d/agents/local.md"
if cmp -s "$WORK/c49-orig" "$d/local-target"; then
    pass
else
    fail 'c49: the link target was overwritten'
fi
if [ ! -e "$d/AGENTS.md" ]; then
    pass
else
    fail 'c49: merge ran despite refusal'
fi

# Installer: the merged AGENTS.md is preflighted before the merge — the
# preflight message fires, not the merge's own target check.
d=$WORK/c50-dest; mkdir -p "$d"
printf 'sentinel\n' > "$d/agents-target"
cp "$d/agents-target" "$WORK/c50-orig"
ln -s "$d/agents-target" "$d/AGENTS.md"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c50 symlinked AGENTS.md rc' 1 "$RC"
has 'c50 symlinked AGENTS.md message' 'A managed destination child is a symlink'
has 'c50 symlinked AGENTS.md path' "$d/AGENTS.md"
if cmp -s "$WORK/c50-orig" "$d/agents-target"; then
    pass
else
    fail 'c50: the link target was overwritten'
fi

# Installer: unrelated destination paths are never inspected — a link that
# is not a managed output must not fail the install.
d=$WORK/c51-dest; mkdir -p "$d"
ln -s "$REPO/AGENTS.md" "$d/backup"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c51 unrelated symlink rc' 0 "$RC"
has 'c51 unrelated symlink message' 'Installed in'

# Updater: a symlinked agents/ child is refused before anything is read or
# written — and pointed at the checkout copy, a write-through regression
# would rewrite the copy's stale pin.
d=$WORK/c52-dest; mkdir -p "$d"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c52 install rc' 0 "$RC"
rm -rf "$d/agents"
ln -s "$CK/agents" "$d/agents"
OUT=$(printf '%s\n' "$d" '' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c52 symlinked agents rc' 1 "$RC"
has 'c52 symlinked agents message' 'A managed destination child is a symlink'
eq 'c52 pin still stale' 'model: "stale/before"' "$(grep '^model:' "$CK/agents/hybrid.md")"

# A relative path with no slash still resolves from the caller, not the repo.
OUT=$(cd "$WORK" && printf '%s\n' 'relative config' | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c53 relative install rc' 0 "$RC"
if cmp -s "$PAYLOAD" "$WORK/relative config/AGENTS.md"; then pass; else fail 'c53 payload bytes'; fi

# Bad guidance must abort both entrypoints before any existing pin or
# opencode.json changes. The fixtures are intentionally unlike the defaults.
d=$WORK/relative\ config
printf '%s\n' '<!-- opencode-hybrid:scratch:begin -->' > "$d/AGENTS.md"
printf '%s\n' '{"sentinel":true}' > "$d/opencode.json"
cp "$d/AGENTS.md" "$WORK/c54-agents-before"
cp "$d/opencode.json" "$WORK/c54-config-before"
cp "$d/agents/hybrid.md" "$WORK/c54-hybrid-before"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c54 malformed install rc' 1 "$RC"
has 'c54 malformed install message' 'orphaned begin marker'
OUT=$(printf '%s\n' "$d" 'example/changed' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c54 malformed update rc' 1 "$RC"
has 'c54 malformed update message' 'orphaned begin marker'
if cmp -s "$d/AGENTS.md" "$WORK/c54-agents-before"; then pass; else fail 'c54 guidance changed'; fi
if cmp -s "$d/opencode.json" "$WORK/c54-config-before"; then pass; else fail 'c54 config changed'; fi
if cmp -s "$d/agents/hybrid.md" "$WORK/c54-hybrid-before"; then pass; else fail 'c54 pin changed'; fi
# The install case stages the merge before the AGENTS merge refuses it (the
# sentinel config differs from the baseline): the stage and the snapshot are
# cleaned up on the failure and the config never reaches publication.
nocfgleft 'c54 config stage temps' "$d"

# Managed copy destinations must not redirect writes through a hard link
# or put the copied file inside an unexpected directory.
d=$WORK/c55-dest; mkdir -p "$d"
printf '%s\n' sentinel > "$WORK/c55-sentinel"
ln "$WORK/c55-sentinel" "$d/opencode.json"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c55 hard-linked config rc' 1 "$RC"
has 'c55 hard-linked config message' 'multiple hard links'
eq 'c55 external link unchanged' sentinel "$(cat "$WORK/c55-sentinel")"
if [ ! -e "$d/AGENTS.md" ]; then pass; else fail 'c55 guidance written'; fi
d=$WORK/c56-dest; mkdir -p "$d/opencode.json"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c56 directory config rc' 1 "$RC"
has 'c56 directory config message' 'not a regular file'
if [ ! -e "$d/AGENTS.md" ]; then pass; else fail 'c56 guidance written'; fi

# A parent traversal after a link follows the filesystem, not the
# spelling of the path. Leave the distinct logical destination alone.
d=$WORK/c57
mkdir -p "$d/a/config" "$d/b/sub" "$d/b/config"
ln -s ../b/sub "$d/a/link"
printf '%s\n' logical > "$d/a/config/AGENTS.md"
printf '%s\n' physical > "$d/b/config/AGENTS.md"
OUT=$(printf '%s\n' "$d/a/link/../config" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c57 physical install rc' 0 "$RC"
eq 'c57 logical guidance unchanged after install' logical "$(cat "$d/a/config/AGENTS.md")"
{ printf 'physical\n\n'; cat "$PAYLOAD"; } > "$d/expected"
if cmp -s "$d/b/config/AGENTS.md" "$d/expected"; then pass; else fail 'c57 physical guide not merged'; fi
OUT=$(printf '%s\n' "$d/a/link/../config" 'example/physical' '' '' '' | sh "$REPO/update.sh" 2>&1)
RC=$?
eq 'c57 physical update rc' 0 "$RC"
eq 'c57 physical pin' 'model: "example/physical"' "$(grep '^model:' "$d/b/config/agents/hybrid.md")"
eq 'c57 logical guidance unchanged after update' logical "$(cat "$d/a/config/AGENTS.md")"

# -------------------------------------- opencode.json config staging (install) ---
# The installer stages opencode.json privately under the destination after the
# path preflight and publishes after the AGENTS merge and the copies.

# A customized config is merged through merge-opencode.rb: the private
# additions survive alongside the baseline, the published file carries the
# target's mode, owner and group (444 — the carrier is made writable,
# written through and the mode re-applied, and its uid/gid verified against
# the target's), and no stage or snapshot temp survives.
d=$WORK/c58-dest; mkdir -p "$d"
cat > "$d/opencode.json" <<'EOF'
{
  "$schema": "https://fixture.invalid/schema",
  "default_agent": "before",
  "model": "fixture/old",
  "providers": {
    "basalt": {
      "settings": {"baseURL": "https://fixture.invalid/v1"},
      "models": {"qwen4-35b-a3b-nvfp4-64k": {"stale": true}, "custom": {"name": "Local"}}
    },
    "custom": {"models": {"example": {"name": "Custom provider"}}}
  },
  "mcp": {"servers": {"synthetic": {"type": "local", "command": ["synthetic-mcp.py"]}}}
}
EOF
chmod 444 "$d/opencode.json"
cp "$d/opencode.json" "$WORK/c58-opencode-before"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c58 install rc' 0 "$RC"
has 'c58 install message' 'Installed in'
has 'c58 config message' 'opencode.json: merged'
if grep -q 'synthetic-mcp.py' "$d/opencode.json"; then
    pass
else
    fail 'c58: private MCP entry lost in the merge'
fi
if ruby -rjson -e '
    actual, baseline, original = ARGV.map { |file| JSON.parse(File.binread(file)) }
    original_names = original.fetch("providers")
    basalt = actual.fetch("providers").fetch("basalt")
    defaults = baseline.fetch("providers").fetch("basalt")
    expected_models = original_names.fetch("basalt").fetch("models").merge(defaults.fetch("models"))
    exit(%w[$schema default_agent model].all? { |key| actual[key] == baseline[key] } &&
      basalt["models"] == expected_models &&
      basalt["settings"] == original_names.dig("basalt", "settings") &&
      basalt["package"] == defaults["package"] &&
      actual.dig("providers", "custom") == original_names["custom"] &&
      actual["mcp"] == original["mcp"])
  ' "$d/opencode.json" "$REPO/baseline.json" "$WORK/c58-opencode-before"; then
    pass
else
    fail 'c58: baseline ownership rules or custom settings not preserved'
fi
if cmp -s "$REPO/baseline.json" "$d/opencode.json"; then
    fail 'c58: merged config byte-identical to the baseline (the private key must differ)'
else
    pass
fi
eq 'c58 config mode' '-r--r--r--' "$(ls -l "$d/opencode.json" | awk '{print $1}')"
eq 'c58 config owner preserved' "$(owner_gid "$WORK/c58-opencode-before")" "$(owner_gid "$d/opencode.json")"
nocfgleft 'c58 config stage temps' "$d"

# A second install over the merged config is a no-op when the merge result
# equals the current bytes: the file is not replaced and the mtime survives.
m1=$(mtime "$d/opencode.json")
sleep 2
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c58b second rc' 0 "$RC"
has 'c58b second message' 'already up to date'
m2=$(mtime "$d/opencode.json")
eq 'c58b mtime untouched' "$m1" "$m2"
eq 'c58b mode still carried' '-r--r--r--' "$(ls -l "$d/opencode.json" | awk '{print $1}')"
if grep -q 'synthetic-mcp.py' "$d/opencode.json"; then
    pass
else
    fail 'c58b: private MCP entry lost on the second install'
fi
nocfgleft 'c58b config stage temps' "$d"

# A permissions-only edit after the carrier was copied must not be undone.
d=$WORK/config-permission-race; mkdir -p "$d" "$WORK/race-bin"
cp "$WORK/c58-opencode-before" "$d/opencode.json"
chmod 640 "$d/opencode.json"
cat > "$WORK/race-bin/cp" <<'EOF'
#!/bin/sh
/bin/cp "$@" || exit
case ${3-} in */pub/opencode.json) chmod 600 "$2" ;; esac
EOF
chmod +x "$WORK/race-bin/cp"
OUT=$(printf '%s\n' "$d" | PATH="$WORK/race-bin:$PATH" sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'concurrent permission edit rc' 1 "$RC"
has 'concurrent permission edit diagnostic' 'permissions or file identity changed'
eq 'concurrent permission edit preserved' '-rw-------' "$(ls -l "$d/opencode.json" | awk '{print $1}')"
if cmp -s "$WORK/c58-opencode-before" "$d/opencode.json"; then
    pass
else
    fail 'config replaced despite concurrent permission edit'
fi
nocfgleft 'concurrent permission edit temps' "$d"

# A malformed opencode.json is refused by the merge before any content is
# written: the config stays in place, no AGENTS.md or agents/ is created and
# no stage or snapshot temp survives.
d=$WORK/c59-dest; mkdir -p "$d"
printf '{"sentinel":true' > "$d/opencode.json"
cp "$d/opencode.json" "$WORK/c59-before"
OUT=$(printf '%s\n' "$d" | sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c59 rc' 1 "$RC"
has 'c59 message' 'merge-opencode.rb failed'
case "$OUT" in
    *'Installed in'*) fail 'c59: install completed despite the refusal' ;;
    *) pass ;;
esac
if cmp -s "$WORK/c59-before" "$d/opencode.json"; then
    pass
else
    fail 'c59: the config was replaced despite the refusal'
fi
if [ ! -e "$d/AGENTS.md" ]; then
    pass
else
    fail 'c59: AGENTS.md written despite the refusal'
fi
if [ ! -e "$d/agents" ]; then
    pass
else
    fail 'c59: agents written despite the refusal'
fi
nocfgleft 'c59 config stage temps' "$d"

# The shared parser must not silently collapse keys or round private values.
d=$WORK/config-parser; mkdir -p "$d"
cfg_refused() {
    desc=$1
    printf '%s' "$2" > "$d/snapshot"
    printf '%s' untouched > "$d/stage"
    OUT=$(ruby "$REPO/merge-opencode.rb" "$REPO/baseline.json" "$d/snapshot" "$d/stage" 2>&1)
    RC=$?
    eq "$desc rc" 1 "$RC"
    eq "$desc stage unchanged" untouched "$(cat "$d/stage")"
    case "$OUT" in
        *fixture-private*) fail "$desc echoed input" ;;
        'merge-opencode: '*) pass ;;
        *) fail "$desc did not emit a merge diagnostic" ;;
    esac
}
cfg_refused 'duplicate decoded key' '{"fixture-private":1,"\u0066ixture-private":2}'
cfg_refused 'inline comment' '{"fixture-private": /* ignored by some parsers */ 1}'
cfg_refused 'trailing comma' '{"fixture-private":1,}'
cfg_refused 'wrong provider container' '{"providers":{"basalt":{"models":null}}}'
cfg_refused 'lone surrogate' '{"fixture-private":"\uDC00"}'
cfg_refused 'mispaired surrogate' '{"fixture-private":"\uD800\u0041"}'
{ mkbom; cat <<'EOF'
{"int":98765432109876543210987654321,"val":1.234567890123456789e-120,"glyph":"\uD83D\uDE00\uF900"}
EOF
} > "$d/snapshot"
OUT=$(ruby "$REPO/merge-opencode.rb" "$REPO/baseline.json" "$d/snapshot" "$d/stage" 2>&1)
RC=$?
eq 'exact number and Unicode merge rc' 0 "$RC"
if grep -qF '98765432109876543210987654321' "$d/stage" &&
   grep -qF '1.234567890123456789e-120' "$d/stage" &&
   ruby -rjson -e 'exit(JSON.parse(File.binread(ARGV[0]))["glyph"] == "\u{1F600}\uF900")' "$d/stage"; then
    pass
else
    fail 'parser changed exact numbers or Unicode values'
fi

# A PATH without ruby: the tool symlinks below are the ones the installer and
# the AGENTS merge use; ruby is deliberately not among them.
noruby=$WORK/noruby-bin; mkdir -p "$noruby"
for tool in sh dirname uname stat find cp mkdir mktemp cat cmp mv ln rm rmdir chmod awk dd od head tail tr wc; do
    tp=$(command -v "$tool" 2>/dev/null) || tp=''
    if [ -n "$tp" ]; then
        ln -s "$tp" "$noruby/$tool"
    fi
done

# A config byte-identical to the baseline is a no-op with no Ruby on PATH:
# the snapshot inside the stage decides it, no merge runs, the bytes and the
# mtime stay, and the stage is cleaned up with the snapshot inside it.
d=$WORK/c60-dest; mkdir -p "$d"
cp "$REPO/baseline.json" "$d/opencode.json"
m1=$(mtime "$d/opencode.json")
sleep 2
OUT=$(printf '%s\n' "$d" | PATH="$noruby" sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c60 rc' 0 "$RC"
has 'c60 message' 'already up to date'
if cmp -s "$REPO/baseline.json" "$d/opencode.json"; then
    pass
else
    fail 'c60: the identical config was rewritten'
fi
m2=$(mtime "$d/opencode.json")
eq 'c60 mtime untouched' "$m1" "$m2"
nocfgleft 'c60 config stage temps' "$d"

# A customized config with no Ruby on PATH is refused before the merge
# result is staged: the config stays in place, no AGENTS.md is created and
# the stage and snapshot are cleaned up with nothing left behind.
d=$WORK/c61-dest; mkdir -p "$d"
printf '{"sentinel":true}\n' > "$d/opencode.json"
cp "$d/opencode.json" "$WORK/c61-before"
OUT=$(printf '%s\n' "$d" | PATH="$noruby" sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c61 rc' 1 "$RC"
has 'c61 message' 'Ruby 2.6+'
if cmp -s "$WORK/c61-before" "$d/opencode.json"; then
    pass
else
    fail 'c61: the config changed despite the refusal'
fi
if [ ! -e "$d/AGENTS.md" ]; then
    pass
else
    fail 'c61: AGENTS.md written despite the refusal'
fi
nocfgleft 'c61 config stage temps' "$d"

# Ruby 2.5 on the PATH is refused too: merge-opencode.rb requires 2.6+.
fakebin=$WORK/fakebin; mkdir -p "$fakebin"
printf '#!/bin/sh\nprintf 2.5.9\n' > "$fakebin/ruby"
chmod +x "$fakebin/ruby"
d=$WORK/c62-dest; mkdir -p "$d"
printf '{"sentinel":true}\n' > "$d/opencode.json"
cp "$d/opencode.json" "$WORK/c62-before"
OUT=$(printf '%s\n' "$d" | PATH="$fakebin:$PATH" sh "$REPO/install.sh" 2>&1)
RC=$?
eq 'c62 rc' 1 "$RC"
has 'c62 message' 'Ruby 2.6+'
if cmp -s "$WORK/c62-before" "$d/opencode.json"; then
    pass
else
    fail 'c62: the config changed despite the refusal'
fi
if [ ! -e "$d/AGENTS.md" ]; then
    pass
else
    fail 'c62: AGENTS.md written despite the refusal'
fi
nocfgleft 'c62 config stage temps' "$d"

# ------------------------------------------------------------------ tally ---
echo "merge-user-agents tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
