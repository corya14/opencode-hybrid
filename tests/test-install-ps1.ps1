# tests/test-install-ps1.ps1 — offline tests for install.ps1, update.ps1,
# merge-user-agents.ps1, merge-opencode.rb, merge-opencode.py and
# physical-path.ps1. PowerShell 7+; no network, no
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
# where the host cannot create symlinks. The Windows full-fixture integration
# cases run only on a Windows host (a note says so otherwise); the
# interpreter-selection cases after them run on any host: the installer's
# selection functions are extracted through the parser AST and exercised
# against platform-appropriate fake interpreters.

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
$script:FallbackRan = $false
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

function Get-FunctionText {
    # The exact text of the named function definitions of a script file,
    # found through the parser AST (never by line pattern). Used to exercise
    # the installer's interpreter-selection functions on any host.
    param([string]$Path, [string[]]$Names)
    $tokens = $null; $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errs)
    $out = [Collections.Generic.List[string]]::new()
    foreach ($name in $Names) {
        $found = $ast.FindAll(
            { param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -ceq $name },
            $true)
        if ($found.Count -ne 1) {
            throw "expected exactly one function $name in $Path (found $($found.Count))"
        }
        $out.Add($found[0].Extent.Text)
    }
    return $out -join "`n"
}

# The installer's selection functions, extracted through the parser AST and
# dot-sourced once so every section can exercise them directly on any host
# (the Windows interpreter discovery below reuses Probe-Interpreter with the
# installer's own probe arguments). $isWin gates the platform branches.
$isWin = [Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
$selText = Get-FunctionText (Join-Path $Repo 'install.ps1') `
    @('Install-Die', 'Probe-Interpreter', 'Resolve-MergeInterpreter')
. ([scriptblock]::Create($selText))
# The python probe code is extracted from the installer's own source — the
# selection cases exercise the shipped string, not a duplicate of it. It must
# hold no quote and no percent: Windows PowerShell 5.1's legacy native argv
# passing mangles both.
if ($selText -match "-c',\s*'([^']+)'") { $pyCode = $Matches[1] } else { $pyCode = '' }
if ($pyCode -and $pyCode -notmatch '["%]') { Pass } else { Fail 'python probe code: extractable and free of quote/percent' }
$pyProbeArgs = @('-I', '-c', $pyCode)

# One fake POSIX interpreter for every selection case: its behavior comes
# from the sibling <name>.mode file — line 1 the mode (usable, stub, reject
# or noise) and line 2 the version answer. Only parameter expansions and
# builtins run before the merge copy, so a stripped PATH cannot break the
# fake. A merge invocation (ruby: HELPER BASELINE SNAPSHOT STAGE, python:
# -I HELPER BASELINE SNAPSHOT STAGE) logs itself and copies the snapshot
# onto the stage — a no-op merge — or exits 1 (reject) after logging.
$FakeShBody = @'
#!/bin/sh
me="${0%/*}/${0##*/}"
{ IFS= read -r mode; IFS= read -r version; } < "$me.mode"
if [ "$mode" = "stub" ]; then
  if [ "$2" = "-c" ]; then
    printf 'Python was not found; run without arguments to install from the Microsoft Store.\n' >&2
    exit 9009
  fi
elif [ "$mode" = "noise" ]; then
  if [ "$1" = "-e" ] || [ "$2" = "-c" ]; then
    printf 'not a version\n'
    exit 0
  fi
fi
if [ "$1" = "-e" ] || [ "$2" = "-c" ]; then
  printf '%s\n' "$version"
  exit 0
fi
log="${0%/*}/calls.log"
printf '%s %s\n' "${0##*/}" "$*" >> "$log"
if [ "$mode" = "reject" ]; then
  exit 1
fi
if [ "$1" = "-I" ]; then /bin/cp "$4" "$5"; else /bin/cp "$3" "$4"; fi
'@

function Set-FakeSh {
    # Writes one fake POSIX interpreter and its mode file into $Dir.
    param([string]$Dir, [string]$Name, [string]$ModeText)
    $path = Join-Path $Dir $Name
    [IO.File]::WriteAllText($path, "$FakeShBody`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText("$path.mode", $ModeText, [Text.UTF8Encoding]::new($false))
    & /bin/chmod 755 $path
    if ($LASTEXITCODE -ne 0) { throw "Could not make the fake interpreter executable: $path" }
}

