param([switch]$Headless)
$ErrorActionPreference='Stop'
$w=(Resolve-Path "$PSScriptRoot/../../../windows/work/mobile").Path
$env:ANDROID_HOME="$w/sdk"
$env:ANDROID_SDK_ROOT=$env:ANDROID_HOME
$env:ANDROID_AVD_HOME="$w/avd"
$env:Path="$w/sdk/platform-tools;$w/sdk/emulator;$env:Path"
adb start-server
$options=@("-avd","QingPan","-port","5580","-no-snapshot","-no-audio","-gpu","swiftshader","-no-boot-anim","-no-metrics")
if($Headless){$options+="-no-window"}
$apk=Join-Path (Resolve-Path "$PSScriptRoot/../../..").Path 'dist/QingPan-Android-test.apk'
$serial='emulator-5580'
$adb="$w/sdk/platform-tools/adb.exe"
if((& $adb devices) -match "^$serial\s"){throw "Port 5580 already in use. Close the running emulator first."}
$process=Start-Process -FilePath "$w/sdk/emulator/emulator.exe" -ArgumentList $options -WindowStyle Hidden -PassThru
try {
    for($i=0;$i -lt 120;$i++){
        if($process.HasExited){throw 'Emulator stopped during startup'}
        if(((& $adb devices) -match "^$serial\s+device") -and ((& $adb -s $serial shell getprop sys.boot_completed) -match '^1')){break}
        Start-Sleep -Seconds 2
    }
    if($i -eq 120 -or ((& $adb -s $serial emu avd name) -notcontains 'QingPan')){throw 'Cannot verify QingPan AVD'}
    if((Test-Path $apk) -and ((& $adb -s $serial shell pm list packages com.qingpan.client) -notcontains 'package:com.qingpan.client')){
        & $adb -s $serial install --no-incremental $apk
        if($LASTEXITCODE){throw 'Failed to install client APK'}
    }
    if(!$Headless){
        & $adb -s $serial shell wm dismiss-keyguard
        & $adb -s $serial shell am start -W -n com.qingpan.client/.MainActivity
    }
    Write-Output 'QingPan emulator ready'
} finally { $process.WaitForExit() }

