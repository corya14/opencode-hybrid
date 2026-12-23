# merge-user-agents.ps1 — merge the shipped scratch block into a config
# directory's AGENTS.md. PowerShell port of merge-user-agents.sh; invoked by
# install.ps1 and update.ps1 as:
#
#   .\merge-user-agents.ps1 -Payload PAYLOAD -TargetDir TARGET_DIR
#
# (payload and target directory also bind positionally). The PowerShell twin
# is a separate file on purpose: the sh entrypoints keep calling the sh helper
# and the ps1 entrypoints call this one.
#
# The markers are stable, standalone lines:
#   <!-- opencode-hybrid:scratch:begin -->
#   <!-- opencode-hybrid:scratch:end -->
#
# Semantics (identical to merge-user-agents.sh):
#   - target absent             -> byte-for-byte copy of the payload, created
#                                  without clobbering: the payload bytes are
#                                  written to a same-directory CreateNew temp
#                                  and the target is re-checked absent before
#                                  the temp is moved into place, so a target
#                                  that appeared meanwhile fails the merge
#                                  instead of being overwritten
#   - target, no markers        -> payload appended preserving target bytes;
#                                  separator: no bytes when the target is
#                                  empty, one LF when its final byte is LF,
#                                  two LFs otherwise; a payload leading BOM is
#                                  stripped when appending to nonempty input,
#                                  where it would sit mid-file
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
#   - the target is read into memory (the snapshot) before scanning and
#     slicing, and the scan and byte-range slices read the snapshot; the
#     target must be a regular, non-symlink file — dangling links, Windows
#     reparse points, directories, FIFOs, devices, sockets and other
#     nonregular entries are refused (detected from the parent directory's
#     entry attributes, never by following the path, and on POSIX hosts
#     proved regular with a stat-based attribute test before any read, so a
#     FIFO cannot block one) — and must still be a regular, non-symlink file
#     holding the snapshot's bytes immediately before replacement, otherwise
#     the merge fails
#   - every line containing the reserved token opencode-hybrid:scratch:
#     is reserved: it must be exactly a marker line (a leading UTF-8 BOM on
#     the first line is tolerated and preserved even when the begin marker
#     sits on that first line), and the markers must appear exactly once
#     each, begin before end. Malformed, duplicated, reversed and orphaned
#     reserved lines are refused before any mutation
#   - other bytes survive untouched: mixed line endings, trailing whitespace,
#     a missing final LF and NUL bytes, by scanning and slicing a Latin-1
#     (codepage 28591) decode of the snapshot — a bijective byte-to-char map,
#     so string offsets are byte offsets and re-encoding restores the bytes
#   - identical results are not rewritten, so the target's mtime survives a
#     no-op merge; every write goes through a same-directory CreateNew temp
#     and an atomic [IO.File]::Replace (no-overwrite Move in copy mode), the
#     target's Unix mode is applied to the stage before publishing, and a
#     read-only target on a Windows host refuses a needed rewrite
#     instead of having its attribute cleared and restored around the swap,
#     and temps are cleaned up on failure (only a temp the writer actually
#     created is deleted, so a name collision with a pre-existing file is
#     not deleted)
param(
    [Parameter(Position = 0)]
    [AllowEmptyString()]
    [string]$Payload,
    [Parameter(Position = 1)]
    [AllowEmptyString()]
    [string]$TargetDir
)

Set-StrictMode -Version 'Latest'
$ErrorActionPreference = 'Stop'

