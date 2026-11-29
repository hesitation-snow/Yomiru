class LKReadingSnapshot {
  final int bookId;
  final int volumeId;
  final int chapterId;
  final int progressPercent;
  final int readDurationSeconds;
  final DateTime startedAt;

  const LKReadingSnapshot({
    required this.bookId,
    required this.volumeId,
    required this.chapterId,
    required this.progressPercent,
    required this.readDurationSeconds,
    required this.startedAt,
  });
}

class LKReadingSession {
  LKReadingSession({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static final shared = LKReadingSession();
  final DateTime Function() _now;
  int accountId = 0;
  int accountRevision = 0;
  int generation = 0;
  int reportedSeconds = 0;

  int _bookId = 0;
  int _volumeId = 0;
  int _chapterId = 0;
  int _progressPercent = 0;
  DateTime? _startedAt;
  DateTime? _activeSince;
  Duration _activeDuration = Duration.zero;

  void reset() {
    generation++;
    reportedSeconds = 0;
    accountId = 0;
    accountRevision = 0;
    _startedAt = null;
    _activeSince = null;
    _activeDuration = Duration.zero;
  }

  void begin({
    required int bookId,
    required int volumeId,
    required int chapterId,
    int accountId = 0,
    int accountRevision = 0,
  }) {
    if (_bookId == bookId &&
        _chapterId == chapterId &&
        _startedAt != null &&
        this.accountId == accountId &&
        this.accountRevision == accountRevision) {
      resume();
      return;
    }
    this.accountId = accountId;
    this.accountRevision = accountRevision;
    generation++;
    reportedSeconds = 0;
    _bookId = bookId;
    _volumeId = volumeId;
    _chapterId = chapterId;
    _progressPercent = 0;
    _startedAt = _now();
    _activeSince = _startedAt;
    _activeDuration = Duration.zero;
  }

  void pause() {
    final activeSince = _activeSince;
    if (activeSince == null) return;
    _activeDuration += _now().difference(activeSince);
    _activeSince = null;
  }

  void resume() {
    if (_startedAt == null || _activeSince != null) return;
    _activeSince = _now();
  }

  void update({required int volumeId, required double progress}) {
    if (_startedAt == null) return;
    if (volumeId > 0) _volumeId = volumeId;
    final value = (progress * 100).round().clamp(0, 100);
    if (value > _progressPercent) _progressPercent = value;
  }

  LKReadingSnapshot? snapshot() {
    final startedAt = _startedAt;
    if (startedAt == null || _bookId <= 0 || _chapterId <= 0) return null;
    var activeDuration = _activeDuration;
    final activeSince = _activeSince;
    if (activeSince != null) {
      activeDuration += _now().difference(activeSince);
    }
    return LKReadingSnapshot(
      bookId: _bookId,
      volumeId: _volumeId,
      chapterId: _chapterId,
      progressPercent: _progressPercent,
      readDurationSeconds: activeDuration.inSeconds.clamp(0, 86400),
      startedAt: startedAt,
    );
  }
}
