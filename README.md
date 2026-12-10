# Atermius

Have a server, NAS, or Raspberry Pi to look after? Use Atermius to run commands, move files, or open a remote desktop. Save a machine once and find it by name the next time you need it.

**[Download and install](#download-and-install)** · **[Make your first connection](#make-your-first-connection)** · [Website](https://aterm-project.github.io/atermius/) · [简体中文](README.zh-CN.md)

<p align="center">
  <img src="site/src/assets/shots/home.png" width="880" alt="Atermius Home in the browser, with a search box and saved hosts arranged in groups">
</p>

## Download and install

Open [GitHub Releases](https://github.com/aterm-project/atermius/releases). Pick a release, scroll down to **Assets**, and choose the file for your device.

| What are you using? | Which file do you need? |
| --- | --- |
| **Android** | Download the `.apk`, open it on your phone, and follow the prompts. [Android guide](docs/install/android.en.md) |
| **Windows (x64)** | Run the `-setup.exe` installer, or extract and run the portable `.zip`. Both are unsigned. [Windows guide](docs/install/desktop.en.md#windows-x64) |
| **Linux (x64)** | Download the `.tar.gz` with `desktop-linux-x64` in its name. Extract it and run the app. [Linux guide](docs/install/desktop.en.md#linux) |
| **macOS (Apple Silicon)** | Look for a macOS ZIP in a `desktop-daily-` pre-release. These builds are not notarized. [macOS guide](docs/install/desktop.en.md#macos-apple-silicon-arm64) |
| **iPhone / iPad** | The `ios-daily-` pre-releases ship an unsigned `.ipa` that you need to sign before installing. You can also build with Xcode. [iOS guide](docs/install/ios.en.md) |
| **Browser** | Open the URL of an existing Atermius instance. Use the Web bundle or Docker to run your own. [Web deployment guide](docs/install/web.en.md) |

For Android, Windows, or Linux, start with the [Latest release](https://github.com/aterm-project/atermius/releases/latest). Releases with `daily` in the tag are pre-release builds for testing.

## Make your first connection

Have your server’s **address and username** ready, plus the **password or SSH private key** you use to sign in. SSH opens a terminal on a remote machine. It usually uses port `22` unless your server is set up differently.

```mermaid
flowchart TD
    accTitle: Your first SSH connection
    accDescr: From Home, add an SSH host, enter its sign-in details, then save and connect.
    A["Home → Add"] --> B["Enter SSH details"] --> C["Save and connect"]
```

1. On a desktop or mobile app, you can start with **Local-only profile → Open locally**. It works without an Atermius account.
2. Open **Home → Add → New SSH host**. Give it a name you’ll recognize, such as “Living room Pi,” and enter the address and sign-in details.
3. Save the host and choose **Connect** on its card. If Atermius shows an SSH fingerprint on the first connection, check it against the one from your server provider before accepting.

You can also enter `ssh alice@192.0.2.10` in the Home search box and press Enter. Use your own username and address, and Atermius will fill those fields for you. For help signing in, see [Getting started](docs/GETTING_STARTED.en.md) or [Troubleshooting](docs/TROUBLESHOOTING.en.md).

![The quick-connect box on Home filtering for hosts with edge in their names](site/src/assets/shots/quick-connect.png)

## What can you do once you're connected?

| Run commands | Move files |
| --- | --- |
| ![An SSH terminal with errors, warnings, and addresses highlighted in different colors](site/src/assets/shots/terminal.png) | ![The SFTP file manager listing folders and files on a server](site/src/assets/shots/files.png) |
| Run commands and search their output. Color helps you spot errors, warnings, addresses, and links in a long log. | Open **Home → Files**, click a host, then choose **SFTP** or **SCP**. The host menu opens the same file tab. In the tab, a click selects an entry and a double click opens it. |
| **Keep sessions side by side** | **Save commands you repeat** |
| ![Four terminal panes visible at once in one window](site/src/assets/shots/split.png) | ![Saved command snippets for checking disk space and viewing logs](site/src/assets/shots/snippets.png) |
| Watch a log in one pane and type in another. Save the layout if you want to use it again. | Save a command as a snippet. Pick it later to fill the terminal input, then run it when you’re ready. |

- **Remote desktop** lets you see another machine’s screen and control it with your keyboard and mouse. Atermius supports RDP and VNC. The connection options depend on your device and server setup. [Remote desktop guide](docs/REMOTE-DESKTOP.md)
- **Already have a host list?** Bring it over from OpenSSH or Termius. [Import and export](docs/IMPORT_EXPORT.md)
- **Local terminals and serial consoles** are available from Home. Desktop apps support a local shell. Windows, macOS, Linux, and Android with a USB-to-serial adapter support serial consoles. [Local shell](docs/LOCAL-SHELL.md) · [Serial console](docs/QUICK-CONNECT.md#android-usb-串口)
- **AI tools** can use MCP when you turn it on in the desktop or mobile app. You can see their actions in the terminal as they happen. On a Linux server without a desktop, the standalone `atermius-mcp-linux` does the same and also lets the AI add, change and delete the hosts saved in your account. [MCP guide](docs/MCP.md)

## When do you need an Atermius server?

**For a direct SSH connection in the desktop or mobile app, you only need the machine you want to manage.** Browser SSH needs an Atermius server with its SSH relay turned on.

```mermaid
flowchart TD
    accTitle: How the app and browser reach an SSH host
    accDescr: The desktop or mobile app can connect directly. The browser reaches the same host through an Atermius SSH relay.
    A["Desktop or phone"] -->|Direct SSH| C["Your SSH host"]
    B["Browser"] --> R["Atermius relay"] --> C
```

The server can also sync your saved information between devices or help you share a host with colleagues. You or your team can run it yourselves.

### Where are your hosts and sign-in details stored?

If you use one device, a **local-only profile** is enough. To see the same host list on your phone and computer, sign in to your **Atermius server account** and use a synced vault.

```mermaid
flowchart TD
    accTitle: Local storage and cross-device sync
    accDescr: A local profile keeps encrypted data on this device. A server account can sync encrypted data to your other authorized devices.
    A["Hosts and sign-in details"]
    A -->|Local| B["Encrypted<br/>on this device"]
    A -->|Sync| C["Encrypted<br/>before upload"]
    C --> D["Other authorized devices<br/>sync and decrypt"]
```

If you turn on sync later, you can move your existing local data over yourself. For team deployments, administrator access to credentials can be configured per account. [Moving and backing up data](docs/DATA-AND-RECOVERY.md) · [Credential visibility](docs/CREDENTIAL-VISIBILITY.md)

### Can you pick up the same terminal on another device?

Yes. Enable **cloud SSH** on your server, then set a supported host's **Connection source** to **Server** (or use **Connect via cloud** in its menu). The server keeps the session running, so you can close the tab on your computer and rejoin on your phone with the same account. When you’re done, expand the small handle at the top of the pane and choose **End SSH** to end the session.

```mermaid
flowchart TD
    accTitle: Rejoin a cloud terminal on another device
    accDescr: The computer opens a cloud SSH session. The server keeps it running after the local tab closes, and the phone can rejoin.
    A["Computer opens cloud SSH"] --> B["Server keeps the terminal running"]
    B --> C["Local tab closes on the computer"]
    C --> D["Phone rejoins the same terminal"]
```

[How to enable cloud SSH and what it supports](docs/FEATURES.md#server-sync-ssh--服务端同步-ssh)

### Can you use one of your devices from another?

Yes, if your server has remote access turned on. Turn on **Remote access** on the device you want to use, for example the office PC that can reach your lab network. Then, on your laptop or phone, pick that PC as a host's **Connection source**: the connection leaves from the PC, while the session and your sign-in details stay on your laptop. From **Remote devices** you can also open a terminal or a serial port on the PC, or watch and take over a session that is already running there.

The device you're using decides who gets in: set a PIN, or approve each new device on its screen. Traffic between your devices is end-to-end encrypted, and the server only passes it along. A browser can only be trusted as much as the server, so browsers get limited access unless you allow more.

```mermaid
flowchart TD
    accTitle: Connecting a host through another of your devices
    accDescr: The laptop keeps the session and credentials. An encrypted link through the Atermius server reaches the office PC, which opens the connection to the host.
    A["Laptop (session and credentials)"] -->|Encrypted link| S["Atermius server"]
    S --> P["Office PC"] --> H["Host on the lab network"]
```

[Remote access guide](docs/REMOTE-ACCESS.md)

### How can a colleague connect too?

Share a host with a member or team for ongoing access. For a one-off job, send a link that expires and opens in their browser. Your Atermius server needs the corresponding sharing options enabled. Temporary links also need a configured access gateway.

```mermaid
flowchart TD
    accTitle: Ways to share a host
    accDescr: Open Share from the host menu. Team members connect from their accounts, and temporary guests use a browser link.
    A["Host menu → Share"] -->|Ongoing access| B["Share with a<br/>member or team"]
    A -->|One-off access| C["Create a link<br/>that expires"]
```

[Sharing guide](docs/SHARING.en.md) · **[Run your own server with Docker](docs/install/server.en.md)**

## Keep going

| What do you want to do? | Where to go |
| --- | --- |
| Check what works on your device | [Features by platform](docs/FEATURES.md) |
| Reach hosts, terminals, or serial ports through another of your devices | [Remote access](docs/REMOTE-ACCESS.md) |
| See how the test instance works | [Online test environment](docs/ONLINE-TEST.md) |
| Build from source, change the code, or run tests | [Build guides](docs/INSTALLATION.en.md) · [Development and testing](docs/DEVELOPMENT.md) · [GitHub Actions](https://github.com/aterm-project/atermius/actions) |
| Let an external server connect back or set up a separate Debian tools environment | [Workspace agent](workspace-agent/README.md) |
| Find the operating guides, older repositories, or other reference material | [All documentation](docs/README.md) |

The server and workspace agent declare AGPL-3.0-or-later in their Cargo manifests. Third-party licenses are kept with their respective dependencies.
