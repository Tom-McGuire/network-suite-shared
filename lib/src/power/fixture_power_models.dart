/// Standard nominal voltage bands used to classify fixture electrical profiles.
///
/// Universal-input switch-mode LED fixtures behave non-linearly across nominal
/// grid voltages (e.g. ~2x RMS current at 110-120V, ~2x peak inrush and 4x
/// stored capacitive energy at 230-240V). Grouping captures into standard bands
/// prevents false mismatches from minor grid tolerance swings while blocking
/// physically invalid cross-voltage merges.
enum VoltageBand {
  /// 110 V center-tapped site transformers and 120 V mains (`100 V – 132 V`).
  v110To120('110-120V', '-120v', 120.0, 100.0, 132.0),

  /// UK/European 230 V and 240 V single-phase supplies (`207 V – 253 V`).
  v230To240('230-240V', '-230v', 230.0, 207.0, 253.0),

  /// North American 277 V architectural lighting circuits (`254 V – 305 V`).
  v277('277V', '-277v', 277.0, 254.0, 305.0);

  const VoltageBand(
    this.key,
    this.idSuffix,
    this.defaultNominalVoltageV,
    this.minMeasuredV,
    this.maxMeasuredV,
  );

  /// Canonical storage/JSON key (e.g. `'230-240V'`, `'110-120V'`, `'277V'`).
  final String key;

  /// Canonical suffix appended to band-scoped `fixture.id` slugs.
  final String idSuffix;

  /// Representative nominal voltage in volts for this band.
  final double defaultNominalVoltageV;

  /// Inclusive lower bound of the measured `V1_RMS` classification window.
  final double minMeasuredV;

  /// Inclusive upper bound of the measured `V1_RMS` classification window.
  final double maxMeasuredV;

  /// Human-readable display label matching [key].
  String get label => key;

  /// Returns `true` if [voltageV] falls inside this band's measured window.
  bool containsMeasuredVoltage(double voltageV) =>
      voltageV >= minMeasuredV && voltageV <= maxMeasuredV;

  /// Classifies a measured `V1_RMS` voltage into its [VoltageBand], or `null`
  /// if outside all standard windows.
  static VoltageBand? fromMeasuredVoltage(double voltageV) {
    for (final band in VoltageBand.values) {
      if (band.containsMeasuredVoltage(voltageV)) {
        return band;
      }
    }
    return null;
  }

  /// Parses a stored band key or common shorthand (e.g. `'230-240V'`, `'230v'`,
  /// `'110-120V'`, `'120v'`, `'277V'`), returning `null` if unrecognized.
  static VoltageBand? tryFromKey(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().toLowerCase().replaceAll(' ', '');
    switch (clean) {
      case '110-120v':
      case '110v':
      case '115v':
      case '120v':
      case '-120v':
        return VoltageBand.v110To120;
      case '230-240v':
      case '220-240v':
      case '220v':
      case '230v':
      case '240v':
      case '-230v':
        return VoltageBand.v230To240;
      case '277v':
      case '-277v':
        return VoltageBand.v277;
      default:
        return null;
    }
  }

  /// Resolves a [VoltageBand] from [raw], falling back to [fallbackVoltageV]
  /// and finally [VoltageBand.v230To240].
  static VoltageBand fromKey(String? raw, {double? fallbackVoltageV}) {
    final parsed = tryFromKey(raw);
    if (parsed != null) return parsed;
    if (fallbackVoltageV != null) {
      final fromV = fromMeasuredVoltage(fallbackVoltageV);
      if (fromV != null) return fromV;
    }
    return VoltageBand.v230To240;
  }

  /// Normalizes a fixture slug ID to lowercase and trimmed.
  static String normalizeFixtureId(String raw) => raw.trim().toLowerCase();

