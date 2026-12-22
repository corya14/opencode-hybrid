$ErrorActionPreference = 'Stop'
$dest = Read-Host "OpenCode config directory [$HOME/.config/opencode]"
if (!$dest) { $dest = Join-Path $HOME '.config/opencode' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest)
$agents = (Resolve-Path -LiteralPath (Join-Path $dest 'agents')).ProviderPath

$primary = Read-Host 'Primary model (hybrid) [openai/gpt-6.1-sol#medium]'
if (!$primary) { $primary = 'openai/gpt-6.1-sol#medium' }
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

foreach ($agent in 'hybrid','expert','local','qybrid','scout','worker','verifier','gmail','unsubscribe') {
    $file = Join-Path $agents "$agent.md"
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { continue }
    if ((Get-Item -LiteralPath $file).Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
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
