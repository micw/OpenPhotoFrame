import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;
import 'package:xml/xml.dart';

class NextcloudPublicShare {
  const NextcloudPublicShare({
    required this.webDavUrl,
    required this.user,
    this.password = '',
  });

  final String webDavUrl;
  final String user;
  final String password;

  factory NextcloudPublicShare.fromPublicLink(String link) {
    if (link.isEmpty) {
      throw ArgumentError('Nextcloud public link cannot be empty');
    }

    final uri = Uri.parse(link);
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    final share = RegExp(r'/(?:index\.php/)?s/[^/]+$').firstMatch(path);
    if (path.isEmpty ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        (share == null && uri.pathSegments.contains('s'))) {
      throw const FormatException('Invalid Nextcloud public share link');
    }

    // Only a standard share route identifies the installation path. Custom
    // proxy links historically use the root endpoint and the last token.
    final installation = share == null ? '' : path.substring(0, share.start);
    final endpoint = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '$installation/public.php/webdav',
    );
    return NextcloudPublicShare(
      webDavUrl: endpoint.toString(),
      user: Uri.decodeComponent(path.substring(path.lastIndexOf('/') + 1)),
    );
  }
}

class WebDavRemoteEntry {
  const WebDavRemoteEntry({
    required this.path,
    required this.name,
    required this.isDirectory,
    this.modifiedAt,
    this.sizeBytes,
    this.etag,
  });

  final String path;
  final String name;
  final bool isDirectory;
  final DateTime? modifiedAt;
  final int? sizeBytes;
  final String? etag;
}

abstract class WebDavRemoteClient {
  /// Return every child, or throw. A successful empty list permits cleanup.
  Future<List<WebDavRemoteEntry>> readDir(String path);

  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    void Function(int count, int total)? onProgress,
    Duration? idleTimeout,
  });
}

typedef WebDavRemoteClientFactory = WebDavRemoteClient Function({
  required String webDavUrl,
  required String user,
  required String password,
  bool allowInvalidCertificate,
});

WebDavRemoteClient createWebDavRemoteClientImpl({
  required String webDavUrl,
  required String user,
  required String password,
  bool allowInvalidCertificate = false,
}) {
  return WebDavRemoteClientImpl(
    webDavUrl: webDavUrl,
    user: user,
    password: password,
    allowInvalidCertificate: allowInvalidCertificate,
  );
}

class WebDavRemoteClientImpl implements WebDavRemoteClient {
  static const Duration _defaultConnectTimeout = Duration(minutes: 2);

