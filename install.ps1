$ErrorActionPreference = 'Stop'
if ($IsMacOS) { $os = 'mac' }
elseif ($IsLinux) { $os = 'lin' }
else { $os = 'win' }

# Shared path helpers: Get-PhysicalPath, Test-ReparseEntry, Test-SingleLinkFile
# and Test-ManagedDestSafe (physical-path.ps1, dot-sourced).
. (Join-Path $PSScriptRoot 'physical-path.ps1')

# Physical checkout path: resolves symlinked/aliased directories so the
# boundary check and the payload/helper lookups are physical.
$src = Get-PhysicalPath $PSScriptRoot
$sep = [IO.Path]::DirectorySeparatorChar
# Bijective byte-to-char map for byte snapshot comparisons. .NET 7+ exposes
# Unix file modes; Framework hosts use stat/chmod. Framework's two-argument
# File.Move is backed by an absence re-check; Core's three-argument form
# refuses to clobber.
$Latin1 = [Text.Encoding]::GetEncoding(28591)
$HasUnixModes = (@([IO.File].GetMethods() | Where-Object { $_.Name -eq 'SetUnixFileMode' }).Count -gt 0)
$HasNoClobberMove = $null -ne ([IO.File].GetMethod('Move', [Type[]]@([string], [string], [bool])))

function Install-Die {
    param([Parameter(Mandatory)][string]$Message)
    throw "install: $Message"
}

function New-ProtectedStageFile {
    # Creates an empty stage for an opencode.json replacement and writes any
    # optional bytes through the CreateNew handle. Windows: a direct-child
    # CreateNew stage in the destination directory; when protecting an
    # existing destination, the target's Windows ACL is applied before any
    # bytes are written. Unix: the stage lives inside a private mktemp -d
    # container — 0700 at creation, so there is no open-before-chmod window
    # on a direct child of the destination — and on Darwin a bare mode cannot
    # remove ACLs inherited from the destination directory, so the container's
    # inherited allow ACLs are stripped with chmod -N before the stage file is
    # created. The stage file itself carries 0600. Only a stage this call
    # actually created is deleted on failure, together with its container; a
    # random-name collision belongs to the filesystem. The caller owns cleanup
    # of the returned path and, on Unix, of its parent container.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Original,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Suffix,
        [AllowEmptyString()][string]$Text,
        [switch]$ProtectExisting
    )
    $dir = [IO.Path]::GetDirectoryName($Original)
    $name = [IO.Path]::GetFileName($Original)
    $fs = $null; $opened = $false; $container = $null
    try {
        if ($IsWinHost) {
            $stage = [IO.Path]::Combine($dir, "$name.$([IO.Path]::GetRandomFileName()).$Suffix")
            $fs = [IO.File]::Open($stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $opened = $true
            try {
                if ($ProtectExisting) {
                    $acl = Get-Acl -LiteralPath $Original -ErrorAction Stop
                    Set-Acl -LiteralPath $stage -AclObject $acl
                }
                if ($null -ne $Text) {
                    $bytes = $Latin1.GetBytes($Text)
                    $fs.Write($bytes, 0, $bytes.Length)
                }
            } finally {
                $fs.Dispose()
            }
        } else {
            # mktemp -d creates the container 0700 in one step; a Darwin
            # inherited allow ACL is stripped before the stage file exists.
            $container = "$(& /usr/bin/mktemp -d "$dir/$name.XXXXXX")".Trim()
            if ($LASTEXITCODE -ne 0 -or $container -eq '') {
                Install-Die "cannot create the config stage container under $dir"
            }
            if ($IsMacOS) {
                & /bin/chmod -N $container
                if ($LASTEXITCODE -ne 0) {
                    Install-Die "cannot remove the container's inherited ACLs: $container"
                }
            }
            $stage = [IO.Path]::Combine($container, $name)
            $fs = [IO.File]::Open($stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $opened = $true
            try {
                & /bin/chmod 600 $stage
                if ($LASTEXITCODE -ne 0) { Install-Die "cannot protect staging file: $stage" }
                if ($null -ne $Text) {
                    $bytes = $Latin1.GetBytes($Text)
                    $fs.Write($bytes, 0, $bytes.Length)
                }
            } finally {
                $fs.Dispose()
            }
        }
    } catch {
        if ($opened -and [IO.File]::Exists($stage)) {
            try { [IO.File]::Delete($stage) } catch { }
        }
        if ($null -ne $container -and [IO.Directory]::Exists($container)) {
            # Only this call's container: mktemp -d names are unique, and the
            # empty-directory check makes a foreign one untouchable.
            try { [IO.Directory]::Delete($container) } catch { }
        }
        throw
    }
    return $stage
}

function Set-StagedUnixMode {
    param([Parameter(Mandatory)][string]$Stage, [Parameter(Mandatory)][string]$Original)
    if ($IsWinHost) { return }
    if ($HasUnixModes) {
        [IO.File]::SetUnixFileMode($Stage, [IO.File]::GetUnixFileMode($Original))
        return
    }
    if ($IsMacOS) { $mode = & /usr/bin/stat -f '%Lp' $Original }
    else { $mode = & /usr/bin/stat -c '%a' $Original }
    if ($LASTEXITCODE -ne 0 -or $mode -notmatch '^[0-7]{1,4}$') {
        Install-Die "cannot read permissions: $Original"
    }
    & /bin/chmod $mode $Stage
    if ($LASTEXITCODE -ne 0) { Install-Die "cannot preserve permissions: $Original" }
}

function Assert-ConfigFile {
    # Re-checked immediately before a no-op or replacement: the target must
    # still be its own regular, single-linked entry, not a reparse point.
    param([Parameter(Mandatory)][string]$Path)
    if (Test-ReparseEntry -Path $Path) {
        Install-Die "a managed destination child is a reparse point: $Path"
    }
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) {
        Install-Die "the destination opencode.json is no longer a file: $Path"
    }
    if (!(Test-SingleLinkFile -Path $Path)) {
        Install-Die "the destination opencode.json is not a regular file or has multiple hard links: $Path"
    }
}

