#!/bin/sh
# merge-user-agents.sh — merge the shipped scratch block into a config
# directory's AGENTS.md. POSIX sh only; invoked by install.sh and update.sh
# as:  sh merge-user-agents.sh PAYLOAD TARGET_DIR
#
#   PAYLOAD     path to the shipped user/AGENTS.md, whose first line is the
#               begin marker and whose last line is the end marker
#   TARGET_DIR  the OpenCode config directory; the file merged into is
#               TARGET_DIR/AGENTS.md
#
# The markers are stable, standalone lines:
#   <!-- opencode-hybrid:scratch:begin -->
#   <!-- opencode-hybrid:scratch:end -->
#
# Semantics:
#   - target absent             -> byte-for-byte copy of the payload, created
#                                  without clobbering: a staged file named
#                                  AGENTS.md is hard-linked into the config
#                                  directory, failing if that name exists
#   - target, no markers        -> payload appended preserving target bytes;
#                                  separator: no bytes when the target is
#                                  empty, one LF when its final byte is LF,
#                                  two LFs otherwise (the final byte is read
#                                  through od so a NUL survives and pipeline
#                                  errors surface instead of looking like LF);
#                                  a payload leading BOM is stripped when
#                                  appending to nonempty input, where it would
#                                  sit mid-file and read as a malformed marker
#   - target with one complete  -> only the span from the start of the begin
#     marker block                 marker line through the end marker TEXT is
#                                 replaced (everything between the markers is
#                                 scratch space). The end marker's original
#                                 trailing CRLF/LF or lack thereof stays put
#                                 (it lies outside the span), and replacement
#                                 lines use the opening marker's EOL style
#                                 (CRLF if the begin line ended CRLF, else LF)
#
# Guarantees:
#   - the payload is validated in every mode: its first line is exactly the
#     begin marker (a leading UTF-8 BOM is tolerated), its last line exactly
#     the end marker, and no other line carries the reserved token; nothing
#     is written before that check passes
#   - the target is snapshotted privately before scanning and slicing, and
#     every byte-range copy reads the snapshot; the target must be a regular,
#     non-symlink file — dangling links, directories, fifos and devices are
#     refused — and must still be a regular, non-symlink file holding the
#     snapshot's bytes immediately before replacement, otherwise the merge
#     fails. The snapshot and the re-check narrow the window for a concurrent
#     mutation but cannot close it: a writer that changes the target after
#     this last check can still be overwritten by the rename (the copy mode's
#     link is the exception — it fails atomically when the target exists)
#   - every line containing the reserved token opencode-hybrid:scratch:
#     is reserved: it must be exactly a marker line (a leading UTF-8 BOM on
#     the first line is tolerated and preserved even when the begin marker
#     sits on that first line), and the markers must appear exactly once
#     each, begin before end. Malformed, duplicated, reversed and orphaned
#     reserved lines are refused before any mutation
#   - other bytes survive untouched: mixed line endings, trailing
#     whitespace and a missing final LF, via LC_ALL=C byte scan and
#     byte-range copies (dd), no Python
#   - identical results are not rewritten, so the target's mtime survives a
#     no-op merge; every write is staged on the same filesystem and uses an
#     atomic rename, the target's mode is carried over with chmod (applied
#     after the content build, so a read-only target does not leave the temp
#     unwritable), and temps are cleaned up on failure
set -eu

BEGIN='<!-- opencode-hybrid:scratch:begin -->'
END='<!-- opencode-hybrid:scratch:end -->'
TOK='opencode-hybrid:scratch:'

die() {
    echo "merge-user-agents: $1" >&2
    exit 1
}

