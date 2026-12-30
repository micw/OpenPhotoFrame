import 'package:permission_handler/permission_handler.dart';
import 'package:photo_manager/photo_manager.dart';

/// Android Device Photos only. Background scans and resume never prompt.
Future<bool> hasDevicePhotoAccess({bool Function()? canRequest}) async {
  // photo_manager 3.8.3 requests video too on API 34+, even for image-only
  // requests. permission_handler checks READ_MEDIA_IMAGES and, on API 34+,
  // READ_MEDIA_VISUAL_USER_SELECTED directly. Older devices use legacy read.
  final sdk = int.parse(await PhotoManager.systemVersion());
  final permission = sdk >= 33 ? Permission.photos : Permission.storage;
  final status = await permission.status;
  if (status.isGranted || status.isLimited) return true;
  if (canRequest == null || !canRequest()) return false;

  await permission.request();
  // The dialog result alone may not reflect selected-photo access.
  final updated = await permission.status;
  return updated.isGranted || updated.isLimited;
}
