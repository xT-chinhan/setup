# compute-sched (Windows) — cài đặt việc nền chạy GPU/CPU khi máy rảnh (Kryptex).
# Chạy (mở PowerShell, dán nguyên dòng — tự xin quyền Administrator một lần):
#   Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -Command "$env:COMPUTE_SCHED_URL=''<url>''; irm $env:COMPUTE_SCHED_URL/install.ps1 | iex"'
$ErrorActionPreference = 'Stop'

$BaseUrl = $env:COMPUTE_SCHED_URL
if (-not $BaseUrl) { Write-Host "Thiếu COMPUTE_SCHED_URL (địa chỉ nơi tải install.ps1). Dừng lại."; exit 1 }
$Tag = if ($env:WORKER_TAG) { $env:WORKER_TAG } else { $env:COMPUTERNAME }
$KryptexUser = if ($env:KRYPTEX_USER) { $env:KRYPTEX_USER } else { 'krxYZDGZ8P' }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Cần quyền Administrator. Hãy chạy lại bằng dòng lệnh có 'Start-Process -Verb RunAs' (xem đầu file này)."
    exit 1
}

Write-Host "== compute-sched: cài cho máy '$Tag', tài khoản Kryptex $KryptexUser"
$Base = Join-Path $env:USERPROFILE '.compute-sched'
$Bin = Join-Path $Base 'bin'
$Data = Join-Path $Base 'data'
New-Item -ItemType Directory -Force -Path $Bin, $Data | Out-Null

Invoke-WebRequest "$BaseUrl/monitor.ps1" -OutFile (Join-Path $Base 'monitor.ps1')
Invoke-WebRequest "$BaseUrl/README.md" -OutFile (Join-Path $Base 'README.md')

# ---------- xmrig (CPU, Monero -> Kryptex) — bản Windows chính thức, kiểm tra SHA256 (và chữ ký GPG nếu máy có gpg) ----------
$xmrigExe = Get-ChildItem -Path $Bin -Recurse -Filter 'xmrig.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $xmrigExe) {
    Write-Host "-- tải xmrig…"
    $ver = '6.27.0'
    $tmp = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp "xmrig-$ver-windows-x64.zip"
    Invoke-WebRequest "https://github.com/xmrig/xmrig/releases/download/v$ver/xmrig-$ver-windows-x64.zip" -OutFile $zip
    Invoke-WebRequest "https://github.com/xmrig/xmrig/releases/download/v$ver/SHA256SUMS" -OutFile (Join-Path $tmp 'SHA256SUMS')

    $expected = (Get-Content (Join-Path $tmp 'SHA256SUMS') | Where-Object { $_ -match "xmrig-$ver-windows-x64\.zip" }) -split '\s+' | Select-Object -First 1
    $actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if ($expected -ne $actual) { Write-Host "SHA256 xmrig KHÔNG khớp. Dừng lại, không cài."; exit 1 }

    if (Get-Command gpg -ErrorAction SilentlyContinue) {
        Invoke-WebRequest "https://github.com/xmrig/xmrig/releases/download/v$ver/SHA256SUMS.sig" -OutFile (Join-Path $tmp 'SHA256SUMS.sig')
        Invoke-WebRequest 'https://raw.githubusercontent.com/xmrig/xmrig/master/doc/gpg_keys/xmrig.asc' -OutFile (Join-Path $tmp 'xmrig-key.asc')
        $env:GNUPGHOME = Join-Path $tmp 'gnupg'
        gpg --batch --import (Join-Path $tmp 'xmrig-key.asc') 2>$null | Out-Null
        $verify = gpg --batch --verify (Join-Path $tmp 'SHA256SUMS.sig') (Join-Path $tmp 'SHA256SUMS') 2>&1
        if ($verify -notmatch 'Good signature') { Write-Host "Chữ ký xmrig KHÔNG hợp lệ. Dừng lại, không cài."; exit 1 }
        Write-Host "   xmrig $ver: SHA256 khớp, chữ ký GPG hợp lệ."
    } else {
        Write-Host "   xmrig $ver: SHA256 khớp (không có gpg trên máy để kiểm tra thêm chữ ký)."
    }
    Expand-Archive -Path $zip -DestinationPath (Join-Path $Bin "xmrig-$ver") -Force
    Remove-Item -Recurse -Force $tmp
}

