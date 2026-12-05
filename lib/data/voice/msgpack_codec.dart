import 'dart:convert';
import 'dart:typed_data';

/// Bytes that already contain exactly one MessagePack value.
///
/// The encoder appends these bytes verbatim. This is useful for embedding a
/// pre-encoded voice pack as a map value without materializing its contents.
final class RawMsgpackBytes {
  const RawMsgpackBytes(this.bytes);

  final Uint8List bytes;
}

final class MsgpackCodec {
  const MsgpackCodec();

  Uint8List encode(Object? value) {
    final writer = _MsgpackWriter();
    writer.write(value);
    return writer.takeBytes();
  }

  Object? decode(Uint8List bytes) {
    final reader = _MsgpackReader(bytes);
    final value = reader.read();
    if (!reader.isAtEnd) {
      throw const FormatException('Trailing bytes after MessagePack value.');
    }
    return value;
  }
}

final class _MsgpackWriter {
  final BytesBuilder _output = BytesBuilder(copy: false);

  Uint8List takeBytes() => _output.takeBytes();

  void write(Object? value) {
    switch (value) {
      case null:
        _byte(0xc0);
      case bool value:
        _byte(value ? 0xc3 : 0xc2);
      case int value:
        _integer(value);
      case double value:
        _byte(0xcb);
        _number(8, (data) => data.setFloat64(0, value, Endian.big));
      case String value:
        _string(value);
      case Uint8List value:
        _binary(value);
      case RawMsgpackBytes value:
        if (value.bytes.isEmpty) {
          throw const FormatException('Raw MessagePack bytes cannot be empty.');
        }
        _output.add(value.bytes);
      case List<Object?> value:
        _array(value);
      case Map<String, Object?> value:
        _map(value);
      default:
        throw ArgumentError.value(value, 'value', 'Unsupported MessagePack type');
    }
  }

  void _integer(int value) {
    if (value >= 0) {
      if (value <= 0x7f) {
        _byte(value);
      } else if (value <= 0xff) {
        _byte(0xcc);
        _unsigned(value, 1);
      } else if (value <= 0xffff) {
        _byte(0xcd);
        _unsigned(value, 2);
      } else if (value <= 0xffffffff) {
        _byte(0xce);
        _unsigned(value, 4);
      } else if (value <= 0xffffffffffffffff) {
        _byte(0xcf);
        _unsigned(value, 8);
      } else {
        throw RangeError.range(value, 0, 0xffffffffffffffff, 'value');
      }
      return;
    }

    if (value >= -32) {
      _byte(value & 0xff);
    } else if (value >= -0x80) {
      _byte(0xd0);
      _signed(value, 1);
    } else if (value >= -0x8000) {
      _byte(0xd1);
      _signed(value, 2);
    } else if (value >= -0x80000000) {
      _byte(0xd2);
      _signed(value, 4);
    } else if (value >= -0x8000000000000000) {
      _byte(0xd3);
      _signed(value, 8);
    } else {
      throw RangeError.range(value, -0x8000000000000000, -1, 'value');
    }
  }

  void _string(String value) {
    final bytes = utf8.encode(value);
    final length = bytes.length;
    if (length <= 31) {
      _byte(0xa0 | length);
    } else if (length <= 0xff) {
      _byte(0xd9);
      _unsigned(length, 1);
    } else if (length <= 0xffff) {
      _byte(0xda);
      _unsigned(length, 2);
    } else if (length <= 0xffffffff) {
      _byte(0xdb);
      _unsigned(length, 4);
    } else {
      throw RangeError('String is too large for MessagePack.');
    }
    _output.add(bytes);
  }

  void _binary(Uint8List value) {
    final length = value.length;
    if (length <= 0xff) {
      _byte(0xc4);
      _unsigned(length, 1);
    } else if (length <= 0xffff) {
      _byte(0xc5);
      _unsigned(length, 2);
    } else if (length <= 0xffffffff) {
      _byte(0xc6);
      _unsigned(length, 4);
    } else {
      throw RangeError('Binary value is too large for MessagePack.');
    }
    _output.add(value);
  }

  void _array(List<Object?> value) {
    final length = value.length;
    if (length <= 15) {
      _byte(0x90 | length);
    } else if (length <= 0xffff) {
      _byte(0xdc);
      _unsigned(length, 2);
    } else if (length <= 0xffffffff) {
      _byte(0xdd);
      _unsigned(length, 4);
    } else {
      throw RangeError('Array is too large for MessagePack.');
    }
    for (final item in value) {
      write(item);
    }
  }

  void _map(Map<String, Object?> value) {
    final length = value.length;
    if (length <= 15) {
      _byte(0x80 | length);
    } else if (length <= 0xffff) {
      _byte(0xde);
      _unsigned(length, 2);
    } else if (length <= 0xffffffff) {
      _byte(0xdf);
      _unsigned(length, 4);
    } else {
      throw RangeError('Map is too large for MessagePack.');
    }
    for (final entry in value.entries) {
      _string(entry.key);
      write(entry.value);
    }
  }

