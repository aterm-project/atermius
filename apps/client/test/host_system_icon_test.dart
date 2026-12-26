import 'package:aterm_client/domain/host_operating_system.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/host_system_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const host = HostRecord(
    id: 'host',
    name: 'Ubuntu Windows macOS',
    address: 'windows.example',
    username: 'demo',
  );
  final server = find.byKey(const ValueKey('host-unidentified-server'));
  testWidgets('cloud initiation adds a bottom-right badge to the host icon', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: HostSystemIcon(host: host, cloud: true)),
      ),
    );
    final badge = find.byKey(const ValueKey('host-cloud-badge-host'));
    expect(badge, findsOneWidget);
    expect(server, findsOneWidget);
    final position = tester.widget<Positioned>(
      find.ancestor(of: badge, matching: find.byType(Positioned)).first,
    );
    expect(position.right, isNotNull);
    expect(position.bottom, isNotNull);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HostSystemIcon(
            host: host.copyWithCloudSshPreference(true),
            cloud: false,
          ),
        ),
      ),
    );
    expect(badge, findsNothing);
  });
  testWidgets(
    'unknown hosts use server icon without guessing from name or address',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: HostSystemIcon(host: host)),
        ),
      );
      expect(server, findsOneWidget);
      expect(
        find.byTooltip('Operating system not identified yet'),
        findsOneWidget,
      );
    },
  );
  testWidgets('terminal mark respects size, both badges and custom overrides', (
    tester,
  ) async {
    for (final size in [16.0, 20.0, 22.0, 26.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Center(
              child: HostSystemIcon(
                host: host,
                size: size,
                cloud: true,
                device: 'desktop',
              ),
            ),
          ),
        ),
      );
      expect(tester.getSize(server), Size.square(size));
      for (final key in ['host-cloud-badge-host', 'host-device-badge-host']) {
        final badge = tester.getRect(find.byKey(ValueKey(key)));
        expect(badge.top, greaterThanOrEqualTo(tester.getCenter(server).dy));
      }
    }
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: HostSystemIcon(host: host, fallbackIcon: Icons.terminal),
        ),
      ),
    );
    expect(server, findsNothing);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
  });

  testWidgets(
    'all observed families paint locally and expose actual version text',
    (tester) async {
      for (final family in HostOperatingSystemFamily.values) {
        final observed = host.copyWithDetectedOperatingSystem(
          HostOperatingSystem(
            family: family,
            displayName: 'Observed ${family.name}',
            version: '12.3',
            detectedAt: DateTime.utc(2026, 11, 6),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: HostSystemIcon(host: observed, size: 20)),
          ),
        );
        expect(
          find.byTooltip('Observed ${family.name} · 12.3'),
          findsOneWidget,
        );
        expect(server, findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );
  testWidgets('network devices share the router icon', (tester) async {
    for (final family in [
      HostOperatingSystemFamily.cisco,
      HostOperatingSystemFamily.juniper,
      HostOperatingSystemFamily.arista,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HostSystemIcon(
              host: host.copyWithDetectedOperatingSystem(
                HostOperatingSystem(
                  family: family,
                  displayName: family.name,
                  detectedAt: DateTime.utc(2026, 11, 16),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.router_outlined), findsOneWidget);
      expect(find.byTooltip(family.name), findsOneWidget);
    }
  });
}
