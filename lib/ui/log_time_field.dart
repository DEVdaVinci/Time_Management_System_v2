import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A date with keyboard-friendly time fields. Arrow buttons wrap hours/minutes
/// across midnight, preserving the exact original instant until it is edited.
class LogTimeField extends StatefulWidget {
  const LogTimeField(
      {super.key,
      required this.label,
      required this.value,
      required this.onChanged});

  final String label;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  @override
  State<LogTimeField> createState() => _LogTimeFieldState();
}

class _LogTimeFieldState extends State<LogTimeField> {
  late final TextEditingController _hour;
  late final TextEditingController _minute;
  bool _use24 = true;
  bool _pm = false;

  @override
  void initState() {
    super.initState();
    _hour = TextEditingController();
    _minute = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final use24 = MediaQuery.of(context).alwaysUse24HourFormat;
    if (_hour.text.isEmpty && _minute.text.isEmpty) {
      _use24 = use24;
      _sync();
    } else if (_use24 != use24) {
      _use24 = use24;
      _scheduleSync();
    }
  }

  @override
  void didUpdateWidget(covariant LogTimeField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _scheduleSync();
  }

  void _scheduleSync() {
    final expected = widget.value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.value == expected) setState(_sync);
    });
  }

  void _sync() {
    final local = widget.value.toLocal();
    final h =
        _use24 ? local.hour : (local.hour % 12 == 0 ? 12 : local.hour % 12);
    if (int.tryParse(_hour.text) != h) _hour.text = '$h';
    if (int.tryParse(_minute.text) != local.minute) {
      _minute.text = local.minute.toString().padLeft(2, '0');
    }
    _pm = local.hour >= 12;
  }

  bool get _validHour {
    final h = int.tryParse(_hour.text);
    return h != null && (_use24 ? h >= 0 && h <= 23 : h >= 1 && h <= 12);
  }

  bool get _validMinute {
    final m = int.tryParse(_minute.text);
    return m != null && m >= 0 && m <= 59;
  }

  void _emit({DateTime? day}) {
    if (!_validHour || !_validMinute) return;
    final h = int.parse(_hour.text);
    final hour = _use24 ? h : h % 12 + (_pm ? 12 : 0);
    final d = day ?? widget.value.toLocal();
    final value =
        DateTime(d.year, d.month, d.day, hour, int.parse(_minute.text));
    if (value.millisecondsSinceEpoch ~/ 60000 !=
        widget.value.millisecondsSinceEpoch ~/ 60000) {
      widget.onChanged(value);
    }
  }

  void _step(int minutes) {
    widget.onChanged(widget.value.add(Duration(minutes: minutes)));
  }

  Widget _number(TextEditingController controller, String label, bool hour) =>
      Expanded(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
              tooltip:
                  'Increase ${widget.label.toLowerCase()} ${label.toLowerCase()}',
              onPressed: () => _step(hour ? 60 : 1),
              icon: const Icon(Icons.keyboard_arrow_up)),
          TextFormField(
              controller: controller,
              textAlign: TextAlign.center,
              keyboardType: TextInputType.number,
              maxLength: 2,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: label, counterText: ''),
              validator: (_) =>
                  (hour ? _validHour : _validMinute) ? null : 'Invalid',
              onChanged: (_) => _emit()),
          IconButton(
              tooltip:
                  'Decrease ${widget.label.toLowerCase()} ${label.toLowerCase()}',
              onPressed: () => _step(hour ? -60 : -1),
              icon: const Icon(Icons.keyboard_arrow_down)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final local = widget.value.toLocal();
    final today = DateUtils.isSameDay(local, DateTime.now());
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
            child: Text(widget.label,
                style: Theme.of(context).textTheme.titleMedium)),
        TextButton.icon(
            icon: const Icon(Icons.calendar_today, size: 16),
            label: Text(today
                ? 'Today'
                : MaterialLocalizations.of(context).formatMediumDate(local)),
            onPressed: () async {
              final picked = await showDatePicker(
                  context: context,
                  initialDate: local,
                  firstDate: DateTime(1900),
                  lastDate: DateTime(2200));
              if (picked != null && mounted) _emit(day: picked);
            })
      ]),
      Row(children: [
        _number(_hour, 'Hour', true),
        const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8), child: Text(':')),
        _number(_minute, 'Minute', false),
        if (!_use24)
          Padding(
              padding: const EdgeInsets.only(left: 8),
              child: DropdownButton<bool>(
                  value: _pm,
                  items: const [
                    DropdownMenuItem(value: false, child: Text('AM')),
                    DropdownMenuItem(value: true, child: Text('PM'))
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _pm = value);
                      _emit();
                    }
                  })),
      ]),
    ]);
  }

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    super.dispose();
  }
}
