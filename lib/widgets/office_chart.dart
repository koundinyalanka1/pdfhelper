import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Embedded chart preview shared by the spreadsheet and slide canvases.
class OfficeChart extends CustomPainter {
  OfficeChart(Map<String, dynamic> chart)
    : title = chart['title'] as String,
      kind = chart['kind'] as String,
      grouping = chart['grouping'] as String,
      labels = (chart['labels'] as List).cast<String>(),
      truncated = chart['truncated'] == true,
      series = [
        for (final s in (chart['series'] as List).cast<Map<String, dynamic>>())
          OfficeSeries(s),
      ];

  final String title;
  final String kind;
  final String grouping;
  final bool truncated;
  final List<String> labels;
  final List<OfficeSeries> series;

  static const palette = [
    Color(0xff2868c7),
    Color(0xffe16b2c),
    Color(0xff129681),
    Color(0xff865ad0),
    Color(0xffc44566),
    Color(0xffd89915),
    Color(0xff3d85aa),
    Color(0xff8b604a),
    Color(0xff778d35),
    Color(0xff4148a7),
    Color(0xffab469c),
    Color(0xff446073),
  ];
  static const ink = Color(0xff283952);

  String category(int i) =>
      i < labels.length && labels[i].isNotEmpty ? labels[i] : '${i + 1}';
  String name(int i) =>
      series[i].name.isEmpty ? 'Series ${i + 1}' : series[i].name;
  Color _color(int s) => series[s].color ?? palette[s % palette.length];
  bool get _round => kind == 'pie' || kind == 'doughnut';
  int get count => series.fold(0, (n, s) => math.max(n, s.values.length));

  static String _number(double v) {
    if (v == 0) return '0';
    if (v.abs() >= 1e6 || v.abs() < .001) return v.toStringAsExponential(1);
    return double.parse(
      v.toStringAsPrecision(4),
    ).toString().replaceFirst(RegExp(r'\.0$'), '');
  }

