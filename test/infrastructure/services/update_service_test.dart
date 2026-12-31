import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_photo_frame/domain/models/update_channel.dart';
import 'package:open_photo_frame/infrastructure/services/json_config_service.dart';
import 'package:open_photo_frame/infrastructure/services/update_service.dart';

class _Device extends UpdatePlatform {
  late Directory temp;
  bool acceptInstall = true;
  @override
  Future<Directory> temporaryDirectory() async => temp;
  @override
  Future<bool> installApk(String path) async {
    expect(await File(path).readAsString(), 'test');
    return acceptInstall;
  }

  bool owner = false;
  final ownerStarted = Completer<void>();
  Completer<bool>? ownerReply;
  List<String> abis = ['armeabi-v7a'];
  String version = '1.12.1';
  @override
  bool get supported => true;
  @override
  Future<String> installedVersion() async => version;
  @override
  Future<bool> isDeviceOwner() async {
    if (!ownerStarted.isCompleted) ownerStarted.complete();
    return ownerReply?.future ?? owner;
  }

  @override
  Future<List<String>> supportedAbis() async => abis;
}

class _Updates extends UpdateService {
  _Updates({
    required super.configProvider,
    required super.dio,
    required super.platform,
  });
  final installs = <UpdateInfo>[];
  @override
  Future<bool> downloadAndInstall(UpdateInfo info) async {
    installs.add(info);
    return true;
  }
}

class _GitHub implements HttpClientAdapter {
  final requests = <Uri>[];
  int developmentStatus = 200;
  bool missingApk = false;
  bool failDownload = false;
  Completer<void>? releaseGate;
  final started = Completer<void>();
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? stream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    requests.add(uri);
    if (uri.host == 'github.com') {
      return ResponseBody.fromString(
        'test',
        failDownload ? 503 : 200,
        headers: {
          Headers.contentLengthHeader: ['4'],
        },
      );
    }
    if (!started.isCompleted) started.complete();
    await releaseGate?.future;
    final dev = uri.path.endsWith('/tags/dev-latest');
    final version = dev ? '1.12.1-dev-0115' : '1.13.0';
    final tag = dev ? 'dev-latest' : 'v$version';
    final name = 'OpenPhotoFrame-$version-armeabi-v7a.apk';
    return ResponseBody.fromString(
      jsonEncode({
        'draft': false,
        'prerelease': dev,
        'tag_name': tag,
        'body': 'Version: $version\n',
        'assets': [
          if (!missingApk)
            {
              'name': name,
              'state': 'uploaded',
              'browser_download_url':
                  'https://github.com/micw/OpenPhotoFrame/releases/download/$tag/$name',
            },
        ],
      }),
      dev ? developmentStatus : 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory root;
  late JsonConfigService config;
  late _Updates service;
  late _GitHub github;
  late _Device device;
  late List<UpdateInfo> prompts;
  JsonConfigService settings() => JsonConfigService(
    documentsDirectoryProvider: () async => root,
    defaultConfigLoader: () async => '{"auto_update_channel":"unknown"}',
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('opf-updater-');
    config = settings();
    await config.load();
    github = _GitHub();
    device = _Device();
    prompts = [];
    service = _Updates(
      configProvider: config,
      dio: Dio()..httpClientAdapter = github,
      platform: device,
    )..onUpdateAvailable = prompts.add;
  });
  tearDown(() async {
    service.dispose();
    config.dispose();
    await root.delete(recursive: true);
  });

  test(
    'unknown channel defaults to stable; disabled checks do not contact GitHub',
    () async {
      expect(config.autoUpdateChannel, UpdateChannel.stable);
      await service.checkForUpdate();
      expect(github.requests, isEmpty);
      config.autoUpdateEnabled = true;
      await service.checkForUpdate();
      expect(
        github.requests.single.path,
        '/repos/micw/OpenPhotoFrame/releases/latest',
      );
      expect(prompts.single.version, '1.13.0');
    },
  );

