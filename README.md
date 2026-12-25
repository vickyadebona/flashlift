# FlashLift

An iPhone app that finds photos taken on a Kodak PIXPRO FZ55, brightens the whole batch, and saves the edits back to Photos. Everything runs on the phone.

- **App**: open `FlashLift.xcodeproj` in Xcode (needs Xcode 16 or later, iOS 17 or later).
- **SD cards**: plug in a card reader and tap the card button. New Kodak photos are copied to Photos. The card is only read, never changed.
- **Undo**: open a saved photo in Photos, then Edit > Revert.
- **Try edits on the Mac, without Xcode**: `swift run flashlift samples/originals --out out`
- **Tune the look**: the numbers in `App/Engine/Look.swift`.
- **Tests** (with only the command-line tools installed): `swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`

`samples/` and `out/` are ignored by git, so personal photos never get committed.

## License

[MIT](LICENSE)
