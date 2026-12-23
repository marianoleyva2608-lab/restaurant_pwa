import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../providers/cart_provider.dart';
import '../globals.dart';
import '../services/business_hours.dart';
import '../services/clip_service.dart';
import '../widgets/clip_brick_widget.dart';
import '../utils/meta_pixel.dart';

class ClientCheckoutView extends StatefulWidget {
  final String orderType;
  final String? tableId;
  final String? tableNumber;
  final String? customerName;

  const ClientCheckoutView({
    super.key,
    required this.orderType,
    this.tableId,
    this.tableNumber,
    this.customerName,
  });

  @override
  State<ClientCheckoutView> createState() => _ClientCheckoutViewState();
}

class _ClientCheckoutViewState extends State<ClientCheckoutView> {
  final _supabase = Supabase.instance.client;
  bool _isSubmitting = false;
  bool _clipDialogOpen = false;
  // Paso 1: revisar el carrito. Paso 2: datos y pago con tarjeta.
  bool _showPayment = false;
  final String _paymentMethod = 'Clip'; // único método disponible
  final _addressController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  // Cupón de descuento (una vez por teléfono). Aplica solo a los platillos,
  // no al Envío FLASH.
  final _couponController = TextEditingController();
  String? _couponCode;
  double _couponPct = 0;
  String? _couponPhone;
  bool _couponChecking = false;

  // Descuento de primer pedido: se aplica solo cuando el teléfono no tiene
  // pedidos anteriores. El % y si está activo se controlan desde el cupón
  // PRIMERPEDIDO en "Cupones de Descuento". No se acumula con otro cupón:
  // se usa el mayor.
  static const String kPrimerPedidoCode = 'PRIMERPEDIDO';
  double _firstOrderPct = 0;
  String? _firstOrderPhone; // teléfono que calificó
  String? _firstOrderCheckedPhone; // último teléfono revisado

  String get _phoneDigits => _phoneController.text.replaceAll(RegExp(r'\D'), '');

  bool get _useFirstOrder =>
      _firstOrderPct > 0 && _firstOrderPct >= (_couponCode != null ? _couponPct : 0);

  double get _discountPct =>
      _useFirstOrder ? _firstOrderPct : (_couponCode != null ? _couponPct : 0);

  double _couponDiscount(CartProvider cart) {
    final pct = _discountPct;
    if (pct <= 0) return 0;
    final food = cart.totalAmount - cart.deliveryFee;
    return double.parse((food * pct / 100).toStringAsFixed(2));
  }

  /// Revisa si el teléfono es de un cliente nuevo (sin pedidos anteriores ni
  /// descuento de primer pedido ya usado).
  Future<void> _checkFirstOrder({bool force = false}) async {
    final phone = _phoneDigits;
    if (phone.length != 10) {
      _firstOrderCheckedPhone = null;
      if (_firstOrderPct > 0 && mounted) {
        setState(() {
          _firstOrderPct = 0;
          _firstOrderPhone = null;
        });
      }
      return;
    }
    if (!force && phone == _firstOrderCheckedPhone) return;
    _firstOrderCheckedPhone = phone;
    final wasApplied = _firstOrderPct > 0 && _firstOrderPhone == phone;
    double pct = 0;
    try {
      final promo = await _supabase
          .from('promo_codes')
          .select('percent, active, expires_at')
          .eq('code', kPrimerPedidoCode)
          .maybeSingle();
      final exp = DateTime.tryParse(promo?['expires_at']?.toString() ?? '');
      if (promo != null &&
          promo['active'] == true &&
          (exp == null || exp.isAfter(DateTime.now()))) {
        final used = await _supabase
            .from('promo_redemptions')
            .select('id')
            .eq('code', kPrimerPedidoCode)
            .eq('phone', phone)
            .maybeSingle();
        final prev = await _supabase
            .from('orders')
            .select('id')
            .ilike('customer_name', '%TEL: $phone%')
            .neq('status', 'cancelled')
            .limit(1);
        if (used == null && (prev as List).isEmpty) {
          pct = (promo['percent'] as num).toDouble();
        }
      }
    } catch (e) {
      debugPrint('No se pudo revisar primer pedido: $e');
      _firstOrderCheckedPhone = null; // reintentar después
    }
    if (!mounted || _phoneDigits != phone) return;
    setState(() {
      _firstOrderPct = pct;
      _firstOrderPhone = pct > 0 ? phone : null;
    });
    if (pct > 0 && !wasApplied) {
      _snack('¡Es tu primer pedido! Tienes ${pct.toStringAsFixed(0)}% de descuento',
          Colors.green);
    }
  }

