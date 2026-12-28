import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';

import '../models/host_profile.dart';
import '../services/remote_session_controller.dart';
import '../theme/apple_tokens.dart';
import 'tactile_button.dart';

/// 阶段三核心浮层：屏幕比例自适应选择 + 自定义隐私屏保（内置壁纸 / 本地上传）+ 可选开机自启
/// 严格遵循 apple-design-skill：外层 Regular Liquid Glass，内容区实心分组卡片
class DisplayPrivacySheet extends StatefulWidget {
  const DisplayPrivacySheet({
    super.key,
    required this.controller,
    required this.reduceTransparency,
    required this.viewportSize,
  });

  final RemoteSessionController controller;
  final bool reduceTransparency;
  final Size viewportSize;

  @override
  State<DisplayPrivacySheet> createState() => _DisplayPrivacySheetState();
}

class _DisplayPrivacySheetState extends State<DisplayPrivacySheet> {
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onUpdate);
    widget.controller.requestPhase3State();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _pickAndUploadWallpaper() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
    );
    if (res == null || res.files.isEmpty) return;
    final picked = res.files.first;
    final path = picked.path;
    if (path == null) return;
    setState(() => _uploading = true);
    try {
      await widget.controller.uploadCustomPrivacyWallpaper(path, picked.name);
      if (widget.controller.privacyEnabled) {
        widget.controller.applyPrivacyConfig(
          enabled: true,
          preset: PrivacyPresetOption.custom,
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final clientW = (widget.viewportSize.width * dpr).round();
    final clientH = (widget.viewportSize.height * dpr).round();
    // 三层严格同心递进：外弹窗 32 - 14 = 内卡片 18；内卡片 18 - 10 = 内控件 8
    const modalPadding = 14.0;
    const cardPadding = 10.0;
    final cardRadius =
        AppleTokens.concentricRadius(AppleTokens.radiusModalDeep, modalPadding);
    final innerControlRadius =
        AppleTokens.concentricRadius(cardRadius, cardPadding);

    return SafeArea(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 680),
          margin: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.modal,
            reduceTransparency: widget.reduceTransparency,
            borderRadius: BorderRadius.circular(AppleTokens.radiusModalDeep),
            padding: const EdgeInsets.all(modalPadding),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '显示比例与隐私屏保',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: AppleTokens.label(context),
                        ),
                      ),
                      TactileButton(
                        variant: TactileButtonVariant.ghost,
                        size: TactileButtonSize.compact,
                        borderRadius: 999,
                        leadingIcon: CupertinoIcons.xmark,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // 1. 屏幕比例选择区（默认自动匹配，可随时改选原生或指定比例）
                  Text(
                    '屏幕比例模式（退出远控自动恢复原分辨率）',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppleTokens.label2(context),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final mode in DisplayAspectMode.values)
                        _AspectChip(
                          label: mode.shortLabel,
                          selected: ctrl.aspectMode == mode,
                          onTap: () => ctrl.applyDisplayAspect(
                            mode,
                            clientWidth: clientW,
                            clientHeight: clientH,
                          ),
                        ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // 2. 隐私屏保区（默认关闭，退出远控必恢复正常）
                  Container(
                    padding: const EdgeInsets.all(cardPadding),
                    decoration: AppleTokens.superellipseDecoration(
                      radius: cardRadius,
                      color: AppleTokens.bgCell(context),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '隐私屏保（默认关闭）',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: AppleTokens.label(context),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '台式机显示屏保图片，远控画面穿透无遮挡；退出远控自动恢复正常',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppleTokens.label2(context),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            CupertinoSwitch(
                              value: ctrl.privacyEnabled,
                              onChanged: (v) => ctrl.applyPrivacyConfig(
                                enabled: v,
                                preset: ctrl.privacyPreset,
                                blockLocalInput: ctrl.blockLocalInput,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          height: 0.5,
                          color: AppleTokens.separator(context),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '同时锁定台式机本地键鼠',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: AppleTokens.label(context),
                                    ),
                                  ),
                                  Text(
                                    '防止旁人误触（本地紧急解锁：Ctrl+Alt+Shift+U）',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppleTokens.label2(context),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            CupertinoSwitch(
                              value: ctrl.blockLocalInput,
                              onChanged: (v) => ctrl.applyPrivacyConfig(
                                enabled: ctrl.privacyEnabled,
                                preset: ctrl.privacyPreset,
                                blockLocalInput: v,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '选择屏保样式（内置默认壁纸或本地上传）',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppleTokens.label2(context),
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 82,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: PrivacyPresetOption.values.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 10),
                            itemBuilder: (ctx, i) {
                              final p = PrivacyPresetOption.values[i];
                              final selected = ctrl.privacyPreset == p;
                              final isCustomMissing =
                                  p == PrivacyPresetOption.custom &&
                                      !ctrl.hasCustomWallpaper;
                              return _PresetThumbnail(
                                preset: p,
                                selected: selected,
                                borderRadius: innerControlRadius,
                                subtitle: isCustomMissing ? '未上传' : null,
                                onTap: () {
                                  if (isCustomMissing) {
                                    _pickAndUploadWallpaper();
                                  } else {
                                    ctrl.applyPrivacyConfig(
                                      enabled: ctrl.privacyEnabled,
                                      preset: p,
                                      blockLocalInput: ctrl.blockLocalInput,
                                    );
                                  }
                                },
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        TactileButton(
                          variant: TactileButtonVariant.primary,
                          size: TactileButtonSize.regular,
                          expand: true,
                          borderRadius: innerControlRadius,
                          onPressed: _uploading ? null : _pickAndUploadWallpaper,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_uploading)
                                const CupertinoActivityIndicator(
                                  color: CupertinoColors.white,
                                )
                              else
                                const Icon(
                                  CupertinoIcons.photo_on_rectangle,
                                  size: 16,
                                  color: CupertinoColors.white,
                                ),
                              const SizedBox(width: 8),
                              Text(
                                _uploading
                                    ? '正在上传屏保图片...'
                                    : (ctrl.hasCustomWallpaper
                                        ? '更换本地自定义屏保图片'
                                        : '从本地上传自定义屏保图片'),
                                style: const TextStyle(
                                  color: CupertinoColors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 18),

                  // 3. 被控端可选开机自启（默认关闭）
                  Container(
                    padding: const EdgeInsets.all(cardPadding),
                    decoration: AppleTokens.superellipseDecoration(
                      radius: cardRadius,
                      color: AppleTokens.bgCell(context),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '台式机开机自启（可选）',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: AppleTokens.label(context),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '高权限模式可远程点击 Windows 管理员 UAC 弹窗',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppleTokens.label2(context),
                          ),
                        ),
                        const SizedBox(height: 10),
                        CupertinoSlidingSegmentedControl<AutostartOption>(
                          groupValue: ctrl.autostartMode,
                          children: {
                            for (final a in AutostartOption.values)
                              a: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                  horizontal: 4,
                                ),
                                child: Text(
                                  a.label,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                          },
                          onValueChanged: (v) {
                            if (v != null) ctrl.applyAutostartMode(v);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AspectChip extends StatelessWidget {
  const _AspectChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TactileButton(
      label: label,
      variant: selected
          ? TactileButtonVariant.primary
          : TactileButtonVariant.secondary,
      size: TactileButtonSize.compact,
      onPressed: onTap,
    );
  }
}

class _PresetThumbnail extends StatelessWidget {
  const _PresetThumbnail({
    required this.preset,
    required this.selected,
    required this.borderRadius,
    required this.onTap,
    this.subtitle,
  });

  final PrivacyPresetOption preset;
  final bool selected;
  final double borderRadius;
  final VoidCallback onTap;
  final String? subtitle;

  ShapeDecoration _previewDecoration(BuildContext context) {
    final side = BorderSide(
      color: selected
          ? AppleTokens.accentLight
          : AppleTokens.separator(context),
      width: selected ? 2.2 : 0.8,
    );
    switch (preset) {
      case PrivacyPresetOption.aurora:
        return AppleTokens.superellipseDecoration(
          radius: borderRadius,
          side: side,
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF153B6E), Color(0xFF28205A), Color(0xFF0E1320)],
          ),
        );
      case PrivacyPresetOption.midnight:
        return AppleTokens.superellipseDecoration(
          radius: borderRadius,
          side: side,
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1E2430), Color(0xFF0C0F14)],
          ),
        );
      case PrivacyPresetOption.away:
        return AppleTokens.superellipseDecoration(
          radius: borderRadius,
          side: side,
          color: const Color(0xFF1B1E24),
        );
      case PrivacyPresetOption.black:
        return AppleTokens.superellipseDecoration(
          radius: borderRadius,
          side: side,
          color: CupertinoColors.black,
        );
      case PrivacyPresetOption.custom:
        return AppleTokens.superellipseDecoration(
          radius: borderRadius,
          side: side,
          gradient: const LinearGradient(
            colors: [Color(0xFF2B2D33), Color(0xFF1B1C20)],
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 96,
        decoration: _previewDecoration(context),
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(
                  preset == PrivacyPresetOption.custom
                      ? CupertinoIcons.photo
                      : preset == PrivacyPresetOption.black
                          ? CupertinoIcons.moon_fill
                          : CupertinoIcons.sparkles,
                  size: 15,
                  color: CupertinoColors.white,
                ),
                if (selected)
                  const Icon(
                    CupertinoIcons.checkmark_circle_fill,
                    size: 16,
                    color: AppleTokens.accentDark,
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  preset.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: CupertinoColors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: const TextStyle(
                      color: Color(0xB3FFFFFF),
                      fontSize: 10,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