$BEGIN = '<!-- opencode-hybrid:scratch:begin -->'
$END = '<!-- opencode-hybrid:scratch:end -->'
$TOK = 'opencode-hybrid:scratch:'
# UTF-8 BOM as the three Latin-1 characters it decodes to (EF BB BF).
$BOM = [string][char]0xEF + [char]0xBB + [char]0xBF
# Bijective byte <-> char map: decoding never merges or expands bytes and
# encoding never produces multi-byte sequences, so offsets are byte offsets.
$Latin1 = [Text.Encoding]::GetEncoding(28591)
$IsWinHost = [Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
# .NET 7+ exposes unix file modes; older hosts carry no POSIX mode to preserve.
$HasUnixModes = (@([IO.File].GetMethods() | Where-Object { $_.Name -eq 'SetUnixFileMode' }).Count -gt 0)
# .NET Core's three-argument File.Move refuses to clobber; Framework's two-
# argument Move is backed by the same-directory absence re-check instead.
$HasNoClobberMove = $null -ne ([IO.File].GetMethod('Move', [Type[]]@([string], [string], [bool])))

function Merge-Die {
    param([Parameter(Mandatory)][string]$Message)
    throw "merge-user-agents: $Message"
}

function Split-AwkLines {
    # Splits text on LF the way awk records do: a trailing LF terminates the
    # last line instead of adding an empty one, a missing final LF still
    # yields a line, and an empty file yields no lines. Trailing CR bytes
    # stay part of their line.
    param([AllowEmptyString()][AllowNull()][string]$Text)
    $lines = [Collections.Generic.List[string]]::new()
    if ($null -eq $Text -or $Text.Length -eq 0) { return $lines }
    $parts = $Text.Split("`n")
    $last = $parts.Length - 1
    if ($parts[$last] -ceq '') { $last-- }
    for ($i = 0; $i -le $last; $i++) { $lines.Add($parts[$i]) }
    return $lines
}

function Get-PathShape {
    # Returns 'absent', 'link', 'directory', 'file' or 'other' for a path,
    # decided from the parent directory's entry attributes rather than by
    # following the path, so dangling symlinks and Windows reparse points
    # (including junctions) are recognized without resolving them. Windows
    # hosts match entry names case-insensitively, like the file system.
    param([Parameter(Mandatory)][string]$Path)
    $parent = [IO.Path]::GetDirectoryName($Path)
    if ([string]::IsNullOrEmpty($parent)) { $parent = '.' }
    $name = [IO.Path]::GetFileName($Path)
    $di = [IO.DirectoryInfo]::new($parent)
    if (-not $di.Exists) { return 'absent' }
    foreach ($entry in $di.GetFileSystemInfos()) {
        $isMatch = if ($IsWinHost) { $entry.Name -eq $name } else { $entry.Name -ceq $name }
        if (-not $isMatch) { continue }
        $attrs = $entry.Attributes
        if ($attrs -band [IO.FileAttributes]::ReparsePoint) { return 'link' }
        if ($attrs -band [IO.FileAttributes]::Directory) { return 'directory' }
        if ($IsWinHost) {
            if (Test-Path -LiteralPath $Path -PathType Leaf) { return 'file' }
            return 'other'
        }
        # .NET's portable file attributes do not distinguish Unix FIFOs
        # from ordinary files. Check the actual file type without opening it.
        $PSNativeCommandUseErrorActionPreference = $false
        & /bin/sh -c 'test -f "$1"' sh $Path
        if ($LASTEXITCODE -eq 0) { return 'file' }
        return 'other'
    }
    return 'absent'
}

function Get-MarkerScan {
    # Byte-domain scan of the snapshot for reserved marker lines, mirroring
    # the awk scan in merge-user-agents.sh. Returns a status record:
    #   none                     no reserved lines at all (append mode)
    #   block BStart BStyle EStart EOff
    #                            one complete block; BStart/EOff are byte
    #                            offsets, BStyle is lf|crlf, EOff is just
    #                            past the end marker TEXT (its line
    #                            terminator stays in place)
    #   malformed:<line>         reserved line that is not exactly a marker
    #   duplicate:begin|end      same marker more than once
    #   orphaned:begin|end       one marker without the other
    #   reversed                 end marker precedes the begin marker
    param([AllowEmptyString()][string]$Text)
    $off = 0; $nb = 0; $ne = 0
    $bstart = 0; $bstyle = 'lf'; $estart = 0; $bad = -1
    $lineNo = 0
    foreach ($line in (Split-AwkLines $Text)) {
        $lineNo++
        $boff = 0
        $s = $line
        if ($lineNo -eq 1 -and $s.Length -ge 3 -and $s.Substring(0, 3) -ceq $BOM) {
            $s = $s.Substring(3)
            $boff = 3
        }
        $t = $s
        $cr = $false
        if ($t.Length -gt 0 -and $t[$t.Length - 1] -ceq "`r") {
            $t = $t.Substring(0, $t.Length - 1)
            $cr = $true
        }
        if ($s.Contains($TOK)) {
            if ([string]::Equals($t, $BEGIN, [StringComparison]::Ordinal)) {
                $nb++
                if ($nb -eq 1) {
                    $bstart = $off + $boff
                    if ($cr) { $bstyle = 'crlf' }
                }
            } elseif ([string]::Equals($t, $END, [StringComparison]::Ordinal)) {
                $ne++
                if ($ne -eq 1) { $estart = $off }
            } elseif ($bad -lt 0) {
                $bad = $lineNo
            }
        }
        $off += $line.Length + 1
    }
    if ($bad -ge 0) {
        return [pscustomobject]@{ Status = "malformed:$bad" }
    } elseif ($nb -gt 1) {
        return [pscustomobject]@{ Status = 'duplicate:begin' }
    } elseif ($ne -gt 1) {
        return [pscustomobject]@{ Status = 'duplicate:end' }
    } elseif ($nb -gt 0 -and $ne -eq 0) {
        return [pscustomobject]@{ Status = 'orphaned:begin' }
    } elseif ($ne -gt 0 -and $nb -eq 0) {
        return [pscustomobject]@{ Status = 'orphaned:end' }
    } elseif ($nb -eq 0 -and $ne -eq 0) {
        return [pscustomobject]@{ Status = 'none' }
    } elseif ($estart -lt $bstart) {
        return [pscustomobject]@{ Status = 'reversed' }
    }
    return [pscustomobject]@{
        Status = 'block'; BStart = $bstart; BStyle = $bstyle
        EStart = $estart; EOff = ($estart + $END.Length)
    }
}

function Write-NewFileBytes {
    # Writes text (Latin-1 round-trip) to a fresh same-directory CreateNew
    # temp for the target. Returns the temp path; the caller owns cleanup.
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [switch]$ProtectExisting
    )
    $dir = [IO.Path]::GetDirectoryName($TargetPath)
    $prefix = [IO.Path]::GetFileName($TargetPath)
    $bytes = $Latin1.GetBytes($Text)
    $tmp = [IO.Path]::Combine($dir, "$prefix.$([IO.Path]::GetRandomFileName())")
    $fs = $null
    try {
        $fs = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            # Secure the empty staging file before writing user guidance.
            if ($IsWinHost -and $ProtectExisting) {
                $acl = Get-Acl -LiteralPath $TargetPath
                Set-Acl -LiteralPath $tmp -AclObject $acl
            } elseif (-not $IsWinHost) {
                & /bin/chmod 600 $tmp
                if ($LASTEXITCODE -ne 0) { Merge-Die "cannot protect staging file: $tmp" }
            }
            $fs.Write($bytes, 0, $bytes.Length)
        } finally {
            $fs.Dispose()
        }
    } catch {
        # A temp left half-written is cleaned here; the caller never learned
        # its name, so it cannot clean it up. Only a temp this call actually
        # created is deleted: a CreateNew failure means the random name
        # collided with a pre-existing file, which is not ours to delete.
        if ($null -ne $fs) { try { [IO.File]::Delete($tmp) } catch { } }
        throw
    }
    return $tmp
}

