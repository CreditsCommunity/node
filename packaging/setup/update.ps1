# Updates the node in this folder to the latest community release, keeping its configuration
# (Windows): the same steps as update.sh. Started by update.bat:
#
#   update.bat                    asks before each change, showing the default: Enter keeps it
#   update.bat --check            says which release is installed and which is the latest, and stops
#   update.bat --yes              no questions: the defaults, nothing cleaned
#   update.bat --version 20.5.2   a given release instead of the latest (an older one needs --force)
#   update.bat --package FILE     a package already downloaded (its SHA256SUMS next to it is checked)
#   update.bat --clean LIST       with --yes: what to delete, comma separated: chain,peers,logs,backups
#   update.bat --rollback         puts back the files the last update replaced
#   update.bat --no-start         does not start the node afterwards
#
# A node started in a console window must be stopped there first (Ctrl+C: it saves its state); a
# node run as a Windows service is stopped and started again by the update (as administrator).
# Never touched: the node's keys (NodePrivate.txt, NodePublic.txt) and the wallet's accounts. The
# data (db\, qs\, caches\) only when you tick it.
# the options as update.bat passes them (--yes, --clean chain...)
$Arguments = @($args)

$ErrorActionPreference = 'Stop'
$repo = if ($env:CREDITS_UPDATE_REPO) { $env:CREDITS_UPDATE_REPO } else { 'CreditsCommunity/node' }
$tagPrefix = 'community-v4.2.532-community.'
$assetSuffix = 'windows-x64.zip'

