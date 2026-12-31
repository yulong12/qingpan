#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ "$#" = 0 ]; then
  xcodebuild -project Drive.xcodeproj -scheme Drive -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
  exit 0
fi
: "${TEAM_ID:?Provide TEAM_ID}"
: "${DRIVE_ID:?Provide a unique DRIVE_ID}"
xcodebuild -project Drive.xcodeproj -scheme Drive -configuration Release -destination 'generic/platform=iOS' DEVELOPMENT_TEAM="$TEAM_ID" DRIVE_ID="$DRIVE_ID" -archivePath "$PWD/build/Drive.xcarchive" archive
xcodebuild -exportArchive -archivePath "$PWD/build/Drive.xcarchive" -exportPath "$PWD/build/export" -exportOptionsPlist "$1"
