import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _background = Color(0xFF0B1220);
const _surface = Color(0xFF141F32);
const _surfaceRaised = Color(0xFF1A2940);
const _border = Color(0xFF293A56);
const _green = Color(0xFF28AD68);
const _gold = Color(0xFFF2B51D);
const _red = Color(0xFFEF535B);
const _muted = Color(0xFF91A1BB);
const _sessionKey = 'cim_enerji_session_v1';
const _defaultRobotUrl = 'http://192.168.4.1';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CimEnerjiApp());
}

class CimEnerjiApp extends StatefulWidget {
  const CimEnerjiApp({super.key});

  @override
  State<CimEnerjiApp> createState() => _CimEnerjiAppState();
}

class _CimEnerjiAppState extends State<CimEnerjiApp> {
  static const _cadChannel = MethodChannel('com.cimenerji.cim_enerji_app/cad_import');
  final _httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  final _apiController = TextEditingController(text: _defaultRobotUrl);
  final _preferences = SharedPreferencesAsync();
  final _rows = <SolarRow>[];
  Future<void> _commandQueue = Future<void>.value();
  Timer? _statusTimer;
  Timer? _holdTimer;
  int? _holdPointer;
  Offset? _holdOrigin;
  int? _selectedRow;
  int? _startRow;
  int? _startPanel;
  int _tableRows = 2;
  int _direction = 1;
  int _tabIndex = 0;
  int? _detectedTables;
  String _projectName = '';
  String _apiBase = _defaultRobotUrl;
  String _speed = 'medium';
  String _syncCursor = '';
  String? _activeMotion;
  String? _connectionError;
  Map<String, dynamic>? _robotStatus;
  bool _connected = false;
  bool _connecting = false;
  bool _syncing = false;
  bool _loadingCadFile = false;
  bool _holdActivated = false;
  bool _suppressPanelTap = false;
  bool _pollingStatus = false;
  int _dragDirection = 0;

  @override
  void initState() {
    super.initState();
    _cadChannel.setMethodCallHandler(_handleCadMethodCall);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    await _restoreSession();
    await _loadPendingCadFile();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _statusTimer?.cancel();
    _apiController.dispose();
    _httpClient.close(force: true);
    super.dispose();
  }

  Future<void> _restoreSession() async {
    try {
      final saved = await _preferences.getString(_sessionKey);
      if (saved == null) return;
      final data = jsonDecode(saved);
      if (data is! Map<String, dynamic>) return;
      final savedRows = data['rows'];
      if (savedRows is List) {
        _rows
          ..clear()
          ..addAll(savedRows.whereType<Map<String, dynamic>>().map(SolarRow.fromJson));
      }
      if (!mounted) return;
      setState(() {
        _projectName = data['projectName'] as String? ?? '';
        _detectedTables = (data['detectedTables'] as num?)?.toInt();
        _apiBase = data['apiBase'] as String? ?? _defaultRobotUrl;
        _apiController.text = _apiBase;
        _tableRows = ((data['tableRows'] as num?)?.toInt() ?? 2).clamp(1, 4).toInt();
        _startRow = (data['startRow'] as num?)?.toInt();
        _startPanel = (data['startPanel'] as num?)?.toInt();
        _direction = data['direction'] == -1 ? -1 : 1;
        _syncCursor = data['syncCursor'] as String? ?? '';
        _speed = const {'low', 'medium', 'max'}.contains(data['speed'])
            ? data['speed'] as String
            : 'medium';
      });
    } on FormatException {
      await _preferences.remove(_sessionKey);
    } catch (error) {
      if (mounted) _showMessage('Kayıtlı oturum açılamadı: $error');
    }
  }

