import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:ffmpeg_kit_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter/return_code.dart';

List<CameraDescription> cameras = [];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));
  try {
    cameras = await availableCameras();
  } catch (e) {
    debugPrint('Camera init error: $e');
  }
  runApp(const RikaApp());
}

// ─────────────────────────────────────────────
// CONSTANTS & THEME
// ─────────────────────────────────────────────
const kTeal = Color(0xFF4CB5C4);
const kDark = Color(0xFF0D0D0D);
const kCard = Color(0xFF1A1A1A);
const kCard2 = Color(0xFF242424);

class RikaApp extends StatelessWidget {
  const RikaApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Rika Events',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kDark,
        primaryColor: kTeal,
        colorScheme: const ColorScheme.dark(primary: kTeal, secondary: kTeal),
        fontFamily: 'sans-serif',
      ),
      home: const SplashScreen(),
    );
  }
}

// ─────────────────────────────────────────────
// SPLASH SCREEN
// ─────────────────────────────────────────────
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _ac;
  late Animation<double> _fade, _scale;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));
    _fade = CurvedAnimation(parent: _ac, curve: Curves.easeIn);
    _scale = Tween<double>(begin: 0.7, end: 1.0)
        .animate(CurvedAnimation(parent: _ac, curve: Curves.elasticOut));
    _ac.forward();
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) {
        Navigator.pushReplacement(
            context, MaterialPageRoute(builder: (_) => const RecorderScreen()));
      }
    });
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kDark,
      body: Center(
        child: FadeTransition(
          opacity: _fade,
          child: ScaleTransition(
            scale: _scale,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: kTeal, width: 2),
                    boxShadow: [
                      BoxShadow(
                          color: kTeal.withOpacity(0.3),
                          blurRadius: 30,
                          spreadRadius: 5)
                    ],
                  ),
                  child: ClipOval(
                    child: Image.asset('assets/images/logo.png',
                        fit: BoxFit.cover),
                  ),
                ),
                const SizedBox(height: 28),
                const Text('RIKA EVENTS',
                    style: TextStyle(
                        color: kTeal,
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 4)),
                const SizedBox(height: 8),
                const Text('Luxury in every layer,\nPerfection in every plan.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: Colors.white54,
                        fontSize: 13,
                        height: 1.6)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// WATERMARK SETTINGS MODEL
// ─────────────────────────────────────────────
enum WatermarkType { companyLogo, customLogo, text, none }

enum WatermarkPosition { topLeft, topRight, bottomLeft, bottomRight, center }

class WatermarkSettings {
  WatermarkType type;
  String customText;
  String? customLogoPath;
  WatermarkPosition position;
  double opacity;

  WatermarkSettings({
    this.type = WatermarkType.companyLogo,
    this.customText = 'RIKA EVENTS',
    this.customLogoPath,
    this.position = WatermarkPosition.topRight,
    this.opacity = 0.75,
  });
}

// ─────────────────────────────────────────────
// MAIN RECORDER SCREEN
// ─────────────────────────────────────────────
class RecorderScreen extends StatefulWidget {
  const RecorderScreen({super.key});
  @override
  State<RecorderScreen> createState() => _RecorderScreenState();
}

