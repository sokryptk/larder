import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'paged.dart';
import 'snapshot.dart';
import 'source.dart';
import 'store.dart';

/// A load was still waiting when its shelf was removed or the larder
/// disposed.
class LarderEvicted implements Exception {
  const LarderEvicted();

  @override
  String toString() => 'LarderEvicted: removed before its load finished';
}

/// Holds keyed data for everything that watches it. Use one larder per
/// signed-in account and dispose it on sign-out.
class Larder {
  Larder({this.store, this.onStoreError, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  /// Keeps copies for sources that ask for it ([Source.saved]).
  final LarderStore? store;

  /// A store that fails to read or write never fails a load; its errors
  /// come here.
  final void Function(Object error, StackTrace stackTrace)? onStoreError;

  final DateTime Function() _now;
  final _shelves = <String, Shelf<dynamic>>{};
  var _disposed = false;

  bool get isDisposed => _disposed;

  /// The id a key is stored under.
  static String idOf(LarderKey key) => jsonEncode(key);

  /// The shelf for [source]'s key, made on first use. Listening to it loads
  /// the data when it is stale; later sources for the same key replace how
  /// it loads.
  Shelf<T> shelf<T>(Source<T> source) {
    final shelf = _shelfFor<T>(source.key);
    final keepFor = shelf._source?.keepFor;
    final wasEnabled = shelf._source?.enabled ?? false;
    shelf._source = source;
    if (!shelf.watched && keepFor != source.keepFor) shelf._scheduleRelease();
    if (shelf.watched && source.enabled && !wasEnabled && shelf.stale) {
      scheduleMicrotask(shelf._refetchQuietly);
    }
    return shelf;
  }

  /// The data, loaded first when it is missing or stale. Concurrent calls
  /// share one load.
  Future<T> read<T>(Source<T> source) {
    final shelf = this.shelf(source);
    if (shelf.value.hasData && !shelf.stale) {
      return Future.value(shelf.value.data as T);
    }
    return shelf.fetch();
  }

  /// The data in memory now, without loading.
  T? peek<T>(LarderKey key) {
    final shelf = _shelves[idOf(key)];
    return shelf != null && shelf.value.hasData ? shelf.value.data as T : null;
  }

  /// Draws the saved copy, if there is one, before anything watches it; for
  /// a first frame that should not flash empty.
  Future<void> restore<T>(Source<T> source) => shelf(source)._restore();

  /// Sets the data now, for a change the server has not confirmed yet. A
  /// load running for the key is dropped and its waiters get this data.
  void put<T>(LarderKey key, T Function(T? current) update) {
    final shelf = _shelfFor<T>(key);
    shelf._put(update(shelf.value.hasData ? shelf.value.data as T : null));
  }

  /// Runs a write, then reloads everything under [refresh], whether the
  /// write worked or not. [optimistic] may [put] the expected result first;
  /// if the write fails, the shelves under [refresh] go back to what they
  /// held before it, and the error is rethrown.
  Future<R> change<R>(
    Future<R> Function() write, {
    List<LarderKey> refresh = const [],
    void Function(Larder larder)? optimistic,
  }) async {
    final before = <Shelf<dynamic>, Snapshot<dynamic>>{
      if (optimistic != null)
        for (final prefix in refresh)
          for (final shelf in _matching(prefix)) shelf: shelf.value,
    };
    optimistic?.call(this);
    try {
      return await write();
    } catch (_) {
      before.forEach((shelf, snapshot) => shelf._rollBack(snapshot));
      rethrow;
    } finally {
      if (!_disposed) {
        for (final prefix in refresh) {
          invalidate(prefix);
        }
      }
    }
  }

  /// Marks every shelf under [prefix] stale and reloads the watched ones;
  /// call it after a write that changes them.
  void invalidate(LarderKey prefix) {
    for (final shelf in _matching(prefix)) {
      shelf._invalidate();
    }
  }

  /// Forgets every shelf under [prefix] and its saved copy. Watchers move to
  /// a fresh shelf and load again.
  Future<void> remove(LarderKey prefix) async {
    for (final shelf in _matching(prefix)) {
      shelf._evict();
    }
    final store = this.store;
    if (store == null) return;
    final parts = _partsOf(prefix);
    await _guard(
      () => store.deleteWhere((id) => _startsWith(_partsOfId(id), parts)),
    );
  }

  /// Reloads the stale shelves something watches; call it when the app
  /// returns to the foreground or the network comes back.
  void resumed() {
    for (final shelf in [..._shelves.values]) {
      if (shelf.watched && shelf.stale) shelf._refetchQuietly();
    }
  }

  /// Adds the next page to a paged list. Calls while one is loading share it.
  Future<void> more<T, C>(PagedSource<T, C> source) {
    final shelf = this.shelf(source);
    return shelf._more ??=
        _loadMore(shelf, source).whenComplete(() => shelf._more = null);
  }

  Future<void> _loadMore<T, C>(
    Shelf<Paged<T, C>> shelf,
    PagedSource<T, C> source,
  ) async {
    final current = shelf.value;
    if (!current.hasData) return;
    final paged = current.data as Paged<T, C>;
    final next = paged.next;
    if (next == null) return;
    final page = await source.loadPage(next);
    // A reload or put replaced the pages meanwhile; this page belongs to
    // the old list.
    if (shelf._gone || !identical(shelf.value.data, paged)) return;
    shelf._settle(
      Paged([...paged.pages, page.items], next: page.next),
      updatedAt: current.updatedAt,
    );
  }

  /// Drops every shelf; waiting loads fail with [LarderEvicted]. Saved
  /// copies stay in the store; remove them with [remove] first when they
  /// must go.
  void dispose() {
    _disposed = true;
    for (final shelf in [..._shelves.values]) {
      shelf._evict();
    }
  }

  Shelf<T> _shelfFor<T>(LarderKey key) {
    if (_disposed) throw StateError('This larder was disposed');
    final id = idOf(key);
    final existing = _shelves[id];
    if (existing != null) {
      if (existing is! Shelf<T>) {
        throw StateError('$id holds ${existing.runtimeType}, not Shelf<$T>');
      }
      return existing;
    }
    final created = Shelf<T>._(this, id, List.unmodifiable(key));
    _shelves[id] = created;
    created._scheduleRelease();
    return created;
  }

  Iterable<Shelf<dynamic>> _matching(LarderKey prefix) {
    final parts = _partsOf(prefix);
    return [
      for (final shelf in _shelves.values)
        if (_startsWith(shelf._parts, parts)) shelf,
    ];
  }

  Future<R?> _guard<R>(Future<R> Function() action) async {
    try {
      return await action();
    } catch (error, stackTrace) {
      onStoreError?.call(error, stackTrace);
      return null;
    }
  }
}

List<String> _partsOf(LarderKey key) =>
    [for (final part in key) jsonEncode(part)];

List<String> _partsOfId(String id) {
  try {
    return _partsOf(jsonDecode(id) as List<Object?>);
  } catch (_) {
    return const []; // Not a larder id.
  }
}

bool _startsWith(List<String> parts, List<String> prefix) {
  if (parts.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (parts[i] != prefix[i]) return false;
  }
  return true;
}

/// One key's data and loads. Listen to it (or use `LarderBuilder`) to load
/// and follow it.
class Shelf<T> extends ChangeNotifier implements ValueListenable<Snapshot<T>> {
  Shelf._(this._larder, this.id, this.key) : _parts = _partsOf(key);

  final Larder _larder;
  final String id;
  final LarderKey key;
  final List<String> _parts;

  Source<T>? _source;
  Snapshot<T> _value = Snapshot<T>();
  var _watchers = 0;

  /// Raised whenever a running load must not land: a put, an invalidate, an
  /// eviction.
  var _epoch = 0;
  var _invalid = false;
  var _gone = false;
  Completer<T>? _pending;
  Future<T>? _inflight;
  Future<void>? _restoring;
  Future<void>? _more;
  Future<void> _writes = Future.value();
  Timer? _retry, _poll, _release;

  @override
  Snapshot<T> get value => _value;

  bool get watched => _watchers > 0;

  /// Removed from its larder; watchers should take the key's new shelf.
  bool get gone => _gone;

  /// Missing, invalidated, a saved copy, or older than [Source.freshFor].
  bool get stale {
    final at = _value.updatedAt;
    if (!_value.hasData || at == null || _invalid || _value.saved) return true;
    final freshFor = _source?.freshFor ?? Duration.zero;
    return !_larder._now().isBefore(at.add(freshFor));
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (++_watchers == 1) _activate();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_watchers > 0 && --_watchers == 0) _deactivate();
  }

  /// Loads now, or joins the load already running.
  Future<T> fetch() {
    final running = _inflight;
    if (running != null) return running;
    if (_gone) return Future.error(const LarderEvicted());
    final source = _source;
    if (source == null) {
      return Future.error(StateError('$id has no source to load it'));
    }
    if (!source.enabled) {
      return Future.error(StateError('$id is not enabled'));
    }
    final done = Completer<T>();
    final future = done.future..ignore();
    _pending = done;
    _inflight = future;
    _set(_with(fetching: true));
    unawaited(_attempt(source, _epoch, 0, done));
    return future;
  }

  Future<void> _attempt(
    Source<T> source,
    int epoch,
    int tries,
    Completer<T> done,
  ) async {
    try {
      final data = await source.load();
      if (done.isCompleted || epoch != _epoch) return;
      _pending = null;
      _inflight = null;
      _settle(data);
      done.complete(data);
    } catch (error, stackTrace) {
      if (done.isCompleted || epoch != _epoch) return;
      final delays = source.retryDelays;
      if (tries < delays.length && (source.retryIf?.call(error) ?? true)) {
        _retry = Timer(delays[tries], () {
          unawaited(_attempt(source, epoch, tries + 1, done));
        });
        return;
      }
      _pending = null;
      _inflight = null;
      _set(_with(fetching: false, error: error, stackTrace: stackTrace));
      done.completeError(error, stackTrace);
    }
  }

  void _activate() {
    _release?.cancel();
    if (_gone) return;
    final source = _source;
    if (source != null && source.enabled && stale && _inflight == null) {
      // Builders read this in the frame that subscribed; the load itself
      // starts after it, so no listener is told during a build.
      _value = _with(fetching: true);
      scheduleMicrotask(() {
        if (!_gone) _refetchQuietly();
      });
    }
    unawaited(_restore());
    final every = source?.refetchEvery;
    if (every != null) {
      _poll?.cancel();
      _poll = Timer.periodic(every, (_) {
        if (_inflight == null) _refetchQuietly();
      });
    }
  }

  void _deactivate() {
    _poll?.cancel();
    _poll = null;
    _scheduleRelease();
  }

  void _scheduleRelease() {
    _release?.cancel();
    if (_gone) return;
    _release = Timer(_source?.keepFor ?? const Duration(minutes: 5), () {
      if (watched || _pending != null || _gone) return;
      _gone = true;
      if (identical(_larder._shelves[id], this)) _larder._shelves.remove(id);
    });
  }

  void _refetchQuietly() {
    if (_source?.enabled ?? false) fetch().ignore();
  }

  /// Drops the running load: its answer will not land.
  void _drop() {
    _epoch++;
    _retry?.cancel();
    _retry = null;
    _pending = null;
    _inflight = null;
  }

  void _put(T data) {
    final waiting = _pending;
    _drop();
    _settle(data);
    waiting?.complete(data);
  }

  void _rollBack(Snapshot<T> snapshot) {
    if (_gone) return;
    final waiting = _pending;
    _drop();
    _set(snapshot);
    if (snapshot.hasData) {
      _save(snapshot.data as T);
      waiting?.complete(snapshot.data as T);
    } else {
      waiting?.completeError(const LarderEvicted());
    }
  }

  void _invalidate() {
    _invalid = true;
    // A load already running may carry what the write changed, so it is
    // replaced even when nothing watches.
    final source = _source;
    if (source == null || !source.enabled) return;
    if (!watched && _pending == null) return;
    final waiting = _pending;
    _drop();
    final reload = fetch();
    waiting?.complete(reload);
  }

  void _evict() {
    final waiting = _pending;
    _drop();
    _poll?.cancel();
    _release?.cancel();
    _gone = true;
    if (identical(_larder._shelves[id], this)) _larder._shelves.remove(id);
    waiting?.completeError(const LarderEvicted());
    _set(Snapshot<T>());
  }

  void _settle(T data, {DateTime? updatedAt}) {
    _invalid = false;
    _set(Snapshot<T>(
      data: data,
      hasData: true,
      updatedAt: updatedAt ?? _larder._now(),
      fetching: _inflight != null,
    ));
    _save(data);
  }

  Future<void> _restore() => _restoring ??= _readSaved();

  Future<void> _readSaved() async {
    final saved = _source?.saved;
    final store = _larder.store;
    if (saved == null || store == null) return;
    final epoch = _epoch;
    final raw = await _larder._guard(() => store.read(id));
    if (raw == null || epoch != _epoch || _gone || _value.hasData) return;
    try {
      final envelope = jsonDecode(raw) as Map<String, Object?>;
      final at = DateTime.fromMillisecondsSinceEpoch(envelope['at'] as int);
      if (envelope['v'] != saved.version ||
          _larder._now().difference(at) > saved.maxAge) {
        await _larder._guard(() => store.delete(id));
        return;
      }
      final data = saved.decode(envelope['data']);
      if (epoch != _epoch || _gone || _value.hasData) return;
      _set(Snapshot<T>(
        data: data,
        hasData: true,
        updatedAt: at,
        saved: true,
        fetching: _value.fetching,
        error: _value.error,
        stackTrace: _value.stackTrace,
      ));
    } catch (error, stackTrace) {
      _larder.onStoreError?.call(error, stackTrace);
      await _larder._guard(() => store.delete(id));
    }
  }

  void _save(T data) {
    final saved = _source?.saved;
    final store = _larder.store;
    if (saved == null || store == null) return;
    final String raw;
    try {
      raw = jsonEncode({
        'v': saved.version,
        'at': _larder._now().millisecondsSinceEpoch,
        'data': saved.encode(data),
      });
    } catch (error, stackTrace) {
      _larder.onStoreError?.call(error, stackTrace);
      return;
    }
    // In order, and never after the shelf was removed.
    _writes = _writes.then((_) async {
      if (!_gone) await _larder._guard(() => store.write(id, raw));
    });
  }

  Snapshot<T> _with({
    required bool fetching,
    Object? error,
    StackTrace? stackTrace,
  }) =>
      Snapshot<T>(
        data: _value.data,
        hasData: _value.hasData,
        error: fetching ? _value.error : error,
        stackTrace: fetching ? _value.stackTrace : stackTrace,
        fetching: fetching,
        updatedAt: _value.updatedAt,
        saved: _value.saved,
      );

  void _set(Snapshot<T> value) {
    _value = value;
    notifyListeners();
  }
}
