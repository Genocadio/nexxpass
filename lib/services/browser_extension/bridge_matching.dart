part of '../browser_extension_bridge.dart';

// Browser extension bridge: host / registrable-domain matching, record
// projection and response helpers.

String? _nonEmptyOrNull(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

String _trimmedOrEmpty(String? value) => value?.trim() ?? '';

String _schemeOf(String? raw) {
  final value = raw?.trim().toLowerCase() ?? '';
  if (value.startsWith('https://')) return 'https';
  if (value.startsWith('http://')) return 'http';
  return '';
}

Map<String, dynamic> _projectItem(rust.RecordListItem item) {
  return {
    'id': item.uuid,
    'title': item.title,
    'username': item.username,
    'recordType': item.recordType,
    'cardBrand': item.cardBrand ?? '',
    'domain': _extractHost(item.primaryUri ?? item.primaryUri) ?? '',
    // Lets the extension warn before filling an https login into an http page.
    'scheme': _schemeOf(item.primaryUri ?? item.primaryUri),
    'hasTotp': item.hasTotp,
    'favorite': item.favorite,
  };
}

const Set<String> _multiPartPublicSuffixes = {
  'co.uk',
  'org.uk',
  'ac.uk',
  'gov.uk',
  'me.uk',
  'net.uk',
  'com.au',
  'net.au',
  'org.au',
  'edu.au',
  'gov.au',
  'co.jp',
  'ne.jp',
  'or.jp',
  'ac.jp',
  'go.jp',
  'co.nz',
  'org.nz',
  'net.nz',
  'govt.nz',
  'co.za',
  'org.za',
  'gov.za',
  'com.br',
  'org.br',
  'gov.br',
  'com.sg',
  'edu.sg',
  'gov.sg',
  'co.rw',
  'gov.rw',
  'ac.rw',
  'org.rw',
  'co.ke',
  'or.ke',
  'go.ke',
  'co.in',
  'net.in',
  'org.in',
  'gov.in',
  'com.mx',
  'org.mx',
  'gob.mx',
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'com.hk',
  'org.hk',
  'edu.hk',
  'gov.hk',
  'com.tw',
  'org.tw',
  'edu.tw',
  'gov.tw',
  // Private suffixes where each subdomain is a separate site.
  'github.io',
  'gitlab.io',
  'appspot.com',
  'pages.dev',
  'netlify.app',
  'vercel.app',
  'vercel.sh',
  'now.sh',
  'herokuapp.com',
  'web.app',
  'firebaseapp.com',
  'blogspot.com',
  'azurewebsites.net',
  'cloudfront.net',
  's3.amazonaws.com',
  'wordpress.com',
  'tumblr.com',
  'surge.sh',
  'onrender.com',
  'fly.dev',
  'deno.dev',
  'workers.dev',
  'trycloudflare.com',
  'ngrok.io',
  'ngrok.app',
  'ngrok-free.app',
  'repl.co',
  'replit.app',
  'glitch.me',
  'railway.app',
  'render.com',
  'fly.io',
  'streamlit.app',
};

String? _extractHost(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final trimmed = raw.trim().toLowerCase();
  final parsed = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'https://$trimmed',
  );
  var host = parsed?.host ?? '';
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.startsWith('www.') && host.length > 4) {
    host = host.substring(4);
  }
  if (host.isEmpty) return null;
  return host;
}

bool _isIPv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0 || n > 255) return false;
  }
  return true;
}

String _registrableDomain(String normalizedHost) {
  if (normalizedHost.isEmpty) return '';
  if (_isIPv4(normalizedHost) || normalizedHost == 'localhost') {
    return normalizedHost;
  }
  final labels = normalizedHost.split('.');
  if (labels.length < 2) return '';
  final lastTwo = '${labels[labels.length - 2]}.${labels[labels.length - 1]}';
  if (_multiPartPublicSuffixes.contains(lastTwo)) {
    if (labels.length < 3) return '';
    return '${labels[labels.length - 3]}.$lastTwo';
  }
  return lastTwo;
}

bool _hostsMatch(String requestRawHost, String recordRawHost) {
  final reqHost = _extractHost(requestRawHost) ?? '';
  final recHost = _extractHost(recordRawHost) ?? '';
  if (reqHost.isEmpty || recHost.isEmpty) return false;
  if (reqHost == recHost) return true;
  if (_isIPv4(reqHost) || _isIPv4(recHost)) return false;

  // Asymmetric: a credential saved on a parent site covers its subdomains
  // (`example.com` -> `auth.example.com`), but a credential saved on one
  // subdomain never covers the root or a sibling.
  if (reqHost.endsWith('.$recHost')) return true;

  return false;
}

/// Title fallback for authenticator records that have no saved URL.
bool _titleMatchesDomain(String title, String domain) {
  final cleanTitle = title.trim().toLowerCase();
  if (cleanTitle.isEmpty) return false;
  final host = _extractHost(domain) ?? '';
  if (host.isEmpty) return false;
  final registrable = _registrableDomain(host);
  final label = (registrable.isNotEmpty ? registrable : host).split('.').first;
  if (label.length < 3) return false;
  if (cleanTitle == host || cleanTitle.contains(host)) return true;
  final words = cleanTitle
      .split(RegExp(r'[^a-z0-9]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  return words.contains(label);
}

Map<String, dynamic> _ok(String id, Map<String, dynamic> data) => {
  'version': '1.0',
  'id': id,
  'success': true,
  'data': data,
  'timestamp': DateTime.now().millisecondsSinceEpoch,
};

Map<String, dynamic> _err(String id, String code, String message) => {
  'version': '1.0',
  'id': id,
  'success': false,
  'error': {'code': code, 'message': message},
  'timestamp': DateTime.now().millisecondsSinceEpoch,
};