function Set-StagedUnixMode {
    param([string]$Stage, [string]$Original)
    if ($IsWinHost) { return }
    if ($HasUnixModes) {
        [IO.File]::SetUnixFileMode($Stage, [IO.File]::GetUnixFileMode($Original))
        return
    }
    if ($IsMacOS) { $mode = & /usr/bin/stat -f '%Lp' $Original }
    else { $mode = & /usr/bin/stat -c '%a' $Original }
    if ($LASTEXITCODE -ne 0 -or $mode -notmatch '^[0-7]{1,4}$') {
        Merge-Die "cannot read permissions: $Original"
    }
    & /bin/chmod $mode $Stage
    if ($LASTEXITCODE -ne 0) { Merge-Die "cannot preserve permissions: $Original" }
}

if ([string]::IsNullOrEmpty($Payload) -or [string]::IsNullOrEmpty($TargetDir)) {
    Merge-Die 'usage: .\merge-user-agents.ps1 -Payload PAYLOAD -TargetDir TARGET_DIR'
}

# The payload must be a regular, non-symlink file in every mode.
if ((Get-PathShape $Payload) -cne 'file') {
    Merge-Die "payload is not a regular file: $Payload"
}

# The target directory must be a directory.
if (-not [IO.DirectoryInfo]::new($TargetDir).Exists) {
    Merge-Die "target directory is not a directory: $TargetDir"
}

$TargetPath = [IO.Path]::Combine($TargetDir, 'AGENTS.md')

