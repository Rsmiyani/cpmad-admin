// FILE OVERVIEW:
// Full-screen zoomable photo viewer (lightbox dialog) and clickable thumbnail tile.
// Admins use this to inspect customer cake reference photos in detail, zoom/pan,
// swipe between multiple images, or open the full image in a new browser tab.
// Connects to: used by order detail pages and inquiry pages wherever cake photos appear.

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';

// WHAT: Helper function that pops open the full-screen zoomable image viewer dialog.
// WHY: Centralizes dialog setup so any page can preview network URLs or local assets with one function call.
// INPUTS/STATE: `imageUrls` (online photos), `imageAssets` (bundled local images), `initialIndex`, `title`, `captions`.
// HOW: Does nothing if there are 0 images; otherwise calls Flutter's `showDialog` with a dark 85% backdrop.
/// Opens a full-screen zoomable lightbox dialog for network URLs or local assets.
Future<void> showImagePreviewDialog(
  BuildContext context, {
  List<String> imageUrls = const [],
  List<String> imageAssets = const [],
  int initialIndex = 0,
  String title = 'Reference Photo',
  List<String> captions = const [],
}) {
  final total = imageUrls.length + imageAssets.length;
  if (total == 0) return Future.value();

  // Clamp guarantees `initialIndex` stays safely between 0 and `total - 1` so it never crashes.
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.85),
    builder: (_) => _ImagePreviewDialog(
      imageUrls: imageUrls,
      imageAssets: imageAssets,
      initialIndex: initialIndex.clamp(0, total - 1),
      title: title,
      captions: captions,
    ),
  );
}

// WHAT: The stateful modal popup displaying the zoomed image, title bar, prev/next arrows, and optional caption.
// WHY: Needs `StatefulWidget` so clicking left/right arrows updates `_index` and swaps the displayed photo.
// INPUTS/STATE: Lists of URLs/assets/captions, title, and current `_index` inside its State class.
// HOW: Combines network URLs first and local assets second into one virtual gallery index.
class _ImagePreviewDialog extends StatefulWidget {
  const _ImagePreviewDialog({
    required this.imageUrls,
    required this.imageAssets,
    required this.initialIndex,
    required this.title,
    required this.captions,
  });

  final List<String> imageUrls;
  final List<String> imageAssets;
  final int initialIndex;
  final String title;
  final List<String> captions;

  @override
  State<_ImagePreviewDialog> createState() => _ImagePreviewDialogState();
}

// State class managing which image is currently shown in the gallery.
class _ImagePreviewDialogState extends State<_ImagePreviewDialog> {
  // Currently active image position across network URLs followed by local assets.
  late int _index;

  // Total number of images across both lists.
  int get _total => widget.imageUrls.length + widget.imageAssets.length;
  // True if the current index points to an online URL rather than a local asset.
  bool get _isNetwork => _index < widget.imageUrls.length;
  // Returns the actual URL string or asset path for the currently visible image.
  String get _currentSource => _isNetwork
      ? widget.imageUrls[_index]
      : widget.imageAssets[_index - widget.imageUrls.length];

  @override
  void initState() {
    super.initState();
    // Start viewing the photo the user clicked on.
    _index = widget.initialIndex;
  }

