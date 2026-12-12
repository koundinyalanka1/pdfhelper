import 'package:flutter/material.dart';

import '../models/doc_kind.dart';
import '../models/office_template.dart';
import '../providers/theme_provider.dart';
import '../services/library_service.dart';

class LibraryShortcuts extends StatelessWidget {
  const LibraryShortcuts({
    super.key,
    required this.colors,
    required this.onOpen,
    required this.onTemplates,
    required this.onFormats,
  });
  final AppColors colors;
  final VoidCallback onOpen, onTemplates, onFormats;

  @override
  Widget build(BuildContext context) {
    final actions = [
      ('Open file', Icons.folder_open_rounded, onOpen),
      ('Templates', Icons.dashboard_customize_outlined, onTemplates),
      ('Formats', Icons.menu_book_outlined, onFormats),
    ];
    return LayoutBuilder(
      builder: (context, size) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final compact = size.maxWidth < 500 * scale;
        final scroll = size.maxWidth < 311 * scale;
        final content = Row(
          children: [
            for (final (index, action) in actions.indexed)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Material(
                    color: index == 0
                        ? (colors.isDark
                              ? const Color(0xffc8dcff)
                              : const Color(0xff193865))
                        : colors.cardBackground,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: index == 0 ? Colors.transparent : colors.divider,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: action.$3,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 6,
                        ),
                        child: Flex(
                          direction: compact ? Axis.vertical : Axis.horizontal,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              action.$2,
                              size: 23,
                              color: index == 0
                                  ? (colors.isDark
                                        ? const Color(0xff10284e)
                                        : Colors.white)
                                  : colors.textPrimary,
                            ),
                            SizedBox(
                              height: compact ? 6 : 0,
                              width: compact ? 0 : 10,
                            ),
                            Text(
                              action.$1,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: index == 0
                                    ? (colors.isDark
                                          ? const Color(0xff10284e)
                                          : Colors.white)
                                    : colors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: scroll
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(width: 340 * scale, child: content),
                )
              : content,
        );
      },
    );
  }
}

