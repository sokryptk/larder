/// Names one piece of data. Parts must be JSON values (strings, numbers,
/// booleans, null, lists, maps). Put whoever is signed in first, so data
/// never crosses accounts: `['acct-1', 'chats', spaceId]`.
typedef LarderKey = List<Object?>;

/// How to load one piece of data and how long to trust it.
class Source<T> {
  const Source({
    required this.key,
    required this.load,
    this.freshFor = Duration.zero,
    this.keepFor = const Duration(minutes: 5),
    this.refetchEvery,
    this.saved,
    this.retryDelays = defaultRetryDelays,
    this.retryIf,
    this.enabled = true,
  });

  static const defaultRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 3),
    Duration(seconds: 6),
  ];

  final LarderKey key;
  final Future<T> Function() load;

  /// How long loaded data counts as current. Until then, a new watcher draws
  /// it without loading again. Zero reloads on every new watcher, behind the
  /// copy it already shows.
  final Duration freshFor;

  /// How long data stays in memory once nothing watches it.
  final Duration keepFor;

  /// Reloads this often while something watches it.
  final Duration? refetchEvery;

  /// Keeps a copy in the larder's store, drawn on the next launch until the
  /// first load answers. Leave it off for anything that must never be shown
  /// stale: credentials, balances, approvals, live status.
  final SavedCopy<T>? saved;

  /// Waits between attempts after a failed load; empty fails at once.
  final List<Duration> retryDelays;

  /// Whether an error is worth another attempt; every error is by default.
  final bool Function(Object error)? retryIf;

  /// False holds loads back, for data that needs something not known yet
  /// (a selected id, a signed-in user). Watchers still see any data held.
  final bool enabled;
}

/// Turns data into JSON for the store and back.
class SavedCopy<T> {
  const SavedCopy({
    required this.encode,
    required this.decode,
    this.version = 1,
    this.maxAge = const Duration(hours: 24),
  });

  final Object? Function(T data) encode;
  final T Function(Object? json) decode;

  /// Raise it when the shape changes: older copies are dropped, never
  /// migrated.
  final int version;

  /// Copies older than this are dropped instead of drawn.
  final Duration maxAge;
}
