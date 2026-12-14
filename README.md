# OneKey

**A local-first iOS app for storing and displaying your own static QR passes.**

OneKey is an early-stage SwiftUI prototype. It helps keep permitted static QR codes in one place and display them when needed.

> OneKey does not issue tickets, process payments, emulate transit cards, unlock doors, or support dynamic/rotating QR tickets.

## Features

- Store multiple QR passes with a title and category.
- Scan QR codes with the device camera.
- Import a QR code from a photo using Apple's Vision framework.
- Enter QR payloads manually.
- Generate and display QR codes.
- Store pass data locally in the iOS Keychain.
- No account, backend, analytics SDK, or third-party network service.

## Requirements

- iOS 17 or later.
- Xcode 16 or a compatible newer release.
- An iPhone for camera-based scanning and device testing.

## Build and run

1. Clone this repository.
2. Open `OneKey.xcodeproj` in Xcode.
3. Select the `OneKey` scheme and an iPhone simulator or connected iPhone.
4. Configure your Apple development team under **Signing & Capabilities** when running on a physical device.
5. Build and run with **Product → Run** (or `Cmd+R`).

The project includes a GitHub Actions workflow and a Codemagic configuration for unsigned iOS builds. An unsigned IPA is not installable until it is signed with an appropriate certificate and provisioning profile.

## Privacy and data handling

Pass records are serialized locally and stored in the iOS Keychain using the `OneKey.local` service. The app currently has no user accounts or application backend and does not intentionally transmit pass contents over the network.

Only add QR codes that you own or are authorized to store and use. Some ticketing systems use expiring or rotating codes; OneKey does not refresh or validate those codes.

## Current limitations

OneKey is an early prototype. It currently supports static QR payloads only. Transit-card emulation, NFC, Bluetooth, access-control integrations, Apple Watch, ticket issuing, and payments are not implemented.

The repository's CI configuration is provided for build automation, but successful builds on hosted runners and installation on physical devices should be verified before treating the app as production-ready.

## Contributing

Issues and pull requests are welcome. Please include clear reproduction steps for bugs and describe the device/iOS version involved. Do not include private QR codes, credentials, signing certificates, or personal data in issues.

## License

This project is licensed under the [MIT License](LICENSE).
