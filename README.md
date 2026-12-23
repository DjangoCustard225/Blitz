<p align="center">
  <img src="docs/app-icon.png" width="112" alt="Blitz app icon">
</p>

<h1 align="center">Blitz</h1>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-26%2B-007AFF?style=flat-square" alt="Requires iOS 26 or later">
</p>

Your apps, installed in a jiffy.

Blitz signs IPA files and installs them, all on your iPhone. After you install Blitz itself, you need no computer, no server, no pairing file and no loopback VPN.

## Features

- **Signs on the iPhone.** Most apps take a few seconds.
- **Installs from the app,** with the standard iOS install prompt.
- **Share to Blitz.** Share an IPA from Files or another app, and Blitz signs and installs it.
- **Discover.** Browse the AltStore and Feather sources you add, as a list, a compact list or with screenshots. It starts empty: paste a link to add a source, or import a list you exported.
- **App extensions.** Keep or remove them for each app.
- **Guided setup** on first launch.

## Requirements

- A **paid** Apple Developer account. Free Apple IDs can't create the API key Blitz needs.
- iOS 26 or later, on an iPhone XS or newer.
- Another way to install Blitz the first time: AltStore, SideStore, Feather, or a computer.

Blitz 0.2 has only been tested on an iPhone 16 with iOS 27.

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

## Credits

- [zsign](https://github.com/zhlynn/zsign) (MIT), modified for speed
- [OpenSSL](https://openssl.org) (Apache 2.0)
- minizip (zlib licence)

Full licence texts are in [`Resources/Licenses.txt`](Resources/Licenses.txt) and in the app under Settings → Acknowledgements.

## License

MIT
