import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Google reCAPTCHA v2 Checkbox for Matrix Synapse UIA.
class RecaptchaWidget extends StatefulWidget {
  final String siteKey;
  final String baseUrl;
  final ValueChanged<String> onTokenReceived;
  final ValueChanged<String>? onError;

  const RecaptchaWidget({
    Key? key,
    required this.siteKey,
    required this.baseUrl,
    required this.onTokenReceived,
    this.onError,
  }) : super(key: key);

  @override
  State<RecaptchaWidget> createState() => _RecaptchaWidgetState();
}

class _RecaptchaWidgetState extends State<RecaptchaWidget> {
  late final WebViewController _controller;

  bool _isLoading = true;
  bool _tokenReceived = false;

  @override
  void initState() {
    super.initState();

    final safeSiteKey = jsonEncode(widget.siteKey);

    final html = '''
<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 100%;
    min-height: 420px;
    background: transparent;
    overflow: auto;
  }
  body {
    display: flex;
    justify-content: center;
    align-items: flex-start;
    padding-top: 12px;
    box-sizing: border-box;
  }
</style>
<script>
  function onRecaptchaLoad() {
    try {
      grecaptcha.render('recaptcha-container', {
        sitekey: $safeSiteKey,
        callback: function(token) {
          RecaptchaCallback.postMessage(token);
        },
        'expired-callback': function() {
          RecaptchaExpired.postMessage('expired');
        },
        'error-callback': function() {
          RecaptchaError.postMessage('Google reCAPTCHA error');
        },
        theme: 'light',
        size: 'normal'
      });
    } catch (e) {
      RecaptchaError.postMessage(String(e));
    }
  }
</script>
<script
  src="https://www.google.com/recaptcha/api.js?onload=onRecaptchaLoad&render=explicit"
  async defer>
</script>
</head>
<body>
  <div id="recaptcha-container"></div>
</body>
</html>
''';

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel(
        'RecaptchaCallback',
        onMessageReceived: (message) {
          if (!mounted || _tokenReceived) return;

          _tokenReceived = true;
          widget.onTokenReceived(message.message);
        },
      )
      ..addJavaScriptChannel(
        'RecaptchaError',
        onMessageReceived: (message) {
          if (!mounted) return;
          widget.onError?.call(message.message);
        },
      )
      ..addJavaScriptChannel(
        'RecaptchaExpired',
        onMessageReceived: (_) {
          if (!mounted) return;
          _tokenReceived = false;
          widget.onError?.call('CAPTCHA expired. Please try again.');
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (mounted) {
              setState(() => _isLoading = false);
            }
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame == false) return;
            widget.onError?.call(
              'Unable to load Google reCAPTCHA: ${error.description}',
            );
          },
        ),
      )
      ..loadHtmlString(
        html,
        baseUrl: widget.baseUrl,
      );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 440,
      width: double.infinity,
      child: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_isLoading)
            const Center(
              child: CircularProgressIndicator(),
            ),
        ],
      ),
    );
  }
}
