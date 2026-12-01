"""Explicit STEP11.2B configuration capability, fixed staging only; no cleanup/IAM API."""
import argparse,datetime,hashlib,json,os,subprocess,urllib.request,urllib.error
from pathlib import Path
P='hucares-staging'; DB='(default)'; BASE='projects/'+P; DATABASE=BASE+'/databases/'+DB
ROOT=Path(__file__).resolve().parents[2]
MANIFEST=ROOT/'admin_server/docs/step112b_approved_manifest.json'
STATE=ROOT/'.dart_tool/step112b_state.json'
DRAFT=ROOT/'admin_server/docs/drafts/step112_staging.rules.example'
class Failure(Exception):pass
class NoRedirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*args,**kwargs):raise Failure('REDIRECT_REJECTED')
def sha(data):return hashlib.sha256(data).hexdigest()
def save(p,obj):p.write_text(json.dumps(obj,indent=2,ensure_ascii=True),encoding='utf-8')
def manifest():
 m=json.loads(MANIFEST.read_text(encoding='utf-8-sig'))
 if m.get('schemaVersion')!=2 or m.get('project')!=P or m.get('database')!=DB:raise Failure('MANIFEST_SCOPE_REJECTED')
 return m
class Operator:
 def __init__(self):
  self.env={**os.environ,'CLOUDSDK_CONFIG':str(Path.home()/'.config/gcloud-hucares-staging')}
  self.gcloud=str(Path(os.environ['LOCALAPPDATA'])/'Google/Cloud SDK/google-cloud-sdk/bin/gcloud.cmd')
  accounts=self.cli(['auth','list','--filter=status:ACTIVE','--format=json'])
  if len(accounts)!=1:raise Failure('EXACTLY_ONE_STAGING_OPERATOR_REQUIRED')
  self.actorHash=sha(accounts[0]['account'].encode())
  r=subprocess.run([self.gcloud,'auth','print-access-token','--quiet'],env=self.env,capture_output=True,text=True,timeout=45)
  if r.returncode or not r.stdout.strip():raise Failure('STAGING_OPERATOR_AUTH_REQUIRED')
  self.token=r.stdout.strip()
 def cli(self,args):
  r=subprocess.run([self.gcloud,*args,'--quiet'],env=self.env,capture_output=True,text=True,encoding='utf-8',errors='replace',timeout=60)
  if r.returncode:raise Failure('STAGING_CLI_FAILED_RAW_SUPPRESSED')
  return json.loads(r.stdout)
 def request(self,host,path,method='GET',body=None,missing=False):
  resource=path.split('?',1)[0]
  allowedRoots=('/v1/'+BASE,'/v1beta1/'+BASE)
  if host not in ('firebaserules.googleapis.com','firestore.googleapis.com','identitytoolkit.googleapis.com','cloudbilling.googleapis.com') or not any(resource==r or resource.startswith(r+'/') for r in allowedRoots):
   raise Failure('NETWORK_SCOPE_REJECTED')
  if DATABASE not in path and host=='firestore.googleapis.com':raise Failure('DATABASE_SCOPE_REJECTED')
  if method!='GET':
   permitted=(host=='firebaserules.googleapis.com' and ((method=='POST' and path=='/v1/'+BASE+'/rulesets') or (method=='PATCH' and path=='/v1/'+BASE+'/releases/cloud.firestore')) or
    host=='firestore.googleapis.com' and ((method=='PATCH' and path=='/v1/'+DATABASE+'/collectionGroups/installations/fields/reporterHandle?updateMask=indexConfig') or (method=='POST' and path=='/v1/'+DATABASE+'/documents:commit')) or
    host=='identitytoolkit.googleapis.com' and method=='POST' and path.startswith('/v1/'+BASE+'/accounts:lookup?'))
   if not permitted:raise Failure('CONFIG_OPERATION_REJECTED')
  req=urllib.request.Request('https://'+host+path,data=None if body is None else json.dumps(body).encode(),method=method,
   headers={'Authorization':'Bearer '+self.token,'Content-Type':'application/json','x-goog-user-project':P,'User-Agent':'HuCARES-staging-config/11.2B'})
  try:
   with urllib.request.build_opener(NoRedirect).open(req,timeout=40) as r:return json.load(r)
  except urllib.error.HTTPError as e:
   if missing and e.code==404:return None
   raise Failure('CLOUD_HTTP_'+str(e.code)+'_RAW_SUPPRESSED')
 def guard(self):
  m=manifest()
  db=self.request('firestore.googleapis.com','/v1/'+DATABASE)
  if db.get('name')!=DATABASE or db.get('type')!='FIRESTORE_NATIVE':raise Failure('NATIVE_STAGING_DATABASE_REQUIRED')
  return m
 def current(self):
  release=self.request('firebaserules.googleapis.com','/v1/'+BASE+'/releases/cloud.firestore')
  name=release.get('rulesetName','')
  if not name.startswith(BASE+'/rulesets/'):raise Failure('RULESET_SCOPE_REJECTED')
  rules=self.request('firebaserules.googleapis.com','/v1/'+name)
  indexes=self.request('firestore.googleapis.com','/v1/'+DATABASE+'/collectionGroups/sos_events/indexes')
  field=self.request('firestore.googleapis.com','/v1/'+DATABASE+'/collectionGroups/installations/fields/reporterHandle')
  return {'release':release,'ruleset':rules,'sosIndexes':indexes,'handleField':field}