  void _byte(int value) => _output.addByte(value);

  void _unsigned(int value, int size) {
    _number(size, (data) {
      switch (size) {
        case 1:
          data.setUint8(0, value);
        case 2:
          data.setUint16(0, value, Endian.big);
        case 4:
          data.setUint32(0, value, Endian.big);
        case 8:
          data.setUint64(0, value, Endian.big);
      }
    });
  }

  void _signed(int value, int size) {
    _number(size, (data) {
      switch (size) {
        case 1:
          data.setInt8(0, value);
        case 2:
          data.setInt16(0, value, Endian.big);
        case 4:
          data.setInt32(0, value, Endian.big);
        case 8:
          data.setInt64(0, value, Endian.big);
      }
    });
  }

  void _number(int size, void Function(ByteData data) setValue) {
    final bytes = Uint8List(size);
    setValue(ByteData.sublistView(bytes));
    _output.add(bytes);
  }
}

final class _MsgpackReader {
  _MsgpackReader(this._bytes) : _data = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _data;
  int _offset = 0;

  bool get isAtEnd => _offset == _bytes.length;

  Object? read() {
    final marker = _uint8();
    if (marker <= 0x7f) return marker;
    if (marker >= 0xe0) return marker - 0x100;
    if ((marker & 0xe0) == 0xa0) return _readString(marker & 0x1f);
    if ((marker & 0xf0) == 0x90) return _readArray(marker & 0x0f);
    if ((marker & 0xf0) == 0x80) return _readMap(marker & 0x0f);

    return switch (marker) {
      0xc0 => null,
      0xc2 => false,
      0xc3 => true,
      0xc4 => _readBinary(_uint8()),
      0xc5 => _readBinary(_uint16()),
      0xc6 => _readBinary(_uint32()),
      0xca => _readFloat32(),
      0xcb => _readFloat64(),
      0xcc => _uint8(),
      0xcd => _uint16(),
      0xce => _uint32(),
      0xcf => _uint64(),
      0xd0 => _int8(),
      0xd1 => _int16(),
      0xd2 => _int32(),
      0xd3 => _int64(),
      0xd9 => _readString(_uint8()),
      0xda => _readString(_uint16()),
      0xdb => _readString(_uint32()),
      0xdc => _readArray(_uint16()),
      0xdd => _readArray(_uint32()),
      0xde => _readMap(_uint16()),
      0xdf => _readMap(_uint32()),
      0xc1 => throw const FormatException('0xc1 is not a valid MessagePack marker.'),
      _ => throw FormatException(
          'Unsupported MessagePack marker 0x${marker.toRadixString(16)}.',
        ),
    };
  }

  String _readString(int length) => utf8.decode(_take(length));

  Uint8List _readBinary(int length) => Uint8List.fromList(_take(length));

  List<Object?> _readArray(int length) => List<Object?>.generate(
    length,
    (_) => read(),
    growable: false,
  );

  Map<String, Object?> _readMap(int length) {
    final result = <String, Object?>{};
    for (var index = 0; index < length; index++) {
      final key = read();
      if (key is! String) {
        throw const FormatException('MessagePack map key must be a string.');
      }
      result[key] = read();
    }
    return result;
  }

  double _readFloat32() {
    _require(4);
    final value = _data.getFloat32(_offset, Endian.big);
    _offset += 4;
    return value;
  }

  double _readFloat64() {
    _require(8);
    final value = _data.getFloat64(_offset, Endian.big);
    _offset += 8;
    return value;
  }

  int _uint8() {
    _require(1);
    return _data.getUint8(_offset++);
  }

  int _uint16() => _readInteger(2, (offset) => _data.getUint16(offset, Endian.big));
  int _uint32() => _readInteger(4, (offset) => _data.getUint32(offset, Endian.big));
  int _uint64() => _readInteger(8, (offset) => _data.getUint64(offset, Endian.big));
  int _int8() => _readInteger(1, _data.getInt8);
  int _int16() => _readInteger(2, (offset) => _data.getInt16(offset, Endian.big));
  int _int32() => _readInteger(4, (offset) => _data.getInt32(offset, Endian.big));
  int _int64() => _readInteger(8, (offset) => _data.getInt64(offset, Endian.big));

  int _readInteger(int size, int Function(int offset) readValue) {
    _require(size);
    final value = readValue(_offset);
    _offset += size;
    return value;
  }

  Uint8List _take(int length) {
    _require(length);
    final value = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return value;
  }

  void _require(int length) {
    if (length < 0 || _offset + length > _bytes.length) {
      throw const FormatException('Unexpected end of MessagePack data.');
    }
  }
}
