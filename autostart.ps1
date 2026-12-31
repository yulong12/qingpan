
param([switch]$Remove)
$ErrorActionPreference = "Stop"
$startup = [Environment]::GetFolderPath("Startup")
$link = Join-Path $startup "QingPan-Drive.lnk"
if ($Remove) {
    if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link }
    exit
}
$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
$shortcut.TargetPath = (Get-Command node.exe).Source
$shortcut.WorkingDirectory = $PSScriptRoot
$shortcut.Arguments = '--env-file-if-exists=.env server.js'
$shortcut.WindowStyle = 7
$shortcut.Save()
Write-Output $link

