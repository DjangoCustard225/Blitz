<p align="center">
  <img src="docs/app-icon.png" width="112" alt="Blitz app icon">
</p>

<h1 align="center">Blitz</h1>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-26%2B-007AFF?style=flat-square" alt="Requires iOS 26 or later">
</p>

Sideload iOS apps using nothing but your iPhone.

Blitz signs IPA files and installs them directly on your iPhone. Once Blitz itself is installed, you need nothing else: no computer, no VPN, no pairing file.

## Features

- **On-device signing.** Most apps sign in a few seconds.
- **Installs from the app** through the standard iOS install prompt.
- **Share to Blitz.** Send an IPA from Files or any other app, and Blitz signs and installs it.
- **Several at once.** Choose, share or download several IPAs, and Blitz installs them one after another.
- **Discover.** Add AltStore and Feather sources, then browse their apps with screenshots. Add a source by pasting its link, and import or export your whole list as a file.
- **App extensions.** Keep or remove them per app, or always keep them all.
- **Increased memory limit.** Give emulators and other heavy apps more memory. Apple makes you turn it on yourself, but Blitz opens the right page, then signs the app again.
- **Guided setup** the first time you open the app.

## Requirements

- A **paid** Apple Developer account. Free Apple IDs can't create the API key Blitz needs.
- iOS 26 or later, on an iPhone XS or newer.
- A way to install Blitz the first time: AltStore, SideStore, Feather, or a computer.

Blitz 0.2 has only been tested on an iPhone 16 running iOS 27.

## Install

1. Download `Blitz.ipa` from [Releases](../../releases).
2. Install it with the sideloading tool you already use, signed with your developer account.
3. Turn on Developer Mode in Settings → Privacy & Security.
4. Open Blitz and follow the setup.

## Setup

Blitz walks you through four steps:

1. **Install certificate.** Your iPhone makes its own. Install the profile, then enable it under Settings → General → About → Certificate Trust Settings.
2. **API key.** In App Store Connect, open Users and Access → Integrations and create a Team Key with Admin access. Enter its Issuer ID and Key ID, and add the `.p8` file.
3. **Your iPhone's UDID.** Pick it from your account, read it with a temporary profile, or type it in.
4. **Signing certificate.** Blitz creates a development certificate on your account.

If Apple says you already have a development certificate from an API key, revoke it in your developer account and try again. Apps signed with the old one may stop opening.

## How it works

Blitz signs the app with [zsign](https://github.com/zhlynn/zsign), then serves it from a small web server that only your iPhone can reach. iOS installs it the same way a company installs its own in-house apps from a website.

## Security and privacy

- Your API key and signing key live in the iPhone's Keychain and never leave the device.
- Each iPhone makes its own install certificate. The authority's private key is thrown away the moment it signs the server certificate, so nothing else can be issued under it.
- Blitz has no analytics and no server of its own. It talks only to Apple's App Store Connect API and to the sources you add, plus the download and image links those sources list.
- The install address, `127.0.0.1.sslip.io`, is a public DNS name that points straight back to your own iPhone.

Install only apps you have the right to install.

## Credits

- [zsign](https://github.com/zhlynn/zsign) (MIT), modified for speed
- [OpenSSL](https://openssl.org) (Apache 2.0)
- minizip (zlib licence)

Full licence texts are in [`Resources/Licenses.txt`](Resources/Licenses.txt) and in the app under Settings → Acknowledgements.

## License

MIT
