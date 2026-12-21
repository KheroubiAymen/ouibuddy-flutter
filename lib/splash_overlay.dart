import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// Vidéo de démarrage posée PAR-DESSUS le site (WebView), qui se charge
/// derrière pendant ce temps.
///
/// Elle disparaît en fondu seulement quand les deux sont prêts :
///   - la vidéo est finie (on garde sa dernière image, jamais d'écran noir) ;
///   - le site a fini de charger (jamais d'écran blanc).
/// Sécurité : au plus tard après 12 s, elle disparaît quand même.
/// Un appui sur l'écran saute la fin de la vidéo (on attend encore le site).
class SplashVideoOverlay extends StatefulWidget {
  const SplashVideoOverlay({
    super.key,
    required this.pageReady,
    required this.onFinished,
  });

  /// Le site est chargé derrière.
  final bool pageReady;

  /// Appelé après le fondu : l'overlay peut être retiré.
  final VoidCallback onFinished;

  @override
  State<SplashVideoOverlay> createState() => _SplashVideoOverlayState();
}

class _SplashVideoOverlayState extends State<SplashVideoOverlay> {
  // Couleurs des bords de la vidéo (haut → bas).
  static const _blueTop = Color(0xFF1946F4);
  static const _blueMid = Color(0xFF1B46D6);
  static const _blueLow = Color(0xFF1E3FA1);
  static const _blueBottom = Color(0xFF193891);

  late final VideoPlayerController _video;
  Timer? _safety;
  bool _videoShown = false;
  bool _videoEnded = false;
  bool _fading = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _safety = Timer(const Duration(seconds: 12), _fadeOut);

    _video = VideoPlayerController.asset(
      'assets/videos/splash.mp4',
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _video.addListener(_onVideoTick);
    _start();
  }

  Future<void> _start() async {
    try {
      await _video.initialize();
      if (!mounted) return;
      await _video.setVolume(0);
      await _video.play();
      setState(() => _videoShown = true);
    } catch (e) {
      debugPrint('Splash vidéo impossible : $e');
      _markVideoEnded(); // fond bleu jusqu'à ce que le site soit prêt
    }
  }

  void _onVideoTick() {
    final v = _video.value;
    if (v.hasError) {
      _markVideoEnded();
      return;
    }
    // Juste avant la fin : pause, pour garder la dernière image à l'écran
    // (certains Android affichent du noir une fois la vidéo terminée).
    if (!_videoEnded &&
        v.isInitialized &&
        v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 150)) {
      _video.pause();
      _markVideoEnded();
    }
  }

  void _markVideoEnded() {
    if (_videoEnded) return;
    _videoEnded = true;
    _maybeFinish();
  }

  @override
  void didUpdateWidget(covariant SplashVideoOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pageReady && !oldWidget.pageReady) _maybeFinish();
  }

  void _maybeFinish() {
    if (_videoEnded && widget.pageReady) _fadeOut();
  }

  void _fadeOut() {
    if (_fading || !mounted) return;
    _safety?.cancel();
    setState(() => _fading = true);
  }

  void _onFadeDone() {
    if (!_fading || _finished) return;
    _finished = true;
    widget.onFinished();
  }

  void _skip() {
    if (_video.value.isInitialized) _video.pause();
    _markVideoEnded();
  }

  @override
  void dispose() {
    _safety?.cancel();
    _video.removeListener(_onVideoTick);
    _video.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: _fading ? 0 : 1,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
      onEnd: _onFadeDone,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _skip,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [_blueTop, _blueMid, _blueLow, _blueBottom],
              stops: [0.0, 0.3, 0.9, 1.0],
            ),
          ),
          child: Center(
            child: AnimatedOpacity(
              opacity: _videoShown ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: _video.value.isInitialized
                  ? AspectRatio(
                      aspectRatio: _video.value.aspectRatio,
                      child: VideoPlayer(_video),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
