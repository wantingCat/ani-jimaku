import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kyomi/core/db/app_database.dart';
import 'package:kyomi/features/dictionary/deinflector.dart';
import 'package:kyomi/features/dictionary/pitch_accent_widget.dart';
import 'package:kyomi/features/dictionary/yomitan_importer.dart';
import 'package:kyomi/features/dictionary/yomitan_lookup_service.dart';
import 'package:kyomi/features/library/anilist_sync_service.dart';
import 'package:kyomi/features/library/episode_matcher.dart';
import 'package:kyomi/features/library/library_repository.dart';
import 'package:kyomi/features/library/series_metadata_service.dart';
import 'package:kyomi/features/subtitles/mkv_subtitle_extractor.dart';
import 'package:kyomi/features/subtitles/subtitle_models.dart';
import 'package:kyomi/features/subtitles/subtitle_parser.dart';
import 'package:kyomi/features/subtitles/subtitle_retimer.dart';
import 'package:kyomi/features/transfer/wifi_transfer_server.dart';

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

      expect(summary.applied, isTrue);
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

    test('Shimoneta regression: syncs -11.3s Crunchyroll SRT, keeps 0ms synced subs untouched, and rejects sparse S&S tracks', () {
      final gaps = [1250, 2900, 850, 4100, 1900, 5300, 1400, 3600, 2200, 4800];
      final durs = [1700, 2600, 1200, 3100, 1650, 2300, 2000, 2950, 1400, 2500];

      final dialogEng = <SubtitleCue>[];
      int cursor = 24000;
      for (int i = 0; i < 60; i++) {
        final dur = durs[i % durs.length];
        dialogEng.add(
          SubtitleCue(
            index: i,
            startMs: cursor,
            endMs: cursor + dur,
            rawText: 'Line $i',
            plainText: 'Line $i',
          ),
        );
        cursor += dur + gaps[i % gaps.length];
      }

      // 1. Crunchyroll .srt shifted +11.3s late (needs -11300ms) + early Crunchyroll bumper at 2.0s
      final shiftedJp = <SubtitleCue>[
        const SubtitleCue(
          index: 0,
          startMs: 2000,
          endMs: 5000,
          rawText: 'Presented by Crunchyroll',
          plainText: 'Presented by Crunchyroll',
        ),
        for (int i = 0; i < dialogEng.length; i++)
          SubtitleCue(
            index: i + 1,
            startMs: dialogEng[i].startMs + 11300,
            endMs: dialogEng[i].endMs + 11300,
            rawText: 'セリフ$i',
            plainText: 'セリフ$i',
          ),
      ];

      final syncedSummary = SubtitleRetimer.alignToReference(
        targetCues: shiftedJp,
        referenceCues: dialogEng,
      );
      expect(syncedSummary.applied, isTrue);
      expect(syncedSummary.alreadyInSync, isFalse);
      expect(syncedSummary.segmentsCount, 1);
      expect((syncedSummary.segmentOffsetsMs.first - (-11300)).abs(), lessThanOrEqualTo(50));
      expect(
        (syncedSummary.retimedCues[10].startMs - dialogEng[9].startMs).abs(),
        lessThanOrEqualTo(50),
      );

      // 2. Pre-synced .ja.cc.srt from Kyomi Desktop (~0ms shift, slight +/-40ms natural timing jitter)
      final preSyncedJp = <SubtitleCue>[
        for (int i = 0; i < dialogEng.length; i++)
          SubtitleCue(
            index: i,
            startMs: dialogEng[i].startMs + ((i.isEven) ? 35 : -35),
            endMs: dialogEng[i].endMs + ((i.isEven) ? 35 : -35),
            rawText: '同期済み$i',
            plainText: '同期済み$i',
          ),
      ];
      final zeroSummary = SubtitleRetimer.alignToReference(
        targetCues: preSyncedJp,
        referenceCues: dialogEng,
      );
      expect(zeroSummary.applied, isFalse);
      expect(zeroSummary.alreadyInSync, isTrue);
      expect(zeroSummary.retimedCues.first.startMs, preSyncedJp.first.startMs);

      // 3. Sparse S&S sign-cluster track (769 clustered <40ms ASS animation frames around 6 sign moments)
      final sparseSigns = <SubtitleCue>[];
      final signMoments = [32000, 95000, 180000, 240000, 310000, 390000];
      int sIdx = 0;
      for (int m = 0; m < 769; m++) {
        final base = signMoments[m % signMoments.length] + ((m ~/ signMoments.length) % 8) * 15;
        sparseSigns.add(
          SubtitleCue(
            index: sIdx++,
            startMs: base,
            endMs: base + 42,
            rawText: 'Sign Frame $m',
            plainText: 'Sign Frame $m',
            isSignOrSong: false, // Even if unflagged ASS style, <40ms dedup + sparse gate catches it!
          ),
        );
      }
      sparseSigns.sort((a, b) => a.startMs.compareTo(b.startMs));

      final rejectedSummary = SubtitleRetimer.alignToReference(
        targetCues: shiftedJp,
        referenceCues: sparseSigns,
      );
      expect(rejectedSummary.applied, isFalse);
      expect(rejectedSummary.alreadyInSync, isFalse);
      // Original cues must remain 100% untouched (zero 4-6 minute monotonic ratchet warping!)
      for (int i = 0; i < shiftedJp.length; i++) {
        expect(rejectedSummary.retimedCues[i].startMs, shiftedJp[i].startMs);
      }
    });
  });

  group('MKV FlagForced (0x55AA) & S&S Reference Track Selection', () {
    test('picks Track #2 "Dialog - ENG" (1187 cues) over Track #1 "S&S" (isForced: true, 769 clustered frames)', () async {
      final sAndSCues = <SubtitleCue>[
        for (int i = 0; i < 769; i++)
          SubtitleCue(
            index: i,
            startMs: 40000 + (i ~/ 30) * 15000 + (i % 30) * 12,
            endMs: 40042 + (i ~/ 30) * 15000 + (i % 30) * 12,
            rawText: 'Flyer Sign $i',
            plainText: 'Flyer Sign $i',
          ),
      ];
      final dialogCues = <SubtitleCue>[
        for (int i = 0; i < 1187; i++)
          SubtitleCue(
            index: i,
            startMs: 15000 + i * 1150,
            endMs: 16000 + i * 1150,
            rawText: 'Spoken line $i',
            plainText: 'Spoken line $i',
          ),
      ];

      final extracted = ExtractedMkvSubtitles(
        tracks: const [
          EmbeddedSubtitleTrackInfo(
            trackNumber: 1,
            codecId: 'S_TEXT/ASS',
            language: 'eng',
            name: 'S&S',
            isForced: true,
            isDefault: true,
          ),
          EmbeddedSubtitleTrackInfo(
            trackNumber: 2,
            codecId: 'S_TEXT/ASS',
            language: 'eng',
            name: 'Dialog - ENG',
            isForced: false,
            isDefault: false,
          ),
        ],
        cuesByTrack: {
          1: sAndSCues,
          2: dialogCues,
        },
      );

      expect(extracted.tracks[0].isSignsOnly, isTrue);
      expect(extracted.tracks[1].isSignsOnly, isFalse);

      final chosen = MkvSubtitleExtractor.selectBestReferenceTrack(extracted);
      expect(chosen, isNotNull);
      expect(chosen!.trackNumber, 2);
      expect(chosen.name, 'Dialog - ENG');

      // Also verify raw binary EBML parsing of FlagForced (0x55AA), FlagDefault (0x88), and <20s bumper!
      List<int> ebmlId(int id) {
        if (id <= 0xFF) return [id];
        if (id <= 0xFFFF) return [(id >> 8) & 0xFF, id & 0xFF];
        if (id <= 0xFFFFFF) {
          return [(id >> 16) & 0xFF, (id >> 8) & 0xFF, id & 0xFF];
        }
        return [
          (id >> 24) & 0xFF,
          (id >> 16) & 0xFF,
          (id >> 8) & 0xFF,
          id & 0xFF,
        ];
      }

      List<int> ebmlSize(int len) {
        if (len < 127) return [0x80 | len];
        return [0x40 | ((len >> 8) & 0x3F), len & 0xFF];
      }

      List<int> elem(int id, List<int> payload) => [
            ...ebmlId(id),
            ...ebmlSize(payload.length),
            ...payload,
          ];

      List<int> strElem(int id, String s) => elem(id, utf8.encode(s));

      final track1Entry = elem(0xAE, [
        ...elem(0xD7, [1]), // TrackNumber = 1
        ...elem(0x83, [0x11]), // TrackType = Subtitle
        ...elem(0x88, [1]), // FlagDefault = 1
        ...elem(0x55AA, [1]), // FlagForced = 1
        ...strElem(0x86, 'S_TEXT/UTF8'),
        ...strElem(0x22B59C, 'eng'),
        ...strElem(0x536E, 'S&S'),
      ]);

      final track2Entry = elem(0xAE, [
        ...elem(0xD7, [2]), // TrackNumber = 2
        ...elem(0x83, [0x11]), // TrackType = Subtitle
        ...elem(0x88, [0]), // FlagDefault = 0
        ...elem(0x55AA, [0]), // FlagForced = 0
        ...strElem(0x86, 'S_TEXT/UTF8'),
        ...strElem(0x22B59C, 'eng'),
        ...strElem(0x536E, 'Dialog - ENG'),
      ]);

      List<int> simpleBlock(int trackNum, int relMs, String text) {
        final strBytes = utf8.encode(text);
        return elem(0xA3, [
          0x80 | trackNum,
          (relMs >> 8) & 0xFF,
          relMs & 0xFF,
          0x00,
          ...strBytes,
        ]);
      }

      final cluster = elem(0x1F43B675, [
        ...elem(0xE7, [0x00]), // Cluster Timestamp = 0ms
        ...simpleBlock(2, 2500, 'Funimation Presents'), // <20s distributor bumper -> isSignOrSong: true
        ...simpleBlock(2, 25000, 'Real spoken dialogue line'),
      ]);

      final segment = elem(0x18538067, [
        ...elem(0x1549A966, elem(0x2AD7B1, [0x0F, 0x42, 0x40])), // 1,000,000ns
        ...elem(0x1654AE6B, [...track1Entry, ...track2Entry]),
        ...cluster,
      ]);

      final mkvBytes = [
        ...elem(0x1A45DFA3, strElem(0x4282, 'matroska')),
        ...segment,
      ];

      final tmpDir = await Directory.systemTemp.createTemp('kyomi_mkv_test_');
      try {
        final mkvFile = File(p.join(tmpDir.path, 'shimoneta_sample.mkv'));
        await mkvFile.writeAsBytes(mkvBytes);

        final parsedMkv = await MkvSubtitleExtractor.extractFromFile(mkvFile.path);
        expect(parsedMkv.tracks.length, 2);
        expect(parsedMkv.tracks[0].isForced, isTrue);
        expect(parsedMkv.tracks[0].isDefault, isTrue);
        expect(parsedMkv.tracks[0].isSignsOnly, isTrue);

        expect(parsedMkv.tracks[1].isForced, isFalse);
        expect(parsedMkv.tracks[1].isDefault, isFalse);
        expect(parsedMkv.tracks[1].isSignsOnly, isFalse);

        final t2Cues = parsedMkv.cuesByTrack[2]!;
        expect(t2Cues.length, 2);
        expect(t2Cues[0].plainText, 'Funimation Presents');
        expect(t2Cues[0].isSignOrSong, isTrue); // Early <20s bumper flagged!
        expect(t2Cues[1].plainText, 'Real spoken dialogue line');
        expect(t2Cues[1].isSignOrSong, isFalse);
      } finally {
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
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

      // Verify `.ja.cc.srt` (from Kyomi Desktop) and `.ja.retimed.srt` extract clean episode numbers
      expect(EpisodeMatcher.extractEpisodeNumber('Shimoneta - 04.ja.cc.srt'), 4.0);
      expect(EpisodeMatcher.extractEpisodeNumber('Shimoneta - 04.ja.retimed.srt'), 4.0);
      final ccPaired = EpisodeMatcher.matchSubtitlesForVideo(
        '/media/Shimoneta/[BD] Shimoneta - 04 (1080p).mkv',
        ['/media/Shimoneta/Shimoneta_S01E04.ja.cc.srt'],
      );
      expect(ccPaired.primarySubtitle, '/media/Shimoneta/Shimoneta_S01E04.ja.cc.srt');
    });
  });

  group('YomitanImporter & YomitanLookupService End-to-End', () {
    late Directory tempDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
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

    test('Protocol v2 Desktop-Mobile Sync: /api/status, /api/series, clean subtitle upload, progress & word sync', () async {
      SharedPreferences.setMockInitialValues({});
      final mediaRoot = Directory(p.join(tempDir.path, 'MediaSync'));
      LibraryRepository.setTestRootPath(mediaRoot.path);
      addTearDown(() => LibraryRepository.setTestRootPath(null));

      final server = WifiTransferServer();
      final handler = server.buildHandler();

      // 1. POST /api/series with exact AniList metadata + base64 artwork
      final seriesReq = shelf.Request(
        'POST',
        Uri.parse('http://localhost/api/series'),
        body: jsonEncode({
          'name': 'Sousou no Frieren',
          'anilistId': 154587,
          'metadata': {
            'anilistId': 154587,
            'titleRomaji': 'Sousou no Frieren',
            'titleEnglish': "Frieren: Beyond Journey's End",
            'titleNative': '葬送のフリーレン',
            'totalEpisodes': 28,
          },
          'posterBase64': base64Encode([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]),
          'bannerBase64': base64Encode([0xFF, 0xD8, 0xFF, 0xE0, 4, 5, 6]),
        }),
      );
      final seriesRes = await handler(seriesReq);
      expect(seriesRes.statusCode, 200);

      final seriesDir = Directory(p.join(mediaRoot.path, 'Sousou no Frieren'));
      expect(
        await File(p.join(seriesDir.path, '.kyomi_meta', 'meta.json')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(seriesDir.path, '.kyomi_meta', 'poster.jpg')).exists(),
        isTrue,
      );

      // Seed an episode + a stale .ja.retimed.srt + pinned external_sub_path & non-zero offset
      final videoFile = File(p.join(seriesDir.path, 'Frieren - 01.mkv'));
      final staleRetimed = File(p.join(seriesDir.path, 'Frieren - 01.ja.retimed.srt'));
      await videoFile.writeAsBytes(List<int>.filled(2048, 0x11));
      await staleRetimed.writeAsString('1\n00:04:00,000 --> 00:04:02,000\nBAD RETIME\n');

      await LibraryRepository.saveWatchProgress(
        videoPath: videoFile.path,
        positionMs: 120000,
        durationMs: 1440000,
        subtitleOffsetMs: 1500,
        externalSubPath: staleRetimed.path,
        updatedAtMs: 1000,
        triggerAniListScrobble: false,
      );

      // 2. POST /api/upload with clean Desktop `.ja.cc.srt` -> must delete stale `.ja.retimed.srt` and reset offset/override!
      const freshSubContent = '1\n00:00:02,000 --> 00:00:04,500\n新しい同期字幕\n';
      final freshSubBytes = utf8.encode(freshSubContent);
      final uploadReq = shelf.Request(
        'POST',
        Uri.parse(
          'http://localhost/api/upload?series=${Uri.encodeComponent("Sousou no Frieren")}&filename=${Uri.encodeComponent("Frieren - 01.ja.cc.srt")}',
        ),
        body: freshSubBytes,
        headers: {'content-length': '${freshSubBytes.length}'},
      );
      final uploadRes = await handler(uploadReq);
      expect(uploadRes.statusCode, 200);
      expect(await staleRetimed.exists(), isFalse);

      // 3. GET /api/status -> verify Protocol v2 fields, sizes, and active `.ja.cc.srt`
      final statusRes = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/api/status')),
      );
      expect(statusRes.statusCode, 200);
      final statusJson =
          jsonDecode(await statusRes.readAsString()) as Map<String, dynamic>;
      expect(statusJson['protocolVersion'], 2);
      expect(statusJson['platform'], isNotEmpty);
      expect(statusJson['deviceName'], isNotEmpty);
      expect(statusJson['anilistConnected'], isFalse);

      final sList = statusJson['series'] as List<dynamic>;
      expect(sList.length, 1);
      final s0 = sList.first as Map<String, dynamic>;
      expect(s0['anilistId'], 154587);
      expect(s0['titleEnglish'], "Frieren: Beyond Journey's End");

      final ep0 = (s0['episodes'] as List<dynamic>).first as Map<String, dynamic>;
      expect(ep0['episodeNumber'], 1.0);
      expect(ep0['videoSizeBytes'], 2048);
      expect(ep0['subtitleName'], 'Frieren - 01.ja.cc.srt');
      expect(ep0['subtitleSizeBytes'], freshSubBytes.length);
      expect(ep0['positionMs'], 120000);
      expect(ep0['updatedAt'], 1000);

      // Verify subtitle_offset_ms was reset to 0 in watch_progress
      final snapAfterUpload = await LibraryRepository.scanLibrary();
      expect(snapAfterUpload.seriesList.first.episodes.first.subtitleOffsetMs, 0);

      // 4. POST /api/sync/progress -> newest updatedAt wins!
      // Older timestamp (500 < 1000) must be ignored
      final staleProgRes = await handler(
        shelf.Request(
          'POST',
          Uri.parse('http://localhost/api/sync/progress'),
          body: jsonEncode({
            'items': [
              {
                'anilistId': 154587,
                'episodeNumber': 1,
                'positionMs': 10000,
                'durationMs': 1440000,
                'completed': false,
                'updatedAt': 500,
              },
            ],
          }),
        ),
      );
      expect(jsonDecode(await staleProgRes.readAsString())['updated'], 0);

      // Newer timestamp (2500 > 1000) matched by (anilistId, episodeNumber) even with different Desktop filename
      final newerProgRes = await handler(
        shelf.Request(
          'POST',
          Uri.parse('http://localhost/api/sync/progress'),
          body: jsonEncode({
            'items': [
              {
                'seriesName': 'Desktop Custom Folder',
                'anilistId': 154587,
                'videoName': '[BD] Frieren S01E01.mkv',
                'episodeNumber': 1,
                'positionMs': 1390000,
                'durationMs': 1440000,
                'completed': true,
                'updatedAt': 2500,
              },
            ],
          }),
        ),
      );
      expect(jsonDecode(await newerProgRes.readAsString())['updated'], 1);

      final getProgRes = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/api/sync/progress')),
      );
      final progItems =
          jsonDecode(await getProgRes.readAsString())['items'] as List<dynamic>;
      expect(progItems.first['completed'], isTrue);
      expect(progItems.first['updatedAt'], 2500);

      // 5. POST & GET /api/sync/words -> deduplicates on (expression, reading, sentence)
      final postWords1 = await handler(
        shelf.Request(
          'POST',
          Uri.parse('http://localhost/api/sync/words'),
          body: jsonEncode({
            'words': [
              {
                'expression': '魔法',
                'reading': 'まほう',
                'glossarySummary': 'magic; sorcery',
                'sentence': '魔法を集める旅だ',
                'seriesTitle': 'Sousou no Frieren',
                'episodeTitle': 'EP 01',
                'timestampMs': 42000,
                'createdAt': 5000,
              },
              {
                'expression': '魔法',
                'reading': 'まほう',
                'glossarySummary': 'magic; sorcery',
                'sentence': '魔法を集める旅だ',
                'createdAt': 5001,
              },
            ],
          }),
        ),
      );
      expect(jsonDecode(await postWords1.readAsString())['inserted'], 1);

      final getWordsRes = await handler(
        shelf.Request('GET', Uri.parse('http://localhost/api/sync/words?since=4999')),
      );
      final syncedWords =
          jsonDecode(await getWordsRes.readAsString())['words'] as List<dynamic>;
      expect(syncedWords.length, 1);
      expect(syncedWords.first['expression'], '魔法');
    });

    test('AniListSyncService: cleanToken parsing, offline scrobble queue, and non-regression guard', () async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => AniListSyncService.setTestTransport(null));

      // 1. Token & redirect URL cleaning
      expect(
        AniListSyncService.cleanToken('  eyJhbGciOiJIUzI1NiJ9.payload.sig  '),
        'eyJhbGciOiJIUzI1NiJ9.payload.sig',
      );
      expect(
        AniListSyncService.cleanToken('Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig'),
        'eyJhbGciOiJIUzI1NiJ9.payload.sig',
      );
      expect(
        AniListSyncService.cleanToken(
          'https://anilist.co/api/v2/oauth/pin#access_token=eyJhbGciOiJIUzI1NiJ9.url.sig&token_type=Bearer&expires_in=31536000',
        ),
        'eyJhbGciOiJIUzI1NiJ9.url.sig',
      );

      bool isOnline = true;
      int remoteProgress = 8;
      String remoteStatus = 'CURRENT';
      final savedMutations = <Map<String, dynamic>>[];

      AniListSyncService.setTestTransport((query, variables, token) async {
        if (!isOnline) return null; // Simulate airplane mode / offline!

        if (query.contains('Viewer')) {
          return (
            statusCode: 200,
            body: jsonEncode({
              'data': {
                'Viewer': {
                  'id': 777,
                  'name': 'WantingCat',
                  'avatar': {'medium': 'https://example.com/avatar.png'},
                },
              },
            }),
          );
        }

        if (query.contains('MediaList(')) {
          return (
            statusCode: 200,
            body: jsonEncode({
              'data': {
                'MediaList': {
                  'id': 999,
                  'status': remoteStatus,
                  'progress': remoteProgress,
                },
              },
            }),
          );
        }

        if (query.contains('SaveMediaListEntry')) {
          savedMutations.add(Map<String, dynamic>.from(variables));
          remoteProgress = variables['progress'] as int;
          remoteStatus = (variables['status'] as String?) ?? remoteStatus;
          return (
            statusCode: 200,
            body: jsonEncode({
              'data': {
                'SaveMediaListEntry': {
                  'id': 999,
                  'progress': remoteProgress,
                  'status': remoteStatus,
                },
              },
            }),
          );
        }

        return (statusCode: 400, body: '{}');
      });

      // Connect via 1-click Desktop handoff endpoint `POST /api/sync/anilist-auth`
      final server = WifiTransferServer();
      final authRes = await server.buildHandler()(
        shelf.Request(
          'POST',
          Uri.parse('http://localhost/api/sync/anilist-auth'),
          body: jsonEncode({
            'token':
                'https://anilist.co/api/v2/oauth/pin#access_token=eyJ.desktop.token&token_type=Bearer',
          }),
        ),
      );
      expect(authRes.statusCode, 200);
      expect(await AniListSyncService.isConnected(), isTrue);

      // 2. Offline completion: enqueue Episode 3 while offline -> must persist in SQLite queue!
      isOnline = false;
      await AniListSyncService.enqueueScrobble(
        anilistId: 154587,
        episodeNumber: 3,
        totalEpisodes: 12,
      );
      await AniListSyncService.flushQueue();
      expect(await AniListSyncService.pendingQueueCount(), 1);
      expect(savedMutations, isEmpty);

      // 3. Back online, but AniList ALREADY has progress = 8 -> MUST NOT downgrade to 3!
      isOnline = true;
      remoteProgress = 8;
      await AniListSyncService.flushQueue();
      expect(savedMutations, isEmpty); // Non-regression guard prevented mutation!
      expect(await AniListSyncService.pendingQueueCount(), 0); // Cleared from queue!

      // 4. Watching Episode 12 of 12 -> advances progress to 12 and transitions status to COMPLETED!
      await AniListSyncService.enqueueScrobble(
        anilistId: 154587,
        episodeNumber: 12,
        totalEpisodes: 12,
      );
      final synced = await AniListSyncService.flushQueue();
      expect(synced, 1);
      expect(savedMutations.length, 1);
      expect(savedMutations.first['progress'], 12);
      expect(savedMutations.first['status'], 'COMPLETED');
      expect(await AniListSyncService.pendingQueueCount(), 0);
    });
  });
}