class _RecorderScreenState extends State<RecorderScreen>
    with WidgetsBindingObserver {
  // Camera
  CameraController? _cam;
  bool _camReady = false;
  bool _isFront = false;

  // Recording
  bool _recording = false;
  int _selectedSecs = 15;
  int _secsLeft = 15;
  Timer? _timer;
  XFile? _rawVideo;
  XFile? _finalVideo; // after ffmpeg watermark burn

  // Watermark
  final WatermarkSettings _wm = WatermarkSettings();
  bool _showWmPreview = true;

  // Processing
  bool _processing = false;
  String _processingMsg = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initCam();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_camReady) return;
    if (state == AppLifecycleState.inactive) {
      _cam?.dispose();
      setState(() => _camReady = false);
    } else if (state == AppLifecycleState.resumed) {
      _initCam(front: _isFront);
    }
  }

  Future<void> _initCam({bool front = false}) async {
    if (cameras.isEmpty) return;
    final perms = await [Permission.camera, Permission.microphone].request();
    if (perms.values.any((s) => s.isDenied)) return;

    int idx = 0;
    if (front && cameras.length > 1) idx = 1;

    final ctrl = CameraController(
      cameras[idx],
      ResolutionPreset.high,
      enableAudio: true,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    try {
      await _cam?.dispose();
      _cam = ctrl;
      await _cam!.initialize();
      if (mounted) setState(() { _camReady = true; _isFront = front; });
    } catch (e) {
      debugPrint('Cam error: $e');
    }
  }

  // ── RECORDING ──────────────────────────────
  Future<void> _startRec() async {
    if (!_camReady || _recording) return;
    try {
      await _cam!.startVideoRecording();
      setState(() { _recording = true; _secsLeft = _selectedSecs; _rawVideo = null; _finalVideo = null; });
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) { t.cancel(); return; }
        if (_secsLeft > 1) {
          setState(() => _secsLeft--);
        } else {
          t.cancel();
          _stopRec();
        }
      });
    } catch (e) {
      debugPrint('Start rec error: $e');
    }
  }

  Future<void> _stopRec() async {
    if (_cam == null || !(_cam!.value.isRecording)) return;
    _timer?.cancel();
    try {
      final file = await _cam!.stopVideoRecording();
      setState(() { _recording = false; _rawVideo = file; });
      await _processVideo(file);
    } catch (e) {
      debugPrint('Stop rec error: $e');
      setState(() => _recording = false);
    }
  }

  // ── VIDEO PROCESSING (FFMPEG WATERMARK BURN) ──
  Future<void> _processVideo(XFile raw) async {
    setState(() { _processing = true; _processingMsg = 'Burning watermark into video...'; });

    try {
      final dir = await getTemporaryDirectory();
      final outPath = p.join(dir.path, 'rika_${DateTime.now().millisecondsSinceEpoch}.mp4');

      String ffmpegCmd = '';

      if (_wm.type == WatermarkType.none) {
        // No watermark – just copy
        ffmpegCmd = '-i "${raw.path}" -c copy "$outPath"';
      } else if (_wm.type == WatermarkType.text) {
        // Text watermark
        final text = _wm.customText.isEmpty ? 'RIKA EVENTS' : _wm.customText;
        final pos = _ffmpegTextPos(_wm.position);
        ffmpegCmd = '-i "${raw.path}" '
            '-vf "drawtext=text=\'$text\':fontcolor=0x4CB5C4:fontsize=36:'
            'box=1:boxcolor=black@0.4:boxborderw=6:$pos:alpha=${_wm.opacity}" '
            '-codec:a copy "$outPath"';
      } else {
        // Logo watermark (company logo or custom)
        String logoPath = 'assets/images/logo.png';
        if (_wm.type == WatermarkType.customLogo && _wm.customLogoPath != null) {
          logoPath = _wm.customLogoPath!;
        } else {
          // Copy asset to temp for ffmpeg
          final byteData = await rootBundle.load('assets/images/logo.png');
          final tmpLogo = File(p.join(dir.path, 'wm_logo.png'));
          await tmpLogo.writeAsBytes(byteData.buffer.asUint8List());
          logoPath = tmpLogo.path;
        }
        final pos = _ffmpegOverlayPos(_wm.position);
        ffmpegCmd = '-i "${raw.path}" -i "$logoPath" '
            '-filter_complex "[1:v]scale=160:-1,format=rgba,colorchannelmixer=aa=${_wm.opacity}[wm];'
            '[0:v][wm]overlay=$pos" '
            '-codec:a copy "$outPath"';
      }

      final session = await FFmpegKit.execute(ffmpegCmd);
      final rc = await session.getReturnCode();

      if (ReturnCode.isSuccess(rc)) {
        setState(() { _finalVideo = XFile(outPath); _processing = false; });
        _showShareSheet();
      } else {
        // FFmpeg failed — fallback: use raw video
        debugPrint('FFmpeg failed, using raw video');
        setState(() { _finalVideo = raw; _processing = false; });
        _showShareSheet();
      }
    } catch (e) {
      debugPrint('Process error: $e');
      setState(() { _finalVideo = raw; _processing = false; });
      _showShareSheet();
    }
  }

  String _ffmpegTextPos(WatermarkPosition pos) {
    switch (pos) {
      case WatermarkPosition.topLeft: return 'x=20:y=20';
      case WatermarkPosition.topRight: return 'x=w-tw-20:y=20';
      case WatermarkPosition.bottomLeft: return 'x=20:y=h-th-20';
      case WatermarkPosition.bottomRight: return 'x=w-tw-20:y=h-th-20';
      case WatermarkPosition.center: return 'x=(w-tw)/2:y=(h-th)/2';
    }
  }

  String _ffmpegOverlayPos(WatermarkPosition pos) {
    switch (pos) {
      case WatermarkPosition.topLeft: return '20:20';
      case WatermarkPosition.topRight: return 'W-w-20:20';
      case WatermarkPosition.bottomLeft: return '20:H-h-20';
      case WatermarkPosition.bottomRight: return 'W-w-20:H-h-20';
      case WatermarkPosition.center: return '(W-w)/2:(H-h)/2';
    }
  }

  // ── SHARE SHEET ──────────────────────────────
  void _showShareSheet() {
    if (_finalVideo == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareSheet(videoFile: _finalVideo!),
    );
  }

  // ── PICK CUSTOM LOGO ──────────────────────────
  Future<void> _pickLogo() async {
    final picker = ImagePicker();
    final img = await picker.pickImage(source: ImageSource.gallery);
    if (img != null) {
      setState(() {
        _wm.customLogoPath = img.path;
        _wm.type = WatermarkType.customLogo;
      });
    }
  }

  // ── WATERMARK SETTINGS SHEET ─────────────────
  void _openWmSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => WatermarkSettingsSheet(
        settings: _wm,
        onPickLogo: _pickLogo,
        onChanged: () => setState(() {}),
      ),
    );
  }

  // ─────────────────────────────────────────────
  // BUILD
  // ─────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        // ── Camera Preview ──
        if (_camReady)
          Positioned.fill(child: CameraPreview(_cam!))
        else
          const Positioned.fill(
              child: Center(
                  child: CircularProgressIndicator(color: kTeal))),

        // ── Top gradient ──
        Positioned(
          top: 0, left: 0, right: 0,
          child: Container(
            height: 120,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black87, Colors.transparent],
              ),
            ),
          ),
        ),

        // ── Top bar ──
        Positioned(
          top: 0, left: 0, right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  // Logo
                  Container(
                    height: 42, width: 42,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: kTeal.withOpacity(0.6), width: 1.5),
                    ),
                    child: ClipOval(
                      child: Image.asset('assets/images/logo.png', fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('RIKA EVENTS',
                          style: TextStyle(color: kTeal, fontWeight: FontWeight.w800,
                              fontSize: 14, letterSpacing: 2)),
                      Text('Video Portal',
                          style: TextStyle(color: Colors.white38, fontSize: 11)),
                    ],
                  ),
                  const Spacer(),
                  // REC badge
                  if (_recording)
                    _RecBadge(seconds: _secsLeft),
                  const SizedBox(width: 8),
                  // Flip camera
                  if (cameras.length > 1)
                    _IconBtn(
                      icon: Icons.flip_camera_ios_rounded,
                      onTap: _recording ? null : () => _initCam(front: !_isFront),
                    ),
                  const SizedBox(width: 6),
                  // Watermark settings
                  _IconBtn(
                    icon: Icons.tune_rounded,
                    onTap: _recording ? null : _openWmSettings,
                    highlight: true,
                  ),
                ],
              ),
            ),
          ),
        ),

        // ── Watermark Preview Overlay ──
        if (_showWmPreview && _camReady)
          _WatermarkOverlay(settings: _wm),

        // ── Processing overlay ──
        if (_processing)
          Positioned.fill(
            child: Container(
              color: Colors.black.withOpacity(0.75),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 56, height: 56,
                      child: CircularProgressIndicator(
                          color: kTeal, strokeWidth: 3),
                    ),
                    const SizedBox(height: 20),
                    Text(_processingMsg,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 14)),
                  ],
                ),
              ),
            ),
          ),

        // ── Bottom controls ──
        Positioned(
          bottom: 0, left: 0, right: 0,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Colors.black, Colors.black87, Colors.transparent],
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Duration selector
                    _DurationPicker(
                      selected: _selectedSecs,
                      disabled: _recording,
                      onSelect: (v) => setState(() {
                        _selectedSecs = v;
                        _secsLeft = v;
                      }),
                    ),
                    const SizedBox(height: 20),

                    // Record button row
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        // Watermark toggle
                        _ToggleBtn(
                          icon: _showWmPreview
                              ? Icons.branding_watermark
                              : Icons.branding_watermark_outlined,
                          label: 'Watermark',
                          active: _showWmPreview,
                          onTap: () =>
                              setState(() => _showWmPreview = !_showWmPreview),
                        ),

                        // Main record button
                        _RecordButton(
                          recording: _recording,
                          progress: _recording
                              ? 1 - (_secsLeft / _selectedSecs)
                              : 0.0,
                          onTap: _recording ? _stopRec : _startRec,
                        ),

                        // Last video / gallery
                        _ToggleBtn(
                          icon: Icons.video_library_rounded,
                          label: 'Preview',
                          active: false,
                          onTap: _finalVideo != null
                              ? _showShareSheet
                              : null,
                        ),
                      ],
                    ),

                    const SizedBox(height: 8),
                    Text(
                      _recording
                          ? '${_secsLeft}s remaining — tap ■ to stop'
                          : 'Tap ● to start recording',
                      style: TextStyle(
                          color: _recording
                              ? Colors.red[300]
                              : Colors.white38,
                          fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cam?.dispose();
    _timer?.cancel();
    super.dispose();
  }
}

