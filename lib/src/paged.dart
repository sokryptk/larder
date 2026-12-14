import 'package:flutter/foundation.dart';

import 'source.dart';

/// One load of a paged list, and the cursor of the page after it.
class PageResult<T, C> {
  const PageResult(this.items, {this.next});

  final List<T> items;

  /// Null on the last page.
  final C? next;
}

/// The pages loaded so far.
@immutable
class Paged<T, C> {
  const Paged(this.pages, {this.next});

  final List<List<T>> pages;
  final C? next;

  bool get hasMore => next != null;
  List<T> get items => [for (final page in pages) ...page];
}

/// A list loaded a page at a time. Loading again starts over from the first
/// page; `Larder.more` adds the next one.
class PagedSource<T, C> extends Source<Paged<T, C>> {
  PagedSource({
    required super.key,
    required this.loadPage,
    super.freshFor,
    super.keepFor,
    super.refetchEvery,
    super.saved,
    super.retryDelays,
    super.retryIf,
    super.enabled,
  }) : super(load: () => _firstPage(loadPage));

  /// Loads the page at [cursor]; null asks for the first.
  final Future<PageResult<T, C>> Function(C? cursor) loadPage;
}

Future<Paged<T, C>> _firstPage<T, C>(
  Future<PageResult<T, C>> Function(C? cursor) loadPage,
) async {
  final page = await loadPage(null);
  return Paged([page.items], next: page.next);
}