$mode = 'update'; $Yes = $false; $force = $false; $startAfter = $true
$wantVersion = ''; $package = ''; $cleanList = ''; $cleanGiven = $false; $dir = $PSScriptRoot
for ($i = 0; $i -lt $Arguments.Count; $i++) {
    switch ($Arguments[$i]) {
        '--check'    { $mode = 'check' }
        '--rollback' { $mode = 'rollback' }
        { $_ -in '--yes', '-y' } { $Yes = $true }
        '--force'    { $force = $true }
        '--no-start' { $startAfter = $false }
        '--version'  { $i++; $wantVersion = $Arguments[$i] }
        '--package'  { $i++; $package = [System.IO.Path]::GetFullPath($Arguments[$i]) }
        '--clean'    { $i++; $cleanList = $Arguments[$i]; $cleanGiven = $true }
        '--dir'      { $i++; $dir = $Arguments[$i] }
        default      { Write-Host "unknown option: $($Arguments[$i]) (see the top of update.ps1)"; exit 2 }
    }
}
Set-Location -LiteralPath $dir
$here = (Get-Location).Path
if (-not (Test-Path 'node.exe') -or -not (Test-Path 'config.ini')) {
    Write-Host "No node.exe and config.ini in ${here}: run update.bat in the csnode folder of the node."
    exit 1
}
foreach ($d in 'backup', '.update') {
    if ((Test-Path -LiteralPath $d) -and ((Get-Item -LiteralPath $d -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Write-Host "$d is a link: remove it first."; exit 1
    }
}

function Ask([string]$Question, [string]$Default, [string[]]$Choices) {
    while ($true) {
        if ($Yes) { Write-Host "$Question [$Default]: $Default"; return $Default }
        if ([Console]::IsInputRedirected) {
            Write-Host -NoNewline "${Question} [$Default]: "
            $reply = [Console]::In.ReadLine()
            if ($null -eq $reply) { $reply = '' }
            Write-Host $reply
        } else {
            $reply = Read-Host "$Question [$Default]"
        }
        $reply = $reply.Trim().ToLower()
        if ($reply -eq '') { return $Default }
        foreach ($c in $Choices) { if ($c -eq $reply) { return $c } }
        foreach ($c in $Choices) { if ($c.StartsWith($reply)) { return $c } }
        Write-Host "  Please answer one of: $($Choices -join ' ')"
    }
}
function Read-Reply([string]$Prompt) {
    if ([Console]::IsInputRedirected) {
        Write-Host -NoNewline $Prompt
        $r = [Console]::In.ReadLine(); if ($null -eq $r) { $r = '' }
        Write-Host $r
        return $r.Trim()
    }
    return (Read-Host $Prompt.TrimEnd(': ')).Trim()
}

# -1, 0 or 1 comparing the numbers of two versions (4.2.532-community.20.5.2)
function Compare-Version([string]$A, [string]$B) {
    $x = @([regex]::Matches($A, '\d+') | ForEach-Object { [long]$_.Value })
    $y = @([regex]::Matches($B, '\d+') | ForEach-Object { [long]$_.Value })
    for ($k = 0; $k -lt [Math]::Max($x.Count, $y.Count); $k++) {
        $p = if ($k -lt $x.Count) { $x[$k] } else { 0 }
        $q = if ($k -lt $y.Count) { $y[$k] } else { 0 }
        if ($p -lt $q) { return -1 }
        if ($p -gt $q) { return 1 }
    }
    return 0
}
function Sha256([string]$Path) { return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLower() }

$installed = if (Test-Path 'VERSION') { (Get-Content 'VERSION' -Raw).Trim() } else { 'unknown' }
if (-not $installed) { $installed = 'unknown' }

# --- the running node ----------------------------------------------------------------------------
$nodeExe = Join-Path $here 'node.exe'
$service = $null; $nodeArgs = @(); $wasRunning = $false
function Find-Node {
    $script:service = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
        Where-Object { $_.PathName -and $_.PathName.Replace('"', '').StartsWith($nodeExe, [StringComparison]::OrdinalIgnoreCase) } |
        Select-Object -First 1
    return @(Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath -ieq $nodeExe })
}
function Stop-Node {
    $procs = Find-Node
    if ($procs.Count -eq 0) { Write-Host 'The node of this folder is not running.'; return }
    $script:wasRunning = $true
    if ($script:service -and $script:service.State -eq 'Running') {
        Write-Host "The node runs as the service $($script:service.Name): it stops now (it saves its state)."
        Stop-Service -Name $script:service.Name
    } else {
        Write-Host 'The node of this folder is running: stop it with Ctrl+C in its window (it saves its state),'
        Write-Host 'then run update.bat again. Nothing was changed.'
        exit 1
    }
    # the contract executor the node started from this folder's JDK
    Get-CimInstance Win32_Process -Filter "Name = 'java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($here, [StringComparison]::OrdinalIgnoreCase) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Write-Host 'Stopped.'
}
function Start-Node {
    if (-not $startAfter) { Write-Host "Start the node with: cd `"$here`" ; node.exe --config-file config.ini"; return }
    if ($script:service -and $script:wasRunning) {
        Write-Host "Starting the service $($script:service.Name)..."
        Start-Service -Name $script:service.Name
        Write-Host "Started; its log is in $here\log\."
        return
    }
    $a = Ask 'Start the node now? (yes/no)' 'no' @('yes', 'no')
    if ($a -eq 'no') { Write-Host "Start it with: cd `"$here`" ; node.exe --config-file config.ini"; return }
    Write-Host 'Starting the node (Ctrl+C stops it and saves its state)...'
    & .\node.exe --config-file config.ini
    exit $LASTEXITCODE
}

# --- rollback ------------------------------------------------------------------------------------
if ($mode -eq 'rollback') {
    $last = Get-ChildItem -LiteralPath 'backup' -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'MANIFEST') } | Sort-Object Name | Select-Object -Last 1
    if (-not $last) { Write-Host 'No update to roll back (backup\ holds none).'; exit 1 }
    $manifest = Get-Content (Join-Path $last.FullName 'MANIFEST')
    $from = ($manifest | Where-Object { $_ -like 'from *' }) -replace '^from ', ''
    $to = ($manifest | Where-Object { $_ -like 'to *' }) -replace '^to ', ''
    Write-Host "The last update went from $from to $to (backup\$($last.Name))."
    Write-Host 'Rolling back puts back the files it replaced and its configuration; data deleted by a clean start is not restored.'
    $a = Ask "Roll back to ${from}? (yes/no)" $(if ($Yes) { 'yes' } else { 'no' }) @('yes', 'no')
    if ($a -ne 'yes') { exit 0 }
    Stop-Node
    foreach ($line in $manifest) {
        $kind, $path = $line -split ' ', 2
        if ($kind -eq 'added') { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue; Write-Host "removed $path" }
        if ($kind -eq 'replaced') {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            Move-Item -LiteralPath (Join-Path $last.FullName "files\$path") -Destination $path
            Write-Host "restored $path"
        }
    }
    Remove-Item -LiteralPath '.update' -Recurse -Force -ErrorAction SilentlyContinue
    $tpl = Join-Path $last.FullName 'templates'
    if (Test-Path $tpl) { Move-Item -LiteralPath $tpl -Destination '.update' }
    Move-Item -LiteralPath (Join-Path $last.FullName 'MANIFEST') -Destination (Join-Path $last.FullName 'MANIFEST.rolled-back')
    Write-Host "Back to $((Get-Content 'VERSION' -Raw).Trim())."
    Start-Node
    exit 0
}

