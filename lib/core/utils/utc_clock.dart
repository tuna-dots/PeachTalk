abstract interface class UtcClock {
  DateTime now();
}

final class SystemUtcClock implements UtcClock {
  const SystemUtcClock();

  @override
  DateTime now() => DateTime.now().toUtc();
}
