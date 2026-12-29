# Plan: Support new public iCloud Shared Albums

**Status, 29 December 2026:** done, released in 1.12.8. One rule below no longer applies: the app does not always use the Medium JPEG. Apple makes none for photos with 2048 × 1536 pixels or fewer. Since 1.12.12, the app downloads the original of those photos, or the thumbnail if the original is not a JPEG. If a small photo was edited, it uses only the edited version.

## Scope

- Support `https://photos.icloud.com/shared/album/<token>` in the existing iCloud source.
- Keep support for `https://www.icloud.com/sharedalbum/#<token>` and `https://www.icloud.com/photos/<token>`.
- Allow new and legacy URLs in the same list. Keep existing configuration keys and inline comments.
- Download only Medium JPEG (`resJPEGMedRes`) for CloudKit albums. Do not add a quality setting or change the slideshow.

## Evidence

All five photos in the public test album returned valid Medium JPEGs. Three were 2048 × 1536 and two were 1536 × 2048. The JPEGs used 5.4 MB in total, versus 15.5 MB for the originals. This suits 1080p playback; 4K screens will upscale the JPEGs. These dimensions describe the sample, not an Apple guarantee.

The same share resolved without an Apple ID. CloudKit returned an anonymous access token, a partition URL, and an album zone. The shared record query returned `CPLAsset` and `CPLMaster` records. The Medium JPEG resources included signed download URLs and content checksums.

## Implementation

1. **Classify the URL.** Use one parser for settings validation and routing in `lib/infrastructure/services/icloud_album_source_config.dart`. Return a backend and token. Match supported iCloud hosts and paths explicitly. Read the new token from its path, not from a fragment. Keep legacy token extraction and configuration round-trips. Ignore full-line comments in both settings screens. Keep the existing rule that other invalid entries disable the source. Do not retry a failed CloudKit album through the legacy API.
2. **Add a CloudKit reader.** Put the new reader beside `icloud_album_sync_service.dart`. Call `public/records/resolve` in `com.apple.photos.cloud`. Query `CPLAssetAndMasterByAssetDateWithoutHiddenOrDeleted` on the returned shared partition. Send the zone and `publicAccessAuthToken` with each query page. Follow continuation markers and join asset records to masters by `masterRef`, including across pages. Treat CloudKit error payloads, malformed records, missing references, and unfinished pagination as incomplete listings. Accept an explicit, valid empty listing.
3. **Use one JPEG resource.** Skip videos and use the still image for Live Photos. Prefer the Medium JPEG on the asset record, then use the same resource on its master. Require JPEG file type and a usable URL and checksum. If neither record supplies one, log a count and skip the download. Keep the photo ID in the remote inventory so cleanup cannot delete a cached copy. Do not use thumbnails, originals, or format conversion.
4. **Reuse the sync workflow.** Keep the legacy `webstream`, `webasseturls`, derivative selection, and filenames. Merge both backends into a common inventory and download list. Scope CloudKit cache keys to the partition, zone owner, zone name, and asset record name. Use filesystem-safe keys in a separate namespace, without share tokens or signed URLs. Deduplicate by cache key, not by content checksum. Map each legacy checksum to all matching GUIDs within its album. Keep each URL with its selected checksum for the `.key` sidecar. Keep progress callbacks, timeouts, and free-space checks. Check that a CloudKit download is a JPEG before replacing an existing file. Leave the cached photo and sidecar unchanged if the download or validation fails.
5. **Guard cleanup.** Run orphan cleanup only after every configured album returns a complete inventory. Require a valid `photos` list from the legacy reader and collect legacy GUIDs before selecting derivatives. Keep download availability separate from inventory membership. One failed album must not block healthy downloads. Report total failure only if no album returns a valid listing, including an empty listing. Limit cleanup to iCloud-owned files: the CloudKit namespace and legacy JPEGs marked by `.jpg.key` sidecars. Never delete unmarked legacy JPEGs or unrelated uploads and WebDAV photos.
6. **Guard network requests.** Verify separate HTTPS host rules for CloudKit partitions and asset CDNs. Disable redirects for CloudKit requests and downloads. Never send the anonymous API credential to the CDN. Remove tokens and signed URLs from both backends’ logs and surfaced errors, including raw Dio exceptions. Keep signed URLs in memory for the current sync only.
7. **Update the settings copy.** Show both link styles in `lib/l10n/app_en.arb`, `lib/l10n/app_de.arb`, and the web settings in `lib/infrastructure/services/web_server_service.dart`. Regenerate Flutter localizations.

## Verification

- Test both legacy forms, new path token parsing, comments, invalid entries, and mixed-list round-trips through Flutter and web settings.
- Use an injectable HTTP client with synthetic fixtures for resolution, pagination, cross-page pairing, and empty albums. Test HTTP 200 error payloads, malformed responses, untrusted hosts, redirects, repeated markers, and redacted errors.
- Test Medium JPEG preference, missing or invalid Medium JPEG, videos, and Live Photo stills. Assert that the reader never requests originals.
- Test legacy-only, new-only, and mixed syncs. Check legacy filenames, derivative selection, and distinct legacy GUIDs with identical checksums. Test repeated links to one zone and equal record names across different zones. Verify checksum-based cache updates.
- Test healthy CloudKit with malformed legacy data, and a valid empty album with a failed album. Verify that incomplete listings disable cleanup without blocking healthy downloads.
- Verify that missing JPEGs, failed downloads, and non-JPEG responses preserve cached files and sidecars. Test cleanup with all albums empty, an iCloud cache, a web upload, and a WebDAV photo.
- Run targeted Flutter tests and static analysis, then the full test suite. Smoke-test the public test album and a working legacy album in a separate manual check. Do not store share URLs from live albums or signed URLs in fixtures or documentation.
