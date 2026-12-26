import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class TvDeviceChannel {
  TvDeviceChannel._();

  static const MethodChannel _channel = MethodChannel('yt_control/device');

  static Future<bool> isAndroidTv() async {
    if (kIsWeb) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isAndroidTv');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> getDeviceName() async {
    if (kIsWeb) return 'Android TV';
    try {
      final result = await _channel.invokeMethod<String>('getDeviceName');
      return result ?? 'Android TV';
    } on MissingPluginException {
      return 'Android TV';
    } on PlatformException {
      return 'Android TV';
    }
  }

  static Future<bool> startHubService() async {
    if (kIsWeb) return false;
    try {
      final result = await _channel.invokeMethod<bool>('startHubService');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> stopHubService() async {
    if (kIsWeb) return false;
    try {
      final result = await _channel.invokeMethod<bool>('stopHubService');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> launchSmartTube() async {
    if (kIsWeb) return false;
    try {
      final result = await _channel.invokeMethod<bool>('launchSmartTube');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<int?> getSystemVolume() async {
    if (kIsWeb) return null;
    try {
      return await _channel.invokeMethod<int>('getSystemVolume');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<int?> setSystemVolume(int level) async {
    if (kIsWeb) return null;
    try {
      return await _channel.invokeMethod<int>(
        'setSystemVolume',
        {'level': level.clamp(0, 100)},
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
