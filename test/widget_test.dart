import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';

void main() {
  test('generated work identities differ', () {
    expect(newId(), isNot(newId()));
  });
}
