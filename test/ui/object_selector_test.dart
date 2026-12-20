import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/organization.dart';
import 'package:time_management_system/ui/object_selector.dart';

void main() {
  testWidgets(
      'selector filters descendants, sorts by supplied use and preserves selection',
      (tester) async {
    const a = ObjectRef(OrganizationKind.task, 'a');
    const b = ObjectRef(OrganizationKind.task, 'b');
    const c = ObjectRef(OrganizationKind.task, 'c');
    const taxonomy = OrganizationSnapshot(
      categories: [
        CategoryNode(id: 'root', title: 'Personal'),
        CategoryNode(id: 'child', title: 'Fitness', parentId: 'root')
      ],
      tags: [TagNode(id: 'priority', title: 'Priority')],
      assignments: [
        OrganizationAssignment(
            ref: a, categoryId: 'child', tagIds: ['priority']),
        OrganizationAssignment(ref: b, categoryId: 'root')
      ],
    );
    List<ObjectRef>? result;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    child: const Text('Open'),
                    onPressed: () async {
                      result = await showObjectSelector(context,
                          organization: taxonomy,
                          objects: [
                            SelectableObject(
                                ref: a,
                                title: 'Alpha',
                                useCount: 2,
                                lastUsedAt: DateTime(2026, 1, 1)),
                            SelectableObject(
                                ref: b,
                                title: 'Beta',
                                useCount: 9,
                                lastUsedAt: DateTime(2026, 2, 1)),
                            const SelectableObject(ref: c, title: 'Gamma'),
                          ],
                          selected: {
                            a
                          },
                          allowedKinds: {
                            OrganizationKind.task
                          });
                    })))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Frequently used'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Beta')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha')).dy));
    await tester.tap(find.text('All categories'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Search options'), 'Personal');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Personal').last);
    await tester.pumpAndSettle();
    expect(find.text('Gamma'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
    await tester.tap(find.text('Beta'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 selected'));
    await tester.pumpAndSettle();
    expect(find.text('Gamma'), findsNothing);
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    expect(result, containsAll([a, b]));
  });
}
