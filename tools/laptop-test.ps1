# Times shader stutter on a player's Windows PC with nobody at the controls: both games are set up
# in a folder of the test's own, entered on a copy of the player's saves, and taken through every
# place asked for of the Debug menu's Warp, in a window that takes no keys (closing it ends the pass),
# or hidden and silent with -Hidden. The player's own data is only read.
#   powershell -ExecutionPolicy Bypass -File laptop-test.ps1 -App <package folder> -Dumps <folder>
param(
    [Parameter(Mandatory = $true)][string]$App,
    [Parameter(Mandatory = $true)][string]$Dumps,
    # The player's data folder; its saves are copied.
    [string]$Data = '',
    # user@host:folder that the results are sent to with scp.
    [string]$SendTo = '',
    # A folder with the sets' texture packs, as downloaded: a pass is then played with them.
    [string]$Packs = '',
    [string[]]$Games = @('oot3d', 'mm3d'),
    # Places a game, spread over the list; 0 for all.
    [int]$Places = 8,
    [int]$Frames = 360,
    [int]$Resolution = 5,
    # 'shading' for the scenes' shading alone: pictures with it off and on at each place, and its cost.
    [string]$Only = '',
    [switch]$Hidden,
    # A computer drawn on by its processor: whether the right card is used and how fast are not judged.
    [switch]$Software
)
$ErrorActionPreference = 'Stop'
$titles = @{ oot3d = '0004000000033500'; mm3d = '0004000000125500' }
# A frame on time: shown, each waits for its turn, give or take the screen's own.
$onTime = if ($Hidden) { 16.7 } else { 20 }
$button = @{ a = 1; b = 2; start = 0x400; none = 0 }
$culture = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding $false
# Windows PowerShell writes a byte order mark into a program's input unless told otherwise.
try { [Console]::InputEncoding = $utf8 } catch { }

