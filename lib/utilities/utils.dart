import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:grid_frontend/l10n/l10n.dart';


Color generateColorFromUsername(String username) {
  final random = Random(username.hashCode);

  Color primaryColor =  Color(0xFF00DBA4); // Caribbean Green
  Color secondaryColor = Color(0xFF267373); // Oracle

  // Mix the primary and secondary colors based on the username hash
  double mixFactor = random.nextDouble() * 20;
  Color mixedColor = Color.lerp(primaryColor, secondaryColor, mixFactor)!;

  // Optionally adjust brightness and saturation further
  HSLColor hslColor = HSLColor.fromColor(mixedColor);
  hslColor = hslColor.withLightness(0.6); // Adjust lightness to enhance the professional feel
  hslColor = hslColor.withSaturation(0.5); // Reduce saturation

  return hslColor.toColor();
}

String getFirstLetter(String username) {
  return username.isNotEmpty ? username.replaceAll('@', '')[0].toUpperCase() : '';
}

String parseGroupName(String roomName) {
  const prefix = "Grid Group ";
  const suffix = " with ";

  if (roomName.startsWith(prefix) && roomName.contains(suffix)) {
    final startIndex = prefix.length;
    final endIndex = roomName.indexOf(suffix, startIndex);
    return roomName.substring(startIndex, endIndex);
  }

  // Default case: return the first 12 characters if no prefix/suffix found
  return roomName.length > 12 ? roomName.substring(0, 12) : roomName;
}

String localpart(String userId) {
  return userId.split(":").first.replaceFirst('@', '');
}

/// Mirrors the auth server's authoritative rule
/// (Grid-Auth-Middleware `USERNAME_REGEX = ^[a-zA-Z0-9]{5,}$`, max 50):
/// letters/digits only, 5-50 chars. Returns a user-facing error message for
/// [raw], or null when the (trimmed) username is acceptable.
///
/// The UI must validate the SAME trimmed value it submits — otherwise a handle
/// with autofilled/keyboard whitespace can read "available" (green) while the
/// signup button stays disabled, leaving the user stuck (GH #196).
String? usernameValidationError(String raw) {
  final username = raw.trim();
  if (username.length < 5) {
    return L10n.current.onboardingUsernameTooShort;
  }
  if (username.length > 50) {
    return L10n.current.onboardingUsernameTooLong;
  }
  if (!RegExp(r'^[a-zA-Z0-9]+$').hasMatch(username)) {
    return L10n.current.onboardingUsernameInvalidChars;
  }
  return null;
}

/// Minimum password length. Mirrors the auth server's `PASSWORD_MIN_LENGTH`.
///
/// 10, not 8: Grid has **no password reset** (no email, no phone), no 2FA, and
/// handles are public and enumerable, so an online guess is the whole threat
/// model and the only other control is Turnstile.
const int kPasswordMinLength = 10;

/// Maximum password length. Mirrors the auth server's `PASSWORD_MAX_LENGTH`.
const int kPasswordMaxLength = 128;

/// Mirrors the auth server's `_password_policy_error`: 10-128 characters, not
/// equal to the username (case-insensitively), not entirely whitespace.
/// Returns a user-facing error message, or null when [password] is acceptable.
///
/// **This deliberately does NOT trim.** [usernameValidationError] above *does*
/// trim, and that asymmetry is intentional on both client and server: leading
/// and trailing spaces are legal password characters, and a password manager
/// can legitimately generate one. Trimming on one side only — client but not
/// server, or signup but not login — creates an account that nobody can ever
/// sign in to, and with no password reset that account is gone for good.
/// Validate and submit the exact same string the user typed.
String? passwordValidationError(String password, {String? username}) {
  if (password.length < kPasswordMinLength) {
    return L10n.current.onboardingPasswordTooShort(kPasswordMinLength);
  }
  if (password.length > kPasswordMaxLength) {
    return L10n.current.onboardingPasswordTooLong(kPasswordMaxLength);
  }
  if (password.trim().isEmpty) {
    return L10n.current.onboardingPasswordOnlySpaces;
  }
  if (username != null &&
      username.trim().isNotEmpty &&
      password.toLowerCase() == username.trim().toLowerCase()) {
    return L10n.current.onboardingPasswordSameAsUsername;
  }
  return null;
}

