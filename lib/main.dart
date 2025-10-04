// lib/main.dart （修正版：增加超时检查，保证3分钟后一定清空）
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 强制横屏
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]).then((_) => runApp(const CoalApp()));
}

// 数据模型
class CoalData {
  final String coalType;
  final String date;
  final String details;
  final String rfid;
  final String timestamp;

  CoalData({
    required this.coalType,
    required this.date,
    required this.details,
    required this.rfid,
    required this.timestamp,
  });

  factory CoalData.fromJson(Map<String, dynamic> json) {
    return CoalData(
      coalType: json['coal_type'] ?? '',
      date: json['date'] ?? '',
      details: json['details'] ?? '',
      rfid: json['rfid'] ?? '',
      timestamp: json['timestamp'] ?? '',
    );
  }
}

class CoalApp extends StatelessWidget {
  const CoalApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SouthGoBi App',
      debugShowCheckedModeBanner: false,
      home: const CoalHome(),
    );
  }
}

class CoalHome extends StatefulWidget {
  const CoalHome({super.key});
  @override
  State<CoalHome> createState() => _CoalHomeState();
}

class _CoalHomeState extends State<CoalHome> {
  // UI 状态
  String coaldata_display = '等待数据...';
  String coaldata_timestamp = '';
  bool loading = false;

  // 定时器
  Timer? _periodicTimer;
  Timer? _clearDataTimer;
  final Duration dataHoldDuration = const Duration(minutes: 1);
  // final Duration dataHoldDuration = const Duration(minutes: 3);
  // 最近一次成功获取时间
  DateTime? _lastSuccessTime;

  // 配置项（按需修改）
  final String backendUrl = 'http://192.168.50.1:6000/coal'; // 请改为你的后端地址
  final int pollIntervalSec = 15;
  final String targetSSID = 'ZXFSothGB'; // 目标热点 SSID（部分匹配可用 contains）
  final int txPower = -59; // 发射功率（可调整）

  double wifi_distance = double.infinity;
  String wifi_status = "正在检测...";

  @override
  void initState() {
    super.initState();
    _ensurePermissions().then((_) => _startPolling());
  }

  @override
  void dispose() {
    _periodicTimer?.cancel();
    _clearDataTimer?.cancel();
    super.dispose();
  }