// ─────────────────────────────────────────────
// WATERMARK OVERLAY WIDGET
// ─────────────────────────────────────────────
class _WatermarkOverlay extends StatelessWidget {
  final WatermarkSettings settings;
  const _WatermarkOverlay({required this.settings});

  @override
  Widget build(BuildContext context) {
    if (settings.type == WatermarkType.none) return const SizedBox.shrink();

    Widget child;
    if (settings.type == WatermarkType.text) {
      child = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.45),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          settings.customText.isEmpty ? 'RIKA EVENTS' : settings.customText,
          style: const TextStyle(
              color: kTeal, fontWeight: FontWeight.bold, fontSize: 15),
        ),
      );
    } else if (settings.type == WatermarkType.customLogo &&
        settings.customLogoPath != null) {
      child = Image.file(File(settings.customLogoPath!), width: 110);
    } else {
      child = Image.asset('assets/images/logo.png', width: 110);
    }

    AlignmentGeometry alignment;
    switch (settings.position) {
      case WatermarkPosition.topLeft:
        alignment = Alignment.topLeft;
        break;
      case WatermarkPosition.topRight:
        alignment = Alignment.topRight;
        break;
      case WatermarkPosition.bottomLeft:
        alignment = Alignment.bottomLeft;
        break;
      case WatermarkPosition.bottomRight:
        alignment = Alignment.bottomRight;
        break;
      case WatermarkPosition.center:
        alignment = Alignment.center;
        break;
    }

    EdgeInsets padding;
    switch (settings.position) {
      case WatermarkPosition.topLeft:
        padding = const EdgeInsets.only(top: 100, left: 16);
        break;
      case WatermarkPosition.topRight:
        padding = const EdgeInsets.only(top: 100, right: 16);
        break;
      case WatermarkPosition.bottomLeft:
        padding = const EdgeInsets.only(bottom: 180, left: 16);
        break;
      case WatermarkPosition.bottomRight:
        padding = const EdgeInsets.only(bottom: 180, right: 16);
        break;
      case WatermarkPosition.center:
        padding = EdgeInsets.zero;
        break;
    }

    return Positioned.fill(
      child: Padding(
        padding: padding,
        child: Align(
          alignment: alignment,
          child: Opacity(opacity: settings.opacity, child: child),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// WATERMARK SETTINGS SHEET
// ─────────────────────────────────────────────
class WatermarkSettingsSheet extends StatefulWidget {
  final WatermarkSettings settings;
  final VoidCallback onPickLogo;
  final VoidCallback onChanged;

  const WatermarkSettingsSheet({
    super.key,
    required this.settings,
    required this.onPickLogo,
    required this.onChanged,
  });

  @override
  State<WatermarkSettingsSheet> createState() => _WatermarkSettingsSheetState();
}

class _WatermarkSettingsSheetState extends State<WatermarkSettingsSheet> {
  late TextEditingController _textCtrl;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.settings.customText);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        left: 24, right: 24, top: 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle
            Center(
              child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 20),
            const Text('Watermark Settings',
                style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 18)),
            const SizedBox(height: 20),

            // Type selector
            const Text('TYPE', style: TextStyle(color: Colors.white38, fontSize: 11, letterSpacing: 1.5)),
            const SizedBox(height: 10),
            Row(
              children: [
                _TypeChip(
                  label: 'Company\nLogo',
                  icon: Icons.business,
                  selected: widget.settings.type == WatermarkType.companyLogo,
                  onTap: () => setState(() {
                    widget.settings.type = WatermarkType.companyLogo;
                    widget.onChanged();
                  }),
                ),
                const SizedBox(width: 8),
                _TypeChip(
                  label: 'Custom\nLogo',
                  icon: Icons.image_rounded,
                  selected: widget.settings.type == WatermarkType.customLogo,
                  onTap: () {
                    widget.onPickLogo();
                    setState(() { widget.onChanged(); });
                  },
                ),
                const SizedBox(width: 8),
                _TypeChip(
                  label: 'Text\nOnly',
                  icon: Icons.text_fields_rounded,
                  selected: widget.settings.type == WatermarkType.text,
                  onTap: () => setState(() {
                    widget.settings.type = WatermarkType.text;
                    widget.onChanged();
                  }),
                ),
                const SizedBox(width: 8),
                _TypeChip(
                  label: 'None',
                  icon: Icons.block_rounded,
                  selected: widget.settings.type == WatermarkType.none,
                  onTap: () => setState(() {
                    widget.settings.type = WatermarkType.none;
                    widget.onChanged();
                  }),
                ),
              ],
            ),

            // Custom text field
            if (widget.settings.type == WatermarkType.text) ...[
              const SizedBox(height: 16),
              const Text('WATERMARK TEXT',
                  style: TextStyle(color: Colors.white38, fontSize: 11, letterSpacing: 1.5)),
              const SizedBox(height: 8),
              TextField(
                controller: _textCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'e.g. RIKA EVENTS',
                  hintStyle: const TextStyle(color: Colors.white24),
                  filled: true,
                  fillColor: kCard2,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none),
                  focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: kTeal)),
                ),
                onChanged: (v) {
                  widget.settings.customText = v;
                  widget.onChanged();
                },
              ),
            ],

            // Custom logo preview
            if (widget.settings.type == WatermarkType.customLogo &&
                widget.settings.customLogoPath != null) ...[
              const SizedBox(height: 16),
              Row(children: [
                ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.file(File(widget.settings.customLogoPath!),
                        height: 60, width: 60, fit: BoxFit.cover)),
                const SizedBox(width: 12),
                TextButton.icon(
                  onPressed: () {
                    widget.onPickLogo();
                    setState(() {});
                  },
                  icon: const Icon(Icons.swap_horiz, color: kTeal),
                  label: const Text('Change Logo',
                      style: TextStyle(color: kTeal)),
                ),
              ]),
            ],

            const SizedBox(height: 20),

            // Position selector
            const Text('POSITION',
                style: TextStyle(color: Colors.white38, fontSize: 11, letterSpacing: 1.5)),
            const SizedBox(height: 10),
            _PositionPicker(
              selected: widget.settings.position,
              onSelect: (pos) => setState(() {
                widget.settings.position = pos;
                widget.onChanged();
              }),
            ),

            const SizedBox(height: 20),

            // Opacity slider
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('OPACITY',
                    style: TextStyle(color: Colors.white38, fontSize: 11, letterSpacing: 1.5)),
                Text('${(widget.settings.opacity * 100).round()}%',
                    style: const TextStyle(color: kTeal, fontSize: 13)),
              ],
            ),
            Slider(
              value: widget.settings.opacity,
              min: 0.2, max: 1.0,
              activeColor: kTeal,
              inactiveColor: Colors.white12,
              onChanged: (v) => setState(() {
                widget.settings.opacity = v;
                widget.onChanged();
              }),
            ),

            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kTeal,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Done',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TypeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _TypeChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? kTeal.withOpacity(0.15) : kCard2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: selected ? kTeal : Colors.transparent, width: 1.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: selected ? kTeal : Colors.white38, size: 22),
              const SizedBox(height: 5),
              Text(label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: selected ? kTeal : Colors.white38,
                      fontSize: 10,
                      height: 1.3)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PositionPicker extends StatelessWidget {
  final WatermarkPosition selected;
  final ValueChanged<WatermarkPosition> onSelect;

  const _PositionPicker({required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 120,
      decoration: BoxDecoration(
        color: kCard2,
        borderRadius: BorderRadius.circular(12),
      ),
      child: GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          _posBtn(WatermarkPosition.topLeft, Icons.north_west_rounded),
          _posCenter(),
          _posBtn(WatermarkPosition.topRight, Icons.north_east_rounded),
          _posBtn(WatermarkPosition.bottomLeft, Icons.south_west_rounded),
          _posBtn(WatermarkPosition.center, Icons.filter_center_focus_rounded),
          _posBtn(WatermarkPosition.bottomRight, Icons.south_east_rounded),
        ],
      ),
    );
  }

  Widget _posBtn(WatermarkPosition pos, IconData icon) {
    final active = selected == pos;
    return GestureDetector(
      onTap: () => onSelect(pos),
      child: Center(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 36, height: 36,
          decoration: BoxDecoration(
            color: active ? kTeal : Colors.transparent,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18,
              color: active ? Colors.black : Colors.white38),
        ),
      ),
    );
  }

  Widget _posCenter() {
    return Container(
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          border: Border.all(color: Colors.white12),
          borderRadius: BorderRadius.circular(4)),
    );
  }
}

