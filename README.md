# Ayon Mobile Review

An iPhone app for reviewing [AYON](https://docs.ayon.dev/docs) submissions. On the Home Screen it is called "Ayon".

The app is written in SwiftUI with system components and no third-party code. Its only third-party file is the icon font
that AYON uses. It runs on iOS 17 or later (iPhone XS / XR and newer). It was built and tested with AYON server 1.17.7.

This is an unofficial app. It is not made or endorsed by Ynput, the company behind AYON.

<p align="center">
  <img src="Screens/browse-feed.gif" width="34%" alt="Choosing a folder in the side menu, scrolling through the feed, switching to the grid and list, and adding versions to the playlist"><img src="Screens/organize-publish.gif" width="32%" alt="Approving a task, opening a list, changing the order of the playlist, comparing its versions on the same frame, and publishing a reference picture"><img src="Screens/comment-draw.gif" width="34%" alt="Drawing on a frame, attaching a picture, sending the comment and deleting another one">
  <br>
  <img src="Screens/browse-feed-caption.png" width="34%" alt="Browse. Pick a folder, scroll the feed, swipe through versions and add them to the playlist"><img src="Screens/organize-publish-caption.png" width="32%" alt="Organize and publish. Follow tasks and lists, order and compare versions, and publish references"><img src="Screens/comment-draw-caption.png" width="34%" alt="Comment. Draw on a frame, attach pictures, and send or delete comments">
</p>

## Run

Open `AyonMobileReview.xcodeproj` in Xcode, choose the `AyonMobileReview` scheme and an iPhone simulator, and press
Run. Run the unit tests with Product > Test.

### On your iPhone for free

You need a Mac with Xcode and an Apple Account, but no paid membership. Only notifications need the paid
Apple Developer Program.

1. Add your Apple Account under Xcode > Settings > Accounts.
2. Copy the example settings:

   ```bash
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

3. Open `Config/Local.xcconfig` in a text editor and set these values:

   - `DEVELOPMENT_TEAM`: leave it as it is. You choose your team in step 4, and that choice counts.
   - `APP_BUNDLE_ID`: make up an ID that nobody else uses, such as `com.yourname.ayonreview`. Use only letters, digits,
     dots and hyphens. You don't have to register it anywhere, Xcode does that.
   - `APP_ENTITLEMENTS`: remove the `//` in front of it and leave it empty after the `=`. This builds the app without
     notifications, which a free account cannot use.

4. In Xcode, select the project and open Signing & Capabilities. Choose your Personal Team for the targets
   `AyonMobileReview` and `NotificationService`.
5. Connect the iPhone, choose it at the top and press Run. The iPhone asks you to turn on Developer Mode under
   Settings > Privacy & Security, and to trust your account under Settings > General > VPN & Device Management.

Apple lets apps from a free account run for 7 days. After that, connect the iPhone and press Run again. An iPhone can
have up to three such apps at a time.

Git ignores `Config/Local.xcconfig`, so your values stay on your computer. From the command line, add
`-allowProvisioningUpdates` to `xcodebuild`. Changing the app ID later makes iOS treat the app as another one.

### Your own logo

The `Logo` folder has a neutral logo, which the login page and the side menu show, and a neutral app icon. To use your
own, add them next to the examples and build again:

- `logo.png`: any shape, best with a transparent background
- `icon.png`: a square of 1024 x 1024 pixels without transparency

The app then starts with yours, and the settings let everyone choose between yours and the examples. Git ignores both files.

## Good to know

### Getting around

- Swipe right or tap the button at the top left for the side menu, with the projects, folders and settings.
- Hold a thumbnail to add it to the playlist or to a list in AYON, and drag it to change the order below the player.
- Pinch to zoom, turn the phone for full screen, and swipe down to go back.
- Tap a dot on the timeline or the frame number of a comment to go to that frame.
- The playlist and changed orders stay on the phone until logout. Lists, statuses, tasks and comments change in AYON.

### Login and network

- Without `http://` or `https://` in the address, the app tries HTTPS first and warns before it uses HTTP.
- The login, and the password if you save it, are stored in the iPhone's Keychain.
- AYON logs you out when the phone's public address changes. `AYON_DISABLE_CHECK_SESSION_IP=true` on the server stops
  that.
- The app downloads nearby videos in advance. The settings limit the space for them, from 100 MB to 1 GB.

### Look

- The logo, the accent color and the app icon are chosen in the settings and stay on the phone.
- The folder and list icons are Google's Material Symbols (Apache License 2.0), converted from the font in AYON's
  `ayon-react-components`.

### Notifications

- The app only asks for permission when the server has the addon.
- They only work when the app is built with a paid Apple Developer membership. The
  [addon's README](server-addon/README.md) describes the setup.

## License

Copyright 2026 sosoyan. Licensed under the [Apache License 2.0](LICENSE). The icon font is by Google, under
[its own copy of the same license](AyonMobileReview/Icons/MaterialSymbols-LICENSE.txt).
