# Runs one part of laptop-test.ps1 on a build that is not published: fetched from a folder of its
# own on the machine that builds, tested in a folder of its own here, the results sent back there.
# The agent's builds, the player's game and RecompLauncher's are left as they are.
#   powershell -ExecutionPolicy Bypass -File laptop-try.ps1 [-Server <user@host>] [-Dumps <folder>]
param(
    # Where the agent keeps its key and the server's name.
    [string]$Agent = (Join-Path $env:USERPROFILE 'z3d-agent'),
    [string]$Dumps = '',
    # user@host of the machine that builds; else as the agent kept it.
    [string]$Server = '',
    [string]$Remote = 'z3d-shading/try',
    [string]$Only = 'shading',
    [int]$Port = 22
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding $false
$key = Join-Path $Agent 'key'
if (-not (Test-Path $key)) { throw "no key in $Agent; is the agent's folder another? -Agent <folder>" }
if (-not $Server) {
    $kept = Join-Path $Agent 'server.txt'
    if (-not (Test-Path $kept)) { throw 'which machine builds? -Server <user@host>' }
    $Server = (Get-Content -Raw $kept).Trim()
}
$place = Join-Path $Agent 'try'
New-Item -ItemType Directory -Force $place | Out-Null

function Transfer([string[]]$commands) {
    $batch = Join-Path $place 'batch'
    [IO.File]::WriteAllText($batch, ($commands -join "`n") + "`n", $utf8)
    & sftp -q -P $Port -i $key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o BatchMode=yes -b $batch $server | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "the transfer with $server failed" }
}
function Local([string]$path) { return '"' + $path.Replace('\', '/') + '"' }

if (Get-Process -Name 'zelda3d-revamped' -ErrorAction SilentlyContinue) { throw 'close the game first: it would slow the test' }
if (-not $Dumps) {
    # The folder the running agent was started with.
    $line = Get-CimInstance Win32_Process | Where-Object { "$($_.CommandLine)" -match 'laptop-agent\.ps1' -and "$($_.CommandLine)" -match '-Dumps\s+("([^"]+)"|\S+)' } | Select-Object -First 1
    if ($line -and "$($line.CommandLine)" -match '-Dumps\s+("([^"]+)"|\S+)') { $Dumps = $Matches[1].Trim('"') }
    else { $Dumps = Read-Host 'Folder with your game dumps' }
}
Write-Host "Dumps: $Dumps"

$zip = Join-Path $place 'app.zip'
Write-Host 'Fetching the test build'
Transfer @("get $Remote/app.zip $(Local $zip)", "get $Remote/app.sha256 $(Local "$zip.sha256")", "get $Remote/laptop-test.ps1 $(Local (Join-Path $place 'laptop-test.ps1'))")
if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne (Get-Content -Raw "$zip.sha256").Trim()) { throw 'the build did not come through whole; run this again' }
$unpacked = Join-Path $place 'app'
if (Test-Path $unpacked) { Remove-Item -Recurse -Force $unpacked }
Expand-Archive -Path $zip -DestinationPath $unpacked
$app = (Get-ChildItem -Directory $unpacked | Where-Object { Test-Path (Join-Path $_.FullName 'kit') } | Select-Object -First 1).FullName

Push-Location $place
$said = Join-Path $place 'test.log'
try {
    if ($Dumps.EndsWith('\')) { $Dumps += '.' }
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $place 'laptop-test.ps1') -App $app -Dumps $Dumps -Only $Only | Tee-Object -FilePath $said
} finally { Pop-Location }
$result = Get-ChildItem -File (Join-Path $place 'z3d-test') -Filter 'results-*.zip' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
$send = @("put $(Local $said) $Remote/results/test.log")
if ($result) { $send += "put $(Local $result.FullName) $Remote/results/$($result.Name)" }
Transfer $send
Write-Host 'Done; the results are sent.'
