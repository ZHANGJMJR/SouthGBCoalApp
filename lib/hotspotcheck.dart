import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

class HotspotDistanceChecker extends StatefulWidget {
  @override
  _HotspotDistanceCheckerState createState() => _HotspotDistanceCheckerState();
}

class _HotspotDistanceCheckerState extends State<HotspotDistanceChecker> {
  final String targetSSID = 'ZXFSothGB'; // 树莓派热点名称
  final int txPower = -59; // 发射功率（根据实际情况调整）
  String status = '正在检测...';

  @override
  void initState() {
    super.initState();
    checkDistanceAndFetchData();
  }

  Future<void> requestPermissions() async {
    await Permission.location.request();
  }

  Future<void> checkDistanceAndFetchData() async {
    final info = NetworkInfo();
    final currentSSID = await info.getWifiName();

    if (currentSSID == null || !currentSSID.contains(targetSSID)) {
      setState(() => status = '未连接到目标热点：$targetSSID');
      return;
    }

    final canScan = await WiFiScan.instance.canStartScan(askPermissions: true);
    if (canScan != CanStartScan.yes) {
      setState(() => status = '无法启动 Wi-Fi 扫描');
      return;
    }

    await WiFiScan.instance.startScan();
    final results = await WiFiScan.instance.getScannedResults();

    WiFiAccessPoint? hotspot;
    try {
      hotspot = results.firstWhere((ap) => ap.ssid == targetSSID);
    } catch (e) {
      setState(() => status = '未找到目标热点：$targetSSID');
      return;
    }

    final rssi = hotspot.level;
    final distance = estimateDistance(rssi, txPower);
    setState(() => status = '估算距离：${distance.toStringAsFixed(2)} 米');

    if (distance <= 10) {
      // await fetchDataFromHotspot();
    }
  }

  double estimateDistance(int rssi, int txPower) {
    return pow(10, (txPower - rssi) / (10 * 2)).toDouble();
  }

  Future<void> fetchDataFromHotspot() async {
    try {
      final response = await http.get(Uri.parse('http://192.168.50.1/coal'));
      if (response.statusCode == 200) {
        setState(() => status = '数据获取成功：${response.body}');
      } else {
        setState(() => status = '数据请求失败：${response.statusCode}');
      }
    } catch (e) {
      setState(() => status = '请求异常：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('热点距离检测')),
      body: Center(child:GestureDetector(child: Text(status, style: TextStyle(fontSize: 18)),onDoubleTap: checkDistanceAndFetchData,) ),
    );
  }
}