  Future<void> _saveSession() async {
    final payload = <String, Object?>{
      'projectName': _projectName,
      'detectedTables': _detectedTables,
      'apiBase': _apiBase,
      'tableRows': _tableRows,
      'startRow': _startRow,
      'startPanel': _startPanel,
      'direction': _direction,
      'syncCursor': _syncCursor,
      'speed': _speed,
      'rows': _rows.map((row) => row.toJson()).toList(),
    };
    try {
      await _preferences.setString(_sessionKey, jsonEncode(payload));
    } catch (error) {
      if (mounted) _showMessage('Oturum kaydedilemedi: $error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showImportError(String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Dosya okunamadı'),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Tamam'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleCadMethodCall(MethodCall call) async {
    if (call.method == 'cadImportStarted') {
      if (mounted) setState(() => _loadingCadFile = true);
      return;
    }
    if (call.method != 'openCadFile' || call.arguments is! Map) return;
    await _openCadPayload(Map<String, dynamic>.from(call.arguments as Map));
  }

  Future<void> _loadPendingCadFile() async {
    try {
      final payload = await _cadChannel.invokeMapMethod<String, dynamic>('takePendingCadFile');
      if (payload != null) await _openCadPayload(payload);
    } catch (error) {
      await _showImportError('Dosya uygulamaya aktarılamadı: $error');
    }
  }

  Future<void> _openCadPayload(Map<String, dynamic> payload) async {
    final name = payload['name'] as String? ?? 'drawing';
    final extension = payload['extension'] as String?;
    final error = payload['error'] as String?;
    if (error != null) {
      if (mounted && _loadingCadFile) setState(() => _loadingCadFile = false);
      await _showImportError(error);
      return;
    }
    final rawBytes = payload['bytes'];
    final bytes = rawBytes is List<int> ? rawBytes : null;
    await _loadCadFile(
      name: name,
      extension: extension,
      bytes: bytes,
      filePath: payload['path'] as String?,
    );
  }

  Future<void> _pickCadFile() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['dxf', 'dwg', 'dwf'],
      );
      if (files.isEmpty) {
        await _showImportError('Dosya seçiciden uygulamaya bir dosya gelmedi. DXF’yi Dosyalar’dan tekrar seçmeyi dene.');
        return;
      }
      final file = files.first;
      final extension = _cadExtension(file.extension, file.name);
      if (mounted) setState(() => _loadingCadFile = true);
      try {
        Uint8List? bytes;
        if (extension == 'dxf') {
          bytes = await file.readAsBytes();
          if (bytes.isEmpty && file.path != null) {
            bytes = await File(file.path!).readAsBytes();
          }
        }
        await _loadCadFile(name: file.name, extension: extension, bytes: bytes);
      } finally {
        if (mounted && _loadingCadFile) setState(() => _loadingCadFile = false);
      }
    } catch (error) {
      await _showImportError('Dosya seçimi tamamlanamadı: $error');
    }
  }

  String _cadExtension(String? extension, String name) {
    final nameParts = name.split('.');
    return (extension ?? (nameParts.length > 1 ? nameParts.last : '')).toLowerCase();
  }

  Future<void> _loadCadFile({
    required String name,
    required String? extension,
    required List<int>? bytes,
    String? filePath,
  }) async {
    final normalizedExtension = _cadExtension(extension, name);
    if (normalizedExtension == 'dwg' || normalizedExtension == 'dwf') {
      await _showImportError(
        '${normalizedExtension.toUpperCase()} dosyası algılandı. Çizimi telefonda tutarak, uyumlu bir CAD programında DXF olarak dışa aktar ve yeniden seç.',
      );
      return;
    }
    if (normalizedExtension != 'dxf') {
      await _showImportError('Desteklenen dosya türleri DXF, DWG ve DWF. Harita oluşturmak için DXF seç.');
      return;
    }
    if (bytes == null && filePath == null) {
      await _showImportError('DXF dosyasının içeriği alınamadı. Dosyalar’dan tekrar seçmeyi dene.');
      return;
    }

    setState(() => _loadingCadFile = true);
    try {
      final fileBytes = bytes ?? await File(filePath!).readAsBytes();
      final transferableBytes =
          fileBytes is Uint8List ? fileBytes : Uint8List.fromList(fileBytes);
      final drawing = await compute(DxfReader.parseBytes, transferableBytes);
      final parsedRows = drawing.rows;
      if (parsedRows.isEmpty) {
        await _showImportError(
          'Dosya açıldı ancak panel geometrisi bulunamadı. DXF’de panel çizgileri kapalı LWPOLYLINE/POLYLINE, SOLID, INSERT veya MASALAR/PANELLER katmanlarında LINE ızgarası olarak bulunmalıdır. AutoCAD’de ASCII DXF olarak dışa aktarıp tekrar deneyin.',
        );
        return;
      }
      setState(() {
        _rows
          ..clear()
          ..addAll(parsedRows);
        _projectName = name;
        _detectedTables = drawing.tableCount;
        _selectedRow = null;
        _startRow = null;
        _startPanel = null;
        _syncCursor = '';
      });
      await _saveSession();
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Harita yüklendi'),
            content: SizedBox(
              width: double.maxFinite,
              height: 360,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$name\n${_detectedTables == null ? '' : '$_detectedTables masa · '}${parsedRows.length} sıra · $_totalPanels panel'),
                  const SizedBox(height: 12),
                  const Text('Her sıradaki panel sayısı'),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ListView.builder(
                      itemCount: parsedRows.length,
                      itemBuilder: (context, index) {
                        final row = parsedRows[index];
                        return Text(
                          _detectedTables == null
                              ? '${index + 1}. sıra: ${row.panelCount} panel'
                              : '${index + 1}. sıra: ${row.panelCount} panel · ${row.tableCount} masa',
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Tamam'),
              ),
            ],
          ),
        );
      }
    } catch (error) {
      await _showImportError('DXF dosyası okunamadı: $error');
    } finally {
      if (mounted && _loadingCadFile) setState(() => _loadingCadFile = false);
      if (filePath != null) {
        try {
          await File(filePath).delete();
        } on FileSystemException catch (error) {
          if (mounted) _showMessage('Geçici DXF dosyası silinemedi: $error');
        }
      }
    }
  }

  int get _totalPanels => _rows.fold(0, (total, row) => total + row.panelCount);
  int get _scannedPanels => _rows.fold(
        0,
        (total, row) => total + row.status.where((value) => value == 'scanned').length,
      );
  int get _faultPanels => _rows.fold(
        0,
        (total, row) => total + row.status.where((value) => value == 'fault').length,
      );

  ({int table, int row}) _tableAndRow(int index) => (
        table: index ~/ _tableRows + 1,
        row: index % _tableRows + 1,
      );

  String _rowDescription(int index) {
    final row = _rows[index];
    if (_detectedTables != null) {
      return '${row.tableCount} masa · ${index + 1}. sıra';
    }
    final location = _tableAndRow(index);
    return '${location.table}. Masa · ${location.row}. Sıra';
  }

  Uri _endpoint(String path) {
    final base = _apiBase.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(base);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('Robot adresini http://192.168.4.1 biçiminde gir.');
    }
    return Uri.parse('$base$path');
  }

  Future<Map<String, dynamic>> _apiRequest(
    String path, {
    Map<String, Object?>? body,
  }) async {
    final request = body == null
        ? await _httpClient.getUrl(_endpoint(path)).timeout(const Duration(seconds: 4))
        : await _httpClient.postUrl(_endpoint(path)).timeout(const Duration(seconds: 4));
    request.headers.set(HttpHeaders.acceptHeader, ContentType.json.mimeType);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(const Duration(seconds: 4));
    final responseText = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 4));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('ESP32 HTTP ${response.statusCode} yanıtı verdi.');
    }
    final decoded = jsonDecode(responseText);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('ESP32 JSON nesnesi döndürmedi.');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> _readRobotStatus() async {
    final status = await _apiRequest('/api/v1/status');
    if (status['connected'] != true) {
      throw const FormatException('ESP32 /status yanıtı hatalı veya robot bağlı değil.');
    }
    return status;
  }

  Future<void> _connectRobot() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _connecting = true;
      _connectionError = null;
      _apiBase = _apiController.text.trim();
    });
    try {
      final status = await _readRobotStatus();
      if (!mounted) return;
      setState(() {
        _connected = true;
        _robotStatus = status;
        _connectionError = null;
      });
      _statusTimer?.cancel();
      _statusTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refreshStatus());
      await _saveSession();
      _showMessage('ESP32 bağlantısı kuruldu.');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _connected = false;
        _robotStatus = null;
        _connectionError = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _refreshStatus() async {
    if (!_connected || _pollingStatus) return;
    _pollingStatus = true;
    try {
      final status = await _readRobotStatus();
      if (mounted) setState(() => _robotStatus = status);
    } catch (error) {
      _statusTimer?.cancel();
      if (mounted) {
        setState(() {
          _connected = false;
          _robotStatus = null;
          _connectionError = error.toString().replaceFirst('Exception: ', '');
        });
        _showMessage('ESP32 bağlantısı koptu. Hareket komutları kapatıldı.');
      }
    } finally {
      _pollingStatus = false;
    }
  }

  Future<void> _disconnectRobot() async {
    if (_connected) {
      _enqueueCommand('stop');
      await _commandQueue;
    }
    _statusTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _connected = false;
      _robotStatus = null;
      _activeMotion = null;
    });
  }

  void _enqueueCommand(String command, {int leaseMs = 0}) {
    _commandQueue = _commandQueue.then((_) async {
      if (!_connected) return;
      try {
        final response = await _apiRequest(
          '/api/v1/commands',
          body: {'command': command, 'speed': _speed, 'leaseMs': leaseMs},
        );
        if (response['ok'] != true) {
          throw HttpException(response['message'] as String? ?? 'ESP32 komutu reddetti.');
        }
      } catch (error) {
        _statusTimer?.cancel();
        if (mounted) {
          setState(() {
            _connected = false;
            _robotStatus = null;
            _activeMotion = null;
            _connectionError = error.toString().replaceFirst('Exception: ', '');
          });
          _showMessage('Komut gönderilemedi; hareket komutları kapatıldı.');
        }
      }
    });
  }

  void _beginMotion(String command) {
    if (!_connected || _activeMotion != null) return;
    setState(() => _activeMotion = command);
    _enqueueCommand(command, leaseMs: 5000);
  }

  void _stopMotion() {
    if (_activeMotion == null) return;
    setState(() => _activeMotion = null);
    _enqueueCommand('stop');
  }

  Future<void> _syncRobot() async {
    if (!_connected || _rows.isEmpty || _syncing) return;
    setState(() => _syncing = true);
    try {
      final query = Uri(queryParameters: {'after': _syncCursor}).query;
      final result = await _apiRequest('/api/v1/sync?$query');
      final records = result['records'];
      final cursor = result['cursor'];
      if (records is! List || cursor is! String) {
        throw const FormatException('Eşitleme yanıtı beklenen biçimde değil.');
      }
      var updated = 0;
      for (final item in records) {
        if (item is! Map<String, dynamic>) continue;
        final rowIndex = (item['row'] as num?)?.toInt();
        final panelIndex = (item['panel'] as num?)?.toInt();
        final status = item['status'];
        if (rowIndex == null ||
            panelIndex == null ||
            rowIndex < 1 ||
            rowIndex > _rows.length ||
            panelIndex < 1 ||
            panelIndex > _rows[rowIndex - 1].panelCount ||
            !const {'scanned', 'fault'}.contains(status)) {
          continue;
        }
        final row = _rows[rowIndex - 1];
        final index = panelIndex - 1;
        row.status[index] = status as String;
        row.temperatureC[index] = (item['temperatureC'] as num?)?.toDouble();
        final encodedImage = item['thermalPngBase64'];
        if (encodedImage is String && encodedImage.length < 2000000) {
          try {
            row.thermalPng[index] = base64Decode(encodedImage);
          } on FormatException {
            row.thermalPng[index] = null;
          }
        }
        updated++;
      }
      _syncCursor = cursor;
      await _saveSession();
      if (mounted) {
        setState(() {});
        _showMessage('$updated panel kaydı ESP32’den eşitlendi.');
      }
    } catch (error) {
      if (mounted) _showMessage('Eşitleme tamamlanamadı: $error');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _beginPanelHold(PointerDownEvent event, int row, int panel) {
    _holdTimer?.cancel();
    _holdPointer = event.pointer;
    _holdOrigin = event.position;
    _holdActivated = false;
    _dragDirection = 0;
    _holdTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || _holdPointer == null) return;
      _holdActivated = true;
      setState(() {
        _startRow = row;
        _startPanel = panel;
        _selectedRow = row;
      });
    });
  }

  void _movePanelHold(PointerMoveEvent event) {
    if (_holdPointer != event.pointer || _holdOrigin == null) return;
    final delta = event.position.dx - _holdOrigin!.dx;
    if (!_holdActivated && (delta.abs() > 14 || (event.position.dy - _holdOrigin!.dy).abs() > 14)) {
      _holdTimer?.cancel();
      _holdPointer = null;
      return;
    }
    if (_holdActivated && delta.abs() > 18) {
      _dragDirection = delta > 0 ? 1 : -1;
      setState(() => _direction = _dragDirection);
    }
  }

  void _endPanelHold(PointerEvent event) {
    if (_holdPointer != event.pointer) return;
    _holdTimer?.cancel();
    if (_holdActivated) {
      if (_dragDirection != 0) _direction = _dragDirection;
      _suppressPanelTap = true;
      unawaited(_saveSession());
      setState(() {});
      _showMessage(_dragDirection == 0
          ? 'Başlangıç seçildi. Yön için basılı tutup sağa veya sola sürükle.'
          : 'Başlangıç ve ${_direction == 1 ? 'sağa' : 'sola'} hareket yönü seçildi.');
      Timer(const Duration(milliseconds: 450), () => _suppressPanelTap = false);
    }
    _holdPointer = null;
    _holdOrigin = null;
    _holdActivated = false;
  }

  Future<void> _openPanel(int rowIndex, int panelIndex) async {
    if (_suppressPanelTap || _holdActivated) return;
    final row = _rows[rowIndex];
    final status = row.status[panelIndex];
    final temperature = row.temperatureC[panelIndex];
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: _surface,
        title: Text('${_rowDescription(rowIndex)} · ${panelIndex + 1}. Panel'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                status == 'fault'
                    ? 'Arızalı panel'
                    : status == 'scanned'
                        ? 'Taranmış panel'
                        : 'Tarama bekleniyor',
              ),
              if (temperature != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Ölçülen sıcaklık: ${temperature.toStringAsFixed(1)} °C'),
                ),
              if (row.thermalPng[panelIndex] case final image?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Image.memory(image, fit: BoxFit.contain),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('KAPAT'),
          ),
          TextButton(
            onPressed: () {
              setState(() => row.status[panelIndex] = 'scanned');
              unawaited(_saveSession());
              Navigator.pop(context);
            },
            child: const Text('TARANDI'),
          ),
          TextButton(
            onPressed: () {
              setState(() => row.status[panelIndex] = 'fault');
              unawaited(_saveSession());
              Navigator.pop(context);
            },
            child: const Text('ARIZALI', style: TextStyle(color: _red)),
          ),
        ],
      ),
    );
  }

  Future<void> _resetDay() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: _surface,
        title: const Text('Saha sıfırlansın mı?'),
        content: const Text('Yüklenen dosya, sıra/panel haritası ve tarama verileri tamamen silinir.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('VAZGEÇ')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('SIFIRLA')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _rows.clear();
      _projectName = '';
      _detectedTables = null;
      _selectedRow = null;
      _startRow = null;
      _startPanel = null;
      _direction = 1;
      _syncCursor = '';
    });
    await _saveSession();
    _showMessage('Saha sıfırlandı: 0 sıra · 0 panel');
  }

  Future<void> _exportPdfReport() async {
    try {
      final pdf = pw.Document();
      final now = DateTime.now();
      final date =
          '${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year} '
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(24),
          build: (context) => [
            pw.Header(
              level: 0,
              child: pw.Text(
                'CİM ENERJİ - GÜN SONU RAPORU',
                style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Text('Tarih: $date'),
            pw.Text('Dosya: ${_projectName.isEmpty ? 'Dosya yüklenmedi' : _projectName}'),
            pw.SizedBox(height: 10),
            pw.Text('Masa: ${_detectedTables ?? 0}'),
            pw.Text('Sıra: ${_rows.length}'),
            pw.Text('Toplam panel: $_totalPanels'),
            pw.Text('Taranan: $_scannedPanels'),
            pw.Text('Arızalı: $_faultPanels'),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              headers: const ['Sıra', 'Masa', 'Panel', 'Taranan', 'Arızalı'],
              data: [
                for (var index = 0; index < _rows.length; index++)
                  [
                    '${index + 1}',
                    '${_detectedTables == null ? _tableAndRow(index).table : _rows[index].tableCount}',
                    '${_rows[index].panelCount}',
                    '${_rows[index].status.where((status) => status == 'scanned').length}',
                    '${_rows[index].status.where((status) => status == 'fault').length}',
                  ],
              ],
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      final fileName =
          'cim-enerji-gun-sonu-${now.toIso8601String().substring(0, 10)}.pdf';
      final savedPath = await FilePicker.saveFile(
        fileName: fileName,
        mimeType: 'application/pdf',
        bytes: bytes,
      );
      if (savedPath == null) {
        await Printing.sharePdf(bytes: bytes, filename: fileName);
      } else {
        _showMessage('PDF raporu oluşturuldu.');
      }
    } catch (error) {
      await _showImportError('PDF raporu oluşturulamadı: $error');
    }
  }

  Widget _statusPill() {
    final color = _connected ? _green : _red;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 8),
        Text(_connected ? 'ESP32 bağlı' : 'Bağlı değil', style: TextStyle(color: color, fontSize: 12)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'CİM Enerji',
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: _background,
          colorScheme: const ColorScheme.dark(
            primary: _green,
            secondary: _gold,
            surface: _surface,
            error: _red,
          ),
          appBarTheme: const AppBarTheme(backgroundColor: _background, foregroundColor: Colors.white),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: _surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          useMaterial3: true,
        ),
        home: Listener(
          onPointerMove: _movePanelHold,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerUp,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('✦  CİM ENERJİ', style: TextStyle(fontWeight: FontWeight.w800)),
              actions: [
                Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: _statusPill()),
                if (_loadingCadFile)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                IconButton(
                  tooltip: 'AutoCAD dosyası yükle',
                  onPressed: _pickCadFile,
                  icon: const Icon(Icons.upload_file, color: _gold),
                ),
                const SizedBox(width: 4),
              ],
            ),
            body: IndexedStack(
              index: _tabIndex,
              children: [_mapPage(), _controlPage(), _connectionPage()],
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tabIndex,
              onDestinationSelected: (index) => setState(() => _tabIndex = index),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.map_outlined), selectedIcon: Icon(Icons.map), label: 'Harita'),
                NavigationDestination(icon: Icon(Icons.gamepad_outlined), selectedIcon: Icon(Icons.gamepad), label: 'Kontrol'),
                NavigationDestination(icon: Icon(Icons.wifi), label: 'Bağlantı'),
              ],
            ),
          ),
        ),
      );

  Widget _mapPage() {
    if (_rows.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(
            color: _surface,
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.solar_power, size: 54, color: _gold),
                  const SizedBox(height: 16),
                  const Text('Saha haritası yüklenmedi', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  const Text(
                    'Başlamak için Dosyalar’dan bir DXF seç. DWG ve DWF tanınır; harita için önce DXF olarak dışa aktarılmalıdır.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _muted),
                  ),
                  const SizedBox(height: 18),
                  if (_loadingCadFile) ...[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    const Text('DXF okunuyor; sıra ve panel sayısı çıkarılıyor.'),
                  ] else
                    FilledButton.icon(
                      onPressed: _pickCadFile,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('DOSYA SEÇ'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_projectName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text(
                        '${_detectedTables == null ? '' : '$_detectedTables masa · '}${_rows.length} sıra · $_totalPanels panel',
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (_detectedTables == null)
                  DropdownButton<int>(
                    value: _tableRows,
                    dropdownColor: _surfaceRaised,
                    items: List.generate(4, (index) => DropdownMenuItem(value: index + 1, child: Text('${index + 1} sıra/masa'))),
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _tableRows = value);
                      unawaited(_saveSession());
                    },
                  ),
                IconButton(onPressed: _pickCadFile, icon: const Icon(Icons.swap_horiz), tooltip: 'Dosyayı değiştir'),
              ],
            ),
          ),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: const [
              _Legend(color: Color(0xFF26344A), label: 'Bekliyor'),
              _Legend(color: Color(0xFF21865B), label: 'Taranmış'),
              _Legend(color: Color(0xFFB83844), label: 'Arızalı'),
            ],
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('Başlangıç panelinde 2 sn basılı tut, sonra yönü göster', style: TextStyle(color: _gold, fontSize: 12)),
          ),
          Expanded(
            child: Card(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              color: const Color(0xFF0D1728),
              clipBehavior: Clip.antiAlias,
              child: InteractiveViewer(
                constrained: false,
                minScale: .7,
                maxScale: 2.5,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: List.generate(_rows.length, (rowIndex) => _buildSolarRow(rowIndex)),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _selectedRow == null
                        ? 'Bir sıraya dokun: panel sayısı görüntülensin.'
                        : '${_rowDescription(_selectedRow!)} · ${_rows[_selectedRow!].panelCount} panel',
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                ),
                if (_startRow != null && _startPanel != null)
                  Text('Başlangıç: ${_startPanel! + 1}. panel', style: const TextStyle(color: _gold, fontSize: 12)),
              ],
            ),
          ),
          _statsStrip(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _exportPdfReport,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('GÜN SONU RAPORU'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _resetDay,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('GÜNLÜĞÜ SIFIRLA'),
                    style: OutlinedButton.styleFrom(foregroundColor: _red),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSolarRow(int rowIndex) {
    final row = _rows[rowIndex];
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 100,
            child: InkWell(
              onTap: () => setState(() => _selectedRow = rowIndex),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    _detectedTables == null ? '${_tableAndRow(rowIndex).table}. Masa' : '${row.tableCount} masa',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '${_detectedTables == null ? _tableAndRow(rowIndex).row : rowIndex + 1}. Sıra · ${row.panelCount} panel',
                    style: const TextStyle(color: _muted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              final x = details.localPosition.dx;
              final panelIndex = (x / 46).floor();
              if (!_suppressPanelTap &&
                  panelIndex >= 0 &&
                  panelIndex < row.panelCount &&
                  x - panelIndex * 46 <= 42) {
                _openPanel(rowIndex, panelIndex);
              }
            },
            onLongPressStart: (details) {
              final x = details.localPosition.dx;
              final panelIndex = (x / 46).floor();
              if (panelIndex < 0 ||
                  panelIndex >= row.panelCount ||
                  x - panelIndex * 46 > 42) {
                return;
              }
              setState(() {
                _startRow = rowIndex;
                _startPanel = panelIndex;
                _selectedRow = rowIndex;
              });
              _holdActivated = true;
              _suppressPanelTap = true;
              _dragDirection = 0;
              _showMessage('Yön belirlemek için parmağı sola veya sağa sürükle.');
            },
            onLongPressMoveUpdate: (details) {
              if (!_holdActivated) return;
              final delta = details.offsetFromOrigin.dx;
              if (delta.abs() > 18) {
                _dragDirection = delta > 0 ? 1 : -1;
                setState(() => _direction = _dragDirection);
              }
            },
            onLongPressEnd: (_) {
              if (!_holdActivated) return;
              if (_dragDirection != 0) _direction = _dragDirection;
              unawaited(_saveSession());
              setState(() {});
              _showMessage(
                _dragDirection == 0
                    ? 'Başlangıç paneli seçildi.'
                    : 'Başlangıç ve ${_direction == 1 ? 'sağa' : 'sola'} hareket yönü seçildi.',
              );
              _holdActivated = false;
              Timer(const Duration(milliseconds: 450), () => _suppressPanelTap = false);
            },
            child: CustomPaint(
              size: Size(row.panelCount * 46.0 - 4, 52),
              painter: _SolarPanelsPainter(
                row: row,
                startPanel: _startRow == rowIndex ? _startPanel : null,
                showPanelNumbers: _totalPanels <= 25000,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (_startRow == rowIndex)
            Text(_direction == 1 ? 'ROBOT →' : '← ROBOT', style: const TextStyle(color: _green, fontSize: 11)),
        ],
      ),
    );
  }

  Widget _statsStrip() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            _MiniStat(label: 'Taranan', value: '$_scannedPanels'),
            _MiniStat(label: 'Arızalı', value: '$_faultPanels', color: _red),
            _MiniStat(label: 'Sıra', value: '${_rows.length}'),
            _MiniStat(label: 'Panel', value: '$_totalPanels'),
          ],
        ),
      );

  Widget _controlPage() {
    final battery = _robotStatus?['batteryPercent'];
    final statusText = _connected
        ? 'ESP32 API yanıt veriyor${battery is num ? ' · Pil ${battery.toInt()}%' : ''}'
        : 'Robota bağlı değilsin. Önce Wi-Fi bağlantısını kur.';
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Manuel kontrol', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(border: Border.all(color: _gold), borderRadius: BorderRadius.circular(14)),
            child: Text(statusText, textAlign: TextAlign.center),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(child: _actionButton('STOP', 'stop', color: _red, hold: false)),
              const SizedBox(width: 12),
              Expanded(child: _actionButton('DEVAM', 'resume', color: _green, hold: false)),
            ],
          ),
          const SizedBox(height: 28),
          Row(
            children: [
              Expanded(child: _motorColumn('Sol Motor', 'left_forward', 'left_reverse')),
              const SizedBox(width: 12),
              Expanded(child: _motorColumn('Sağ Motor', 'right_forward', 'right_reverse')),
            ],
          ),
          const SizedBox(height: 22),
          _motorColumn('Ortak Buton', 'forward', 'reverse'),
          const SizedBox(height: 20),
          Row(
            children: [
              for (final entry in const [('max', 'Hız Max'), ('medium', 'Hız Orta'), ('low', 'Hız Düşük')])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: OutlinedButton(
                      onPressed: _connected
                          ? () {
                              setState(() => _speed = entry.$1);
                              unawaited(_saveSession());
                            }
                          : null,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _speed == entry.$1 ? _green : _muted,
                        side: BorderSide(color: _speed == entry.$1 ? _green : _border),
                      ),
                      child: Text(entry.$2, textAlign: TextAlign.center),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Hareket butonuna basılı tut; bıraktığında STOP gönderilir. ESP32, komut süresi dolarsa motorları donanımsal olarak durdurmalıdır.',
            style: TextStyle(color: _muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _motorColumn(String title, String forward, String reverse) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        _actionButton('⌃  İLERİ', forward),
        const SizedBox(height: 9),
        _actionButton('⌄  GERİ', reverse),
      ],
    );

  Widget _actionButton(String label, String command, {Color? color, bool hold = true}) {
    final enabled = _connected;
    final active = _activeMotion == command;
    final buttonColor = color ?? (active ? _green : _surfaceRaised);
    return Listener(
      onPointerDown: enabled && hold ? (_) => _beginMotion(command) : null,
      child: SizedBox(
        height: color != null ? 68 : 58,
        child: FilledButton(
          onPressed: !enabled
              ? null
              : hold
                  ? () {}
                  : () => _enqueueCommand(command),
          style: FilledButton.styleFrom(
            backgroundColor: buttonColor,
            foregroundColor: Colors.white,
            disabledBackgroundColor: _surfaceRaised,
            disabledForegroundColor: _muted,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(color == null ? 14 : 36)),
          ),
          child: Text(label, style: TextStyle(fontSize: color == null ? 15 : 19, fontWeight: FontWeight.bold)),
        ),
      ),
    );
  }

  void _onPointerUp(PointerEvent event) {
    _stopMotion();
    _endPanelHold(event);
  }

  Widget _connectionPage() {
    final status = _robotStatus ?? const <String, dynamic>{};
    String deviceState(Object? value, {String yes = 'Bağlı', String no = 'Bağlantı yok'}) =>
        value == true ? yes : value == false ? no : 'Veri yok';
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Robot bağlantısı', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          const Text('Telefonu ESP32_Ustoz_AP ağına bağla; internet gerekmez.', style: TextStyle(color: _muted)),
          const SizedBox(height: 18),
          Card(
            color: _surface,
            child: ListTile(
              leading: const Icon(Icons.wifi, color: _gold, size: 32),
              title: const Text('ESP32_Ustoz_AP'),
              subtitle: const Text('Robot Wi-Fi ağı'),
              trailing: const Text('192.168.4.1'),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _apiController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'ESP32 adresi', hintText: 'http://192.168.4.1'),
            onSubmitted: (value) => _apiBase = value.trim(),
          ),
          const SizedBox(height: 12),
          if (!_connected)
            FilledButton.icon(
              onPressed: _connecting ? null : _connectRobot,
              icon: _connecting
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.wifi_tethering),
              label: Text(_connecting ? 'BAĞLANIYOR…' : 'ESP32’YE BAĞLAN'),
            )
          else
            OutlinedButton.icon(
              onPressed: () => unawaited(_disconnectRobot()),
              icon: const Icon(Icons.link_off),
              label: const Text('BAĞLANTIYI KES'),
            ),
          if (_connectionError != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_connectionError!, style: const TextStyle(color: _red)),
            ),
          const SizedBox(height: 18),
          Card(
            color: _surface,
            child: Column(
              children: [
                _deviceRow('ESP32', status['deviceId']?.toString() ?? (_connected ? 'Bağlı' : 'Bağlantı yok')),
                _deviceRow(
                  'Sol / sağ motor',
                  '${deviceState(status['leftMotorConnected'])} / ${deviceState(status['rightMotorConnected'])}',
                ),
                _deviceRow('Fırça motoru', deviceState(status['brushMotorConnected'])),
                _deviceRow(
                  'Ön / arka lazer',
                  '${deviceState(status['frontLaserClear'], yes: 'Temiz', no: 'Engel')} / ${deviceState(status['rearLaserClear'], yes: 'Temiz', no: 'Engel')}',
                ),
                if (status['batteryPercent'] is num)
                  _deviceRow('Pil', '${(status['batteryPercent'] as num).toInt()}%'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_connected)
            FilledButton.tonalIcon(
              onPressed: _syncing ? null : _syncRobot,
              icon: _syncing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
              label: const Text('EKSİKLERİ EŞİTLE'),
            ),
          const SizedBox(height: 12),
          const Text(
            'Wi-Fi ağını telefon ayarlarından seç. Bu uygulama bağlantıyı /api/v1/status yanıtıyla doğrular.',
            style: TextStyle(color: _muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _deviceRow(String label, String value) => ListTile(
        dense: true,
        title: Text(label),
        trailing: Text(value, style: const TextStyle(color: _muted), textAlign: TextAlign.right),
      );
}

class SolarRow {
  SolarRow(this.panelCount, this.y, {this.tableCount = 1})
      : status = List<String>.filled(panelCount, 'pending'),
        temperatureC = List<double?>.filled(panelCount, null),
        thermalPng = List<Uint8List?>.filled(panelCount, null);

  SolarRow._(this.panelCount, this.y, this.tableCount, this.status, this.temperatureC)
      : thermalPng = List<Uint8List?>.filled(panelCount, null);

  final int panelCount;
  final double y;
  final int tableCount;
  final List<String> status;
  final List<double?> temperatureC;
  final List<Uint8List?> thermalPng;

  Map<String, Object?> toJson() => {
        'panelCount': panelCount,
        'y': y,
        'tableCount': tableCount,
        'status': status,
        'temperatureC': temperatureC,
      };

  factory SolarRow.fromJson(Map<String, dynamic> json) {
    final count = (json['panelCount'] as num).toInt();
    if (count < 1 || count > 100000) throw const FormatException('Geçersiz panel adedi.');
    final statuses = (json['status'] as List? ?? const [])
        .map((value) => const {'fault', 'scanned', 'pending'}.contains(value) ? value as String : 'pending')
        .take(count)
        .toList();
    while (statuses.length < count) {
      statuses.add('pending');
    }
    final temperatures = (json['temperatureC'] as List? ?? const [])
        .map((value) => (value as num?)?.toDouble())
        .take(count)
        .toList();
    while (temperatures.length < count) {
      temperatures.add(null);
    }
    final tableCount = (json['tableCount'] as num?)?.toInt() ?? 1;
    if (tableCount < 1) throw const FormatException('Geçersiz masa adedi.');
    return SolarRow._(count, (json['y'] as num?)?.toDouble() ?? 0, tableCount, statuses, temperatures);
  }
}

class DxfDrawing {
  const DxfDrawing({required this.rows, this.tableCount});

  final List<SolarRow> rows;
  final int? tableCount;
}

class _DxfPoint {
  const _DxfPoint(this.x, this.y, {this.height = 0});
  final double x;
  final double y;
  final double height;
}

class _DxfLine {
  const _DxfLine(this.layer, this.x1, this.y1, this.x2, this.y2);
  final String layer;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
}

class _DxfRect {
  const _DxfRect(this.minX, this.minY, this.maxX, this.maxY);
  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
}

class DxfReader {
  static String decode(List<int> bytes) {
    const binarySignature = 'AutoCAD Binary DXF';
    if (bytes.length >= binarySignature.length &&
        latin1.decode(bytes.take(binarySignature.length).toList()) == binarySignature) {
      throw const FormatException('Binary DXF detected. Export the drawing as an ASCII DXF first.');
    }

    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(bytes, littleEndian: true, offset: 2);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(bytes, littleEndian: false, offset: 2);
    }

    final sampleLength = bytes.length < 4096 ? bytes.length : 4096;
    var littleEndianNulls = 0;
    var bigEndianNulls = 0;
    for (var index = 0; index + 1 < sampleLength; index += 2) {
      if (bytes[index + 1] == 0) littleEndianNulls++;
      if (bytes[index] == 0) bigEndianNulls++;
    }
    final samplePairs = sampleLength ~/ 2;
    if (samplePairs > 0 && littleEndianNulls > samplePairs ~/ 2) {
      return _decodeUtf16(bytes, littleEndian: true);
    }
    if (samplePairs > 0 && bigEndianNulls > samplePairs ~/ 2) {
      return _decodeUtf16(bytes, littleEndian: false);
    }

    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }

  static String _decodeUtf16(List<int> bytes, {required bool littleEndian, int offset = 0}) {
    final codeUnits = <int>[];
    for (var index = offset; index + 1 < bytes.length; index += 2) {
      codeUnits.add(
        littleEndian ? bytes[index] | (bytes[index + 1] << 8) : (bytes[index] << 8) | bytes[index + 1],
      );
    }
    return String.fromCharCodes(codeUnits);
  }

  static DxfDrawing parseBytes(List<int> bytes) => parseDrawing(decode(bytes));

  static List<SolarRow> parse(String source) => parseDrawing(source).rows;

  static DxfDrawing parseDrawing(String source) {
    final lines = source.replaceAll('\r', '').split('\n');
    final pairs = <(String, String)>[];
    for (var index = 0; index + 1 < lines.length; index += 2) {
      final code = lines[index].replaceFirst('\uFEFF', '').trim();
      pairs.add((code, lines[index + 1].trim()));
    }

    final entities = <_DxfPoint>[];
    final linesInDrawing = <_DxfLine>[];
    var insideEntities = false;
    var index = 0;
    while (index < pairs.length) {
      final (code, value) = pairs[index];
      if (code == '2' && value == 'ENTITIES') insideEntities = true;
      if (insideEntities && code == '0' && value == 'ENDSEC') break;
      if (!insideEntities || code != '0') {
        index++;
        continue;
      }

      final type = value;
      index++;
      final data = <(String, String)>[];
      while (index < pairs.length && pairs[index].$1 != '0') {
        data.add(pairs[index]);
        index++;
      }

      if (type == 'LINE') {
        final layer = _firstValue(data, '8')?.toUpperCase() ?? '';
        final x1 = _firstNumber(data, '10');
        final y1 = _firstNumber(data, '20');
        final x2 = _firstNumber(data, '11');
        final y2 = _firstNumber(data, '21');
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          linesInDrawing.add(_DxfLine(layer, x1, y1, x2, y2));
        }
      } else if (type == 'INSERT') {
        final x = _firstNumber(data, '10');
        final y = _firstNumber(data, '20');
        if (x != null && y != null) entities.add(_DxfPoint(x, y));
      } else if (type == 'LWPOLYLINE') {
        final flags = (_firstNumber(data, '70') ?? 0).toInt();
        _addRectangle(entities, _polylinePoints(data), closed: (flags & 1) != 0);
      } else if (type == 'POLYLINE') {
        final flags = (_firstNumber(data, '70') ?? 0).toInt();
        final points = <(double, double)>[];
        while (index < pairs.length && pairs[index] == ('0', 'VERTEX')) {
          index++;
          final vertexData = <(String, String)>[];
          while (index < pairs.length && pairs[index].$1 != '0') {
            vertexData.add(pairs[index]);
            index++;
          }
          final x = _firstNumber(vertexData, '10');
          final y = _firstNumber(vertexData, '20');
          if (x != null && y != null) points.add((x, y));
        }
        if (index < pairs.length && pairs[index] == ('0', 'SEQEND')) {
          index++;
          while (index < pairs.length && pairs[index].$1 != '0') {
            index++;
          }
        }
        _addRectangle(entities, points, closed: (flags & 1) != 0);
      } else if (type == 'SOLID' || type == '3DFACE') {
        const coordinateCodes = <(String, String)>[
          ('10', '20'),
          ('11', '21'),
          ('12', '22'),
          ('13', '23'),
        ];
        final points = <(double, double)>[];
        for (final (xCode, yCode) in coordinateCodes) {
          final x = _firstNumber(data, xCode);
          final y = _firstNumber(data, yCode);
          if (x != null && y != null) points.add((x, y));
        }
        _addRectangle(entities, points, closed: true);
      }
    }

    final tableRows = _rowsFromLineTables(linesInDrawing);
    if (tableRows != null) {
      return DxfDrawing(rows: tableRows.rows, tableCount: tableRows.tableCount);
    }

    final rectangles = entities.where((point) => point.height > 0).toList();
    return DxfDrawing(rows: _groupPoints(rectangles.isNotEmpty ? rectangles : entities));
  }

  static ({List<SolarRow> rows, int tableCount})? _rowsFromLineTables(List<_DxfLine> lines) {
    final tableLines = lines.where((line) => line.layer == 'MASALAR').toList();
    final panelLines = lines.where((line) => line.layer == 'PANELLER').toList();
    final tables = _findTableRectangles(tableLines);
    if (tables.isEmpty) return null;

    final verticalLinesByYBounds = <(double, double), List<_DxfLine>>{};
    final horizontalLinesByXBounds = <(double, double), List<_DxfLine>>{};
    for (final line in panelLines) {
      if ((line.x1 - line.x2).abs() <= .001 && (line.y1 - line.y2).abs() > .001) {
        final bounds = (
          _roundedCoordinate(line.y1 < line.y2 ? line.y1 : line.y2),
          _roundedCoordinate(line.y1 > line.y2 ? line.y1 : line.y2),
        );
        verticalLinesByYBounds.putIfAbsent(bounds, () => []).add(line);
      } else if ((line.y1 - line.y2).abs() <= .001 && (line.x1 - line.x2).abs() > .001) {
        final bounds = (
          _roundedCoordinate(line.x1 < line.x2 ? line.x1 : line.x2),
          _roundedCoordinate(line.x1 > line.x2 ? line.x1 : line.x2),
        );
        horizontalLinesByXBounds.putIfAbsent(bounds, () => []).add(line);
      }
    }

    final panelCountsByY = <double, int>{};
    final tableCountsByY = <double, int>{};
    for (final table in tables) {
      final verticalDividers = <double>{};
      final horizontalDividers = <double>{};
      for (final line in _linesNearBounds(verticalLinesByYBounds, table.minY, table.maxY)) {
        if (((line.y1 < line.y2 ? line.y1 : line.y2) - table.minY).abs() <= .002 &&
            ((line.y1 > line.y2 ? line.y1 : line.y2) - table.maxY).abs() <= .002 &&
            line.x1 > table.minX + .001 &&
            line.x1 < table.maxX - .001) {
          verticalDividers.add(_roundedCoordinate(line.x1));
        }
      }
      for (final line in _linesNearBounds(horizontalLinesByXBounds, table.minX, table.maxX)) {
        if (((line.x1 < line.x2 ? line.x1 : line.x2) - table.minX).abs() <= .002 &&
            ((line.x1 > line.x2 ? line.x1 : line.x2) - table.maxX).abs() <= .002 &&
            line.y1 > table.minY + .001 &&
            line.y1 < table.maxY - .001) {
          horizontalDividers.add(_roundedCoordinate(line.y1));
        }
      }

      final panelColumns = verticalDividers.length + 1;
      final sortedHorizontalDividers = horizontalDividers.toList()..sort();
      final bandBounds = <double>[
        table.minY,
        ...sortedHorizontalDividers,
        table.maxY,
      ];
      for (var index = 0; index + 1 < bandBounds.length; index++) {
        final rowY = _roundedCoordinate((bandBounds[index] + bandBounds[index + 1]) / 2);
        panelCountsByY.update(rowY, (count) => count + panelColumns, ifAbsent: () => panelColumns);
        tableCountsByY.update(rowY, (count) => count + 1, ifAbsent: () => 1);
      }
    }

    final rowYs = panelCountsByY.keys.toList()..sort((a, b) => b.compareTo(a));
    return (
      rows: rowYs
          .map((y) => SolarRow(panelCountsByY[y]!, y, tableCount: tableCountsByY[y]!))
          .toList(),
      tableCount: tables.length,
    );
  }

  static Iterable<_DxfLine> _linesNearBounds(
    Map<(double, double), List<_DxfLine>> linesByBounds,
    double min,
    double max,
  ) sync* {
    final minKey = (_roundedCoordinate(min) * 1000).round();
    final maxKey = (_roundedCoordinate(max) * 1000).round();
    for (var minOffset = -2; minOffset <= 2; minOffset++) {
      for (var maxOffset = -2; maxOffset <= 2; maxOffset++) {
        yield* linesByBounds[
                ((minKey + minOffset) / 1000, (maxKey + maxOffset) / 1000)] ??
            const <_DxfLine>[];
      }
    }
  }

  static List<_DxfRect> _findTableRectangles(List<_DxfLine> tableLines) {
    final horizontalYByXBounds = <(double, double), Set<double>>{};
    final verticalEdges = <(double, double, double)>{};
    for (final line in tableLines) {
      if ((line.y1 - line.y2).abs() <= .001 && (line.x1 - line.x2).abs() > .001) {
        final bounds = (
          _roundedCoordinate(line.x1 < line.x2 ? line.x1 : line.x2),
          _roundedCoordinate(line.x1 > line.x2 ? line.x1 : line.x2),
        );
        horizontalYByXBounds.putIfAbsent(bounds, () => <double>{}).add(_roundedCoordinate(line.y1));
      } else if ((line.x1 - line.x2).abs() <= .001 && (line.y1 - line.y2).abs() > .001) {
        verticalEdges.add((
          _roundedCoordinate(line.x1),
          _roundedCoordinate(line.y1 < line.y2 ? line.y1 : line.y2),
          _roundedCoordinate(line.y1 > line.y2 ? line.y1 : line.y2),
        ));
      }
    }

    final rectangles = <(double, double, double, double)>{};
    for (final entry in horizontalYByXBounds.entries) {
      final ys = entry.value.toList()..sort();
      for (var lowIndex = 0; lowIndex < ys.length; lowIndex++) {
        for (var highIndex = lowIndex + 1; highIndex < ys.length; highIndex++) {
          final minY = ys[lowIndex];
          final maxY = ys[highIndex];
          if (!verticalEdges.contains((entry.key.$1, minY, maxY)) ||
              !verticalEdges.contains((entry.key.$2, minY, maxY))) {
            continue;
          }
          rectangles.add((entry.key.$1, minY, entry.key.$2, maxY));
        }
      }
    }

    return rectangles
        .map((rect) => _DxfRect(rect.$1, rect.$2, rect.$3, rect.$4))
        .toList();
  }

  static double _roundedCoordinate(double value) => double.parse(value.toStringAsFixed(3));

  static List<(double, double)> _polylinePoints(List<(String, String)> data) {
    final points = <(double, double)>[];
    for (var index = 0; index < data.length; index++) {
      if (data[index].$1 != '10') continue;
      final x = double.tryParse(data[index].$2);
      double? y;
      for (var next = index + 1; next < data.length && data[next].$1 != '10'; next++) {
        if (data[next].$1 == '20') {
          y = double.tryParse(data[next].$2);
          break;
        }
      }
      if (x != null && y != null) points.add((x, y));
    }
    return points;
  }

  static void _addRectangle(
    List<_DxfPoint> entities,
    List<(double, double)> points, {
    required bool closed,
  }) {
    if (!closed) return;
    final pointKeys = points.map((point) => '${point.$1.toStringAsFixed(3)},${point.$2.toStringAsFixed(3)}').toSet();
    final uniqueX = points.map((point) => point.$1.toStringAsFixed(3)).toSet();
    final uniqueY = points.map((point) => point.$2.toStringAsFixed(3)).toSet();
    if (pointKeys.length != 4 || uniqueX.length != 2 || uniqueY.length != 2) return;
    for (final x in uniqueX) {
      for (final y in uniqueY) {
        if (!pointKeys.contains('$x,$y')) return;
      }
    }
    final xs = points.map((point) => point.$1).toList();
    final ys = points.map((point) => point.$2).toList();
    final minX = xs.reduce((a, b) => a < b ? a : b);
    final maxX = xs.reduce((a, b) => a > b ? a : b);
    final minY = ys.reduce((a, b) => a < b ? a : b);
    final maxY = ys.reduce((a, b) => a > b ? a : b);
    entities.add(_DxfPoint((minX + maxX) / 2, (minY + maxY) / 2, height: maxY - minY));
  }

  static double? _firstNumber(List<(String, String)> data, String code) {
    for (final pair in data) {
      if (pair.$1 == code) return double.tryParse(pair.$2);
    }
    return null;
  }

  static String? _firstValue(List<(String, String)> data, String code) {
    for (final pair in data) {
      if (pair.$1 == code) return pair.$2;
    }
    return null;
  }

  static List<SolarRow> _groupPoints(List<_DxfPoint> points) {
    if (points.isEmpty) return [];
    final ordered = [...points]..sort((a, b) => b.y.compareTo(a.y));
    final distinctY = ordered.map((point) => point.y).toSet().toList()..sort((a, b) => b.compareTo(a));
    final gaps = <double>[];
    for (var index = 1; index < distinctY.length; index++) {
      final gap = distinctY[index - 1] - distinctY[index];
      if (gap > 0) gaps.add(gap);
    }
    gaps.sort();
    final heights = points.map((point) => point.height).where((height) => height > 0).toList()..sort();
    final tolerance = heights.isNotEmpty
        ? heights[heights.length ~/ 2] * .45
        : gaps.isNotEmpty
            ? gaps[gaps.length ~/ 2] * .15
            : .01;
    final groups = <({double y, List<_DxfPoint> points})>[];
    for (final point in ordered) {
      final groupIndex = groups.indexWhere((group) => (group.y - point.y).abs() <= tolerance);
      if (groupIndex == -1) {
        groups.add((y: point.y, points: [point]));
      } else {
        final previous = groups[groupIndex];
        final members = [...previous.points, point];
        groups[groupIndex] = (
          y: members.fold<double>(0, (sum, member) => sum + member.y) / members.length,
          points: members,
        );
      }
    }
    groups.sort((a, b) => b.y.compareTo(a.y));
    return groups
        .map((group) => SolarRow(group.points.length, group.y))
        .toList();
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(color: _muted, fontSize: 11)),
        ],
      );
}

