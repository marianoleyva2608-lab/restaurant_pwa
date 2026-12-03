import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../globals.dart';

/// Estadísticas de la página de pedidos en línea, con la copia de los eventos
/// del pixel de Meta que se guarda en `pixel_events`.
class PixelStatsView extends StatefulWidget {
  const PixelStatsView({super.key});

  @override
  State<PixelStatsView> createState() => _PixelStatsViewState();
}

class _PixelStatsViewState extends State<PixelStatsView> {
  final _supabase = Supabase.instance.client;

  static const _orange = Color(0xFFFF6D00);
  static const _brown = Color(0xFF3D2E1A);
  static const _grey = Color(0xFFA08F70);
  static const _cream = Color(0xFFFAF1DE);

  int _days = 7; // 1 = hoy
  String _branch = 'Todas';
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _rows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  DateTime get _start {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return today.subtract(Duration(days: _days - 1));
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      // PostgREST regresa máximo 1000 filas por consulta → paginamos.
      final all = <Map<String, dynamic>>[];
      const page = 1000;
      var from = 0;
      while (true) {
        final res = await _supabase
            .from('pixel_events')
            .select('event, session_id, branch_name, value, content_name, created_at')
            .gte('created_at', _start.toUtc().toIso8601String())
            .order('created_at', ascending: true)
            .range(from, from + page - 1);
        final list = List<Map<String, dynamic>>.from(res);
        all.addAll(list);
        if (list.length < page) break;
        from += page;
      }
      if (!mounted) return;
      setState(() {
        _rows = all;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar las estadísticas. ¿Ya se creó la tabla pixel_events en Supabase?\n$e';
        _loading = false;
      });
    }
  }

  bool _branchOk(Map<String, dynamic> r) {
    if (_branch == 'Todas') return true;
    final b = r['branch_name']?.toString();
    if (b == null) return false;
    return Globals.normalizeBranch(b) == Globals.normalizeBranch(_branch);
  }

  String _money(num v) {
    final s = v.toStringAsFixed(2);
    final parts = s.split('.');
    final buf = StringBuffer();
    final digits = parts[0];
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return '\$${buf.toString()}.${parts[1]}';
  }

  String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static const _dows = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: _orange))
                : _error != null
                    ? Center(
                        child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red)),
                      ))
                    : _body(),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    final branches = ['Todas', ...Globals.branches];
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      color: _cream,
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Estadísticas en línea',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: _brown)),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 1, label: Text('Hoy')),
              ButtonSegment(value: 7, label: Text('7 días')),
              ButtonSegment(value: 30, label: Text('30 días')),
            ],
            selected: {_days},
            onSelectionChanged: (s) {
              setState(() => _days = s.first);
              _load();
            },
          ),
          DropdownButton<String>(
            value: branches.contains(_branch) ? _branch : 'Todas',
            items: branches.map((b) => DropdownMenuItem(value: b, child: Text(b))).toList(),
            onChanged: (v) => setState(() => _branch = v ?? 'Todas'),
          ),
          IconButton(
            tooltip: 'Actualizar',
            icon: const Icon(Icons.refresh, color: _orange),
            onPressed: _load,
          ),
        ],
      ),
    );
  }

  Widget _body() {
    // Visitas: sin filtro de sucursal (se registran antes de elegirla).
    final visitSessions = <String>{};
    final cartSessions = <String>{};
    final checkoutSessions = <String>{};
    final buySessions = <String>{};
    var purchases = 0;
    num sales = 0;
    final productAdds = <String, int>{};
    final perDay = <String, List<num>>{}; // [visitas, compras, ventas]
    final perDaySessions = <String, Set<String>>{};

    for (final r in _rows) {
      final ev = r['event']?.toString() ?? '';
      final sid = r['session_id']?.toString() ?? '';
      final created = DateTime.tryParse(r['created_at']?.toString() ?? '')?.toLocal();
      if (created == null) continue;
      final dk = _dayKey(created);
      perDay.putIfAbsent(dk, () => [0, 0, 0]);

      if (ev == 'PageView') {
        visitSessions.add(sid);
        if (perDaySessions.putIfAbsent(dk, () => <String>{}).add(sid)) {
          perDay[dk]![0] += 1;
        }
        continue;
      }
      if (!_branchOk(r)) continue;
      switch (ev) {
        case 'AddToCart':
          cartSessions.add(sid);
          final name = r['content_name']?.toString();
          if (name != null && name.isNotEmpty) {
            productAdds[name] = (productAdds[name] ?? 0) + 1;
          }
          break;
        case 'InitiateCheckout':
          checkoutSessions.add(sid);
          break;
        case 'Purchase':
          buySessions.add(sid);
          purchases++;
          final v = (r['value'] as num?) ?? 0;
          sales += v;
          perDay[dk]![1] += 1;
          perDay[dk]![2] += v;
          break;
      }
    }

    final visits = visitSessions.length;
    final abandoned = cartSessions.difference(buySessions).length;
    final avg = purchases == 0 ? 0 : sales / purchases;
    final conv = visits == 0 ? 0 : purchases * 100 / visits;

    final topProducts = productAdds.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // Todos los días del rango, aunque no tengan eventos.
    final days = <DateTime>[];
    for (var d = _start; !d.isAfter(DateTime.now()); d = DateTime(d.year, d.month, d.day + 1)) {
      days.add(d);
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _kpi('Visitas', '$visits', Icons.visibility),
              _kpi('Pedidos en línea', '$purchases', Icons.shopping_bag),
              _kpi('Ventas en línea', _money(sales), Icons.attach_money),
              _kpi('Ticket promedio', _money(avg), Icons.receipt),
              _kpi('Conversión', '${conv.toStringAsFixed(1)}%', Icons.trending_up),
              _kpi('Carritos abandonados', '$abandoned', Icons.remove_shopping_cart),
            ],
          ),
          const SizedBox(height: 24),
          _section('Embudo'),
          _funnelRow('Visitaron la página', visits, visits),
          _funnelRow('Agregaron al carrito', cartSessions.length, visits),
          _funnelRow('Fueron a pagar', checkoutSessions.length, visits),
          _funnelRow('Compraron', buySessions.length, visits),
          if (_branch != 'Todas')
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('Las visitas son de todas las sucursales (el cliente elige sucursal después de entrar).',
                  style: TextStyle(fontSize: 12, color: _grey)),
            ),
          const SizedBox(height: 24),
          _section('Por día'),
          _dailyTable(days.reversed.toList(), perDay),
          const SizedBox(height: 24),
          _section('Lo que más agregan al carrito'),
          if (topProducts.isEmpty)
            const Text('Sin datos todavía.', style: TextStyle(color: _grey))
          else
            ...topProducts.take(10).map((e) => _funnelRow(e.key, e.value, topProducts.first.value)),
        ],
      ),
    );
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: _brown)),
      );

  Widget _kpi(String label, String value, IconData icon) {
    return Container(
      width: 180,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cream,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5DCC4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 18, color: _orange),
            const SizedBox(width: 6),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12, color: _grey))),
          ]),
          const SizedBox(height: 8),
          Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: _brown)),
        ],
      ),
    );
  }

  Widget _funnelRow(String label, int value, int max) {
    final frac = max == 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 190, child: Text(label, style: const TextStyle(color: _brown), overflow: TextOverflow.ellipsis)),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: frac.toDouble(),
                minHeight: 16,
                backgroundColor: const Color(0xFFF1E8D2),
                color: _orange,
              ),
            ),
          ),
          SizedBox(
            width: 56,
            child: Text('$value', textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.bold, color: _brown)),
          ),
        ],
      ),
    );
  }

  Widget _dailyTable(List<DateTime> days, Map<String, List<num>> perDay) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowColor: WidgetStateProperty.all(_cream),
        columns: const [
          DataColumn(label: Text('Día')),
          DataColumn(label: Text('Visitas'), numeric: true),
          DataColumn(label: Text('Pedidos'), numeric: true),
          DataColumn(label: Text('Ventas'), numeric: true),
        ],
        rows: days.map((d) {
          final v = perDay[_dayKey(d)] ?? [0, 0, 0];
          return DataRow(cells: [
            DataCell(Text('${_dows[d.weekday - 1]} ${d.day}/${d.month}')),
            DataCell(Text('${v[0]}')),
            DataCell(Text('${v[1]}')),
            DataCell(Text(_money(v[2]))),
          ]);
        }).toList(),
      ),
    );
  }
}