[ $# -eq 2 ] || die 'usage: sh merge-user-agents.sh PAYLOAD TARGET_DIR'
payload=$1
targetdir=$2

[ -n "$payload" ] && [ -n "$targetdir" ] || die 'usage: sh merge-user-agents.sh PAYLOAD TARGET_DIR'
[ -f "$payload" ] && [ ! -L "$payload" ] || die "payload is not a regular file: $payload"
[ -d "$targetdir" ] || die "target directory is not a directory: $targetdir"

target=$targetdir/AGENTS.md

# Refuse symlinked (including dangling) and nonregular targets before any
# other mutation.
if [ -e "$target" ] || [ -L "$target" ]; then
    [ -L "$target" ] && die "target is a symlink: $target"
    [ -f "$target" ] || die "target is not a regular file: $target"
fi

tmp=''
stage=''
snap=''
cleanup() {
    if [ -n "$tmp" ]; then rm -f "$tmp"; fi
    if [ -n "$stage" ]; then rmdir "$stage"; fi
    if [ -n "$snap" ]; then rm -f "$snap"; fi
}
trap cleanup EXIT

stage_file() {
    stage=$(mktemp -d "$target.XXXXXX")
    tmp=$stage/AGENTS.md
}

# Validate the payload in every mode: at least two lines, the first exactly
# the begin marker (a leading UTF-8 BOM is tolerated), the last exactly the
# end marker, and no reserved token on any line in between.
pinfo=$(LC_ALL=C awk -v beg="$BEGIN" -v fin="$END" -v tok="$TOK" '
    { a[NR] = $0 }
    END {
        if (NR < 2) { print "invalid:short"; exit }
        s = a[1]
        if (substr(s, 1, 3) == "\357\273\277") s = substr(s, 4)
        if (length(s) > 0 && substr(s, length(s), 1) == "\r") s = substr(s, 1, length(s) - 1)
        if (s != beg) { print "invalid:first"; exit }
        s = a[NR]
        if (length(s) > 0 && substr(s, length(s), 1) == "\r") s = substr(s, 1, length(s) - 1)
        if (s != fin) { print "invalid:last"; exit }
        for (i = 2; i < NR; i++)
            if (index(a[i], tok) > 0) { print "invalid:reserved"; exit }
        print "ok"
    }
' "$payload") || die "cannot scan payload: $payload"
case $pinfo in
    ok) ;;
    invalid:short)
        die "payload is empty or a single line: expected the begin marker first and the end marker last: $payload"
        ;;
    invalid:first)
        die "payload first line is not the begin marker: $payload"
        ;;
    invalid:last)
        die "payload last line is not the end marker: $payload"
        ;;
    invalid:reserved)
        die "payload carries a reserved marker line inside the block body: $payload"
        ;;
    *)
        die "unexpected payload scan result: $pinfo"
        ;;
esac

# Give the staged file its final basename and pass the config directory
# itself to ln/mv. They cannot treat an unexpected AGENTS.md as a directory
# to put the staging file into.
if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    stage_file
    cp -p "$payload" "$tmp"
    if [ -e "$target" ] || [ -L "$target" ]; then
        die "target appeared during merge: $target"
    fi
    if ln "$tmp" "$targetdir/"; then
        rm -f "$tmp"
        tmp=''
        echo "Merged $target: copied from payload"
    else
        die "cannot create target without overwriting: $target"
    fi
    exit 0
fi

# Scan mode: snapshot the target's bytes first; every scan and byte-range
# copy below reads the snapshot, never the live target.
snap=$(mktemp "$target.XXXXXX")
cat "$target" > "$snap"

