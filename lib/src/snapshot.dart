import 'package:flutter/foundation.dart';

/// What a shelf holds at one moment.
@immutable
class Snapshot<T> {
  const Snapshot({
    this.data,
    this.hasData = false,
    this.error,
    this.stackTrace,
    this.fetching = false,
    this.updatedAt,
    this.saved = false,
  });

  final T? data;
  final bool hasData;

  /// The last load's failure. Data loaded before it stays in [data].
  final Object? error;
  final StackTrace? stackTrace;

  /// A load is running.
  final bool fetching;

  /// When [data] was loaded.
  final DateTime? updatedAt;

  /// [data] is a copy from an earlier launch that no load has confirmed yet.
  final bool saved;

  bool get hasError => error != null;

  /// Nothing to draw yet and a load is running.
  bool get isLoading => fetching && !hasData && error == null;

  /// Data is drawn and a load is running behind it.
  bool get isRefreshing => fetching && hasData;

  T get requireData {
    if (!hasData) throw StateError('This snapshot has no data');
    return data as T;
  }
}