// ─────────────────────────────────────────────
// SHARE SHEET
// ─────────────────────────────────────────────
class ShareSheet extends StatefulWidget {
  final XFile videoFile;
  const ShareSheet({super.key, required this.videoFile});

  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet> {
  final TextEditingController _phoneCtrl = TextEditingController();
  VideoPlayerController? _vpCtrl;
  bool _vpReady = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _initVideo();
  }

  Future<void> _initVideo() async {
    _vpCtrl = VideoPlayerController.file(File(widget.videoFile.path));
    await _vpCtrl!.initialize();
    await _vpCtrl!.setLooping(true);
    await _vpCtrl!.play();
    if (mounted) setState(() => _vpReady = true);
  }

  @override
  void dispose() {
    _vpCtrl?.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  String _cleanPhone(String raw) {
    String p = raw.replaceAll(RegExp(r'[\s\-\(\)\+]'), '');
    if (p.length == 10) p = '91$p';
    return p;
  }

  Future<void> _sendWhatsApp() async {
    final phone = _cleanPhone(_phoneCtrl.text.trim());
    if (phone.length < 10) {
      _snack('Please enter a valid phone number', isError: true);
      return;
    }

    setState(() => _sending = true);

    // First share the actual video file
    try {
      await Share.shareXFiles(
        [XFile(widget.videoFile.path)],
        text: '🎉 Your event video from *Rika Events*\n\n'
            '✨ _Luxury in every layer, Perfection in every plan._',
      );
    } catch (e) {
      debugPrint('Share error: $e');
    }

    // Then open WhatsApp to that number
    const msg = '🎉 Hello! Here is your event video from *Rika Events*.\n\n'
        '✨ _Luxury in every layer, Perfection in every plan._\n\n'
        'Thank you for being part of this special day! 🎊';

    final url = 'https://wa.me/$phone?text=${Uri.encodeComponent(msg)}';
    try {
      if (await canLaunchUrl(Uri.parse(url))) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      debugPrint('WhatsApp error: $e');
      _snack('Could not open WhatsApp', isError: true);
    }

    if (mounted) setState(() => _sending = false);
  }

  Future<void> _shareGeneral() async {
    try {
      await Share.shareXFiles(
        [XFile(widget.videoFile.path)],
        text: 'Video from Rika Events',
      );
    } catch (e) {
      _snack('Share failed', isError: true);
    }
  }

  void _snack(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: isError ? Colors.red[700] : Colors.green[700],
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        left: 20, right: 20, top: 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle
            Center(
              child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 16),

            // Video preview
            if (_vpReady && _vpCtrl != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: _vpCtrl!.value.aspectRatio,
                  child: VideoPlayer(_vpCtrl!),
                ),
              )
            else
              Container(
                height: 160,
                decoration: BoxDecoration(
                    color: kCard2,
                    borderRadius: BorderRadius.circular(14)),
                child: const Center(
                    child: CircularProgressIndicator(color: kTeal)),
              ),

            const SizedBox(height: 16),

            Row(
              children: [
                const Icon(Icons.check_circle_rounded, color: kTeal, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Video ready with watermark!',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 15)),
                ),
                // General share
                IconButton(
                  onPressed: _shareGeneral,
                  icon: const Icon(Icons.ios_share_rounded, color: kTeal),
                  tooltip: 'Share via...',
                ),
              ],
            ),

            const Divider(color: Colors.white10, height: 24),

            // WhatsApp section
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('SEND VIA WHATSAPP',
                  style: TextStyle(
                      color: Colors.white38, fontSize: 11, letterSpacing: 1.5)),
            ),
            const SizedBox(height: 10),

