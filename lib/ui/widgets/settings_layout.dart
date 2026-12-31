import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';

enum SettingsPage {
  sources(Icons.photo_library_outlined),
  slideshow(Icons.slideshow_rounded),
  overlays(Icons.access_time_rounded),
  schedule(Icons.bedtime_outlined),
  system(Icons.tablet_android_rounded),
  updates(Icons.system_update_rounded),
  about(Icons.info_outline_rounded);

  const SettingsPage(this.icon);
  final IconData icon;

  String title(AppLocalizations text) => switch (this) {
    sources => text.settingsSources,
    slideshow => text.sectionSlideshow,
    overlays => text.settingsOverlays,
    schedule => text.settingsSchedule,
    system => text.settingsSystem,
    updates => text.settingsUpdates,
    about => text.about,
  };
}

/// The shell owns navigation only. The settings route keeps the edit session
/// alive when a detail is hidden, the keyboard opens or the layout changes.
class SettingsLayout extends StatefulWidget {
  const SettingsLayout({
    super.key,
    required this.summaries,
    required this.detail,
    required this.preview,
    required this.onExit,
    this.adminWarning,
  });

  final Map<SettingsPage, String> summaries;
  final Widget Function(SettingsPage page) detail;
  final Widget preview;
  final void Function({bool didPop}) onExit;
  final Widget? adminWarning;

  @override
  State<SettingsLayout> createState() => _SettingsLayoutState();
}

class _SettingsLayoutState extends State<SettingsLayout> {
  SettingsPage? _selected;
  // Reparent the active controls across the breakpoint instead of disposing
  // the context that awaits an open choice or playback dialog.
  final _controls = GlobalKey();

  void _select(SettingsPage? page) {
    FocusScope.of(context).unfocus();
    setState(() => _selected = page);
  }

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final wide = width >= 840;
    final showDetail = !wide && _selected != null;
    final page = _selected ?? SettingsPage.sources;
    final rail = (width * .315).clamp(282.0, 348.0);
    void back({bool didPop = false}) {
      if (showDetail && !didPop) {
        _select(null);
      } else {
        widget.onExit(didPop: didPop);
      }
    }

    return PopScope<void>(
      // A completed Cupertino swipe on the outer route still saves the draft.
      canPop: !showDetail && Theme.of(context).platform == TargetPlatform.iOS,
      onPopInvokedWithResult: (didPop, _) => back(didPop: didPop),
      child: Scaffold(
        appBar: AppBar(
          centerTitle: false,
          scrolledUnderElevation: 0,
          leading: IconButton(
            tooltip: showDetail ? text.settingsBack : text.settingsClose,
            onPressed: back,
            icon: const Icon(Icons.arrow_back),
          ),
          titleSpacing: 0,
          title: Row(
            children: [
              if (wide)
                SizedBox(
                  width: rail - kToolbarHeight + 24,
                  child: Text(text.settings, overflow: TextOverflow.ellipsis),
                ),
              Expanded(
                child: Text(
                  wide || showDetail ? page.title(text) : text.settings,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: wide
              ? Row(
                  children: [
                    SizedBox(
                      width: rail,
                      child: _menu(text, selected: page),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: _pane(page, wide: true)),
                  ],
                )
              : showDetail
              ? _pane(page, wide: false)
              : _menu(text),
        ),
      ),
    );
  }

  Widget _menu(AppLocalizations text, {SettingsPage? selected}) {
    final wide = selected != null;
    final colors = Theme.of(context).colorScheme;
    final pages = widget.summaries.keys;
    Widget tile(SettingsPage page) {
      final active = selected == page;
      return Material(
        color: active ? colors.secondaryContainer : Colors.transparent,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          key: ValueKey('settings-${page.name}'),
          selected: active,
          selectedColor: colors.primary,
          dense: wide,
          visualDensity: wide ? VisualDensity.compact : VisualDensity.standard,
          minLeadingWidth: 24,
          leading: Icon(
            page.icon,
            color: active || !wide ? colors.primary : colors.onSurfaceVariant,
          ),
          title: Text(
            page.title(text),
            style: TextStyle(
              fontWeight: FontWeight.w500,
              fontSize: wide ? 15.5 : 16,
            ),
          ),
          subtitle: Text(
            widget.summaries[page]!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
          ),
          trailing: wide ? null : const Icon(Icons.chevron_right),
          onTap: () => _select(page),
        ),
      );
    }

    return ListView(
      key: PageStorageKey('settings-menu-$wide'),
      primary: false,
      padding: EdgeInsets.fromLTRB(wide ? 12 : 16, 8, wide ? 12 : 16, 16),
      children: [
        if (widget.adminWarning != null) widget.adminWarning!,
        if (wide)
          ...pages.map(tile)
        else ...[
          SizedBox(height: _previewHeight(context), child: widget.preview),
          SettingsHeading(text.settingsMedia),
          SettingsGroup(pages.take(3).map(tile).toList()),
          SettingsHeading(text.settingsDevice),
          SettingsGroup(pages.skip(3).map(tile).toList()),
        ],
      ],
    );
  }

  double _previewHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 620 ? 138 : 174;

  Widget _pane(SettingsPage page, {required bool wide}) {
    final inset = wide ? 24.0 : 16.0;
    final content = KeyedSubtree(key: _controls, child: widget.detail(page));
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 770),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: page == SettingsPage.overlays
              ? _OverlayPane(
                  height: _previewHeight(context),
                  preview: widget.preview,
                  child: content,
                )
              : SingleChildScrollView(
                  key: PageStorageKey(page),
                  padding: const EdgeInsets.only(top: 8, bottom: 28),
                  child: content,
                ),
        ),
      ),
    );
  }
}

class _OverlayPane extends StatelessWidget {
  const _OverlayPane({
    required this.height,
    required this.preview,
    required this.child,
  });
  final double height;
  final Widget preview;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, pane) {
      // Pin only when there is room for roughly four rows below the preview.
      final pin =
          pane.maxHeight >=
          height + 12 + 4 * MediaQuery.textScalerOf(context).scale(64);
      final image = Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: SizedBox(height: height, child: preview),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pin) image,
          Expanded(
            child: LayoutBuilder(
              builder: (context, view) {
                return SingleChildScrollView(
                  key: const PageStorageKey(SettingsPage.overlays),
                  physics: const ClampingScrollPhysics(),
                  child: Builder(
                    builder: (context) {
                      final position = Scrollable.of(context).position;
                      // On collapse keep the switch under the user's finger. The spare
                      // space at the end recedes as the user scrolls back up.
                      return ListenableBuilder(
                        listenable: position,
                        builder: (_, controls) => ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight:
                                view.maxHeight +
                                (position.hasPixels ? position.pixels : 0),
                          ),
                          child: controls,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!pin) image,
                            child,
                            const SizedBox(height: 24),
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}

class SettingsHeading extends StatelessWidget {
  const SettingsHeading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 16, 8, 8),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    ),
  );
}

class SettingsGroup extends StatelessWidget {
  const SettingsGroup(this.children, {super.key});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    borderRadius: BorderRadius.circular(20),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, child) in children.indexed) ...[
          if (index != 0)
            Divider(
              height: 1,
              indent: 16,
              endIndent: 16,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          child,
        ],
      ],
    ),
  );
}