function Set-FakeGarbage {
    # A POSIX Application that cannot be executed: executable, no shebang,
    # non-binary content — the kernel refuses it, so the probe either fails
    # to launch or fails its probe, depending on the host's exec handling.
    param([string]$Dir, [string]$Name)
    $path = Join-Path $Dir $Name
    [IO.File]::WriteAllText($path, "not an interpreter`n", [Text.UTF8Encoding]::new($false))
    & /bin/chmod 755 $path
    if ($LASTEXITCODE -ne 0) { throw "Could not make the fake garbage executable: $path" }
}

function Set-FakeInterp {
    # Writes one fake interpreter into $Dir under its resolved name and returns
    # that path: a POSIX sh script plus its <name>.mode sibling, or a Windows
    # .cmd. The probe answer depends on the name's probe shape — a ruby fake
    # answers -e CODE with $Version; a python fake answers -I -c CODE with
    # $Version. A merge invocation (ruby: HELPER BASELINE SNAPSHOT STAGE,
    # python: -I HELPER BASELINE SNAPSHOT STAGE) logs itself and copies the
    # snapshot onto the stage — a no-op merge — or exits 1 (reject) without
    # writing the stage. Modes:
    #   usable       — the probe answers $Version; the merge is a no-op copy
    #   reject       — the probe answers $Version, but the merge exits 1
    #   stub         — the probe writes to stderr and exits nonzero (a Windows
    #                  Store alias); never usable
    #   noise        — the probe answers with a non-version token on a zero exit
    #   unlaunchable — Windows: a zero-byte .exe the probe cannot launch;
    #                  POSIX: an executable non-binary file the kernel refuses
    param(
        [string]$Dir,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('usable', 'reject', 'stub', 'noise', 'unlaunchable')]
        [string]$Mode = 'usable',
        [string]$Version
    )
    if ($isWin) {
        if ($Mode -ceq 'unlaunchable') {
            $exe = Join-Path $Dir "$Name.exe"
            [IO.File]::WriteAllBytes($exe, [byte[]]@())
            return $exe
        }
        $isRuby = $Name -ceq 'ruby'
        $keyLine = if ($isRuby) { 'if /I "%~1"=="-e" (' } else { 'if /I "%~2"=="-c" (' }
        $copyLine = if ($isRuby) { 'copy /y "%~3" "%~4" >nul' } else { 'copy /y "%~4" "%~5" >nul' }
        if ($Mode -ceq 'stub') {
            $probeLines = @(
                '  1>&2 echo Python was not found; run without arguments to install from the Microsoft Store.'
                '  exit /b 9009'
            )
        } else {
            $answer = if ($Mode -ceq 'noise') { 'not a version' } else { $Version }
            $probeLines = @("  echo $answer", '  exit /b 0')
        }
        $logLine = '>>"%~dp0calls.log" echo {0} %*' -f $Name
        $tailLines = if ($Mode -ceq 'reject') {
            @($logLine, 'exit /b 1')
        } else {
            @($logLine, $copyLine, 'exit /b 0')
        }
        $body = (@('@echo off', $keyLine) + $probeLines + @(')') + $tailLines + @('')) -join "`r`n"
        $exe = Join-Path $Dir "$Name.cmd"
        [IO.File]::WriteAllText($exe, $body, [Text.Encoding]::ASCII)
        return $exe
    }
    $path = Join-Path $Dir $Name
    if ($Mode -ceq 'unlaunchable') {
        $null = Set-FakeGarbage $Dir $Name
    } else {
        $null = Set-FakeSh $Dir $Name "$Mode`n$Version"
    }
    return $path
}

