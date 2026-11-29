import 'dart:convert';

/// Public Huya main-site session endpoints and strict JSON/JSONP decoding.
///
/// This utility is deliberately side-effect free: it performs no requests and
/// does not inspect or mutate account state.
class HuyaMainSession {
  static final Uri checkUri = Uri.https(
    'l.huya.com',
    '/udb_web/udbport2.php',
    const {
      'm': 'HuyaLogin',
      'do': 'checkLogin',
      'callback': 'simpleLiveHuya',
    },
  );

  static final Uri callbackUri = Uri.https(
    'l.huya.com',
    '/udb_web/udbport2.php',
    const {
      'm': 'HuyaLogin',
      'do': 'huyaCallback',
      'callback': 'simpleLiveHuya',
    },
  );

  /// Decodes a map, JSON object, or JSONP object for the fixed callback name.
  /// Returns null for malformed, non-object, or differently wrapped input.
  static Map<String, dynamic>? decode(dynamic body) {
    if (body is Map) {
      try {
        return Map<String, dynamic>.from(body);
      } on TypeError {
        return null;
      }
    }
    if (body is! String) return null;

    final text = body.trim();
    if (text.isEmpty) return null;
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      final match = RegExp(
        r'^(?:/\*\*/\s*)?simpleLiveHuya\s*\(\s*(\{[\s\S]*\})\s*\)\s*;?$',
      ).firstMatch(text);
      if (match == null) return null;
      try {
        decoded = jsonDecode(match.group(1)!);
      } on FormatException {
        return null;
      }
    }

    if (decoded is! Map) return null;
    try {
      return Map<String, dynamic>.from(decoded);
    } on TypeError {
      return null;
    }
  }
}
