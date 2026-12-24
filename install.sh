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

# require_ruby — the merge over an existing, customized opencode.json runs
# through merge-opencode.rb, which needs Ruby 2.6+ (stdlib JSON) on PATH; the
# check runs before the merge result is staged, so a machine without it fails
# closed with the installer's own diagnostic. The fresh-target case (the
# exact baseline) and a config already byte-identical to the baseline never
# reach it.
require_ruby() {
    command -v ruby >/dev/null 2>&1 || {
        echo 'A customized opencode.json is merged through merge-opencode.rb, which requires Ruby 2.6+; no ruby was found on PATH.' >&2
        exit 1
    }
    rv=$(ruby -e 'print RUBY_VERSION' 2>/dev/null) || {
        echo "cannot query the ruby version ($(command -v ruby))" >&2
        exit 1
    }
    rmaj=${rv%%.*}
    rmin=${rv#*.}
    rmin=${rmin%%.*}
    case $rmaj$rmin in
        *[!0-9]*|'')
            echo "unexpected ruby version string: $rv" >&2
            exit 1
            ;;
    esac
    if [ "$rmaj" -lt 2 ] || { [ "$rmaj" -eq 2 ] && [ "$rmin" -lt 6 ]; }; then
        echo "merge-opencode.rb requires Ruby 2.6+; found $rv." >&2
        exit 1
    fi
}

# stat_owner FILE — prints the file's numeric uid:gid: macOS stat -f %u:%g,
# GNU stat -c %u:%g. Used to verify the staged carrier kept the target's
# owner and group before the config is published through it.
stat_owner() {
    case $(uname -s) in
        Darwin) stat -f %u:%g "$1" ;;
        *) stat -c %u:%g "$1" ;;
    esac
}

# ctime detects chmod/chown and ACL edits even when the JSON bytes do not
# change. Ruby (already required here) exposes its available subsecond
# precision consistently across BSD and GNU hosts.
config_security_stamp() {
    ruby -e 's = File.lstat(ARGV.fetch(0)); print [s.dev, s.ino, s.mode, s.uid, s.gid, s.ctime.to_r].join(":")' "$1"
}

echo 'This overwrites the shipped agents/, commands/ and skills/ files; an existing opencode.json is merged, not replaced. Back up your config first.'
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

# Fail closed on a symlinked managed destination child before the config
# staging, the merge or the copies write anything: a directory component
# pointing into the checkout, a single file redirected into it, the merged
# AGENTS.md or the published opencode.json would redirect the writes through
# it.
for file in AGENTS.md opencode.json agents/local.md; do
    preflight_file "$file"
done
while IFS= read -r file; do
    [ -n "$file" ] || continue
    preflight_file "$file"
done <<EOF
$shipped
EOF

# opencode.json: staged privately under the destination — after the path
# preflight, before any other content writes — and published after the
# AGENTS.md merge and the shipped copies, so a merge refusal or a failed
# install cannot leave the config half-updated. One 0700 stage directory is
# allocated before the branches (mktemp -d, 0700 regardless of umask) and
# umask 077 protects the files created inside it, so the snapshot and the
# merge result never sit as temps in a destination that could inherit ACLs.
# Three cases:
#   - no existing config: the exact baseline is staged (no Ruby involved) and
#     published with a no-clobber ln, the config directory as operand and the
#     staged file's final basename naming the target, so an opencode.json
#     that appeared meanwhile fails instead of being written through;
#   - existing config, byte-identical to the baseline: already up to date —
#     the snapshot inside the stage decides it, no Ruby runs, the bytes and
#     the mtime stay;
#   - existing, customized config: Ruby 2.6+ required. The bytes are
#     snapshotted inside the stage, merge-opencode.rb merges the baseline
#     over the snapshot and writes the result into the stage's
#     opencode.json — the helper's stage argument is an existing regular
#     file, pre-created privately before the call, never the stage
#     directory — and the result is published with an atomic mv: the
#     carrier is prepared first (cp -p, owner/group preservation verified),
#     then the target is re-checked against the snapshot and the managed
#     preflight runs again, immediately before the rename. The published
#     file carries the existing config's mode, owner and ACL via cp -p.
#     Merged bytes identical to the target's are a no-op that keeps the
#     mtime, and every staged file is cleaned up on errors.
cfg=$dest/opencode.json
cfg_snap=''
cfg_stage=''
cfg_merged=''
cfg_pub=''
cfg_mode=''
cfg_own=''
cfg_cown=''
cfg_stage_cleanup() {
    if [ -n "$cfg_snap" ]; then rm -f "$cfg_snap"; fi
    if [ -n "$cfg_stage" ]; then
        if [ -n "$cfg_merged" ]; then rm -f "$cfg_merged"; fi
        rm -f "$cfg_stage/pub/opencode.json" 2>/dev/null || true
        rmdir "$cfg_stage/pub" 2>/dev/null || true
        rmdir "$cfg_stage" 2>/dev/null || true
    fi
}
trap cfg_stage_cleanup EXIT