  // 后端请求
  Future<CoalData> fetchCoalData() async {
    final uri = Uri.parse(backendUrl);
    final resp = await http.get(uri).timeout(const Duration(seconds: 6));
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      final Map<String, dynamic> jsonData = json.decode(resp.body);
      return CoalData.fromJson(jsonData);
    } else {
      throw Exception('HTTP ${resp.statusCode}');
    }
  }

  double estimateDistance(int rssi, int txPower) {
    return pow(10, (txPower - rssi) / (10 * 2)).toDouble();
  }

  // 调度清理（3 分钟 Timer）
  void _scheduleClearOldData() {
    // 取消并重新创建，确保每次断开都从零计时
    _clearDataTimer?.cancel();
    _clearDataTimer = Timer(dataHoldDuration, () {
      // Timer 到期时再次检查并清理
      _performClearOldData();
      _clearDataTimer = null;
    });
  }

  // 立即清理（被 Timer 或超时检测调用）
  void _performClearOldData() {
    setState(() {
      coaldata_display = '等待数据...';
      coaldata_timestamp = '';
      _lastSuccessTime = null;
    });
  }

  void _cancelClearOldData() {
    _clearDataTimer?.cancel();
    _clearDataTimer = null;
  }

  // 新增：在每次轮询开始时调用，若已超时则立即清空（双保险）
  void _checkClearByTimeout() {
    if (_lastSuccessTime != null) {
      final now = DateTime.now();
      final diff = now.difference(_lastSuccessTime!);
      if (diff >= dataHoldDuration) {
        // 已经超时 —— 立刻清空
        _performClearOldData();
        // 取消任何旧定时器
        _cancelClearOldData();
      }
    }
  }

  // 主检测逻辑：保持你指定的行为
  Future<void> checkDistanceAndFetchData() async {
    try {
      // 先检查是否应当基于时间清除旧数据（以防 Timer 未触发）
      _checkClearByTimeout();

      final info = NetworkInfo();
      String? rawSSID = await info.getWifiName();
      String? ssid = rawSSID;
      if (ssid != null) ssid = ssid.replaceAll('"', '');

      // 未连接到目标 SSID
      if (ssid == null || !ssid.contains(targetSSID)) {
        // 立即显示未连接
        setState(() {
          wifi_status = '未连接到目标：$targetSSID';
          wifi_distance = double.infinity;
        });

        if (_lastSuccessTime != null) {
          // 有历史数据，则保留并（重新）启动 3 分钟清除计时
          _scheduleClearOldData();
        } else {
          // 无历史数据，立即清空显示
          setState(() {
            coaldata_display = '等待数据...';
            coaldata_timestamp = '';
          });
        }
        return;
      }

      // 已连接到目标 SSID：尝试扫描以获取 RSSI
      final canScan = await WiFiScan.instance.canStartScan(
        askPermissions: true,
      );
      if (canScan != CanStartScan.yes) {
        setState(() => wifi_status = '已连接 $targetSSID（无法启动扫描）');
        return;
      }

      await WiFiScan.instance.startScan();
      final results = await WiFiScan.instance.getScannedResults();

      WiFiAccessPoint? ap;
      try {
        ap = results.firstWhere((e) => e.ssid == targetSSID);
      } catch (e) {
        setState(() {
          wifi_status = '已连接 $targetSSID（未检测到 AP）';
        });
        if (_lastSuccessTime != null) {
          _scheduleClearOldData();
        } else {
          setState(() {
            coaldata_display = '等待数据...';
            coaldata_timestamp = '';
          });
        }
        return;
      }

      final int rssi = ap.level;
      final double dist = estimateDistance(rssi, txPower);
      setState(() {
        wifi_distance = dist;
        wifi_status = '估算WiFi距离：${dist.toStringAsFixed(2)} 米';
      });

      // 取消任何清除 Timer，因为现在已连接
      _cancelClearOldData();

      // 立刻请求后端并处理结果
      setState(() => loading = true);
      try {
        final CoalData data = await fetchCoalData();
        setState(() {
          coaldata_display = data.coalType;
          coaldata_timestamp = data.timestamp;
          _lastSuccessTime = DateTime.now();
          loading = false;
        });
        _cancelClearOldData();
      } catch (e) {
        setState(() {
          loading = false;
          wifi_status = '已连接 $targetSSID，但获取数据失败';
        });
        if (_lastSuccessTime != null) {
          _scheduleClearOldData();
        } else {
          setState(() {
            coaldata_display = '获取数据失败';
            coaldata_timestamp = '';
          });
        }
      }
    } catch (e) {
      setState(() {
        wifi_status = '检测异常: ${e.toString()}';
      });
    }
  }

  // 权限
  Future<void> _ensurePermissions() async {
    if (await Permission.location.isDenied ||
        await Permission.locationWhenInUse.isDenied) {
      await Permission.location.request();
    }
  }

  // 启动轮询：先做超时检查，再做实际检测（双保险）
  void _startPolling() {
    // 立即执行一次
    _checkClearByTimeout();
    checkDistanceAndFetchData();

    _periodicTimer = Timer.periodic(Duration(seconds: pollIntervalSec), (_) {
      _checkClearByTimeout();
      checkDistanceAndFetchData();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Container(
          // color: Colors.white,
          color: Colors.blue[200],
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                children: [
                  Image.asset(
                    'assets/img/logo.png',
                    width: 200,
                    height: 40,
                    fit: BoxFit.contain,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GestureDetector(
                      onDoubleTap: checkDistanceAndFetchData,
                      child: Text(
                        wifi_status,
                        style: const TextStyle(fontSize: 18),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: Center(
                  child: Container(
                    color: Colors.blue[200],
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final w = constraints.maxWidth;
                            final h = constraints.maxHeight;
                            return SizedBox(
                              width: w,
                              height: h,
                              child: FittedBox(
                                fit: BoxFit.contain,
                                alignment: Alignment.center,
                                child: Text(
                                  coaldata_display,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 300,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.redAccent,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        if (loading)
                          const Positioned(
                            top: 20,
                            right: 20,
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: CircularProgressIndicator(),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),

              Align(
                alignment: Alignment.bottomRight,
                child: Text(
                  coaldata_timestamp,
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
