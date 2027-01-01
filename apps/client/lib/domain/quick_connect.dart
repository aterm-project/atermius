import 'models.dart';
import '../console/local_console_contract.dart'
    show isLinuxSerialDevicePath;
import '../console/usb_serial_port_id.dart';
import '../l10n/l10n.dart';

enum QuickConnectKind { ssh, rdp, vnc, console, serial, telnet, adb }

class QuickConnectRequest {
  const QuickConnectRequest(
    this.kind, {
    this.address = '',
    this.username = '',
    this.port = 0,
    this.baudRate = 115200,
  });
  final QuickConnectKind kind;
  final String address, username;
  final int port, baudRate;
  bool get isConsole =>
      kind == QuickConnectKind.console || kind == QuickConnectKind.serial;
  HostProtocol get protocol => switch (kind) {
    QuickConnectKind.adb => HostProtocol.adb,
    QuickConnectKind.rdp => HostProtocol.rdp,
    QuickConnectKind.vnc => HostProtocol.vnc,
    QuickConnectKind.telnet => HostProtocol.telnet,
    _ => HostProtocol.ssh,
  };
  String get label => switch (kind) {
    QuickConnectKind.console => currentL10n.openLocalConsole,
    QuickConnectKind.serial => currentL10n.connectAddressBaudrateBaud8n1(
      address,
      baudRate,
    ),
    _ =>
      '${kind.name.toUpperCase()} ${username.isEmpty ? '' : '$username@'}${displayEndpoint(address, port)}',
  };
  /// Whether [host] is the saved Host this command reaches: same address,
  /// and the Host offers [protocol] (any of its protocols, not only the
  /// default) on [port] with [username] when one was typed.
  bool matches(HostRecord host) => matchingView(host) != null;

  /// [host] as its view for [protocol] when [matches]; null otherwise. Open
  /// this view so a multi-protocol Host connects with the typed protocol.
  HostRecord? matchingView(HostRecord host) {
    if (isConsole ||
        host.address.toLowerCase() != address.toLowerCase()) {
      return null;
    }
    final endpoint = host.endpointFor(protocol);
    if (endpoint == null ||
        endpoint.port != port ||
        (username.isNotEmpty && endpoint.username != username)) {
      return null;
    }
    return host.forProtocol(protocol);
  }
  HostRecord draft(String id) => HostRecord(
    id: id,
    name: address,
    address: address,
    username: username,
    port: port,
    protocol: protocol,
  ).copyWithLegacySsh(false);

