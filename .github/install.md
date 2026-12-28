
## Installing

| System | File | Needs |
|---|---|---|
| macOS | `punktir-VERSION-macos.zip` | macOS 12 or later, Apple or Intel processor |
| Windows | `punktir-VERSION-windows-x64.zip` | Windows 10 or later, 64 bit |
| Linux | `punktir-VERSION-linux-x64.tar.gz` | GTK 3 and glibc 2.35 or later, for example Ubuntu 22.04, Debian 12 or Fedora 36 |
| Android | `punktir-VERSION-android.apk` | Android 7 or later, made for tablets |

The apps are not signed by a company that the systems know, so each of them warns you at the first start. If you would rather not trust a download, [build it yourself](https://github.com/girafic/punktir#getting-started), it takes a few commands.

- **macOS:** unpack the file and move Punktir to “Applications”. Open it once, macOS refuses. Then choose “Open Anyway” under System Settings > Privacy & Security.
- **Windows:** unpack the folder and start `punktir.exe`. If SmartScreen appears, choose “More info”, then “Run anyway”. Plugins also need [WebView2](https://developer.microsoft.com/microsoft-edge/webview2/), which is a part of Windows 11.
- **Linux:** unpack the folder and start `./punktir`. Plugins also need WebKitGTK 4.1. Many systems have it already, otherwise the package is called `libwebkit2gtk-4.1-0` (Ubuntu, Debian), `webkit2gtk4.1` (Fedora) or `webkit2gtk-4.1` (Arch).
- **Android:** open the file and allow the installation from this source. The key of this app is not final: before a later version, you may have to uninstall this one. Files you saved on the device stay, logins and settings do not.

There is no download for the iPad, Apple only allows that through the App Store. With Xcode you can build the app for your own iPad.

The licenses of everything inside are in `LICENSES.txt`.