            // Phone input
            TextField(
              controller: _phoneCtrl,
              keyboardType: TextInputType.phone,
              style: const TextStyle(color: Colors.white, fontSize: 16),
              decoration: InputDecoration(
                hintText: 'Enter number  e.g. 9876543210',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 14),
                prefixIcon: const Icon(Icons.whatsapp_rounded, color: Color(0xFF25D366), size: 22),
                prefixText: '+91  ',
                prefixStyle: const TextStyle(color: Colors.white54, fontSize: 14),
                filled: true,
                fillColor: kCard2,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: Color(0xFF25D366), width: 1.5)),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '📌 Number is NOT saved to your phone contacts.',
              style: TextStyle(color: Colors.white38, fontSize: 11),
            ),
            const SizedBox(height: 14),

            // Send button
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _sending ? null : _sendWhatsApp,
                icon: _sending
                    ? const SizedBox(
                        width: 18, height: 18,
                        child: CircularProgressIndicator(
                            color: Colors.black, strokeWidth: 2))
                    : const Icon(Icons.send_rounded, size: 20),
                label: Text(
                  _sending ? 'Opening WhatsApp...' : 'Send Video on WhatsApp',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF25D366),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// SMALL REUSABLE WIDGETS
// ─────────────────────────────────────────────
class _RecBadge extends StatefulWidget {
  final int seconds;
  const _RecBadge({required this.seconds});
  @override
  State<_RecBadge> createState() => _RecBadgeState();
}

