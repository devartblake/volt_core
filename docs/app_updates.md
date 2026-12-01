# In-app updates (Android)

The app can download and install a newer build of itself. Android always shows
its own "Install update?" screen, so one tap from the user is needed. Data on
the tablet is kept.

## How it works

1. **Publish:** push a tag `vX.Y.Z` (for example `v0.9.1`). The workflow
   `.github/workflows/release.yml` runs analyze and tests, builds a release APK
   signed with the permanent key, and:
   * creates a GitHub release with `voltcore-X.Y.Z+BUILD.apk` and a
     `.sha256` file;
   * uploads the APK to the **private** Supabase bucket `app-releases` and adds a
     row to `public.app_releases` (needs the `SUPABASE_SERVICE_ROLE_KEY` secret;
     if it is missing the step is skipped and only GitHub has the release).
   * `BUILD` is `100 + the workflow run number`, so it only ever goes up.
2. **Check:** the app asks Supabase first (signed-in users only), then the public
   GitHub release. A build number higher than the installed one is offered.
   An "update" icon appears on the dashboard and Settings > App updates shows it.
3. **Install:** the app downloads the APK (Supabase first, GitHub as the
   fallback), checks its SHA-256 against the published value, and only then hands
   it to Android's installer. A file that does not match is deleted.

## One-time setup

1. Run `supabase/migrations/20261201110000_app_releases.sql` (table, private
   bucket, read rules).
2. GitHub > Settings > Secrets and variables > Actions: add
   `SUPABASE_SERVICE_ROLE_KEY` (Supabase > Project settings > API > service_role).
   This key bypasses all security: store it only as a GitHub secret.
   The four `ANDROID_*` signing secrets are already set.
3. Each tablet: the first time, Android asks to allow "Install unknown apps" for
   VoltCore.

## The signing key (do not lose it)

An update only installs over the existing app when both are signed with the
**same key**. If the key is lost, every device has to uninstall and reinstall
(losing unsynced data).

* Keystore: `C:\Users\lmxbl\voltcore-release-key\voltcore-release.jks`, alias
  `voltcore`, valid about 30 years. Passwords are in
  `C:\Users\lmxbl\voltcore-release-key\key.properties`.
* **Back this folder up** somewhere safe and off this computer (password
  manager or encrypted drive). It is not in git (`*.jks` and
  `android/key.properties` are ignored).
* `android/key.properties` (also ignored) makes local release builds use it.
* CI uses the GitHub secrets `ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS`.

## Moving a tablet onto release builds (once)

Debug builds (what `tool/tablet.py` installs) are signed with a different key, so
a release build cannot install over them. Each tablet needs a single uninstall
and reinstall of a release build, which wipes the local data. **Sync first**
(Sync centre shows nothing pending), then uninstall, install the release APK, and
sign in again. After that, updates keep the data.

## Limits

* Android only. Android shows its own confirmation, so it is not a silent
  install (that needs device-management software).
* The GitHub release is public, so anyone can download the app file. It holds no
  passwords, but the app's own settings file (`assets/env/.env.prod`, public
  Supabase URL and publishable key) is inside it. Supabase storage is private.
