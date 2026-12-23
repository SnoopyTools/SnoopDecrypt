# SnoopDecrypt

A jailbreak app that decrypts App Store apps installed on **your own device** into IPAs, so you can run them in LiveContainer and debug your tweaks.

- **Apps tab:** lists every installed App Store app, with search. Tap one, then tap **Decrypt to IPA**. A progress bar and a full log show what's happening.
- **Decrypted tab:** shows your IPAs. Tap one to share it, for example by AirDrop. Swipe left to delete.
- Decrypts the main executable plus every encrypted framework and extension. Each binary is reported as decrypted, not encrypted, or failed.
- The app never has to be launched. The kernel decrypts each binary with this device's FairPlay keys (`mremap_encrypted`).
- IPAs are saved to `/var/mobile/Documents/SnoopDecrypt`.

## Install

Push to `main`. GitHub Actions runs the tests, builds both packages and publishes them to Releases.

| Jailbreak | Package |
|---|---|
| Dopamine, palera1n rootless | `…_iphoneos-arm64.deb` |
| Rootful | `…_iphoneos-arm.deb` |

Install the .deb with Sileo, Zebra or Filza, or run `sudo dpkg -i file.deb`. The app appears on the Home Screen.

## Command-line fallback

The package also installs `snoopdecrypt`. If the app reports "Operation not permitted", run the same job as root:

```
sudo snoopdecrypt list
sudo snoopdecrypt info com.zhiliaoapp.musically
sudo snoopdecrypt decrypt com.zhiliaoapp.musically      # add -0 for no compression
```

## Project layout

```
src/sd_engine.c   Mach-O parsing, FairPlay decryption, IPA (zip) writer
src/cli.c         command-line tool
app/main.m        UIKit app
tests/            fixture tests (run on the CI runner with -DSD_TEST)
build.sh          builds and signs the app and CLI, packages the .debs
```

Only use it for apps that you got with your own Apple ID.
