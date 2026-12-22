# matrix 4.0.0, patched for Grid

This is the [matrix](https://pub.dev/packages/matrix) 4.0.0 package from pub.dev
(archive sha256 `0660c8f662f53b56eb2c0d7a7019517b735f20218ce35bc20f44de43bc3a9466`),
used through `dependency_overrides` in the app's `pubspec.yaml`. Only `lib/`,
`pubspec.yaml` and the license and readme files are included.

## Change

`lib/encryption/olm_manager.dart`, `OlmManager.uploadKeys`: when the homeserver
rejects a one-time key upload (`M_UNKNOWN`, for example "One time key
signed_curve25519:… already exists"), the SDK removes the rejected keys and
uploads new ones. Upstream does this only for dehydrated devices. A normal
device kept the rejected keys and sent them again on every sync, so its uploads
failed for good. The patch runs the recovery for every device and passes the
dehydrated-device arguments through to the retry.

Keys that the retry also gets rejected stay pending and are replaced on the
next sync, so a device moves past the conflicting key IDs within a few syncs.

## Removing the patch

Drop the `matrix` entry from `dependency_overrides` and delete this folder once
an upstream release includes the same change (famedly/matrix-dart-sdk,
`lib/encryption/olm_manager.dart`). The upstream code is unchanged as of
2026-12-21.
