$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot 'hybrid.py'
if ($env:PYTHON) { & $env:PYTHON $scriptPath @args }
elseif (Get-Command py -ErrorAction SilentlyContinue) { & py -3 $scriptPath @args }
else { & python $scriptPath @args }
exit $LASTEXITCODE
