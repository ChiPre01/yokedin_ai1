# Stops only the Chrome processes this test harness started (named profiles),
# never the user's own browser windows.
$targets = Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object {
  $_.CommandLine -and ($_.CommandLine -like '*studio_cdp_profile*' -or $_.CommandLine -like '*yoked_in\tool\profile*')
}
foreach ($p in $targets) {
  Write-Output ("stopping " + $p.ProcessId)
  Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
Write-Output ("stopped " + @($targets).Count)