  test(
    'channel choice survives restart without resetting skips or check time',
    () async {
      config
        ..autoUpdateEnabled = true
        ..autoUpdateSilent = true;
      final stable = (await service.checkForUpdate())!;
      await service.skip(stable);
      final checked = config.autoUpdateLastCheck;
      expect(checked, isNotNull);
      config.autoUpdateChannel = UpdateChannel.development;
      expect(config.autoUpdateSilent, isTrue);
      expect(config.autoUpdateLastCheck, checked);
      expect(config.autoUpdateSkippedVersion, stable.version);
      await config.save();
      final restored = settings();
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.autoUpdateChannel, UpdateChannel.development);
      expect(restored.autoUpdateSilent, isTrue);
      expect(restored.autoUpdateLastCheck, checked);
      expect(restored.autoUpdateSkippedVersion, stable.version);
      github.developmentStatus = 404;
      await service.checkForUpdate();
      expect(service.lastStatus, UpdateCheckStatus.skipped);
      await service.checkForUpdate(manual: true);
      expect(service.lastStatus, UpdateCheckStatus.available);
      expect(prompts, hasLength(2));
    },
  );

  test('only a retired development release falls back to stable', () async {
    config
      ..autoUpdateEnabled = true
      ..autoUpdateChannel = UpdateChannel.development;
    github.developmentStatus = 403;
    await service.checkForUpdate();
    expect(service.lastStatus, UpdateCheckStatus.failed);
    expect(github.requests, hasLength(1));
    expect(config.autoUpdateLastCheck, isNull);
    github.developmentStatus = 404;
    await service.checkForUpdate();
    expect(github.requests[1].path, endsWith('/tags/dev-latest'));
    expect(github.requests.last.path, endsWith('/releases/latest'));
    expect(prompts.single.channel, UpdateChannel.stable);
    expect(config.autoUpdateChannel, UpdateChannel.development);
  });

  test('ABI lookup errors are not classified as incompatible APKs', () async {
    config.autoUpdateEnabled = true;
    device.abis = [];
    await service.checkForUpdate();
    expect(service.lastStatus, UpdateCheckStatus.failed);
    expect(prompts, isEmpty);
  });

  test('missing APK and up to date have distinct outcomes', () async {
    config.autoUpdateEnabled = true;
    github.missingApk = true;
    await service.checkForUpdate();
    expect(service.lastStatus, UpdateCheckStatus.incompatible);
    device.version = '1.13.0-dev-0200';
    await service.checkForUpdate();
    expect(service.lastStatus, UpdateCheckStatus.upToDate);
    expect(prompts, isEmpty);
  });

  test('an in-flight result cannot be shown for a different channel', () async {
    config.autoUpdateEnabled = true;
    github.releaseGate = Completer<void>();
    final old = service.checkForUpdate();
    await github.started.future;
    config.autoUpdateChannel = UpdateChannel.development;
    await config.save();
    github.releaseGate!.complete();
    expect(await old, isNull);
    expect(prompts, isEmpty);
    expect(service.lastStatus, isNull);
  });

  test(
    'a channel change during the owner lookup discards the old result',
    () async {
      config
        ..autoUpdateEnabled = true
        ..autoUpdateSilent = true;
      device.ownerReply = Completer<bool>();
      final old = service.checkForUpdate();
      await device.ownerStarted.future;
      config.autoUpdateChannel = UpdateChannel.development;
      device.ownerReply!.complete(true);
      expect(await old, isNull);
      expect(service.installs, isEmpty);
      expect(prompts, isEmpty);
      expect(config.autoUpdateSilent, isTrue);
    },
  );

  for (final failure in ['none', 'download', 'handoff']) {
    test('manual silent update reports progress (failure: $failure)', () async {
      config
        ..autoUpdateEnabled = true
        ..autoUpdateSilent = true;
      device
        ..owner = true
        ..temp = root
        ..acceptInstall = failure != 'handoff';
      github.failDownload = failure == 'download';
      final updater = UpdateService(
        configProvider: config,
        dio: Dio()..httpClientAdapter = github,
        platform: device,
      );
      addTearDown(updater.dispose);
      final states = <UpdateCheckStatus?>[];
      final progress = <double?>[];
      updater.addListener(() {
        states.add(updater.lastStatus);
        if (updater.lastStatus == UpdateCheckStatus.downloading) {
          progress.add(updater.downloadProgress);
        }
      });
      await updater.checkForUpdate(manual: true);
      expect(states, isNot(contains(UpdateCheckStatus.available)));
      expect(states, containsAllInOrder([
        UpdateCheckStatus.checking,
        UpdateCheckStatus.downloading,
        if (failure != 'download') UpdateCheckStatus.preparingInstall,
        failure == 'none'
            ? UpdateCheckStatus.installStarted
            : UpdateCheckStatus.installFailed,
      ]));
      expect(progress.first, isNull);
      if (failure != 'download') expect(progress, contains(1.0));
      expect(updater.isInstalling, isFalse);
      expect(updater.downloadProgress, isNull);
    });
  }

  test(
    'existing silent preference and owner gate apply on both channels',
    () async {
      config
        ..autoUpdateEnabled = true
        ..autoUpdateSilent = true;
      for (final channel in [UpdateChannel.development, UpdateChannel.stable]) {
        config.autoUpdateChannel = channel;
        expect(config.autoUpdateSilent, isTrue);
        device.owner = false;
        final prompt = await service.checkForUpdate();
        expect(prompts.last, same(prompt));
        expect(prompt!.channel, channel);
        device.owner = true;
        final silent = await service.checkForUpdate();
        expect(service.installs.last, same(silent));
        expect(silent!.channel, channel);
      }
      expect(prompts, hasLength(2));
      expect(service.installs, hasLength(2));
      config.autoUpdateSilent = false;
      config.autoUpdateChannel = UpdateChannel.development;
      await service.checkForUpdate();
      expect(prompts, hasLength(3));
      expect(service.installs, hasLength(2));
    },
  );
}