# Refuse symlinked (including dangling), reparse-point and nonregular
# targets before any other mutation.
$targetShape = Get-PathShape $TargetPath
switch ($targetShape) {
    'link' { Merge-Die "target is a symlink: $TargetPath" }
    'directory' { Merge-Die "target is not a regular file: $TargetPath" }
    'other' { Merge-Die "target is not a regular file: $TargetPath" }
    default { } # absent or file: proceed
}

# Validate the payload in every mode: at least two lines, the first exactly
# the begin marker (a leading UTF-8 BOM is tolerated), the last exactly the
# end marker, and no reserved token on any line in between.
$payloadText = $Latin1.GetString([IO.File]::ReadAllBytes($Payload))
$plines = @(Split-AwkLines $payloadText)
if ($plines.Count -lt 2) {
    Merge-Die "payload is empty or a single line: expected the begin marker first and the end marker last: $Payload"
}
$s = $plines[0]
if ($s.Length -ge 3 -and $s.Substring(0, 3) -ceq $BOM) { $s = $s.Substring(3) }
if ($s.Length -gt 0 -and $s[$s.Length - 1] -ceq "`r") { $s = $s.Substring(0, $s.Length - 1) }
if (-not [string]::Equals($s, $BEGIN, [StringComparison]::Ordinal)) {
    Merge-Die "payload first line is not the begin marker: $Payload"
}
$s = $plines[$plines.Count - 1]
if ($s.Length -gt 0 -and $s[$s.Length - 1] -ceq "`r") { $s = $s.Substring(0, $s.Length - 1) }
if (-not [string]::Equals($s, $END, [StringComparison]::Ordinal)) {
    Merge-Die "payload last line is not the end marker: $Payload"
}
for ($i = 1; $i -lt $plines.Count - 1; $i++) {
    if ($plines[$i].Contains($TOK)) {
        Merge-Die "payload carries a reserved marker line inside the block body: $Payload"
    }
}

# Snapshot the target's bytes; every scan and byte-range slice below reads
# the snapshot, never the live target. Copy mode (target absent) and the
# pre-replace re-check need the target's (or the payload's) mode and
# attributes, captured while the shape is still known.
$snapText = ''
$targetAttrs = $null
if ($targetShape -ceq 'absent') {
    $tmp = $null
    try {
        # Copy mode: the payload bytes go through a same-directory CreateNew
        # temp, then the target is re-checked absent and the temp is moved
        # into place — a target that appeared meanwhile fails the merge
        # instead of being overwritten (no-overwrite Move).
        $tmp = Write-NewFileBytes -TargetPath $TargetPath -Text $payloadText
        Set-StagedUnixMode $tmp $Payload
        if ((Get-PathShape $TargetPath) -cne 'absent') {
            Merge-Die "target appeared during merge: $TargetPath"
        }
        # Move into place: the three-argument overload refuses to clobber, so
        # a target that appeared between the re-check above and the move
        # fails the merge; Framework hosts rely on the re-check.
        try {
            if ($HasNoClobberMove) { [IO.File]::Move($tmp, $TargetPath, $false) }
            else { [IO.File]::Move($tmp, $TargetPath) }
        } catch {
            Merge-Die "target appeared during merge: $TargetPath"
        }
        $tmp = $null
        Write-Host "Merged ${TargetPath}: copied from payload"
        return
    } catch {
        if ($tmp -and [IO.File]::Exists($tmp)) {
            try { [IO.File]::Delete($tmp) } catch { }
        }
        throw
    }
}

$snapText = $Latin1.GetString([IO.File]::ReadAllBytes($TargetPath))
if ($IsWinHost) { $targetAttrs = [IO.FileInfo]::new($TargetPath).Attributes }

# Scan reserved marker lines in the byte domain (see Get-MarkerScan).
$scan = Get-MarkerScan $snapText
$status = $scan.Status
$verb = ''
$tmp = $null

