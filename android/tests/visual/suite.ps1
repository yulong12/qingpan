param([switch]$KeepRunning)
$ErrorActionPreference="Stop"
$root=(Resolve-Path "$PSScriptRoot/../../..").Path
$w="$root/windows/work/mobile"
$adb="$w/sdk/platform-tools/adb.exe"
$serial='emulator-5580'
$owned=$false
& $adb start-server
if(!((& $adb devices) -match "^$serial\s")){
    $owned=$true
    $shell=(Get-Process -Id $PID).Path
    Start-Process -FilePath $shell -ArgumentList "-NoProfile -File `"$PSScriptRoot/start.ps1`" -Headless" -WindowStyle Hidden -RedirectStandardOutput "$w/visual-emulator.log" -RedirectStandardError "$w/visual-emulator-errors.log"
}
$ready=$false
for($n=0;$n -lt 120;$n++){
    if(((& $adb devices) -match "^$serial\s+device") -and ((& $adb -s $serial shell getprop sys.boot_completed) -match '^1')){
        $ready=$true;break
    }
    Start-Sleep -Seconds 2
}
if(!$ready -or ((& $adb -s $serial emu avd name) -notcontains 'QingPan')){throw "QingPan emulator not ready"}
try{
    foreach($key in 'window_animation_scale','transition_animation_scale','animator_duration_scale'){
        & $adb -s $serial shell settings put global $key 0
    }
    foreach($profile in 'landscape','largeText','small','tablet','dark','phone'){
        & "$PSScriptRoot/run.ps1" -Profile $profile -Full -SkipBuild:($profile -ne 'landscape')
    }
    python "$PSScriptRoot/report.py"
    if($LASTEXITCODE){throw 'Report generation failed'}
    Write-Output "$root/dist/android-visual/index.html"
} finally {
    & $adb -s $serial shell am force-stop com.qingpan.visual
    & $adb -s $serial shell wm size reset
    & $adb -s $serial shell wm density reset
    & $adb -s $serial shell cmd uimode night no
    & $adb -s $serial shell settings put system font_scale 1.0
    foreach($key in 'window_animation_scale','transition_animation_scale','animator_duration_scale'){
        & $adb -s $serial shell settings put global $key 1
    }
    if($owned -and !$KeepRunning){
        & $adb -s $serial shell sync
        & $adb -s $serial shell reboot -p
    }
}
