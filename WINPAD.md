# WinPad: Windows 11 running locally on iPad

WinPad is one app that runs Windows 11 on ARM directly on an iPad, with no
remote desktop and no separate install of UTM. It is UTM's QEMU emulator with a
one-tap **Set up Windows 11** flow on top:

1. Open WinPad and tap **Set up Windows 11**.
2. The screen checks that fast mode (JIT) is on, that the app can get enough
   memory, and that there is enough free storage.
3. Choose your Windows 11 ARM64 ISO.
4. Tap **Set up Windows 11**. WinPad creates the virtual machine with settings
   tuned for your iPad (ARM64 `virt` machine, NVMe disk, UEFI, TPM 2.0 with
   Secure Boot, memory and vCPUs sized from the device), attaches the Windows
   drivers and unattended-setup disk, and starts the installer.

Windows itself is not included. You need your own ARM64 installer and licence
from Microsoft.

## What you need

- An M1 or newer iPad (8 GB RAM minimum, 16 GB recommended) with 32 GB+ free.
- A Mac with the latest Xcode, to build and install the app.
- An Apple ID. A free one works, but the app must be re-installed every 7 days
  and iPadOS will not give it the increased memory limit. A paid developer
  account ($99/year) removes both limits.

## Get the app without a Mac (GitHub Actions)

Every push to `main` builds an unsigned `WinPad.ipa` on GitHub's macOS
runners (`.github/workflows/build-ipa.yml`). The first build takes 1-2 hours
because it compiles QEMU; after that it is cached and takes about 20 minutes.

1. Open the repo's **Actions** tab, pick the latest green *Build WinPad IPA*
   run, and download the `winpad-ipa` artifact (or publish a GitHub release
   to get the IPA attached at a stable link).
2. On the iPad, install it with SideStore or AltStore. They re-sign it with
   your Apple ID.
3. Turn on JIT for WinPad with StikDebug (or SideStore/AltStore's JIT option)
   each time you launch it.

## Build and install from your Mac

1. Clone this repository on the Mac.
2. Download the prebuilt QEMU dependencies: from UTM's
   [release builds](https://github.com/utmapp/UTM/actions?query=event%3Arelease+workflow%3ABuild),
   take the `Sysroot-ios-arm64` artifact of the release this repo is based on,
   and extract it into the repository root (you get a `sysroot-ios-arm64` folder).
3. Copy `CodeSigning.xcconfig.sample` to `CodeSigning.xcconfig` and set:
   - `DEVELOPMENT_TEAM` to your Team ID,
   - `PRODUCT_BUNDLE_PREFIX` to something unique to you, e.g. `com.yourname`,
   - `DEVELOPER_ACCOUNT_PAID = YES` only if you have a paid account.
4. Open `UTM.xcodeproj` in Xcode, choose the **iOS** scheme and your iPad as
   the destination, and press Run. Xcode signs and installs the app.

## Turning on fast mode (JIT)

Without JIT, QEMU has to interpret every instruction and Windows is unusable.
iPadOS only allows JIT for apps launched under a debugger, so:

- **Easiest with a Mac:** launch WinPad from Xcode (Run), then stop the debugger
  with *Debug > Detach*. JIT stays on until the app quits.
- **Without the Mac each time:** use a JIT enabler such as StikDebug, or
  AltStore/SideStore with AltJIT. See `Documentation/TetheredLaunch.md`.
  iPadOS updates sometimes break these tools on newer chips, so check that
  they support your iPadOS version.

WinPad's setup screen tells you whether JIT is on before you start.

## Getting Windows 11 for ARM

Download the Windows 11 ARM64 ISO from Microsoft's
[Windows 11 for Arm download page](https://www.microsoft.com/software-download/windows11arm64).
Copy it to the iPad (AirDrop or the Files app) before you start the setup.

## Expectations

Under JIT on an M-series iPad, Windows 11 is fine for desktop apps, Office and
browsing. Installation takes a while (often 30 to 60 minutes). 3D games and
anything needing GPU acceleration will not run well, because the guest gets
an emulated display adapter rather than the iPad's GPU.

## Staying in sync with UTM

`main` started from UTM's `main`. To pull in upstream fixes:

```
git remote add upstream https://github.com/utmapp/UTM.git
git fetch upstream
git merge upstream/main
```

WinPad's own changes are kept in a few files (see `NOTICE`) so merges stay easy.
