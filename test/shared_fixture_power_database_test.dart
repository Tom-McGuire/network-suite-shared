import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  final tRecordedStates = DateTime.utc(2026, 12, 6, 14, 20, 0);
  final tRecordedInrush = DateTime.utc(2026, 12, 10, 9, 15, 0);

  FixtureStateTelemetry sampleStates({
    double measuredVoltageV = 234.2,
    double fullLoadW = 178.5,
  }) {
    return FixtureStateTelemetry(
      supplyContext: FixtureStateSupplyContext(
        recordedAt: tRecordedStates,
        location: 'Workshop Bench 1',
        logger: 'Fluke 1777',
        measuredVoltageV: measuredVoltageV,
        backgroundThdVPercent: 1.8,
        fixtureQuantityAveraged: 1,
      ),
      standby: const FixtureLoadState(
        activePowerW: 14.2,
        apparentPowerVa: 31.5,
        reactivePowerVar: 28.1,
        currentRmsA: 0.14,
        powerFactor: 0.45,
        displacementPf: 0.91,
        crestFactor: 2.45,
        thdIPercent: 68.0,
        harmonicsIPercent: {'h3': 54.0, 'h5': 31.2, 'h7': 18.5, 'h9': 11.0},
      ),
      midLoad: const FixtureLoadState(
        activePowerW: 92.4,
        apparentPowerVa: 101.5,
        currentRmsA: 0.43,
        powerFactor: 0.91,
        thdIPercent: 26.5,
        harmonicsIPercent: {'h3': 21.0, 'h5': 11.4},
      ),
      fullLoad: FixtureLoadState(
        activePowerW: fullLoadW,
        apparentPowerVa: 186.0,
        reactivePowerVar: 52.3,
        currentRmsA: 0.81,
        powerFactor: 0.96,
        displacementPf: 0.99,
        crestFactor: 1.62,
        thdIPercent: 18.4,
        neutralFactorKn: 0.44,
        harmonicsIPercent: const {
          'h3': 14.2,
          'h5': 8.1,
          'h7': 4.5,
          'h9': 2.3,
          'h11': 1.4,
          'h13': 0.9,
          'h15': 0.6,
        },
      ),
      updatedAt: tRecordedStates,
    );
  }

  FixtureInrushTelemetry sampleInrush({
    double measuredVoltageV = 238.5,
    double iPeakA = 38.6,
  }) {
    return FixtureInrushTelemetry(
      supplyContext: FixtureInrushSupplyContext(
        recordedAt: tRecordedInrush,
        location: 'Main Dimmer Room 63A Distro',
        logger: 'Fluke 1777',
        measuredVoltageV: measuredVoltageV,
        sourceImpedanceZsOhm: 0.14,
        coldStartVerified: true,
        fixtureQuantityAveraged: 1,
      ),
      iPeakA: iPeakA,
      iRmsHalfCycleA: 19.4,
      pulseWidthT50Ms: 1.15,
      i2t100msA2s: 1.48,
      envelope50msA: List<double>.generate(50, (i) => i == 0 ? iPeakA : 1.0),
      updatedAt: tRecordedInrush,
    );
  }

  FixturePowerRecord sampleFixture({
    String id = 'etc-colorsource-spot-v-rgbil-230v',
    String manufacturer = 'ETC',
    String model = 'ColorSource Spot V',
    String mode = 'Full White (RGBIL)',
    String category = 'LED Profile',
    VoltageBand voltageBand = VoltageBand.v230To240,
    double nominalVoltageV = 230.0,
    double nominalFrequencyHz = 50.0,
    List<String> tags = const ['foh', 'led'],
    FixtureStateTelemetry? states,
    FixtureInrushTelemetry? inrush,
  }) {
    return FixturePowerRecord(
      id: id,
      manufacturer: manufacturer,
      model: model,
      mode: mode,
      category: category,
      voltageBand: voltageBand,
      nominalVoltageV: nominalVoltageV,
      nominalFrequencyHz: nominalFrequencyHz,
      tags: tags,
      createdAt: tRecordedStates,
      updatedAt: tRecordedInrush,
      states: states,
      inrush: inrush,
    );
  }

  group('VoltageBand & Slug Helpers', () {
    test('classifies measured V1_RMS into standard voltage bands', () {
      expect(VoltageBand.fromMeasuredVoltage(110.0), VoltageBand.v110To120);
      expect(VoltageBand.fromMeasuredVoltage(120.5), VoltageBand.v110To120);
      expect(VoltageBand.fromMeasuredVoltage(132.0), VoltageBand.v110To120);

      expect(VoltageBand.fromMeasuredVoltage(207.0), VoltageBand.v230To240);
      expect(VoltageBand.fromMeasuredVoltage(234.2), VoltageBand.v230To240);
      expect(VoltageBand.fromMeasuredVoltage(241.0), VoltageBand.v230To240);
      expect(VoltageBand.fromMeasuredVoltage(253.0), VoltageBand.v230To240);

      expect(VoltageBand.fromMeasuredVoltage(254.0), VoltageBand.v277);
      expect(VoltageBand.fromMeasuredVoltage(277.0), VoltageBand.v277);
      expect(VoltageBand.fromMeasuredVoltage(305.0), VoltageBand.v277);

      expect(VoltageBand.fromMeasuredVoltage(50.0), isNull);
      expect(VoltageBand.fromMeasuredVoltage(180.0), isNull);
      expect(VoltageBand.fromMeasuredVoltage(400.0), isNull);
    });

    test('parses keys and builds band-scoped slugs cleanly', () {
      expect(VoltageBand.tryFromKey('110-120V'), VoltageBand.v110To120);
      expect(VoltageBand.tryFromKey('230v'), VoltageBand.v230To240);
      expect(VoltageBand.tryFromKey('277V'), VoltageBand.v277);
      expect(VoltageBand.tryFromKey('invalid'), isNull);

      expect(
        VoltageBand.buildFixtureId(
          manufacturer: 'ETC',
          model: 'ColorSource Spot V',
          mode: 'RGBIL',
          voltageBand: VoltageBand.v230To240,
        ),
        'etc-colorsource-spot-v-rgbil-230v',
      );
      expect(
        VoltageBand.buildFixtureId(
          manufacturer: 'ETC',
          model: 'ColorSource Spot V',
          mode: 'RGBIL',
          voltageBand: VoltageBand.v110To120,
        ),
        'etc-colorsource-spot-v-rgbil-120v',
      );
    });
  });

  group('FixturePowerInterchange (.fixture.json & .fixturepack.json v1.2)', () {
    test('round-trips single .fixture.json and .fixturepack.json preserving envelope_50ms_a and tags', () {
      final original = sampleFixture(
        states: sampleStates(),
        inrush: sampleInrush(),
      );

      final singleJson = FixturePowerInterchange.encodeSingleFixture(original);
      expect(singleJson, contains('"schema_version": "1.2"'));
      expect(singleJson, contains('"voltage_band": "230-240V"'));
      expect(singleJson, contains('"envelope_50ms_a"'));

      final decodedSingle = FixturePowerInterchange.decodeSingleFixture(
        singleJson,
      );
      expect(decodedSingle, equals(original));
      expect(decodedSingle.inrush!.envelope50msA!.length, 50);
      expect(decodedSingle.states!.supplyContext.recordedAt.isUtc, isTrue);

      final packJson = FixturePowerInterchange.encodeFixturePack(
        [original],
        packName: 'Main Stage Rig 2026',
        exportedAt: tRecordedInrush,
      );
      final pack = FixturePowerInterchange.decodeFixturePack(packJson);
      expect(pack.schemaVersion, '1.2');
      expect(pack.packName, 'Main Stage Rig 2026');
      expect(pack.exportedAt, tRecordedInrush);
      expect(pack.fixtures, equals([original]));
    });

    test('infers voltage_band from measured_voltage_v when omitted in legacy v1.2 JSON', () {
      const legacyJson = '''
      {
        "schema_version": "1.2",
        "fixture": {
          "id": "robe-mega-pointe-standard-120v",
          "manufacturer": "Robe",
          "model": "MegaPointe",
          "mode": "Standard",
          "category": "Moving Head",
          "nominal_voltage_v": 120,
          "nominal_frequency_hz": 60
        },
        "inrush": {
          "supply_context": {
            "recorded_at": "2026-12-10T09:15:00Z",
            "measured_voltage_v": 118.4,
            "cold_start_verified": true
          },
          "i_peak_a": 22.0,
          "i_rms_half_cycle_a": 11.2,
          "pulse_width_t50_ms": 1.5,
          "i2t_100ms_a2s": 0.9
        }
      }
      ''';
      final decoded = FixturePowerInterchange.decodeSingleFixture(legacyJson);
      expect(decoded.voltageBand, VoltageBand.v110To120);
      expect(decoded.hasStates, isFalse);
      expect(decoded.hasInrush, isTrue);
    });
  });

  group('SharedFixturePowerDatabase CRUD, Cascade Safety & Queries', () {
    late Database rawDb;
    late SharedFixturePowerDatabase db;

    setUp(() {
      rawDb = sqlite3.openInMemory();
      db = SharedFixturePowerDatabase(customDb: rawDb);
    });

    tearDown(() {
      db.close();
    });

    test('sets PRAGMA user_version = 1 and enables foreign_keys', () {
      expect(
        rawDb.select('PRAGMA user_version;').first.columnAt(0),
        SharedFixturePowerDatabase.currentSchemaVersion,
      );
      expect(rawDb.select('PRAGMA foreign_keys;').first.columnAt(0), 1);
      expect(
        SharedFixturePowerDatabase.getDefaultDatabasePath(),
        endsWith('fixture_power.db'),
      );
    });

    test('upsertFixture uses ON CONFLICT DO UPDATE (never wipes child telemetry on metadata update) and deleteFixture cascades cleanly', () {
      final complete = sampleFixture(
        states: sampleStates(),
        inrush: sampleInrush(),
      );
      db.upsertFixture(complete);

      // Re-upsert metadata only (states=null, inrush=null) with default preserveExistingTelemetry=true
      db.upsertFixture(
        sampleFixture(
          category: 'Ellipsoidal',
          tags: const ['foh', 'theatre'],
        ),
      );

      final afterUpsert = db.getFixtureById(complete.id)!;
      expect(afterUpsert.category, 'Ellipsoidal');
      expect(afterUpsert.tags, ['foh', 'theatre']);
      expect(afterUpsert.hasStates, isTrue);
      expect(afterUpsert.hasInrush, isTrue);
      expect(afterUpsert.createdAt.isUtc, isTrue);
      expect(afterUpsert.updatedAt.isUtc, isTrue);

      // updateFixtureMetadata also preserves child telemetry blocks
      expect(
        db.updateFixtureMetadata(complete.id, model: 'ColorSource Spot V Deep Blue'),
        isTrue,
      );
      final afterMeta = db.getFixtureById(complete.id)!;
      expect(afterMeta.model, 'ColorSource Spot V Deep Blue');
      expect(afterMeta.hasStates, isTrue);
      expect(afterMeta.hasInrush, isTrue);

      // clearInrushBlock removes only inrush
      expect(db.clearInrushBlock(complete.id), isTrue);
      final afterClear = db.getFixtureById(complete.id)!;
      expect(afterClear.hasStates, isTrue);
      expect(afterClear.hasInrush, isFalse);

      // deleteFixture cascades cleanly to fixture_states and fixture_inrush
      expect(db.deleteFixture(complete.id), isTrue);
      expect(db.getFixtureCount(), 0);
      expect(
        rawDb.select('SELECT COUNT(*) FROM fixture_states;').first.columnAt(0),
        0,
      );
      expect(
        rawDb.select('SELECT COUNT(*) FROM fixture_inrush;').first.columnAt(0),
        0,
      );
    });

    test('filters by voltageBand, case-insensitive manufacturer/category, completeness, escaped LIKE query, and allow-listed sort', () {
      db.upsertFixture(
        sampleFixture(
          id: 'etc-spot-230v',
          manufacturer: 'ETC',
          model: 'Spot_100%',
          category: 'LED Profile',
          voltageBand: VoltageBand.v230To240,
          states: sampleStates(fullLoadW: 180.0),
          inrush: sampleInrush(iPeakA: 40.0),
        ),
      );
      db.upsertFixture(
        sampleFixture(
          id: 'etc-spot-120v',
          manufacturer: 'ETC',
          model: 'Spot Plain',
          category: 'LED Profile',
          voltageBand: VoltageBand.v110To120,
          nominalVoltageV: 120.0,
          states: sampleStates(measuredVoltageV: 118.0, fullLoadW: 185.0),
        ),
      );
      db.upsertFixture(
        sampleFixture(
          id: 'robe-wash-277v',
          manufacturer: 'Robe',
          model: 'Spiider',
          category: 'Moving Wash',
          voltageBand: VoltageBand.v277,
          nominalVoltageV: 277.0,
          inrush: sampleInrush(measuredVoltageV: 277.0, iPeakA: 62.0),
        ),
      );

      // Voltage band filter & available bands helper
      expect(
        db.getAvailableVoltageBands(),
        containsAll([
          VoltageBand.v110To120,
          VoltageBand.v230To240,
          VoltageBand.v277,
        ]),
      );
      expect(
        db.getFixtures(voltageBand: VoltageBand.v230To240).map((f) => f.id),
        ['etc-spot-230v'],
      );

      // Case-insensitive manufacturer & category
      expect(
        db.getFixtures(manufacturer: 'etc', category: 'led profile').length,
        2,
      );
      expect(db.getDistinctManufacturers(), ['ETC', 'Robe']);
      expect(db.getDistinctCategories(), ['LED Profile', 'Moving Wash']);

      // Completeness filter
      expect(
        db.getFixtures(completeness: FixtureCompletenessFilter.complete).map((f) => f.id),
        ['etc-spot-230v'],
      );
      expect(
        db.getFixtures(completeness: FixtureCompletenessFilter.statesOnly).map((f) => f.id),
        ['etc-spot-120v'],
      );
      expect(
        db.getFixtures(completeness: FixtureCompletenessFilter.inrushOnly).map((f) => f.id),
        ['robe-wash-277v'],
      );

      // Escaped LIKE wildcards: '_' and '%' match literally
      expect(
        db.getFixtures(query: '_').map((f) => f.id),
        ['etc-spot-230v'],
      );
      expect(
        db.getFixtures(query: '%').map((f) => f.id),
        ['etc-spot-230v'],
      );

      // Allow-listed sort columns (full_load_w, inrush_peak, unknown fallback)
      final byWattsDesc = db.getFixtures(sortBy: 'full_load_w', ascending: false);
      expect(byWattsDesc.first.id, 'etc-spot-120v');
      final byInrushDesc = db.getFixtures(sortBy: 'inrush_peak', ascending: false);
      expect(byInrushDesc.first.id, 'robe-wash-277v');
      expect(db.getFixtures(sortBy: 'DROP TABLE fixtures;').length, 3);
    });

    test('mergeInrushBlock and mergeStatesBlock allow same-band merges and block cross-voltage merges', () {
      final bench232 = sampleFixture(
        id: 'etc-spot-230v',
        voltageBand: VoltageBand.v230To240,
        states: sampleStates(measuredVoltageV: 232.0),
      );
      db.upsertFixture(bench232);

      // Same band (241V site distro within 230-240V window) succeeds
      db.mergeInrushBlock(
        bench232.id,
        sampleInrush(measuredVoltageV: 241.0),
      );
      final merged = db.getFixtureById(bench232.id)!;
      expect(merged.isComplete, isTrue);
      expect(merged.states!.supplyContext.measuredVoltageV, 232.0);
      expect(merged.inrush!.supplyContext.measuredVoltageV, 241.0);

      // Cross-voltage merge (118V inrush into 230-240V profile) is blocked
      expect(
        () => db.mergeInrushBlock(
          bench232.id,
          sampleInrush(measuredVoltageV: 118.0),
        ),
        throwsArgumentError,
      );
      expect(
        () => db.mergeStatesBlock(
          bench232.id,
          sampleStates(measuredVoltageV: 120.0),
        ),
        throwsArgumentError,
      );
    });
  });

  group('SharedFixturePowerDatabase Smart Merge, Batch Coalescing & Cross-Process WAL', () {
    test('analyzeImport and importRecords handle new, auto-fill missing block, cross-voltage mismatch, and conflict resolutions with 1 notification', () async {
      final db = SharedFixturePowerDatabase();
      await db.init(dbPath: ':memory:');

      // Seed 1 states-only fixture (230-240V) and 1 complete fixture (230-240V)
      db.upsertFixture(
        sampleFixture(
          id: 'fix-partial-230v',
          states: sampleStates(),
        ),
      );
      db.upsertFixture(
        sampleFixture(
          id: 'fix-complete-230v',
          states: sampleStates(fullLoadW: 150.0),
          inrush: sampleInrush(iPeakA: 30.0),
        ),
      );

      // Flush initial seed notification
      await Future<void>.delayed(const Duration(milliseconds: 130));

      var notificationCount = 0;
      final sub = db.onFixturesChanged.listen((_) => notificationCount++);

      final incomingBatch = [
        // 1. New fixture
        sampleFixture(id: 'fix-brand-new-230v', states: sampleStates()),
        // 2. Auto-fillable missing inrush on same voltage band
        sampleFixture(id: 'fix-partial-230v', inrush: sampleInrush(iPeakA: 42.0)),
        // 3. Conflict on same voltage band (both have states)
        sampleFixture(
          id: 'fix-complete-230v',
          states: sampleStates(fullLoadW: 220.0),
        ),
        // 4. Cross-voltage mismatch (incoming 110-120V targeting existing 230-240V ID)
        sampleFixture(
          id: 'fix-complete-230v',
          voltageBand: VoltageBand.v110To120,
          nominalVoltageV: 120.0,
          inrush: sampleInrush(measuredVoltageV: 120.0, iPeakA: 18.0),
        ),
      ];

      final analysis = db.analyzeImport(incomingBatch);
      expect(analysis.newItems.length, 1);
      expect(analysis.mergeableItems.length, 1);
      expect(analysis.mergeableItems.single.canFillMissingInrush, isTrue);
      expect(analysis.conflictItems.length, 1);
      expect(analysis.conflictItems.single.statesConflict, isTrue);
      expect(analysis.voltageMismatchItems.length, 1);

      // Commit first 3 with variant resolution for the conflict
      final summary1 = db.importRecords(
        incomingBatch.sublist(0, 3),
        decisions: const {
          'fix-complete-230v': FixtureImportDecision(
            resolution: FixtureConflictResolution.importAsVariant,
            variantSuffix: 'tour-rig',
          ),
        },
      );
      expect(summary1.insertedCount, 1);
      expect(summary1.mergedCount, 1);
      expect(summary1.variantCount, 1);
      expect(summary1.skippedCount, 0);

      // Partial fixture now has both local states AND incoming inrush
      final mergedPartial = db.getFixtureById('fix-partial-230v')!;
      expect(mergedPartial.isComplete, isTrue);
      expect(mergedPartial.inrush!.iPeakA, 42.0);
      expect(mergedPartial.inrush!.hasEnvelope50ms, isTrue);

      // Variant created without touching original
      expect(
        db.getFixtureById('fix-complete-230v')!.states!.fullLoad.activePowerW,
        150.0,
      );
      final variant = db.getFixtureById('fix-complete-230v-tour-rig')!;
      expect(variant.mode, contains('tour-rig'));
      expect(variant.states!.fullLoad.activePowerW, 220.0);

      // Cross-voltage mismatch defaults to skipped unless importAsVariant is chosen
      final skippedMismatch = db.importRecords([incomingBatch[3]]);
      expect(skippedMismatch.skippedCount, 1);

      final variantMismatch = db.importRecords(
        [incomingBatch[3]],
        decisions: const {
          'fix-complete-230v': FixtureImportDecision(
            resolution: FixtureConflictResolution.importAsVariant,
            variantSuffix: '120v',
          ),
        },
      );
      expect(variantMismatch.variantCount, 1);
      expect(
        db.getFixtureById('fix-complete-230v-120v')!.voltageBand,
        VoltageBand.v110To120,
      );

      // Coalesced notifications across the burst
      await Future<void>.delayed(const Duration(milliseconds: 140));
      await sub.cancel();
      expect(notificationCount, lessThanOrEqualTo(2));
      expect(notificationCount, greaterThanOrEqualTo(1));

      db.close();
    });

    test('cross-connection WAL reader detects external writes via PRAGMA data_version and close resets singleton', () async {
      final tempDir = Directory.systemTemp.createTempSync('fixture_power_wal_');
      final dbPath = p.join(tempDir.path, 'fixture_power.db');

      final writer = SharedFixturePowerDatabase(
        pollInterval: const Duration(milliseconds: 40),
      );
      final reader = SharedFixturePowerDatabase(
        pollInterval: const Duration(milliseconds: 40),
      );

      try {
        await writer.init(dbPath: dbPath);
        await reader.init(dbPath: dbPath);

        final changeCompleter = Completer<void>();
        final sub = reader.onFixturesChanged.listen((_) {
          if (!changeCompleter.isCompleted) changeCompleter.complete();
        });

        final jsonPayload = FixturePowerInterchange.encodeSingleFixture(
          sampleFixture(states: sampleStates(), inrush: sampleInrush()),
        );
        final summary = writer.importJson(jsonPayload);
        expect(summary.insertedCount, 1);

        await changeCompleter.future.timeout(const Duration(seconds: 2));
        await sub.cancel();

        final readBack = reader.getFixtureById(
          'etc-colorsource-spot-v-rgbil-230v',
        );
        expect(readBack, isNotNull);
        expect(readBack!.isComplete, isTrue);
      } finally {
        reader.dispose();
        writer.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }

      // Singleton reset & re-init check
      final first = SharedFixturePowerDatabase.instance;
      await first.init(dbPath: ':memory:');
      first.close();
      final second = SharedFixturePowerDatabase.instance;
      expect(identical(first, second), isFalse);
      second.close();
    });
  });
}
