# Keeps a Windows PC on the newest test build and sends its logs back as they are written, over
# SFTP to the machine that builds. While this window is open: each new build published there
# (tools/publish-build.sh) is fetched, checked against its SHA-256, and tested by laptop-test.ps1;
# play.cmd in its folder starts the newest build to play, and the app RecompLauncher installed is kept on it. A test's progress and the computer's use are
# shown and sent (usage.csv). R in this window runs the test again and C cancels it, each with a
# reason that goes to the log. Close the window to stop.
#   powershell -ExecutionPolicy Bypass -File laptop-agent.ps1 -Dumps <folder> -Server <user@host>
param(
    [Parameter(Mandatory = $true)][string]$Dumps,
    # user@host of the machine that builds; kept in the agent's folder, so it is given once.
    [string]$Server = '',
    [int]$Port = 22,
    [string]$Remote = 'z3d-live',
    [int]$Every = 5,
    # Where the agent keeps its key, builds and logs.
    [string]$Folder = '',
    # For its own test: the key is already let in, one build is handled, and the test gets these.
    [switch]$KeyReady,
    [switch]$Once,
    [string]$TestArguments = ''
)
$ErrorActionPreference = 'Stop'
$onWindows = $env:OS -eq 'Windows_NT'
$utf8 = New-Object Text.UTF8Encoding $false
$Dumps = (Resolve-Path $Dumps).Path
if (-not $Folder) { $Folder = Join-Path $PSScriptRoot 'z3d-agent' }
New-Item -ItemType Directory -Force $Folder | Out-Null
$Folder = (Resolve-Path $Folder).Path
$serverFile = Join-Path $Folder 'server.txt'
if ($Server) { [IO.File]::WriteAllText($serverFile, $Server, $utf8) }
elseif (Test-Path $serverFile) { $Server = (Get-Content -Raw $serverFile).Trim() }
else { throw 'which machine builds? -Server <user@host>' }
$key = Join-Path $Folder 'key'
$session = "$([Environment]::MachineName)-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
$outbox = Join-Path $Folder "outbox/$session"
New-Item -ItemType Directory -Force $outbox | Out-Null
$ssh = @('-i', $key, '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10')

function Say([string]$line) {
    $text = "$(Get-Date -Format 'HH:mm:ss') $line"
    Write-Host $text
    [IO.File]::AppendAllText((Join-Path $outbox 'agent.log'), "$text`n", $utf8)
}

# Runs a program without its complaints ending the script; its exit status.
function Quiet([scriptblock]$command) {
    $kept = $ErrorActionPreference
    $script:ErrorActionPreference = 'Continue'
    try { $null = & $command 2>&1 } finally { $script:ErrorActionPreference = $kept }
    return $LASTEXITCODE
}

# SFTP commands in one connection; true when each one that may not fail went through.
function Transfer([string[]]$commands) {
    $batch = Join-Path $Folder 'batch'
    [IO.File]::WriteAllText($batch, ($commands -join "`n") + "`n", $utf8)
    return (Quiet { & sftp -q -P $Port @ssh -o BatchMode=yes -b $batch $Server }) -eq 0
}

