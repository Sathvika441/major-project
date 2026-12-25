import 'package:flutter/material.dart';

import '../../../models/weather/weather_model.dart';

class FarmGuidance extends StatelessWidget {
  final WeatherData weather;

  const FarmGuidance({super.key, required this.weather});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
          child: Text(
            "Today's farm guidance",
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        _guidance(context),
      ],
    );
  }

  Widget _guidance(BuildContext context) {
    final rows = [
      ['Spraying', weather.guidance.spraying],
      ['Drying produce', weather.guidance.drying],
      ['Harvest and transport', weather.guidance.transport],
      ['Irrigation', weather.guidance.irrigation],
    ];
    return Card(
      child: Column(
        children: rows
            .map(
              (row) => ListTile(
                title: Text(row[0]),
                trailing: _status(context, row[1]),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _status(BuildContext context, String value) {
    final scheme = Theme.of(context).colorScheme;
    const good = {'Suitable', 'Not required', 'Check soil', 'Until afternoon'};
    const avoid = {'Avoid', 'Not suitable'};
    final color = avoid.contains(value)
        ? scheme.error
        : good.contains(value)
        ? scheme.primary
        : scheme.tertiary;
    return Text(
      value,
      style: TextStyle(color: color, fontWeight: FontWeight.w700),
    );
  }

}
