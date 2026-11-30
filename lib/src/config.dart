/// Configuration for the RTC Tracker Flutter SDK.
class RtcConfiguration {
  RtcConfiguration({
    required String apiBase,
    required String livekitUrl,
    this.projectKey,
  }) : apiBase = Uri.parse(_trimTrailingSlash(apiBase)),
       livekitUrl = Uri.parse(livekitUrl.trim()) {
    if (projectKey != null && projectKey!.trim().isEmpty) {
      throw ArgumentError.value(
        projectKey,
        'projectKey',
        'Project API key is required.',
      );
    }
    if (projectKey != null && !projectKey!.startsWith('rtc_project_')) {
      throw ArgumentError.value(
        projectKey,
        'projectKey',
        'Expected a key starting with rtc_project_.',
      );
    }
    if (!(this.apiBase.scheme == 'http' || this.apiBase.scheme == 'https')) {
      throw ArgumentError.value(
        apiBase,
        'apiBase',
        'Use an http:// or https:// URL.',
      );
    }
    if (!(this.livekitUrl.scheme == 'ws' || this.livekitUrl.scheme == 'wss')) {
      throw ArgumentError.value(
        livekitUrl,
        'livekitUrl',
        'Use a ws:// or wss:// URL.',
      );
    }
  }

  /// Base URL of the tracker token API, for example
  /// `https://primertc.io/api`.
  final Uri apiBase;

  /// LiveKit signaling URL, for example
  /// `wss://livekit.primertc.io`.
  final Uri livekitUrl;

  /// Project credential used to authorize token requests.
  ///
  /// In production, load this from your own backend rather than shipping it
  /// inside the app binary. The SDK accepts it as a convenience for demos and
  /// trusted first-party apps.
  final String? projectKey;

  /// Full URL for token issuance.
  Uri get tokenEndpoint => Uri.parse('${apiBase.toString()}/token');

  static String _trimTrailingSlash(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return trimmed;
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  @override
  String toString() =>
      'RtcConfiguration(apiBase: $apiBase, livekitUrl: $livekitUrl, '
      'projectKey: ${projectKey == null ? "not configured" : "[REDACTED]"})';
}