/// Returns a user-facing error when the two password fields disagree, else
/// null. Compares verbatim for the same no-trim reason as
/// [passwordValidationError] — a confirmation that only matches after trimming
/// is not a match.
String? passwordConfirmationError(String password, String confirmation) {
  if (confirmation.isEmpty) {
    return L10n.current.onboardingPasswordConfirmEmpty;
  }
  if (password != confirmation) {
    return L10n.current.onboardingPasswordMismatch;
  }
  return null;
}

/// Converts a `DateTime` into a human-readable "time ago" string.
String timeAgo(DateTime lastSeen) {
  final now = DateTime.now();
  final difference = now.difference(lastSeen);

  if (difference.inSeconds < 60) {
    return L10n.current.timeAgoSeconds(difference.inSeconds);
  } else if (difference.inMinutes < 60) {
    return L10n.current.timeAgoMinutes(difference.inMinutes);
  } else if (difference.inHours < 24) {
    return L10n.current.timeAgoHours(difference.inHours);
  } else {
    return L10n.current.timeAgoDays(difference.inDays);
  }
}



/// Utility function to check if a room is a direct room based on its name.
/// Assumes direct room names follow the format: "Grid:Direct:<user1>:<user2>"
bool isDirectRoom(String roomName) {
  // Check if the room name starts with "Grid:Direct:"
  if (!roomName.startsWith("Grid:Direct:")) {
    return false;
  }

  // Extract the remaining part after "Grid:Direct:"
  final remainingPart = roomName.substring("Grid:Direct:".length);

  // Split the remaining part into users by ":"
  final userParts = remainingPart.split(':');

  // Check if there are exactly two user identifiers
  return userParts.length == 4;
}

/// Utility to extract expiration timestamp from a room name.
/// Room name format: "Grid:Group:<expirationTimestamp>:<groupName>:<creatorId>"
/// Returns 0 if the room never expires or the format is invalid.
int extractExpirationTimestamp(String roomName) {
  final parts = roomName.split(':');

  if (parts.length < 3) {
    // If the room name doesn't have enough parts, assume no expiration.
    return 0;
  }

  if (parts[0] == 'Grid' && parts[1] == 'Group') {
    final expirationPart = parts[2];
    return int.tryParse(expirationPart) ?? 0; // Default to 0 if parsing fails.
  }

  // Return 0 if the room is not a group or the format is invalid.
  return 0;
}

/// Whether a group invite/room with [expiration] (epoch seconds) is expired.
/// `<= 0` means "never expires" (groups encode 0; legacy used -1) and is
/// NEVER expired. Otherwise expired once [expiration] is at/before now.
bool isInviteExpired(int expiration, int nowEpochSeconds) {
  return expiration > 0 && expiration <= nowEpochSeconds;
}

String formatUserId(String userId) {
  // Default homeserver fallback in case dotenv fails
  const FALLBACK_DEFAULT_HOMESERVER = 'matrix.mygrid.app';

  final homeserver = dotenv.env['HOMESERVER'] ?? FALLBACK_DEFAULT_HOMESERVER;

  // Split the userId into localpart and domain
  final parts = userId.split(':');
  if (parts.length != 2) return userId;

  final domain = parts[1];

  // If domain matches homeserver from .env or fallback, return only localpart
  // Otherwise return full userId
  return (domain == homeserver || domain == FALLBACK_DEFAULT_HOMESERVER) ? parts[0] : userId;
}