function Assert-Ruby {
    # The Unix PowerShell merge path — a Windows host resolves Ruby, python
    # and python3 through Resolve-MergeInterpreter instead. The only no-Ruby
    # paths are a fresh target and an existing config already byte-identical
    # to the baseline. Check before staging so a machine without a usable
    # Ruby 2.6+ fails closed with the installer's own diagnostic.
    $ruby = Get-Command ruby -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -eq $ruby) {
        Install-Die 'A customized opencode.json is merged through merge-opencode.rb, which requires Ruby 2.6+; no ruby was found on PATH.'
    }
    $versionText = & $ruby.Source -e 'print RUBY_VERSION'
    $versionRc = $LASTEXITCODE
    $version = "$versionText".Trim()
    if ($versionRc -ne 0) {
        Install-Die "cannot query the ruby version ($($ruby.Source))"
    }
    $parts = $version.Split('.')
    if ($parts.Count -lt 2) { Install-Die "unexpected ruby version string: $version" }
    $major = 0; $minor = 0
    if (-not [int]::TryParse($parts[0], [ref]$major) -or
        -not [int]::TryParse($parts[1], [ref]$minor)) {
        Install-Die "unexpected ruby version string: $version"
    }
    if ($major -lt 2 -or ($major -eq 2 -and $minor -lt 6)) {
        Install-Die "merge-opencode.rb requires Ruby 2.6+; found $version."
    }
    return $ruby.Source
}

