import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/add.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connect_home.dart';
import 'managed_surface.dart';
import 'profile_integrity.dart';
import 'state.dart';

class HorizonAddSubscriptionButton extends StatelessWidget {
  const HorizonAddSubscriptionButton({super.key});

  @override
  Widget build(BuildContext context) => AddProfileMenu(
    builder: (open) => FilledButton.icon(
      icon: const GlyphIcon(AppGlyphs.add),
      label: const Text('添加订阅'),
      onPressed: open,
    ),
  );
}

class HorizonOtherSubscriptionsRow extends ConsumerWidget {
  const HorizonOtherSubscriptionsRow({super.key, this.showAdd = false});
  final bool showAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return generateSection(
      items: [
        if (showAdd)
          AddProfileMenu(
            builder: (open) => ListItem(
              leading: const GlyphIcon(AppGlyphs.addCircle),
              title: Text(
                '添加订阅',
                style: TextStyle(color: context.colorScheme.primary),
              ),
              onTap: open,
            ),
          ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.swap),
          title: const Text('使用其他订阅'),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: () async {
            final source = ref.read(currentProfileIdProvider);
            final profile = await showNestedSheet<Profile>(
              context,
              builder: (_) => const ProfilesView(otherSubscriptions: true),
            );
            if (context.mounted &&
                profile != null &&
                ref.read(currentProfileIdProvider) == source) {
              await _switch(context, ref, profile, HorizonOwnership.ordinary);
            }
          },
        ),
      ],
    );
  }
}

Future<void> _switch(
  BuildContext context,
  WidgetRef ref,
  Profile target,
  HorizonOwnership ownership,
) async {
  final returning = ownership == HorizonOwnership.current;
  final source = ref.read(currentProfileIdProvider);
  final session = ref.read(myPlanSessionProvider);
  bool valid() =>
      context.mounted &&
      !ref.read(safeModeProvider) &&
      ref.read(currentProfileIdProvider) == source &&
      ref.read(myPlanSessionProvider) == session &&
      ref.read(profilesProvider).getProfile(target.id) == target &&
      ref.read(horizonOwnershipProvider(target)) == ownership &&
      (!returning ||
          (session != null &&
              session.grant?.closed != true &&
              (session.grant == null ||
                  session.grant!.profileUrl == target.url)));
  if (!valid()) return;
  final confirmed = await dialogs.showMessage(
    title: returning ? '返回 Horizon？' : '切换到 FlClash？',
    message: TextSpan(
      text: returning
          ? '将使用 Horizon 订阅，保留当前配置。'
          : '将使用「${target.realLabel}」，保留 Horizon 账号和订阅。',
    ),
    confirmText: returning ? '返回' : '切换',
  );
  if (confirmed != true || !valid()) return;
  if (returning) {
    final error = session?.grant != null
        ? await deviceSelectionError(ref, target)
        : await ref.read(myPlanProfileBytesReaderProvider)(target) == null
        ? '未找到设备配置，请先同步'
        : null;
    if (!valid()) return;
    if (error != null) {
      final reconnect = await dialogs.showMessage(
        title: '重新连接 Horizon？',
        message: TextSpan(text: error),
        confirmText: '重新连接',
      );
      if (reconnect == true && context.mounted && valid()) {
        await BaseNavigator.push(
          context,
          const SubscriptionGuide(reopened: true),
        );
      }
      return;
    }
  }
  ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.dashboard);
  ref.read(currentProfileIdProvider.notifier).value = target.id;
}

class HorizonReturnButton extends ConsumerWidget {
  const HorizonReturnButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(safeModeProvider) || ref.watch(myPlanManagedActiveProvider)) {
      return const SizedBox.shrink();
    }
    final session = ref.watch(myPlanSessionProvider);
    final source =
        session?.grant?.profileUrl ??
        ref.watch(myPlanSubscriptionSourceProvider)?.toString();
    Profile? target;
    var recover = false;
    for (final profile in ref.watch(profilesProvider)) {
      switch (ref.watch(horizonOwnershipProvider(profile))) {
        case HorizonOwnership.current:
          if (session != null &&
              session.grant?.closed != true &&
              (source == null || profile.url == source)) {
            target ??= profile;
          }
        case HorizonOwnership.unverified || HorizonOwnership.bound:
          recover = true;
        case HorizonOwnership.ordinary:
          break;
      }
    }
    if (session == null && !recover) return const SizedBox.shrink();
    final selected = target;
    void connect() =>
        BaseNavigator.push(context, const SubscriptionGuide(reopened: true));
    void activate() =>
        _switch(context, ref, selected!, HorizonOwnership.current);
    Widget button(VoidCallback onPressed) => TonalButton(
      size: TonalButtonSize.bar,
      glyph: AppGlyphs.undo,
      label: selected == null ? '连接 Horizon' : '返回 Horizon',
      onPressed: onPressed,
    );
    if (!recover) return button(selected == null ? connect : activate);
    return PopupAnchor(
      targetBuilder: button,
      popupBuilder: (_) => PopupMenu(
        items: [
          if (selected != null)
            PopupMenuItem(
              glyph: AppGlyphs.undo,
              label: '返回 Horizon',
              onPressed: activate,
            ),
          PopupMenuItem(
            glyph: AppGlyphs.link,
            label: '重新授权',
            onPressed: connect,
          ),
          PopupMenuItem(
            glyph: AppGlyphs.profiles,
            label: '管理本地副本',
            onPressed: () => showNestedSheet<void>(
              context,
              builder: (_) => const ProfilesView(recovery: true),
            ),
          ),
        ],
      ),
    );
  }
}