class _RecBadgeState extends State<_RecBadge>
    with SingleTickerProviderStateMixin {
  late AnimationController _ac;
  @override
  void initState() {
    super.initState();
    _ac = AnimationController(vsync: this, duration: const Duration(milliseconds: 700))
      ..repeat(reverse: true);
  }
  @override
  void dispose() { _ac.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
          color: Colors.red.withOpacity(0.85),
          borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: _ac,
            child: const Icon(Icons.fiber_manual_record,
                color: Colors.white, size: 9),
          ),
          const SizedBox(width: 5),
          Text('REC  ${widget.seconds}s',
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

class _IconBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final bool highlight;
  const _IconBtn({required this.icon, this.onTap, this.highlight = false});
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40, height: 40,
        decoration: BoxDecoration(
          color: highlight
              ? kTeal.withOpacity(0.15)
              : Colors.black.withOpacity(0.35),
          shape: BoxShape.circle,
          border: highlight
              ? Border.all(color: kTeal.withOpacity(0.5))
              : null,
        ),
        child: Icon(icon,
            color: onTap == null
                ? Colors.white24
                : (highlight ? kTeal : Colors.white),
            size: 20),
      ),
    );
  }
}

class _DurationPicker extends StatelessWidget {
  final int selected;
  final bool disabled;
  final ValueChanged<int> onSelect;
  const _DurationPicker(
      {required this.selected,
      required this.disabled,
      required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [15, 30, 45, 60].map((d) {
        final active = selected == d;
        final label = d == 60 ? '1 Min' : '${d}s';
        return GestureDetector(
          onTap: disabled ? null : () => onSelect(d),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
            decoration: BoxDecoration(
              color: active ? kTeal : Colors.white.withOpacity(0.08),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Text(label,
                style: TextStyle(
                    color: active ? Colors.black : Colors.white60,
                    fontWeight:
                        active ? FontWeight.bold : FontWeight.normal,
                    fontSize: 14)),
          ),
        );
      }).toList(),
    );
  }
}

