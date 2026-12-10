import 'dart:convert';

import 'fixture_power_models.dart';

/// Serializer and parser for portable `.fixture.json` (single fixture) and
/// `.fixturepack.json` (multi-fixture bundle) interchange files
/// (`schema_version: "1.2"`).
class FixturePowerInterchange {
  static const String currentSchemaVersion = '1.2';

  static const JsonEncoder _prettyEncoder = JsonEncoder.withIndent('  ');

  /// Converts a single [FixturePowerRecord] into a canonical `.fixture.json`
  /// map (`schema_version: "1.2"`).
  static Map<String, dynamic> toSingleFixtureMap(FixturePowerRecord record) {
    return {
      'schema_version': currentSchemaVersion,
      ..._recordPayloadToMap(record),
    };
  }

  /// Encodes a single [FixturePowerRecord] as a `.fixture.json` string.
  static String encodeSingleFixture(
    FixturePowerRecord record, {
    bool pretty = true,
  }) {
    final map = toSingleFixtureMap(record);
    return pretty ? _prettyEncoder.convert(map) : jsonEncode(map);
  }

  /// Converts a list of [FixturePowerRecord]s into a `.fixturepack.json` map.
  static Map<String, dynamic> toFixturePackMap(
    List<FixturePowerRecord> fixtures, {
    String? packName,
    DateTime? exportedAt,
  }) {
    return {
      'schema_version': currentSchemaVersion,
      if (packName != null && packName.trim().isNotEmpty)
        'pack_name': packName.trim(),
      'exported_at': (exportedAt ?? DateTime.now()).toUtc().toIso8601String(),
      'fixtures': fixtures.map(_recordPayloadToMap).toList(growable: false),
    };
  }

  /// Encodes a list of [FixturePowerRecord]s as a `.fixturepack.json` string.
  static String encodeFixturePack(
    List<FixturePowerRecord> fixtures, {
    String? packName,
    DateTime? exportedAt,
    bool pretty = true,
  }) {
    final map = toFixturePackMap(
      fixtures,
      packName: packName,
      exportedAt: exportedAt,
    );
    return pretty ? _prettyEncoder.convert(map) : jsonEncode(map);
  }

