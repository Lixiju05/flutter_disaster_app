"""STEP11.2C fixed-project runner. Never resets credentials or cleans data."""
import sys,os,json,hashlib,subprocess,datetime,re
from pathlib import Path
from step112b_config import Operator,Failure,ROOT,BASE,save
CTX=ROOT/'.dart_tool/step112c/context.json'
DRAFT=ROOT/'admin_server/docs/drafts/step112c_staging.rules.example'
def main():
 if sys.argv[1:] not in (['deploy-rules'],['notice'],['notice-audit'],['business']):raise Failure('C_COMMAND_REJECTED')
 op=Operator();op.guard();ctx=json.loads(CTX.read_text(encoding='utf-8-sig'))
 if ctx.get('project')!='hucares-staging' or ctx.get('database')!='(default)' or ctx.get('operatorHash')!=op.actorHash:raise Failure('C_SCOPE_IDENTITY_REJECTED')
 folder=ROOT/'.dart_tool/step112c'
 if sys.argv[1]=='deploy-rules':
  before=json.loads((Path(ctx['backup'])/'configuration_before.json').read_text(encoding='utf-8-sig'))
  raw=DRAFT.read_bytes();digest=hashlib.sha256(raw).hexdigest();tested=json.loads((folder/'rules_tests.json').read_text(encoding='utf-8-sig'))
  if tested.get('rulesSha256')!=digest or tested.get('noticeRulesPassed')!=True or tested.get('backendRulesPassed')!=True:raise Failure('C_CURRENT_RULES_TESTS_REQUIRED')
  receipt=folder/'rules_deployment.json'
  if receipt.exists():raise Failure('C_RULES_ALREADY_CHANGED_REVIEW_RECEIPT')
  if op.current()['release']['rulesetName']!=before['release']['rulesetName']:raise Failure('C_CONCURRENT_RULES_CHANGE_STOP')
  old='\n'.join(f['content'] for f in before['ruleset']['source']['files']);new=raw.decode('utf-8-sig')
  # Every non-Notice rule before the insertion and after the records block must remain identical.
  cut=old.index('    match /admin_notices/');newcut=new.index('    function noticeRecordPath')
  def semantic_prefix(value):return ''.join(re.sub(r'//[^\n]*','',value).split())
  if semantic_prefix(old[:cut])!=semantic_prefix(new[:newcut]):raise Failure('C_NON_NOTICE_RULE_CHANGE_REJECTED')
  tail='    match /{document=**}'
  if tail in old and old[old.index(tail):]!=new[new.index(tail):]:raise Failure('C_DEFAULT_RULE_CHANGE_REJECTED')
  created=op.request('firebaserules.googleapis.com','/v1/'+BASE+'/rulesets','POST',{'source':{'files':[{'name':'firestore.rules','content':new}]}})
  name=created.get('name','')
  if not name.startswith(BASE+'/rulesets/'):raise Failure('C_RULESET_SCOPE_REJECTED')
  out=op.request('firebaserules.googleapis.com','/v1/'+BASE+'/releases/cloud.firestore','PATCH',{'release':{'name':BASE+'/releases/cloud.firestore','rulesetName':name},'updateMask':'rulesetName'})
  if out.get('rulesetName')!=name:raise Failure('C_RULES_RELEASE_NOT_CONFIRMED')
  save(receipt,{'status':'deployed','project':'hucares-staging','database':'(default)','rulesetName':name,'previousRulesetName':before['release']['rulesetName'],'rulesSha256':digest,'checkedAtUtc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'iamChanges':0,'indexChanges':0,'dataWrites':0})
  print('STEP112C_STAGING_RULES_DEPLOYED; previous ruleset retained; IAM/index/data changes=0');return 0
 # Existing DPAPI resume must be explicitly run beforehand; never reset passwords.
 b=json.loads((ROOT/'admin_server/docs/step112b_approved_manifest.json').read_text(encoding='utf-8-sig'))
 private=Path.home()/'HuCARES_Local'/('step112b_'+b['runId']);ref=json.loads((private/'auth_reference.json').read_text(encoding='utf-8-sig'))
 for k in ['adminTokenFile','residentTokenFile','preflight']:
  p=Path(ref[k]);
  if not p.is_file() or not p.resolve().is_relative_to(private.resolve()):raise Failure('C_AUTH_PATH_REJECTED')
 keys=op.cli(['services','api-keys','list','--project=hucares-staging','--format=json'])
 if len(keys)!=1:raise Failure('C_EXACT_STAGING_API_KEY_REQUIRED')
 key=op.cli(['services','api-keys','get-key-string',keys[0]['name'].rsplit('/',1)[-1],'--project=hucares-staging','--location=global','--format=json'])['keyString']
 env={**os.environ,'STAGING_APPROVED_PROJECT':'hucares-staging','STAGING_DATABASE_ID':'(default)','STAGING_READER_SERVICE_ACCOUNT':'hucares-test-reader@hucares-staging.iam.gserviceaccount.com','STAGING_WRITER_SERVICE_ACCOUNT':'hucares-test-writer@hucares-staging.iam.gserviceaccount.com','STAGING_READER_ADC':str(Path.home()/'.config/gcloud-hucares-staging/application_default_credentials.json'),'STAGING_WRITER_ADC':str(Path.home()/'.config/gcloud-hucares-writer/application_default_credentials.json'),'STAGING_ADMIN_TOKEN_FILE':ref['adminTokenFile'],'STAGING_RESIDENT_TOKEN_FILE':ref['residentTokenFile'],'STAGING_PREFLIGHT_FILE':ref['preflight'],'STAGING_AUTH_API_KEY':key,'STAGING_ADMIN_UID':b['identities']['adminUid'],'STAGING_RESIDENT_UID':b['identities']['residentUid'],'FIREBASE_READ_ONLY':'true','NOTIFICATIONS_ENABLED':'false','FIRESTORE_WRITER_ENABLED':'false','SOS_WRITES_ENABLED':'false','SUPPLY_WRITES_ENABLED':'false','STEP112C_CLOUD_APPROVED':'hucares-staging','STEP112C_ACTION':'run'}
 for k in ('FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST'):env.pop(k,None)
 for k in ('FIREBASE_PROJECT_ID','FIRESTORE_PROJECT_ID','FIREBASE_ADMIN_PROJECT_ID','SOS_FIREBASE_PROJECT_ID'):env[k]='hucares-staging'
 for k in ('FIREBASE_DATABASE_ID','FIRESTORE_DATABASE_ID','SOS_FIREBASE_DATABASE_ID'):env[k]='(default)'
 if sys.argv[1]=='notice-audit':env['STEP112C_ACTION']='audit'
 if sys.argv[1] in ('notice','notice-audit'):command=[str(Path.home()/'Flutter/flutter/bin/flutter.bat'),'--no-version-check','test','--no-pub','test/step112c_cloud_notice_test.dart','--reporter','expanded'];cwd=ROOT
 else:command=[str(Path.home()/'Flutter/flutter/bin/cache/dart-sdk/bin/dart.exe'),'--suppress-analytics','run','tool/step112c_business.dart'];cwd=ROOT/'admin_server'
 return subprocess.run(command,cwd=cwd,env=env).returncode
if __name__=='__main__':
 try:sys.exit(main())
 except Failure as e:print(str(e));sys.exit(1)
 except Exception as e:print('STEP112C_RUN_STOPPED_'+type(e).__name__+'_RAW_SUPPRESSED');sys.exit(1)
