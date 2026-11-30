// `flutter drive` entry point. The actual test lives in integration_test/.
import 'package:integration_test/integration_test.dart';

import '../integration_test/mediasoup_e2e.dart' as e2e;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  e2e.main();
}
