import '../message/messgae.dart';

abstract class MessageBackend {
  Stream<Message> get messageStream;

  Future<List<Message>> start();

  Future<List<Message>> handle(Message message);

  Future<void> stop() async {}

  Future<void> dispose() async {}
}
