$ErrorActionPreference='Continue'
$os = Get-CimInstance Win32_OperatingSystem
Write-Output "OS=$($os.Caption) VERSION=$($os.Version) BUILD=$($os.BuildNumber)"
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select-Object ProductName,CurrentBuildNumber,DisplayVersion | Format-List
$dir = Join-Path $PWD 'ci-probes'
Write-Output "PROBE_DIR=$dir"
$reg = Start-Process regsvr32.exe -ArgumentList @('/s', "$dir\crossdesk_vcam_dshow.dll") -Wait -PassThru
Write-Output "REG_EXIT=$($reg.ExitCode)"
$hostOut = Join-Path $PWD 'host_probe.out'
$hostErr = Join-Path $PWD 'host_probe.err'
$hp = Start-Process -FilePath "$dir\vcam_host_unforced_probe.exe" -ArgumentList @('25') -RedirectStandardOutput $hostOut -RedirectStandardError $hostErr -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 1500
$consumerOut = & "$dir\dshow_external_probe.exe" "$dir\crossdesk_vcam_dshow.dll" 2>&1
$consumerExit = $LASTEXITCODE
$consumerOut | Select-Object -Last 22
Write-Output "CONSUMER_EXIT=$consumerExit"
Wait-Process -Id $hp.Id -Timeout 30 -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
Write-Output '--- host probe stdout ---'
if (Test-Path $hostOut) { Get-Content $hostOut }
if (Test-Path $hostErr) { Get-Content $hostErr | Select-Object -Last 5 }
$hostText = if (Test-Path $hostOut) { Get-Content $hostOut -Raw } else { '' }
$consumerText = ($consumerOut | Out-String)
Start-Process regsvr32.exe -ArgumentList @('/u','/s', "$dir\crossdesk_vcam_dshow.dll") -Wait
if ($hostText -match 'PLATFORM_AVAILABLE=1' -and $hostText -match 'OPEN_OK' -and $consumerText -match 'DSHOW_PROBE_PASS' -and $consumerExit -eq 0) {
  Write-Output 'REAL_WIN10_PATH_PASS'; exit 0
}
Write-Output 'REAL_WIN10_PATH_FAIL'; exit 1
