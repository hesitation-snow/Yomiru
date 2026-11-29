final _uploadedImagePath = RegExp(
    r'^/upload-files/images/\d{6}/[a-fA-F0-9]{24,64}\.(?:jpe?g|png|webp|gif|avif)$');
final _timestamp = RegExp(r'^\d+$');

bool isSiteIllustrationUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host == 'api.lightnovel.fun' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      _uploadedImagePath.hasMatch(uri.path);
}

String illustrationCacheKey(String url) {
  if (!isSiteIllustrationUrl(url)) return url;
  final uri = Uri.parse(url);
  final Map<String, List<String>> parameters;
  try {
    parameters = uri.queryParametersAll;
  } on FormatException {
    return url;
  }
  final signatures = parameters['m'];
  final timestamps = parameters['t'];
  if (signatures?.length != 1 ||
      signatures!.single.isEmpty ||
      timestamps?.length != 1 ||
      !_timestamp.hasMatch(timestamps!.single)) {
    return url;
  }
  final retained = uri.query.split('&').where((part) {
    final name = Uri.decodeQueryComponent(part.split('=').first);
    return name != 'm' && name != 't';
  }).join('&');
  final base = url.substring(0, url.indexOf('?'));
  return retained.isEmpty ? base : '$base?$retained';
}
