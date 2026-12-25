import 'package:dbus/dbus.dart';
import 'package:test/test.dart';

import 'package:denial_flutter_sdk/src/services/mobile_network_service.dart';

void main() {
  test('parseDmailSimStates decodes a(yssysbb) and sorts by slot', () {
    final raw = DBusArray(DBusSignature('(yssysbb)'), [
      DBusStruct([
        DBusByte(2),
        DBusString('registered'),
        DBusString('4g'),
        DBusByte(65),
        DBusString('China Mobile'),
        DBusBoolean(false),
        DBusBoolean(true),
      ]),
      DBusStruct([
        DBusByte(1),
        DBusString('registered'),
        DBusString('5g'),
        DBusByte(80),
        DBusString('China Unicom'),
        DBusBoolean(false),
        DBusBoolean(true),
      ]),
    ]);
    final parsed = parseDmailSimStates(raw);
    expect(parsed.length, 2);
    expect(parsed[0].slot, 1);
    expect(parsed[0].state, 'registered');
    expect(parsed[0].technology, '5G');
    expect(parsed[0].signal, 80);
    expect(parsed[0].operatorName, 'China Unicom');
    expect(parsed[0].roaming, isFalse);
    expect(parsed[0].attached, isTrue);
    expect(parsed[1].slot, 2);
    expect(parsed[1].technology, '4G');
  });

  test('parseDmailSimStates tolerates missing or malformed values', () {
    expect(parseDmailSimStates(null), isEmpty);
    expect(parseDmailSimStates(const DBusString('bad')), isEmpty);
    final mixed = DBusArray(DBusSignature('v'), [
      DBusStruct([DBusByte(1)]),
      DBusStruct([
        DBusByte(2),
        DBusString('searching'),
        DBusString('none'),
        DBusByte(120),
        DBusString(''),
        DBusBoolean(true),
        DBusBoolean(false),
      ]),
    ]);
    final parsed = parseDmailSimStates(mixed);
    expect(parsed.length, 1);
    expect(parsed[0].slot, 2);
    expect(parsed[0].technology, '');
    expect(parsed[0].signal, 100);
    expect(parsed[0].isRegistered, isFalse);
  });
}