/// Canonicalizes raw contact input (manual entry) into a full Matrix ID
/// `@localpart:domain`.
///
/// Fixes the common "can't add contact" footguns:
///  - a stray leading `@` the user typed themselves,
///  - pasting a full handle (`@alice:matrix.mygrid.app`) on the default
///    homeserver, which previously got double-wrapped into
///    `@@alice:matrix.mygrid.app:matrix.mygrid.app` and failed lookup.
///
/// On the default homeserver everyone is re-homed to [defaultHomeserver], so a
/// bare localpart or a pasted full handle both resolve. On a custom homeserver
/// the domain must be supplied inline (`user:domain`); missing domains return
/// `null` so the caller can show guidance.
String? normalizeContactId(
  String rawInput, {
  required bool isCustomServer,
  required String defaultHomeserver,
}) {
  var input = rawInput.trim().toLowerCase();
  while (input.startsWith('@')) {
    input = input.substring(1);
  }
  if (input.isEmpty) return null;

  if (!isCustomServer) {
    // Default homeserver: keep everyone on it. Accept a bare localpart or a
    // pasted `@user:hs` handle and always rebuild as `@localpart:default`.
    final cleanDefault = defaultHomeserver
        .replaceFirst('https://', '')
        .replaceFirst('http://', '');
    final localpart = input.split(':').first;
    if (localpart.isEmpty) return null;
    return '@$localpart:$cleanDefault';
  }

  // Custom homeserver: the domain must be supplied inline.
  if (!input.contains(':')) return null;
  return '@$input';
}

/// Formats a Matrix user id for display next to a handle.
/// Returns `@localpart` on the default homeserver; otherwise `@localpart · server`.
String formatHandleWithServer(String userId) {
  const FALLBACK_DEFAULT_HOMESERVER = 'matrix.mygrid.app';
  final defaultHomeserver = dotenv.env['HOMESERVER'] ?? FALLBACK_DEFAULT_HOMESERVER;

  final parts = userId.split(':');
  if (parts.length < 2) {
    return userId.startsWith('@') ? userId : '@$userId';
  }
  final localpart = parts[0].startsWith('@') ? parts[0] : '@${parts[0]}';
  final server = parts.sublist(1).join(':');
  if (server == defaultHomeserver || server == FALLBACK_DEFAULT_HOMESERVER) {
    return localpart;
  }
  return '$localpart · $server';
}

/// Pulls the user-facing group name out of a `Grid:Group:<ts>:<name>:<creatorId>`
/// room name. On the default homeserver returns just the name; otherwise
/// appends the creator's server so users can tell groups apart across servers.
String formatGroupName(String roomName) {
  if (!roomName.startsWith('Grid:Group:')) return roomName;
  const FALLBACK_DEFAULT_HOMESERVER = 'matrix.mygrid.app';
  final defaultHomeserver = dotenv.env['HOMESERVER'] ?? FALLBACK_DEFAULT_HOMESERVER;
  final parts = roomName.split(':');
  if (parts.length < 5) return roomName;
  final name = parts[3];
  final creatorServer = parts.sublist(5).join(':');
  if (creatorServer.isEmpty ||
      creatorServer == defaultHomeserver ||
      creatorServer == FALLBACK_DEFAULT_HOMESERVER) {
    return name;
  }
  return '$name · $creatorServer';
}

bool isCustomHomeserver(String currentHomeserver) {
  // Default homeserver fallback in case dotenv fails
  const FALLBACK_DEFAULT_HOMESERVER = 'matrix.mygrid.app';
  
  final defaultHomeserver = dotenv.env['HOMESERVER'] ?? FALLBACK_DEFAULT_HOMESERVER;
  
  // Handle empty or null-like strings
  if (currentHomeserver.isEmpty || currentHomeserver == 'null') {
    print('Warning: Empty or null homeserver provided, assuming default');
    return false;
  }
  
  // Clean up the current homeserver URL
  final cleanedHomeserver = currentHomeserver
      .replaceFirst('https://', '')
      .replaceFirst('http://', '')
      .replaceFirst(':443', '')  // Remove default HTTPS port
      .replaceFirst(':80', '');   // Remove default HTTP port
  
  // If dotenv didn't load properly, also check against the fallback
  if (dotenv.env['HOMESERVER'] == null) {
    print('Warning: HOMESERVER env var not found, using fallback');
  }
  
  //print('isCustomHomeserver check: cleaned=$cleanedHomeserver, default=$defaultHomeserver');
  
  return cleanedHomeserver != defaultHomeserver && cleanedHomeserver != FALLBACK_DEFAULT_HOMESERVER;
}

