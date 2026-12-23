# physical-path.ps1 — shared path helpers for install.ps1 and update.ps1,
# dot-sourced by both entrypoints:
#
#   . (Join-Path $PSScriptRoot 'physical-path.ps1')
#
# Get-PhysicalPath      resolves symlinked/junctioned path components to their
#                       physical targets (the pwd -P equivalent), failing
#                       closed where the host cannot resolve a reparse point.
# Test-ReparseEntry     reports whether a path's own entry is a reparse point
#                       (symlink, junction or other link, dangling ones
#                       included), decided from the exact path's own entry
#                       attributes — GetFileAttributes on Windows, test -L on
#                       POSIX — never by following the path, so a case alias
#                       of an entry resolves to that entry.
# Test-SingleLinkFile   reports whether a path names a regular file with
#                       exactly one link: POSIX test -f plus stat link count
#                       (%l on macOS, %h on Linux), or Windows Get-Item with
#                       a non-container entry carrying no LinkType.
# Test-ManagedDestSafe  walks the components of each managed destination child
#                       below the destination and fails closed on any reparse
#                       point, so a linked child cannot redirect the installers'
#                       writes (e.g. into the checkout).
#
# Dot-sourcing defines the helpers without touching the filesystem.

$IsWinHost = [Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

function Get-PhysicalPath {
    # Resolves symlinked/junctioned path components to their physical targets
    # (the pwd -P equivalent), component by component. A component that is a
    # reparse point is resolved through ResolveLinkTarget when the host
    # exposes it (PowerShell 7+); where it does not, the path fails closed
    # rather than being trusted as physical. The components after the resolved
    # component are re-appended to the resolved target, so a suffix below a
    # link survives resolution. A path whose prefix does not exist yet keeps
    # its remaining components unresolved.
    param([Parameter(Mandatory)][string]$Path)
    $seen = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
    $full = [IO.Path]::GetFullPath($Path)
    $sep = [IO.Path]::DirectorySeparatorChar
    $alt = [IO.Path]::AltDirectorySeparatorChar
    while ($true) {
        $root = [IO.Path]::GetPathRoot($full)
        $comps = [string[]]$full.Substring($root.Length).Split(
            [char[]]@($sep, $alt), [StringSplitOptions]::RemoveEmptyEntries)
        $cur = $root
        $idx = 0
        $moved = $false
        while ($idx -lt $comps.Count) {
            $cur = [IO.Path]::Combine($cur, $comps[$idx])
            $idx++
            $di = [IO.DirectoryInfo]::new($cur)
            if (-not $di.Exists) {
                # The prefix does not exist yet: nothing physical to resolve.
                # Keep the remaining components as-is and stop.
                if ($idx -lt $comps.Count) {
                    $cur = $cur + $sep + ($comps[$idx..($comps.Count - 1)] -join $sep)
                }
                break
            }
            if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                if ($seen.ContainsKey($cur)) {
                    throw "reparse-point cycle at '$cur' while resolving '$Path'"
                }
                $seen.Add($cur, $true)
                $resolve = $di.GetType().GetMethod('ResolveLinkTarget', [Type[]]@([bool]))
                $target = $null
                if ($null -ne $resolve) {
                    try { $target = $resolve.Invoke($di, [object[]]@($true)) } catch { $target = $null }
                }
                if ($null -eq $target) {
                    throw ("Cannot resolve the reparse-point component '$cur' of '$Path' " +
                        'physically. Use a host that resolves links (PowerShell 7+), or ' +
                        'pass a fully physical path.')
                }
                # ResolveLinkTarget returns a FileSystemInfo. Use its absolute
                # path and keep the unprocessed components below the link.
                $resolved = $target.FullName
                if ($idx -lt $comps.Count) {
                    $resolved = $resolved + $sep + ($comps[$idx..($comps.Count - 1)] -join $sep)
                }
                $full = $resolved
                $moved = $true
                break
            }
        }
        if (-not $moved) { return [IO.Path]::GetFullPath($full) }
    }
}

function Test-ReparseEntry {
    # True when the path's own entry is a reparse point — a symlink, junction
    # or other link, including a dangling one — decided from the entry's own
    # attributes at the exact path, never by following the path: Windows
    # GetFileAttributes (via File.GetAttributes) and POSIX test -L both report
    # the link itself, so a case alias of an entry resolves to that entry on
    # case-insensitive file systems and an absent entry stays absent. False
    # when the entry is absent or not a link.
    param([Parameter(Mandatory)][string]$Path)
    if ($IsWinHost) {
        try {
            $attrs = [IO.File]::GetAttributes($Path)
        } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
            return $false
        }
        return ($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0
    }
    $PSNativeCommandUseErrorActionPreference = $false
    & /bin/sh -c 'test -L "$1"' sh $Path
    return $LASTEXITCODE -eq 0
}

function Test-SingleLinkFile {
    # True when $Path names a regular file with exactly one link, so an
    # in-place write over it cannot reach through a hard link to another
    # name. POSIX: test -f proves regularity (without opening the file) and
    # stat's link count — %l on macOS, %h on Linux — must be 1; Windows:
    # the filesystem provider's LinkType includes Windows hard links.
    # Callers check for reparse points first.
    param([Parameter(Mandatory)][string]$Path)
    if ($IsWinHost) {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if ($null -eq $item -or $item.PSIsContainer) { return $false }
        return ($null -eq $item.LinkType)
    }
    $PSNativeCommandUseErrorActionPreference = $false
    & /bin/sh -c 'test -f "$1"' sh $Path
    if ($LASTEXITCODE -ne 0) { return $false }
    if ($IsMacOS) { $links = & /usr/bin/stat -f '%l' $Path }
    else { $links = & /usr/bin/stat -c '%h' $Path }
    if ($LASTEXITCODE -ne 0) { return $false }
    return "$links" -ceq '1'
}

function Test-ManagedDestSafe {
    # Fail-closed check for the managed children of a destination directory:
    # every component of every child below the destination is inspected
    # through the entry's own attributes at the exact path (Test-ReparseEntry),
    # never by following the path, so a symlink, junction or any other
    # reparse point — including one redirecting into the checkout — fails
    # the check instead of being written through. Returns the offending
    # path, or $null when every child is clear.
    param(
        [Parameter(Mandatory)][string]$Dest,
        [Parameter(Mandatory)][string[]]$Children
    )
    $sep = [IO.Path]::DirectorySeparatorChar
    $alt = [IO.Path]::AltDirectorySeparatorChar
    foreach ($child in $Children) {
        $cur = $Dest
        $comps = [string[]]$child.Split(
            [char[]]@($sep, $alt), [StringSplitOptions]::RemoveEmptyEntries)
        for ($i = 0; $i -lt $comps.Count; $i++) {
            $cur = [IO.Path]::Combine($cur, $comps[$i])
            if (Test-ReparseEntry -Path $cur) { return $cur }
            if ($i + 1 -lt $comps.Count -and [IO.File]::Exists($cur)) {
                throw "A managed destination child is not a directory: $cur"
            }
        }
    }
    return $null
}
