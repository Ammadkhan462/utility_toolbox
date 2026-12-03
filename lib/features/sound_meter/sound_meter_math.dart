/// Pure maths for the Sound Meter (no Flutter imports, unit tested).
///
/// The native side (SoundMeterChannel.kt) sends one level per 100 ms block in
/// dBFS: 20·log10(rms / 32767), floored at [dbfsFloor]. Everything here works
/// on dBFS and only adds the calibration offset for display, so changing the
/// calibration instantly re-labels the gauge, the stats and the graph.
library;

import 'dart:math' as math;

/// Largest PCM16 sample value.
const double pcmFullScale = 32767;

/// What the native side reports for exact digital silence (rms == 0).
const double dbfsFloor = -100;

/// Maps dBFS to an approximate sound pressure level. A phone microphone
/// clips around 90–100 dB SPL, so 0 dBFS ≈ 90 dB makes a quiet room read
/// about 30–40 dB on most phones.
const double defaultCalibrationOffset = 90;

/// How far the user's own calibration may move the reading.
const double maxUserOffset = 20;

/// Visible range of the gauge, graph and reference band.
const double gaugeMinDb = 20;
const double gaugeMaxDb = 120;

/// Readings per second (the native block is 100 ms).
const int readingsPerSecond = 10;

/// The graph shows this many seconds.
const int historySeconds = 30;

/// RMS of PCM16 [samples] with the DC offset removed.
double rmsOf(List<int> samples) {
  if (samples.isEmpty) return 0;
  var sum = 0.0;
  for (final s in samples) {
    sum += s;
  }
  final mean = sum / samples.length;
  var energy = 0.0;
  for (final s in samples) {
    final d = s - mean;
    energy += d * d;
  }
  return math.sqrt(energy / samples.length);
}

/// Level of an RMS value in dBFS (0 = full scale), never below [dbfsFloor].
double dbfsFromRms(double rms) {
  if (rms <= 0 || rms.isNaN) return dbfsFloor;
  final db = 20 * math.log(rms / pcmFullScale) / math.ln10;
  return math.max(dbfsFloor, db);
}

double clampUserOffset(double offset) =>
    offset.isNaN ? 0 : offset.clamp(-maxUserOffset, maxUserOffset).toDouble();

/// Approximate dB SPL shown to the user. Never negative.
double splFromDbfs(double dbfs, {double userOffset = 0}) =>
    math.max(0, dbfs + defaultCalibrationOffset + clampUserOffset(userOffset));

/// True for blocks that are exactly zero: a real microphone always has some
/// noise, so this means the OS is feeding silence (usually because another
/// app, such as a call, is using the mic).
bool isDigitalSilence(double dbfs) => dbfs <= dbfsFloor + 0.5;

/// 0..1 position of [db] on the gauge.
double gaugeFraction(double db) => ((db - gaugeMinDb) / (gaugeMaxDb - gaugeMinDb)).clamp(0.0, 1.0).toDouble();

/// Running minimum, maximum and energy average (Leq) of levels in dB.
///
/// Sound levels are logarithmic, so the average is taken over energy
/// (10^(L/10)) rather than over the dB numbers: a few loud moments raise the
/// average the way they do on a real meter.
class LevelStats {
  double? _min;
  double? _max;
  double _energy = 0; // sum of 10^(L/10), relative to [_ref]
  double? _ref;
  int _count = 0;

  double? get min => _min;
  double? get max => _max;
  int get count => _count;

  /// Energy-averaged level, or null before the first reading.
  double? get average {
    final ref = _ref;
    if (_count == 0 || ref == null) return null;
    return ref + 10 * math.log(_energy / _count) / math.ln10;
  }

  void add(double db) {
    if (db.isNaN || db.isInfinite) return;
    _min = _min == null ? db : math.min(_min!, db);
    _max = _max == null ? db : math.max(_max!, db);
    // Sum relative to the first reading so 10^(L/10) never overflows.
    final ref = _ref ??= db;
    _energy += math.pow(10, (db - ref) / 10).toDouble();
    _count++;
  }