class _RecordButton extends StatelessWidget {
  final bool recording;
  final double progress;
  final VoidCallback onTap;
  const _RecordButton(
      {required this.recording,
      required this.progress,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 88, height: 88,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (recording)
              SizedBox.expand(
                child: CircularProgressIndicator(
                  value: progress,
                  color: Colors.red,
                  backgroundColor: Colors.white12,
                  strokeWidth: 4,
                ),
              ),
            Container(
              width: 72, height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: recording ? Colors.red : kTeal,
                boxShadow: [
                  BoxShadow(
                    color: (recording ? Colors.red : kTeal).withOpacity(0.4),
                    blurRadius: 20,
                    spreadRadius: 2,
                  )
                ],
              ),
              child: Icon(
                recording ? Icons.stop_rounded : Icons.videocam_rounded,
                color: Colors.white,
                size: 34,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToggleBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;
  const _ToggleBtn(
      {required this.icon,
      required this.label,
      required this.active,
      this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 70,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44, height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? kTeal.withOpacity(0.2)
                    : Colors.white.withOpacity(0.07),
              ),
              child: Icon(icon,
                  color: onTap == null
                      ? Colors.white15
                      : (active ? kTeal : Colors.white60),
                  size: 22),
            ),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                    color: onTap == null ? Colors.white15 : Colors.white38,
                    fontSize: 10)),
          ],
        ),
      ),
    );
  }
}
