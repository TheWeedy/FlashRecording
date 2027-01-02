import 'dart:async';

/// FIFO with per-call errors. A failed operation never poisons the next one.
final class SerialQueue {
  Future<void> _tail = Future.value();
  int _pending = 0;

  int get pending => _pending;
  Future<void> get settled => _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final result = Completer<T>();
    _pending++;
    _tail = _tail.then((_) async {
      try {
        result.complete(await action());
      } catch (error, trace) {
        result.completeError(error, trace);
      } finally {
        _pending--;
      }
    });
    return result.future;
  }
}
