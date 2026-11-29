import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class Crc32 {
  static final Uint32List _table = _buildTable();

  static Uint32List _buildTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c;
    }
    return table;
  }

  static int update(int crc, List<int> bytes) {
    for (var i = 0; i < bytes.length; i++) {
      crc = _table[(crc ^ bytes[i]) & 0xFF] ^ (crc >>> 8);
    }
    return crc;
  }

  static int compute(List<int> bytes) => update(0xFFFFFFFF, bytes) ^ 0xFFFFFFFF;
}

class _ZipEntryMeta {
  final String name;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int method;
  final int modTime;
  final int modDate;
  final bool isUtf8;

  _ZipEntryMeta({
    required this.name,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.method,
    required this.modTime,
    required this.modDate,
    required this.isUtf8,
  });
}

class EpubZipWriter {
  final RandomAccessFile _raf;
  final List<_ZipEntryMeta> _entries = [];
  bool _closed = false;
  int _currentOffset = 0;

  EpubZipWriter._(this._raf);

  static Future<EpubZipWriter> open(File targetFile) async {
    if (await targetFile.exists()) {
      await targetFile.delete();
    } else {
      await targetFile.parent.create(recursive: true);
    }
    final raf = await targetFile.open(mode: FileMode.write);
    final writer = EpubZipWriter._(raf);
    await writer._writeMimetypeEntry();
    return writer;
  }

  static (int time, int date) _dosDateTime(DateTime dt) {
    final time = (dt.hour << 11) | (dt.minute << 5) | (dt.second ~/ 2);
    final date = ((dt.year - 1980) << 9) | (dt.month << 5) | dt.day;
    return (time & 0xFFFF, date & 0xFFFF);
  }

  Future<void> _writeMimetypeEntry() async {
    final nameBytes = ascii.encode('mimetype');
    final contentBytes = ascii.encode('application/epub+zip');
    final crc = Crc32.compute(contentBytes);
    final (dosTime, dosDate) = _dosDateTime(DateTime.now());

    final header = ByteData(30);
    header.setUint32(0, 0x04034b50, Endian.little);
    header.setUint16(4, 10, Endian.little);
    header.setUint16(6, 0, Endian.little);
    header.setUint16(8, 0, Endian.little);
    header.setUint16(10, dosTime, Endian.little);
    header.setUint16(12, dosDate, Endian.little);
    header.setUint32(14, crc, Endian.little);
    header.setUint32(18, contentBytes.length, Endian.little);
    header.setUint32(22, contentBytes.length, Endian.little);
    header.setUint16(26, nameBytes.length, Endian.little);
    header.setUint16(28, 0, Endian.little);

    await _raf.writeFrom(header.buffer.asUint8List());
    await _raf.writeFrom(nameBytes);
    await _raf.writeFrom(contentBytes);

    _entries.add(_ZipEntryMeta(
      name: 'mimetype',
      crc32: crc,
      compressedSize: contentBytes.length,
      uncompressedSize: contentBytes.length,
      localHeaderOffset: 0,
      method: 0,
      modTime: dosTime,
      modDate: dosDate,
      isUtf8: false,
    ));

    _currentOffset = 30 + nameBytes.length + contentBytes.length;
  }

  Future<void> addBytes(
    String entryName,
    List<int> uncompressedBytes, {
    bool compress = true,
  }) async {
    _checkOpen();
    final cleanName =
        entryName.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
    if (cleanName.isEmpty || cleanName == 'mimetype') return;

    final nameBytes = utf8.encode(cleanName);
    final crc = Crc32.compute(uncompressedBytes);
    final (dosTime, dosDate) = _dosDateTime(DateTime.now());

    List<int> payload = uncompressedBytes;
    var method = 0;

    if (compress && uncompressedBytes.isNotEmpty) {
      final deflated = ZLibCodec(raw: true).encode(uncompressedBytes);
      if (deflated.length < uncompressedBytes.length) {
        payload = deflated;
        method = 8;
      }
    }

    final localOffset = _currentOffset;
    final header = ByteData(30);
    header.setUint32(0, 0x04034b50, Endian.little);
    header.setUint16(4, 20, Endian.little);
    header.setUint16(6, 1 << 11, Endian.little);
    header.setUint16(8, method, Endian.little);
    header.setUint16(10, dosTime, Endian.little);
    header.setUint16(12, dosDate, Endian.little);
    header.setUint32(14, crc, Endian.little);
    header.setUint32(18, payload.length, Endian.little);
    header.setUint32(22, uncompressedBytes.length, Endian.little);
    header.setUint16(26, nameBytes.length, Endian.little);
    header.setUint16(28, 0, Endian.little);

    await _raf.writeFrom(header.buffer.asUint8List());
    await _raf.writeFrom(nameBytes);
    if (payload.isNotEmpty) {
      await _raf.writeFrom(payload);
    }

    _entries.add(_ZipEntryMeta(
      name: cleanName,
      crc32: crc,
      compressedSize: payload.length,
      uncompressedSize: uncompressedBytes.length,
      localHeaderOffset: localOffset,
      method: method,
      modTime: dosTime,
      modDate: dosDate,
      isUtf8: true,
    ));

    _currentOffset += 30 + nameBytes.length + payload.length;
  }

