/// Where a call goes, and what it is allowed to ask for.
///
/// Baked at build time rather than typed into a settings screen: the endpoint is a property of this
/// fork, and a call is not the place to discover that a URL was mistyped. The bearer is the thin
/// thing the app is allowed to hold -- it buys one join token and nothing else, because the LiveKit
/// API secret that signs any room never leaves the host.
class HubVoiceConfig {
  const HubVoiceConfig({required this.endpoint, required this.bearer});

  final String endpoint;
  final String bearer;

  static const String defaultEndpoint = String.fromEnvironment(
    'HUB_VOICE_ENDPOINT',
    defaultValue: 'https://hub-voice.knowfuse.com',
  );

  static const String defaultBearer = String.fromEnvironment(
    'HUB_VOICE_BEARER',
    defaultValue: '',
  );

  static const HubVoiceConfig built = HubVoiceConfig(
    endpoint: defaultEndpoint,
    bearer: defaultBearer,
  );

  bool get isConfigured => bearer.trim().isNotEmpty;
}
