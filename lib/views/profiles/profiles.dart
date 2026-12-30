import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/custom/custom.dart';
import 'package:fl_clash/views/profiles/extend/extend.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'add.dart';
import 'edit.dart';
import 'preview.dart';

double get _profileItemHeight {
  final measure = globalState.measure;
  return listRowExtent(
    titleHeight: measure.textHeight(AppTextStyle.headline),
    subtitleHeight: measure.textHeight(AppTextStyle.footnote),
  );
}

class ProfilesView extends ConsumerStatefulWidget {
  const ProfilesView({
    super.key,
    this.picker = false,
    this.recovery = false,
    this.otherSubscriptions = false,
  });

  /// Clears the bar and opens at the top, for switching profiles from a sheet.
  final bool picker;
  final bool recovery;
  final bool otherSubscriptions;

  @override
  ConsumerState<ProfilesView> createState() => _ProfilesViewState();
}

class _ProfilesViewState extends ConsumerState<ProfilesView> {
  bool _isUpdating = false;

  Future<void> _updateProfiles(List<Profile> profiles) async {
    if (_isUpdating == true) {
      return;
    }
    _isUpdating = true;
    final appLocalizations = context.appLocalizations;
    final profilesAction = ref.read(profilesActionProvider.notifier);
    final List<UpdatingMessage> messages = [];
    final updateProfiles = profiles.map<Future>((profile) async {
      if (profile.type != ProfileType.url ||
          ref.read(horizonOwnershipProvider(profile)) ==
              HorizonOwnership.bound) {
        return;
      }
      try {
        await profilesAction.updateProfile(profile, showLoading: true);
      } catch (e) {
        messages.add(
          UpdatingMessage(
            label: profile.realLabel,
            message: userFacingErrorMessage(e, appLocalizations),
          ),
        );
      }
    });
    await Future.wait(updateProfiles);
    dialogs.showFailures(messages);
    _isUpdating = false;
  }