  Future<void> addFile(
    String entryName,
    File sourceFile, {
    bool compress = true,
  }) async {
    _checkOpen();
    if (compress) {
      final bytes = await sourceFile.readAsBytes();
      await addBytes(entryName, bytes, compress: true);
      return;
    }

    final cleanName =
        entryName.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
    if (cleanName.isEmpty || cleanName == 'mimetype') return;

    final nameBytes = utf8.encode(cleanName);
    final (dosTime, dosDate) = _dosDateTime(DateTime.now());
    final localOffset = _currentOffset;

    final header = ByteData(30);
    header.setUint32(0, 0x04034b50, Endian.little);
    header.setUint16(4, 20, Endian.little);
    header.setUint16(6, 1 << 11, Endian.little);
    header.setUint16(8, 0, Endian.little);
    header.setUint16(10, dosTime, Endian.little);
    header.setUint16(12, dosDate, Endian.little);
    header.setUint32(14, 0, Endian.little);
    header.setUint32(18, 0, Endian.little);
    header.setUint32(22, 0, Endian.little);
    header.setUint16(26, nameBytes.length, Endian.little);
    header.setUint16(28, 0, Endian.little);

    await _raf.writeFrom(header.buffer.asUint8List());
    await _raf.writeFrom(nameBytes);

    var runningCrc = 0xFFFFFFFF;
    var totalBytes = 0;
    await for (final chunk in sourceFile.openRead()) {
      if (chunk.isEmpty) continue;
      runningCrc = Crc32.update(runningCrc, chunk);
      totalBytes += chunk.length;
      await _raf.writeFrom(chunk);
    }

    final crc = runningCrc ^ 0xFFFFFFFF;
    final endOffset = localOffset + 30 + nameBytes.length + totalBytes;

    final patch = ByteData(12);
    patch.setUint32(0, crc, Endian.little);
    patch.setUint32(4, totalBytes, Endian.little);
    patch.setUint32(8, totalBytes, Endian.little);
    await _raf.setPosition(localOffset + 14);
    await _raf.writeFrom(patch.buffer.asUint8List());
    await _raf.setPosition(endOffset);

    _entries.add(_ZipEntryMeta(
      name: cleanName,
      crc32: crc,
      compressedSize: totalBytes,
      uncompressedSize: totalBytes,
      localHeaderOffset: localOffset,
      method: 0,
      modTime: dosTime,
      modDate: dosDate,
      isUtf8: true,
    ));

    _currentOffset = endOffset;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    try {
      final centralDirectoryOffset = _currentOffset;
      var centralDirectorySize = 0;

      for (final entry in _entries) {
        final nameBytes = utf8.encode(entry.name);
        final cdHeader = ByteData(46);
        cdHeader.setUint32(0, 0x02014b50, Endian.little);
        cdHeader.setUint16(4, 20, Endian.little);
        cdHeader.setUint16(6, 20, Endian.little);
        cdHeader.setUint16(8, entry.isUtf8 ? (1 << 11) : 0, Endian.little);
        cdHeader.setUint16(10, entry.method, Endian.little);
        cdHeader.setUint16(12, entry.modTime, Endian.little);
        cdHeader.setUint16(14, entry.modDate, Endian.little);
        cdHeader.setUint32(16, entry.crc32, Endian.little);
        cdHeader.setUint32(20, entry.compressedSize, Endian.little);
        cdHeader.setUint32(24, entry.uncompressedSize, Endian.little);
        cdHeader.setUint16(28, nameBytes.length, Endian.little);
        cdHeader.setUint16(30, 0, Endian.little);
        cdHeader.setUint16(32, 0, Endian.little);
        cdHeader.setUint16(34, 0, Endian.little);
        cdHeader.setUint16(36, 0, Endian.little);
        cdHeader.setUint32(38, 0, Endian.little);
        cdHeader.setUint32(42, entry.localHeaderOffset, Endian.little);

        await _raf.writeFrom(cdHeader.buffer.asUint8List());
        await _raf.writeFrom(nameBytes);

        centralDirectorySize += 46 + nameBytes.length;
      }

      final eocd = ByteData(22);
      eocd.setUint32(0, 0x06054b50, Endian.little);
      eocd.setUint16(4, 0, Endian.little);
      eocd.setUint16(6, 0, Endian.little);
      eocd.setUint16(8, _entries.length, Endian.little);
      eocd.setUint16(10, _entries.length, Endian.little);
      eocd.setUint32(12, centralDirectorySize, Endian.little);
      eocd.setUint32(16, centralDirectoryOffset, Endian.little);
      eocd.setUint16(20, 0, Endian.little);

      await _raf.writeFrom(eocd.buffer.asUint8List());
      await _raf.flush();
    } finally {
      await _raf.close();
    }
  }

  void _checkOpen() {
    if (_closed) {
      throw StateError('EpubZipWriter is already closed.');
    }
  }
}