# ---------- SRBMiner-MULTI (GPU, Pearl -> Kryptex) — luôn cài, tự dò card lúc chạy ----------
$gpuMinerOk = $false
$srbDir = Join-Path $Bin 'srbminer'
if (Test-Path $srbDir) {
    $gpuMinerOk = $true
} else {
    Write-Host "-- tải SRBMiner-MULTI (đào GPU)…"
    $rel = Invoke-RestMethod 'https://api.github.com/repos/doktor83/SRBMiner-Multi/releases/latest'
    $sver = $rel.tag_name
    $tmp = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp "SRBMiner-Multi-$sver-win64.zip"
    $fname = "SRBMiner-Multi-$($sver.Replace('.','-'))-win64"
    Invoke-WebRequest "https://github.com/doktor83/SRBMiner-Multi/releases/download/$sver/$fname.zip" -OutFile $zip
    Invoke-WebRequest "https://github.com/doktor83/SRBMiner-Multi/releases/download/$sver/$fname.md5" -OutFile (Join-Path $tmp 'srb.md5')
    $expected = (Get-Content (Join-Path $tmp 'srb.md5')) -split '\s+' | Select-Object -First 1
    $actual = (Get-FileHash $zip -Algorithm MD5).Hash.ToLower()
    if ($expected.ToLower() -ne $actual) {
        Write-Host "MD5 SRBMiner-MULTI KHÔNG khớp. Dừng lại, không cài phần GPU (CPU vẫn chạy)."
    } else {
        Expand-Archive -Path $zip -DestinationPath $srbDir -Force
        Write-Host "   SRBMiner-MULTI $sver: MD5 khớp."
        $gpuMinerOk = $true
    }
    Remove-Item -Recurse -Force $tmp
}

# ---------- mức công suất GPU "Khá mạnh" (chỉ NVIDIA; card khác bỏ qua, vẫn đào ở xung mặc định) ----------
$gpuPlMid = $null; $gpuPlMax = $null
$nvidiaSmi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($nvidiaSmi) {
    try {
        $q = & nvidia-smi.exe -q -d POWER 2>$null
        $minLine = $q | Where-Object { $_ -match 'Min Power Limit\s*:\s*([\d.]+)' } | Select-Object -First 1
        $maxLine = $q | Where-Object { $_ -match 'Max Power Limit\s*:\s*([\d.]+)' } | Select-Object -First 1
        if ($minLine -match '([\d.]+)\s*W' ) { $mn = [double]$Matches[1] }
        if ($maxLine -match '([\d.]+)\s*W' ) { $mx = [double]$Matches[1] }
        if ($mn -and $mx -and $mx -gt $mn) {
            $gpuPlMid = [int]($mn + ($mx - $mn) * 0.75)   # "Khá mạnh": 75% khoảng công suất
            $gpuPlMax = [int]$mx
            Write-Host "-- GPU NVIDIA: công suất $mn-$mx W, đặt mức đào ở $gpuPlMid W"
        }
    } catch {}
}

@{ WorkerTag = $Tag; KryptexUser = $KryptexUser; GpuPlMid = $gpuPlMid; GpuPlMax = $gpuPlMax } |
    ConvertTo-Json | Set-Content -Path (Join-Path $Base 'config.json') -Encoding utf8

# ---------- tự chạy khi đăng nhập (chạy ở quyền cao để chỉnh được công suất GPU, không cần nhập mật khẩu lưu sẵn) ----------
$taskName = 'compute-sched'
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Base\monitor.ps1`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings | Out-Null
Start-ScheduledTask -TaskName $taskName

Write-Host ""
Write-Host "== Xong. Máy '$Tag':"
Write-Host "   CPU: luôn chạy (Monero -> Kryptex)."
if ($gpuMinerOk) {
    Write-Host "   GPU: đã cài; SRBMiner-MULTI tự dò card lúc chạy."
    if ($gpuPlMid) { Write-Host "   Công suất GPU: đặt ở mức 'Khá mạnh' khi đang đào, tự trả về mặc định khi nhường máy." }
} else {
    Write-Host "   GPU: chưa cài được (xem thông báo ở trên). Chỉ CPU chạy, không ảnh hưởng gì."
}
Write-Host "   Việc nền tự chạy lại mỗi lần bạn đăng nhập Windows (Task Scheduler: '$taskName')."
Write-Host "   Xem nhật ký: Get-Content `"$Base\data\monitor.log`" -Wait"
