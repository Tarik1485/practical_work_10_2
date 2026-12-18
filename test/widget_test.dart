import 'package:flutter_test/flutter_test.dart';
import 'package:practical_work_10_2/main.dart';

void main() {
  testWidgets('Application starts', (WidgetTester tester) async {
    await tester.pumpWidget(const OrdersApp());
    await tester.pumpAndSettle();

    expect(find.text('Система замовлень'), findsOneWidget);
    expect(find.text('Замовлення'), findsOneWidget);
    expect(find.text('Товари'), findsOneWidget);
    expect(find.text('Статистика'), findsOneWidget);
  });
}
