/// No cloud configuration is relaxed: only the existing localhost Emulator can
/// use this additional named database. Default test fixtures stay untouched.
bool localDemoDatabase(String project, String database) =>
    database == '(default)' ||
    (project == 'demo-hucares-sos' && database == 'puli-demo');
bool approvedEmulatorDatabase(
  Map<String, String> env,
  String project,
  String database,
) =>
    database == '(default)' ||
    (localDemoDatabase(project, database) &&
        env['LOCAL_DEMO_DATASET'] == 'puli');
bool localDemoResource(String path) {
  final m = RegExp(
    r'^projects/(demo-[a-z0-9-]+)/databases/([^/]+)(?:/|$)',
  ).firstMatch(path);
  return m != null && localDemoDatabase(m[1]!, m[2]!);
}