function Local([string]$path) { return '"' + $path.Replace('\', '/') + '"' }

if (-not (Test-Path $key)) {
    if ($onWindows) { & cmd /c "ssh-keygen -q -t ed25519 -N `"`" -C z3d-agent -f `"$key`"" }
    else { & ssh-keygen -q -t ed25519 -N '' -C z3d-agent -f $key }
}
if (-not $KeyReady -and -not (Transfer @("ls $Remote"))) {
    # File transfer alone: the key opens no shell and forwards nothing.
    $line = "`n" + 'restrict,command="internal-sftp" ' + (Get-Content "$key.pub").Trim() + "`n"
    $coded = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($line))
    Write-Host "Letting this PC's key in: $Server's password is asked once."
    & ssh -p $Port -o StrictHostKeyChecking=accept-new $Server "umask 077; mkdir -p .ssh $Remote; echo $coded | base64 -d >> .ssh/authorized_keys"
    if (-not (Transfer @("ls $Remote"))) { throw "$Server does not take the key" }
}

$up = (Get-Date).AddHours(-1)
$sent = @{}
$parts = @{}
# Sends what is new of each file; one that got shorter was begun again, and goes on as the next part.
function SendLogs([hashtable]$files) {
    $commands = @("-mkdir $Remote/logs", "-mkdir $Remote/logs/$session")
    $sizes = @{}
    $files = $files.Clone()
    $files['agent.log'] = Join-Path $outbox 'agent.log'
    $files['usage.csv'] = Join-Path $outbox 'usage.csv'
    foreach ($name in $files.Keys) {
        if (-not (Test-Path $files[$name])) { continue }
        $copy = Join-Path $outbox $name
        $size = (Get-Item $files[$name]).Length
        if ($sent.ContainsKey($name) -and $size -lt $sent[$name]) { $parts[$name] = 1 + $parts[$name]; $sent[$name] = 0 }
        if ($size -eq 0 -or ($sent.ContainsKey($name) -and $size -eq $sent[$name])) { continue }
        if ($copy -ne $files[$name]) {
            # The app still holds the file open.
            $from = New-Object IO.FileStream $files[$name], 'Open', 'Read', 'ReadWrite'
            $to = [IO.File]::Create($copy)
            try { $from.CopyTo($to) } finally { $to.Dispose(); $from.Dispose() }
            $size = (Get-Item $copy).Length
        }
        $part = if ($parts[$name]) { "$($parts[$name])-" } else { '' }
        $verb = if ($sent[$name]) { 'reput' } else { 'put' }
        $commands += "$verb $(Local $copy) $Remote/logs/$session/$part$name"
        $sizes[$name] = $size
    }
    if ($sizes.Count -and (Transfer $commands)) {
        foreach ($name in $sizes.Keys) { $sent[$name] = $sizes[$name] }
    }
}

function PlayLogs {
    $logs = @{ 'play.log' = Join-Path $Folder 'play.log'; 'launcher-play.log' = Join-Path $Folder 'launcher-play.log' }
    # Where the game keeps its data: on its own, and as RecompLauncher starts it.
    $homes = @()
    if ($env:APPDATA) { $homes += Join-Path $env:APPDATA 'z3d' }
    $installed = LauncherInstall
    if ($installed) { $homes += Join-Path $installed 'recompdata' }
    $newest = [DateTime]::MinValue
    foreach ($data in $homes) {
        $core = Join-Path $data 'Azahar/log/z3d_core.log'
        if ((Test-Path $core) -and (Get-Item $core).LastWriteTime -gt $newest) {
            $newest = (Get-Item $core).LastWriteTime
            $logs['play-core.log'] = $core
        }
        # The pictures of the flickers the player marked, each once it is whole.
        Get-ChildItem -Recurse -File (Join-Path $data 'flicker') -Filter '*.png' -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -gt $up -and $_.LastWriteTime -lt (Get-Date).AddSeconds(-3) } |
            ForEach-Object { $logs["flicker-$($_.Directory.Name)-$($_.Name)"] = $_.FullName }
    }
    return $logs
}

function Playing { return [bool](Get-Process -Name 'zelda3d-revamped' -ErrorAction SilentlyContinue) }

# The build published now, unpacked here, or nothing.
function Fetch {
    $facts = Join-Path $Folder 'current.json'
    if (-not (Transfer @("get $Remote/current.json $(Local $facts)"))) { return $null }
    $build = Get-Content -Raw $facts | ConvertFrom-Json
    if ($build.id -notmatch '^[A-Za-z0-9-]+$') { throw "a build named '$($build.id)'" }
    $place = Join-Path $Folder "builds/$($build.id)"
    if (Test-Path (Join-Path $place 'ready')) { return @{ id = $build.id; place = $place } }
    Say "fetching build $($build.id): $($build.what)"
    if (Test-Path $place) { Remove-Item -Recurse -Force $place }
    New-Item -ItemType Directory -Force $place | Out-Null
    $zip = Join-Path $place 'app.zip'
    $test = Join-Path $place 'laptop-test.ps1'
    if (-not (Transfer @("get $Remote/builds/$($build.id)/app.zip $(Local $zip)", "get $Remote/builds/$($build.id)/laptop-test.ps1 $(Local $test)"))) {
        Say 'the build did not come through; trying again'
        return $null
    }
    foreach ($pair in @($zip, $build.zip_sha256), @($test, $build.test_sha256)) {
        if ((Get-FileHash -Algorithm SHA256 $pair[0]).Hash -ne $pair[1]) {
            Say "$(Split-Path -Leaf $pair[0]) is not what was published; trying again"
            return $null
        }
    }
    Expand-Archive -Path $zip -DestinationPath $place
    Remove-Item $zip
    [IO.File]::WriteAllText((Join-Path $place 'ready'), '', $utf8)
    return @{ id = $build.id; place = $place }
}

# The published texture packs, beside the dumps, where the app finds them too; true when all are there.
$packs = Join-Path $Dumps 'texture-packs'
function FetchPacks {
    $build = Get-Content -Raw (Join-Path $Folder 'current.json') | ConvertFrom-Json
    foreach ($pack in $build.packs) {
        if ($pack.name -notmatch '^[A-Za-z0-9-]+\.zip$') { throw "a pack named '$($pack.name)'" }
        $file = Join-Path $packs $pack.name
        if (Test-Path $file) { continue }
        New-Item -ItemType Directory -Force $packs | Out-Null
        Say "fetching texture pack $($pack.name), $([Math]::Round($pack.size / 1GB, 1)) GB"
        SendLogs @{}
        # Goes on from where a broken-off one ended.
        $verb = if (Test-Path "$file.part") { 'reget' } else { 'get' }
        if (-not (Transfer @("$verb $Remote/packs/$($pack.name) $(Local "$file.part")"))) { Say 'the pack broke off; trying again'; return $false }
        if ((Get-FileHash -Algorithm SHA256 "$file.part").Hash -ne $pack.sha256) {
            Remove-Item "$file.part"
            Say "$($pack.name) is not what was published; trying again"
            return $false
        }
        Move-Item "$file.part" $file
    }
    return $true
}

# A folder between quotes: a drive's root ends in a backslash, which would take the closing one.
function Quoted([string]$path) {
    if ($path.EndsWith('\')) { $path += '.' }
    return '"' + $path + '"'
}

# Goes on as the agent published with the build, when that is another than this one.
function UpdateAgent {
    $build = Get-Content -Raw (Join-Path $Folder 'current.json') | ConvertFrom-Json
    if ($Once -or -not $build.agent_sha256 -or (Get-FileHash -Algorithm SHA256 $PSCommandPath).Hash -eq $build.agent_sha256) { return }
    $new = Join-Path $Folder 'laptop-agent.new'
    if (-not (Transfer @("get $Remote/builds/$($build.id)/laptop-agent.ps1 $(Local $new)"))) { return }
    if ((Get-FileHash -Algorithm SHA256 $new).Hash -ne $build.agent_sha256) { Say 'the new agent is not what was published'; return }
    Say 'going on as the new agent'
    SendLogs @{}
    Copy-Item -Force $new $PSCommandPath
    $root = if ($Dumps.EndsWith('\')) { "$Dumps." } else { $Dumps }
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Dumps $root -Server $Server -Port $Port -Remote $Remote -Every $Every -Folder $Folder
    exit
}

function AppFolder([string]$place) {
    return (Get-ChildItem -Directory $place | Where-Object { Test-Path (Join-Path $_.FullName 'kit') } | Select-Object -First 1).FullName
}

# Where RecompLauncher has the app installed, by its own list of games; nothing when it does not.
function LauncherInstall {
    foreach ($base in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if (-not $base) { continue }
        $list = Join-Path $base 'com.recomplauncher.app/library.json'
        if (-not (Test-Path $list)) { continue }
        try {
            $game = ([IO.File]::ReadAllText($list) | ConvertFrom-Json).installed.'zelda3d-revamped'
            if ($game -and (Test-Path (Join-Path $game.path 'zelda3d-revamped.exe'))) { return $game.path }
        } catch { Tell "RecompLauncher's list of games cannot be read: $_" }
    }
    $usual = "$($env:SystemDrive)/Recomp Library/zelda3d-revamped"
    if ($env:SystemDrive -and (Test-Path "$usual/zelda3d-revamped.exe")) { return $usual }
    return ''
}

# Says a thing once, not at each look.
$lastTold = @{}
function Tell([string]$line) {
    if ($lastTold[$line]) { return }
    $lastTold[$line] = $true
    Say $line
}

# The newest build over the release RecompLauncher installed, whose files are first kept in
# launcher-original/. Only what a build brings is replaced: the player's data is in recompdata/ there.
# Started by it, the game writes its log where this reads it.
function ToLauncher($build) {
    if (Playing) { return }
    $to = LauncherInstall
    if (-not $to) { Tell 'RecompLauncher has no Zelda 3D: Revamped installed that this finds'; return }
    $from = AppFolder $build.place
    $holds = Join-Path $Folder 'launcher.txt'
    $program = Get-Item (Join-Path $from 'zelda3d-revamped.exe')
    $there = Get-Item (Join-Path $to 'zelda3d-revamped.exe')
    # An update of the launcher's puts its own program back.
    if ((Test-Path $holds) -and (Get-Content -Raw $holds).Trim() -eq "$($build.id) $to" -and
        $there.Length -eq $program.Length -and $there.LastWriteTimeUtc -eq $program.LastWriteTimeUtc) { return }
    $told = [IO.File]::ReadAllText((Join-Path $from 'recomplauncher.json'))
    $start = '"start": {'
    if (-not $told.Contains($start)) { throw 'recomplauncher.json has no start to add the log to' }
    $brings = @(Get-ChildItem -Force $from | Where-Object { $_.Name -ne 'recompdata' -and $_.Name -ne 'user' })
    $kept = Join-Path $Folder 'launcher-original'
    if (-not (Test-Path $kept)) {
        if (Test-Path "$kept.part") { Remove-Item -Recurse -Force "$kept.part" }
        New-Item -ItemType Directory -Force "$kept.part" | Out-Null
        foreach ($item in $brings) {
            $old = Join-Path $to $item.Name
            if (Test-Path $old) { Copy-Item $old "$kept.part" -Recurse -Force }
        }
        Move-Item "$kept.part" $kept
    }
    # Until it is whole again it holds no build.
    Remove-Item $holds -ErrorAction SilentlyContinue
    foreach ($item in $brings) {
        $old = Join-Path $to $item.Name
        if (Test-Path $old) { Remove-Item -Recurse -Force $old }
        Copy-Item $item.FullName $to -Recurse -Force
    }
    $log = (Join-Path $Folder 'launcher-play.log').Replace('\', '/')
    [IO.File]::WriteAllText((Join-Path $to 'recomplauncher.json'),
        $told.Replace($start, "$start`n    `"env`": {`"LUCENT_LOG_FILE`": `"$log`"},"), $utf8)
    [IO.File]::WriteAllText($holds, "$($build.id) $to", $utf8)
    Say "RecompLauncher has build $($build.id) now: $to"
}

# --- What the run and the computer are doing -------------------------------------------------

$usageFile = Join-Path $outbox 'usage.csv'
[IO.File]::WriteAllText($usageFile, "time,gpu_percent,vram_mib,vram_total_mib,gpu_c,gpu_w,gpu_mhz,cpu_percent,game_cpu_percent,game_mib,ram_mib,ram_total_mib,doing`n", $utf8)
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
$lastCpu = @{ at = Get-Date; seconds = 0.0 }

# Now's use of the computer as one line to read, and a row in usage.csv.
function Usage([string]$doing) {
    $gpu = @('', '', '', '', '', '')
    if ($smi) {
        try {
            $line = & $smi.Source --query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,clocks.gr --format=csv,noheader,nounits | Select-Object -First 1
            $read = @("$line".Split(',') | ForEach-Object { if ($_ -match '^\s*([\d.]+)\s*$') { $Matches[1] } else { '' } })
            if ($read.Count -eq 6) { $gpu = $read }
        } catch { }
    }
    $seconds = 0.0; $game = 0
    foreach ($process in @(Get-Process -Name 'zelda3d-revamped' -ErrorAction SilentlyContinue)) {
        try { $seconds += $process.TotalProcessorTime.TotalSeconds; $game += [int]($process.WorkingSet64 / 1MB) } catch { }
    }
    $now = Get-Date
    $span = ($now - $lastCpu.at).TotalSeconds * [Environment]::ProcessorCount
    $gameCpu = if ($span -gt 0 -and $seconds -ge $lastCpu.seconds) { [int](100 * ($seconds - $lastCpu.seconds) / $span) } else { 0 }
    $lastCpu.at = $now; $lastCpu.seconds = $seconds
    $cpu = ''; $ram = ''; $ramAll = ''
    if ($onWindows) {
        try {
            $cpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
            $system = Get-CimInstance Win32_OperatingSystem
            $ramAll = [int]($system.TotalVisibleMemorySize / 1KB)
            $ram = $ramAll - [int]($system.FreePhysicalMemory / 1KB)
        } catch { }
    }
    $row = @($now.ToString('HH:mm:ss')) + $gpu + @($cpu, $gameCpu, $game, $ram, $ramAll, ($doing -replace '[,\r\n]', ' '))
    [IO.File]::AppendAllText($usageFile, ($row -join ',') + "`n", $utf8)
    return "GPU $($gpu[0])%  VRAM $($gpu[1])/$($gpu[2]) MiB  $($gpu[3]) C  $($gpu[4]) W | CPU $cpu% (game $gameCpu%) | RAM $ram/$ramAll MiB (game $game)"
}

# What the test last wrote of itself, or nothing.
function TestProgress {
    try {
        $stream = New-Object IO.FileStream (Join-Path $Folder 'z3d-test/progress.json'), 'Open', 'Read', 'ReadWrite'
        try { return (New-Object IO.StreamReader $stream).ReadToEnd() | ConvertFrom-Json } finally { $stream.Dispose() }
    } catch { return $null }
}

$tour = @{ since = $null; done = 0 }
function Show {
    $at = TestProgress
    if (-not $at -or -not $at.total) { Write-Progress -Activity 'Test: starting' -Status (Usage 'starting'); return }
    if ($at.stage -eq 'tour' -and -not $tour.since) { $tour.since = Get-Date; $tour.done = $at.done }
    $what = if ($at.stage -eq 'tour') { "$($at.game) $($at.pass): $($at.place)" } else { "$($at.stage) $($at.game)" }
    $percent = [Math]::Min(100, [int][Math]::Floor(100 * $at.done / $at.total))
    $left = ''
    $made = $at.done - $tour.done
    if ($tour.since -and $made -ge 5) {
        $left = ', about {0} min left' -f [Math]::Ceiling(((Get-Date) - $tour.since).TotalMinutes / $made * ($at.total - $at.done))
    }
    $pace = if ($at.p50) { "last place: middle frame $($at.p50) ms, slowest 1% $($at.p99) ms, $($at.over33) over 33 ms" } else { ' ' }
    Write-Progress -Activity "Test $percent% ($($at.done) of $($at.total) places$left) - $what   [R] restart  [C] cancel" `
        -Status (Usage $what) -PercentComplete $percent -CurrentOperation $pace
    try { $Host.UI.RawUI.WindowTitle = "z3d test $percent%" } catch { }
}

# --- The player's say over the run -----------------------------------------------------------

# 'restart' or 'cancel' when its key was pressed in this window.
function Pressed {
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true).Key
            if ($key -eq 'R') { return 'restart' }
            if ($key -eq 'C') { return 'cancel' }
        }
    } catch { }
    return ''
}

# Why; nothing when the player thought better of it.
function Reason([string]$what) {
    Write-Progress -Activity 'Test' -Completed
    $said = Read-Host "Why $what`? Type a reason and press Enter (Enter alone: leave it as it is)"
    return ("$said" -replace '[\x00-\x1f]', ' ').Trim()
}

# Ends a test and the game it runs, and what a set-up broken off in the middle leaves.
function StopTest([int]$id) {
    if ($onWindows) { $null = Quiet { & taskkill /PID $id /T /F } }
    else { try { (Get-Process -Id $id).Kill($true) } catch { } }
    Start-Sleep -Seconds 2
    $at = TestProgress
    if ($at -and $at.stage -ne 'setup') { return }
    $user = Join-Path $Folder 'z3d-test/user'
    if (Test-Path $user) {
        try { Get-ChildItem -Force $user | Where-Object { $_.Name -ne 'downloads' } | Remove-Item -Recurse -Force }
        catch { Say "the broken-off set-up is not all cleared: $_" }
    }
}

# A test whose agent's window was closed goes on by itself: it makes way for this one's.
function StopLeftOver {
    if (-not $onWindows) { return }
    $old = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and "$($_.CommandLine)".Contains($Folder) -and "$($_.CommandLine)" -match 'laptop-test\.ps1' })
    foreach ($process in $old) { Say 'ending the test an earlier agent left running'; StopTest $process.ProcessId }
}

# Whether another build than this one is published now.
function Newer([string]$id) {
    $facts = Join-Path $Folder 'latest.json'
    if (-not (Transfer @("get $Remote/current.json $(Local $facts)"))) { return $false }
    try { return (Get-Content -Raw $facts | ConvertFrom-Json).id -ne $id } catch { return $false }
}

# Tests a build; $script:asked is 'restart' or 'cancel' when the player ended it so, 'newer' when
# a newer build did.
function RunTest($build) {
    $script:asked = ''
    $tour.since = $null
    $began = Get-Date
    # An earlier test's files of the same names are whole: this one's go beside them, not after them.
    foreach ($name in @($sent.Keys)) {
        if ($name -in 'agent.log', 'usage.csv', 'play.log', 'launcher-play.log', 'play-core.log' -or $name -like 'flicker-*') { continue }
        $parts[$name] = 1 + $parts[$name]
        $sent[$name] = 0
    }
    Remove-Item (Join-Path $Folder 'z3d-test/progress.json') -ErrorAction SilentlyContinue
    $live = Join-Path $build.place 'test.log'
    $shell = (Get-Process -Id $PID).Path
    $with = if (Test-Path $packs) { " -Packs `"$packs`"" } else { '' }
    $words = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $build.place 'laptop-test.ps1')`" -App `"$(AppFolder $build.place)`" -Dumps $(Quoted $Dumps)$with $TestArguments"
    $options = @{ FilePath = $shell; ArgumentList = $words; WorkingDirectory = $Folder; PassThru = $true
        RedirectStandardOutput = $live; RedirectStandardError = "$live.errors" }
    if ($onWindows) { $options.WindowStyle = 'Hidden' }
    $test = Start-Process @options
    # Held, or its exit status is lost.
    $null = $test.Handle
    $files = {
        $found = @{ 'test.log' = $live; 'test-errors.log' = "$live.errors"
            'test-core.log' = Join-Path $Folder 'z3d-test/user/Azahar/log/z3d_core.log' }
        $made = Get-ChildItem -Directory (Join-Path $Folder 'z3d-test') -Filter 'results-*' -ErrorAction SilentlyContinue |
            Where-Object { $_.CreationTime -ge $began } | Select-Object -Last 1
        if ($made) { Get-ChildItem -File $made.FullName | ForEach-Object { $found[$_.Name] = $_.FullName } }
        $found
    }
    $shown = $told = Get-Date
    while (-not $test.WaitForExit(250)) {
        $wish = Pressed
        if ($wish) {
            $why = Reason $wish
            if ($why -and -not $test.HasExited) {
                StopTest $test.Id
                $script:asked = $wish
                Say "PLAYER ${wish}: $why"
                break
            }
        }
        if (((Get-Date) - $shown).TotalSeconds -ge 2) { Show; $shown = Get-Date }
        if (((Get-Date) - $told).TotalSeconds -ge $Every) { 
            SendLogs (& $files)
            if (-not $Once -and (Newer $build.id)) {
                StopTest $test.Id
                $script:asked = 'newer'
                Say 'a newer build is out: this test makes way for it'
                break
            }
            $told = Get-Date
        }
    }
    Write-Progress -Activity 'Test' -Completed
    try { $Host.UI.RawUI.WindowTitle = 'z3d agent' } catch { }
    SendLogs (& $files)
    if ($script:asked) { return }
    Say "build $($build.id) tested: exit $($test.ExitCode)"
}

# Until the next look for a build: the keys, and the computer's use while the game is played.
function Idle {
    $until = (Get-Date).AddSeconds($Every)
    if (Playing) { Write-Progress -Activity 'Playing' -Status (Usage 'playing') } else { Write-Progress -Activity 'Playing' -Completed }
    while ((Get-Date) -lt $until) {
        if ((Pressed) -eq 'restart') {
            $why = Reason 'run the test again'
            if ($why) { Say "PLAYER restart: $why"; $script:again = $true; return }
        }
        Start-Sleep -Milliseconds 250
    }
}

Say "agent up; builds and logs in $Folder"
Write-Host 'Keys in this window: R runs the test again, C cancels it; both ask why, and the reason is sent.'
StopLeftOver
$again = $false
$asked = ''
$tested = Join-Path $Folder 'tested.txt'
$waiting = ''
while ($true) {
    try {
        $build = Fetch
        if ($build) {
            UpdateAgent
            # One that is only to be tested leaves the player's game as it is.
            if ((Get-Content -Raw (Join-Path $Folder 'current.json') | ConvertFrom-Json).test_only) {
                Tell "build $($build.id) is only tested: RecompLauncher keeps the build it has"
            } else {
                ToLauncher $build
                $app = AppFolder $build.place
                [IO.File]::WriteAllText((Join-Path $Folder 'play.cmd'),
                    "@echo off`r`n`"$app\zelda3d-revamped.exe`" 2> `"$Folder\play.log`"`r`n", [Text.Encoding]::Default)
            }
            $done = (Test-Path $tested) -and (@(Get-Content $tested) -contains $build.id)
            if (-not $done -or $again) {
                if (Playing) {
                    if ($waiting -ne $build.id) { Say "build $($build.id) is tested once the game is closed"; $waiting = $build.id }
                } elseif (FetchPacks) {
                    Say "testing build $($build.id)"
                    $again = $false
                    do { RunTest $build } while ($asked -eq 'restart')
                    if ($asked -eq 'cancel') { Write-Host 'Cancelled. R runs it again; a new build is tested by itself.' }
                    Add-Content $tested $build.id
                    if ($Once) { SendLogs @{}; exit 0 }
                }
            }
        }
        SendLogs (PlayLogs)
    } catch {
        Say "error: $_"
        if ($Once) { SendLogs @{}; exit 1 }
    }
    Idle
}
