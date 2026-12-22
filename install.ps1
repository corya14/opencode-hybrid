$ErrorActionPreference = 'Stop'
if ($IsMacOS) { $os = 'mac' }
elseif ($IsLinux) { $os = 'lin' }
else { $os = 'win' }

if (!(Get-Command unsubscribe.py -CommandType Application -ErrorAction SilentlyContinue)) {
    Write-Warning 'unsubscribe.py is not executable on PATH. The unsubscribe MCP will be unavailable.'
}
Write-Warning 'This overwrites opencode.json and matching files. Back up your config first.'
$dest = Read-Host "OpenCode config directory [$HOME/.config/opencode]"
if (!$dest) { $dest = Join-Path $HOME '.config/opencode' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest)
$sep = [IO.Path]::DirectorySeparatorChar
if (("$dest$sep").StartsWith("$PSScriptRoot$sep", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a directory outside the checkout.'
}
foreach ($folder in 'agents', 'commands', 'skills') {
    Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $folder) -File -Recurse -Force | ForEach-Object {
        $relative = $_.FullName.Substring($PSScriptRoot.Length + 1)
        if ($relative -match '^agents[\\/]local-.*\.md$|[\\/]__pycache__[\\/]|\.pyc$|[\\/]\.DS_Store$') { return }
        $target = Join-Path $dest $relative
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath $_.FullName -Destination $target -Force
    }
}
Copy-Item -LiteralPath "$PSScriptRoot/agents/local-$os.md" -Destination "$dest/agents/local.md" -Force
Copy-Item -LiteralPath "$PSScriptRoot/baseline.json" -Destination "$dest/opencode.json" -Force
Write-Host "Installed in $dest"
