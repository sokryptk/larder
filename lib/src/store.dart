/// Where saved copies live between launches: files, secure storage, a
/// database. Values are JSON text; keys are the shelf ids.
abstract interface class LarderStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteWhere(bool Function(String key) test);
}

/// A store that forgets everything when the app stops; for tests.
class MemoryStore implements LarderStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> deleteWhere(bool Function(String key) test) async =>
      values.removeWhere((key, _) => test(key));
}