# Disposable checkout fixture: only these known shipped names are copied from
# the real checkout (no enumeration — ignored files and caches stay behind).
$shipped = [Collections.Generic.List[string]]::new()
foreach ($n in 'install.ps1', 'update.ps1', 'merge-user-agents.ps1', 'physical-path.ps1', 'merge-opencode.rb', 'merge-opencode.py', 'baseline.json', 'user/AGENTS.md') { $shipped.Add($n) }
foreach ($a in 'hybrid', 'qybrid', 'expert', 'local-mac', 'local-lin', 'local-win', 'scout', 'worker', 'verifier', 'coordinator') { $shipped.Add("agents/$a.md") }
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
    Eq 'coordinator copied' (Get-Text (Join-Path $script:FRepo 'agents/coordinator.md')) (Get-Text (Join-Path $FDest 'agents/coordinator.md'))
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
    Has 'coordinator pin' 'model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high"' (Get-Text (Join-Path $FDest 'agents/coordinator.md'))
    Eq 'baseline still' $baselineText (Get-Text (Join-Path $FDest 'opencode.json'))

    # ---- Luna update: every shipped local agent re-pins — qybrid, local and
    # scout plain, worker/verifier/coordinator with #high; hybrid keeps the primary and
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
    Has 'luna coordinator pin' 'model: "openai/gpt-6-luna#high"' (Get-Text (Join-Path $FDest 'agents/coordinator.md'))
    Eq 'luna gmail untouched' 'model: "native/machine-local"' ((Get-Text (Join-Path $FDest 'agents/gmail.md')) -split "`n" | Where-Object { $_ -match '^model:' })
    Eq 'luna unsubscribe untouched' 'model: "native/machine-local"' ((Get-Text (Join-Path $FDest 'agents/unsubscribe.md')) -split "`n" | Where-Object { $_ -match '^model:' })
    Eq 'luna prompt' 'Use GPT-6 Luna (OpenAI) for local agents? [y/N]' ($fixtureIO.Prompts[$fixtureIO.Prompts.Count - 1])
    $allPrompts = $fixtureIO.Prompts -join "`n"
    if ($allPrompts -notmatch '(?i)gmail|unsubscribe') { Pass } else { Fail 'prompts: a Gmail/unsubscribe mention survived' }
    $r = Invoke-Installer (Join-Path $script:FRepo 'update.ps1') @($FDest, '', '', 'n', 'test/local#low')
    Eq 'custom variant update rc' '0' "$($r.Rc)"
    Has 'coordinator variant' 'model: "test/local#low"' (Get-Text (Join-Path $FDest 'agents/coordinator.md'))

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
    if (-not $isWin) {
        $fakeBin = Join-Path $Fix 'fakebin'
        [void][IO.Directory]::CreateDirectory($fakeBin)
        $null = Set-FakeInterp $fakeBin 'ruby' 'usable' '2.5.9'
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

    # ---- Windows full-fixture integration: a customized config is merged
    # through a real Python 3.10+ — discovered on the host's real PATH (every
    # Application match of python, then python3, probed in order; a Store
    # alias may shadow the real executable) — and shimmed behind a python.cmd
    # on a controlled PATH that hides the host's other interpreters. The real
    # cases exercise the whole Windows merge path end-to-end (first install,
    # custom preservation with an ACL carry, malformed refusal); where
    # discovery finds no real Python 3.10+, a note says so and the offline
    # .cmd fakes below carry the selection and invocation contract the fakes
    # alone can pin down (nothing usable fails closed; a refused merge is
    # never retried). ----
    if ($isWin) {
        $script:FallbackRan = $true
        $savedPath = $env:PATH
        try {
            # Discovery: the first usable Python 3.10+ across every Application
            # match of python, then python3, on the host's real PATH.
            $realPy = $null
            foreach ($name in 'python', 'python3') {
                foreach ($cmd in @(Get-Command -Name $name -CommandType Application -All -ErrorAction SilentlyContinue)) {
                    $probe = Probe-Interpreter -Exe $cmd.Source -ProbeArgs $pyProbeArgs
                    if (-not $probe.Ok) { continue }
                    $vp = $probe.Version.Split('.')
                    $maj = 0; $min = 0
                    [void][int]::TryParse($vp[0], [ref]$maj)
                    [void][int]::TryParse($vp[1], [ref]$min)
                    if ($maj -gt 3 -or ($maj -eq 3 -and $min -ge 10)) { $realPy = $cmd.Source; break }
                }
                if ($realPy) { break }
            }
            if ($realPy) {
                # One controlled directory holding a shim that forwards to the
                # real executable: the installer resolves and launches through
                # the shim, and no other interpreter can leak in.
                $shim = Join-Path $Fix 'winwin-shim'
                [void][IO.Directory]::CreateDirectory($shim)
                [IO.File]::WriteAllText((Join-Path $shim 'python.cmd'),
                    "@echo off`r`n`"$realPy`" %*`r`n", [Text.Encoding]::ASCII)

                # --- first install: the exact baseline is staged and published
                # with an empty PATH directory — no usable interpreter anywhere,
                # which a fresh target and an identical config never need to
                # resolve — and a second install is a byte-identical no-op with
                # mtime intact ---
                $w = Join-Path $Fix 'winwin-fresh'
                [void][IO.Directory]::CreateDirectory($w)
                $emptyBin = Join-Path $Fix 'winwin-empty-bin'
                [void][IO.Directory]::CreateDirectory($emptyBin)
                $env:PATH = $emptyBin
                $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
                Eq 'winwin fresh rc' '0' "$($r.Rc)"
                Has 'winwin fresh installed' 'Installed in' $fixtureIO.HostOut
                Has 'winwin fresh baseline verb' 'copied from baseline' $fixtureIO.HostOut
                $wConfig = Join-Path $w 'opencode.json'
                Eq 'winwin fresh baseline bytes' $baselineText (Get-Text $wConfig)
                $wMtime = (Get-Item -LiteralPath $wConfig).LastWriteTimeUtc.ToString('O')
                $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
                Eq 'winwin fresh no-op rc' '0' "$($r.Rc)"
                Has 'winwin fresh no-op message' 'already up to date' $fixtureIO.HostOut
                Eq 'winwin fresh no-op bytes' $baselineText (Get-Text $wConfig)
                Eq 'winwin fresh no-op mtime' $wMtime (Get-Item -LiteralPath $wConfig).LastWriteTimeUtc.ToString('O')

                # --- custom preservation: the real helper merges the customized
                # config (baseline defaults overwritten, native MCP block
                # preserved), the target's ACL is carried onto the stage and
                # back through the publication, no residue remains, and a second
                # install is a byte-identical no-op with mtime intact ---
                $w = Join-Path $Fix 'winwin-merge'
                [void][IO.Directory]::CreateDirectory($w)
                $wConfig = Join-Path $w 'opencode.json'
                Set-Text $wConfig $customJson
                # A planted, non-inherited ACE: the publication must carry the
                # target's security settings, not merely the destination's.
                $acl = Get-Acl -LiteralPath $wConfig
                $sid = [Security.Principal.SecurityIdentifier]::new(
                    [Security.Principal.WellKnownSidType]::AuthenticatedUsers, $null)
                $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                    $sid,
                    [Security.AccessControl.FileSystemRights]::ReadAndExecute,
                    [Security.AccessControl.InheritanceFlags]::None,
                    [Security.AccessControl.PropagationFlags]::None,
                    [Security.AccessControl.AccessControlType]::Allow))
                Set-Acl -LiteralPath $wConfig -AclObject $acl
                $aclBefore = (Get-Acl -LiteralPath $wConfig).Sddl
                $env:PATH = $shim
                $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
                Eq 'winwin merge rc' '0' "$($r.Rc)"
                Has 'winwin merge verb' ': merged' $fixtureIO.HostOut
                $mergedText = Get-Text $wConfig
                $mergedJson = [IO.File]::ReadAllText($wConfig) | ConvertFrom-Json -ErrorAction Stop
                Eq 'winwin merge default overwritten' 'hybrid' $mergedJson.default_agent
                Eq 'winwin merge MCP preserved' 'synthetic-mcp.py' $mergedJson.mcp.servers.synthetic.command[0]
                if ($mergedText -cne $customJson) { Pass } else { Fail 'winwin merge: the helper did not re-emit the config' }
                Eq 'winwin merge ACL preserved' $aclBefore (Get-Acl -LiteralPath $wConfig).Sddl
                $wExtras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'AGENTS.md' -and $_.Name -cne 'opencode.json' -and $_.Name -cne 'agents' -and $_.Name -cne 'commands' -and $_.Name -cne 'skills' })
                if ($wExtras.Count -eq 0) { Pass } else { Fail "winwin merge: stage/snapshot residue: $($wExtras.Name -join ', ')" }
                $wMtime = (Get-Item -LiteralPath $wConfig).LastWriteTimeUtc.ToString('O')
                $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
                Eq 'winwin merge no-op rc' '0' "$($r.Rc)"
                Has 'winwin merge no-op message' 'already up to date' $fixtureIO.HostOut
                Eq 'winwin merge no-op bytes' $mergedText (Get-Text $wConfig)
                Eq 'winwin merge no-op mtime' $wMtime (Get-Item -LiteralPath $wConfig).LastWriteTimeUtc.ToString('O')

                # --- a malformed config: the real helper refuses (exit 1), the
                # config stays in place, no AGENTS merge or copy ran and no
                # stage/snapshot residue remains ---
                $w = Join-Path $Fix 'winwin-malformed'
                [void][IO.Directory]::CreateDirectory($w)
                $wConfig = Join-Path $w 'opencode.json'
                Set-Text $wConfig "{`n"
                $env:PATH = $shim
                $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
                Eq 'winwin malformed rc' '1' "$($r.Rc)"
                Has 'winwin malformed message' 'merge-opencode failed (exit 1)' $r.Err
                Has 'winwin malformed helper' 'merge-opencode.py' $r.Err
                Eq 'winwin malformed bytes' "{`n" (Get-Text $wConfig)
                if (-not (Test-Path -LiteralPath (Join-Path $w 'AGENTS.md'))) { Pass } else { Fail 'winwin malformed: AGENTS merge ran' }
                if (-not (Test-Path -LiteralPath (Join-Path $w 'commands'))) { Pass } else { Fail 'winwin malformed: copies ran' }
                $wExtras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'opencode.json' })
                if ($wExtras.Count -eq 0) { Pass } else { Fail "winwin malformed: residue remains: $($wExtras.Name -join ', ')" }
            } else {
                [Console]::Out.WriteLine('note: no real Python 3.10+ was found on PATH; the Windows real-Python cases were skipped (fakes only)')
            }

            # --- nothing usable: an old Ruby and a Store-style stub python are
            # the only candidates (python3 is absent), so the install fails
            # closed with its own diagnostic before anything is staged; the
            # config stays in place, no AGENTS merge or copy ran and no residue
            # remains ---
            $bin = Join-Path $Fix 'winwin-bin-none'
            [void][IO.Directory]::CreateDirectory($bin)
            $null = Set-FakeInterp $bin 'ruby' 'usable' '2.5.9'
            $null = Set-FakeInterp $bin 'python' 'stub'
            $w = Join-Path $Fix 'winwin-none'
            [void][IO.Directory]::CreateDirectory($w)
            $wConfig = Join-Path $w 'opencode.json'
            Set-Text $wConfig $customJson
            $env:PATH = $bin
            $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
            Eq 'winwin none rc' '1' "$($r.Rc)"
            Has 'winwin none diagnostic' 'no usable interpreter' $r.Err
            Has 'winwin none: ruby too old' 'below 2.6+' $r.Err
            Has 'winwin none: alias probe' 'exit 9009' $r.Err
            Has 'winwin none: python3 absent' 'python3: not found on PATH' $r.Err
            Eq 'winwin none config' $customBytes (Get-Text $wConfig)
            if (-not (Test-Path -LiteralPath (Join-Path $w 'AGENTS.md'))) { Pass } else { Fail 'winwin none: AGENTS merge ran' }
            if (-not (Test-Path -LiteralPath (Join-Path $w 'commands'))) { Pass } else { Fail 'winwin none: copies ran' }
            $wExtras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'opencode.json' })
            if ($wExtras.Count -eq 0) { Pass } else { Fail "winwin none: residue remains: $($wExtras.Name -join ', ')" }

            # --- a refused merge is never retried: the selected python's merge
            # exits 1 even though a usable python3 sits behind it on PATH, the
            # install fails, the config stays in place with no stage or snapshot
            # residue, and exactly one fake was invoked — python, never the
            # python3 fallback ---
            $bin = Join-Path $Fix 'winwin-bin-reject'
            [void][IO.Directory]::CreateDirectory($bin)
            $null = Set-FakeInterp $bin 'python' 'reject' '3.11'
            $null = Set-FakeInterp $bin 'python3' 'usable' '3.12'
            $w = Join-Path $Fix 'winwin-reject'
            [void][IO.Directory]::CreateDirectory($w)
            $wConfig = Join-Path $w 'opencode.json'
            Set-Text $wConfig $customJson
            $env:PATH = $bin
            $r = Invoke-Installer (Join-Path $script:FRepo 'install.ps1') @($w)
            Eq 'winwin reject rc' '1' "$($r.Rc)"
            Has 'winwin reject message' 'merge-opencode failed (exit 1)' $r.Err
            Has 'winwin reject helper' 'merge-opencode.py' $r.Err
            Eq 'winwin reject config' $customBytes (Get-Text $wConfig)
            if (-not (Test-Path -LiteralPath (Join-Path $w 'AGENTS.md'))) { Pass } else { Fail 'winwin reject: AGENTS merge ran' }
            $wExtras = @(Get-ChildItem -LiteralPath $w -Force | Where-Object { $_.Name -cne 'opencode.json' })
            if ($wExtras.Count -eq 0) { Pass } else { Fail "winwin reject: stage/snapshot residue: $($wExtras.Name -join ', ')" }
            $logLines = @((Get-Text (Join-Path $bin 'calls.log')) -split "`r?`n" | Where-Object { $_ })
            Eq 'winwin reject: one merge attempt' '1' "$($logLines.Count)"
            Has 'winwin reject: python ran' 'python -I' ($logLines -join "`n")
            Has 'winwin reject: helper' 'merge-opencode.py' ($logLines -join "`n")
            if (($logLines -join "`n") -cmatch '(?m)^python3 ') { Fail 'winwin reject: the python3 fallback also ran' } else { Pass }
        } finally {
            $env:PATH = $savedPath
        }
    }

    # ---- interpreter selection on any host: the installer's Probe-Interpreter
    # and Resolve-MergeInterpreter (dot-sourced above) are exercised against
    # platform-appropriate fake interpreters — the probe's own answers,
    # precedence, multi-match PATH order, old/stubbed/noise/unlaunchable skips
    # and the refusal diagnostic. The Windows-only integration above stays
    # Windows-only; the fakes never run a helper, so neither merge helper is
    # needed. ----
    # The Store-alias stub fakes exit 9009; a POSIX shell masks the exit
    # status to the low byte (9009 -band 0xFF = 49), so the probe reports
    # the masked code on a non-Windows host.
    $stubExit = if ($isWin) { 9009 } else { 9009 -band 0xFF }

    # --- the probe's own answers, as data ---
    $probeCases = @(
        @{ Name = 'pyu'; Mode = 'usable'; Version = '3.11'; Ok = $true; Answer = '3.11' },
        @{ Name = 'pyo'; Mode = 'usable'; Version = '2.5.9'; Ok = $true; Answer = '2.5' },
        @{ Name = 'pys'; Mode = 'stub'; Ok = $false; Answer = "the version probe failed (exit $stubExit)" },
        @{ Name = 'pyn'; Mode = 'noise'; Ok = $false; Answer = 'an unexpected version probe' },
        @{ Name = 'pyl'; Mode = 'unlaunchable'; Ok = $false; AnswerAny = $true }
    )
    $bin = Join-Path $Fix 'sel-probe'
    [void][IO.Directory]::CreateDirectory($bin)
    foreach ($case in $probeCases) {
        $exe = Set-FakeInterp $bin $case.Name $case.Mode $case.Version
        $probe = Probe-Interpreter -Exe $exe -ProbeArgs $pyProbeArgs
        $desc = "sel probe $($case.Name)"
        if ($probe.Ok -ne $case.Ok) {
            Fail "${desc}: ok [$($probe.Ok)] expected [$($case.Ok)] ($($probe.Reason))"
        } elseif ($case.ContainsKey('AnswerAny')) {
            if ($probe.Reason) { Pass } else { Fail "${desc}: not ok but no reason" }
        } elseif ($probe.Ok) {
            Eq "${desc} version" $case.Answer $probe.Version
        } else {
            Eq "${desc} reason" $case.Answer $probe.Reason
        }
    }

    $savedPath = $env:PATH
    try {

        # --- selection, as data: each case's bins are planted on a controlled
        # PATH (in order) and the resolver's answer is compared. Winner = the
        # name whose fake must be resolved, From = which bin directory it lives
        # in. A case without a Winner must fail with its diagnostics. ---
        $selCases = @(
            @{
                Desc = 'a usable Ruby alone wins, with its own helper'
                Bins = @( [pscustomobject]@{ Dir = 'sel-ruby'; Fakes = @( @{ Name = 'ruby'; Mode = 'usable'; Version = '3.2.2' } ) } )
                Winner = 'ruby'; Kind = 'ruby'; Helper = 'merge-opencode.rb'
            },
            @{
                Desc = 'python beats python3; an absent ruby is not an error'
                Bins = @( [pscustomobject]@{ Dir = 'sel-pyover3'; Fakes = @(
                    @{ Name = 'python'; Mode = 'usable'; Version = '3.11' },
                    @{ Name = 'python3'; Mode = 'usable'; Version = '3.12' } ) } )
                Winner = 'python'; Kind = 'python'; Helper = 'merge-opencode.py'
            },
            @{
                Desc = 'an old Ruby and a stubbed python are skipped for the usable python3'
                Bins = @( [pscustomobject]@{ Dir = 'sel-skip'; Fakes = @(
                    @{ Name = 'ruby'; Mode = 'usable'; Version = '2.5.9' },
                    @{ Name = 'python'; Mode = 'stub' },
                    @{ Name = 'python3'; Mode = 'usable'; Version = '3.11' } ) } )
                Winner = 'python3'; Kind = 'python'; Helper = 'merge-opencode.py'
            },
            @{
                Desc = 'a Store-style stub python in the first PATH directory does not hide the usable python in the second: every Application match of a name is probed in PATH order before the next name is tried'
                Bins = @(
                    [pscustomobject]@{ Dir = 'sel-multidir-stub'; Fakes = @( @{ Name = 'python'; Mode = 'stub' } ) },
                    [pscustomobject]@{ Dir = 'sel-multidir-real'; Fakes = @( @{ Name = 'python'; Mode = 'usable'; Version = '3.11' } ) }
                )
                Winner = 'python'; Kind = 'python'; Helper = 'merge-opencode.py'; From = 1
            },
            @{
                Desc = 'nothing usable — the refusal diagnostic names every candidate and its reason'
                Bins = @( [pscustomobject]@{ Dir = 'sel-none'; Fakes = @(
                    @{ Name = 'ruby'; Mode = 'usable'; Version = '2.5.9' },
                    @{ Name = 'python'; Mode = 'stub' },
                    @{ Name = 'python3'; Mode = 'usable'; Version = '3.9' } ) } )
                Fails = @(
                    'no usable interpreter',
                    'version 2.5 is below 2.6+',
                    "exit $stubExit",
                    'version 3.9 is below 3.10+'
                )
            },
            @{
                Desc = 'absent names are reported as not found'
                Bins = @( [pscustomobject]@{ Dir = 'sel-absent'; Fakes = @( @{ Name = 'python3'; Mode = 'stub' } ) } )
                Fails = @(
                    'no usable interpreter',
                    'ruby: not found on PATH',
                    'python: not found on PATH'
                )
            }
        )
        foreach ($case in $selCases) {
            $dirs = @()
            foreach ($b in $case.Bins) {
                $bin = Join-Path $Fix $b.Dir
                [void][IO.Directory]::CreateDirectory($bin)
                foreach ($f in $b.Fakes) { $null = Set-FakeInterp $bin $f.Name $f.Mode $f.Version }
                $dirs += $bin
            }
            $env:PATH = $dirs -join [IO.Path]::PathSeparator
            $desc = "sel $($case.Desc)"
            if ($case.ContainsKey('Winner') -and $case.Winner) {
                $sel = Resolve-MergeInterpreter
                Eq "$desc kind" $case.Kind $sel.Kind
                Eq "$desc helper" $case.Helper $sel.Helper
                $leaf = if ($isWin) { "$($case.Winner).cmd" } else { $case.Winner }
                $from = if ($case.ContainsKey('From')) { $case.From } else { 0 }
                Eq "$desc path" (Join-Path $dirs[$from] $leaf) $sel.Path
            } else {
                $thrown = ''
                try { $null = Resolve-MergeInterpreter } catch { $thrown = "$($_.Exception.Message)" }
                foreach ($needle in $case.Fails) { Has "$desc diagnostic" $needle $thrown }
            }
        }
    } finally {
        $env:PATH = $savedPath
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
    if (-not $script:FallbackRan) { [Console]::Out.WriteLine('note: the Windows full-fixture integration cases were skipped (non-Windows host)') }
} finally {
    # Unlink every created symlink first (all live inside $Fix), then remove
    # the fixture and any alias tree a late refusal might have created.
    foreach ($link in $script:Links) { try { [IO.File]::Delete($link) } catch { } }
    try { [IO.Directory]::Delete($Fix, $true) } catch { }
}
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
