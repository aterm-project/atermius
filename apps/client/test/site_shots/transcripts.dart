// What the pictured terminals show: an invented deployment on invented hosts.
const _o = '\x1b[0m';
const _dim = '\x1b[2m';
const _green = '\x1b[32m';
const _yellow = '\x1b[33m';
const _red = '\x1b[31m';
const _blue = '\x1b[34m';
const _cyan = '\x1b[36m';
const _magenta = '\x1b[35m';
const _bold = '\x1b[1m';

String prompt(String host, [String command = '']) =>
    '\x1b[1;32mdeploy@$host$_o:\x1b[1;34m~$_o\$ $command';

String _lines(List<String> lines) => lines.join('\r\n');

String _step(String time, String tag, String text) =>
    '$_dim$time$_o ${tag.startsWith('[edge') ? _blue : _cyan}${tag.padRight(13)}$_o$text';

String deployOutput(String host) => _lines([
  prompt(host, 'deploy production'),
  '$_magenta==>$_o ${_bold}Deploying app 2026.11.20 to production$_o $_dim(release 20261120-0831)$_o',
  _step('08:31:02', '[build]', 'compiling 214 modules ... done in 38.2s'),
  _step('08:31:41', '[build]', 'image registry.atermius.example/app:2026.11.20 pushed'),
  _step('08:31:44', '[edge-fra-01]', 'connected to 10.88.20.11:22'),
  _step('08:31:46', '[edge-fra-01]', 'migrations up to date, service restarted: ok'),
  _step('08:31:47', '[edge-ams-02]', 'connected to 10.88.20.12:22'),
  _step('08:31:52', '[edge-ams-02]', 'warning: disk usage at 81% on /var/lib/docker'),
  _step('08:31:53', '[edge-ams-02]', 'service restarted: ok'),
  _step('08:31:54', '[edge-sgp-03]', 'error: health check timeout after 5s, retrying (1/3)'),
  _step('08:32:01', '[edge-sgp-03]', 'connected to 10.88.20.13:22, service restarted: ok'),
  _step('08:32:03', '[verify]', 'GET https://app.atermius.example/healthz -> 200 OK (41 ms)'),
  _step('08:32:03', '[verify]', '3/3 nodes healthy, 0 failed, 1 warning'),
  '$_magenta==>$_o ${_bold}Deploy succeeded$_o in 1m 01s',
  '',
]);

String statusOutput(String host) {
  String row(String node, String address, String state, String load, String mem, String up) {
    final color = switch (state) {
      'warning' => _yellow,
      'failed' => _red,
      _ => _green,
    };
    return '  ${node.padRight(16)}${address.padRight(15)}$color● ${state.padRight(9)}$_o${load.padRight(7)}${mem.padLeft(3)}    $up';
  }

  return _lines([
    prompt(host, 'status'),
    '$_bold  ${'NODE'.padRight(16)}${'ADDRESS'.padRight(15)}${'STATE'.padRight(11)}${'LOAD'.padRight(7)}MEM    UPTIME$_o',
    row('edge-fra-01', '10.88.20.11', 'running', '0.42', '38%', '41d 6h'),
    row('edge-ams-02', '10.88.20.12', 'running', '0.57', '44%', '41d 6h'),
    row('edge-sgp-03', '10.88.20.13', 'warning', '2.91', '81%', '12d 2h'),
    row('db-primary', '10.88.20.21', 'running', '1.08', '62%', '97d 1h'),
    row('db-replica-01', '10.88.20.22', 'running', '0.36', '58%', '97d 1h'),
    row('cache-redis-01', '10.88.20.23', 'running', '0.11', '27%', '63d 9h'),
    row('build-runner', '10.88.20.31', 'failed', '0.00', '0%', '-'),
    row('k8s-control', '10.88.20.32', 'running', '0.74', '51%', '30d 4h'),
    '',
    '$_dim  6 running, 1 warning, 1 failed · updated 08:32:10 UTC$_o',
    '',
  ]);
}

String listOutput(String host) {
  String row(String mode, String size, String date, String name, [String? color]) =>
      '$mode 1 root root ${size.padLeft(4)} $date ${color == null ? name : '$color$name$_o'}';
  const dir = '\x1b[1;34m';
  return _lines([
    prompt(host, 'ls -la --color /etc | head'),
    'total 26',
    row('drwxr-xr-x', '1024', 'Nov 20 08:31', '.', dir),
    row('drwxr-xr-x', '1024', 'Nov  2 08:31', '..', dir),
    row('drwxr-xr-x', '1024', 'Oct  2 09:14', 'apt', dir),
    row('drwxr-xr-x', '1024', 'Oct  2 09:14', 'cron.d', dir),
    row('-rw-r--r--', '124', 'Nov 19 10:45', 'crontab'),
    row('drwxr-xr-x', '1024', 'Oct  2 09:14', 'default', dir),
    row('-rw-r--r--', '13', 'Oct 21 16:40', 'environment'),
    row('-rw-r--r--', '100', 'Oct  2 09:14', 'fstab'),
    row('-rw-r--r--', '49', 'Nov 18 03:00', 'group'),
    '',
  ]);
}

/// The whole session of the Terminal picture.
String terminalSession(String host) =>
    '${deployOutput(host)}${statusOutput(host)}${listOutput(host)}${prompt(host)}';

String logOutput(String host) {
  String row(String time, String level, String text) {
    final color = switch (level) {
      'WARN' => _yellow,
      'ERROR' => _red,
      _ => _cyan,
    };
    return '$_dim$time$_o $color${level.padRight(5)}$_o $text';
  }

  return _lines([
    prompt(host, 'taillog'),
    row('08:32:11', 'INFO', 'request completed path=/api/v1/hosts status=200 duration=12ms'),
    row('08:32:11', 'INFO', 'request completed path=/api/v1/sessions status=201 duration=48ms'),
    row('08:32:12', 'DEBUG', 'cache hit key=fleet:summary ttl=27s'),
    row('08:32:13', 'WARN', 'slow query 842ms: SELECT * FROM audit_events'),
    row('08:32:14', 'INFO', 'websocket connected client=10.88.20.31 session=7f3a9c'),
    row('08:32:15', 'ERROR', 'upstream 10.88.20.13:8080 failed: connection refused'),
    row('08:32:15', 'INFO', 'retry succeeded upstream=10.88.20.13:8080 attempt=2'),
    row('08:32:17', 'INFO', 'request completed path=/healthz status=200 duration=1ms'),
    row('08:32:18', 'INFO', 'job finished name=rotate-logs result=success took=3.4s'),
    prompt(host),
  ]);
}

String folderOutput(String host) {
  String row(String size, String date, String name, {bool dir = false, bool config = false}) {
    final color = dir ? '\x1b[1;34m' : (config ? _magenta : '');
    return '${dir ? 'drwxr-xr-x 2' : '-rw-r--r-- 1'} deploy deploy ${size.padLeft(4)} $date $color$name$_o';
  }

  return _lines([
    prompt(host, 'll'),
    'total 18',
    row('1024', '2026-11-20 08:31', '.', dir: true),
    row('1024', '2026-11-20 08:31', '..', dir: true),
    row('942', '2026-11-20 08:31', '.bashrc'),
    row('56', '2026-11-03 11:05', 'Makefile'),
    row('198', '2026-10-02 09:14', 'README.md'),
    row('33', '2026-11-16 17:02', 'app.toml', config: true),
    row('1024', '2026-11-16 17:02', 'backups', dir: true),
    row('1024', '2026-11-20 08:31', 'bin', dir: true),
    row('291', '2026-11-19 10:45', 'docker-compose.yml', config: true),
    row('193', '2026-11-19 10:45', 'inventory.yml', config: true),
    row('1024', '2026-10-21 16:40', 'logs', dir: true),
    row('1024', '2026-11-12 09:14', 'releases', dir: true),
    row('1024', '2026-11-19 10:45', 'scripts', dir: true),
    prompt(host),
  ]);
}