function Probe-Interpreter {
    # Runs one resolved interpreter Application with its version probe and
    # returns @{ Ok; Version } when the probe answers with exactly a
    # major.minor token, otherwise @{ Ok = $false; Reason }. Safe against an
    # absent, unlaunchable or old interpreter and against a Windows Store
    # alias stub: the error preference and the native-command error
    # preference are relaxed for the call (a stub writing to stderr must not
    # be promoted to a terminating error), the probe's stderr is captured
    # with its stdout, and only an exact version token on a zero exit counts
    # — anything else is a reason to skip the candidate, never an exception.
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string[]]$ProbeArgs)
    $savedEap = $ErrorActionPreference
    $savedNative = $PSNativeCommandUseErrorActionPreference
    $out = $null
    try {
        $ErrorActionPreference = 'Continue'
        $PSNativeCommandUseErrorActionPreference = $false
        $out = & $Exe @ProbeArgs 2>&1
    } catch {
        return @{ Ok = $false; Reason = 'could not be launched' }
    } finally {
        $ErrorActionPreference = $savedEap
        $PSNativeCommandUseErrorActionPreference = $savedNative
    }
    if ($LASTEXITCODE -ne 0) {
        return @{ Ok = $false; Reason = "the version probe failed (exit $LASTEXITCODE)" }
    }
    $text = ((@($out | ForEach-Object { if ($_ -is [string]) { $_ } else { "$_" } }) -join "`n").Trim())
    if ($text -match '^(\d+)\.(\d+)(?:\.\d+)?$') {
        return @{ Ok = $true; Version = "$($Matches[1]).$($Matches[2])" }
    }
    return @{ Ok = $false; Reason = 'an unexpected version probe' }
}

function Resolve-MergeInterpreter {
    # Windows merge interpreters, in preference order: a usable Ruby 2.6+,
    # then python, then python3. Every candidate is resolved through every
    # Application match of its name on PATH — a Windows Store alias may
    # shadow the real executable, so every match is probed in PATH order and
    # only a name whose every match is unusable moves on to the next name.
    # The first usable match wins and runs its helper; nothing is retried
    # after the merge itself is invoked — a refused merge from the selected
    # helper fails the install.
    $specs = @(
        [pscustomobject]@{
            Kind = 'ruby'; Names = @('ruby'); Helper = 'merge-opencode.rb'
            ProbeArgs = @('-e', 'print RUBY_VERSION'); Min = '2.6'; MinMajor = 2; MinMinor = 6
        },
        [pscustomobject]@{
            Kind = 'python'; Names = @('python', 'python3'); Helper = 'merge-opencode.py'
            # No quote and no percent in the probe code: Windows PowerShell 5.1's
            # legacy native argv passing mangles both, so chr(46) joins the parts.
            ProbeArgs = @('-I', '-c', 'import sys;print(chr(46).join(map(str,sys.version_info[:2])))')
            Min = '3.10'; MinMajor = 3; MinMinor = 10
        }
    )
    $findings = [Collections.Generic.List[string]]::new()
    foreach ($spec in $specs) {
        foreach ($name in $spec.Names) {
            # Every Application match of the name on PATH, in PATH order: a
            # Store alias may shadow the real executable, so all matches are
            # probed and only a name whose every match is unusable moves on.
            $cmds = @(Get-Command -Name $name -CommandType Application -All -ErrorAction SilentlyContinue)
            if ($cmds.Count -eq 0) {
                $findings.Add("${name}: not found on PATH")
            } else {
                foreach ($cmd in $cmds) {
                    $probe = Probe-Interpreter -Exe $cmd.Source -ProbeArgs $spec.ProbeArgs
                    if (-not $probe.Ok) {
                        $findings.Add("$name ($($cmd.Source)): $($probe.Reason)")
                        continue
                    }
                    $vp = $probe.Version.Split('.')
                    $major = 0; $minor = 0
                    [void][int]::TryParse($vp[0], [ref]$major)
                    [void][int]::TryParse($vp[1], [ref]$minor)
                    if ($major -lt $spec.MinMajor -or
                        ($major -eq $spec.MinMajor -and $minor -lt $spec.MinMinor)) {
                        $findings.Add("$name ($($cmd.Source)): version $($probe.Version) is below $($spec.Min)+")
                        continue
                    }
                    return @{ Kind = $spec.Kind; Path = $cmd.Source; Helper = $spec.Helper }
                }
            }
        }
    }
    Install-Die ("A customized opencode.json is merged through merge-opencode.rb (Ruby 2.6+) or " +
        "merge-opencode.py (Python 3.10+); no usable interpreter was found on PATH: " +
        ($findings -join '; ') + '.')
}

