import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/planning.dart';

void main() {
  final graph = GoalGraph([], []);
  final first = DateTime.utc(2026, 12, 1);
  final weekLater = first.add(const Duration(days: 7));

  test('signed weekly rate uses elapsed time and compares to target', () {
    final criterion = GoalCriterion(
        id: 'growth',
        title: 'Income growth',
        method: CriterionMethod.measurement,
        kind: CriterionKind.continuous,
        unit: 'dollars',
        measurementMode: MeasurementMode.perWeek,
        target: 50,
        observations: [
          Measurement(at: weekLater, value: 170),
          Measurement(at: first, value: 100),
        ]);
    final result = graph.result(criterion);
    expect(result.value, 70);
    expect(result.met, isTrue);
    final restored = GoalCriterion.fromRow(criterion.toRow());
    expect(restored.measurementMode, MeasurementMode.perWeek);
    expect(graph.result(restored).value, 70);
  });

  test('rate can be negative and maintenance can meet a zero threshold', () {
    final loss = GoalCriterion(
        id: 'loss',
        title: 'Reduce debt',
        method: CriterionMethod.measurement,
        measurementMode: MeasurementMode.perDay,
        target: -5,
        comparison: Comparison.atMost,
        observations: [
          Measurement(at: first, value: 100),
          Measurement(at: first.add(const Duration(days: 2)), value: 80)
        ]);
    expect(graph.result(loss).value, -10);
    expect(graph.result(loss).met, isTrue);
    final maintenance = GoalCriterion(
        id: 'maintenance',
        title: 'Maintain balance',
        kind: CriterionKind.continuous,
        method: CriterionMethod.measurement,
        measurementMode: MeasurementMode.perYear,
        target: 0,
        comparison: Comparison.atLeast,
        observations: [
          Measurement(at: first, value: 100),
          Measurement(at: weekLater, value: 100)
        ]);
    expect(graph.result(maintenance).value, 0);
    expect(graph.result(maintenance).met, isTrue);
  });

  test('insufficient or simultaneous observations have unknown rate', () {
    GoalCriterion criterion(List<Measurement> observations) => GoalCriterion(
        id: 'rate',
        title: 'Rate',
        method: CriterionMethod.measurement,
        measurementMode: MeasurementMode.perMonth,
        target: 1,
        observations: observations);
    expect(graph.result(criterion([Measurement(at: first, value: 1)])).value,
        isNull);
    final result = graph.result(criterion(
        [Measurement(at: first, value: 1), Measurement(at: first, value: 5)]));
    expect(result.value, isNull);
    expect(result.met, isNull);
  });

  test('legacy serialized measurement uses latest value', () {
    final criterion = GoalCriterion(
        id: 'legacy',
        title: 'Balance',
        method: CriterionMethod.measurement,
        target: 100,
        observations: [Measurement(at: first, value: 125)]);
    final row = criterion.toRow()..remove('measurementMode');
    final restored = GoalCriterion.fromRow(row);
    expect(restored.measurementMode, MeasurementMode.latestValue);
    expect(graph.result(restored).value, 125);
    expect(graph.result(restored).met, isTrue);
  });
}
