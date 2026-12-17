import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/widgets/app_button.dart';
import 'package:major_proj_1/widgets/app_card.dart';
import 'package:major_proj_1/widgets/app_text_field.dart';

void main() {
  Widget app(Widget child) => MaterialApp(
    home: Scaffold(
      body: Center(child: SingleChildScrollView(child: child)),
    ),
  );

  testWidgets('primary action displays label and responds to taps', (tester) async {
    var taps = 0;
    await tester.pumpWidget(app(AppButton(
      text: 'Save farm',
      onPressed: () => taps++,
    )));
    expect(find.text('Save farm'), findsOneWidget);
    expect(find.byType(ElevatedButton), findsOneWidget);
    await tester.tap(find.text('Save farm'));
    expect(taps, 1);
  });

  testWidgets('loading action disables taps and displays progress', (tester) async {
    var taps = 0;
    await tester.pumpWidget(app(AppButton(
      text: 'Saving',
      isLoading: true,
      onPressed: () => taps++,
    )));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed, isNull);
    expect(taps, 0);
  });

  testWidgets('button variants show their appropriate button widgets', (tester) async {
    await tester.pumpWidget(app(const Column(children: [
      AppButton(text: 'Primary', type: AppButtonType.primary),
      AppButton(text: 'Secondary', type: AppButtonType.secondary),
      AppButton(text: 'Outline', type: AppButtonType.outline),
      AppButton(text: 'Text', type: AppButtonType.text),
    ])));
    expect(find.byType(ElevatedButton), findsNWidgets(2));
    expect(find.byType(OutlinedButton), findsOneWidget);
    expect(find.byType(TextButton), findsOneWidget);
  });

  testWidgets('button displays optional icon when not loading', (tester) async {
    await tester.pumpWidget(app(const AppButton(
      text: 'Add plot',
      icon: Icons.add,
    )));
    expect(find.byIcon(Icons.add), findsOneWidget);
    expect(find.text('Add plot'), findsOneWidget);
  });

  testWidgets('card displays content and responds to tapping', (tester) async {
    var taps = 0;
    await tester.pumpWidget(app(AppCard(
      onTap: () => taps++,
      child: const Text('Farm information'),
    )));
    expect(find.text('Farm information'), findsOneWidget);
    await tester.tap(find.text('Farm information'));
    expect(taps, 1);
  });

  testWidgets('card without callback is not interactive', (tester) async {
    await tester.pumpWidget(app(const AppCard(child: Text('Read only'))));
    expect(find.text('Read only'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('text field displays label and reports changes', (tester) async {
    String? changed;
    await tester.pumpWidget(app(AppTextField(
      label: 'Farm name',
      hint: 'e.g. Areca Farm',
      onChanged: (value) => changed = value,
    )));
    await tester.enterText(find.byType(TextFormField), 'Areca Farm');
    expect(changed, 'Areca Farm');
    expect(find.text('Areca Farm'), findsOneWidget);
  });

  testWidgets('password is masked until visibility toggle is pressed', (tester) async {
    await tester.pumpWidget(app(const AppTextField(
      label: 'Password',
      isPassword: true,
    )));
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).obscureText, isTrue);
    await tester.tap(find.byIcon(Icons.visibility_outlined));
    await tester.pump();
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).obscureText, isFalse);
    await tester.tap(find.byIcon(Icons.visibility_off_outlined));
    await tester.pump();
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).obscureText, isTrue);
  });

  testWidgets('disabled text field cannot be edited', (tester) async {
    await tester.pumpWidget(app(const AppTextField(
      label: 'Device ID',
      enabled: false,
    )));
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).enabled, isFalse);
  });

  testWidgets('phone field filters invalid non-numeric characters', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(app(AppTextField(
      label: 'Phone',
      controller: controller,
      keyboardType: TextInputType.phone,
    )));
    await tester.enterText(find.byType(TextFormField), '+91ab 987-654');
    expect(controller.text, '+91 987-654');
  });

  testWidgets('text field forwards validator to parent form', (tester) async {
    final key = GlobalKey<FormState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Form(
        key: key,
        child: AppTextField(
          label: 'Farm name',
          validator: (value) =>
              value == null || value.isEmpty ? 'Required farm name' : null,
        ),
      )),
    ));
    expect(key.currentState!.validate(), isFalse);
    await tester.pump();
    expect(find.text('Required farm name'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'North plot');
    expect(key.currentState!.validate(), isTrue);
  });
}
