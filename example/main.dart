import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:larder/larder.dart';

/// Pretend server call.
Future<List<String>> fetchChats(String account) async {
  await Future<void>.delayed(const Duration(milliseconds: 400));
  return ['Trip plan', 'Invoices', 'Cover letter'];
}

Source<List<String>> chats(String account) => Source(
      key: [account, 'chats'],
      load: () => fetchChats(account),
      freshFor: const Duration(seconds: 30),
      saved: SavedCopy(
        encode: (chats) => chats,
        decode: (json) => [for (final c in json as List) c as String],
      ),
    );

void main() {
  final larder = Larder(store: MemoryStore());
  runApp(LarderScope(larder: larder, child: const App()));
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Chats')),
          body: LarderBuilder<List<String>>(
            source: chats('acct-1'),
            builder: (context, snapshot) {
              if (snapshot.isLoading) {
                return const Center(child: CircularProgressIndicator());
              }
              if (!snapshot.hasData) {
                return Center(child: Text('${snapshot.error}'));
              }
              return RefreshIndicator(
                onRefresh: () async {
                  LarderScope.of(context).invalidate(['acct-1', 'chats']);
                },
                child: ListView(
                  children: [
                    for (final chat in snapshot.requireData)
                      ListTile(title: Text(chat)),
                    ListTile(
                        title: Text(
                            jsonEncode(snapshot.updatedAt?.toIso8601String()))),
                  ],
                ),
              );
            },
          ),
        ),
      );
}
