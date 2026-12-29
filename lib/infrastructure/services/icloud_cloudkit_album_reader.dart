import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

class ICloudAlbumSyncException implements Exception {
  const ICloudAlbumSyncException(this.message);

  final String message;

  @override
  String toString() => 'iCloud sync failed: $message';
}

typedef AlbumDownload = ({String url, String checksum});

class ICloudCloudKitAlbumReader {
  ICloudCloudKitAlbumReader(this._dio, this._timeout);

  static const _database = '/database/1/com.apple.photos.cloud/production';
  static const _queryName =
      'CPLAssetAndMasterByAssetDateWithoutHiddenOrDeleted';
  static const _pageLimit = 100;

  /// Apple makes no Medium JPEG of photos with this many pixels or fewer.
  static const _maxPixelsWithoutMedium = 2048 * 1536;
  static const cachePrefix = 'icloud-ck-';
  static final cacheKeyPattern = RegExp('^$cachePrefix[a-f0-9]{64}\$');
  static final _partitionHost = RegExp(
    r'^(?:p[0-9]+-)?ckdatabasews\.icloud\.com$',
  );

  final Dio _dio;
  final Duration _timeout;

  // A null download still represents a photo in the remote inventory.
  Future<Map<String, AlbumDownload?>> read(String token) async {
    final resolved = await _post(
      Uri.https(
        'ckdatabasews.icloud.com',
        '$_database/public/records/resolve',
        {'remapEnums': 'true'},
      ),
      {
        'shortGUIDs': [
          {'value': token},
        ],
      },
      'resolve',
    );
    final results = resolved['results'];
    if (results is! List || results.length != 1 || results.single is! Map) {
      throw const ICloudAlbumSyncException('Invalid CloudKit resolve result');
    }
    final result = results.single as Map;
    final zone = result['zoneID'];
    final access = result['anonymousPublicAccess'];
    if (_hasError(result) || zone is! Map<String, dynamic> || access is! Map) {
      throw const ICloudAlbumSyncException(
        'CloudKit album is not publicly accessible',
      );
    }
    final zoneName = zone['zoneName'];
    final owner = zone['ownerRecordName'];
    final credential = access['token'];
    final partition = _httpsUri(access['databasePartition']);
    if (!_nonEmpty(zoneName) ||
        !_nonEmpty(owner) ||
        !_nonEmpty(credential) ||
        partition == null ||
        !_partitionHost.hasMatch(partition.host) ||
        (partition.path.isNotEmpty && partition.path != '/') ||
        partition.hasQuery) {
      throw const ICloudAlbumSyncException(
        'Invalid CloudKit album zone or partition',
      );
    }

    final queryUrl = Uri.https(
      partition.host,
      '$_database/shared/records/query',
      {'remapEnums': 'true', 'publicAccessAuthToken': credential as String},
    );
    final records = await _listRecords(queryUrl, zone);
    final masters = <String, Map>{};
    final assets = <String, Map>{};
    for (final record in records) {
      if (record is! Map || _hasError(record)) {
        throw const ICloudAlbumSyncException(
          'Invalid record in CloudKit listing',
        );
      }
      final name = record['recordName'];
      final fields = record['fields'];
      if (!_nonEmpty(name) || fields is! Map) {
        throw const ICloudAlbumSyncException(
          'Invalid CloudKit record name or fields',
        );
      }
      switch (record['recordType']) {
        case 'CPLMaster':
          masters[name as String] = fields;
        case 'CPLAsset':
          assets[name as String] = fields;
        default:
          throw const ICloudAlbumSyncException(
            'Unexpected CloudKit record type',
          );
      }
    }
    if (assets.isEmpty && masters.isNotEmpty) {
      throw const ICloudAlbumSyncException(
        'CloudKit listing has no asset records',
      );
    }

    final photos = <String, AlbumDownload?>{};
    for (final entry in assets.entries) {
      final asset = entry.value;
      final ref = _field(asset, 'masterRef');
      final master = ref is Map ? masters[ref['recordName']] : null;
      if (master == null) {
        throw const ICloudAlbumSyncException(
          'CloudKit asset is missing its master record',
        );
      }
      final type =
          _field(master, 'itemType') ?? _field(master, 'resOriginalFileType');
      final duration = _field(asset, 'duration');
      if (_isVideoType(type) || (duration is num && duration > 0)) continue;

      final identity = jsonEncode([partition.host, owner, zoneName, entry.key]);
      final key = '$cachePrefix${sha256.convert(utf8.encode(identity))}';
      photos[key] =
          _jpeg(asset, 'resJPEGMed') ??
          _jpeg(master, 'resJPEGMed') ??
          _smallPhoto(asset, master);
    }
    return photos;
  }

