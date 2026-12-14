# larder

Keyed server data for Flutter.
A screen draws the data it already has at once, the larder refreshes it in the background, and every screen asking for the same key shares one load.
Copies can be kept between launches, so the app opens on its last state instead of a spinner.

## Why

Loading in `initState` and keeping the result in widget state means every visit starts from a spinner, the same request runs once per screen that wants it, and each screen invents its own way to drop answers that arrive too late.
A larder keeps that data in one place, keyed by what it is, and every screen subscribes to it.

## Use

```dart
final larder = Larder(store: myStore); // one per signed-in account

Source<List<Chat>> chats(String account, String space) => Source(
      key: [account, 'chats', space], // who is signed in first
      load: () => api.listChats(space),
      freshFor: const Duration(seconds: 30),
      saved: SavedCopy(
        encode: (chats) => [for (final c in chats) c.toJson()],
        decode: (json) => [for (final c in json as List) Chat.fromJson(c)],
      ),
    );

runApp(LarderScope(larder: larder, child: const App()));

LarderBuilder<List<Chat>>(
  source: chats(account, space),
  builder: (context, snapshot) {
    if (snapshot.isLoading) return const Spinner();
    if (!snapshot.hasData) return ErrorView(snapshot.error);
    return ChatList(snapshot.requireData);
  },
);
```

Code that is not a widget subscribes the same way: `larder.shelf(source)` is a `ValueListenable<Snapshot<T>>`, and `larder.read(source)` returns the data, loading it first when it is missing or stale.

## What it does

| | |
|---|---|
| Shared loads | Every reader and watcher of a key joins the one load in flight. |
| Draw, then refresh | Watching a stale key draws what it has and loads behind it. `freshFor` says how long data needs no reload. |
| Saved copies | Sources with `saved` keep a JSON copy in your `LarderStore` (files, secure storage, a database), drawn on the next launch until the first load answers. Copies carry a `version`; a changed shape drops them instead of migrating. `maxAge` defaults to 24 hours. |
| After a write | `invalidate(prefix)` marks every key under the prefix stale and reloads the watched ones. A load already running is replaced, so data from before the write never lands. |
| Before the server answers | `put(key, update)` sets the data now; a running load for the key is dropped. |
| Scope changes | `remove(prefix)` forgets keys and their saved copies; watchers move to a fresh shelf. `dispose()` drops everything, for sign-out. |
| Retries | `retryDelays` (1 s, 3 s, 6 s by default) and `retryIf`. A failure keeps the data loaded before it and sets `error`. |
| Polling | `refetchEvery` reloads while something watches. |
| Foreground | `LarderScope` reloads watched, stale keys when the app resumes; call `larder.resumed()` yourself when the network comes back. |
| Memory | A key nothing watches is released after `keepFor` (5 minutes by default). |
| Paged lists | `PagedSource` loads a page at a time; `larder.more(source)` adds the next one, and a reload starts over from the first. |

## What not to save

Saved copies are for drawing quickly, not for trusting.
Leave `saved` off for credentials, balances, approvals, live status and anything the server marks `no-store`, and render fields that go stale in minutes (relative times, unread dots) from loaded data only: `snapshot.saved` is true until a load confirms the copy.

## Keys

Key parts must be JSON values.
Put the signed-in account first and use one larder per account, so nothing crosses accounts even when a key is reused.
