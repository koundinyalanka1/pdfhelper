import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';

import '../utils/error_logger.dart';
import '../widgets/slide/slide_images.dart';
import '../widgets/slide/slide_painter.dart';

/// A deck shown full screen, one slide at a time: tap or swipe to move on.
/// Hidden slides are skipped unless the show starts on one.
class SlideShowScreen extends StatefulWidget {
  const SlideShowScreen({
    super.key,
    required this.deck,
    required this.images,
    this.start = 0,
  });

  final SlideDeck deck;
  final SlideImageCache images;
  final int start;

  @override
  State<SlideShowScreen> createState() => _SlideShowScreenState();
}

class _SlideShowScreenState extends State<SlideShowScreen>
    with SingleTickerProviderStateMixin {
  final Map<int, Future<SlideScene>> _scenes = {};
  List<int> _order = const [];
  late final AnimationController _clock = AnimationController(vsync: this);
  SlideScene? _current, _previous;
  int _step = 0, _transitionMs = 0, _duration = 0;
  bool _changing = false;
  String? _slideError;
  bool _loading = true;
  String? _error;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _prepare();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    _clock.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final order = await widget.deck.showOrderAsync(start: widget.start);
      if (!mounted) return;
      setState(() {
        _order = order;
        _page = order.indexOf(widget.start).clamp(0, order.length);
        _loading = false;
      });
      await _load(_page, backwards: false);
    } catch (e, stack) {
      logError('SlideShow.open', e, stack);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is SlideCoreException
            ? e.message
            : 'The slide show could not be opened.';
      });
    }
  }

  Future<SlideScene> _scene(int i) => _scenes.putIfAbsent(i, () async {
    try {
      return await widget.deck.sceneAsync(i);
    } catch (e, stack) {
      logError('SlideShow.scene', e, stack);
      rethrow;
    }
  });

  Future<void> _load(int page, {required bool backwards}) async {
    if (_changing) return;
    _changing = true;
    _clock.stop();
    try {
      final scene = page == _order.length ? null : await _scene(_order[page]);
      if (!mounted) return;
      final prior = _current;
      setState(() {
        _slideError = null;
        _page = page;
        _current = scene;
        _previous = backwards ? null : prior;
        _step = backwards ? scene?.steps ?? 0 : 0;
        _play(instant: backwards, transition: true);
        final keep = _order
            .skip((page - 1).clamp(0, _order.length))
            .take(3)
            .toSet();
        _scenes.removeWhere((key, _) => !keep.contains(key));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _page = page;
        _current = _previous = null;
        _step = 0;
        _slideError = e is SlideCoreException
            ? e.message
            : 'This slide could not be shown.';
      });
    } finally {
      _changing = false;
    }
  }

  void _play({bool instant = false, bool transition = false}) {
    _transitionMs = transition && _previous != null
        ? _current?.transition?.duration ?? 0
        : 0;
    _duration = 0;
    for (final e in _current?.effects ?? const <SlideEffect>[]) {
      if (e.step == _step && e.delay + e.duration > _duration) {
        _duration = e.delay + e.duration;
      }
    }
    _duration += _transitionMs;
    if (_duration == 0 || instant || MediaQuery.disableAnimationsOf(context)) {
      _clock.value = 1;
    } else {
      _clock.duration = Duration(milliseconds: _duration);
      _clock.forward(from: 0);
    }
  }

  void _go(int delta) {
    if (_changing || _loading || _error != null) return;
    if (_clock.isAnimating && delta > 0) {
      _clock.value = 1;
      return;
    }
    final nextStep = _step + delta;
    if (_current != null && nextStep >= 0 && nextStep <= _current!.steps) {
      setState(() {
        _step = nextStep;
        _play(instant: delta < 0);
      });
      return;
    }
    final next = _page + delta;
    if (next < 0) return;
    if (next > _order.length) {
      Navigator.of(context).pop();
      return;
    }
    _load(next, backwards: delta < 0);
  }

  Widget _slide(SlideScene scene, int step, int elapsed) {
    final size = MediaQuery.sizeOf(context);
    final edge = (size.longestSide * MediaQuery.devicePixelRatioOf(context))
        .ceil();
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: scene.width / scene.height,
          child: CustomPaint(
            painter: SlidePainter(
              scene: scene,
              step: step,
              elapsedMs: elapsed,
              images: (part) => widget.images.get(part, maxDimension: edge),
              generation: widget.images.generation,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }

  Widget _frame() {
    final scene = _current;
    if (_slideError != null) {
      return Center(
        child: Text(_slideError!, style: const TextStyle(color: Colors.white)),
      );
    }
    if (_page == _order.length) {
      return const Center(
        child: Text(
          'End of slide show. Tap to exit.',
          style: TextStyle(color: Colors.white70, fontSize: 18),
        ),
      );
    }
    if (scene == null) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Loading slide'),
      );
    }
    final stepLabel = scene.steps == 0 ? '' : ', step $_step of ${scene.steps}';
    return Semantics(
      label: 'Slide ${_order[_page] + 1}$stepLabel',
      onIncrease: () => _go(1),
      onDecrease: () => _go(-1),
      child: ListenableBuilder(
        listenable: Listenable.merge([_clock, widget.images]),
        builder: (context, _) {
          final time = (_clock.value * _duration).round();
          final slide = _slide(
            scene,
            _step,
            (time - _transitionMs).clamp(0, _duration),
          );
          final tr = scene.transition;
          final prev = _previous;
          if (tr == null || prev == null || time >= _transitionMs) return slide;
          final t = Curves.easeInOut.transform(time / _transitionMs);
          final old = _slide(prev, prev.steps, 20000);
          final direction = switch (tr.direction) {
            'right' => const Offset(1, 0),
            'up' => const Offset(0, -1),
            'down' => const Offset(0, 1),
            _ => const Offset(-1, 0),
          };
          return Stack(
            fit: StackFit.expand,
            children: [
              if (tr.kind == 'push')
                FractionalTranslation(translation: direction * t, child: old)
              else
                old,
              switch (tr.kind) {
                'fade' => Opacity(opacity: t, child: slide),
                'wipe' => ClipRect(clipper: _Wipe(direction, t), child: slide),
                _ => FractionalTranslation(
                  translation: direction * (t - 1),
                  child: slide,
                ),
              },
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        for (final k in [
          LogicalKeyboardKey.arrowRight,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.pageDown,
          LogicalKeyboardKey.space,
          LogicalKeyboardKey.enter,
        ])
          SingleActivator(k): () => _go(1),
        for (final k in [
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.pageUp,
          LogicalKeyboardKey.backspace,
        ])
          SingleActivator(k): () => _go(-1),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (_loading)
                const Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: 'Loading slide show',
                  ),
                )
              else if (_error != null)
                Center(
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Colors.white),
                  ),
                )
              else
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => _go(
                    d.localPosition.dx < MediaQuery.sizeOf(context).width / 3
                        ? -1
                        : 1,
                  ),
                  onHorizontalDragEnd: (d) {
                    final speed = d.primaryVelocity ?? 0;
                    if (speed.abs() > 50) _go(speed < 0 ? 1 : -1);
                  },
                  child: _frame(),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: SafeArea(
                  child: IconButton(
                    tooltip: 'End show',
                    color: Colors.white70,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              if (_page < _order.length)
                Positioned(
                  bottom: 8,
                  right: 16,
                  child: IgnorePointer(
                    child: Text(
                      '${_page + 1} / ${_order.length}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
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

class _Wipe extends CustomClipper<Rect> {
  const _Wipe(this.direction, this.t);
  final Offset direction;
  final double t;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(
    direction.dx < 0 ? size.width * (1 - t) : 0,
    direction.dy < 0 ? size.height * (1 - t) : 0,
    direction.dx == 0 ? size.width : size.width * t,
    direction.dy == 0 ? size.height : size.height * t,
  );
  @override
  bool shouldReclip(_Wipe old) => old.t != t || old.direction != direction;
}