  /// Decodes a single `.fixture.json` payload into a [FixturePowerRecord].
  ///
  /// Throws a [FormatException] if the JSON is malformed or missing required fields.
  static FixturePowerRecord decodeSingleFixture(String jsonString) {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected a JSON object for .fixture.json');
    }
    return fromFixturePayloadMap(decoded);
  }

  /// Decodes a `.fixturepack.json` (or single `.fixture.json`) payload into a
  /// [FixturePowerPack].
  ///
  /// Throws a [FormatException] if the JSON is malformed.
  static FixturePowerPack decodeFixturePack(String jsonString) {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'Expected a JSON object for .fixturepack.json',
      );
    }

    final schemaVersion =
        (decoded['schema_version'] as String?)?.trim() ?? currentSchemaVersion;
    final packName = (decoded['pack_name'] as String?)?.trim();
    final rawExportedAt = decoded['exported_at'] as String?;
    final exportedAt = rawExportedAt != null
        ? DateTime.tryParse(rawExportedAt)?.toUtc()
        : null;

    if (decoded.containsKey('fixtures')) {
      final rawList = decoded['fixtures'];
      if (rawList is! List) {
        throw const FormatException('"fixtures" must be a JSON array');
      }
      final records = <FixturePowerRecord>[];
      for (final item in rawList) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('Each entry in "fixtures" must be an object');
        }
        records.add(fromFixturePayloadMap(item));
      }
      return FixturePowerPack(
        schemaVersion: schemaVersion,
        packName: (packName != null && packName.isNotEmpty) ? packName : null,
        exportedAt: exportedAt,
        fixtures: List<FixturePowerRecord>.unmodifiable(records),
      );
    }

    if (decoded.containsKey('fixture')) {
      return FixturePowerPack(
        schemaVersion: schemaVersion,
        packName: (packName != null && packName.isNotEmpty) ? packName : null,
        exportedAt: exportedAt,
        fixtures: List<FixturePowerRecord>.unmodifiable([
          fromFixturePayloadMap(decoded),
        ]),
      );
    }

    throw const FormatException(
      'JSON must contain either "fixture" (.fixture.json) or "fixtures" (.fixturepack.json)',
    );
  }

  /// Convenience decoder that accepts either `.fixture.json` or
  /// `.fixturepack.json` and returns the list of parsed [FixturePowerRecord]s.
  static List<FixturePowerRecord> decodeAny(String jsonString) {
    return decodeFixturePack(jsonString).fixtures;
  }

  /// Parses an individual fixture payload map (`{ "fixture": ..., "states": ..., "inrush": ... }`).
  static FixturePowerRecord fromFixturePayloadMap(Map<String, dynamic> map) {
    final fixtureMap = map['fixture'];
    if (fixtureMap is! Map<String, dynamic>) {
      throw const FormatException('Missing required "fixture" object');
    }

    final manufacturer = (fixtureMap['manufacturer'] as String?)?.trim() ?? '';
    final model = (fixtureMap['model'] as String?)?.trim() ?? '';
    final mode = (fixtureMap['mode'] as String?)?.trim() ?? '';
    final category = (fixtureMap['category'] as String?)?.trim() ?? 'Other';
    if (manufacturer.isEmpty || model.isEmpty || mode.isEmpty) {
      throw const FormatException(
        'fixture.manufacturer, fixture.model, and fixture.mode are required',
      );
    }

    final statesMap = map['states'];
    final inrushMap = map['inrush'];
    final states = statesMap is Map<String, dynamic>
        ? FixtureStateTelemetry.fromJson(statesMap)
        : null;
    final inrush = inrushMap is Map<String, dynamic>
        ? FixtureInrushTelemetry.fromJson(inrushMap)
        : null;

    final rawNominalV = _toDoubleOrNull(fixtureMap['nominal_voltage_v']);
    final fallbackV =
        states?.supplyContext.measuredVoltageV ??
        inrush?.supplyContext.measuredVoltageV ??
        rawNominalV;
    final voltageBand = VoltageBand.fromKey(
      fixtureMap['voltage_band'] as String?,
      fallbackVoltageV: fallbackV,
    );
    final nominalVoltageV = rawNominalV ?? voltageBand.defaultNominalVoltageV;
    final nominalFrequencyHz =
        _toDoubleOrNull(fixtureMap['nominal_frequency_hz']) ?? 50.0;

    final rawId = (fixtureMap['id'] as String?)?.trim();
    final id = (rawId != null && rawId.isNotEmpty)
        ? VoltageBand.normalizeFixtureId(rawId)
        : VoltageBand.buildFixtureId(
            manufacturer: manufacturer,
            model: model,
            mode: mode,
            voltageBand: voltageBand,
          );

    final rawTags = fixtureMap['tags'];
    final tags = <String>[];
    if (rawTags is List) {
      for (final t in rawTags) {
        final s = t?.toString().trim() ?? '';
        if (s.isNotEmpty && !tags.contains(s)) {
          tags.add(s);
        }
      }
    }

    final nowUtc = DateTime.now().toUtc();
    final rawCreatedAt = fixtureMap['created_at'] as String?;
    final rawUpdatedAt = fixtureMap['updated_at'] as String?;
    final createdAt = rawCreatedAt != null
        ? (DateTime.tryParse(rawCreatedAt)?.toUtc() ?? nowUtc)
        : (states?.supplyContext.recordedAt ??
              inrush?.supplyContext.recordedAt ??
              nowUtc);
    final updatedAt = rawUpdatedAt != null
        ? (DateTime.tryParse(rawUpdatedAt)?.toUtc() ?? nowUtc)
        : nowUtc;

    return FixturePowerRecord(
      id: id,
      manufacturer: manufacturer,
      model: model,
      mode: mode,
      category: category.isEmpty ? 'Other' : category,
      voltageBand: voltageBand,
      nominalVoltageV: nominalVoltageV,
      nominalFrequencyHz: nominalFrequencyHz,
      tags: List<String>.unmodifiable(tags),
      createdAt: createdAt,
      updatedAt: updatedAt,
      states: states,
      inrush: inrush,
    );
  }

  static Map<String, dynamic> _recordPayloadToMap(FixturePowerRecord record) {
    return {
      'fixture': {
        'id': record.id,
        'manufacturer': record.manufacturer,
        'model': record.model,
        'mode': record.mode,
        'category': record.category,
        'voltage_band': record.voltageBand.key,
        'nominal_voltage_v': record.nominalVoltageV,
        'nominal_frequency_hz': record.nominalFrequencyHz,
        if (record.tags.isNotEmpty) 'tags': List<String>.of(record.tags),
      },
      if (record.states != null) 'states': record.states!.toJson(),
      if (record.inrush != null) 'inrush': record.inrush!.toJson(),
    };
  }

  static double? _toDoubleOrNull(Object? value) {
    if (value == null) return null;
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }
}