  List<IconButtonData> _buildActions(List<Profile> profiles) {
    return profiles.isNotEmpty
        ? [
            IconButtonData(
              glyph: AppGlyphs.sync,
              onPressed: () {
                _updateProfiles(profiles);
              },
              tooltip: context.appLocalizations.update,
            ),
            IconButtonData(
              glyph: AppGlyphs.sort,
              onPressed: () {
                showNestedSheet(
                  context,
                  builder: (_) {
                    return ReorderableProfilesSheet(profiles: profiles);
                  },
                );
              },
              tooltip: context.appLocalizations.profilesSort,
            ),
          ]
        : [];
  }

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (_, ref, _) {
        final appLocalizations = context.appLocalizations;
        final isLoading = ref.watch(loadingProvider(LoadingTag.profiles));
        final state = ref.watch(profilesStateProvider);
        final safeMode = ref.watch(safeModeProvider);
        final profiles = [
          for (final profile in state.profiles)
            if (safeMode ||
                (switch (ref.watch(horizonOwnershipProvider(profile))) {
                  HorizonOwnership.ordinary => !widget.recovery,
                  HorizonOwnership.bound ||
                  HorizonOwnership.unverified => widget.recovery,
                  HorizonOwnership.current => false,
                }))
              profile,
        ];
        if (widget.otherSubscriptions) {
          return Scaffold(
            title: '选择其他订阅',
            body: Builder(
              builder: (context) => ListView(
                padding: context.listInsets.page(
                  top: context.contentTopPadding,
                  bottom: 16 + context.bottomInset,
                ),
                children: [
                  generateSection(
                    atTop: true,
                    items: [
                      for (final profile in profiles)
                        ListItem(
                          leading: GlyphIcon(
                            profile.type == ProfileType.url
                                ? AppGlyphs.cloudDownload
                                : AppGlyphs.profiles,
                          ),
                          title: Text(
                            profile.realLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              switch (profile.type) {
                                ProfileType.url => appLocalizations.remote,
                                ProfileType.file => appLocalizations.local,
                                ProfileType.custom => appLocalizations.custom,
                              },
                              if (profile.lastUpdateDate case final date?)
                                date.getLastUpdateTimeDesc(
                                  context,
                                  compact: true,
                                ),
                            ].join(' · '),
                          ),
                          trailing: const GlyphIcon(AppGlyphs.chevronForward),
                          onTap: () => Navigator.of(context).pop(profile),
                        ),
                      AddProfileMenu(
                        builder: (open) => ListItem(
                          leading: const GlyphIcon(AppGlyphs.addCircle),
                          title: Text(
                            '添加订阅',
                            style: TextStyle(
                              color: context.colorScheme.primary,
                            ),
                          ),
                          onTap: open,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }
        final spacing = cardSpacingOf(context, ref.watch(viewModeProvider));
        final picker = widget.picker || widget.recovery;
        return Scaffold(
          isLoading: isLoading,
          title: widget.recovery ? '本地副本' : appLocalizations.profiles,
          iconActions: picker ? const [] : _buildActions(profiles),
          actions: profiles.isEmpty || picker
              ? null
              : [
                  AddProfileMenu(
                    builder: (open) => IconButton(
                      tooltip: appLocalizations.addProfile,
                      onPressed: open,
                      icon: const GlyphIcon(AppGlyphs.addCircle),
                    ),
                  ),
                ],
          body: NullStatusSwitcher(
            isEmpty: profiles.isEmpty,
            nullStatus: NullStatus(
              label: appLocalizations.nullTip(appLocalizations.profiles),
              description: appLocalizations.nullProfileDesc,
              illustration: NullStatusIllustration.profile,
              action: AddProfileMenu(
                builder: (open) => TonalButton(
                  size: TonalButtonSize.bar,
                  glyph: AppGlyphs.addCircle,
                  label: appLocalizations.addProfile,
                  onPressed: open,
                ),
              ),
            ),
            child: _ProfilesGrid(
              profiles: profiles,
              currentProfileId: state.currentProfileId,
              spacing: spacing,
              revealsSelected: !picker,
            ),
          ),
        );
      },
    );
  }
}

class _ProfilesGrid extends ConsumerStatefulWidget {
  const _ProfilesGrid({
    required this.profiles,
    required this.currentProfileId,
    required this.spacing,
    required this.revealsSelected,
  });

  final List<Profile> profiles;
  final int? currentProfileId;
  final double spacing;
  final bool revealsSelected;

  @override
  ConsumerState<_ProfilesGrid> createState() => _ProfilesGridState();
}

class _ProfilesGridState extends ConsumerState<_ProfilesGrid> {
  ScrollController? _controller;
  var _revealed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_revealed ||
        !widget.revealsSelected ||
        !PageActivityScope.isActiveOf(context)) {
      return;
    }
    _revealed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealSelected());
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  double get _horizontalPadding => context.listInsets.margin;

  EdgeInsets get _padding => EdgeInsets.only(
    left: _horizontalPadding,
    right: _horizontalPadding,
    top: context.contentTopPadding,
    bottom: 76 + context.bottomInset,
  );

  int _columnsFor(double width) => getProfilesColumns(
    width - _horizontalPadding * 2,
    spacing: widget.spacing,
    minItemWidth: profileItemMinWidth.ap(context),
  );

  ({double height, double? selected}) _measure(double width) {
    final columns = _columnsFor(width);
    final index = widget.profiles.indexWhere(
      (p) => p.id == widget.currentProfileId,
    );
    final stride = _profileItemHeight + widget.spacing;
    return (
      height:
          (widget.profiles.length / columns).ceil() * stride -
          widget.spacing +
          _padding.vertical,
      selected: index < 0 ? null : (index ~/ columns) * stride,
    );
  }

  double? _revealOffset({
    required double width,
    required double viewport,
    required double pixels,
    required double maxScrollExtent,
  }) {
    final atTop = _measure(width).selected;
    if (atTop == null) return null;
    final atBottom = atTop + _padding.vertical + _profileItemHeight - viewport;
    if (pixels >= atBottom && pixels <= atTop) return null;
    return ((atTop + atBottom) / 2).clamp(0.0, maxScrollExtent);
  }

  double _initialOffset(Size size) {
    if (!_revealed) return 0;
    final extent = _measure(size.width).height;
    return _revealOffset(
          width: size.width,
          viewport: size.height,
          pixels: 0,
          maxScrollExtent: math.max(0, extent - size.height),
        ) ??
        0;
  }

  void _revealSelected() {
    final controller = _controller;
    if (!mounted || controller == null || !controller.hasClients) {
      return;
    }
    final position = controller.position;
    final offset = _revealOffset(
      width: context.size!.width,
      viewport: position.viewportDimension,
      pixels: position.pixels,
      maxScrollExtent: position.maxScrollExtent,
    );
    if (offset != null) {
      controller.jumpTo(offset);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _controller ??= sheetScrollController(
          context,
          initialScrollOffset: _initialOffset(constraints.biggest),
        );
        return CustomScrollView(
          key: profilesStoreKey,
          controller: _controller,
          slivers: [
            SliverPadding(padding: EdgeInsets.only(top: _padding.top)),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: _horizontalPadding),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _columnsFor(constraints.maxWidth),
                  mainAxisSpacing: widget.spacing,
                  crossAxisSpacing: widget.spacing,
                  mainAxisExtent: _profileItemHeight,
                ),
                itemCount: widget.profiles.length,
                itemBuilder: (context, index) => ProfileItem(
                  key: ValueKey(widget.profiles[index].id),
                  profile: widget.profiles[index],
                  groupValue: widget.currentProfileId,
                  onChanged: (id) =>
                      ref.read(currentProfileIdProvider.notifier).value = id,
                ),
              ),
            ),
            SliverPadding(padding: EdgeInsets.only(bottom: _padding.bottom)),
          ],
        );
      },
    );
  }
}

