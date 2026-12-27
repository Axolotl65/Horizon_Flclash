
import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/my_plan/forms.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/plan_sections.dart';
import 'package:fl_clash/my_plan/port_state.dart';
import 'package:fl_clash/my_plan/ports.dart';
import 'package:fl_clash/my_plan/profile_models.dart';
import 'package:fl_clash/my_plan/profile_strings.dart';
import 'package:fl_clash/my_plan/routing_cloud_rules_section.dart';
import 'package:fl_clash/my_plan/routing_outbound_sheets.dart';
import 'package:fl_clash/my_plan/routing_sheets.dart';
import 'package:fl_clash/my_plan/routing_strings.dart';
import 'package:fl_clash/my_plan/routing_tree_models.dart';
import 'package:fl_clash/my_plan/routing_tree_view.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

MyPlanRoutingTree withFavorites(MyPlanRoutingTree tree) => MyPlanRoutingTree.fromJson({
  ...tree.toJson(),
  'preferences': {
    'revision': 1,
    'template_revision': 1,
    'policy_revision': 1,
    'candidates': {
      'Default': {'editable': true},
      'AI-Anthropic': {'editable': true},
    },
    'resolved': {'Default': {}, 'AI-Anthropic': {}},
    'favorites': [for (final route in tree.outboundProfiles) route.toJson()],
  },
});

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    final target = tester.element(finder);
    final scrollable = Scrollable.maybeOf(target);
    if (scrollable != null) {
      await Scrollable.ensureVisible(target, alignment: 0.5);
      await tester.pumpAndSettle();
      final size = tester.view.physicalSize / tester.view.devicePixelRatio;
      final center = tester.getCenter(finder);
      if (center.dy >= size.height || center.dy <= 0) {
        final toolBar = find.byType(SheetToolBar);
        final expandTarget = toolBar.evaluate().isNotEmpty
            ? toolBar.last
            : find.byElementPredicate((e) => identical(e, scrollable.context));
        await tester.fling(expandTarget, const Offset(0, -250), 2000);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
        await tester.pumpAndSettle();
      }
    } else {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
    }
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  test('MyPlanRoutingTree serializes all 15 scenes, ignores legacy Apple/Microsoft, and parses optional admin_baseline', () {
    expect(myPlanRoutingTreeSceneKeys, hasLength(15));
    expect(myPlanNormalHiddenSceneKeys, hasLength(11));
    expect(myPlanRoutingTreeSceneKeys, [
      'AdBlock',
      'CN-Direct',
      'AI-Anthropic',
      'AI-OpenAI',
      'AI-Gemini',
      'AI-Others',
      'YouTube',
      'Google',
      'GitHub',
      'Academic',
      'CDN',
      'Telegram',
      'Social',
      'Media',
      'Games',
    ]);

    final raw = <String, Object?>{
      'default_outbound_id': 'ob-main',
      'cf_policy': {
        'effective_mode': 'force_global',
        'global_mode': 'force_global',
        'node_modes': {'edge_jp': 'force_global'},
        'custom_cidrs': ['198.51.100.0/24', '2606:4700:4700::/48'],
      },
      'outbound_profiles': [
        {
          'id': 'ob-main',
          'name': 'JP 主线',
          'entry_kind': 'managed',
          'entry_id': 'edge_jp',
          'protocol': 'xhttp-h3',
          'xhttp_mode': 'cf_cdn',
          'exit_mode': 'direct',
        },
        {
          'id': 'ob-us-egress',
          'name': 'US -> PH 落地',
          'entry_kind': 'managed',
          'entry_id': 'edge_us',
          'protocol': 'xhttp-cf',
          'xhttp_mode': 'remote_host',
          'exit_mode': 'egress',
          'exit_kind': 'managed',
          'exit_id': 'egress_ph',
        },
      ],
      'scenes': {
        'Apple': {'action': 'direct'},
        'Microsoft': {'action': 'direct'},
        'AI-Gemini': {
          'action': 'custom',
          'outbound_id': 'ob-us-egress',
        },
        'Media': {
          'action': 'direct',
        },
      },
      'admin_baseline': {
        'default_protocol': 'mieru',
        'default_exit_mode': 'direct',
        'scenes': {
          'Apple': {'action': 'direct'},
          'GitHub': {'action': 'direct'},
        },
        'updated_at': '2026-12-02T09:00:00Z',
      },
      'anthropic_guard': {
        'status': 'safe',
        'auto_blocked': false,
        'effective_action': 'proxy',
      },
      'updated_at': '2026-12-02T09:05:00Z',
    };
    final tree = MyPlanRoutingTree.fromJson(raw);
    expect(tree.defaultOutboundId, 'ob-main');
    expect(tree.cfPolicy.isSelectable, isTrue);
    expect(tree.cfPolicy.isForcedGlobal, isTrue);
    expect(tree.cfPolicy.customCfCidrs, [
      '198.51.100.0/24',
      '2606:4700:4700::/48',
    ]);
    expect(tree.defaultOutbound?.protocol, 'xhttp-h3');
    expect(tree.defaultOutbound?.xhttpMode, 'cf_cdn');
    expect(tree.outboundById('ob-us-egress')?.xhttpMode, 'remote_host');
    expect(tree.sceneOf('AdBlock').action, 'reject');
    expect(tree.sceneOf('CN-Direct').action, 'direct');
    expect(tree.scenes.containsKey('Apple'), isFalse);
    expect(tree.scenes.containsKey('Microsoft'), isFalse);
    expect(tree.sceneOf('AI-Gemini').action, 'custom');
    expect(tree.sceneOf('AI-Gemini').outboundId, 'ob-us-egress');
    expect(tree.sceneOf('Media').action, 'direct');
    expect(tree.sceneOf('GitHub').action, 'inherit');
    expect(tree.adminBaseline?.defaultProtocol, 'mieru');
    expect(tree.adminBaseline?.scenes.containsKey('Apple'), isFalse);
    expect(tree.adminBaseline?.sceneOf('GitHub').action, 'direct');
    expect(tree.updatedAt, '2026-12-02T09:05:00Z');

    final fullRoundTripped = MyPlanRoutingTree.fromJson(tree.toJson());
    expect(fullRoundTripped, tree);
    expect(fullRoundTripped.hashCode, tree.hashCode);

    // Backward compatibility: absent xhttp_mode and custom_cidrs stay empty and omitted in JSON.
    final legacyOb = MyPlanOutboundProfile.fromJson({
      'id': 'ob-legacy',
      'name': 'Legacy',
      'entry_kind': 'managed',
      'entry_id': 'edge_jp',
      'protocol': 'xhttp',
      'exit_mode': 'direct',
    });
    expect(legacyOb.xhttpMode, '');
    expect(legacyOb.toJson().containsKey('xhttp_mode'), isFalse);

    final defaultOb = MyPlanOutboundProfile.fromJson({
      'id': 'ob-default',
      'name': 'Default',
      'entry_kind': 'managed',
      'entry_id': 'edge_jp',
      'protocol': 'xhttp',
      'xhttp_mode': 'default',
      'exit_mode': 'direct',
    });
    expect(defaultOb.xhttpMode, 'default');
    expect(MyPlanOutboundProfile.fromJson(defaultOb.toJson()), defaultOb);

    final h3Ob = MyPlanOutboundProfile.fromJson({
      'id': 'ob-h3',
      'name': 'JP H3',
      'entry_kind': 'managed',
      'entry_id': 'edge_jp',
      'protocol': 'xhttp',
      'xhttp_mode': 'h3',
      'exit_mode': 'direct',
    });
    expect(kMyPlanOutboundXhttpModes, [
      'default',
      'local',
      'h3',
      'cf_cdn',
      'remote_host',
    ]);
    expect(h3Ob.protocol, 'xhttp');
    expect(h3Ob.xhttpMode, 'h3');
    expect(MyPlanOutboundProfile.fromJson(h3Ob.toJson()), h3Ob);
    expect(
      normalizeMyPlanOutboundDraftTransport(
        protocol: 'xhttp-h3',
        xhttpMode: '',
      ),
      (protocol: 'xhttp', xhttpMode: 'h3'),
    );
    expect(
      normalizeMyPlanOutboundDraftTransport(
        protocol: 'xhttp-cf',
        xhttpMode: 'local',
      ),
      (protocol: 'xhttp', xhttpMode: 'cf_cdn'),
    );
    expect(
      normalizeMyPlanOutboundDraftTransport(
        protocol: 'mieru',
        xhttpMode: 'h3',
      ),
      (protocol: 'mieru', xhttpMode: ''),
    );

    const legacyPolicy = MyPlanCfPolicy(
      effectiveMode: 'opt_in',
      globalMode: 'opt_in',
    );
    expect(legacyPolicy.customCfCidrs, isEmpty);
    expect(legacyPolicy.toJson().containsKey('custom_cidrs'), isFalse);
  });

  test('MyPlanSmartRouting round-trips extended fields with normalized defaults', () {
    const defaults = MyPlanSmartRouting();
    expect(defaults.proxyEntries, isEmpty);
    expect(defaults.stunPolicy, 'cn_direct_else_proxy');
    expect(defaults.cnGeoipMode, 'standard');
    expect(defaults.clientIpv6Enabled, isFalse);
    expect(defaults.privacyCheckIntervalHours, 24);

    final parsedInvalid = MyPlanSmartRouting.fromJson({
      'bypass_managed_node_ips': false,
      'ssh_port22_direct': false,
      'direct_entries': ['git.example.com', '  ', 'git.example.com'],
      'proxy_entries': ['api.example.com'],
      'stun_policy': 'unknown_stun',
      'cn_geoip_mode': 'unknown_geoip',
      'client_ipv6_enabled': true,
      'privacy_check_interval_hours': 999,
      'ai_routes': {'anthropic': 'direct'},
    });
    expect(parsedInvalid.bypassManagedNodeIps, isFalse);
    expect(parsedInvalid.sshPort22Direct, isFalse);
    expect(parsedInvalid.directEntries, ['git.example.com']);
    expect(parsedInvalid.proxyEntries, ['api.example.com']);
    expect(parsedInvalid.stunPolicy, 'cn_direct_else_proxy');
    expect(parsedInvalid.cnGeoipMode, 'standard');
    expect(parsedInvalid.clientIpv6Enabled, isTrue);
    expect(parsedInvalid.privacyCheckIntervalHours, 24);

    final roundTripped = MyPlanSmartRouting.fromJson({
      ...parsedInvalid
          .copyWith(
            stunPolicy: 'cn_direct_else_reject',
            cnGeoipMode: 'strict_geosite_only',
            privacyCheckIntervalHours: 168,
          )
          .toPutJson(),
    });
    expect(roundTripped.stunPolicy, 'cn_direct_else_reject');
    expect(roundTripped.cnGeoipMode, 'strict_geosite_only');
    expect(roundTripped.privacyCheckIntervalHours, 168);
  });

  testWidgets('picks only open plans and restores missing preferences', (
    tester,
  ) async {
    const plans = [
      MyPlanNodePlanOption(
        id: 'a',
        label: 'Standard',
        enabledForUsers: true,
        selected: true,
      ),
      MyPlanNodePlanOption(
        id: 'b',
        label: 'Backup',
        enabledForUsers: true,
        selected: false,
      ),
      MyPlanNodePlanOption(
        id: 'c',
        label: 'Private',
        enabledForUsers: false,
        selected: false,
      ),
    ];
    String? picked;
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        wrapInProviderScope: true,
        child: Scaffold(
          title: 'Connection plans',
          body: ListView(
            padding: const EdgeInsets.only(top: 90),
            children: [
              for (final node in [
                const MyPlanNodePlans(
                  nodeId: '1',
                  nodeName: 'Tokyo',
                  defaultPlanId: 'a',
                  plans: plans,
                ),
                const MyPlanNodePlans(
                  nodeId: '2',
                  nodeName: 'Osaka',
                  fixedPlanId: 'b',
                  plans: plans,
                ),
                MyPlanNodePlans(
                  nodeId: '3',
                  nodeName: 'Singapore',
                  plans: [plans.first],
                ),
                const MyPlanNodePlans(
                  nodeId: '4',
                  nodeName: 'Kyoto',
                  followsDefault: false,
                  hasMissingPlans: true,
                  plans: plans,
                ),
                MyPlanNodePlans(
                  nodeId: '5',
                  nodeName: 'Kobe',
                  defaultPlanId: 'a',
                  followsDefault: false,
                  plans: [
                    plans.first,
                    const MyPlanNodePlanOption(
                      id: 'b',
                      label: 'Disabled',
                      enabledForUsers: false,
                      selected: true,
                    ),
                  ],
                ),
              ])
                MyPlanConnectionPlanRow(
                  node: node,
                  onChanged: (value) => picked = value,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Fixed Backup'), findsOneWidget);
    expect(find.text('Standard'), findsNWidgets(2));
    expect(find.text('Disabled'), findsNothing);
    await tapVisible(tester, find.text('Reset'));
    expect(picked, '');
    await tapVisible(tester, find.text('Tokyo'));
    expect(find.text('Private'), findsNothing);
    await tapVisible(tester, find.text('Backup'));
    expect(picked, 'b');
    expect(find.text('Choose again'), findsOneWidget);
    await tapVisible(tester, find.text('Kyoto'));
    expect(find.text('Backup'), findsOneWidget);
    await tapVisible(tester, find.text('Default'));
    expect(picked, '');
  });

  testWidgets('restores defaults when all plans are disabled', (tester) async {
    const plans = [
      MyPlanNodePlanOption(
        id: 'a',
        label: 'Disabled',
        enabledForUsers: false,
        selected: false,
      ),
    ];
    String? picked;
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        wrapInProviderScope: true,
        child: Scaffold(
          title: 'Connection plans',
          body: ListView(
            padding: const EdgeInsets.only(top: 90),
            children: [
              for (final id in ['legacy', 'missing', 'default', 'fixed'])
                MyPlanConnectionPlanRow(
                  node: MyPlanNodePlans(
                    nodeId: id,
                    nodeName: id,
                    followsDefault: id == 'default' || id == 'fixed',
                    fixedPlanId: id == 'fixed' ? 'a' : null,
                    hasMissingPlans: id == 'missing',
                    plans: plans,
                  ),
                  onChanged: (value) => picked = '$id:$value',
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No available plans'), findsNWidgets(4));
    expect(find.text('Reset'), findsNWidgets(2));
    await tapVisible(tester, find.text('Reset').first);
    expect(picked, 'legacy:');
    await tapVisible(tester, find.text('Reset').last);
    expect(picked, 'missing:');
  });

  testWidgets('client chain keeps a legacy SS plan on an authorized edge', (tester) async {
    const entry = MyPlanNodePlanOption(
      id: 'xhttp', label: 'XHTTP', userProtocol: 'xhttp',
      enabledForUsers: true, selected: true,
    );
    const legacy = MyPlanNodePlanOption(
      id: 'ss-plan', label: 'Legacy SS', enabledForUsers: true, selected: false,
    );
    const other = MyPlanNodePlanOption(
      id: 'ss2', label: 'Other SS', userProtocol: 'shadowsocks',
      enabledForUsers: true, selected: true,
    );
    await tester.pumpWidget(TestApp(
      wrapInProviderScope: true,
      locale: const Locale('zh'),
      child: MyPlanClientChainFormSheet(
        session: MyPlanSession(
          server: Uri.parse('https://example.com'), username: 'example',
          userAccessToken: '', plan: null,
        ),
        initialChain: const MyPlanClientChain(
          enabled: true, entryNodeId: 'a', entryPlanId: 'xhttp',
          exitNodeId: 'b', exitPlanId: 'ss-plan',
        ),
        nodePlans: const [
          MyPlanNodePlans(nodeId: 'a', nodeName: 'Entry A', role: 'edge',
            canActAsEgress: true, plans: [entry], exitPlanOptions: [legacy]),
          MyPlanNodePlans(nodeId: 'c', nodeName: 'Entry C', role: 'edge',
            plans: [legacy]),
          MyPlanNodePlans(nodeId: 'b', nodeName: 'Exit B', role: 'edge',
            canActAsEgress: true, plans: [], exitPlanOptions: [other, legacy]),
          MyPlanNodePlans(nodeId: 'ph', nodeName: 'PH', role: 'egress',
            canActAsEgress: true, plans: [], exitPlanOptions: [other]),
        ],
        isAdvancedMode: true,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Legacy SS'), findsOneWidget);
    await tapVisible(tester, find.text('Exit B'));
    expect(find.text('PH'), findsOneWidget);
    expect(find.text('Entry C'), findsNothing);
    expect(find.text('Entry A'), findsOneWidget);
  });

  testWidgets(
    'MyPlanOutboundProfileSheet supports dual-role entries, cfPolicy off, external no-WARP, and HTTP exit rules',
    (tester) async {
      const nodes = [
        MyPlanNodeSummary(
          nodeId: 'edge_us',
          name: 'US Edge',
          role: 'edge',
          healthSummary: 'good',
          canActAsEgress: true,
          hasSocks5Egress: true,
        ),
        MyPlanNodeSummary(
          nodeId: 'egress_ph',
          name: 'PH Egress',
          role: 'egress',
          healthSummary: 'good',
        ),
      ];
      const externalNodes = [
        MyPlanExternalNode(
          id: 'ext_http',
          name: 'Corporate HTTP',
          protocol: 'http',
          server: 'http.example.com',
          port: 8080,
          canActAsEgress: true,
        ),
        MyPlanExternalNode(
          id: 'ext_hy2',
          name: 'Tokyo Hy2',
          protocol: 'hysteria2',
          server: 'hy2.example.com',
          port: 443,
          canActAsEgress: true,
        ),
        MyPlanExternalNode(
          id: 'ext_trojan',
          name: 'SG Trojan',
          protocol: 'trojan',
          server: 'trojan.example.com',
          port: 443,
          canActAsEgress: true,
        ),
      ];
      const tree = MyPlanRoutingTree(
        cfPolicy: MyPlanCfPolicy(effectiveMode: 'off', globalMode: 'off'),
        externalNodes: externalNodes,
      );

      await tester.pumpWidget(
        const TestApp(
          wrapInProviderScope: true,
          locale: Locale('zh'),
          child: MyPlanOutboundProfileSheet(
            tree: tree,
            nodes: nodes,
            externalNodes: externalNodes,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Managed egress-only node must never appear as entry.
      expect(find.byKey(const Key('outbound_sheet_managed_entry_egress_ph')), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_managed_entry_edge_us')), findsOneWidget);
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_exit_mode')));
      await tapVisible(tester, find.text('其他出口节点').last);
      expect(find.byKey(const Key('outbound_sheet_exit_managed_edge_us')), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_exit_managed_egress_ph')), findsOneWidget);

      expect(find.byKey(const Key('outbound_sheet_protocol')), findsNothing);

      // Switch to external entry -> protocol hidden & WARP disabled.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_entry_kind')));
      await tapVisible(tester, find.text('外部节点').last);
      expect(find.byKey(const Key('outbound_sheet_protocol')), findsNothing);

      // Non-HTTP external entries need no extra hint.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_external_entry_ext_trojan')));
      expect(find.text('可使用入口节点出口或选择其他出口节点'), findsNothing);
      expect(find.textContaining('WARP'), findsNothing);

      // HTTP external entry shows exit restriction hint and blocks managed & UDP/QUIC exits.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_external_entry_ext_http')));
      expect(find.textContaining('HTTP 入口不支持托管出口或 UDP/QUIC'), findsOneWidget);
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_exit_mode')));
      expect(find.text('CF WARP'), findsNothing);
      await tapVisible(tester, find.text('其他出口节点').last);

      expect(find.byKey(const Key('outbound_sheet_exit_managed_egress_ph')), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_exit_external_ext_hy2')), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_exit_external_ext_trojan')), findsOneWidget);
    },
  );

  testWidgets(
    'MyPlanOutboundProfileSheet preserves legacy preferences without protocol controls when editing',
    (tester) async {
      const nodes = [
        MyPlanNodeSummary(
          nodeId: 'edge_jp',
          name: 'JP Edge',
          role: 'edge',
          healthSummary: 'good',
        ),
      ];
      const tree = MyPlanRoutingTree(
        cfPolicy: MyPlanCfPolicy(effectiveMode: 'opt_in', globalMode: 'opt_in'),
      );
      MyPlanOutboundProfileEditResult? savedResult;
      MyPlanOutboundProfile? editingProfile;

      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                savedResult = await Navigator.of(context)
                    .push<MyPlanOutboundProfileEditResult>(
                      HostPageRoute(
                        builder: (_) => MyPlanOutboundProfileSheet(
                          tree: tree,
                          nodes: nodes,
                          initialProfile: editingProfile,
                        ),
                      ),
                    );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('outbound_sheet_protocol')), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_xhttp_mode')), findsNothing);
      Navigator.of(
        tester.element(find.byType(MyPlanOutboundProfileSheet)),
      ).pop();
      await tester.pumpAndSettle();

      // Legacy xhttp-h3 maps transparently to xhttp + h3 (HTTP/3) on edit.
      savedResult = null;
      editingProfile = const MyPlanOutboundProfile(
        id: 'ob-legacy-h3',
        name: 'Legacy H3',
        entryKind: 'managed',
        entryId: 'edge_jp',
        protocol: 'xhttp-h3',
        exitMode: 'direct',
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('XHTTP'), findsNothing);
      expect(find.text('HTTP/3'), findsNothing);
      await tapVisible(tester, find.byTooltip(currentAppLocalizations.save));
      expect(savedResult?.profile.protocol, 'xhttp');
      expect(savedResult?.profile.xhttpMode, 'h3');

      // Legacy contradictory xhttp-cf + local maps transparently to xhttp + cf_cdn on edit.
      savedResult = null;
      editingProfile = const MyPlanOutboundProfile(
        id: 'ob-legacy-cf',
        name: 'Legacy CF',
        entryKind: 'managed',
        entryId: 'edge_jp',
        protocol: 'xhttp-cf',
        xhttpMode: 'local',
        exitMode: 'direct',
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('XHTTP'), findsNothing);
      expect(find.text('CF 代理'), findsNothing);
      await tapVisible(tester, find.byTooltip(currentAppLocalizations.save));
      expect(savedResult?.profile.protocol, 'xhttp');
      expect(savedResult?.profile.xhttpMode, 'cf_cdn');

      // A saved preference does not establish the active transport.
      late MyPlanRoutingStrings zhStrings;
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Builder(
            builder: (context) {
              zhStrings = myPlanRoutingStrings(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final summary = describeMyPlanOutboundChainSummary(
        const MyPlanOutboundProfile(
          id: 'ob-h3-summary',
          name: 'H3 Line',
          entryKind: 'managed',
          entryId: 'edge_jp',
          protocol: 'xhttp',
          xhttpMode: 'h3',
          exitMode: 'direct',
        ),
        nodes: nodes,
        externalNodes: const [],
        strings: zhStrings,
      );
      expect(summary, isNot(contains('XHTTP')));
    },
  );

  testWidgets('MyPlanExclusivePortsSection renders 规则端口 + 强制全局 + 强制直连 without rule/exceptions, updates mixedPort, and ignores unused legacy rulePort', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: Consumer(
              builder: (context, ref, _) {
                final ports = ref.watch(myPlanPortSettingsProvider);
                return ListView(
                  children: [
                    MyPlanExclusivePortsSection(
                      ports: ports,
                      isAdvancedMode: false,
                      onToggle: (_, _) {},
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('exclusive_port_row_mixed')), findsOneWidget);
    expect(find.byKey(const Key('exclusive_port_row_global')), findsOneWidget);
    expect(find.byKey(const Key('exclusive_port_row_direct')), findsOneWidget);
    expect(find.byKey(const Key('exclusive_port_row_rule')), findsNothing);
    expect(
      find.byKey(const Key('exclusive_ports_exceptions_toggle')),
      findsNothing,
    );
    expect(find.text('规则端口'), findsOneWidget);
    expect(find.text('127.0.0.1:7890'), findsOneWidget);
    expect(
      find.text('强制端口跳过分流规则。全局走默认线路，直连走本地网络。'),
      findsOneWidget,
    );

    // Reject conflicts against globalPort/other active core ports and out-of-range ports on 规则端口.
    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(socksPort: 7895));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('exclusive_port_row_mixed')));
    await tester.pumpAndSettle();
    final mixedField = find.descendant(
      of: find.byType(InputDialog),
      matching: find.byType(EditableText),
    );
    await tester.enterText(mixedField.first, '17891');
    await tester.pumpAndSettle();
    expect(find.text(currentAppLocalizations.portConflictTip), findsOneWidget);

    await tester.enterText(mixedField.first, '7895');
    await tester.pumpAndSettle();
    expect(find.text(currentAppLocalizations.portConflictTip), findsOneWidget);

    await tester.enterText(mixedField.first, '0');
    await tester.pumpAndSettle();
    expect(find.text('规则端口 必须在 1 到 65535 之间'), findsOneWidget);

    // Valid mixedPort updates patchClashConfigProvider.mixedPort directly.
    await tester.enterText(mixedField.first, '8890');
    final dialogCtx = tester.element(find.byType(InputDialog));
    await tester.tap(find.text(UiLocalizations.of(dialogCtx).submit));
    await tester.pumpAndSettle();
    expect(container.read(patchClashConfigProvider).mixedPort, 8890);
    expect(find.text('127.0.0.1:8890'), findsOneWidget);

    // Editing globalPort to legacy unused rulePort (17892) succeeds without false conflict.
    await tester.tap(find.byKey(const Key('exclusive_port_row_global')));
    await tester.pumpAndSettle();
    final globalField = find.descendant(
      of: find.byType(InputDialog),
      matching: find.byType(EditableText),
    );
    await tester.enterText(globalField.first, '17892');
    final globalDialogCtx = tester.element(find.byType(InputDialog));
    await tester.tap(find.text(UiLocalizations.of(globalDialogCtx).submit));
    await tester.pumpAndSettle();
    expect(container.read(myPlanPortSettingsProvider).globalPort, 17892);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MyPlanAndroidGlobalOverrideSheet configures mode, exceptions, and sync toggle', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          locale: Locale('zh'),
          child: MyPlanAndroidGlobalOverrideSheet(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const Key('android_override_mode_global_with_exceptions')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('android_global_direct_exceptions_field')),
      'bank.example.com\n192.168.0.0/16',
    );
    await tester.tap(find.byTooltip(currentAppLocalizations.save));
    await tester.pumpAndSettle();

    final local = container.read(myPlanPortSettingsProvider).localRouting;
    expect(local.androidGlobalOverride, 'global_with_exceptions');
    expect(local.androidGlobalDirectExceptions, [
      'bank.example.com',
      '192.168.0.0/16',
    ]);
  });

  testWidgets(
    'Highlights AI-Anthropic auto-block with error styling & reason in the scene editor, and supports outbound backup ordering & cloud rule CRUD',
    (tester) async {
      final saved = <MyPlanRoutingTree>[];
      var currentTree = const MyPlanRoutingTree(
        defaultOutboundId: 'ob-jp-ph',
        outboundProfiles: [
          MyPlanOutboundProfile(
            id: 'ob-jp-ph',
            name: 'JP -> PH 落地',
            entryKind: 'managed',
            entryId: 'edge_jp',
            protocol: 'xhttp',
            exitMode: 'egress',
            exitKind: 'managed',
            exitId: 'egress_ph',
            egressFallbackEnabled: true,
          ),
        ],
        scenes: {
          'AI-Anthropic': MyPlanSceneRoute(
            action: 'custom',
            outboundId: 'ob-jp-ph',
          ),
        },
        customRuleGroups: [
          MyPlanCustomRuleGroup(
            id: 'hosted-claude-srs',
            name: 'Hosted Claude',
            parentGroup: 'ai',
            format: 'srs',
            behavior: 'domain',
            url: 'https://plane.example.com/hosted-artifacts/rules/anthropic.srs',
            action: 'inherit',
          ),
        ],
        anthropicGuard: MyPlanAnthropicGuard(
          status: 'blocked_unsafe',
          autoBlocked: true,
          reason: '所选出站开启了故障转移，已自动阻止 Claude 出海',
          effectiveAction: 'reject',
        ),
        nodeOptions: [
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_jp',
            name: 'JP Edge',
            role: 'edge',
            canActAsEgress: false,
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_us',
            name: 'US Edge',
            role: 'edge',
            canActAsEgress: true,
            hasSocks5Egress: true,
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_sg',
            name: 'SG Edge',
            role: 'edge',
            canActAsEgress: true,
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'egress_ph',
            name: 'PH Egress',
            role: 'egress',
            canActAsEgress: true,
          ),
        ],
      );

      tester.view.physicalSize = const Size(1080, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: StatefulBuilder(
              builder: (context, setState) => ListView(
                children: [
                  MyPlanRoutingTreeSection(
                    tree: withFavorites(currentTree),
                    nodes: const [],
                    isAdvancedMode: true,
                    onSaveTree: (next) async {
                      saved.add(next);
                      setState(() => currentTree = next);
                      return true;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tapVisible(tester, find.byKey(const Key('group_ai_overseas')));
      await tapVisible(tester, find.byKey(const Key('scene_AI-Anthropic')));
      expect(find.byType(MyPlanAnthropicBlockedCallout), findsOneWidget);
      await tapVisible(tester, find.byKey(const Key('routing_manage_routes_button')));
      await tapVisible(tester, find.byKey(const Key('narrow_outbound_ob-jp-ph')));
      expect(find.byType(MyPlanOutboundProfileSheet), findsOneWidget);
      final obScrollable = find.descendant(
        of: find.byType(FormPage),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('outbound_sheet_backup_add_managed_edge_sg')),
        150,
        scrollable: obScrollable,
      );
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_backup_add_managed_edge_sg')),
      );
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_backup_add_managed_edge_us')),
      );
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_backup_up_managed_edge_us')),
      );
      await tapVisible(tester, find.byTooltip(currentAppLocalizations.save));

      expect(saved.last.outboundProfiles.single.fallbackExits, const [
        MyPlanFallbackExitRef(kind: 'managed', id: 'edge_us'),
        MyPlanFallbackExitRef(kind: 'managed', id: 'edge_sg'),
      ]);

      // Cloud custom rule sets section allows creating & saving a new cloud rule group.
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: ListView(
              children: [
                MyPlanCloudRuleSetsSection(
                  tree: withFavorites(currentTree),
                  nodes: const [],
                  onSaveTree: (next) async {
                    saved.add(next);
                    return true;
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tapVisible(tester, find.byKey(const Key('cloud_rule_add_button')));
      expect(find.byType(MyPlanCloudRuleGroupSheet), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('cloud_rule_sheet_name_input')),
        'Dev Domains',
      );
      await tester.enterText(
        find.byKey(const Key('cloud_rule_sheet_url_input')),
        'https://rules.example.com/dev.mrs',
      );
      await tapVisible(tester, find.byKey(const Key('cloud_rule_sheet_action_custom')));
      await tapVisible(tester, find.byTooltip(currentAppLocalizations.save));

      expect(saved.last.customRuleGroups, hasLength(2));
      expect(saved.last.customRuleGroups.last.name, 'Dev Domains');
      expect(saved.last.customRuleGroups.last.format, 'mrs');
      expect(saved.last.customRuleGroups.last.outboundId, 'ob-jp-ph');
    },
  );

  testWidgets(
    'MyPlanExternalNodesSheet and MyPlanExternalNodeFormSheet support 9 protocols, masked creds, and 409 error feedback',
    (tester) async {
      var nodes = <MyPlanExternalNode>[
        const MyPlanExternalNode(
          id: 'ext_1',
          name: 'Tokyo Hy2',
          protocol: 'hysteria2',
          server: 'hy2.example.com',
          port: 443,
          canActAsEgress: true,
          hasCredentials: true,
          credentialHint: '***1234',
        ),
      ];

      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: MyPlanExternalNodesSheet(
            initialNodes: nodes,
            onCreate: (input) async {
              final created = MyPlanExternalNode(
                id: 'ext_created',
                name: input.name,
                protocol: input.protocol,
                server: input.server,
                port: input.port,
                canActAsEgress: input.canActAsEgress,
                params: input.params,
                hasCredentials: true,
              );
              nodes = [...nodes, created];
              return created;
            },
            onUpdate: (id, input) async => MyPlanExternalNode(
              id: id,
              name: input.name,
              protocol: input.protocol,
              server: input.server,
              port: input.port,
              canActAsEgress: input.canActAsEgress,
              params: input.params,
              hasCredentials: true,
            ),
            onDelete: (id) async {
              if (id == 'ext_1') {
                throw StateError('external_node_in_use');
              }
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Existing external node delete failure displays ErrorBanner cleanly.
      await tapVisible(tester, find.byKey(const Key('external_node_delete_ext_1')));
      expect(find.byType(ErrorBanner), findsWidgets);

      // Edit existing external node: shows masked credential hint and keeps replaceCredentials off initially.
      await tapVisible(tester, find.byKey(const Key('external_node_item_ext_1')));
      await tester.scrollUntilVisible(
        find.text('已存凭据：***1234'),
        150,
        scrollable: find.descendant(
          of: find.byType(FormPage),
          matching: find.byType(Scrollable),
        ).first,
      );
      expect(find.text('已存凭据：***1234'), findsOneWidget);
      expect(find.byKey(const Key('external_node_password_input')), findsNothing);
      await tapVisible(tester, find.byKey(const Key('external_node_replace_creds_toggle')));
      final extEditScrollable = find.descendant(
        of: find.byType(FormPage),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('external_node_password_input')),
        150,
        scrollable: extEditScrollable,
      );
      expect(find.byKey(const Key('external_node_password_input')), findsOneWidget);
      Navigator.of(
        tester.element(find.byType(MyPlanExternalNodeFormSheet)),
      ).pop();
      await tester.pumpAndSettle();

      // Create new WireGuard external node verifying protocol-specific fields.
      await tapVisible(tester, find.byKey(const Key('external_nodes_add_button')));
      await tester.enterText(
        find.byKey(const Key('external_node_name_input')),
        'Office WG',
      );
      await tapVisible(tester, find.byKey(const Key('external_node_protocol_option')));
      await tapVisible(tester, find.text('WireGuard').last);
      expect(find.text('51820'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('external_node_server_input')),
        'wg.example.com',
      );
      final wgScrollable = find.descendant(
        of: find.byType(FormPage),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('external_node_wg_privkey_input')),
        150,
        scrollable: wgScrollable,
      );
      await tester.enterText(
        find.byKey(const Key('external_node_wg_privkey_input')),
        'privkey-abc',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('external_node_wg_addr_input')),
        150,
        scrollable: wgScrollable,
      );
      await tester.enterText(
        find.byKey(const Key('external_node_wg_addr_input')),
        '10.0.0.2/32',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('external_node_wg_pubkey_input')),
        150,
        scrollable: wgScrollable,
      );
      await tester.enterText(
        find.byKey(const Key('external_node_wg_pubkey_input')),
        'pubkey-xyz',
      );
      await tester.tap(find.byTooltip(currentAppLocalizations.save));
      await tester.pumpAndSettle();

      expect(find.text('Office WG'), findsOneWidget);
      expect(find.textContaining('wg.example.com:51820'), findsOneWidget);
    },
  );

  testWidgets('ListItem.options labels stay within 16 display-unit budget to prevent ellipsis clipping', (
    tester,
  ) async {
    int displayUnits(String text) {
      var units = 0;
      for (final rune in text.runes) {
        units += rune > 0x7F ? 2 : 1;
      }
      return units;
    }

    for (final locale in [const Locale('zh'), const Locale('en')]) {
      late MyPlanRoutingStrings routingStrings;
      late MyPlanProfileStrings profileStrings;
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: locale,
          child: Builder(
            builder: (context) {
              routingStrings = myPlanRoutingStrings(context);
              profileStrings = myPlanProfileStrings(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final isZh = locale.languageCode == 'zh';

      final optionLabels = <String>[
        for (final policy in myPlanStunPolicies)
          routingStrings.stunPolicyLabel(policy),
        for (final mode in myPlanCnGeoipModes)
          routingStrings.cnGeoipModeLabel(mode),
        for (final hours in myPlanPrivacyCheckIntervals)
          routingStrings.privacyCheckIntervalLabel(hours),
        for (final mode in myPlanAndroidGlobalOverrides)
          routingStrings.androidGlobalModeLabel(mode),
        for (final mode in myPlanLocalAiModes)
          routingStrings.localAiModeLabel(mode),
        for (final route in ['follow_proxy', 'direct', 'reject'])
          routingStrings.globalAiRouteLabel(route, (id) => id),
        for (final type in myPlanProfileRuleTypes)
          profileStrings.ruleTypeChipLabel(type),
        profileStrings.noSpecificNode,
        for (final action in myPlanProfileRuleBuiltInActions)
          profileStrings.actionLabel(action, (id) => id),
        for (final kind in myPlanOutboundEntryKinds)
          formatMyPlanEntryKindLabel(kind, isZh: isZh),
        for (final proto in myPlanRoutingTreeProtocols)
          formatMyPlanProtocolLabel(proto),
        for (final mode in kMyPlanOutboundXhttpModes)
          formatMyPlanXhttpModeLabel(mode, isZh: isZh),
        for (final mode in myPlanRoutingTreeExitModes)
          formatMyPlanExitModeLabel(mode),
        for (final proto in myPlanExternalProtocols)
          formatMyPlanExternalProtocolLabel(proto),
        for (final net in myPlanExternalVlessNetworks)
          formatMyPlanExternalNetworkOptionLabel(net, isZh: isZh),
        for (final c in myPlanExternalVmessCiphers)
          formatMyPlanVmessCipherOptionLabel(c),
        for (final c in myPlanExternalSsCiphers)
          formatMyPlanSsCipherOptionLabel(c),
        for (final o in myPlanExternalHy2ObfsModes)
          formatMyPlanHy2ObfsOptionLabel(o, isZh: isZh),
        for (final cc in myPlanExternalTuicCongestionControllers)
          formatMyPlanTuicCcOptionLabel(cc, isZh: isZh),
        for (final mode in myPlanExternalTuicUdpRelayModes)
          formatMyPlanTuicUdpModeOptionLabel(mode, isZh: isZh),
        for (final fmt in myPlanCustomRuleFormats)
          formatMyPlanCustomRuleFormatLabel(fmt),
        for (final b in myPlanCustomRuleBehaviors)
          formatMyPlanCustomRuleBehaviorLabel(b, isZh: isZh),
        for (final pg in myPlanCustomRuleParentGroups)
          formatMyPlanParentGroupOptionLabel(pg, isZh: isZh),
      ];

      for (final label in optionLabels) {
        expect(
          displayUnits(label),
          lessThanOrEqualTo(16),
          reason:
              'Option label "$label" (${locale.languageCode}) exceeds 16 display units (_optionsValueMaxWidth=160px)',
        );
      }
    }
  });

  testWidgets(
    'displays node ping and traffic percentage without overflow on favorites, and MyPlanNodesSheet',
    (tester) async {
      const telemetryNodes = [
        MyPlanNodeSummary(
          nodeId: 'edge_jp',
          name: 'JP Edge',
          role: 'edge',
          countryEmoji: '🇯🇵',
          healthSummary: 'good',
          statusText: '在线',
          recentPingMs: 42.3,
          trafficPercent: 24.0,
          billingMultiplierMillis: 1500,
        ),
        MyPlanNodeSummary(
          nodeId: 'egress_ph',
          name: 'PH Egress',
          role: 'egress',
          countryEmoji: '🇵🇭',
          healthSummary: 'good',
          statusText: '在线',
          recentPingMs: 85.0,
          bandwidthUsedBytes: 500,
          bandwidthQuotaBytes: 1000,
        ),
      ];
      const tree = MyPlanRoutingTree(
        defaultOutboundId: 'ob-jp',
        outboundProfiles: [
          MyPlanOutboundProfile(
            id: 'ob-jp',
            name: 'JP 主线',
            entryId: 'edge_jp',
          ),
        ],
        nodeOptions: [
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_jp',
            name: 'JP Edge',
            role: 'edge',
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'egress_ph',
            name: 'PH Egress',
            role: 'egress',
          ),
        ],
      );

      // Wide desktop route editor
      tester.view.physicalSize = const Size(1080, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                MyPlanRoutingTreeSection(
                  tree: withFavorites(tree),
                  nodes: telemetryNodes,
                  isAdvancedMode: true,
                  onSaveTree: (_) async => true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Narrow mobile tree view
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const Key('routing_manage_routes_button')));
      expect(find.text('延迟 42 ms / 流量 24%'), findsOneWidget);
      expect(tester.takeException(), isNull);

      Navigator.of(tester.element(find.byKey(const Key('routing_add_outbound_button')))).pop();
      await tester.pumpAndSettle();

      // MyPlanNodesSheet telemetry subtitle
      await tester.pumpWidget(
        const TestApp(
          wrapInProviderScope: true,
          locale: Locale('zh'),
          child: MyPlanNodesSheet(nodes: telemetryNodes),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('延迟 42 ms / 流量 24%'), findsOneWidget);
      expect(find.text('延迟 85 ms / 流量 50%'), findsOneWidget);
      expect(find.text('1.5x'), findsOneWidget);
      expect(find.text('1x'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'applies 3-tier threshold colors and protection badges on favorites, and MyPlanNodesSheet',
    (tester) async {
      const tieredNodes = [
        MyPlanNodeSummary(
          nodeId: 'edge_normal',
          name: 'Normal Edge',
          role: 'edge',
          healthSummary: 'good',
          recentPingMs: 30,
          trafficPercent: 45,
        ),
        MyPlanNodeSummary(
          nodeId: 'edge_warn',
          name: 'Warn Edge',
          role: 'edge',
          healthSummary: 'good',
          recentPingMs: 60,
          trafficPercent: 75,
        ),
        MyPlanNodeSummary(
          nodeId: 'egress_danger',
          name: 'Danger Egress',
          role: 'egress',
          healthSummary: 'good',
          recentPingMs: 90,
          trafficPercent: 95,
          quotaProtectionState: 'hard_protect',
        ),
        MyPlanNodeSummary(
          nodeId: 'egress_throttled',
          name: 'Throttled Egress',
          role: 'egress',
          healthSummary: 'good',
          recentPingMs: 80,
          trafficPercent: 50,
          quotaProtectionState: 'throttled',
        ),
      ];
      const tree = MyPlanRoutingTree(
        defaultOutboundId: 'ob-warn',
        outboundProfiles: [
          MyPlanOutboundProfile(
            id: 'ob-normal',
            name: 'Normal Line',
            entryId: 'edge_normal',
          ),
          MyPlanOutboundProfile(
            id: 'ob-warn',
            name: 'Warn Line',
            entryId: 'edge_warn',
          ),
        ],
        nodeOptions: [
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_normal',
            name: 'Normal Edge',
            role: 'edge',
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_warn',
            name: 'Warn Edge',
            role: 'edge',
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'egress_danger',
            name: 'Danger Egress',
            role: 'egress',
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'egress_throttled',
            name: 'Throttled Egress',
            role: 'egress',
          ),
        ],
      );

      Color? findSpanColor(InlineSpan span, String target) {
        if (span is TextSpan) {
          if (span.text == target) {
            return span.style?.color;
          }
          for (final child in span.children ?? const <InlineSpan>[]) {
            final found = findSpanColor(child, target);
            if (found != null) {
              return found;
            }
          }
        }
        return null;
      }

      Color? spanColorOf(String trafficPart) {
        for (final element in find.byType(RichText).evaluate()) {
          final rich = element.widget as RichText;
          final found = findSpanColor(rich.text, trafficPart);
          if (found != null) {
            return found;
          }
        }
        return null;
      }

      // Desktop route editor
      tester.view.physicalSize = const Size(1080, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                MyPlanRoutingTreeSection(
                  tree: withFavorites(tree),
                  nodes: tieredNodes,
                  isAdvancedMode: true,
                  onSaveTree: (_) async => true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cs = tester.element(find.byKey(const Key('routing_manage_routes_button'))).colorScheme;
      // Narrow mobile tree view (360px)
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const Key('routing_manage_routes_button')));
      expect(spanColorOf('流量 45%'), cs.onSurfaceVariant);
      expect(spanColorOf('流量 75%'), cs.warning);
      expect(tester.takeException(), isNull);

      Navigator.of(tester.element(find.byKey(const Key('routing_add_outbound_button')))).pop();
      await tester.pumpAndSettle();

      // MyPlanNodesSheet
      await tester.pumpWidget(
        const TestApp(
          wrapInProviderScope: true,
          locale: Locale('zh'),
          child: MyPlanNodesSheet(nodes: tieredNodes),
        ),
      );
      await tester.pumpAndSettle();
      expect(spanColorOf('流量 45%'), cs.onSurfaceVariant);
      expect(spanColorOf('流量 75%'), cs.warning);
      expect(spanColorOf('流量 95%'), cs.error);
      expect(spanColorOf('流量 50%'), cs.error);
      expect(find.text('熔断'), findsOneWidget);
      expect(find.text('限速'), findsOneWidget);
      expect(find.byType(MyPlanNodeTelemetryText), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'external entry hides redundant hints and terminal sections keep final footers',
    (tester) async {
      const externalNodes = [
        MyPlanExternalNode(
          id: 'ext_1',
          name: 'Tokyo Hy2',
          protocol: 'hysteria2',
          server: 'hy2.example.com',
          port: 443,
        ),
      ];
      const tree = MyPlanRoutingTree(externalNodes: externalNodes);

      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: MyPlanOutboundProfileSheet(
            tree: tree,
            nodes: const [],
            externalNodes: externalNodes,
            onManageExternalNodes: () async => externalNodes,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to external entry so external entry section + "管理外部节点" button render.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_entry_kind')));
      await tapVisible(tester, find.text('外部节点').last);

      expect(find.text('可使用入口节点出口或选择其他出口节点'), findsNothing);
      expect(find.textContaining('WARP'), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_manage_external')), findsOneWidget);

      // Also verify MyPlanExclusivePortsSection and MyPlanAdvancedPrivacySection footers have last: true.
      final session = MyPlanSession(
        server: Uri.parse('https://proxy.example'),
        username: 'alice',
        userAccessToken: 'tok',
        plan: null,
      );
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Scaffold(
            title: 'Test',
            body: ListView(
              children: [
                MyPlanExclusivePortsSection(
                  ports: const MyPlanPortSettings(),
                  onToggle: (_, _) {},
                ),
                MyPlanAdvancedPrivacySection(
                  session: session,
                  routing: const MyPlanSmartRouting(),
                  onSaveRouting: (_) async => true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final footers = tester.widgetList<ListFooter>(find.byType(ListFooter));
      expect(footers, hasLength(2));
      for (final footer in footers) {
        expect(footer.last, isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'MyPlanOutboundProfileSheet gates CF WARP strictly by managed supportsWarp, resets exit mode on node switch, and hides WARP for external nodes',
    (tester) async {
      const nodes = [
        MyPlanNodeSummary(
          nodeId: 'edge_no_warp',
          name: 'Plain Edge',
          role: 'edge',
          healthSummary: 'good',
          supportsWarp: false,
        ),
        MyPlanNodeSummary(
          nodeId: 'edge_with_warp',
          name: 'WARP Edge',
          role: 'edge',
          healthSummary: 'good',
          supportsWarp: false, // merged with nodeOptions supportsWarp: true
        ),
      ];
      const externalNodes = [
        MyPlanExternalNode(
          id: 'ext_custom',
          name: 'Custom VLESS',
          protocol: 'vless',
          server: 'vless.example.com',
          port: 443,
        ),
      ];
      const tree = MyPlanRoutingTree(
        nodeOptions: [
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_no_warp',
            name: 'Plain Edge',
            role: 'edge',
            supportsWarp: false,
          ),
          MyPlanRoutingTreeNodeOption(
            nodeId: 'edge_with_warp',
            name: 'WARP Edge',
            role: 'edge',
            supportsWarp: true,
          ),
        ],
        externalNodes: externalNodes,
      );

      MyPlanOutboundProfileEditResult? savedResult;

      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                savedResult = await Navigator.of(context)
                    .push<MyPlanOutboundProfileEditResult>(
                      HostPageRoute(
                        builder: (_) => const MyPlanOutboundProfileSheet(
                          tree: tree,
                          nodes: nodes,
                          externalNodes: externalNodes,
                        ),
                      ),
                    );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Default selected managed node is edge_no_warp (supportsWarp: false) -> CF WARP NOT offered.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_exit_mode')));
      expect(find.text('CF WARP'), findsNothing);
      await tapVisible(tester, find.text('直接上网').last);

      // Switch to edge_with_warp (supportsWarp: true via nodeOptions) -> CF WARP IS offered & selectable.
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_managed_entry_edge_with_warp')),
      );
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_exit_mode')));
      expect(find.text('CF WARP'), findsOneWidget);
      await tapVisible(tester, find.text('CF WARP').last);
      expect(find.text('CF WARP'), findsOneWidget);

      // Switching back to non-WARP managed node resets exit mode to direct ('直接上网') and removes CF WARP.
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_managed_entry_edge_no_warp')),
      );
      expect(find.text('直接上网'), findsOneWidget);
      expect(find.text('CF WARP'), findsNothing);

      // Switch to external entry -> neither CF WARP nor any WARP hint text is shown.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_entry_kind')));
      await tapVisible(tester, find.text('外部节点').last);
      expect(find.textContaining('WARP'), findsNothing);
      expect(find.byKey(const Key('outbound_sheet_exit_mode')), findsNothing);

      // Switch back to edge_with_warp, select CF WARP, and save cleanly.
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_entry_kind')));
      await tapVisible(tester, find.text('托管节点').last);
      await tapVisible(
        tester,
        find.byKey(const Key('outbound_sheet_managed_entry_edge_with_warp')),
      );
      await tapVisible(tester, find.byKey(const Key('outbound_sheet_exit_mode')));
      await tapVisible(tester, find.text('CF WARP').last);
      await tapVisible(tester, find.byTooltip(currentAppLocalizations.save));

      expect(savedResult, isNotNull);
      expect(savedResult!.profile.entryId, 'edge_with_warp');
      expect(savedResult!.profile.exitMode, 'warp');
      expect(tester.takeException(), isNull);
    },
  );
}
