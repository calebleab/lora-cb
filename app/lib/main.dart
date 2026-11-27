import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';

import 'background/radio_notification.dart';
import 'radio_controller.dart';
import 'ui/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  RadioNotification.init();
  final controller = RadioController();
  await controller.init();
  RadioNotification.listen((action) {
    if (action == RadioNotification.disconnectAction) controller.disconnect();
  });
  runApp(LoraCbApp(controller: controller));
  controller.autoConnectLast();
  // Channel links (QR scanned by the camera, or tapped in a message) open the app here.
  AppLinks().uriLinkStream.listen(
        (uri) => controller.offerLink(uri.toString()),
        onError: (_) {}, // malformed intent: nothing to import
      );
}

class LoraCbApp extends StatelessWidget {
  final RadioController controller;
  const LoraCbApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LoRa CB',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.amber,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: HomeScreen(controller: controller),
    );
  }
}