class FormatCover extends StatelessWidget {
  const FormatCover({super.key, required this.entry, required this.dark});
  final LibraryEntry entry;
  final bool dark;
  @override
  Widget build(BuildContext context) {
    final ext = DocKind.extensionOf(entry.name).toUpperCase();
    final ink = Color.lerp(
      entry.kind.color,
      dark ? Colors.white : Colors.black,
      dark ? .44 : .32,
    )!;
    return LayoutBuilder(
      builder: (context, size) {
        final large = size.maxHeight > 96;
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(entry.kind.icon, color: ink, size: large ? 42 : 21),
              if (ext.isNotEmpty) ...[
                SizedBox(height: large ? 8 : 3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      ext,
                      style: TextStyle(
                        color: ink,
                        fontWeight: FontWeight.w800,
                        fontSize: large ? 14 : 10,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class TemplateGallery extends StatelessWidget {
  const TemplateGallery({super.key});
  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(title: const Text('Templates')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final columns = (constraints.maxWidth / (172 * scale))
                .floor()
                .clamp(1, 4);
            final width =
                (constraints.maxWidth - 32 - (columns - 1) * 12) / columns;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Start with a template',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 24,
                      letterSpacing: -.7,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Choose a layout and edit it before saving.',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 14,
                    children: [
                      for (final t in OfficeTemplate.values)
                        SizedBox(
                          width: width,
                          child: Material(
                            color: colors.cardBackground,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(color: colors.divider),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => Navigator.pop(context, t),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: width,
                                    height: 120,
                                    child: CustomPaint(
                                      painter: _TemplateArt(t),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.all(13),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              t.kind.icon,
                                              color: t.kind.color,
                                              size: 17,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              t.extension.toUpperCase(),
                                              style: TextStyle(
                                                color: colors.textSecondary,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 11,
                                                letterSpacing: 1,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          t.label,
                                          style: TextStyle(
                                            fontSize: 16,
                                            height: 1.2,
                                            fontWeight: FontWeight.w700,
                                            color: colors.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          t.description,
                                          style: TextStyle(
                                            fontSize: 13,
                                            height: 1.35,
                                            color: colors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _TemplateArt extends CustomPainter {
  _TemplateArt(this.template);
  final OfficeTemplate template;
  @override
  void paint(Canvas canvas, Size size) {
    final kind = template.kind;
    final ink = kind.color;
    final soft = Color.lerp(ink, Colors.white, .8)!;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Color.lerp(ink, Colors.white, .88)!,
    );
    final ratio = kind == DocKind.word ? .81 : 1.48;
    final h = kind == DocKind.word ? 103.0 : 82.0;
    final w = ratio * h;
    canvas.translate((size.width - w) / 2, (size.height - h) / 2);
    void rect(
      double x,
      double y,
      double width,
      double height,
      Color color, [
      double r = 1.5,
    ]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, width, height),
          Radius.circular(r),
        ),
        Paint()..color = color,
      );
    }

    rect(0, 3, w, h, const Color(0x15163351), 4);
    rect(0, 0, w, h, Colors.white, 4);
    const line = Color(0xffb9c6d4);
    if (kind == DocKind.word) {
      rect(10, 12, 42, 6, ink);
      rect(10, 22, 32, 2, line);
      for (var i = 0; i < 3; i++) {
        final y = 34.0 + i * 20;
        rect(
          10,
          y,
          i == 0 ? 33 : 53,
          3,
          template == OfficeTemplate.minutes ? ink : line,
        );
        rect(10, y + 6, 62, 2, line);
        rect(10, y + 11, i == 2 ? 28 : 50, 2, line);
      }
    } else if (kind == DocKind.sheet) {
      rect(8, 9, template == OfficeTemplate.budget ? 52 : 31, 5, ink);
      rect(8, 20, w - 16, 9, ink);
      for (var row = 0; row < 5; row++) {
        for (var col = 0; col < 4; col++) {
          rect(
            8 + col * 27,
            31 + row * 8,
            24,
            6,
            row == 4 && col == 3 ? ink : soft,
          );
        }
      }
    } else {
      rect(9, 12, 54, 7, ink);
      for (var i = 0; i < 4; i++) {
        rect(9, 30 + i * 8, i == 3 ? 28 : 44, 3, line);
      }
      if (template == OfficeTemplate.review) {
        for (var i = 0; i < 3; i++) {
          rect(68 + i * 14, 47 - i * 10, 10, 18 + i * 10, ink);
        }
      } else {
        canvas.drawCircle(const Offset(86, 43), 22, Paint()..color = soft);
        canvas.drawCircle(const Offset(93, 38), 15, Paint()..color = ink);
      }
    }
  }

  @override
  bool shouldRepaint(_TemplateArt old) => old.template != template;
}

class _FormatGroup {
  const _FormatGroup(this.kind, this.title, this.extensions, this.note);
  final DocKind kind;
  final String title, extensions, note;
  bool matches(String term) =>
      '$title $extensions $note'.toLowerCase().contains(term);
}

const _formats = [
  _FormatGroup(
    DocKind.word,
    'Word and OpenDocument',
    'docx docm dotx dotm odt ott',
    'Edit in place when writable. Macros are never run.',
  ),
  _FormatGroup(
    DocKind.word,
    'Word for DOS, Word 6, 95 and 97–2003',
    'doc dot rtf',
    'Save as DOCX. Early Word files import body text only. Fast-saved Word 6/95 files need another app.',
  ),
  _FormatGroup(
    DocKind.word,
    'Microsoft Works and WPS Writer',
    'wps wpt',
    'Open Word-compatible WPS files or import text from supported Works for Windows files. Save a DOCX copy.',
  ),
  _FormatGroup(
    DocKind.word,
    'WordPerfect',
    'wp wpd wp5 wp6',
    'Import body text from WordPerfect 5, 6 and some Mac files. Special characters and formatting may change.',
  ),
  _FormatGroup(
    DocKind.word,
    'Hancom Hangul',
    'hwp hwpx',
    'Import HWP 5 and HWPX text into a DOCX copy. Protected files and older HWP versions need the original editor.',
  ),
  _FormatGroup(
    DocKind.word,
    'Apple Pages',
    'pages',
    'Import main text from supported XML and IWA packages. Save a DOCX copy or browse the original package for previews.',
  ),
  _FormatGroup(
    DocKind.word,
    'Books and earlier word processors',
    'epub fb2 abw sxw wri',
    'Read unprotected EPUB, FictionBook, AbiWord, OpenOffice Writer and Windows Write text. Save as DOCX without the original layout or images.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Excel and OpenDocument',
    'xlsx xlsm xltx xltm ods ots',
    'Edit in place when writable. Macros are never run.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Excel 2–95 and 97–2003',
    'xls xlt et ett',
    'Save as XLSX. Excel 5/95 keeps supported local formulas, number formats and sizes. Earlier sheets and unsupported formulas use stored values.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Excel Binary Workbook',
    'xlsb',
    'Save an XLSX copy with supported local formulas, number formats and row and column sizes. '
        'Other formulas use stored values. Macros and charts are omitted.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'OpenOffice Calc',
    'sxc',
    'Save an XLSX copy with basic local formulas, dates, durations and percentages. '
        'Other formulas use stored results when available. Charts and original styles may be missing.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Lotus 1-2-3, dBASE, SYLK and DIF',
    'wk1 wks dbf slk sylk dif',
    'Save values as XLSX. Linked data, memo fields, formulas and formatting may be omitted.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Delimited tables',
    'csv tsv tab',
    'Edit a single sheet. Add a second sheet in a new XLSX copy.',
  ),
  _FormatGroup(
    DocKind.slides,
    'PowerPoint and OpenDocument',
    'pptx pptm ppsx ppsm potx potm odp otp',
    'Edit slides, add notes or present.',
  ),
  _FormatGroup(
    DocKind.slides,
    'PowerPoint 97–2003 and WPS',
    'ppt pps pot dps dpt',
    'Open as a presentation and save a new PPTX copy.',
  ),
  _FormatGroup(
    DocKind.slides,
    'Draw and OpenOffice Impress',
    'odg otg fodg sxi sti sxd std',
    'Edit pages and save an ODP copy. Older styles and effects may change.',
  ),
  _FormatGroup(
    DocKind.slides,
    'Visio drawings and templates',
    'vsdx vsdm vstx vstm',
    'Import basic shapes and labels. Symbols, connectors and macros may be omitted. Save an ODP copy.',
  ),
  _FormatGroup(
    DocKind.slides,
    'XPS and OpenXPS',
    'xps oxps',
    'Edit text and simple paths in an ODP copy. Custom fonts, effects and pictures may be missing.',
  ),
  _FormatGroup(
    DocKind.word,
    'Flat OpenDocument',
    'fodt fods fodp',
    'Edit and save a packaged ODT, ODS or ODP copy.',
  ),
  _FormatGroup(
    DocKind.pdf,
    'PDF and scans',
    'pdf',
    'Read, annotate, fill forms or recognise printed text with OCR.',
  ),
  _FormatGroup(
    DocKind.text,
    'Notes and structured text',
    'txt text md markdown json html htm xhtml xml mht mhtml log ini yaml yml toml sql tex srt vtt ics vcf',
    'Edit text. Recognised Office HTML and XML exports open in their Office editors.',
  ),
  _FormatGroup(
    DocKind.image,
    'Pictures',
    'jpg jpeg jpe jfif png webp gif bmp dib heic heif avif tif tiff ico',
    'View or share. Some image codecs depend on the device.',
  ),
  _FormatGroup(
    DocKind.sheet,
    'Apple Numbers',
    'numbers',
    'Save an XLSX copy with one worksheet per table. Dates and elapsed '
        'times stay numeric. Formulas become their saved values. Charts are omitted.',
  ),
  _FormatGroup(
    DocKind.slides,
    'Apple Keynote',
    'key',
    'Use Open file to import slide text, table values and supported PNG '
        'and JPEG pictures. Save an ODP copy. Check cropping and layout. '
        'Notes, master objects and animations are omitted.',
  ),
  _FormatGroup(
    DocKind.archive,
    'Archives',
    'zip tar gz tgz',
    'Browse or extract files. Create new ZIP archives.',
  ),
];

String? formatNote(String path) {
  final extension = DocKind.extensionOf(path);
  for (final group in _formats) {
    if (group.extensions.split(' ').contains(extension)) return group.note;
  }
  return null;
}

class FormatGuide extends StatefulWidget {
  const FormatGuide({super.key});
  @override
  State<FormatGuide> createState() => _FormatGuideState();
}

class _FormatGuideState extends State<FormatGuide> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final matches = _formats.where((entry) => entry.matches(query)).toList();
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(title: const Text('File formats')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: TextField(
                    onChanged: (text) => setState(
                      () => query = text.trim().toLowerCase().replaceFirst(
                        RegExp(r'^\.'),
                        '',
                      ),
                    ),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: 'Try .xls, Lotus or EPUB',
                      filled: true,
                      fillColor: colors.cardBackground,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: colors.divider),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: matches.isEmpty ? 1 : matches.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, i) {
                      if (matches.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Text(
                            'No matching format in this guide. Try opening the file to check its contents or choose another app.',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        );
                      }
                      final group = matches[i];
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.cardBackground,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: colors.divider),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    group.kind.icon,
                                    color: group.kind.color,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      group.title,
                                      style: TextStyle(
                                        color: colors.textPrimary,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                group.extensions.toUpperCase().replaceAll(
                                  ' ',
                                  '  ·  ',
                                ),
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  height: 1.6,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                group.note,
                                style: TextStyle(
                                  color: colors.textSecondary,
                                  fontSize: 14,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
          child: FilledButton.icon(
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('Open file'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ),
      ),
    );
  }
}
