# hw - used machine inspection kit. Windows entry point. ASCII only, PowerShell 5.1.
# USB:       double-click go.cmd
# Internet:  see README (one-liner downloads the kit, then runs this file)
# Test mode: go.ps1 -Auto -Tests disk,render -Quick
#
# Fallback chain (each step only runs if the one before it failed):
#   go.cmd: -File go.ps1  ->  in-memory load (beats AllSigned/GPO script blocking)  ->  fallback.cmd (cmd only)
#   one-liner: download zip -> tar / Expand-Archive -> -File go.ps1 -> in-memory load -> "use the USB"
#   collector: elevated (UAC) -> non-elevated -> partial results on timeout -> fallback.cmd
#   report folder: -OutRoot -> USB\reports -> Desktop\hw-reports -> %TEMP%\hw-reports
param(
  [string]$KitRoot = '',
  [switch]$Auto,
  [ValidateSet('render', 'llm', 'security', 'all', '')][string]$Use = '',
  [string[]]$Tests = @(),
  [switch]$Quick,
  [switch]$NoElevate,
  [switch]$NoRedact,
  [string]$OutRoot = '',
  [string]$ClaimsJson = ''
)

# ---------- where is the kit? (file run, or in-memory run started by go.cmd / the bootstrap)
$ROOT = $PSScriptRoot
if (-not $ROOT -and $env:HW_KIT -and (Test-Path (Join-Path $env:HW_KIT 'go.ps1'))) { $ROOT = $env:HW_KIT }

# ---------- iex bootstrap: nothing on disk yet -> fetch the kit, then run it
if (-not $ROOT) {
  try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
  $base = 'https://github.com/NPasha1729/hw/archive/refs/heads/main.zip'
  if ($env:HW_ZIP_URL) { $base = $env:HW_ZIP_URL }
  $dst = Join-Path $env:TEMP 'hw-kit'
  if ($env:HW_BOOT_DIR) { $dst = $env:HW_BOOT_DIR }   # test hook: isolated download folder
  $zip = Join-Path $env:TEMP 'hw-kit.zip'
  Write-Host 'Downloading the hw kit (scripts only, under 1 MB)...'
  $ok = $false
  try { Invoke-WebRequest -UseBasicParsing -Uri $base -OutFile $zip -ErrorAction Stop; $ok = $true }
  catch {
    try { & curl.exe -sSL -o $zip $base; if ((Test-Path $zip) -and (Get-Item $zip).Length -gt 1000) { $ok = $true } } catch {}
    if (-not $ok) { Write-Host ('Download failed: ' + $_.Exception.Message) -ForegroundColor Red }
  }
  if (-not $ok) { Write-Host 'No internet or GitHub blocked. Use the USB stick instead (double-click go.cmd).' -ForegroundColor Yellow; return }
  if (Test-Path $dst) { Remove-Item $dst -Recurse -Force -ErrorAction SilentlyContinue }
  New-Item -ItemType Directory -Path $dst -Force | Out-Null
  try { & tar.exe -xf $zip -C $dst 2>$null } catch {}
  if (-not (Get-ChildItem $dst -Recurse -Filter go.ps1 -ErrorAction SilentlyContinue)) {
    try { Expand-Archive -Path $zip -DestinationPath $dst -Force -ErrorAction Stop } catch {
      try { $sh = New-Object -ComObject Shell.Application; $sh.NameSpace($dst).CopyHere($sh.NameSpace($zip).Items(), 20) } catch {}
    }
  }
  Remove-Item $zip -ErrorAction SilentlyContinue
  $go = Get-ChildItem $dst -Recurse -Filter go.ps1 -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $go) { Write-Host 'Could not unpack the kit. Use the USB stick (double-click go.cmd).' -ForegroundColor Red; return }
  Get-ChildItem $dst -Recurse | Unblock-File -ErrorAction SilentlyContinue
  $env:HW_KIT = $go.DirectoryName
  $flag = Join-Path $env:TEMP 'hw-started.flag'
  Remove-Item $flag -ErrorAction SilentlyContinue
  $bootArgs = @(); if ($env:HW_BOOT_ARGS) { $bootArgs = @($env:HW_BOOT_ARGS -split ' ' | Where-Object { $_ }) }
  $pol = 'Bypass'; if ($env:HW_TEST_POLICY) { $pol = $env:HW_TEST_POLICY }
  & powershell.exe -NoProfile -ExecutionPolicy $pol -File $go.FullName @bootArgs
  if (-not (Test-Path $flag)) {
    Write-Host 'Script files are blocked on this PC (policy). Running the kit from memory instead...' -ForegroundColor Yellow
    $sb = [scriptblock]::Create((Get-Content -Raw $go.FullName))
    if ($env:HW_BOOT_ARGS) { Invoke-Expression ('& $sb ' + $env:HW_BOOT_ARGS) } else { & $sb }
  }
  return
}

