# Waxwane
AI usage waxes as you work and wanes when the window resets. Know the state of the phases and take control back.

## Develop

Requires macOS 26+ and Xcode.

```sh
brew install xcodegen
xcodegen generate
```

Run the package tests:

```sh
swift test --package-path Packages/WaxwaneKit
```

Build the app:

```sh
xcodegen generate && xcodebuild -project Waxwane.xcodeproj -scheme Waxwane -destination 'platform=macOS' build
```
