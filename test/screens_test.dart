import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vocab_app/config.dart';
import 'package:vocab_app/data/answer_log.dart';
import 'package:vocab_app/data/database.dart';
import 'package:vocab_app/data/learner_store.dart';
import 'package:vocab_app/data/round_log.dart';
import 'package:vocab_app/data/session.dart';
import 'package:vocab_app/data/speaker.dart';
import 'package:vocab_app/data/word_repository.dart';
import 'package:vocab_app/logic/scoring.dart';
import 'package:vocab_app/main.dart';
import 'package:vocab_app/vocab_game.dart';
import 'package:vocab_app/models/activity.dart';
import 'package:vocab_app/models/answer.dart';
import 'package:vocab_app/screens/kid_picker_screen.dart';
import 'package:vocab_app/models/learner.dart';
import 'package:vocab_app/models/word.dart';
import 'package:vocab_app/screens/bridge_run_screen.dart';
import 'package:vocab_app/screens/home_screen.dart';
import 'package:vocab_app/screens/memory_match_screen.dart';
import 'package:vocab_app/screens/quiz_screen.dart';
import 'package:vocab_app/theme.dart';
import 'package:vocab_app/widgets/why_note.dart';
import 'package:vocab_app/widgets/word_picture.dart';

void main() {
  sqfliteFfiInit();
  final words = WordRepository.fromJson(
    jsonDecode(File('content/words.json').readAsStringSync())
        as Map<String, dynamic>,
  );

  late AnswerLog log;
  late LearnerStore learners;
  late Learner mia;
  late Session session;

  setUp(() async {
    // No-isolate factory so database futures complete inside widget tests.
    final db = await openAppDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: inMemoryDatabasePath,
    );
    log = AnswerLog(db);
    learners = LearnerStore(db);
    mia = await learners.add(name: 'Mia', avatar: 'cat');
    session = await Session.start(
      words: words,
      log: log,
      rounds: RoundLog(db),
      learnerId: mia.id,
      random: Random(7),
    );
  });
  tearDown(() => log.close());

  /// Mia's home screen, as if she had tapped her avatar.
  Future<void> openHome(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800)); // tablet
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: HomeScreen(
          session: session,
          speaker: Speaker.silent(),
          learner: mia,
        ),
      ),
    );
  }

  /// A few frames, for screens whose animations never stop.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openGame(WidgetTester tester, String game) async {
    await openHome(tester);
    await tester.tap(find.text('Animals'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(game));
    // Bridge Run's scene animates forever (clouds, waves) and Bubble Pop's
    // clock runs for the whole round, so they never "settle"; give them a
    // fixed moment instead.
    if (game == 'Bridge Run' || game == 'Bubble Pop') {
      await settle(tester);
    } else {
      await tester.pumpAndSettle();
    }
  }

  /// The word the quiz is currently asking for.
  Word asked() => words
      .inCategory('animals')
      .firstWhere((w) => find.text(w.label('en')).evaluate().isNotEmpty);

  testWidgets('quiz: right tap is logged as correct', (tester) async {
    await openGame(tester, 'Find it');
    final target = asked();
    expect(find.byType(BigTile), findsNWidgets(4));

    await tester.tap(find.byKey(ValueKey(target.id)));
    await tester.pump(const Duration(seconds: 1));

    final s = session.stats[target.id]!;
    expect(s.graded, 1);
    expect(s.missed, 0);
    expect(await log.all(learnerId: mia.id), hasLength(1));
  });

  testWidgets('quiz: wrong tap logs which option was chosen', (tester) async {
    await openGame(tester, 'Find it');
    final target = asked();
    final wrong = tester
        .widgetList<BigTile>(find.byType(BigTile))
        .map((b) => (b.key as ValueKey<String>).value)
        .firstWhere((id) => id != target.id);

    await tester.tap(find.byKey(ValueKey(wrong)));
    await tester.tap(find.byKey(ValueKey(target.id))); // second tap ignored
    await tester.pump(const Duration(seconds: 3));

    final rows = await log.all(learnerId: mia.id);
    expect(rows, hasLength(1));
    expect(rows.single.chosen, wrong);
    expect(rows.single.correct, isFalse);
  });

  testWidgets('quiz: a full round ends on the stars screen', (tester) async {
    await openGame(tester, 'Find it');
    for (var i = 0; i < roundLength; i++) {
      await tester.tap(find.byKey(ValueKey(asked().id)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }
    expect(find.text('Great job!'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(3));
    expect(await log.all(learnerId: mia.id), hasLength(roundLength));
  });

  testWidgets('quiz: no word twice in a round, even when all wrong', (
    tester,
  ) async {
    await openGame(tester, 'Find it');
    final seen = <String>[];
    for (var i = 0; i < roundLength; i++) {
      final target = asked();
      seen.add(target.id);
      final wrong = tester
          .widgetList<BigTile>(find.byType(BigTile))
          .map((b) => (b.key as ValueKey<String>).value)
          .firstWhere((id) => id != target.id);
      await tester.tap(find.byKey(ValueKey(wrong)));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    }
    expect(seen.toSet(), hasLength(roundLength), reason: '$seen');
  });

  testWidgets('flashcards: each card is logged as ungraded', (tester) async {
    await openGame(tester, 'Cards');
    final shown = <String>{};
    for (var i = 0; i < roundLength; i++) {
      shown.add(
        words
            .inCategory('animals')
            .firstWhere((w) => find.text(w.label('en')).evaluate().isNotEmpty)
            .id,
      );
      await tester.tap(find.byTooltip('Next'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Great job!'), findsOneWidget);
    final rows = await log.all(learnerId: mia.id);
    expect(rows, hasLength(roundLength));
    expect(rows.every((a) => a.activityType == 'flashcard'), isTrue);
    expect(session.stats.values.every((s) => s.graded == 0), isTrue);
    expect(find.byKey(const Key('fact')), findsNothing, reason: 'round over');
    expect(shown, hasLength(roundLength), reason: 'no card repeats in a round');
  });

  testWidgets('demo notes are hidden unless a teacher turns them on', (
    tester,
  ) async {
    await openGame(tester, 'Find it');
    expect(find.byType(WhyNote), findsNothing);
    expect(find.text('New word'), findsNothing);

    // Back out, switch demo mode on, start a fresh round.
    session.showWhy = true;
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Animals'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find it'));
    await tester.pumpAndSettle();
    expect(find.text('New word'), findsOneWidget);
    expect(find.textContaining('Easy choices'), findsOneWidget);
  });

  testWidgets('quiz: right answers earn points shown in the corner', (
    tester,
  ) async {
    await openGame(tester, 'Find it');
    expect(find.text('0'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(asked().id)));
    await tester.pump(const Duration(milliseconds: 400));
    // +10 for right, +5 for under 3 seconds.
    expect(find.text('+15'), findsOneWidget);
    expect(find.text('15'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('quiz: a perfect round shows points, best and level up', (
    tester,
  ) async {
    await openGame(tester, 'Find it');
    for (var i = 0; i < roundLength; i++) {
      await tester.tap(find.byKey(ValueKey(asked().id)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }
    expect(find.text('Great job!'), findsOneWidget);
    expect(find.text('New best!'), findsOneWidget);
    expect(find.textContaining('Level up!'), findsOneWidget);
    expect(session.totalPoints, greaterThan(100));
    expect(
      find.text('+${session.totalPoints} points'),
      findsOneWidget,
      reason: 'only round so far, so round points = total',
    );

    // Home shows the new level after returning.
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Level ${session.level}'), findsOneWidget);
    expect(
      find.text('Best Find it: ${session.bestPoints(Activity.pictureQuiz)}'),
      findsOneWidget,
    );
  });

  testWidgets('Mix everything asks words from more than one group', (
    tester,
  ) async {
    await openHome(tester);
    await tester.tap(find.text('Mix everything'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find it'));
    await tester.pumpAndSettle();
    final groups = <String>{};
    for (var i = 0; i < roundLength; i++) {
      final target = words.words.firstWhere(
        (w) => find.text(w.label('en')).evaluate().isNotEmpty,
      );
      groups.add(target.category);
      await tester.tap(find.byKey(ValueKey(target.id)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }
    expect(groups.length, greaterThan(1), reason: '$groups');
  });

  testWidgets('cards show the word\'s fact', (tester) async {
    await openGame(tester, 'Cards');
    final shown = words
        .inCategory('animals')
        .firstWhere((w) => find.text(w.label('en')).evaluate().isNotEmpty);
    expect(find.text(shown.factIn('en')!), findsOneWidget);
  });

  group('Flip & Match', () {
    /// Word ids on the board, from the picture cards' keys.
    List<String> board() => [
      for (final e
          in find
              .byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith('pic-'),
              )
              .evaluate())
        (e.widget.key! as ValueKey<String>).value.substring(4),
    ];

    Future<void> flip(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }

    testWidgets('6 pairs: a picture and its word stay open', (tester) async {
      await openGame(tester, 'Flip & Match');
      final ids = board();
      expect(ids, hasLength(6));
      expect(ids.toSet(), hasLength(6));

      await flip(tester, 'pic-${ids[0]}');
      await flip(tester, 'word-${ids[0]}');
      await tester.pumpAndSettle();
      final rows = await log.all(learnerId: mia.id);
      expect(rows.single.activityType, 'memory_match');
      expect(session.stats[ids[0]]!.graded, 0, reason: 'practice, not a test');
    });

    testWidgets('a match says the word once, not twice', (tester) async {
      final speaker = _CountingSpeaker();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: MemoryMatchScreen(
            category: 'animals',
            session: session,
            speaker: speaker,
          ),
        ),
      );
      final ids = board();
      await flip(tester, 'pic-${ids[0]}');
      await flip(tester, 'word-${ids[0]}');
      await tester.pumpAndSettle();
      expect(speaker.said, [ids[0]], reason: 'word card read once');

      await flip(tester, 'word-${ids[1]}');
      await flip(tester, 'pic-${ids[1]}');
      await tester.pumpAndSettle();
      expect(speaker.said, [
        ids[0],
        ids[1],
        ids[1],
      ], reason: 'word read on flip, then again for the match');
    });

    testWidgets('a wrong pair turns back over and is not logged', (
      tester,
    ) async {
      await openGame(tester, 'Flip & Match');
      final ids = board();
      await flip(tester, 'pic-${ids[0]}');
      await flip(tester, 'word-${ids[1]}');
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pumpAndSettle();
      expect(await log.all(learnerId: mia.id), isEmpty);

      // Both cards can be flipped again: they were turned back.
      await flip(tester, 'pic-${ids[0]}');
      await flip(tester, 'word-${ids[0]}');
      await tester.pumpAndSettle();
      expect(await log.all(learnerId: mia.id), hasLength(1));
    });

    testWidgets('finding every pair ends the round; practice, no best', (
      tester,
    ) async {
      await openGame(tester, 'Flip & Match');
      for (final id in board()) {
        await flip(tester, 'pic-$id');
        await flip(tester, 'word-$id');
        await tester.pumpAndSettle();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Great job!'), findsOneWidget);
      expect(find.text('+20 points'), findsOneWidget, reason: 'finishing');
      expect(find.text('New best!'), findsNothing);
      expect(session.bestPoints(Activity.memoryMatch), 0);
      expect(session.totalPoints, pointsRoundDone);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Best Flip & Match'), findsNothing);
    });
  });

  group('Bridge Run', () {
    List<String> planks() => [
      for (final e
          in find
              .byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith('plank-'),
              )
              .evaluate())
        (e.widget.key! as ValueKey<String>).value.substring(6),
    ];

    testWidgets('three planks, hearing one does not step', (tester) async {
      await openGame(tester, 'Bridge Run');
      expect(planks(), hasLength(3));
      await tester.tap(find.byKey(ValueKey('hear-${planks()[0]}')));
      await tester.pump();
      expect(await log.all(learnerId: mia.id), isEmpty);
      expect(find.byKey(const ValueKey('life-0-true')), findsOneWidget);
    });

    testWidgets('a right step moves forward and scores; wrong loses a life', (
      tester,
    ) async {
      await openGame(tester, 'Bridge Run');
      // Step on every plank: exactly one is right. Whichever we hit first
      // tells us the answer via the log.
      final ids = planks();
      await tester.tap(find.byKey(ValueKey('plank-${ids[0]}')));
      await tester.pump();
      final first = (await log.all(learnerId: mia.id)).single;
      expect(first.activityType, 'bridge_run');
      expect(first.chosen, ids[0]);
      if (first.correct) {
        expect(find.byKey(const Key('gain')), findsOneWidget);
        expect(find.byKey(const ValueKey('life-2-true')), findsOneWidget);
      } else {
        expect(find.byKey(const Key('gain')), findsNothing);
        expect(find.byKey(const ValueKey('life-2-false')), findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 4));
      await settle(tester);
      // Next question: a fresh set of planks, no word repeated.
      expect(planks(), hasLength(3));
      expect(planks().toSet().intersection({first.wordId}), isEmpty);
    });

    testWidgets('a wrong step shakes the screen, a right one does not', (
      tester,
    ) async {
      await openGame(tester, 'Bridge Run');
      double shakeX() => tester
          .widget<Transform>(find.byKey(const Key('shake')))
          .transform
          .getTranslation()
          .x;
      Word target() =>
          tester.widget<WordPicture>(find.byType(WordPicture)).word;

      await tester.tap(find.byKey(ValueKey('plank-${target().id}')));
      await tester.pump(const Duration(milliseconds: 40));
      expect(shakeX(), 0, reason: 'right step: no shake');
      await settle(tester);
      await settle(tester);

      final wrong = planks().firstWhere((id) => id != target().id);
      await tester.tap(find.byKey(ValueKey('plank-$wrong')));
      await tester.pump(); // the shake starts on this frame
      await tester.pump(const Duration(milliseconds: 40));
      expect(shakeX(), isNot(0), reason: 'wrong step: shake');
      await settle(tester);
      expect(shakeX(), 0, reason: 'settles back');
      await tester.pump(bridgeMissTime); // let the after-answer pause finish
      await settle(tester);
    });

    testWidgets('a small group never ends the round before the flag', (
      tester,
    ) async {
      // Music has fewer words (9) than the bridge has planks (10), so words
      // must come back; one miss makes it need 11 questions.
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: BridgeRunScreen(
            category: 'music',
            session: session,
            speaker: Speaker.silent(),
          ),
        ),
      );
      await settle(tester);

      Word target() =>
          tester.widget<WordPicture>(find.byType(WordPicture)).word;
      var right = 0, missed = false;
      for (var q = 0; q < 20; q++) {
        if (find.byType(WordPicture).evaluate().isEmpty) break; // round over
        final want = target();
        if (!missed) {
          final wrong = planks().firstWhere((id) => id != want.id);
          await tester.tap(find.byKey(ValueKey('plank-$wrong')));
          missed = true;
        } else {
          await tester.tap(find.byKey(ValueKey('plank-${want.id}')));
          right++;
        }
        await settle(tester);
        await settle(tester);
        await settle(tester);
      }
      await settle(tester);
      await settle(tester);
      // Count from the log: taps during the end-of-round celebration are
      // ignored by the game.
      final rows = await log.all(learnerId: mia.id);
      expect(
        rows.where((a) => a.correct),
        hasLength(bridgeLength),
        reason: 'only the flag ends a good round',
      );
      expect(rows.where((a) => !a.correct), hasLength(1));
      expect(right, greaterThanOrEqualTo(bridgeLength));
      expect(find.textContaining('made it'), findsOneWidget);
    });

    testWidgets('three wrong steps fall in; crossing wins', (tester) async {
      await openGame(tester, 'Bridge Run');
      var right = 0, wrong = 0;
      for (
        var q = 0;
        q < 40 &&
            find.text('Great job!').evaluate().isEmpty &&
            find.textContaining('Splash').evaluate().isEmpty &&
            find.textContaining('made it').evaluate().isEmpty;
        q++
      ) {
        final ids = planks();
        if (ids.isEmpty) break;
        // Step on the first plank each time; the log says if it was right.
        final before = (await log.all(learnerId: mia.id)).length;
        await tester.tap(find.byKey(ValueKey('plank-${ids[0]}')));
        await tester.pump();
        final after = await log.all(learnerId: mia.id);
        if (after.length == before) break; // round already over
        if (after.last.correct) {
          right++;
        } else {
          wrong++;
        }
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 2));
        await settle(tester);
      }
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      // Either we fell (3 wrong) or crossed (10 right).
      expect(
        wrong == bridgeLives || right == bridgeLength,
        isTrue,
        reason: 'right=$right wrong=$wrong',
      );
      if (wrong == bridgeLives) {
        expect(find.textContaining('Splash'), findsOneWidget);
      } else {
        expect(find.textContaining('made it'), findsOneWidget);
      }
      expect(
        session.bestPoints(Activity.bridgeRun),
        right > 0 ? greaterThan(0) : 0,
      );
      expect(session.totalPoints, right > 0 ? greaterThan(0) : 0);
    });
  });

  group('Bubble Pop', () {
    // Not openGame: settling would fast-forward through the animated round.
    Future<void> openBubblePop(WidgetTester tester) async {
      await openHome(tester);
      await tester.tap(find.text('Animals'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bubble Pop'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400)); // page transition
    }

    testWidgets('popping the right bubble scores and is logged', (
      tester,
    ) async {
      await openBubblePop(tester);
      // Let the bubbles float up into view (past the 3 s fast bonus).
      await tester.pump(const Duration(milliseconds: 3500));
      final target = asked();
      await tester.tap(find.byKey(ValueKey(target.id)));
      await tester.pump(const Duration(milliseconds: 100));

      final rows = await log.all(learnerId: mia.id);
      expect(rows.single.activityType, Activity.bubblePop.key);
      expect(rows.single.correct, isTrue);
      expect(find.byKey(const Key('score')), findsOneWidget);
      final score = tester.widget<Text>(find.byKey(const Key('score'))).data;
      expect(score, '10', reason: '+10, slower than 3 s');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a bubble that floats away is a miss, not a mix-up', (
      tester,
    ) async {
      await openBubblePop(tester);
      final target = asked();
      await tester.pump(bubbleRiseStart);
      expect(find.byKey(const Key('it-was')), findsOneWidget);

      final rows = await log.all(learnerId: mia.id);
      expect(rows.single.wordId, target.id);
      expect(rows.single.chosen, timedOut);
      expect(rows.single.correct, isFalse);
      expect(session.stats[target.id]!.missed, 1);
      expect(session.stats[target.id]!.confusions, isEmpty);

      // Español during "it was this one" keeps it up, clock stopped.
      await tester.tap(find.byKey(const Key('spanish-help')));
      await tester.pump();
      // Under the word at the top and under the picture in the middle.
      expect(find.text(target.label('es')), findsNWidgets(2));
      double clock() => tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value!;
      final left = clock();
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('it-was')), findsOneWidget);
      expect(clock(), left, reason: 'clock waits for the Spanish');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('it-was')), findsNothing, reason: 'next');
      expect(asked().id, isNot(target.id));
      await tester.pump(spanishHelpTime);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the round ends after 60 seconds with no repeats', (
      tester,
    ) async {
      await openBubblePop(tester);
      final seen = <String>[];
      var last = '';
      for (var i = 0; i < 70; i++) {
        if (find.text('Great job!').evaluate().isNotEmpty) break;
        final now = asked().id;
        if (now != last) seen.add(now);
        last = now;
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpAndSettle();
      expect(find.text('Great job!'), findsOneWidget);
      expect(seen.toSet(), hasLength(seen.length), reason: '$seen');
      final rows = await log.all(learnerId: mia.id);
      expect(rows.every((a) => !a.correct), isTrue, reason: 'never tapped');
      expect(session.bestPoints(Activity.bubblePop), pointsRoundDone);
    });
  });

  group('Español help', () {
    final help = find.byKey(const Key('spanish-help'));

    testWidgets('menus stay in English; a tap shows Spanish for a moment', (
      tester,
    ) async {
      await openHome(tester);
      expect(find.byKey(const ValueKey('lang-es')), findsNothing);
      expect(find.text('Animales'), findsNothing);

      await tester.tap(help);
      await tester.pump();
      expect(find.text('Animals'), findsOneWidget, reason: 'English stays');
      expect(find.text('Animales'), findsOneWidget);
      expect(find.text('Todo mezclado'), findsOneWidget);
      expect(find.text('¡Hola, Mia! ¿Qué vas a aprender hoy?'), findsOneWidget);

      await tester.pump(spanishHelpTime);
      await tester.pump();
      expect(find.text('Animales'), findsNothing, reason: 'back to English');
      expect(find.text('Animals'), findsOneWidget);

      await tester.tap(find.text('Animals'));
      await tester.pumpAndSettle();
      expect(find.text('Encuéntralo'), findsNothing);
      await tester.tap(help);
      await tester.pump();
      expect(find.text('Find it'), findsOneWidget);
      expect(find.text('Encuéntralo'), findsOneWidget);
      await tester.pump(spanishHelpTime);
    });

    Future<_CountingSpeaker> openQuiz(WidgetTester tester) async {
      final speaker = _CountingSpeaker();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: QuizScreen(
            category: 'animals',
            session: session,
            speaker: speaker,
          ),
        ),
      );
      return speaker;
    }

    testWidgets('Find it: shows and says the word in Spanish, and the '
        'answer counts as helped', (tester) async {
      final speaker = await openQuiz(tester);
      final target = asked();
      expect(speaker.langs, ['en'], reason: 'asked in English');
      expect(find.text(target.label('es')), findsNothing);

      await tester.tap(help);
      await tester.pump();
      expect(find.text(target.label('en')), findsOneWidget);
      expect(find.text(target.label('es')), findsOneWidget);
      expect(speaker.langs, ['en', 'es']);

      await tester.tap(find.byKey(ValueKey(target.id)));
      await tester.pump();
      expect(find.text('+$pointsCorrect'), findsOneWidget, reason: 'no bonus');
      await tester.pump(const Duration(seconds: 1));

      final logged = (await log.all(learnerId: mia.id)).single;
      expect(logged.correct, isTrue);
      expect(logged.helped, isTrue);
      expect(logged.language, 'en');
      expect(session.stats[target.id]!.box, 0, reason: 'not learned yet');

      // The next question starts without help, in English only.
      final next = asked();
      expect(find.text(next.label('es')), findsNothing);
      await tester.tap(find.byKey(ValueKey(next.id)));
      await tester.pump(const Duration(seconds: 1));
      expect((await log.all(learnerId: mia.id)).last.helped, isFalse);
      expect(session.stats[next.id]!.box, 1);
      await tester.pump(spanishHelpTime);
    });

    testWidgets('looking at the Spanish after answering is not help', (
      tester,
    ) async {
      await openQuiz(tester);
      final target = asked();
      await tester.tap(find.byKey(ValueKey(target.id)));
      await tester.pump();
      await tester.tap(help);
      await tester.pump(const Duration(seconds: 1));
      expect((await log.all(learnerId: mia.id)).single.helped, isFalse);
      expect(session.stats[target.id]!.box, 1);
      await tester.pump(spanishHelpTime);
    });

    testWidgets('Bridge Run: help is on the planks only, never the '
        'answer', (tester) async {
      final speaker = _CountingSpeaker();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: BridgeRunScreen(
            category: 'animals',
            session: session,
            speaker: speaker,
          ),
        ),
      );
      await settle(tester);
      final hear = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('hear-'),
      );
      final ids = [
        for (final e in hear.evaluate())
          (e.widget.key as ValueKey<String>).value.substring(5),
      ];
      expect(ids, hasLength(3));

      await tester.tap(hear.first);
      expect(speaker.langs.last, 'en');

      final saidBefore = speaker.said.length;
      await tester.tap(help);
      await settle(tester);
      expect(
        speaker.said,
        hasLength(saidBefore),
        reason: 'the answer is not said out loud',
      );
      expect(find.byKey(const Key('spanish-word')), findsNothing);
      for (final id in ids) {
        expect(find.text(words.byId(id).label('en')), findsOneWidget);
        expect(find.text(words.byId(id).label('es')), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('hear-$id')));
        expect(speaker.said.last, id);
        expect(speaker.langs.last, 'es');
      }
      await tester.pump(spanishHelpTime);
      await settle(tester);
      await tester.tap(hear.first);
      expect(speaker.langs.last, 'en', reason: 'help is over');
    });

    testWidgets('Bubble Pop: bubbles and clock wait while the Spanish is '
        'said', (tester) async {
      await openGame(tester, 'Bubble Pop');
      await tester.pump(const Duration(seconds: 1));
      final target = asked();
      double top() => tester.getTopLeft(find.byKey(ValueKey(target.id))).dy;
      double clock() => tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value!;

      await tester.tap(help);
      await tester.pump();
      final y = top(), left = clock();
      await tester.pump(const Duration(seconds: 2));
      expect(top(), y, reason: 'bubbles wait');
      expect(clock(), left, reason: 'clock waits');
      expect(asked().id, target.id);

      await tester.pump(const Duration(seconds: 1)); // pause ends
      await tester.pump(const Duration(seconds: 1));
      expect(top(), lessThan(y), reason: 'moving again');
      expect(clock(), lessThan(left));
      await tester.pump(spanishHelpTime);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('Flip & Match: says only a card that is face up, and a '
        'wrong pair waits for it', (tester) async {
      final speaker = _CountingSpeaker();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: MemoryMatchScreen(
            category: 'animals',
            session: session,
            speaker: speaker,
          ),
        ),
      );
      final pics = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('pic-'),
      );
      final ids = [
        for (final e in pics.evaluate())
          (e.widget.key! as ValueKey<String>).value.substring(4),
      ];
      Future<void> flip(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pump(const Duration(milliseconds: 400));
      }

      // Nothing is face up yet: Spanish has nothing to say.
      await tester.tap(help);
      await tester.pump();
      expect(speaker.langs, isEmpty);

      // Only a picture is face up: still nothing to say.
      await flip('pic-${ids[2]}');
      await tester.tap(help);
      await tester.pump();
      expect(speaker.langs, isEmpty);
      await flip('pic-${ids[3]}');
      await tester.pump(const Duration(seconds: 2));

      // A wrong pair; help is asked just before it turns back.
      await flip('pic-${ids[0]}');
      await flip('word-${ids[1]}');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(help);
      await tester.pump();
      expect(speaker.said.last, ids[1]);
      expect(speaker.langs.last, 'es');
      expect(find.text(words.byId(ids[1]).label('es')), findsOneWidget);
      expect(
        find.text(words.byId(ids[0]).label('es')),
        findsNothing,
        reason: 'no Spanish on pictures: it would give the match away',
      );

      await tester.pump(const Duration(seconds: 2));
      expect(
        find.text(words.byId(ids[1]).label('en')),
        findsOneWidget,
        reason: 'still open while the Spanish is said',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(words.byId(ids[1]).label('en')), findsNothing);

      // Turned back over: help no longer says it.
      final before = speaker.said.length;
      await tester.tap(help);
      await tester.pump();
      expect(speaker.said, hasLength(before));
      await tester.pump(spanishHelpTime);
    });

    testWidgets('Bridge Run: after a wrong step, Español keeps the question '
        'up; without it the game moves on', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: BridgeRunScreen(
            category: 'animals',
            session: session,
            speaker: Speaker.silent(),
          ),
        ),
      );
      await settle(tester);
      List<String> planks() => [
        for (final e
            in find
                .byWidgetPredicate(
                  (w) =>
                      w.key is ValueKey<String> &&
                      (w.key! as ValueKey<String>).value.startsWith('plank-'),
                )
                .evaluate())
          (e.widget.key! as ValueKey<String>).value.substring(6),
      ];
      Future<String> stepWrong() async {
        final ids = planks();
        final before = (await log.all(learnerId: mia.id)).length;
        // Try planks until one is logged as wrong... the first tap decides.
        await tester.tap(find.byKey(ValueKey('plank-${ids.first}')));
        await tester.pump(const Duration(milliseconds: 300));
        final a = (await log.all(learnerId: mia.id)).skip(before).single;
        return a.correct ? '' : a.wordId;
      }

      // Find a question where the first plank is wrong.
      var missed = '';
      for (var i = 0; i < 8 && missed.isEmpty; i++) {
        missed = await stepWrong();
        if (missed.isEmpty) await tester.pump(const Duration(seconds: 2));
      }
      expect(missed, isNotEmpty);
      final right = words.byId(missed);

      await tester.tap(help);
      await tester.pump();
      expect(find.text(right.label('es')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 3400));
      expect(
        find.text(right.label('en')),
        findsOneWidget,
        reason: 'still up: Español was asked',
      );
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(planks(), isNot(contains(missed)), reason: 'moved on');
      expect((await log.all(learnerId: mia.id)).last.helped, isFalse);
      await tester.pump(spanishHelpTime);
      await settle(tester);
    });

    testWidgets('Find it: after a miss, Español keeps the question up', (
      tester,
    ) async {
      final speaker = await openQuiz(tester);
      final target = asked();
      final wrong = tester
          .widgetList<BigTile>(find.byType(BigTile))
          .map((b) => (b.key! as ValueKey<String>).value)
          .firstWhere((id) => id != target.id);
      await tester.tap(find.byKey(ValueKey(wrong)));
      await tester.pump();
      expect(speaker.langs, ['en', 'en'], reason: 'the word is said again');

      await tester.pump(const Duration(milliseconds: 2500));
      await tester.tap(help);
      await tester.pump();
      expect(speaker.langs.last, 'es');
      expect(find.text(target.label('es')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(asked().id, target.id, reason: 'still up for the Spanish');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(asked().id, isNot(target.id), reason: 'next question');
      expect((await log.all(learnerId: mia.id)).single.helped, isFalse);
      await tester.pump(spanishHelpTime);
    });

    testWidgets('every game has the button', (tester) async {
      for (final game in [
        'Cards',
        'Find it',
        'Bubble Pop',
        'Flip & Match',
        'Bridge Run',
      ]) {
        await openGame(tester, game);
        expect(help, findsOneWidget, reason: game);
        await tester.tap(help);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: game);
        await tester.pump(spanishHelpTime);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      }
    });
  });

  group('VocabGame (for plugging into a bigger app)', () {
    Future<void> openGame(
      WidgetTester tester, {
      String player = defaultPlayer,
      String? name,
      VoidCallback? onExit,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      // The test bundle caches files from an earlier test, and that cached
      // load never finishes here. Not an issue in the real app.
      rootBundle.clear();
      await tester.pumpWidget(
        VocabGame(
          playerId: player,
          playerName: name,
          onExit: onExit,
          speaker: Speaker.silent(),
          databaseFactory: databaseFactoryFfiNoIsolate,
          databasePath: inMemoryDatabasePath,
        ),
      );
      // Setup (database, words) is real async work: let it run until the
      // home screen shows (up to 10 s).
      for (var i = 0; i < 200; i++) {
        if (find.byType(HomeScreen).evaluate().isNotEmpty) break;
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(find.byType(HomeScreen), findsOneWidget);
    }

    testWidgets('sets itself up and opens straight to the groups', (
      tester,
    ) async {
      await openGame(tester);
      expect(find.text('What will you learn today?'), findsOneWidget);
      expect(find.text('Animals'), findsOneWidget);
      expect(find.text("Who's playing?"), findsNothing);
      expect(find.byTooltip('Exit'), findsNothing);
    });

    testWidgets('greets the player and can exit back to the host', (
      tester,
    ) async {
      var exited = false;
      await openGame(
        tester,
        player: '123',
        name: 'Mia',
        onExit: () => exited = true,
      );
      expect(find.textContaining('Hi Mia!'), findsOneWidget);
      await tester.tap(find.byTooltip('Exit'));
      expect(exited, isTrue);
    });
  });

  test('a name in the link picks the player', () {
    String from(String url) => playerFromLink(Uri.parse(url));
    expect(from('http://localhost:8081/'), defaultPlayer);
    expect(from('http://localhost:8081/?kid=Mia'), 'mia');
    expect(from('http://localhost:8081/?kid=sam_2'), 'sam_2');
    expect(from('http://localhost:8081/?kid='), defaultPlayer);
    expect(from('http://localhost:8081/?kid=<b>x</b>'), defaultPlayer);
  });

  testWidgets('teacher screen needs the passcode', (tester) async {
    await openHome(tester);
    await tester.tap(find.byTooltip('Teacher'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '0000');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Words to work on'), findsNothing);

    await tester.tap(find.byTooltip('Teacher'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), teacherPasscode);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Words to work on'), findsOneWidget);
  });

  group('kid picker', () {
    Future<void> openPicker(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: KidPickerScreen(
            words: words,
            log: log,
            learners: learners,
            speaker: Speaker.silent(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('tapping a kid opens their home screen', (tester) async {
      await openPicker(tester);
      expect(find.text("Who's playing?"), findsOneWidget);
      await tester.tap(find.text('Mia'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Hi Mia!'), findsOneWidget);
    });

    testWidgets('adding a kid needs the teacher code', (tester) async {
      await openPicker(tester);

      await tester.tap(find.text('Add a kid'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0000');
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Name'), findsNothing, reason: 'wrong code');

      await tester.tap(find.text('Add a kid'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), teacherPasscode);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Leo');
      await tester.tap(find.byKey(const ValueKey('avatar-dog')));
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Leo'), findsOneWidget);
      final kids = await learners.all();
      expect(kids.map((k) => k.name), ['Mia', 'Leo']);
      expect(kids.last.avatar, 'dog');
    });
  });
}

/// Records which words were spoken.
class _CountingSpeaker extends Speaker {
  final said = <String>[];
  final langs = <String>[];

  _CountingSpeaker() : super.silent();

  @override
  Future<void> say(Word word, String lang) async {
    said.add(word.id);
    langs.add(lang);
  }
}