# ---------- started marker: lets go.cmd / the bootstrap know the script really ran
try { Set-Content -Path (Join-Path $env:TEMP 'hw-started.flag') -Value (Get-Date).ToString('s') -Encoding ascii } catch {}

# ---------- load libraries in memory (works even when execution policy blocks .ps1 files)
function Use-Lib([string]$name) { . ([scriptblock]::Create((Get-Content -Raw (Join-Path (Join-Path $ROOT 'lib') $name)))) }
$ErrorActionPreference = 'Continue'
$langMode = [string]$ExecutionContext.SessionState.LanguageMode
if ($env:HW_TEST_LANGMODE) { $langMode = $env:HW_TEST_LANGMODE }   # test hook: real CLM needs AppLocker/WDAC
if ($langMode -ne 'FullLanguage') {
  Write-Host 'PowerShell is locked down on this machine (Constrained Language Mode).' -ForegroundColor Yellow
  Write-Host 'Running the basic cmd collector instead.' -ForegroundColor Yellow
  & cmd.exe /c (Join-Path $ROOT 'fallback.cmd')
  exit 0
}
. Use-Lib 'common.ps1'
. Use-Lib 'verdict.ps1'
. Use-Lib 'bench.ps1'
. Use-Lib 'manual.ps1'

if (-not $KitRoot) { $KitRoot = $ROOT }
$KitRoot = $KitRoot.TrimEnd('\')
$script:KIT = $ROOT
$script:RUNAUTO = [bool]$Auto
# Assets live next to the ORIGINAL kit (the USB); scripts may run from a TEMP copy.
if (Test-Path (Join-Path $KitRoot 'assets')) { $script:KIT = $KitRoot }
$script:USBROOT = Get-UsbRoot $KitRoot
foreach ($f in 'PROMPT.md', 'stress') { if (-not (Test-Path (Join-Path $script:KIT $f)) -and (Test-Path (Join-Path $ROOT $f))) { $script:KIT = $ROOT } }
if (-not (Test-Path (Join-Path $script:KIT 'assets'))) { $script:ASSETDIR = Join-Path $ROOT 'assets' } else { $script:ASSETDIR = Join-Path $script:KIT 'assets' }
try { $host.UI.RawUI.WindowTitle = 'hw inspection kit' } catch {}

Say ''
Say '==============================================' 'Cyan'
Say "  hw - used machine inspection kit v$script:HW_VERSION" 'Cyan'
Say '==============================================' 'Cyan'
Say 'Nothing is uploaded. Step 1 only READS this machine and saves a report.'
Say 'You choose the tests once, up front; then it runs on its own.'
Say ''
if ($PSVersionTable.PSVersion.Major -lt 5) { Say "PowerShell $($PSVersionTable.PSVersion) is old; some checks may show UNKNOWN." 'Yellow' }

$script:UUID = Try-Get { (Get-CimInstance Win32_ComputerSystemProduct).UUID }

# ---------- clean up after an earlier run that was closed or crashed
Cleanup-Leftovers
Undo-Restore
$crash = Check-PreviousCrash
if ($crash) {
  if ($crash.boot -ne 'no reboot' -and $crash.ac -eq 'on battery') { Say "WARNING: last run, this machine switched off during the $($crash.test) test while ON BATTERY (battery may have run out)." 'Yellow' }
  elseif ($crash.boot -ne 'no reboot') { Say "WARNING: last run, this machine shut down or crashed during the $($crash.test) test (rebooted $($crash.boot))." 'Red' }
  else { Say "Note: last run stopped during the $($crash.test) test (window closed, no reboot)." 'Yellow' }
}

# ---------- where reports go: first folder we can actually write to
$cands = @()
if ($OutRoot) { $cands += $OutRoot }
if ($script:USBROOT) { $cands += (Join-Path $script:USBROOT 'reports') }
$cands += (Join-Path (Get-DesktopDir) 'hw-reports')
$cands += (Join-Path $env:TEMP 'hw-reports')
$script:OUTCANDS = $cands
$outBase = Pick-WritableDir $cands
if (-not $outBase) { Say 'Cannot write a report anywhere (USB, Desktop and TEMP all failed).' 'Red'; & cmd.exe /c (Join-Path $ROOT 'fallback.cmd'); exit 0 }
if ($outBase -ne $cands[0]) { Say "  Reports will be saved in $outBase (first choice was not writable)." 'Yellow' }

# ---------- intake
Say 'INTAKE - type what the seller claims (Enter = skip).' 'Cyan'
$C = [ordered]@{}
$C.label = Ask '  Shop / stall name' 'unnamed'
$C.price = Ask '  Asking price (INR)'
$C.refurb = Ask '  Refurbished unit with warranty? (y/n)' 'n'
if ($C.refurb -eq 'y') { $C.refurb_warranty_months = Ask '  Warranty months offered' }
$C.model = Ask '  Model the seller claims'
$C.cpu = Ask '  CPU the seller claims (e.g. i7-11800H)'
$C.gpu = Ask '  Graphics card the seller claims (e.g. RTX 3060)'
$C.vram_gb = Ask '  Graphics memory GB claimed (e.g. 6)'
$C.ram_gb = Ask '  RAM GB claimed'
$C.ssd_gb = Ask '  Storage GB claimed'
$C.age_years = Ask '  Age in years claimed'
$C.prev_use = Ask '  Previous use claimed (office / gaming / personal)'
if ($ClaimsJson -and (Test-Path $ClaimsJson)) { foreach ($pr in (Get-Content -Raw $ClaimsJson | ConvertFrom-Json).PSObject.Properties) { $C[$pr.Name] = $pr.Value } }
$C.mode = if ($script:USBROOT) { 'USB' } elseif ($env:HW_KIT) { 'download' } else { 'disk' }
if (-not $Use) {
  $Use = 'render'
  $u = Ask '  Main use: 1 Render  2 Local LLM  3 Security labs  4 All' '1'
  switch ($u) { '2' { $Use = 'llm' } '3' { $Use = 'security' } '4' { $Use = 'all' } default { $Use = 'render' } }
}
foreach ($k in 'vram_gb', 'ram_gb', 'ssd_gb', 'age_years') { if ($C[$k]) { $n = [regex]::Match([string]$C[$k], '\d+(\.\d+)?'); $C[$k] = if ($n.Success) { [double]$n.Value } else { '' } } }

# ---------- PLAN: everything is decided here, once. After "Start" nothing is asked until the manual checks.
$cpuSecs = 300; $gpuSecs = 420
if ($Quick) { $cpuSecs = 30; $gpuSecs = 40 }
$cpuMin = [math]::Ceiling($cpuSecs / 60); $gpuMin = [math]::Ceiling($gpuSecs / 60)
$all = @(
  @{ n = 1; k = 'disk'; t = 'Disk speed'; d = 'writes and reads a 4 GB temp file, then deletes it'; lo = 1; hi = 2; risk = 'very low'; packs = @() },
  @{ n = 2; k = 'render'; t = 'Render benchmark'; d = 'encodes a 20 s 1080p test video'; lo = 1; hi = 3; risk = 'low'; packs = @('win-ffmpeg') },
  @{ n = 3; k = 'llm'; t = 'Local AI benchmark'; d = 'runs a small AI model on the graphics card and on the CPU'; lo = 1; hi = 3; risk = 'low'; packs = @('win-llama-vulkan', 'win-llama-cpu', 'model') },
  @{ n = 4; k = 'cpu'; t = 'CPU stress'; d = 'all cores at 100%, watching for heat slow-down'; lo = $cpuMin; hi = $cpuMin + 1; risk = 'medium: an overheating machine may switch off'; packs = @('win-ffmpeg') },
  @{ n = 5; k = 'gpu'; t = 'GPU stress'; d = 'full-screen graphics load in the browser (always last)'; lo = $gpuMin; hi = $gpuMin + 1; risk = 'HIGHEST: a failing graphics card may crash or reboot'; packs = @() }
)
$Tests = @($Tests | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
$list = $all
if ($Tests.Count -gt 0) { $list = @($all | Where-Object { $Tests -contains $_.k }) }
elseif ($script:RUNAUTO) { $list = @() }
$doManual = -not $script:RUNAUTO

function Packs-Needed($chosen) {
  # Download mode only: which packs are missing, and their total size. From the USB stick nothing is ever downloaded.
  $need = @(); $mb = 0
  if ($script:USBROOT) { return @{ packs = @(); mb = 0 } }
  $meta = Load-Json (Join-Path $ROOT 'packs.json')
  $dirOf = @{}; foreach ($kv in $script:PACKS.GetEnumerator()) { $dirOf[$kv.Value] = $kv.Key }
  foreach ($pk in @($chosen | ForEach-Object { $_.packs } | Sort-Object -Unique)) {
    if (-not $pk) { continue }
    if (Test-Path (Join-Path $script:ASSETDIR $dirOf[$pk])) { continue }
    $need += $pk
    if ($meta -and $meta.$pk) { $mb += [double]$meta.$pk.size / 1MB }
  }
  return @{ packs = $need; mb = [math]::Round($mb) }
}

if (-not $script:RUNAUTO) {
  Say ''
  Say '==============================================' 'Cyan'
  Say '  THE PLAN - read this once, then press Start' 'Cyan'
  Say '==============================================' 'Cyan'
  Say '  Step 1 - read the machine (about 1 min, read-only, cannot break anything).'
  Say '           Windows asks for admin right after Start: click Yes (the seller may type the password).'
  Say '           The report is SAVED before any test runs, and again after every test.'
  Say '  Step 2 - load tests, one after another, without stopping:'
  foreach ($t in $all) { Say ("    {0}. {1,-20} {2}-{3} min  {4}. Crash risk: {5}" -f $t.n, $t.t, $t.lo, $t.hi, $t.d, $t.risk) }
  Say '  Step 3 - manual checks at the end (screen, keyboard, ports, sticker): you answer y/n.'
  Say ''
  Say '  Before you start:' 'Yellow'
  Say '   - Nothing is installed or uploaded. Temp files are deleted after each test.'
  Say '   - Plug in the charger and keep the lid open. Do not use the machine during the tests.'
  Say '   - Sleep is turned off during the tests and put back afterwards.'
  Say '   - Tests 4 and 5 run the machine hot. A healthy machine is fine. A weak one may switch off:'
  Say '     that is a finding, not damage. Run the kit again afterwards and it reports the crash.'
  Say '   - The GPU test fills the screen. Do not close it; it ends on its own.'
  Say '   - To stop early: close this window. Running the kit again cleans up and restores settings.'
  Say ''
  while ($true) {
    $a = Ask '  Which tests? Enter = all 5 | numbers = only those (e.g. 1,2,3) | 0 = no load tests' ''
    if (-not $a) { $list = $all; break }
    if ($a -eq '0') { $list = @(); break }
    $nums = @($a -split '[ ,;]+' | Where-Object { $_ -match '^[1-5]$' } | ForEach-Object { [int]$_ })
    if ($nums.Count -gt 0) { $list = @($all | Where-Object { $nums -contains $_.n }); break }
    Say '  Type Enter, 0, or numbers from 1 to 5.' 'Yellow'
  }
  $mq = Ask '  Manual checks at the end? (y/n)' 'y'
  $doManual = ($mq -ne 'n')
  $dl = Packs-Needed $list
  $lo = 1; $hi = 2; foreach ($t in $list) { $lo += $t.lo; $hi += $t.hi }
  if ($script:USBROOT -and $list.Count) { $lo += 1; $hi += 2 }   # copying tools from the stick
  Say ''
  Say '  You chose:' 'Cyan'
  Say ('    Load tests: ' + $(if ($list.Count) { ($list | ForEach-Object { $_.t }) -join ', ' } else { 'none (read-only check)' }))
  Say ('    Manual checks at the end: ' + $(if ($doManual) { 'yes (about 5 min)' } else { 'no' }))
  if ($dl.packs.Count) { Say ("    Downloads first: $($dl.mb) MB from GitHub (" + ($dl.packs -join ', ') + '). Each file is checksum-verified.') 'Yellow' }
  elseif ($script:USBROOT) { Say '    Downloads: none (everything is on the USB stick).' }
  Say ("    Time: about $lo-$hi min" + $(if ($dl.mb) { ' plus the download' } else { '' }) + $(if ($doManual) { ', then the manual checks' } else { '' }) + '.') 'Green'
  Say ('    Expected finish: around ' + (Get-Date).AddMinutes($hi).ToString('HH:mm') + '. After Start, the only click is the admin prompt.') 'Green'
  $go = Ask '  Start? (Enter = yes, n = cancel)' 'y'
  if ($go -eq 'n') { Say 'Cancelled. Nothing was changed.' 'Yellow'; if ($PSScriptRoot) { exit 0 } else { return } }
  $script:PREAPPROVED = $true
}

# ---------- PHASE A
Say ''
Say 'PHASE A - reading this machine (about 1 minute, nothing can break).' 'Cyan'
[void](Asset 'win\smartctl\smartctl.exe' -Quiet)   # tiny; fetched automatically in download mode
$R = Run-Collector -Elevate:(-not $NoElevate -and -not $script:RUNAUTO) -NoRedact:$NoRedact
if (-not $R) { Say 'The collector failed completely. Running the basic cmd collector.' 'Red'; & cmd.exe /c (Join-Path $ROOT 'fallback.cmd'); exit 0 }

$sys = [string]$R.id.serials.system; if (IsUnk $sys) { $sys = 'UNKNOWN' }
$tail = if ($sys.Length -gt 4) { $sys.Substring($sys.Length - 4) } else { $sys }
$name = 'hw-' + (Safe-Name $R.id.maker) + '-' + (Safe-Name $R.id.model) + '-' + (Safe-Name $tail) + '-' + (Get-Date).ToString('yyyyMMdd-HHmm')
$script:REPORTNAME = $name
$script:REPORTDIR = Join-Path $outBase $name
New-Item -ItemType Directory -Path $script:REPORTDIR -Force -ErrorAction SilentlyContinue | Out-Null

$B = [ordered]@{}
if ($crash -and $crash.boot -ne 'no reboot') {
  $lv = if ($crash.ac -eq 'on battery') { 'AMBER' } else { 'RED' }
  $B[$crash.test] = @{ status = 'CRASHED'; level = $lv; summary = "machine switched off during the $($crash.test) test on the previous run ($($crash.at), power: $($crash.ac))" }
}
$M = @{}

function Save-All([string]$stage) {
  $V = Get-Verdict $R $C $B $M $Use
  $md = Render-Report $R $C $B $M $V $script:KIT
  $json = [ordered]@{ raw = $R; claims = $C; bench = $B; manual = $M; verdict = $V; stage = $stage } | ConvertTo-Json -Depth 8
  # Save; if the folder vanished (USB pulled, disk full), move to the next writable folder and retry.
  foreach ($attempt in 1..4) {
    try {
      if (-not (Test-Path $script:REPORTDIR)) { New-Item -ItemType Directory -Path $script:REPORTDIR -Force -ErrorAction Stop | Out-Null }
      Write-Text-Strict (Join-Path $script:REPORTDIR 'REPORT.md') $md
      Write-Text-Strict (Join-Path $script:REPORTDIR 'raw.json') $json
      return $V
    } catch {
      $next = Pick-WritableDir @($script:OUTCANDS | Where-Object { $script:REPORTDIR -notlike ($_ + '*') })
      if (-not $next) { break }
      Say "  Could not save to $($script:REPORTDIR); saving to $next instead." 'Yellow'
      $script:OUTCANDS = @($script:OUTCANDS | Where-Object { $script:REPORTDIR -notlike ($_ + '*') })
      $script:REPORTDIR = Join-Path $next $script:REPORTNAME
    }
  }
  Say '  WARNING: report could not be saved anywhere. Take a photo of this screen.' 'Red'
  return $V
}

$V = Save-All 'phase-a'
Say ''
Say "Report saved: $($script:REPORTDIR)\REPORT.md" 'Green'
Show-Verdict $V

# ---------- PHASE B (no questions: the plan above was confirmed)
if ($list.Count -gt 0) {
  Say ''
  Say 'PHASE B - load tests, running one after another. The report above is already saved.' 'Cyan'
  if ($R.env.ac -eq 'on battery') { Say '  On battery: plug in the charger now (tests on battery are slower and unfair).' 'Yellow' }
  if ($R.env.sac -eq 'on') { Say '  Smart App Control is ON: Windows may block the benchmark tools.' 'Yellow' }
  $dl = Packs-Needed $list
  foreach ($pk in $dl.packs) { [void](Fetch-Pack $pk) }
  $slept = Block-Sleep
  if (-not $slept) { Say '  Could not stop this PC from sleeping; touch the touchpad now and then during long tests.' 'DarkGray' }
  $i = 0
  foreach ($t in $list) {
    $i++
    $left = 0; foreach ($u in @($list | Select-Object -Skip ($i - 1))) { $left += $u.hi }
    Say ''
    Say ("  [$i/$($list.Count)] " + $t.t + ': ' + $t.d) 'White'
    Say ("    about $($t.lo)-$($t.hi) min; at most ~$left min of tests left (finish by ~" + (Get-Date).AddMinutes($left).ToString('HH:mm') + ')') 'DarkGray'
    Heartbeat $t.k
    $res = $null
    try {
      switch ($t.k) {
        'disk' { $res = Test-Disk }
        'render' { $res = Test-Render }
        'llm' { $res = Test-LLM $R }
        'cpu' { $res = Test-CPU $cpuSecs }
        'gpu' { $res = Test-GPU $R $gpuSecs }
      }
    } catch { $res = @{ status = 'error'; level = 'INCOMPLETE'; summary = 'test error: ' + (Clean $_.Exception.Message 100) } }
    if (-not $res) { $res = @{ status = 'error'; level = 'INCOMPLETE'; summary = 'test returned nothing' } }
    $B[$t.k] = $res
    Heartbeat 'between'
    $col = @{ 'GREEN' = 'Green'; 'AMBER' = 'Yellow'; 'RED' = 'Red'; 'INCOMPLETE' = 'Magenta'; 'INFO' = 'Gray' }[$res.level]
    if (-not $col) { $col = 'Gray' }
    Say ("    -> " + $res.summary) $col
    $V = Save-All ('phase-b-' + $t.k)
  }
  Undo-Restore
}
Heartbeat 'done'

# ---------- PHASE C
if ($doManual) {
  Say ''
  Say 'PHASE C - manual checks (you answer each one).' 'Cyan'
  $M = Run-Manual $R $M
}

$V = Save-All 'final'
Show-Verdict $V
Say "Full report: $($script:REPORTDIR)\REPORT.md" 'Green'
Say 'Send REPORT.md to Claude (copy the reports folder to your phone).'
if (-not $script:USBROOT) { Say 'Tip: if you joined this PC to your phone hotspot, forget that Wi-Fi network before leaving.' 'DarkGray' }
if (-not $script:RUNAUTO -and -not $env:HW_TEST_ANSWERS) { [void](Read-Host 'Press Enter to close') }
if ($PSScriptRoot) { exit 0 }
