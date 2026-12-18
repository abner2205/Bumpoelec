import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const BumpoelecApp());
}

/// Raíz inicial de la aplicación móvil Bumpoelec.
class BumpoelecApp extends StatelessWidget {
  const BumpoelecApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bumpoelec',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0D47A1)),
        useMaterial3: true,
      ),
      home: const _BootstrapHome(),
    );
  }
}

class _BootstrapHome extends StatelessWidget {
  const _BootstrapHome();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bumpoelec'),
      ),
      body: const Center(
        child: Text('Bumpoelec — Base Móvil'),
      ),
    );
  }
}
