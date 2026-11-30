"""Consume ONLY this round's new private Auth reference; no password/Token output."""
import os,json,subprocess,sys,datetime
from pathlib import Path
from step112b_config import Operator,Failure
root=Path(__file__).resolve().parents[2]
try:
 mode=sys.argv[1] if len(sys.argv)==2 else ''
 if mode not in ('business','notice','audit'):raise Failure('MODE_MUST_BE_BUSINESS_OR_NOTICE')
 op=Operator();m=op.guard();run=m['runId']
 folder=Path.home()/'HuCARES_Local'/('step112b_'+run)
 ref=json.loads((folder/'auth_reference.json').read_text(encoding='utf-8-sig'))
 if ref.get('project')!='hucares-staging' or ref.get('database')!='(default)' or ref.get('runId')!=run:raise Failure('CURRENT_ROUND_AUTH_REQUIRED')
 for field in ('adminTokenFile','residentTokenFile','preflight'):
  p=Path(ref[field]);resolved=p.resolve()
  if not p.is_absolute() or not resolved.is_relative_to(folder.resolve()) or not p.is_file():raise Failure('AUTH_REFERENCE_PATH_REJECTED')
 keys=op.cli(['services','api-keys','list','--project=hucares-staging','--format=json'])
 if len(keys)!=1:raise Failure('STAGING_API_KEY_SELECTION_REQUIRED')
 key=op.cli(['services','api-keys','get-key-string',keys[0]['name'].rsplit('/',1)[-1],'--project=hucares-staging','--location=global','--format=json'])['keyString']
 env={**os.environ,'STAGING_APPROVED_PROJECT':'hucares-staging','STAGING_DATABASE_ID':'(default)',
 'STAGING_READER_SERVICE_ACCOUNT':'hucares-test-reader@hucares-staging.iam.gserviceaccount.com',
 'STAGING_WRITER_SERVICE_ACCOUNT':'hucares-test-writer@hucares-staging.iam.gserviceaccount.com',
 'STAGING_READER_ADC':str(Path.home()/'.config/gcloud-hucares-staging/application_default_credentials.json'),
 'STAGING_WRITER_ADC':str(Path.home()/'.config/gcloud-hucares-writer/application_default_credentials.json'),
 'STAGING_ADMIN_TOKEN_FILE':ref['adminTokenFile'],'STAGING_RESIDENT_TOKEN_FILE':ref['residentTokenFile'],
 'STAGING_PREFLIGHT_FILE':ref['preflight'],'STAGING_AUTH_API_KEY':key,
 'STAGING_ADMIN_UID':m['identities']['adminUid'],'STAGING_RESIDENT_UID':m['identities']['residentUid'],
 'FIREBASE_READ_ONLY':'true','NOTIFICATIONS_ENABLED':'false','FIRESTORE_WRITER_ENABLED':'false','SOS_WRITES_ENABLED':'false','SUPPLY_WRITES_ENABLED':'false',
 'STEP112B_CLOUD_APPROVED':'hucares-staging'}
 for k in ('FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST'):env.pop(k,None)
 for k in ('FIREBASE_PROJECT_ID','FIRESTORE_PROJECT_ID','FIREBASE_ADMIN_PROJECT_ID','SOS_FIREBASE_PROJECT_ID'):env[k]='hucares-staging'
 for k in ('FIREBASE_DATABASE_ID','FIRESTORE_DATABASE_ID','SOS_FIREBASE_DATABASE_ID'):env[k]='(default)'
 if mode in ('business','audit'):
  command=[str(Path.home()/'Flutter/flutter/bin/cache/dart-sdk/bin/dart.exe'),'--suppress-analytics','run','tool/step112b_business.dart',('audit' if mode=='audit' else 'run')];cwd=root/'admin_server'
 else:
  command=[str(Path.home()/'Flutter/flutter/bin/flutter.bat'),'--no-version-check','test','test/step112b_cloud_notice_test.dart','--reporter','expanded'];cwd=root
 result=subprocess.run(command,cwd=cwd,env=env)
 if result.returncode == 0 and mode == 'notice':
  final_manifest=json.loads((root/'admin_server/docs/step112b_approved_manifest.json').read_text(encoding='utf-8-sig'))
  if final_manifest.get('noticeResult',{}).get('status') != 'passed':
   print('STEP112B_NOTICE_CLOUD_PARTIAL: verified subset recorded; replacement/withdrawal blocked; do not promote to full acceptance')
   sys.exit(3)
 sys.exit(result.returncode)
except FileNotFoundError:print('STEP112B_CURRENT_ROUND_AUTH_NOT_READY: run step112b_auth_launcher.py locally; no existing Token reused');sys.exit(2)
except Failure as e:print(str(e));sys.exit(1)
except Exception as e:print('STEP112B_RUNNER_STOPPED_'+type(e).__name__+'_RAW_SUPPRESSED');sys.exit(1)
