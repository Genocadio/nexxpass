import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/widgets/app_logo.dart';

void main() {
  group('AppLogo widget tests', () {
    testWidgets('renders in light mode with obsidian black default', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: const Scaffold(
            body: AppLogo(size: 64),
          ),
        ),
      );

      final imageFinder = find.byType(Image);
      expect(imageFinder, findsOneWidget);
      final image = tester.widget<Image>(imageFinder);
      expect(image.width, 64);
      expect(image.height, 64);
      expect(image.color, const Color(0xFF111114));
    });

    testWidgets('renders in dark mode with white default', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: const Scaffold(
            body: AppLogo(size: 80),
          ),
        ),
      );

      final imageFinder = find.byType(Image);
      expect(imageFinder, findsOneWidget);
      final image = tester.widget<Image>(imageFinder);
      expect(image.width, 80);
      expect(image.height, 80);
      expect(image.color, Colors.white);
    });

    testWidgets('accepts explicit color override', (tester) async {
      const customColor = Colors.blue;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: const Scaffold(
            body: AppLogo(size: 48, color: customColor),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image));
      expect(image.color, customColor);
    });

    testWidgets('renders with container when withContainer is true', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: const Scaffold(
            body: AppLogo(size: 50, withContainer: true),
          ),
        ),
      );

      expect(find.byType(Container), findsWidgets);
      expect(find.byType(Image), findsOneWidget);
    });
  });
}
