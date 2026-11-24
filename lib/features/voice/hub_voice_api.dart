import 'dart:convert';

import 'package:http/http.dart' as http;

/// A join ticket: everything the client needs and nothing it should keep.
class HubVoiceTicket {
  const HubVoiceTicket({
    required this.url,
    required this.token,
    required this.room,
    required this.identity,
  });

  final String url;
  final String token;
  final String room;
  final String identity;
}

class HubVoiceApiException implements Exception {
  const HubVoiceApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? 'HubVoiceApiException: $message'
      : 'HubVoiceApiException($statusCode): $message';
}

/// The one call this app makes to the server before a voice call starts.
///
/// The LiveKit API secret signs any room on that SFU, so it can never ship in the app. What ships
/// is a bearer that buys one short-lived join token at a time; the signing happens on the host that
/// already holds the key pair.
class HubVoiceApi {
  const HubVoiceApi({required this.endpoint, required this.bearer});

  final String endpoint;
  final String bearer;

  Future<HubVoiceTicket> mint({String? room, String? identity}) async {
    final uri = Uri.parse('${endpoint.replaceAll(RegExp(r'/+$'), '')}/token');
    final body = <String, Object?>{};
    if (room != null && room.isNotEmpty) body['room'] = room;
    if (identity != null && identity.isNotEmpty) body['identity'] = identity;

    final http.Response res;
    try {
      res = await http
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $bearer',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      throw HubVoiceApiException('token request failed: $e');
    }
    if (res.statusCode == 401) {
      throw HubVoiceApiException(
        'voice token rejected (check the call secret in settings)',
        statusCode: 401,
      );
    }
    if (res.statusCode != 200) {
      throw HubVoiceApiException('token endpoint returned ${res.statusCode}',
          statusCode: res.statusCode);
    }
    final decoded = jsonDecode(res.body);
    if (decoded is! Map) {
      throw const HubVoiceApiException('token response is not an object');
    }
    final url = decoded['url'];
    final token = decoded['token'];
    if (url is! String || token is! String || url.isEmpty || token.isEmpty) {
      throw const HubVoiceApiException('token response is missing url or token');
    }
    return HubVoiceTicket(
      url: url,
      token: token,
      room: (decoded['room'] as String?) ?? '',
      identity: (decoded['identity'] as String?) ?? '',
    );
  }
}
