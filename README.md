# Photo Vault

Keep photos and videos encrypted on your own device, behind a PIN you choose.
No account, no server, no ads, no analytics. English and Korean.

**If you forget the PIN, nothing can be recovered. Uninstalling the app deletes
the vault.** Keep a backup.

| Photos | Lock | Settings |
|---|---|---|
| <img src="docs/home.png" width="240" alt="Grid of photos in the vault"> | <img src="docs/lock.png" width="240" alt="PIN keypad"> | <img src="docs/settings.png" width="240" alt="PIN and backup settings"> |

## Features

- Add photos and videos with the system picker, with progress and cancel. Files
  already in the vault are skipped.
- Optionally delete originals, only after the encrypted copy has been read back
  and compared, only if the original still has that content, and only through
  the system's confirmation window.
- PIN of six digits or more (no default), optional biometric unlock, growing
  delay after wrong attempts.
- Locks when the app goes to the background (after the current import or system
  window is finished). `FLAG_SECURE` on Android; a cover
  over the app switcher preview on iOS.
- Folders, sorting, search by name or date, zoomable photo view, video
  playback, share and export.
- Encrypted single-file backup with its own password, and restore.

## How it is stored

- Every file has a random data key and is encrypted with AES-256-GCM in 256 KB
  chunks. Data keys are wrapped with a random master key.
- The master key is wrapped with a key derived from the PIN
  (PBKDF2-HMAC-SHA256, 600,000 rounds) combined (HKDF) with a random value in
  the Android Keystore or iOS Keychain. Changing the PIN rewrites only that
  small file, atomically.
- The encrypted index is replaced through a temporary file and the previous
  version is kept. Each file also carries its own details, so files missing
  from the index are listed again. Unreadable files are never removed.
- The vault is excluded from OS backup.

On iOS and Android the app runs these with the system's own implementations:
AES-GCM through [`cryptography_flutter`](https://pub.dev/packages/cryptography_flutter),
and SHA-256, PBKDF2 and HKDF through the app's native code (`lib/data/os_crypto.dart`).
The core package uses the [`cryptography`](https://pub.dev/packages/cryptography)
interfaces, so its own tests run the Dart implementations. This app has not had
an independent security review.

## Structure

- `packages/photovault_core` - file format, keys, index, import, backup (pure
  Dart).
- `lib/` - Flutter UI.
- `android/.../MainActivity.kt`, `ios/Runner/AppDelegate.swift` - pickers,
  deleting originals, saving files, secure storage, biometrics.

## Build

```
flutter pub get
flutter run
flutter test
flutter test integration_test   # on a device: OS and Dart crypto agree
(cd packages/photovault_core && dart test)
```

iOS 15.0 or later.

## Known limits

Not yet checked on physical devices.

- Deleting originals needs Android 11 or later, and works only for items the
  system gallery knows. Others are kept.
- On iOS, Live Photos, edited photos and RAW pairs hold more than the file that
  is imported, so their originals are kept. Deleted originals stay in "Recently
  Deleted" until the system removes them.
- Whether Android hands over location metadata unchanged through the file
  picker has to be checked per device before relying on deletion.
- Videos are decrypted to a temporary file while playing, and items being
  shared or exported likewise. These are removed afterwards, on lock and at
  start; the system share sheet may keep its own copy until the next start.
- Encryption runs in Dart, so large videos take a while. Cancel takes effect
  between files.
- Videos have no preview image.
- The waiting time after wrong PINs follows the device clock.
- A backup needs free space for a full copy while it is made. Its strength is
  that of its password.

## License

Apache-2.0. The SanglimSoft name, app name, icons and logos are not covered; see
`NOTICE`.