# --- 1. the release ------------------------------------------------------------------------------
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $here (".update-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
try {
$version = ''
if (-not $package) {
    $wantVersion = $wantVersion -replace "^$([regex]::Escape($tagPrefix))", '' -replace '^4\.2\.532-community\.', ''
    Write-Host "Looking for the release on github.com/$repo..."
    # GITHUB_TOKEN, when set, raises GitHub's limit on API reads
    $headers = @{ 'User-Agent' = 'credits-node-update' }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "Bearer $env:GITHUB_TOKEN" }
    $releases = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=40" -Headers $headers
    $releases = @($releases | Where-Object { $_.tag_name.StartsWith($tagPrefix) -and -not $_.prerelease -and -not $_.draft })
    if ($releases.Count -eq 0) { Write-Host "No community release found on github.com/$repo."; exit 1 }
    $newest = $releases[0].tag_name
    $release = $null; $asset = $null
    foreach ($r in $releases) {
        if ($wantVersion -and $r.tag_name -ne "$tagPrefix$wantVersion") { continue }
        $a = $r.assets | Where-Object { $_.name.EndsWith("-$assetSuffix") } | Select-Object -First 1
        if ($a) { $release = $r; $asset = $a; break }
    }
    if (-not $asset) {
        if ($wantVersion) { Write-Host "The release $wantVersion has no package for Windows ($assetSuffix)." }
        else { Write-Host "No recent release has a package for Windows ($assetSuffix)." }
        exit 1
    }
    $version = $release.tag_name -replace '^community-v', ''
    if ($mode -eq 'check') {
        Write-Host "installed: $installed"
        Write-Host "latest:    $($newest -replace '^community-v', '')"
        if ($wantVersion) { Write-Host "asked for: $version" }
        elseif ($release.tag_name -ne $newest) { Write-Host "for Windows: $version (the latest release has no Windows package)" }
        if ((Compare-Version $installed $version) -lt 0) { Write-Host 'An update is available: update.bat' } else { Write-Host 'Up to date.' }
        exit 0
    }
    if (-not $wantVersion -and $release.tag_name -ne $newest) { Write-Host "The latest release ($($newest -replace '^community-v', '')) has no Windows package: the newest that has one is $version." }
} else {
    if ($mode -ne 'update') { Write-Host '--check reads GitHub: not with --package.'; exit 2 }
    if (-not (Test-Path -LiteralPath $package -PathType Leaf)) { Write-Host "$package is not a file."; exit 1 }
}
if ($version -and -not $force) {
    $c = Compare-Version $installed $version
    if ($c -eq 0) { Write-Host "This folder runs $installed already: nothing to update (--force reinstalls it)."; exit 0 }
    if ($c -gt 0) { Write-Host "This folder runs $installed, newer than ${version}: --force installs the older one."; exit 1 }
}

if (-not $package) {
    $name = $asset.name
    Write-Host "Downloading $name..."
    $package = Join-Path $work $name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $package -UseBasicParsing
    $sums = ''
    foreach ($s in ($release.assets | Where-Object { $_.name -like 'SHA256SUMS*' })) {
        $sums += (Invoke-WebRequest -Uri $s.browser_download_url -UseBasicParsing).Content + "`n"
    }
} else {
    $name = Split-Path -Leaf $package
    $sums = ''
    foreach ($s in (Get-ChildItem -Path (Split-Path -Parent $package) -Filter 'SHA256SUMS*' -ErrorAction SilentlyContinue)) {
        $sums += (Get-Content -LiteralPath $s.FullName -Raw) + "`n"
    }
}
$want = ''
foreach ($l in ($sums -split "`r?`n")) {
    $f = $l -split '\s+', 2
    if ($f.Count -eq 2 -and $f[1].TrimStart('*') -eq $name) { $want = $f[0].ToLower(); break }
}
if ($want) {
    if ((Sha256 $package) -ne $want) { Write-Host "$name does not match the release's checksum: nothing was changed."; exit 1 }
    Write-Host "Checksum verified (SHA256 $want)."
} elseif ($version) {
    Write-Host "The release has no checksum for ${name}: nothing was changed."; exit 1
} else {
    Write-Host "No SHA256SUMS next to $name lists it: the package is not checked."
    if ((Ask 'Install it anyway? (yes/no)' 'no' @('yes', 'no')) -ne 'yes') { exit 1 }
}

Write-Host 'Extracting...'
Expand-Archive -LiteralPath $package -DestinationPath (Join-Path $work 'x')
$new = Join-Path $work 'x\csnode'
if (-not (Test-Path (Join-Path $new 'node.exe')) -or -not (Test-Path (Join-Path $new 'config.ini'))) {
    Write-Host "$name does not hold a csnode folder with node.exe: nothing was changed."; exit 1
}
$newVersion = (Get-Content (Join-Path $new 'VERSION') -Raw).Trim()
if (-not $version -and -not $force) {
    $c = Compare-Version $installed $newVersion
    if ($c -eq 0) { Write-Host "This folder runs $installed already: nothing to update (--force reinstalls it)."; exit 0 }
    if ($c -gt 0) { Write-Host "This folder runs $installed, newer than the package's ${newVersion}: --force installs it."; exit 1 }
}
Write-Host ''
Write-Host "Update: $installed -> $newVersion"
if ((Ask 'Go on? (yes/no)' 'yes' @('yes', 'no')) -ne 'yes') { exit 0 }

# --- 2. stop -------------------------------------------------------------------------------------
Write-Host ''
Stop-Node

# --- 3. the program files ------------------------------------------------------------------------
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$bk = "backup\$stamp-$installed"
New-Item -ItemType Directory -Path "$bk\files" -Force | Out-Null
$manifest = New-Object System.Collections.Generic.List[string]
$manifest.Add("from $installed"); $manifest.Add("to $newVersion")
function Save-Manifest { [System.IO.File]::WriteAllLines((Join-Path $here "$bk\MANIFEST"), $manifest) }

$lists = @('known_hosts.txt', 'community_bootstrap.txt', 'default_confidants.txt', 'settings.properties', 'snapshot_sources.txt')
function Replace-Item([string]$P) {
    if (Test-Path -LiteralPath $P) {
        Move-Item -LiteralPath $P -Destination (Join-Path "$bk\files" $P)
        $manifest.Add("replaced $P")
    } else {
        $manifest.Add("added $P")
    }
    Move-Item -LiteralPath (Join-Path $new $P) -Destination $P
    Save-Manifest
}
function Same-File([string]$A, [string]$B) {
    return (Test-Path -LiteralPath $B -PathType Leaf) -and (Sha256 $A) -eq (Sha256 $B)
}
function Same-Tree([string]$A, [string]$B) {
    if (-not (Test-Path -LiteralPath $B -PathType Container)) { return $false }
    $fa = @(Get-ChildItem -LiteralPath $A -Recurse -File); $fb = @(Get-ChildItem -LiteralPath $B -Recurse -File)
    if ($fa.Count -ne $fb.Count) { return $false }
    foreach ($f in $fa) {
        $rel = $f.FullName.Substring($A.Length)
        $g = Join-Path $B $rel
        if (-not (Test-Path -LiteralPath $g) -or (Get-Item -LiteralPath $g).Length -ne $f.Length) { return $false }
    }
    return (Same-File (Join-Path $A 'release') (Join-Path $B 'release'))
}
Write-Host ''
Write-Host '3. Program files'
foreach ($item in (Get-ChildItem -LiteralPath $new -Force)) {
    $f = $item.Name
    if ($f -in 'NodePrivate.txt', 'NodePublic.txt', 'wallet.toml', 'db', 'qs', 'caches', 'log', 'config.ini', 'config.pruned.ini') { continue }
    if ($lists -contains $f) { continue }
    if ($item.PSIsContainer) {
        if (Same-Tree $item.FullName (Join-Path $here $f)) { Write-Host "  $f\: unchanged"; continue }
    } elseif (Same-File $item.FullName (Join-Path $here $f)) { continue }
    Replace-Item $f
    Write-Host "  $f"
}
Write-Host "  (the replaced files are in $bk)"

# --- 4. configuration ----------------------------------------------------------------------------
if ((Test-Path '.update') -and @(Get-ChildItem '.update').Count -gt 0) { Copy-Item -LiteralPath '.update' -Destination "$bk\templates" -Recurse }
New-Item -ItemType Directory -Path '.update' -Force | Out-Null

# section, key and value of each setting of an ini file
function Read-Ini([string]$Path) {
    $r = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $Path)) { return ,$r }
    $s = ''
    foreach ($l in [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Path).Path)) {
        $t = $l.Trim()
        if ($t -eq '' -or $t.StartsWith(';') -or $t.StartsWith('#')) { continue }
        if ($t -match '^\[(.*)\]$') { $s = $Matches[1]; continue }
        if ($t -match '^([^=]+?)\s*=\s*(.*)$') { $r.Add([pscustomobject]@{ S = $s; K = $Matches[1]; V = $Matches[2] }) }
    }
    return ,$r
}
function Ini-Value($Ini, [string]$S, [string]$K) {
    $v = $null
    foreach ($e in $Ini) { if ($e.S -eq $S -and $e.K -eq $K) { $v = $e.V } }
    return $v
}
function Set-IniValue([string]$Path, [string]$S, [string]$K, [string]$V) {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in [System.IO.File]::ReadAllLines((Join-Path $here $Path))) { $lines.Add($l) }
    $in = $false; $done = $false; $end = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t -match '^\[(.*)\]$') { if ($in -and $end -lt 0) { $end = $i }; $in = ($Matches[1] -eq $S); continue }
        if ($in -and -not $t.StartsWith(';') -and $t -match "^$([regex]::Escape($K))\s*=") { $lines[$i] = "$K=$V"; $done = $true; break }
    }
    if (-not $done) {
        if ($end -ge 0) { $lines.Insert($end, "$K=$V") }
        elseif ($in) { $lines.Add("$K=$V") }
        else { $lines.Add(''); $lines.Add("[$S]"); $lines.Add("$K=$V") }
    }
    [System.IO.File]::WriteAllLines((Join-Path $here $Path), $lines, (New-Object System.Text.ASCIIEncoding))
}
function Merge-Ini([string]$Cfg) {
    $pkg = Join-Path $new $Cfg
    if (-not (Test-Path -LiteralPath $Cfg) -or -not (Test-Path -LiteralPath $pkg)) { return }
    if (-not (Test-Path -LiteralPath "$bk\files\$Cfg")) { Copy-Item -LiteralPath $Cfg -Destination "$bk\files\$Cfg"; $manifest.Add("replaced $Cfg"); Save-Manifest }
    Write-Host "  ${Cfg}:"
    $old = Read-Ini ".update\$Cfg"; $hasOld = Test-Path ".update\$Cfg"
    $changed = $false
    foreach ($e in (Read-Ini $pkg)) {
        if ($e.S -in 'storage', 'snapshot', 'community_bootstrap') { continue }
        if ($e.S -eq 'api' -and $e.K -in 'executor_command', 'executor_commit_min', 'executor_commit_max') { continue }
        $mine = Ini-Value (Read-Ini $Cfg) $e.S $e.K
        $prev = if ($hasOld) { Ini-Value $old $e.S $e.K } else { $null }
        if ($mine -eq $e.V) { continue }
        if ($null -eq $mine) {
            if ($null -ne $prev) { continue }
            $a = Ask "    [$($e.S)] $($e.K)=$($e.V) is new in this release: add it? (yes/no)" 'yes' @('yes', 'no')
        } elseif ($null -ne $prev -and $mine -eq $prev) {
            Write-Host "    [$($e.S)] $($e.K): $prev -> $($e.V) (the package's new default; you had not changed it)"
            $a = 'yes'
        } elseif ($null -ne $prev -and $prev -eq $e.V) {
            continue
        } else {
            $a = Ask "    [$($e.S)] $($e.K) is $mine here, $($e.V) in the package: take the package's? (yes/no)" 'no' @('yes', 'no')
        }
        if ($a -eq 'yes') { Set-IniValue $Cfg $e.S $e.K $e.V; $changed = $true }
    }
    if (-not $changed) { Write-Host '    nothing to change' }
}
function Merge-List([string]$F) {
    $pkg = Join-Path $new $F; $old = ".update\$F"
    if (-not (Test-Path -LiteralPath $pkg)) { return }
    if (Same-File $pkg (Join-Path $here $F)) { return }
    if (-not (Test-Path -LiteralPath $F)) { Replace-Item $F; Write-Host "  ${F}: added"; return }
    if ((Test-Path $old) -and (Same-File (Join-Path $here $old) (Join-Path $here $F))) { Replace-Item $F; Write-Host "  ${F}: the package's new one (you had not changed it)"; return }
    if ($F -eq 'known_hosts.txt') {
        $pkgLines = @(Get-Content -LiteralPath $pkg); $oldLines = if (Test-Path $old) { @(Get-Content $old) } else { @() }
        $extra = @(Get-Content -LiteralPath $F | Where-Object { $_.Trim() -and $pkgLines -notcontains $_ -and $oldLines -notcontains $_ })
        if ($extra.Count) { Add-Content -LiteralPath $pkg -Value $extra }
        Replace-Item $F
        Write-Host ("  ${F}: the package's list" + $(if ($extra.Count) { ", and $($extra.Count) line(s) of yours" } else { '' }))
        return
    }
    Write-Host "  $F differs from the package's:"
    Compare-Object (Get-Content -LiteralPath $F) (Get-Content -LiteralPath $pkg) | Select-Object -First 12 | ForEach-Object { Write-Host "      $($_.SideIndicator) $($_.InputObject)" }
    $default = if (Test-Path $old) { 'no' } else { 'yes' }
    if ((Ask "    Take the package's $F (yours goes to the backup)? (yes/no)" $default @('yes', 'no')) -eq 'yes') { Replace-Item $F }
}
Write-Host ''
Write-Host '4. Configuration'
foreach ($f in $lists) { Merge-List $f }
Merge-Ini 'config.ini'
Merge-Ini 'config.pruned.ini'
foreach ($f in @('config.ini', 'config.pruned.ini') + $lists) {
    if (Test-Path (Join-Path $new $f)) { Copy-Item -LiteralPath (Join-Path $new $f) -Destination ".update\$f" -Force }
}

