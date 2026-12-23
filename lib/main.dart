// main.dart (COMPLET) — corrigé pour: ✅ heure du téléphone + ✅ pas de cancel côté scheduling
// ⚠️ Important: ce main suppose que ton BackgroundNotificationService.dart est la version corrigée
// (celle que je t’ai envoyée) qui met la timezone du device via flutter_timezone ET qui n’utilise plus cancel.

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'evaluation_service.dart';
import 'evaluation_widgets.dart';
import 'evaluation_scheduler.dart';
import 'BackgroundNotificationService.dart';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'splash_overlay.dart';
import 'dart:async';
import 'notification_service.dart';
import 'dart:io';
import 'package:flutter_pdfview/flutter_pdfview.dart';
import 'package:path_provider/path_provider.dart';

// Permissions
import 'package:permission_handler/permission_handler.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'store_billing.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:workmanager/workmanager.dart';
import 'daily_digest_background.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

// ====== AJOUT: mode test digest (force l’envoi à chaque ouverture) ======
const bool kTestDigestAlways = false; // ⬅️ false en prod
// ✅ Debug: envoie 1 digest immédiat quand on arrive sur le dashboard
const bool kDebugInstantDigestOnDashboard = false; // ⬅️ mets false en prod

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Workmanager().initialize(
    callbackDispatcher,
    isInDebugMode: false,
  );

  await NotificationService.initialize();

  // ✅ IMPORTANT: init timezone/device + channel + scheduler
  await BackgroundNotificationService.initialize();

  // Plus de demande d'autorisations au premier lancement : la caméra et le micro
  // sont demandés quand le site en a besoin, les notifications dans le funnel
  // de l'appli (écran « On vous tient au courant ? ») ou après la connexion.

  // Abonnements Google Play : valide les achats en attente (sinon remboursés).
  StoreBilling.instance.start();

  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OuiBuddy',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      // La vidéo de démarrage est posée par-dessus le site (voir build) :
      // le site se charge derrière, plus d'écran noir ni blanc entre les deux.
      home: const WebViewPage(),
      routes: {
        '/home': (context) => const WebViewPage(),
      },
      debugShowCheckedModeBanner: false,
    );
  }
}

class UserProfile {
  final int? id;
  final String firstName;
  final String? lastName;
  final String? email;
  final int? userId;
  final bool loading;
  final bool isAuthenticated;

  UserProfile({
    this.id,
    required this.firstName,
    this.lastName,
    this.email,
    this.userId,
    this.loading = false,
    this.isAuthenticated = false,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'],
      firstName: json['first_name'] ?? 'Utilisateur',
      lastName: json['last_name'],
      email: json['email'],
      userId: json['user_id'],
      loading: false,
      isAuthenticated: true,
    );
  }

  factory UserProfile.loading() =>
      UserProfile(firstName: 'Chargement...', loading: true);
  factory UserProfile.defaultProfile() => UserProfile(
      firstName: 'Utilisateur', loading: false, isAuthenticated: false);
  factory UserProfile.notAuthenticated() => UserProfile(
      firstName: 'Non connecté', loading: false, isAuthenticated: false);
}

class WebViewPage extends StatefulWidget {
  const WebViewPage({super.key});

  @override
  State<WebViewPage> createState() => _WebViewPageState();
}

class _WebViewPageState extends State<WebViewPage> with WidgetsBindingObserver {
  late final WebViewController controller;
  bool isLoading = true;
  bool hasError = false;
  int retryCount = 0;
  bool _instantDigestSentThisSession = false;

  // Vidéo de démarrage par-dessus le site.
  bool _pageReady = false; // le site a fini de charger derrière la vidéo
  bool _splashGone = false; // la vidéo a disparu (fondu terminé)

  String? sessionToken;
  bool tokenRetrieved = false;
  bool isTokenRetrieval = false;
  int tokenRetrievalAttempts = 0;
  static const int maxTokenAttempts = 10;

  UserProfile userProfile = UserProfile.loading();
  bool notificationsInitialized = false;
  bool isCheckingAuth = false;
  List<Evaluation> upcomingEvaluations = [];
  EvaluationSummary? evaluationSummary;
  bool isLoadingEvaluations = false;
  String? evaluationError;
  bool showEvaluations = false;

  Map<String, bool> permissions = {
    'camera': false,
    'microphone': false,
    'storage': false,
    'photos': false,
  };
  bool permissionsInitialized = false;

  // ====== Script universel WebView (viewport, anti-zoom, lock focus champ #chapter) ======
  String get _wvFixScript => r'''
(function(){
  if (window.__wvFix) return; window.__wvFix = true;

  function ensureViewport(){
    try{
      var vp = document.querySelector('meta[name="viewport"]');
      if (!vp) {
        vp = document.createElement('meta');
        vp.name = 'viewport';
        document.head.appendChild(vp);
      }
      vp.setAttribute('content','width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover');
    }catch(e){}
  }

  function addCSS(css){
    try{
      var s = document.getElementById('wv-fixes-style');
      if (!s){
        s = document.createElement('style');
        s.id = 'wv-fixes-style';
        document.head.appendChild(s);
      }
      s.textContent = css;
    }catch(e){}
  }

  ensureViewport();
  addCSS(`
    html, body { height:100%; overscroll-behavior:contain; -webkit-text-size-adjust:100%; }
    input, textarea { font-size:16px !important; } /* évite zoom clavier iOS */
    #chapter { overflow-anchor:none; }             /* empêche "ancrage" auto */
  `);

  // Empêche pinch/double-tap zoom dans WebView
  try {
    window.addEventListener('gesturestart', function(e){ e.preventDefault(); }, {passive:false});
    window.addEventListener('dblclick', function(e){ e.preventDefault(); }, {passive:false});
    var lastTouch=0;
    window.addEventListener('touchend', function(e){
      var now=Date.now();
      if (now - lastTouch < 350) e.preventDefault();
      lastTouch=now;
    }, {passive:false});
  } catch(e){}

  // Verrou focus pour #chapter (champ 3) : ne "monte" plus
  function lockFocus(el){
    if (!el) return;
    try {
      var winY = window.scrollY || document.documentElement.scrollTop || 0;
      var scroller = document.scrollingElement || document.documentElement || document.body;
      var st = scroller ? scroller.scrollTop : 0;

      var prevOverflow = document.body.style.overflow;
      document.body.style.overflow = 'hidden'; // fige scroll le temps du focus

      try { el.focus({preventScroll:true}); } catch(_){ el.focus(); }

      // restauration scroll
      if (scroller) scroller.scrollTop = st;
      window.scrollTo(0, winY);

      setTimeout(function(){
        if (scroller) scroller.scrollTop = st;
        window.scrollTo(0, winY);
        document.body.style.overflow = prevOverflow || '';
      }, 220);
    } catch(e){}
  }

  function bindChapter(){
    try{
      var chap = document.getElementById('chapter');
      if (!chap || chap.__wvBinded) return;
      chap.__wvBinded = true;

      chap.addEventListener('pointerdown', function(e){
        e.preventDefault();
        lockFocus(chap);
      }, {passive:false});

      chap.addEventListener('focus', function(){
        lockFocus(chap);
      }, true);
    }catch(e){}
  }

  bindChapter();

  // si le champ arrive plus tard (SPA), on observe le DOM
  try{
    var mo = new MutationObserver(function(muts){
      for (var i=0;i<muts.length;i++){
        var n = muts[i].target;
        if (!n) continue;
        bindChapter();
      }
    });
    mo.observe(document.documentElement, {childList:true, subtree:true});
  }catch(e){}
})();
''';

