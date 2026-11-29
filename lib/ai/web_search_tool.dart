import 'dart:convert';
import 'dart:io';

/// Keyless internet search & webpage reader for DocHelper AI.
///
/// Only invoked when the user explicitly turns on the "Web search" toggle in
/// the AI screen, keeping the rest of DocHelper 100% offline.
class WebSearchTool {
  WebSearchTool._();

  static const Duration _timeout = Duration(seconds: 12);
  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 14) DocHelper/5.0';

  /// Search DuckDuckGo HTML + Wikipedia API with zero API keys.
  static Future<Map<String, dynamic>> search(
    String query, {
    int maxResults = 5,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const {'ok': false, 'error': 'Search query is empty.'};
    }
    final cap = maxResults.clamp(1, 10);
    final results = <Map<String, String>>[];

    try {
      results.addAll(await _duckDuckGoHtmlSearch(trimmed, cap));
    } catch (_) {
      // Fall through to Wikipedia fallback below.
    }

    if (results.length < cap) {
      try {
        final wiki = await _wikipediaSearch(trimmed, cap - results.length);
        for (final item in wiki) {
          if (results.every((r) => r['url'] != item['url'])) {
            results.add(item);
          }
        }
      } catch (_) {}
    }

    if (results.isEmpty) {
      return {
        'ok': false,
        'query': trimmed,
        'error':
            'No search results retrieved. Check your internet connection or rephrase the query.',
      };
    }

    return {
      'ok': true,
      'query': trimmed,
      'results': results.take(cap).toList(),
    };
  }

  /// Fetch a public HTTP/HTTPS webpage and return clean readable text.
  static Future<Map<String, dynamic>> fetchWebpage(
    String url, {
    int maxChars = 4000,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return {'ok': false, 'error': 'Invalid HTTP/HTTPS URL: $url'};
    }
    if (_isPrivateHost(uri.host)) {
      return {'ok': false, 'error': 'Local or private network URLs are blocked.'};
    }

    final cap = maxChars.clamp(200, 12000);
    try {
      final raw = await _httpGet(uri);
      final cleaned = htmlToPlainText(raw);
      final truncated = cleaned.length > cap;
      return {
        'ok': true,
        'url': uri.toString(),
        'truncated': truncated,
        'text': truncated ? cleaned.substring(0, cap) : cleaned,
      };
    } catch (e) {
      return {'ok': false, 'url': uri.toString(), 'error': 'Fetch failed: $e'};
    }
  }

  static Future<List<Map<String, String>>> _duckDuckGoHtmlSearch(
    String query,
    int limit,
  ) async {
    final uri = Uri.https('html.duckduckgo.com', '/html/', {'q': query});
    final html = await _httpGet(uri);
    final results = <Map<String, String>>[];

    final linkRe = RegExp(
      r'<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>',
      caseSensitive: false,
    );
    final snippetRe = RegExp(
      r'class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)</(?:a|div|span)>',
      caseSensitive: false,
    );

    final links = linkRe.allMatches(html).toList();
    final snippets = snippetRe.allMatches(html).toList();

    for (var i = 0; i < links.length && results.length < limit; i++) {
      var href = decodeHtmlEntities(links[i].group(1) ?? '');
      // Unwrap DuckDuckGo redirect links (`//duckduckgo.com/l/?uddg=...`).
      final uddg = Uri.tryParse(
        href.startsWith('//') ? 'https:$href' : href,
      )?.queryParameters['uddg'];
      if (uddg != null && uddg.isNotEmpty) {
        href = uddg;
      }
      final title = stripTags(links[i].group(2) ?? '').trim();
      final snippet = i < snippets.length
          ? stripTags(snippets[i].group(1) ?? '').trim()
          : '';
      if (title.isEmpty || href.isEmpty) continue;
      results.add({'title': title, 'url': href, 'snippet': snippet});
    }
    return results;
  }

  static Future<List<Map<String, String>>> _wikipediaSearch(
    String query,
    int limit,
  ) async {
    final uri = Uri.https('en.wikipedia.org', '/w/api.php', {
      'action': 'query',
      'list': 'search',
      'srsearch': query,
      'srlimit': '$limit',
      'format': 'json',
      'utf8': '1',
    });
    final body = await _httpGet(uri);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final hits =
        ((decoded['query'] as Map<String, dynamic>?)?['search'] as List?) ??
        const [];
    return [
      for (final item in hits.cast<Map<String, dynamic>>())
        {
          'title': '${item['title'] ?? ''} - Wikipedia',
          'url':
              'https://en.wikipedia.org/wiki/${Uri.encodeComponent((item['title'] as String? ?? '').replaceAll(' ', '_'))}',
          'snippet': stripTags(item['snippet'] as String? ?? '').trim(),
        },
    ];
  }

  static Future<String> _httpGet(Uri uri) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.9');
      final response = await request.close().timeout(_timeout);
      if (response.statusCode < 200 || response.statusCode >= 400) {
        throw HttpException('HTTP ${response.statusCode}', uri: uri);
      }
      // Cap response download at 1 MiB to protect phone memory.
      final bytes = <int>[];
      await for (final chunk in response.timeout(_timeout)) {
        bytes.addAll(chunk);
        if (bytes.length >= 1024 * 1024) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      client.close(force: true);
    }
  }

  static bool _isPrivateHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' ||
        lower.endsWith('.local') ||
        lower == '::1' ||
        lower == '0.0.0.0') {
      return true;
    }
    final ip = InternetAddress.tryParse(lower);
    if (ip == null) return false;
    if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
    final raw = ip.rawAddress;
    if (raw.length == 4) {
      if (raw[0] == 10) return true;
      if (raw[0] == 127) return true;
      if (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31) return true;
      if (raw[0] == 192 && raw[1] == 168) return true;
    }
    return false;
  }

  /// Convert HTML markup into compact plain text for LLM context.
  static String htmlToPlainText(String html) {
    var s = html
        .replaceAll(
          RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'<style[\s\S]*?</style>', caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'<noscript[\s\S]*?</noscript>', caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'<(?:br|p|div|li|tr|h[1-6])\b[^>]*>', caseSensitive: false), '\n');
    s = stripTags(s);
    s = s
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return s;
  }

  static String stripTags(String input) =>
      decodeHtmlEntities(input.replaceAll(RegExp(r'<[^>]+>'), ' '))
          .replaceAll(RegExp(r'\s+'), ' ');

  static String decodeHtmlEntities(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ');
}