# --- 5. clean start ------------------------------------------------------------------------------
$items = [ordered]@{
    chain   = @('db', 'caches', 'qs', 'roundstat.dat', 'smartcontracts.dat', 'snapshot.json', 'snapshot.verified', 'snapshot.mismatch',
                'snapshot.sources.json', 'snapshot-tmp', 'snapshot-download', 'snapshot', '.storage', 'reorg-episode.json',
                'fork-held.json', 'resolve-approved.json')
    peers   = @('known_peers.json', 'banlist.dat', 'peer-status.json', 'round-lag.json')
    logs    = @('log', 'debug.log')
    backups = @(Get-ChildItem -LiteralPath 'backup' -Directory -ErrorAction SilentlyContinue |
                Where-Object { "backup\$($_.Name)" -ne $bk } | ForEach-Object { "backup\$($_.Name)" })
}
$labels = @{
    chain   = 'the chain data (db\, qs\, caches\...): the node starts over, from a snapshot or block 0'
    peers   = 'the peers the node learned (known_peers.json, banlist.dat...)'
    logs    = 'the logs (log\, debug.log)'
    backups = 'the backups of older updates (backup\)'
}
function Size-MB([string[]]$Paths) {
    $s = 0
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $it = Get-Item -LiteralPath $p -Force
        if ($it.PSIsContainer) { $s += (Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum }
        else { $s += $it.Length }
    }
    return [int]($s / 1MB)
}
$chosen = New-Object System.Collections.Generic.List[string]
if ($cleanGiven) {
    foreach ($c in ($cleanList -split ',')) {
        if (-not $items.Contains($c)) { Write-Host "--clean: unknown item $c (one of: $($items.Keys -join ' '))"; exit 2 }
        $chosen.Add($c)
    }
} elseif (-not $Yes) {
    Write-Host ''
    Write-Host '5. Clean start (optional): type a number to tick or untick it, Enter when done'
    $sizes = @{}; foreach ($k in $items.Keys) { $sizes[$k] = Size-MB $items[$k] }
    while ($true) {
        $n = 0
        foreach ($k in $items.Keys) {
            $n++
            $mark = if ($chosen.Contains($k)) { 'x' } else { ' ' }
            Write-Host "   [$mark] $n. $($labels[$k]) - $($sizes[$k]) MB"
        }
        $reply = Read-Reply '   Tick (1-4, Enter when done): '
        if (-not $reply) { break }
        $n = 0
        foreach ($k in @($items.Keys)) { $n++; if ($reply -eq "$n") { if ($chosen.Contains($k)) { [void]$chosen.Remove($k) } else { $chosen.Add($k) } } }
    }
}
if ($chosen.Count) {
    $paths = @(); foreach ($c in $chosen) { $paths += $items[$c] }
    Write-Host "   To delete: $($chosen -join ' ') ($(Size-MB $paths) MB)"
    if ($chosen.Contains('chain')) { Write-Host "   The node's keys and the wallet stay; the chain data cannot be brought back by --rollback." }
    $a = if ($cleanGiven) { 'yes' } else { Ask '   Delete them now? (yes/no)' 'no' @('yes', 'no') }
    if ($a -eq 'yes') {
        foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
        Write-Host '   Deleted.'
    }
}

