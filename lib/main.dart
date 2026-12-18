import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (kIsWeb) {
    databaseFactory = databaseFactoryFfiWeb;
  }

  await OrdersDatabase.instance.init();
  runApp(const OrdersApp());
}

class OrdersDatabase {
  OrdersDatabase._();
  static final instance = OrdersDatabase._();

  Database? _db;
  Database get db => _db!;

  Future<void> init() async {
    _db = await openDatabase(
      'orders_database.db',
      version: 1,
      onConfigure: (database) async {
        await database.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (database, version) async {
        await database.execute('''
          CREATE TABLE products(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            price REAL NOT NULL,
            stock INTEGER NOT NULL
          )
        ''');

        await database.execute('''
          CREATE TABLE orders(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at TEXT NOT NULL,
            total REAL NOT NULL,
            status TEXT NOT NULL
          )
        ''');

        await database.execute('''
          CREATE TABLE order_items(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id INTEGER NOT NULL,
            product_id INTEGER NOT NULL,
            product_name TEXT NOT NULL,
            quantity INTEGER NOT NULL,
            price REAL NOT NULL,
            FOREIGN KEY(order_id) REFERENCES orders(id) ON DELETE CASCADE,
            FOREIGN KEY(product_id) REFERENCES products(id)
          )
        ''');

        await database.execute(
          'CREATE INDEX idx_orders_date ON orders(created_at)');
        await database.execute(
          'CREATE INDEX idx_order_items_order ON order_items(order_id)');
        await database.execute(
          'CREATE INDEX idx_order_items_product ON order_items(product_id)');

        final batch = database.batch();
        final products = [
          ['Ноутбук Lenovo', 25999.0, 8],
          ['Миша Logitech', 799.0, 25],
          ['Клавіатура HyperX', 1899.0, 15],
          ['Монітор Samsung', 7499.0, 10],
          ['Навушники JBL', 2199.0, 20],
        ];

        for (final p in products) {
          batch.insert('products', {
            'name': p[0],
            'price': p[1],
            'stock': p[2],
          });
        }
        await batch.commit(noResult: true);
      },
    );
  }

  Future<List<Map<String, Object?>>> getProducts() =>
      db.query('products', orderBy: 'name');

  Future<List<Map<String, Object?>>> getOrders() =>
      db.query('orders', orderBy: 'id DESC');

  Future<void> addProduct(String name, double price, int stock) async {
    await db.insert('products', {
      'name': name,
      'price': price,
      'stock': stock,
    });
  }

  Future<void> createOrder(Map<int, int> quantities) async {
    if (quantities.isEmpty) throw Exception('Додайте хоча б один товар');

    await db.transaction((txn) async {
      double total = 0;
      final items = <Map<String, Object?>>[];

      for (final entry in quantities.entries) {
        if (entry.value <= 0) continue;

        final result = await txn.query(
          'products',
          where: 'id = ?',
          whereArgs: [entry.key],
        );

        if (result.isEmpty) throw Exception('Товар не знайдено');

        final product = result.first;
        final stock = product['stock'] as int;
        final price = (product['price'] as num).toDouble();

        if (stock < entry.value) {
          throw Exception(
            'Недостатньо товару "${product['name']}". Залишок: $stock');
        }

        total += price * entry.value;
        items.add({
          'product_id': entry.key,
          'product_name': product['name'],
          'quantity': entry.value,
          'price': price,
        });
      }

      if (items.isEmpty) throw Exception('Вкажіть кількість товарів');

      final orderId = await txn.insert('orders', {
        'created_at': DateTime.now().toIso8601String(),
        'total': total,
        'status': 'Очікує',
      });

      final batch = txn.batch();

      for (final item in items) {
        batch.insert('order_items', {
          'order_id': orderId,
          ...item,
        });

        batch.rawUpdate(
          'UPDATE products SET stock = stock - ? WHERE id = ?',
          [item['quantity'], item['product_id']],
        );
      }

      await batch.commit(noResult: true);
    });
  }

  Future<void> cancelOrder(int orderId) async {
    await db.transaction((txn) async {
      final orders = await txn.query(
        'orders',
        where: 'id = ?',
        whereArgs: [orderId],
      );

      if (orders.isEmpty) throw Exception('Замовлення не знайдено');
      if (orders.first['status'] == 'Скасовано') {
        throw Exception('Замовлення вже скасоване');
      }

      final items = await txn.query(
        'order_items',
        where: 'order_id = ?',
        whereArgs: [orderId],
      );

      final batch = txn.batch();

      for (final item in items) {
        batch.rawUpdate(
          'UPDATE products SET stock = stock + ? WHERE id = ?',
          [item['quantity'], item['product_id']],
        );
      }

      batch.update(
        'orders',
        {'status': 'Скасовано'},
        where: 'id = ?',
        whereArgs: [orderId],
      );

      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, Object?>>> getOrderItems(int orderId) =>
      db.query('order_items', where: 'order_id = ?', whereArgs: [orderId]);

  Future<Map<String, Object?>> getStats() async {
    final sales = await db.rawQuery('''
      SELECT COUNT(*) AS count, COALESCE(SUM(total), 0) AS total
      FROM orders WHERE status != 'Скасовано'
    ''');

    final popular = await db.rawQuery('''
      SELECT product_name, SUM(quantity) AS sold
      FROM order_items
      INNER JOIN orders ON orders.id = order_items.order_id
      WHERE orders.status != 'Скасовано'
      GROUP BY product_id, product_name
      ORDER BY sold DESC
      LIMIT 5
    ''');

    return {'sales': sales.first, 'popular': popular};
  }

  Future<void> deleteOldOrders(int days) async {
    final date = DateTime.now()
        .subtract(Duration(days: days))
        .toIso8601String();

    await db.delete(
      'orders',
      where: 'created_at < ?',
      whereArgs: [date],
    );
  }
}

class OrdersApp extends StatelessWidget {
  const OrdersApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Система замовлень',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int tab = 0;

  void refresh() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final pages = [
      OrdersPage(key: ValueKey('orders-$tab'), refresh: refresh),
      ProductsPage(key: ValueKey('products-$tab'), refresh: refresh),
      const StatsPage(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Система замовлень'),
        centerTitle: true,
      ),
      body: pages[tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (value) => setState(() => tab = value),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.receipt_long), label: 'Замовлення'),
          NavigationDestination(
            icon: Icon(Icons.inventory_2), label: 'Товари'),
          NavigationDestination(
            icon: Icon(Icons.bar_chart), label: 'Статистика'),
        ],
      ),
    );
  }
}

