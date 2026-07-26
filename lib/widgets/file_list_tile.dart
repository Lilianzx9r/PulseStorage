// lib/widgets/file_list_tile.dart
import 'package:flutter/material.dart';
import '../models/box_item.dart';

class FileListTile extends StatelessWidget {
  final BoxItem item;
  final double? progress;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const FileListTile({
    super.key,
    required this.item,
    this.progress,
    required this.onTap,
    required this.onLongPress,
  });

  Color get _categoryColor {
    if (item.isFolder) return const Color(0xFFFFF3CD);
    switch (item.fileCategory) {
      case 'pdf':         return const Color(0xFFFFE8E8);
      case 'image':       return const Color(0xFFE8F5FF);
      case 'video':       return const Color(0xFFF3E8FF);
      case 'audio':       return const Color(0xFFE8FFF3);
      case 'doc':         return const Color(0xFFE8F0FF);
      case 'spreadsheet': return const Color(0xFFE8FFE8);
      default:            return const Color(0xFFF5F5F5);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEncrypted = item.encryptedBoxName != null;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      elevation: 0.5,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            children: [
              Row(
                children: [
                  // Icône
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: _categoryColor,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      item.iconEmoji,
                      style: const TextStyle(fontSize: 22),
                    ),
                  ),

                  const SizedBox(width: 12),

                  // Texte
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 14,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (isEncrypted)
                              const Padding(
                                padding: EdgeInsets.only(left: 4),
                                child: Text('🔒', style: TextStyle(fontSize: 12)),
                              ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            if (item.size > 0) ...[
                              Text(
                                item.sizeHuman,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[600],
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            if (item.modifiedAt != null)
                              Expanded(
                                child: Text(
                                  _formatDate(item.modifiedAt!),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey[500],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Flèche ou chevron
                  Icon(
                    item.isFolder
                        ? Icons.chevron_right
                        : Icons.more_vert,
                    color: Colors.grey[400],
                    size: 20,
                  ),
                ],
              ),

              // Barre de progression
              if (progress != null) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    backgroundColor: Colors.grey[200],
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      Color(0xFF0061D5),
                    ),
                    minHeight: 4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _formatDate(String iso) {
    try {
      final dt = DateTime.parse(iso).toLocal();
      final now = DateTime.now();
      final diff = now.difference(dt);
      if (diff.inDays == 0) return 'Aujourd\'hui';
      if (diff.inDays == 1) return 'Hier';
      if (diff.inDays < 7) return 'Il y a ${diff.inDays} j';
      return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
    } catch (_) {
      return '';
    }
  }
}
