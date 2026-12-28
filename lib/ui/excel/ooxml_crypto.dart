import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

// ===========================================================================
// Password to open: ECMA-376 Agile Encryption ([MS-OFFCRYPTO] 2.3.4.10) in
// an OLE compound file, the way Excel writes a password-protected .xlsx.
// ===========================================================================

/// The password did not match.
class WrongPasswordException implements Exception {
  const WrongPasswordException();

  @override
  String toString() => 'The password you supplied is not correct.';
}

/// The file is encrypted in a way the app can't open.
class UnsupportedEncryptionException implements Exception {
  const UnsupportedEncryptionException(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

const List<int> _cfbMagic = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

/// Whether [bytes] is an OLE compound file (an encrypted Office file is one).
bool isCompoundFile(List<int> bytes) {
  if (bytes.length < 512) return false;
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != _cfbMagic[i]) return false;
  }
  return true;
}

/// Whether [bytes] is an encrypted OOXML package (EncryptionInfo and
/// EncryptedPackage streams in a compound file).
bool isEncryptedOoxml(List<int> bytes) {
  if (!isCompoundFile(bytes)) return false;
  try {
    final cfb = CompoundFile.read(Uint8List.fromList(bytes));
    return cfb.stream('EncryptionInfo') != null && cfb.stream('EncryptedPackage') != null;
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------------------
// Compound file (CFB, [MS-CFB]) reader and writer
// ---------------------------------------------------------------------------

const int _endOfChain = 0xFFFFFFFE;
const int _freeSect = 0xFFFFFFFF;
const int _fatSect = 0xFFFFFFFD;
const int _difSect = 0xFFFFFFFC;
const int _noStream = 0xFFFFFFFF;
const int _miniCutoff = 4096;

/// One storage or stream of a compound file being written.
class CfbNode {
  CfbNode.storage(this.name, [List<CfbNode>? children])
      : isStorage = true,
        data = null,
        children = children ?? [];

  CfbNode.stream(this.name, this.data)
      : isStorage = false,
        children = const [];

  final String name;
  final bool isStorage;
  final Uint8List? data;
  final List<CfbNode> children;
}

/// CFB's name order: shorter names first, then by upper-case code units.
int _cfbCompare(String a, String b) {
  if (a.length != b.length) return a.length.compareTo(b.length);
  return a.toUpperCase().compareTo(b.toUpperCase());
}

/// A compound file read into memory: its streams by path.
class CompoundFile {
  CompoundFile._(this._streams);

  final Map<String, Uint8List> _streams;

  /// A stream by its name (anywhere) or full path (`\x06DataSpaces/Version`).
  Uint8List? stream(String name) {
    if (_streams.containsKey(name)) return _streams[name];
    for (final e in _streams.entries) {
      if (e.key.split('/').last == name) return e.value;
    }
    return null;
  }

  Iterable<String> get paths => _streams.keys;

  static CompoundFile read(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (!isCompoundFile(bytes)) throw const FormatException('Not a compound file');
    final sectorShift = data.getUint16(30, Endian.little);
    final miniShift = data.getUint16(32, Endian.little);
    final sectorSize = 1 << sectorShift;
    final miniSize = 1 << miniShift;
    final numFat = data.getUint32(44, Endian.little);
    final firstDir = data.getUint32(48, Endian.little);
    final cutoff = data.getUint32(56, Endian.little);
    final firstMiniFat = data.getUint32(60, Endian.little);
    final firstDifat = data.getUint32(68, Endian.little);
    int offsetOf(int sector) => (sector + 1) * sectorSize;
    Uint8List sector(int s) {
      final start = offsetOf(s);
      if (start + sectorSize > bytes.length) {
        final out = Uint8List(sectorSize);
        if (start < bytes.length) out.setRange(0, bytes.length - start, bytes, start);
        return out;
      }
      return Uint8List.sublistView(bytes, start, start + sectorSize);
    }

    // FAT sector list from the header DIFAT and DIFAT sectors.
    final fatSectors = <int>[];
    for (var i = 0; i < 109 && fatSectors.length < numFat; i++) {
      final s = data.getUint32(76 + i * 4, Endian.little);
      if (s != _freeSect) fatSectors.add(s);
    }
    var difat = firstDifat;
    var guard = 0;
    while (difat != _endOfChain && difat != _freeSect && fatSectors.length < numFat && guard++ < 100000) {
      final sd = ByteData.sublistView(sector(difat));
      final per = sectorSize ~/ 4 - 1;
      for (var i = 0; i < per && fatSectors.length < numFat; i++) {
        final s = sd.getUint32(i * 4, Endian.little);
        if (s != _freeSect) fatSectors.add(s);
      }
      difat = sd.getUint32(per * 4, Endian.little);
    }
    final fat = <int>[];
    for (final s in fatSectors) {
      final sd = ByteData.sublistView(sector(s));
      for (var i = 0; i < sectorSize ~/ 4; i++) {
        fat.add(sd.getUint32(i * 4, Endian.little));
      }
    }
    Uint8List chain(int start, [int? size]) {
      final out = BytesBuilder(copy: false);
      var s = start;
      var n = 0;
      while (s != _endOfChain && s < fat.length && n++ < fat.length + 1) {
        out.add(sector(s));
        s = fat[s];
      }
      final all = out.takeBytes();
      return size == null || size >= all.length ? all : Uint8List.sublistView(all, 0, size);
    }

    final dir = chain(firstDir);
    final entries = <(String, int, int, int, int, int, int)>[];
    for (var off = 0; off + 128 <= dir.length; off += 128) {
      final e = ByteData.sublistView(dir, off, off + 128);
      final nameLen = e.getUint16(64, Endian.little);
      final codes = <int>[for (var i = 0; i < nameLen - 2 && i < 62; i += 2) e.getUint16(i, Endian.little)];
      final name = String.fromCharCodes(codes.where((c) => c != 0));
      entries.add((
        name,
        e.getUint8(66), // type
        e.getUint32(68, Endian.little), // left
        e.getUint32(72, Endian.little), // right
        e.getUint32(76, Endian.little), // child
        e.getUint32(116, Endian.little), // start sector
        e.getUint32(120, Endian.little), // size (low 32 bits)
      ));
    }
    if (entries.isEmpty) throw const FormatException('No directory');
    final root = entries[0];
    final miniStream = root.$6 == _endOfChain ? Uint8List(0) : chain(root.$6, root.$7);
    final miniFat = <int>[];
    if (firstMiniFat != _endOfChain) {
      final mf = chain(firstMiniFat);
      final md = ByteData.sublistView(mf);
      for (var i = 0; i + 4 <= mf.length; i += 4) {
        miniFat.add(md.getUint32(i, Endian.little));
      }
    }
    Uint8List miniChain(int start, int size) {
      final out = BytesBuilder(copy: false);
      var s = start;
      var n = 0;
      while (s != _endOfChain && s < miniFat.length && n++ < miniFat.length + 1) {
        final a = s * miniSize;
        if (a + miniSize <= miniStream.length) out.add(Uint8List.sublistView(miniStream, a, a + miniSize));
        s = miniFat[s];
      }
      final all = out.takeBytes();
      return size >= all.length ? all : Uint8List.sublistView(all, 0, size);
    }

    final streams = <String, Uint8List>{};
    final visited = <int>{};
    void walk(int id, String prefix) {
      if (id == _noStream || id >= entries.length || !visited.add(id)) return;
      final e = entries[id];
      walk(e.$3, prefix);
      walk(e.$4, prefix);
      final path = prefix.isEmpty ? e.$1 : '$prefix/${e.$1}';
      if (e.$2 == 2) {
        streams[path] = e.$7 < cutoff ? miniChain(e.$6, e.$7) : chain(e.$6, e.$7);
      } else if (e.$2 == 1) {
        walk(e.$5, path);
      }
    }

    walk(root.$5, '');
    return CompoundFile._(streams);
  }

  /// Writes a version 3 compound file (512-byte sectors) holding [root]'s
  /// children; streams under 4096 bytes go to the mini stream.
  static Uint8List write(List<CfbNode> rootChildren) {
    // Flatten into directory entries: root first, then each storage's
    // children in CFB name order as a balanced tree.
    final nodes = <CfbNode>[CfbNode.storage('Root Entry', rootChildren)];
    final left = <int>[_noStream], right = <int>[_noStream], child = <int>[_noStream];
    int add(CfbNode n) {
      nodes.add(n);
      left.add(_noStream);
      right.add(_noStream);
      child.add(_noStream);
      return nodes.length - 1;
    }

    int tree(List<CfbNode> sorted) {
      if (sorted.isEmpty) return _noStream;
      final mid = sorted.length ~/ 2;
      final id = add(sorted[mid]);
      left[id] = tree(sorted.sublist(0, mid));
      right[id] = tree(sorted.sublist(mid + 1));
      return id;
    }

    void storage(int id) {
      final kids = List.of(nodes[id].children)..sort((a, b) => _cfbCompare(a.name, b.name));
      child[id] = tree(kids);
      // Children of child storages.
      for (var i = 0; i < nodes.length; i++) {
        if (nodes[i].isStorage && i != id && child[i] == _noStream && nodes[i].children.isNotEmpty && kids.contains(nodes[i])) {
          storage(i);
        }
      }
    }

    storage(0);

    // Stream placement.
    final mini = BytesBuilder();
    final miniFat = <int>[];
    final start = List<int>.filled(nodes.length, _endOfChain);
    final big = <int, Uint8List>{};
    for (var i = 1; i < nodes.length; i++) {
      final n = nodes[i];
      if (n.isStorage) {
        start[i] = 0;
        continue;
      }
      final d = n.data!;
      if (d.isEmpty) {
        start[i] = _endOfChain;
      } else if (d.length < _miniCutoff) {
        final first = miniFat.length;
        final count = (d.length + 63) ~/ 64;
        for (var k = 0; k < count; k++) {
          miniFat.add(k == count - 1 ? _endOfChain : first + k + 1);
        }
        mini.add(d);
        final pad = count * 64 - d.length;
        if (pad > 0) mini.add(Uint8List(pad));
        start[i] = first;
      } else {
        big[i] = d;
      }
    }
    final miniBytes = mini.takeBytes();
    int secs(int bytes) => (bytes + 511) ~/ 512;
    final miniFatSecs = secs(miniFat.length * 4);
    final dirSecs = secs(nodes.length * 128);
    final miniStreamSecs = secs(miniBytes.length);
    var content = miniFatSecs + dirSecs + miniStreamSecs;
    for (final d in big.values) {
      content += secs(d.length);
    }
    var fatSecs = 1, difatSecs = 0;
    while (true) {
      difatSecs = fatSecs > 109 ? ((fatSecs - 109) + 126) ~/ 127 : 0;
      final total = content + fatSecs + difatSecs;
      if (fatSecs * 128 >= total) break;
      fatSecs++;
    }
    final total = content + fatSecs + difatSecs;
    final fat = List<int>.filled(fatSecs * 128, _freeSect);
    var next = 0;
    final fatStart = next;
    for (var k = 0; k < fatSecs; k++) {
      fat[next++] = _fatSect;
    }
    final difatStart = next;
    for (var k = 0; k < difatSecs; k++) {
      fat[next++] = _difSect;
    }
    int chainOf(int count) {
      if (count == 0) return _endOfChain;
      final first = next;
      for (var k = 0; k < count; k++) {
        fat[next] = k == count - 1 ? _endOfChain : next + 1;
        next++;
      }
      return first;
    }

    final miniFatStart = chainOf(miniFatSecs);
    final dirStart = chainOf(dirSecs);
    final miniStreamStart = chainOf(miniStreamSecs);
    for (final e in big.entries) {
      start[e.key] = chainOf(secs(e.value.length));
    }
    assert(next == total);

    final out = Uint8List(512 + total * 512);
    final bd = ByteData.sublistView(out);
    // Header.
    out.setRange(0, 8, _cfbMagic);
    bd.setUint16(24, 0x003E, Endian.little);
    bd.setUint16(26, 3, Endian.little);
    bd.setUint16(28, 0xFFFE, Endian.little);
    bd.setUint16(30, 9, Endian.little);
    bd.setUint16(32, 6, Endian.little);
    bd.setUint32(40, 0, Endian.little);
    bd.setUint32(44, fatSecs, Endian.little);
    bd.setUint32(48, dirStart, Endian.little);
    bd.setUint32(52, 0, Endian.little);
    bd.setUint32(56, _miniCutoff, Endian.little);
    bd.setUint32(60, miniFatSecs == 0 ? _endOfChain : miniFatStart, Endian.little);
    bd.setUint32(64, miniFatSecs, Endian.little);
    bd.setUint32(68, difatSecs == 0 ? _endOfChain : difatStart, Endian.little);
    bd.setUint32(72, difatSecs, Endian.little);
    for (var i = 0; i < 109; i++) {
      bd.setUint32(76 + i * 4, i < fatSecs ? fatStart + i : _freeSect, Endian.little);
    }
    int off(int sector) => 512 + sector * 512;
    // DIFAT sectors.
    for (var d = 0; d < difatSecs; d++) {
      final base = off(difatStart + d);
      for (var i = 0; i < 127; i++) {
        final idx = 109 + d * 127 + i;
        bd.setUint32(base + i * 4, idx < fatSecs ? fatStart + idx : _freeSect, Endian.little);
      }
      bd.setUint32(base + 127 * 4, d == difatSecs - 1 ? _endOfChain : difatStart + d + 1, Endian.little);
    }
    // FAT.
    for (var i = 0; i < fat.length; i++) {
      bd.setUint32(off(fatStart) + i * 4, fat[i], Endian.little);
    }
    // Mini FAT (rest of its last sector free).
    if (miniFatSecs > 0) {
      final base = off(miniFatStart);
      for (var i = 0; i < miniFatSecs * 128; i++) {
        bd.setUint32(base + i * 4, i < miniFat.length ? miniFat[i] : _freeSect, Endian.little);
      }
    }
    // Directory.
    final dirBase = off(dirStart);
    for (var i = 0; i < dirSecs * 4; i++) {
      final b = dirBase + i * 128;
      if (i >= nodes.length) {
        bd.setUint32(b + 68, _noStream, Endian.little);
        bd.setUint32(b + 72, _noStream, Endian.little);
        bd.setUint32(b + 76, _noStream, Endian.little);
        continue;
      }
      final n = nodes[i];
      final units = n.name.codeUnits.take(31).toList();
      for (var k = 0; k < units.length; k++) {
        bd.setUint16(b + k * 2, units[k], Endian.little);
      }
      bd.setUint16(b + 64, (units.length + 1) * 2, Endian.little);
      bd.setUint8(b + 66, i == 0 ? 5 : (n.isStorage ? 1 : 2));
      bd.setUint8(b + 67, 1); // black
      bd.setUint32(b + 68, left[i], Endian.little);
      bd.setUint32(b + 72, right[i], Endian.little);
      bd.setUint32(b + 76, child[i], Endian.little);
      if (i == 0) {
        bd.setUint32(b + 116, miniBytes.isEmpty ? _endOfChain : miniStreamStart, Endian.little);
        bd.setUint32(b + 120, miniBytes.length, Endian.little);
      } else if (n.isStorage) {
        bd.setUint32(b + 116, 0, Endian.little);
        bd.setUint32(b + 120, 0, Endian.little);
      } else {
        bd.setUint32(b + 116, start[i], Endian.little);
        bd.setUint32(b + 120, n.data!.length, Endian.little);
      }
    }
    // Mini stream and big streams.
    if (miniBytes.isNotEmpty) out.setRange(off(miniStreamStart), off(miniStreamStart) + miniBytes.length, miniBytes);
    for (final e in big.entries) {
      final s = off(start[e.key]);
      out.setRange(s, s + e.value.length, e.value);
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// Agile encryption
// ---------------------------------------------------------------------------

const List<int> _blkVerifierInput = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79];
const List<int> _blkVerifierValue = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E];
const List<int> _blkKeyValue = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6];
const List<int> _blkIntegrityKey = [0x5F, 0xB2, 0xAD, 0x01, 0x0C, 0xB9, 0xE1, 0xF6];
const List<int> _blkIntegrityValue = [0xA0, 0x67, 0x7F, 0x02, 0xB2, 0x2C, 0x84, 0x33];

crypto.Hash _hashOf(String name) {
  switch (name.toUpperCase().replaceAll('-', '')) {
    case 'SHA1':
      return crypto.sha1;
    case 'SHA256':
      return crypto.sha256;
    case 'SHA384':
      return crypto.sha384;
    case 'SHA512':
      return crypto.sha512;
  }
  throw UnsupportedEncryptionException('Hash $name isn\'t supported');
}

Uint8List _h(crypto.Hash hash, List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return Uint8List.fromList(hash.convert(b.takeBytes()).bytes);
}

Uint8List _le32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

/// Resizes like [MS-OFFCRYPTO]: truncate, or pad with [pad].
Uint8List _fit(List<int> b, int n, [int pad = 0x36]) {
  if (b.length >= n) return Uint8List.fromList(b.sublist(0, n));
  return Uint8List.fromList([...b, ...List<int>.filled(n - b.length, pad)]);
}

Uint8List _aesCbc(bool encrypt, Uint8List key, Uint8List iv, Uint8List data) {
  final cipher = CBCBlockCipher(AESEngine())..init(encrypt, ParametersWithIV(KeyParameter(key), iv));
  final out = Uint8List(data.length);
  for (var off = 0; off + 16 <= data.length; off += 16) {
    cipher.processBlock(data, off, out, off);
  }
  return out;
}

Uint8List _pad16(List<int> b) {
  final n = (b.length + 15) ~/ 16 * 16;
  return _fit(b, n, 0);
}

/// H(n) of the password: SHA(salt + password), then [spinCount] rounds of
/// SHA(iterator + H).
Uint8List _passwordHash(crypto.Hash hash, String password, List<int> salt, int spinCount) {
  final pw = Uint8List(password.length * 2);
  for (var i = 0; i < password.length; i++) {
    pw[i * 2] = password.codeUnitAt(i) & 0xFF;
    pw[i * 2 + 1] = password.codeUnitAt(i) >> 8;
  }
  var h = _h(hash, [salt, pw]);
  final buf = Uint8List(4 + h.length);
  final bd = buf.buffer.asByteData();
  for (var i = 0; i < spinCount; i++) {
    bd.setUint32(0, i, Endian.little);
    buf.setRange(4, 4 + h.length, h);
    h = Uint8List.fromList(hash.convert(buf).bytes);
  }
  return h;
}

Uint8List _deriveKey(crypto.Hash hash, Uint8List h, List<int> block, int keyBytes) => _fit(_h(hash, [h, block]), keyBytes);

Uint8List _random(int n) {
  final r = math.Random.secure();
  return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
}

Uint8List _packagePayload(Uint8List secretKey, Uint8List keySalt, crypto.Hash hash, Uint8List plain, {required bool encrypt, int? size}) {
  const segment = 4096;
  final out = BytesBuilder(copy: false);
  var i = 0;
  for (var off = 0; off < plain.length; off += segment, i++) {
    final end = math.min(plain.length, off + segment);
    final iv = _fit(_h(hash, [keySalt, _le32(i)]), 16);
    final chunk = Uint8List.sublistView(plain, off, end);
    out.add(_aesCbc(encrypt, secretKey, iv, encrypt ? _pad16(chunk) : (chunk.length % 16 == 0 ? chunk : _pad16(chunk))));
  }
  final all = out.takeBytes();
  if (size != null && size < all.length) return Uint8List.sublistView(all, 0, size);
  return all;
}

/// Encrypts an XLSX package with a password to open: Agile encryption with
/// AES-256-CBC and SHA-512, [spinCount] rounds (Excel uses 100000).
Uint8List encryptOoxml(Uint8List package, String password, {int spinCount = 100000}) {
  final hash = crypto.sha512;
  const keyBytes = 32;
  final keySalt = _random(16);
  final pwSalt = _random(16);
  final secretKey = _random(keyBytes);

  final h = _passwordHash(hash, password, pwSalt, spinCount);
  final verifierInput = _random(16);
  final encVerifierInput = _aesCbc(true, _deriveKey(hash, h, _blkVerifierInput, keyBytes), pwSalt, verifierInput);
  final verifierHash = _pad16(_h(hash, [verifierInput]));
  final encVerifierHash = _aesCbc(true, _deriveKey(hash, h, _blkVerifierValue, keyBytes), pwSalt, verifierHash);
  final encKeyValue = _aesCbc(true, _deriveKey(hash, h, _blkKeyValue, keyBytes), pwSalt, secretKey);

  final size = Uint8List(8)..buffer.asByteData().setUint64(0, package.length, Endian.little);
  final encryptedPackage = Uint8List.fromList([...size, ..._packagePayload(secretKey, keySalt, hash, package, encrypt: true)]);

  // Data integrity: HMAC-SHA512 of the whole EncryptedPackage stream.
  final hmacKey = _random(64);
  final iv1 = _fit(_h(hash, [keySalt, _blkIntegrityKey]), 16);
  final iv2 = _fit(_h(hash, [keySalt, _blkIntegrityValue]), 16);
  final encHmacKey = _aesCbc(true, secretKey, iv1, hmacKey);
  final hmacValue = Uint8List.fromList(crypto.Hmac(hash, hmacKey).convert(encryptedPackage).bytes);
  final encHmacValue = _aesCbc(true, secretKey, iv2, hmacValue);

  String b64(List<int> b) => base64.encode(b);
  final xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r\n'
      '<encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" '
      'xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password" '
      'xmlns:c="http://schemas.microsoft.com/office/2006/keyEncryptor/certificate">'
      '<keyData saltSize="16" blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" '
      'hashAlgorithm="SHA512" saltValue="${b64(keySalt)}"/>'
      '<dataIntegrity encryptedHmacKey="${b64(encHmacKey)}" encryptedHmacValue="${b64(encHmacValue)}"/>'
      '<keyEncryptors><keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password">'
      '<p:encryptedKey spinCount="$spinCount" saltSize="16" blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" '
      'cipherChaining="ChainingModeCBC" hashAlgorithm="SHA512" saltValue="${b64(pwSalt)}" '
      'encryptedVerifierHashInput="${b64(encVerifierInput)}" encryptedVerifierHashValue="${b64(encVerifierHash)}" '
      'encryptedKeyValue="${b64(encKeyValue)}"/></keyEncryptor></keyEncryptors></encryption>';
  final info = Uint8List.fromList([4, 0, 4, 0, 0x40, 0, 0, 0, ...utf8.encode(xml)]);

  return CompoundFile.write([
    CfbNode.stream('EncryptionInfo', info),
    CfbNode.stream('EncryptedPackage', encryptedPackage),
    CfbNode.storage('\u0006DataSpaces', [
      CfbNode.stream('Version', _dsVersion),
      CfbNode.stream('DataSpaceMap', _dsMap),
      CfbNode.storage('DataSpaceInfo', [CfbNode.stream('StrongEncryptionDataSpace', _dsStrong)]),
      CfbNode.storage('TransformInfo', [
        CfbNode.storage('StrongEncryptionTransform', [CfbNode.stream('\u0006Primary', _dsPrimary)]),
      ]),
    ]),
  ]);
}

String _attr(String xml, String element, String name) {
  final m = RegExp('<$element\\b([^>]*)>').firstMatch(xml);
  if (m == null) return '';
  return RegExp('\\b$name="([^"]*)"').firstMatch(m.group(1)!)?.group(1) ?? '';
}

/// Decrypts a password-protected XLSX (Agile encryption) into the plain
/// package bytes. Throws [WrongPasswordException] for a wrong password.
Uint8List decryptOoxml(Uint8List file, String password) {
  final cfb = CompoundFile.read(file);
  final info = cfb.stream('EncryptionInfo');
  final package = cfb.stream('EncryptedPackage');
  if (info == null || package == null) throw const UnsupportedEncryptionException('This file isn\'t an encrypted workbook.');
  final major = info[0] | (info[1] << 8);
  final minor = info[2] | (info[3] << 8);
  if (major != 4 || minor != 4) {
    throw const UnsupportedEncryptionException('This workbook uses an older encryption (Excel 2007 standard encryption) that this app can\'t open.');
  }
  final xml = utf8.decode(info.sublist(8), allowMalformed: true);
  final keyHash = _hashOf(_attr(xml, 'keyData', 'hashAlgorithm'));
  final keySalt = base64.decode(_attr(xml, 'keyData', 'saltValue'));
  final pwHash = _hashOf(_attr(xml, 'p:encryptedKey', 'hashAlgorithm'));
  final spin = int.tryParse(_attr(xml, 'p:encryptedKey', 'spinCount')) ?? 100000;
  final keyBits = int.tryParse(_attr(xml, 'p:encryptedKey', 'keyBits')) ?? 256;
  final pwSalt = Uint8List.fromList(base64.decode(_attr(xml, 'p:encryptedKey', 'saltValue')));
  final hashSize = int.tryParse(_attr(xml, 'p:encryptedKey', 'hashSize')) ?? 64;
  final saltSize = int.tryParse(_attr(xml, 'p:encryptedKey', 'saltSize')) ?? 16;
  if (_attr(xml, 'p:encryptedKey', 'cipherAlgorithm').toUpperCase() != 'AES') {
    throw const UnsupportedEncryptionException('This workbook\'s cipher isn\'t supported.');
  }
  final keyBytes = keyBits ~/ 8;
  final h = _passwordHash(pwHash, password, pwSalt, spin);
  final verifierInput = _aesCbc(false, _deriveKey(pwHash, h, _blkVerifierInput, keyBytes), _fit(pwSalt, 16),
      Uint8List.fromList(base64.decode(_attr(xml, 'p:encryptedKey', 'encryptedVerifierHashInput'))));
  final verifierHash = _aesCbc(false, _deriveKey(pwHash, h, _blkVerifierValue, keyBytes), _fit(pwSalt, 16),
      Uint8List.fromList(base64.decode(_attr(xml, 'p:encryptedKey', 'encryptedVerifierHashValue'))));
  final expected = _h(pwHash, [verifierInput.sublist(0, saltSize)]);
  for (var i = 0; i < hashSize && i < expected.length; i++) {
    if (expected[i] != verifierHash[i]) throw const WrongPasswordException();
  }
  final secretKey = _aesCbc(false, _deriveKey(pwHash, h, _blkKeyValue, keyBytes), _fit(pwSalt, 16),
          Uint8List.fromList(base64.decode(_attr(xml, 'p:encryptedKey', 'encryptedKeyValue'))))
      .sublist(0, keyBytes);
  final size = ByteData.sublistView(package, 0, 8).getUint64(0, Endian.little);
  return _packagePayload(secretKey, Uint8List.fromList(keySalt), keyHash, Uint8List.sublistView(package, 8), encrypt: false, size: size);
}

/// For compute(): (file bytes, password) → package bytes, or a String
/// error code: 'wrong' or the reason.
Object decryptOoxmlJob((Uint8List, String) job) {
  try {
    return decryptOoxml(job.$1, job.$2);
  } on WrongPasswordException {
    return 'wrong';
  } on UnsupportedEncryptionException catch (e) {
    return e.reason;
  } catch (_) {
    return 'This file is damaged or isn\'t a workbook.';
  }
}

/// For compute(): (package bytes, password) → encrypted file bytes.
Uint8List encryptOoxmlJob((Uint8List, String) job) => encryptOoxml(job.$1, job.$2);

// The \x06DataSpaces streams Excel writes ([MS-OFFCRYPTO] 2.3.4.1).
final Uint8List _dsVersion = _utf16Struct([
  [0x3C, 0x00, 0x00, 0x00],
  _u16('Microsoft.Container.DataSpaces'),
  [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
]);

final Uint8List _dsMap = _utf16Struct([
  [8, 0, 0, 0, 1, 0, 0, 0, 0x68, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0x20, 0, 0, 0],
  _u16('EncryptedPackage'),
  [0x32, 0, 0, 0],
  _u16('StrongEncryptionDataSpace'),
  [0, 0],
]);

final Uint8List _dsStrong = _utf16Struct([
  [8, 0, 0, 0, 1, 0, 0, 0, 0x32, 0, 0, 0],
  _u16('StrongEncryptionTransform'),
  [0, 0],
]);

final Uint8List _dsPrimary = _utf16Struct([
  [0x58, 0, 0, 0, 1, 0, 0, 0, 0x4C, 0, 0, 0],
  _u16('{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}'),
  [0x4E, 0, 0, 0],
  _u16('Microsoft.Container.EncryptionTransform'),
  [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0],
]);

List<int> _u16(String s) => [for (final c in s.codeUnits) ...[c & 0xFF, c >> 8]];

Uint8List _utf16Struct(List<List<int>> parts) => Uint8List.fromList([for (final p in parts) ...p]);