class _SolarPanelsPainter extends CustomPainter {
  const _SolarPanelsPainter({
    required this.row,
    required this.startPanel,
    required this.showPanelNumbers,
  });

  final SolarRow row;
  final int? startPanel;
  final bool showPanelNumbers;
  static final _labelPainters = <int, TextPainter>{};

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint();
    final border = Paint()..style = PaintingStyle.stroke;
    for (var index = 0; index < row.panelCount; index++) {
      fill.color = switch (row.status[index]) {
        'fault' => const Color(0xFFB83844),
        'scanned' => const Color(0xFF21865B),
        _ => const Color(0xFF1D2B40),
      };
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(index * 46.0, 0, 42, 52),
        const Radius.circular(6),
      );
      canvas.drawRRect(rect, fill);
      border
        ..color = startPanel == index ? _gold : _border
        ..strokeWidth = startPanel == index ? 2 : 1;
      canvas.drawRRect(rect, border);
      if (showPanelNumbers) {
        final label = _labelPainters.putIfAbsent(
          index + 1,
          () => TextPainter(
            text: TextSpan(text: '${index + 1}', style: const TextStyle(color: Colors.white, fontSize: 11)),
            textDirection: TextDirection.ltr,
          )..layout(),
        );
        label.paint(canvas, Offset(index * 46.0 + (42 - label.width) / 2, (52 - label.height) / 2));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SolarPanelsPainter oldDelegate) => true;
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value, this.color = Colors.white});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Expanded(
        child: Card(
          color: _surface,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
            child: Column(
              children: [
                Text(label, style: const TextStyle(color: _muted, fontSize: 10)),
                const SizedBox(height: 3),
                Text(value, style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ),
      );
}
