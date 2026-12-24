# tests/test-install-ps1.ps1 — offline tests for install.ps1, update.ps1,
# merge-user-agents.ps1, merge-opencode.rb and physical-path.ps1. PowerShell 7+;
# no network, no
# live config and no repo writes: the known shipped source names are copied by
# hand into a disposable checkout fixture under TMPDIR (never by enumerating
# the real checkout, so ignored files cannot leak in), and every installer case
# installs/updates a temp destination from that fixture. The entrypoints run
# in-process with & and resolve Read-Host/Write-Host/Write-Warning through the
# caller's scope chain, which this script shadows. Run with:
#
#   pwsh -NoProfile -File tests/test-install-ps1.ps1
#
# Exits 0 when every case passes, 1 otherwise: one FAIL line per failure
# (stderr) and a final tally (stdout). Link-dependent cases skip (with a note)
# where the host cannot create symlinks.

$ErrorActionPreference = 'Continue'
$Repo = Split-Path -Parent $PSScriptRoot
$BEG = '<!-- opencode-hybrid:scratch:begin -->'
$ENDM = '<!-- opencode-hybrid:scratch:end -->'
# The UTF-8 BOM as the merge helper decodes it (three Latin-1 chars), and as one char for UTF-8 writing.
$BOMChars = [string][char]0xEF + [char]0xBB + [char]0xBF
$BOM1 = [char]0xFEFF

# Byte-exact text helpers: Latin-1 decode (bijective byte/char map) to compare, UTF-8 without BOM to write.
function Get-Text { param([string]$Path) return [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($Path)) }
function Set-Text { param([string]$Path, [string]$Text) [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false)) }
function New-CustomOpencodeJson {
    # Baseline defaults changed by one non-default value plus a top-level MCP
    # block that the merge must preserve. The existing update test's synthetic
    # config is built from its installed baseline.
    param([Parameter(Mandatory)][string]$Baseline)
    $text = $Baseline -replace '"default_agent": "hybrid"', '"default_agent": "custom/old"'
    $cut = $text.LastIndexOf('}')
    $synthLines = @(
        '  "mcp": {',
        '    "servers": {',
        '      "synthetic": {',
        '        "type": "local",',
        '        "command": ["synthetic-mcp.py"],',
        '        "protocol": "legacy",',
        '        "codemode": false',
        '      }',
        '    }',
        '  }',
        '}'
    )
    return $text.Substring(0, $cut).TrimEnd() + ",`n" + ($synthLines -join "`n") + "`n"
}

$script:Pass = 0; $script:Fail = 0; $script:NoLinks = $false
$script:Links = [Collections.Generic.List[string]]::new()
$script:MRc = 0; $script:MErr = ''
$fixtureIO = @{ HostOut = ''; Answers = [Collections.Generic.Queue[string]]::new(); Prompts = [Collections.Generic.List[string]]::new(); Warnings = [Collections.Generic.List[string]]::new() }

# Host-command shadows: the scripts under test resolve these via the caller.
# Prompts and warnings are recorded so the cases can assert on them.
function Read-Host { param([Parameter(Position = 0)][string]$Prompt) $fixtureIO.Prompts.Add($Prompt); return $fixtureIO.Answers.Dequeue() }
function Write-Host { param([Parameter(ValueFromRemainingArguments)][object[]]$Rest) $fixtureIO.HostOut += ($Rest -join ' ') + "`n" }
function Write-Warning { param([Parameter(Position = 0)][string]$Message) $fixtureIO.Warnings.Add($Message) }

