
[CmdletBinding(SupportsShouldProcess=$true,ConfirmImpact='High')]
param(
    [Parameter(Mandatory=$true)][string]$Directory,
    [ValidateSet('Status','Encrypt','Decrypt')][string]$Action='Status'
)
$ErrorActionPreference='Stop'
$root=Get-Item -LiteralPath $Directory
if (!$root.PSIsContainer -or !$root.Parent -or $root.FullName.StartsWith('\\')) { throw 'Select a local drive data folder.' }
$isDrive=(Test-Path -LiteralPath (Join-Path $root.FullName 'drive.db')) -or (Test-Path -LiteralPath (Join-Path $root.FullName '.drive-id'))
if (!$isDrive -or !(Test-Path -LiteralPath (Join-Path $root.FullName 'files'))) { throw 'Not a QingPan data folder.' }
if ($root.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Links are not supported.'}
if ($Action -eq 'Status') {
    Get-Item -LiteralPath $root.FullName | Select-Object FullName,Attributes
    Get-ChildItem -LiteralPath $root.FullName -Force | Select-Object Name,Attributes
    exit
}
if (Get-ChildItem -LiteralPath $root.FullName -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1) {throw 'Links are not supported.'}
if ($PSCmdlet.ShouldProcess($root.FullName,"$Action using EFS. Stop QingPan and back up data and the Windows EFS key before changing storage.")) {
    $mode=if($Action -eq 'Encrypt'){'/e'}else{'/d'}
    & cipher.exe $mode /b /h $root.FullName
    if($LASTEXITCODE){throw 'Could not change folder encryption.'}
    & cipher.exe $mode /b /h "/s:$($root.FullName)"
    if($LASTEXITCODE){throw 'EFS operation incomplete. Inspect output.'}
}

