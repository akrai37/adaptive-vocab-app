import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vocab_app/data/answer_log.dart';
import 'package:vocab_app/data/database.dart';
import 'package:vocab_app/data/round_log.dart';
import 'package:vocab_app/data/session.dart';
import 'package:vocab_app/data/word_repository.dart';
import 'package:vocab_app/l10n.dart';
import 'package:vocab_app/logic/scoring.dart';
import 'package:vocab_app/models/activity.dart';
import 'package:vocab_app/models/answer.dart';

void main() {
  sqfliteFfiInit();
  final words = WordRepository.fromJson(
    jsonDecode(File('content/words.json').readAsStringSync())
        as Map<String, dynamic>,
  );

  late Database db;
  setUp(
    () async => db = await openAppDatabase(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    ),
  );
  tearDown(() => db.close());

  Future<Session> start(String player) => Session.start(
    words: words,
    log: AnswerLog(db),
    rounds: RoundLog(db),
    learnerId: player,
  );

  Future<void> answer(
    Session s,
    String id, {
    int times = 1,
    bool right = true,
    bool helped = false,
  }) async {
    final w = words.byId(id);
    for (var i = 0; i < times; i++) {
      await s.record(
        activity: Activity.pictureQuiz,
        word: w,
        chosen: right ? w : words.byId('dog'),
        latency: const Duration(seconds: 2),
        helped: helped,
        at: DateTime(2026, 11, 1, 10, s.stats[id]?.shown ?? 0),
      );
    }
  }

  test('the app is in English; Spanish is only for help', () async {
    final s = await start('mia');
    expect(enTexts.learnToday, 'What will you learn today?');
    expect(s.groupName('animals'), 'Animals');
    expect(s.groupName('animals', helpLanguage), 'Animales');
    expect(s.groupName('mix', helpLanguage), 'Todo mezclado');
  });

  test('right with Spanish help does not move the word up', () async {
    final s = await start('mia');
    await answer(s, 'cat', times: 2);
    expect(s.stats['cat']!.box, 2);

    await answer(s, 'cat', helped: true);
    expect(s.stats['cat']!.box, 2, reason: 'stays, so it comes back as soon');
    expect(s.stats['cat']!.helped, 1);
    expect(s.stats['cat']!.missed, 0);

    await answer(s, 'cat');
    expect(s.stats['cat']!.box, 3, reason: 'without help it moves up again');

    // Saved, so it is the same after a restart.
    final saved = await AnswerLog(db).all(learnerId: 'mia');
    expect(saved.map((a) => a.helped), [false, false, true, false]);
    expect(saved.every((a) => a.language == 'en'), isTrue);
    final again = await start('mia');
    expect(again.stats['cat']!.box, 3);
    expect(again.stats['cat']!.helped, 1);
  });

  test('wrong with Spanish help is still a miss', () async {
    final s = await start('mia');
    await answer(s, 'cat', times: 2);
    await answer(s, 'cat', right: false, helped: true);
    expect(s.stats['cat']!.box, 0);
    expect(s.stats['cat']!.missed, 1);
  });

  test('a right answer with help earns the base points only', () {
    AnswerPoints score({required bool helped}) => scoreAnswer(
      correct: true,
      streak: 4,
      latency: const Duration(seconds: 1),
      hard: true,
      helped: helped,
    );
    expect(score(helped: true).total, pointsCorrect);
    expect(score(helped: false).total, greaterThan(pointsCorrect));
  });

  test('answers from the old Spanish mode do not count as English', () async {
    await AnswerLog(db).add(
      Answer(
        learnerId: 'mia',
        activityType: Activity.pictureQuiz.key,
        wordId: 'cat',
        chosen: 'cat',
        correct: true,
        latencyMs: 900,
        timestamp: DateTime(2026, 11, 1),
        language: 'es',
      ),
    );
    final s = await start('mia');
    expect(s.stats['cat'], isNull);
  });

  test('every screen text exists in both languages', () {
    final en = textsFor('en'), es = textsFor('es');
    expect(es.name, 'Español');
    expect(es.greatJob, isNot(en.greatJob));
    for (final a in Activity.values) {
      expect(es.game(a), isNotEmpty);
    }
    expect(es.game(Activity.bubblePop), isNot(en.game(Activity.bubblePop)));
  });
}
