# Readalong

This is a standalone Apple Silicon macOS app. Keep recognition offline. Never place meeting data, private keys, user defaults, audio, context directories, or Whisper models in git or in an update.

For a new version, increment both CFBundleShortVersionString and the integer CFBundleVersion in Info.plist. Run ./test.sh and build to an empty staging path with ./build.sh "$stage/Readalong.app". Do not overwrite an app in use.

For this Mac, the source folder is work/Readalong. The fixed launch location is ../../Readalong.app. The signing key lives outside the source checkout and is supplied to Tools/make-update.sh through READALONG_KEY. Use the same key for all subsequent builds. Run Tools/stage.sh "$stage/updates" ../.. to offer a verified update alongside the installed app. The app handles switching versions when idle. See README.md for the release steps.

The private GitHub repository is stanah/readalong. Source belongs on main. The updates branch contains only latest.json and Readalong.zip. For a requested release, publish the pair in one commit on top of the existing updates branch, checking for concurrent changes. Verify the ZIP's git blob hash and manifest after publishing. Do not require a manual download or extraction for routine updates.
