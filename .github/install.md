
## Installing

| System | File | Needs |
|---|---|---|
| macOS | `punktir-VERSION-macos.dmg` | macOS 12 or later, Apple or Intel processor |
| Windows | `punktir-VERSION-windows-x64-setup.exe` | Windows 10 or later, 64 bit |
| Debian, Ubuntu, Mint | `punktir-VERSION-linux-x64.deb` | Debian 12, Ubuntu 22.04 or later |
| Fedora, openSUSE | `punktir-VERSION-linux-x64.rpm` | Fedora 36 or later, openSUSE Tumbleweed |
| Android | `punktir-VERSION-android.apk` | Android 7 or later, made for tablets |

The app for macOS is signed and checked by Apple. The others are not signed by a company that the systems know, so they warn you at the first start. If you would rather not trust a download, [build it yourself](https://github.com/girafic/punktir#getting-started), it takes a few commands.

- **macOS:** open the file and drag Punktir into “Applications”.
- **Windows:** start the installer, it does not need an administrator. If SmartScreen appears, choose “More info”, then “Run anyway”. Plugins also need [WebView2](https://developer.microsoft.com/microsoft-edge/webview2/), which is a part of Windows 11.
- **Debian, Ubuntu, Mint:** `sudo apt install ./punktir-VERSION-linux-x64.deb`
- **Fedora:** `sudo dnf install ./punktir-VERSION-linux-x64.rpm`
- **openSUSE:** `sudo zypper install --allow-unsigned-rpm ./punktir-VERSION-linux-x64.rpm`. For plugins, install `libwebkit2gtk-4_1-0` if it is missing.
- **Without installing:** `punktir-VERSION-windows-x64.zip` and `punktir-VERSION-linux-x64.tar.gz` only need to be unpacked. Start `punktir.exe` or `./punktir` in the folder. Linux needs GTK 3 and glibc 2.35 or later, plugins also WebKitGTK 4.1, for example the package `webkit2gtk-4.1` on Arch.
- **Android:** open the file and allow the installation from this source. Versions before 0.56.0 had another key, so uninstall them first. Files you saved on the device stay, logins, settings and changes you have not saved do not. From 0.56.0 on, new versions install over the old one.

From then on, Punktir can install new versions itself, on macOS, on Android and on Windows with the installer. The packages for Linux add `https://girafic.github.io/punktir` to the sources of your system, and new versions come with its other updates. Without installing, Punktir tells you when there is one.

There is no download for the iPad, Apple only allows that through the App Store. With Xcode you can build the app for your own iPad.

The licenses of everything inside are in `LICENSES.txt`.
