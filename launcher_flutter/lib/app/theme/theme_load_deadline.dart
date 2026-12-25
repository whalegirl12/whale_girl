import 'dart:async';

/// WebView 可能不返回成功或失败回调，宿主不能无限等待。
class ThemeLoadDeadline {
  ThemeLoadDeadline({
    required this.onTimeout,
    this.duration = const Duration(seconds: 5),
  });

  final void Function() onTimeout;
  final Duration duration;
  Timer? _timer;

  void start({bool creatingView = false}) {
    cancel();
    // WebView2 冷启动有时超过 5 秒，创建完成后再单独计页面握手时间。
    _timer = Timer(creatingView ? const Duration(seconds: 20) : duration, () {
      _timer = null;
      onTimeout();
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