  void reset() {
    _min = null;
    _max = null;
    _energy = 0;
    _ref = null;
    _count = 0;
  }
}

/// Fixed-size buffer of the most recent levels (oldest first).
class LevelHistory {
  LevelHistory({this.capacity = historySeconds * readingsPerSecond}) : assert(capacity > 0);

  final int capacity;
  final List<double> _data = [];
  int _start = 0;

  int get length => _data.length;
  bool get isEmpty => _data.isEmpty;

  void add(double value) {
    if (_data.length < capacity) {
      _data.add(value);
    } else {
      _data[_start] = value;
      _start = (_start + 1) % capacity;
    }
  }

  /// The value [i] places after the oldest one.
  double operator [](int i) => _data[(_start + i) % _data.length];

  List<double> toList() => [for (var i = 0; i < _data.length; i++) this[i]];

  void clear() {
    _data.clear();
    _start = 0;
  }
}

/// How loud a level is, in words people understand.
enum NoiseBand { faint, quiet, moderate, loud, veryLoud, harmful }

NoiseBand bandFor(double db) {
  if (db < 30) return NoiseBand.faint;
  if (db < 50) return NoiseBand.quiet;
  if (db < 70) return NoiseBand.moderate;
  if (db < 85) return NoiseBand.loud;
  if (db < 100) return NoiseBand.veryLoud;
  return NoiseBand.harmful;
}

/// Everyday sounds for the reference scale, quietest first.
enum SoundReference {
  whisper(30),
  conversation(60),
  traffic(80),
  concert(110);

  const SoundReference(this.db);

  final double db;
}

/// The reference sound closest to [db].
SoundReference nearestReference(double db) {
  var best = SoundReference.values.first;
  for (final r in SoundReference.values) {
    if ((r.db - db).abs() < (best.db - db).abs()) best = r;
  }
  return best;
}

/// State of one metering session, fed with raw dBFS blocks.
///
/// Skips the first blocks after every (re)start, which on many phones are
/// zeros or a click while the recorder settles, and keeps digital silence out
/// of the stats so a blocked mic doesn't drag the minimum to zero.
class SoundMeterModel {
  SoundMeterModel({this.warmupBlocks = 3, this.silenceBlocks = 30});

  /// Blocks ignored after each start.
  final int warmupBlocks;

  /// Consecutive silent blocks before [micSilent] turns on (3 s).
  final int silenceBlocks;

  final stats = LevelStats(); // in dBFS
  final history = LevelHistory(); // in dBFS

  double userOffset = 0;
  double? _current; // dBFS
  int _warmup = 0;
  int _silentRun = 0;

  /// The latest level in dB SPL (estimate), or null before the first one.
  double? get current => _toSpl(_current);
  double? get min => _toSpl(stats.min);
  double? get max => _toSpl(stats.max);
  double? get average => _toSpl(stats.average);

  /// The microphone has delivered nothing but zeros for a while.
  bool get micSilent => _silentRun >= silenceBlocks;

  double? _toSpl(double? dbfs) => dbfs == null ? null : splFromDbfs(dbfs, userOffset: userOffset);

  /// History value [i] (oldest first) in dB SPL.
  double historySpl(int i) => splFromDbfs(history[i], userOffset: userOffset);

  /// Call when the microphone (re)starts.
  void restart() {
    _warmup = warmupBlocks;
    _silentRun = 0;
  }

  /// Clears min/avg/max and the graph.
  void reset() {
    stats.reset();
    history.clear();
    _current = null;
  }

  /// Adds one block. Returns false when it was ignored.
  bool add(double dbfs) {
    if (dbfs.isNaN) return false;
    if (_warmup > 0) {
      _warmup--;
      return false;
    }
    if (isDigitalSilence(dbfs)) {
      _silentRun++;
      return false;
    }
    _silentRun = 0;
    _current = dbfs;
    stats.add(dbfs);
    history.add(dbfs);
    return true;
  }
}
