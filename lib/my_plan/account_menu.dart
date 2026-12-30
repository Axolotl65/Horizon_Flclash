import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'managed_surface.dart';
import 'models.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';

String horizonPageTitle(BuildContext context, WidgetRef ref, PageLabel label) {
  if (!ref.watch(horizonWorkspaceProvider)) return label.label;
  final zh = myPlanRoutingStrings(context).isZh;
  return switch (label) {
    PageLabel.dashboard when !ref.watch(horizonAdvancedProvider) =>
      zh ? '首页' : 'Home',
    PageLabel.myPlan => zh ? '我的订阅' : 'My subscription',
    _ => label.label,
  };
}

Future<void> openWorkspace(MyPlanSession session, String page) async {
  final url = session.server.resolve('/app/workspace/$page');
  if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
    dialogs.showBanner('无法打开网页', level: BannerLevel.warning);
  }
}

final workspaceDraftProvider = Provider.autoDispose<RouteDraft>((ref) {
  ref.watch(myPlanSessionProvider);
  ref.watch(currentProfileIdProvider);
  return RouteDraft();
});

enum AccountAction { sync, basic, advanced, signOut }

// The subscription page owns sync, conflict recovery and signing out, even
// when a command starts on a different tab.
class AccountCommand extends Notifier<AccountAction?> {
  @override
  AccountAction? build() {
    ref.watch(myPlanSessionProvider);
    ref.watch(currentProfileIdProvider);
    return null;
  }

  void send(AccountAction? action) => state = action;
}

final accountCommandProvider = NotifierProvider<AccountCommand, AccountAction?>(
  AccountCommand.new,
);

class HorizonAccountButton extends ConsumerWidget {
  const HorizonAccountButton({super.key, this.sidebar = false});
  final bool sidebar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(myPlanSessionProvider);
    if (session == null || !ref.watch(horizonWorkspaceProvider)) {
      return const SizedBox.shrink();
    }
    final advanced = ref.watch(horizonAdvancedProvider);
    final zh = myPlanRoutingStrings(context).isZh;
    final basicTitle = zh ? '普通模式' : 'Basic';
    final advancedTitle = zh ? '进阶模式' : 'Advanced';
    final label = advanced ? advancedTitle : basicTitle;
    final name = session.username.isEmpty ? 'Horizon' : session.username;
    final cs = context.colorScheme;
    void send(AccountAction action) {
      if (!context.mounted ||
          ref.read(myPlanSessionProvider) != session ||
          !ref.read(horizonWorkspaceProvider)) {
        return;
      }
      ref.read(accountCommandProvider.notifier).send(action);
      ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.myPlan);
    }

    final avatar = Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: cs.primary.withValues(alpha: .1),
      ),
      child: Text(
        name.characters.first,
        style: AppTextStyle.body
            .of(context, emphasized: true)
            .copyWith(color: cs.primary),
      ),
    );
    return PopupAnchor(
      targetBuilder: (open) => Semantics(
        label: '$name · $label',
        button: true,
        child: PressSurface(
          key: const Key('horizon_account'),
          shape: AppShape.md,
          fill: const Color(0x00000000),
          onPressed: open,
          minimum: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: sidebar
              ? LayoutBuilder(
                  builder: (context, box) {
                    if (box.maxWidth < 145) return Center(child: avatar);
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        spacing: 10,
                        children: [
                          avatar,
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyle.body.of(
                                    context,
                                    emphasized: true,
                                  ),
                                ),
                                Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyle.footnote
                                      .of(context)
                                      .toLighter,
                                ),
                              ],
                            ),
                          ),
                          const GlyphIcon(AppGlyphs.chevronUp, size: 16),
                        ],
                      ),
                    );
                  },
                )
              : avatar,
        ),
      ),
      popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            label: name,
            subtitle: session.server.host,
            glyph: AppGlyphs.account,
            onPressed: () => openWorkspace(session, 'account'),
          ),
          PopupMenuItem(
            label: basicTitle,
            section: PopupMenuSection(title: zh ? '此设备' : 'This device'),
            checked: !advanced,
            onPressed: () => advanced ? send(AccountAction.basic) : null,
          ),
          PopupMenuItem(
            label: advancedTitle,
            checked: advanced,
            onPressed: () => !advanced ? send(AccountAction.advanced) : null,
          ),
          PopupMenuItem(
            label: zh ? '同步订阅' : 'Sync subscription',
            section: const PopupMenuSection(),
            glyph: AppGlyphs.sync,
            onPressed: () => send(AccountAction.sync),
          ),
          PopupMenuItem(
            label: zh ? '我的设备' : 'My devices',
            glyph: AppGlyphs.devices,
            onPressed: () => openWorkspace(session, 'subscription'),
          ),
          PopupMenuItem(
            label: zh ? '退出登录' : 'Sign out',
            danger: true,
            section: const PopupMenuSection(),
            onPressed: () => send(AccountAction.signOut),
          ),
        ],
      ),
    );
  }
}
