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

$work = Join-Path $place 'z3d-test'
$said = Join-Path $place 'test.log'
$sent = @{}
# Sends what changed since the last time; false when the line to the server is down for now.
function SendNew {
    $files = @{ 'test.log' = $said; 'test-errors.log' = "$said.errors"; 'core-now.log' = Join-Path $work 'user/Azahar/log/z3d_core.log' }
    $made = Get-ChildItem -Directory $work -Filter 'results-*' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $began } | Sort-Object Name | Select-Object -Last 1
    if ($made) { Get-ChildItem -File $made.FullName | ForEach-Object { $files[$_.Name] = $_.FullName } }
    $commands = @(); $sizes = @{}
    foreach ($name in $files.Keys) {
        if (-not (Test-Path $files[$name])) { continue }
        $size = (Get-Item $files[$name]).Length
        if ($size -eq 0 -or $sent[$name] -eq $size) { continue }
        # The test still holds the file open.
        $copy = Join-Path $outbox $name
        $from = New-Object IO.FileStream $files[$name], 'Open', 'Read', 'ReadWrite'
        $to = [IO.File]::Create($copy)
        try { $from.CopyTo($to) } finally { $to.Dispose(); $from.Dispose() }
        $commands += "put $(Local $copy) $Remote/results/$name"
        $sizes[$name] = (Get-Item $copy).Length
    }
    if (-not $commands.Count) { return $true }
    try { Transfer $commands } catch { return $false }
    foreach ($name in $sizes.Keys) { $sent[$name] = $sizes[$name] }
    return $true
}

$outbox = Join-Path $place 'outbox'
if (Test-Path $outbox) { Remove-Item -Recurse -Force $outbox }
New-Item -ItemType Directory -Force $outbox | Out-Null
$began = Get-Date
if ($Dumps.EndsWith('\')) { $Dumps += '.' }
$words = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $place 'laptop-test.ps1')`" -App `"$app`" -Dumps `"$Dumps`" -Only $Only"
$test = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $words -WorkingDirectory $place -PassThru -NoNewWindow `
    -RedirectStandardOutput $said -RedirectStandardError "$said.errors"
# Held, or its exit status is lost.
$null = $test.Handle
Write-Host 'The test runs; its frame times and pictures are sent as they come. Ctrl+C ends it.'
$shown = 0
function ShowNew {
    $stream = New-Object IO.FileStream $said, 'Open', 'Read', 'ReadWrite'
    try { $lines = @((New-Object IO.StreamReader $stream).ReadToEnd() -split "`r?`n") } finally { $stream.Dispose() }
    # The last may be half written.
    for (; $script:shown -lt $lines.Count - 1; $script:shown++) { Write-Host $lines[$script:shown] }
}
try {
    while (-not $test.WaitForExit(3000)) {
        ShowNew
        $null = SendNew
    }
    ShowNew
} finally {
    if (-not $test.HasExited) {
        # The game goes with it.
        if ($env:OS -eq 'Windows_NT') { & taskkill /PID $test.Id /T /F | Out-Null } else { $test.Kill($true) }
        Start-Sleep -Seconds 1
    }
    $ended = if ($test.HasExited) { $test.ExitCode } else { 'unknown' }
    [IO.File]::WriteAllText((Join-Path $outbox 'done.txt'), "exit $ended`n", $utf8)
    $all = $false
    for ($try = 1; $try -le 5 -and -not $all; $try++) {
        $all = SendNew
        if (-not $all) { Start-Sleep -Seconds 5 }
    }
    if ($all) { Transfer @("put $(Local (Join-Path $outbox 'done.txt')) $Remote/results/done.txt"); Write-Host 'Done; the results are sent.' }
    else { Write-Host "The results could not all be sent; they are in $work" }
}