  double _totalConCupon(CartProvider cart) =>
      cart.totalAmount - _couponDiscount(cart);

  void _snack(String t, [Color c = Colors.red]) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(t), backgroundColor: c));
  }

  Future<void> _applyCoupon() async {
    final code = _couponController.text.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
    final phone = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    if (code.isEmpty) return;
    if (code == kPrimerPedidoCode) {
      _snack('El descuento de primer pedido se aplica solo con tu teléfono');
      return;
    }
    if (phone.length != 10) {
      _snack('Primero escribe tu teléfono a 10 dígitos');
      return;
    }
    setState(() => _couponChecking = true);
    try {
      final promo = await _supabase
          .from('promo_codes')
          .select('code, percent, active, expires_at')
          .eq('code', code)
          .maybeSingle();
      final exp = DateTime.tryParse(promo?['expires_at']?.toString() ?? '');
      if (promo == null) {
        _snack('Ese cupón no existe');
      } else if (promo['active'] != true || (exp != null && exp.isBefore(DateTime.now()))) {
        _snack('Ese cupón ya no está vigente');
      } else {
        final used = await _supabase
            .from('promo_redemptions')
            .select('id')
            .eq('code', code)
            .eq('phone', phone)
            .maybeSingle();
        if (used != null) {
          _snack('Este teléfono ya usó el cupón $code');
        } else if (mounted) {
          setState(() {
            _couponCode = code;
            _couponPct = (promo['percent'] as num).toDouble();
            _couponPhone = phone;
          });
          _snack('Cupón aplicado: ${_couponPct.toStringAsFixed(0)}% de descuento', Colors.green);
        }
      }
    } catch (e) {
      _snack('No se pudo validar el cupón');
    } finally {
      if (mounted) setState(() => _couponChecking = false);
    }
  }

  void _removeCoupon() => setState(() {
        _couponCode = null;
        _couponPct = 0;
        _couponPhone = null;
      });
  // La cuota de envío ahora vive como CartItem dentro del CartProvider
  // (id = CartProvider.deliveryFeeId), por lo que el subtotal/total ya
  // la incluyen automáticamente. No se suma aparte.

  @override
  void initState() {
    super.initState();
    if (widget.orderType == 'delivery' || widget.orderType == 'takeout') {
      _phoneController.addListener(_checkFirstOrder);
      _loadSavedDeliveryInfo();
    }
  }

  @override
  void dispose() {
    _phoneController.removeListener(_checkFirstOrder);
    _addressController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _couponController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedDeliveryInfo() async {
    final prefs = await SharedPreferences.getInstance();
    final savedAddress = prefs.getString('delivery_address') ?? '';
    final savedPhone = prefs.getString('delivery_phone') ?? '';
    if (savedAddress.isNotEmpty && _addressController.text.trim().isEmpty) {
      _addressController.text = savedAddress;
    }
    if (savedPhone.isNotEmpty && _phoneController.text.trim().isEmpty) {
      _phoneController.text = savedPhone;
    }
  }

  bool _isValidEmail(String s) {
    final r = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    return r.hasMatch(s.trim());
  }

  /// Flujo de Checkout Redireccionado de Clip:
  /// 1. Crea un Payment Link en la edge function
  /// 2. Abre el link en una nueva pestaña
  /// 3. Muestra un diálogo esperando que el usuario complete el pago
  /// 4. Cuando confirma, crea la orden y manda el ticket
  /// Pago con Clip usando el SDK de Checkout Transparente (JS embebido).
  /// El cliente captura la tarjeta dentro de la app, el SDK la tokeniza, y
  /// el token se manda al edge function para cobrar vía /payments.
  Future<void> _payWithClip(CartProvider cart) async {
    final email = _emailController.text.trim();
    if (!_isValidEmail(email)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ingresa un correo válido para recibir el ticket')));
      return;
    }
    // El envío ya viene incluido como CartItem (si aplica) — el total es el subtotal del cart.
    final double finalTotal = _totalConCupon(cart);
    final items = cart.items.values
        .map((it) => {
              // El envío (Envío FLASH) se incluye como un renglón más del
              // ticket por correo; los platillos llevan su detalle.
              'nombre': it.guisados.isEmpty ||
                      it.dish.id == CartProvider.deliveryFeeId
                  ? it.dish.name
                  : '${it.dish.name} (${it.guisados.join(', ')})',
              'precio': it.dish.price,
              'cantidad': it.quantity,
            })
        .toList();

    setState(() => _clipDialogOpen = true);
    ClipResult? result;
    String? errorMsg;
    bool dismissed = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            backgroundColor: const Color(0xFFFAF1DE),
            title: const Text('Pago con tarjeta',
                style: TextStyle(color: Color(0xFF3D2E1A))),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Total: \$${finalTotal.toStringAsFixed(2)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFFFAF1DE))),
                  const SizedBox(height: 12),
                  ClipBrickWidget(
                    amount: finalTotal,
                    onSubmit: (data) async {
                      final token = data['token_id']?.toString() ?? '';
                      if (token.isEmpty) {
                        ClipBrickWidget.hideLoading();
                        setDialogState(() {
                          errorMsg = 'No se recibió token de la tarjeta';
                        });
                        return;
                      }
                      // Procesar pago contra /payments vía edge function.
                      try {
                        result = await ClipService.procesarPago(
                          token: token,
                          amount: finalTotal,
                          email: email,
                          items: items,
                        );
                      } catch (e) {
                        result = ClipResult(
                            approved: false, errorMessage: e.toString());
                      }
                      // 3D Secure: el banco pide verificar la compra.
                      // Mostramos su página y esperamos el resultado final.
                      final r = result;
                      if (r != null &&
                          r.status == 'pending' &&
                          (r.threeDsUrl ?? '').isNotEmpty &&
                          (r.paymentId ?? '').isNotEmpty) {
                        setDialogState(() {
                          errorMsg = 'Completa la verificación de tu banco…';
                        });
                        ClipBrickWidget.show3DS(r.threeDsUrl!);
                        String? st = 'pending';
                        for (var i = 0; i < 100 && st == 'pending'; i++) {
                          await Future.delayed(const Duration(seconds: 3));
                          st = await ClipService.paymentStatus(
                                  paymentId: r.paymentId!) ??
                              'pending';
                        }
                        ClipBrickWidget.hide3DS();
                        result = ClipResult(
                          approved: st == 'approved',
                          paymentId: r.paymentId,
                          status: st,
                          errorMessage: st == 'approved'
                              ? null
                              : (st == 'pending'
                                  ? 'No se completó la verificación del banco'
                                  : 'Pago $st por el banco'),
                        );
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    onError: (err) {
                      ClipBrickWidget.hideLoading();
                      setDialogState(() {
                        errorMsg = err;
                      });
                    },
                  ),
                  if (errorMsg != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline,
                              color: Colors.redAccent, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(errorMsg!,
                                style: const TextStyle(
                                    color: Color(0xFFFAF1DE), fontSize: 13)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  dismissed = true;
                  Navigator.pop(ctx);
                },
                child: const Text('Cancelar',
                    style: TextStyle(color: Color(0xFFA08F70))),
              ),
            ],
          ),
        );
      },
    );

    if (mounted) setState(() => _clipDialogOpen = false);

    if (dismissed || result == null) {
      ClipBrickWidget.hideLoading();
      return;
    }
    if (!result!.approved) {
      ClipBrickWidget.hideLoading();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Pago rechazado: ${result!.errorMessage ?? result!.detail ?? "Inténtalo de nuevo"}'),
          backgroundColor: Colors.red,
        ));
      }
      return;
    }

    // Pago aprobado → crear orden + mandar ticket.
    final paymentId = result!.paymentId ?? 'CLIP-${DateTime.now().millisecondsSinceEpoch}';
    await _createOrderAndNotify(
      cart: cart,
      finalTotal: finalTotal,
      paymentMethodForDb: 'clip',
      onAfterCreate: () async {
        try {
          await ClipService.enviarTicket(
            email: email,
            paymentId: paymentId,
            total: finalTotal,
            items: items,
          );
        } catch (_) {}
      },
    );
  }

  Future<void> _submitOrder(CartProvider cart) async {
    if (cart.items.isEmpty) return;
    if (!isOpenNow()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ya cerramos. Recibimos pedidos $kHorarioTexto.'),
          backgroundColor: Colors.red));
      return;
    }
    if (widget.orderType == 'delivery' && _addressController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Por favor, ingresa tu dirección de entrega')));
      return;
    }
    if ((widget.orderType == 'takeout' || widget.orderType == 'delivery') &&
        _phoneController.text.replaceAll(RegExp(r'\D'), '').length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ingresa tu teléfono a 10 dígitos para avisarte de tu pedido')));
      return;
    }
    if (_couponCode != null &&
        _phoneController.text.replaceAll(RegExp(r'\D'), '') != _couponPhone) {
      _removeCoupon();
      _snack('Cambiaste el teléfono: vuelve a aplicar el cupón');
      return;
    }
    // Volver a confirmar el primer pedido justo antes de cobrar (por si el
    // teléfono cambió o ya pidió desde otro dispositivo).
    if (widget.orderType == 'delivery' || widget.orderType == 'takeout') {
      await _checkFirstOrder(force: true);
      if (!mounted) return;
    }
    if (_paymentMethod == 'Clip') {
      await _payWithClip(cart);
      return;
    }

    // El envío ya viene incluido como CartItem (si aplica) — el total es el subtotal del cart.
    final double finalTotal = _totalConCupon(cart);
    final String? paymentMethodForDb =
        _paymentMethod == 'Tarjeta' ? 'card' : null;
    await _createOrderAndNotify(
      cart: cart,
      finalTotal: finalTotal,
      paymentMethodForDb: paymentMethodForDb,
    );
  }

  /// Construye la URL pública del ticket virtual para el QR.
  /// Formato: `<origin>/#/ticket/<orderId>` (hash routing de Flutter web).
  /// En dev (mobile/desktop) usa un placeholder para que el QR no falle.
  String _buildTicketUrl(String orderId) {
    if (kIsWeb) {
      final origin = Uri.base.origin;
      return '$origin/#/ticket/$orderId';
    }
    return 'https://gorditasmh.com/#/ticket/$orderId';
  }

  /// Crea la orden y muestra el diálogo de éxito.
  /// [onAfterCreate] se ejecuta después de crear la orden (ej. enviar ticket).
  Future<void> _createOrderAndNotify({
    required CartProvider cart,
    required double finalTotal,
    String? paymentMethodForDb,
    Future<void> Function()? onAfterCreate,
  }) async {
    setState(() => _isSubmitting = true);

    try {
      // Create a combined name to store the payment method, address and phone
      String combinedCustomerName = widget.customerName ?? 'Cliente';
      combinedCustomerName += ' (Pago: $_paymentMethod)';
      if (widget.orderType == 'delivery') {
        combinedCustomerName += ' - DIR: ${_addressController.text.trim()}';
        final phone = _phoneController.text.replaceAll(RegExp(r'\D'), '');
        if (phone.isNotEmpty) {
          combinedCustomerName += ' - TEL: $phone';
        }
        // Persistir los datos para próximas órdenes (por si se editaron aquí)
        SharedPreferences.getInstance().then((prefs) {
          prefs.setString('delivery_address', _addressController.text.trim());
          prefs.setString('delivery_phone', phone);
        });
      } else if (widget.orderType == 'takeout') {
        final phone = _phoneController.text.replaceAll(RegExp(r'\D'), '');
        if (phone.isNotEmpty) {
          combinedCustomerName += ' - TEL: $phone';
        }
        SharedPreferences.getInstance()
            .then((prefs) => prefs.setString('delivery_phone', phone));
      }

      String orderId;

      if (widget.tableId != null) {
        final existingOrder = await _supabase
            .from('orders')
            .select('id, total_amount')
            .eq('table_id', widget.tableId as Object)
            .eq('status', 'pending')
            .maybeSingle();

        if (existingOrder != null) {
          orderId = existingOrder['id'] as String;
          final newTotal = (existingOrder['total_amount'] as num).toDouble() + cart.totalAmount;
          final updateData = <String, dynamic>{
            'total_amount': newTotal,
            'customer_name': combinedCustomerName,
          };
          if (paymentMethodForDb != null) {
            updateData['payment_method'] = paymentMethodForDb;
          }
          await _supabase.from('orders').update(updateData).eq('id', orderId);
        } else {
          // Obtener el branch_name desde la mesa para que la cocina filtre correctamente
          String? branchFromTable;
          try {
            final tableRow = await _supabase
                .from('restaurant_tables')
                .select('branch_name')
                .eq('id', widget.tableId as Object)
                .maybeSingle();
            branchFromTable = tableRow?['branch_name'] as String?;
          } catch (_) {}
          final orderResponse = await _supabase.from('orders').insert({
            'table_id': widget.tableId,
            'branch_name': branchFromTable ?? Globals.currentBranch,
            'waiter_id': null,
            'status': 'pending',
            'total_amount': finalTotal,
            'order_type': widget.orderType,
            'customer_name': combinedCustomerName,
            if (paymentMethodForDb != null) 'payment_method': paymentMethodForDb,
          }).select().single();
          orderId = orderResponse['id'] as String;
        }
      } else {
        // Takeout/Delivery
        final orderResponse = await _supabase.from('orders').insert({
          'table_id': null, 'branch_name': Globals.currentBranch,
          'waiter_id': null,
          'status': 'pending',
          'total_amount': finalTotal,
          'order_type': widget.orderType,
          'customer_name': combinedCustomerName,
          if (paymentMethodForDb != null) 'payment_method': paymentMethodForDb,
        }).select().single();
        orderId = orderResponse['id'] as String;
      }

      // Cupón: total_amount queda con el precio completo (como en caja) y el
      // descuento aparte; lo cobrado con Clip va en amount_card.
      if (_discountPct > 0) {
        final desc = _couponDiscount(cart);
        final first = _useFirstOrder;
        final code = first ? kPrimerPedidoCode : _couponCode;
        final phone = first ? _firstOrderPhone : _couponPhone;
        try {
          await _supabase.from('orders').update({
            'total_amount': cart.totalAmount,
            'discount_percent': _discountPct,
            'discount_amount': desc,
            'discount_reason': first
                ? 'Primer pedido · tel $phone'
                : 'Cupón $code · tel $phone',
            if (paymentMethodForDb == 'clip') 'amount_card': finalTotal,
          }).eq('id', orderId);
          await _supabase.from('promo_redemptions').insert({
            'code': code,
            'phone': phone,
            'order_id': orderId,
            'branch_name': Globals.currentBranch,
          });
        } catch (e) {
          debugPrint('No se pudo registrar el cupón: $e');
        }
      }

      final orderItems = cart.items.values.map((item) {
        final isDeliveryFee = item.dish.id == CartProvider.deliveryFeeId;
        return {
          'order_id': orderId,
          // El envío no es un platillo real → dish_id: null (la columna lo permite).
          'dish_id': isDeliveryFee ? null : item.dish.id,
          'quantity': item.quantity,
          'price_at_time': item.dish.price,
          // El envío se marca como listo: la cocina no lo prepara.
          'status': isDeliveryFee ? 'ready' : 'pending',
          // Guisados / sabor / opciones (con queso, tamaño, etc.) igual que
          // en la tablet del mesero, para que salgan en la comanda y en el
          // ticket. El envío guarda la etiqueta "Envío FLASH".
          'guisados_selected': isDeliveryFee
              ? jsonEncode(['Envío FLASH'])
              : (item.guisados.isNotEmpty ? jsonEncode(item.guisados) : null),
          'client_label': item.clientLabel,
        };
      }).toList();

      await _supabase.from('order_items').insert(orderItems);

      // Pedido ya PAGADO con Clip → se manda a cocina de una vez (sin esperar
      // aprobación del mesero). El print-worker solo imprime órdenes con
      // sent_to_kitchen_at; se marca DESPUÉS de insertar los items para que
      // el realtime UPDATE ya los encuentre. También se asigna folio del día
      // (mismo criterio que order_summary.dart).
      if (paymentMethodForDb == 'clip') {
        try {
          final now = DateTime.now();
          final todayStart =
              DateTime(now.year, now.month, now.day).toIso8601String();
          final ord = await _supabase
              .from('orders')
              .select('branch_name, daily_folio')
              .eq('id', orderId)
              .maybeSingle();
          final branch =
              (ord?['branch_name'] as String?) ?? Globals.currentBranch;
          final countRes = await _supabase
              .from('orders')
              .select('id')
              .eq('branch_name', branch)
              .gte('created_at', todayStart);
          await _supabase.from('orders').update({
            if (ord?['daily_folio'] == null)
              'daily_folio': (countRes as List).length,
            'sent_to_kitchen_at': DateTime.now().toUtc().toIso8601String(),
          }).eq('id', orderId);
        } catch (e) {
          debugPrint('No se pudo mandar a cocina la orden $orderId: $e');
        }
      }

      if (widget.tableId != null) {
        await _supabase.from('restaurant_tables').update({'status': 'occupied'}).eq('id', widget.tableId as Object);
      }

      if (onAfterCreate != null) await onAfterCreate();

      if (mounted) {
        // Orden enviada → limpiamos TODO incluyendo el envío.
        // Pixel de Meta: compra confirmada (antes de limpiar el carrito).
        metaPixelTrack('Purchase', {
          'value': finalTotal,
          'currency': 'MXN',
          'num_items': cart.items.length,
          'order_id': orderId,
        });
        cart.clearCart(keepDeliveryFee: false);

        final ticketUrl = _buildTicketUrl(orderId);
        // ignore: unused_local_variable
        final subtitle = widget.orderType == 'dine_in'
            ? 'Tu orden para la mesa ${widget.tableNumber} ha sido enviada a producción.\n\nMétodo de pago: $_paymentMethod.'
            : widget.orderType == 'delivery'
                ? 'Tu pedido a domicilio está en camino de preparación.\n\nTotal a pagar (con envío): \$${finalTotal.toStringAsFixed(2)}.'
                : 'Tu pedido To Go está en producción.\n\nMétodo de pago: $_paymentMethod.\nTotal a pagar: \$${finalTotal.toStringAsFixed(2)}';

        // Al terminar de cobrar: quitar el círculo de carga y mostrar solo
        // el QR del ticket.
        ClipBrickWidget.hideLoading();
        await showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('¡Pago aprobado!',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Tu ticket',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: QrImageView(
                      data: ticketUrl,
                      version: QrVersions.auto,
                      size: 240,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    ticketUrl,
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                },
                child: const Text('Terminar'),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      ClipBrickWidget.hideLoading();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error al procesar la orden: $e')));
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = context.watch<CartProvider>();
    // Con su clave: el carrito se indexa por platillo + cliente + guisados,
    // no por dish.id, y los botones − / + necesitan esa clave.
    final items = cart.items.entries.toList();
    // El envío ya es un CartItem dentro del cart — no se suma aparte.
    final double deliveryFee = cart.deliveryFee;
    final double subtotalSinEnvio = cart.totalAmount - deliveryFee;
    final double finalTotal = _totalConCupon(cart);
    final screenWidth = MediaQuery.of(context).size.width;
    final isMobile = screenWidth < 600;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text(_showPayment ? 'Pago' : 'Tu carrito'),
        leading: null,
        automaticallyImplyLeading: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          )
        ],
      ),
      body: items.isEmpty
          ? const Center(child: Text('No hay artículos en tu pedido.', style: TextStyle(color: Colors.grey)))
          // Todo se desplaza junto: primero la lista COMPLETA de lo que el
          // cliente se lleva (para revisarla) y abajo los datos y el pago.
          : ListView(
              children: [
                if (!_showPayment) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                  child: Text(
                    'Revisa tu pedido (${cart.itemCount} ${cart.itemCount == 1 ? 'producto' : 'productos'})',
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF3D2E1A)),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.zero,
                  child: ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final itemKey = items[index].key;
                      final item = items[index].value;
                      final isDeliveryFee =
                          item.dish.id == CartProvider.deliveryFeeId;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          leading: isDeliveryFee
                              ? Container(
                                  width: 50,
                                  height: 50,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFFF6D00)
                                        .withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Icon(Icons.delivery_dining,
                                      color: Color(0xFFFF6D00), size: 28),
                                )
                              : ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.network(item.dish.imageUrl,
                                      width: 50, height: 50, fit: BoxFit.cover),
                                ),
                          title: Text(item.dish.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          // Detalle de lo que se lleva: guisados, sabor,
                          // tamaño, extras… para que el cliente lo revise.
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!isDeliveryFee && item.guisados.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2, bottom: 2),
                                  child: Text(
                                    item.guisados.join(' · '),
                                    style: const TextStyle(
                                        fontSize: 13, color: Color(0xFF3D2E1A)),
                                  ),
                                ),
                              Text(isDeliveryFee
                                  ? '\$${item.dish.price.toStringAsFixed(2)}'
                                  : '\$${item.dish.price.toStringAsFixed(2)} c/u · Subtotal \$${(item.dish.price * item.quantity).toStringAsFixed(2)}'),
                            ],
                          ),
                          trailing: isDeliveryFee
                              ? null
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent),
                                      onPressed: () => cart.decrementQuantity(itemKey),
                                    ),
                                    Text('${item.quantity}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                    IconButton(
                                      icon: const Icon(Icons.add_circle_outline, color: Colors.green),
                                      onPressed: () => cart.incrementQuantity(itemKey),
                                    ),
                                  ],
                                ),
                        ),
                      );
                    },
                  ),
                ),
                // Total + botón para pasar al pago
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Total:',
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFFF6D00))),
                          Text('\$${cart.totalAmount.toStringAsFixed(2)}',
                              style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFFF6D00))),
                        ],
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () {
                          metaPixelTrack('InitiateCheckout', {
                            'value': _totalConCupon(cart),
                            'currency': 'MXN',
                            'num_items': cart.items.length,
                          });
                          setState(() => _showPayment = true);
                        },
                        icon: const Icon(Icons.arrow_forward),
                        label: const Text('Continuar al pago',
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size.fromHeight(56),
                          backgroundColor: const Color(0xFFFC4C02),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Seguir agregando productos'),
                      ),
                    ],
                  ),
                ),
                ],
                if (_showPayment)
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFAF1DE), // Slate-800
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10, offset: Offset(0, -5))],
                  ),
                  child: SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => setState(() => _showPayment = false),
                            icon: const Icon(Icons.arrow_back),
                            label: Text('Regresar al carrito (${cart.itemCount})'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (widget.orderType == 'delivery') ...[
                          const Text('Dirección de Envío:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _addressController,
                            decoration: InputDecoration(
                              hintText: 'Ej. Calle 5 de Mayo #123, Col. Centro',
                              prefixIcon: const Icon(Icons.location_on),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (widget.orderType == 'delivery' || widget.orderType == 'takeout') ...[
                          TextField(
                            controller: _phoneController,
                            keyboardType: TextInputType.phone,
                            decoration: InputDecoration(
                              labelText: 'Teléfono (obligatorio)',
                              hintText: '10 dígitos',
                              prefixIcon: const Icon(Icons.phone),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (_firstOrderPct > 0) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.green.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.green.withValues(alpha: 0.5)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.celebration, color: Colors.green),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                        '¡Primer pedido! ${_firstOrderPct.toStringAsFixed(0)}% de descuento en tus platillos',
                                        style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF3D2E1A))),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          if (_couponCode == null)
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _couponController,
                                    textCapitalization: TextCapitalization.characters,
                                    decoration: InputDecoration(
                                      labelText: '¿Tienes un cupón?',
                                      hintText: 'Escribe la palabra',
                                      prefixIcon: const Icon(Icons.local_offer),
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                                    ),
                                    onSubmitted: (_) => _applyCoupon(),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  onPressed: _couponChecking ? null : _applyCoupon,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFFFF6D00),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                                  ),
                                  child: _couponChecking
                                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                      : const Text('Aplicar'),
                                ),
                              ],
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: Colors.green.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.green.withValues(alpha: 0.5)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.check_circle, color: Colors.green),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(_useFirstOrder
                                        ? 'Cupón $_couponCode: no se acumula con el descuento de primer pedido'
                                        : 'Cupón $_couponCode: ${_couponPct.toStringAsFixed(0)}% de descuento',
                                        style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF3D2E1A))),
                                  ),
                                  IconButton(
                                    tooltip: 'Quitar cupón',
                                    icon: const Icon(Icons.close, color: Colors.grey),
                                    onPressed: _removeCoupon,
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 24),
                        ],
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Subtotal:', style: TextStyle(color: Colors.grey)),
                            Text('\$${subtotalSinEnvio.toStringAsFixed(2)}', style: const TextStyle(color: Color(0xFF3D2E1A))),
                          ],
                        ),
                        if (deliveryFee > 0) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Envío FLASH:', style: TextStyle(color: Colors.grey)),
                              Text('\$${deliveryFee.toStringAsFixed(2)}', style: const TextStyle(color: Color(0xFFFF6D00), fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ],
                        if (_discountPct > 0) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                  _useFirstOrder
                                      ? 'Descuento (Primer pedido ${_discountPct.toStringAsFixed(0)}%):'
                                      : 'Descuento ($_couponCode ${_discountPct.toStringAsFixed(0)}%):',
                                  style: const TextStyle(color: Colors.green)),
                              Text('-\$${_couponDiscount(cart).toStringAsFixed(2)}', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ],
                        const Divider(height: 32, color: Colors.grey),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('Total a Pagar:', style: TextStyle(fontSize: isMobile ? 15 : 18, fontWeight: FontWeight.bold, color: Color(0xFFFF6D00))),
                            Text(
                              '\$${finalTotal.toStringAsFixed(2)}',
                              style: TextStyle(
                                fontSize: isMobile ? 20 : 24,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Text('Método de Pago:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: isMobile ? 14 : 16)),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFC4C02).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFFC4C02), width: 1.5),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.contactless, color: Color(0xFFFC4C02), size: 26),
                              SizedBox(width: 12),
                              Text('Pago con tarjeta',
                                  style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFFFC4C02))),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: 'Correo para recibir el ticket',
                            prefixIcon: Icon(Icons.email_outlined),
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 24),
                        if (!_clipDialogOpen) ...[
                          ElevatedButton.icon(
                            onPressed: _isSubmitting ? null : () => _submitOrder(cart),
                            icon: _isSubmitting
                                ? const SizedBox(height: 22, width: 22, child: CircularProgressIndicator(color: Color(0xFFFAF1DE), strokeWidth: 2))
                                : const Icon(Icons.contactless, color: Color(0xFFFAF1DE)),
                            label: Text(
                              _isSubmitting ? 'Procesando...' : 'Pagar con tarjeta',
                              style: TextStyle(fontSize: isMobile ? 16 : 18, fontWeight: FontWeight.bold, color: Color(0xFFFFFFFF)),
                            ),
                            style: ElevatedButton.styleFrom(
                              minimumSize: const Size.fromHeight(56),
                              backgroundColor: const Color(0xFFFC4C02),
                              foregroundColor: Color(0xFFFAF1DE),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  /// Simula un pago aprobado sin llamar a Clip — útil para probar el flujo
  /// de orden + cocina + ticket sin depender del SDK de pago.
  // ignore: unused_element
  Future<void> _simularPagoDemo(CartProvider cart) async {
    if (cart.items.isEmpty) return;
    if (widget.orderType == 'delivery' &&
        _addressController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Por favor, ingresa tu dirección de entrega')));
      return;
    }
    final email = _emailController.text.trim();
    // El envío ya viene incluido como CartItem (si aplica) — el total es el subtotal del cart.
    final double finalTotal = _totalConCupon(cart);
    final items = cart.items.values
        .map((it) => {
              // El envío (Envío FLASH) se incluye como un renglón más del
              // ticket por correo; los platillos llevan su detalle.
              'nombre': it.guisados.isEmpty ||
                      it.dish.id == CartProvider.deliveryFeeId
                  ? it.dish.name
                  : '${it.dish.name} (${it.guisados.join(', ')})',
              'precio': it.dish.price,
              'cantidad': it.quantity,
            })
        .toList();
    final fakePaymentId =
        'DEMO-CLIP-${DateTime.now().millisecondsSinceEpoch}';

    await _createOrderAndNotify(
      cart: cart,
      finalTotal: finalTotal,
      paymentMethodForDb: 'clip',
      onAfterCreate: () async {
        if (_isValidEmail(email)) {
          try {
            await ClipService.enviarTicket(
              email: email,
              paymentId: fakePaymentId,
              total: finalTotal,
              items: items,
            );
          } catch (_) {}
        }
      },
    );
  }
}
