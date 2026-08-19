import '../message/messgae.dart';

abstract class MessageBackend {
  Future<List<Message>> start();

  Future<List<Message>> handle(Message message);

  Future<void> stop() async {}

  Future<void> dispose() async {}
}

abstract interface class RealtimeMessageBackend {
  Stream<Message> get messageStream;
}
