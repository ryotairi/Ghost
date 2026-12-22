// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

import '../utils/l10n.dart';

/// Full-screen camera QR scanner. Pops with the trimmed payload of the first
/// QR code it reads, or with null when the user closes it without scanning.
class QrScannerPage extends StatefulWidget {
  const QrScannerPage({super.key});

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage> {
  final GlobalKey _qrKey = GlobalKey(debugLabel: 'QR');
  QRViewController? _controller;
  StreamSubscription<Barcode>? _subscription;
  bool _handled = false;

  @override
  void reassemble() {
    super.reassemble();
    final QRViewController? controller = _controller;
    if (controller == null) return;
    if (Platform.isAndroid) {
      controller.pauseCamera();
    } else if (Platform.isIOS) {
      controller.resumeCamera();
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    // The QRView/plugin owns the controller's lifecycle; disposing it here
    // would race the widget it was created for.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_outlined),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(context.l10n.profilesScanQr),
      ),
      body: Stack(
        children: <Widget>[
          QRView(
            key: _qrKey,
            onQRViewCreated: _onQRViewCreated,
            formatsAllowed: const <BarcodeFormat>[BarcodeFormat.qrcode],
            overlay: QrScannerOverlayShape(
              borderColor: Theme.of(context).colorScheme.primary,
              borderRadius: 10,
              borderLength: 30,
              borderWidth: 8,
            ),
          ),
        ],
      ),
    );
  }

  void _onQRViewCreated(QRViewController controller) {
    _controller = controller;
    // Workaround for QR Scanner is started in Pause mode
    // https://github.com/juliuscanute/qr_code_scanner/issues/538#issuecomment-1133883828
    if (Platform.isAndroid) {
      controller.pauseCamera();
    }
    controller.resumeCamera();
    _subscription = controller.scannedDataStream.listen(_handleScan);
  }

  void _handleScan(Barcode scanData) {
    if (_handled) return;
    final String code = scanData.code?.trim() ?? '';
    if (code.isEmpty) return;
    _handled = true;
    _subscription?.cancel();
    _subscription = null;
    Navigator.of(context).pop(code);
  }
}