class ProfileItem extends ConsumerWidget {
  final Profile profile;
  final int? groupValue;
  final void Function(int? value) onChanged;

  const ProfileItem({
    super.key,
    required this.profile,
    required this.groupValue,
    required this.onChanged,
  });

  Future<void> _handleDeleteProfile(BuildContext context, WidgetRef ref) async {
    final profilesAction = ref.read(profilesActionProvider.notifier);
    final appLocalizations = context.appLocalizations;
    final users = await profilesAction.providerUsers(profile);
    final res = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(
        text: users.isEmpty
            ? appLocalizations.deleteTip(appLocalizations.profile)
            : appLocalizations.providerInUse(
                profile.realLabel,
                users.map((item) => item.realLabel).join(', '),
              ),
      ),
      destructive: true,
      confirmText: appLocalizations.delete,
    );
    if (res != true) {
      return;
    }
    await profilesAction.deleteProfile(profile.id);
  }

  Future<void> _handlePreview(BuildContext context) async {
    unawaited(
      pushNestedPage<void>(context, PreviewProfileView(profile: profile)),
    );
  }

  Future updateProfile(WidgetRef ref) async {
    if (profile.type != ProfileType.url) return;
    await globalState.loadingRun(() async {
      await ref
          .read(profilesActionProvider.notifier)
          .updateProfile(profile, showLoading: true);
    }, tag: LoadingTag.profiles);
  }

  void _handleShowEditExtendPage(BuildContext context) {
    showNestedExtend(
      context,
      builder: (context) => EditProfileView(profile: profile),
    );
  }

  SubscriptionInfo? get _subscriptionInfo =>
      profile.type == ProfileType.url ? profile.subscriptionInfo : null;

  String _subtitle(BuildContext context) {
    final info = _subscriptionInfo;
    if (info != null && info.usage != null) {
      final used = info.upload + info.download;
      return '${used.traffic.show} / ${info.total.traffic.show}';
    }
    final appLocalizations = context.appLocalizations;
    return switch (profile.type) {
      ProfileType.url => appLocalizations.remote,
      ProfileType.file => appLocalizations.local,
      ProfileType.custom => appLocalizations.custom,
    };
  }

  Widget _buildTrailing(BuildContext context, {required bool isUpdating}) {
    return AnimatedSwitcher(
      duration: context.motionDuration(commonDuration),
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: AlignmentDirectional.centerEnd,
        children: [...previousChildren, ?currentChild],
      ),
      child: isUpdating
          ? const ActivityIndicator(key: ValueKey('updating'), size: 24)
          : LastUpdateTimeText(
              key: const ValueKey('lastUpdate'),
              lastUpdateDate: profile.lastUpdateDate,
              style: AppTextStyle.footnote.of(context).toLighter,
              compact: true,
            ),
    );
  }

  Future<void> _handleCopyLink(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: profile.url));
    if (context.mounted) {
      dialogs.showBanner(
        context.appLocalizations.copySuccess,
        level: BannerLevel.success,
      );
    }
  }

  Future<void> _handleExportFile(BuildContext context) async {
    final appLocalizations = context.appLocalizations;
    final res = await globalState.safeRun<bool>(() async {
      final mFile = await profile.file;
      final value = await picker.saveFile(
        profile.exportFileName,
        mFile.readAsBytesSync(),
      );
      if (value == null) return false;
      return true;
    }, title: appLocalizations.tip);
    if (res == true && context.mounted) {
      dialogs.showBanner(
        appLocalizations.exportSuccess,
        level: BannerLevel.success,
      );
    }
  }

  void _handlePushGenProfilePage(BuildContext context, int id) {
    BaseNavigator.push(context, ExtendView(profileId: id));
  }

  void _handlePushCustomProfilePage(BuildContext context, int id) {
    BaseNavigator.push(context, CustomProfileView(profileId: id));
  }

  void _handleEdit(BuildContext context) {
    if (profile.type == ProfileType.custom) {
      _handlePushCustomProfilePage(context, profile.id);
    } else {
      _handleShowEditExtendPage(context);
    }
  }

  List<PopupMenuItem> _menuItems(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final ownership = ref.read(horizonOwnershipProvider(profile));
    final isUrl =
        profile.type == ProfileType.url && ownership != HorizonOwnership.bound;
    final isCustom = profile.type == ProfileType.custom;
    return [
      PopupMenuItem(
        glyph: AppGlyphs.edit,
        label: appLocalizations.edit,
        onPressed: () => _handleEdit(context),
      ),
      if (isCustom) ...[
        PopupMenuItem(
          glyph: AppGlyphs.textShort,
          label: appLocalizations.rename,
          onPressed: () {
            renameProfile(context, ref, profile);
          },
        ),
        PopupMenuItem(
          glyph: AppGlyphs.eye,
          label: appLocalizations.runtimeConfig,
          onPressed: () {
            _handlePreview(context);
          },
        ),
      ] else
        PopupMenuItem(
          glyph: AppGlyphs.puzzle,
          label: appLocalizations.extend,
          onPressed: () {
            _handlePushGenProfilePage(context, profile.id);
          },
        ),
      if (isUrl)
        PopupMenuItem(
          glyph: AppGlyphs.sync,
          label: appLocalizations.sync,
          onPressed: () {
            updateProfile(ref);
          },
        ),
      if (!isCustom)
        PopupMenuItem(
          glyph: AppGlyphs.moreCircle,
          label: appLocalizations.more,
          subItems: [
            PopupMenuItem(
              glyph: AppGlyphs.eye,
              label: appLocalizations.runtimeConfig,
              onPressed: () {
                _handlePreview(context);
              },
            ),
            if (isUrl)
              PopupMenuItem(
                glyph: AppGlyphs.copy,
                label: appLocalizations.copyLink,
                onPressed: () {
                  _handleCopyLink(context);
                },
              ),
            if (isUrl)
              PopupMenuItem(
                glyph: AppGlyphs.qrCode,
                label: appLocalizations.qrcode,
                onPressed: () {
                  dialogs.showQrCode(
                    title: profile.realLabel,
                    data: profile.url,
                    message: appLocalizations.shareQrcodeTip,
                  );
                },
              ),
            PopupMenuItem(
              glyph: AppGlyphs.export,
              label: appLocalizations.exportFile,
              onPressed: () {
                _handleExportFile(context);
              },
            ),
          ],
        ),
      PopupMenuItem(
        danger: true,
        glyph: AppGlyphs.delete,
        label: appLocalizations.delete,
        onPressed: () {
          _handleDeleteProfile(context, ref);
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUpdating = ref.watch(isUpdatingProvider(profile.updatingKey));
    final ownership = ref.watch(horizonOwnershipProvider(profile));
    final subscriptionInfo = ownership == HorizonOwnership.bound
        ? null
        : _subscriptionInfo;
    final isSelected = profile.id == groupValue;
    return ContextMenuRegion(
      menuItems: isUpdating ? null : _menuItems(context, ref),
      child: Card(
        enterActionsOnRight: true,
        radius: AppCorner.xl,
        isSelected: isSelected,
        onPressed: () async {
          if (!isSelected &&
              (ownership == HorizonOwnership.bound ||
                  (ownership == HorizonOwnership.unverified &&
                      !ref.read(safeModeProvider)))) {
            dialogs.showBanner('请从服务网页重新授权此设备');
            return;
          }
          if (!isSelected && ownership == HorizonOwnership.current) {
            final error = await deviceSelectionError(ref, profile);
            if (!context.mounted ||
                ref.read(currentProfileIdProvider) != groupValue ||
                ref.read(horizonOwnershipProvider(profile)) != ownership) {
              return;
            }
            if (error != null) {
              dialogs.showBanner(error);
              return;
            }
          }
          onChanged(profile.id);
        },
        child: ListItem(
          key: Key(profile.id.toString()),
          minTileHeight: _profileItemHeight,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              if (profile.type == ProfileType.custom)
                _GroupsCountChip(profileId: profile.id)
              else
                _buildTrailing(context, isUpdating: isUpdating),
              if (isSelected)
                Semantics(label: '使用中', child: const SelectionBadge(size: 24)),
            ],
          ),
          title: ChipTitle(
            title: profile.realLabel,
            expire: subscriptionInfo?.expireDate,
            style: AppTextStyle.headline.of(context),
          ),
          subtitle: Text(
            switch (ownership) {
              HorizonOwnership.unverified => '请从网页连接以确认账号',
              HorizonOwnership.bound => '已停止同步 · 请从网页重新授权',
              _ => _subtitle(context),
            },
            style: AppTextStyle.footnote.of(context).toLighter,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

/// Square-cornered so a lone digit never reads as a second [SelectionBadge].
class _GroupsCountChip extends ConsumerWidget {
  const _GroupsCountChip({required this.profileId});

  final int profileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(profileGroupsCountProvider(profileId)).value;
    if (count == null) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.colorScheme;
    return Tooltip(
      message: context.appLocalizations.proxyGroupsCount(count, count.compact),
      child: TonalChip(
        label: count.compact,
        color: colorScheme.primary.opacity15,
        foregroundColor: colorScheme.primary,
      ),
    );
  }
}

class ReorderableProfilesSheet extends ConsumerStatefulWidget {
  final List<Profile> profiles;

  const ReorderableProfilesSheet({super.key, required this.profiles});

  @override
  ConsumerState<ReorderableProfilesSheet> createState() =>
      _ReorderableProfilesSheetState();
}

class _ReorderableProfilesSheetState
    extends ConsumerState<ReorderableProfilesSheet> {
  late List<Profile> profiles;

  @override
  void initState() {
    super.initState();
    profiles = List.from(widget.profiles);
  }

  Widget _buildItem(int index) {
    final position = ItemPosition.get(index, profiles.length);
    final profile = profiles[index];
    return ReorderDragStartListener(
      key: Key(profile.id.toString()),
      index: index,
      child: ItemPositionProvider(
        position: position,
        child: DecorationListItem(
          contentPadding: EdgeInsetsDirectional.only(
            start: context.listInsets.leading,
          ),
          trailing: SortHandle(index: index),
          title: Text(profile.realLabel),
        ),
      ),
    );
  }

  void _handleSave() {
    Navigator.of(context).pop();
    final latest = ref.read(profilesProvider);
    // Only move the rows the user could see, keeping hidden profiles in place.
    final visible = [
      for (final profile in profiles) ?latest.getProfile(profile.id),
    ];
    final ids = {for (final profile in visible) profile.id};
    var index = 0;
    ref.read(profilesProvider.notifier).reorder([
      for (final profile in latest)
        ids.contains(profile.id) ? visible[index++] : profile,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return Scaffold(
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        onPressed: _handleSave,
        tooltip: context.appLocalizations.save,
      ),
      body: PrismReorderableListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 32 + context.bottomInset,
        ),
        proxyDecorator: (child, index, animation) {
          return commonProxyDecorator(_buildItem(index), index, animation);
        },
        onReorderItem: (oldIndex, newIndex) {
          setState(() {
            profiles = profiles.copyAndReorder(oldIndex, newIndex);
          });
        },
        itemBuilder: (_, index) {
          return _buildItem(index);
        },
        itemCount: profiles.length,
      ),
      title: appLocalizations.profilesSort,
    );
  }
}
