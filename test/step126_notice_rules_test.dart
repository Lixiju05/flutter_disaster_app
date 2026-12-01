import 'step112c_notice_rules_test.dart' as rules;
import 'step112d_python_notice_emulator_test.dart' as python;

void main() {
  const path = 'admin_server/docs/drafts/step126_notice.rules.candidate';
  rules.runNoticeRulesTests(rulesPath: path, seedProductionNoticeGate: true);
  python.runPythonNoticeTests(rulesPath: path, seedProductionNoticeGate: true);
}
