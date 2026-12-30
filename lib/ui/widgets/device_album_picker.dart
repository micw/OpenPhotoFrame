import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../l10n/app_localizations.dart';

class DeviceAlbumPicker extends StatelessWidget {
  const DeviceAlbumPicker({
    super.key,
    required this.albums,
    required this.selectedId,
    required this.reload,
    required this.onChanged,
  });

  final List<AssetPathEntity> albums;
  final String? selectedId;
  final VoidCallback reload;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final missing =
        selectedId != null && !albums.any((a) => a.id == selectedId);
    if (albums.isEmpty && !missing) {
      return Row(
        children: [
          Expanded(child: Text(strings.tapToLoadAlbums)),
          TextButton.icon(
            onPressed: reload,
            icon: const Icon(Icons.refresh),
            label: Text(strings.load),
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<String>(
            key: ValueKey(selectedId),
            initialValue: selectedId,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: strings.photoAlbum,
              isDense: true,
            ),
            items: [
              // Never replace a missing selection with the null (all photos) option.
              if (missing)
                DropdownMenuItem<String>(
                  value: selectedId,
                  enabled: false,
                  child: Text(
                    strings.albumUnavailable,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              DropdownMenuItem<String>(
                value: null,
                child: Text(strings.allPhotos),
              ),
              for (final album in albums)
                DropdownMenuItem<String>(
                  value: album.id,
                  child: Text(album.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: onChanged,
          ),
        ),
        IconButton(
          onPressed: reload,
          icon: const Icon(Icons.refresh),
          tooltip: strings.refreshAlbums,
        ),
      ],
    );
  }
}
