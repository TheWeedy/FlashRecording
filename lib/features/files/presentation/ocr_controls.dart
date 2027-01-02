import 'dart:io';
import 'package:flutter/material.dart';
import '../../../utils/app_localizations.dart';
import '../data/ocr_engine.dart';

class OcrControls extends StatefulWidget {
  const OcrControls({super.key, this.enabled = true});
  final bool enabled;
  @override
  State<OcrControls> createState() => _OcrControlsState();
}

class _OcrControlsState extends State<OcrControls> {
  OcrEngine? mode;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    loadOcrEngine().then((v) {
      if (mounted) setState(() => mode = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    final l = context.l10n;
    final labels = {
      OcrEngine.smart: l.ui('智能 · 按需复核', 'Smart · selective', 'スマート・部分確認'),
      OcrEngine.fast: l.ui('快速 · ML Kit', 'Fast · ML Kit', '高速・ML Kit'),
      OcrEngine.detailed: l.ui('精细 · 两次识别', 'Detailed · two passes', '精細・二重認識'),
    };
    return DropdownButtonFormField<OcrEngine>(
      key: ValueKey(mode),
      initialValue: mode,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: l.ui('图片 OCR · 默认模式', 'Default image OCR', '画像 OCR の既定モード'),
        helperMaxLines: 3,
        helperText: switch (mode) {
          OcrEngine.smart => l.ui(
            '本地 PP-OCRv5 复核最多 12 行混排或疑似错误文字。',
            'PP-OCRv5 checks up to 12 mixed or suspect lines locally.',
            '混在・不明な行を最大12行まで端末内で再確認。',
          ),
          OcrEngine.detailed => l.ui(
            '本地 PP-OCRv5 复核前 128 行，耗时更长。',
            'PP-OCRv5 checks up to 128 lines locally. Slower.',
            '最大128行を端末内で再確認。時間がかかります。',
          ),
          _ => l.ui('仅使用 ML Kit。', 'ML Kit only.', 'ML Kit のみ。'),
        },
      ),
      items: [
        for (final entry in labels.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      onChanged: !widget.enabled || saving || mode == null
          ? null
          : (v) async {
              if (v == null) return;
              setState(() => saving = true);
              try {
                if (!await saveOcrEngine(v)) throw StateError('preferences');
                if (mounted) setState(() => mode = v);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        l.ui('设置保存失败', 'Settings not saved', '設定の保存に失敗しました'),
                      ),
                    ),
                  );
                }
              } finally {
                if (mounted) setState(() => saving = false);
              }
            },
    );
  }
}

Future<bool?> reviewOcr(
  BuildContext context,
  String original,
  String enhanced,
  String engines,
  int ms,
) {
  final l = context.l10n;
  var useEnhanced = true;
  return showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, update) => AlertDialog(
        title: Text(l.ui('核对识别结果', 'Review OCR', '認識結果を確認')),
        content: SizedBox(
          width: 560,
          height: MediaQuery.sizeOf(c).height * .52,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$engines · $ms ms', style: Theme.of(c).textTheme.bodySmall),
              if (original != enhanced)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final v in [false, true])
                      ChoiceChip(
                        label: Text(
                          v ? l.ui('融合', 'Enhanced', '補正後') : 'ML Kit',
                        ),
                        selected: v == useEnhanced,
                        onSelected: (_) => update(() => useEnhanced = v),
                      ),
                  ],
                ),
              const Divider(),
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(useEnhanced ? enhanced : original),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(l.cancel)),
          FilledButton(
            onPressed: () => Navigator.pop(c, useEnhanced),
            child: Text(l.save),
          ),
        ],
      ),
    ),
  );
}