  WebDavRemoteClientImpl({
    required String webDavUrl,
    required String user,
    required String password,
    bool allowInvalidCertificate = false,
  }) : _client = webdav.newClient(
          webDavUrl,
          user: user,
          password: password,
          debug: false,
        ) {
    if (allowInvalidCertificate) {
      // Opt-in: trust self-signed/invalid TLS certs for this WebDAV server.
      // Scoped to this client only; the GitHub updater stays strict.
      _client.c.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient()
          ..badCertificateCallback = (cert, host, port) => true,
      );
    }
  }

  final webdav.Client _client;

  @override
  Future<List<WebDavRemoteEntry>> readDir(String path) async {
    _client.setConnectTimeout(_defaultConnectTimeout.inMilliseconds);
    // webdav_client.readDir silently drops failed resources from a 207.
    // Inspect each result instead: partial scans must never authorize deletion.
    final directory = path.endsWith('/') ? path : '$path/';
    final response = await _client.c.wdPropfind(
      _client,
      _encodePath(directory),
      true,
      '<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/>'
      '<getlastmodified/><getetag/></prop></propfind>',
    );
    final root = XmlDocument.parse(response.data as String).rootElement;
    if (root.name.local != 'multistatus' || root.name.namespaceUri != 'DAV:') {
      throw const FormatException('Expected WebDAV multistatus');
    }

    final parent = _pathOf(response.realUri);
    final entries = <WebDavRemoteEntry>[];
    var foundDirectory = false;
    for (final result in root.childElements) {
      if (result.name.local == 'responsedescription') continue;
      if (result.name.local != 'response' ||
          result.name.namespaceUri != 'DAV:') {
        throw const FormatException('Unexpected WebDAV listing result');
      }
      final href = result
          .findElements('href', namespace: 'DAV:')
          .single
          .innerText;
      if (href.isEmpty) throw const FormatException('Missing WebDAV path');
      final resource = _pathOf(Uri.parse(href));
      final props = _properties(result);
      final type = props['resourcetype']!;
      final isDirectory =
          type.getElement('collection', namespace: 'DAV:') != null;
      if (resource == parent && isDirectory && !foundDirectory) {
        foundDirectory = true;
        continue;
      }
      final name = resource.split('/').last;
      if (name.isEmpty || resource != '$parent/$name') {
        throw const FormatException('Unexpected WebDAV resource path');
      }
      final size = props['getcontentlength']?.innerText.trim();
      final modified = props['getlastmodified']?.innerText.trim();
      final etag = props['getetag']?.innerText.trim();
      entries.add(
        WebDavRemoteEntry(
          name: name,
          path: '$directory$name${isDirectory ? '/' : ''}',
          isDirectory: isDirectory,
          sizeBytes: size == null || size.isEmpty ? null : int.parse(size),
          modifiedAt: modified == null || modified.isEmpty
              ? null
              : HttpDate.parse(modified),
          etag: etag == null || etag.isEmpty ? null : etag,
        ),
      );
    }
    if (!foundDirectory) {
      throw const FormatException('Missing WebDAV directory response');
    }
    return entries;
  }

  static String _encodePath(String path) =>
      path.split('/').map(Uri.encodeComponent).join('/');

  static String _pathOf(Uri uri) =>
      Uri.decodeComponent(uri.path).replaceFirst(RegExp(r'/$'), '');

  static Map<String, XmlElement> _properties(XmlElement result) {
    final properties = <String, XmlElement>{};
    for (final group in result.findElements('propstat', namespace: 'DAV:')) {
      final status = group
          .findElements('status', namespace: 'DAV:')
          .single
          .innerText;
      final code = status.trim().split(RegExp(r'\s+'))[1];
      if (code == '404') continue; // Optional properties may be unavailable.
      if (code != '200') {
        throw FormatException('WebDAV property error: $status');
      }
      final prop = group.findElements('prop', namespace: 'DAV:').single;
      for (final child in prop.childElements) {
        if (child.name.namespaceUri == 'DAV:') {
          properties[child.name.local] = child;
        }
      }
    }
    if (!properties.containsKey('resourcetype') ||
        result.getElement('status', namespace: 'DAV:') != null) {
      throw const FormatException('Incomplete WebDAV resource');
    }
    return properties;
  }

  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    void Function(int count, int total)? onProgress,
    Duration? idleTimeout,
  }) async {
    _client.setConnectTimeout(_defaultConnectTimeout.inMilliseconds);
    _client.setReceiveTimeout(0);

    final cancelToken = CancelToken();
    Timer? idleTimer;

    void restartIdleTimer() {
      final timeout = idleTimeout;
      if (timeout == null) {
        return;
      }

      idleTimer?.cancel();
      idleTimer = Timer(timeout, () {
        if (!cancelToken.isCancelled) {
          cancelToken.cancel(
            'Download stalled for ${timeout.inMinutes} minutes while fetching $remotePath',
          );
        }
      });
    }

    restartIdleTimer();

    try {
      await _client.read2File(
        _encodePath(remotePath),
        localPath,
        cancelToken: cancelToken,
        onProgress: (count, total) {
          restartIdleTimer();
          onProgress?.call(count, total);
        },
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw TimeoutException(
          idleTimeout == null
              ? 'Download was cancelled'
              : 'Download stalled for more than ${idleTimeout.inMinutes} minutes',
          idleTimeout,
        );
      }
      rethrow;
    } finally {
      idleTimer?.cancel();
    }
  }
}