# Reroll

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="assets/banner-dark-static.svg">
  <source media="(prefers-reduced-motion: reduce)" srcset="assets/banner-light-static.svg">
  <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
  <img src="assets/banner-light.svg" width="100%" alt="Reroll: a fresh public IP with one click. The app window shows an IP address whose four numbers spin like slot machine reels after a click on Reroll IP.">
</picture>

A small macOS menu bar app. It shows your public IP and gets a new one at the push of a button.

Like rerolling dice, but for your IP address.

## Features

- shows your public IPv4, your Mac's IPv6 and its local IP, click to copy
- disconnects and reconnects the router without its password
- shows connection time, upload and download rate
- opens the router's web interface
- follows your system language: English, German, French, Spanish, Italian, Dutch, Portuguese, Polish, Japanese and Simplified Chinese

<img src="screenshot.png" width="344" alt="App window with the IP address, data rates, local IP, IPv6 and the button Reroll IP">

You only get a new IP if your provider assigns a different one on every connection. While reconnecting, every device on your network is briefly offline.

## Requirements

- macOS 14 or later, Apple silicon or Intel
- a router with UPnP turned on. On a FRITZ!Box, this is the option to transmit status information over UPnP, in the network settings under “Home Network”.

Tested with a FRITZ!Box 7490. Other routers are experimental: some show the IP but do not allow disconnecting. The button is gray then.

## Install

### Homebrew

```bash
brew install herrhofner/tap/reroll
reroll
```

Homebrew builds the app on your Mac, so macOS does not block it. This needs Apple's Command Line Tools and takes about a minute. Quit the app before `brew upgrade` or `brew uninstall`.

### Ready-made app

1. Download `Reroll.zip` and `Reroll.zip.sha256` from [Releases](https://github.com/herrhofner/reroll/releases). In the download folder, run `shasum -a 256 -c Reroll.zip.sha256` to check the archive for corruption. Only proceed if the check passes and you trust the source. Unzip it and move the app to “Applications”.
2. Open the app. macOS blocks it because it is not notarized by Apple. Close the message.
3. Go to **System Settings → Privacy & Security** and click **Open Anyway** at the bottom.
4. Allow access to the local network, otherwise the app cannot reach the router.

### Build it yourself

You only need Apple's Command Line Tools (`xcode-select --install`):

```bash
./build.sh
```

The app ends up in `~/Applications`.

## Usage

Left-click the symbol to open the window, right-click it for the menu: version, update check and quit. The app starts at login. You can turn that off in System Settings under “Login Items”.

The app remembers the first router it finds. On other networks, disconnecting and the router link are locked. If you get a new router, choose “Use this router from now on” in the menu.

## Privacy and security

- The app only talks to devices on your local network. There is no server and no tracking. Only when you choose “Check for Updates…” in the menu does it ask GitHub for the latest version.
- It only stores your router's ID and whether the login item was set up.
- It uses UPnP without a login. Any device on your network can do the same, even without this app. UPnP uses plain HTTP. The remembered router ID helps prevent accidental disconnects on another network, but it cannot authenticate the router.

## Development

| File | Content |
|---|---|
| `main.swift` | menu bar, logic, router discovery |
| `Bubble.swift` | window and symbol |
| `router.sh` | requests to the router |
| `lang/` | translations, the English text is the key |
| `test.sh` | tests with simulated routers, disconnects nothing |
| `package.sh` | builds `dist/Reroll.zip` with its checksum |
| `icon.swift` | draws the app icon |

Does it work with your router? Please open an issue with the model and the result, but leave out IP addresses and IDs. Corrections to the translations are welcome too.

## License

[MIT](LICENSE). FRITZ!Box is a trademark of its owner. This project is not affiliated with the manufacturer.
