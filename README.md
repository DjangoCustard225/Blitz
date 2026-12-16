# Blitz

Your apps, installed in a jiffy.

Blitz signs IPA files and installs them, all on your iPhone. After you install Blitz itself, you need no computer, no server, no pairing file and no loopback VPN.

## Features

- **Signs on the iPhone.** Most apps take a few seconds.
- **Installs from the app,** with the standard iOS install prompt.
- **Discover.** Browse the AltStore and Feather sources you add. It starts empty.
- **App extensions.** Keep or remove them for each app.
- **Guided setup** on first launch.

## Requirements

- A **paid** Apple Developer account. Free Apple IDs can't create the API key Blitz needs.
- iOS 26 or later, on an iPhone XS or newer.
- Another way to install Blitz the first time: AltStore, SideStore, Feather, or a computer.

Blitz 0.1 has only been tested on an iPhone 16 with iOS 27.

## Install

1. Download `Blitz.ipa` from [Releases](../../releases).
2. Install it with the tool of your choice, signed with your developer account.
3. Turn on Developer Mode in Settings → Privacy & Security.
4. Open Blitz and follow the setup.

## Setup

Blitz walks you through this:

1. **Install certificate.** Your iPhone makes its own. Install the profile, then turn it on under Settings → General → About → Certificate Trust Settings.
2. **API key.** In App Store Connect, go to Users and Access → Integrations and create a Team Key with Admin access. Add its Issuer ID, Key ID and `.p8` file.
3. **Your iPhone's UDID.** Pick it from your account, read it with a temporary profile, or type it in.
4. **Signing certificate.** Blitz creates a development certificate on your account.

If Apple says you already have a development certificate made with an API key, revoke it in your developer account and try again. Apps signed with it may stop opening.

## How it works

Blitz signs the app with [zsign](https://github.com/zhlynn/zsign), then serves it to iOS from a small web server that only the iPhone itself can reach. iOS installs it the same way it installs in-house apps from a company website.

## Security and privacy

- Your API key and signing key are stored in the iPhone's Keychain and stay on that device.
- Each iPhone makes its own install certificate. The authority's private key is discarded as soon as it has signed the server certificate, so nothing else can be issued under it.
- Blitz has no analytics and no server of its own. It connects to Apple's App Store Connect API, the sources you add, and the download and image links they list.
- The install address is `127.0.0.1.sslip.io`, a public DNS name that points back to your own iPhone.

Install only apps you have the right to install.

## Build

You can build on Linux or macOS. Blitz 0.1 was built on Linux with Swift 6.4, xtool 1.20.1 and the iOS 27.2 SDK.

1. Install [Swift](https://www.swift.org/install/) 6.2 or later.
2. Install [xtool](https://github.com/xtool-org/xtool) by following its installation guide.
3. Get the iOS SDK. Download `Xcode.xip` (Xcode 26 or later) from [Apple's developer downloads](https://developer.apple.com/download/all/), then run:

   ```sh
   xtool sdk install /path/to/Xcode.xip
   ```

4. Clone and build:

   ```sh
   git clone https://github.com/DjangoCustard225/blitz.git
   cd blitz
   ./build.sh
   ```

The result is `Blitz.ipa` in the project folder. It isn't signed for your iPhone, so install it as described under [Install](#install).

`build.sh` copies the sources to `/tmp/blitz-build` and builds there, so your home folder path doesn't end up in the app. Set `BLITZ_BUILD_DIR` to build somewhere else.

A prebuilt static OpenSSL 3.5.10 library for arm64 iOS is included in `Vendor/openssl`, so you don't need to build OpenSSL.

## Credits

- [zsign](https://github.com/zhlynn/zsign) (MIT), modified for speed
- [OpenSSL](https://openssl.org) (Apache 2.0)
- minizip (zlib licence)

Full licence texts are in [`Resources/Licenses.txt`](Resources/Licenses.txt) and in the app under Settings → Acknowledgements.

## License

MIT
