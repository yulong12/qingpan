
$ErrorActionPreference='Stop'
Set-Location -LiteralPath (Split-Path $PSScriptRoot)
$work=Join-Path $PSScriptRoot 'work'
$stage=Join-Path $work ('stage-'+[guid]::NewGuid().ToString('N'))
$runtime=Join-Path $stage 'runtime'
New-Item -ItemType Directory -Path $runtime,dist -Force | Out-Null
$version='1.0.2903.40'
$package=Join-Path $work 'sdk.zip'
if(!(Test-Path $package)){
 Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg" -OutFile $package
}
if((Get-FileHash $package).Hash -ne 'EF128016DD1E51C59178C827ED5B8AA3322C57AFA8675D930F8109505542AD74'){throw 'Unexpected WebView2 package checksum'}
$sdk=Join-Path $work 'sdk'
if(!(Test-Path "$sdk/lib/net462/Microsoft.Web.WebView2.Core.dll")){Expand-Archive $package $sdk -Force}
Copy-Item "$sdk/lib/net462/Microsoft.Web.WebView2.Core.dll","$sdk/lib/net462/Microsoft.Web.WebView2.WinForms.dll","$sdk/runtimes/win-x64/native/WebView2Loader.dll","$sdk/LICENSE.txt","$sdk/NOTICE.txt" -Destination $stage
Add-Type -AssemblyName System.Drawing
$icon=Join-Path $work 'icon.ico'
$source=[Drawing.Image]::FromFile("$pwd/public/icon.png")
$image=[Drawing.Bitmap]::new($source,64,64)
$file=[IO.File]::Create($icon)
[Drawing.Icon]::FromHandle($image.GetHicon()).Save($file)
$file.Dispose();$image.Dispose();$source.Dispose()
$csc="$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$base=@('/nologo','/optimize+','/target:winexe','/platform:x64','/codepage:65001',"/win32icon:$icon",'/r:System.Windows.Forms.dll','/r:System.Drawing.dll','/r:System.Web.Extensions.dll','/r:System.IO.Compression.dll','/r:System.IO.Compression.FileSystem.dll','/r:Microsoft.CSharp.dll')
Copy-Item windows/QingPan.exe.config -Destination $stage
& $csc @base "/win32manifest:$PSScriptRoot\Client.manifest" "/r:$stage/Microsoft.Web.WebView2.Core.dll" "/r:$stage/Microsoft.Web.WebView2.WinForms.dll" "/out:$stage/QingPan.exe" windows\Client.cs
if($LASTEXITCODE){throw 'Client compile failed'}
& $csc @base "/out:$stage/Uninstall.exe" windows\Setup.cs
if($LASTEXITCODE){throw 'Uninstaller compile failed'}
Copy-Item -LiteralPath (Get-Command node.exe).Source -Destination "$runtime/node.exe"
Copy-Item -Path public -Destination $runtime -Recurse
Copy-Item -Path *.js,package.json,package-lock.json -Destination $runtime
$deps=(npm.cmd ls --all --omit=dev --parseable)
if($LASTEXITCODE){throw 'Install production npm dependencies before packaging'}
foreach($dir in $deps){
 if(!$dir.StartsWith("$pwd\node_modules\")){continue}
 $path=$dir.Substring("$pwd\".Length)
 if($path -match '\\node_modules\\'){continue}
 $dest=Join-Path $runtime $path
 New-Item -ItemType Directory -Path (Split-Path $dest) -Force | Out-Null
 Copy-Item -LiteralPath $dir -Destination $dest -Recurse
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$payload=Join-Path $work 'runtime.zip'
if(Test-Path $payload){Remove-Item -LiteralPath $payload}
[IO.Compression.ZipFile]::CreateFromDirectory($stage,$payload,[IO.Compression.CompressionLevel]::Fastest,$false)
& $csc @base "/resource:$payload,runtime.zip" "/out:$pwd\dist\QingPan-Setup.exe" windows\Setup.cs
if($LASTEXITCODE){throw 'Installer compile failed'}
Get-Item dist/QingPan-Setup.exe | Format-Table FullName,Length