try {
    if ($status -ceq 'none') {
        # Append mode: payload bytes appended with the separator rule — no
        # bytes when empty, one LF when the final byte is LF (decimal 10),
        # two LFs otherwise. The final byte is read from the snapshot, so a
        # NUL survives. A payload leading BOM is stripped when appending to
        # nonempty input — it would sit mid-file, where it means nothing —
        # while the snapshot's own bytes are preserved as-is.
        $appendText = $payloadText
        if ($snapText.Length -gt 0 -and $appendText.Length -ge 3 -and
            $appendText.Substring(0, 3) -ceq $BOM) {
            $appendText = $appendText.Substring(3)
        }
        $sep = ''
        if ($snapText.Length -gt 0) {
            if ($snapText[$snapText.Length - 1] -ceq "`n") { $sep = "`n" }
            else { $sep = "`n`n" }
        }
        $tmp = Write-NewFileBytes -TargetPath $TargetPath -Text ($snapText + $sep + $appendText) -ProtectExisting
        $verb = 'appended'
    } elseif ($status -ceq 'block') {
        # Replace mode: rebuild the file as prefix bytes + payload lines in
        # the opening marker EOL style + suffix bytes. The end marker's
        # original terminator (CRLF/LF/none) lies past EOff and is kept.
        if ($scan.BStart -lt 0 -or $scan.BStart -gt $scan.EStart -or
            $scan.EStart -gt $scan.EOff -or $scan.EOff -gt $snapText.Length) {
            Merge-Die 'bad marker scan result'
        }
        $eol = "`n"
        if ($scan.BStyle -ceq 'crlf') { $eol = "`r`n" }
        $body = [Text.StringBuilder]::new()
        for ($i = 0; $i -lt $plines.Count; $i++) {
            $line = $plines[$i]
            if ($i -eq 0 -and $line.Length -ge 3 -and $line.Substring(0, 3) -ceq $BOM) {
                $line = $line.Substring(3)
            }
            if ($line.Length -gt 0 -and $line[$line.Length - 1] -ceq "`r") {
                $line = $line.Substring(0, $line.Length - 1)
            }
            if ($i -gt 0) { [void]$body.Append($eol) }
            [void]$body.Append($line)
        }
        $newText = $snapText.Substring(0, $scan.BStart) + $body.ToString() + $snapText.Substring($scan.EOff)
        $tmp = Write-NewFileBytes -TargetPath $TargetPath -Text $newText -ProtectExisting
        $verb = 'block replaced'
    } elseif ($status -clike 'malformed:*') {
        Merge-Die "malformed reserved marker line at line $($status.Substring(10)) of $TargetPath"
    } elseif ($status -clike 'duplicate:*') {
        Merge-Die "$($status.Split(':')[0]) $($status.Split(':')[1]) marker line in $TargetPath"
    } elseif ($status -clike 'orphaned:*') {
        Merge-Die "$($status.Split(':')[0]) $($status.Split(':')[1]) marker line in $TargetPath"
    } elseif ($status -ceq 'reversed') {
        Merge-Die "end marker precedes begin marker in $TargetPath"
    } else {
        Merge-Die "unexpected marker scan result: $status"
    }

    # Immediately before replacement: the target must still be a regular,
    # non-symlink file holding the snapshot's bytes.
    if ((Get-PathShape $TargetPath) -cne 'file') {
        Merge-Die "target changed or was replaced during merge: $TargetPath"
    }
    $currentText = $Latin1.GetString([IO.File]::ReadAllBytes($TargetPath))
    if (-not [string]::Equals($currentText, $snapText, [StringComparison]::Ordinal)) {
        Merge-Die "target changed or was replaced during merge: $TargetPath"
    }

    # Identical results are not rewritten: the target was just shown to hold
    # the snapshot's bytes, so comparing the merged temp against the
    # snapshot is the same comparison — and an equal result is not rewritten,
    # so the target's mtime survives the no-op merge.
    $tmpText = $Latin1.GetString([IO.File]::ReadAllBytes($tmp))
    if ([string]::Equals($tmpText, $snapText, [StringComparison]::Ordinal)) {
        [IO.File]::Delete($tmp)
        $tmp = $null
        Write-Host "Merged ${TargetPath}: already up to date"
        return
    }

    # A read-only target on a Windows host: clearing its attribute to let the
    # swap through would mutate the user's target should the swap fail, so the
    # merge refuses instead — an identical result never reaches here, because
    # no rewrite is needed then. POSIX hosts carry the mode onto the stage.
    if ($IsWinHost -and $null -ne $targetAttrs -and
        ($targetAttrs -band [IO.FileAttributes]::ReadOnly)) {
        Merge-Die "target is read-only and the merge needs to rewrite it: $TargetPath"
    }
    Set-StagedUnixMode $tmp $TargetPath
    [IO.File]::Replace($tmp, $TargetPath, [NullString]::Value)
    $tmp = $null
    Write-Host "Merged ${TargetPath}: $verb"
} finally {
    if ($tmp -and [IO.File]::Exists($tmp)) {
        try { [IO.File]::Delete($tmp) } catch { }
    }
}
