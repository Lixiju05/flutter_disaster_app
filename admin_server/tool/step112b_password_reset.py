"""Interactive, narrowly approved reset: two existing Staging synthetic accounts only."""
import json, os, subprocess, sys
from pathlib import Path
from step112b_config import Operator, Failure, ROOT

def validate(m):
    if (m.get('project') != 'hucares-staging' or m.get('database') != '(default)' or
        m.get('identities', {}).get('adminUid') != 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1' or
        m.get('identities', {}).get('residentUid') != 'vF4DxoIpCTa1ih7nnRyz7iJyGOr2'):
        raise Failure('STAGING_RESET_SCOPE_REJECTED')

def main():
    if sys.argv[1:] not in ([], ['--resume']):
        raise Failure('STAGING_RESET_ARGUMENT_REJECTED')
    op = Operator()
    m = op.guard()
    validate(m)
    state = json.loads((ROOT / '.dart_tool/step112b_state.json').read_text(encoding='utf-8-sig'))
    if state.get('operatorHash') != op.actorHash or state.get('runId') != m['runId']:
        raise Failure('STAGING_RESET_OPERATOR_CHANGED')
    impersonation = subprocess.run([op.gcloud, 'config', 'get-value', 'auth/impersonate_service_account', '--quiet'], env=op.env, capture_output=True, text=True, timeout=30)
    if impersonation.returncode or impersonation.stdout.strip() not in ('', '(unset)'):
        raise Failure('STAGING_RESET_UNEXPECTED_OPERATOR_IMPERSONATION')
    keys = op.cli(['services', 'api-keys', 'list', '--project=hucares-staging', '--format=json'])
    if len(keys) != 1:
        raise Failure('STAGING_API_KEY_SELECTION_REQUIRED')
    key = op.cli(['services', 'api-keys', 'get-key-string', keys[0]['name'].rsplit('/', 1)[-1], '--project=hucares-staging', '--location=global', '--format=json']).get('keyString')
    if not key:
        raise Failure('STAGING_API_KEY_UNAVAILABLE')
    env = {**op.env, 'STEP112B_RESET_OPERATOR_TOKEN': op.token, 'STAGING_AUTH_API_KEY': key}
    for name in ('FIREBASE_AUTH_EMULATOR_HOST', 'FIRESTORE_EMULATOR_HOST'):
        env.pop(name, None)
    ps = str(Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe')
    env['PSModulePath'] = str(Path(ps).parent / 'Modules')  # Child only: genuine Windows PowerShell modules for DPAPI.
    result = subprocess.run([ps, '-NoProfile', '-File', str(ROOT / 'admin_server/tool/step112b_password_reset.ps1'), '-Run', *(['-Resume'] if '--resume' in sys.argv else [])], cwd=ROOT, env=env)
    return result.returncode

if __name__ == '__main__':
    try:
        sys.exit(main())
    except Failure as e:
        print(str(e)); sys.exit(1)
    except Exception:
        print('STAGING_PASSWORD_RESET_LAUNCH_STOPPED_RAW_SUPPRESSED'); sys.exit(1)
