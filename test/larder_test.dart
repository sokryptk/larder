import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:larder/larder.dart';

class _Server {
  var calls = 0;
  final answers = <Completer<String>>[];

  Future<String> load() {
    calls++;
    final answer = Completer<String>();
    answers.add(answer);
    return answer.future;
  }
}

Source<String> _source(
  _Server server, {
  LarderKey key = const ['me', 'name'],
  Duration freshFor = Duration.zero,
  SavedCopy<String>? saved,
  List<Duration> retryDelays = const [],
}) =>
    Source(
      key: key,
      load: server.load,
      freshFor: freshFor,
      saved: saved,
      retryDelays: retryDelays,
    );

final _text = SavedCopy<String>(encode: (s) => s, decode: (j) => j as String);

void main() {
  test('concurrent reads share one load', () async {
    final server = _Server();
    final larder = Larder();
    final a = larder.read(_source(server));
    final b = larder.read(_source(server));
    server.answers.single.complete('Ada');
    expect(await a, 'Ada');
    expect(await b, 'Ada');
    expect(server.calls, 1);
  });

  test('fresh data is read without loading again', () async {
    final server = _Server();
    final larder = Larder();
    final source = _source(server, freshFor: const Duration(minutes: 1));
    final first = larder.read(source);
    server.answers.single.complete('Ada');
    await first;
    expect(await larder.read(source), 'Ada');
    expect(server.calls, 1);
  });

  test('a watcher draws the saved copy, then the loaded data', () async {
    final store = MemoryStore()
      ..values[Larder.idOf(['me', 'name'])] = jsonEncode({
        'v': 1,
        'at': DateTime.now().millisecondsSinceEpoch,
        'data': 'Old',
      });
    final server = _Server();
    final shelf = Larder(store: store).shelf(_source(server, saved: _text));
    final seen = <Snapshot<String>>[];
    shelf.addListener(() => seen.add(shelf.value));
    await pumpEventQueue();
    expect(seen.last.data, 'Old');
    expect(seen.last.saved, isTrue);
    expect(seen.last.fetching, isTrue);

    server.answers.single.complete('New');
    await pumpEventQueue();
    expect(shelf.value.data, 'New');
    expect(shelf.value.saved, isFalse);
    expect(jsonDecode(store.values.values.single)['data'], 'New');
  });

  test('a copy from an older shape is dropped', () async {
    final store = MemoryStore()
      ..values[Larder.idOf(['me', 'name'])] = jsonEncode({
        'v': 1,
        'at': DateTime.now().millisecondsSinceEpoch,
        'data': 'Old',
      });
    final larder = Larder(store: store);
    final source = _source(
      _Server(),
      saved:
          SavedCopy(encode: (s) => s, decode: (j) => j as String, version: 2),
    );
    await larder.restore(source);
    expect(larder.peek<String>(['me', 'name']), isNull);
    expect(store.values, isEmpty);
  });

  test('invalidate reloads watched shelves under the prefix', () async {
    final server = _Server();
    final larder = Larder();
    final shelf = larder.shelf(_source(server, key: ['me', 'chats', 1]));
    shelf.addListener(() {});
    await pumpEventQueue();
    server.answers.single.complete('one');
    await pumpEventQueue();

    larder.invalidate(['me', 'chats']);
    expect(server.calls, 2);
    server.answers.last.complete('two');
    await pumpEventQueue();
    expect(shelf.value.data, 'two');
  });

  test('invalidate replaces a running load so pre-write data never lands',
      () async {
    final server = _Server();
    final larder = Larder();
    final waiting = larder.read(_source(server));
    larder.invalidate(['me']);
    server.answers.first.complete('before the write');
    server.answers.last.complete('after the write');
    expect(await waiting, 'after the write');
    expect(larder.peek<String>(['me', 'name']), 'after the write');
  });

  test('put drops the running load and answers its waiters', () async {
    final server = _Server();
    final larder = Larder();
    final waiting = larder.read(_source(server));
    larder.put<String>(['me', 'name'], (current) => 'Optimistic');
    server.answers.single.complete('Late');
    expect(await waiting, 'Optimistic');
    await pumpEventQueue();
    expect(larder.peek<String>(['me', 'name']), 'Optimistic');
  });

  test('a failed load retries, then keeps the data it had', () {
    fakeAsync((async) {
      var calls = 0;
      final larder = Larder();
      final source = Source<String>(
        key: const ['me'],
        load: () async {
          if (++calls == 1) return 'Ada';
          throw StateError('offline');
        },
        retryDelays: const [Duration(seconds: 1)],
      );
      larder.read(source);
      async.flushMicrotasks();
      larder.invalidate(['me']);
      Object? failure;
      larder.read(source).catchError((Object e) {
        failure = e;
        return '';
      });
      async.flushMicrotasks();
      expect(calls, 2);
      async.elapse(const Duration(seconds: 1));
      expect(calls, 3);
      expect(failure, isStateError);
      final shelf = larder.shelf(source);
      expect(shelf.value.data, 'Ada');
      expect(shelf.value.hasError, isTrue);
    });
  });

  test('remove fails waiting loads and deletes saved copies', () async {
    final store = MemoryStore()
      ..values[Larder.idOf(['a', 'x'])] = '{}'
      ..values[Larder.idOf(['b', 'x'])] = '{}';
    final larder = Larder(store: store);
    final waiting = larder.read(_source(_Server(), key: ['a', 'y']));
    await larder.remove(['a']);
    await expectLater(waiting, throwsA(isA<LarderEvicted>()));
    expect(store.values.keys, [
      Larder.idOf(['b', 'x'])
    ]);
  });

  test('an unwatched shelf is released after keepFor', () {
    fakeAsync((async) {
      final larder = Larder();
      final source = Source<String>(
        key: const ['k'],
        load: () async => 'v',
        keepFor: const Duration(minutes: 1),
      );
      larder.read(source);
      async.flushMicrotasks();
      expect(larder.peek<String>(['k']), 'v');
      async.elapse(const Duration(minutes: 2));
      expect(larder.peek<String>(['k']), isNull);
    });
  });

  test('more adds pages; a reload starts over', () async {
    final larder = Larder();
    var reloads = 0;
    final source = PagedSource<int, int>(
      key: const ['numbers'],
      loadPage: (cursor) async {
        if (cursor == null) reloads++;
        final start = cursor ?? 0;
        return PageResult([start, start + 1],
            next: start < 2 ? start + 2 : null);
      },
    );
    await larder.read(source);
    await larder.more(source);
    final paged = larder.peek<Paged<int, int>>(['numbers'])!;
    expect(paged.items, [0, 1, 2, 3]);
    expect(paged.hasMore, isFalse);

    larder.invalidate(['numbers']);
    await larder.read(source);
    expect(larder.peek<Paged<int, int>>(['numbers'])!.items, [0, 1]);
    expect(reloads, 2);
  });

  test('a disabled source waits until it is enabled', () async {
    final server = _Server();
    final larder = Larder();
    Source<String> source(bool enabled) => Source(
          key: const ['me', 'name'],
          load: server.load,
          enabled: enabled,
          retryDelays: const [],
        );
    final shelf = larder.shelf(source(false))..addListener(() {});
    await pumpEventQueue();
    expect(server.calls, 0);
    expect(shelf.value.fetching, isFalse);

    larder.shelf(source(true));
    await pumpEventQueue();
    expect(server.calls, 1);
  });

  test('a failed change rolls back its optimistic put and reloads', () async {
    var name = 'Ada';
    final larder = Larder();
    final source = Source<String>(
      key: const ['me', 'name'],
      load: () async => name,
      retryDelays: const [],
    );
    final shelf = larder.shelf(source)..addListener(() {});
    await pumpEventQueue();

    final change = larder.change<void>(
      () async => throw StateError('refused'),
      refresh: [
        ['me'],
      ],
      optimistic: (larder) =>
          larder.put<String>(['me', 'name'], (_) => 'Grace'),
    );
    expect(shelf.value.data, 'Grace');
    await expectLater(change, throwsStateError);
    expect(shelf.value.data, 'Ada');

    name = 'Ada Lovelace';
    await larder.change(() async {}, refresh: [
      ['me'],
    ]);
    await pumpEventQueue();
    expect(shelf.value.data, 'Ada Lovelace');
  });

  testWidgets('LarderBuilder follows its source and its key', (tester) async {
    final larder = Larder();
    Widget app(String who) => LarderScope(
          larder: larder,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: LarderBuilder<String>(
              source: Source(
                key: [who],
                load: () async => 'hello $who',
                retryDelays: const [],
              ),
              builder: (context, snapshot) =>
                  Text(snapshot.isLoading ? 'loading' : snapshot.data ?? ''),
            ),
          ),
        );

    await tester.pumpWidget(app('ada'));
    expect(find.text('loading'), findsOneWidget);
    await tester.pump();
    expect(find.text('hello ada'), findsOneWidget);

    await tester.pumpWidget(app('grace'));
    await tester.pump();
    expect(find.text('hello grace'), findsOneWidget);

    await tester.pumpWidget(app('ada'));
    expect(find.text('hello ada'), findsOneWidget);
    larder.dispose();
  });
}
