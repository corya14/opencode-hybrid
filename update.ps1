$ErrorActionPreference = 'Stop'

# Shared path helpers: Get-PhysicalPath, Test-ReparseEntry, Test-SingleLinkFile
# and Test-ManagedDestSafe (physical-path.ps1, dot-sourced).
. (Join-Path $PSScriptRoot 'physical-path.ps1')

# Physical checkout path: resolves symlinked/aliased directories so the
# boundary check and the payload/helper lookups are physical. Captured before
# the script descends into $dest/agents.
$src = Get-PhysicalPath $PSScriptRoot

$dest = Read-Host "OpenCode config directory [$HOME/.config/opencode]"
if (!$dest) { $dest = Join-Path $HOME '.config/opencode' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest)
$dest = Get-PhysicalPath $dest
$sep = [IO.Path]::DirectorySeparatorChar
# Conservative checkout boundary: OrdinalIgnoreCase on every host, so a case
# alias of the checkout — or of a path inside it — is refused too, not just an
# exact-case path. Checked before $dest/agents is resolved and before the
# model prompts.
if (("$dest$sep").StartsWith("$src$sep", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a directory outside the checkout.'
}
# Fail closed on reparse paths in the managed destination children (the
# merged AGENTS.md and the agents/ directory the re-pins write through),
# before anything is resolved or read.
$unsafe = Test-ManagedDestSafe -Dest $dest -Children @('AGENTS.md', 'agents')
if ($unsafe) {
    throw "A managed destination child is a reparse point: $unsafe"
}
# The agents directory must be a directory in its own right: missing or a
# non-directory fails here, before anything below it is resolved or read (the
# sh twin's [ ! -d ] check).
$agentsPath = Join-Path $dest 'agents'
if (-not [IO.Directory]::Exists($agentsPath)) {
    throw "agents directory is missing or not a directory: $agentsPath"
}
$agents = (Resolve-Path -LiteralPath $agentsPath).ProviderPath
# Independent check: the physical agents directory must sit outside the
# checkout in its own right — a logical path that resolves through a link
# into the checkout is refused even when $dest itself is outside it.
$agentsPhys = Get-PhysicalPath $agents
if (("$agentsPhys$sep").StartsWith("$src$sep", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a directory outside the checkout.'
}

$primary = Read-Host 'Primary model (hybrid) [openai/gpt-6.2-sol#medium]'
if (!$primary) { $primary = 'openai/gpt-6.2-sol#medium' }
$expert = Read-Host 'Expert model [openai/gpt-6.3-astra#medium]'
if (!$expert) { $expert = 'openai/gpt-6.3-astra#medium' }
$useLuna = Read-Host 'Use GPT-6 Luna (OpenAI) for local agents, including Gmail and unsubscribe? [y/N]'
if ($useLuna -in 'y','yes') {
    $localModel = 'openai/gpt-6-luna'
} else {
    $localModel = Read-Host 'Local model [basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k]'
    if (!$localModel) { $localModel = 'basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k' }
}
foreach ($model in $primary, $expert, $localModel) {
    if ($model -notmatch '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.:/-]+(#[a-zA-Z0-9_.-]+)?$') {
        throw 'Expected provider/model or provider/model#variant'
    }
}

# AGENTS.md: created or merged with the shipped scratch block after the model
# answers are validated and before the re-pins write anything. A malformed
# marker set or a symlinked/nonregular destination fails the merge and, with
# it, the update.
& (Join-Path $src 'merge-user-agents.ps1') `
    -Payload (Join-Path (Join-Path $src 'user') 'AGENTS.md') `
    -TargetDir $dest

foreach ($agent in 'hybrid','expert','local','qybrid','scout','worker','verifier','gmail','unsubscribe') {
    $file = Join-Path $agents "$agent.md"
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { continue }
    # Fail closed on a linked agent file: the entry's own attributes at the
    # exact path, never by following it (the sh twin's [ ! -L ]).
    if (Test-ReparseEntry -Path $file) { continue }
    # Skip a nonregular or hardlinked agent file before reading it.
    if (!(Test-SingleLinkFile -Path $file)) { continue }
    $model = $localModel
    if ($agent -eq 'hybrid') { $model = $primary }
    if ($agent -eq 'expert') { $model = $expert }
    if ($agent -in 'worker','verifier' -and $model -notmatch '#') { $model += '#high' }
    # Decode without stripping an existing UTF-8 BOM.
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $text = $utf8.GetString([IO.File]::ReadAllBytes($file))
    $header = [regex]::Match($text, '(?ms)\A\uFEFF?---\r?\n.*?^---\r?$').Value
    $pins = [regex]::Matches($header, '(?m)^model:[^\r\n]*')
    if ($pins.Count -ne 1) {
        Write-Warning "Skipping $agent.md: expected one frontmatter model line"
        continue
    }
    $pin = $pins[0]
    $updated = $text.Remove($pin.Index, $pin.Length).Insert($pin.Index, "model: `"$model`"")
    [IO.File]::WriteAllText($file, $updated, $utf8)
    Write-Host "Updated $agent.md"
}