  void _text(
    Canvas canvas,
    String text,
    double x,
    double y,
    double width,
    double size, {
    bool bold = false,
    TextAlign align = TextAlign.center,
  }) {
    if (width <= 0) return;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: ink,
          fontSize: size,
          fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: 1,
      ellipsis: '…',
    )..layout(minWidth: width, maxWidth: width);
    painter.paint(canvas, Offset(x, y - painter.height / 2));
    painter.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final scale = math.min(size.width / 360, size.height / 240);
    canvas.scale(scale);
    final w = size.width / scale, h = size.height / scale;
    final top = title.isEmpty ? 16.0 : 40.0;
    if (title.isNotEmpty) _text(canvas, title, 10, 19, w - 20, 16, bold: true);
    final legend = _round ? count : series.length;
    final columns = math.max(1, (w / 108).floor());
    final shown = math.min(legend, columns * 2);
    final rowWidth = (w - 20) / math.min(columns, math.max(1, shown));
    final footer =
        h - 12 - ((shown / columns).ceil() * 18) - (truncated ? 17 : 0);
    for (int i = 0; i < shown; i++) {
      final x = 10 + (i % columns) * rowWidth;
      final y = footer + 12 + (i ~/ columns) * 18;
      final overflow = i == shown - 1 && shown < legend;
      if (!overflow) {
        canvas.drawCircle(
          Offset(x + 5, y),
          4,
          Paint()..color = _round ? palette[i % palette.length] : _color(i),
        );
      }
      _text(
        canvas,
        overflow
            ? '+${legend - i} more'
            : _round
            ? category(i)
            : name(i),
        x + 14,
        y,
        rowWidth - 18,
        11,
        align: TextAlign.left,
      );
    }
    if (truncated) _text(canvas, 'Partial chart preview', 0, h - 12, w, 11);
    final box = Rect.fromLTRB(12, top, w - 12, footer - 6);
    if (!series.any((s) => s.values.any((v) => v != null))) {
      _text(canvas, 'No numeric chart data', 0, box.center.dy, w, 14);
    } else if (_round) {
      _rings(canvas, box);
    } else {
      _axes(canvas, box);
    }
    canvas.restore();
  }

  void _rings(Canvas c, Rect box) {
    final radius = box.shortestSide / 2;
    final thickness = kind == 'pie' ? radius : radius * .65 / series.length;
    for (int i = 0; i < (kind == 'pie' ? 1 : series.length); i++) {
      final values = series[i].values;
      final maximum = values.fold(0.0, (m, v) => math.max(m, (v ?? 0).abs()));
      if (maximum == 0) continue;
      final total = values.fold(0.0, (s, n) => s + (n ?? 0).abs() / maximum);
      double angle = -math.pi / 2;
      final outer =
          radius - (kind == 'pie' ? 0 : (series.length - i - 1) * thickness);
      final rect = Rect.fromCircle(
        center: box.center,
        radius: outer - thickness / 2,
      );
      for (int j = 0; j < values.length; j++) {
        final sweep = (values[j] ?? 0).abs() / maximum / total * math.pi * 2;
        if (sweep > 0) {
          c.drawArc(
            rect,
            angle,
            sweep,
            false,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = thickness
              ..color = palette[j % palette.length],
          );
        }
        angle += sweep;
      }
    }
  }

  void _axes(Canvas c, Rect box) {
    final horizontal = kind == 'bar', scatter = kind == 'scatter';
    final stacked = grouping == 'stacked' || grouping == 'percentStacked';
    final percent = grouping == 'percentStacked';
    final n = count;
    final plot = Rect.fromLTRB(
      box.left + (horizontal ? 72 : 56),
      box.top,
      box.right - 8,
      box.bottom - 21,
    );
    // Normalize before summing so very large values cannot overflow the canvas.
    var unit = 0.0;
    for (final s in series) {
      for (final y in s.values) {
        unit = math.max(unit, (y ?? 0).abs());
      }
    }
    if (unit == 0) unit = 1;
    final total = List.filled(n, 0.0),
        positive = List.filled(n, 0.0),
        negative = List.filled(n, 0.0);
    if (percent) {
      for (final s in series) {
        for (int j = 0; j < s.values.length; j++) {
          total[j] += (s.values[j] ?? 0).abs() / unit;
        }
      }
    }
    double low = 0, high = 0, xmin = 0, xmax = 0, xunit = 1;
    if (scatter) {
      for (final s in series) {
        for (final x in s.x) {
          xunit = math.max(xunit, (x ?? 0).abs());
        }
      }
    }
    final points = <List<({double x, double base, double y})?>>[];
    for (final s in series) {
      final run = <({double x, double base, double y})?>[];
      for (int j = 0; j < s.values.length; j++) {
        final v = s.values[j];
        final x = scatter ? (j < s.x.length ? s.x[j] : null) : j.toDouble();
        if (v == null || x == null) {
          run.add(null);
          continue;
        }
        final y = v / unit / (percent && total[j] > 0 ? total[j] : 1);
        final sums = y < 0 ? negative : positive;
        final base = stacked ? sums[j] : 0.0;
        sums[j] = base + y;
        low = math.min(low, sums[j]);
        high = math.max(high, sums[j]);
        xmin = math.min(xmin, x / xunit);
        xmax = math.max(xmax, x / xunit);
        run.add((x: x / xunit, base: base, y: base + y));
      }
      points.add(run);
    }
    if (low == high) high = low + 1;
    if (xmin == xmax) xmax = xmin + 1;
    double axis(double v) => horizontal
        ? plot.left + plot.width * (v - low) / (high - low)
        : plot.bottom - plot.height * (v - low) / (high - low);
    final grid = Paint()..color = const Color(0xffdfe5ee);
    for (int i = 0; i <= 4; i++) {
      final v = low + (high - low) * i / 4;
      final y = axis(v);
      final label = percent ? '${_number(v * 100)}%' : _number(v * unit);
      if (horizontal) {
        c.drawLine(Offset(y, plot.top), Offset(y, plot.bottom), grid);
        _text(c, label, y - 30, plot.bottom + 12, 60, 10);
      } else {
        c.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
        _text(c, label, box.left, y, 50, 10, align: TextAlign.right);
      }
    }
    final slot = (horizontal ? plot.height : plot.width) / n;
    double center(int j) => horizontal
        ? plot.bottom - slot * (j + .5)
        : plot.left + slot * (j + .5);
    final stride = math.max(1, ((horizontal ? 16 : 58) / slot).ceil());
    if (scatter) {
      for (int j = 0; j <= 4; j++) {
        _text(
          c,
          _number((xmin + (xmax - xmin) * j / 4) * xunit),
          plot.left + plot.width * j / 4 - 24,
          plot.bottom + 12,
          48,
          10,
        );
      }
    } else {
      for (int j = 0; j < n; j += stride) {
        if (horizontal) {
          _text(
            c,
            category(j),
            box.left,
            center(j),
            66,
            10,
            align: TextAlign.right,
          );
        } else {
          final width = math.min(slot * stride, 100.0);
          _text(
            c,
            category(j),
            center(j) - width / 2,
            plot.bottom + 12,
            width - 2,
            10,
          );
        }
      }
    }
    c.save();
    c.clipRect(plot.inflate(3));
    final basePen = Paint()..color = const Color(0xff8998ac);
    if (horizontal) {
      c.drawLine(
        Offset(axis(0), plot.top),
        Offset(axis(0), plot.bottom),
        basePen,
      );
    } else {
      c.drawLine(
        Offset(plot.left, axis(0)),
        Offset(plot.right, axis(0)),
        basePen,
      );
    }
    for (int i = 0; i < points.length; i++) {
      final pen = Paint()
        ..color = _color(i)
        ..strokeWidth = 2;
      final width = slot * .74 / (stacked ? 1 : points.length);
      Offset? previous, previousBase;
      for (int j = 0; j < points[i].length; j++) {
        final p = points[i][j];
        if (p == null) {
          previous = null;
          continue;
        }
        final y = axis(p.y), base = axis(p.base);
        if (horizontal || kind == 'column') {
          final start = center(j) - slot * .37 + (stacked ? 0 : i * width);
          c.drawRect(
            horizontal
                ? Rect.fromPoints(Offset(base, start), Offset(y, start + width))
                : Rect.fromPoints(
                    Offset(start, base),
                    Offset(start + width, y),
                  ),
            pen,
          );
        } else {
          final x = scatter
              ? plot.left + plot.width * (p.x - xmin) / (xmax - xmin)
              : center(j);
          final point = Offset(x, y);
          if (!scatter && previous != null) {
            if (kind == 'area') {
              c.drawPath(
                Path()..addPolygon([
                  previousBase!,
                  previous,
                  point,
                  Offset(x, base),
                ], true),
                Paint()..color = _color(i).withValues(alpha: .47),
              );
            }
            c.drawLine(previous, point, pen);
          }
          if (scatter || n < 50) c.drawCircle(point, 2.5, pen);
          previous = point;
          previousBase = Offset(x, base);
        }
      }
    }
    c.restore();
  }

  @override
  bool shouldRepaint(OfficeChart oldDelegate) => true;
}

