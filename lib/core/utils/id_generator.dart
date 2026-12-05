import 'package:uuid/uuid.dart';

abstract interface class IdGenerator {
  String generate();
}

final class UuidV4Generator implements IdGenerator {
  UuidV4Generator({Uuid? uuid}) : _uuid = uuid ?? const Uuid();

  final Uuid _uuid;

  @override
  String generate() => _uuid.v4();
}