# --- 6. the set-up -------------------------------------------------------------------------------
if (Test-Path 'wallet.toml') { Copy-Item 'wallet.toml' "$bk\files\wallet.toml"; $manifest.Add('replaced wallet.toml'); Save-Manifest }
Write-Host ''
Write-Host '6. The set-up of the new release (Enter keeps each current answer)'
$setupOk = $true
$setupArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $here 'setup.ps1'))
if (Select-String -LiteralPath 'setup.ps1' -Pattern 'CREDITS_SETUP_UPDATE' -Quiet) {
    $env:CREDITS_SETUP_UPDATE = '1'
    if ($Yes) { $setupArgs += '-Defaults' }
    & powershell.exe @setupArgs
    if ($LASTEXITCODE -ne 0) { $setupOk = $false }
    Remove-Item Env:\CREDITS_SETUP_UPDATE
} elseif (-not $Yes) {
    Write-Host '   This release''s set-up also asks about the wallet (answer no to keep it as it is) and about'
    Write-Host '   starting the node: answer no, the update starts it afterwards.'
    & powershell.exe @setupArgs
    if ($LASTEXITCODE -ne 0) { $setupOk = $false }
} else {
    Write-Host '   This release''s set-up cannot run without questions: run setup.bat before starting the node.'
    $setupOk = $false
}
if (-not $setupOk) {
    Write-Host ''
    Write-Host "The update is in place ($newVersion) but the set-up did not finish: run setup.bat, then start the node."
    Write-Host "(update.bat --rollback goes back to $installed.)"
    exit 1
}

# --- 7. start ------------------------------------------------------------------------------------
Write-Host ''
Write-Host "Updated to $((Get-Content 'VERSION' -Raw).Trim()). The previous files are in $bk (update.bat --rollback puts them back)."
} finally {
    Set-Location -LiteralPath $here
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
Start-Node