class OfficeSeries {
  OfficeSeries(Map<String, dynamic> j)
    : name = j['name'] as String,
      color = j['color'] == null
          ? null
          : Color(0xff000000 | (j['color'] as int)),
      x = [for (final v in j['x'] as List) (v as num?)?.toDouble()],
      values = [for (final v in j['values'] as List) (v as num?)?.toDouble()];
  final String name;
  final Color? color;
  final List<double?> values, x;
}

/// Shows the plotted data as a scrollable table for exact values and
/// screen readers, including points separated by gaps in the cache.
class ChartGallery extends StatefulWidget {
  const ChartGallery(this.charts, {super.key, this.dismissible = false});
  final List<Map<String, dynamic>> charts;
  final bool dismissible;

  @override
  State<ChartGallery> createState() => _ChartGalleryState();
}

class _ChartGalleryState extends State<ChartGallery> {
  int index = 0;
  bool data = false;

  @override
  Widget build(BuildContext context) {
    final charts = widget.charts;
    final chart = OfficeChart(charts[index]);
    return Column(
      children: [
        Row(
          children: [
            if (charts.length > 1) ...[
              IconButton(
                tooltip: 'Previous chart',
                icon: const Icon(Icons.chevron_left),
                onPressed: index == 0 ? null : () => setState(() => index--),
              ),
              Text('${index + 1} / ${charts.length}'),
              IconButton(
                tooltip: 'Next chart',
                icon: const Icon(Icons.chevron_right),
                onPressed: index == charts.length - 1
                    ? null
                    : () => setState(() => index++),
              ),
            ],
            Expanded(
              child: Text(
                chart.title.isEmpty ? 'Chart' : chart.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: data ? 'Show chart' : 'Show chart values',
              icon: Icon(data ? Icons.bar_chart : Icons.table_rows_outlined),
              onPressed: () => setState(() => data = !data),
            ),
            if (widget.dismissible) const CloseButton(),
          ],
        ),
        Expanded(
          child: data
              ? _table(chart)
              : Semantics(
                  label:
                      '${chart.kind} chart, ${chart.series.length} series, ${chart.count} categories',
                  child: CustomPaint(
                    painter: chart,
                    child: const SizedBox.expand(),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _table(OfficeChart chart) {
    final scatter = chart.kind == 'scatter';
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: 120.0 * (1 + chart.series.length * (scatter ? 2 : 1)),
        child: ListView.builder(
          itemCount: chart.count + 1,
          itemBuilder: (context, row) {
            final i = row - 1;
            String value(List<double?> list) =>
                i < list.length && list[i] != null ? list[i].toString() : '—';
            final cells = [
              i < 0 ? 'Category' : chart.category(i),
              for (int j = 0; j < chart.series.length; j++) ...[
                if (scatter)
                  i < 0 ? '${chart.name(j)} X' : value(chart.series[j].x),
                i < 0 ? chart.name(j) : value(chart.series[j].values),
              ],
            ];
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final cell in cells)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        cell,
                        style: i < 0
                            ? const TextStyle(fontWeight: FontWeight.bold)
                            : null,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