class OrdersPage extends StatelessWidget {
  final VoidCallback refresh;
  const OrdersPage({super.key, required this.refresh});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: OrdersDatabase.instance.getOrders(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final orders = snapshot.data!;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () async {
                    final result = await showDialog<bool>(
                      context: context,
                      builder: (_) => const CreateOrderDialog(),
                    );
                    if (result == true) refresh();
                  },
                  icon: const Icon(Icons.add_shopping_cart),
                  label: const Text('Створити замовлення'),
                ),
              ),
            ),
            Expanded(
              child: orders.isEmpty
                  ? const Center(child: Text('Замовлень поки немає'))
                  : ListView.builder(
                      itemCount: orders.length,
                      itemBuilder: (context, index) {
                        final order = orders[index];
                        final id = order['id'] as int;
                        final status = order['status'] as String;
                        final total = (order['total'] as num).toDouble();

                        return Card(
                          margin: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5),
                          child: ListTile(
                            leading: CircleAvatar(child: Text('$id')),
                            title: Text('Замовлення №$id'),
                            subtitle: Text(
                              '${DateTime.parse(order['created_at'] as String).toLocal().toString().substring(0, 16)}\n'
                              'Статус: $status',
                            ),
                            isThreeLine: true,
                            trailing: Text(
                              '${total.toStringAsFixed(2)} грн',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold),
                            ),
                            onTap: () => showDialog(
                              context: context,
                              builder: (_) => OrderDetailsDialog(
                                orderId: id,
                                status: status,
                                refresh: refresh,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class CreateOrderDialog extends StatefulWidget {
  const CreateOrderDialog({super.key});

  @override
  State<CreateOrderDialog> createState() => _CreateOrderDialogState();
}

class _CreateOrderDialogState extends State<CreateOrderDialog> {
  final Map<int, int> quantities = {};
  bool loading = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Нове замовлення'),
      content: SizedBox(
        width: 450,
        child: FutureBuilder(
          future: OrdersDatabase.instance.getProducts(),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 100,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final products = snapshot.data!;
            return SizedBox(
              height: 350,
              child: ListView(
                children: products.map((p) {
                  final id = p['id'] as int;
                  final stock = p['stock'] as int;
                  final qty = quantities[id] ?? 0;

                  return ListTile(
                    title: Text(p['name'] as String),
                    subtitle: Text(
                      '${(p['price'] as num).toStringAsFixed(2)} грн • Залишок: $stock'),
                    trailing: SizedBox(
                      width: 125,
                      child: Row(
                        children: [
                          IconButton(
                            onPressed: qty > 0
                                ? () => setState(() => quantities[id] = qty - 1)
                                : null,
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text('$qty'),
                          IconButton(
                            onPressed: qty < stock
                                ? () => setState(() => quantities[id] = qty + 1)
                                : null,
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: loading ? null : () => Navigator.pop(context, false),
          child: const Text('Скасувати'),
        ),
        FilledButton(
          onPressed: loading ? null : () async {
            setState(() => loading = true);
            try {
              await OrdersDatabase.instance.createOrder(quantities);
              if (context.mounted) Navigator.pop(context, true);
            } catch (e) {
              if (context.mounted) {
                setState(() => loading = false);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(e.toString())),
                );
              }
            }
          },
          child: const Text('Оформити'),
        ),
      ],
    );
  }
}

class OrderDetailsDialog extends StatelessWidget {
  final int orderId;
  final String status;
  final VoidCallback refresh;

  const OrderDetailsDialog({
    super.key,
    required this.orderId,
    required this.status,
    required this.refresh,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Замовлення №$orderId'),
      content: SizedBox(
        width: 400,
        child: FutureBuilder(
          future: OrdersDatabase.instance.getOrderItems(orderId),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const CircularProgressIndicator();
            }

            final items = snapshot.data!;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...items.map((item) {
                  final price = (item['price'] as num).toDouble();
                  final qty = item['quantity'] as int;
                  return ListTile(
                    title: Text(item['product_name'] as String),
                    subtitle: Text('$qty шт. × ${price.toStringAsFixed(2)} грн'),
                    trailing: Text(
                      '${(price * qty).toStringAsFixed(2)} грн'),
                  );
                }),
                const Divider(),
                Text('Статус: $status'),
              ],
            );
          },
        ),
      ),
      actions: [
        if (status != 'Скасовано')
          TextButton(
            onPressed: () async {
              try {
                await OrdersDatabase.instance.cancelOrder(orderId);
                if (context.mounted) {
                  Navigator.pop(context);
                  refresh();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Замовлення скасовано, товари повернуто на склад')),
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(e.toString())),
                  );
                }
              }
            },
            child: const Text('Скасувати замовлення'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрити'),
        ),
      ],
    );
  }
}

class ProductsPage extends StatelessWidget {
  final VoidCallback refresh;
  const ProductsPage({super.key, required this.refresh});

  Future<void> addProduct(BuildContext context) async {
    final name = TextEditingController();
    final price = TextEditingController();
    final stock = TextEditingController();

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Новий товар'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Назва товару')),
            TextField(controller: price, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Ціна')),
            TextField(controller: stock, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Кількість на складі')),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Скасувати'),
          ),
          FilledButton(
            onPressed: () async {
              final p = double.tryParse(price.text.replaceAll(',', '.'));
              final s = int.tryParse(stock.text);
              if (name.text.trim().isEmpty || p == null || p <= 0 || s == null || s < 0) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Перевірте введені дані')),
                );
                return;
              }
              await OrdersDatabase.instance.addProduct(name.text.trim(), p, s);
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            },
            child: const Text('Зберегти'),
          ),
        ],
      ),
    );

    name.dispose();
    price.dispose();
    stock.dispose();
    if (result == true) refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder(
        future: OrdersDatabase.instance.getProducts(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final products = snapshot.data!;
          return ListView.builder(
            itemCount: products.length,
            itemBuilder: (context, index) {
              final p = products[index];
              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                child: ListTile(
                  leading: const Icon(Icons.inventory_2),
                  title: Text(p['name'] as String),
                  subtitle: Text('Ціна: ${(p['price'] as num).toStringAsFixed(2)} грн'),
                  trailing: Text(
                    'Залишок: ${p['stock']}',
                    style: TextStyle(
                      color: (p['stock'] as int) == 0 ? Colors.red : Colors.green,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => addProduct(context),
        icon: const Icon(Icons.add),
        label: const Text('Додати товар'),
      ),
    );
  }
}

class StatsPage extends StatelessWidget {
  const StatsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: OrdersDatabase.instance.getStats(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final data = snapshot.data!;
        final sales = data['sales'] as Map<String, Object?>;
        final popular = data['popular'] as List<Map<String, Object?>>;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.receipt, size: 35),
                title: const Text('Кількість замовлень'),
                subtitle: Text('${sales['count']}'),
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.payments, size: 35),
                title: const Text('Сума продажів'),
                subtitle: Text(
                  '${(sales['total'] as num).toStringAsFixed(2)} грн'),
              ),
            ),
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Популярні товари',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
            if (popular.isEmpty)
              const Center(child: Text('Поки немає продажів')),
            ...popular.map((p) => ListTile(
              leading: const Icon(Icons.trending_up),
              title: Text(p['product_name'] as String),
              trailing: Text('Продано: ${p['sold']}'),
            )),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: () async {
                await OrdersDatabase.instance.deleteOldOrders(30);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Старі замовлення видалено')),
                  );
                }
              },
              icon: const Icon(Icons.delete_sweep),
              label: const Text('Видалити замовлення старші 30 днів'),
            ),
          ],
        );
      },
    );
  }
}