assert_config_snapshot() {
    preflight_file opencode.json
    if [ ! -f "$cfg" ] || ! cmp -s "$cfg" "$cfg_snap"; then
        echo "opencode.json changed or was replaced during install: $cfg" >&2
        exit 1
    fi
}

# The stage and its files are created under umask 077: the stage directory
# is 0700 (mktemp -d regardless of umask), the snapshot and the pre-created
# merge result are 0600. Every failure path inside the window exits, so the
# umask is restored once on the success path; the trap's cleanup is
# umask-insensitive.
cfg_oldumask=$(umask)
umask 077
cfg_stage=$(mktemp -d "$dest/opencode.json.XXXXXX") || {
    echo "cannot create the config stage under $dest" >&2
    exit 1
}
# Darwin ACL entries can grant access beyond the POSIX mode; drop inheritable
# entries from the empty staging directory before any private bytes go in.
if [ "$os" = mac ]; then
    chmod -N "$cfg_stage"
fi

if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then
    # Fresh target: the exact baseline, staged privately (cp -p carries the
    # baseline file's mode onto the staged copy), no Ruby involved.
    cfg_merged=$cfg_stage/opencode.json
    cp -p "$src/baseline.json" "$cfg_merged" || {
        echo "cannot stage the baseline: $src/baseline.json" >&2
        exit 1
    }
    cfg_pub=ln
else
    # Existing config: the bytes are snapshotted inside the private stage
    # (0600 under the umask above); every decision below and the publication
    # re-check read the snapshot, never the live target.
    cfg_snap=$cfg_stage/snap
    preflight_file opencode.json
    [ -f "$cfg" ] || { echo "opencode.json vanished before staging: $cfg" >&2; exit 1; }
    cat "$cfg" > "$cfg_snap" || {
        echo "cannot snapshot $cfg" >&2
        exit 1
    }
    if cmp -s "$cfg_snap" "$src/baseline.json"; then
        # Byte-identical to the baseline: nothing to merge, no Ruby needed;
        # the stage is cleaned up with the snapshot inside it.
        cfg_pub=noop
    else
        require_ruby
        # The helper's stage argument is an existing regular file, never the
        # stage directory: pre-create the merge result privately (0600 under
        # umask 077) and pass its path.
        cfg_merged=$cfg_stage/opencode.json
        : > "$cfg_merged" || {
            echo "cannot pre-create the merge result file: $cfg_merged" >&2
            exit 1
        }
        ruby "$src/merge-opencode.rb" "$src/baseline.json" "$cfg_snap" "$cfg_merged" || {
            echo "merge-opencode.rb failed over $cfg (status $?); the existing config is left in place" >&2
            exit 1
        }
        cfg_pub=mv
    fi
fi
umask "$cfg_oldumask"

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

