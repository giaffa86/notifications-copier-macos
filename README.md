# Notifications Copier for macOS

A SwiftUI menu bar utility inspired by [Notifications Copier for GNOME](https://github.com/giaffa86/notifications-copier). It detects OTPs, PINs, and alphanumeric tokens in new notifications and copies them to the clipboard. You can configure keywords and code lengths from the menu. Detection starts when you first enable it.

## Build from source

On macOS 15 or later, install the Xcode Command Line Tools and run this command from the repository directory.

```sh
./build.sh
```

The script creates a universal **Notifications Copier.app** for Apple Silicon and Intel. The bundle is ad hoc signed for local use and is not notarized. To choose another destination, pass the bundle path as an argument to `build.sh`.

### Build the Liquid Glass icon

The release bundle includes a native, layered Liquid Glass icon. To compile
it from source, install Xcode 26 or later, complete its first launch, and run

```sh
BUILD_LIQUID_GLASS_ICON=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build.sh
```

Open `assets/AppIcon.icon` in Icon Composer to edit the bell, clipboard, and
code dots. A regular `./build.sh` uses the classic icon and works with the
Xcode Command Line Tools alone.

## Install and test

1. Move **Notifications Copier.app** to **Applications** and open it.
2. Click the clipboard icon in the menu bar and enable **Copy automatically** (*Copia automaticamente*).
3. If the app reports that it cannot access notifications, add it under **System Settings → Privacy & Security → Full Disk Access**. Quit and reopen the app if macOS asks you to.
4. Trigger a new notification with text such as “Your verification code is 123456.” The menu indicates when the code has been copied. Press **⌘V** to paste it.

## Start automatically at login

1. Move **Notifications Copier.app** to **Applications** if you have not already done so.
2. Open **System Settings → General → Login Items & Extensions**.
3. Under **Open at Login**, click **+**, select **Notifications Copier** in **Applications**, and click **Add**.

The app appears in the menu bar each time you sign in. To disable automatic launch, select it under **Open at Login** and click **−**. [Apple Support guide to login items](https://support.apple.com/en-euro/guide/mac-help/mh15189/27/mac/27)

## Automatic paste

Enable **Paste into the active text field** (*Incolla nel campo di testo attivo*) and allow Notifications Copier under **System Settings → Privacy & Security → Accessibility**. When a code arrives, the app tries to insert it into the focused text field. It skips secure fields and fields that do not support editing through Accessibility. The code remains available on the clipboard.

## Interface languages

The interface follows your macOS language preferences. It supports Italian,
English, Spanish, French, German, Portuguese, and Dutch, with English as
the fallback. Your active keyword dictionaries are independent of the
interface language.

## Keywords by language

Open **Settings** (*Impostazioni…*) from the menu bar and choose a dictionary under **Keywords by language** (*Parole chiave per lingua*). The editor shows one dictionary at a time. Italian, English, Spanish, French, German, Portuguese, and Dutch are enabled by default.

Enter a language tag such as `pl` to add a dictionary. Separate words and phrases with commas. **Remove** excludes a dictionary from detection after you save. Adding it back with the same tag restores its saved keywords and enabled setting. You can switch dictionaries while editing, then choose **Save Dictionaries** to apply all changes or **Revert Changes** to restore the saved lists.

The detector gives priority to codes that follow a configured phrase. It skips a notification if multiple codes are equally plausible. If a single check finds distinct codes in separate notifications, it copies the most recent one and skips automatic paste for that check.

## Test a notification

In **Settings**, select an enabled dictionary with saved keywords, then
choose a keyword under **Troubleshooting** and click **Send Test Notification**.
Allow Notifications Copier to send notifications if macOS asks. The test
generates a fictitious PIN within the configured length range and goes through
the same code detection, clipboard and paste logic as incoming notifications.
The test checks delivery through macOS User Notifications. Incoming
notifications from other apps still require Notification Center access. With
automatic paste enabled, the test waits five seconds so you can focus a text
field. With automatic paste disabled, the notification is sent immediately. Copying and pasting
can be toggled from either the menu bar or Settings.

## Notification access and privacy

The app reads the Notification Center SQLite database in read-only mode when macOS reports a write. A fallback check runs every 10 seconds to catch missed events, including when macOS recreates the files. Apple uses a private database format that can change between macOS versions. [Notification Center database format](https://github.com/ydkhatri/mac_apt/wiki/NOTIFICATIONS)

Copying replaces the current clipboard contents. Other apps with clipboard access can read the code. Notifications Copier only contacts GitHub when you check for updates. It does not send notification contents or keep a history. While monitoring is active, it keeps the last copied code in memory to avoid copying it again within 90 seconds.

## Update from GitHub

Choose **Check for Updates…** from the menu bar. If a newer release is
available, confirm to download and install it. The app checks the ZIP against
the SHA-256 digest published by GitHub, verifies the bundle signature and
version, then replaces and relaunches the installed app. Your account needs
write access to the folder containing the app. macOS may ask you to renew
permissions after the update.

### Update a build from source

From the repository directory, pull the latest changes and rebuild the bundle.

```sh
git pull --ff-only
./build.sh
```

To keep the native Liquid Glass icon in a local build, use the Liquid Glass build command above after pulling.

After the build succeeds, quit Notifications Copier from its menu. In Finder, drag the new **Notifications Copier.app** into **Applications**, confirm the replacement, and reopen the app.

Each new build has a different ad hoc signature. If macOS blocks notification access after the update, remove and re-add the app under **System Settings → Privacy & Security → Full Disk Access**. If you use automatic paste, check **Accessibility** as well. Reopen the app after renewing its permissions.

## License

This project is distributed under the GNU General Public License v3. See [LICENSE](LICENSE) for the full text. The original logo comes from the [GNOME project](https://github.com/giaffa86/notifications-copier).