function Pass { $script:Pass += 1 }
function Fail { param([string]$Message) $script:Fail += 1; [Console]::Error.WriteLine("FAIL: $Message") }
function Eq {
    param([string]$Desc, [string]$Expected, [string]$Actual)
    if ([string]::Equals($Expected, $Actual, [StringComparison]::Ordinal)) { Pass }
    else { Fail "${Desc}: expected [$Expected] got [$Actual]" }
}
function Has {
    param([string]$Desc, [string]$Needle, [string]$Haystack)
    if ($null -ne $Haystack -and $Haystack.Contains($Needle)) { Pass }
    else { Fail "${Desc}: missing [$Needle]: $Haystack" }
}
function New-SymLink {
    param([string]$Link, [string]$Target)
    try { New-Item -ItemType SymbolicLink -Path $Link -Value $Target -ErrorAction Stop | Out-Null; $script:Links.Add($Link); return $true }
    catch { $script:NoLinks = $true; return $false }
}
function Test-Parses {
    # Parser error count for one file (0 when clean).
    param([string]$Path)
    $toks = $null; $errs = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$toks, [ref]$errs)
    return "$($errs.Count)"
}
function Invoke-Merge {
    # Runs the fixture's merge helper; captures exceptions and host output.
    param([string]$P, [string]$D)
    $script:MRc = 0; $script:MErr = ''; $fixtureIO.HostOut = ''
    try { $null = & (Join-Path $script:FRepo 'merge-user-agents.ps1') -Payload $P -TargetDir $D }
    catch { $script:MRc = 1; $script:MErr = "$($_.Exception.Message)" }
}
function Invoke-Installer {
    # Runs an installer script in-process with queued answers.
    param([string]$Script, [string[]]$Answers)
    $fixtureIO.Answers.Clear()
    $fixtureIO.Prompts.Clear()
    $fixtureIO.Warnings.Clear()
    foreach ($a in $Answers) { $fixtureIO.Answers.Enqueue($a) }
    $fixtureIO.HostOut = ''
    $rc = 0; $err = ''
    try { $null = & $Script } catch { $rc = 1; $err = "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
    return @{ Rc = $rc; Err = $err }
}

# Disposable checkout fixture: only these known shipped names are copied from
# the real checkout (no enumeration — ignored files and caches stay behind).
$shipped = [Collections.Generic.List[string]]::new()
foreach ($n in 'install.ps1', 'update.ps1', 'merge-user-agents.ps1', 'physical-path.ps1', 'merge-opencode.rb', 'baseline.json', 'user/AGENTS.md') { $shipped.Add($n) }
foreach ($a in 'hybrid', 'qybrid', 'expert', 'local-mac', 'local-lin', 'local-win', 'scout', 'worker', 'verifier') { $shipped.Add("agents/$a.md") }
foreach ($c in 'hybrid', 'qybrid', 'expert', 'batch', 'local', 'scout', 'review-hybrid') { $shipped.Add("commands/$c.md") }
foreach ($n in 'SKILL.md', 'runner.py', 'tests/test_runner.py', 'examples/classify.json',
               'examples/extract.json', 'examples/transform.json', 'examples/extract-items.jsonl',
               'examples/transform-items.jsonl', 'examples/items.jsonl') { $shipped.Add("skills/hybrid-orchestration/$n") }
$shipped.Add('skills/complain/SKILL.md')

$Fix = Join-Path ([IO.Path]::GetTempPath()) ('ps1.' + [IO.Path]::GetRandomFileName())
$script:FRepo = Join-Path $Fix 'repo'; $FDest = Join-Path $Fix 'dest'
$UpAlias = Join-Path $Fix 'REPO'; $UpExisted = Test-Path -LiteralPath $UpAlias

try {
    foreach ($n in $shipped) {
        $dst = Join-Path $script:FRepo $n
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst)); Copy-Item -LiteralPath (Join-Path $Repo $n) -Destination $dst
    }
    $plPath = Join-Path $script:FRepo 'user/AGENTS.md'
    $payloadText = Get-Text $plPath
    $plText = if ($payloadText.StartsWith($BOMChars, [StringComparison]::Ordinal)) { $payloadText.Substring(3) } else { $payloadText }
    $baselineText = Get-Text (Join-Path $script:FRepo 'baseline.json')
    # A stale pin in the fixture: a write reaching through the fixture as a refused destination would
    # rewrite it, so its survival proves the checkout was never written.
    $hybridSrc = Join-Path $script:FRepo 'agents/hybrid.md'
    Set-Text $hybridSrc ((Get-Text $hybridSrc) -replace '(?m)^model:[^\r\n]*', 'model: "stale/before"')

    # ---- parser checks: entrypoints, helper and this test file ----
    foreach ($t in 'install.ps1', 'update.ps1', 'merge-user-agents.ps1', 'physical-path.ps1') {
        Eq "parse $t" '0' (Test-Parses (Join-Path $Repo $t))
    }
    Eq 'parse this test' '0' (Test-Parses $PSCommandPath)

    # ---- the real checkout ships neither mail companion: the fixture below
    # is populated from an allowlist, so a stray source re-add would never
    # reach the destination and the install checks alone would miss it ----
    if (-not (Test-Path -LiteralPath (Join-Path $Repo 'agents/gmail.md')) -and
        -not (Test-Path -LiteralPath (Join-Path $Repo 'agents/unsubscribe.md'))) { Pass } else { Fail 'source repo: mail companion agents present' }

    # ---- install: empty destination, copied payload, baseline, platform local agent ----
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($FDest)
    if ($r.Rc -ne 0) { throw "Fixture install failed: $($r.Err)" }
    Pass
    Has 'install message' 'Installed in' $fixtureIO.HostOut
    Has 'copy message' 'copied from payload' $fixtureIO.HostOut
    Eq 'agents bytes' $payloadText (Get-Text (Join-Path $FDest 'AGENTS.md'))
    Eq 'baseline bytes' $baselineText (Get-Text (Join-Path $FDest 'opencode.json'))
    if ((Test-Path -LiteralPath (Join-Path $FDest 'agents/local.md')) -and
        -not (Test-Path -LiteralPath (Join-Path $FDest 'agents/local-mac.md'))) { Pass } else { Fail 'install: platform local.md wrong' }
    if (Test-Path -LiteralPath (Join-Path $FDest 'skills/hybrid-orchestration/runner.py')) { Pass } else { Fail 'install: skills missing' }
    # A fresh install ships neither mail companion agent.
    if (-not (Test-Path -LiteralPath (Join-Path $FDest 'agents/gmail.md')) -and
        -not (Test-Path -LiteralPath (Join-Path $FDest 'agents/unsubscribe.md'))) { Pass } else { Fail 'install: mail companion agents present' }
    # The installed baseline carries no mail MCP registrations.
    if ($baselineText -notmatch '(?i)gmail|unsubscribe') { Pass } else { Fail 'baseline: mail MCP present' }
    # No unsubscribe PATH warning survives; the merge-aware overwrite warning stays.
    $warnText = $fixtureIO.Warnings -join "`n"
    Has 'install merge warning' 'overwrites the shipped agents/, commands/ and skills/ files; an existing opencode.json is merged, not replaced' $warnText
    if ($warnText -notmatch '(?i)unsubscribe') { Pass } else { Fail 'install: unsubscribe PATH warning survived' }
    Has 'baseline publish message' 'Merged ' $fixtureIO.HostOut
    Has 'baseline publish verb' 'copied from baseline' $fixtureIO.HostOut

    # ---- existing config already byte-identical to the baseline: no stage or
    # Ruby is needed; its bytes and mtime survive a second install ----
    $freshConfig = Join-Path $FDest 'opencode.json'
    $freshBefore = (Get-Item -LiteralPath $freshConfig).LastWriteTimeUtc.ToString('O')
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($FDest)
    Eq 'identical baseline rc' '0' "$($r.Rc)"
    Has 'identical baseline message' 'already up to date' $fixtureIO.HostOut
    Eq 'identical baseline bytes' $baselineText (Get-Text $freshConfig)
    Eq 'identical baseline mtime' $freshBefore (Get-Item -LiteralPath $freshConfig).LastWriteTimeUtc.ToString('O')

    # ---- existing opencode.json: Ruby merge preserves native content, then
    # a second install is byte-identical and does not replace the target ----
    $MDest = Join-Path $Fix 'dest-merge'
    [void][IO.Directory]::CreateDirectory($MDest)
    $customJson = New-CustomOpencodeJson ([IO.File]::ReadAllText((Join-Path $script:FRepo 'baseline.json')))
    $customPath = Join-Path $MDest 'opencode.json'
    Set-Text $customPath $customJson
    $customBytes = Get-Text $customPath
    if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        & /bin/chmod 640 $customPath
        if ($LASTEXITCODE -ne 0) { throw "Could not set custom config permissions: $customPath" }
        if ($IsMacOS) {
            # Plant inherited allow ACEs on the destination directory: the
            # stage containers inherit them, and
            # only chmod -N on Darwin removes them — a bare mode cannot.
            & /bin/chmod +a 'group:everyone allow read,file_inherit,directory_inherit' $MDest
            if ($LASTEXITCODE -ne 0) { throw "Could not plant inherited ACLs on $MDest" }
        }
    }
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($MDest)
    if ($r.Rc -ne 0) { throw "Custom-config install failed: $($r.Err)" }
    $mergedPath = Join-Path $MDest 'opencode.json'
    $mergedText = Get-Text $mergedPath
    $mergedJson = [IO.File]::ReadAllText($mergedPath) | ConvertFrom-Json -ErrorAction Stop
    Has 'custom merge message' 'Merged ' $fixtureIO.HostOut
    Has 'custom merge verb' ': merged' $fixtureIO.HostOut
    Eq 'custom default overwritten' 'hybrid' $mergedJson.default_agent
    Eq 'custom MCP preserved' 'synthetic-mcp.py' $mergedJson.mcp.servers.synthetic.command[0]
    if ($mergedText -cne $customBytes) { Pass } else { Fail 'custom config: merge did not re-emit it' }
    if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        if ($IsMacOS) { $mergedMode = & /usr/bin/stat -f '%Lp' $mergedPath }
        else { $mergedMode = & /usr/bin/stat -c '%a' $mergedPath }
        if ($LASTEXITCODE -ne 0) { throw "Could not read merged config permissions: $mergedPath" }
        Eq 'custom config mode preserved' '640' "$mergedMode"
    }
    # Darwin: the merged config must not carry the destination's inherited
    # allow ACLs — the publish directory is stripped with chmod -N before
    # cp -p carries the target's metadata onto the carrier file.
    if ($IsMacOS) {
        $aclLines = @(& /bin/ls -le $mergedPath)
        if ($aclLines.Count -eq 1) { Pass } else { Fail "custom merge: inherited ACLs leaked onto the merged config: $($aclLines -join ' | ')" }
    }
    # A successful publication leaves no residue: the stage, the snapshot and
    # any carrier directory are gone, only the installed tree remains.
    $mExtras = @(Get-ChildItem -LiteralPath $MDest -Force | Where-Object { $_.Name -cne 'AGENTS.md' -and $_.Name -cne 'opencode.json' -and $_.Name -cne 'agents' -and $_.Name -cne 'commands' -and $_.Name -cne 'skills' })
    if ($mExtras.Count -eq 0) { Pass } else { Fail "custom merge: stage/snapshot/carrier residue: $($mExtras.Name -join ', ')" }
    $mergedBefore = (Get-Item -LiteralPath $mergedPath).LastWriteTimeUtc.ToString('O')
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($MDest)
    Eq 'custom no-op install rc' '0' "$($r.Rc)"
    Has 'custom no-op message' 'already up to date' $fixtureIO.HostOut
    Eq 'custom no-op bytes' $mergedText (Get-Text $mergedPath)
    Eq 'custom no-op mtime' $mergedBefore (Get-Item -LiteralPath $mergedPath).LastWriteTimeUtc.ToString('O')

    # ---- update: default answers re-pin, current block left alone ----
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', '', '')
    Eq 'update rc' '0' "$($r.Rc)"
    Has 'update up to date' 'already up to date' $fixtureIO.HostOut
    Has 'update message' 'Updated hybrid.md' $fixtureIO.HostOut
    Has 'hybrid pin' 'model: "openai/gpt-6.2-sol#medium"' (Get-Text (Join-Path $FDest 'agents/hybrid.md'))
    Has 'expert pin' 'model: "openai/gpt-6.3-astra#medium"' (Get-Text (Join-Path $FDest 'agents/expert.md'))
    Has 'worker pin' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' (Get-Text (Join-Path $FDest 'agents/worker.md'))
    Eq 'baseline still' $baselineText (Get-Text (Join-Path $FDest 'opencode.json'))

    # ---- Luna update: every shipped local agent re-pins — qybrid, local and
    # scout plain, worker/verifier with #high; hybrid keeps the primary and
    # expert the expert model. Machine-local gmail/unsubscribe companions
    # (private additions, no longer shipped) are skipped: their pins stay.
    # The update also never touches opencode.json: a synthetic,
    # noncredentialed MCP entry planted in the installed config survives
    # byte-for-byte. ----
    Set-Text (Join-Path $FDest 'agents/gmail.md') "---`nmodel: `"native/machine-local`"`n---`n"
    Set-Text (Join-Path $FDest 'agents/unsubscribe.md') "---`nmodel: `"native/machine-local`"`n---`n"
    $configPath = Join-Path $FDest 'opencode.json'
    $synthJson = New-CustomOpencodeJson (Get-Text $configPath)
    Set-Text $configPath $synthJson
    $synthBytes = Get-Text $configPath
    $parsedConfig = $synthJson | ConvertFrom-Json -ErrorAction Stop
    Eq 'synthetic MCP fixture command' 'synthetic-mcp.py' $parsedConfig.mcp.servers.synthetic.command[0]
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', 'y')
    Eq 'luna update rc' '0' "$($r.Rc)"
    Eq 'luna opencode.json untouched' $synthBytes (Get-Text $configPath)
    Has 'luna hybrid pin' 'model: "openai/gpt-6.2-sol#medium"' (Get-Text (Join-Path $FDest 'agents/hybrid.md'))
    Has 'luna expert pin' 'model: "openai/gpt-6.3-astra#medium"' (Get-Text (Join-Path $FDest 'agents/expert.md'))
    Has 'luna qybrid pin' 'model: "openai/gpt-6-luna"' (Get-Text (Join-Path $FDest 'agents/qybrid.md'))
    Has 'luna local pin' 'model: "openai/gpt-6-luna"' (Get-Text (Join-Path $FDest 'agents/local.md'))
    Has 'luna scout pin' 'model: "openai/gpt-6-luna"' (Get-Text (Join-Path $FDest 'agents/scout.md'))
    Has 'luna worker pin' 'model: "openai/gpt-6-luna#high"' (Get-Text (Join-Path $FDest 'agents/worker.md'))
    Has 'luna verifier pin' 'model: "openai/gpt-6-luna#high"' (Get-Text (Join-Path $FDest 'agents/verifier.md'))
    Eq 'luna gmail untouched' 'model: "native/machine-local"' ((Get-Text (Join-Path $FDest 'agents/gmail.md')) -split "`n" | Where-Object { $_ -match '^model:' })
    Eq 'luna unsubscribe untouched' 'model: "native/machine-local"' ((Get-Text (Join-Path $FDest 'agents/unsubscribe.md')) -split "`n" | Where-Object { $_ -match '^model:' })
    Eq 'luna prompt' 'Use GPT-6 Luna (OpenAI) for local agents? [y/N]' ($fixtureIO.Prompts[$fixtureIO.Prompts.Count - 1])
    $allPrompts = $fixtureIO.Prompts -join "`n"
    if ($allPrompts -notmatch '(?i)gmail|unsubscribe') { Pass } else { Fail 'prompts: a Gmail/unsubscribe mention survived' }

    # ---- append: BOM + mixed EOLs + no final LF, then idempotent ----
    $agentsPath = Join-Path $FDest 'AGENTS.md'
    $orig = $BOM1 + "custom`r`nends"
    Set-Text $agentsPath $orig
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', '', '')
    Eq 'append rc' '0' "$($r.Rc)"
    Has 'append message' 'appended' $fixtureIO.HostOut
    $expected = $BOMChars + "custom`r`nends`n`n" + $plText
    Eq 'append bytes' $expected (Get-Text $agentsPath)
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', '', '')
    Has 'idempotent message' 'already up to date' $fixtureIO.HostOut
    Eq 'idempotent bytes' $expected (Get-Text $agentsPath)

    # ---- refresh an old block; preserve BOM, mixed EOLs, and final bytes ----
    $suffix = "`ntrailing  `r`nlast"
    Set-Text $agentsPath ($BOM1 + "prefix`r`n$BEG`r`nold`r`n$ENDM" + $suffix)
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', '', '')
    Eq 'replace rc' '0' "$($r.Rc)"
    Has 'replace message' 'block replaced' $fixtureIO.HostOut
    $body = ($plText -replace '\r?\n', "`r`n").TrimEnd([char[]]"`r`n")
    Eq 'replace bytes' ($BOMChars + "prefix`r`n" + $body + $suffix) (Get-Text $agentsPath)

    # ---- BOM-in-payload append: stripped once, good on the second invocation ----
    $bomPl = Join-Path $Fix 'bompayload.md'
    [IO.File]::WriteAllBytes($bomPl, [Text.Encoding]::GetEncoding(28591).GetBytes($BOMChars + $plText))
    $w = Join-Path $Fix 'bom'
    [void][IO.Directory]::CreateDirectory($w)
    Set-Text (Join-Path $w 'AGENTS.md') "pre`n"
    Invoke-Merge $bomPl $w
    Eq 'bom rc' '0' "$($script:MRc)"
    Has 'bom append' 'appended' $fixtureIO.HostOut
    $bomAfter = "pre`n`n" + $plText
    Eq 'bom bytes' $bomAfter (Get-Text (Join-Path $w 'AGENTS.md'))
    Invoke-Merge $bomPl $w
    Has 'bom second message' 'already up to date' $fixtureIO.HostOut
    Eq 'bom second bytes' $bomAfter (Get-Text (Join-Path $w 'AGENTS.md'))

    # ---- merge refusals: malformed marker line and directory target ----
    $w = Join-Path $Fix 'refuse'
    [void][IO.Directory]::CreateDirectory($w)
    $malformed = "top`n$BEG`nold`n$ENDM`n<!-- opencode-hybrid:scratch:custom -->`nbot`n"
    Set-Text (Join-Path $w 'AGENTS.md') $malformed
    Invoke-Merge $plPath $w
    Eq 'malformed rc' '1' "$($script:MRc)"
    Has 'malformed message' 'malformed reserved marker line' $script:MErr
    Eq 'malformed bytes' $malformed (Get-Text (Join-Path $w 'AGENTS.md'))
    $extras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'AGENTS.md' })
    if ($extras.Count -eq 0) { Pass } else { Fail "malformed: unexpected files: $($extras.Name -join ', ')" }
    $malformedNul = "$BEG" + [char]0 + "`nold`n$ENDM`n"
    Set-Text (Join-Path $w 'AGENTS.md') $malformedNul
    Invoke-Merge $plPath $w
    Has 'NUL in marker refused' 'malformed reserved marker line' $script:MErr
    Eq 'NUL marker unchanged' $malformedNul (Get-Text (Join-Path $w 'AGENTS.md'))

    $w = Join-Path $Fix 'refusedir'
    [void][IO.Directory]::CreateDirectory((Join-Path $w 'AGENTS.md'))
    Invoke-Merge $plPath $w
    Eq 'dir rc' '1' "$($script:MRc)"
    Has 'dir message' 'target is not a regular file' $script:MErr

    # ---- installer refusals: malformed AGENTS.md before any copy ----
    $w = Join-Path $Fix 'irefuse'
    [void][IO.Directory]::CreateDirectory($w)
    Set-Text (Join-Path $w 'AGENTS.md') $malformed
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
    Eq 'irefuse rc' '1' "$($r.Rc)"
    Has 'irefuse message' 'malformed reserved marker line' $r.Err
    if (-not (Test-Path -LiteralPath (Join-Path $w 'commands'))) { Pass } else { Fail 'irefuse: copies ran despite refusal' }
    $irefuseExtras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'AGENTS.md' })
    if ($irefuseExtras.Count -eq 0) { Pass } else { Fail "irefuse: staged config remains: $($irefuseExtras.Name -join ', ')" }

    # ---- customized config + malformed AGENTS.md: the staged merge stays
    # unpublished, the original config stays, and no temp remains ----
    $staged = Join-Path $Fix 'dest-staged-agents-refusal'
    [void][IO.Directory]::CreateDirectory($staged)
    $stagedConfig = Join-Path $staged 'opencode.json'
    Set-Text $stagedConfig $customJson
    Set-Text (Join-Path $staged 'AGENTS.md') $malformed
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($staged)
    Eq 'staged AGENTS refusal rc' '1' "$($r.Rc)"
    Has 'staged AGENTS refusal message' 'malformed reserved marker line' $r.Err
    Eq 'staged config unchanged' $customBytes (Get-Text $stagedConfig)
    Eq 'staged AGENTS untouched' $malformed (Get-Text (Join-Path $staged 'AGENTS.md'))
    if (-not (Test-Path -LiteralPath (Join-Path $staged 'commands'))) { Pass } else { Fail 'staged AGENTS refusal: copies ran' }
    $stagedExtras = @(Get-ChildItem -LiteralPath $staged -Force | Where-Object { $_.Name -notin @('AGENTS.md', 'opencode.json') })
    if ($stagedExtras.Count -eq 0) { Pass } else { Fail "staged AGENTS refusal: temps remain: $($stagedExtras.Name -join ', ')" }

    # ---- invalid existing config: Ruby refuses, config stays, no install tree
    # or protected stage/snapshot is left behind ----
    $bad = Join-Path $Fix 'dest-invalid-config'
    [void][IO.Directory]::CreateDirectory($bad)
    $badPath = Join-Path $bad 'opencode.json'
    Set-Text $badPath "{`n"
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($bad)
    Eq 'invalid config rc' '1' "$($r.Rc)"
    Has 'invalid config message' 'merge-opencode' $r.Err
    Eq 'invalid config bytes' "{`n" (Get-Text $badPath)
    if (-not (Test-Path -LiteralPath (Join-Path $bad 'AGENTS.md'))) { Pass } else { Fail 'invalid config: AGENTS merge ran' }
    if (-not (Test-Path -LiteralPath (Join-Path $bad 'commands'))) { Pass } else { Fail 'invalid config: copies ran' }
    $badExtras = @(Get-ChildItem -LiteralPath $bad -Force | Where-Object { $_.Name -cne 'opencode.json' })
    if ($badExtras.Count -eq 0) { Pass } else { Fail "invalid config: temp files remain: $($badExtras.Name -join ', ')" }

    # ---- ruby guard: a ruby on PATH that answers with an old version fails the
    # install before anything is staged or copied (POSIX only: the fake is an sh
    # script); the real config stays in place and leaves no residue ----
    if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        $fakeBin = Join-Path $Fix 'fakebin'
        [void][IO.Directory]::CreateDirectory($fakeBin)
        $fakeRuby = Join-Path $fakeBin 'ruby'
        [IO.File]::WriteAllBytes($fakeRuby, [Text.Encoding]::ASCII.GetBytes("#!/bin/sh`nprintf '2.5.9'`n"))
        & /bin/chmod 755 $fakeRuby
        if ($LASTEXITCODE -ne 0) { throw "Could not make the fake ruby executable: $fakeRuby" }
        $g = Join-Path $Fix 'dest-fake-ruby'
        [void][IO.Directory]::CreateDirectory($g)
        Set-Text (Join-Path $g 'opencode.json') $customJson
        $savedPath = $env:PATH
        try {
            $env:PATH = $fakeBin + [IO.Path]::PathSeparator + $env:PATH
            $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($g)
        } finally {
            $env:PATH = $savedPath
        }
        Eq 'fake ruby rc' '1' "$($r.Rc)"
        Has 'fake ruby message' 'requires Ruby 2.6' $r.Err
        Eq 'fake ruby config original' $customBytes (Get-Text (Join-Path $g 'opencode.json'))
        $frExtras = @(Get-ChildItem -LiteralPath $g -Force | Where-Object { $_.Name -cne 'opencode.json' })
        if ($frExtras.Count -eq 0) { Pass } else { Fail "fake ruby: residue remains: $($frExtras.Name -join ', ')" }
    }

    # ---- checkout boundary: fixture root/descendant and case alias, both entrypoints ----
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @((Join-Path $script:FRepo 'skills'))
    Eq 'inside install rc' '1' "$($r.Rc)"
    Has 'inside install message' 'outside the checkout' $r.Err
    if (-not (Test-Path -LiteralPath (Join-Path $script:FRepo 'skills/AGENTS.md'))) { Pass } else { Fail 'inside install: merge ran' }
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($script:FRepo)
    Eq 'inside update rc' '1' "$($r.Rc)"
    Has 'inside update message' 'outside the checkout' $r.Err
    $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @((Join-Path $UpAlias 'install-probe'))
    Eq 'alias rc' '1' "$($r.Rc)"
    Has 'alias message' 'outside the checkout' $r.Err
    if (-not $UpExisted) {
        if (-not (Test-Path -LiteralPath (Join-Path $UpAlias 'install-probe'))) { Pass } else { Fail 'alias: a tree was created despite refusal' }
    }

    # ---- linked AGENTS.md target (skipped without symlink rights) ----
    $w = Join-Path $Fix 'link'
    [void][IO.Directory]::CreateDirectory($w)
    Set-Text (Join-Path $w 'real.md') $plText
    if (New-SymLink (Join-Path $w 'AGENTS.md') (Join-Path $w 'real.md')) {
        Invoke-Merge $plPath $w
        Eq 'link rc' '1' "$($script:MRc)"
        Has 'link message' 'target is a symlink' $script:MErr
    }

    # ---- the fixture checkout was never written through ----
    Has 'fixture hybrid pin' 'model: "stale/before"' (Get-Text $hybridSrc)
    Eq 'fixture baseline' $baselineText (Get-Text (Join-Path $script:FRepo 'baseline.json'))

    [Console]::Out.WriteLine("test-install-ps1: $script:Pass passed, $script:Fail failed")
    if ($script:NoLinks) { [Console]::Out.WriteLine('note: the host could not create a symlink; link cases were skipped') }
} finally {
    # Unlink every created symlink first (all live inside $Fix), then remove
    # the fixture and any alias tree a late refusal might have created.
    foreach ($link in $script:Links) { try { [IO.File]::Delete($link) } catch { } }
    try { [IO.Directory]::Delete($Fix, $true) } catch { }
}
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