function Get-UnixConfigStamp {
    param([string]$RubyPath, [string]$Path)
    # ctime (including available subsecond precision) detects Unix ACL
    # changes that do not affect the mode or contents.
    $stamp = & $RubyPath -e 's = File.lstat(ARGV.fetch(0)); print [s.dev, s.ino, s.mode, s.uid, s.gid, s.ctime.to_r].join(":")' $Path
    if ($LASTEXITCODE -ne 0 -or !$stamp) {
        Install-Die "cannot read the security metadata of $Path"
    }
    return "$stamp"
}

Write-Warning 'This overwrites the shipped agents/, commands/ and skills/ files; an existing opencode.json is merged, not replaced. Back up your config first.'
$dest = Read-Host "OpenCode config directory [$HOME/.config/opencode]"
if (!$dest) { $dest = Join-Path $HOME '.config/opencode' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest)
$dest = Get-PhysicalPath $dest
# Conservative checkout boundary: OrdinalIgnoreCase on every host, so a case
# alias of the checkout — or of a path inside it — is refused too, not just an
# exact-case path (Windows file systems are case-insensitive, and POSIX mounts
# can be aliased or case-folded).
if (("$dest$sep").StartsWith("$src$sep", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a directory outside the checkout.'
}

# Shipped files to copy, with their destination-relative paths (the platform
# local-*.md variants, caches and .DS_Store excluded).
$files = [Collections.Generic.List[object]]::new()
foreach ($folder in 'agents', 'commands', 'skills') {
    Get-ChildItem -LiteralPath (Join-Path $src $folder) -File -Recurse -Force | ForEach-Object {
        $relative = $_.FullName.Substring($src.Length + 1)
        if ($relative -match '^agents[\\/]local-.*\.md$|[\\/]__pycache__[\\/]|\.pyc$|[\\/]\.DS_Store$') { return }
        $files.Add($_)
    }
}

# Fail closed on reparse paths in the managed destination children: a
# symlinked or junctioned child — agents/ pointing into the checkout, a
# single file redirected into it, the merged AGENTS.md or the overwritten
# opencode.json — would redirect the writes below through it. Every write
# path's components below the destination are inspected through their parent
# directory's entry attributes, never by following the path.
$managed = [Collections.Generic.List[string]]::new()
$managed.Add('AGENTS.md')
$managed.Add('opencode.json')
$managed.Add('agents/local.md')
foreach ($f in $files) { $managed.Add($f.FullName.Substring($src.Length + 1)) }
$unsafe = Test-ManagedDestSafe -Dest $dest -Children $managed.ToArray()
if ($unsafe) {
    throw "A managed destination child is a reparse point: $unsafe"
}
[void][IO.Directory]::CreateDirectory($dest)

# Existing managed file leaves, in place: the installer copies over them, so
# an existing leaf must be a regular, single-linked file — a directory, FIFO
# or a name that is also hard-linked elsewhere would take the copy through it
# (the sh twin's preflight_file leaf check). AGENTS.md is exempt: the merge
# below stages it and refuses a linked or nonregular target itself, and its
# reparse case is already refused above.
foreach ($rel in $managed) {
    if ($rel -ceq 'AGENTS.md') { continue }
    $leaf = Join-Path $dest $rel
    if (!(Test-Path -LiteralPath $leaf)) { continue }
    if (!(Test-SingleLinkFile -Path $leaf)) {
        throw "A managed destination child is not a regular file or has multiple hard links: $leaf"
    }
}

# Stage opencode.json after every managed destination preflight and before
# AGENTS.md or any shipped copy is written; publish it after those writes.
# Three cases:
#   - no existing config: the exact baseline is staged byte-for-byte through
#     a CreateNew file and published with a no-clobber Move; no helper;
#   - existing config byte-identical to the baseline: no stage and no helper;
#     publication rechecks the target and preserves its bytes and mtime;
#   - existing customized config: a merge helper is required — resolved and
#     checked before anything is staged. The bytes are snapshotted privately
#     and the root CLI merges them into a protected stage created before the
#     interpreter receives it:
#
#       ruby merge-opencode.rb BASELINE SNAPSHOT PRECREATED_STAGE
#       python -I merge-opencode.py BASELINE SNAPSHOT PRECREATED_STAGE
#
#     Windows resolves the interpreter first: a usable Ruby 2.6+, then
#     python, then python3 — the first usable one runs its helper, and a
#     refused merge is never retried through another. Unix PowerShell stays
#     Ruby-only. The merged stage is compared byte-for-byte with the snapshot
#     and identical output is a no-op. Publication keeps the target's
#     metadata. Windows: the stage carries the target's ACL (copied when it
#     was created) into the File.Replace. Unix: a chmod alone on the stage
#     could lose the target's owner, group or a restrictive ACL, so the
#     merged bytes go through a carrier — a private 0700 directory holds a
#     cp -p of the target whose owner and group are verified against the
#     target's (fail closed when cp -p could not carry them), the merged
#     bytes are written through it and the target's mode is re-applied. The
#     live target is rechecked and compared against the snapshot immediately
#     before the replacement, on both platforms and after any carrier work.
#     On Darwin a bare 0600/0700 cannot remove ACLs inherited from the
#     destination directory, so the stage and snapshot containers and the
#     carrier directory are stripped with chmod -N before private bytes
#     enter them. Every stage, snapshot and container directory is removed by
#     try/finally if AGENTS, a copy, the interpreter or publication fails;
#     the snapshot is retained until then, so a successful publication leaves
#     no residue either.
$configTarget = Join-Path $dest 'opencode.json'
$baselinePath = Join-Path $src 'baseline.json'
$configStage = $null
$configSnapshot = $null
$carrier = $null
$configPublish = 'fresh'
$baselineText = $Latin1.GetString([IO.File]::ReadAllBytes($baselinePath))
$snapshotText = ''

try {
    if (!(Test-Path -LiteralPath $configTarget)) {
        $configStage = New-ProtectedStageFile -Original $configTarget -Suffix 'baseline' -Text $baselineText
        Set-StagedUnixMode $configStage $baselinePath
    } else {
        Assert-ConfigFile -Path $configTarget
        $configAttrs = [IO.FileInfo]::new($configTarget).Attributes
        $snapshotText = $Latin1.GetString([IO.File]::ReadAllBytes($configTarget))
        if ([string]::Equals($snapshotText, $baselineText, [StringComparison]::Ordinal)) {
            $configPublish = 'identical'
        } else {
            $configPublish = 'merged'
            if ($IsWinHost) {
                # Windows: a usable Ruby 2.6+, then python, then python3 —
                # resolved and probed before anything is staged, and the
                # first usable one runs its helper; a refused merge is never
                # retried through another interpreter.
                $interp = Resolve-MergeInterpreter
            } else {
                # Unix PowerShell stays Ruby-only: the merge and the security
                # metadata stamp before publication both go through Ruby.
                $interp = @{ Kind = 'ruby'; Path = Assert-Ruby; Helper = 'merge-opencode.rb' }
            }
            if ($IsWinHost) {
                $configSecurity = (Get-Acl -LiteralPath $configTarget).Sddl
            }
            $configSnapshot = New-ProtectedStageFile `
                -Original $configTarget -Suffix 'snapshot' -Text $snapshotText -ProtectExisting
            $configStage = New-ProtectedStageFile -Original $configTarget -Suffix 'stage' -ProtectExisting
            $mergeHelper = Join-Path $src $interp.Helper
            if ($interp.Kind -ceq 'python') {
                $null = & $interp.Path -I $mergeHelper $baselinePath $configSnapshot $configStage
            } else {
                $null = & $interp.Path $mergeHelper $baselinePath $configSnapshot $configStage
            }
            $mergeRc = $LASTEXITCODE
            if ($mergeRc -ne 0) {
                Install-Die "merge-opencode failed (exit $mergeRc): $mergeHelper"
            }
        }
    }

    # AGENTS.md: created or merged with the shipped scratch block after the
    # destination and opencode.json stage are validated. A malformed marker
    # set or a symlinked/nonregular destination fails the install; the staged
    # config is unpublished and the live config stays in place.
    & (Join-Path $src 'merge-user-agents.ps1') `
        -Payload (Join-Path (Join-Path $src 'user') 'AGENTS.md') `
        -TargetDir $dest

    foreach ($f in $files) {
        $target = Join-Path $dest $f.FullName.Substring($src.Length + 1)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath $f.FullName -Destination $target -Force
    }
    Copy-Item -LiteralPath (Join-Path $src "agents/local-$os.md") -Destination (Join-Path $dest 'agents/local.md') -Force

    # Publication is the last write. Fresh bytes use a no-overwrite Move;
    # merged bytes replace the rechecked target atomically. Identical bytes
    # are not rewritten.
    if ($configPublish -ceq 'fresh') {
        # The bare command needs its own parentheses: in command mode a
        # trailing -or would bind as an argument to Test-ReparseEntry.
        if ((Test-ReparseEntry -Path $configTarget) -or
            [IO.File]::Exists($configTarget) -or
            [IO.Directory]::Exists($configTarget)) {
            Install-Die "the destination opencode.json appeared while it was being installed: $configTarget"
        }
        try {
            if ($HasNoClobberMove) { [IO.File]::Move($configStage, $configTarget, $false) }
            else { [IO.File]::Move($configStage, $configTarget) }
        } catch {
            Install-Die "the destination opencode.json appeared while it was being installed: $configTarget"
        }
        Write-Host "Merged ${configTarget}: copied from baseline"
    } elseif ($configPublish -ceq 'identical') {
        Assert-ConfigFile -Path $configTarget
        $currentText = $Latin1.GetString([IO.File]::ReadAllBytes($configTarget))
        if (!([string]::Equals($currentText, $baselineText, [StringComparison]::Ordinal))) {
            Install-Die 'the destination opencode.json changed during the merge.'
        }
        Write-Host "Merged ${configTarget}: already up to date"
    } else {
        # Compare the helper's output with the private snapshot: identical
        # output is a no-op that keeps the live target.
        $stageText = $Latin1.GetString([IO.File]::ReadAllBytes($configStage))
        $identical = [string]::Equals($stageText, $snapshotText, [StringComparison]::Ordinal)
        if ($identical) {
            # No publication is needed, so the live target must still be its
            # own regular, single-linked entry holding the snapshot's bytes.
            Assert-ConfigFile -Path $configTarget
            $currentText = $Latin1.GetString([IO.File]::ReadAllBytes($configTarget))
            if (!([string]::Equals($currentText, $snapshotText, [StringComparison]::Ordinal))) {
                Install-Die 'the destination opencode.json changed during the merge.'
            }
            Write-Host "Merged ${configTarget}: already up to date"
        } else {
            # A read-only Windows target would make the replacement fail only
            # after copying the ACL, so refuse rather than clearing its flag.
            if ($IsWinHost -and ($configAttrs -band [IO.FileAttributes]::ReadOnly)) {
                Install-Die 'the destination opencode.json is read-only and the merge needs to rewrite it.'
            }
            # The file to publish: Windows — the stage, which already carries
            # the target's ACL (copied when it was created); Unix — the
            # carrier prepared next.
            $publishFile = $configStage
            if (-not $IsWinHost) {
                # Reuse the private stage directory: it was created
                # exclusively and any inherited Darwin ACL was removed.
                Assert-ConfigFile -Path $configTarget
                $configSecurity = Get-UnixConfigStamp -RubyPath $interp.Path -Path $configTarget
                $carrier = Join-Path ([IO.Path]::GetDirectoryName($configStage)) 'publish.json'
                & /bin/cp -p $configTarget $carrier
                if ($LASTEXITCODE -ne 0) { Install-Die "cannot carry $configTarget's metadata into the publish directory" }
                # cp -p cannot chown across users: the carrier must really
                # carry the target's owner and group, or the publication fails
                # closed instead of silently swapping ownership.
                if ($IsMacOS) { $targetOwn = & /usr/bin/stat -f '%u %g' $configTarget }
                else { $targetOwn = & /usr/bin/stat -c '%u %g' $configTarget }
                if ($LASTEXITCODE -ne 0) { Install-Die "cannot read the owner of $configTarget" }
                if ($IsMacOS) { $carrierOwn = & /usr/bin/stat -f '%u %g' $carrier }
                else { $carrierOwn = & /usr/bin/stat -c '%u %g' $carrier }
                if ($LASTEXITCODE -ne 0) { Install-Die "cannot read the owner of the carrier: $carrier" }
                if ("$targetOwn" -cne "$carrierOwn") {
                    Install-Die "the carrier does not carry the target's owner and group ($targetOwn vs $carrierOwn): $carrier"
                }
                # u+w first, so a read-only target does not leave the carrier
                # unwritable; the target's mode is re-applied after the content.
                & /bin/chmod u+w $carrier
                if ($LASTEXITCODE -ne 0) { Install-Die "cannot make the carrier writable: $carrier" }
                [IO.File]::WriteAllBytes($carrier, [IO.File]::ReadAllBytes($configStage))
                Set-StagedUnixMode $carrier $configTarget
                $publishFile = $carrier
            }
            # Immediately before the replacement — on both platforms and after
            # any carrier work — the live target must still be its own regular,
            # single-linked entry holding the snapshot's bytes.
            Assert-ConfigFile -Path $configTarget
            $currentText = $Latin1.GetString([IO.File]::ReadAllBytes($configTarget))
            if (!([string]::Equals($currentText, $snapshotText, [StringComparison]::Ordinal))) {
                Install-Die 'the destination opencode.json changed during the merge.'
            }
            if ($IsWinHost) {
                $currentSecurity = (Get-Acl -LiteralPath $configTarget).Sddl
                $stageSecurity = (Get-Acl -LiteralPath $publishFile).Sddl
                if ($stageSecurity -cne $configSecurity -or
                    [IO.File]::GetAttributes($configTarget) -ne $configAttrs) {
                    Install-Die 'cannot preserve the destination opencode.json security settings.'
                }
            } else {
                $currentSecurity = Get-UnixConfigStamp -RubyPath $interp.Path -Path $configTarget
            }
            if ($currentSecurity -cne $configSecurity) {
                Install-Die 'the destination opencode.json permissions or file identity changed during the merge.'
            }
            [IO.File]::Replace($publishFile, $configTarget, [NullString]::Value)
            Write-Host "Merged ${configTarget}: merged"
        }
    }
} finally {
    if ($null -ne $configStage -and [IO.File]::Exists($configStage)) {
        try { [IO.File]::Delete($configStage) } catch { }
    }
    if ($null -ne $configSnapshot -and [IO.File]::Exists($configSnapshot)) {
        try { [IO.File]::Delete($configSnapshot) } catch { }
    }
    if ($null -ne $carrier -and [IO.File]::Exists($carrier)) {
        try { [IO.File]::Delete($carrier) } catch { }
    }
    # The Unix stage and snapshot live in mktemp -d containers: their parents
    # are removed here, but only when empty — a directory this installer
    # created through the helper, never the destination itself.
    foreach ($tmpFile in @($configStage, $configSnapshot)) {
        if ($null -ne $tmpFile) {
            $container = [IO.Path]::GetDirectoryName($tmpFile)
            if ($container -cne $dest -and [IO.Directory]::Exists($container)) {
                try { [IO.Directory]::Delete($container) } catch { }
            }
        }
    }
}

Write-Host "Installed in $dest"
