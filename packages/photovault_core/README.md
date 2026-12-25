# photovault_core

The storage logic of Photo Vault in pure Dart: the encrypted file format, the
PIN key file, the index with its fallback and recovery, verified import and
backup. Cryptography comes from the `cryptography` package (AES-256-GCM,
PBKDF2-HMAC-SHA256, HKDF); no algorithm is implemented here.

```
dart pub get
dart test
```