  /// Builds a canonical band-scoped fixture slug:
  /// `<manufacturer>-<model>-<mode><voltageBand.idSuffix>`
  /// (e.g. `etc-colorsource-spot-v-rgbil-230v`).
  static String buildFixtureId({
    required String manufacturer,
    required String model,
    required String mode,
    required VoltageBand voltageBand,
  }) {
    final base = [manufacturer, model, mode]
        .map(_slugify)
        .where((s) => s.isNotEmpty)
        .join('-');
    if (base.isEmpty) return 'fixture${voltageBand.idSuffix}';
    if (base.endsWith(voltageBand.idSuffix)) return base;
    return '$base${voltageBand.idSuffix}';
  }

  static String _slugify(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }
}

/// Filter for fixture telemetry completeness in library queries.
enum FixtureCompletenessFilter {
  all,
  complete,
  statesOnly,
  inrushOnly,
}

/// Steady-state electrical measurements for a single fixture operating state
/// (Standby, 50% Mid Load, or 100% Full Load), normalized to 1 fixture.
class FixtureLoadState {
  final double activePowerW;
  final double apparentPowerVa;
  final double? reactivePowerVar;
  final double currentRmsA;
  final double powerFactor;
  final double? displacementPf;
  final double? crestFactor;
  final double? thdIPercent;
  final double? neutralFactorKn;
  final Map<String, double> harmonicsIPercent;

  const FixtureLoadState({
    required this.activePowerW,
    required this.apparentPowerVa,
    this.reactivePowerVar,
    required this.currentRmsA,
    required this.powerFactor,
    this.displacementPf,
    this.crestFactor,
    this.thdIPercent,
    this.neutralFactorKn,
    this.harmonicsIPercent = const {},
  });

  FixtureLoadState copyWith({
    double? activePowerW,
    double? apparentPowerVa,
    double? reactivePowerVar,
    double? currentRmsA,
    double? powerFactor,
    double? displacementPf,
    double? crestFactor,
    double? thdIPercent,
    double? neutralFactorKn,
    Map<String, double>? harmonicsIPercent,
  }) {
    return FixtureLoadState(
      activePowerW: activePowerW ?? this.activePowerW,
      apparentPowerVa: apparentPowerVa ?? this.apparentPowerVa,
      reactivePowerVar: reactivePowerVar ?? this.reactivePowerVar,
      currentRmsA: currentRmsA ?? this.currentRmsA,
      powerFactor: powerFactor ?? this.powerFactor,
      displacementPf: displacementPf ?? this.displacementPf,
      crestFactor: crestFactor ?? this.crestFactor,
      thdIPercent: thdIPercent ?? this.thdIPercent,
      neutralFactorKn: neutralFactorKn ?? this.neutralFactorKn,
      harmonicsIPercent: harmonicsIPercent ?? this.harmonicsIPercent,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'active_power_w': activePowerW,
      'apparent_power_va': apparentPowerVa,
      if (reactivePowerVar != null) 'reactive_power_var': reactivePowerVar,
      'current_rms_a': currentRmsA,
      'power_factor': powerFactor,
      if (displacementPf != null) 'displacement_pf': displacementPf,
      if (crestFactor != null) 'crest_factor': crestFactor,
      if (thdIPercent != null) 'thd_i_percent': thdIPercent,
      if (neutralFactorKn != null) 'neutral_factor_kn': neutralFactorKn,
      if (harmonicsIPercent.isNotEmpty)
        'harmonics_i_percent': Map<String, double>.of(harmonicsIPercent),
    };
  }

