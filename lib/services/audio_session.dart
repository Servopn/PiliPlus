// 放到 PiliPlus 仓库的 lib/services/audio_session.dart（整文件替换）
//
// 改动目的：让 PiliPlus 像抖音一样"不抢音频"——
// 不再用 AUDIOFOCUS_GAIN 独占焦点，改用 AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK，
// 这样妙播投音绑定的音乐 App（小米音乐 / 网易云）不会被暂停，
// 投音继续留在音箱，PiliPlus 的声音留在本机。
//
// 编译期开关（A/B 用）：
//   flutter build apk --dart-define=PLUS_NO_FOCUS=true
//   → 完全不去请求焦点（setActive 变空操作），最接近"完全不抢"，但来电也不会自动暂停。
//   默认（不带该参数）：GAIN_TRANSIENT_MAY_DUCK，来电仍会让行。

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:audio_session/audio_session.dart';

/// 默认完全不请求音频焦点：播放视频时不会暂停/顶掉正在投音的音乐。
/// 需要恢复"来电自动暂停"的老行为时，用 --dart-define=PLUS_NO_FOCUS=false 编译。
const bool kPlusNoFocus =
    bool.fromEnvironment('PLUS_NO_FOCUS', defaultValue: true);

class AudioSessionHandler {
  late AudioSession _session;
  bool _shouldResume = false;

  /// 记录 duck 之前的音量，避免反复 duck/unduck 时乘除漂移
  double? _preDuckVolume;

  Future<bool> setActive(bool active) {
    if (kPlusNoFocus) return Future.value(true); // 不给系统发焦点请求
    return _session.setActive(active);
  }

  AudioSessionHandler() {
    initSession();
  }

  Future<void> initSession() async {
    _session = await AudioSession.instance;

    // ---------------------------------------------------------------
    // 原代码：_session.configure(const AudioSessionConfiguration.music());
    //   → androidAudioFocusGainType = gain（独占）
    //   → androidWillPauseWhenDucked = true
    // 这就是"一播就把音乐顶掉、把妙播投音抢走"的根因。
    // ---------------------------------------------------------------
    _session.configure(const AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playback,
      avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.duckOthers,
      avAudioSessionMode: AVAudioSessionMode.moviePlayback,
      avAudioSessionRouteSharingPolicy:
          AVAudioSessionRouteSharingPolicy.defaultPolicy,
      avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.movie,
        usage: AndroidAudioUsage.media,
      ),
      // 只"闪避"别人，不暂停别人
      androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
      // 被别人闪避时不要自动暂停自己
      androidWillPauseWhenDucked: false,
    ));

    _session.interruptionEventStream.listen(_onInterrupted);

    // 耳机拔出暂停
    _session.becomingNoisyEventStream.listen((_) {
      videoPlayerServiceHandler?.onPause?.call() ??
          PlPlayerController.pauseIfExists();
    });
  }

  void _onInterrupted(AudioInterruptionEvent event) {
    final player = PlPlayerController.instance;

    if (event.begin) {
      switch (event.type) {
        case .duck:
          // 别人要闪避我们：降一次音量，记住原值
          if (player != null && player.playerStatus.isPlaying) {
            _preDuckVolume ??= player.volume.value;
            player.setVolume(_preDuckVolume! * 0.5, showIndicator: false);
          }
        case .pause:
        case .unknown:
          final isAudioPlaying = videoPlayerServiceHandler?.isPlaying;
          if (isAudioPlaying != null) {
            if (isAudioPlaying()) {
              _shouldResume = true;
              videoPlayerServiceHandler?.onPause?.call();
            }
          } else if (player != null && player.playerStatus.isPlaying) {
            _shouldResume = true;
            player.pause(isInterrupt: true);
          }
      }
    } else {
      switch (event.type) {
        case .duck:
          // 还原到 duck 之前的音量（幂等，不会越乘越大）
          if (player != null && _preDuckVolume != null) {
            player.setVolume(_preDuckVolume!, showIndicator: false);
            _preDuckVolume = null;
          }
        case .pause:
          if (_shouldResume) {
            _shouldResume = false;
            videoPlayerServiceHandler?.onPlay?.call() ??
                PlPlayerController.instance?.play();
          }
        case .unknown:
      }
    }
  }
}
