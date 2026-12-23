# tests/test-install-ps1.ps1 — offline tests for install.ps1, update.ps1,
# merge-user-agents.ps1 and physical-path.ps1. PowerShell 7+; no network, no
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

$script:Pass = 0; $script:Fail = 0; $script:NoLinks = $false
$script:Links = [Collections.Generic.List[string]]::new()
$script:MRc = 0; $script:MErr = ''
$fixtureIO = @{ HostOut = ''; Answers = [Collections.Generic.Queue[string]]::new() }

# Host-command shadows: the scripts under test resolve these via the caller.
function Read-Host { param([Parameter(Position = 0)][string]$Prompt) return $fixtureIO.Answers.Dequeue() }
function Write-Host { param([Parameter(ValueFromRemainingArguments)][object[]]$Rest) $fixtureIO.HostOut += ($Rest -join ' ') + "`n" }
function Write-Warning { param([Parameter(Position = 0)][string]$Message) }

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
    foreach ($a in $Answers) { $fixtureIO.Answers.Enqueue($a) }
    $fixtureIO.HostOut = ''
    $rc = 0; $err = ''
    try { $null = & $Script } catch { $rc = 1; $err = "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
    return @{ Rc = $rc; Err = $err }
}

# Disposable checkout fixture: only these known shipped names are copied from
# the real checkout (no enumeration — ignored files and caches stay behind).
$shipped = [Collections.Generic.List[string]]::new()
foreach ($n in 'install.ps1', 'update.ps1', 'merge-user-agents.ps1', 'physical-path.ps1', 'baseline.json', 'user/AGENTS.md') { $shipped.Add($n) }
foreach ($a in 'hybrid', 'qybrid', 'expert', 'local-mac', 'local-lin', 'local-win', 'scout', 'worker', 'verifier', 'gmail', 'unsubscribe') { $shipped.Add("agents/$a.md") }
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

    # ---- update: default answers re-pin, current block left alone ----
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', '', '')
    Eq 'update rc' '0' "$($r.Rc)"
    Has 'update up to date' 'already up to date' $fixtureIO.HostOut
    Has 'update message' 'Updated hybrid.md' $fixtureIO.HostOut
    Has 'hybrid pin' 'model: "openai/gpt-6.2-sol#medium"' (Get-Text (Join-Path $FDest 'agents/hybrid.md'))
    Has 'expert pin' 'model: "openai/gpt-6.3-astra#medium"' (Get-Text (Join-Path $FDest 'agents/expert.md'))
    Has 'worker pin' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' (Get-Text (Join-Path $FDest 'agents/worker.md'))
    Eq 'baseline still' $baselineText (Get-Text (Join-Path $FDest 'opencode.json'))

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
