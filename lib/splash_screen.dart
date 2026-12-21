import 'dart:async';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

/// Écran de démarrage : la vidéo « Jamais seul face à un contrôle » (4,2 s),
/// puis l'application (/home).
///
/// - Vidéo muette, qui ne coupe pas la musique du téléphone.
/// - Toute la vidéo est visible sur tous les téléphones : rien n'est coupé.
///   Si l'écran n'a pas la même forme que la vidéo, le reste est rempli par
///   un dégradé du même bleu que les bords de la vidéo.
/// - Sécurité : si la vidéo ne se lance pas ou bloque, on passe à l'appli
///   (au plus tard après 7 s).
/// - Un appui sur l'écran passe directement à l'appli.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  // Couleurs des bords de la vidéo (haut → bas).
  static const _blueTop = Color(0xFF1946F4);
  static const _blueMid = Color(0xFF1B46D6);
  static const _blueLow = Color(0xFF1E3FA1);
  static const _blueBottom = Color(0xFF193891);

  late final VideoPlayerController _video;
  Timer? _safety;
  bool _ready = false;
  bool _left = false;

  @override
  void initState() {
    super.initState();

    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: _blueBottom,
      systemNavigationBarIconBrightness: Brightness.light,
    ));

    // Au pire, on n'attend jamais plus de 7 s.
    _safety = Timer(const Duration(seconds: 7), _goHome);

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
      setState(() => _ready = true);
    } catch (e) {
      debugPrint('Splash vidéo impossible : $e');
      // Vidéo illisible sur ce téléphone : on n'attend pas pour rien.
      Future.delayed(const Duration(milliseconds: 600), _goHome);
    }
  }

  void _onVideoTick() {
    final v = _video.value;
    if (v.hasError) {
      _goHome();
      return;
    }
    // Fin de la vidéo (petite marge : certains Android s'arrêtent juste avant).
    if (v.isInitialized &&
        v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 120)) {
      _goHome();
    }
  }

  void _goHome() {
    if (_left || !mounted) return;
    _left = true;
    _safety?.cancel();
    Navigator.of(context).pushReplacementNamed('/home');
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _goHome,
      child: Scaffold(
        backgroundColor: _blueTop,
        body: DecoratedBox(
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
              opacity: _ready ? 1 : 0,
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