  /// A small connection grammar, never a shell command. Unknown plain text
  /// remains a search query; recognized commands with errors explain syntax.
  static QuickConnectRequest? parse(String input) {
    final words = input.trim().split(RegExp(r'\s+'));
    final verb = words.first.toLowerCase();
    if (!const [
      'ssh',
      'rdp',
      'vnc',
      'console',
      'tty',
      'telnet',
      'adb',
    ].contains(verb)) {
      return null;
    }
    if (verb == 'console' && words.length == 1)
      return const QuickConnectRequest(QuickConnectKind.console);
    if (verb == 'console' || verb == 'tty') {
      var args = words.skip(1).toList();
      if (args.isNotEmpty && args.first.toLowerCase() == 'tty')
        args = args.skip(1).toList();
      if (args.isEmpty) {
        throw FormatException(currentL10n.serialFormatConsoleTtyCom3B);
      }
      final rawDevice = args.removeAt(0).replaceFirst(RegExp(r'^@'), '');
      final String device;
      if (UsbSerialPortId.claims(rawDevice)) {
        // Android USB adapter: canonical id, serial number keeps its case.
        device =
            UsbSerialPortId.tryParse(rawDevice)?.toString() ??
            (throw FormatException(currentL10n.enterAValidSerialPortFor));
      } else {
        final posixDevice =
            (RegExp(r'^/dev/(?:cu|tty)\.[A-Za-z0-9._-]+$').hasMatch(rawDevice) ||
                isLinuxSerialDevicePath(rawDevice)) &&
            !rawDevice.contains('..');
        device = posixDevice ? rawDevice : rawDevice.toUpperCase();
        if (!posixDevice && !RegExp(r'^COM[1-9][0-9]{0,3}$').hasMatch(device)) {
          throw FormatException(currentL10n.enterAValidSerialPortFor);
        }
      }
      var baud = 115200;
      if (args.isNotEmpty) {
        if (args.length != 2 || !const ['-b', '--baud'].contains(args[0])) {
          throw FormatException(currentL10n.baudRateFormatB115200);
        }
        baud = int.tryParse(args[1]) ?? 0;
      }
      if (baud < 50 || baud > 4000000) {
        throw FormatException(currentL10n.baudRateMustBe504000000);
      }
      return QuickConnectRequest(
        QuickConnectKind.serial,
        address: device,
        baudRate: baud,
      );
    }
    String? target;
    int? port;
    final start =
        verb == 'adb' && words.length > 1 && words[1].toLowerCase() == 'connect'
        ? 2
        : 1;
    for (var i = start; i < words.length; i++) {
      final word = words[i];
      if (word == '-p' ||
          word == '--port' ||
          word.startsWith('-p') && word.length > 2 ||
          word.startsWith('--port=')) {
        if (port != null) {
          throw FormatException(currentL10n.thePortCanOnlyBeSpecified);
        }
        String value;
        if (word == '-p' || word == '--port') {
          if (++i >= words.length) {
            throw FormatException(currentL10n.aPortNumberIsRequiredAfter);
          }
          value = words[i];
        } else {
          value = word.startsWith('--port=')
              ? word.substring(7)
              : word.substring(2);
        }
        port = int.tryParse(value) ?? 0;
      } else {
        if (word.startsWith('-') || target != null) {
          throw FormatException(currentL10n.onlyUserHostAndPPort);
        }
        target = word;
      }
    }
    if (target == null || target.isEmpty) {
      throw FormatException(
        currentL10n.formatVerbValuevalueHostPValuevalue2(
          verb,
          verb == 'ssh' ? 'root@' : '',
          HostProtocol.values.byName(verb).defaultPort,
        ),
      );
    }
    var username = '';
    final at = target.lastIndexOf('@');
    if (at >= 0) {
      username = target.substring(0, at);
      target = target.substring(at + 1);
      if (username.isEmpty) {
        throw FormatException(currentL10n.aUserNameIsRequiredBefore);
      }
      // Telnet login is always interactive in the terminal; a user name is
      // never sent automatically, so do not accept one here.
      if (verb == 'adb') throw FormatException(currentL10n.adbHostInvalid);
      if (verb == 'telnet') {
        throw FormatException(currentL10n.telnetQuickConnectNoUser);
      }
    }
    final withPort = RegExp(r'^\[([0-9a-fA-F:.]+)\](?::([0-9]+))?$')
        .firstMatch(target);
    String address;
    String? endpointPort;
    if (withPort != null) {
      address = withPort[1]!;
      endpointPort = withPort[2];
    } else {
      final colon = target.indexOf(':');
      if (colon >= 0 && colon == target.lastIndexOf(':')) {
        address = target.substring(0, colon);
        endpointPort = target.substring(colon + 1);
      } else {
        address = target;
      }
    }
    if (!RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(address) ||
        address.startsWith('-') ||
        username.contains(RegExp(r'[\x00-\x20;|&<>`$]'))) {
      throw FormatException(currentL10n.invalidHostOrUserNameFormat);
    }
    if (endpointPort != null) {
      if (port != null) {
        throw FormatException(currentL10n.dontSpecifyThePortBothIn);
      }
      port = int.tryParse(endpointPort) ?? 0;
    }
    port ??= HostProtocol.values.byName(verb).defaultPort;
    if (port < 1 || port > 65535) {
      throw FormatException(currentL10n.portMustBe165535);
    }
    return QuickConnectRequest(
      QuickConnectKind.values.byName(verb),
      address: address,
      username: username,
      port: port,
    );
  }
}
