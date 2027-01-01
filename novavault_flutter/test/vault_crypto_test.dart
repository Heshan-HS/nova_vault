import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novavault_flutter/services/vault_crypto.dart';

String hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

void main() {
  const content = [
    {'name': 'Sample bank', 'password': 'Tr0ub4dor&3'}
  ];
  late Uint8List key;
  late VaultHeader header;
  late String code;

  setUpAll(() async {
    key = randomBytes(32);
    final made = await newVault(key: key, id: newVaultId(), password: 'correct horse battery');
    header = made.header;
    code = made.code;
  });

  test('Argon2id gives the published answers', () async {
    final rfc = await Argon2id(parallelism: 4, memory: 32, iterations: 3, hashLength: 32).deriveKey(
      secretKey: SecretKey(List.filled(32, 1)),
      nonce: List.filled(16, 2),
      optionalSecret: List.filled(8, 3),
      associatedData: List.filled(12, 4),
    );
    expect(hex(await rfc.extractBytes()),
        '0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659');
    final phc = await Argon2id(parallelism: 1, memory: 65536, iterations: 2, hashLength: 32)
        .deriveKey(secretKey: SecretKey(utf8.encode('password')), nonce: utf8.encode('somesalt'));
    expect(hex(await phc.extractBytes()),
        '09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7');
  });

  test('the password and the code both open the vault, and nothing readable is in it', () async {
    final text = (await SealedVault.seal(header, key, content)).encode();
    for (final secret in ['Sample bank', 'Tr0ub4dor', 'correct horse', code, base64Encode(key)]) {
      expect(text, isNot(contains(secret)));
    }
    final read = SealedVault.decode(text);
    final watch = Stopwatch()..start();
    final byPassword = await read.header.unlock(SlotKind.password, ' correct horse battery ');
    // ignore: avoid_print
    print('one password try: ${watch.elapsedMilliseconds} ms');
    final byCode = await read.header.unlock(SlotKind.recovery, code.toLowerCase().replaceAll('-', ' '));
    expect(byPassword, key);
    expect(byCode, key);
    expect(await read.open(byCode), content);
  });

  test('a wrong password or code never opens it', () async {
    for (final t in [
      (SlotKind.password, 'correct horse batterz'),
      (SlotKind.password, ''),
      (SlotKind.recovery, RecoveryCode.create()),
      (SlotKind.recovery, 'ABCD'),
    ]) {
      await expectLater(header.unlock(t.$1, t.$2), throwsA(isA<CannotOpenVault>()));
    }
  });

  test('any change to the file is noticed', () async {
    final text = (await SealedVault.seal(header, key, content)).encode();
    Future<void> broken(void Function(Map<String, dynamic>) change) async {
      final j = jsonDecode(text) as Map<String, dynamic>;
      change(j);
      await expectLater(
          Future(() => SealedVault.decode(jsonEncode(j)).open(key)),
          throwsA(anyOf(isA<CannotOpenVault>(), isA<NotAVault>())));
    }

    await broken((j) => j['revision'] = 99);
    await broken((j) => j['id'] = 'other');
    await broken((j) => (j['slots'] as List).removeAt(0));
    await broken((j) => (j['slots'] as List)[0]['memory'] = 8192);
    await broken((j) => (j['slots'] as List)[0]['memory'] = 1 << 30);
    await broken((j) => j['data'] = '');
    await broken((j) {
      final d = base64Decode(j['data'] as String);
      d[20] ^= 1;
      j['data'] = base64Encode(d);
    });
  });

  test('the same items never look the same twice', () async {
    final seen = <String>{};
    for (var i = 0; i < 200; i++) {
      seen.add(base64Encode((await SealedVault.seal(header, key, content)).data.sublist(0, 12)));
    }
    expect(seen.length, 200);
  });

  test('another program can open it from the description alone', () async {
    final dir = Directory.systemTemp.createTempSync('nv');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/v.json')
      ..writeAsStringSync((await SealedVault.seal(header, key, content)).encode());
    final js = File('${dir.path}/open.cjs')..writeAsStringSync(r'''
const c=require('crypto'),fs=require('fs');const v=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
const open=(k,b,aad)=>{b=Buffer.from(b,'base64');const d=c.createDecipheriv('aes-256-gcm',k,b.subarray(0,12));
d.setAAD(Buffer.from(aad));d.setAuthTag(b.subarray(-16));return Buffer.concat([d.update(b.subarray(12,-16)),d.final()]);};
const s=v.slots.find(s=>s.kind==='recovery');
const k=Buffer.from(c.hkdfSync('sha256',process.argv[3].replace(/-/g,''),Buffer.from(s.salt,'base64'),'novavault recovery',32));
const key=open(k,s.box,`novavault|2|recovery|${v.id}`);const {data,...head}=v;
console.log(open(key,data,JSON.stringify(head)).toString());
''');
    final r = await Process.run('node', [js.path, file.path, code]);
    expect(r.stderr, isEmpty);
    expect(jsonDecode(r.stdout as String), content);
  }, skip: Process.runSync('where', ['node'], runInShell: true).exitCode != 0);
}
