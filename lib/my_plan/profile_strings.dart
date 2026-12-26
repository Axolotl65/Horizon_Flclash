import 'package:flutter/widgets.dart';

class MyPlanProfileStrings {
  final bool isZh;

  const MyPlanProfileStrings._({required this.isZh});

  String get switchToBasicButton => isZh ? '切回普通模式' : 'Switch to Basic';

  String get advancedWorkbenchTitle => isZh ? '本机规则方案' : 'Local Rule Profiles';

  String get offlineCacheTag => isZh ? '离线缓存' : 'Offline Cache';

  String get syncedTag => isZh ? '已同步' : 'Synced';

  String get unsavedTag => isZh ? '待同步' : 'Unsynced';

  String get defaultProfileTag => isZh ? '默认' : 'Default';

  String get createProfile => isZh ? '新建' : 'New';

  String get syncAndSave => isZh ? '同步到云端' : 'Sync to cloud';

  String get shareJson => isZh ? '复制 JSON' : 'Copy JSON';

  String get importJson => isZh ? '导入 JSON' : 'Import JSON';

  String get deleteProfile => isZh ? '删除' : 'Delete';

  String get addRule => isZh ? '添加规则' : 'Add Rule';

  String get emptyRulesTitle => isZh ? '暂无自定义规则' : 'No custom rules yet';

  String get emptyProfilesTitle => isZh ? '暂无规则方案' : 'No rule profiles yet';

  String get copiedJsonTip =>
      isZh ? '已复制方案 JSON' : 'Copied profile JSON to clipboard';

  String get cloudSyncSuccessTip =>
      isZh ? '方案已同步到云端' : 'Profile synced to cloud';

  String get profileCreatedTip =>
      isZh ? '已创建并启用方案' : 'Profile created and activated';

  String get profileImportedTip =>
      isZh ? '已导入并启用方案' : 'Profile imported and activated';

  String get confirmDeleteTitle => isZh ? '删除规则方案' : 'Delete Profile';

  String confirmDeleteMessage(String name) => isZh
      ? '删除方案「$name」？删除后无法恢复。'
      : 'Delete routing profile "$name"? This cannot be undone.';

  String get ruleTypeSectionTitle => isZh ? '匹配条件' : 'Match Condition';

  String get ruleValueSectionTitle => isZh ? '匹配值' : 'Match Value';

  String get ruleActionSectionTitle => isZh ? '去向' : 'Destination';

  String get ruleNodeSectionTitle => isZh ? '指定线路或分组' : 'Route or group';

  String get ruleMetaSectionTitle => isZh ? '备注与状态' : 'Comment & Status';

  String get pickRunningProcessButton =>
      isZh ? '从运行进程选择' : 'Pick Running Process';

  String get pickInstalledAppButton => isZh ? '从已安装应用选择' : 'Pick Installed App';

  String get pickInstalledAppTitle => isZh ? '选择已安装应用' : 'Select Installed App';

  String get commentHint =>
      isZh ? '选填，如办公 SSH 本地直连' : 'Optional note (e.g. Office SSH direct)';

  String get addRuleTitle => isZh ? '添加分流规则' : 'Add Routing Rule';

  String get editRuleTitle => isZh ? '编辑分流规则' : 'Edit Routing Rule';

  String get noSpecificNode => isZh ? '不指定' : 'None';

  String get noNodesAvailable => isZh ? '暂无可用节点' : 'No available nodes yet';

  String ruleTypeChipLabel(String type) => switch (type) {
    'DOMAIN' => isZh ? '精确域名' : 'DOMAIN',
    'DOMAIN-SUFFIX' => isZh ? '域名后缀' : 'SUFFIX',
    'DOMAIN-KEYWORD' => isZh ? '关键词' : 'KEYWORD',
    'IP-CIDR' => isZh ? 'IP 段' : 'IP-CIDR',
    'DST-PORT' => isZh ? '目标端口' : 'PORT',
    'PROCESS-NAME' => isZh ? '桌面进程' : 'PROCESS',
    'ANDROID-PACKAGE' => isZh ? 'Android 应用' : 'ANDROID APP',
    _ => type,
  };

  String ruleValueHint(String type) => switch (type) {
    'DOMAIN' => isZh ? '如 api.anthropic.com' : 'e.g. api.anthropic.com',
    'DOMAIN-SUFFIX' => isZh ? '如 openai.com 或 .openai.com' : 'e.g. openai.com',
    'DOMAIN-KEYWORD' => isZh ? '如 huggingface' : 'e.g. huggingface',
    'IP-CIDR' =>
      isZh
          ? '如 10.0.0.0/8 或 2001:db8::/32'
          : 'e.g. 10.0.0.0/8 or 2001:db8::/32',
    'DST-PORT' => isZh ? '如 22 或 8000-9000' : 'e.g. 22 or 8000-9000',
    'PROCESS-NAME' => isZh ? '如 ssh 或 chrome.exe' : 'e.g. ssh or chrome.exe',
    'ANDROID-PACKAGE' => isZh ? '如 com.termux' : 'e.g. com.termux',
    _ => '',
  };

  String actionLabel(String action, String Function(String) nodeNameOf) =>
      switch (action) {
        'DIRECT' => isZh ? '本地直连' : 'Direct',
        'PROXY' => isZh ? '默认线路' : 'Default',
        'REJECT' => isZh ? '拦截' : 'Block',
        'AI-Anthropic' => 'AI-Anthropic',
        'AI-OpenAI' => 'AI-OpenAI',
        'AI-Gemini' => 'AI-Gemini',
        'AI-Others' => 'AI-Others',
        _ when action.startsWith('node:') => nodeNameOf(action.substring(5)),
        _ => action,
      };
}

MyPlanProfileStrings myPlanProfileStrings(BuildContext context) {
  final languageCode = Localizations.maybeLocaleOf(context)?.languageCode ?? '';
  return MyPlanProfileStrings._(isZh: languageCode.toLowerCase() == 'zh');
}