# Publish the staged config: the AGENTS.md merge and the shipped copies are
# done, so the publication is the last write. The fresh target's staged
# baseline goes in with the no-clobber ln; the merged config goes in with an
# atomic mv: the carrier is prepared first — a cp -p of the target carrying
# its mode, owner and ACL, with the owner/group preservation verified — and
# the target is re-checked against the snapshot with the managed preflight
# run again, immediately before the rename. Identical merged bytes are a
# no-op that keeps the target's mtime.
case $cfg_pub in
    noop)
        assert_config_snapshot
        echo "Merged $cfg: already up to date"
        ;;
    ln)
        if [ -e "$cfg" ] || [ -L "$cfg" ]; then
            echo "opencode.json appeared during install: $cfg" >&2
            exit 1
        fi
        ln "$cfg_merged" "$dest/" || {
            echo "cannot create $cfg without overwriting" >&2
            exit 1
        }
        echo "Merged $cfg: copied from baseline"
        ;;
    mv)
        # cmp distinguishes identical (0), different (1) and an I/O error
        # (2+); only 1 justifies the rename.
        rc=0
        cmp -s "$cfg_merged" "$cfg_snap" || rc=$?
        case $rc in
            0)
                assert_config_snapshot
                echo "Merged $cfg: already up to date"
                ;;
            1)
                assert_config_snapshot
                cfg_security=$(config_security_stamp "$cfg")
                case $(uname -s) in
                    Darwin)
                        # %p prints the raw mode; a regular file's 10 file-type
                        # prefix is stripped when present (a bare permission
                        # value passes through unchanged).
                        cfg_mode=$(stat -f %p "$cfg") || {
                            echo "cannot read mode of $cfg" >&2
                            exit 1
                        }
                        cfg_mode=${cfg_mode#10}
                        ;;
                    *)
                        cfg_mode=$(stat -c %a "$cfg") || {
                            echo "cannot read mode of $cfg" >&2
                            exit 1
                        }
                        ;;
                esac
                # The carrier: a cp -p of the target, so the published file
                # carries its mode, owner and ACL. The merged bytes are
                # written through it (not around it): u+w first, so a
                # read-only target does not leave the carrier unwritable,
                # and the target's mode is re-applied after the content.
                mkdir "$cfg_stage/pub" || {
                    echo "cannot create the publish directory under $cfg_stage" >&2
                    exit 1
                }
                cp -p "$cfg" "$cfg_stage/pub/opencode.json" || {
                    echo "cannot carry $cfg's metadata into the stage" >&2
                    exit 1
                }
                # cp -p re-owns the carrier only when it can chown; a carrier
                # it could not re-own would publish the config under the
                # installer's ownership. Refuse unless the carrier kept the
                # target's owner and group.
                cfg_own=$(stat_owner "$cfg") || {
                    echo "cannot read the owner and group of $cfg" >&2
                    exit 1
                }
                cfg_cown=$(stat_owner "$cfg_stage/pub/opencode.json") || {
                    echo "cannot read the owner and group of the staged carrier" >&2
                    exit 1
                }
                if [ "$cfg_own" != "$cfg_cown" ]; then
                    echo "the staged carrier did not preserve $cfg's owner and group ($cfg_own vs $cfg_cown)" >&2
                    exit 1
                fi
                chmod u+w "$cfg_stage/pub/opencode.json" || {
                    echo "cannot make the staged carrier writable" >&2
                    exit 1
                }
                cat "$cfg_merged" > "$cfg_stage/pub/opencode.json" || {
                    echo "cannot write the merge result into the carrier" >&2
                    exit 1
                }
                chmod "$cfg_mode" "$cfg_stage/pub/opencode.json" || {
                    echo "cannot apply mode $cfg_mode to the staged carrier" >&2
                    exit 1
                }
                # Immediately before the rename: the target must still be a
                # regular, non-symlink file holding the snapshot's bytes, and
                # the managed preflight must still pass for it.
                assert_config_snapshot
                if [ "$(config_security_stamp "$cfg")" != "$cfg_security" ]; then
                    echo "opencode.json permissions or file identity changed during install: $cfg" >&2
                    exit 1
                fi
                mv -f "$cfg_stage/pub/opencode.json" "$dest/" || {
                    echo "cannot publish $cfg" >&2
                    exit 1
                }
                echo "Merged $cfg: merged"
                ;;
            *)
                echo "cmp failed comparing the merge result with $cfg (status $rc)" >&2
                exit 1
                ;;
        esac
        ;;
esac

echo "Installed in $dest"
