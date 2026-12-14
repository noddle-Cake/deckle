import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    final builder = CBuilder.library(
      name: 'scan_engine',
      assetName: 'src/bindings.dart',
      sources: ['src/scan_engine.c'],
      std: 'c11',
      libraries: ['m'],
    );
    await builder.run(
      input: input,
      output: output,
      logger: Logger('')
        ..level = Level.WARNING
        // ignore: avoid_print
        ..onRecord.listen((record) => print(record.message)),
    );
  });
}
