# config-paths.sh — shared config-directory path helpers for install.sh and
# update.sh, sourced by both entrypoints after src is set to the physical
# checkout root (pwd -P):
#
#   src=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
#   . "$src/config-paths.sh"
#
# lower_path PATH
#   Prints PATH folded to lower case (byte-wise): the case-insensitive domain
#   the conservative boundary compares in.
#
# phys_dir DIR
#   Prints the physical (pwd -P) path of the existing directory DIR; the cd
#   runs in the caller's command substitution, so the caller's working
#   directory is untouched. Status 1 when DIR is missing or not a directory.
#
# inside_checkout PATH
#   Status 0 when PATH is the checkout root or a descendant of it, decided on
#   two layers. First a conservative case-insensitive string prefix match —
#   the PowerShell twin's OrdinalIgnoreCase boundary, so a case alias of the
#   checkout, or of a path inside it, is refused on every host. Then a
#   physical ancestor walk: every ancestor of PATH is compared to the
#   checkout root by exact string and by -ef (same inode) where test(1)
#   supports it, so an inode-aliased duplicate — a case-folded copy of the
#   checkout on a case-insensitive disk — is refused too, not just an
#   exactly-cased or case-foldable path. PATH should be physical (phys_dir
#   output); the walk resolves nothing and compares the path as written, and
#   the -ef layer still decides it.
#
# HAVE_EF is set at source time: 1 when test(1) answers -ef, 0 when it
# reports an unknown predicate. The file only defines these functions and
# HAVE_EF; sourcing it writes nothing and reads nothing but src.

# Probe once whether test(1) answers -ef (the same-file test); a test(1)
# without it reports an unknown predicate (status 2) instead.
if [ "$src" -ef "$src" ] 2>/dev/null; then
    HAVE_EF=1
else
    HAVE_EF=0
fi

lower_path() {
    printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'
}

phys_dir() {
    [ -d "$1" ] || return 1
    case $1 in
        /*) CDPATH= cd -P "$1" ;;
        *) CDPATH= cd -P "./$1" ;;
    esac && pwd -P
}

inside_checkout() {
    ic_p=$1
    case "$(lower_path "$ic_p")/" in
        "$(lower_path "$src")/"*) return 0 ;;
    esac
    while [ -n "$ic_p" ]; do
        if [ "$ic_p" = "$src" ]; then
            return 0
        fi
        if [ "$HAVE_EF" = 1 ] && [ "$ic_p" -ef "$src" ]; then
            return 0
        fi
        case $ic_p in
            */*) ic_p=${ic_p%/*} ;;
            *) break ;;
        esac
    done
    return 1
}