  Future<List<dynamic>> _listRecords(Uri url, Map<String, dynamic> zone) async {
    final seenMarkers = <String>{};
    final records = <dynamic>[];
    String? marker;
    for (var page = 0; page < _pageLimit; page++) {
      final response = await _post(url, {
        'query': {
          'recordType': _queryName,
          'filterBy': [
            {
              'fieldName': 'direction',
              'comparator': 'EQUALS',
              'fieldValue': {'value': 'ASCENDING', 'type': 'STRING'},
            },
          ],
        },
        'zoneID': zone,
        'resultsLimit': 200,
        if (marker != null) 'continuationMarker': marker,
      }, 'list');
      final pageRecords = response['records'];
      if (pageRecords is! List) {
        throw const ICloudAlbumSyncException(
          'CloudKit response is missing its record list',
        );
      }
      records.addAll(pageRecords);
      final next = response['continuationMarker'];
      if (next == null || next == '') return records;
      if (next is! String || !seenMarkers.add(next)) {
        throw const ICloudAlbumSyncException(
          'Invalid CloudKit continuation marker',
        );
      }
      marker = next;
    }
    throw const ICloudAlbumSyncException(
      'CloudKit listing exceeded the page limit',
    );
  }

  Future<Map<String, dynamic>> _post(
    Uri url,
    Map<String, dynamic> body,
    String operation,
  ) async {
    try {
      final response = await _dio.postUri<String>(
        url,
        data: jsonEncode(body),
        options: Options(
          contentType: 'text/plain',
          headers: {'Origin': 'https://www.icloud.com'},
          responseType: ResponseType.plain,
          receiveTimeout: _timeout,
          followRedirects: false,
          validateStatus: (status) => status != null,
        ),
      );
      if (response.statusCode != 200) {
        throw ICloudAlbumSyncException(
          'CloudKit $operation returned HTTP ${response.statusCode}',
        );
      }
      final data = jsonDecode(response.data ?? '');
      if (data is! Map<String, dynamic> || _hasError(data)) {
        throw ICloudAlbumSyncException(
          'CloudKit $operation returned an error or invalid data',
        );
      }
      return data;
    } on DioException catch (error) {
      throw ICloudAlbumSyncException(
        'CloudKit $operation request failed (${error.type.name})',
      );
    } on FormatException {
      throw ICloudAlbumSyncException(
        'CloudKit $operation returned invalid JSON',
      );
    }
  }

  static Object? _field(Map fields, String name) {
    final field = fields[name];
    return field is Map ? field['value'] : null;
  }

  static bool _isVideoType(Object? type) {
    if (type is! String) return false;
    return type.contains('movie') ||
        type.contains('video') ||
        type == 'public.mpeg-4';
  }

  /// The full photo if it is a JPEG, or else its thumbnail. Returns null for
  /// larger photos: their Medium JPEG should exist, and a cached copy of it is
  /// better than a thumbnail.
  static AlbumDownload? _smallPhoto(Map asset, Map master) {
    // The edited version is on the asset. The master has the photo before edits.
    final edited = _field(asset, 'adjustmentType') != null;
    final fields = edited ? asset : master;
    final full = edited ? 'resJPEGFull' : 'resOriginal';
    final width = _field(fields, '${full}Width');
    final height = _field(fields, '${full}Height');
    if (width is! num ||
        height is! num ||
        width <= 0 ||
        height <= 0 ||
        width * height > _maxPixelsWithoutMedium) {
      return null;
    }
    return _jpeg(fields, full) ?? _jpeg(fields, 'resJPEGThumb');
  }

  static AlbumDownload? _jpeg(Map fields, String name) {
    if (_field(fields, '${name}FileType') != 'public.jpeg') return null;
    final resource = _field(fields, '${name}Res');
    if (resource is! Map) return null;
    final checksum = resource['fileChecksum'];
    final url = resource['downloadURL'];
    if (url is! String || checksum is! String || checksum.isEmpty) return null;
    final link = url.replaceAll(r'${f}', 'photo.jpg');
    final uri = _httpsUri(link);
    if (uri == null || !uri.host.endsWith('.icloud-content.com')) return null;
    // Keep the signed URL verbatim after substituting the filename.
    return (url: link, checksum: checksum);
  }

  static Uri? _httpsUri(Object? value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    return uri;
  }

  static bool _hasError(Map data) =>
      data['serverErrorCode'] != null || data['error'] != null;

  static bool _nonEmpty(Object? value) => value is String && value.isNotEmpty;
}
