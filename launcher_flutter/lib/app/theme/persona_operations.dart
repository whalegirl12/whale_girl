/// 原生表单和主题共用人设写入顺序，页面销毁不应让旧请求越过新预设。
class PersonaOperations {
  String? sourcePreset;
  int generation = 0;
  Future<void> _tail = Future<void>.value();

  Future<void> enqueue(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// 仅成功替换人设才淘汰旧草稿；业务成功后即使主题失效也必须更新代次。
  Future<void> select(Future<void> Function() action) => enqueue(() async {
        await action();
        sourcePreset = null;
        generation++;
      });
}
