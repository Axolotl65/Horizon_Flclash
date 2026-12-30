import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';

import 'cf_directions.dart';

/// Read the last observation on demand. Opening settings never dials the edge.
class CfTransportStatus extends StatefulWidget {
  final CfPlan plan;
  final Future<Map<String, dynamic>> Function() read;

  const CfTransportStatus({super.key, required this.plan, required this.read});

  @override
  State<CfTransportStatus> createState() => _CfTransportStatusState();
}

class _CfTransportStatusState extends State<CfTransportStatus> {
  late Future<Map<String, dynamic>> _status = widget.read();

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return FutureBuilder(
      future: _status,
      builder: (context, snapshot) {
        final waiting = snapshot.connectionState != ConnectionState.done;
        final rows = <Widget>[];
        for (final (leg, label) in [
          ('upload', zh ? '上行' : 'Upload'),
          ('download', zh ? '下行' : 'Download'),
        ]) {
          final observation = snapshot.data?[leg];
          if (observation is! Map) continue;
          final protocol = observation['protocol'];
          final measured = protocol == 'h3' || protocol == 'h2';
          final title = [
            if (widget.plan.split) label,
            if (measured) ...[
              protocol.toString().toUpperCase(),
              if (observation['colo'] case final String code
                  when code.isNotEmpty)
                code,
              if (observation['bbr'] == true) 'BBR',
            ] else
              zh ? '暂无实测' : 'No observation yet',
          ];
          final reason = switch (observation['reason']) {
            'udp-unavailable' => zh ? 'UDP 不可用' : 'UDP unavailable',
            'handshake-timeout' => zh ? '握手超时' : 'Handshake timeout',
            'severe-qos' => zh ? '连接质量差' : 'Poor connection quality',
            'rebuild-h3' => zh ? '重建 H3 连接' : 'Rebuilding H3',
            _ => null,
          };
          final details = [
            if (observation['ageSeconds'] case final int age
                when measured && age >= 0)
              zh ? '$age 秒前' : '${age}s ago',
            ?reason,
            if (observation['retrySeconds'] case final int retry when retry > 0)
              zh ? '$retry 秒后可重试 H3' : 'H3 retry in ${retry}s',
          ];
          rows.add(
            ListItem(
              title: Text(
                title.join(' · '),
                style: AppTextStyle.body.of(context).toTabular,
              ),
              subtitle: details.isEmpty ? null : Text(details.join(' · ')),
            ),
          );
        }
        return generateSection(
          title: zh
              ? '最近实测 · ${widget.plan.name}'
              : 'Last observed · ${widget.plan.name}',
          actions: [
            IconButtonData(
              glyph: AppGlyphs.refresh,
              tooltip: zh ? '刷新实测记录' : 'Refresh observations',
              onPressed: waiting
                  ? null
                  : () => setState(() => _status = widget.read()),
            ),
          ],
          items: rows.isNotEmpty
              ? rows
              : [
                  ListItem(
                    title: Text(
                      waiting
                          ? (zh ? '正在读取…' : 'Loading…')
                          : snapshot.hasError
                          ? (zh ? '读取失败，请刷新' : 'Unavailable. Refresh to retry.')
                          : (zh ? '暂无实测' : 'No observation yet'),
                    ),
                  ),
                ],
        );
      },
    );
  }
}
