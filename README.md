# SwipeClean — development foundation

This is an **incomplete, unverified development build**. Deletion is deliberately disabled; do not use it as a production photo cleaner. The PhotoKit deletion client is not connected to the UI, so the app does not submit deletion requests. No native build or device tests have been run in the current Windows environment.

The initial queue groups accessible PhotoKit assets by UTC Gregorian month, randomizes within each month, and saves identifiers and review decisions in a protected atomic JSON file. Unknown dates follow dated items. The last committed decision has one undo. The UI can display still previews, track drag decisions, and remove items from the pending selection. Photo library access is local; image requests do not request network access. iOS 16 is the initial deployment target, subject to a successful Xcode build.

## Continue development

On a Mac with Xcode and an iOS SDK:

```sh
swift test
xcodebuild -project SwipeClean.xcodeproj -scheme SwipeClean -configuration Debug -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
xcodebuild -project SwipeClean.xcodeproj -scheme SwipeClean -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

The manually dispatched GitHub Actions workflow runs tests and an unsigned device build. Confirm repository privacy and available free Actions allowance before dispatching it. It is configured to package an unsigned IPA, but that workflow and artifact have not been verified. An unsigned build is not an installed app. No signing credentials should be committed or supplied to an agent.

A corrupt or unreadable state file pauses review and never triggers deletion. For recovery, back up `Application Support/review-state.json` from the app container and restore a valid copy; deleting it discards all review decisions and is not an automatic recovery action.

See [engineering state](docs/ENGINEERING_STATE.md) for missing features and verification gates. Native PhotoKit integration is not a substitute for testing on disposable sample media and an actual iPhone.