# An agent from before 2026-12-28 12:45 gives a drive's root as "E:\", whose backslash takes the
# closing quote and what follows into the one argument.
if ($Dumps -match '^([^"]*)"\s*(?:-Packs\s+(.*?))?\s*$') {
    $Dumps = $Matches[1]
    if ($Matches[2]) { $Packs = $Matches[2].Trim('"') }
}
# A folder between quotes: a drive's root ends in a backslash, which would take the closing one.
function Quoted([string]$path) {
    if ($path.EndsWith('\')) { $path += '.' }
    return '"' + $path + '"'
}

$App = (Resolve-Path $App).Path
$Dumps = (Resolve-Path $Dumps).Path
$exe = @('zelda3d-revamped.exe', 'zelda3d-revamped') | ForEach-Object { Join-Path $App $_ } |
    Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
if (-not $exe) { throw "no zelda3d-revamped.exe in $App" }
if (-not $Data) {
    $beside = Join-Path $App 'user'
    if (Test-Path $beside) { $Data = $beside }
    elseif ($env:APPDATA) { $Data = Join-Path $env:APPDATA 'z3d' }
}
$work = Join-Path (Get-Location).Path 'z3d-test'
$user = Join-Path $work 'user'
$out = Join-Path $work ('results-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Force $user, $out | Out-Null
$checks = New-Object Collections.ArrayList

function Check([string]$name, [bool]$passed, [string]$detail) {
    [void]$checks.Add([pscustomobject]@{ name = $name; passed = $passed; detail = $detail })
    $word = if ($passed) { 'PASS' } else { 'FAIL' }
    Write-Host "$word  $name  $detail"
}

# How far the test is, for the agent to show.
$passes = if ($Only) { 1 } elseif ($Packs) { 4 } else { 3 }
$counts = @{}
# Until a game's own list is read.
foreach ($game in $Games) { $counts[$game] = if ($Places -gt 0) { $Places } else { 55 } }
$progress = [ordered]@{ stage = 'start'; game = ''; pass = ''; place = ''; done = 0; total = 0; p50 = 0; p99 = 0; over33 = 0 }
function Progress([hashtable]$news) {
    foreach ($name in $news.Keys) { $progress[$name] = $news[$name] }
    $progress.total = $passes * ($Games | ForEach-Object { $counts[$_] } | Measure-Object -Sum).Sum
    # Shown only: the test does not stop for it.
    try { [IO.File]::WriteAllText((Join-Path $work 'progress.json'), ($progress | ConvertTo-Json -Compress), $utf8) } catch { }
}
Progress @{}

function StartApp([string]$arguments, [bool]$async, [string]$logFile) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.Arguments = $arguments
    # The app's commands take no path with a space in it: files are named from here.
    $info.WorkingDirectory = $work
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    if ($Hidden) { $info.EnvironmentVariables['Z3D_SILENT'] = '1' } else { $info.EnvironmentVariables['Z3D_SHOWN'] = '1' }
    $info.EnvironmentVariables['Z3D_AS_PLAYED'] = $(if ($async) { '1' } else { '0' })
    $process = [Diagnostics.Process]::Start($info)
    # Written as it comes, unbuffered: the agent sends it on while the app runs.
    $log = New-Object IO.FileStream $logFile, 'Create', 'Write', 'ReadWrite', 1
    return @{ process = $process; log = $log; logFile = $logFile
        copy = $process.StandardError.BaseStream.CopyToAsync($log) }
}

function EndLog($run) {
    [void]$run.copy.Wait(10000)
    $run.log.Dispose()
}

function Send($run, [string]$line) {
    $run.process.StandardInput.WriteLine($line)
    $run.process.StandardInput.Flush()
    $read = $run.process.StandardOutput.ReadLineAsync()
    if (-not $read.Wait(300000)) { throw "no answer to '$line' in 5 minutes" }
    if ($null -eq $read.Result) { throw "the app ended at '$line'" }
    return $read.Result
}

function State($run) { return (Send $run 'debug state') -replace '^ok ', '' }

function Tap($run, [int]$mask) {
    [void](Send $run ('input {0:x}' -f $mask))
    [void](Send $run 'run 6')
    [void](Send $run 'input 0')
    [void](Send $run 'run 24')
}

# Presses until Link can be warped: true when he can.
function Settle($run, [string[]]$presses, [int]$most) {
    for ($i = 0; $i -lt $most; $i++) {
        if ((State $run) -eq 'ready') { return $true }
        Tap $run $button[$presses[$i % $presses.Count]]
    }
    return (State $run) -eq 'ready'
}

function Summary([double[]]$times) {
    $sorted = @($times | Sort-Object)
    $at = { param($part) $sorted[[Math]::Min($sorted.Count - 1, [int][Math]::Floor($part * $sorted.Count))] }
    return [ordered]@{
        frames = $sorted.Count
        p50 = & $at 0.5
        p95 = & $at 0.95
        p99 = & $at 0.99
        longest = $sorted[-1]
        over16 = @($sorted | Where-Object { $_ -gt 16.7 }).Count
        over33 = @($sorted | Where-Object { $_ -gt 33.3 }).Count
        over100 = @($sorted | Where-Object { $_ -gt 100 }).Count
    }
}

# The NVIDIA card's memory in use and in all, in MiB, or nothing.
function CardMemory {
    if ($Software -or -not (Get-Command nvidia-smi -ErrorAction SilentlyContinue)) { return $null }
    $line = & nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader,nounits | Select-Object -First 1
    if ("$line" -notmatch '^\s*(\d+)\s*,\s*(\d+)') { return $null }
    return @{ used = [int]$Matches[1]; total = [int]$Matches[2] }
}

function Tour([string]$game, [string]$pass, [bool]$async, [bool]$cold, [string]$dump, [bool]$textures = $false) {
    $azahar = Join-Path $user 'Azahar'
    $shaders = Join-Path $azahar 'shaders'
    if ($cold -and (Test-Path $shaders)) { Remove-Item -Recurse -Force $shaders }
    $options = "Azahar/load/mods/$($titles[$game])/z3d-options.json"
    $manifest = Get-Content -Raw -Encoding UTF8 (Join-Path $user $options) | ConvertFrom-Json
    $list = @($manifest.debug.areas | ForEach-Object { $_.places })
    if ($Places -gt 0 -and $Places -lt $list.Count) {
        $list = @(0..($Places - 1) | ForEach-Object { $list[[int][Math]::Floor($_ * $list.Count / $Places)] })
    }
    $counts[$game] = $list.Count
    $first = $progress.done
    Progress @{ stage = 'tour'; game = $game; pass = $pass; place = 'starting the game' }
    $assets = Join-Path $App 'assets'
    $run = StartApp ("--rom `"$dump`" --user `"$user`" --options `"$options`" --assets `"$assets`" " +
        "--resolution $Resolution --hidden" + $(if ($textures) { ' --textures' } else { '' })) $async (Join-Path $out "$game-$pass.log")
    $result = [ordered]@{ game = $game; pass = $pass; async = $async; cold = $cold; places = @(); failure = '' }
    $all = New-Object Collections.Generic.List[double]
    $idle = CardMemory
    if ($idle) { $result.memoryBefore = $idle.used; $result.memoryTotal = $idle.total; $result.memoryPeak = $idle.used }
    $boot = [Diagnostics.Stopwatch]::StartNew()
    try {
        $ready = $run.process.StandardOutput.ReadLineAsync()
        if (-not $ready.Wait(300000) -or $ready.Result -ne 'ready') { throw 'the app did not start' }
        $result.bootSeconds = [Math]::Round($boot.Elapsed.TotalSeconds, 1)
        [void](Send $run 'interp on')
        [void](Send $run 'run 600')
        if (-not (Settle $run @('start', 'a', 'a') 240)) {
            [void](Send $run 'run 1')
            [void](Send $run "shot $game-$pass-stuck.png")
            Move-Item (Join-Path $work "$game-$pass-stuck.png") $out -ErrorAction SilentlyContinue
            throw "no file could be entered ($(State $run))"
        }
        $state = "$game.state"
        $kept = Send $run "savestate $state"
        if ($kept -notmatch '^ok') { throw "no state could be saved: $kept" }
        foreach ($place in $list) {
            Progress @{ place = $place.name }
            $entry = [ordered]@{ name = $place.name; reached = $false }
            if (-not (Settle $run @('none', 'start', 'b', 'a') 40)) {
                # Held by a scene that does not end: back to where the tour began.
                [void](Send $run "loadstate $state")
                [void](Send $run 'interp on')
                [void](Settle $run @('none') 20)
            }
            if ((Send $run ('debug warp {0:x}' -f [int]$place.entrance)) -eq 'ok') {
                # He runs, a new way each second, and the camera turns: what comes into view is what stutters.
                [double[]]$times = @()
                $ways = '0 32767', '32767 0', '0 -32767', '-32767 0'
                for ($part = 0; $part * 60 -lt $Frames; $part++) {
                    [void](Send $run "stick $($ways[$part % 4])")
                    [void](Send $run 'cstick 26000 0')
                    $answer = Send $run 'time 60'
                    $times += [double[]]@($answer.Substring(3).Split(' ') | ForEach-Object { [double]::Parse($_, $culture) })
                }
                [void](Send $run 'stick 0 0')
                [void](Send $run 'cstick 0 0')
                $all.AddRange($times)
                $entry.reached = $true
                $entry.times = Summary $times
                $memory = CardMemory
                if ($memory) { $entry.memory = $memory.used; $result.memoryPeak = [Math]::Max($result.memoryPeak, $memory.used) }
            }
            $result.places += , $entry
            $news = @{ done = $progress.done + 1 }
            if ($entry.reached) { $news.p50 = $entry.times.p50; $news.p99 = $entry.times.p99; $news.over33 = $entry.times.over33 }
            Progress $news
            $told = "  $game ${pass}: $($place.name)"
            if ($entry.reached) {
                # The slow frames by their number: a cluster at the start is the place loading.
                $slow = @(for ($i = 0; $i -lt $times.Count; $i++) { if ($times[$i] -gt 33.3) { "$i=$([int]$times[$i])" } })
                $told += "  p50 $($entry.times.p50) p99 $($entry.times.p99) longest $($entry.times.longest) ms, over 33: $($slow.Count) [$(($slow | Select-Object -First 12) -join ' ')]"
            }
            Write-Host $told
        }
        [void](Send $run 'quit')
    } catch {
        $result.failure = "$_"
        Write-Host "  $game ${pass}: $_"
    }
    if (-not $run.process.WaitForExit(60000)) { $run.process.Kill(); $run.process.WaitForExit() }
    $result.exit = $run.process.ExitCode
    EndLog $run
    # A pass that broke off is over too.
    Progress @{ done = $first + $list.Count }
    $log = [IO.File]::ReadAllText($run.logFile)
    $core = Join-Path $azahar 'log/z3d_core.log'
    if (Test-Path $core) { Copy-Item $core (Join-Path $out "$game-$pass-core.log") }
    $result.cards = @([regex]::Matches($log, 'graphics card \d+: [^\r\n]*') | ForEach-Object { $_.Value })
    if ($all.Count) { $result.total = Summary $all.ToArray() }
    $result.cacheBytes = 0
    if (Test-Path $shaders) {
        $result.cacheBytes = (Get-ChildItem -Recurse -File $shaders | Measure-Object Length -Sum).Sum
    }
    $script:results += $result
    Report
    return $result
}

# A place's pictures with each choice of the option Shading, then what the last one costs: the same
# way run with it off and on by turns.
function Shade($run, [string]$name) {
    $entry = [ordered]@{ name = $name; off = $null; on = $null; paths = $null; bounces = $null; high = $null; held = $null }
    foreach ($choice in 0, 1, 2) {
        [void](Send $run "option shading $choice")
        # The followed light settles over some pictures.
        [void](Send $run 'run 20')
        [void](Send $run "shot $name-$choice.png")
        Move-Item (Join-Path $work "$name-$choice.png") $out -ErrorAction SilentlyContinue
    }
    # The last one without its light followed.
    [void](Send $run 'option tracing 0')
    [void](Send $run 'run 4')
    [void](Send $run "shot $name-untraced.png")
    Move-Item (Join-Path $work "$name-untraced.png") $out -ErrorAction SilentlyContinue
    # And through the scene's models; what catches them is still being compiled the first time.
    [void](Send $run 'option tracing 2')
    [void](Send $run 'run 60')
    [void](Send $run "shot $name-paths.png")
    Move-Item (Join-Path $work "$name-paths.png") $out -ErrorAction SilentlyContinue
    # As many bounces as there are to choose.
    [void](Send $run 'option bounces 8')
    [void](Send $run 'run 20')
    [void](Send $run "shot $name-bounces.png")
    Move-Item (Join-Path $work "$name-bounces.png") $out -ErrorAction SilentlyContinue
    $answer = Send $run 'time 30'
    $entry.bounces = Summary ([double[]]@($answer.Substring(3).Split(' ') | ForEach-Object { [double]::Parse($_, $culture) }))
    Write-Host "  ${name}: path traced, 8 bounces, standing still: p50 $($entry.bounces.p50) p99 $($entry.bounces.p99) over 33: $($entry.bounces.over33)"
    [void](Send $run 'option bounces 0')
    [void](Send $run 'option tracing 1')
    # By the shading's choice, and 3 for the last one with its light traced through the models.
    $times = @{ 0 = @(); 2 = @(); 3 = @() }
    [void](Send $run 'cstick 26000 0')
    # A first turn that is not counted: what comes into view for the first time is slow by itself.
    [void](Send $run 'time 120')
    foreach ($choice in 0, 2, 3, 0, 2, 3) {
        [void](Send $run "option shading $([Math]::Min($choice, 2))")
        [void](Send $run "option tracing $(if ($choice -eq 3) { 2 } else { 1 })")
        # The change itself is not counted either.
        [void](Send $run 'time 10')
        $answer = Send $run 'time 60'
        # Each frame's time as it comes, for whoever watches from elsewhere.
        [IO.File]::AppendAllText((Join-Path $out 'frames.csv'), "$(Get-Date -Format 'HH:mm:ss'),$name,$choice,$($answer.Substring(3))`n", $utf8)
        $times[$choice] += [double[]]@($answer.Substring(3).Split(' ') | ForEach-Object { [double]::Parse($_, $culture) })
    }
    # While the view still turns: its shadows have to keep to what casts them.
    [void](Send $run 'run 3')
    [void](Send $run "shot $name-3.png")
    Move-Item (Join-Path $work "$name-3.png") $out -ErrorAction SilentlyContinue
    # The heaviest there is, held in check by the app: the first turn is for it to find what it can do.
    [void](Send $run 'option tracing 2')
    [void](Send $run 'option shading_detail 1')
    [void](Send $run 'time 10')
    $answer = Send $run 'time 60'
    $entry.high = Summary ([double[]]@($answer.Substring(3).Split(' ') | ForEach-Object { [double]::Parse($_, $culture) }))
    [void](Send $run 'option adapt_quality 1')
    [void](Send $run 'time 240')
    $answer = Send $run 'time 60'
    $entry.held = Summary ([double[]]@($answer.Substring(3).Split(' ') | ForEach-Object { [double]::Parse($_, $culture) }))
    [void](Send $run 'option adapt_quality 0')
    [void](Send $run 'cstick 0 0')
    [void](Send $run 'run 20')
    [void](Send $run "shot $name-high.png")
    Move-Item (Join-Path $work "$name-high.png") $out -ErrorAction SilentlyContinue
    [void](Send $run 'option shading_detail 0')
    # The game's own picture of the same view: an arrival's first pictures are often its introduction.
    [void](Send $run 'option shading 0')
    [void](Send $run 'run 4')
    [void](Send $run "shot $name-off.png")
    Move-Item (Join-Path $work "$name-off.png") $out -ErrorAction SilentlyContinue
    # And shaded as it is played, for a pair of them.
    [void](Send $run 'option shading 2')
    [void](Send $run 'option tracing 1')
    [void](Send $run 'run 20')
    [void](Send $run "shot $name-on.png")
    Move-Item (Join-Path $work "$name-on.png") $out -ErrorAction SilentlyContinue
    # On its battery the graphics card may be held to 30 frames a second.
    $battery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    if ($battery.Count -gt 0 -and $battery[0].BatteryStatus -eq 1) { Write-Host "  ${name}: ON BATTERY, $($battery[0].EstimatedChargeRemaining)%" }
    Write-Host "  ${name}: high detail p50 $($entry.high.p50) p99 $($entry.high.p99) over 33: $($entry.high.over33); adjusted p50 $($entry.held.p50) p99 $($entry.held.p99) over 33: $($entry.held.over33)"
    $entry.off = Summary $times[0]
    $entry.on = Summary $times[2]
    $entry.paths = Summary $times[3]
    [void](Send $run 'option tracing 1')
    Write-Host "  ${name}: off p50 $($entry.off.p50) p99 $($entry.off.p99) over 33: $($entry.off.over33); on p50 $($entry.on.p50) p99 $($entry.on.p99) over 33: $($entry.on.over33); path traced p50 $($entry.paths.p50) p99 $($entry.paths.p99) over 33: $($entry.paths.over33)"
    return $entry
}

# Whether the core's log, which it still writes, tells of a scene that was shaded.
function WasShaded {
    $stream = New-Object IO.FileStream (Join-Path $user 'Azahar/log/z3d_core.log'), 'Open', 'Read', 'ReadWrite'
    try { return (New-Object IO.StreamReader $stream).ReadToEnd().Contains('[scene] shaded ') } finally { $stream.Dispose() }
}

function ShadingTour([string]$game, [string]$dump) {
    $options = "Azahar/load/mods/$($titles[$game])/z3d-options.json"
    $manifest = Get-Content -Raw -Encoding UTF8 (Join-Path $user $options) | ConvertFrom-Json
    $list = @($manifest.debug.areas | ForEach-Object { $_.places })
    if ($Places -gt 0 -and $Places -lt $list.Count) {
        # Water first, for what it reflects, in up to half of the places.
        # Before them those that showed a fault or are there for one thing: ice, and stone with a gloss.
        $named = @($list | Where-Object { @('Mountain Village', 'Snowhead Temple', 'Stone Tower Temple', 'Ice Cavern') -contains $_.name })
        $wet = @($list | Where-Object { $_.name -match 'Lake|Zora|Bay|Swamp|Water|River|Coast|Fishing' })
        $most = [int][Math]::Floor(($Places - $named.Count) / 2)
        if ($wet.Count -gt $most) { $wet = @(0..($most - 1) | ForEach-Object { $wet[[int][Math]::Floor($_ * $wet.Count / $most)] }) }
        $dry = @($list | Where-Object { $wet -notcontains $_ -and $named -notcontains $_ })
        $rest = $Places - $wet.Count - $named.Count
        $list = $named + $wet + @(0..($rest - 1) | ForEach-Object { $dry[[int][Math]::Floor($_ * $dry.Count / $rest)] })
    }
    $counts[$game] = $list.Count
    $first = $progress.done
    Progress @{ stage = 'tour'; game = $game; pass = 'shading'; place = 'starting the game' }
    $assets = Join-Path $App 'assets'
    $run = StartApp ("--rom `"$dump`" --user `"$user`" --options `"$options`" --assets `"$assets`" " +
        "--resolution $Resolution --hidden") $true (Join-Path $out "$game-shading.log")
    $result = [ordered]@{ game = $game; pass = 'shading'; places = @(); failure = '' }
    try {
        $ready = $run.process.StandardOutput.ReadLineAsync()
        if (-not $ready.Wait(300000) -or $ready.Result -ne 'ready') { throw 'the app did not start' }
        $traced = Send $run 'scenes on'
        if ($traced -ne 'ok') { throw "no trace of the scenes: $traced" }
        [void](Send $run 'interp on')
        [void](Send $run 'option shading 2')
        [void](Send $run 'run 600')
        [void](Send $run "shot $game-title.png")
        Move-Item (Join-Path $work "$game-title.png") $out -ErrorAction SilentlyContinue
        if (-not (Settle $run @('start', 'a', 'a') 240)) { throw "no file could be entered ($(State $run))" }
        $number = 0
        foreach ($place in $list) {
            $number++
            Progress @{ place = $place.name }
            [void](Settle $run @('none', 'start', 'b', 'a') 40)
            $asked = Send $run ('debug warp {0:x}' -f [int]$place.entrance)
            if ($asked -eq 'ok') {
                [void](Send $run 'run 150')
                # Majora's Mask tells the day first, on black.
                if ($number -eq 1) { [void](Send $run 'run 360') }
                # Every other place by night.
                if ($number % 2 -eq 0 -and (Settle $run @('none', 'b', 'a') 20)) {
                    Write-Host "  night: $(Send $run 'debug time 0 2')"
                    [void](Send $run 'run 150')
                }
                Write-Host "  $game $number is $($place.name)"
                $result.places += , (Shade $run "$game-$number")
                # The first alone may have been entered in the dark.
                if ($number -ge 2 -and -not (WasShaded)) { throw "no scene was shaded up to $($place.name): the rest would show nothing" }
            } else { Write-Host "  $game $number, $($place.name): $asked" }
            Progress @{ done = $progress.done + 1 }
        }
        # The pause menu's own models are not a scene.
        [void](Settle $run @('none', 'b', 'a') 40)
        [void](Send $run 'option shading 2')
        Tap $run $button.start
        [void](Send $run 'run 60')
        [void](Send $run "shot $game-paused.png")
        Move-Item (Join-Path $work "$game-paused.png") $out -ErrorAction SilentlyContinue
        [void](Send $run 'option shading 0')
        [void](Send $run 'quit')
    } catch {
        $result.failure = "$_"
        Write-Host "  $game shading: $_"
    }
    if (-not $run.process.WaitForExit(60000)) { $run.process.Kill(); $run.process.WaitForExit() }
    $result.exit = $run.process.ExitCode
    EndLog $run
    Progress @{ done = $first + $list.Count }
    $core = Join-Path $user 'Azahar/log/z3d_core.log'
    if (Test-Path $core) { Copy-Item $core (Join-Path $out "$game-shading-core.log") }
    $script:results += $result
    Report
    return $result
}

function Prints([string]$folder) {
    if (-not $folder -or -not (Test-Path $folder)) { return '' }
    return (Get-ChildItem -Recurse -File $folder | Sort-Object FullName | Get-FileHash -Algorithm SHA256 |
        ForEach-Object { "$($_.Hash) $($_.Path)" }) -join "`n"
}

$saves = if ($Data) { Join-Path $Data 'Azahar/sdmc' } else { '' }
$before = Prints $saves
foreach ($part in 'nand', 'sdmc', 'sysdata') {
    $from = if ($Data) { Join-Path $Data "Azahar/$part" } else { '' }
    $to = Join-Path $user "Azahar/$part"
    if (Test-Path $to) { Remove-Item -Recurse -Force $to }
    if ($from -and (Test-Path $from)) {
        New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
        Copy-Item -Recurse $from $to
    }
}

# The base mods the player's app has downloaded already.
$have = if ($Data) { Join-Path $Data 'downloads' } else { '' }
if ($have -and (Test-Path $have) -and -not (Test-Path (Join-Path $user 'downloads'))) {
    Copy-Item -Recurse $have (Join-Path $user 'downloads')
}

# Kept as it stands after each pass, for a run that is ended early.
function Report {
    $report = [ordered]@{ resolution = $Resolution; frames = $Frames; checks = $checks; runs = $script:results }
    [IO.File]::WriteAllText((Join-Path $out 'results.json'), ($report | ConvertTo-Json -Depth 8), $utf8)
}

$script:results = @()
foreach ($game in $Games) {
    $dump = Get-ChildItem -File $Dumps | Where-Object { $_.Extension -in '.3ds', '.cci' } | Where-Object {
        # The title's id, in the NCSD header.
        $stream = [IO.File]::OpenRead($_.FullName)
        try { $bytes = New-Object byte[] 8; [void]$stream.Seek(0x108, 'Begin'); [void]$stream.Read($bytes, 0, 8) }
        finally { $stream.Dispose() }
        [BitConverter]::ToUInt64($bytes, 0).ToString('X16') -eq $titles[$game]
    } | Select-Object -First 1
    if (-not $dump) { Check "$game dump" $false "none in $Dumps"; continue }
    Write-Host "Setting up $game"
    Progress @{ stage = 'setup'; game = $game; pass = ''; place = '' }
    $kit = Join-Path $App 'kit'
    $mods = ''
    if ($Packs) {
        $packs = (Resolve-Path $Packs).Path
        $root = $Dumps.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        # Inside the dumps' folder the set-up finds them already; named again, it unpacks them twice.
        if ($packs.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
            foreach ($pack in Get-ChildItem -File $packs -Filter '*.zip') {
                $twice = Join-Path $user "unpacked/$($pack.BaseName)"
                if (Test-Path $twice) { Remove-Item -Recurse -Force $twice }
            }
        } else { $mods = " --mods $(Quoted $packs)" }
    }
    # Tried again: the base mod's site may be busy for a moment.
    for ($try = 1; $try -le 4; $try++) {
        $setup = StartApp "--set-up $game --user `"$user`" --kit `"$kit`" --roms $(Quoted $Dumps)$mods" $false (Join-Path $out "$game-setup-errors.log")
        $said = $setup.process.StandardOutput.ReadToEnd()
        $setup.process.WaitForExit()
        [IO.File]::WriteAllText((Join-Path $out "$game-setup.log"), $said, $utf8)
        EndLog $setup
        if ($setup.process.ExitCode -eq 0) { break }
        if ($try -lt 4) { Write-Host "  setup try $try failed; again in 20 seconds"; Start-Sleep -Seconds 20 }
    }
    Check "$game sets up" ($setup.process.ExitCode -eq 0) "exit $($setup.process.ExitCode)"
    if ($setup.process.ExitCode -ne 0) { continue }

    if ($Only -eq 'shading') {
        $shaded = ShadingTour $game $dump.FullName
        $made = @($shaded.places)
        $off = ($made | ForEach-Object { $_.off.over33 } | Measure-Object -Sum).Sum
        $on = ($made | ForEach-Object { $_.on.over33 } | Measure-Object -Sum).Sum
        $core = Join-Path $out "$game-shading-core.log"
        $rays = (Test-Path $core) -and ([IO.File]::ReadAllText($core) -match '[1-9]\d* triangles for rays')
        Check "$game light is traced through the models" $rays "path traced frames over 33 ms: $(($made | ForEach-Object { $_.paths.over33 } | Measure-Object -Sum).Sum)"
        $high = ($made | ForEach-Object { $_.high.over33 } | Measure-Object -Sum).Sum
        $held = ($made | ForEach-Object { $_.held.over33 } | Measure-Object -Sum).Sum
        Check "$game quality is adjusted to the load" ($made.Count -gt 0 -and ($held -lt $high -or $held -le 2)) "frames over 33 ms, path traced in high detail: $high, adjusted $held"
        Check "$game shading tour" (-not $shaded.failure -and $shaded.exit -eq 0 -and $made.Count -gt 0) "$($made.Count) places, exit $($shaded.exit) $($shaded.failure)"
        Check "$game shading keeps the pace" ($made.Count -gt 0 -and $on -le $off) "frames over 33 ms: on $on, off $off"
        continue
    }

    # The new way first: the driver keeps a cache of its own, which can only help the passes after it.
    $new = Tour $game 'new-cold' $true $true $dump.FullName
    $old = Tour $game 'old-cold' $false $true $dump.FullName
    $warm = Tour $game 'new-warm' $true $false $dump.FullName
    $tours = @($new, $old, $warm)
    if ($Packs) {
        $installed = Join-Path $user "Azahar/load/textures/$($titles[$game])"
        $images = if (Test-Path $installed) { @(Get-ChildItem -Recurse -File $installed).Count } else { 0 }
        Check "$game texture pack is in" ($images -gt 1000) "$images files"
        $dressed = Tour $game 'textures' $true $false $dump.FullName $true
        $tours += $dressed
    }
    foreach ($tour in $tours) {
        $reached = @($tour.places | Where-Object { $_.reached }).Count
        $count = @($tour.places).Count
        Check "$game $($tour.pass) tour" (-not $tour.failure -and $tour.exit -eq 0 -and $count -gt 0 -and $reached -ge 0.9 * $count) `
            "$reached of $count places, exit $($tour.exit) $($tour.failure)"
    }
    Check "$game shader cache is kept" ($warm.cacheBytes -gt 0) "$($warm.cacheBytes) bytes"
    if (-not $Software) {
        $used = @($new.cards | Where-Object { $_ -match '\(used\)' }) -join ''
        Check "$game uses the NVIDIA card" ($used -match 'NVIDIA') ($new.cards -join '; ')
        if ($new.total -and $old.total -and $warm.total) {
            Check "$game new way stutters less" ($new.total.over33 -lt $old.total.over33 -or $old.total.over33 -eq 0) `
                "frames over 33 ms: new $($new.total.over33), old $($old.total.over33) of $($old.total.frames)"
            Check "$game warm run holds 60" ($warm.total.p99 -le $onTime) "p99 $($warm.total.p99) ms, longest $($warm.total.longest) ms"
        }
        if ($Packs -and $dressed.total -and $warm.total) {
            Check "$game texture pack keeps the pace" ($dressed.total.p99 -le [Math]::Max($onTime, 1.25 * $warm.total.p99) -and
                $dressed.total.over33 -le $warm.total.over33 + 0.005 * $dressed.total.frames) `
                "p99 $($dressed.total.p99) ms against $($warm.total.p99), frames over 33 ms $($dressed.total.over33) against $($warm.total.over33)"
            Check "$game texture pack fits the card" ($dressed.memoryTotal -and $dressed.memoryPeak -le 0.85 * $dressed.memoryTotal) `
                "peak $($dressed.memoryPeak) of $($dressed.memoryTotal) MiB, without the pack $($warm.memoryPeak)"
        }
    }
}
Progress @{ stage = 'results' }
Check "the player's saves are untouched" ((Prints $saves) -eq $before) $saves

Report
$zip = "$out.zip"
Compress-Archive -Path (Join-Path $out '*') -DestinationPath $zip -Force
Write-Host "Results: $zip"
if ($SendTo) { & scp $zip $SendTo }
if (@($checks | Where-Object { -not $_.passed }).Count) { exit 1 }