  @override
  void initState() {
    super.initState();
    // La demande d'autorisation des notifications attend la fin de la vidéo
    // (voir _onSplashFinished) pour ne pas s'afficher par-dessus.
    initController();
    WidgetsBinding.instance.addObserver(this);
    _initializePermissions();
    _startTokenRetrieval();
  }

  Future<void> _initializePermissions() async {
    try {
      await _checkCurrentPermissions();
      setState(() => permissionsInitialized = true);
    } catch (e) {
      debugPrint('Erreur initialisation permissions: $e');
    }
  }

  Future<void> _sendInstantDigestOnDashboard() async {
    if (!kDebugInstantDigestOnDashboard) return;
    if (_instantDigestSentThisSession) return;
    if (userProfile.id == null) return;

    bool enabled = await NotificationService.areNotificationsEnabled();
    if (!enabled) {
      final granted = await NotificationService.requestPermissions();
      if (!granted) return;
      enabled = true;
      if (mounted) setState(() => notificationsInitialized = true);
    }

    final bool isParent = false;

    try {
      if (upcomingEvaluations.isNotEmpty) {
        final evalLights = upcomingEvaluations
            .map((e) => EvalLight(
                  id: e.id,
                  evaluationDate: e.evaluationDate,
                  description: e.description,
                  topic: e.topicCategory?.name,
                  formattedDate: e.evaluationDateFormatted,
                ))
            .toList();

        await NotificationService.showEvaluationDigestFromList(
          profileId: userProfile.id!,
          firstName: userProfile.firstName,
          evaluations: evalLights,
          isParent: isParent,
          force: true,
        );
      } else {
        final baseUrl = await _detectBaseUrl();
        await NotificationService.showEvaluationDigest(
          baseUrl: baseUrl,
          profileId: userProfile.id!,
          firstName: userProfile.firstName,
          isParent: isParent,
          force: true,
        );
      }

      _instantDigestSentThisSession = true;
    } catch (e) {
      debugPrint('❌ _sendInstantDigestOnDashboard error: $e');
    }
  }

  Future<void> _checkCurrentPermissions() async {
    final results = await Future.wait([
      Permission.camera.status,
      Permission.microphone.status,
      Permission.storage.status,
      Permission.photos.status,
    ]);

    setState(() {
      permissions['camera'] = results[0].isGranted;
      permissions['microphone'] = results[1].isGranted;
      permissions['storage'] = results[2].isGranted;
      permissions['photos'] = results[3].isGranted;
    });
  }

  Future<void> _testCamera() async {
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? image = await picker.pickImage(source: ImageSource.camera);
      setState(() => permissions['camera'] = image != null);
      if (mounted && image != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Photo prise: ${image.name}'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      setState(() => permissions['camera'] = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Permission caméra refusée ou erreur'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _testGallery() async {
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? image = await picker.pickImage(source: ImageSource.gallery);
      setState(() => permissions['photos'] = image != null);
      if (mounted && image != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Image sélectionnée: ${image.name}'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      setState(() => permissions['photos'] = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Permission galerie refusée ou erreur'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _testFilePicker() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'doc', 'docx', 'jpg', 'png'],
        allowMultiple: false,
      );
      setState(() => permissions['storage'] = result != null);
      if (mounted && result != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Fichier sélectionné: ${result.files.single.name}'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      setState(() => permissions['storage'] = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Permission fichiers refusée ou erreur'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _testMicrophone() async {
    try {
      final status = await Permission.microphone.request();
      setState(() => permissions['microphone'] = status.isGranted);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(status.isGranted
                ? 'Permission microphone accordée'
                : 'Permission microphone refusée'),
            backgroundColor: status.isGranted ? Colors.green : Colors.red,
          ),
        );
      }
    } catch (e) {
      setState(() => permissions['microphone'] = false);
    }
  }

  Future<void> _startTokenRetrieval() async {
    await Future.delayed(const Duration(seconds: 5));
    await _attemptTokenRetrieval();
  }

  Future<void> initializeNotifications() async {
    try {
      final bool enabled = await NotificationService.areNotificationsEnabled();
      setState(() => notificationsInitialized = enabled);
      if (enabled) return;
      // Funnel de l'appli : la question est posée par l'écran « notifications ».
      final url = await controller.currentUrl() ?? '';
      if (url.contains('/appli')) return;
      if (await Permission.notification.isPermanentlyDenied) {
        _showNotificationPermissionDialog();
        return;
      }
      final granted = await NotificationService.requestPermissions();
      if (mounted) setState(() => notificationsInitialized = granted);
    } catch (e) {
      setState(() => notificationsInitialized = false);
    }
  }

