import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/platform/device.dart';
import 'package:time_management_system/platform/device_settings.dart';

class _PermissionDevice extends DeviceServices {
  bool granted = false;
  int reads = 0;
  @override
  Future<Map<String, bool>> capabilities() async {
    reads++;
    return {
      'notifications': granted,
      'exactAlarms': granted,
      'microphone': granted
    };
  }
}

void main() {
  testWidgets('returning from permission UI re-reads current capability state',
      (tester) async {
    final device = _PermissionDevice();
    var reconciliations = 0;
    await tester.pumpWidget(MaterialApp(
        home: DeviceSettings(
            device: device,
            onRefresh: () async {
              reconciliations++;
            })));
    await tester.pumpAndSettle();
    expect(find.text('Available'), findsNothing);
    device.granted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Available'), findsNWidgets(3));
    expect(device.reads, greaterThanOrEqualTo(2));
    expect(reconciliations, 0);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is Icon && widget.semanticLabel == 'Refresh permissions'),
        findsOneWidget);
  });
}
