${projectRoot}=(Resolve-Path "$PSScriptRoot/../../..").Path
$w="$projectRoot\windows\work\mobile";$jdk="$w\java\jdk17.0.21_1\bin";$jar="$w\platform\android-35\android.jar";$src="$projectRoot\android\app\src\main";$env:Path="$jdk;$env:Path";$ErrorActionPreference='Stop'
$tools="$w/tools/android-15"
$env:JAVA_HOME=Split-Path $jdk
$build=New-Item -ItemType Directory "$w/build-$([Guid]::NewGuid().ToString('N'))"
$manifest=(Get-Content "$src/AndroidManifest.xml" -Encoding utf8 -Raw).Replace("com.qingpan.client.offline","com.qingpan.visual.offline").Replace('<manifest ','<manifest package="com.qingpan.visual" android:versionCode="4" android:versionName="3.0-dev" ')
$manifest=$manifest.Replace('<application ','<instrumentation android:name="com.qingpan.client.VisualTest" android:targetPackage="com.qingpan.visual"/><application android:testOnly="true" ')
$manifest=$manifest -replace 'android:label="[^"]+"','android:label="QingPan Visual QA"'
$manifest|Set-Content -Encoding utf8 "$build/AndroidManifest.xml"
& "$tools/aapt2.exe" compile --dir "$src/res" -o "$build/res.zip"
if($LASTEXITCODE){throw 'compile'}
& "$tools/aapt2.exe" link -A "$w/fixtures" -I $jar --manifest "$build/AndroidManifest.xml" --min-sdk-version 26 --target-sdk-version 35 -o "$build/base.apk" "$build/res.zip"
if($LASTEXITCODE){throw 'link'}
javac.exe --release 17 -encoding UTF-8 -cp "$jar" -d "$build/classes" (Get-ChildItem "$src/java" -Recurse -Filter *.java).FullName "$PSScriptRoot/VisualTest.java"
if($LASTEXITCODE){throw 'javac'}
jar.exe --create --file "$build/jvm.jar" -C "$build/classes" .
java.exe -cp "$tools/lib/d8.jar" com.android.tools.r8.D8 --release --min-api 26 --lib "$jar" --output "$build" "$build/jvm.jar"
if($LASTEXITCODE){throw 'dex'}
jar.exe --update --file "$build/base.apk" -C "$build" classes.dex
& "$tools/zipalign.exe" -f 4 "$build/base.apk" "$build/aligned.apk"
if($LASTEXITCODE){throw 'align'}
$ks="$w/test-signing.p12"
if(!(Test-Path $ks)){keytool.exe -genkeypair -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -keystore $ks -storepass android -keypass android -dname 'CN=Android Debug,O=Android,C=US'}
$apk="$w/visual.apk"
java.exe -jar "$tools/lib/apksigner.jar" sign --ks $ks --ks-pass pass:android --out $apk "$build/aligned.apk"
if($LASTEXITCODE){throw 'sign'}
java.exe -jar "$tools/lib/apksigner.jar" verify --verbose $apk
if($LASTEXITCODE){throw "verify"}
Get-Item $apk|Format-Table Name,Length