def main():
 a=argparse.ArgumentParser();a.add_argument('mode',choices=['snapshot','rules','index','admin','status']);args=a.parse_args()
 op=Operator();m=op.guard()
 if args.mode=='snapshot':
  if STATE.exists():raise Failure('SNAPSHOT_STATE_EXISTS_REUSE_EXISTING_BACKUP')
  folder=Path.home()/'HuCARES_Local'/('step112b_'+m['runId']);folder.mkdir(parents=True,exist_ok=False)
  before=op.current();save(folder/'configuration_before.json',before)
  raw=(folder/'configuration_before.json').read_bytes();save(folder/'sha256.json',{'configuration_before.json':sha(raw)})
  state={'project':P,'database':DB,'runId':m['runId'],'backup':str(folder),'operatorHash':op.actorHash,'changes':[]};save(STATE,state)
  print(json.dumps({'status':'configuration_backed_up','project':P,'backup':str(folder),'sha256Verified':sha(raw)==json.loads((folder/'sha256.json').read_text(encoding='utf-8-sig'))['configuration_before.json']}));return
 state=json.loads(STATE.read_text(encoding='utf-8-sig'));before=json.loads((Path(state['backup'])/'configuration_before.json').read_text(encoding='utf-8-sig'))
 if state['project']!=P or state['database']!=DB or state['runId']!=m['runId'] or state['operatorHash']!=op.actorHash:raise Failure('SNAPSHOT_IDENTITY_CHANGED')
 def record(kind,result):
  state['changes'].append({'operation':kind,'checkedAtUtc':datetime.datetime.now(datetime.timezone.utc).isoformat(),**result});save(STATE,state)
  print(json.dumps({'project':P,'database':DB,**state['changes'][-1]}))
 if args.mode=='rules':
  receipt=json.loads((ROOT/'.dart_tool/step112b_rules_tests.json').read_text(encoding='utf-8-sig'))
  digest=sha(DRAFT.read_bytes())
  if receipt.get('rulesSha256')!=digest or receipt.get('backendRulesPassed')!=True or receipt.get('noticeRulesPassed')!=True:raise Failure('CURRENT_FULL_RULES_TESTS_REQUIRED')
  current=op.current()['release']
  deployed=[x for x in state['changes'] if x['operation']=='rules']
  if deployed:
   if current.get('rulesetName')==deployed[-1].get('rulesetName'):record('rules',{'status':'already_deployed','rulesetName':current['rulesetName']});return
   raise Failure('RULES_CHANGED_SINCE_DEPLOY_STOP')
  if current.get('rulesetName')!=before['release']['rulesetName']:raise Failure('CONCURRENT_RULES_CHANGE_STOP')
  oldSource='\n'.join(f['content'] for f in before['ruleset']['source']['files'])
  if 'resource.data.reporterUid == request.auth.uid' not in oldSource or 'resource.data.reporterUid == request.auth.uid' not in DRAFT.read_text(encoding='utf-8-sig'):raise Failure('EXISTING_OWNER_SOS_GET_MUST_BE_PRESERVED')
  created=op.request('firebaserules.googleapis.com','/v1/'+BASE+'/rulesets','POST',{'source':{'files':[{'name':'firestore.rules','content':DRAFT.read_text(encoding='utf-8-sig')}]}})
  name=created.get('name','')
  if not name.startswith(BASE+'/rulesets/'):raise Failure('NEW_RULESET_SCOPE_REJECTED')
  release=op.request('firebaserules.googleapis.com','/v1/'+BASE+'/releases/cloud.firestore','PATCH',{'release':{'name':BASE+'/releases/cloud.firestore','rulesetName':name},'updateMask':'rulesetName'})
  if release.get('rulesetName')!=name:raise Failure('RULES_RELEASE_NOT_CONFIRMED')
  record('rules',{'status':'deployed','rulesSha256':digest,'rulesetName':name,'previousRulesetName':before['release']['rulesetName']})
 elif args.mode=='index':
  field=op.current()['handleField'];existing=field.get('indexConfig',{}).get('indexes',[])
  if any(x.get('queryScope')=='COLLECTION_GROUP' and any(f.get('fieldPath')=='reporterHandle' and f.get('order')=='ASCENDING' for f in x.get('fields',[])) for x in existing):
   record('index',{'status':'already_exists','ready':all(x.get('state')=='READY' for x in existing)});return
  specs=[{'queryScope':x['queryScope'],'fields':x['fields']} for x in existing]
  specs.append({'queryScope':'COLLECTION_GROUP','fields':[{'fieldPath':'reporterHandle','order':'ASCENDING'}]})
  operation=op.request('firestore.googleapis.com','/v1/'+DATABASE+'/collectionGroups/installations/fields/reporterHandle?updateMask=indexConfig','PATCH',{'name':DATABASE+'/collectionGroups/installations/fields/reporterHandle','indexConfig':{'indexes':specs}})
  record('index',{'status':'building','operationName':operation.get('name'),'preservedExistingSpecifications':len(existing),'added':1})
 elif args.mode=='admin':
  uid=m['identities']['adminUid']; path='admins/'+uid
  if not any(x['path']==path and x['operations']==['get','create'] and x['allowedFields']==[] for x in m['documents']):raise Failure('ADMIN_NOT_MANIFEST_APPROVED')
  account=op.request('identitytoolkit.googleapis.com','/v1/'+BASE+'/accounts:lookup?fields=users(localId,email,disabled)','POST',{'localId':[uid]})
  users=account.get('users',[])
  if len(users)!=1 or users[0].get('localId')!=uid or users[0].get('email')!='staging-admin@example.com' or users[0].get('disabled'):raise Failure('EXISTING_SYNTHETIC_ADMIN_IDENTITY_REQUIRED')
  existing=op.request('firestore.googleapis.com','/v1/'+DATABASE+'/documents/'+path,missing=True)
  if existing is not None:record('admin',{'status':'existing_preserved','accountVerified':True});return
  op.request('firestore.googleapis.com','/v1/'+DATABASE+'/documents:commit','POST',{'writes':[{'update':{'name':DATABASE+'/documents/'+path,'fields':{}},'currentDocument':{'exists':False}}]})
  doc=op.request('firestore.googleapis.com','/v1/'+DATABASE+'/documents/'+path)
  if doc.get('name')!=DATABASE+'/documents/'+path:raise Failure('ROLE_CREATE_NOT_CONFIRMED')
  record('admin',{'status':'created_one','accountVerified':True,'otherRolesChanged':0})
 elif args.mode=='status':
  current=op.current(); indexes=current['handleField'].get('indexConfig',{}).get('indexes',[])
  ready=any(x.get('queryScope')=='COLLECTION_GROUP' and x.get('state')=='READY' and any(f.get('fieldPath')=='reporterHandle' and f.get('order')=='ASCENDING' for f in x.get('fields',[])) for x in indexes)
  beforeSpecs=[{'fields':x['fields'],'queryScope':x['queryScope']} for x in before['sosIndexes'].get('indexes',[])]
  currentSpecs=[{'fields':x['fields'],'queryScope':x['queryScope']} for x in current['sosIndexes'].get('indexes',[])]
  if beforeSpecs!=currentSpecs:raise Failure('SOS_INDEX_SPECS_CHANGED_STOP')
  record('status',{'status':'checked','handleGroupIndexReady':ready,'sosIndexesPreserved':len(currentSpecs),'rulesetName':current['release']['rulesetName']})
if __name__=='__main__':
 try:main()
 except Failure as e:print(json.dumps({'status':'stopped','code':str(e),'project':P}));raise SystemExit(1)
 except Exception as e:print(json.dumps({'status':'stopped','code':'LOCAL_'+type(e).__name__,'project':P}));raise SystemExit(1)
