param([ValidateSet("phone","small","tablet","dark","landscape","largeText")][string]$Profile="phone",[switch]$SkipBuild,[switch]$Full,[switch]$Isolated)
$ErrorActionPreference="Stop"
$root=(Resolve-Path "$PSScriptRoot/../../..").Path
$w="$root/windows/work/mobile"
$adb="$w/sdk/platform-tools/adb.exe"
$serial=if($Isolated){"emulator-5582"}else{"emulator-5580"}
function Invoke-VisualAdb {
    & $adb -s $serial @args
    if($LASTEXITCODE){throw "ADB command failed: $args"}
}
if(!(Test-Path "$w/fixtures/sample.mp4")){
    $env:PYTHONPATH="$w/ffmpeg;$w/vizlibs"
    python "$PSScriptRoot/fixtures.py" "$w/fixtures"
    if($LASTEXITCODE){throw "fixture generation failed"}
}
if(!$SkipBuild){ & "$PSScriptRoot/build.ps1" }
$avd=Invoke-VisualAdb emu avd name
$expected=if($Isolated){"QingPan3"}else{"QingPan"}
if($avd -notcontains $expected){throw "Expected $expected on $serial"}
$size,$dpi,$night,$font=switch($Profile){
    small {"720x1600";360;"no";"1.0"}
    dark {"1080x2400";420;"yes";"1.0"}
    tablet {"1600x2560";320;"no";"1.0"}
    landscape {"1600x720";360;"no";"1.0"}
    largeText {"1080x2400";420;"no";"1.35"}
    default {"1080x2400";420;"no";"1.0"}
}
Invoke-VisualAdb install --no-incremental -r -t "$w/visual.apk"
Invoke-VisualAdb shell pm clear com.qingpan.visual
Invoke-VisualAdb shell wm size $size
Invoke-VisualAdb shell wm density $dpi
Invoke-VisualAdb shell cmd uimode night $night
Invoke-VisualAdb shell settings put system font_scale $font
Invoke-VisualAdb shell input keyevent KEYCODE_WAKEUP
Invoke-VisualAdb shell wm dismiss-keyguard
Start-Sleep -Seconds 1
$mode=if($Profile -eq 'phone'){'extended'}elseif($Full){'full'}else{'short'}
$log=Invoke-VisualAdb shell am instrument -w -r -e mode $mode com.qingpan.visual/com.qingpan.client.VisualTest
$log
$reportName=if($mode -ne 'short'){'android-visual'}else{'android-visual-quick'}
if($Isolated){$reportName="android-3"}
$out="$root/dist/$reportName/$Profile"
New-Item -ItemType Directory -Force $out|Out-Null
$log|Set-Content "$out/test.log" -Encoding utf8
Invoke-VisualAdb pull /sdcard/Android/data/com.qingpan.visual/files/screens/. "$out"
if(!($log -match 'result=PASS')){throw "Failed visual run $Profile"}
if((Get-Item "$out/layout.txt").Length -gt 0){Write-Warning "Review layout.txt for $Profile"}