  // WHAT: Opens the currently viewed online photo in an external browser tab.
  // WHY: Lets admins save or inspect the full-resolution file outside the popup.
  // INPUTS/STATE: Checks `_isNetwork` and parses `_currentSource` as a `Uri`.
  // HOW: Uses `url_launcher`'s `launchUrl` with `LaunchMode.externalApplication`.
  Future<void> _openInBrowser() async {
    if (!_isNetwork) return;
    final uri = Uri.tryParse(_currentSource);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final caption = _index < widget.captions.length ? widget.captions[_index] : '';

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 960,
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF1F1612),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top bar
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                color: Colors.black.withValues(alpha: 0.25),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _total > 1
                            ? '${widget.title} (${_index + 1}/$_total)'
                            : widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (_isNetwork)
                      TextButton.icon(
                        key: const Key('image_preview_open_external'),
                        onPressed: _openInBrowser,
                        style: TextButton.styleFrom(
                          foregroundColor: BakeBridgeColors.primarySoft,
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 17),
                        label: const Text('Open Full Image'),
                      ),
                    IconButton(
                      key: const Key('image_preview_close'),
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                    ),
                  ],
                ),
              ),

              // Zoomable image area
              Flexible(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(minHeight: 320),
                      color: Colors.black,
                        // Pinch/scroll zoom and drag panning between 0.8x and 4.0x scale.
                      child: InteractiveViewer(
                        minScale: 0.8,
                        maxScale: 4.0,
                        child: Center(
                          child: _isNetwork
                              ? Image.network(
                                  _currentSource,
                                  fit: BoxFit.contain,
                                  loadingBuilder: (ctx, child, progress) {
                                    if (progress == null) return child;
                                    return const Padding(
                                      padding: EdgeInsets.all(48),
                                      child: CircularProgressIndicator(
                                        color: BakeBridgeColors.primary,
                                      ),
                                    );
                                  },
                                  errorBuilder: (_, _, _) => const Padding(
                                    padding: EdgeInsets.all(48),
                                    child: Text(
                                      'Could not load image.',
                                      style: TextStyle(color: Colors.white70),
                                    ),
                                  ),
                                )
                              : Image.asset(
                                  _currentSource,
                                  fit: BoxFit.contain,
                                ),
                        ),
                      ),
                    ),
                    // Previous image arrow (only shown if multiple photos exist and not on the first photo).
                    if (_total > 1 && _index > 0)
                      Positioned(
                        left: 12,
                        child: IconButton.filled(
                          onPressed: () => setState(() => _index -= 1),
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black54,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.chevron_left_rounded),
                        ),
                      ),
                    // Next image arrow (only shown if multiple photos exist and not on the last photo).
                    if (_total > 1 && _index < _total - 1)
                      Positioned(
                        right: 12,
                        child: IconButton.filled(
                          onPressed: () => setState(() => _index += 1),
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black54,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.chevron_right_rounded),
                        ),
                      ),
                  ],
                ),
              ),

              // Optional caption strip at the bottom of the dialog.
              if (caption.trim().isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  color: Colors.black.withValues(alpha: 0.25),
                  child: Text(
                    '“$caption”',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontStyle: FontStyle.italic,
                      fontSize: 13,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// WHAT: Small rounded image preview tile with a magnifying-glass zoom badge in the corner.
// WHY: Gives admins a clear visual hint that clicking a cake photo opens the full-screen viewer.
// INPUTS/STATE: `onTap` callback, either `imageUrl` or `imageAsset`, and tile `width`/`height`.
// HOW: Displays loading spinner while downloading, "Unavailable" fallback on error, and overlays a zoom icon.
/// Reusable clickable thumbnail tile with subtle zoom overlay icon.
class ClickableCakeThumbnail extends StatelessWidget {
  const ClickableCakeThumbnail({
    super.key,
    required this.onTap,
    this.imageUrl,
    this.imageAsset,
    this.width = 140,
    this.height = 106,
  });

  final String? imageUrl;
  final String? imageAsset;
  final double width;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Widget imageWidget = imageUrl != null
        ? Image.network(
            imageUrl!,
            width: width,
            height: height,
            fit: BoxFit.cover,
            loadingBuilder: (ctx, child, progress) {
              if (progress == null) return child;
              return Container(
                width: width,
                height: height,
                color: BakeBridgeColors.background,
                alignment: Alignment.center,
                child: const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: BakeBridgeColors.primary,
                  ),
                ),
              );
            },
            errorBuilder: (_, _, _) => Container(
              width: width,
              height: height,
              color: BakeBridgeColors.background,
              alignment: Alignment.center,
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.broken_image_outlined,
                    color: BakeBridgeColors.textSubtle,
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Unavailable',
                    style: TextStyle(
                      fontSize: 11,
                      color: BakeBridgeColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          )
        : Image.asset(
            imageAsset!,
            width: width,
            height: height,
            fit: BoxFit.cover,
          );

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            children: [
              imageWidget,
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.zoom_in_rounded,
                    size: 15,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