  void _showNotificationPermissionDialog() {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Notifications'),
        content: const Text(
            'Pour recevoir les notifications, autorisez-les dans les paramètres de votre appareil.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Plus tard')),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              await NotificationService.openNotificationSettings();
            },
            child: const Text('Ouvrir paramètres'),
          ),
        ],
      ),
    );
  }

  bool _isPdfUrl(String url) {
    try {
      final path = Uri.parse(url).path.toLowerCase();
      return path.endsWith('.pdf');
    } catch (_) {
      return url.toLowerCase().endsWith('.pdf');
    }
  }

  void initController() {
    controller = WebViewController(
      onPermissionRequest: (request) async {
        debugPrint('🔔 WebView permission request: ${request.types}');
        bool allGranted = true;

        for (final type in request.types) {
          PermissionStatus? status;
          if (type == WebViewPermissionResourceType.camera) {
            status = await Permission.camera.request();
            if (!status.isGranted) {
              allGranted = false;
              if (status.isPermanentlyDenied && mounted) {
                _showPermissionSettingsDialog('caméra');
              }
            }
          } else if (type == WebViewPermissionResourceType.microphone) {
            status = await Permission.microphone.request();
            if (!status.isGranted) {
              allGranted = false;
              if (status.isPermanentlyDenied && mounted) {
                _showPermissionSettingsDialog('microphone');
              }
            }
          }
        }

        if (allGranted) {
          request.grant();
        } else {
          request.deny();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Permissions caméra/micro refusées'),
                backgroundColor: Colors.red,
              ),
            );
          }
        }
      },
    )
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'BuddyApp',
        onMessageReceived: (JavaScriptMessage msg) => _onBuddyAppMessage(msg.message),
      )
      ..addJavaScriptChannel(
        'PdfBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          final pdfUrl = msg.message;
          debugPrint('📄 PdfBridge → $pdfUrl');
          _openPdfInViewer(pdfUrl);
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            setState(() {
              isLoading = true;
              hasError = false;
            });
            debugPrint('Page starting: $url');
          },
          onPageFinished: (url) async {
            setState(() {
              isLoading = false;
              // La page s'est chargée : on repart de zéro. Sans ça le compteur
              // cumule les erreurs de toute la session et finit par bloquer
              // l'app sur l'écran "Impossible de charger la page".
              retryCount = 0;
            });
            debugPrint('Page finished: $url');

            // 1er chargement du site : on laisse le temps à la page de
            // s'afficher, puis la vidéo peut disparaître.
            if (!_pageReady) {
              Future.delayed(const Duration(milliseconds: 400), () {
                if (mounted) setState(() => _pageReady = true);
              });
            }

            // ✅ Injection universelle
            try {
              await controller.runJavaScript(_wvFixScript);
            } catch (e) {
              debugPrint('JS inject fail: $e');
            }

            if (Platform.isAndroid) {
              await controller.runJavaScript(r'''
              (function () {
                if (window.__autoPdfHook) return;
                window.__autoPdfHook = true;

                function isPdfUrl(u){
                  try { return /\.pdf(\?|#|$)/i.test(new URL(u, location.href).toString()); }
                  catch(e){ return /\.pdf(\?|#|$)/i.test(u||''); }
                }
                function send(u){
                  try { PdfBridge.postMessage(new URL(u, location.href).toString()); } catch(e) {}
                }
                function closeModalAround(el){
                  try {
                    var modal = el && (el.closest('.fixed.inset-0') || el.closest('[class*="fixed"][class*="inset-0"]'));
                    var closeBtn = modal && modal.querySelector('button[aria-label="Fermer"]');
                    if (closeBtn) { closeBtn.click(); return; }
                    if (modal) { modal.style.display='none'; }
                  } catch(_) {}
                }
                function handleNode(el){
                  if (!el) return;
                  var t = (el.type || '').toLowerCase();
                  var u = el.src || el.data || '';
                  if (t === 'application/pdf' || isPdfUrl(u)) {
                    closeModalAround(el);
                    send(u);
                  }
                }
                document.querySelectorAll('embed,object,iframe').forEach(handleNode);

                function hookPdfLinks(root){
                  (root.querySelectorAll ? root : document).querySelectorAll('a[href$=".pdf"]').forEach(function(a){
                    if (a.__pdfHooked) return; a.__pdfHooked = true;
                    a.addEventListener('click', function(ev){
                      ev.preventDefault(); ev.stopPropagation();
                      closeModalAround(a);
                      send(a.href);
                    });
                  });
                }
                hookPdfLinks(document);

                var mo = new MutationObserver(function(muts){
                  muts.forEach(function(m){
                    m.addedNodes.forEach(function(n){
                      if (n.nodeType !== 1) return;
                      if (n.matches && n.matches('embed,object,iframe')) handleNode(n);
                      if (n.querySelectorAll) {
                        n.querySelectorAll('embed,object,iframe').forEach(handleNode);
                        hookPdfLinks(n);
                      }
                    });
                  });
                });
                mo.observe(document.documentElement, {childList:true, subtree:true});
              })();
            ''');

              await controller.runJavaScript(r'''
              (function(){
                if (window.__fileInputHook) return; window.__fileInputHook = true;

                function recordFromInput(inp){
                  try{
                    var accept=(inp.getAttribute('accept')||'').toLowerCase();
                    var captureRaw = inp.getAttribute('capture');
                    var capture = inp.hasAttribute('capture') || !!captureRaw;
                    var wantsImage = /image\//.test(accept);
                    var wantsVideo = /video\//.test(accept);
                    window.__lastFileIntent = {wantsImage:wantsImage, wantsVideo:wantsVideo, capture:capture};
                  }catch(e){}
                }

                document.addEventListener('click', function(ev){
                  var t = ev.target;
                  if (!t) return;

                  if (t.tagName==='INPUT' && t.type==='file'){ recordFromInput(t); return; }

                  var label = t.closest && t.closest('label');
                  if (label){
                    var inp = label.querySelector && label.querySelector('input[type=file]');
                    if (inp) recordFromInput(inp);
                  }
                }, true);
              })();
            ''');
            }

            if (!tokenRetrieved &&
                !isTokenRetrieval &&
                (url.contains('/dashboard') ||
                    url.contains('/301/dashboard'))) {
              Future.delayed(
                  const Duration(seconds: 2), _attemptTokenRetrieval);
            }
          },
          onWebResourceError: (error) {
            debugPrint(
                'Web resource error: ${error.errorCode} - ${error.description} '
                '(mainFrame: ${error.isForMainFrame})');

            // Ce callback se déclenche aussi pour les sous-ressources (images,
            // scripts, requêtes). Une image en 404 ne doit pas faire disparaître
            // toute la page : seul l'échec du document principal compte.
            if (error.isForMainFrame == false) return;

            if (error.errorCode == -1 ||
                error.description.contains('ERR_CACHE_MISS')) {
              if (retryCount < 3) {
                retryCount++;
                reloadPage();
              } else {
                setState(() {
                  hasError = true;
                  isLoading = false;
                  _pageReady = true; // on montre l'écran d'erreur
                });
              }
            }
          },
          onNavigationRequest: (request) {
            final url = request.url;
            debugPrint('Navigation vers: $url');

            if (_isPdfUrl(url)) {
              if (Platform.isAndroid) {
                _openPdfInViewer(url);
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            }

            // Inscription : dans l'appli, toujours le funnel de l'appli (paiement
            // par Google Play), jamais la page d'accueil du site ni les funnels
            // web (paiement par carte, interdit dans une appli des stores).
            if (_isWebSignupUrl(url)) {
              // Accueil du site → funnel de l'appli. Funnels web (paiement par
              // carte) → offre de l'appli (/appli/offre : le funnel si personne
              // n'est connecté, sinon l'offre du store pour ce compte).
              final path = Uri.parse(url).path;
              if (path.isEmpty || path == '/') {
                _loadFunnel();
              } else {
                controller.loadRequest(Uri.parse('https://ouibuddy.com/appli/offre'));
              }
              return NavigationDecision.prevent;
            }

            if (!url.startsWith('https://ouibuddy.com')) {
              if (url.contains('stripe') ||
                  url.contains('payment') ||
                  url.contains('checkout')) {
                debugPrint('Lien de paiement bloqué dans WebView: $url');
                return NavigationDecision.prevent;
              }
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
              return NavigationDecision.prevent;
            }

            return NavigationDecision.navigate;
          },
        ),
      );

    if (controller.platform is AndroidWebViewController) {
      final android = controller.platform as AndroidWebViewController;
      AndroidWebViewController.enableDebugging(true);
      android.setMediaPlaybackRequiresUserGesture(false);

      // 🔒 DÉSACTIVE COMPLÈTEMENT LE ZOOM
      android.setTextZoom(90);

      android.setOnShowFileSelector(_androidFilePicker);
    }

    controller.clearCache();
    _startWithAppUserAgent();
  }

  Future<Map<String, String>> _webCookiesHeaders() async {
    try {
      final raw =
          await controller.runJavaScriptReturningResult('document.cookie');
      var cookie = raw?.toString() ?? '';
      if (cookie.startsWith('"') && cookie.endsWith('"')) {
        cookie = cookie.substring(1, cookie.length - 1);
      }
      cookie = cookie.replaceAll(r'\"', '"');
      return cookie.isNotEmpty ? {'Cookie': cookie} : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _downloadPdfActual(String url) async {
    try {
      if (Platform.isAndroid) {
        var status = await Permission.storage.status;
        if (!status.isGranted) {
          status = await Permission.storage.request();
          if (!status.isGranted) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                    content: Text('Permission stockage requise'),
                    backgroundColor: Colors.red),
              );
            }
            return;
          }
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white)),
                SizedBox(width: 12),
                Text('Téléchargement en cours...'),
              ],
            ),
            duration: Duration(seconds: 30),
          ),
        );
      }

      final headers = await _webCookiesHeaders();
      final resp = await http.get(Uri.parse(url), headers: headers);
      if (resp.statusCode != 200) throw 'HTTP ${resp.statusCode}';

      Directory outDir;
      String fileName = url.split('/').last.split('?').first;
      if (Platform.isAndroid) {
        outDir = Directory('/storage/emulated/0/Download');
        if (!await outDir.exists()) {
          outDir = await getApplicationDocumentsDirectory();
        }
      } else {
        outDir = await getApplicationDocumentsDirectory();
      }

      final outFile = File('${outDir.path}/$fileName');
      await outFile.writeAsBytes(resp.bodyBytes);

      if (!mounted) return;
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('PDF téléchargé: $fileName'),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 3),
          action: SnackBarAction(
            label: 'Ouvrir',
            onPressed: () => launchUrl(Uri.file(outFile.path),
                mode: LaunchMode.externalApplication),
          ),
        ),
      );
    } catch (e) {
      debugPrint('❌ Erreur téléchargement: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Erreur: ${e.toString()}'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  void _openPdfInViewer(String url) async {
    try {
      final headers = await _webCookiesHeaders();
      final response = await http.get(Uri.parse(url), headers: headers);
      if (response.statusCode != 200) throw 'HTTP ${response.statusCode}';

      final dir = await getTemporaryDirectory();
      final file =
          File('${dir.path}/temp_${DateTime.now().millisecondsSinceEpoch}.pdf');
      await file.writeAsBytes(response.bodyBytes);

      if (!mounted) return;

      try {
        await controller.runJavaScript(
            'document.querySelector(\'button[aria-label="Fermer"]\')?.click();');
      } catch (_) {}

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => WillPopScope(
            onWillPop: () async {
              try {
                await controller.runJavaScript(
                    'document.querySelector(\'button[aria-label="Fermer"]\')?.click();');
              } catch (_) {}
              return true;
            },
            child: Scaffold(
              appBar: AppBar(
                title: const Text('PDF'),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.download),
                    onPressed: () => _openPdfExternal(url),
                  ),
                ],
              ),
              body: PDFView(
                filePath: file.path,
                enableSwipe: true,
                swipeHorizontal: false,
                autoSpacing: true,
                pageFling: true,
                onError: (e) => debugPrint('Erreur PDFView: $e'),
              ),
            ),
          ),
        ),
      );
    } catch (e) {
      debugPrint('Erreur ouverture PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur ouverture PDF: $e')),
        );
      }
    }
  }

  Future<void> _openPdfExternal(String url) async {
    try {
      final uri = Uri.parse(url);
      final can = await canLaunchUrl(uri);
      if (can) {
        final launched =
            await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (launched) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content: Text('Ouverture du PDF...'),
                  duration: Duration(seconds: 1),
                  backgroundColor: Colors.blue),
            );
          }
          return;
        }
      }
      _downloadPdf(url);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur ouverture PDF: ${e.toString()}'),
            backgroundColor: Colors.red,
            action: SnackBarAction(
                label: 'Télécharger', onPressed: () => _downloadPdf(url)),
          ),
        );
      }
    }
  }

  Future<void> _downloadPdf(String url) async {
    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white)),
                SizedBox(width: 12),
                Text('Téléchargement en cours...'),
              ],
            ),
            duration: Duration(seconds: 2),
          ),
        );
      }
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Erreur: ${e.toString()}'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<Map<String, bool>> _getLastFileIntent() async {
    try {
      final res = await controller.runJavaScriptReturningResult(r'''
      (function(){
        try{
          var d = window.__lastFileIntent || {};
          return JSON.stringify({
            wantsImage: !!d.wantsImage,
            wantsVideo: !!d.wantsVideo,
            capture:    !!d.capture
          });
        }catch(e){ return JSON.stringify({}); }
      })();
    ''');
      if (res == null) return {};
      var s = res.toString();
      if (s.startsWith('"') && s.endsWith('"')) {
        s = s.substring(1, s.length - 1);
      }
      s = s.replaceAll(r'\"', '"');
      final Map<String, dynamic> m = json.decode(s);
      return {
        'wantsImage': m['wantsImage'] == true,
        'wantsVideo': m['wantsVideo'] == true,
        'capture': m['capture'] == true,
      };
    } catch (_) {
      return {};
    }
  }

  Future<List<String>> _androidFilePicker(FileSelectorParams params) async {
    try {
      final accepts =
          (params.acceptTypes ?? const []).map((e) => e.toLowerCase()).toList();
      final pageIntent = await _getLastFileIntent();

      bool wantsImage = accepts.any((t) => t.contains('image')) ||
          (pageIntent['wantsImage'] ?? false);
      bool wantsVideo = accepts.any((t) => t.contains('video')) ||
          (pageIntent['wantsVideo'] ?? false);
      bool capture = (pageIntent['capture'] ?? false);
      bool multiple = params.mode == FileSelectorMode.openMultiple;

      // ✅ helper: path -> file:// uri (important pour WebView)
      String toFileUri(String path) => Uri.file(path).toString();

      // ✅ Android 13+ : permission photos (READ_MEDIA_IMAGES)
      Future<bool> ensureGalleryPermission() async {
        final p = await Permission.photos.request();
        if (p.isGranted) return true;

        // fallback Android < 13
        final s = await Permission.storage.request();
        return s.isGranted;
      }

      // ✅ Caméra
      Future<bool> ensureCamera() async {
        final cam = await Permission.camera.request();
        return cam.isGranted;
      }

      // ✅ RÉGLAGES COMPRESSION (IMPORTANT)
      // -> réduit la taille des photos, évite payload base64 énorme / timeout serveur
      const int kImageQuality = 60; // au lieu de 85
      const double kMaxWidth = 1280; // limite largeur

      // 1) CAPTURE IMAGE (caméra)
      if (wantsImage && capture && !wantsVideo) {
        if (!await ensureCamera()) return [];

        final picker = ImagePicker();
        final shot = await picker.pickImage(
          source: ImageSource.camera,
          imageQuality: kImageQuality,
          maxWidth: kMaxWidth,
        );

        if (shot == null) return [];
        debugPrint("📷 picked camera image: ${shot.path}");
        return [toFileUri(shot.path)];
      }

      // 2) CAPTURE VIDEO (caméra)
      if (wantsVideo && capture) {
        if (!await ensureCamera()) return [];

        final picker = ImagePicker();
        final clip = await picker.pickVideo(
          source: ImageSource.camera,
          maxDuration: const Duration(minutes: 5),
        );

        if (clip == null) return [];
        debugPrint("🎥 picked camera video: ${clip.path}");
        return [toFileUri(clip.path)];
      }

      // 3) GALERIE IMAGES
      if (wantsImage && !wantsVideo && !capture) {
        if (!await ensureGalleryPermission()) return [];

        final picker = ImagePicker();

        if (multiple) {
          final imgs = await picker.pickMultiImage(
            imageQuality: kImageQuality,
            maxWidth: kMaxWidth,
          );

          final paths = (imgs ?? const <XFile>[]).map((x) => x.path).toList();
          debugPrint("🖼️ picked gallery images: ${paths.length}");
          return paths.map(toFileUri).toList();
        } else {
          final img = await picker.pickImage(
            source: ImageSource.gallery,
            imageQuality: kImageQuality,
            maxWidth: kMaxWidth,
          );

          if (img == null) return [];
          debugPrint("🖼️ picked gallery image: ${img.path}");
          return [toFileUri(img.path)];
        }
      }

      // 4) FILE PICKER (PDF/DOC/IMG…)
      await ensureGalleryPermission(); // on tente, même si refus, filepicker peut parfois marcher

      final result = await FilePicker.platform.pickFiles(
        allowMultiple: multiple,
        type: (wantsImage || wantsVideo) ? FileType.media : FileType.custom,
        allowedExtensions: (wantsImage || wantsVideo)
            ? null
            : ['pdf', 'jpg', 'jpeg', 'png', 'doc', 'docx'],
      );

      if (result != null && result.files.isNotEmpty) {
        final paths = result.paths.whereType<String>().toList();
        debugPrint("📁 picked files: ${paths.length}");
        return paths.map(toFileUri).toList();
      }
    } catch (e) {
      debugPrint('❌ Erreur sélection fichier/caméra: $e');
    }

    return [];
  }

  void _showPermissionSettingsDialog(String permissionName) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Permission requise'),
        content: Text(
            'L\'accès à la $permissionName est requis. Vous avez refusé cette permission. '
            'Activez-la dans les paramètres de l\'application.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler')),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              await openAppSettings();
            },
            child: const Text('Ouvrir paramètres'),
          ),
        ],
      ),
    );
  }

  // ✅ URL avec cache-buster. /appli : funnel de l'appli si personne n'est
  // connecté ; le serveur renvoie directement vers Buddy sinon.
  void loadDirectUrl() => _loadFunnel();

  /// « BuddyApp » dans le user-agent : le site sait qu'il est dans l'appli
  /// (pas de paiement par carte, offre du store à la place ; App\Support\AppClient).
  Future<void> _startWithAppUserAgent() async {
    try {
      final ua = await controller.getUserAgent() ?? '';
      if (!ua.contains('BuddyApp')) {
        await controller.setUserAgent('$ua BuddyApp'.trim());
      }
    } catch (e) {
      debugPrint('User-agent: $e');
    }
    loadDirectUrl();
  }

  void _loadFunnel() => controller.loadRequest(Uri.parse(
      'https://ouibuddy.com/appli?wv=${DateTime.now().millisecondsSinceEpoch}'));

  /// Page d'accueil du site ou funnels d'inscription web (/inscription, /essai).
  bool _isWebSignupUrl(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host != 'ouibuddy.com') return false;
    final path = u.path;
    return path.isEmpty ||
        path == '/' ||
        path == '/inscription' ||
        path.startsWith('/inscription/') ||
        path == '/essai' ||
        path.startsWith('/essai/');
  }

  // ====== Pont avec le funnel de l'appli (canal JavaScript « BuddyApp ») ======
  // Messages de la page : { id, type, ... } (voir public/inscription/assets/js/
  // app-hooks.js côté Laravel). Réponse : window.buddyApp.receive({ id, ok, ... }).
  Future<void> _onBuddyAppMessage(String raw) async {
    Map<String, dynamic> m;
    try {
      m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    final id = m['id'];
    final store = StoreBilling.instance;
    Map<String, dynamic> reply;
    try {
      switch (m['type']) {
        case 'products':
          reply = {'ok': true, 'items': await store.products()};
          break;
        case 'buy':
          reply = await store.buy(
            product: '${m['product']}',
            basePlan: '${m['basePlan']}',
            offer: m['offer'] as String?,
          );
          break;
        case 'upgrade':
          reply = await store.upgrade(
            product: '${m['product']}',
            basePlan: '${m['basePlan']}',
          );
          break;
        case 'restore':
          reply = await store.restore();
          break;
        case 'redeem':
          await store.redeem();
          reply = {'ok': true};
          break;
        case 'notif':
          final granted = await NotificationService.requestPermissions();
          if (mounted) setState(() => notificationsInitialized = granted);
          reply = {'ok': true, 'granted': granted};
          break;
        default: // 'done' et messages inconnus
          reply = {'ok': true};
      }
    } catch (e) {
      debugPrint('BuddyApp ${m['type']}: $e');
      reply = {'ok': false, 'error': 'Une erreur est survenue. Réessaie.'};
    }
    reply['id'] = id;
    try {
      await controller.runJavaScript(
          'window.buddyApp && window.buddyApp.receive(${jsonEncode(reply)});');
    } catch (e) {
      debugPrint('BuddyApp réponse: $e');
    }
  }

  void reloadPage() {
    setState(() {
      isLoading = true;
      hasError = false;
      if (!tokenRetrieved) {
        userProfile = UserProfile.loading();
        isCheckingAuth = false;
      }
    });
    controller.reload();
  }

  Future<void> _attemptTokenRetrieval() async {
    if (isTokenRetrieval ||
        tokenRetrieved ||
        tokenRetrievalAttempts >= maxTokenAttempts) return;

    setState(() => isTokenRetrieval = true);
    tokenRetrievalAttempts++;

    try {
      final currentUrl =
          await controller.runJavaScriptReturningResult('window.location.href');
      final url = currentUrl?.toString().replaceAll('"', '') ?? '';

      final sessionInfo = await extractLaravelSession();

      bool hasValidSession = false;
      if (sessionInfo != null) {
        final activeSession = sessionInfo['hasActiveSession'];
        hasValidSession = activeSession == true ||
            (activeSession is String && activeSession.isNotEmpty);
      }

      if (hasValidSession) {
        await fetchUserProfileViaWebView();

        setState(() {
          tokenRetrieved = true;
          isTokenRetrieval = false;
        });

        if (userProfile.id != null) {
          await _setupNotificationsOnce();
        }
      } else {
        setState(() => isTokenRetrieval = false);

        if (tokenRetrievalAttempts < maxTokenAttempts) {
          Future.delayed(const Duration(seconds: 10), _attemptTokenRetrieval);
        } else {
          setState(() {
            userProfile = UserProfile.notAuthenticated();
          });
        }
      }
    } catch (e) {
      setState(() => isTokenRetrieval = false);
      if (tokenRetrievalAttempts < maxTokenAttempts) {
        Future.delayed(const Duration(seconds: 10), _attemptTokenRetrieval);
      }
    }
  }

  Future<String> _detectBaseUrl() async {
    try {
      final origin = await controller
          .runJavaScriptReturningResult('window.location.origin');
      var s = origin?.toString() ?? '';
      if (s.startsWith('"') && s.endsWith('"')) {
        s = s.substring(1, s.length - 1);
      }
      return s.isNotEmpty ? s : 'https://ouibuddy.com';
    } catch (_) {
      return 'https://ouibuddy.com';
    }
  }

  // ✅ (optionnel mais utile) : log pending pour vérifier que schedule est bien enregistré
  Future<void> _logPendingNotifs() async {
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      final pending = await plugin.pendingNotificationRequests();
      debugPrint('🧾 Pending IDs: ${pending.map((p) => p.id).toList()}');
    } catch (_) {}
  }

  Future<void> _setupNotificationsOnce() async {
    if (!Platform.isAndroid) return;
    if (userProfile.id == null) return;

    try {
      if (!notificationsInitialized) {
        final granted = await NotificationService.requestPermissions();
        if (!granted) return;

        if (mounted) {
          setState(() => notificationsInitialized = true);
        }
      }

      // 1) Récupère d'abord les évaluations
      await fetchUserEvaluations();

      // ✅ 2) Planifie le digest (heure du téléphone gérée dans BackgroundNotificationService)
      await BackgroundNotificationService.scheduleFromEvaluations(
        userProfile.firstName,
        userProfile.id!,
        upcomingEvaluations,
      );

      await _logPendingNotifs();

      // ✅ WorkManager config + planification (gérée dans daily_digest_background.dart)
      final baseUrl = await _detectBaseUrl();
      final headers = await _webCookiesHeaders();
      final cookie = headers['Cookie'] ?? '';

      await DailyDigestBackground.saveConfig(
        baseUrl: baseUrl,
        profileId: userProfile.id!,
        firstName: userProfile.firstName,
        cookie: cookie,
      );

      await DailyDigestBackground.scheduleNextRun();

      await NotificationService.showFridayRecapIfNeeded(
        baseUrl: await _detectBaseUrl(),
        profileId: userProfile.id!,
        firstName: userProfile.firstName,
        isParent: false,
        force: false,
      );

      // (Optionnel) Debug immédiat
      // await _sendInstantDigestOnDashboard();
    } catch (e) {
      debugPrint('Erreur configuration notifications: $e');
    }
  }

  Future<Map<String, dynamic>?> extractLaravelSession() async {
    try {
      final result = await controller.runJavaScriptReturningResult('''
      (function() {
        try {
          const cookies = document.cookie;
          const sessionInfo = {cookies, laravel_session:null, xsrf_token:null, csrf_token:null, hasSession:false};
          const cookieArray = cookies.split(';');
          for (let cookie of cookieArray) {
            const [name, value] = cookie.trim().split('=');
            if (name === 'laravel_session') { sessionInfo.laravel_session = value; sessionInfo.hasSession = true; }
            if (name === 'XSRF-TOKEN') { sessionInfo.xsrf_token = decodeURIComponent(value); }
          }
          const csrfMeta = document.querySelector('meta[name="csrf-token"]');
          if (csrfMeta) sessionInfo.csrf_token = csrfMeta.getAttribute('content');
          const currentUrl = window.location.href;
          const isOnDashboard = currentUrl.includes('/dashboard') || currentUrl.includes('/301/dashboard');
          sessionInfo.hasActiveSession = ((sessionInfo.laravel_session && (sessionInfo.xsrf_token || sessionInfo.csrf_token)) ||
                                         (isOnDashboard && sessionInfo.csrf_token)) ? true : false;
          return JSON.stringify(sessionInfo);
        } catch (error) {
          return JSON.stringify({error: error.message, hasActiveSession: false});
        }
      })()
    ''');

      if (result != null && result.toString() != 'null') {
        String cleanResult = result.toString();
        if (cleanResult.startsWith('"') && cleanResult.endsWith('"'))
          cleanResult = cleanResult.substring(1, cleanResult.length - 1);
        cleanResult =
            cleanResult.replaceAll('\\"', '"').replaceAll('\\\\', '\\');

        final sessionData = json.decode(cleanResult);
        if (sessionData['hasActiveSession'] == true) {
          sessionToken = sessionData['laravel_session'] ?? 'dashboard_session';
          return sessionData;
        }
      }
      return null;
    } catch (e) {
      debugPrint('Erreur extraction session: $e');
      return null;
    }
  }

  Future<void> fetchUserProfileViaWebView() async {
    try {
      final result = await controller.runJavaScriptReturningResult('''
      (function() {
        try {
          var csrfToken = document.querySelector('meta[name="csrf-token"]');
          if (!csrfToken) return JSON.stringify({ success: false, error: 'Token CSRF manquant' });
          var tokenValue = csrfToken.getAttribute('content');
          var xhr = new XMLHttpRequest();
          xhr.open('GET', '/profile/connected/basic', false);
          xhr.setRequestHeader('X-CSRF-TOKEN', tokenValue);
          xhr.setRequestHeader('Accept', 'application/json');
          xhr.setRequestHeader('Content-Type', 'application/json');
          xhr.setRequestHeader('X-Requested-With', 'XMLHttpRequest');
          try {
            xhr.send();
            if (xhr.status === 200) {
              var responseData = JSON.parse(xhr.responseText);
              return JSON.stringify({ success: true, data: responseData, status: xhr.status });
            } else {
              return JSON.stringify({ success: false, status: xhr.status, error: 'Erreur HTTP ' + xhr.status });
            }
          } catch (networkError) {
            return JSON.stringify({ success: false, error: 'Erreur réseau: ' + networkError.message });
          }
        } catch (globalError) {
          return JSON.stringify({ success: false, error: 'Erreur globale: ' + globalError.message });
        }
      })()
    ''');

      if (result != null && result.toString() != 'null') {
        await handleApiResponse(result.toString());
      }
    } catch (e) {
      debugPrint('Erreur récupération profil: $e');
    }
  }

  Future<void> handleApiResponse(String resultString) async {
    try {
      String cleanResult = resultString;
      if (cleanResult.startsWith('"') && cleanResult.endsWith('"'))
        cleanResult = cleanResult.substring(1, cleanResult.length - 1);
      cleanResult = cleanResult.replaceAll('\\"', '"').replaceAll('\\\\', '\\');
      final response = json.decode(cleanResult);

      if (response['success'] == true && response['data'] != null) {
        final apiData = response['data'];
        if (apiData['success'] == true && apiData['data'] != null) {
          final profileData = apiData['data'];
          setState(() => userProfile = UserProfile.fromJson(profileData));
        }
      }
    } catch (parseError) {
      debugPrint('Erreur parsing API: $parseError');
    }
  }

  Future<void> scheduleEvaluationNotifications() async {
    if (!notificationsInitialized || userProfile.id == null) return;
    try {
      await BackgroundNotificationService.scheduleFromEvaluations(
        userProfile.firstName,
        userProfile.id!,
        upcomingEvaluations,
      );
      await _logPendingNotifs();
    } catch (e) {
      debugPrint('Erreur programmation notifications: $e');
    }
  }

  Future<void> _checkBackgroundReminders() async {
    if (!tokenRetrieved || userProfile.id == null) return;
    try {
      await BackgroundNotificationService.checkAndReschedule(
        userProfile.firstName,
        userProfile.id!,
        upcomingEvaluations,
      );
      await _logPendingNotifs();
    } catch (e) {
      debugPrint('Erreur vérification rappels: $e');
    }
  }

  Future<void> testNotifications() async {
    if (!notificationsInitialized) {
      if (Platform.isIOS) {
        final bool granted = await NotificationService.requestPermissions();
        setState(() => notificationsInitialized = granted);
        if (!granted) {
          _showNotificationPermissionDialog();
          return;
        }
      } else {
        _showNotificationPermissionDialog();
        return;
      }
    }

    try {
      await NotificationService.showTestNotification(userProfile.firstName);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Notification de test envoyée !'),
              backgroundColor: Colors.blue,
              duration: Duration(seconds: 2)),
        );
      }
    } catch (e) {
      debugPrint('Erreur test notifications: $e');
    }
  }

  Future<void> fetchUserEvaluations() async {
    if (userProfile.id == null) return;

    setState(() {
      isLoadingEvaluations = true;
      evaluationError = null;
    });

    try {
      if (Platform.isIOS) {
        await fetchUserEvaluationsIOS();
      } else {
        await fetchUserEvaluationsAndroid();
      }
    } catch (e) {
      setState(() {
        evaluationError = 'Erreur: ${e.toString()}';
        isLoadingEvaluations = false;
        upcomingEvaluations = [];
        evaluationSummary = null;
        showEvaluations = false;
      });
    }
  }

  Future<void> fetchUserEvaluationsIOS() async {
    try {
      await controller.runJavaScript('''
        (function() {
          try {
            window.debugApiStatus = 'ios_attempting';
            window.debugApiData = null;
            var csrfMeta = document.querySelector('meta[name="csrf-token"]');
            if (!csrfMeta) { window.debugApiStatus = 'no_csrf'; return; }
            var tokenValue = csrfMeta.getAttribute('content');
            var xhr = new XMLHttpRequest();
            xhr.open('GET', '/api/upcoming-evaluations?days_ahead=14&include_today=true&per_page=50', false);
            xhr.setRequestHeader('Accept', 'application/json');
            xhr.setRequestHeader('Content-Type', 'application/json');
            xhr.setRequestHeader('X-CSRF-TOKEN', tokenValue);
            xhr.setRequestHeader('X-Requested-With', 'XMLHttpRequest');
            xhr.send();
            if (xhr.status === 200) {
              try {
                var jsonData = JSON.parse(xhr.responseText);
                window.debugApiData = jsonData;
                window.debugApiStatus = 'ios_success';
              } catch (parseError) {
                window.debugApiData = null;
                window.debugApiStatus = 'parse_error';
                window.debugApiError = parseError.message;
              }
            } else {
              window.debugApiData = null;
              window.debugApiStatus = 'http_error';
              window.debugApiError = 'HTTP ' + xhr.status;
            }
          } catch (error) {
            window.debugApiData = null;
            window.debugApiStatus = 'js_error';
            window.debugApiError = error.message;
          }
        })();
      ''');

      await Future.delayed(const Duration(seconds: 3));
      await processEvaluationResults();
    } catch (e) {
      setState(() {
        evaluationError = 'Erreur iOS: ${e.toString()}';
        isLoadingEvaluations = false;
      });
    }
  }

  Future<void> fetchUserEvaluationsAndroid() async {
    await controller.runJavaScript('''
      fetch('/api/upcoming-evaluations?days_ahead=14&include_today=true&per_page=50', {
        method: 'GET',
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'X-CSRF-TOKEN': document.querySelector('meta[name="csrf-token"]')?.content || '',
          'X-Requested-With': 'XMLHttpRequest'
        },
        credentials: 'same-origin'
      })
      .then(function(response) { return response.text(); })
      .then(function(rawText) {
        try {
          const jsonData = JSON.parse(rawText);
          window.debugApiData = jsonData;
          window.debugApiStatus = 'success';
        } catch (parseError) {
          window.debugApiData = null;
          window.debugApiStatus = 'parse_error';
          window.debugApiError = parseError.message;
        }
      })
      .catch(function(error) {
        window.debugApiData = null;
        window.debugApiStatus = 'fetch_error';
        window.debugApiError = error.message;
      });
    ''');

    await Future.delayed(const Duration(seconds: 3));
    await processEvaluationResults();
  }

  Future<void> processEvaluationResults() async {
    final debugInfo = await controller.runJavaScriptReturningResult('''
      JSON.stringify({
        status: window.debugApiStatus || 'unknown',
        hasData: window.debugApiData !== null && window.debugApiData !== undefined,
        error: window.debugApiError || null,
        dataType: window.debugApiData ? typeof window.debugApiData : null,
        dataStatus: window.debugApiData ? window.debugApiData.status : null,
        dataCount: window.debugApiData && window.debugApiData.data ? window.debugApiData.data.length : null
      })
    ''');

    if (debugInfo != null) {
      try {
        String cleanDebugInfo = debugInfo.toString();
        if (cleanDebugInfo.startsWith('"') && cleanDebugInfo.endsWith('"')) {
          cleanDebugInfo =
              cleanDebugInfo.substring(1, cleanDebugInfo.length - 1);
        }
        cleanDebugInfo = cleanDebugInfo.replaceAll('\\"', '"');

        final debug = json.decode(cleanDebugInfo);

        if ((debug['status'] == 'success' ||
                debug['status'] == 'ios_success') &&
            debug['hasData'] == true) {
          final fullData = await controller.runJavaScriptReturningResult('''
            window.debugApiData ? JSON.stringify(window.debugApiData) : null
          ''');

          if (fullData != null) {
            String cleanData = fullData.toString();
            if (cleanData.startsWith('"') && cleanData.endsWith('"')) {
              cleanData = cleanData.substring(1, cleanData.length - 1);
            }
            cleanData = cleanData.replaceAll('\\"', '"');
            cleanData = cleanData.replaceAll('\\\\', '\\');

            final apiData = json.decode(cleanData);

            final evaluations = EvaluationService.parseEvaluations(apiData);
            final summary = EvaluationService.parseSummary(apiData);

            setState(() {
              upcomingEvaluations = evaluations;
              evaluationSummary = summary;
              isLoadingEvaluations = false;
              showEvaluations = true;
              evaluationError = null;
            });
          }
        }
      } catch (e) {
        rethrow;
      }
    }
  }

  Future<void> _scheduleDailyDigestFromCurrentList() async {
    if (!notificationsInitialized || userProfile.id == null) return;

    final evalLights = upcomingEvaluations
        .map((e) => EvalLight(
              id: e.id,
              evaluationDate: e.evaluationDate,
              description: e.description,
              topic: e.topicCategory?.name,
              formattedDate: e.evaluationDateFormatted,
            ))
        .toList();

    await NotificationService.scheduleDailyDigestFromListAt18(
      profileId: userProfile.id!,
      firstName: userProfile.firstName,
      evaluations: evalLights,
      isParent: false,
    );
  }

  void _showEvaluationsBottomSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.8,
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              height: 4,
              width: 40,
              decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2)),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(Icons.school, color: Colors.blue),
                  const SizedBox(width: 8),
                  const Text('Mes évaluations',
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  IconButton(
                      onPressed: () => fetchUserEvaluations(),
                      icon: Icon(Icons.refresh,
                          color: isLoadingEvaluations
                              ? Colors.orange
                              : Colors.blue)),
                  IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: EvaluationsList(
                evaluations: upcomingEvaluations,
                summary: evaluationSummary,
                isLoading: isLoadingEvaluations,
                errorMessage: evaluationError,
                onRefresh: fetchUserEvaluations,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.resumed:
        // ✅ important: si le système a supprimé les pending (reboot / kill / OEM),
        // on re-check sans cancel.
        if (tokenRetrieved) {
          Future.microtask(() async => _checkBackgroundReminders());
        }

        if (userProfile.id != null && notificationsInitialized) {
          Future.microtask(() async {
            final baseUrl = await _detectBaseUrl();

            await NotificationService.showFridayRecapIfNeeded(
              baseUrl: baseUrl,
              profileId: userProfile.id!,
              firstName: userProfile.firstName,
              isParent: false,
            );

            if (kTestDigestAlways) {
              await NotificationService.clearTodayDigestLock(userProfile.id!);

              if (upcomingEvaluations.isNotEmpty) {
                final evalLights = upcomingEvaluations
                    .map((e) => EvalLight(
                          id: e.id,
                          evaluationDate: e.evaluationDate,
                          description: e.description,
                          topic: e.topicCategory?.name,
                          formattedDate: e.evaluationDateFormatted,
                        ))
                    .toList();

                await NotificationService.showEvaluationDigestFromList(
                  profileId: userProfile.id!,
                  firstName: userProfile.firstName,
                  evaluations: evalLights,
                  isParent: false,
                  force: true,
                );
              } else {
                await NotificationService.showEvaluationDigest(
                  baseUrl: baseUrl,
                  profileId: userProfile.id!,
                  firstName: userProfile.firstName,
                  isParent: false,
                  force: true,
                );
              }
            }
          });
        }
        break;

      default:
        break;
    }
  }

  void _onSplashFinished() {
    if (!mounted) return;
    setState(() => _splashGone = true);
    initializeNotifications();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            child: Stack(
              children: [
                WebViewWidget(controller: controller),
                if (hasError)
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.red, size: 50),
                        const SizedBox(height: 20),
                        const Text('Impossible de charger la page'),
                        const SizedBox(height: 20),
                        ElevatedButton.icon(
                          onPressed: () {
                            retryCount = 0;
                            loadDirectUrl();
                          },
                          icon: const Icon(Icons.refresh),
                          label: const Text('Réessayer'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Vidéo de démarrage, plein écran, par-dessus le site qui se
          // charge derrière. Elle part en fondu quand vidéo finie + site prêt.
          if (!_splashGone)
            Positioned.fill(
              child: SplashVideoOverlay(
                pageReady: _pageReady,
                onFinished: _onSplashFinished,
              ),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
