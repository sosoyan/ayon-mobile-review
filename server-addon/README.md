# Ayon Mobile Review server addon

Notifies iPhones with the Ayon Mobile Review app when a product or a new version is created in AYON, and tells the
author of a version when someone else comments on it, in the app or on the web. Users only hear about folders they can
read. Whatever is created within five seconds in a project shares a notification. The first
version of a new product is part of the product's notification.

Made for AYON server 1.17.7. The server must be able to reach `api.push.apple.com` and
`api.sandbox.push.apple.com` on port 443.

## Set up

1. Build the zip with `python3 create_package.py`. It appears in `dist`. The team ID, the app bundle ID and the push key
   ID come from `Config/Local.xcconfig`, which the [main README](../README.md#run) describes. The key itself does not.
2. In AYON, upload the zip under Studio Settings > Bundles > Upload addons, and restart the server when asked.
3. Add `ayon_mobile_review` to the production bundle.
4. Under Studio Settings > Secrets, add a secret whose value is the full contents of the `.p8` key file from Apple.
   Line breaks may be lost.
5. In the addon's production settings, choose that secret and check the key ID, the team ID and the app bundle ID. Enter
   what is missing. The bundle ID must be the one the app was built with.
6. Open the app and allow notifications.

To update, upload the new zip, restart, and choose the new version in the production bundle. AYON keeps the
settings, and iPhones stay registered.

Problems with sending appear in the AYON server log, in lines containing `Ayon Mobile Review`.

## Pictures

From version 1.4.0, a notification has a link to the thumbnail of its product or version. When it covers several, the
first one is used. The link works without a login for one day and only for that thumbnail, so anyone who has it can see
the picture. The app does not use its login for this, because AYON may end a login that is used from another network.
Without a thumbnail, the notification shows the app icon as before.

## How it works

The app registers its device token at `devices` after login and removes it at logout. Tokens are kept in AYON's
`addon_data` table and are deleted when Apple reports that the app is gone.
