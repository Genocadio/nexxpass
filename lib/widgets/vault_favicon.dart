import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/settings/providers/settings_provider.dart';
import '../services/favicon_cache.dart';
import '../app/tokens.dart';

const Map<String, String> _knownServices = {
  'spotify': 'spotify.com',
  'github': 'github.com',
  'reddit': 'reddit.com',
  'netflix': 'netflix.com',
  'discord': 'discord.com',
  'google': 'google.com',
  'youtube': 'youtube.com',
  'amazon': 'amazon.com',
  'steam': 'steampowered.com',
  'facebook': 'facebook.com',
  'instagram': 'instagram.com',
  'twitter': 'twitter.com',
  'x': 'x.com',
  'apple': 'apple.com',
  'microsoft': 'microsoft.com',
  'slack': 'slack.com',
  'notion': 'notion.so',
  'paypal': 'paypal.com',
  'ebay': 'ebay.com',
  'twitch': 'twitch.tv',
  'linkedin': 'linkedin.com',
  'dropbox': 'dropbox.com',
  'tiktok': 'tiktok.com',
  'gitlab': 'gitlab.com',
  'bitbucket': 'bitbucket.org',
};

/// Helper to extract clean domain from a URL, title, or package name.
String? extractDomain(String? url, {String? title}) {
  if (url != null && url.trim().isNotEmpty) {
    var raw = url.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }
    try {
      final uri = Uri.parse(raw);
      if (uri.host.isNotEmpty && uri.host.contains('.')) {
        return uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
      }
    } catch (_) {}
  }

  if (title != null && title.trim().isNotEmpty) {
    final t = title.trim().toLowerCase();

    // Check if title is an Android package name (e.g. com.spotify.music)
    if (t.startsWith('com.') || t.startsWith('org.') || t.startsWith('net.')) {
      final parts = t.split('.');
      if (parts.length >= 2) {
        final label = parts[1];
        if (_knownServices.containsKey(label)) {
          return _knownServices[label];
        }
        return '$label.com';
      }
    }

    // Check if title has a domain with dot (e.g. reddit.com)
    if (t.contains('.') && !t.contains(' ') && t.length > 3) {
      var raw = t;
      if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
        raw = 'https://$raw';
      }
      try {
        final uri = Uri.parse(raw);
        if (uri.host.isNotEmpty && uri.host.contains('.')) {
          return uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
        }
      } catch (_) {}
    }

    // Check known brand / service names
    final cleanKey = t.replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (_knownServices.containsKey(cleanKey)) {
      return _knownServices[cleanKey];
    }
  }

  return null;
}

/// A widget that displays a website favicon with automatic fallback to a monogram avatar.
///
/// The image is served from [FaviconCache]'s disk copy whenever one exists;
/// otherwise the monogram shows while a background download runs and the
/// revision listener repaints the moment it lands — no refresh, no spinner
/// and no announcement.
class VaultFavicon extends ConsumerWidget {
  final String? url;
  final String title;
  final double size;
  final double borderRadius;

  const VaultFavicon({
    super.key,
    required this.url,
    required this.title,
    this.size = 40,
    this.borderRadius = AppRadius.md,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final iconsEnabled = ref.watch(websiteIconsEnabledProvider);
    final domain = iconsEnabled ? extractDomain(url, title: title) : null;

    final monogram = _MonogramAvatar(
      title: title,
      size: size,
      borderRadius: borderRadius,
    );

    if (domain == null) {
      return monogram;
    }

    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final decodePx = (size * dpr).round().clamp(16, 256);

    Widget buildImage(String path) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.file(
        File(path),
        width: size,
        height: size,
        cacheWidth: decodePx,
        cacheHeight: decodePx,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) => monogram,
      ),
    );

    final alreadyCached = FaviconCache.instance.cachedPath(domain);
    if (alreadyCached != null) {
      return buildImage(alreadyCached);
    }

    // Kick the idempotent, single-flight resolve (disk probe → silent
    // background download). The body only touches synchronous guards before
    // handing off, so calling it from build() schedules no rebuild itself;
    // the revision listener below is what repaints when something lands.
    FaviconCache.instance.request(domain);

    return ValueListenableBuilder<int>(
      valueListenable: FaviconCache.instance.revision,
      builder: (context, _, _) {
        final cached = FaviconCache.instance.cachedPath(domain);
        if (cached == null) {
          // Still downloading (or failed): the monogram stands in silently.
          return monogram;
        }
        return buildImage(cached);
      },
    );
  }
}

class _MonogramAvatar extends StatelessWidget {
  final String title;
  final double size;
  final double borderRadius;

  const _MonogramAvatar({
    required this.title,
    required this.size,
    required this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initial = title.trim().isNotEmpty
        ? title.trim()[0].toUpperCase()
        : '?';

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          color: theme.colorScheme.onPrimaryContainer,
          fontSize: size * 0.45,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
