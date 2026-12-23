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

if (!(Get-Command unsubscribe.py -CommandType Application -ErrorAction SilentlyContinue)) {
    Write-Warning 'unsubscribe.py is not executable on PATH. The unsubscribe MCP will be unavailable.'
}
Write-Warning 'This overwrites opencode.json and matching files. Back up your config first.'
$dest = Read-Host "OpenCode config directory [$HOME/.config/opencode]"
if (!$dest) { $dest = Join-Path $HOME '.config/opencode' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest)
$dest = Get-PhysicalPath $dest
$sep = [IO.Path]::DirectorySeparatorChar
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

# AGENTS.md: created or merged with the shipped scratch block after the
# destination is validated and before any other content is written. A
# malformed marker set or a symlinked/nonregular destination fails the merge
# and, with it, the install.
& (Join-Path $src 'merge-user-agents.ps1') `
    -Payload (Join-Path (Join-Path $src 'user') 'AGENTS.md') `
    -TargetDir $dest

foreach ($f in $files) {
    $target = Join-Path $dest $f.FullName.Substring($src.Length + 1)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath $f.FullName -Destination $target -Force
}
Copy-Item -LiteralPath (Join-Path $src "agents/local-$os.md") -Destination (Join-Path $dest 'agents/local.md') -Force
Copy-Item -LiteralPath (Join-Path $src 'baseline.json') -Destination (Join-Path $dest 'opencode.json') -Force
Write-Host "Installed in $dest"