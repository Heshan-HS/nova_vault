@TestOn('windows')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:novavault_flutter/services/device_key_store.dart';
import 'package:novavault_flutter/services/vault_crypto.dart';

void main() {
  test('Windows locks the key for this account and notices a change', () async {
    final store = DeviceKeyStore.instance, key = randomBytes(32);
    final before = key.toList();
    final box = await store.lock(key, askUser: false);
    expect(key, before);
    expect(box, isNot(contains(base64Encode(key).substring(0, 20))));
    expect(await store.unlock(box, askUser: false), key);
    final bytes = base64Decode(box);
    bytes[bytes.length ~/ 2] ^= 1;
    await expectLater(
        store.unlock(base64Encode(bytes), askUser: false), throwsA(isA<DeviceKeyLost>()));
  });
}
