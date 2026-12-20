// One device install for all suites. Individual *_test.dart files remain runnable.
import 'controller_test.dart' as controller;
import 'sensor_editor_test.dart' as sensor;
import 'sqlite_test.dart' as sqlite;

void main() {
  controller.main();
  sqlite.main();
  sensor.main();
}