  factory FixtureLoadState.fromJson(Map<String, dynamic> json) {
    final rawHarmonics = json['harmonics_i_percent'];
    final harmonics = <String, double>{};
    if (rawHarmonics is Map) {
      for (final entry in rawHarmonics.entries) {
        final v = _toDoubleOrNull(entry.value);
        if (v != null) {
          harmonics[entry.key.toString().toLowerCase()] = v;
        }
      }
    }

    return FixtureLoadState(
      activePowerW: _toDoubleOrNull(json['active_power_w']) ?? 0.0,
      apparentPowerVa: _toDoubleOrNull(json['apparent_power_va']) ?? 0.0,
      reactivePowerVar: _toDoubleOrNull(json['reactive_power_var']),
      currentRmsA: _toDoubleOrNull(json['current_rms_a']) ?? 0.0,
      powerFactor: _toDoubleOrNull(json['power_factor']) ?? 0.0,
      displacementPf: _toDoubleOrNull(json['displacement_pf']),
      crestFactor: _toDoubleOrNull(json['crest_factor']),
      thdIPercent: _toDoubleOrNull(json['thd_i_percent']),
      neutralFactorKn: _toDoubleOrNull(json['neutral_factor_kn']),
      harmonicsIPercent: Map<String, double>.unmodifiable(harmonics),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixtureLoadState &&
          runtimeType == other.runtimeType &&
          activePowerW == other.activePowerW &&
          apparentPowerVa == other.apparentPowerVa &&
          reactivePowerVar == other.reactivePowerVar &&
          currentRmsA == other.currentRmsA &&
          powerFactor == other.powerFactor &&
          displacementPf == other.displacementPf &&
          crestFactor == other.crestFactor &&
          thdIPercent == other.thdIPercent &&
          neutralFactorKn == other.neutralFactorKn &&
          _mapEquals(harmonicsIPercent, other.harmonicsIPercent);

  @override
  int get hashCode => Object.hash(
    activePowerW,
    apparentPowerVa,
    reactivePowerVar,
    currentRmsA,
    powerFactor,
    displacementPf,
    crestFactor,
    thdIPercent,
    neutralFactorKn,
    Object.hashAllUnordered(
      harmonicsIPercent.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// Audit metadata describing the supply conditions during steady-state capture.
class FixtureStateSupplyContext {
  /// UTC timestamp when the measurement was recorded.
  final DateTime recordedAt;
  final String? location;
  final String? logger;
  final double? measuredVoltageV;
  final double? backgroundThdVPercent;
  final int fixtureQuantityAveraged;
  final String? notes;

  const FixtureStateSupplyContext({
    required this.recordedAt,
    this.location,
    this.logger,
    this.measuredVoltageV,
    this.backgroundThdVPercent,
    this.fixtureQuantityAveraged = 1,
    this.notes,
  });

  FixtureStateSupplyContext copyWith({
    DateTime? recordedAt,
    String? location,
    String? logger,
    double? measuredVoltageV,
    double? backgroundThdVPercent,
    int? fixtureQuantityAveraged,
    String? notes,
  }) {
    return FixtureStateSupplyContext(
      recordedAt: recordedAt ?? this.recordedAt,
      location: location ?? this.location,
      logger: logger ?? this.logger,
      measuredVoltageV: measuredVoltageV ?? this.measuredVoltageV,
      backgroundThdVPercent:
          backgroundThdVPercent ?? this.backgroundThdVPercent,
      fixtureQuantityAveraged:
          fixtureQuantityAveraged ?? this.fixtureQuantityAveraged,
      notes: notes ?? this.notes,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'recorded_at': recordedAt.toUtc().toIso8601String(),
      if (location != null) 'location': location,
      if (logger != null) 'logger': logger,
      if (measuredVoltageV != null) 'measured_voltage_v': measuredVoltageV,
      if (backgroundThdVPercent != null)
        'background_thd_v_percent': backgroundThdVPercent,
      'fixture_quantity_averaged': fixtureQuantityAveraged,
      if (notes != null) 'notes': notes,
    };
  }

  factory FixtureStateSupplyContext.fromJson(Map<String, dynamic> json) {
    final rawRecordedAt = json['recorded_at'] as String?;
    return FixtureStateSupplyContext(
      recordedAt: rawRecordedAt != null
          ? (DateTime.tryParse(rawRecordedAt)?.toUtc() ?? DateTime.now().toUtc())
          : DateTime.now().toUtc(),
      location: _trimOrNull(json['location'] as String?),
      logger: _trimOrNull(json['logger'] as String?),
      measuredVoltageV: _toDoubleOrNull(json['measured_voltage_v']),
      backgroundThdVPercent: _toDoubleOrNull(json['background_thd_v_percent']),
      fixtureQuantityAveraged:
          _toIntOrNull(json['fixture_quantity_averaged']) ?? 1,
      notes: _trimOrNull(json['notes'] as String?),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixtureStateSupplyContext &&
          runtimeType == other.runtimeType &&
          recordedAt.toUtc() == other.recordedAt.toUtc() &&
          location == other.location &&
          logger == other.logger &&
          measuredVoltageV == other.measuredVoltageV &&
          backgroundThdVPercent == other.backgroundThdVPercent &&
          fixtureQuantityAveraged == other.fixtureQuantityAveraged &&
          notes == other.notes;

  @override
  int get hashCode => Object.hash(
    recordedAt.toUtc(),
    location,
    logger,
    measuredVoltageV,
    backgroundThdVPercent,
    fixtureQuantityAveraged,
    notes,
  );
}

/// Steady-state load and harmonic telemetry block (`fixture_states` table).
class FixtureStateTelemetry {
  final FixtureStateSupplyContext supplyContext;
  final FixtureLoadState? standby;
  final FixtureLoadState? midLoad;
  final FixtureLoadState fullLoad;
  final DateTime updatedAt;

  const FixtureStateTelemetry({
    required this.supplyContext,
    this.standby,
    this.midLoad,
    required this.fullLoad,
    required this.updatedAt,
  });

  FixtureStateTelemetry copyWith({
    FixtureStateSupplyContext? supplyContext,
    FixtureLoadState? standby,
    FixtureLoadState? midLoad,
    FixtureLoadState? fullLoad,
    DateTime? updatedAt,
    bool clearStandby = false,
    bool clearMidLoad = false,
  }) {
    return FixtureStateTelemetry(
      supplyContext: supplyContext ?? this.supplyContext,
      standby: clearStandby ? null : (standby ?? this.standby),
      midLoad: clearMidLoad ? null : (midLoad ?? this.midLoad),
      fullLoad: fullLoad ?? this.fullLoad,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'supply_context': supplyContext.toJson(),
      if (standby != null) 'standby': standby!.toJson(),
      if (midLoad != null) 'mid_load': midLoad!.toJson(),
      'full_load': fullLoad.toJson(),
    };
  }

  factory FixtureStateTelemetry.fromJson(
    Map<String, dynamic> json, {
    DateTime? updatedAt,
  }) {
    final supplyMap = json['supply_context'];
    final fullMap = json['full_load'];
    if (fullMap is! Map<String, dynamic>) {
      throw const FormatException('states.full_load object is required');
    }
    final standbyMap = json['standby'];
    final midMap = json['mid_load'];
    final supplyContext = supplyMap is Map<String, dynamic>
        ? FixtureStateSupplyContext.fromJson(supplyMap)
        : FixtureStateSupplyContext(recordedAt: DateTime.now().toUtc());

    return FixtureStateTelemetry(
      supplyContext: supplyContext,
      standby: standbyMap is Map<String, dynamic>
          ? FixtureLoadState.fromJson(standbyMap)
          : null,
      midLoad: midMap is Map<String, dynamic>
          ? FixtureLoadState.fromJson(midMap)
          : null,
      fullLoad: FixtureLoadState.fromJson(fullMap),
      updatedAt: (updatedAt ?? supplyContext.recordedAt).toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixtureStateTelemetry &&
          runtimeType == other.runtimeType &&
          supplyContext == other.supplyContext &&
          standby == other.standby &&
          midLoad == other.midLoad &&
          fullLoad == other.fullLoad;

  @override
  int get hashCode => Object.hash(supplyContext, standby, midLoad, fullLoad);
}

/// Audit metadata describing the supply conditions during an inrush capture.
class FixtureInrushSupplyContext {
  /// UTC timestamp when the inrush measurement was recorded.
  final DateTime recordedAt;
  final String? location;
  final String? logger;
  final double? measuredVoltageV;
  final double? sourceImpedanceZsOhm;
  final bool coldStartVerified;
  final int fixtureQuantityAveraged;
  final String? notes;

  const FixtureInrushSupplyContext({
    required this.recordedAt,
    this.location,
    this.logger,
    this.measuredVoltageV,
    this.sourceImpedanceZsOhm,
    this.coldStartVerified = false,
    this.fixtureQuantityAveraged = 1,
    this.notes,
  });

  FixtureInrushSupplyContext copyWith({
    DateTime? recordedAt,
    String? location,
    String? logger,
    double? measuredVoltageV,
    double? sourceImpedanceZsOhm,
    bool? coldStartVerified,
    int? fixtureQuantityAveraged,
    String? notes,
  }) {
    return FixtureInrushSupplyContext(
      recordedAt: recordedAt ?? this.recordedAt,
      location: location ?? this.location,
      logger: logger ?? this.logger,
      measuredVoltageV: measuredVoltageV ?? this.measuredVoltageV,
      sourceImpedanceZsOhm: sourceImpedanceZsOhm ?? this.sourceImpedanceZsOhm,
      coldStartVerified: coldStartVerified ?? this.coldStartVerified,
      fixtureQuantityAveraged:
          fixtureQuantityAveraged ?? this.fixtureQuantityAveraged,
      notes: notes ?? this.notes,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'recorded_at': recordedAt.toUtc().toIso8601String(),
      if (location != null) 'location': location,
      if (logger != null) 'logger': logger,
      if (measuredVoltageV != null) 'measured_voltage_v': measuredVoltageV,
      if (sourceImpedanceZsOhm != null)
        'source_impedance_zs_ohm': sourceImpedanceZsOhm,
      'cold_start_verified': coldStartVerified,
      'fixture_quantity_averaged': fixtureQuantityAveraged,
      if (notes != null) 'notes': notes,
    };
  }

  factory FixtureInrushSupplyContext.fromJson(Map<String, dynamic> json) {
    final rawRecordedAt = json['recorded_at'] as String?;
    return FixtureInrushSupplyContext(
      recordedAt: rawRecordedAt != null
          ? (DateTime.tryParse(rawRecordedAt)?.toUtc() ?? DateTime.now().toUtc())
          : DateTime.now().toUtc(),
      location: _trimOrNull(json['location'] as String?),
      logger: _trimOrNull(json['logger'] as String?),
      measuredVoltageV: _toDoubleOrNull(json['measured_voltage_v']),
      sourceImpedanceZsOhm: _toDoubleOrNull(json['source_impedance_zs_ohm']),
      coldStartVerified: json['cold_start_verified'] == true,
      fixtureQuantityAveraged:
          _toIntOrNull(json['fixture_quantity_averaged']) ?? 1,
      notes: _trimOrNull(json['notes'] as String?),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixtureInrushSupplyContext &&
          runtimeType == other.runtimeType &&
          recordedAt.toUtc() == other.recordedAt.toUtc() &&
          location == other.location &&
          logger == other.logger &&
          measuredVoltageV == other.measuredVoltageV &&
          sourceImpedanceZsOhm == other.sourceImpedanceZsOhm &&
          coldStartVerified == other.coldStartVerified &&
          fixtureQuantityAveraged == other.fixtureQuantityAveraged &&
          notes == other.notes;

  @override
  int get hashCode => Object.hash(
    recordedAt.toUtc(),
    location,
    logger,
    measuredVoltageV,
    sourceImpedanceZsOhm,
    coldStartVerified,
    fixtureQuantityAveraged,
    notes,
  );
}

/// Cold-start inrush telemetry block (`fixture_inrush` table).
class FixtureInrushTelemetry {
  final FixtureInrushSupplyContext supplyContext;
  final double iPeakA;
  final double iRmsHalfCycleA;
  final double pulseWidthT50Ms;
  final double i2t100msA2s;

  /// Optional 50-point waveform envelope (`1 ms` peak steps from `0..49 ms`),
  /// serialized as `envelope_50ms_a` in `.fixture.json` and `envelope_50ms_json`
  /// in SQLite.
  final List<double>? envelope50msA;
  final DateTime updatedAt;

  const FixtureInrushTelemetry({
    required this.supplyContext,
    required this.iPeakA,
    required this.iRmsHalfCycleA,
    required this.pulseWidthT50Ms,
    required this.i2t100msA2s,
    this.envelope50msA,
    required this.updatedAt,
  });

  bool get hasEnvelope50ms =>
      envelope50msA != null && envelope50msA!.isNotEmpty;

  FixtureInrushTelemetry copyWith({
    FixtureInrushSupplyContext? supplyContext,
    double? iPeakA,
    double? iRmsHalfCycleA,
    double? pulseWidthT50Ms,
    double? i2t100msA2s,
    List<double>? envelope50msA,
    DateTime? updatedAt,
    bool clearEnvelope50ms = false,
  }) {
    return FixtureInrushTelemetry(
      supplyContext: supplyContext ?? this.supplyContext,
      iPeakA: iPeakA ?? this.iPeakA,
      iRmsHalfCycleA: iRmsHalfCycleA ?? this.iRmsHalfCycleA,
      pulseWidthT50Ms: pulseWidthT50Ms ?? this.pulseWidthT50Ms,
      i2t100msA2s: i2t100msA2s ?? this.i2t100msA2s,
      envelope50msA:
          clearEnvelope50ms ? null : (envelope50msA ?? this.envelope50msA),
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'supply_context': supplyContext.toJson(),
      'i_peak_a': iPeakA,
      'i_rms_half_cycle_a': iRmsHalfCycleA,
      'pulse_width_t50_ms': pulseWidthT50Ms,
      'i2t_100ms_a2s': i2t100msA2s,
      if (envelope50msA != null)
        'envelope_50ms_a': List<double>.of(envelope50msA!),
    };
  }

  factory FixtureInrushTelemetry.fromJson(
    Map<String, dynamic> json, {
    DateTime? updatedAt,
  }) {
    final supplyMap = json['supply_context'];
    final supplyContext = supplyMap is Map<String, dynamic>
        ? FixtureInrushSupplyContext.fromJson(supplyMap)
        : FixtureInrushSupplyContext(recordedAt: DateTime.now().toUtc());

    List<double>? envelope;
    final rawEnvelope = json['envelope_50ms_a'] ?? json['envelope_50ms_json'];
    if (rawEnvelope is List) {
      envelope = List<double>.unmodifiable(
        rawEnvelope.map((e) => _toDoubleOrNull(e) ?? 0.0),
      );
    }

    return FixtureInrushTelemetry(
      supplyContext: supplyContext,
      iPeakA: _toDoubleOrNull(json['i_peak_a']) ?? 0.0,
      iRmsHalfCycleA: _toDoubleOrNull(json['i_rms_half_cycle_a']) ?? 0.0,
      pulseWidthT50Ms: _toDoubleOrNull(json['pulse_width_t50_ms']) ?? 0.0,
      i2t100msA2s: _toDoubleOrNull(json['i2t_100ms_a2s']) ?? 0.0,
      envelope50msA: envelope,
      updatedAt: (updatedAt ?? supplyContext.recordedAt).toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixtureInrushTelemetry &&
          runtimeType == other.runtimeType &&
          supplyContext == other.supplyContext &&
          iPeakA == other.iPeakA &&
          iRmsHalfCycleA == other.iRmsHalfCycleA &&
          pulseWidthT50Ms == other.pulseWidthT50Ms &&
          i2t100msA2s == other.i2t100msA2s &&
          _nullableListEquals(envelope50msA, other.envelope50msA);

  @override
  int get hashCode => Object.hash(
    supplyContext,
    iPeakA,
    iRmsHalfCycleA,
    pulseWidthT50Ms,
    i2t100msA2s,
    envelope50msA == null ? null : Object.hashAll(envelope50msA!),
  );
}

/// Complete fixture electrical profile combining top-level fixture metadata
/// with optional steady-state ([states]) and cold-start inrush ([inrush]) blocks.
class FixturePowerRecord {
  /// Normalized lowercase band-scoped slug (e.g. `etc-colorsource-spot-v-rgbil-230v`).
  final String id;
  final String manufacturer;
  final String model;
  final String mode;
  final String category;
  final VoltageBand voltageBand;
  final double nominalVoltageV;
  final double nominalFrequencyHz;
  final List<String> tags;
  final DateTime createdAt;
  final DateTime updatedAt;
  final FixtureStateTelemetry? states;
  final FixtureInrushTelemetry? inrush;

  const FixturePowerRecord({
    required this.id,
    required this.manufacturer,
    required this.model,
    required this.mode,
    required this.category,
    required this.voltageBand,
    required this.nominalVoltageV,
    this.nominalFrequencyHz = 50.0,
    this.tags = const [],
    required this.createdAt,
    required this.updatedAt,
    this.states,
    this.inrush,
  });

  bool get hasStates => states != null;
  bool get hasInrush => inrush != null;
  bool get isComplete => hasStates && hasInrush;
  bool get isPartial => !isComplete;

  FixturePowerRecord copyWith({
    String? id,
    String? manufacturer,
    String? model,
    String? mode,
    String? category,
    VoltageBand? voltageBand,
    double? nominalVoltageV,
    double? nominalFrequencyHz,
    List<String>? tags,
    DateTime? createdAt,
    DateTime? updatedAt,
    FixtureStateTelemetry? states,
    FixtureInrushTelemetry? inrush,
    bool clearStates = false,
    bool clearInrush = false,
  }) {
    return FixturePowerRecord(
      id: id ?? this.id,
      manufacturer: manufacturer ?? this.manufacturer,
      model: model ?? this.model,
      mode: mode ?? this.mode,
      category: category ?? this.category,
      voltageBand: voltageBand ?? this.voltageBand,
      nominalVoltageV: nominalVoltageV ?? this.nominalVoltageV,
      nominalFrequencyHz: nominalFrequencyHz ?? this.nominalFrequencyHz,
      tags: tags ?? this.tags,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      states: clearStates ? null : (states ?? this.states),
      inrush: clearInrush ? null : (inrush ?? this.inrush),
    );
  }

  @override
  String toString() =>
      'FixturePowerRecord(id: $id, $manufacturer $model [$mode], '
      'band: ${voltageBand.key}, states: $hasStates, inrush: $hasInrush)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FixturePowerRecord &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          manufacturer == other.manufacturer &&
          model == other.model &&
          mode == other.mode &&
          category == other.category &&
          voltageBand == other.voltageBand &&
          nominalVoltageV == other.nominalVoltageV &&
          nominalFrequencyHz == other.nominalFrequencyHz &&
          _listEquals(tags, other.tags) &&
          states == other.states &&
          inrush == other.inrush;

  @override
  int get hashCode => Object.hash(
    id,
    manufacturer,
    model,
    mode,
    category,
    voltageBand,
    nominalVoltageV,
    nominalFrequencyHz,
    Object.hashAll(tags),
    states,
    inrush,
  );
}

/// Multi-fixture interchange pack (`.fixturepack.json`, `schema_version: "1.2"`).
class FixturePowerPack {
  final String schemaVersion;
  final String? packName;
  final DateTime? exportedAt;
  final List<FixturePowerRecord> fixtures;

  const FixturePowerPack({
    this.schemaVersion = '1.2',
    this.packName,
    this.exportedAt,
    required this.fixtures,
  });
}

/// Classification of an incoming fixture record against the local database.
enum FixtureImportStatus {
  /// Fixture ID does not exist locally and can be inserted directly.
  newFixture,

  /// Same fixture ID and same [VoltageBand]; incoming supplies missing
  /// `states` or `inrush` block(s) with no overlapping telemetry conflict.
  mergeMissingBlock,

  /// Same fixture ID and same [VoltageBand], with overlapping telemetry block(s)
  /// requiring explicit conflict resolution.
  conflict,

  /// Same fixture ID exists locally under a **different** [VoltageBand].
  /// Telemetry block merging is blocked; import as a band-scoped variant or skip.
  voltageBandMismatch,
}

/// Resolution strategy chosen for an incoming fixture during import.
enum FixtureConflictResolution {
  /// Merge only missing telemetry blocks into the existing same-band fixture
  /// (or insert if new).
  mergeMissingBlocks,

  /// Overwrite existing metadata and any incoming telemetry blocks.
  overwriteWithIncoming,

  /// Keep the existing local fixture untouched and skip the incoming record.
  keepLocal,

  /// Import the incoming record as a separate variant by appending a suffix
  /// to `id` and `mode`.
  importAsVariant,
}

/// Caller/user decision for a single fixture ID during batch import.
class FixtureImportDecision {
  final FixtureConflictResolution resolution;

  /// Optional suffix appended to `id` and `mode` when
  /// [resolution] is [FixtureConflictResolution.importAsVariant].
  final String? variantSuffix;

  const FixtureImportDecision({
    required this.resolution,
    this.variantSuffix,
  });
}

/// Dry-run analysis for a single incoming fixture record.
class FixtureImportItemAnalysis {
  final FixturePowerRecord incoming;
  final FixturePowerRecord? existing;
  final FixtureImportStatus status;
  final bool statesConflict;
  final bool inrushConflict;
  final bool canFillMissingStates;
  final bool canFillMissingInrush;
  final String? message;

  const FixtureImportItemAnalysis({
    required this.incoming,
    this.existing,
    required this.status,
    required this.statesConflict,
    required this.inrushConflict,
    required this.canFillMissingStates,
    required this.canFillMissingInrush,
    this.message,
  });
}

/// Dry-run analysis of a `.fixture.json` or `.fixturepack.json` import batch.
class FixtureImportAnalysis {
  final List<FixtureImportItemAnalysis> items;

  const FixtureImportAnalysis({required this.items});

  List<FixtureImportItemAnalysis> get newItems => items
      .where((i) => i.status == FixtureImportStatus.newFixture)
      .toList(growable: false);

  List<FixtureImportItemAnalysis> get mergeableItems => items
      .where((i) => i.status == FixtureImportStatus.mergeMissingBlock)
      .toList(growable: false);

  List<FixtureImportItemAnalysis> get conflictItems => items
      .where((i) => i.status == FixtureImportStatus.conflict)
      .toList(growable: false);

  List<FixtureImportItemAnalysis> get voltageMismatchItems => items
      .where((i) => i.status == FixtureImportStatus.voltageBandMismatch)
      .toList(growable: false);

  bool get hasConflicts => conflictItems.isNotEmpty;
  bool get hasVoltageMismatches => voltageMismatchItems.isNotEmpty;
}

/// Summary counts returned after committing an atomic fixture import batch.
class FixtureImportSummary {
  final int insertedCount;
  final int mergedCount;
  final int overwrittenCount;
  final int variantCount;
  final int skippedCount;

  const FixtureImportSummary({
    required this.insertedCount,
    required this.mergedCount,
    required this.overwrittenCount,
    required this.variantCount,
    required this.skippedCount,
  });

  int get totalWritten =>
      insertedCount + mergedCount + overwrittenCount + variantCount;
}

double? _toDoubleOrNull(Object? value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

int? _toIntOrNull(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

String? _trimOrNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _nullableListEquals<T>(List<T>? a, List<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return _listEquals(a, b);
}

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) return false;
  }
  return true;
}
