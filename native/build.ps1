param([switch]$Development)
$ErrorActionPreference='Stop'
Set-Location (Split-Path $PSScriptRoot)
$work="$pwd\windows\work"
if(Test-Path "$work\sdkfull\dotnet.exe"){$env:DOTNET_ROOT="$work\sdkfull";$env:Path="$env:DOTNET_ROOT;$env:Path"}
$root=Split-Path (Get-Command dotnet.exe).Source
$stage="$work\native-$([Guid]::NewGuid().ToString('N'))"
$payload="$stage.zip"
New-Item -ItemType Directory -Force $stage,"$stage\dotnet\host\fxr",dist|Out-Null
if(!(Test-Path 'node_modules/@noble/hashes/sha2.js')){throw 'Restore mobile static dependencies with npm ci first.'}
$opts=@()
if(Test-Path "$work\packages\microsoft.data.sqlite.core.10.0.0.nupkg"){$opts=@('--source',"$work\packages")}
dotnet publish native -c Release -o $stage -p:AppHostRelativeDotNet=dotnet @opts
if($LASTEXITCODE){throw 'Publish failed'}
$version=(Get-ChildItem "$root\host\fxr" -Directory -Filter '10.0.*'|Sort-Object {[version]$_.Name} -Descending|Select-Object -First 1).Name
Copy-Item "$root\host\fxr\$version" "$stage\dotnet\host\fxr" -Recurse
foreach($name in 'Microsoft.AspNetCore.App','Microsoft.WindowsDesktop.App','Microsoft.NETCore.App'){
 New-Item -ItemType Directory "$stage\dotnet\shared\$name" -Force|Out-Null
 Copy-Item "$root\shared\$name\$version" "$stage\dotnet\shared\$name" -Recurse
}
Copy-Item "$root\LICENSE.txt","$root\ThirdPartyNotices.txt" "$stage\dotnet"
$check=Start-Process "$stage\QingPan.exe" -ArgumentList '--verify' -WindowStyle Hidden -PassThru
if(!$check.WaitForExit(30000) -or $check.ExitCode){throw "Verification failed $stage"}
$csc="$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$base=@('/nologo','/optimize+','/target:winexe','/platform:x64','/codepage:65001','/r:System.Windows.Forms.dll','/r:System.Drawing.dll','/r:System.IO.Compression.dll','/r:System.IO.Compression.FileSystem.dll','/r:Microsoft.CSharp.dll')
if(Test-Path "$work\icon.ico"){$base+="/win32icon:$work\icon.ico"}
& $csc @base "/out:$stage\Uninstall.exe" native\Setup.cs
if($LASTEXITCODE){throw 'Uninstaller compile failed'}
[IO.Compression.ZipFile]::CreateFromDirectory($stage,$payload,[IO.Compression.CompressionLevel]::Fastest,$false)
$installer=if($Development){"$pwd\dist\QingPan-Native-3.0-dev-Setup.exe"}else{"$pwd\dist\QingPan-Native-Setup.exe"}
& $csc @base "/resource:$payload,runtime.zip" "/out:$installer" native\Setup.cs
if($LASTEXITCODE){throw 'Installer compile failed'}
Get-Item $installer | Format-Table FullName,Length
