import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';

import '../models/host_profile.dart';
import '../services/remote_session_controller.dart';
import '../theme/apple_tokens.dart';
import 'tactile_button.dart';

/// 严格遵循 Apple HIG 与 Liquid Glass 双层规范的跨设备文件传输浮层
/// - 外层 Sheet：Regular Liquid Glass
/// - 内部列表行：纯实心分组表面，确保文件名与大小对比度 >= 4.5:1
class FileTransferSheet extends StatefulWidget {
  const FileTransferSheet({
    super.key,
    required this.controller,
    required this.reduceTransparency,
  });

  final RemoteSessionController controller;
  final bool reduceTransparency;

  @override
  State<FileTransferSheet> createState() => _FileTransferSheetState();
}

class _FileTransferSheetState extends State<FileTransferSheet> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onUpdate);
    widget.controller.listRemoteDirectory(widget.controller.currentRemotePath);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _pickAndUpload() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: false);
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    final path = picked.path;
    if (path == null) return;
    await widget.controller.uploadLocalFile(path, picked.name);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final transfer = ctrl.activeTransfer;
    const modalPadding = 16.0;
    final innerRadius =
        AppleTokens.concentricRadius(AppleTokens.radiusModal, modalPadding);

    return SafeArea(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
          margin: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.modal,
            reduceTransparency: widget.reduceTransparency,
            borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
            padding: const EdgeInsets.all(modalPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 标题与唯一 Prominent 上传按钮
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '跨设备文件传输',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              color: AppleTokens.label(context),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            ctrl.currentRemotePath.isEmpty
                                ? '台式机磁盘根目录'
                                : ctrl.currentRemotePath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: AppleTokens.label2(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                    TactileButton(
                      variant: TactileButtonVariant.primary,
                      size: TactileButtonSize.compact,
                      leadingIcon: CupertinoIcons.arrow_up_doc,
                      label: '上传文件',
                      onPressed: _pickAndUpload,
                    ),
                    const SizedBox(width: 8),
                    TactileButton(
                      variant: TactileButtonVariant.ghost,
                      size: TactileButtonSize.compact,
                      borderRadius: 999,
                      leadingIcon: CupertinoIcons.xmark,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                // 路径导航操作栏
                Row(
                  children: [
                    TactileButton(
                      variant: TactileButtonVariant.secondary,
                      size: TactileButtonSize.compact,
                      leadingIcon: CupertinoIcons.chevron_left,
                      label: '上一级',
                      onPressed: ctrl.currentRemotePath.isEmpty
                          ? null
                          : () => ctrl.listRemoteDirectory(ctrl.parentRemotePath),
                    ),
                    const SizedBox(width: 8),
                    TactileButton(
                      variant: TactileButtonVariant.tertiary,
                      size: TactileButtonSize.compact,
                      label: '所有磁盘',
                      onPressed: () => ctrl.listRemoteDirectory(''),
                    ),
                    const Spacer(),
                    TactileButton(
                      variant: TactileButtonVariant.ghost,
                      size: TactileButtonSize.compact,
                      leadingIcon: CupertinoIcons.refresh,
                      onPressed: () =>
                          ctrl.listRemoteDirectory(ctrl.currentRemotePath),
                    ),
                  ],
                ),

                // 当前传输进度卡片（实心分组卡片，同心内缩 28 - 16 = 12）
                if (transfer != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: AppleTokens.superellipseDecoration(
                      radius: innerRadius,
                      color: AppleTokens.bgCell(context),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                '${transfer.isUpload ? "上传" : "下载"}：${transfer.fileName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppleTokens.label(context),
                                ),
                              ),
                            ),
                            Text(
                              transfer.error != null
                                  ? '失败'
                                  : transfer.completed
                                      ? '已完成'
                                      : '${(transfer.progress * 100).toStringAsFixed(0)}%',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: transfer.error != null
                                    ? AppleTokens.redFill(context)
                                    : transfer.completed
                                        ? AppleTokens.green(context)
                                        : AppleTokens.accentText(context),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRSuperellipse(
                          borderRadius: BorderRadius.circular(999),
                          child: SizedBox(
                            height: 5,
                            child: Stack(
                              children: [
                                Container(color: AppleTokens.fill2(context)),
                                FractionallySizedBox(
                                  widthFactor: transfer.progress,
                                  child: Container(
                                    color: transfer.error != null
                                        ? AppleTokens.redFill(context)
                                        : AppleTokens.accentFill(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (transfer.savedPath != null && transfer.completed) ...[
                          const SizedBox(height: 4),
                          Text(
                            '已保存至：${transfer.savedPath}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: AppleTokens.label2(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                // Content Layer: 实心分组目录与文件列表（超椭圆裁剪 + 同心 12）
                Expanded(
                  child: ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(innerRadius),
                    child: DecoratedBox(
                      decoration: AppleTokens.superellipseDecoration(
                        radius: innerRadius,
                        color: AppleTokens.bgCell(context),
                      ),
                      child: ctrl.fsLoading
                        ? const Center(child: CupertinoActivityIndicator())
                        : ctrl.fsError != null
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    ctrl.fsError!,
                                    style: TextStyle(
                                      color: AppleTokens.redFill(context),
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                              )
                            : ctrl.remoteEntries.isEmpty
                                ? Center(
                                    child: Text(
                                      '该文件夹为空',
                                      style: TextStyle(
                                        color: AppleTokens.label2(context),
                                        fontSize: 14,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    itemCount: ctrl.remoteEntries.length,
                                    separatorBuilder: (_, _) => Container(
                                      height: 0.5,
                                      margin: const EdgeInsets.only(left: 50),
                                      color: AppleTokens.separator(context),
                                    ),
                                    itemBuilder: (ctx, i) {
                                      final item = ctrl.remoteEntries[i];
                                      return _FsRow(
                                        entry: item,
                                        onTap: () {
                                          if (item.isDir) {
                                            ctrl.listRemoteDirectory(item.path);
                                          } else {
                                            ctrl.downloadRemoteFile(item);
                                          }
                                        },
                                      );
                                    },
                                  ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FsRow extends StatelessWidget {
  const _FsRow({required this.entry, required this.onTap});

  final RemoteFsEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      minimumSize: const Size(44, 48),
      onPressed: onTap,
      child: Row(
        children: [
          Icon(
            entry.isDir ? CupertinoIcons.folder_fill : CupertinoIcons.doc_fill,
            size: 22,
            color: entry.isDir
                ? AppleTokens.accentText(context)
                : AppleTokens.label2(context),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: AppleTokens.label(context),
                  ),
                ),
                Text(
                  entry.formattedSize,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppleTokens.label2(context),
                  ),
                ),
              ],
            ),
          ),
          Icon(
            entry.isDir
                ? CupertinoIcons.chevron_right
                : CupertinoIcons.arrow_down_circle,
            size: 18,
            color: entry.isDir
                ? AppleTokens.label2(context)
                : AppleTokens.accentText(context),
          ),
        ],
      ),
    );
  }
}
