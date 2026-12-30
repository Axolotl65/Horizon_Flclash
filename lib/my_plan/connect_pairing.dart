import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'connect_protocol.dart';

class ConnectPairingDialog extends StatefulWidget {
  const ConnectPairingDialog({
    super.key,
    required this.intent,
    required this.client,
  });

  final ConnectIntent intent;
  final ConnectClient client;

  @override
  State<ConnectPairingDialog> createState() => ConnectPairingDialogState();
}

class ConnectPairingDialogState extends State<ConnectPairingDialog> {
  final _code = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  String? _error;
  late ConnectIntent _intent = widget.intent;

  void acceptResend(ConnectIntent next) {
    if (_busy ||
        next.issuer != _intent.issuer ||
        next.request == _intent.request) {
      return;
    }
    setState(() {
      _intent = next;
      _code.clear();
      _error = null;
    });
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _code.text.length != 6) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final tokens = await widget.client.pair(_intent, _code.text);
      if (mounted) Navigator.of(context).pop(tokens);
    } on ConnectException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error.code) {
          'invalid_grant' => '配对码有误或已失效，请重试或在网页重新发起。',
          'unsupported' => '服务暂不支持配对，请在网页选择旧版连接。',
          'invalid_response' => '无法核实服务响应，请在网页检查设备状态。',
          _ => '连接中断，请先在网页检查设备是否已配对，再重试。',
        };
        _code.clear();
      });
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final code = _code.text;
    return PopScope<ConnectTokens>(
      canPop: !_busy,
      child: AlertDialog(
        title: 'FlClash · 设备配对',
        hasFields: true,
        trailing: IconButton(
          key: ValueKey(_busy),
          tooltip: '关闭',
          icon: const GlyphIcon(AppGlyphs.close),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                GlyphIcon(AppGlyphs.link, size: 24, color: colors.onSurface),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text('··· → ···'),
                ),
                GlyphIcon(AppGlyphs.send, size: 24, color: colors.primary),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              '输入网页上的配对码',
              textAlign: TextAlign.center,
              style: AppTextStyle.headline
                  .of(context)
                  .copyWith(color: colors.onSurface),
            ),
            const SizedBox(height: 6),
            Text(widget.intent.issuer, textAlign: TextAlign.center),
            const SizedBox(height: 22),
            Semantics(
              label: '六位配对码',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _busy ? null : _focus.requestFocus,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    ExcludeSemantics(
                      child: ListenableBuilder(
                        listenable: _focus,
                        builder: (context, _) => Row(
                          children: [
                            for (var i = 0; i < 6; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              Expanded(
                                child: Container(
                                  height: 52,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: _error != null
                                          ? colors.error
                                          : _focus.hasFocus && i == code.length
                                          ? colors.primary
                                          : colors.outlineVariant,
                                    ),
                                  ),
                                  child: Text(
                                    i < code.length ? code[i] : '',
                                    style: AppTextStyle.title2
                                        .of(context, emphasized: true)
                                        .copyWith(
                                          color: colors.onSurface,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // A single secure input receives keyboard edits for all six cells.
                    IgnorePointer(
                      child: Opacity(
                        opacity: 0,
                        alwaysIncludeSemantics: true,
                        child: EditableText(
                          controller: _code,
                          focusNode: _focus,
                          autofocus: true,
                          readOnly: _busy,
                          obscureText: true,
                          enableInteractiveSelection: false,
                          enableIMEPersonalizedLearning: false,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.number,
                          textInputAction: TextInputAction.done,
                          style: AppTextStyle.body.of(context),
                          cursorColor: colors.primary,
                          backgroundCursorColor: colors.surface,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          onChanged: (_) => setState(() => _error = null),
                          onSubmitted: (_) => _submit(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colors.error),
                ),
              ),
            ],
            const SizedBox(height: 22),
            FilledButton(
              // Prism's state controller notifies during a disabled-state update.
              key: ValueKey(_busy || code.length != 6),
              onPressed: _busy || code.length != 6 ? null : _submit,
              child: Text(_busy ? '正在配对…' : '确认配对'),
            ),
            const SizedBox(height: 10),
            const Text('请切回原网页查看配对码', textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}
