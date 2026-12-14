import 'package:flutter/widgets.dart';

import 'larder.dart';
import 'snapshot.dart';
import 'source.dart';

/// Makes a larder available below it and reloads its watched, stale shelves
/// when the app comes back to the foreground.
class LarderScope extends StatefulWidget {
  const LarderScope({super.key, required this.larder, required this.child});

  final Larder larder;
  final Widget child;

  static Larder of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<_LarderInherited>();
    if (scope == null) {
      throw FlutterError('No LarderScope above this ${context.widget}');
    }
    return scope.larder;
  }

  @override
  State<LarderScope> createState() => _LarderScopeState();
}

class _LarderScopeState extends State<LarderScope> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      if (!widget.larder.isDisposed) widget.larder.resumed();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _LarderInherited(larder: widget.larder, child: widget.child);
}

class _LarderInherited extends InheritedWidget {
  const _LarderInherited({required this.larder, required super.child});

  final Larder larder;

  @override
  bool updateShouldNotify(_LarderInherited oldWidget) =>
      !identical(oldWidget.larder, larder);
}

/// Builds from a source's data: the copy it already has at once, then each
/// load as it lands.
class LarderBuilder<T> extends StatefulWidget {
  const LarderBuilder({
    super.key,
    required this.source,
    required this.builder,
    this.larder,
  });

  final Source<T> source;
  final Widget Function(BuildContext context, Snapshot<T> snapshot) builder;

  /// Defaults to the nearest [LarderScope].
  final Larder? larder;

  @override
  State<LarderBuilder<T>> createState() => _LarderBuilderState<T>();
}

class _LarderBuilderState<T> extends State<LarderBuilder<T>> {
  Larder? _larder;
  Shelf<T>? _shelf;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind(widget.larder ?? LarderScope.of(context));
  }

  @override
  void didUpdateWidget(LarderBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind(widget.larder ?? LarderScope.of(context));
  }

  void _bind(Larder larder) {
    if (larder.isDisposed) return;
    final shelf = larder.shelf(widget.source);
    _larder = larder;
    if (identical(shelf, _shelf)) return;
    _shelf?.removeListener(_changed);
    _shelf = shelf..addListener(_changed);
  }

  void _changed() {
    final larder = _larder;
    if (_shelf!.gone && larder != null) _bind(larder);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _shelf?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _shelf?.value ?? Snapshot<T>());
}

/// `context.larder` is the nearest [LarderScope]'s larder.
extension LarderContext on BuildContext {
  Larder get larder => LarderScope.of(this);
}
