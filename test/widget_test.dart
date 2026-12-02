import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kyomi/core/db/app_database.dart';
import 'package:kyomi/features/dictionary/deinflector.dart';
import 'package:kyomi/features/dictionary/pitch_accent_widget.dart';
import 'package:kyomi/features/dictionary/yomitan_importer.dart';
import 'package:kyomi/features/dictionary/yomitan_lookup_service.dart';
import 'package:kyomi/features/library/episode_matcher.dart';
import 'package:kyomi/features/library/library_repository.dart';
import 'package:kyomi/features/library/series_metadata_service.dart';
import 'package:kyomi/features/subtitles/subtitle_models.dart';
import 'package:kyomi/features/subtitles/subtitle_parser.dart';
import 'package:kyomi/features/subtitles/subtitle_retimer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('JapaneseDeinflector', () {
    test('deinflects multi-step causative-passive-negative-past Ichidan verb', () {
      final candidates = JapaneseDeinflector.deinflect('食べさせられなかった');
      final match = candidates.where((c) => c.term == '食べる').toList();
      expect(match, isNotEmpty);
      expect(
        JapaneseDeinflector.matchesDictionaryPos(match.first.conditions, 'v1 vt'),
        isTrue,
      );
      expect(
        JapaneseDeinflector.matchesDictionaryPos(match.first.conditions, 'adj-i'),
        isFalse,
      );
    });

    test('deinflects Godan colloquial contractions and past forms', () {
      final readPast = JapaneseDeinflector.deinflect('読んじゃった');
      expect(readPast.any((c) => c.term == '読む'), isTrue);

      final goPolite = JapaneseDeinflector.deinflect('行きませんでした');
      expect(goPolite.any((c) => c.term == '行く'), isTrue);

      final adjPast = JapaneseDeinflector.deinflect('おもしろくなかった');
      expect(adjPast.any((c) => c.term == 'おもしろい'), isTrue);
    });
  });

  group('SubtitleParser & Broadcast Furigana Ruby', () {
    test('converts inline broadcast furigana into ruby tokens with clean surface text', () {
      final parsed = SubtitleParser.parseJapaneseCue(
        '（フリーレン）魔法（まほう）を集（あつ）める旅（たび）だ［風の音］',
        filterSoundEffects: true,
      );
      expect(parsed.cleanText, '魔法を集める旅だ');
      expect(parsed.tokens.first.baseText, '魔法');
      expect(parsed.tokens.first.reading, 'まほう');
      expect(parsed.tokens.first.cleanStart, 0);
      expect(parsed.tokens.first.cleanEnd, 2);
    });

    test('parses ASS dialogue and flags positioned signs as isSignOrSong', () {
      const sampleAss = '''
[Script Info]
Title: Test

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:02.00,0:00:05.50,Default,,0,0,0,,{\\i1}人間の寿命は短い{\\i0}
Dialogue: 0,0:00:03.00,0:00:06.00,Signs,,0,0,0,,{\\pos(640,120)}中央諸国
''';
      final cues = SubtitleParser.parse(sampleAss, fileName: 'ep01.ass');
      expect(cues.length, 2);
      expect(cues[0].plainText, '人間の寿命は短い');
      expect(cues[0].isSignOrSong, isFalse);
      expect(cues[1].plainText, '中央諸国');
      expect(cues[1].isSignOrSong, isTrue);
    });

    test('parses WebVTT headers, 1-2 digit ms, single-newline SRT, and UTF-16 LE BOM', () {
      const trickyVtt = '''WEBVTT
Kind: captions
Language: ja
00:01.5 --> 00:04.25 align:middle line:84%
（心の声）
やっと会えたね''';
      final vttCues = SubtitleParser.parse(trickyVtt, fileName: 'ep01.ja.vtt');
      expect(vttCues.length, 1);
      expect(vttCues.first.startMs, 1500);
      expect(vttCues.first.endMs, 4250);
      // Standalone parenthesized line must NOT be blanked out by speaker-tag filter!
      final jpParsed = SubtitleParser.parseJapaneseCue(
        vttCues.first.rawText,
        filterSoundEffects: true,
      );
      expect(jpParsed.isSoundEffectOnly, isFalse);
      expect(jpParsed.cleanText, contains('やっと会えたね'));

      const compactSrt = '''1
00:00:01,000 --> 00:00:02,500
最初のセリフ
2
00:00:03,10 --> 00:00:05,000
次のセリフ''';
      final srtCues = SubtitleParser.parse(compactSrt, fileName: 'compact.srt');
      expect(srtCues.length, 2);
      expect(srtCues[1].startMs, 3100);
      expect(srtCues[1].plainText, '次のセリフ');

      // UTF-16 LE BOM check
      const utf16Sample = '1\r\n00:00:02,000 --> 00:00:04,000\r\n日本語字幕テスト\r\n';
      final leBytes = BytesBuilder()..add([0xFF, 0xFE]);
      for (final unit in utf16Sample.codeUnits) {
        leBytes.add([unit & 0xFF, (unit >> 8) & 0xFF]);
      }
      final decoded = SubtitleParser.decodeSubtitleBytes(leBytes.toBytes());
      final leCues = SubtitleParser.parse(decoded, fileName: 'utf16.srt');
      expect(leCues.length, 1);
      expect(leCues.first.plainText, '日本語字幕テスト');
    });
  });

  group('SubtitleRetimer (alass-style Piecewise Alignment)', () {
    test('fixes both initial offset AND mid-episode TV commercial break jump', () {
      // Realistic irregular anime dialogue cadence (varied gaps & line lengths)
      final gaps = [1400, 3100, 900, 4700, 2050, 6200, 1150, 3850, 2600, 5100];
      final durs = [1800, 2900, 1100, 3400, 1550, 2400, 1950, 3200, 1300, 2750];

      final reference = <SubtitleCue>[];
      int cursor = 10000;
      for (int i = 0; i < 20; i++) {
        final dur = durs[i % durs.length];
        reference.add(
          SubtitleCue(
            index: i,
            startMs: cursor,
            endMs: cursor + dur,
            rawText: 'Act1 $i',
            plainText: 'Act1 $i',
          ),
        );
        cursor += dur + gaps[i % gaps.length];
      }

      // Eyecatch break before Act 2
      cursor += 14000;
      for (int i = 0; i < 20; i++) {
        final dur = durs[(i + 3) % durs.length];
        reference.add(
          SubtitleCue(
            index: 20 + i,
            startMs: cursor,
            endMs: cursor + dur,
            rawText: 'Act2 $i',
            plainText: 'Act2 $i',
          ),
        );
        cursor += dur + gaps[(i + 5) % gaps.length];
      }

      // Out-of-sync Japanese TV rip:
      // Act 1 starts 2.5s early (needs +2500ms)
      // Then a 15.0s TV commercial break was inserted before Act 2 (needs -12500ms!)
      final outOfSyncJp = <SubtitleCue>[
        for (int i = 0; i < 20; i++)
          SubtitleCue(
            index: i,
            startMs: reference[i].startMs - 2500,
            endMs: reference[i].endMs - 2500,
            rawText: 'セリフ$i',
            plainText: 'セリフ$i',
          ),
        for (int i = 20; i < 40; i++)
          SubtitleCue(
            index: i,
            startMs: reference[i].startMs + 12500,
            endMs: reference[i].endMs + 12500,
            rawText: '後半$i',
            plainText: '後半$i',
          ),
      ];

      final summary = SubtitleRetimer.alignToReference(
        targetCues: outOfSyncJp,
        referenceCues: reference,
      );

      expect(summary.segmentsCount, 2);
      // Verify Act 1 cue #5 snapped within 50ms of reference
      expect(
        (summary.retimedCues[5].startMs - reference[5].startMs).abs(),
        lessThanOrEqualTo(50),
      );
      // Verify Act 2 cue #25 snapped within 50ms of reference despite 15s commercial break!
      expect(
        (summary.retimedCues[25].startMs - reference[25].startMs).abs(),
        lessThanOrEqualTo(50),
      );
      expect(summary.matchConfidence, greaterThan(0.85));
    });
  });

  group('EpisodeMatcher Smart Batch Pairing', () {
    test('pairs messy fansub MKV filenames with differently named Japanese SRTs', () {
      const video = '[SubsPlease] Sousou no Frieren - 08 (1080p) [A1B2C3D4].mkv';
      const subs = [
        '/media/Frieren/Sousou_no_Frieren_S01E07.ja.srt',
        '/media/Frieren/葬送のフリーレン 第08話.srt',
        '/media/Frieren/Frieren_08.en.srt',
      ];
      expect(EpisodeMatcher.extractEpisodeNumber(video), 8.0);
      final paired = EpisodeMatcher.matchSubtitlesForVideo(video, subs);
      expect(paired.primarySubtitle, '/media/Frieren/葬送のフリーレン 第08話.srt');
      expect(paired.secondarySubtitle, '/media/Frieren/Frieren_08.en.srt');
    });
  });

  group('YomitanImporter & YomitanLookupService End-to-End', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kyomi_test_');
      AppDatabase.setTestDatabasePath(p.join(tempDir.path, 'test.sqlite'));
    });

    tearDown(() async {
      await AppDatabase.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('imports Yomitan ZIP (terms, structured-content, freq, pitch, kanji) and looks up inflected anime dialogue', () async {
      final archive = Archive();

      void addJson(String name, Object data) {
        final bytes = utf8.encode(jsonEncode(data));
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      addJson('index.json', {
        'title': 'Mini Jitendex Test',
        'revision': '2026.12',
        'format': 3,
      });

      addJson('term_bank_1.json', [
        [
          '興味',
          'きょうみ',
          'n',
          '',
          500,
          [
            {
              'type': 'structured-content',
              'content': {
                'tag': 'ul',
                'content': [
                  {'tag': 'li', 'content': 'interest (in something); curiosity'}
                ],
              },
            }
          ],
          1001,
          'ichi1',
        ],
        [
          '食べる',
          'たべる',
          'v1 vt',
          'v1',
          800,
          ['to eat'],
          1002,
          'ichi1',
        ],
      ]);

      addJson('term_meta_bank_1.json', [
        [
          '興味',
          'freq',
          {
            'reading': 'きょうみ',
            'frequency': {'value': 1250, 'displayValue': '1,250㋕'}
          }
        ],
        [
          '興味',
          'pitch',
          {
            'reading': 'きょうみ',
            'pitches': [
              {'position': 1}
            ]
          }
        ],
      ]);

      addJson('kanji_bank_1.json', [
        [
          '興',
          'コウ キョウ',
          'おこ.る おこ.す',
          'jouyou',
          ['entertain', 'interest', 'pleasure'],
          {'stroke_count': '16', 'jlpt': '1'}
        ],
      ]);

      final zipBytes = ZipEncoder().encode(archive)!;
      final zipFile = File(p.join(tempDir.path, 'mini_jitendex.zip'));
      await zipFile.writeAsBytes(zipBytes);

      final dict = await YomitanImporter.importZipFile(zipFile);
      expect(dict.title, 'Mini Jitendex Test');
      expect(dict.termCount, 2);
      expect(dict.metaCount, 2);
      expect(dict.kanjiCount, 1);

      // Lookup noun '興味' at index 3 of 'アニメに興味がある'
      final nounMatches =
          await YomitanLookupService.lookupAtPosition('アニメに興味がある', 4);
      expect(nounMatches, isNotEmpty);
      expect(nounMatches.first.expression, '興味');
      expect(nounMatches.first.matchedLength, 2);
      expect(nounMatches.first.frequencies.first.displayValue, '1,250㋕');
      expect(nounMatches.first.pitches.first.downstepPosition, 1);
      expect(nounMatches.first.plainSummary, contains('interest'));

      // Lookup conjugated verb '食べちゃった' at index 0
      final verbMatches =
          await YomitanLookupService.lookupAtPosition('食べちゃったよ', 0);
      expect(verbMatches, isNotEmpty);
      expect(verbMatches.first.expression, '食べる');
      expect(verbMatches.first.matchedLength, 6); // '食べちゃった'

      // Lookup Kanji '興'
      final kanji = await YomitanLookupService.lookupKanji('興');
      expect(kanji, isNotNull);
      expect(kanji!.meanings, contains('interest'));
      expect(kanji.stats['stroke_count'], '16');

      // verify PitchAccentBadge mora splitter handles 'きょうみ' as 3 morae: きょ, う, み
      expect(PitchAccentBadge.splitMorae('きょうみ'), ['きょ', 'う', 'み']);
    });

    test('purges .kyomi_meta posters, banners, and SQLite rows when series or episodes are deleted', () async {
      final mediaRoot = Directory(p.join(tempDir.path, 'Media'));
      LibraryRepository.setTestRootPath(mediaRoot.path);
      addTearDown(() => LibraryRepository.setTestRootPath(null));

      final seriesDir = await LibraryRepository.ensureSeriesFolder('Sousou no Frieren');
      final videoFile = File(p.join(seriesDir.path, 'Frieren - 01.mkv'));
      final subFile = File(p.join(seriesDir.path, 'Frieren - 01.ja.srt'));
      await videoFile.writeAsBytes(List<int>.filled(1024, 0x42));
      await subFile.writeAsString('1\n00:00:01,000 --> 00:00:03,000\n旅の終わり\n');

      // Write cached .kyomi_meta (meta.json + poster.jpg + banner.jpg)
      final metaDir = SeriesMetadataService.metaDirForSeries(seriesDir.path);
      await metaDir.create(recursive: true);
      await File(p.join(metaDir.path, 'poster.jpg')).writeAsBytes([1, 2, 3, 4]);
      await File(p.join(metaDir.path, 'banner.jpg')).writeAsBytes([5, 6, 7, 8]);
      const meta = SeriesMetadata(
        anilistId: 154587,
        titleRomaji: 'Sousou no Frieren',
        titleNative: '葬送のフリーレン',
        episodes: {
          1: EpisodeMetaEntry(
            episodeNumber: 1,
            titleEn: "The Journey's End",
            titleJa: '冒険の終わり',
          ),
        },
      );
      await File(p.join(metaDir.path, 'meta.json'))
          .writeAsString(jsonEncode(meta.toJson()));

      await LibraryRepository.saveWatchProgress(
        videoPath: videoFile.path,
        positionMs: 60000,
        durationMs: 1440000,
      );

      final snap = await LibraryRepository.scanLibrary();
      expect(snap.seriesList.length, 1);
      final folder = snap.seriesList.first;
      expect(folder.metadata?.titleNative, '葬送のフリーレン');
      expect(folder.posterPath, isNotNull);
      expect(folder.bannerPath, isNotNull);
      expect(folder.episodes.first.episodeTitleEn, "The Journey's End");
      expect(folder.episodes.first.episodeTitleJa, '冒険の終わり');

      // Delete the series -> must wipe folder, .kyomi_meta, poster.jpg, banner.jpg, AND watch_progress
      await LibraryRepository.deleteSeries(folder);
      expect(await seriesDir.exists(), isFalse);
      expect(await metaDir.exists(), isFalse);

      final db = await AppDatabase.instance();
      final remainingRows = await db.query('watch_progress');
      expect(remainingRows, isEmpty);

      // Simulate user deleting .mkv/.srt externally via Files app while leaving .kyomi_meta behind
      final orphanSeries = await LibraryRepository.ensureSeriesFolder('Orphan Show');
      final orphanMetaDir = SeriesMetadataService.metaDirForSeries(orphanSeries.path);
      await orphanMetaDir.create(recursive: true);
      await File(p.join(orphanMetaDir.path, 'poster.jpg')).writeAsBytes([9, 9, 9]);

      final afterOrphanScan = await LibraryRepository.scanLibrary();
      expect(afterOrphanScan.seriesList, isEmpty);
      expect(await orphanMetaDir.exists(), isFalse);
      expect(await orphanSeries.exists(), isFalse);
    });
  });
}