# Scan reserved marker lines in the LC_ALL=C byte domain. Lines are split on
# LF; a trailing CR is part of the line. One status line is printed:
#   none                     no reserved lines at all (append mode)
#   block BSTART BSTYLE ESTART EOFF
#                            one complete block; BSTART/EOFF are byte offsets,
#                            BSTYLE is lf|crlf, EOFF is just past the end
#                            marker TEXT (its line terminator stays in place)
#   malformed:LINE           reserved line that is not exactly a marker line
#   duplicate:begin|end      same marker more than once
#   orphaned:begin|end       one marker without the other
#   reversed                 end marker precedes the begin marker
info=$(LC_ALL=C awk -v beg="$BEGIN" -v fin="$END" -v tok="$TOK" '
    BEGIN {
        off = 0; nb = 0; ne = 0
        bstart = 0; bstyle = "lf"; estart = 0; bad = 0; badline = 0
    }
    {
        s = $0
        boff = 0
        if (NR == 1 && substr(s, 1, 3) == "\357\273\277") {
            s = substr(s, 4)
            boff = 3
        }
        t = s
        cr = 0
        if (length(t) > 0 && substr(t, length(t), 1) == "\r") {
            t = substr(t, 1, length(t) - 1)
            cr = 1
        }
        if (index(s, tok) > 0) {
            if (t == beg) {
                nb++
                if (nb == 1) {
                    bstart = off + boff
                    if (cr) bstyle = "crlf"
                }
            } else if (t == fin) {
                ne++
                if (ne == 1) estart = off
            } else if (!bad) {
                bad = 1
                badline = NR
            }
        }
        off += length($0) + 1
    }
    END {
        if (bad) {
            print "malformed:" badline
        } else if (nb > 1) {
            print "duplicate:begin"
        } else if (ne > 1) {
            print "duplicate:end"
        } else if (nb > 0 && ne == 0) {
            print "orphaned:begin"
        } else if (ne > 0 && nb == 0) {
            print "orphaned:end"
        } else if (nb == 0 && ne == 0) {
            print "none"
        } else if (estart < bstart) {
            print "reversed"
        } else {
            print "block " bstart " " bstyle " " estart " " (estart + length(fin))
        }
    }
' "$snap") || die "cannot scan target for marker lines: $target"

status=${info%%[: ]*}
case $status in
    none)
        # Append mode: payload bytes appended with the separator rule.
        stage_file
        {
            cat "$snap"
            # Separator: no bytes when empty, one LF when the final byte is
            # LF (decimal 10), two LFs otherwise. The final byte goes through
            # od -tu1 so a NUL byte is not lost to the shell and a failed
            # read shows up as empty output instead of looking like LF.
            if [ -s "$snap" ]; then
                last=$(LC_ALL=C tail -c 1 "$snap" | od -An -tu1 | tr -d ' \n') ||
                    die "cannot read final byte of $target"
                case "$last" in
                    10) printf '\n' ;;
                    '') die "cannot read final byte of $target" ;;
                    *) printf '\n\n' ;;
                esac
                # A payload leading BOM is stripped when the target is
                # nonempty: mid-file it would sit before the begin marker
                # line, where it is not a BOM position and a later merge's
                # marker scan would read the line as malformed.
                pfirst=$(head -c 3 "$payload" | od -An -tx1 | tr -d ' \n') ||
                    die "cannot read leading bytes of payload: $payload"
                case $pfirst in
                    efbbbf) tail -c +4 "$payload" ;;
                    *) cat "$payload" ;;
                esac
            else
                cat "$payload"
            fi
        } > "$tmp"
        verb=appended
        ;;
    block)
        rest=${info#block }
        set -f
        # shellcheck disable=SC2086
        set -- $rest
        set +f
        [ $# -eq 4 ] || die "bad marker scan result: $info"
        bstart=$1; bstyle=$2; estart=$3; eoff=$4
        case $bstyle in
            lf|crlf) ;;
            *) die "bad marker scan result: $info" ;;
        esac
        case $bstart$estart$eoff in
            *[!0-9]*) die "bad marker scan result: $info" ;;
        esac
        # Replace mode: rebuild the file as prefix bytes + payload lines in
        # the opening marker EOL style + suffix bytes. The end marker's
        # original terminator (CRLF/LF/none) lies past EOFF and is kept.
        size=$(( $(wc -c < "$snap") ))
        stage_file
        {
            dd if="$snap" bs=1 skip=0 count="$bstart" 2>/dev/null
            LC_ALL=C awk -v style="$bstyle" '
                BEGIN { eol = (style == "crlf") ? "\r\n" : "\n" }
                NR == 1 { sub(/^\357\273\277/, "") }
                {
                    sub(/\r$/, "")
                    if (NR > 1) printf eol
                    printf "%s", $0
                }
            ' "$payload"
            if [ "$eoff" -lt "$size" ]; then
                dd if="$snap" bs=1 skip="$eoff" 2>/dev/null
            fi
        } > "$tmp"
        verb='block replaced'
        ;;
    malformed)
        die "malformed reserved marker line at line ${info#malformed:} of $target"
        ;;
    duplicate)
        die "duplicate ${info#duplicate:} marker line in $target"
        ;;
    orphaned)
        die "orphaned ${info#orphaned:} marker line in $target"
        ;;
    reversed)
        die "end marker precedes begin marker in $target"
        ;;
    *)
        die "unexpected marker scan result: $info"
        ;;
esac

# Immediately before replacement: the target must still be a regular,
# non-symlink file holding the snapshot's bytes. A concurrent writer that
# changes the target after this check can still be overwritten by the rename
# below: the sequence narrows the window but cannot close it.
if [ ! -f "$target" ] || [ -L "$target" ] || ! cmp -s "$target" "$snap"; then
    die "target changed or was replaced during merge: $target"
fi

# Carry the target's mode over to the merged temp. The mode is applied last,
# after the content build: copying it onto the temp beforehand (cp -p) would
# leave the temp unwritable for a read-only target and the content rewrite
# could not truncate it open.
case $(uname -s) in
    Darwin)
        # %p prints the raw mode; a regular file's 10 file-type prefix is
        # stripped when present (a bare permission value passes through
        # unchanged, and chmod masks file-type bits either way).
        target_mode=$(stat -f %p "$target") || die "cannot read mode of $target"
        target_mode=${target_mode#10}
        ;;
    *)
        target_mode=$(stat -c %a "$target") || die "cannot read mode of $target"
        ;;
esac
chmod "$target_mode" "$tmp" || die "cannot apply mode $target_mode to the merged file"

# cmp distinguishes identical (0), different (1) and an I/O error (2+);
# only 1 justifies the rename.
rc=0
cmp -s "$snap" "$tmp" || rc=$?
case $rc in
    0)
        rm -f "$tmp"
        tmp=''
        echo "Merged $target: already up to date"
        ;;
    1)
        if [ ! -f "$target" ] || [ -L "$target" ] || ! cmp -s "$snap" "$target"; then
            die "target changed or was replaced during merge: $target"
        fi
        mv -f "$tmp" "$targetdir/"
        tmp=''
        echo "Merged $target: $verb"
        ;;
    *)
        die "cmp failed comparing $target with the merged result (status $rc)"
        ;;
esac
